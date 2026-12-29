#+test
package mln_engine

// `Held_Clock`, which `Network_Status_Clock` names, and its read are visible
// to the package; the rest is the file's.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(private = "file")
Shared_Atomic_Usize :: struct {
	using arc:    support.Arc,
	atomic_usize: int, // atomic
}

@(private = "file")
Shared_Atomic_Bool :: struct {
	using arc:   support.Arc,
	atomic_bool: bool, // atomic
}

@(private = "file")
load :: proc(count: ^Shared_Atomic_Usize) -> int {
	return sync.atomic_load_explicit(&count.atomic_usize, .Seq_Cst)
}

@(private = "file")
new_status :: proc() -> ^Network_Status {
	return support.arc_create(network_status_make(), network_status_destroy)
}

@(private = "file")
counting :: proc(status: ^Network_Status) -> (subscription: Subscription, count: ^Shared_Atomic_Usize) {
	count = support.arc_create(Shared_Atomic_Usize{})
	counter := support.arc_clone(count)
	subscription = network_status_subscribe(status, support.arc_closure_create(counter, proc(env: rawptr) {
			counter := (^^Shared_Atomic_Usize)(env)^
			sync.atomic_add_explicit(&counter.atomic_usize, 1, .Seq_Cst)
		}, proc(env: ^^Shared_Atomic_Usize) {
			support.arc_release(env^)
		}))
	return subscription, count
}

@(test)
storage__network_status__tests__going_back_online_tells_the_observers :: proc(t: ^testing.T) {
	testkit.begin(t)
	status := new_status()
	defer support.arc_release(status)
	subscription, count := counting(status)
	defer support.arc_release(count)
	defer network_status_subscription_destroy(&subscription)
	testing.expect_value(t, network_status_get(status), Status.Online)
	network_status_set(status, .Online)
	testing.expect_value(t, load(count), 0)
	network_status_set(status, .Offline)
	testing.expect_value(t, network_status_get(status), Status.Offline)
	testing.expect_value(t, load(count), 0)
	network_status_set(status, .Online)
	testing.expect_value(t, load(count), 1)
}

@(test)
storage__network_status__tests__an_offline_status_reports_nothing_reachable :: proc(t: ^testing.T) {
	testkit.begin(t)
	status := new_status()
	defer support.arc_release(status)
	subscription, count := counting(status)
	defer support.arc_release(count)
	defer network_status_subscription_destroy(&subscription)
	network_status_reachable(status)
	network_status_set(status, .Offline)
	network_status_reachable(status)
	testing.expect_value(t, load(count), 1)
}

@(test)
storage__network_status__tests__a_dropped_subscription_hears_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	status := new_status()
	defer support.arc_release(status)
	subscription, count := counting(status)
	defer support.arc_release(count)
	network_status_subscription_destroy(&subscription)
	network_status_reachable(status)
	testing.expect_value(t, load(count), 0)
}

@(test)
storage__network_status__tests__statuses_are_equal_only_to_themselves :: proc(t: ^testing.T) {
	testkit.begin(t)
	a, b := new_status(), new_status()
	defer support.arc_release(a)
	defer support.arc_release(b)
	a_clone := support.arc_clone(a)
	defer support.arc_release(a_clone)
	testing.expect(t, network_status_equal(a, a_clone))
	testing.expect(t, !network_status_equal(a, b))
}

@(private = "file")
Fake_Monitor :: struct {
	platform_monitor: Platform_Monitor,
	stopped:          ^Shared_Atomic_Usize, // Strong.
	// The thread each monitor stops on.
	stopped_on:       support.Sender(int), // Owned.
	alive:            ^Shared_Atomic_Bool, // Strong.
	on_drop:          support.Job, // Owned; empty for none.
	allocator:        runtime.Allocator,
}

@(private = "file", rodata)
fake_monitor_vtable := Platform_Monitor_VTable {
	is_alive = fake_monitor_is_alive,
	destroy  = fake_monitor_destroy,
}

@(private = "file")
fake_monitor_is_alive :: proc(monitor: ^Platform_Monitor) -> bool {
	self := container_of(monitor, Fake_Monitor, "platform_monitor")
	return sync.atomic_load_explicit(&self.alive.atomic_bool, .Seq_Cst)
}

