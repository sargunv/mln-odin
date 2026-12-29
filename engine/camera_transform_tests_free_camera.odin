#+test
#+private file
package mln_engine

import "core:math"
import "core:math/linalg"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// The free camera: a position and an orientation that set the camera, and
// what it keeps of values it can't take.

// The rotation by `x` about x, then `y` about y, then `z` about z.
euler :: proc(x, y, z: f64) -> quaternion256 {
	return glam.d_quat_from_euler(.ZYX, z, y, x)
}

// The camera's right, up and forward directions.
frame :: proc(q: quaternion256) -> (right, up, forward: [3]f64) {
	return glam.d_quat_mul_vec3(q, {1, 0, 0}), glam.d_quat_mul_vec3(q, {0, -1, 0}), glam.d_quat_mul_vec3(q, {0, 0, -1})
}

free_camera_position :: proc(t: ^testing.T, transform: ^Transform, loc := #caller_location) -> [3]f64 {
	position, ok := view_free_camera_options(&transform.state.view).position.?
	testing.expect(t, ok, "the camera has no position", loc = loc)
	return position
}

allow_any_pitch :: proc(t: ^testing.T, transform: ^Transform, loc := #caller_location) {
	err := limit(transform, proc(limits: ^Camera_Limits) {
		limits.max_pitch = f64(180.0)
	})
	testing.expect(t, err == nil, loc = loc)
}

// A camera without a size keeps the default camera: the origin, looking
// straight down.
@(test)
camera__transform__tests__free_camera__an_unsized_camera_ignores_the_free_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := new_transform()
	defer transform_destroy(&transform)
	testing.expect_value(t, view_free_camera_options(&transform.state.view).position, Maybe([3]f64)([3]f64{}))
	transform_set_free_camera_options(
		&transform,
		&Free_Camera_Options {
			orientation = glam.d_quat_from_xyzw(1.0, 1.0, 1.0, 1.0),
			position = [3]f64{0.1, 0.2, 0.3},
		},
	)
	options := view_free_camera_options(&transform.state.view)
	testing.expect_value(t, options.orientation, Maybe(quaternion256)(linalg.QUATERNIONF64_IDENTITY))
	position, has_position := options.position.?
	testing.expect(t, has_position)
	testkit.expect_abs_diff_eq(t, [3]f64{}, position, epsilon = 1e-5)
}

// A NaN position or orientation is ignored, and only it: the other value
// still applies.
@(test)
camera__transform__tests__free_camera__a_nan_value_is_ignored_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(100, 100)
	defer transform_destroy(&transform)
	transform_set_free_camera_options(
		&transform,
		&Free_Camera_Options{position = [3]f64{0.5, 0.5, 0.25}, orientation = nil},
	)
	transform_set_free_camera_options(
		&transform,
		&Free_Camera_Options{position = [3]f64{0.0, 0.0, math.nan_f64()}, orientation = nil},
	)
	testing.expect_value(
		t,
		view_free_camera_options(&transform.state.view).position,
		Maybe([3]f64)([3]f64{0.5, 0.5, 0.25}),
	)

	transform_set_free_camera_options(
		&transform,
		&Free_Camera_Options {
			position = [3]f64{0.3, 0.1, 0.2},
			orientation = glam.d_quat_from_xyzw(math.nan_f64(), 0.0, math.nan_f64(), 0.0),
		},
	)
	options := view_free_camera_options(&transform.state.view)
	position, has_position := options.position.?
	testing.expect(t, has_position)
	testkit.expect_abs_diff_eq(t, [3]f64{0.3, 0.1, 0.2}, position, epsilon = 1e-5)
	testing.expect_value(t, options.orientation, Maybe(quaternion256)(linalg.QUATERNIONF64_IDENTITY))
}

