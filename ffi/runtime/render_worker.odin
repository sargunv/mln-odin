package mln_ffi_runtime

import "base:runtime"
import container_queue "core:container/queue"
import "core:sync"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// A render session's worker: its renderer, its frame demands, and the work
// that the handle sends it.
//
// The driver services the same queue on the runtime or host thread.
//
// A `turn` is the outbox of the task in progress, and an `err` or `error`
// parameter is borrowed: whoever keeps it clones it.

// What a task of a session's worker gets. Each proc that takes a
// `support.Task(Worker_Run_Task)` takes ownership of it, and its captures'
// memory comes from the session's allocator, as another thread frees it. A task
// that never runs is discarded, which frees its captures.
@(private)
Worker_Run_Task :: struct {
	worker: ^Worker, // Borrowed: valid until the call returns.
	outbox: ^Outbox, // Borrowed: valid until the call returns.
}

// The driver's queue. Each task runs under the graphics gate and delivers
// its replies and wakes after unlocking.
//
// A handle: `session_queue_clone` gives another to the same queue. Crosses
// threads.
@(private)
Session_Queue :: struct {
	queue:     mln_engine.Queue(Worker), // Owned.
	// The session's: the queue and the boxes of the posted tasks are from it.
	allocator: runtime.Allocator,
}

// An open queue without tasks or a waker. Returns memory from `allocator`, the
// session's; free it with `session_queue_destroy`.
@(private, require_results)
session_queue_make :: proc(allocator := context.allocator) -> Session_Queue {
	return {queue = mln_engine.queue_make(Worker, allocator), allocator = allocator}
}

// Another handle to the same queue; free it with `session_queue_destroy`.
@(private, require_results)
session_queue_clone :: proc(self: ^Session_Queue) -> Session_Queue {
	return {queue = mln_engine.queue_clone(&self.queue), allocator = self.allocator}
}

// The last handle discards the tasks that wait.
@(private)
session_queue_destroy :: proc(self: ^Session_Queue) {
	mln_engine.queue_destroy(&self.queue)
	self^ = {}
}

// Takes ownership of `wake`, one strong reference; nil: none.
@(private)
session_queue_set_waker :: proc(self: ^Session_Queue, wake: Wake) {
	mln_engine.queue_set_waker(&self.queue, wake)
}

@(private)
session_queue_wake :: proc(self: ^Session_Queue) {
	mln_engine.queue_wake(&self.queue)
}

@(private)
session_queue_close :: proc(self: ^Session_Queue) {
	mln_engine.queue_close(&self.queue)
}

@(private)
session_queue_run_one :: proc(self: ^Session_Queue, worker: ^Worker) {
	mln_engine.queue_run_one(&self.queue, worker)
}

@(private, require_results)
session_queue_has_pending :: proc(self: ^Session_Queue) -> bool {
	return mln_engine.queue_has_pending(&self.queue)
}

// Takes ownership of `task`.
@(private)
session_queue_post :: proc(self: ^Session_Queue, task: support.Task(Worker_Run_Task)) {
	mln_engine.queue_post(&self.queue, gated_task(task, self.allocator))
}

// Takes ownership of `task`. Finish the effect after unlocking.
@(private, require_results)
session_queue_post_deferred :: proc(
	self: ^Session_Queue,
	task: support.Task(Worker_Run_Task),
) -> mln_engine.Post_Effect {
	return mln_engine.queue_post_deferred(&self.queue, gated_task(task, self.allocator))
}

// `task` as the queue holds it: it runs under the graphics gate, in
// `worker_run`. Takes ownership of `task`, and returns memory from `allocator`.
@(private = "file", require_results)
gated_task :: proc(task: support.Task(Worker_Run_Task), allocator: runtime.Allocator) -> support.Task(^Worker) {
	return support.task_make(task, proc(captured: ^support.Task(Worker_Run_Task), worker: ^Worker) {
			task := captured^
			captured^ = {}
			worker_run(worker, task)
		}, support.task_discard, allocator)
}