@(private = "file")
fake_monitor_destroy :: proc(monitor: ^Platform_Monitor) {
	self := container_of(monitor, Fake_Monitor, "platform_monitor")
	support.job_run(&self.on_drop)
	sync.atomic_add_explicit(&self.stopped.atomic_usize, 1, .Seq_Cst)
	support.sender_send(self.stopped_on, sync.current_thread_id())
	support.arc_release(self.stopped)
	support.sender_destroy(&self.stopped_on)
	support.arc_release(self.alive)
	free(self, self.allocator)
}

@(private = "file")
Shared_Callbacks :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	callbacks: [dynamic]Monitor_Callback, // guarded by mutex; Owned, each Strong.
}

@(private = "file")
Shared_Alive :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	alive:     [dynamic]^Shared_Atomic_Bool, // guarded by mutex; Owned, each Strong.
}

@(private = "file")
Fake_Harness :: struct {
	starts:     ^Shared_Atomic_Usize, // Strong.
	stops:      ^Shared_Atomic_Usize, // Strong.
	callbacks:  ^Shared_Callbacks, // Strong.
	available:  ^Shared_Atomic_Bool, // Strong.
	stopped_on: support.Receiver(int), // Owned.
	// Whether each monitor started is alive, in the order they started.
	alive:      ^Shared_Alive, // Strong.
}

// The time, and how often it was read.
@(private)
Held_Clock_Time :: struct {
	time:  time.Tick,
	reads: u64,
}

// A clock that moves only when a test advances it, and that counts its reads
// so the test can tell when a waiter has seen the new time.
//
// Crosses threads.
@(private)
Held_Clock :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	time:      Held_Clock_Time, // guarded by mutex
	read:      sync.Cond,
}

@(private = "file")
held_clock_create :: proc() -> ^Held_Clock {
	return support.arc_create(Held_Clock{time = {mln_style.clock_now(nil), 0}})
}

@(private)
held_clock_read :: proc(self: ^Held_Clock) -> time.Tick {
	sync.mutex_lock(&self.mutex)
	defer sync.mutex_unlock(&self.mutex)
	self.time.reads += 1
	sync.cond_broadcast(&self.read)
	return self.time.time
}

// Moves the clock on by `by`, wakes `controller`'s idle monitor's thread, and
// waits for that thread to read the new time.
@(private = "file")
held_clock_advance :: proc(self: ^Held_Clock, controller: ^Network_Controller, by: time.Duration) {
	reads: u64
	{
		// Under the controller's state lock, which the thread holds from
		// reading the clock until it waits, so it can't miss the wake.
		sync.mutex_lock(&controller.state_mutex)
		defer sync.mutex_unlock(&controller.state_mutex)
		sync.mutex_lock(&self.mutex)
		defer sync.mutex_unlock(&self.mutex)
		self.time.time = time.tick_add(self.time.time, by)
		sync.cond_broadcast(&controller.idle)
		reads = self.time.reads
	}
	sync.mutex_lock(&self.mutex)
	defer sync.mutex_unlock(&self.mutex)
	for self.time.reads == reads {
		sync.cond_wait(&self.read, &self.mutex)
	}
}

// A controller whose monitors stop as soon as the last guard is destroyed.
@(private = "file")
fake_harness_make :: proc() -> (harness: Fake_Harness, controller: ^Network_Controller) {
	return fake_harness_timed(0, Network_Status_Clock_System{})
}

// The captures of the harness's `start_monitor`.
@(private = "file")
Start_Fake_Env :: struct {
	s:              ^Shared_Atomic_Usize, // Strong.
	avail:          ^Shared_Atomic_Bool, // Strong.
	cbs:            ^Shared_Callbacks, // Strong.
	monitors_alive: ^Shared_Alive, // Strong.
	st:             ^Shared_Atomic_Usize, // Strong.
	sender:         support.Sender(int), // Owned.
}

