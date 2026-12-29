package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// Whether the network is reachable, controlled manually or driven by the
// operating system's network reachability monitor.

// derive(Debug)
Status :: enum u8 {
	Online,
	Offline,
}

// How `Network_Controller` decides whether the library may use the network.
// derive(Debug)
Network_Mode :: enum u8 {
	// Follows operating-system network reachability while at least one
	// consumer is active; assumes online if the platform cannot monitor it.
	Automatic,
	// Permits network requests regardless of operating-system reachability.
	Online,
	// Disables network requests regardless of operating-system reachability.
	Offline,
}

// What an observer runs when the network becomes reachable again.
//
// Crosses threads.
@(private = "file")
Observer :: ^support.Arc_Closure(proc(env: rawptr))

// The network's reachability, which the host or OS monitor sets and the
// online file sources that share it follow: while it's offline, their
// requests fail with a connection error without a transfer, and when it comes
// back online or the path changes, requests that failed for want of a
// connection retry at once.
//
// It starts online. Two statuses are equal only when they are the same one.
//
// Always behind an Arc: `support.arc_create(network_status_make(),
// network_status_destroy)`. Crosses threads.
Network_Status :: struct {
	using arc: support.Arc,
	online:    bool, // atomic
	mutex:     sync.Mutex,
	observers: mln_style.Sorted_Map(u64, Observer), // guarded by mutex; Owned, each value Strong.
	next_id:   u64, // atomic
}

// Writes `NetworkStatus { status: Online, .. }`.
network_status_debug_format :: proc(b: ^strings.Builder, self: ^Network_Status) {
	strings.write_string(b, "NetworkStatus { status: ")
	strings.write_string(b, status_debug_names[network_status_get(self)])
	strings.write_string(b, ", .. }")
}

// Whether `a` and `b` are the same status.
@(require_results)
network_status_equal :: proc(a, b: ^Network_Status) -> bool {
	return a == b
}

// A status that is online. Its observers' map is from `allocator`; free it
// with `network_status_destroy`.
@(require_results)
network_status_make :: proc(allocator := context.allocator) -> Network_Status {
	return {
		online = true,
		observers = mln_style.sorted_map_make(
			u64,
			Observer,
			nil,
			proc(observer: ^Observer) {support.arc_release(observer^)},
			nil,
			allocator,
		),
		next_id = 1,
	}
}

// Releases the observers and frees their map.
network_status_destroy :: proc(self: ^Network_Status) {
	mln_style.sorted_map_destroy(&self.observers)
}

@(require_results)
network_status_get :: proc(self: ^Network_Status) -> Status {
	return .Online if sync.atomic_load_explicit(&self.online, .Seq_Cst) else .Offline
}

// Sets the status. Going from offline to online tells the observers that the
// network is reachable again.
network_status_set :: proc(self: ^Network_Status, status: Status) {
	if status == .Offline {
		sync.atomic_store_explicit(&self.online, false, .Seq_Cst)
	} else if !sync.atomic_exchange_explicit(&self.online, true, .Seq_Cst) {
		network_status_reachable(self)
	}
}

// Runs `observer` each time the network becomes reachable, on the thread that
// reports it, until the returned subscription is destroyed.
//
// Takes ownership of `observer`, a strong reference
// (`support.arc_closure_create`).
@(private)
network_status_subscribe :: proc(
	self: ^Network_Status,
	observer: ^support.Arc_Closure(proc(env: rawptr)),
) -> Subscription {
	id := sync.atomic_add_explicit(&self.next_id, 1, .Relaxed)
	{
		sync.mutex_guard(&self.mutex)
		// The ids are unique, so this replaces no observer.
		_, _ = mln_style.sorted_map_insert(&self.observers, id, observer)
	}
	return {status = support.arc_downgrade(self), id = id}
}