// The task that calls `method`, in memory from `allocator`.
@(private = "file", require_results)
method_task :: proc(
	method: proc(self: ^Worker, turn: ^Outbox),
	allocator: runtime.Allocator,
) -> support.Task(Worker_Run_Task) {
	return support.task_make(method, proc(method: ^proc(self: ^Worker, turn: ^Outbox), run: Worker_Run_Task) {
			method^(run.worker, run.outbox)
		}, allocator)
}

// Has the worker run `method` in a task of its own, after those posted before
// it.
@(private)
worker_post :: proc(self: ^Worker, method: proc(self: ^Worker, turn: ^Outbox)) {
	session_queue_post(&self.shared.queue, method_task(method, self.shared.arc.allocator))
}

// Runs `wake` when the outbox goes out. Takes ownership of `wake`, and keeps it
// in memory from `allocator`.
@(private)
outbox_push_wake :: proc(turn: ^Outbox, wake: Wake, allocator: runtime.Allocator) {
	outbox_push(turn, support.job_make(wake, proc(captured: ^Wake) {
				wake := captured^
				captured^ = nil
				run_wake(wake)
			}, proc(captured: ^Wake) {
				support.arc_release(captured^)
			}, allocator))
}

// What a `Task` gets: the worker, the last demand serial that precedes the
// work, and the turn.
@(private)
Worker_After_Earlier_Work_Task :: struct {
	worker:      ^Worker, // Borrowed: valid until the call returns.
	last_demand: u64,
	outbox:      ^Outbox, // Borrowed: valid until the call returns.
}

// Work for a session's worker that waits for the work sent before it. Its
// captures' memory comes from the session's allocator.
//
// The compiler doesn't resolve an alias in a type cycle, so a type that this
// one names spells it out.
@(private)
Task :: support.Task(Worker_After_Earlier_Work_Task)

// Tells the session's thread that a resize sent to the map has
// landed: `resize_landing_land` when the resize reaches the session, or
// `resize_landing_destroy` when it never does.
//
// A movable value. Crosses threads.
@(private)
Resize_Landing :: struct {
	queue: Maybe(Session_Queue), // Owned; nil once it landed.
}

// Takes ownership of `self`.
@(private)
resize_landing_land :: proc(self: Resize_Landing, worker: ^Worker, turn: ^Outbox) {
	self := self
	if queue_, ok := &self.queue.?; ok {
		session_queue_destroy(queue_)
	}
	self.queue = nil
	worker_resize_landed(worker, turn)
}

// Unless the resize landed, posts its landing to the session.
@(private)
resize_landing_destroy :: proc(self: ^Resize_Landing) {
	queue_, ok := self.queue.?
	if !ok {
		return
	}
	self.queue = nil
	session_queue_post(&queue_, method_task(worker_resize_landed, queue_.allocator))
	session_queue_destroy(&queue_)
}

// `Map_Channel.update_scheduled`, which the reader's waker shares. Crosses
// threads.
@(private = "file")
Map_Channel_Update_Scheduled :: struct {
	using arc:        support.Arc,
	update_scheduled: bool, // atomic
}

// The updates and command progress the map publishes, and where its
// renderer sends events back.
@(private)
Map_Channel :: struct {
	reader:           mln_engine.Update_Reader, // Owned.
	map_events:       mln_engine.Renderer_Events, // Owned.
	update_scheduled: ^Map_Channel_Update_Scheduled, // Strong.
	published:        ^Published, // Strong.
}

@(private = "file")
map_channel_destroy :: proc(self: ^Map_Channel) {
	mln_engine.update_reader_destroy(&self.reader)
	mln_engine.event_queue_destroy(&self.map_events)
	support.arc_release(self.update_scheduled)
	support.arc_release(self.published)
	self^ = {}
}

// A demand, and the generation of the update that it saw. Destroy `pending` to
// end one.
@(private)
Waiting_Demand :: struct {
	pending:    Pending_Demand, // Owned.
	generation: u64,
}

