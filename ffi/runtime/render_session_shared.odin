package mln_ffi_runtime

import "base:runtime"
import "core:sync"
import "core:time"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// What a session's handle, its worker, its map and its frames share.

// The ID of a render session, unique in the process.
@(private)
Session_Id :: distinct u64

// Work sent to a session's worker, whose completion an abandon or runtime stop
// can fail at once instead of waiting for the worker to run it.
//
// An owned `^Pending_Work` is embedded in its implementation: a boxed
// `Resolver`, which `as_resolver` finds again. Crosses threads.
@(private)
Pending_Work :: struct {
	vtable: ^Pending_Work_VTable,
}

@(private)
Pending_Work_VTable :: struct {
	// Completes the work with `err`, which it borrows. Takes ownership of the box.
	fail:    proc(self: ^Pending_Work, err: mln_style.Error),
	// Cancels the work and frees the box.
	destroy: proc(self: ^Pending_Work),
}

// Cancels the work. Nil is allowed. Whoever makes a `Session_State` gives its
// `pending` this to destroy a value with.
@(private)
pending_work_destroy :: proc(self: ^Pending_Work) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

// Resolves the boxed `self` with `err`, which it borrows, and frees the box,
// which came from the resolver's allocator.
@(private = "file")
resolver_fail :: proc(self: ^Resolver($T), err: mln_style.Error) {
	resolver := self^
	free(self, resolver.allocator)
	value: T
	resolver_resolve(resolver, value, err)
}

// The vtable of a `Resolver(T)`'s `pending_work`, which `as_resolver` compares.
@(private)
resolver_vtable :: proc($T: typeid) -> ^Pending_Work_VTable {
	@(static, rodata)
	vtable := Pending_Work_VTable {
		fail = proc(self: ^Pending_Work, err: mln_style.Error) {
			resolver_fail(container_of(self, Resolver(T), "pending_work"), err)
		},
		destroy = proc(self: ^Pending_Work) {
			boxed := container_of(self, Resolver(T), "pending_work")
			resolver := boxed^
			free(boxed, resolver.allocator)
			resolver_destroy(&resolver)
		},
	}
	return &vtable
}

// The ID of a piece of work that waits for a session's worker.
@(private)
Work_Id :: distinct u64

// The state that a session's handle and its worker share: every field of it is
// guarded by its session's `state_mutex`.
@(private)
Session_State :: struct {
	lifecycle:              Render_Session_State,
	released:               bool,
	size:                   mln_style.Size,
	// The scale factor that the target has, as `size` does.
	scale_factor:           f64,
	// The scale factor of the last resize sent, which a later resize that
	// names none keeps.
	sent_scale_factor:      f64,
	generation:             u64,
	frame_generation:       u64,
	failure:                mln_style.Error, // Owned; nil: none.
	// Whether the session has a target to render to: false from a release
	// of its target until it gets a new one.
	has_target:             bool,
	// The frame results that wait for a drain.
	results:                [dynamic]mln_engine.Frame_Result, // Owned, with the results.
	// Whether the frame wake ran since the last drain.
	frame_woken:            bool,
	// Whether the redraw wake may run: from the last demand until it runs.
	// Once it ran, the map has something new to draw that no demand has
	// answered.
	redraw_armed:           bool,
	// Host frame demands that haven't been evaluated or ended yet: while one
	// is on its way, redraw wakes wait so that an earlier update can't disarm
	// the wake that the demand answers.
	pending_demands:        int,
	// The frame pacer that takes the redraw wake's place, while one paces
	// the session.
	pacing:                 Maybe(Pacing), // Owned.
	// The attach's completion, until the map binds the session.
	attach:                 Maybe(Resolver(struct {})), // Owned.
	// The completions of the detaches on their way.
	detach_waiters:         [dynamic]Resolver(struct {}), // Owned, with the resolvers.
	// The completions of the releases on their way.
	release_waiters:        [dynamic]Resolver(struct {}), // Owned, with the resolvers.
	// The completions of the work that waits for the session's worker, in
	// the order sent.
	pending:                mln_style.Sorted_Map(Work_Id, ^Pending_Work), // Owned, with the boxes.
	next_work:              u64,
	// The target's map, until the target lets go of it.
	map_:                   ^Map_Shared `debug:"map"`, // Strong; nil: none.
	// What the session's worker builds the renderer from, until it does: an
	// `Init`, erased so that the state names no graphics types. Read it with
	// `support.erased_get(state.init, Init)`.
	init:                   support.Erased, // Owned; zero: none.
	// Counts the resizes sent to the session, which run on the map's thread
	// before they reach the session's.
	resizes_sent:           u64,
	// Resizes the map has begun. A draw must wait for the target to catch up.
	resizes_started:        u64,
	// How many graphics objects the session's worker holds.
	graphics_objects:       u32,
	// Whether the session's worker keeps its graphics objects until the
	// process exits, instead of freeing them, when the session ends.
	keep_graphics:          bool,
	// Whether an abandon keeps the graphics objects on any thread, as
	// `mln_engine.target_device_abandon_keeps_graphics` says of the session's
	// device.
	abandon_keeps_graphics: bool,
	// The slots of a borrowed or exported ring, empty for another target.
	ring:                   mln_engine.Ring_State, // Owned.
	// How many of the ring's frames the host holds.
	acquired_frames:        u32,
	// The ring replacements and releases on their way: no frame is acquired
	// until they ran, since the frames published before one name textures it
	// replaces or lets go of.
	pending_retargets:      u32,
	// How many views are open on the session's acquired frames.
	views:                  u32,
	// Teardown closed admission before deciding whether to keep the target
	// for existing views.
	views_closed:           bool,
	// The target was retained for the last view to release. A subsequent
	// abandon may change `keep_graphics` after that decision.
	viewed_teardown:        bool,
	frame_wake:             Wake, // Strong; nil: none.
	redraw_wake:            Wake, // Strong; nil: none.
	// A caller-driven session keeps this until it clears the queue waker,
	// which can outlive the other wakes while the host holds a view.
	driver_work_wake:       Wake, // Strong; nil: none.
	// The session's, which every field's memory comes from.
	allocator:              runtime.Allocator,
}

