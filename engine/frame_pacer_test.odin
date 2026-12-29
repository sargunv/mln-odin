#+test
#+private file
package mln_engine

import "base:runtime"
import "core:slice"
import "core:sync"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The throttle's grid, and the pacer's requests and limits with a fake
// source that the tests refresh.

// How many of the refreshes at `display_rate` over `seconds` a limit of
// `limit` frames per second admits, with each refresh `jitter` early or late
// in turn.
admitted :: proc(
	t: ^testing.T,
	limit: Maybe(u32),
	display_rate: u32,
	seconds: u32,
	jitter: time.Duration,
	loc := #caller_location,
) -> u32 {
	throttle_limit: Maybe(Limit)
	if frames_per_second, ok := limit.?; ok {
		throttle_limit = limit_make(frames_per_second)
		testing.expect(t, throttle_limit != nil, loc = loc)
	}
	throttle := Throttle {
		limit = throttle_limit,
	}
	period := time.Second / time.Duration(display_rate)
	start := 1000 * time.Second
	count: u32
	for refresh in 0 ..< display_rate * seconds {
		ideal := start + period * time.Duration(refresh)
		time_ := ideal + jitter if refresh % 2 == 0 else ideal - jitter
		if throttle_admit(&throttle, time_) {
			count += 1
		}
	}
	return count
}

// Without a limit, or with one at or above the display's rate, every
// refresh calls back, however it jitters.
@(test)
frame_pacer__tests__a_limit_at_or_above_the_display_rate_takes_every_refresh :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		limit:        Maybe(u32),
		display_rate: u32,
		jitter:       time.Duration,
	}
	for c in ([]Case{{nil, 60, 0}, {nil, 240, 1 * time.Millisecond}, {60, 60, 500 * time.Microsecond}, {120, 120, 300 * time.Microsecond}, {120, 60, 500 * time.Microsecond}}) {
		frames := admitted(t, c.limit, c.display_rate, 10, c.jitter)
		testing.expectf(t, frames == c.display_rate * 10, "%v on a %d Hz display", c.limit, c.display_rate)
	}
}

@(test)
frame_pacer__tests__a_limit_below_the_display_rate_calls_back_up_to_its_rate :: proc(t: ^testing.T) {
	testkit.begin(t)
	for c in ([][2]u32{{30, 60}, {55, 60}, {50, 120}, {60, 144}, {1, 60}, {59, 60}, {45, 120}}) {
		limit, display_rate := c[0], c[1]
		frames := admitted(t, limit, display_rate, 10, 200 * time.Microsecond)
		// At most one frame more than the limit, and no fewer than taking
		// every nth refresh, for the smallest n that stays within it.
		floor := display_rate / ((display_rate + limit - 1) / limit)
		testing.expectf(t, frames <= limit * 10 + 1, "%d frames at %d on a %d Hz display", frames, limit, display_rate)
		testing.expectf(t, frames >= floor * 10, "%d frames at %d on a %d Hz display", frames, limit, display_rate)
	}
}

@(test)
frame_pacer__tests__an_early_refresh_waits_for_the_next :: proc(t: ^testing.T) {
	testkit.begin(t)
	throttle := Throttle {
		limit = limit_make(30),
	}
	testing.expect(t, throttle_admit(&throttle, 1000 * time.Millisecond))
	testing.expect(t, !throttle_admit(&throttle, 1016 * time.Millisecond))
	// Within the slack before the grid's next point, at 1033.3 ms.
	testing.expect(t, throttle_admit(&throttle, 1031 * time.Millisecond))
	testing.expect(t, !throttle_admit(&throttle, 1050 * time.Millisecond))
	testing.expect(t, throttle_admit(&throttle, 1066 * time.Millisecond))
}

@(test)
frame_pacer__tests__an_idle_spell_or_a_clock_that_moves_backward_starts_the_grid_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	throttle := Throttle {
		limit = limit_make(10),
	}
	testing.expect(t, throttle_admit(&throttle, 1000 * time.Millisecond))
	// Over a period past the grid's next point.
	testing.expect(t, throttle_admit(&throttle, 5000 * time.Millisecond))
	testing.expect(t, !throttle_admit(&throttle, 5050 * time.Millisecond))
	testing.expect(t, throttle_admit(&throttle, 100 * time.Millisecond))
	testing.expect(t, !throttle_admit(&throttle, 150 * time.Millisecond))
	testing.expect(t, throttle_admit(&throttle, 195 * time.Millisecond))
}