// A render session's worker.
//
// A movable value, but not while one of its tasks runs. Its memory is from the
// session's allocator (`shared.arc.allocator`). Free it with `worker_destroy`,
// or use it up with `worker_close`.
@(private)
Worker :: struct {
	// Replies and wakes from the last task, for delivery after the driver
	// unlocks and the runtime publishes the renderer's reports.
	outbox:           Outbox, // Owned.
	shared:           ^Session_Shared, // Strong.
	// Single-threaded render-target session, nil once build failed or
	// after teardown.
	session:          Maybe(mln_engine.Target_Session), // Owned.
	events:           mln_engine.Renderer_Events, // Owned.
	channel:          Maybe(Map_Channel), // Owned.
	resizes_landed:   u64,
	// The demands in the order they came, each waiting until the map ran
	// the commands sent before it.
	queue:            container_queue.Queue(Pending_Demand), // Owned, with the demands.
	// Demands waiting for an update newer than the one they saw.
	waiting:          [dynamic]Waiting_Demand, // Owned, with the demands.
	// Demands waiting for a ring slot, in arrival order.
	parked:           container_queue.Queue(Pending_Demand), // Owned, with the demands.
	// Keep the guard through a failure's recovery until the failure is
	// published.
	rendering:        Maybe(Pending_Demand), // Owned.
	// Core tasks leave draws after a frame or barrier to another turn.
	yielding:         bool,
	still:            Maybe(Still_Demand),
	still_rendered:   mln_engine.Still_Image_Id, // 0: none.
	still_failing:    mln_engine.Still_Image_Id, // 0: none.
	torn_down:        bool,
	// Whether the map refused to bind the session, which then never gets
	// an update to render.
	unbound:          bool,
	// Whether the session ended: its worker has no more work for it.
	finished:         bool,
	// Counts host, paced and still demands that reached the session.
	demands_received: u64,
	// The work that waits for the work sent before it, in the order sent.
	behind:           container_queue.Queue(Behind), // Owned, with the work.
	// The target that a teardown keeps while views name their sync
	// objects, until the last view ends.
	viewed:           Maybe(mln_engine.Local_Target), // Owned.
}

// Lets go of the renderer and its target (`worker_destroy_gfx`), then ends the
// demands and the work that wait.
@(private)
worker_destroy :: proc(self: ^Worker) {
	if self.shared == nil {
		return
	}
	// The renderer goes under the allocator it was made with.
	support.destroy_with(self, worker_destroy_parts, self.shared.arc.allocator)
	self^ = {}
}

@(private = "file")
worker_destroy_parts :: proc(self: ^Worker) {
	worker_destroy_gfx(self)
	outbox_destroy(&self.outbox)
	support.arc_release(self.shared)
	mln_engine.event_queue_destroy(&self.events)
	if channel, ok := &self.channel.?; ok {
		map_channel_destroy(channel)
	}
	for pending in container_queue.pop_front_safe(&self.queue) {
		pending := pending
		pending_demand_destroy(&pending)
	}
	container_queue.destroy(&self.queue)
	for &waits in self.waiting {
		pending_demand_destroy(&waits.pending)
	}
	delete(self.waiting)
	for pending in container_queue.pop_front_safe(&self.parked) {
		pending := pending
		pending_demand_destroy(&pending)
	}
	container_queue.destroy(&self.parked)
	if pending, ok := &self.rendering.?; ok {
		pending_demand_destroy(pending)
	}
	for behind in container_queue.pop_front_safe(&self.behind) {
		behind := behind
		behind_destroy(&behind)
	}
	container_queue.destroy(&self.behind)
	if target, ok := &self.viewed.?; ok {
		mln_engine.local_target_destroy(target)
	}
}

// Where the session is in its life, read under its lock.
@(private = "file", require_results)
session_shared_lifecycle :: proc(self: ^Session_Shared) -> Render_Session_State {
	sync.guard(&self.state_mutex)
	return self.state.lifecycle
}

// The session's map, a new strong reference; nil: none.
@(private = "file", require_results)
session_shared_map :: proc(self: ^Session_Shared) -> ^Map_Shared {
	sync.guard(&self.state_mutex)
	return support.arc_clone(self.state.map_)
}

// Keeps a clone of `error` as why the session failed. The caller holds the
// session's `state_mutex`.
@(private = "file")
session_state_set_failure :: proc(self: ^Session_State, error: mln_style.Error) {
	mln_style.error_destroy(&self.failure, self.allocator)
	self.failure = mln_style.error_clone(error, self.allocator)
}