// Cancels the completions that still wait.
@(private = "file")
session_state_destroy :: proc(self: ^Session_State) {
	mln_style.error_destroy(&self.failure, self.allocator)
	support.destroy_list(&self.results, mln_engine.frame_result_destroy)
	if pacing, ok := &self.pacing.?; ok {
		pacing_destroy(pacing)
	}
	if attach_, ok := &self.attach.?; ok {
		resolver_destroy(attach_)
	}
	resolvers_destroy(&self.detach_waiters)
	resolvers_destroy(&self.release_waiters)
	mln_style.sorted_map_destroy(&self.pending)
	support.arc_release(self.map_)
	support.erased_destroy(&self.init)
	mln_engine.ring_state_destroy(&self.ring)
	support.arc_release(self.frame_wake)
	support.arc_release(self.redraw_wake)
	support.arc_release(self.driver_work_wake)
	self^ = {}
}

// Cancels the commands in order.
@(private = "file")
resolvers_destroy :: proc(resolvers: ^[dynamic]Resolver(struct {})) {
	for &resolver in resolvers {
		resolver_destroy(&resolver)
	}
	delete(resolvers^)
	resolvers^ = nil
}

// A core worker must finish accepted resizes before detaching. A caller-thread
// driver can detach before the map replies to a resize, since the host may be
// holding the runtime thread until detach ends.
@(private)
session_state_needs_renderer :: proc(self: ^Session_State, driver: Driver) -> bool {
	return(
		self.lifecycle == .Attaching ||
		(driver == .Core_Worker && self.lifecycle == .Detaching && self.resizes_sent != 0) \
	)
}

// Keeps `resolver` until the session's worker takes it
// (`session_shared_take_work`). Takes ownership of `resolver`.
@(private)
session_state_register :: proc(self: ^Session_State, resolver: Resolver($T)) -> Work_Id {
	self.next_work += 1
	id := Work_Id(self.next_work)
	boxed := new_clone(resolver, resolver.allocator)
	boxed.pending_work.vtable = resolver_vtable(T)
	_, _ = mln_style.sorted_map_insert(&self.pending, id, &boxed.pending_work)
	return id
}

// What an end of the session completes, once the state is unlocked. The caller
// owns the result: `waiters_settle` uses it up.
@(private, require_results)
session_state_take_waiters :: proc(self: ^Session_State) -> Waiters {
	waiters: Waiters
	waiters.attach = self.attach
	self.attach = nil
	// The boxes in the order sent, without the map's keys.
	waiters.pending = self.pending.values
	delete(self.pending.keys)
	self.pending = mln_style.sorted_map_make(
		Work_Id,
		^Pending_Work,
		self.pending.destroy_k,
		self.pending.destroy_v,
		self.pending.cmp,
		self.allocator,
	)
	waiters.detaches = self.detach_waiters
	self.detach_waiters = make([dynamic]Resolver(struct {}), self.allocator)
	waiters.releases = self.release_waiters
	self.release_waiters = make([dynamic]Resolver(struct {}), self.allocator)
	return waiters
}

// Retires the host wake registrations so their user data is freed during
// teardown even if the caller still holds a clone of the `Map`. The caller owns
// the references (nil: none) and releases them once the state is unlocked.
@(private, require_results)
session_state_take_wakes :: proc(
	self: ^Session_State,
	driver: Driver,
) -> (
	frame_wake: Wake,
	redraw_wake: Wake,
	core_wake: Wake,
) {
	if driver == .Core_Worker {
		core_wake = self.driver_work_wake
		self.driver_work_wake = nil
	}
	frame_wake = self.frame_wake
	self.frame_wake = nil
	redraw_wake = self.redraw_wake
	self.redraw_wake = nil
	return frame_wake, redraw_wake, core_wake
}

// The completions that wait for a session when it ends.
@(private)
Waiters :: struct {
	attach:   Maybe(Resolver(struct {})), // Owned.
	pending:  [dynamic]^Pending_Work, // Owned, with the boxes.
	detaches: [dynamic]Resolver(struct {}), // Owned, with the resolvers.
	releases: [dynamic]Resolver(struct {}), // Owned, with the resolvers.
}

// For waiters that nothing settled: cancels the completions in the order of the
// fields.
@(private)
waiters_destroy :: proc(self: ^Waiters) {
	if attach_, ok := &self.attach.?; ok {
		resolver_destroy(attach_)
	}
	for work in self.pending {
		pending_work_destroy(work)
	}
	delete(self.pending)
	resolvers_destroy(&self.detaches)
	resolvers_destroy(&self.releases)
	self^ = {}
}

