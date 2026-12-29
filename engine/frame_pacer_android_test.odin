#+build linux:android
#+test
#+private file
package mln_engine

import "core:sync"
import "core:sys/android"
import "core:testing"
import "core:thread"
import "core:time"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Held by each test, since they share the looper thread and stop its choreographer.
serial: sync.Mutex

vsync_frames :: proc() -> int {
	return sync.atomic_load_explicit(&choreographer_vsync_frames, .Seq_Cst)
}

// A call of a waiter: the thread it came on, as `sync.current_thread_id` gives it, and the
// refresh's time.
Refresh :: struct {
	thread: int,
	time:   time.Duration,
}

// Expects the pacer to call a waiter back at each of a few requests, from another thread
// than the calling one, at increasing times, and returns the id of the thread that calls.
expect_refreshes :: proc(t: ^testing.T, pacer: ^Frame_Pacer, loc := #caller_location) -> (callback_thread: int) {
	allocator := support.process_allocator()
	sender, refreshes := support.channel_make(Refresh, allocator = allocator)
	defer support.receiver_destroy(&refreshes)
	waiter := refresh_waiter_from_closure(support.closure_create(sender, proc(env: rawptr, time_: time.Duration) {
				support.sender_send((^support.Sender(Refresh))(env)^, Refresh{sync.current_thread_id(), time_})
			}, proc(env: ^support.Sender(Refresh)) {support.sender_destroy(env)}, allocator), allocator)
	defer refresh_waiter_release(waiter)
	last: time.Duration
	for _ in 0 ..< 3 {
		frame_pacer_request(pacer, waiter)
		refresh, ok := support.receiver_recv(refreshes)
		testing.expect(t, ok, "the pacer calls back", loc = loc)
		testing.expect(t, refresh.thread != sync.current_thread_id(), loc = loc)
		testing.expectf(t, refresh.time > last, "%v after %v", refresh.time, last, loc = loc)
		last = refresh.time
		callback_thread = refresh.thread
	}
	return callback_thread
}

// The display's pacer. Release it with `support.arc_release`.
make_pacer :: proc(t: ^testing.T, loc := #caller_location) -> ^Frame_Pacer {
	pacer, err := frame_pacer_create(nil)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	return pacer
}

@(test)
frame_pacer__android__choreographer__tests__a_choreographer_calls_back_at_vsyncs_without_a_caller_looper :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	sync.guard(&serial)
	before := vsync_frames()
	pacer := make_pacer(t)
	if pacer == nil do return
	defer support.arc_release(pacer)
	expect_refreshes(t, pacer)
	testing.expect(t, vsync_frames() > before, "expected the choreographer's vsync callbacks")
}

@(test)
frame_pacer__android__choreographer__tests__pacers_reuse_one_looper_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	sync.guard(&serial)
	threads: [2]int
	for &callback_thread in threads {
		pacer := make_pacer(t)
		if pacer == nil do return
		defer support.arc_release(pacer)
		callback_thread = expect_refreshes(t, pacer)
	}
	testing.expect_value(t, threads[1], threads[0])
}

@(test)
frame_pacer__android__choreographer__tests__a_blocked_calling_looper_does_not_delay_refreshes :: proc(t: ^testing.T) {
	testkit.begin(t)
	sync.guard(&serial)
	// A looper that its thread prepares and never polls is that of a busy UI thread: the
	// pacer's own looper thread must still deliver vsyncs.
	caller := thread.create_and_start_with_poly_data(t, proc(t: ^testing.T) {
			testing.expect(t, android.ALooper_prepare({}) != nil)
			pacer := make_pacer(t)
			if pacer == nil do return
			defer support.arc_release(pacer)
			expect_refreshes(t, pacer)
		}, context)
	thread.join(caller)
	thread.destroy(caller)
}

