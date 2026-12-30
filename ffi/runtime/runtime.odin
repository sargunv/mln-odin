package mln_ffi_runtime

import "base:runtime"
import "core:container/queue"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"

import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// A runtime: a thread of its own that holds maps and core-worker render
// sessions, and the resource loading, cache and offline regions that they
// share.
//
// Every call returns at once. Commands run on the runtime's thread in the order
// they were sent, across the runtime and all its maps, and report through a
// `Reply`. `runtime_clone` gives another handle to the same runtime, and any
// thread may use one.
//
// The runtime lives until `runtime_release` or `runtime_dispose`, or until its
// last handle and its last map are destroyed. A handler or provider that holds
// a handle keeps it alive until then.
//
// Unless the runtime was released or disposed, the destroy of the last of its
// handles and maps returns once the runtime's threads have ended: its own and
// its file sources'. A worker that loads over HTTP and is stuck in a name
// lookup or a TCP connect is waited for up to a second, then left to end alone.
// The host's handlers, providers and transforms that the runtime holds are
// freed on its thread meanwhile, so they mustn't wait for the thread that
// destroys it. A destroy on a thread of the library, such as in a handler or
// callback that the library runs, doesn't wait: it leaves the runtime's threads
// to end alone.
//
// A panic in the runtime's work ends the process.
//
// Each command takes ownership of its `reply` on every path, and returns an
// error, in temp memory, when it can't be sent: the reply is then destroyed
// without running.
Runtime :: struct {
	shared: ^Runtime_Shared, // Strong.
}

// Another handle to the same runtime; free it with `runtime_destroy`.
@(require_results)
runtime_clone :: proc(self: ^Runtime) -> Runtime {
	return {shared = support.arc_clone(self.shared)}
}

// The last of the runtime's handles and maps shuts it down.
runtime_destroy :: proc(self: ^Runtime) {
	support.arc_release(self.shared)
	self^ = {}
}

// The count of the tasks that were posted into a burst and haven't begun.
// Always behind a reference.
@(private = "file")
Burst_Counter :: struct {
	using arc: support.Arc,
	count:     int, // atomic
}

// Proof that `burst_counter_count_task` counted a task.
@(private = "file")
Burst_Ticket :: struct {}

// Counts a task that is about to be posted.
@(private = "file", require_results)
burst_counter_count_task :: proc(self: ^Burst_Counter) -> Burst_Ticket {
	sync.atomic_add_explicit(&self.count, 1, .Seq_Cst)
	return {}
}

// Uncounts the task that `ticket` stands for as it begins, and returns the
// count from before.
@(private = "file")
burst_counter_redeem :: proc(self: ^Burst_Counter, ticket: Burst_Ticket) -> int {
	return sync.atomic_sub_explicit(&self.count, 1, .Seq_Cst)
}

@(private = "file")
Lifecycle :: struct {
	released:  bool,
	live_maps: int,
	shut_down: bool,
}

// `Runtime_Shared.failure`: set at most once, by the runtime's thread. Crosses
// threads.
@(private = "file")
Runtime_Shared_Failure :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	// Owned: from `arc.allocator`; nil until set.
	error:     mln_style.Error, // guarded by mutex
}

@(private = "file")
runtime_shared_failure_destroy :: proc(failure: ^Runtime_Shared_Failure) {
	mln_style.error_destroy(&failure.error, failure.arc.allocator)
}

// Keeps a copy of `err` unless an error is set. Returns whether it set it.
@(private = "file")
runtime_shared_failure_set :: proc(self: ^Runtime_Shared_Failure, err: mln_style.Error) -> bool {
	sync.guard(&self.mutex)
	if self.error != nil {
		return false
	}
	self.error = mln_style.error_clone(err, self.arc.allocator)
	return true
}

// The error in temp memory, nil while none is set.
@(private = "file", require_results)
runtime_shared_failure_get :: proc(self: ^Runtime_Shared_Failure) -> mln_style.Error {
	sync.guard(&self.mutex)
	return mln_style.error_clone(self.error, context.temp_allocator)
}

// What a runtime's handles and maps share. Always behind an Arc, whose
// `arc.allocator` is the runtime's allocator: the runtime's thread, its tasks
// and the results of its commands allocate from it, and any thread may free to
// it. Crosses threads.
@(private)
Runtime_Shared :: struct {
	using arc:        support.Arc,
	queue:            Core_Queue, // Owned.
	// The tasks that `runtime_shared_post` sent and the thread hasn't run.
	queued:           ^Burst_Counter, // Strong.
	// The runtime's thread, as `platform.thread_current_id` gives it.
	thread:           int,
	lifecycle_mutex:  sync.Mutex,
	lifecycle:        Lifecycle, // guarded by lifecycle_mutex
	// Why the runtime stopped, once a failure of its work stopped it.
	failure:          ^Runtime_Shared_Failure, // Strong.
	next_map_id:      u64, // atomic
	// Shared caches, registry, pool, and tile-worker settings for renderers
	// attached to maps of this runtime.
	renderer_factory: mln_engine.Renderer_Factory, // Owned.
	// The runtime's thread, which `runtime_shared_destroy` waits for after the
	// shutdown unless a release or disposal detached it.
	thread_end:       Maybe(mln_engine.Joined), // Owned.
}

// What a task of the runtime's thread gets. Each proc that takes a
// `support.Task(Run_Task)` takes ownership of it, and its captures' memory
// comes from the runtime's allocator, as another thread frees it. A task that
// never runs is discarded, which cancels the resolvers that it holds.
@(private)
Run_Task :: struct {
	core:   ^Runtime_Core, // Borrowed: valid until the call returns.
	outbox: ^Outbox, // Borrowed: valid until the call returns.
}

// Runs `task` on the runtime's thread, after everything sent before it, in the
// burst of the tasks queued with it.
@(private)
runtime_shared_post :: proc(self: ^Runtime_Shared, task: support.Task(Run_Task)) {
	mln_engine.post_effect_finish(runtime_shared_post_deferred(self, task))
}

// Like `runtime_shared_post`, deferring callbacks until the caller unlocks.
@(private, require_results)
runtime_shared_post_deferred :: proc(self: ^Runtime_Shared, task: support.Task(Run_Task)) -> mln_engine.Post_Effect {
	ticket := burst_counter_count_task(self.queued)
	return mln_engine.queue_post_deferred(&self.queue, running(task, ticket, self.arc.allocator))
}

// Installs a runtime-owned driver before binding, once the host has published
// the claim. If the runtime stopped, there will be no driver to receive the
// binding or cancel pending work. Takes ownership of `session`, a strong
// reference, and of `task`.
@(private, require_results)
runtime_shared_post_bind :: proc(
	self: ^Runtime_Shared,
	map_: Map_Id,
	session: ^Session_Shared,
	task: support.Task(Run_Task),
) -> mln_engine.Post_Effect {
	if session.driver == .Caller_Thread {
		post := runtime_shared_post_deferred(self, task)
		support.arc_release(session)
		return post
	}
	Captures :: struct {
		map_:    Map_Id,
		session: ^Session_Shared, // Strong.
		task:    support.Task(Run_Task), // Owned.
		ticket:  Burst_Ticket,
	}
	ticket := burst_counter_count_task(self.queued)
	return mln_engine.queue_post_deferred(
		&self.queue,
		support.task_make(Captures{map_, session, task, ticket}, proc(c_: ^Captures, core: ^Core_State) {
				sync.mutex_lock(&c_.session.claim_gate)
				sync.mutex_unlock(&c_.session.claim_gate)
				if runtime_ := core_state_live(core); runtime_ != nil {
					session := c_.session
					c_.session = nil
					runtime_core_drive(runtime_, c_.map_, session)
					task := c_.task
					c_.task = {}
					run(core, task, c_.ticket)
				} else {
					session_shared_runtime_stopped(c_.session)
				}
			}, proc(c_: ^Captures) {
				support.arc_release(c_.session)
				support.task_discard(&c_.task)
			}, self.arc.allocator),
	)
}

// What the task of `runtime_shared_remove_map` gets. The call owns `payload`.
@(private)
Remove_Map_Task :: struct($V: typeid) {
	core:    ^Runtime_Core, // Borrowed: valid until the call returns.
	outbox:  ^Outbox, // Borrowed: valid until the call returns.
	payload: V,
}