// Completes the releases, and the detaches with `detached` (nil: success). The
// attach and the work that never ran fail with `lost`.
//
// Takes ownership of `self`, and borrows the errors.
@(private)
waiters_settle :: proc(self: Waiters, detached, lost: mln_style.Error) {
	if attach_, ok := self.attach.?; ok {
		resolver_resolve(attach_, lost)
	}
	for work in self.pending {
		work.vtable.fail(work, lost)
	}
	delete(self.pending)
	for waiter in self.detaches {
		resolver_resolve(waiter, detached)
	}
	delete(self.detaches)
	for waiter in self.releases {
		resolver_resolve(waiter)
	}
	delete(self.releases)
}

// Who abandons a session.
@(private)
Abandoner :: enum {
	// The host, through the handle.
	Host,
	// The library, for a session that the host released, or stopped
	// servicing.
	Library,
}

// A session's frame pacer, and what waits for its refreshes.
@(private)
Pacing :: struct {
	pacer:      ^mln_engine.Frame_Pacer, // Strong.
	// The session, as the pacer calls it back. Each pacing has its own, so a
	// refresh that an earlier pacing asked for demands nothing.
	waiter:     ^mln_engine.Refresh_Waiter, // Strong: a `Paced_Session`.
	controller: mln_engine.Pacing_Controller,
}

// The pacing of `session` with `pacer`. Takes ownership of both references. The
// waiter is from the process allocator, since the pacer's thread can let go of
// it after the session went (`mln_engine.frame_pacer_create`). Free the result
// with `pacing_destroy`.
@(private, require_results)
pacing_make :: proc(pacer: ^mln_engine.Frame_Pacer, session: support.Weak(Session_Shared)) -> Pacing {
	waiter := support.arc_create(Paced_Session{session = session}, paced_session_destroy, support.process_allocator())
	waiter.refresh_waiter = {
		vtable = &paced_session_vtable,
		owner  = &waiter.arc,
	}
	return {pacer = pacer, waiter = &waiter.refresh_waiter}
}

// Releases the pacer, then the waiter.
@(private)
pacing_destroy :: proc(self: ^Pacing) {
	pacing := self^
	self^ = {}
	support.arc_release(pacing.pacer)
	mln_engine.refresh_waiter_release(pacing.waiter)
}

// What the wake of `pacing_request` holds.
@(private = "file")
Pacing_Request_Env :: struct {
	pacer:  ^mln_engine.Frame_Pacer, // Strong.
	waiter: ^mln_engine.Refresh_Waiter, // Strong.
}

// What asks the pacer for a refresh, in place of the redraw wake: a new strong
// reference, from `allocator`, whose closure shares the pacer and the waiter.
@(private, require_results)
pacing_request :: proc(self: ^Pacing, allocator := context.allocator) -> Wake {
	return support.arc_closure_create(
		Pacing_Request_Env {
			pacer = support.arc_clone(self.pacer),
			waiter = mln_engine.refresh_waiter_retain(self.waiter),
		},
		proc(env: rawptr) {
			c_ := (^Pacing_Request_Env)(env)
			mln_engine.frame_pacer_request(c_.pacer, c_.waiter)
		},
		proc(c_: ^Pacing_Request_Env) {
			support.arc_release(c_.pacer)
			mln_engine.refresh_waiter_release(c_.waiter)
		},
		allocator,
	)
}

// What a redraw wake should do: notify the host/pacer, or immediately spend a
// paced session's unspent refresh credit.
@(private)
Redraw_Action :: union #no_nil {
	Wake, // Strong.
	Redraw_Action_Demand,
}

@(private)
Redraw_Action_Demand :: struct {
	demand:    Prepared_Demand, // Owned.
	follow_up: Wake, // Strong.
}

@(private)
redraw_action_destroy :: proc(self: ^Redraw_Action) {
	action := self^
	self^ = {}
	switch &held in action {
	case Wake:
		support.arc_release(held)
	case Redraw_Action_Demand:
		prepared_demand_destroy(&held.demand)
		support.arc_release(held.follow_up)
	}
}

// A demand and the ordering markers recorded under the session lock.
@(private)
Prepared_Demand :: struct {
	mode:     mln_engine.Demand_Mode,
	origin:   mln_engine.Demand_Origin,
	// How many resizes must land before this frame.
	resizes:  u64,
	// The last map command sent before the demand.
	sequence: u64,
	// The animation sample the frame needs, or zero if none.
	sample:   u64,
	guard:    Demand_Guard, // Owned.
}

// Ends the demand's guard, which locks the session's `state_mutex`.
@(private)
prepared_demand_destroy :: proc(self: ^Prepared_Demand) {
	guard := self.guard
	self^ = {}
	demand_guard_destroy(&guard)
}

// A demand queues an animation sample, when needed, before the worker task.
@(private)
Demand_Posts :: struct {
	sample: mln_engine.Post_Effect, // Owned.
	demand: mln_engine.Post_Effect, // Owned.
}

// Finishes both posts, once the caller unlocked the state. Takes ownership of
// `self`.
@(private)
demand_posts_finish :: proc(self: Demand_Posts) {
	mln_engine.post_effect_finish(self.sample)
	mln_engine.post_effect_finish(self.demand)
}