@(test)
frame_pacer__android__choreographer__tests__the_timer_calls_back_while_the_choreographer_stops :: proc(t: ^testing.T) {
	testkit.begin(t)
	sync.guard(&serial)
	sync.atomic_store_explicit(&choreographer_stopped, true, .Seq_Cst)
	defer sync.atomic_store_explicit(&choreographer_stopped, false, .Seq_Cst)
	before := vsync_frames()
	pacer := make_pacer(t)
	if pacer == nil do return
	defer support.arc_release(pacer)
	expect_refreshes(t, pacer)
	testing.expect_value(t, vsync_frames(), before)
}

@(test)
frame_pacer__android__choreographer__tests__dropping_the_pacer_from_its_own_callback_does_not_deadlock :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	sync.guard(&serial)

	// A choreographer's source that sends the thread that freed it, once it is freed.
	Tracked :: struct {
		vsync_source: Vsync_Source,
		source:       ^Vsync_Source, // Owned.
		dropped:      support.Sender(int), // Owned.
	}
	@(static, rodata)
	tracked_vtable := Vsync_Source_VTable {
		schedule = proc(self: ^Vsync_Source) {
			vsync_source_schedule(container_of(self, Tracked, "vsync_source").source)
		},
		destroy = proc(self: ^Vsync_Source) {
			tracked := container_of(self, Tracked, "vsync_source")
			tracked.source.vtable.destroy(tracked.source)
			support.sender_send(tracked.dropped, sync.current_thread_id())
			support.sender_destroy(&tracked.dropped)
			free(tracked, support.process_allocator())
		},
	}

	allocator := support.process_allocator()
	dropped, drops := support.channel_make(int, allocator = allocator)
	defer support.receiver_destroy(&drops)
	called, calls := support.channel_make(int, allocator = allocator)
	defer support.receiver_destroy(&calls)
	pacer, err := frame_pacer_with_source(
		nil,
		proc(
			vsyncs: Vsyncs,
			limit: Maybe(Limit),
			dropped: support.Sender(int),
		) -> (
			source: ^Vsync_Source,
			err: mln_style.Error,
		) {
			choreographer := platform_vsync_source_create(vsyncs, limit) or_return
			tracked := new(Tracked, support.process_allocator())
			tracked^ = {
				vsync_source = {vtable = &tracked_vtable},
				source = choreographer,
				dropped = dropped,
			}
			return &tracked.vsync_source, nil
		},
		dropped,
		allocator,
	)
	if !testing.expectf(t, err == nil, "%v", err) do return

	// The waiter releases the test's only reference to the pacer, whose last one the looper
	// thread then holds while it reports the vsync.
	Releaser :: struct {
		mutex:  sync.Mutex,
		pacer:  ^Frame_Pacer, // guarded by mutex. Strong, or nil.
		called: support.Sender(int), // Owned.
	}
	releaser := Releaser {
		pacer  = pacer,
		called = called,
	}
	defer support.sender_destroy(&releaser.called)
	waiter := refresh_waiter_from_closure(support.closure_create(&releaser, proc(env: rawptr, _: time.Duration) {
				self := (^^Releaser)(env)^
				support.sender_send(self.called, sync.current_thread_id())
				sync.mutex_lock(&self.mutex)
				pacer := self.pacer
				self.pacer = nil
				sync.mutex_unlock(&self.mutex)
				support.arc_release(pacer)
			}, allocator), allocator)
	defer refresh_waiter_release(waiter)
	{
		sync.guard(&releaser.mutex)
		frame_pacer_request(releaser.pacer, waiter)
	}
	callback_thread, callback_ok := support.receiver_recv(calls)
	testing.expect(t, callback_ok, "the pacer calls back")
	drop_thread, drop_ok := support.receiver_recv(drops)
	testing.expect(t, drop_ok, "the source drops")
	testing.expect_value(t, drop_thread, callback_thread)
	sync.guard(&releaser.mutex)
	testing.expect(t, releaser.pacer == nil)
}