@(test)
frame_pacer__tests__a_new_limit_counts_from_the_last_callback :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A higher limit lets the next refresh come sooner.
	throttle := Throttle {
		limit = limit_make(10),
	}
	testing.expect(t, throttle_admit(&throttle, 1000 * time.Millisecond))
	throttle_set_limit(&throttle, limit_make(60))
	testing.expect(t, !throttle_admit(&throttle, 1008 * time.Millisecond))
	testing.expect(t, throttle_admit(&throttle, 1016 * time.Millisecond))
	testing.expect(t, !throttle_admit(&throttle, 1025 * time.Millisecond))
	testing.expect(t, throttle_admit(&throttle, 1033 * time.Millisecond))

	// A lower limit skips the refreshes that the old one took.
	throttle_set_limit(&throttle, limit_make(10))
	testing.expect(t, !throttle_admit(&throttle, 1050 * time.Millisecond))
	testing.expect(t, !throttle_admit(&throttle, 1116 * time.Millisecond))
	testing.expect(t, throttle_admit(&throttle, 1133 * time.Millisecond))

	// Without a limit, every refresh calls back, and a limit set after them
	// counts from the last.
	throttle_set_limit(&throttle, nil)
	testing.expect(t, throttle_admit(&throttle, 1150 * time.Millisecond))
	testing.expect(t, throttle_admit(&throttle, 1166 * time.Millisecond))
	throttle_set_limit(&throttle, limit_make(30))
	testing.expect(t, !throttle_admit(&throttle, 1183 * time.Millisecond))
	testing.expect(t, throttle_admit(&throttle, 1200 * time.Millisecond))
}

// A host's source can report refreshes at the end of `time.Duration`'s range;
// the first calls back, and later ones and a new limit don't overflow.
@(test)
frame_pacer__tests__refreshes_at_the_end_of_the_clock_are_taken :: proc(t: ^testing.T) {
	testkit.begin(t)
	throttle := Throttle {
		limit = limit_make(60),
	}
	testing.expect(t, throttle_admit(&throttle, max(time.Duration)))
	throttle_admit(&throttle, max(time.Duration))
	throttle_set_limit(&throttle, limit_make(30))
	throttle_admit(&throttle, max(time.Duration))
}

@(test)
frame_pacer__tests__a_limit_set_before_any_callback_takes_the_next_refresh :: proc(t: ^testing.T) {
	testkit.begin(t)
	throttle := Throttle {
		limit = nil,
	}
	throttle_set_limit(&throttle, limit_make(30))
	testing.expect(t, throttle_admit(&throttle, 1000 * time.Millisecond))
	testing.expect(t, !throttle_admit(&throttle, 1016 * time.Millisecond))
}

// A display that the test refreshes.
Fake_Display :: struct {
	using arc:       support.Arc,
	// Owned. Set once, as the source is made; nil before.
	vsyncs:          Vsyncs,
	scheduled_mutex: sync.Mutex,
	// How many refreshes the pacer scheduled that the test hasn't sent.
	scheduled:       u32, // guarded by scheduled_mutex
	limits_mutex:    sync.Mutex,
	// The limits that the pacer told the source of after it created it.
	limits:          [dynamic]Maybe(Limit), // guarded by limits_mutex; Owned
	dropped_mutex:   sync.Mutex,
	dropped:         bool, // guarded by dropped_mutex
}

fake_display_destroy :: proc(self: ^Fake_Display) {
	vsyncs_destroy(&self.vsyncs)
	delete(self.limits)
}

Fake_Source :: struct {
	vsync_source: Vsync_Source,
	display:      ^Fake_Display, // Strong.
	allocator:    runtime.Allocator, // the box's allocator
}

@(rodata)
fake_source_vtable := Vsync_Source_VTable {
	schedule  = fake_source_schedule,
	set_limit = fake_source_set_limit,
	destroy   = fake_source_destroy,
}

fake_source_schedule :: proc(self: ^Vsync_Source) {
	display := container_of(self, Fake_Source, "vsync_source").display
	sync.mutex_lock(&display.scheduled_mutex)
	defer sync.mutex_unlock(&display.scheduled_mutex)
	display.scheduled += 1
}

