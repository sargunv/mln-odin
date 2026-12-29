#+test
#+private file
package mln_engine

import "core:math"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

@(test)
camera__camera_limits__tests__pitch_limit_evaluates_fixed_and_curved_ceilings :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixed := Pitch_Limit(45.0)
	testing.expect_value(t, pitch_limit_at(fixed, -2.0), 45.0)
	testing.expect_value(t, pitch_limit_at(fixed, 10.0), 45.0)
	testing.expect_value(t, pitch_limit_at(fixed, 25.0), 45.0)

	linear := Pitch_Limit(
		Pitch_Limit_Curve {
			low_zoom = 4.0,
			high_zoom = 12.0,
			low_pitch = 0.0,
			high_pitch = 60.0,
			curve = mln_style.CUBIC_BEZIER_INTERPOLATOR_LINEAR,
		},
	)
	testing.expect_value(t, pitch_limit_at(linear, 2.0), 0.0)
	testing.expect_value(t, pitch_limit_at(linear, 4.0), 0.0)
	testkit.expect_abs_diff_eq(t, pitch_limit_at(linear, 8.0), 30.0, epsilon = 1e-6)
	testing.expect_value(t, pitch_limit_at(linear, 12.0), 60.0)
	testing.expect_value(t, pitch_limit_at(linear, 18.0), 60.0)
	testing.expect_value(t, pitch_limit_at(linear, math.nan_f64()), 60.0)

	// Default ease-in-out curve is strictly monotonic between endpoints.
	default_ := PITCH_LIMIT_DEFAULT
	testing.expect(t, pitch_limit_validate(default_) == nil)
	testing.expect_value(t, pitch_limit_at(default_, 3.0), 0.0)
	testing.expect_value(t, pitch_limit_at(default_, 16.0), 60.0)
	prev := f64(0.0)
	for step in 1 ..= 13 {
		z := 3.0 + f64(step)
		value := pitch_limit_at(default_, z)
		testing.expectf(t, value > prev, "expected monotonic increase at z=%v: %v <= %v", z, value, prev)
		prev = value
	}
}

@(test)
camera__camera_limits__tests__pitch_limit_validation_rejects_non_finite_ceilings :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, pitch_limit_validate(math.nan_f64()) != nil)
	testing.expect(t, pitch_limit_validate(math.INF_F64) != nil)
}

pitch_limit_validation_rejects_invalid_curves :: proc(t: ^testing.T, low_zoom, high_zoom, low_pitch, high_pitch: f64) {
	limit := Pitch_Limit_Curve {
		low_zoom   = low_zoom,
		high_zoom  = high_zoom,
		low_pitch  = low_pitch,
		high_pitch = high_pitch,
		curve      = mln_style.CUBIC_BEZIER_INTERPOLATOR_LINEAR,
	}
	testing.expect(t, pitch_limit_validate(limit) != nil)
}

@(test)
camera__camera_limits__tests__pitch_limit_validation_rejects_invalid_curves__case_1_equal_zooms :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pitch_limit_validation_rejects_invalid_curves(t, 10.0, 10.0, 0.0, 60.0)
}

@(test)
camera__camera_limits__tests__pitch_limit_validation_rejects_invalid_curves__case_2_reversed_zooms :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pitch_limit_validation_rejects_invalid_curves(t, 12.0, 4.0, 0.0, 60.0)
}

@(test)
camera__camera_limits__tests__pitch_limit_validation_rejects_invalid_curves__case_3_decreasing_pitch :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pitch_limit_validation_rejects_invalid_curves(t, 4.0, 12.0, 40.0, 20.0)
}

@(test)
camera__camera_limits__tests__bearing_limit_normalizes_and_gates_by_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_absent(t, bearing_limit_locked_bearing_at(Bearing_Limit_Free{}, 0.0))
	expect_present(t, bearing_limit_locked_bearing_at(Bearing_Limit_Locked{bearing = 90.0}, 20.0), 90.0)
	expect_present(t, bearing_limit_locked_bearing_at(BEARING_LIMIT_DEFAULT, 5.49), 0.0)
	expect_absent(t, bearing_limit_locked_bearing_at(BEARING_LIMIT_DEFAULT, 5.5))

	wrapped, wrapped_err := bearing_limit_validated(Bearing_Limit_Locked{bearing = 270.0})
	testing.expect(t, wrapped_err == nil)
	testing.expect_value(t, wrapped, Bearing_Limit(Bearing_Limit_Locked{bearing = -90.0}))

	neg_zero, neg_zero_err := bearing_limit_validated(Bearing_Limit_Locked{bearing = f64(0h8000_0000_0000_0000)})
	testing.expect(t, neg_zero_err == nil)
	testing.expect_value(t, neg_zero, Bearing_Limit(Bearing_Limit_Locked{bearing = 0.0}))
	locked, is_locked := neg_zero.(Bearing_Limit_Locked)
	testing.expect(t, is_locked && !math.sign_bit(locked.bearing))

	_, nan_err := bearing_limit_validated(Bearing_Limit_Locked{bearing = math.nan_f64()})
	testing.expect(t, nan_err != nil)
	_, infinite_err := bearing_limit_validated(Bearing_Limit_Locked_Below{min_zoom = math.INF_F64, bearing = 0.0})
	testing.expect(t, infinite_err != nil)
}

