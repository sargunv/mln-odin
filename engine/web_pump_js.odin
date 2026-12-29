package mln_engine// lint: os-token (only a browser's engine runs from an event loop)

import "base:runtime"
import "core:time"

import mln_style "mln:style"
import "mln:support"

// The module's work, run on the browser's event loop of its thread.
//
// A module has one thread, which the browser's event loop runs, so nothing of
// the module may block it. The module's queues and pools call `pump_waker` when
// they get work, which posts one message to a `MessageChannel` of the pump's
// own (web.js). Its task runs a slice: each step (`pump_add`), then the pools'
// tasks until the slice's time is spent, then each step again for what those
// tasks delivered. Work that remains, or that arrives meanwhile, posts the next
// slice. A message rather than `setTimeout`, whose delay grows once timeouts
// nest, so that the next slice comes as soon as the event loop has run what
// waits ahead of it: input, worker replies, animation frames. Work that waits
// for a time, such as a request's retry, asks for a slice then with
// `pump_wake_at`, which arms one timeout, for the earliest such time.
//
// A slice ends with the thread's temp memory reset. What the page calls
// outside a slice may use temp memory until it returns.

// How long the steps of a slice may go on for.
@(private = "file")
SLICE :: 8 * time.Millisecond
// How long after a slice's start its pools' tasks go on.
@(private = "file")
POOL_SLICE :: 4 * time.Millisecond
// How long a posted slice may go unrun before the pump takes its
// `MessageChannel` for closed by the browser, as WebKit does when its networking
// process restarts.
@(private = "file")
WATCHDOG_DELAY :: 100 * time.Millisecond

// The pump's timeouts, one of each kind. web.js knows them by these numbers.
@(private = "file")
Pump_Timer :: enum i32 {
	Wake, // For `pump_wake_at`.
	Watchdog, // While a slice is on its way.
}

foreign import mln_js_pump "mln_web"

@(private = "file", default_calling_convention = "contextless")
foreign mln_js_pump {
	// Opens the pump's channel, after closing the one it had. False where the
	// browser gives none.
	pump_channel_open :: proc() -> b32 ---
	pump_channel_close :: proc() ---
	// Posts the message that runs a slice.
	pump_channel_post :: proc() ---
	// Arms the timer, in place of the one of its kind.
	pump_timer_set :: proc(timer: Pump_Timer, milliseconds: i32) ---
	pump_timer_clear :: proc(timer: Pump_Timer) ---
}

// What a step runs in each slice, with the time by which it should end. It
// returns false once it is done, which removes it.
Pump_Step_Proc :: support.Closure(proc(env: rawptr, deadline: time.Tick) -> bool)

@(private = "file")
Pump_Entry :: struct {
	using arc: support.Arc,
	run:       Pump_Step_Proc, // Owned.
	running:   bool,
	live:      bool,
}

@(private = "file")
Pump_Pool :: struct {
	id:   u64,
	pool: Pool, // Owned.
}

@(private = "file")
Pump :: struct {
	started:          bool,
	// Whether there is a channel. Without one the module's work is left to its
	// host's frames.
	open:             bool,
	// When the posted slice must have started, or the watchdog takes the
	// channel for closed. Nil when no slice is on its way.
	pending_deadline: Maybe(time.Tick),
	running:          bool,
	stopped:          bool,
	// The time that slices spent on the pools' tasks since `pump_take_pool_time`
	// last took it.
	pool_time:        time.Duration,
	steps:            [dynamic]^Pump_Entry, // Owned; each Strong.
	pools:            [dynamic]Pump_Pool, // Owned.
	last_pool_id:     u64,
	// The earliest time that `pump_wake_at` was given since the last timeout
	// fired, for which one is armed.
	timeout:          Maybe(time.Tick),
	watchdog:         bool, // The watchdog's timer is armed.
}

// Only the module's one thread reads and writes it.
@(private = "file")
pump: Pump

// Opens the channel, the first time.
@(private = "file")
pump_start :: proc() {
	if pump.started {
		return
	}
	pump.started = true
	allocator := support.process_allocator()
	pump.steps = make([dynamic]^Pump_Entry, allocator)
	pump.pools = make([dynamic]Pump_Pool, allocator)
	pump.open = bool(pump_channel_open())
}