// A paced session, as its pacer holds it while it waits for a refresh. Crosses
// threads.
@(private = "file")
Paced_Session :: struct {
	using arc:      support.Arc,
	refresh_waiter: mln_engine.Refresh_Waiter,
	session:        support.Weak(Session_Shared), // Weak.
}

@(private = "file")
paced_session_destroy :: proc(self: ^Paced_Session) {
	support.weak_release(&self.session)
}

@(private = "file")
paced_session_refresh :: proc(self: ^mln_engine.Refresh_Waiter, time_: time.Duration) {
	waiter := container_of(self, Paced_Session, "refresh_waiter")
	if shared := support.weak_upgrade(waiter.session); shared != nil {
		session_shared_demand_paced(shared, waiter)
		support.arc_release(shared)
	}
}

@(private = "file", rodata)
paced_session_vtable := mln_engine.Refresh_Waiter_VTable {
	refresh = paced_session_refresh,
}

// `Session_Shared.driver_armed`, which the queue's waker shares. Crosses
// threads.
@(private)
Session_Shared_Driver_Armed :: struct {
	using arc:    support.Arc,
	driver_armed: bool, // atomic
}

// `Session_Shared.awaited_command`, which the map's link to the session shares.
// Crosses threads.
@(private)
Session_Shared_Awaited_Command :: struct {
	using arc:       support.Arc,
	awaited_command: u64, // atomic
}

// What a session's handle, worker, map and frames share, by strong references.
// The block and its contents are from the runtime's allocator
// (`arc.allocator`). Crosses threads.
@(private)
Session_Shared :: struct {
	using arc:       support.Arc,
	id:              Session_Id,
	driver:          Driver,
	queue:           Session_Queue, // Owned.
	// The thread that runs the session's work (`platform.thread_current_id`), once
	// it is known, and 0 until then: the runtime's thread for a core worker,
	// and the host's graphics thread for a caller-driven session once it takes
	// the driver work. Set once.
	thread:          int, // atomic
	state_mutex:     sync.Mutex,
	state:           Session_State, // guarded by state_mutex
	// Held while the session's worker runs a task, so an abandon waits for
	// the graphics work in progress.
	gate:            sync.Mutex,
	// The session's lease on the host's device, which an abandon revokes,
	// since graphics objects that it keeps hold the device.
	lease:           mln_engine.Device_Lease,
	// Whether the driver is servicing the queue, including its callbacks.
	in_call:         bool, // atomic
	kind:            mln_engine.Target_Kind,
	// Runtime service waits for the host to publish this claim. The callback
	// may abandon the session, so it must leave the graphics gate free.
	claim_gate:      sync.Mutex,
	// Whether the driver-work wake may run: from the start of the last service
	// until it runs.
	driver_armed:    ^Session_Shared_Driver_Armed, // Strong.
	// The first of the map's commands that the session's work waits for, or
	// `max(u64)` for none: the map tells the session's thread when it ran a
	// command only from that one on, so a command that no work waits for wakes
	// neither a caller's driver nor a core worker.
	awaited_command: ^Session_Shared_Awaited_Command, // Strong.
	// In the browser, whether the session waits for the device that it asked
	// the browser's WebGPU for: its services build nothing until the device is
	// there, and the driver-work wake runs then. Always false in this build.
	preparing:       bool, // atomic
}

// What the last `support.arc_release` runs.
@(private)
session_shared_destroy :: proc(self: ^Session_Shared) {
	session_queue_destroy(&self.queue)
	session_state_destroy(&self.state)
	mln_engine.device_lease_destroy(&self.lease)
	support.arc_release(self.driver_armed)
	support.arc_release(self.awaited_command)
}

// What the waker of `session_shared_set_driver_waker` holds.
@(private = "file")
Set_Driver_Waker_Env :: struct {
	armed: ^Session_Shared_Driver_Armed, // Strong.
	wake:  support.Closure(proc(env: rawptr)), // Owned.
}

// Coalesces notifications until the driver has drained its queue. Takes
// ownership of `wake`, which may run on any thread.
@(private)
session_shared_set_driver_waker :: proc(self: ^Session_Shared, wake: support.Closure(proc(env: rawptr))) {
	session_queue_set_waker(
		&self.queue,
		support.arc_closure_create(
			Set_Driver_Waker_Env{armed = support.arc_clone(self.driver_armed), wake = wake},
			proc(env: rawptr) {
				c_ := (^Set_Driver_Waker_Env)(env)
				if sync.atomic_exchange_explicit(&c_.armed.driver_armed, false, .Seq_Cst) {
					c_.wake.call(c_.wake.env)
				}
			},
			proc(c_: ^Set_Driver_Waker_Env) {
				support.arc_release(c_.armed)
				support.closure_destroy(&c_.wake)
			},
			self.arc.allocator,
		),
	)
}

// Retires the driver wake outside the queue and session locks.
@(private)
session_shared_clear_driver_waker :: proc(self: ^Session_Shared) {
	session_queue_set_waker(&self.queue, nil)
	wake: Wake
	if sync.guard(&self.state_mutex) {
		wake = self.state.driver_work_wake
		self.state.driver_work_wake = nil
	}
	support.arc_release(wake)
}