// Posts `task` to remove a closed map, decrements `live_maps`, and triggers
// shutdown if the runtime was already disposed and this was its last map. Runs
// `stopped` if the runtime already let go of its state.
//
// Both the enqueue and the decrement happen under `lifecycle_mutex` so
// `live_maps` is decremented before `task` (and its reply) can run, and map
// removal is always ordered before shutdown.
//
// Takes ownership of `value`, `task` and `stopped`. Exactly one of the two runs
// and gets `value`, or, when the runtime's queue discards the post, neither,
// and `destroy_v` destroys it (nil when `V` owns nothing).
@(private)
runtime_shared_remove_map :: proc(
	self: ^Runtime_Shared,
	value: $V,
	task: support.Task(Remove_Map_Task(V)),
	stopped: support.Task(V),
	destroy_v: proc(value: ^V),
) {
	Captures :: struct {
		value:     V, // Owned while `has_value`.
		has_value: bool,
		task:      support.Task(Remove_Map_Task(V)), // Owned.
		stopped:   support.Task(V), // Owned.
		destroy_v: proc(value: ^V),
		ticket:    Burst_Ticket,
		allocator: runtime.Allocator,
	}
	ticket := burst_counter_count_task(self.queued)
	captures := Captures{value, true, task, stopped, destroy_v, ticket, self.arc.allocator}
	removal := support.task_make(
		captures,
		proc(c_: ^Captures, core: ^Core_State) {
			if core_state_live(core) != nil {
				// Borrows the captures, which outlive the run.
				removing := support.task_make(c_, proc(c_: ^^Captures, task: Run_Task) {
						value := c_^.value
						c_^.value, c_^.has_value = {}, false
						support.task_run(&c_^.task, Remove_Map_Task(V){task.core, task.outbox, value})
					}, c_.allocator)
				run(core, removing, c_.ticket)
			} else {
				value := c_.value
				c_.value, c_.has_value = {}, false
				support.task_run(&c_.stopped, value)
			}
		},
		proc(c_: ^Captures) {
			support.task_discard(&c_.task)
			if c_.has_value && c_.destroy_v != nil {
				value := c_.value
				c_.value, c_.has_value = {}, false
				c_.destroy_v(&value)
			}
			support.task_discard(&c_.stopped)
		},
		self.arc.allocator,
	)
	shut_down: bool
	post: mln_engine.Post_Effect
	rejected: Maybe(support.Task(^Core_State))
	if sync.guard(&self.lifecycle_mutex) {
		self.lifecycle.live_maps -= 1
		shut_down = self.lifecycle.released && self.lifecycle.live_maps == 0 && !self.lifecycle.shut_down
		self.lifecycle.shut_down |= shut_down
		post, rejected = mln_engine.queue_try_post(&self.queue, removal)
	}
	if task_, ok := rejected.?; ok {
		core := Core_State(Core_State_Stopped{})
		support.task_run(&task_, &core)
	} else {
		mln_engine.post_effect_finish(post)
	}
	if shut_down {
		runtime_shared_shut_down(self, nil, nil)
	}
}

// Runs `task` on the runtime's thread, after everything sent before it, outside
// the bursts of the tasks that `runtime_shared_post` sends: it neither starts
// one nor counts in one.
@(private, require_results)
runtime_shared_post_apart :: proc(self: ^Runtime_Shared, task: support.Task(Run_Task)) -> mln_engine.Post_Effect {
	return mln_engine.queue_post_deferred(&self.queue, running(task, nil, self.arc.allocator))
}

// Posts `task` unless the runtime shut down. Then it is discarded with the
// effect, which the caller finishes after unlocking.
@(private, require_results)
runtime_shared_post_if_running :: proc(self: ^Runtime_Shared, task: support.Task(Run_Task)) -> mln_engine.Post_Effect {
	sync.guard(&self.lifecycle_mutex)
	if self.lifecycle.shut_down {
		return mln_engine.post_effect_destroy_later(task, support.task_discard, self.arc.allocator)
	}
	return runtime_shared_post_deferred(self, task)
}

// Leaves the runtime's thread to end alone, for a release or disposal, which
// don't wait for it.
@(private = "file")
runtime_shared_detach_thread :: proc(self: ^Runtime_Shared) {
	if thread, ok := &self.thread_end.?; ok {
		mln_engine.joined_detach(thread)
	}
}

@(private = "file")
runtime_shared_check_live :: proc(self: ^Runtime_Shared) -> mln_style.Error {
	if sync.guard(&self.lifecycle_mutex) {
		if self.lifecycle.released {
			return released()
		}
	}
	return runtime_shared_check_running(self)
}

// Fails once a failure of the runtime's work stopped it.
@(private)
runtime_shared_check_running :: proc(self: ^Runtime_Shared) -> mln_style.Error {
	return runtime_shared_failure_get(self.failure)
}

// Tears the runtime down on its thread, after the commands sent before. When
// `on_shutdown` is given, notifies it once the `Runtime_Core` is destroyed with
// whether core-worker views are still keeping the queue alive. Takes ownership
// of `release` and `on_shutdown`, whose receiver learns of a queue that
// discarded the shutdown as its sender goes.
@(private = "file")
runtime_shared_shut_down :: proc(
	self: ^Runtime_Shared,
	release: Maybe(Resolver(struct {})),
	on_shutdown: Maybe(support.Sender(bool)),
) {
	Captures :: struct {
		queue:       Core_Queue, // Owned.
		pool:        mln_engine.Pool, // Owned.
		release:     Maybe(Resolver(struct {})), // Owned.
		on_shutdown: Maybe(support.Sender(bool)), // Owned.
		allocator:   runtime.Allocator,
	}
	captures := Captures {
		queue       = mln_engine.queue_clone(&self.queue),
		pool        = mln_engine.pool_clone(&self.renderer_factory.pool),
		release     = release,
		on_shutdown = on_shutdown,
		allocator   = self.arc.allocator,
	}
	mln_engine.queue_post(
		&self.queue,
		support.task_make(
			captures,
			proc(c_: ^Captures, core: ^Core_State) {
				drivers: map[Session_Id]Driver_Work
				state := core^
				core^ = Core_State_Stopped{}
				if runtime_, live := state.(^Runtime_Core); live && runtime_ != nil {
					drivers = runtime_.drivers
					runtime_.drivers = nil
					ended := make([dynamic]Session_Id, context.temp_allocator)
					for id, &driver in drivers {
						if !driver_work_shut_down(&driver) {
							append(&ended, id)
						}
					}
					for id in ended {
						_, driver := delete_key(&drivers, id)
						driver_work_destroy(&driver)
					}
				}
				// Destroys the maps, the event handler and the context, which
				// shuts down the cache database and the network file source.
				core_state_destroy(&state)
				if done, ok := c_.release.?; ok {
					c_.release = nil
					mln_engine.pool_shut_down_and_wait(&c_.pool)
					resolution := resolution_make(done, {}, nil, c_.allocator)
					mln_engine.queue_post(
						&c_.queue,
						support.task_make(resolution, proc(done: ^Resolution(struct {}), _: ^Core_State) {
								resolution_run(done)
							}, resolution_destroy, c_.allocator),
					)
				}
				draining := len(drivers) > 0
				if draining {
					core^ = Core_State_Draining_Views {
						drivers = drivers,
						queue   = c_.queue,
					}
					c_.queue = {}
				} else {
					delete(drivers)
					mln_engine.queue_stop(&c_.queue)
				}
				if tx, ok := c_.on_shutdown.?; ok {
					_ = support.sender_send(tx, draining)
				}
			},
			proc(c_: ^Captures) {
				mln_engine.queue_destroy(&c_.queue)
				mln_engine.pool_destroy(&c_.pool)
				if done, ok := &c_.release.?; ok {
					resolver_destroy(done)
				}
				if tx, ok := &c_.on_shutdown.?; ok {
					support.sender_destroy(tx)
				}
			},
			self.arc.allocator,
		),
	)
}