@(private = "file")
start_fake :: proc(env: rawptr, cb: Monitor_Callback, allocator: runtime.Allocator) -> ^Platform_Monitor {
	captures := (^Start_Fake_Env)(env)
	sync.atomic_add_explicit(&captures.s.atomic_usize, 1, .Seq_Cst)
	if !sync.atomic_load_explicit(&captures.avail.atomic_bool, .Seq_Cst) {
		support.arc_release(cb)
		return nil
	}
	sync.mutex_lock(&captures.cbs.mutex)
	append(&captures.cbs.callbacks, support.arc_clone(cb))
	sync.mutex_unlock(&captures.cbs.mutex)
	cb_on_drop := cb
	monitor_alive := support.arc_create(Shared_Atomic_Bool{atomic_bool = true}, allocator)
	sync.mutex_lock(&captures.monitors_alive.mutex)
	append(&captures.monitors_alive.alive, support.arc_clone(monitor_alive))
	sync.mutex_unlock(&captures.monitors_alive.mutex)
	fake := new(Fake_Monitor, allocator)
	fake^ = {
		platform_monitor = {vtable = &fake_monitor_vtable},
		stopped = support.arc_clone(captures.st),
		stopped_on = support.sender_clone(captures.sender),
		alive = monitor_alive,
		// Verify that invoking a callback during Drop does not deadlock.
		on_drop = support.job_make(cb_on_drop, proc(captured: ^Monitor_Callback) {
				captured^.closure.call(captured^.closure.env, .Offline, true)
			}, proc(captured: ^Monitor_Callback) {
				support.arc_release(captured^)
			}, allocator),
		allocator = allocator,
	}
	return &fake.platform_monitor
}

@(private = "file")
start_fake_env_destroy :: proc(captures: ^Start_Fake_Env) {
	support.arc_release(captures.s)
	support.arc_release(captures.avail)
	support.arc_release(captures.cbs)
	support.arc_release(captures.monitors_alive)
	support.arc_release(captures.st)
	support.sender_destroy(&captures.sender)
}

// Takes ownership of `clock`. Destroy the harness with
// `fake_harness_destroy`, after releasing the controller.
@(private = "file")
fake_harness_timed :: proc(
	idle_timeout: time.Duration,
	clock: Network_Status_Clock,
) -> (
	harness: Fake_Harness,
	controller: ^Network_Controller,
) {
	starts := support.arc_create(Shared_Atomic_Usize{})
	stops := support.arc_create(Shared_Atomic_Usize{})
	callbacks := support.arc_create(
		Shared_Callbacks{callbacks = make([dynamic]Monitor_Callback)},
		proc(self: ^Shared_Callbacks) {
			for callback in self.callbacks {
				support.arc_release(callback)
			}
			delete(self.callbacks)
		},
	)
	available := support.arc_create(Shared_Atomic_Bool{atomic_bool = true})
	sender, stopped_on := support.channel_make(int)
	alive := support.arc_create(Shared_Alive{alive = make([dynamic]^Shared_Atomic_Bool)}, proc(self: ^Shared_Alive) {
		for monitor_alive in self.alive {
			support.arc_release(monitor_alive)
		}
		delete(self.alive)
	})

	controller = network_controller_with_starter(
		support.closure_create(
			Start_Fake_Env {
				s = support.arc_clone(starts),
				avail = support.arc_clone(available),
				cbs = support.arc_clone(callbacks),
				monitors_alive = support.arc_clone(alive),
				st = support.arc_clone(stops),
				sender = sender,
			},
			start_fake,
			start_fake_env_destroy,
		),
		idle_timeout,
		clock,
	)

	return Fake_Harness{starts, stops, callbacks, available, stopped_on, alive}, controller
}

@(private = "file")
fake_harness_destroy :: proc(self: ^Fake_Harness) {
	support.arc_release(self.starts)
	support.arc_release(self.stops)
	support.arc_release(self.callbacks)
	support.arc_release(self.available)
	support.receiver_destroy(&self.stopped_on)
	support.arc_release(self.alive)
	self^ = {}
}

// Ends the `index`th monitor's watch, as a worker that failed would.
@(private = "file")
fake_harness_kill :: proc(self: ^Fake_Harness, index: int) {
	sync.mutex_lock(&self.alive.mutex)
	defer sync.mutex_unlock(&self.alive.mutex)
	sync.atomic_store_explicit(&self.alive.alive[index].atomic_bool, false, .Seq_Cst)
}

@(private = "file")
fake_harness_emit :: proc(self: ^Fake_Harness, index: int, status: Status, path_changed: bool) {
	sync.mutex_lock(&self.callbacks.mutex)
	cb := support.arc_clone(self.callbacks.callbacks[index])
	sync.mutex_unlock(&self.callbacks.mutex)
	defer support.arc_release(cb)
	cb.closure.call(cb.closure.env, status, path_changed)
}

