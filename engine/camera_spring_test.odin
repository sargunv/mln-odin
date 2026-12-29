#+test
#+private file
package mln_engine

import "core:math"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"

@(test)
camera__spring__tests__spring_boundary_conditions_and_damping_regimes :: proc(t: ^testing.T) {
	testkit.begin(t)
	for damping in ([3]f64{0.5, 1.0, 1.8}) {
		spring := Spring {
			response      = 320 * time.Millisecond,
			damping_ratio = damping,
		}
		testing.expect(t, spring_validate(spring) == nil)

		// Exact initial state at t = 0.
		x0, v0 := spring_sample(spring, 1.5, -2.0, 0.0)
		testkit.expect_abs_diff_eq(t, x0, 1.5, epsilon = 1e-12)
		testkit.expect_abs_diff_eq(t, v0, -2.0, epsilon = 1e-12)

		// Velocity matches finite-difference derivative of displacement.
		dt := f64(1e-6)
		_, v_mid := spring_sample(spring, 1.5, 3.0, 0.08)
		x_b, _ := spring_sample(spring, 1.5, 3.0, 0.08 + dt)
		x_c, _ := spring_sample(spring, 1.5, 3.0, 0.08 - dt)
		testkit.expect_abs_diff_eq(t, v_mid, (x_b - x_c) / (2.0 * dt), epsilon = 1e-4)

		// Settles cleanly within settling_duration.
		settle := spring_settling_duration(spring, 1.5, 3.0, 1e-3, 1e-2)
		testing.expect(t, settle > 0 && settle <= 8 * time.Second)
		x_end, v_end := spring_sample(spring, 1.5, 3.0, time.duration_seconds(settle))
		testing.expectf(t, abs(x_end) <= f64(1e-3) + f64(1e-9), "damping=%v: x_end=%v", damping, x_end)
		testing.expectf(t, abs(v_end) <= f64(1e-2) + f64(1e-9), "damping=%v: v_end=%v", damping, v_end)
	}

	// Critically damped spring from stationary release never overshoots zero.
	critical := SPRING_DEFAULT
	for step in 1 ..= 100 {
		time_ := f64(step) * 0.01
		x, _ := spring_sample(critical, 1.0, 0.0, time_)
		testing.expectf(t, x >= -1e-12, "critically damped spring overshot at t=%v: x=%v", time_, x)
	}

	// Underdamped spring from stationary release crosses zero.
	under := Spring {
		response      = 320 * time.Millisecond,
		damping_ratio = 0.4,
	}
	min_x := math.INF_F64
	for s in 1 ..= 100 {
		x, _ := spring_sample(under, 1.0, 0.0, f64(s) * 0.005)
		min_x = support.min_num(min_x, x)
	}
	testing.expectf(t, min_x < -0.1, "expected underdamped overshoot, got min_x=%v", min_x)
}

@(test)
camera__spring__tests__spring_peak_excursion_matches_sampled_maximum :: proc(t: ^testing.T) {
	testkit.begin(t)
	for damping in ([3]f64{0.6, 1.0, 1.5}) {
		spring := Spring {
			response      = 300 * time.Millisecond,
			damping_ratio = damping,
		}
		peak := spring_peak_excursion_from_velocity(spring, 10.0)
		sampled := f64(0.0)
		for s in 1 ..= 1000 {
			x, _ := spring_sample(spring, 0.0, 10.0, f64(s) * 0.001)
			sampled = support.max_num(sampled, abs(x))
		}
		testkit.expect_abs_diff_eq(t, peak, sampled, epsilon = 1e-3)
	}
}

@(test)
camera__spring__tests__rubber_band_is_monotonic_bounded_and_exactly_invertible :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := f64(0.75)
	c := f64(0.55)
	testing.expect_value(t, rubber_band(0.0, d, c), 0.0)
	testing.expect_value(t, rubber_band_inv(0.0, d, c), 0.0)

	// Slope near 0 equals resistance `c`.
	eps := f64(1e-6)
	testkit.expect_abs_diff_eq(t, rubber_band(eps, d, c) / eps, c, epsilon = 1e-4)

	// Strictly bounded below `d` even for huge pulls, and exact round-trip
	// for both positive and negative pulls.
	for pull in ([8]f64{-20.0, -3.0, -0.5, -0.05, 0.05, 0.5, 3.0, 20.0}) {
		displayed := rubber_band(pull, d, c)
		testing.expect(t, abs(displayed) < d)
		testing.expect_value(t, support.signum(displayed), support.signum(pull))
		recovered := rubber_band_inv(displayed, d, c)
		testkit.expect_abs_diff_eq(t, recovered, pull, epsilon = 1e-9)
	}

	// Disabled axis returns 0.
	testing.expect_value(t, rubber_band(5.0, 0.0, c), 0.0)
	testing.expect_value(t, rubber_band_inv(0.5, 0.0, c), 0.0)
}

@(test)
camera__spring__tests__spring_validation_rejects_non_positive_or_non_finite :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, spring_validate({response = 0, damping_ratio = 1.0}) != nil)
	testing.expect(t, spring_validate({response = 300 * time.Millisecond, damping_ratio = 0.0}) != nil)
	testing.expect(t, spring_validate({response = 300 * time.Millisecond, damping_ratio = -0.5}) != nil)
	testing.expect(t, spring_validate({response = 300 * time.Millisecond, damping_ratio = math.nan_f64()}) != nil)
}