// For the last `arc_release`: shuts the runtime down unless it has, then waits
// for its thread and its pool's workers, except on a library thread. It detaches
// the thread instead when open `Frame_View`s still keep the queue draining, so
// that destroying the runtime on the view's thread never deadlocks.
@(private = "file")
runtime_shared_destroy :: proc(self: ^Runtime_Shared) {
	// A runtime without a queue is destroyed already.
	if self.queue.inner == nil {
		return
	}
	// The last reference: nothing else locks the lifecycle.
	if !self.lifecycle.shut_down {
		if self.thread_end != nil && !mln_engine.is_library_thread() {
			tx, rx := support.channel_make(bool, nil, self.arc.allocator)
			runtime_shared_shut_down(self, nil, tx)
			draining, answered := support.receiver_recv(rx)
			support.receiver_destroy(&rx)
			if answered && draining {
				runtime_shared_detach_thread(self)
			}
		} else {
			runtime_shared_shut_down(self, nil, nil)
		}
	}
	mln_engine.queue_destroy(&self.queue)
	support.arc_release(self.queued)
	support.arc_release(self.failure)
	if thread, ok := &self.thread_end.?; ok && !mln_engine.is_library_thread() {
		if handle, attached := mln_engine.joined_take(thread); attached {
			_ = mln_engine.join_handle_join(handle)
			// A task that still runs holds the pool, so that this handle need not be
			// the last, which waits.
			mln_engine.pool_shut_down_and_wait(&self.renderer_factory.pool)
		}
	} else if ok {
		mln_engine.joined_destroy(thread)
	}
	mln_engine.renderer_factory_destroy(&self.renderer_factory)
}

when !HAS_CACHE_DATABASE {
	// The error of a call that needs the cache database, on a runtime without
	// one.
	@(private, require_results)
	runtime_no_database :: proc() -> mln_style.Error {
		return mln_style.error_unsupported(
			"mln-rs was built without its `sqlite-cache` feature, so it has no cache database",
		)
	}
}

@(private = "file", require_results)
released :: proc() -> mln_style.Error {
	return mln_style.error_invalid_state("the runtime was released")
}

// State owned by the runtime thread's `Core_Queue`.
@(private)
Core_State :: union #no_nil {
	// Owned: the box is from the core's `allocator`. The zero value, a nil
	// core, holds nothing, as `Core_State_Stopped`.
	^Runtime_Core,
	Core_State_Draining_Views,
	Core_State_Stopped,
}

// Only torn-down sessions holding targets for open `Frame_View`s remain. The
// queue stops once the last view releases its target on this thread.
@(private)
Core_State_Draining_Views :: struct {
	drivers: map[Session_Id]Driver_Work, // Owned.
	queue:   mln_engine.Queue(Core_State), // Owned.
}

@(private)
Core_State_Stopped :: struct {}

// Leaves the state stopped.
@(private = "file")
core_state_destroy :: proc(self: ^Core_State) {
	state := self^
	self^ = Core_State_Stopped{}
	switch &held in state {
	case ^Runtime_Core:
		if held != nil {
			allocator := held.allocator
			runtime_core_destroy(held)
			free(held, allocator)
		}
	case Core_State_Draining_Views:
		for _, &driver in held.drivers {
			driver_work_destroy(&driver)
		}
		delete(held.drivers)
		mln_engine.queue_destroy(&held.queue)
	case Core_State_Stopped:
	}
}

@(private = "file")
core_state_service_driver :: proc(self: ^Core_State, id: Session_Id, map_: Map_Id) {
	if draining, ok := &self.(Core_State_Draining_Views); ok {
		if driver, exists := &draining.drivers[id]; exists {
			_, _ = driver_work_service(driver)
			if driver.finished {
				_, finished := delete_key(&draining.drivers, id)
				driver_work_destroy(&finished)
			}
		}
		if len(draining.drivers) == 0 {
			mln_engine.queue_stop(&draining.queue)
			core_state_destroy(self)
		}
		return
	}
	woken := support.task_make(Ready_Session{id, map_}, proc(session: ^Ready_Session, task: Run_Task) {
		ready := task.core.ready
		sync.guard(&ready.mutex)
		_, _ = queue.push_back(&ready.sessions, session^)
	})
	run(self, woken, nil)
}

// The runtime's state, nil unless it is live. Borrowed: valid until the state
// changes.
@(private, require_results)
core_state_live :: proc(self: ^Core_State) -> ^Runtime_Core {
	runtime_, _ := self.(^Runtime_Core)
	return runtime_
}

// The work of a runtime's thread, which owns the runtime's state.
//
// The compiler doesn't resolve an alias in a type cycle, so a type that this
// one names spells it out.
@(private)
Core_Queue :: mln_engine.Queue(Core_State)

when HAS_CACHE_DATABASE {
	// Posts a database callback's result back onto `queue_` so SQLite work never
	// blocks the runtime thread. Takes ownership of `queue_` and `resolver`. The
	// result is a callback for one operation of the database, which cancels the
	// resolver when it is discarded.
	@(private, require_results)
	reply_on :: proc(queue_: Core_Queue, resolver: Resolver($T)) -> support.Task(mln_engine.Database_Result(T)) {
		Captures :: struct {
			queue:    Core_Queue, // Owned.
			resolver: Resolver(T), // Owned.
		}
		allocator := resolver.allocator if resolver.allocator.procedure != nil else context.allocator
		return support.task_make(
			Captures{queue_, resolver},
			proc(c_: ^Captures, result: mln_engine.Database_Result(T)) {
				err := mln_engine.error_from_database_error(result.err)
				allocator := c_.resolver.allocator
				resolution := resolution_make(c_.resolver, result.value, err, allocator)
				c_.resolver = {}
				mln_engine.queue_post(
					&c_.queue,
					support.task_make(resolution, proc(resolution: ^Resolution(T), _: ^Core_State) {
							resolution_run(resolution)
						}, resolution_destroy, allocator),
				)
			},
			proc(c_: ^Captures) {
				mln_engine.queue_destroy(&c_.queue)
				resolver_destroy(&c_.resolver)
			},
			allocator,
		)
	}
}

// Where a runtime's background work runs, and where its results come back.
@(private)
Background :: struct {
	pool:  mln_engine.Pool, // Owned.
	queue: Core_Queue, // Owned.
}

// Other handles to both. Free it with `background_destroy`.
@(private, require_results)
background_clone :: proc(self: ^Background) -> Background {
	return {pool = mln_engine.pool_clone(&self.pool), queue = mln_engine.queue_clone(&self.queue)}
}

@(private)
background_destroy :: proc(self: ^Background) {
	mln_engine.pool_destroy(&self.pool)
	mln_engine.queue_destroy(&self.queue)
}

// Posts `task` to the runtime thread that runs `queue_`.
@(private)
post :: proc(queue_: ^Core_Queue, task: support.Task(Run_Task)) {
	mln_engine.queue_post(queue_, running(task, nil, queue_.inner.arc.allocator))
}

// Posts `task` to the runtime thread that runs `queue_`, to run once `deadline`
// passed.
@(private, require_results)
post_at :: proc(queue_: ^Core_Queue, deadline: time.Tick, task: support.Task(Run_Task)) -> mln_engine.Timed_Task {
	return mln_engine.queue_post_at(queue_, deadline, running(task, nil, queue_.inner.arc.allocator))
}

// What the queue runs for a posted `task`, which it takes ownership of: `run`.
// Returns memory from `allocator`.
@(private = "file", require_results)
running :: proc(
	task: support.Task(Run_Task),
	ticket: Maybe(Burst_Ticket),
	allocator: runtime.Allocator,
) -> support.Task(^Core_State) {
	Captures :: struct {
		task:   support.Task(Run_Task), // Owned.
		ticket: Maybe(Burst_Ticket),
	}
	return support.task_make(Captures{task, ticket}, proc(c_: ^Captures, core: ^Core_State) {
			task := c_.task
			c_.task = {}
			run(core, task, c_.ticket)
		}, proc(c_: ^Captures) {
			support.task_discard(&c_.task)
		}, allocator)
}