// The error of a call on a session without a renderer, in temp memory.
@(private, require_results)
target_lost :: proc() -> mln_style.Error {
	return mln_style.error_target_lost("the render session lost its renderer")
}

// Takes ownership of `task`.
@(private = "file")
worker_run :: proc(self: ^Worker, task: support.Task(Worker_Run_Task)) {
	// The session's work makes and drops everything from its allocator,
	// whichever thread drives it.
	context.allocator = self.shared.arc.allocator
	task := task
	shared := support.arc_clone(self.shared)
	defer support.arc_release(shared)
	outbox := self.outbox
	self.outbox = outbox_make(shared.arc.allocator)
	if sync.guard(&shared.gate) {
		if !self.torn_down && session_shared_lifecycle(shared) == .Abandoned {
			worker_tear_down(self, &outbox)
		}
		support.task_run(&task, Worker_Run_Task{self, &outbox})
		if self.yielding &&
		   !self.torn_down &&
		   (container_queue.len(self.parked) > 0 ||
				   container_queue.len(self.queue) > 0 ||
				   container_queue.len(self.behind) > 0 ||
				   len(self.waiting) > 0) {
			worker_post(self, worker_pump)
		}
	}
	self.yielding = false
	outbox_destroy(&self.outbox)
	self.outbox = outbox
}

// Takes ownership of `shared`, a strong reference, and of `init`.
@(private, require_results)
worker_make :: proc(shared: ^Session_Shared, init: Init) -> Worker {
	context.allocator = shared.arc.allocator
	init := init
	allocator := shared.arc.allocator
	outbox := outbox_make(allocator)
	events: mln_engine.Renderer_Events = mln_engine.event_queue_make(
		mln_engine.Renderer_Event,
		proc(event: ^mln_engine.Renderer_Event) {mln_engine.renderer_event_destroy(event)},
		allocator,
	)
	mln_engine.event_queue_set_waker(
		&events,
		support.arc_closure_create(session_queue_clone(&shared.queue), proc(env: rawptr) {
				queue_ := (^Session_Queue)(env)
				session_queue_post(queue_, method_task(worker_forward_events, queue_.allocator))
			}, session_queue_destroy, allocator),
	)
	needs_renderer: bool
	if sync.guard(&shared.state_mutex) {
		needs_renderer = session_state_needs_renderer(&shared.state, shared.driver)
	}
	session: Maybe(mln_engine.Target_Session)
	if needs_renderer {
		built, err := init_build(init, &events)
		if err == nil {
			if sync.guard(&shared.state_mutex) {
				state := &shared.state
				state.graphics_objects = mln_engine.TARGET_SESSION_GRAPHICS_OBJECTS - 1
				state.abandon_keeps_graphics = mln_engine.target_device_abandon_keeps_graphics(&built.local.device)
			}
			session = built
		} else {
			attach: Maybe(Resolver(struct {}))
			if sync.guard(&shared.state_mutex) {
				state := &shared.state
				if state.lifecycle == .Attaching {
					state.lifecycle = .Failed
				}
				session_state_set_failure(state, err)
				attach = state.attach
				state.attach = nil
			}
			if resolver, ok := attach.?; ok {
				outbox_resolve(&outbox, resolver, err)
			}
		}
	} else {
		init_destroy(&init)
	}
	worker := Worker {
		outbox  = outbox,
		shared  = shared,
		session = session,
		events  = events,
		waiting = make([dynamic]Waiting_Demand, allocator),
	}
	_ = container_queue.init(&worker.queue, 0, allocator)
	_ = container_queue.init(&worker.parked, 0, allocator)
	_ = container_queue.init(&worker.behind, 0, allocator)
	return worker
}

// The completion of the work `id`, whose result is a `T`, unless an abandon
// completed it (`ok` false). The caller owns it.
@(private, require_results)
worker_take_work :: proc(self: ^Worker, $T: typeid, id: Work_Id) -> (resolver: Resolver(T), ok: bool) {
	return session_shared_take_work(self.shared, T, id)
}

// The map