@(test)
storage__network_status__tests__controller_starts_lazily_refcounts_and_stops_cleanly :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness, controller := fake_harness_make()
	defer fake_harness_destroy(&harness)
	defer support.arc_release(controller)
	testing.expect_value(t, network_controller_mode(controller), Network_Mode.Automatic)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)
	testing.expect_value(t, load(harness.starts), 0)

	g1 := network_controller_acquire(controller)
	testing.expect_value(t, load(harness.starts), 1)
	g2 := network_controller_acquire(controller)
	testing.expect_value(t, load(harness.starts), 1)

	fake_harness_emit(&harness, 0, .Offline, false)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Offline)

	network_guard_destroy(&g1)
	testing.expect_value(t, load(harness.stops), 0)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Offline)

	// Destroying the last guard stops the monitor (even when that invokes a
	// callback) and resets automatic status to online.
	network_guard_destroy(&g2)
	testing.expect_value(t, load(harness.stops), 1)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)

	// Stale callbacks from the retired generation are ignored.
	fake_harness_emit(&harness, 0, .Offline, true)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)
}

@(test)
storage__network_status__tests__controller_mode_overrides_stop_and_restart_monitor :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness, controller := fake_harness_make()
	defer fake_harness_destroy(&harness)
	defer support.arc_release(controller)
	sub, reachable_count := counting(controller.status)
	defer support.arc_release(reachable_count)
	defer network_status_subscription_destroy(&sub)
	guard := network_controller_acquire(controller)
	defer network_guard_destroy(&guard)
	testing.expect_value(t, load(harness.starts), 1)

	fake_harness_emit(&harness, 0, .Offline, false)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Offline)

	network_controller_set_mode(controller, .Online)
	testing.expect_value(t, load(harness.stops), 1)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)
	testing.expect_value(t, load(reachable_count), 1)

	// Stale offline event has no effect while forced online.
	fake_harness_emit(&harness, 0, .Offline, true)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)

	network_controller_set_mode(controller, .Offline)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Offline)
	testing.expect_value(t, load(harness.starts), 1)

	// Returning to automatic restarts the monitor and assumes online until
	// an offline observation arrives.
	network_controller_set_mode(controller, .Automatic)
	testing.expect_value(t, load(harness.starts), 2)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)
	testing.expect_value(t, load(reachable_count), 2)
}

@(test)
storage__network_status__tests__controller_notifies_reachable_on_online_path_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness, controller := fake_harness_make()
	defer fake_harness_destroy(&harness)
	defer support.arc_release(controller)
	sub, reachable_count := counting(controller.status)
	defer support.arc_release(reachable_count)
	defer network_status_subscription_destroy(&sub)
	guard := network_controller_acquire(controller)
	defer network_guard_destroy(&guard)

	// Initial online report does not trigger a spurious retry.
	fake_harness_emit(&harness, 0, .Online, false)
	testing.expect_value(t, load(reachable_count), 0)

	// Switching networks while staying online (e.g. Wi-Fi -> cellular)
	// notifies observers so failed requests retry immediately.
	fake_harness_emit(&harness, 0, .Online, true)
	testing.expect_value(t, load(reachable_count), 1)
}

@(test)
storage__network_status__tests__controller_degrades_to_online_and_refreshes_when_monitor_becomes_available :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	harness, controller := fake_harness_make()
	defer fake_harness_destroy(&harness)
	defer support.arc_release(controller)
	sync.atomic_store_explicit(&harness.available.atomic_bool, false, .Seq_Cst)

	guard := network_controller_acquire(controller)
	defer network_guard_destroy(&guard)
	testing.expect_value(t, load(harness.starts), 1)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)

	// Once the platform becomes ready (e.g. after mln_android_init),
	// refresh_monitor attaches without recreating runtimes.
	sync.atomic_store_explicit(&harness.available.atomic_bool, true, .Seq_Cst)
	network_controller_refresh_monitor(controller)
	testing.expect_value(t, load(harness.starts), 2)
	fake_harness_emit(&harness, 0, .Offline, false)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Offline)
}

@(private = "file")
Shared_Stale_Cb :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	callback:  Monitor_Callback, // guarded by mutex; Strong, nil for none.
}