// Runs `task` on the runtime's state, then delivers what it sends to the host.
// A task that comes after the runtime shut down is discarded, which cancels its
// completions. A task that `runtime_shared_post` or `runtime_shared_remove_map`
// sent runs in its burst. Takes ownership of `task`.
@(private = "file")
run :: proc(core: ^Core_State, task: support.Task(Run_Task), ticket: Maybe(Burst_Ticket)) {
	task := task
	state := core_state_live(core)
	if state == nil {
		support.task_discard(&task)
		return
	}
	outbox := Outbox {
		deliveries = state.spare_deliveries,
	}
	state.spare_deliveries = nil
	ready := state.ready
	if sync.guard(&ready.mutex) {
		ready.active = true
	}
	if ticket_, ok := ticket.?; ok {
		runtime_core_begin_burst_task(state, ticket_)
	}
	support.task_run(&task, Run_Task{state, &outbox})
	if ticket != nil {
		runtime_core_end_burst_task(state, &outbox)
	}
	// Only the drivers woken by this task run inline. Work that comes from their
	// service or callbacks takes its own turn on the queue.
	if sync.guard(&ready.mutex) {
		ready.active = false
	}
	for {
		next: Ready_Session
		if sync.guard(&ready.mutex) {
			next = queue.pop_front_safe(&ready.sessions) or_break
		}
		outbox_send(&outbox)
		runtime_core_service_driver(state, next.session_id, next.map_id, &outbox)
	}
	state.spare_deliveries = outbox_deliver(outbox)
}

// Stops the runtime after a panic in its work, a bug in the library: its state
// is destroyed, as at a shutdown, which cancels the completions of the commands
// that it held, and the commands sent from now on fail.
@(private = "file")
fail :: proc(core: ^Core_State, message: string) {
	state := core_state_live(core)
	if state == nil {
		return
	}
	core^ = Core_State_Stopped{}
	error := mln_style.error_failedf("the runtime stopped after a panic in the library: %s", message)
	support.log_event(
		.Error,
		LOG_TARGET_CRASH,
		"The runtime stopped after a panic in the library",
		{"error", support.Str(message)},
	)
	_ = runtime_shared_failure_set(state.failure, error)
	dropped := Core_State(state)
	core_state_destroy(&dropped)
}

// What a task sends to the host: event batches and results, in order. They go
// out once the task is done with the runtime's state, so host code that runs
// never finds it borrowed.
@(private)
Outbox :: struct {
	deliveries: [dynamic]support.Job, // Owned.
}

// An empty outbox. Returns memory from `allocator`; free it with
// `outbox_destroy`, or use it up with `outbox_deliver`.
@(private, require_results)
outbox_make :: proc(allocator := context.allocator) -> Outbox {
	return {deliveries = make([dynamic]support.Job, allocator)}
}

// Discards what the outbox still holds, which cancels the resolvers among it.
@(private)
outbox_destroy :: proc(self: ^Outbox) {
	deliveries := self.deliveries
	self.deliveries = nil
	for &delivery in deliveries {
		support.job_discard(&delivery)
	}
	delete(deliveries)
}

// Takes ownership of `delivery`.
@(private)
outbox_push :: proc(self: ^Outbox, delivery: support.Job) {
	append(&self.deliveries, delivery)
}

// Delivers the result, `value` or an `err` that isn't nil, to `resolver` when
// the outbox goes out. Takes ownership of `resolver` and `value`, and copies
// `err`, which may go out after temp memory was reset. A command without a
// value resolves with `outbox_resolve(&outbox, resolver, err)`.
@(private)
outbox_resolve :: proc {
	outbox_resolve_value,
	outbox_resolve_plain,
}

@(private)
outbox_resolve_plain :: proc(self: ^Outbox, resolver: Resolver(struct {}), err: mln_style.Error = nil) {
	outbox_resolve_value(self, resolver, {}, err)
}

@(private)
outbox_resolve_value :: proc(self: ^Outbox, resolver: Resolver($T), value: T, err: mln_style.Error = nil) {
	resolver := resolver
	// A success whose result is discarded runs nothing.
	if resolver_discards(&resolver) && err == nil {
		resolver_resolve_value(resolver, value)
		return
	}
	allocator := self.deliveries.allocator if self.deliveries.allocator.procedure != nil else context.allocator
	resolution := resolution_make(resolver, value, err, allocator)
	outbox_push(self, support.job_make(resolution, resolution_run, resolution_destroy, allocator))
}

// Delivers what the outbox holds, and returns its emptied buffer, which the
// caller owns. Takes ownership of `self`.
@(private)
outbox_deliver :: proc(self: Outbox) -> [dynamic]support.Job {
	self := self
	outbox_send(&self)
	return self.deliveries
}

// Delivers what the outbox holds, in order. A delivery is host code: it runs
// with nothing locked.
@(private)
outbox_send :: proc(self: ^Outbox) {
	for &delivery in self.deliveries {
		support.job_run(&delivery)
	}
	clear(&self.deliveries)
}

// A session whose driver woke, and its map.
@(private = "file")
Ready_Session :: struct {
	session_id: Session_Id,
	map_id:     Map_Id,
}

// Driver wakes from inside a runtime task, serviced before the task returns.
// Other threads post to the core queue. Crosses threads.
@(private = "file")
Ready_Drivers :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	active:    bool, // guarded by mutex
	sessions:  queue.Queue(Ready_Session), // guarded by mutex. Owned.
}

@(private = "file")
ready_drivers_destroy :: proc(self: ^Ready_Drivers) {
	queue.destroy(&self.sessions)
}

// The runtime's state, on its thread.
@(private)
Runtime_Core :: struct {
	// Drivers serviced by the runtime thread. They tear down before the maps
	// and the shared context.
	drivers:          map[Session_Id]Driver_Work, // Owned.
	ready:            ^Ready_Drivers, // Strong.
	// They are destroyed before the file sources of `context_`, which they use.
	// An entry's address is valid until a map is added or removed.
	maps:             mln_style.Sorted_Map(Map_Id, Map_Entry), // Owned.
	event_handler:    Event_Handler, // Strong; nil: none.
	// Passive engine context owning the registry, worker pool, glyph cache, font
	// face engine, file sources, cache database, and resource hooks.
	context_:         mln_engine.Context `debug:"context"`, // Owned.
	// The runtime's thread's work.
	queue:            mln_engine.Queue(Core_State), // Owned.
	// `Runtime_Shared.queued`.
	queued:           ^Burst_Counter, // Strong.
	// `Runtime_Shared.failure`.
	failure:          ^Runtime_Shared_Failure, // Strong.
	// The tasks of the burst in progress that haven't finished.
	burst_left:       int,
	// Whether the maps hold their updates back for the burst.
	holding:          bool,
	// The buffer of the outbox that the next task takes, so that each task
	// reuses the last one's.
	spare_deliveries: [dynamic]support.Job, // Owned; empty between tasks.
	// The runtime's allocator, which the state's box is from too.
	allocator:        runtime.Allocator,
}

// Destroys the drivers first, then the maps, then the context that both use.
@(private = "file")
runtime_core_destroy :: proc(self: ^Runtime_Core) {
	for _, &driver in self.drivers {
		driver_work_destroy(&driver)
	}
	delete(self.drivers)
	support.arc_release(self.ready)
	mln_style.sorted_map_destroy(&self.maps)
	support.arc_release(self.event_handler)
	mln_engine.context_destroy(&self.context_)
	mln_engine.queue_destroy(&self.queue)
	support.arc_release(self.queued)
	support.arc_release(self.failure)
	spare := Outbox {
		deliveries = self.spare_deliveries,
	}
	outbox_destroy(&spare)
	self^ = {}
}

// Takes ownership of its arguments, `failure` a strong reference. Returns memory
// from `allocator`, the runtime's; free it with `runtime_core_destroy`.
@(private = "file", require_results)
runtime_core_make :: proc(
	context_: mln_engine.Context,
	queue_: Core_Queue,
	queued: ^Burst_Counter,
	failure: ^Runtime_Shared_Failure,
	allocator := context.allocator,
) -> Runtime_Core {
	ready := support.arc_create(Ready_Drivers{}, ready_drivers_destroy, allocator)
	_ = queue.init(&ready.sessions, allocator = allocator)
	return {
		drivers = make(map[Session_Id]Driver_Work, allocator),
		ready = ready,
		maps = mln_style.sorted_map_make(
			Map_Id,
			Map_Entry,
			nil,
			proc(entry: ^Map_Entry) {map_entry_destroy(entry)},
			allocator = allocator,
		),
		context_ = context_,
		queue = queue_,
		queued = queued,
		failure = failure,
		spare_deliveries = make([dynamic]support.Job, allocator),
		allocator = allocator,
	}
}