// Tells the observers that the network is reachable, unless the status is
// offline.
network_status_reachable :: proc(self: ^Network_Status) {
	if !sync.atomic_load_explicit(&self.online, .Seq_Cst) {
		return
	}
	// Not under the lock, so that an observer may subscribe or destroy a
	// subscription.
	observers: []Observer
	{
		sync.mutex_guard(&self.mutex)
		observers = slice.clone(mln_style.sorted_map_values(&self.observers), context.temp_allocator)
		for observer in observers {
			support.arc_retain(observer)
		}
	}
	for observer in observers {
		observer.closure.call(observer.closure.env)
		support.arc_release(observer)
	}
}

// An observer of a `Network_Status`, which stops observing when this is
// destroyed.
@(private)
Subscription :: struct {
	status: support.Weak(Network_Status), // Weak.
	id:     u64,
}

// Removes the observer, if the status is still alive, and releases it outside
// the status's lock.
@(private)
network_status_subscription_destroy :: proc(self: ^Subscription) {
	if status := support.weak_upgrade(self.status); status != nil {
		observer: Observer
		{
			sync.mutex_guard(&status.mutex)
			observer, _ = mln_style.sorted_map_remove(&status.observers, self.id)
		}
		support.arc_release(observer)
		support.arc_release(status)
	}
	support.weak_release(&self.status)
	self^ = {}
}

// Starts a platform monitor that reports to `callback`, of which it takes
// ownership, or returns nil. The monitor is from `allocator`.
//
// Crosses threads.
@(private)
Start_Monitor_Fn :: support.Closure(
	proc(env: rawptr, callback: Monitor_Callback, allocator: runtime.Allocator) -> ^Platform_Monitor,
)

// How long the OS monitor keeps running after its last consumer lets go, so
// that a consumer that comes back soon reuses it instead of having the
// operating system register a new one. The browser's monitor is two event
// listeners, and its one thread can't wait out a timeout, so it stops as soon
// as its last consumer lets go.
@(private = "file")
IDLE_TIMEOUT :: 0 when ODIN_OS == .JS else 5 * time.Second

@(private)
Network_Status_Clock_System :: struct {}

// Where a `Network_Controller` reads the time for its idle timeout.
//
// Tests can hold it: a `Held_Clock` moves only when the test advances it. Other
// builds read the system's clock.
when ODIN_TEST {
	@(private)
	Network_Status_Clock :: union #no_nil {
		Network_Status_Clock_System,
		^Held_Clock, // Strong.
	}
} else {
	@(private)
	Network_Status_Clock :: Network_Status_Clock_System
}

// Releases a held clock.
@(private = "file")
network_status_clock_destroy :: proc(self: ^Network_Status_Clock) {
	when ODIN_TEST {
		if self == nil {
			return
		}
		switch clock in self {
		case Network_Status_Clock_System:
		case ^Held_Clock:
			support.arc_release(clock)
		}
		self^ = Network_Status_Clock_System{}
	}
}

@(private = "file")
network_status_clock_now :: proc(self: ^Network_Status_Clock) -> time.Tick {
	when ODIN_TEST {
		if clock, held := self.(^Held_Clock); held {
			return held_clock_read(clock)
		}
	}
	return mln_style.clock_now(nil)
}

// Waits for `condvar` to wake the holder of `state_mutex`, or until
// `deadline`.
@(private = "file")
network_status_clock_wait_until :: proc(
	self: ^Network_Status_Clock,
	condvar: ^sync.Cond,
	state_mutex: ^sync.Mutex,
	now, deadline: time.Tick,
) {
	when ODIN_TEST {
		// The test wakes the waiter when it advances the clock.
		if _, held := self.(^Held_Clock); held {
			sync.cond_wait(condvar, state_mutex)
			return
		}
	}
	_ = sync.cond_wait_with_timeout(condvar, state_mutex, max(time.tick_diff(now, deadline), 0))
}

@(private = "file")
Monitor_State :: struct {
	mode:       Network_Mode,
	users:      int,
	generation: u64,
	monitor:    ^Platform_Monitor, // Owned; nil for none.
	observed:   Maybe(Status),
	// When a monitor without consumers stops; nil keeps it running.
	idle_until: Maybe(time.Tick),
	// Whether a thread waits for `idle_until` to stop the monitor.
	reaping:    bool,
}

