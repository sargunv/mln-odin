#+test
#+private file
package mln_style

import "core:testing"
import "core:time"
import "mln:support/testkit"

@(test)
port__time__a_held_clock_moves_only_by_hand :: proc(t: ^testing.T) {
	testkit.begin(t)
	held := Held_Clock {
		now = clock_now(nil),
	}
	start := clock_now(&held)
	testing.expect_value(t, clock_now(&held), start)
	held_clock_advance(&held, 3 * time.Second)
	testing.expect_value(t, time.tick_diff(start, clock_now(&held)), 3 * time.Second)
}

@(test)
port__time__nanoseconds_count_from_one_origin :: proc(t: ^testing.T) {
	testkit.begin(t)
	before := clock_now_ns()
	now := clock_now(nil)
	at := instant_to_ns(now)
	after := clock_now_ns()
	testing.expect(t, before <= at && at <= after)
	testing.expect_value(t, instant_to_ns(time.tick_add(now, time.Second)), at + 1_000_000_000)
	testing.expect_value(t, instant_to_ns(time.tick_add(now, -time.Hour)), at - 3_600_000_000_000)
	// Past what an i64 of nanoseconds holds: it saturates.
	testing.expect(t, instant_to_ns(time.Tick{_nsec = min(i64)}) >= -max(i64))
}