// `duration` for JavaScript, rounded up, so that a timeout comes once the time
// has passed.
@(private = "file")
milliseconds_ceil :: proc(duration: time.Duration) -> i32 {
	milliseconds := (max(duration, 0) + time.Millisecond - 1) / time.Millisecond
	return i32(min(i64(milliseconds), i64(max(i32))))
}

// Arms the watchdog, unless it is.
@(private = "file")
pump_arm_watchdog :: proc(delay: time.Duration) {
	if !pump.watchdog {
		pump.watchdog = true
		pump_timer_set(.Watchdog, milliseconds_ceil(delay))
	}
}

// Posts a slice, unless one is on its way.
pump_wake :: proc() {
	pump_start()
	if pump.stopped || !pump.open || pump.pending_deadline != nil {
		return
	}
	pump.pending_deadline = time.tick_add(mln_style.clock_now(nil), WATCHDOG_DELAY)
	pump_channel_post()
	pump_arm_watchdog(WATCHDOG_DELAY)
}

// Posts a slice once `deadline` has passed, for work that waits for a time, such
// as a queue's timed task or a request's retry. A step that has such work asks
// again in each slice for the earliest time it waits for, as long as it waits.
pump_wake_at :: proc(deadline: time.Tick) {
	if pump.stopped {
		return
	}
	if armed, is_armed := pump.timeout.?; is_armed && armed._nsec <= deadline._nsec {
		return
	}
	pump.timeout = deadline
	pump_timer_set(.Wake, milliseconds_ceil(time.tick_diff(mln_style.clock_now(nil), deadline)))
}

// `pump_wake`, for `queue_set_waker` and `pool_set_waker`: a new strong
// reference.
@(require_results)
pump_waker :: proc() -> ^support.Arc_Closure(proc(env: rawptr)) {
	return support.arc_closure_from_proc(proc(env: rawptr) {pump_wake()}, support.process_allocator())
}

// Runs a step in every slice of the pump, until it returns false or this is
// destroyed (`pump_step_destroy`), unless it is detached.
Pump_Step :: struct {
	entry: ^Pump_Entry, // Strong; nil once detached.
}

// Runs `step` in each slice from the next one on, and posts one. It may add or
// remove steps, but must not run a slice itself. Takes ownership of `step`,
// which is destroyed once it has returned false or its `Pump_Step` is.
@(require_results)
pump_add :: proc(step: Pump_Step_Proc) -> Pump_Step {
	pump_start()
	entry := support.arc_create(Pump_Entry{run = step, live = true}, proc(self: ^Pump_Entry) {
			support.closure_destroy(&self.run)
		}, support.process_allocator())
	append(&pump.steps, support.arc_clone(entry))
	pump_wake()
	return {entry}
}

// Leaves the step running until it returns false.
pump_step_detach :: proc(self: ^Pump_Step) {
	support.arc_release(self.entry)
	self^ = {}
}

pump_step_destroy :: proc(self: ^Pump_Step) {
	if self.entry != nil {
		self.entry.live = false
		// A slice that runs drops the steps that ended after them.
		if !pump.running {
			pump_drop_ended_steps()
		}
	}
	support.arc_release(self.entry)
	self^ = {}
}

@(private = "file")
pump_drop_ended_steps :: proc() {
	for i := 0; i < len(pump.steps); {
		if entry := pump.steps[i]; entry.live {
			i += 1
		} else {
			// Out of the list first: the step's destroy may change it.
			ordered_remove(&pump.steps, i)
			support.arc_release(entry)
			i = 0
		}
	}
}

// Runs a pool in the pump's slices until it is destroyed
// (`pump_pool_guard_destroy`).
Pump_Pool_Guard :: struct {
	id: u64, // 0: none.
}

// Runs the pool's tasks in each slice, until the guard is destroyed. Its waker
// should be `pump_waker`.
@(require_results)
pump_add_pool :: proc(pool: ^Pool) -> Pump_Pool_Guard {
	pump_start()
	pump.last_pool_id += 1
	append(&pump.pools, Pump_Pool{pump.last_pool_id, pool_clone(pool)})
	pump_wake()
	return {pump.last_pool_id}
}

pump_pool_guard_destroy :: proc(self: ^Pump_Pool_Guard) {
	for entry, i in pump.pools {
		if entry.id == self.id {
			pool := entry.pool
			ordered_remove(&pump.pools, i)
			pool_destroy(&pool)
			break
		}
	}
	self^ = {}
}