@(test)
storage__network_status__tests__failed_startup_restores_online_fallback_after_offline_observation :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	stale_cb := support.arc_create(Shared_Stale_Cb{}, proc(self: ^Shared_Stale_Cb) {
		support.arc_release(self.callback)
	})
	defer support.arc_release(stale_cb)
	stale_cb_start := support.arc_clone(stale_cb)
	start :: proc(env: rawptr, callback: Monitor_Callback, _: runtime.Allocator) -> ^Platform_Monitor {
		stale_cb_start := (^^Shared_Stale_Cb)(env)^
		callback.closure.call(callback.closure.env, .Offline, false)
		sync.mutex_lock(&stale_cb_start.mutex)
		previous := stale_cb_start.callback
		stale_cb_start.callback = callback
		sync.mutex_unlock(&stale_cb_start.mutex)
		support.arc_release(previous)
		return nil
	}
	controller := network_controller_with_starter(
		support.closure_create(stale_cb_start, start, proc(env: ^^Shared_Stale_Cb) {
				support.arc_release(env^)
			}),
		0,
		Network_Status_Clock_System{},
	)
	defer support.arc_release(controller)

	guard := network_controller_acquire(controller)
	defer network_guard_destroy(&guard)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)

	// Late callbacks from the failed startup attempt are ignored.
	{
		sync.mutex_lock(&stale_cb.mutex)
		defer sync.mutex_unlock(&stale_cb.mutex)
		if callback := stale_cb.callback; callback != nil {
			callback.closure.call(callback.closure.env, .Offline, false)
		}
	}
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)
}

@(test)
storage__network_status__tests__a_consumer_that_comes_back_while_the_monitor_idles_reuses_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The idle monitor's thread, which nothing joins, releases the controller
	// at any time after this test ends.
	context.allocator = support.process_allocator()
	Case :: struct {
		idle_timeout: time.Duration,
		// How long the monitor idles before the consumer comes back, if the
		// test moves the clock at all.
		idle_for:     Maybe(time.Duration),
	}
	cases := [?]Case{{5 * time.Second, 4 * time.Second}, {max(time.Duration), nil}}
	for case_ in cases {
		clock := held_clock_create()
		defer support.arc_release(clock)
		harness, controller := fake_harness_timed(case_.idle_timeout, support.arc_clone(clock))
		defer fake_harness_destroy(&harness)
		defer support.arc_release(controller)
		guard := network_controller_acquire(controller)
		fake_harness_emit(&harness, 0, .Offline, false)
		network_guard_destroy(&guard)
		if idle_for, ok := case_.idle_for.?; ok {
			held_clock_advance(clock, controller, idle_for)
		}

		// The idle monitor still drives the status, and the next consumer
		// reuses it.
		testing.expect_value(t, load(harness.stops), 0)
		testing.expect_value(t, network_controller_effective_status(controller), Status.Offline)
		guard = network_controller_acquire(controller)
		testing.expect_value(t, load(harness.starts), 1)
		fake_harness_emit(&harness, 0, .Online, false)
		testing.expect_value(t, network_controller_effective_status(controller), Status.Online)
		network_guard_destroy(&guard)

		// Leaving automatic mode stops the idle monitor at once.
		network_controller_set_mode(controller, .Offline)
		testing.expect_value(t, load(harness.stops), 1)
	}
}

@(test)
storage__network_status__tests__a_monitor_that_died_is_replaced_instead_of_reused :: proc(t: ^testing.T) {
	testkit.begin(t)
	// As in the test above.
	context.allocator = support.process_allocator()
	clock := held_clock_create()
	harness, controller := fake_harness_timed(5 * time.Second, clock)
	defer fake_harness_destroy(&harness)
	defer support.arc_release(controller)
	// Ends the thread that waits, after the last guard is destroyed, for a
	// clock that no longer moves.
	defer network_controller_set_mode(controller, .Offline)
	first := network_controller_acquire(controller)

	// The next consumer replaces a monitor that died in service.
	fake_harness_kill(&harness, 0)
	second := network_controller_acquire(controller)
	testing.expect_value(t, load(harness.starts), 2)
	testing.expect_value(t, load(harness.stops), 1)

	// A monitor that died doesn't idle for the next consumer, which starts a
	// new one.
	fake_harness_kill(&harness, 1)
	network_guard_destroy(&first)
	network_guard_destroy(&second)
	testing.expect_value(t, load(harness.stops), 2)
	third := network_controller_acquire(controller)
	defer network_guard_destroy(&third)
	testing.expect_value(t, load(harness.starts), 3)
	fake_harness_emit(&harness, 2, .Offline, false)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Offline)
}