// The completion of the work `id`, whose result is a `T`, unless an end of the
// session completed it first (`ok` false). The caller owns it.
@(private, require_results)
session_shared_take_work :: proc(self: ^Session_Shared, $T: typeid, id: Work_Id) -> (resolver: Resolver(T), ok: bool) {
	work: ^Pending_Work
	if sync.guard(&self.state_mutex) {
		work = mln_style.sorted_map_remove(&self.state.pending, id) or_return
	}
	boxed: ^Resolver(T)
	if boxed, ok = as_resolver(T, work); !ok {
		pending_work_destroy(work)
		return {}, false
	}
	resolver = boxed^
	free(boxed, resolver.allocator)
	resolver.pending_work = {}
	return resolver, true
}

// The runtime stopped before it could build or finish servicing this session.
// Cancels everything it accepted, including tasks still in the map queue, and
// leaves a failed target available for detach or abandon.
@(private)
session_shared_runtime_stopped :: proc(self: ^Session_Shared) {
	sync.mutex_lock(&self.state_mutex)
	state := &self.state
	#partial switch state.lifecycle {
	case .Attaching, .Attached:
		state.lifecycle = .Failed
		mln_style.error_destroy(&state.failure, state.allocator)
		state.failure = mln_style.error_clone(mln_style.error_failed("the runtime stopped"), state.allocator)
	case .Detaching:
		state.lifecycle = .Detached
	}
	session_shared_end_without_driver(self, mln_style.error_cancelled("the runtime stopped before the command ran"))
}

// Ends the session, whose driver will not drain its tasks. A queued demand
// holds the session alive and locks its state when it is destroyed, so the
// queue closes after the state is unlocked.
//
// The caller holds `state_mutex`, which this unlocks. `lost` is borrowed.
@(private = "file")
session_shared_end_without_driver :: proc(self: ^Session_Shared, lost: mln_style.Error) {
	state := &self.state
	waiters := session_state_take_waiters(state)
	map_ := state.map_
	state.map_ = nil
	frame_wake, redraw_wake, core_wake := session_state_take_wakes(state, self.driver)
	init := state.init
	state.init = {}
	sync.mutex_unlock(&self.state_mutex)
	session_shared_clear_driver_waker(self)
	session_queue_close(&self.queue)
	support.arc_release(frame_wake)
	support.arc_release(redraw_wake)
	support.arc_release(core_wake)
	support.erased_destroy(&init)
	mln_engine.device_lease_revoke(&self.lease)
	if map_ != nil {
		if self.driver == .Caller_Thread {
			mln_engine.post_effect_finish(map_shared_unbind_session(map_, self.id))
		}
		map_shared_release_target_claim(map_, self.id)
		support.arc_release(map_)
	}
	waiters_settle(waiters, nil, lost)
}

@(private, require_results)
session_shared_is_released :: proc(self: ^Session_Shared) -> bool {
	sync.guard(&self.state_mutex)
	return self.state.released
}

// Takes the action for a redraw wake on the worker thread: either a wake for
// the host/pacer, or an immediate demand that spends an unspent refresh credit
// inline before later queued work (such as a barrier). `ok` is false for no
// action; the caller owns one (`redraw_action_destroy`).
@(private, require_results)
session_shared_take_redraw_action :: proc(self: ^Session_Shared) -> (action: Redraw_Action, ok: bool) {
	sync.mutex_lock(&self.state_mutex)
	state := &self.state
	wake := state.redraw_armed && state.pending_demands == 0 && state.has_target && state.lifecycle == .Attached
	if !wake {
		sync.mutex_unlock(&self.state_mutex)
		return {}, false
	}
	pacing, paced := &state.pacing.?
	if paced && mln_engine.pacing_controller_has_credit(pacing.controller) {
		demand, post, err := session_shared_prepare_demand_locked(
			self,
			state,
			.If_Changed,
			mln_engine.Demand_Origin_Paced{},
		)
		if err != nil {
			sync.mutex_unlock(&self.state_mutex)
			return {}, false
		}
		mln_engine.pacing_controller_note_demanded(&pacing.controller)
		follow_up := pacing_request(pacing, self.arc.allocator)
		sync.mutex_unlock(&self.state_mutex)
		mln_engine.post_effect_finish(post)
		return Redraw_Action_Demand{demand = demand, follow_up = follow_up}, true
	}
	defer sync.mutex_unlock(&self.state_mutex)
	state.redraw_armed = false
	if paced {
		return pacing_request(pacing, self.arc.allocator), true
	}
	if state.redraw_wake == nil {
		return {}, false
	}
	return support.arc_clone(state.redraw_wake), true
}

// The redraw wake that tells the host the map has something new to draw, unless
// the host was told since its last demand, a demand is on its way, or the
// session has no target (nil). The host isn't told again until its next demand.
// The caller owns the reference.
//
// When a paced session holds an unspent refresh credit, this spends it by
// queuing the frame demand and returns the follow-up refresh request.
@(private, require_results)
session_shared_take_redraw_wake :: proc(self: ^Session_Shared) -> Wake {
	action, ok := session_shared_take_redraw_action(self)
	if !ok {
		return nil
	}
	switch held in action {
	case Wake:
		return held
	case Redraw_Action_Demand:
		session_queue_post(&self.queue, demand_task(held.demand, self.arc.allocator))
		return held.follow_up
	}
	return nil
}