// The runtime owns the driver until its graphics work ends, including any target
// kept alive by an open frame view. Takes ownership of `shared`, a strong
// reference.
@(private = "file")
runtime_core_drive :: proc(self: ^Runtime_Core, map_: Map_Id, shared: ^Session_Shared) {
	Captures :: struct {
		id:        Session_Id,
		map_:      Map_Id,
		ready:     ^Ready_Drivers, // Strong.
		queue:     mln_engine.Weak_Queue(Core_State), // Owned.
		thread:    int,
		allocator: runtime.Allocator,
	}
	captures := Captures {
		id        = shared.id,
		map_      = map_,
		ready     = support.arc_clone(self.ready),
		queue     = mln_engine.queue_downgrade(&self.queue),
		thread    = platform.thread_current_id(),
		allocator = self.allocator,
	}
	session_shared_set_driver_waker(shared, support.closure_create(captures, proc(env: rawptr) {
				c_ := (^Captures)(env)
				if platform.thread_current_id() == c_.thread {
					sync.guard(&c_.ready.mutex)
					if c_.ready.active {
						_, _ = queue.push_back(&c_.ready.sessions, Ready_Session{c_.id, c_.map_})
						return
					}
				}
				if queue_, ok := mln_engine.weak_queue_upgrade(&c_.queue); ok {
					woken := support.task_make(
						Ready_Session{c_.id, c_.map_},
						proc(session: ^Ready_Session, core: ^Core_State) {
							core_state_service_driver(core, session.session_id, session.map_id)
						},
						c_.allocator,
					)
					mln_engine.queue_post(&queue_, woken)
					mln_engine.queue_destroy(&queue_)
				}
			}, proc(c_: ^Captures) {
				support.arc_release(c_.ready)
				mln_engine.weak_queue_destroy(&c_.queue)
			}, self.allocator))
	// Session ids are unique in the process, so this replaces no driver.
	self.drivers[shared.id] = {
		shared = shared,
	}
}

@(private = "file")
runtime_core_service_driver :: proc(self: ^Runtime_Core, id: Session_Id, map_: Map_Id, outbox: ^Outbox) {
	if id not_in self.drivers {
		return
	}
	_, driver := delete_key(&self.drivers, id)
	Step :: struct {
		core:   ^Runtime_Core,
		map_:   Map_Id,
		outbox: ^Outbox,
	}
	step := Step{self, map_, outbox}
	_, _ = driver_work_service_with(&driver, proc(queue_: ^Session_Queue, worker: ^Worker, step: ^Step) {
			entry, ok := mln_style.sorted_map_get(&step.core.maps, step.map_)
			if ok {
				flush_flag_set(entry.flush_pending)
			}
			session_queue_run_one(queue_, worker)
			if ok && map_entry_collect_reports(entry) {
				flush(step.core, step.map_, step.outbox)
			}
			outbox_send(step.outbox)
		}, &step)
	if driver.finished {
		driver_work_destroy(&driver)
	} else {
		self.drivers[id] = driver
	}
}

// Starts a task that `runtime_shared_post` sent. The tasks that were queued when
// a burst's first one starts make up the burst, and while a burst of more than
// one runs, the maps hold their updates back, so that a render session draws
// what the whole burst changed in one frame. A task sent during a burst is in
// the next one, so a host that keeps sending holds no update back for longer
// than a burst.
@(private = "file")
runtime_core_begin_burst_task :: proc(self: ^Runtime_Core, ticket: Burst_Ticket) {
	queued := burst_counter_redeem(self.queued, ticket)
	if self.burst_left != 0 {
		return
	}
	self.burst_left = queued
	self.holding = queued > 1
	if self.holding {
		for &entry in self.maps.values {
			mln_engine.map_hold_updates(&entry.map_)
		}
	}
}

// Ends a task of the burst, and after its last, shows what the maps held back,
// and tells their sessions what ran meanwhile.
@(private = "file")
runtime_core_end_burst_task :: proc(self: ^Runtime_Core, outbox: ^Outbox) {
	self.burst_left = max(self.burst_left - 1, 0)
	if self.burst_left > 0 || !self.holding {
		return
	}
	self.holding = false
	ids := slice.clone(self.maps.keys[:], context.temp_allocator)
	for id in ids {
		if entry, ok := mln_style.sorted_map_get(&self.maps, id); ok {
			mln_engine.map_release_updates(&entry.map_)
		}
		flush(self, id, outbox)
		if entry, ok := mln_style.sorted_map_get(&self.maps, id); ok {
			report_held(entry)
		}
	}
}

// Where the runtime's background work runs, and its results come back. Free it
// with `background_destroy`.
@(private, require_results)
runtime_core_background :: proc(self: ^Runtime_Core) -> Background {
	return {
		pool = mln_engine.pool_clone(mln_engine.context_pool(&self.context_)),
		queue = mln_engine.queue_clone(&self.queue),
	}
}

// Sends `events` to the event handler. Takes ownership of the list and of its
// events, whose memory is from the list's allocator.
@(private)
runtime_core_send_events :: proc(self: ^Runtime_Core, events: [dynamic]Runtime_Event, outbox: ^Outbox) {
	events := events
	if len(events) == 0 || self.event_handler == nil {
		runtime_events_destroy(&events)
		return
	}
	Captures :: struct {
		handler: Event_Handler, // Strong.
		events:  [dynamic]Runtime_Event, // Owned.
	}
	captures := Captures{support.arc_clone(self.event_handler), events}
	outbox_push(outbox, support.job_make(captures, proc(c_: ^Captures) {
				c_.handler.closure.call(c_.handler.closure.env, c_.events[:])
			}, proc(c_: ^Captures) {
				support.arc_release(c_.handler)
				runtime_events_destroy(&c_.events)
			}, self.allocator))
}

// The events' memory is from the list's allocator.
@(private = "file")
runtime_events_destroy :: proc(events: ^[dynamic]Runtime_Event) {
	support.destroy_all(events[:], runtime_event_destroy, events.allocator)
	delete(events^)
	events^ = nil
}

// Starts a runtime and its thread, with the built-in registrations.
//
// Fails with `mln_style.Error_Kind.Invalid_Argument` when the cache database
// file can't be opened or created, or `user_agent` isn't a valid HTTP
// `User-Agent` header value.
//
// Copies what it keeps of `options`. Returns memory from `allocator`, the
// runtime's allocator: its threads also use it, and the runtime's own thread
// frees to it after the last handle is gone when the runtime was released or
// disposed, when an open `Frame_View` keeps a target of it, and when the handle
// was destroyed on a thread of the library. Free the handle with
// `runtime_destroy`.
runtime_make :: proc(
	options: ^mln_engine.Context_Options,
	allocator := context.allocator,
) -> (
	runtime_: Runtime,
	err: mln_style.Error,
) {
	return runtime_with_registry(options, mln_builtins.registry(), allocator)
}

// Starts a runtime and its thread, whose maps parse their styles against
// `registry`, and whose renderers and tile workers use it.
//
// Fails as `runtime_make` does, and allocates as it does. Takes ownership of
// `registry`, a strong reference, on every path.
runtime_with_registry :: proc(
	options: ^mln_engine.Context_Options,
	registry: ^mln_engine.Registry,
	allocator := context.allocator,
) -> (
	runtime_: Runtime,
	err: mln_style.Error,
) {
	context_ := mln_engine.context_with_registry(options, registry, allocator) or_return
	return runtime_from_context(context_, allocator)
}