@(test)
storage__network_status__tests__an_idle_monitor_stops_off_the_callers_thread_once_its_time_is_up :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// As in the tests above.
	context.allocator = support.process_allocator()
	clock := held_clock_create()
	defer support.arc_release(clock)
	idle_timeout := 5 * time.Second
	harness, controller := fake_harness_timed(idle_timeout, support.arc_clone(clock))
	defer fake_harness_destroy(&harness)
	defer support.arc_release(controller)
	defer network_controller_set_mode(controller, .Offline)
	{
		guard := network_controller_acquire(controller)
		network_guard_destroy(&guard)
	}

	// Just before its time is up, the monitor keeps running.
	held_clock_advance(clock, controller, idle_timeout - 1 * time.Nanosecond)
	{
		sync.mutex_lock(&controller.state_mutex)
		defer sync.mutex_unlock(&controller.state_mutex)
		testing.expect(t, controller.state.monitor != nil)
	}
	testing.expect_value(t, load(harness.stops), 0)

	// Then it stops, on the thread that waited for it.
	held_clock_advance(clock, controller, 1 * time.Nanosecond)
	stopped_on, ok := support.receiver_recv(harness.stopped_on)
	testing.expect(t, ok)
	testing.expect(t, stopped_on != sync.current_thread_id())
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)
	testing.expect_value(t, load(harness.starts), 1)

	// The next consumer starts a new one.
	guard := network_controller_acquire(controller)
	defer network_guard_destroy(&guard)
	testing.expect_value(t, load(harness.starts), 2)
}

@(test)
storage__network_status__tests__platform_monitor_starts_and_stops_cleanly :: proc(t: ^testing.T) {
	testkit.begin(t)
	// As in the tests above.
	context.allocator = support.process_allocator()
	controller := network_controller_create()
	defer support.arc_release(controller)
	// Stops the monitor, which would idle past the test's end.
	defer network_controller_set_mode(controller, .Offline)
	guard := network_controller_acquire(controller)
	_ = network_controller_effective_status(controller)
	network_guard_destroy(&guard)
}

@(test)
port__storage__network_status__the_debug_texts_name_the_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness, controller := fake_harness_make()
	defer fake_harness_destroy(&harness)
	defer support.arc_release(controller)
	guard := network_controller_acquire(controller)
	defer network_guard_destroy(&guard)
	fake_harness_emit(&harness, 0, .Offline, false)

	b := strings.builder_make(context.temp_allocator)
	network_status_debug_format(&b, controller.status)
	testing.expect_value(t, strings.to_string(b), "NetworkStatus { status: Offline, .. }")
	strings.builder_reset(&b)
	network_controller_debug_format(&b, controller)
	testing.expect_value(
		t,
		strings.to_string(b),
		"NetworkController { mode: Automatic, status: Offline, users: 1, monitoring: true, .. }",
	)
	strings.builder_reset(&b)
	network_guard_debug_format(&b, &guard)
	testing.expect_value(t, strings.to_string(b), "NetworkGuard { .. }")
}

// Each observer hears of the network until its own subscription ends.
@(test)
port__storage__network_status__a_dropped_subscription_leaves_the_others :: proc(t: ^testing.T) {
	testkit.begin(t)
	status := new_status()
	defer support.arc_release(status)
	first, first_count := counting(status)
	defer support.arc_release(first_count)
	defer network_status_subscription_destroy(&first)
	second, second_count := counting(status)
	defer support.arc_release(second_count)
	network_status_reachable(status)
	network_status_subscription_destroy(&second)
	testing.expect_value(t, support.arc_strong_count(second_count), 1)
	network_status_reachable(status)
	testing.expect_value(t, load(first_count), 2)
	testing.expect_value(t, load(second_count), 1)
}

@(private = "file")
Dropping_Observer :: struct {
	count:        int,
	subscription: ^Subscription, // Borrowed: valid while the observer may run.
}