// Records a demand against the session's state and returns its ordering markers
// and pending guard, which the caller owns. The state is locked: `state` is
// `self`'s. The error lives in temp memory.
@(private = "file", require_results)
session_shared_prepare_demand_locked :: proc(
	self: ^Session_Shared,
	state: ^Session_State,
	mode: mln_engine.Demand_Mode,
	origin: mln_engine.Demand_Origin,
) -> (
	demand: Prepared_Demand,
	post: mln_engine.Post_Effect,
	err: mln_style.Error,
) {
	check_usable(state) or_return
	if mln_engine.ring_state_all_quarantined(&state.ring) {
		return {}, {}, mln_style.error_invalid_state("every texture of the ring is quarantined: give the session new textures")
	}
	sequence, sample: u64
	if state.map_ != nil {
		sequence = map_shared_sent_sequence(state.map_)
		sample, post = map_shared_frame_demanded(state.map_)
	}
	state.redraw_armed = true
	state.pending_demands += 1
	demand = {
		mode     = mode,
		origin   = origin,
		resizes  = state.resizes_sent,
		sequence = sequence,
		sample   = sample,
		guard    = Demand_Guard(support.arc_clone(self)),
	}
	return demand, post, nil
}

// The worker's task of `demand`. Takes ownership of `demand`; the task's memory
// is from `allocator`, the session's.
@(private = "file")
demand_task :: proc(demand: Prepared_Demand, allocator: runtime.Allocator) -> support.Task(Worker_Run_Task) {
	return support.task_make(demand, proc(captured: ^Prepared_Demand, run: Worker_Run_Task) {
			demand := captured^
			captured^ = {}
			worker_demand(run.worker, demand, run.outbox)
		}, prepared_demand_destroy, allocator)
}

// Sends a demand of `origin` in `mode` to the session's worker. The state is
// locked: `state` is `self`'s. Finish the posts once it is unlocked. The error
// lives in temp memory.
@(private, require_results)
session_shared_demand_locked :: proc(
	self: ^Session_Shared,
	state: ^Session_State,
	mode: mln_engine.Demand_Mode,
	origin: mln_engine.Demand_Origin,
) -> (
	posts: Demand_Posts,
	err: mln_style.Error,
) {
	demand, sample := session_shared_prepare_demand_locked(self, state, mode, origin) or_return
	post := session_queue_post_deferred(&self.queue, demand_task(demand, self.arc.allocator))
	return {sample = sample, demand = post}, nil
}

// Demands the frame that the map has to draw at `waiter`'s refresh, unless a
// demand came first or `waiter`'s pacing ended.
@(private = "file")
session_shared_demand_paced :: proc(self: ^Session_Shared, waiter: ^Paced_Session) {
	sync.mutex_lock(&self.state_mutex)
	state := &self.state
	pacing, paced := &state.pacing.?
	if !paced || pacing.waiter != &waiter.refresh_waiter {
		sync.mutex_unlock(&self.state_mutex)
		return
	}
	has_target := state.has_target
	next_refresh: Wake
	posts: Maybe(Demand_Posts)
	if state.redraw_armed || !has_target {
		if mln_engine.pacing_controller_note_quiet_refresh(&pacing.controller, has_target) {
			next_refresh = pacing_request(pacing, self.arc.allocator)
		}
	} else if demanded, err := session_shared_demand_locked(
		self,
		state,
		.If_Changed,
		mln_engine.Demand_Origin_Paced{},
	); err == nil {
		mln_engine.pacing_controller_note_demanded(&pacing.controller)
		next_refresh = pacing_request(pacing, self.arc.allocator)
		posts = demanded
	} else {
		state.redraw_armed = true
		sync.mutex_unlock(&self.state_mutex)
		return
	}
	sync.mutex_unlock(&self.state_mutex)
	if next_refresh != nil {
		run_wake(next_refresh)
	}
	if demanded, ok := posts.?; ok {
		demand_posts_finish(demanded)
	}
}

// Starts a detach on the session's worker, after the work sent before. The
// session is usable or failed.
//
// The caller holds `state_mutex`, which this unlocks.
@(private)
session_shared_start_detach :: proc(self: ^Session_Shared) {
	state := &self.state
	if sync.atomic_load_explicit(&self.thread, .Acquire) == 0 {
		state.lifecycle = .Detached
		session_shared_end_without_driver(
			self,
			mln_style.error_target_lost("the render session ended before it attached"),
		)
		return
	}
	state.lifecycle = .Detaching
	if state.map_ == nil {
		sync.mutex_unlock(&self.state_mutex)
		session_shared_runtime_stopped(self)
		return
	}
	post: mln_engine.Post_Effect
	switch self.driver {
	case .Core_Worker:
		post = session_queue_post_deferred(
			&self.queue,
			support.task_make(state.resizes_sent, proc(resizes: ^u64, run: Worker_Run_Task) {
					worker, turn := run.worker, run.outbox
					detach := support.task_from_proc(
						proc(work: Worker_After_Earlier_Work_Task) {worker_detach(work.worker, work.outbox)},
					)
					worker_after_earlier_work(worker, resizes^, detach, turn)
				}, allocator = self.arc.allocator),
		)
	case .Caller_Thread:
		// The host may be holding the runtime thread until detach completes.
		post = session_queue_post_deferred(
			&self.queue,
			support.task_from_proc(proc(run: Worker_Run_Task) {worker_detach(run.worker, run.outbox)}),
		)
	}
	sync.mutex_unlock(&self.state_mutex)
	mln_engine.post_effect_finish(post)
}