// Takes ownership of `context_` on every path.
@(private = "file")
runtime_from_context :: proc(
	context_: mln_engine.Context,
	allocator := context.allocator,
) -> (
	runtime_: Runtime,
	err: mln_style.Error,
) {
	// The first map that uses the system's fonts waits until their matcher
	// loads. Loading it from the runtime's start lets that overlap whatever the
	// host does before it creates the map.
	when FEATURE_SYSTEM_FONTS {
		mln_engine.prefetch()
	}
	context_ := context_
	queued := support.arc_create(Burst_Counter{}, allocator)
	failure := support.arc_create(Runtime_Shared_Failure{}, runtime_shared_failure_destroy, allocator)
	queue_ := mln_engine.queue_make(Core_State, allocator)
	renderer_factory := mln_engine.context_renderer_factory(&context_, mln_engine.Local_Glyphs{})
	// A panic in a task of the runtime's maps or their sessions stops the runtime,
	// as one on its thread does.
	Failing :: struct {
		queue:     mln_engine.Weak_Queue(Core_State), // Owned.
		allocator: runtime.Allocator,
	}
	Message :: struct {
		text:      string, // Owned: from `allocator`.
		allocator: runtime.Allocator,
	}
	failing := Failing{mln_engine.queue_downgrade(&queue_), allocator}
	mln_engine.pool_set_panic_handler(
		&renderer_factory.pool,
		support.arc_closure_create(failing, proc(env: rawptr, message: string) {
				failing := (^Failing)(env)
				if queue_, ok := mln_engine.weak_queue_upgrade(&failing.queue); ok {
					message := Message{strings.clone(message, failing.allocator), failing.allocator}
					mln_engine.queue_post(
						&queue_,
						support.task_make(message, proc(message: ^Message, core: ^Core_State) {
								fail(core, message.text)
							}, proc(message: ^Message) {
								delete(message.text, message.allocator)
							}, failing.allocator),
					)
					mln_engine.queue_destroy(&queue_)
				}
			}, proc(env: ^Failing) {
				mln_engine.weak_queue_destroy(&env.queue)
			}, allocator),
	)
	thread_, thread_end, start_err := runtime_start(
		context_,
		mln_engine.queue_clone(&queue_),
		support.arc_clone(queued),
		support.arc_clone(failure),
		allocator,
	)
	if start_err != nil {
		mln_engine.renderer_factory_destroy(&renderer_factory)
		mln_engine.queue_destroy(&queue_)
		support.arc_release(failure)
		support.arc_release(queued)
		return {}, start_err
	}
	shared := Runtime_Shared {
		queue            = queue_,
		queued           = queued,
		thread           = thread_,
		failure          = failure,
		next_map_id      = 1,
		renderer_factory = renderer_factory,
		thread_end       = thread_end,
	}
	return {shared = support.arc_create(shared, runtime_shared_destroy, allocator)}, nil
}

// Builds the runtime's state on a thread of its own, which owns it and runs
// `queue_` until the runtime shuts down.
//
// Takes ownership of its arguments, `failure` a strong reference, on every path.
// `thread_` is the thread's id, as `platform.thread_current_id` gives it there. The
// caller owns `thread_end`.
@(private = "file")
runtime_start :: proc(
	context_: mln_engine.Context,
	queue_: Core_Queue,
	queued: ^Burst_Counter,
	failure: ^Runtime_Shared_Failure,
	allocator := context.allocator,
) -> (
	thread_: int,
	thread_end: Maybe(mln_engine.Joined),
	err: mln_style.Error,
) {
	Captures :: struct {
		context_:  mln_engine.Context, // Owned.
		queue:     Core_Queue, // Owned.
		queued:    ^Burst_Counter, // Strong.
		failure:   ^Runtime_Shared_Failure, // Strong.
		allocator: runtime.Allocator,
	}
	captures := Captures{context_, queue_, queued, failure, allocator}
	work := support.job_make(
		captures,
		proc(c_: ^Captures) {
			// A renderer forgotten with its graphics can keep a pool handle, so stop
			// the workers when the runtime thread exits.
			stop_pool := mln_engine.pool_clone(mln_engine.context_pool(&c_.context_))
			defer {
				mln_engine.pool_shut_down(&stop_pool)
				mln_engine.pool_destroy(&stop_pool)
			}
			core := new(Runtime_Core, c_.allocator)
			core^ = runtime_core_make(
				c_.context_,
				mln_engine.queue_clone(&c_.queue),
				c_.queued,
				c_.failure,
				c_.allocator,
			)
			c_.context_, c_.queued, c_.failure = {}, {}, nil
			state: Core_State = core
			mln_engine.queue_run_until_closed(&c_.queue, &state)
			core_state_destroy(&state)
		},
		proc(c_: ^Captures) {
			mln_engine.context_destroy(&c_.context_)
			mln_engine.queue_destroy(&c_.queue)
			support.arc_release(c_.queued)
			support.arc_release(c_.failure)
		},
		allocator,
	)
	// Its maps' frames, and the core worker's renders, are made here.
	thread, errno := mln_engine.spawn_with_priority("Runtime", .Display, work, allocator)
	if errno != platform.NO_ERROR {
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, "can't start the runtime's thread: ")
		support.write_rust_os_error(&message, i32(errno))
		return 0, nil, mln_style.error_failed(strings.to_string(message))
	}
	thread_ = mln_engine.join_handle_thread_id(&thread)
	// The thread ends by itself once the runtime shuts down.
	return thread_, mln_engine.joined_make(thread), nil
}

// What the runtime's maps parse against, their renderers draw and their tile
// workers lay out. Borrowed: valid while the runtime lives; a keeper retains it.
@(require_results)
runtime_registry :: proc(self: ^Runtime) -> ^mln_engine.Registry {
	return self.shared.renderer_factory.registry
}

// What the command of `runtime_command` gets. The call owns `resolver`.
@(private = "file")
Runtime_Command_Task :: struct($T: typeid) {
	core:     ^Runtime_Core, // Borrowed: valid until the call returns.
	outbox:   ^Outbox, // Borrowed: valid until the call returns.
	resolver: Resolver(T),
}

// Sends a command to the runtime's thread. Takes ownership of `command`.
// `destroy_t` destroys a result that nobody takes (nil when `T` owns nothing),
// as in `reply_into_resolver`.
@(private = "file")
runtime_command :: proc(
	self: ^Runtime,
	reply: Reply($T),
	command: support.Task(Runtime_Command_Task(T)),
	destroy_t: proc(value: ^T),
) -> mln_style.Error {
	reply, command := reply, command
	if err := runtime_shared_check_live(self.shared); err != nil {
		support.task_discard(&command)
		return reply_refuse(reply, err)
	}
	Captures :: struct {
		command:  support.Task(Runtime_Command_Task(T)), // Owned.
		resolver: Resolver(T), // Owned.
	}
	allocator := self.shared.arc.allocator
	resolver := reply_into_resolver(reply, destroy_t, allocator)
	runtime_shared_post(
		self.shared,
		support.task_make(Captures{command, resolver}, proc(c_: ^Captures, task: Run_Task) {
				resolver := c_.resolver
				c_.resolver = {}
				support.task_run(&c_.command, Runtime_Command_Task(T){task.core, task.outbox, resolver})
			}, proc(c_: ^Captures) {
				support.task_discard(&c_.command)
				resolver_destroy(&c_.resolver)
			}, allocator),
	)
	return nil
}

// What a `runtime_apply` task gets, and where it writes its result.
@(private)
Runtime_Apply_Call :: struct($T: typeid) {
	core:  ^Runtime_Core, // Borrowed: valid until the call returns.
	// The result, which the task writes: `value`, from the runtime's allocator,
	// or an `err` in temp memory.
	value: T,
	err:   mln_style.Error, // nil: success.
}

// Sends a command that runs on the runtime's state and completes at once. Takes
// ownership of `apply`. `destroy_t` is `reply_into_resolver`'s.
@(private)
runtime_apply :: proc(
	self: ^Runtime,
	reply: Reply($T),
	apply: support.Task(^Runtime_Apply_Call(T)),
	destroy_t: proc(value: ^T),
) -> mln_style.Error {
	Apply :: support.Task(^Runtime_Apply_Call(T))
	command := support.task_make(apply, proc(apply: ^Apply, command: Runtime_Command_Task(T)) {
			result := Runtime_Apply_Call(T) {
				core = command.core,
			}
			support.task_run(apply, &result)
			outbox_resolve(command.outbox, command.resolver, result.value, result.err)
		}, support.task_discard, self.shared.arc.allocator)
	return runtime_command(self, reply, command, destroy_t)
}