fake_source_set_limit :: proc(self: ^Vsync_Source, limit: Maybe(Limit)) {
	display := container_of(self, Fake_Source, "vsync_source").display
	sync.mutex_lock(&display.limits_mutex)
	defer sync.mutex_unlock(&display.limits_mutex)
	append(&display.limits, limit)
}

// Notes that the source is gone, then frees it.
fake_source_destroy :: proc(self: ^Vsync_Source) {
	source := container_of(self, Fake_Source, "vsync_source")
	sync.mutex_lock(&source.display.dropped_mutex)
	source.display.dropped = true
	sync.mutex_unlock(&source.display.dropped_mutex)
	support.arc_release(source.display)
	free(source, source.allocator)
}

// Sends the refresh that the pacer scheduled at `time_`.
fake_display_refresh :: proc(t: ^testing.T, self: ^Fake_Display, time_: time.Duration, loc := #caller_location) {
	sync.mutex_lock(&self.scheduled_mutex)
	scheduled := self.scheduled > 0
	if scheduled {
		self.scheduled -= 1
	}
	sync.mutex_unlock(&self.scheduled_mutex)
	if !testing.expect(t, scheduled, "the pacer scheduled no refresh", loc = loc) {
		return
	}
	if testing.expect(t, self.vsyncs != nil, loc = loc) {
		vsyncs_vsync(&self.vsyncs, time_)
	}
}

fake_display_scheduled :: proc(self: ^Fake_Display) -> u32 {
	sync.mutex_lock(&self.scheduled_mutex)
	defer sync.mutex_unlock(&self.scheduled_mutex)
	return self.scheduled
}

Calls :: ^Shared_Calls

Shared_Calls :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	calls:     [dynamic]Calls_Call, // guarded by mutex; Owned
}

// A call of the waiter `waiter`, with a refresh at `time`.
Calls_Call :: struct {
	waiter: u32,
	time:   time.Duration,
}

// Release it with `support.arc_release`.
calls_make :: proc() -> Calls {
	return support.arc_create(Shared_Calls{calls = make([dynamic]Calls_Call)}, proc(self: ^Shared_Calls) {
		delete(self.calls)
	})
}

calls_push :: proc(calls: Calls, call: Calls_Call) {
	sync.mutex_lock(&calls.mutex)
	defer sync.mutex_unlock(&calls.mutex)
	append(&calls.calls, call)
}

calls_len :: proc(calls: Calls) -> int {
	sync.mutex_lock(&calls.mutex)
	defer sync.mutex_unlock(&calls.mutex)
	return len(calls.calls)
}

expect_calls :: proc(t: ^testing.T, calls: Calls, expected: []Calls_Call, loc := #caller_location) {
	sync.mutex_lock(&calls.mutex)
	defer sync.mutex_unlock(&calls.mutex)
	if testing.expect_value(t, len(calls.calls), len(expected), loc) {
		for call, i in calls.calls {
			testing.expect_value(t, call, expected[i], loc)
		}
	}
}

// A pacer on a fake display, which records each call to its waiters. Release
// each with `support.arc_release`.
fake_pacer :: proc(
	t: ^testing.T,
	limit: Maybe(Limit),
	loc := #caller_location,
) -> (
	pacer: ^Frame_Pacer,
	display: ^Fake_Display,
	calls: Calls,
) {
	display = support.arc_create(Fake_Display{limits = make([dynamic]Maybe(Limit))}, fake_display_destroy)
	source :: proc(
		vsyncs: Vsyncs,
		_: Maybe(Limit),
		display: ^Fake_Display,
	) -> (
		source: ^Vsync_Source,
		err: mln_style.Error,
	) {
		display.vsyncs = vsyncs
		fake := new(Fake_Source)
		fake^ = {
			vsync_source = {vtable = &fake_source_vtable},
			display = support.arc_clone(display),
			allocator = context.allocator,
		}
		return &fake.vsync_source, nil
	}
	err: mln_style.Error
	pacer, err = frame_pacer_with_source(limit, source, display)
	testing.expect(t, err == nil, loc = loc)
	return pacer, display, calls_make()
}