// Stops the monitor.
@(private = "file")
monitor_state_destroy :: proc(self: ^Monitor_State) {
	platform_monitor_destroy(self.monitor)
	self^ = {}
}

// Coordinates `Network_Mode` and a lazily started, reference-counted OS
// network reachability monitor driving a shared `Network_Status`.
//
// The OS monitor starts when `Network_Mode.Automatic` is active **and** a
// `Network_Guard` from `network_controller_acquire` is alive. After the last
// guard is destroyed, it keeps running for a few seconds, so that consumers
// that come and go reuse it, and then a short-lived thread stops it;
// destroying a guard never waits for the OS. Leaving automatic mode stops it
// at once. The OS monitor stops outside the state lock so OS callbacks cannot
// deadlock during teardown.
//
// Always behind an Arc (`^Network_Controller`, Strong): release it with
// `support.arc_release`. What it starts later (callbacks, monitors, the thread
// that stops an idle one) allocates from `arc.allocator`. Crosses threads.
Network_Controller :: struct {
	using arc:     support.Arc,
	// The status that this controller drives.
	status:        ^Network_Status, // Strong.
	// Serializes monitor start/stop transitions. OS callbacks never acquire
	// this lock, so destroying a monitor that waits for an OS callback thread
	// cannot deadlock.
	lifecycle:     sync.Mutex,
	// Short-lived lock protecting mode, refcount, generation, and observed
	// status. Never held while starting or destroying a `Platform_Monitor`.
	state_mutex:   sync.Mutex,
	state:         Monitor_State, // guarded by state_mutex; Owned.
	// Wakes the thread waiting to stop an idle monitor when `state` changes.
	idle:          sync.Cond,
	idle_timeout:  time.Duration,
	clock:         Network_Status_Clock, // Owned.
	start_monitor: Start_Monitor_Fn, // Owned.
}

// Writes `NetworkController { mode: Automatic, status: Online, users: 0,
// monitoring: false, .. }`.
network_controller_debug_format :: proc(b: ^strings.Builder, self: ^Network_Controller) {
	sync.mutex_guard(&self.state_mutex)
	fmt.sbprintf(
		b,
		"NetworkController {{ mode: %s, status: %s, users: %d, monitoring: %t, .. }}",
		network_mode_debug_names[self.state.mode],
		status_debug_names[network_status_get(self.status)],
		self.state.users,
		self.state.monitor != nil,
	)
}

@(private = "file")
global_controller: struct {
	once:       sync.Once, // makes `controller`, from `support.process_allocator()`
	controller: ^Network_Controller, // Strong; never released.
}

// The process-wide controller used by runtimes when no custom
// `Network_Status` is supplied, and by the C API's `mln_network_*` functions.
// Defaults to `Network_Mode.Automatic`. Borrowed: valid for the process.
@(require_results)
network_controller_global :: proc() -> ^Network_Controller {
	sync.once_do(&global_controller.once, proc() {
		global_controller.controller = network_controller_create(support.process_allocator())
	})
	return global_controller.controller
}

// Creates an isolated controller in `Network_Mode.Automatic` backed by the
// current platform's OS network monitor. Returns a strong reference to memory
// from `allocator`, which a thread it starts also uses, until a few seconds
// after the last guard is destroyed; release it with `support.arc_release`.
@(require_results)
network_controller_create :: proc(allocator := context.allocator) -> ^Network_Controller {
	start_monitor := Start_Monitor_Fn {
		call = proc(env: rawptr, callback: Monitor_Callback, allocator: runtime.Allocator) -> ^Platform_Monitor {
			return network_monitor_start(callback, allocator)
		},
	}
	return network_controller_with_starter(start_monitor, IDLE_TIMEOUT, Network_Status_Clock_System{}, allocator)
}