// A height at or below the ground, or past the world's size, lands on the
// zoom limits.
@(test)
camera__transform__tests__free_camera__a_height_out_of_range_lands_on_the_zoom_limits :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(100, 100)
	defer transform_destroy(&transform)
	transform_set_free_camera_options(
		&transform,
		&Free_Camera_Options{position = [3]f64{0.1, 0.1, 0.0}, orientation = nil},
	)
	testkit.expect_ulps_eq(t, transform.state.limits.max_zoom, view_zoom(&transform.state.view))
	testing.expect(t, free_camera_position(t, &transform).z > 0.0)

	transform_set_free_camera_options(
		&transform,
		&Free_Camera_Options{position = [3]f64{0.5, 0.2, 123.456}, orientation = nil},
	)
	testkit.expect_ulps_eq(t, transform_state_min_zoom(&transform.state), view_zoom(&transform.state.view))
	testing.expect(t, free_camera_position(t, &transform).z <= 1.0)
}

@(test)
camera__transform__tests__free_camera__a_free_camera_obeys_the_orientation_limits_at_its_landing_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 16.0})
	transform_set_free_camera_options(
		&transform,
		&Free_Camera_Options {
			position = [3]f64{0.5, 0.5, 0.05},
			orientation = euler(mln_style.deg2rad(-60.0), 0.0, mln_style.deg2rad(30.0)),
		},
	)
	camera := view_camera(&transform.state.view)
	testing.expect(t, camera.zoom < 5.5)
	testing.expect_value(t, 0.0, camera.bearing)
	testkit.expect_abs_diff_eq(
		t,
		camera.pitch,
		camera_limits_max_pitch_at(&transform.state.limits, camera.zoom),
		epsilon = 1e-9,
	)
}

// An orientation sets the bearing, the pitch and the roll, past 90 degrees
// of pitch when the limits allow. The camera keeps its position, and the
// center moves to what it looks at.
@(test)
camera__transform__tests__free_camera__an_orientation_sets_the_angles :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(100, 100)
	defer transform_destroy(&transform)
	allow_any_pitch(t, &transform)
	// Far enough in that the world's edges don't move the center.
	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 10.0})
	position := free_camera_position(t, &transform)
	Angles :: struct {
		orientation: quaternion256,
		bearing:     f64,
		pitch:       f64,
		roll:        f64,
	}
	cases := [?]Angles {
		{linalg.QUATERNIONF64_IDENTITY, 0.0, 0.0, 0.0},
		{glam.d_quat_from_axis_angle({1, 0, 0}, mln_style.deg2rad(-60.0)), 0.0, 60.0, 0.0},
		{glam.d_quat_from_axis_angle({0, 0, 1}, mln_style.deg2rad(56.0)), 56.0, 0.0, 0.0},
		{
			glam.d_quat_mul_quat(
				euler(0.0, 0.0, mln_style.deg2rad(-179.0)),
				euler(mln_style.deg2rad(-30.0), 0.0, 0.0),
			),
			-179.0,
			30.0,
			0.0,
		},
		{
			glam.d_quat_mul_quat(
				glam.d_quat_mul_quat(
					glam.d_quat_from_axis_angle({0, 0, 1}, mln_style.deg2rad(-33.0)),
					glam.d_quat_from_axis_angle({1, 0, 0}, mln_style.deg2rad(-22.0)),
				),
				glam.d_quat_from_axis_angle({0, 0, 1}, mln_style.deg2rad(11.0)),
			),
			-33.0,
			22.0,
			11.0,
		},
	}
	for c in cases {
		transform_set_free_camera_options(
			&transform,
			&Free_Camera_Options{position = nil, orientation = c.orientation},
		)
		view := &transform.state.view
		testkit.expect_abs_diff_eq(t, mln_style.deg2rad(c.bearing), view_bearing_rad(view), epsilon = 1e-12)
		testkit.expect_abs_diff_eq(t, mln_style.deg2rad(c.pitch), view_pitch(view), epsilon = 1e-12)
		testkit.expect_abs_diff_eq(t, mln_style.deg2rad(c.roll), view_roll(view), epsilon = 1e-12)
		testkit.expect_abs_diff_eq(t, position, free_camera_position(t, &transform), epsilon = 1e-9)
	}

	for pitch in ([?]f64{90.0, 135.0}) {
		tilted_position := [3]f64{0.1, 0.1, 0.1}
		orientation := glam.d_quat_from_axis_angle({1, 0, 0}, mln_style.deg2rad(-pitch))
		transform_set_free_camera_options(
			&transform,
			&Free_Camera_Options{position = tilted_position, orientation = orientation},
		)
		testkit.expect_abs_diff_eq(t, mln_style.deg2rad(pitch), view_pitch(&transform.state.view), epsilon = 1e-12)
		testkit.expect_abs_diff_eq(t, 0.0, view_bearing_rad(&transform.state.view), epsilon = 1e-12)
		testkit.expect_abs_diff_eq(t, tilted_position, free_camera_position(t, &transform), epsilon = 1e-5)
	}
}