// Releases the target without waiting: it detaches, unless it is detached or
// abandoned already, and every call on it fails after.
//
// Takes ownership of `done` (nil: none) on every path. The error lives in temp
// memory.
@(private)
session_shared_dispose :: proc(self: ^Session_Shared, done: Maybe(Resolver(struct {}))) -> (err: mln_style.Error) {
	done := done
	pacing: Maybe(Pacing)
	released: bool
	if sync.guard(&self.state_mutex) {
		released = self.state.released
		if !released {
			self.state.released = true
			pacing = self.state.pacing
			self.state.pacing = nil
		}
	}
	if released {
		if resolver, ok := &done.?; ok {
			resolver_destroy(resolver)
		}
		return session_shared_released()
	}
	if held, ok := &pacing.?; ok {
		pacing_destroy(held)
	}
	session_shared_finish_release_for_map(self, done, true, false)
	return nil
}

// Atomically checks that orderly release is allowed (no acquired frames held
// when `check_frames` is true) and marks the target as released so no
// concurrent `map_acquire_frame` can race between checking and teardown. The
// error lives in temp memory.
@(private)
session_shared_reserve_for_map_release :: proc(
	self: ^Session_Shared,
	check_frames: bool,
	keep_graphics: bool,
) -> (
	err: mln_style.Error,
) {
	pacing: Maybe(Pacing)
	if sync.guard(&self.state_mutex) {
		state := &self.state
		if check_frames &&
		   (state.lifecycle == .Attaching || state.lifecycle == .Attached) &&
		   state.acquired_frames != 0 {
			return mln_style.error_invalid_state("release every acquired frame before the map is released")
		}
		state.released = true
		pacing = state.pacing
		state.pacing = nil
		if keep_graphics {
			state.keep_graphics = true
		}
	}
	if held, ok := &pacing.?; ok {
		pacing_destroy(held)
	}
	return nil
}

// Completes teardown of a target already marked released. Takes ownership of
// `done` (nil: none).
@(private)
session_shared_finish_release_for_map :: proc(
	self: ^Session_Shared,
	done: Maybe(Resolver(struct {})),
	force_abandon_caller: bool,
	keep_graphics: bool,
) {
	sync.mutex_lock(&self.state_mutex)
	state := &self.state
	if state.lifecycle == .Detached || state.lifecycle == .Abandoned {
		sync.mutex_unlock(&self.state_mutex)
		if !keep_graphics && self.driver == .Caller_Thread {
			session_shared_clear_driver_waker(self)
		}
		if resolver, ok := done.?; ok {
			resolver_resolve(resolver)
		}
		return
	}
	if resolver, ok := done.?; ok {
		append(&state.release_waiters, resolver)
	}
	abandon_caller :=
		self.driver == .Caller_Thread &&
		(force_abandon_caller || state.lifecycle == .Attaching || state.lifecycle == .Failed)
	if keep_graphics || abandon_caller {
		sync.mutex_unlock(&self.state_mutex)
		// A driver call on this thread may hold the gate. Detach instead.
		if _, err := session_shared_abandon(self, .Library, keep_graphics); err == nil {
			return
		}
		sync.mutex_lock(&self.state_mutex)
	}
	if state.lifecycle != .Detaching && state.lifecycle != .Detached && state.lifecycle != .Abandoned {
		session_shared_start_detach(self)
	} else {
		sync.mutex_unlock(&self.state_mutex)
	}
}

// Fails unless `by` may abandon the session of `state`, which is locked. The
// error lives in temp memory.
@(private = "file")
check_abandonable :: proc(state: ^Session_State, by: Abandoner) -> (err: mln_style.Error) {
	if by == .Host && state.released {
		return session_shared_released()
	}
	if state.lifecycle == .Detached || state.lifecycle == .Abandoned {
		return mln_style.error_invalid_state("the render session was detached or abandoned")
	}
	// The views keep the frames' sync objects in place, which the abandon
	// would let go of. A library's abandon, of a session that the host
	// released, keeps them until the views end.
	if by == .Host && state.views != 0 {
		return mln_style.error_busy("a view is open on one of the render session's acquired frames")
	}
	return nil
}

@(private = "file")
abandon_lost :: proc() -> mln_style.Error {
	return mln_style.error_target_lost("the render session was abandoned")
}

// Tells an abandon that waits, if any, that the session was torn down or that
// its queue discarded the teardown.
@(private = "file")
signal_torn_down :: proc(torn_down: ^^sync.One_Shot_Event) {
	if torn_down^ != nil {
		sync.one_shot_event_signal(torn_down^)
	}
}