// Connects the worker to its map and reports the attach before a
// subsequent task runs the demands and operations waiting for it.
//
// Takes ownership of `reader`, `events` and `published`, a strong reference.
@(private)
worker_bound :: proc(
	self: ^Worker,
	reader: mln_engine.Update_Reader,
	events: mln_engine.Renderer_Events,
	published: ^Published,
	turn: ^Outbox,
) {
	reader, events := reader, events
	if self.torn_down {
		support.arc_release(published)
		mln_engine.event_queue_destroy(&events)
		mln_engine.update_reader_destroy(&reader)
		return
	}
	allocator := self.shared.arc.allocator
	update_scheduled := support.arc_create(Map_Channel_Update_Scheduled{}, allocator)
	// What the reader's waker holds.
	Waker_Env :: struct {
		redraw:    support.Weak(Session_Shared), // Weak; empty: none.
		scheduled: ^Map_Channel_Update_Scheduled, // Strong.
		queue:     Session_Queue, // Owned.
	}
	env := Waker_Env {
		scheduled = support.arc_clone(update_scheduled),
		queue     = session_queue_clone(&self.shared.queue),
	}
	// A caller-driven session's thread runs only when the host services
	// it, which the host may do only once it knows to draw, so the map's
	// thread tells it of the update.
	if self.shared.driver == .Caller_Thread {
		env.redraw = support.arc_downgrade(self.shared)
	}
	mln_engine.update_reader_set_waker(&reader, support.arc_closure_create(env, proc(env: rawptr) {
				env := (^Waker_Env)(env)
				if shared := support.weak_upgrade(env.redraw); shared != nil {
					wake := session_shared_take_redraw_wake(shared)
					support.arc_release(shared)
					if wake != nil {
						run_wake(wake)
					}
				}
				if !sync.atomic_exchange_explicit(&env.scheduled.update_scheduled, true, .Seq_Cst) {
					session_queue_post(&env.queue, method_task(worker_on_update, env.queue.allocator))
				}
			}, proc(env: ^Waker_Env) {
				support.weak_release(&env.redraw)
				support.arc_release(env.scheduled)
				session_queue_destroy(&env.queue)
			}, allocator))
	if previous, ok := &self.channel.?; ok {
		map_channel_destroy(previous)
	}
	self.channel = Map_Channel {
		reader           = reader,
		map_events       = events,
		update_scheduled = update_scheduled,
		published        = published,
	}
	attach: Maybe(Resolver(struct {}))
	if sync.guard(&self.shared.state_mutex) {
		state := &self.shared.state
		if state.lifecycle == .Attaching {
			state.lifecycle = .Attached
		}
		attach = state.attach
		state.attach = nil
	}
	if resolver, ok := attach.?; ok {
		outbox_resolve(turn, resolver)
	}
	// A new session has the map's latest update to draw.
	if self.session != nil {
		if update, ok := worker_latest(self); ok {
			mln_engine.update_destroy(&update)
			worker_wake_for_redraw(self, turn)
		}
	}
	// The demands that came while the session attached wait for the
	// attach to complete, which the outbox delivers once this task ends,
	// so they render in a task of their own.
	worker_post(self, worker_pump)
}

// The map couldn't bind the session.
@(private)
worker_bind_failed :: proc(self: ^Worker, error: mln_style.Error, turn: ^Outbox) {
	attach: Maybe(Resolver(struct {}))
	if sync.guard(&self.shared.state_mutex) {
		state := &self.shared.state
		if state.lifecycle == .Attaching {
			state.lifecycle = .Failed
			session_state_set_failure(state, error)
		}
		attach = state.attach
		state.attach = nil
	}
	self.unbound = true
	if resolver, ok := attach.?; ok {
		outbox_resolve(turn, resolver, error)
	}
	worker_destroy_gfx(self)
	worker_post(self, worker_pump)
}