// A waiter, `id`, that records its calls in `calls`. Release it with
// `refresh_waiter_release`.
waiter :: proc(id: u32, calls: Calls) -> ^Refresh_Waiter {
	Waiter_Env :: struct {
		id:    u32,
		calls: Calls, // Strong.
	}
	return refresh_waiter_from_closure(
		support.closure_create(
			Waiter_Env{id = id, calls = support.arc_clone(calls)},
			proc(env: rawptr, time_: time.Duration) {
				env := (^Waiter_Env)(env)
				calls_push(env.calls, {env.id, time_})
			},
			proc(env: ^Waiter_Env) {support.arc_release(env.calls)},
		),
	)
}

waiting :: proc(pacer: ^Frame_Pacer) -> int {
	sync.mutex_lock(&pacer.state_mutex)
	defer sync.mutex_unlock(&pacer.state_mutex)
	return len(pacer.state.waiting)
}

// The waiters called, in order, in temp memory.
ids :: proc(calls: Calls) -> []u32 {
	sync.mutex_lock(&calls.mutex)
	defer sync.mutex_unlock(&calls.mutex)
	called := make([]u32, len(calls.calls), context.temp_allocator)
	for call, i in calls.calls {
		called[i] = call.waiter
	}
	return called
}

@(test)
frame_pacer__tests__requests_share_one_refresh_until_it_comes :: proc(t: ^testing.T) {
	testkit.begin(t)
	pacer, display, calls := fake_pacer(t, nil)
	defer support.arc_release(calls)
	defer support.arc_release(display)
	defer support.arc_release(pacer)
	one, two := waiter(1, calls), waiter(2, calls)
	defer refresh_waiter_release(one)
	defer refresh_waiter_release(two)
	frame_pacer_request(pacer, one)
	frame_pacer_request(pacer, two)
	frame_pacer_request(pacer, one)
	testing.expect_value(t, fake_display_scheduled(display), 1)
	testing.expect_value(t, waiting(pacer), 2)
	fake_display_refresh(t, display, 1 * time.Second)
	expect_calls(t, calls, {{1, 1 * time.Second}, {2, 1 * time.Second}})
	// Nothing asked for another.
	testing.expect_value(t, fake_display_scheduled(display), 0)
	three := waiter(3, calls)
	defer refresh_waiter_release(three)
	frame_pacer_request(pacer, three)
	testing.expect_value(t, fake_display_scheduled(display), 1)
}

@(test)
frame_pacer__tests__a_request_from_the_callback_waits_for_the_next_refresh :: proc(t: ^testing.T) {
	testkit.begin(t)
	pacer, display, calls := fake_pacer(t, limit_make(30))
	defer support.arc_release(calls)
	defer support.arc_release(display)
	defer support.arc_release(pacer)
	second := waiter(2, calls)
	defer refresh_waiter_release(second)
	First_Env :: struct {
		pacer:  support.Weak(Frame_Pacer), // Weak.
		second: ^Refresh_Waiter, // Strong.
		calls:  Calls, // Strong.
	}
	first := refresh_waiter_from_closure(
		support.closure_create(
			First_Env {
				pacer = support.arc_downgrade(pacer),
				second = refresh_waiter_retain(second),
				calls = support.arc_clone(calls),
			},
			proc(env: rawptr, time_: time.Duration) {
				env := (^First_Env)(env)
				calls_push(env.calls, {1, time_})
				if pacer := support.weak_upgrade(env.pacer); pacer != nil {
					defer support.arc_release(pacer)
					frame_pacer_request(pacer, env.second)
				}
			},
			proc(env: ^First_Env) {
				support.weak_release(&env.pacer)
				refresh_waiter_release(env.second)
				support.arc_release(env.calls)
			},
		),
	)
	defer refresh_waiter_release(first)
	frame_pacer_request(pacer, first)
	fake_display_refresh(t, display, 1000 * time.Millisecond)
	testing.expect_value(t, fake_display_scheduled(display), 1)
	testing.expect_value(t, waiting(pacer), 1)
	// The limit skips the next refresh, and takes the one after.
	fake_display_refresh(t, display, 1016 * time.Millisecond)
	fake_display_refresh(t, display, 1033 * time.Millisecond)
	expect_calls(t, calls, {{1, 1000 * time.Millisecond}, {2, 1033 * time.Millisecond}})
	testing.expect_value(t, fake_display_scheduled(display), 0)
}

