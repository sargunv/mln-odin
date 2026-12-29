#+test
#+private file
package mln_engine

import "core:math/linalg"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

light_with :: proc(
	position: [3]f32,
	color: mln_style.Color,
	intensity: f32,
	ambient_color: Maybe(mln_style.Color) = nil,
	ambient_intensity: Maybe(f32) = nil,
) -> Evaluated_Light {
	return {
		anchor = mln_style.Light_Anchor_Type.Map,
		position = mln_style.position_make(position),
		color = color,
		intensity = intensity,
		ambient_color = ambient_color.? or_else mln_style.COLOR_NONE,
		ambient_intensity = ambient_intensity.? or_else mln_style.NO_NUMBER,
	}
}

expect_near :: proc(t: ^testing.T, actual, expected: f32, loc := #caller_location) {
	testing.expectf(t, abs(actual - expected) <= 1e-5, "expected %v, got %v", expected, actual, loc = loc)
}

WHITE :: mln_style.Color{1.0, 1.0, 1.0, 1.0}

@(test)
render__light__tests__ground_light_normalizes_direction_and_matches_ambient_fallback :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := view_default()
	defer view_destroy(&view)
	// Legacy r=1.15 should normalize to unit length.
	props := light_with({1.15, 210.0, 60.0}, WHITE, 0.5)
	gl := ground_light_of(&props, &view)
	expect_near(t, linalg.length(gl.map_dir), 1.0)
	// Polar angle 60° => cos(60°) = 0.5.
	expect_near(t, gl.flat_ndotl, 0.5)
	expect_near(t, gl.ambient[0], 0.5)
	expect_near(t, gl.direct[0], 0.5)
	// At mix = 1: ambient + direct * ndotl = 0.5 + 0.5 * 0.5 = 0.75.
	expect_near(t, ground_light_flat_factor(&gl, 1.0)[0], 0.75)
	expect_near(t, ground_light_flat_factor(&gl, 0.0)[0], 1.0)
	expect_near(t, ground_light_flat_factor(&gl, 0.5)[0], 0.875)
}

@(test)
render__light__tests__ground_shadow_darkening_shifts_warm_sun_toward_cool_ambient :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := view_default()
	defer view_destroy(&view)
	// Overhead warm orange sun + cool blue ambient.
	props := light_with(
		{1.0, 0.0, 0.0},
		mln_style.color_rgba(1.0, 0.5, 0.0, 1.0),
		0.8,
		mln_style.color_rgba(0.2, 0.4, 1.0, 1.0),
		0.5,
	)
	gl := ground_light_of(&props, &view)
	d := ground_light_shadow_darkening_rgb(&gl, 1.0, 0.8, 1.0)
	// Red loses almost all light (unshadowed = 0.1 + 0.8 = 0.9, shadowed = 0.1 => darkening = 8/9).
	expect_near(t, d[0], 8.0 / 9.0)
	// Blue has zero direct light, so shadow removes nothing (unshadowed = shadowed = 0.5 => darkening = 0).
	expect_near(t, d[2], 0.0)
	testing.expect(t, d[0] > d[1] && d[1] > d[2])

	half_lit := ground_light_flat_factor(&gl, 0.5)
	half_darkening := ground_light_shadow_darkening_rgb(&gl, 1.0, 0.8, 0.5)
	// Half neutral shadow (0.2), half ambient ({0.1, 0.2, 0.5}).
	expect_near(t, half_lit[0] * (1.0 - half_darkening[0]), 0.15)
	expect_near(t, half_lit[1] * (1.0 - half_darkening[1]), 0.20)
	expect_near(t, half_lit[2] * (1.0 - half_darkening[2]), 0.35)
}

@(test)
render__light__tests__globe_dir_points_toward_sun_for_cardinal_azimuths :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := view_default() // Centered at (0, 0): east={1, 0, 0}, north={0, 1, 0}, up={0, 0, 1}.
	defer view_destroy(&view)
	east_sun := light_with({1.0, 90.0, 60.0}, WHITE, 0.5)
	gl_east := ground_light_of(&east_sun, &view)
	testing.expectf(t, gl_east.globe_dir[0] > 0.8, "azimuth 90° should point east: %v", gl_east.globe_dir)
	expect_near(t, gl_east.globe_dir[1], 0.0)
	expect_near(t, gl_east.globe_dir[2], 0.5)

	north_sun := light_with({1.0, 0.0, 60.0}, WHITE, 0.5)
	gl_north := ground_light_of(&north_sun, &view)
	expect_near(t, gl_north.globe_dir[0], 0.0)
	testing.expectf(t, gl_north.globe_dir[1] > 0.8, "azimuth 0° should point north: %v", gl_north.globe_dir)
	expect_near(t, gl_north.globe_dir[2], 0.5)
}