// The map published an update.
@(private = "file")
worker_on_update :: proc(self: ^Worker, turn: ^Outbox) {
	if channel, ok := &self.channel.?; ok {
		sync.atomic_store_explicit(&channel.update_scheduled.update_scheduled, false, .Seq_Cst)
	}
	worker_pump(self, turn)
	// A demand that is already queued or parked answers this update once
	// its map work lands; waking for a redraw meanwhile would disarm
	// `redraw_armed` and make a frame pacer demand a duplicate frame.
	if self.session != nil &&
	   container_queue.len(self.queue) == 0 &&
	   container_queue.len(self.parked) == 0 &&
	   worker_has_unrendered_update(self) {
		worker_wake_for_redraw(self, turn)
	}
}

// Tells the host that the map has something new to draw, unless it was
// told since its last demand, or the session has no target. When a paced
// session has an unspent refresh credit, runs the demand inline so work
// queued behind this task (such as a barrier) sees the frame.
@(private)
worker_wake_for_redraw :: proc(self: ^Worker, turn: ^Outbox) {
	action, ok := session_shared_take_redraw_action(self.shared)
	if !ok {
		return
	}
	switch taken in action {
	case Wake:
		outbox_push_wake(turn, taken, self.shared.arc.allocator)
	case Redraw_Action_Demand:
		outbox_push_wake(turn, taken.follow_up, self.shared.arc.allocator)
		worker_demand(self, taken.demand, turn)
	}
}

// The map's latest update, if any. Free it with `mln_engine.update_destroy`.
@(private, require_results)
worker_latest :: proc(self: ^Worker) -> (update: mln_engine.Update, ok: bool) {
	channel := (&self.channel.?) or_return
	return mln_engine.update_reader_latest(&channel.reader)
}

// Whether the map's latest update isn't the one that the session, which must be
// there, rendered last.
@(private, require_results)
worker_has_unrendered_update :: proc(self: ^Worker) -> bool {
	session, attached := &self.session.?
	update, ok := worker_latest(self)
	defer mln_engine.update_destroy(&update)
	return attached && ok && update.generation != session.rendered_update
}

@(private, require_results)
worker_latest_generation :: proc(self: ^Worker) -> u64 {
	channel, ok := &self.channel.?
	return mln_engine.update_reader_generation(&channel.reader) if ok else 0
}

@(private, require_results)
worker_map_animating :: proc(self: ^Worker) -> bool {
	channel, ok := &self.channel.?
	return ok && published_animating(channel.published)
}

// Passes the renderer's events on to the map. The renderer asks for an
// update when something arrives for its tiles: it takes it in now, so
// that the work it starts runs before the next frame.
@(private = "file")
worker_forward_events :: proc(self: ^Worker, _: ^Outbox) {
	if session, ok := &self.session.?; ok {
		if renderer := mln_engine.local_target_renderer(&session.local); renderer != nil {
			mln_engine.renderer_receive_tiles(renderer)
		}
	}
	worker_forward(self, mln_engine.event_queue_take(&self.events, self.shared.arc.allocator))
}

// Takes ownership of the list and of its events.
@(private)
worker_forward :: proc(self: ^Worker, events: [dynamic]mln_engine.Renderer_Event) {
	defer delete(events)
	if len(events) == 0 {
		return
	}
	// The map fails the still image that waits when it takes a resource
	// error, so a frame for that image drawn before the map says so would
	// show a failed image.
	for event in events {
		if _, ok := event.(mln_engine.Renderer_Event_Resource_Error); ok {
			self.still_failing = worker_pending_still_image(self)
			break
		}
	}
	if channel, ok := &self.channel.?; ok {
		for event in events {
			mln_engine.event_queue_push(&channel.map_events, event)
		}
	} else {
		support.destroy_all(events[:], mln_engine.renderer_event_destroy)
	}
}

// Failure and lifecycle

// Logs device loss and fails the attached session.
@(private)
worker_log_and_fail_device_lost :: proc(self: ^Worker, error: mln_style.Error, turn: ^Outbox) {
	if worker_fail(self, error, turn) {
		support.log_event(.Error, LOG_TARGET_RENDER, "The render session's device was lost", {"error", error.message})
	}
}

