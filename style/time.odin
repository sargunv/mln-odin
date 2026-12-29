package mln_style

import "base:intrinsics"
import "core:sync"
import "core:time"
import "mln:sys/platform"

// The clocks. This file is the only place where library code reads a clock.

// A clock, which tests and render_test advance by hand. Crosses threads.
Held_Clock :: struct {
	mutex: sync.Mutex,
	now:   time.Tick, // guarded by mutex
}

// The clock that code reads: nil is the system clock, so the zero `Clock` is
// the default.
Clock :: union {
	^Held_Clock,
}

// The time on `c`: a held clock's reading, or the system's monotonic clock for
// nil.
clock_now :: proc(c_: Clock) -> time.Tick {
	if held, ok := c_.(^Held_Clock); ok && held != nil {
		sync.mutex_guard(&held.mutex)
		return held.now
	}
	return platform.clock_now()
}

// Moves the clock on by `d`.
held_clock_advance :: proc(h: ^Held_Clock, d: time.Duration) {
	sync.mutex_guard(&h.mutex)
	h.now = time.tick_add(h.now, d)
}

// Process-wide origin for signed-nanosecond timestamps shared between the
// host clock (`clock_now_ns` / `map_time_point_ns`) and plugin frame clocks
// (`Frame_Info.time_point_ns` / `evaluate_cx_time_point_ns`).
@(private = "file")
clock_origin_once: sync.Once
// Set once, under `clock_origin_once`.
@(private = "file")
clock_origin_tick: time.Tick

// The origin, read from the system clock on the first call, once.
@(private = "file")
clock_origin :: proc() -> time.Tick {
	sync.once_do(&clock_origin_once, proc() {clock_origin_tick = clock_now(nil)})
	return clock_origin_tick
}

// Converts `instant` to signed nanoseconds relative to the process-wide
// monotonic origin. Instants earlier than the origin return negative values.
@(require_results)
instant_to_ns :: proc(instant: time.Tick) -> i64 {
	origin := clock_origin()
	if instant._nsec >= origin._nsec {
		return intrinsics.saturating_sub(instant._nsec, origin._nsec)
	}
	return -intrinsics.saturating_sub(origin._nsec, instant._nsec)
}

// Returns the current monotonic clock timestamp in signed nanoseconds
// relative to the same process-wide origin as `instant_to_ns`.
@(require_results)
clock_now_ns :: proc() -> i64 {
	return instant_to_ns(clock_now(nil))
}