// Takes ownership of `start_monitor` and `clock`. Returns a strong reference
// to memory from `allocator`; release it with `support.arc_release`.
@(private)
network_controller_with_starter :: proc(
	start_monitor: Start_Monitor_Fn,
	idle_timeout: time.Duration,
	clock: Network_Status_Clock,
	allocator := context.allocator,
) -> ^Network_Controller {
	return support.arc_create(
		Network_Controller {
			status = support.arc_create(network_status_make(allocator), network_status_destroy, allocator),
			state = {mode = .Automatic},
			idle_timeout = idle_timeout,
			clock = clock,
			start_monitor = start_monitor,
		},
		network_controller_destroy,
		allocator,
	)
}

network_controller_destroy :: proc(self: ^Network_Controller) {
	support.arc_release(self.status)
	monitor_state_destroy(&self.state)
	network_status_clock_destroy(&self.clock)
	support.closure_destroy(&self.start_monitor)
}

// The current effective reachability (`Status.Online` or `Status.Offline`).
@(require_results)
network_controller_effective_status :: proc(self: ^Network_Controller) -> Status {
	return network_status_get(self.status)
}

// The currently configured `Network_Mode`.
@(require_results)
network_controller_mode :: proc(self: ^Network_Controller) -> Network_Mode {
	sync.mutex_guard(&self.state_mutex)
	return self.state.mode
}

// The `network_controller_mode` and the
// `network_controller_effective_status` together, as one
// `network_controller_set_mode` left them.
@(require_results)
network_controller_mode_and_status :: proc(self: ^Network_Controller) -> (mode: Network_Mode, status: Status) {
	sync.mutex_guard(&self.state_mutex)
	return self.state.mode, network_status_get(self.status)
}

// Sets the `Network_Mode`.
//
// Switching to `Network_Mode.Automatic` starts the OS monitor if at least one
// `Network_Guard` is held; switching to `Network_Mode.Online` or
// `Network_Mode.Offline` stops any running OS monitor immediately.
network_controller_set_mode :: proc(self: ^Network_Controller, mode: Network_Mode) {
	sync.mutex_guard(&self.lifecycle)
	old_monitor: ^Platform_Monitor
	start_gen: Maybe(u64)
	{
		sync.mutex_guard(&self.state_mutex)
		state := &self.state
		if state.mode == mode {
			return
		}
		state.mode = mode
		switch mode {
		case .Online:
			state.generation += 1
			state.observed = nil
			old_monitor = state.monitor
			state.monitor = nil
			network_status_set(self.status, .Online)
		case .Offline:
			state.generation += 1
			state.observed = nil
			old_monitor = state.monitor
			state.monitor = nil
			network_status_set(self.status, .Offline)
		case .Automatic:
			// Assume online until an OS observation says otherwise.
			network_status_set(self.status, .Online)
			if state.users > 0 && state.monitor == nil {
				state.generation += 1
				state.observed = nil
				start_gen = state.generation
			}
		}
	}

	// A thread waiting to stop an idle monitor has nothing left to stop.
	sync.cond_broadcast(&self.idle)
	// Stop any previous monitor outside `state_mutex` so its callbacks can
	// exit.
	platform_monitor_destroy(old_monitor)

	if generation, ok := start_gen.?; ok {
		network_controller_start_monitor_for(self, generation)
	}
}

// Keeps OS monitoring active (while in `Network_Mode.Automatic`) until the
// returned `Network_Guard` is destroyed with `network_guard_destroy`.
@(require_results)
network_controller_acquire :: proc(self: ^Network_Controller) -> Network_Guard {
	sync.mutex_guard(&self.lifecycle)
	dead_monitor: ^Platform_Monitor
	start_gen: Maybe(u64)
	{
		sync.mutex_guard(&self.state_mutex)
		state := &self.state
		dead_monitor = network_controller_retire_if_dead(self, state)
		state.users += 1
		if state.users == 1 && state.reaping {
			// The idle monitor serves this consumer; its reaper can go.
			sync.cond_broadcast(&self.idle)
		}
		if (state.users == 1 || dead_monitor != nil) && state.mode == .Automatic && state.monitor == nil {
			state.generation += 1
			state.observed = nil
			start_gen = state.generation
		}
	}
	platform_monitor_destroy(dead_monitor)

	if generation, ok := start_gen.?; ok {
		network_controller_start_monitor_for(self, generation)
	}

	return {controller = support.arc_clone(self)}
}