// Creates a map on the runtime.
//
// The map's handle is ready at once, and the commands sent to it wait for the
// map to be built. The creation reply runs before the event handler sees any
// events from this map. If building fails, `reply` reports why and those
// commands fail with `mln_style.Error_Kind.Invalid_State`.
//
// Fails with `mln_style.Error_Kind.Invalid_Argument` for an empty size or a
// pixel ratio that isn't finite and positive.
//
// Takes ownership of `options`, whose strings come from `allocator`, on every
// path. Free the handle with `map_destroy`.
runtime_create_map :: proc(
	self: ^Runtime,
	options: Map_Options,
	reply: Reply(Applied),
	allocator := context.allocator,
) -> (
	map_: Map,
	err: mln_style.Error,
) {
	creation := runtime_begin_create_map(self, options, reply, allocator) or_return
	defer map_creation_destroy(&creation)
	map_ = map_clone(&creation.map_)
	map_creation_post(&creation)
	return map_, nil
}

// Checks the options of `runtime_begin_create_map`, and counts the map that it
// is about to make among the live ones.
@(private = "file")
runtime_reserve_map :: proc(self: ^Runtime, options: ^Map_Options) -> mln_style.Error {
	if mln_style.size_is_empty(options.map_.size) {
		return mln_style.error_invalid_argument("the map's size must not be empty")
	}
	_ = mln_engine.validate_scale_factor(options.map_.scale_factor) or_return
	runtime_shared_check_running(self.shared) or_return
	sync.guard(&self.shared.lifecycle_mutex)
	if self.shared.lifecycle.released {
		return released()
	}
	self.shared.lifecycle.live_maps += 1
	return nil
}

// A map that `runtime_begin_create_map` made and whose creation isn't posted
// yet. Post it with `map_creation_post`, and free it with
// `map_creation_destroy`, which cancels a creation that wasn't posted.
Map_Creation :: struct {
	map_:      Map, // Owned: the map's handle, to clone.
	options:   Map_Options, // Owned, from `allocator`; zero once posted.
	allocator: runtime.Allocator,
	published: ^Published, // Strong; nil once posted.
	reply:     Reply(Applied), // Owned; zero once posted.
}

// Begins what `runtime_create_map` does, without posting the creation to the
// runtime's thread.
//
// Use this when the caller must publish the handle (for example, in an FFI
// handle table and out-parameter) before `reply` or creation events can observe
// it. A creation that is cancelled destroys `reply` without running it.
//
// Takes ownership of `options`, whose strings come from `allocator`, and
// `reply` on every path.
runtime_begin_create_map :: proc(
	self: ^Runtime,
	options: Map_Options,
	reply: Reply(Applied),
	allocator := context.allocator,
) -> (
	creation: Map_Creation,
	err: mln_style.Error,
) {
	options := options
	if err = runtime_reserve_map(self, &options); err != nil {
		mln_engine.map_options_destroy(&options.map_, allocator)
		return {}, reply_refuse(reply, err)
	}
	runtime_allocator := self.shared.arc.allocator
	id := Map_Id(sync.atomic_add_explicit(&self.shared.next_map_id, 1, .Relaxed))
	published := support.arc_create(
		Published{event_mask = options.event_mask, contents_allocator = runtime_allocator},
		published_destroy,
		runtime_allocator,
	)
	// The caller may keep a handle of a creation that it cancels. Retire it
	// through the same once-only removal that returns the reservation when the
	// last handle is destroyed.
	map_ := map_make(
		map_shared_make(id, support.arc_clone(self.shared), &options, support.arc_clone(published), runtime_allocator),
		runtime_allocator,
	)
	return {map_ = map_, options = options, allocator = allocator, published = published, reply = reply}, nil
}

// Posts the creation to the runtime's thread, once.
map_creation_post :: proc(self: ^Map_Creation) {
	Captures :: struct {
		id:        Map_Id,
		options:   Map_Options, // Owned: from `allocator`.
		allocator: runtime.Allocator,
		published: ^Published, // Strong.
		resolver:  Resolver(Applied), // Owned.
	}
	shared := self.map_.handle.shared
	allocator := shared.arc.allocator
	captures := Captures {
		id        = shared.id,
		options   = self.options,
		allocator = self.allocator,
		published = self.published,
		resolver  = reply_into_resolver(self.reply, nil, allocator),
	}
	self.options, self.published, self.reply = {}, nil, {}
	runtime_shared_post(shared.runtime, support.task_make(captures, proc(c_: ^Captures, task: Run_Task) {
				published, resolver := c_.published, c_.resolver
				c_.published, c_.resolver = nil, {}
				create(task.core, c_.id, &c_.options, published, resolver, task.outbox)
			}, proc(c_: ^Captures) {
				mln_engine.map_options_destroy(&c_.options.map_, c_.allocator)
				support.arc_release(c_.published)
				resolver_destroy(&c_.resolver)
			}, allocator))
}

// Disposes the map of a creation that wasn't posted, then releases the handle.
map_creation_destroy :: proc(self: ^Map_Creation) {
	if self.map_.handle == nil {
		return
	}
	if self.published != nil {
		_ = map_dispose(&self.map_, reply_ignore(struct {}))
		support.arc_release(self.published)
		mln_engine.map_options_destroy(&self.options.map_, self.allocator)
		reply_destroy(&self.reply)
	}
	map_destroy(&self.map_)
	self^ = {}
}

// Releases a handler that was replaced: host code may run as it goes, so it
// goes out with the outbox. Takes ownership of `previous` (nil: none).
@(private = "file", require_results)
event_handler_destroy_job :: proc(previous: Event_Handler, allocator: runtime.Allocator) -> support.Job {
	destroy :: proc(previous: ^Event_Handler) {
		support.arc_release(previous^)
		previous^ = nil
	}
	return support.job_make(previous, destroy, destroy, allocator)
}

// Sends the events of the runtime and its maps to `handler`, in batches on the
// runtime's thread. It replaces the handler before. Takes ownership of
// `handler`, a strong reference that isn't nil.
runtime_set_event_handler :: proc(self: ^Runtime, handler: Event_Handler, reply: Reply(struct {})) -> mln_style.Error {
	command := support.task_make(handler, proc(handler: ^Event_Handler, command: Runtime_Command_Task(struct {})) {
			previous := command.core.event_handler
			command.core.event_handler = handler^
			handler^ = nil
			outbox_push(command.outbox, event_handler_destroy_job(previous, command.core.allocator))
			outbox_resolve(command.outbox, command.resolver)
		}, proc(handler: ^Event_Handler) {support.arc_release(handler^)}, self.shared.arc.allocator)
	return runtime_command(self, reply, command, nil)
}

// Stops sending events to a handler.
runtime_clear_event_handler :: proc(self: ^Runtime, reply: Reply(struct {})) -> mln_style.Error {
	command := support.task_from_proc(proc(command: Runtime_Command_Task(struct {})) {
		previous := command.core.event_handler
		command.core.event_handler = nil
		outbox_push(command.outbox, event_handler_destroy_job(previous, command.core.allocator))
		outbox_resolve(command.outbox, command.resolver)
	})
	return runtime_command(self, reply, command, nil)
}

// Serves the runtime's network requests that `provider` serves through it, and
// the rest as usual. It replaces the provider before. Takes ownership of
// `provider`, a box that its vtable's `destroy` frees.
runtime_set_resource_provider :: proc(
	self: ^Runtime,
	provider: ^mln_engine.Resource_Provider,
	reply: Reply(struct {}),
) -> mln_style.Error {
	apply := support.task_make(
		provider,
		proc(provider: ^^mln_engine.Resource_Provider, call: ^Runtime_Apply_Call(struct {})) {
			taken := provider^
			provider^ = nil
			mln_engine.context_set_resource_provider(&call.core.context_, taken)
		},
		proc(provider: ^^mln_engine.Resource_Provider) {mln_engine.resource_provider_destroy(provider^)},
		self.shared.arc.allocator,
	)
	return runtime_apply(self, reply, apply, nil)
}