@(test)
frame_pacer__tests__a_refresh_that_the_limit_skips_schedules_the_next :: proc(t: ^testing.T) {
	testkit.begin(t)
	pacer, display, calls := fake_pacer(t, limit_make(30))
	defer support.arc_release(calls)
	defer support.arc_release(display)
	defer support.arc_release(pacer)
	one := waiter(1, calls)
	defer refresh_waiter_release(one)
	frame_pacer_request(pacer, one)
	fake_display_refresh(t, display, 1000 * time.Millisecond)
	frame_pacer_request(pacer, one)
	fake_display_refresh(t, display, 1016 * time.Millisecond)
	testing.expect_value(t, calls_len(calls), 1)
	testing.expect_value(t, fake_display_scheduled(display), 1)
	fake_display_refresh(t, display, 1033 * time.Millisecond)
	testing.expectf(t, slice.equal(ids(calls), []u32{1, 1}), "ids %v", ids(calls))
	testing.expect_value(t, fake_display_scheduled(display), 0)
}

@(test)
frame_pacer__tests__a_new_limit_reaches_the_source_and_the_refresh_on_its_way :: proc(t: ^testing.T) {
	testkit.begin(t)
	pacer, display, calls := fake_pacer(t, nil)
	defer support.arc_release(calls)
	defer support.arc_release(display)
	defer support.arc_release(pacer)
	one := waiter(1, calls)
	defer refresh_waiter_release(one)
	frame_pacer_request(pacer, one)
	fake_display_refresh(t, display, 1000 * time.Millisecond)
	frame_pacer_request(pacer, one)
	frame_pacer_set_limit(pacer, limit_make(10))
	testing.expect_value(t, frame_pacer_limit(pacer), limit_make(10))
	sync.mutex_lock(&display.limits_mutex)
	if testing.expect_value(t, len(display.limits), 1) {
		testing.expect_value(t, display.limits[0], limit_make(10))
	}
	sync.mutex_unlock(&display.limits_mutex)
	fake_display_refresh(t, display, 1016 * time.Millisecond)
	testing.expect_value(t, calls_len(calls), 1)
	fake_display_refresh(t, display, 1100 * time.Millisecond)
	testing.expect_value(t, calls_len(calls), 2)
}

@(test)
frame_pacer__tests__a_dropped_pacer_drops_its_source_and_ignores_its_refreshes :: proc(t: ^testing.T) {
	testkit.begin(t)
	pacer, display, calls := fake_pacer(t, nil)
	defer support.arc_release(calls)
	defer support.arc_release(display)
	one := waiter(1, calls)
	frame_pacer_request(pacer, one)
	refresh_waiter_release(one)
	support.arc_release(pacer)
	sync.mutex_lock(&display.dropped_mutex)
	testing.expect(t, display.dropped)
	sync.mutex_unlock(&display.dropped_mutex)
	fake_display_refresh(t, display, 1 * time.Second)
	testing.expect_value(t, calls_len(calls), 0)
}

// The result of `body`. A panic in it ends the process, so nothing returns
// `fallback`.
catch_callback :: proc(fallback: $R, body: proc() -> R) -> R {
	return body()
}

@(test)
frame_pacer__tests__catch_callback_returns_fallback_after_a_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, catch_callback(1, proc() -> int {return 0}), 0)
}

when ODIN_OS == .Darwin {
	// A pacer's display link calls its waiter back at the refresh after each
	// request, with and without a limit, on macOS from a pacer made off the
	// main thread, as the tests run. The test refreshes the link in place of
	// the display, which may sleep.
	@(test)
	frame_pacer__tests__a_display_link_calls_back_at_the_refresh_after_each_request :: proc(t: ^testing.T) {
		testkit.begin(t)
		for limit in ([]Maybe(Limit){nil, limit_make(30)}) {
			display_link_calls_back(t, limit)
		}
	}

	display_link_calls_back :: proc(t: ^testing.T, limit: Maybe(Limit)) {
		// A refresh of the display's can still be calling the waiter when the
		// test ends, so what the waiter holds outlives the test's allocator.
		context.allocator = support.process_allocator()
		refreshes := display_link_refreshes_make()
		pacer, err := frame_pacer_create(limit)
		if !testing.expect(t, err == nil) {
			return
		}
		defer support.arc_release(pacer)
		sender, called := support.channel_make(time.Duration)
		defer support.receiver_destroy(&called)
		waiter := refresh_waiter_from_closure(support.closure_create(sender, proc(env: rawptr, time_: time.Duration) {
					_ = support.sender_send((^support.Sender(time.Duration))(env)^, time_)
				}, support.sender_destroy))
		defer refresh_waiter_release(waiter)
		// The display's refreshes come at its uptime, after the test's.
		last: time.Duration
		for second in 1 ..= 3 {
			frame_pacer_request(pacer, waiter)
			given := time.Duration(second) * time.Second
			refresh_err := display_link_refreshes_refresh_when_scheduled(&refreshes, given)
			if !testing.expect(t, refresh_err == nil) {
				return
			}
			time_, ok := support.receiver_recv(called)
			if !testing.expect(t, ok, "the display link calls back") {
				return
			}
			testing.expectf(t, time_ == given || time_ > last, "%v after %v, given %v", time_, last, given)
			last = max(last, time_)
		}
	}

	// A pacer for a view must be made on the main thread, which the tests
	// don't run on.
	@(test)
	frame_pacer__tests__a_pacer_for_a_view_needs_the_main_thread :: proc(t: ^testing.T) {
		testkit.begin(t)
		// Not a view: the pacer checks the thread before it uses it.
		view := rawptr(uintptr(1))
		pacer, err := frame_pacer_for_view(view, nil)
		defer if pacer != nil {
			support.arc_release(pacer)
		}
		if testing.expect(t, err != nil) {
			testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_State)
		}
	}
}