// An orientation with no direction is the identity; one in gimbal lock,
// looking along the horizon, and one upside down are kept as given.
@(test)
camera__transform__tests__free_camera__a_degenerate_orientation_is_kept_or_reset :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(100, 100)
	defer transform_destroy(&transform)
	allow_any_pitch(t, &transform)
	set :: proc(t: ^testing.T, transform: ^Transform, orientation: quaternion256) -> quaternion256 {
		transform_set_free_camera_options(transform, &Free_Camera_Options{orientation = orientation, position = nil})
		kept, has_orientation := view_free_camera_options(&transform.state.view).orientation.?
		testing.expect(t, has_orientation)
		return kept
	}
	testing.expect_value(
		t,
		linalg.QUATERNIONF64_IDENTITY,
		set(t, &transform, glam.d_quat_from_xyzw(0.0, 0.0, 0.0, 0.0)),
	)
	gimbal_lock := set(t, &transform, glam.d_quat_from_axis_angle({0, 1, 0}, math.PI / 2.0))
	testkit.expect_abs_diff_eq(t, euler(math.PI / 2.0, math.PI / 2.0, math.PI / 2.0), gimbal_lock, epsilon = 1e-12)
	upside_down := glam.d_quat_from_axis_angle({1, 0, 0}, f64(math.PI) / 2.0 + f64(math.PI) / 4.0)
	testkit.expect_abs_diff_eq(t, upside_down, set(t, &transform, upside_down), epsilon = 1e-12)
}

// A camera placed far off the map, looking away from it, is pulled back to
// the edge of the world it may show, with the orientation it asked for.
@(test)
camera__transform__tests__free_camera__a_camera_off_the_map_is_pulled_back_to_its_edge :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := fixed_sized(100, 100)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.constrain_mode = .Width_And_Height
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 8.56})
	transform_set_free_camera_options(
		&transform,
		&Free_Camera_Options {
			position = [3]f64{-100.0, -10000.0, 1000.0},
			orientation = euler(mln_style.deg2rad(-45.0), 0.0, 0.0),
		},
	)

	// The center is half the view, 50 px at zoom 2, from the world's edges.
	view := &transform.state.view
	testkit.expect_ulps_eq(t, 206.0, view_x(view))
	testkit.expect_ulps_eq(t, 206.0, view_y(view))
	testkit.expect_ulps_eq(t, 0.0, view_bearing_rad(view))
	testkit.expect_ulps_eq(t, mln_style.deg2rad(45.0), view_pitch(view))
	options := view_free_camera_options(view)
	position, has_position := options.position.?
	testing.expect(t, has_position)
	testkit.expect_abs_diff_eq(t, [3]f64{0.097_656_2, 0.304_816, 0.20716}, position, epsilon = 1e-5)
	orientation, has_orientation := options.orientation.?
	testing.expect(t, has_orientation)
	right, up, forward := frame(orientation)
	half := f64(0.707_106_781_186_547_5) // 1 / sqrt(2)
	testkit.expect_abs_diff_eq(t, [3]f64{1, 0, 0}, right, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, [3]f64{0.0, -half, half}, up, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, [3]f64{0.0, -half, -half}, forward, epsilon = 1e-9)
}
