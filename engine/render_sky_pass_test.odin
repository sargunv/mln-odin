#+test
#+private file
package mln_engine

import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// A viewport light at [1.5, 90, 90] stays on the right of the view. With
// north down, that is west of the center: seen from 0°N 0°E, over 0°N
// 90°W, which is -x in the globe's frame (+x points to 0°N 90°E, +y to
// the North Pole and +z to 0°N 0°E).
@(test)
render__sky_pass__tests__a_viewport_light_turns_with_the_north_orientation :: proc(t: ^testing.T) {
	testkit.begin(t)
	light := Evaluated_Light {
		anchor   = mln_style.Light_Anchor_Type.Viewport,
		position = mln_style.position_make({1.5, 90.0, 90.0}),
	}
	defer mln_style.light_properties_destroy(&light)
	state := transform_state_default()
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {512, 512})
	center, err := mln_style.unwrapped_lat_lng_make(0.0, 0.0)
	testing.expect(t, err == nil)
	transform_state_set_lat_lng_zoom(&state, &center, 1.0)
	transform_state_set_north_orientation(&state, .Downwards)
	sun := sun_position(&light, &state.view, 1.0)
	testkit.expect_abs_diff_eq(t, [3]f32{-1.5, 0.0, 0.0}, sun.xyz, epsilon = f32(1e-5))
}