// Removes the resource provider, so the library loads every request itself.
runtime_clear_resource_provider :: proc(self: ^Runtime, reply: Reply(struct {})) -> mln_style.Error {
	apply := support.task_from_proc(proc(call: ^Runtime_Apply_Call(struct {})) {
		mln_engine.context_clear_resource_provider(&call.core.context_)
	})
	return runtime_apply(self, reply, apply, nil)
}

// Changes the runtime's network requests before they go out: `transform` gets
// the resource's kind and URL, and answers through the callback, now or later
// and on any thread, with the URL to load instead and the HTTP headers to add,
// or the error to fail the request with. It runs before every attempt of a
// request, a retry or a revalidation too, with the URL as requested. It replaces
// the transform before.
//
// Header names that the library manages, such as `Range` or `Host`, are dropped,
// and a later value of a name replaces an earlier one. `Accept` and `User-Agent`
// replace the defaults the library sends. A redirect to another origin drops the
// headers.
//
// Takes ownership of `transform`, whose call owns `finished` and borrows `url`.
runtime_set_resource_transform :: proc(
	self: ^Runtime,
	transform: support.Closure(
		proc(env: rawptr, kind: mln_engine.Kind, url: string, finished: mln_engine.Finished_Callback),
	),
	reply: Reply(struct {}),
) -> mln_style.Error {
	Transform :: support.Closure(
		proc(env: rawptr, kind: mln_engine.Kind, url: string, finished: mln_engine.Finished_Callback),
	)
	apply := support.task_make(transform, proc(transform: ^Transform, call: ^Runtime_Apply_Call(struct {})) {
			taken := transform^
			transform^ = {}
			mln_engine.context_set_resource_transform(&call.core.context_, taken)
		}, support.closure_destroy, self.shared.arc.allocator)
	return runtime_apply(self, reply, apply, nil)
}

// Stops changing network requests.
runtime_clear_resource_transform :: proc(self: ^Runtime, reply: Reply(struct {})) -> mln_style.Error {
	apply := support.task_from_proc(proc(call: ^Runtime_Apply_Call(struct {})) {
		mln_engine.context_clear_resource_transform(&call.core.context_)
	})
	return runtime_apply(self, reply, apply, nil)
}

// Runs a maintenance action on the cache database or in-memory ambient cache.
//
// Fails with `mln_style.Error_Kind.Unsupported` when there is no ambient cache:
// with neither `sqlite-cache` nor `memory-cache`.
runtime_run_cache_database_operation :: proc(
	self: ^Runtime,
	operation: mln_engine.Cache_Database_Operation,
	reply: Reply(struct {}),
) -> mln_style.Error {
	when HAS_CACHE_DATABASE {
		command := support.task_make(
			operation,
			proc(operation: ^mln_engine.Cache_Database_Operation, command: Runtime_Command_Task(struct {})) {
				core := command.core
				database := mln_engine.context_cache_database(&core.context_)
				reply := reply_on(mln_engine.queue_clone(&core.queue), command.resolver)
				mln_engine.database_file_source_maintain(database, operation^, reply)
			},
			self.shared.arc.allocator,
		)
		return runtime_command(self, reply, command, nil)
	} else when HAS_MEMORY_CACHE {
		apply := support.task_make(
			operation,
			proc(operation: ^mln_engine.Cache_Database_Operation, call: ^Runtime_Apply_Call(struct {})) {
				call.err = mln_engine.context_run_cache_database_operation(&call.core.context_, operation^)
			},
			self.shared.arc.allocator,
		)
		return runtime_apply(self, reply, apply, nil)
	} else {
		return reply_refuse(reply, runtime_no_database())
	}
}

// Limits the ambient cache to `size` bytes. Offline regions don't count toward
// it.
//
// Fails with `mln_style.Error_Kind.Unsupported` when there is no ambient cache:
// with neither `sqlite-cache` nor `memory-cache`.
runtime_set_maximum_ambient_cache_size :: proc(self: ^Runtime, size: u64, reply: Reply(struct {})) -> mln_style.Error {
	when HAS_CACHE_DATABASE {
		command := support.task_make(size, proc(size: ^u64, command: Runtime_Command_Task(struct {})) {
				core := command.core
				mln_engine.database_file_source_set_maximum_ambient_cache_size(
					mln_engine.context_cache_database(&core.context_),
					size^,
					reply_on(mln_engine.queue_clone(&core.queue), command.resolver),
				)
			}, self.shared.arc.allocator)
		return runtime_command(self, reply, command, nil)
	} else when HAS_MEMORY_CACHE {
		apply := support.task_make(size, proc(size: ^u64, call: ^Runtime_Apply_Call(struct {})) {
				call.err = mln_engine.context_set_maximum_ambient_cache_size(&call.core.context_, size^)
			}, self.shared.arc.allocator)
		return runtime_apply(self, reply, apply, nil)
	} else {
		return reply_refuse(reply, runtime_no_database())
	}
}

// The offline regions in the runtime's cache database. Borrows `self`, which
// must stay in place while the result is used.
@(require_results)
runtime_offline :: proc(self: ^Runtime) -> Offline {
	return {runtime = self}
}

when HAS_CACHE_DATABASE {
	// What the command of `runtime_offline_command` gets. The call owns `resolver`.
	@(private)
	Offline_Command_Task :: struct($T: typeid) {
		database: ^mln_engine.Database_File_Source, // Borrowed: valid until the call returns.
		core:     ^Runtime_Core, // Borrowed: valid until the call returns.
		resolver: Resolver(T),
	}

	// Submits an asynchronous offline-database operation on the runtime's cache
	// database without blocking the runtime thread. Takes ownership of `command`.
	// `destroy_t` is `reply_into_resolver`'s.
	@(private)
	runtime_offline_command :: proc(
		self: ^Runtime,
		reply: Reply($T),
		command: support.Task(Offline_Command_Task(T)),
		destroy_t: proc(value: ^T),
	) -> mln_style.Error {
		Command :: support.Task(Offline_Command_Task(T))
		submit := support.task_make(command, proc(submit: ^Command, command: Runtime_Command_Task(T)) {
				core := command.core
				database := mln_engine.context_cache_database(&core.context_)
				support.task_run(submit, Offline_Command_Task(T){database, core, command.resolver})
			}, support.task_discard, self.shared.arc.allocator)
		return runtime_command(self, reply, submit, destroy_t)
	}
}

// Shuts the runtime down. `reply` reports when its thread has let go of its
// maps' resources, its file sources, and its worker pool (joining those threads,
// subject to the 1-second cap on stuck HTTP lookups/connects). Only the
// runtime's own thread still returns after delivering the reply.
//
// Fails with `mln_style.Error_Kind.Invalid_State` while the runtime has maps
// that aren't released, or when the runtime was released already. Every call on
// the runtime fails the same way after.
runtime_release :: proc(self: ^Runtime, reply: Reply(struct {})) -> mln_style.Error {
	refused: mln_style.Error
	if sync.guard(&self.shared.lifecycle_mutex) {
		lifecycle := &self.shared.lifecycle
		if lifecycle.released {
			refused = released()
		} else if lifecycle.live_maps > 0 {
			refused = mln_style.error_invalid_state("release the runtime's maps first")
		} else {
			lifecycle.released = true
			lifecycle.shut_down = true
		}
	}
	if refused != nil {
		return reply_refuse(reply, refused)
	}
	runtime_shared_detach_thread(self.shared)
	runtime_shared_shut_down(self.shared, reply_into_resolver(reply, nil, self.shared.arc.allocator), nil)
	return nil
}

// Releases the runtime whatever its state, without waiting: it shuts down once
// its last map is released, and nothing waits for its thread to end. Every call
// on the runtime fails with `mln_style.Error_Kind.Invalid_State` after.
runtime_dispose :: proc(self: ^Runtime) -> mln_style.Error {
	shut_down: bool
	if sync.guard(&self.shared.lifecycle_mutex) {
		lifecycle := &self.shared.lifecycle
		if lifecycle.released {
			return released()
		}
		lifecycle.released = true
		shut_down = lifecycle.live_maps == 0
		lifecycle.shut_down |= shut_down
	}
	runtime_shared_detach_thread(self.shared)
	if shut_down {
		runtime_shared_shut_down(self.shared, nil, nil)
	}
	return nil
}