// An observer may destroy its own subscription, and the last one may outlive
// the status.
@(test)
port__storage__network_status__an_observer_may_drop_its_subscription :: proc(t: ^testing.T) {
	testkit.begin(t)
	status := new_status()
	subscription: Subscription
	observer := Dropping_Observer {
		subscription = &subscription,
	}
	subscription = network_status_subscribe(status, support.arc_closure_create(&observer, proc(env: rawptr) {
			observer := (^^Dropping_Observer)(env)^
			observer.count += 1
			network_status_subscription_destroy(observer.subscription)
		}))
	network_status_reachable(status)
	network_status_reachable(status)
	testing.expect_value(t, observer.count, 1)

	outliving, count := counting(status)
	defer support.arc_release(count)
	support.arc_release(status)
	testing.expect_value(t, support.arc_strong_count(count), 1)
	network_status_subscription_destroy(&outliving)
}

// No monitor starts without a consumer or outside automatic mode, and none
// beside a running one.
@(test)
port__storage__network_status__a_monitor_starts_only_for_automatic_consumers :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness, controller := fake_harness_make()
	defer fake_harness_destroy(&harness)
	defer support.arc_release(controller)

	network_controller_refresh_monitor(controller)
	network_controller_set_mode(controller, .Offline)
	network_controller_set_mode(controller, .Automatic)
	testing.expect_value(t, load(harness.starts), 0)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)

	network_controller_set_mode(controller, .Offline)
	guard := network_controller_acquire(controller)
	network_controller_refresh_monitor(controller)
	testing.expect_value(t, load(harness.starts), 0)
	mode, status := network_controller_mode_and_status(controller)
	testing.expect_value(t, mode, Network_Mode.Offline)
	testing.expect_value(t, status, Status.Offline)

	// The mode it has already restarts nothing and keeps what the monitor saw.
	network_controller_set_mode(controller, .Automatic)
	testing.expect_value(t, load(harness.starts), 1)
	fake_harness_emit(&harness, 0, .Offline, false)
	network_controller_set_mode(controller, .Automatic)
	network_controller_refresh_monitor(controller)
	testing.expect_value(t, load(harness.starts), 1)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Offline)

	// Only a refresh or a first consumer tries again after a failed start.
	fake_harness_kill(&harness, 0)
	sync.atomic_store_explicit(&harness.available.atomic_bool, false, .Seq_Cst)
	network_controller_refresh_monitor(controller)
	testing.expect_value(t, load(harness.stops), 1)
	testing.expect_value(t, load(harness.starts), 2)
	second := network_controller_acquire(controller)
	testing.expect_value(t, load(harness.starts), 2)
	network_guard_destroy(&second)

	// A monitor from before an explicit mode is not heard after it.
	network_controller_set_mode(controller, .Online)
	network_guard_destroy(&guard)
	network_controller_set_mode(controller, .Automatic)
	fake_harness_emit(&harness, 0, .Offline, true)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)
}

// The callbacks of a monitor that an explicit mode stopped stay unheard once
// the mode is automatic again without a consumer, and a first observation is no
// change of the path.
@(test)
port__storage__network_status__stale_and_first_observations_tell_no_observer :: proc(t: ^testing.T) {
	testkit.begin(t)
	harness, controller := fake_harness_make()
	defer fake_harness_destroy(&harness)
	defer support.arc_release(controller)
	sub, reachable_count := counting(controller.status)
	defer support.arc_release(reachable_count)
	defer network_status_subscription_destroy(&sub)
	guard := network_controller_acquire(controller)
	fake_harness_emit(&harness, 0, .Online, true)
	testing.expect_value(t, load(reachable_count), 0)
	fake_harness_emit(&harness, 0, .Online, false)
	testing.expect_value(t, load(reachable_count), 0)

	network_controller_set_mode(controller, .Online)
	network_guard_destroy(&guard)
	network_controller_set_mode(controller, .Automatic)
	fake_harness_emit(&harness, 0, .Offline, true)
	testing.expect_value(t, network_controller_effective_status(controller), Status.Online)
	testing.expect_value(t, load(reachable_count), 0)
}

// What a guard's release leaves of the idle monitor's deadline.
@(test)
port__storage__network_status__an_endless_idle_time_starts_no_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	// As in the tests above.
	context.allocator = support.process_allocator()
	for reaping in ([2]bool{false, true}) {
		clock := held_clock_create()
		harness, controller := fake_harness_timed(5 * time.Second if reaping else max(time.Duration), clock)
		defer fake_harness_destroy(&harness)
		defer support.arc_release(controller)
		defer network_controller_set_mode(controller, .Offline)
		guard := network_controller_acquire(controller)
		// Stands for a thread that already waits.
		controller.state.reaping = reaping
		network_guard_destroy(&guard)
		testing.expect_value(t, support.arc_strong_count(controller), 1)
		sync.mutex_lock(&controller.state_mutex)
		defer sync.mutex_unlock(&controller.state_mutex)
		_, idles := controller.state.idle_until.?
		testing.expect_value(t, idles, reaping)
		testing.expect_value(t, controller.state.reaping, reaping)
		testing.expect(t, controller.state.monitor != nil)
	}
}