// Fails the attached session with `error`, ending the demands on their
// way, and lets go of its renderer and target. Returns whether it failed it.
@(private)
worker_fail :: proc(self: ^Worker, error: mln_style.Error, turn: ^Outbox) -> bool {
	pending: mln_engine.Still_Image_Id
	attached: bool
	if sync.guard(&self.shared.state_mutex) {
		state := &self.shared.state
		if self.session != nil && state.lifecycle == .Attached {
			attached = true
			state.lifecycle = .Failed
			session_state_set_failure(state, error)
			// Snapshot the request at the transition, before exposing Failed.
			pending = worker_pending_still_image(self)
		}
	}
	if !attached {
		worker_finish_rendering(self, .Target_Not_Ready, turn)
		return false
	}
	worker_finish_rendering(self, .Failed, turn)
	pending = worker_sync_still(self, pending, turn)
	if pending != 0 {
		worker_begin_still(self, pending)
	}
	worker_end_demands(self, .Failed, turn)
	if pending != 0 {
		events := make([dynamic]mln_engine.Renderer_Event, self.shared.arc.allocator)
		append(
			&events,
			mln_engine.Renderer_Event_Still_Image_Failed {
				request = pending,
				error = mln_style.error_clone(error, support.process_allocator()),
			},
		)
		worker_forward(self, events)
	}
	worker_destroy_gfx(self)
	if map_ := session_shared_map(self.shared); map_ != nil {
		mln_engine.post_effect_finish(map_shared_clear_gpu_frames(map_, self.shared.id))
		support.arc_release(map_)
	}
	worker_run_queued(self, turn)
	return true
}

// Even if detach already claimed the session, finish the demand in hand
// before the rest of the queue. Parking it again would prevent detach.
@(private = "file")
worker_finish_rendering :: proc(self: ^Worker, disposition: mln_engine.Frame_Disposition, turn: ^Outbox) {
	pending, ok := self.rendering.?
	if !ok {
		return
	}
	self.rendering = nil
	result := mln_engine.frame_result_unrendered(pending.demand.origin, disposition, worker_latest_generation(self))
	session_shared_publish(self.shared, result, turn)
	pending_demand_destroy(&pending)
}

// Lets go of the map's updates and the graphics objects, and ends the
// demands on their way.
@(private = "file")
worker_tear_down :: proc(self: ^Worker, turn: ^Outbox) {
	worker_end_demands(self, .Target_Not_Ready, turn)
	self.torn_down = true
	mln_engine.event_queue_set_waker(&self.events, nil)
	worker_forward_events(self, turn)
	if channel, ok := &self.channel.?; ok {
		map_channel_destroy(channel)
	}
	self.channel = nil
	attach: Maybe(Resolver(struct {}))
	if sync.guard(&self.shared.state_mutex) {
		attach = self.shared.state.attach
		self.shared.state.attach = nil
	}
	if resolver, ok := attach.?; ok {
		outbox_resolve(turn, resolver, mln_style.error_target_lost("the render session ended before it attached"))
	}
	worker_destroy_gfx(self)
}

// Lets go of the renderer and its target: frees them, unless the
// session keeps them until the process exits. While a view is open on
// one of the ring's frames, the target and its backend stay until the
// last view ends.
@(private = "file")
worker_destroy_gfx :: proc(self: ^Worker) {
	session, ok := self.session.?
	if !ok {
		return
	}
	self.session = nil
	keep, viewed, abandoned: bool
	if sync.guard(&self.shared.state_mutex) {
		state := &self.shared.state
		state.graphics_objects = 0
		state.views_closed = true
		state.viewed_teardown = state.views != 0 && !state.keep_graphics
		keep, viewed, abandoned = state.keep_graphics, state.viewed_teardown, state.lifecycle == .Abandoned
	}
	if keep {
		mln_engine.target_session_abandon(session, true)
	} else if viewed {
		self.viewed = mln_engine.target_session_tear_down_keeping_target(session, abandoned)
	} else if abandoned {
		mln_engine.target_session_abandon(session, false)
	} else {
		mln_engine.target_session_destroy(&session)
	}
}

// The last view of the session's frames ended: lets go of the target that a
// teardown kept for it. `worker_is_done` is true after, and the driver destroys
// the worker.
@(private)
worker_release_viewed :: proc(self: ^Worker) {
	if target, ok := &self.viewed.?; ok {
		mln_engine.local_target_destroy(target)
	}
	self.viewed = nil
	mln_engine.device_lease_revoke(&self.shared.lease)
}

