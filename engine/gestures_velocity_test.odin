#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support/testkit"

// Free it with `velocity_tracker_destroy`.
tracker :: proc(samples: [][2]f64) -> Velocity_Tracker {
	tracker := velocity_tracker_default()
	for sample in samples {
		velocity_tracker_add(&tracker, sample[0], sample[1])
	}
	return tracker
}

@(test)
gestures__velocity__tests__steady_motion_reads_its_speed :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 2 px per 8 ms: 250 px/s.
	samples: [10][2]f64
	for &sample, i in samples {
		sample = {f64(i) * 8.0, f64(i) * 2.0}
	}
	tracked := tracker(samples[:])
	defer velocity_tracker_destroy(&tracked)
	testkit.expect_abs_diff_eq(
		t,
		velocity_tracker_velocity(&tracked, samples[len(samples) - 1][0]),
		250.0,
		epsilon = 1e-6,
	)
}

@(test)
gestures__velocity__tests__speeding_up_reads_the_average_not_the_final_slope :: proc(t: ^testing.T) {
	testkit.begin(t)
	// x = t² / 100 over 0..80 ms: 64 px in 80 ms is 800 px/s, though the
	// final slope is 1600 px/s.
	samples: [11][2]f64
	for &sample, i in samples {
		at := f64(i) * 8.0
		sample = {at, at * at / 100.0}
	}
	tracked := tracker(samples[:])
	defer velocity_tracker_destroy(&tracked)
	testkit.expect_abs_diff_eq(t, velocity_tracker_velocity(&tracked, 80.0), 800.0, epsilon = 1e-6)
}

@(test)
gestures__velocity__tests__braking_never_reads_backwards :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 50 px in 16 ms, then 2 px more 8 ms later, released 1 ms after: a
	// least-squares quadratic reads about -2750 px/s here.
	tracked := tracker({{0.0, 0.0}, {16.0, 50.0}, {24.0, 52.0}})
	defer velocity_tracker_destroy(&tracked)
	testkit.expect_abs_diff_eq(t, velocity_tracker_velocity(&tracked, 25.0), f64(52.0) / f64(0.025), epsilon = 1e-6)
}

@(test)
gestures__velocity__tests__only_the_last_100_ms_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Fast for a second, then 100 px/s over the last 100 ms.
	samples: [110][2]f64
	for &sample, i in samples[:100] {
		sample = {f64(i) * 10.0, f64(i) * 50.0}
	}
	base := samples[99][1]
	for i in 1 ..= 10 {
		samples[99 + i] = {990.0 + f64(i) * 10.0, base + f64(i)}
	}
	tracked := tracker(samples[:])
	defer velocity_tracker_destroy(&tracked)
	testkit.expect_abs_diff_eq(
		t,
		velocity_tracker_velocity(&tracked, samples[len(samples) - 1][0]),
		100.0,
		epsilon = 1e-6,
	)
}

@(test)
gestures__velocity__tests__holding_still_has_no_velocity :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 20 px per 8 ms: 2500 px/s.
	samples: [10][2]f64
	for &sample, i in samples {
		sample = {f64(i) * 8.0, f64(i) * 20.0}
	}
	tracked := tracker(samples[:])
	defer velocity_tracker_destroy(&tracked)
	testkit.expect_abs_diff_eq(t, velocity_tracker_velocity(&tracked, 72.0), 2500.0, epsilon = 1e-6)
	// A short pause before the release slows it: 180 px in 102 ms.
	testkit.expect_abs_diff_eq(t, velocity_tracker_velocity(&tracked, 102.0), f64(180.0) / f64(0.102), epsilon = 1e-6)
	// Released 50 ms after the last move: none.
	testing.expect_value(t, velocity_tracker_velocity(&tracked, 122.0), 0.0)
}

@(test)
gestures__velocity__tests__a_lone_sample_has_no_velocity :: proc(t: ^testing.T) {
	testkit.begin(t)
	lone := tracker({{0.0, 5.0}})
	defer velocity_tracker_destroy(&lone)
	testing.expect_value(t, velocity_tracker_velocity(&lone, 0.0), 0.0)
	testing.expect_value(t, velocity_tracker_velocity(&lone, 8.0), 0.0)
	none := tracker({})
	defer velocity_tracker_destroy(&none)
	testing.expect_value(t, velocity_tracker_velocity(&none, 0.0), 0.0)
}

@(test)
gestures__velocity__tests__samples_at_one_time_coalesce_and_earlier_ones_restart :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The later value at 8 ms counts: 2 px in 8 ms, not 1.
	coalesced := tracker({{0.0, 0.0}, {8.0, 1.0}, {8.0, 2.0}})
	defer velocity_tracker_destroy(&coalesced)
	testkit.expect_abs_diff_eq(t, velocity_tracker_velocity(&coalesced, 8.0), 250.0, epsilon = 1e-6)
	// A sample before the newest one starts over: alone, it has no
	// velocity, and the next one moves from it, 2 px in 8 ms.
	tracked := tracker({{0.0, 0.0}, {8.0, 1.0}, {4.0, 2.0}})
	defer velocity_tracker_destroy(&tracked)
	testing.expect_value(t, velocity_tracker_velocity(&tracked, 4.0), 0.0)
	velocity_tracker_add(&tracked, 12.0, 4.0)
	testkit.expect_abs_diff_eq(t, velocity_tracker_velocity(&tracked, 12.0), 250.0, epsilon = 1e-6)
}

@(test)
gestures__velocity__tests__history_keeps_the_window_and_where_it_starts :: proc(t: ^testing.T) {
	testkit.begin(t)
	samples: [300][2]f64
	for &sample, i in samples {
		sample = {f64(i), f64(i)}
	}
	tracked := tracker(samples[:])
	defer velocity_tracker_destroy(&tracked)
	if testing.expect(t, len(tracked.samples) > 0) {
		testing.expect_value(t, tracked.samples[0], [2]f64{199.0, 199.0})
	}
	testing.expect_value(t, len(tracked.samples), 101)
	testkit.expect_abs_diff_eq(t, velocity_tracker_velocity(&tracked, 299.0), 1000.0, epsilon = 1e-6)
}