// Abandons the session, which keeps its graphics objects until the process
// exits if `keep_graphics`, and returns how many it keeps.
//
// A driver call can't be waited for on its own thread, where the session's
// callbacks run inside it, and a host's service on another thread is the host's
// to end, so either is busy. A core worker's call on another thread is waited
// for. An unbuilt core-worker session skips the teardown wait because it has
// created no graphics objects. A caller-driven session abandoned off its thread
// keeps its graphics objects, which only its thread may free. Once this
// returns, the host may destroy what they were made on.
//
// The error lives in temp memory.
@(private)
session_shared_abandon :: proc(
	self: ^Session_Shared,
	by: Abandoner,
	keep_graphics: bool,
) -> (
	kept: u32,
	err: mln_style.Error,
) {
	on_driver := sync.atomic_load_explicit(&self.thread, .Acquire) == platform.thread_current_id()
	if sync.atomic_load_explicit(&self.in_call, .Seq_Cst) {
		if on_driver {
			return 0, mln_style.error_busy("the render session's driver call is running on this thread")
		}
		if self.driver == .Caller_Thread && by == .Host {
			return 0, mln_style.error_busy("the render session's driver work is running on another thread")
		}
	}
	off_thread := self.driver == .Caller_Thread && !on_driver
	if on_driver {
		if !sync.mutex_try_lock(&self.gate) {
			return 0, mln_style.error_busy("the render session is rendering on this thread")
		}
	} else {
		sync.mutex_lock(&self.gate)
	}
	sync.mutex_lock(&self.state_mutex)
	state := &self.state
	if err = check_abandonable(state, by); err != nil {
		sync.mutex_unlock(&self.state_mutex)
		sync.mutex_unlock(&self.gate)
		return 0, err
	}
	state.lifecycle = .Abandoned
	if sync.atomic_load_explicit(&self.thread, .Acquire) == 0 {
		sync.mutex_unlock(&self.gate)
		session_shared_end_without_driver(self, abandon_lost())
		return 0, nil
	}
	state.keep_graphics = state.keep_graphics || keep_graphics || off_thread || state.abandon_keeps_graphics
	kept = state.graphics_objects if state.keep_graphics else 0
	waiters := session_state_take_waiters(state)
	map_ := state.map_
	state.map_ = nil
	frame_wake, redraw_wake, core_wake := session_state_take_wakes(state, self.driver)
	unbuilt := state.init.ptr != nil
	sync.mutex_unlock(&self.state_mutex)
	// Order unbinding before another attachment can claim the map.
	unbind: mln_engine.Post_Effect
	if map_ != nil {
		unbind = map_shared_unbind_session(map_, self.id)
	}
	// An unbuilt worker skips graphics. Its thread may be waiting for the very
	// claim callback that is abandoning this target.
	waits := self.driver == .Core_Worker && !on_driver && !unbuilt
	torn_down: sync.One_Shot_Event
	post := session_queue_post_deferred(
		&self.queue,
		support.task_make(&torn_down if waits else nil, proc(torn_down: ^^sync.One_Shot_Event, run: Worker_Run_Task) {
				worker, outbox := run.worker, run.outbox
				worker_finish(worker, outbox)
				if torn_down^ != nil {
					outbox_push(
						outbox,
						support.job_make(
							torn_down^,
							proc(_: ^^sync.One_Shot_Event) {},
							signal_torn_down,
							worker.shared.arc.allocator,
						),
					)
					torn_down^ = nil
				}
			}, signal_torn_down, self.arc.allocator),
	)
	sync.mutex_unlock(&self.gate)
	mln_engine.post_effect_finish(unbind)
	if map_ != nil {
		map_shared_release_target_claim(map_, self.id)
	}
	mln_engine.post_effect_finish(post)
	if waits {
		// Closing the queue also signals, if the runtime failed.
		sync.one_shot_event_wait(&torn_down)
	}
	// Off the session's thread, the session makes no more graphics calls: a
	// core worker tore down above, and a caller-driven session keeps its
	// graphics objects. On it, the teardown that follows still needs the
	// device.
	if !on_driver {
		mln_engine.device_lease_revoke(&self.lease)
	}
	if kept != 0 {
		reason := "only a detach frees OpenGL and WebGPU objects"
		if keep_graphics {
			reason = "it was abandoned without graphics calls"
		} else if off_thread {
			reason = "only the thread that services it may free them"
		}
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"An abandoned render session keeps graphics objects until the process exits",
			{"count", u64(kept)},
			{"reason", support.Str(reason)},
		)
	}
	support.arc_release(frame_wake)
	support.arc_release(redraw_wake)
	support.arc_release(core_wake)
	if by == .Library && self.driver == .Caller_Thread {
		session_shared_clear_driver_waker(self)
	}
	support.arc_release(map_)
	lost := abandon_lost()
	waiters_settle(waiters, lost, lost)
	return kept, nil
}

@(private)
session_shared_released :: proc() -> mln_style.Error {
	return mln_style.error_invalid_state("the render session was released")
}

// Fails unless the session takes work: it is attaching or attached, and not
// released. The caller holds the session's `state_mutex`. The error lives in
// temp memory.
@(private)
check_usable :: proc(state: ^Session_State) -> (err: mln_style.Error) {
	if state.released {
		return session_shared_released()
	}
	switch state.lifecycle {
	case .Attaching, .Attached:
	case .Failed:
		if state.failure != nil {
			// The state's own can change once it is unlocked.
			return mln_style.error_clone(state.failure, context.temp_allocator)
		}
		return mln_style.error_failed("the render session failed")
	case .Detaching, .Detached, .Abandoned:
		return mln_style.error_invalid_state("the render session is not attached: it was detached or abandoned")
	}
	return nil
}
