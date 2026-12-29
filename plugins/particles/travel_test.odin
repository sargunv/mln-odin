#+test
#+private file
package mln_plugins_particles

import "core:c/libc"
import "core:math"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

BOX_PX :: f64(1000.0)
FRAME_NS :: i64(16_666_667)

rates :: proc(speed: f64) -> Rates {
	return {axis_px_s = {0.0, 0.0, -speed}, scatter_px_s = 0.1 * speed, spin_turns_s = 0.25}
}

clock :: proc(elapsed_ns: i64) -> Sim_Time {
	return Sim_Time_Clock{elapsed_ns = elapsed_ns}
}

// How far `b` is from `a` in a wrapped total, the short way round.
wrapped_step :: proc(a, b: f64) -> f64 {
	return support.rem_euclid(b - a + 0.5 * WRAP, WRAP) - 0.5 * WRAP
}

@(test)
travel__tests__sim_time_is_the_fixed_time_then_the_clock_then_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, sim_time_make(12.25, 5), Sim_Time_Fixed{secs = 12.25})
	testing.expect_value(t, sim_time_make(nil, 5), Sim_Time_Clock{elapsed_ns = 5})
	testing.expect_value(t, sim_time_make(nil, nil), Sim_Time_Fixed{secs = 0.0})
}

@(test)
travel__tests__a_layer_added_later_is_in_step_with_one_that_moved_since_the_origin :: proc(t: ^testing.T) {
	testkit.begin(t)
	early_travel: Travel
	start := i64(3_600_000_000_000)
	for frame in i64(0) ..< 600 {
		travel_advance(&early_travel, rates(500.0), clock(start + frame * FRAME_NS), BOX_PX)
	}
	now := clock(start + 600 * FRAME_NS)
	early := travel_advance(&early_travel, rates(500.0), now, BOX_PX)
	late_travel: Travel
	late := travel_advance(&late_travel, rates(500.0), now, BOX_PX)

	for a, i in early.axis_box {
		b := late.axis_box[i]
		testkit.expect_relative_eq(t, wrapped_step(a, b), 0.0, epsilon = 1e-9)
	}
	testkit.expect_relative_eq(t, wrapped_step(early.scatter_box, late.scatter_box), 0.0, epsilon = 1e-9)
	testkit.expect_relative_eq(t, wrapped_step(early.spin_turns, late.spin_turns), 0.0, epsilon = 1e-9)
	testing.expect_value(t, early.wander_s, late.wander_s)
}

@(test)
travel__tests__a_change_of_speed_moves_particles_one_frame_at_the_old_speed :: proc(t: ^testing.T) {
	testkit.begin(t)
	travel: Travel
	start := i64(3_600_000_000_000)
	before := travel_advance(&travel, rates(500.0), clock(start), BOX_PX)
	after := travel_advance(&travel, rates(50.0), clock(start + FRAME_NS), BOX_PX)
	next := travel_advance(&travel, rates(50.0), clock(start + 2 * FRAME_NS), BOX_PX)

	frame_s := f64(FRAME_NS) * 1e-9
	testkit.expect_relative_eq(
		t,
		wrapped_step(before.axis_box[2], after.axis_box[2]),
		-500.0 * frame_s / BOX_PX,
		epsilon = 1e-9,
	)
	testkit.expect_relative_eq(
		t,
		wrapped_step(after.axis_box[2], next.axis_box[2]),
		-50.0 * frame_s / BOX_PX,
		epsilon = 1e-9,
	)
}

@(test)
travel__tests__a_resize_moves_particles_one_frame_at_the_new_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	travel: Travel
	start := i64(3_600_000_000_000)
	before := travel_advance(&travel, rates(500.0), clock(start), BOX_PX)
	after := travel_advance(&travel, rates(500.0), clock(start + FRAME_NS), 2.0 * BOX_PX)

	frame_s := f64(FRAME_NS) * 1e-9
	testkit.expect_relative_eq(
		t,
		wrapped_step(before.axis_box[2], after.axis_box[2]),
		-500.0 * frame_s / (2.0 * BOX_PX),
		epsilon = 1e-9,
	)
}

@(test)
travel__tests__totals_stay_below_the_wrap_however_long_the_clock_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	travel: Travel
	year_ns := i64(365 * 24 * 3_600_000_000_000)
	travel_advance(&travel, rates(10_000.0), clock(year_ns), BOX_PX)
	totals := travel_advance(&travel, rates(10_000.0), clock(year_ns + FRAME_NS), BOX_PX)

	for total in ([?]f64{totals.axis_box[2], totals.scatter_box, totals.spin_turns, totals.wander_s}) {
		testing.expectf(t, 0.0 <= total && total < WRAP, "%v is outside [0, %v)", total, WRAP)
	}
}

@(test)
travel__tests__a_fixed_time_is_the_closed_form_and_the_clock_starts_over_after_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	travel: Travel
	travel_advance(&travel, rates(500.0), clock(1_000_000_000), BOX_PX)
	travel_advance(&travel, rates(50.0), clock(2_000_000_000), BOX_PX)

	frozen := travel_advance(&travel, rates(50.0), Sim_Time_Fixed{secs = 12.5}, BOX_PX)
	testing.expect_value(t, frozen, totals_after(rates(50.0), 12.5, BOX_PX))

	resumed := travel_advance(&travel, rates(50.0), clock(3_000_000_000), BOX_PX)
	testing.expect_value(t, resumed, totals_after(rates(50.0), 3.0, BOX_PX))
}

@(test)
travel__tests__spin_settles_over_the_first_turn_and_stays_settled :: proc(t: ^testing.T) {
	testkit.begin(t)
	travel: Travel
	spinning := Rates {
		spin_turns_s = 0.5,
	}
	testing.expect_value(t, travel_advance(&travel, spinning, Sim_Time_Fixed{secs = 0.0}, BOX_PX).spin_settle, 0.0)
	testing.expect_value(t, travel_advance(&travel, spinning, Sim_Time_Fixed{secs = 1.0}, BOX_PX).spin_settle, 0.5)

	travel_advance(&travel, spinning, clock(0), BOX_PX)
	travel_advance(&travel, Rates{}, clock(4_000_000_000), BOX_PX)
	testing.expect_value(t, travel_advance(&travel, Rates{}, clock(8_000_000_000), BOX_PX).spin_settle, 1.0)
}

@(test)
travel__tests__scatter_share_makes_the_widest_angle_the_spread_up_to_a_right_angle :: proc(t: ^testing.T) {
	testkit.begin(t)
	for spread_deg in ([?]f64{0.0, 5.0, 18.0, 45.0, 90.0}) {
		s := scatter_share(spread_deg)
		testkit.expect_relative_eq(t, math.to_degrees(libc.asin(s / (1.0 - s))), spread_deg, epsilon = 1e-9)
	}
	testing.expect_value(t, scatter_share(180.0), 1.0)
}