// Attempts to start the OS monitor if this controller is in
// `Network_Mode.Automatic` with active consumers and no monitor is currently
// running (for example, after `mln_android_init()` runs).
//
// Called from Android initialization and tests.
@(private)
network_controller_refresh_monitor :: proc(self: ^Network_Controller) {
	sync.mutex_guard(&self.lifecycle)
	dead_monitor: ^Platform_Monitor
	start_gen: Maybe(u64)
	{
		sync.mutex_guard(&self.state_mutex)
		state := &self.state
		dead_monitor = network_controller_retire_if_dead(self, state)
		if state.mode == .Automatic && state.users > 0 && state.monitor == nil {
			state.generation += 1
			state.observed = nil
			start_gen = state.generation
		}
	}
	platform_monitor_destroy(dead_monitor)

	if generation, ok := start_gen.?; ok {
		network_controller_start_monitor_for(self, generation)
	}
}

@(private = "file")
network_controller_release_guard :: proc(self: ^Network_Controller) {
	sync.mutex_guard(&self.lifecycle)
	reap := false
	old_monitor: ^Platform_Monitor
	{
		sync.mutex_guard(&self.state_mutex)
		state := &self.state
		state.users = max(state.users - 1, 0)
		if state.users > 0 || state.monitor == nil {
			// Nothing to stop.
		} else if self.idle_timeout == 0 || !platform_monitor_is_alive(state.monitor) {
			old_monitor = network_controller_retire(self, state)
		} else {
			// Keep the monitor for a consumer that comes back soon.
			now := network_status_clock_now(&self.clock)
			deadline, overflowed := intrinsics.overflow_add(now._nsec, i64(self.idle_timeout))
			state.idle_until = nil if overflowed else time.Tick{_nsec = deadline}
			if state.reaping {
				sync.cond_broadcast(&self.idle)
			} else if state.idle_until != nil {
				state.reaping = true
				reap = true
			}
		}
	}
	platform_monitor_destroy(old_monitor)

	if reap {
		controller := support.arc_clone(self)
		work := support.job_make(controller, proc(controller: ^^Network_Controller) {
				network_controller_reap_when_idle(controller^)
			}, proc(controller: ^^Network_Controller) {
				support.arc_release(controller^)
			}, self.allocator)
		thread, error := spawn("NetworkMonitorIdle", work, self.allocator)
		if error != platform.NO_ERROR {
			text := strings.builder_make(context.temp_allocator)
			support.write_rust_os_error(&text, i32(error))
			support.log_event(
				.Warn,
				LOG_TARGET_GENERAL,
				"Could not spawn the idle network monitor's thread; stopping the monitor now",
				{"error", strings.to_string(text)},
			)
			unreaped: ^Platform_Monitor
			{
				sync.mutex_guard(&self.state_mutex)
				state := &self.state
				state.reaping = false
				if state.users == 0 {
					unreaped = network_controller_retire(self, state)
				}
			}
			platform_monitor_destroy(unreaped)
			return
		}
		// Destroying the handle leaves the thread to end alone.
		join_handle_destroy(&thread)
	}
}

// Takes the running monitor out of service, for the caller to stop outside
// `state_mutex`, which the caller holds. Without one in automatic mode, the
// status falls back to online; explicit modes keep theirs. The caller owns
// the monitor it returns (nil: none).
@(private = "file")
network_controller_retire :: proc(self: ^Network_Controller, state: ^Monitor_State) -> ^Platform_Monitor {
	state.generation += 1
	state.observed = nil
	if state.mode == .Automatic {
		network_status_set(self.status, .Online)
	}
	monitor := state.monitor
	state.monitor = nil
	return monitor
}

// Takes a monitor that died out of service, so that it isn't reused. The
// caller holds `state_mutex` and owns the monitor it returns (nil: none).
@(private = "file")
network_controller_retire_if_dead :: proc(self: ^Network_Controller, state: ^Monitor_State) -> ^Platform_Monitor {
	if state.monitor != nil && !platform_monitor_is_alive(state.monitor) {
		return network_controller_retire(self, state)
	}
	return nil
}