// Shutdown can overtake the detach queued by a driver's own callback.
// Retire the renderer now, keeping the target until its last view ends.
// Returns whether a view still keeps it.
@(private)
worker_shut_down :: proc(self: ^Worker) -> bool {
	if !self.finished {
		worker_run(self, method_task(worker_detach, self.shared.arc.allocator))
		outbox_send(&self.outbox)
	}
	return self.viewed != nil
}

// Whether the session's worker is done with it: the session ended, and
// no view keeps its target.
@(private, require_results)
worker_is_done :: proc(self: ^Worker) -> bool {
	return self.finished && self.viewed == nil
}

// Lets go of the session on its thread. Takes ownership of `self`.
@(private)
worker_close :: proc(self: Worker, outbox: ^Outbox) {
	context.allocator = self.shared.arc.allocator
	self := self
	if !self.torn_down {
		worker_tear_down(&self, outbox)
	}
	worker_destroy(&self)
}

// Detaches the session: it lets go of its graphics objects and its map,
// and ends, without waiting for the map's thread, which a host's
// completion may hold. The map unbinds the session before it binds
// another.
@(private)
worker_detach :: proc(self: ^Worker, turn: ^Outbox) {
	worker_tear_down(self, turn)
	if map_ := session_shared_map(self.shared); map_ != nil {
		mln_engine.post_effect_finish(map_shared_unbind_session(map_, self.shared.id))
		support.arc_release(map_)
	}
	worker_finish(self, turn)
}

@(private = "file")
release_wakes :: proc(wakes: ^[3]Wake) {
	for &wake in wakes {
		support.arc_release(wake)
		wake = nil
	}
}

// Ends the session: it lets go of the map and wakes, and completes the
// detach and the releases.
@(private)
worker_finish :: proc(self: ^Worker, turn: ^Outbox) {
	// What the delivery at the end of this proc holds.
	Ending :: struct {
		// Strong; nil: none. The frame, redraw and core wakes.
		wakes:        [3]Wake,
		revoke_lease: bool,
		shared:       ^Session_Shared, // Strong.
		map_:         ^Map_Shared, // Strong; nil: none.
		waiters:      Waiters, // Owned.
	}
	ending: Ending
	if sync.guard(&self.shared.state_mutex) {
		state := &self.shared.state
		ending.waiters = session_state_take_waiters(state)
		ending.map_ = state.map_
		state.map_ = nil
		ending.wakes[0], ending.wakes[1], ending.wakes[2] = session_state_take_wakes(state, self.shared.driver)
	}
	ending.shared = support.arc_clone(self.shared)
	ending.revoke_lease = self.viewed == nil
	// Keep the session in `.Detaching` until the wakes have retired so a racing
	// release queues here instead of resolving before the wakes and the
	// caller-driven queue waker are freed, and release the map's target claim
	// only after wake retirement so `map_release` cannot resolve while wake
	// user-data release callbacks are still running.
	outbox_push(turn, support.job_make(ending, proc(ending: ^Ending) {
				release_wakes(&ending.wakes)
				shared := ending.shared
				if ending.revoke_lease {
					session_shared_clear_driver_waker(shared)
					mln_engine.device_lease_revoke(&shared.lease)
				}
				if ending.map_ != nil {
					map_shared_release_target_claim(ending.map_, shared.id)
				}
				support.arc_release(ending.map_)
				ending.map_ = nil
				extra: Waiters
				if sync.guard(&shared.state_mutex) {
					if shared.state.lifecycle == .Detaching {
						shared.state.lifecycle = .Detached
					}
					extra = session_state_take_waiters(&shared.state)
				}
				lost := target_lost()
				waiters := ending.waiters
				ending.waiters = {}
				waiters_settle(waiters, nil, lost)
				waiters_settle(extra, nil, lost)
			}, proc(ending: ^Ending) {
				release_wakes(&ending.wakes)
				support.arc_release(ending.shared)
				support.arc_release(ending.map_)
				waiters_destroy(&ending.waiters)
			}, self.shared.arc.allocator))
	self.finished = true
}