@(test)
camera__camera_limits__tests__camera_limits_validation_clamps_curve_pitches_and_checks_min_pitch :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	limits := camera_limits_default()
	limits.max_pitch = Pitch_Limit_Curve {
		low_zoom   = 2.0,
		high_zoom  = 10.0,
		low_pitch  = -1.0,
		high_pitch = 200.0,
		curve      = mln_style.CUBIC_BEZIER_INTERPOLATOR_LINEAR,
	}
	wide, wide_err := camera_limits_validated(limits)
	testing.expect(t, wide_err == nil)
	testing.expect_value(t, pitch_limit_min(wide.max_pitch), 0.0)
	testing.expect_value(t, pitch_limit_max(wide.max_pitch), 180.0)
	testing.expect_value(t, camera_limits_max_pitch_at(&wide, 6.0), 90.0)

	inverted := camera_limits_default()
	inverted.min_pitch = 1.0
	inverted.max_pitch = 0.5
	_, inverted_err := camera_limits_validated(inverted)
	testing.expect(t, inverted_err != nil)
}

@(test)
camera__camera_limits__tests__camera_elasticity_validation_and_unit_conversion :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, camera_elasticity_validate(CAMERA_ELASTICITY_DEFAULT) == nil)
	testing.expect(t, camera_elasticity_validate(CAMERA_ELASTICITY_NONE) == nil)
	testing.expect(t, camera_elasticity_is_enabled(CAMERA_ELASTICITY_DEFAULT))
	testing.expect(t, !camera_elasticity_is_enabled(CAMERA_ELASTICITY_NONE))
	testing.expect(t, camera_elasticity_is_enabled(camera_limits_default().elasticity))
	testing.expect(t, !camera_elasticity_is_enabled(camera_limits_fixed().elasticity))

	// Zero-initialized axis disables elasticity without requiring positive spring params.
	zeroed := Axis_Elasticity {
		max_overscroll = 0.0,
		resistance     = 0.0,
		response       = 0,
		damping_ratio  = 0.0,
	}
	testing.expect(t, axis_elasticity_validate(zeroed) == nil)
	testing.expect(t, !axis_elasticity_is_enabled(zeroed))

	// Enabled axis requires finite positive spring and resistance in (0, 1].
	axis := AXIS_ELASTICITY_DEFAULT_ZOOM
	axis.max_overscroll = -0.1
	testing.expect(t, axis_elasticity_validate(axis) != nil)
	axis = AXIS_ELASTICITY_DEFAULT_ZOOM
	axis.resistance = 0.0
	testing.expect(t, axis_elasticity_validate(axis) != nil)
	axis = AXIS_ELASTICITY_DEFAULT_ZOOM
	axis.resistance = 1.5
	testing.expect(t, axis_elasticity_validate(axis) != nil)
	axis = AXIS_ELASTICITY_DEFAULT_ZOOM
	axis.response = 0
	testing.expect(t, axis_elasticity_validate(axis) != nil)
	axis = AXIS_ELASTICITY_DEFAULT_ZOOM
	axis.damping_ratio = 0.0
	testing.expect(t, axis_elasticity_validate(axis) != nil)

	testkit.expect_abs_diff_eq(
		t,
		axis_elasticity_max_overscroll_rad(AXIS_ELASTICITY_DEFAULT_PITCH),
		math.to_radians(f64(12.0)),
		epsilon = 1e-12,
	)
	testkit.expect_abs_diff_eq(
		t,
		axis_elasticity_max_overscroll_rad(AXIS_ELASTICITY_DEFAULT_BEARING),
		math.to_radians(f64(15.0)),
		epsilon = 1e-12,
	)
}

// `Camera_Settings_Options` and `Camera_Limits` copy deeply and compare by
// contents.
@(test)
port__camera__camera_settings__a_clone_equals_its_original_and_owns_its_notches :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := Camera_Settings_Options {
		bounds = mln_style.LAT_LNG_BOUNDS_INFINITE,
		max_pitch = PITCH_LIMIT_DEFAULT,
		notches = camera_notches_default(),
		momentum = CAMERA_MOMENTUM_DEFAULT,
		animation = Animation_Options{transition_id = 7},
	}
	defer camera_settings_options_destroy(&options)
	clone := camera_settings_options_clone(&options)
	defer camera_settings_options_destroy(&clone)
	testing.expect(t, camera_settings_options_equal(&options, &clone))

	notches, has_notches := &clone.notches.?
	testing.expect(t, has_notches)
	notches.bearing[0].kind = 3
	testing.expect(t, !camera_settings_options_equal(&options, &clone))

	camera_settings_options_destroy(&clone)
	testing.expect(t, clone.notches == nil)
	testing.expect(t, !camera_settings_options_equal(&options, &clone))
	testing.expect(t, camera_settings_options_equal(&clone, &Camera_Settings_Options{}))
}

@(test)
port__camera__camera_settings__a_nan_differs_from_itself :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := Camera_Settings_Options {
		max_zoom = math.nan_f64(),
	}
	testing.expect(t, !camera_settings_options_equal(&options, &options))
	options = {
		notches = camera_notches_default(),
	}
	defer camera_settings_options_destroy(&options)
	testing.expect(t, camera_settings_options_equal(&options, &options))
	notches, has_notches := &options.notches.?
	testing.expect(t, has_notches)
	notches.bearing[0].offset = math.nan_f64()
	testing.expect(t, !camera_settings_options_equal(&options, &options))
	limits := camera_limits_default()
	testing.expect(t, camera_limits_equal(&limits, &limits))
	limits.elasticity.pan.resistance = math.nan_f64()
	testing.expect(t, !camera_limits_equal(&limits, &limits))
}