// Waits until the idle monitor's time is up, then stops it, unless a consumer
// came back, automatic mode ended, or the monitor stopped.
@(private = "file")
network_controller_reap_when_idle :: proc(self: ^Network_Controller) {
	old_monitor: ^Platform_Monitor
	{
		sync.mutex_guard(&self.state_mutex)
		state := &self.state
		for {
			if state.users > 0 || state.mode != .Automatic || state.monitor == nil {
				state.reaping = false
				return
			}
			deadline, ok := state.idle_until.?
			if !ok {
				state.reaping = false
				return
			}
			now := network_status_clock_now(&self.clock)
			if !tick_before(now, deadline) {
				break
			}
			network_status_clock_wait_until(&self.clock, &self.idle, &self.state_mutex, now, deadline)
		}
		state.reaping = false
		old_monitor = network_controller_retire(self, state)
	}
	platform_monitor_destroy(old_monitor)
}

// The captures of the callback that `network_controller_start_monitor_for`
// gives a monitor.
@(private = "file")
Observation_Env :: struct {
	weak:       support.Weak(Network_Controller), // Weak.
	generation: u64,
}

// Starts the platform monitor outside `state_mutex`. Must be called while
// holding `self.lifecycle`.
@(private = "file")
network_controller_start_monitor_for :: proc(self: ^Network_Controller, generation: u64) {
	callback := support.arc_closure_create(
		Observation_Env{weak = support.arc_downgrade(self), generation = generation},
		proc(env: rawptr, status: Status, path_changed: bool) {
			captures := (^Observation_Env)(env)
			if controller := support.weak_upgrade(captures.weak); controller != nil {
				network_controller_on_observation(controller, captures.generation, status, path_changed)
				support.arc_release(controller)
			}
		},
		proc(env: ^Observation_Env) {
			support.weak_release(&env.weak)
		},
		self.allocator,
	)

	monitor := self.start_monitor.call(self.start_monitor.env, callback, self.allocator)
	discard: ^Platform_Monitor
	{
		sync.mutex_guard(&self.state_mutex)
		state := &self.state
		if state.generation == generation && state.mode == .Automatic && state.users > 0 {
			if monitor != nil {
				// It replaces none: the callers start one only when there is
				// none, and hold `lifecycle`.
				state.monitor = monitor
			} else {
				// Startup failed after possibly publishing an initial
				// offline observation. Invalidate any callbacks from that
				// attempt and restore the online fallback.
				state.generation += 1
				state.observed = nil
				network_status_set(self.status, .Online)
			}
		} else {
			discard = monitor
		}
	}
	platform_monitor_destroy(discard)
}

@(private = "file")
network_controller_on_observation :: proc(
	self: ^Network_Controller,
	generation: u64,
	observed: Status,
	path_changed: bool,
) {
	sync.mutex_guard(&self.state_mutex)
	state := &self.state
	if state.generation != generation || state.mode != .Automatic {
		return
	}
	previous := state.observed
	state.observed = observed
	switch observed {
	case .Offline:
		network_status_set(self.status, .Offline)
	case .Online:
		if network_status_get(self.status) == .Offline {
			network_status_set(self.status, .Online)
		} else if path_changed && previous == .Online {
			network_status_reachable(self.status)
		}
	}
}

// Keeps a `Network_Controller`'s OS reachability monitor active until
// destroyed.
Network_Guard :: struct {
	controller: ^Network_Controller, // Strong.
	released:   bool,
}

// Writes `NetworkGuard { .. }`.
network_guard_debug_format :: proc(b: ^strings.Builder, self: ^Network_Guard) {
	strings.write_string(b, "NetworkGuard { .. }")
}

// Gives up the guard's use of the monitor, then releases the controller.
network_guard_destroy :: proc(self: ^Network_Guard) {
	if self.controller == nil {
		return
	}
	if !self.released {
		self.released = true
		network_controller_release_guard(self.controller)
	}
	controller := self.controller
	self^ = {}
	support.arc_release(controller)
}