// The time that slices spent on the pools' tasks since the last call, for a
// host that reports the module's work between its frames.
pump_take_pool_time :: proc() -> time.Duration {
	taken := pump.pool_time
	pump.pool_time = 0
	return taken
}

// Runs the slice that was posted, if one was.
@(private = "file")
pump_run_slice :: proc() {
	if pump.stopped || pump.running || pump.pending_deadline == nil {
		return
	}
	pump.pending_deadline = nil
	pump.running = true
	start := mln_style.clock_now(nil)
	deadline := time.tick_add(start, SLICE)
	pump_run_steps(deadline)
	tasks := mln_style.clock_now(nil)
	more := pump_run_tasks(time.tick_add(start, POOL_SLICE))
	pump.pool_time += time.tick_diff(tasks, mln_style.clock_now(nil))
	pump_run_steps(deadline)
	pump.running = false
	if more {
		pump_wake()
	} else if pump.pending_deadline == nil && pump.watchdog {
		pump.watchdog = false
		pump_timer_clear(.Watchdog)
	}
	free_all(context.temp_allocator)
}

// Runs the pools' tasks until `deadline`. Returns whether work remains.
@(private = "file")
pump_run_tasks :: proc(deadline: time.Tick) -> (more: bool) {
	// A list of its own, as the tasks may add or drop pools.
	pools := make([]Pool, len(pump.pools), support.process_allocator())
	for &entry, i in pump.pools {
		pools[i] = pool_clone(&entry.pool)
	}
	for &pool in pools {
		more |= pool_run_until(&pool, proc(deadline: time.Tick) -> bool {
				return mln_style.clock_now(nil)._nsec >= deadline._nsec
			}, deadline)
		pool_destroy(&pool)
	}
	delete(pools, support.process_allocator())
	return more
}

@(private = "file")
pump_run_steps :: proc(deadline: time.Tick) {
	// A list of its own, as the steps may add or remove steps.
	steps := make([]^Pump_Entry, len(pump.steps), support.process_allocator())
	for entry, i in pump.steps {
		steps[i] = support.arc_clone(entry)
	}
	for entry in steps {
		if entry.live && !entry.running {
			entry.running = true
			if !entry.run.call(entry.run.env, deadline) {
				entry.live = false
			}
			entry.running = false
		}
		support.arc_release(entry)
	}
	delete(steps, support.process_allocator())
	pump_drop_ended_steps()
}

// Runs the queue's tasks in a step until the slice's `deadline`.
pump_run_queue :: proc(self: ^Queue($S), state: ^S, deadline: time.Tick) {
	queue_run_for(self, state, max(time.tick_diff(mln_style.clock_now(nil), deadline), 0))
}

// Asks the pump for a slice once the queue's earliest timed task is due.
pump_wake_for_timed :: proc(self: ^Queue($S)) {
	if deadline, ok := queue_next_deadline(self); ok {
		pump_wake_at(deadline)
	}
}

// Stops running slices, for good: for a page that gives up on a module, such as
// once another module that it works with panicked.
pump_stop :: proc() {
	pump.stopped = true
	pump.pending_deadline = nil
	pump.timeout = nil
	pump.watchdog = false
	pump.open = false
	pump_timer_clear(.Wake)
	pump_timer_clear(.Watchdog)
	pump_channel_close()
}

// The context of what the browser's event loop calls.
@(private = "file")
pump_context :: proc "contextless" () -> runtime.Context {
	return support.thread_context(support.process_allocator())
}

// The pump's message arrived.
@(export, private = "file")
mln_js_pump_message :: proc "c" () {
	context = pump_context()
	pump_run_slice()
}

// A timer of the pump fired.
@(export, private = "file")
mln_js_pump_timer :: proc "c" (timer: Pump_Timer) {
	context = pump_context()
	switch timer {
	case .Wake:
		pump.timeout = nil
		pump_wake()
	case .Watchdog:
		pump.watchdog = false
		pending, is_pending := pump.pending_deadline.?
		if pump.stopped || !is_pending {
			return
		}
		now := mln_style.clock_now(nil)
		if now._nsec < pending._nsec {
			pump_arm_watchdog(time.tick_diff(now, pending))
			return
		}
		// A slice was posted and didn't run in time: open another channel, and
		// run that slice.
		pump.open = bool(pump_channel_open())
		pump_run_slice()
	}
}

@(export, private = "file")
mln_js_pump_stop :: proc "c" () {
	context = pump_context()
	pump_stop()
}
