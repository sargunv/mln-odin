#+test
#+private file
package mln_engine

import "core:math"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// A sky of a translucent orange fog that starts halfway through the depth,
// toward a blue horizon from 0.8.
sky :: proc() -> Evaluated_Sky {
	return {
		fog_color = mln_style.color_rgba(1.0, 0.5, 0.0, 0.5),
		horizon_color = mln_style.color_rgba(0.0, 0.0, 1.0, 1.0),
		fog_ground_blend = f32(0.5),
		horizon_fog_blend = f32(0.8),
	}
}

// A view of terrain pitched `pitch` degrees, its center 1 km up.
pitched :: proc(t: ^testing.T, pitch: f64) -> Transform_State {
	state := transform_state_default()
	limits := camera_limits_widest()
	testing.expect(t, transform_state_set_limits(&state, limits) == nil)
	transform_state_set_size(&state, {512, 384})
	lat_lng, err := mln_style.unwrapped_lat_lng_make(46.5, 7.9)
	testing.expect(t, err == nil)
	transform_state_set_lat_lng_zoom(&state, &lat_lng, 12.0)
	transform_state_set_center_altitude(&state, 1000.0)
	transform_state_set_pitch(&state, math.to_radians(pitch))
	transform_state_set_terrain_min_elevation(&state, 500.0)
	return state
}

// The fog fades in from 60° to 70° of pitch, and out as the view turns to the
// globe; there is none without a sky.
@(test)
render__fog__tests__the_fog_fades_in_with_the_pitch_and_out_toward_the_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	between :: proc(t: ^testing.T, transition: f64) -> View_Projection {
		projection, err := view_projection_between(
			mln_style.map_projection_mercator(),
			mln_style.map_projection_vertical_perspective(),
			transition,
		)
		testing.expect(t, err == nil)
		return projection
	}
	Case :: struct {
		sky:        Maybe(Evaluated_Sky),
		pitch:      f64,
		projection: View_Projection, // Owned.
		expected:   Maybe(f32),
	}
	cases := [?]Case {
		{sky(), 30.0, view_projection_mercator(), nil},
		{sky(), 60.0, view_projection_mercator(), nil},
		{sky(), 65.0, view_projection_mercator(), 0.5},
		{sky(), 70.0, view_projection_mercator(), 1.0},
		{sky(), 85.0, view_projection_mercator(), 1.0},
		{sky(), 85.0, between(t, 0.25), 0.75},
		{sky(), 85.0, view_projection_vertical_perspective(), nil},
		{nil, 85.0, view_projection_mercator(), nil},
	}
	for &c in cases {
		defer view_projection_destroy(&c.projection)
		state := pitched(t, c.pitch)
		defer transform_state_destroy(&state)
		transform_state_set_projection(&state, view_projection_clone(&c.projection))
		sky_: ^Evaluated_Sky
		if s, ok := &c.sky.?; ok {
			sky_ = s
		}
		fog := fog_evaluate(sky_, &state.view)
		if opacity, ok := c.expected.?; ok {
			testkit.expect_abs_diff_eq(t, fog.horizon_color[3], opacity, epsilon = 1e-6)
		} else {
			testing.expectf(t, FOG_NONE == fog, "%v != %v: pitch %v, %v", FOG_NONE, fog, c.pitch, c.projection)
		}
	}
}

// A transparent fog color has no color, rather than the NaNs of
// unpremultiplying it.
@(test)
render__fog__tests__a_transparent_fog_color_has_no_color :: proc(t: ^testing.T) {
	testkit.begin(t)
	sky_ := sky()
	sky_.fog_color = mln_style.Color{}
	state := pitched(t, 75.0)
	defer transform_state_destroy(&state)
	testing.expect_value(t, fog_evaluate(&sky_, &state.view).fog_color, [4]f32{0.0, 0.0, 0.0, 0.0})
}

// The blends are clamped to 0..=1, since the style's sky passes on whatever
// its expressions evaluate to.
@(test)
render__fog__tests__the_blends_are_clamped_to_0_and_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	sky_ := sky()
	sky_.fog_ground_blend = f32(-0.5)
	sky_.horizon_fog_blend = f32(1.5)
	state := pitched(t, 75.0)
	defer transform_state_destroy(&state)
	fog := fog_evaluate(&sky_, &state.view)
	testing.expect_value(t, [2]f32{fog.ground_blend, fog.horizon_blend}, [2]f32{0.0, 1.0})
}

// The fog's colors are linear, and premultiplied with its opacity: both
// compared by their bits. Its depth runs from the camera's distance to sea
// level to the far plane.
@(test)
port__render__fog__the_colors_are_linear_and_premultiplied :: proc(t: ^testing.T) {
	testkit.begin(t)
	sky_ := sky()
	sky_.horizon_color = mln_style.color_rgba(0.25, 0.5, 0.75, 1.0)
	state := pitched(t, 65.0)
	defer transform_state_destroy(&state)
	// Content below the ground moves the far plane and not the fog's.
	deep := view_with_min_content_elevation(&state.view, -5000.0)
	defer view_destroy(&deep)
	view := &deep
	half := fog_evaluate(&sky_, view)
	testkit.expect_abs_diff_eq(t, half.horizon_color, [4]f32{0.02368307, 0.108818814, 0.2655246, 0.5}, epsilon = 1e-6)
	testing.expect_value(t, half.ground_blend, 0.5)
	testing.expect_value(t, half.horizon_blend, 0.8)
	near, far := view_camera_to_sea_level_distance(view), view_ground_far_z(view)
	testing.expect_value(t, half.depth_range, [2]f32{f32(near), f32(far)})
	testing.expect(t, near < far && far < view_far_z(view) && fog_covers(&half))
	transform_state_set_pitch(&state, math.to_radians(f64(80.0)))
	full := fog_evaluate(&sky_, &state.view)
	testing.expect_value(t, full.fog_color, [4]f32{0.5, 0.108818814, 0.0, 0.5})
}

@(test)
port__render__fog__covers_only_a_depth_it_starts_within :: proc(t: ^testing.T) {
	testkit.begin(t)
	fog := FOG_NONE
	testing.expect(t, !fog_covers(&fog))
	fog.ground_blend = 0.5
	testing.expect(t, !fog_covers(&fog))
	fog.depth_range = {1, 2}
	testing.expect(t, fog_covers(&fog))
	fog.ground_blend = 1
	testing.expect(t, !fog_covers(&fog))
}