// By the system's clock, the idle monitor stops by itself each time its last
// consumer lets go.
@(test)
port__storage__network_status__an_idle_monitor_stops_by_the_systems_clock :: proc(t: ^testing.T) {
	testkit.begin(t)
	// As in the tests above.
	context.allocator = support.process_allocator()
	harness, controller := fake_harness_timed(1 * time.Millisecond, Network_Status_Clock_System{})
	defer fake_harness_destroy(&harness)
	defer support.arc_release(controller)
	for round in 1 ..= 3 {
		guard := network_controller_acquire(controller)
		testing.expect_value(t, load(harness.starts), round)
		network_guard_destroy(&guard)
		stopped_on, ok := support.receiver_recv(harness.stopped_on)
		testing.expect(t, ok && stopped_on != sync.current_thread_id())
		testing.expect_value(t, load(harness.stops), round)
	}
}

// The thread that waits to stop an idle monitor ends when a consumer comes
// back, whose monitor it leaves alone.
@(test)
port__storage__network_status__a_returning_consumer_ends_the_wait :: proc(t: ^testing.T) {
	testkit.begin(t)
	// As in the tests above.
	context.allocator = support.process_allocator()
	clock := held_clock_create()
	harness, controller := fake_harness_timed(5 * time.Second, clock)
	defer fake_harness_destroy(&harness)
	defer support.arc_release(controller)
	defer network_controller_set_mode(controller, .Offline)
	guard := network_controller_acquire(controller)
	defer network_guard_destroy(&guard)
	for _ in 0 ..< 3 {
		network_guard_destroy(&guard)
		// The thread has read the clock, and so waits, when this returns.
		held_clock_advance(clock, controller, 1 * time.Nanosecond)
		guard = network_controller_acquire(controller)
		for {
			sync.mutex_lock(&controller.state_mutex)
			reaping := controller.state.reaping
			sync.mutex_unlock(&controller.state_mutex)
			if !reaping {
				break
			}
			thread.yield()
		}
	}
	testing.expect_value(t, load(harness.starts), 1)
	testing.expect_value(t, load(harness.stops), 0)
}

@(test)
port__storage__network_status__a_controller_starts_automatic_and_idles_five_seconds :: proc(t: ^testing.T) {
	testkit.begin(t)
	controller := network_controller_create()
	defer support.arc_release(controller)
	testing.expect_value(t, controller.idle_timeout, 5 * time.Second)
	mode, status := network_controller_mode_and_status(controller)
	testing.expect_value(t, mode, Network_Mode.Automatic)
	testing.expect_value(t, status, Status.Online)
	testing.expect(t, network_controller_global() == network_controller_global())
}

@(private = "file")
First_Path :: struct {
	mutex:        sync.Mutex,
	observed:     sync.Cond,
	calls:        int, // guarded by mutex
	path_changed: bool, // guarded by mutex; of the first call
}

// The system's monitor reports the path it finds, which is no change.
@(test)
port__storage__network_monitor__the_first_path_is_no_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	first: First_Path
	callback := support.arc_closure_create(&first, proc(env: rawptr, status: Status, path_changed: bool) {
		first := (^^First_Path)(env)^
		sync.mutex_lock(&first.mutex)
		defer sync.mutex_unlock(&first.mutex)
		if first.calls == 0 {
			first.path_changed = path_changed
		}
		first.calls += 1
		sync.cond_broadcast(&first.observed)
	})
	monitor := network_monitor_start(callback, context.allocator)
	when ODIN_OS == .Darwin || ODIN_OS == .Windows || ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		if !testing.expect(t, monitor != nil) {
			return
		}
		testing.expect(t, platform_monitor_is_alive(monitor))
		sync.mutex_lock(&first.mutex)
		for first.calls == 0 {
			sync.cond_wait(&first.observed, &first.mutex)
		}
		testing.expect(t, !first.path_changed)
		sync.mutex_unlock(&first.mutex)
	}
	platform_monitor_destroy(monitor)
}