// A source closure that fails makes no pacer, and its error comes
// back; the `Vsyncs` it owns reports to nothing.
@(test)
port__frame_pacer__a_source_that_fails_makes_no_pacer :: proc(t: ^testing.T) {
	testkit.begin(t)
	Failure :: enum {
		None,
		No_Display,
	}
	pacer, err := frame_pacer_with_source(
		nil,
		proc(vsyncs: Vsyncs, limit: Maybe(Limit)) -> (source: ^Vsync_Source, err: Failure) {
			owned := vsyncs
			defer vsyncs_destroy(&owned)
			vsyncs_vsync(&owned, 1 * time.Second)
			return nil, .No_Display
		},
	)
	testing.expect(t, pacer == nil)
	testing.expect_value(t, err, Failure.No_Display)
}

// The edges of a limit's grid. A refresh is on time from a tenth of
// the period before the grid's point, takes the grid's next point up to a whole
// period after it, and counts once.
@(test)
port__frame_pacer__the_edges_of_the_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	MS :: time.Millisecond
	testing.expect(t, limit_make(0) == nil)
	testing.expect_value(t, limit_make(60).?.period, 16_666_666)
	testing.expect_value(t, limit_make(60).?.frames_per_second, 60)
	throttle := Throttle {
		limit = limit_make(10),
	}
	testing.expect(t, throttle_admit(&throttle, 1000 * MS))
	testing.expect(t, !throttle_admit(&throttle, 1000 * MS))
	testing.expect(t, !throttle_admit(&throttle, 1090 * MS - 1))
	testing.expect(t, throttle_admit(&throttle, 1090 * MS))
	// The grid's next point is 1200 ms: one nanosecond less than a period after
	// it keeps the grid, and a whole period starts it again.
	testing.expect(t, throttle_admit(&throttle, 1300 * MS - 1))
	testing.expect(t, throttle_admit(&throttle, 1300 * MS))
	testing.expect(t, throttle_admit(&throttle, 1500 * MS))
	testing.expect(t, !throttle_admit(&throttle, 1590 * MS - 1))
	testing.expect(t, throttle_admit(&throttle, 1590 * MS))
}

// A refresh that nobody asked for calls nobody back, and the next
// request schedules one.
@(test)
port__frame_pacer__an_unasked_refresh_leaves_the_pacer_idle :: proc(t: ^testing.T) {
	testkit.begin(t)
	pacer, display, calls := fake_pacer(t, nil)
	defer support.arc_release(calls)
	defer support.arc_release(display)
	defer support.arc_release(pacer)
	if !testing.expect(t, display.vsyncs != nil) do return
	vsyncs_vsync(&display.vsyncs, 1 * time.Second)
	testing.expect_value(t, calls_len(calls), 0)
	testing.expect_value(t, fake_display_scheduled(display), 0)
	one := waiter(1, calls)
	defer refresh_waiter_release(one)
	frame_pacer_request(pacer, one)
	testing.expect_value(t, fake_display_scheduled(display), 1)
	fake_display_refresh(t, display, 2 * time.Second)
	expect_calls(t, calls, {{1, 2 * time.Second}})
}
