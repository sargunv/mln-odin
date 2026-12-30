#+test
#+private file
package mln_engine

import "core:math"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support/testkit"
import glam "mln:third_party/glam"

SIZE :: mln_gfx.Size{512, 512}
WHOLE :: mln_gfx.Scissor{0, 0, 512, 512}

expect_sky_scissor :: proc(
	t: ^testing.T,
	frame_scissor: mln_gfx.Scissor,
	sky_dir: [2]f64,
	horizon_offset: f64,
	expected: Maybe(mln_gfx.Scissor),
) {
	scissor, ok := mercator_sky_scissor(SIZE, frame_scissor, sky_dir, horizon_offset)
	testing.expect_value(t, ok, expected != nil)
	if ok {
		testing.expect_value(t, scissor, expected.? or_else {})
	}
}

@(test)
render__sky_pass__tests__mercator_sky_scissor_cases__case_1_horizon_at_top_edge :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_sky_scissor(t, WHOLE, {0.0, 1.0}, 256.0, nil)
}

@(test)
render__sky_pass__tests__mercator_sky_scissor_cases__case_2_horizon_above_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_sky_scissor(t, WHOLE, {0.0, 1.0}, 400.0, nil)
}

@(test)
render__sky_pass__tests__mercator_sky_scissor_cases__case_3_upright_pitched :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_sky_scissor(t, WHOLE, {0.0, 1.0}, 100.0, mln_gfx.Scissor{0, 0, 512, 158})
}

@(test)
render__sky_pass__tests__mercator_sky_scissor_cases__case_4_upside_down :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_sky_scissor(t, WHOLE, {0.0, -1.0}, 100.0, mln_gfx.Scissor{0, 354, 512, 158})
}

@(test)
render__sky_pass__tests__mercator_sky_scissor_cases__case_5_rolled_90_left_edge :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_sky_scissor(t, WHOLE, {-1.0, 0.0}, 100.0, mln_gfx.Scissor{0, 0, 158, 512})
}

@(test)
render__sky_pass__tests__mercator_sky_scissor_cases__case_6_clipped_by_lower_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_sky_scissor(t, {0, 200, 512, 312}, {0.0, 1.0}, 100.0, nil)
}

@(test)
render__sky_pass__tests__mercator_sky_scissor_tightens_diagonal_roll :: proc(t: ^testing.T) {
	testkit.begin(t)
	diagonal := [2]f64{-math.SQRT_TWO / 2.0, math.SQRT_TWO / 2.0}
	rolled, ok := mercator_sky_scissor(SIZE, WHOLE, diagonal, 200.0)
	testing.expect(t, ok, "visible")
	testing.expect_value(t, rolled.x, 0)
	testing.expect_value(t, rolled.y, 0)
	testing.expectf(t, rolled.width < 300 && rolled.height < 300, "rolled scissor should be tight: %v", rolled)
}

// Free it with `transform_state_destroy`.
globe_state :: proc(
	t: ^testing.T,
	zoom, pitch, roll: f64,
	padding: Edge_Insets,
	north: North_Orientation,
) -> Transform_State {
	padding := padding
	state := transform_state_default()
	transform_state_set_size(&state, {512, 512})
	transform_state_set_projection(&state, view_projection_vertical_perspective())
	transform_state_set_padding(&state, &padding)
	transform_state_set_north_orientation(&state, north)
	center, err := mln_style.unwrapped_lat_lng_make(20.0, -30.0)
	testing.expect(t, err == nil)
	transform_state_set_lat_lng_zoom(&state, &center, zoom)
	transform_state_set_pitch(&state, math.to_radians(pitch))
	transform_state_set_roll(&state, math.to_radians(roll))
	return state
}

// The scissor of a far globe at zoom 0 is smaller than the screen and holds
// every projected point of the sphere around the atmosphere.
expect_scissor_bounds_sphere :: proc(t: ^testing.T, pitch, roll: f64, padding: Edge_Insets, north: North_Orientation) {
	state := globe_state(t, 0.0, pitch, roll, padding, north)
	defer transform_state_destroy(&state)
	view := &state.view
	scissor := atmosphere_scissor(view, view_globe_camera_position(view), SIZE, WHOLE, ATMOSPHERE_HEIGHT)
	testing.expectf(
		t,
		scissor.width < SIZE.width || scissor.height < SIZE.height,
		"zoom 0 globe scissor should tighten viewport: %v",
		scissor,
	)
	view_projection := view_globe_view_projection_matrix(view)
	r :: 1.0 + ATMOSPHERE_HEIGHT
	for i in 0 ..= 16 {
		sin_theta, cos_theta := math.sincos(math.PI * f64(i) / 16.0)
		for j in 0 ..< 32 {
			sin_phi, cos_phi := math.sincos(2.0 * math.PI * f64(j) / 32.0)
			point := [4]f64{r * sin_theta * cos_phi, r * cos_theta, r * sin_theta * sin_phi, 1.0}
			clip := glam.d_mat4_mul_vec4(view_projection, point)
			if clip.w <= 0.0 {
				continue
			}
			ndc := clip.xy / clip.w
			pixel := [2]f64{(ndc.x * 0.5 + 0.5) * f64(SIZE.width), (0.5 - 0.5 * ndc.y) * f64(SIZE.height)}
			if pixel.x < 0.0 || pixel.x > f64(SIZE.width) || pixel.y < 0.0 || pixel.y > f64(SIZE.height) {
				continue
			}
			testing.expectf(
				t,
				pixel.x >= f64(scissor.x) &&
				pixel.x <= f64(scissor.x + scissor.width) &&
				pixel.y >= f64(scissor.y) &&
				pixel.y <= f64(scissor.y + scissor.height),
				"sphere point %v outside scissor %v",
				pixel,
				scissor,
			)
		}
	}
}

@(test)
render__sky_pass__tests__atmosphere_scissor_bounds_sphere__case_1_upright :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_scissor_bounds_sphere(t, 0.0, 0.0, {}, .Upwards)
}

@(test)
render__sky_pass__tests__atmosphere_scissor_bounds_sphere__case_2_pitched_rolled_padded :: proc(t: ^testing.T) {
	testkit.begin(t)
	padding := Edge_Insets {
		top    = 40.0,
		left   = 80.0,
		bottom = 10.0,
	}
	expect_scissor_bounds_sphere(t, 30.0, 25.0, padding, .Upwards)
}

@(test)
render__sky_pass__tests__atmosphere_scissor_bounds_sphere__case_3_north_rightwards :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_scissor_bounds_sphere(t, 20.0, 0.0, {}, .Rightwards)
}

// A camera close to the atmosphere, or in it, keeps the frame's scissor.
@(test)
render__sky_pass__tests__atmosphere_scissor_falls_back_near_surface :: proc(t: ^testing.T) {
	testkit.begin(t)
	close := globe_state(t, 10.0, 45.0, 0.0, {}, .Upwards)
	defer transform_state_destroy(&close)
	frame := mln_gfx.Scissor{10, 20, 400, 300}
	camera := view_globe_camera_position(&close.view)
	testing.expect_value(t, atmosphere_scissor(&close.view, camera, SIZE, frame, ATMOSPHERE_HEIGHT), frame)
}

// What the sky and the atmosphere of a frame of `view` with `sky` draw into,
// nil for one that doesn't draw.
update_sky_pass :: proc(
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	view: ^View,
	sky: Evaluated_Sky,
) -> (
	sky_scissor, atmosphere_scissor: Maybe(mln_gfx.Scissor),
) {
	sky := sky
	clip_masks := clip_masks_default()
	defer clip_masks_destroy(&clip_masks)
	layer_composite := layer_composite_default()
	defer layer_composite_destroy(&layer_composite)
	sky_pass: Sky_Pass
	defer sky_pass_destroy(&sky_pass)
	frame := render_frame_make(view, false, nil)
	defer render_frame_destroy(&frame)
	parameters := paint_parameters_make(context_, &clip_masks, &layer_composite, &frame, {1.0, SIZE, WHOLE, false})
	defer paint_parameters_destroy(&parameters)
	sky_pass_update(&sky_pass, gpu, &parameters, &sky)
	return sky_pass.sky.scissor, sky_pass.atmosphere.scissor
}

Visibility :: struct {
	globe:      bool,
	pitch:      f64,
	alpha:      f32,
	sky:        bool,
	atmosphere: bool,
}

expect_visibility :: proc(t: ^testing.T, expected: Visibility) {
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context, expected: Visibility) {
			sky := Evaluated_Sky {
				sky_color         = mln_style.color_rgba(0.2, 0.4, 0.8, expected.alpha),
				horizon_color     = mln_style.color_rgba(0.8, 0.9, 1.0, expected.alpha),
				sky_horizon_blend = f32(0.5),
				atmosphere_blend  = f32(1.0),
			}
			state := transform_state_default()
			defer transform_state_destroy(&state)
			transform_state_set_size(&state, {512, 512})
			if expected.globe {
				transform_state_set_projection(&state, view_projection_vertical_perspective())
				center, err := mln_style.unwrapped_lat_lng_make(0.0, 0.0)
				testing.expect(t, err == nil)
				transform_state_set_lat_lng_zoom(&state, &center, 0.0)
			}
			transform_state_set_pitch(&state, math.to_radians(expected.pitch))

			sky_scissor, atmosphere_scissor := update_sky_pass(gpu, context_, &state.view, sky)
			testing.expect_value(t, sky_scissor != nil, expected.sky)
			if scissor, ok := sky_scissor.?; ok {
				testing.expectf(
					t,
					scissor.height < SIZE.height,
					"pitched sky scissor should be tighter than viewport: %v",
					scissor,
				)
			}
			testing.expect_value(t, atmosphere_scissor != nil, expected.atmosphere)
			if scissor, ok := atmosphere_scissor.?; ok {
				testing.expect(t, scissor.width < SIZE.width || scissor.height < SIZE.height)
			}
		}, expected)
}

@(test)
render__sky_pass__tests__sky_pass_visibility_and_scissor__case_1_flat_unpitched_skips_sky :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_visibility(t, {alpha = 1.0})
}

@(test)
render__sky_pass__tests__sky_pass_visibility_and_scissor__case_2_pitched_transparent_skips_sky :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_visibility(t, {pitch = 70.0})
}

@(test)
render__sky_pass__tests__sky_pass_visibility_and_scissor__case_3_pitched_opaque_draws_scissored_sky :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_visibility(t, {pitch = 70.0, alpha = 1.0, sky = true})
}

@(test)
render__sky_pass__tests__sky_pass_visibility_and_scissor__case_4_high_altitude_globe_skips_sky_and_scissors_atmosphere :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_visibility(t, {globe = true, alpha = 1.0, atmosphere = true})
}

@(test)
render__sky_pass__tests__rim_blend_and_halo_activate_atmosphere_independently_and_widen_scissor :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			state := transform_state_default()
			defer transform_state_destroy(&state)
			transform_state_set_size(&state, {512, 512})
			transform_state_set_projection(&state, view_projection_vertical_perspective())
			center, err := mln_style.unwrapped_lat_lng_make(0.0, 0.0)
			testing.expect(t, err == nil)
			transform_state_set_lat_lng_zoom(&state, &center, 0.0)

			// Interior blend 0 + rim blend 1 still draws the Rayleigh limb.
			rim_only := Evaluated_Sky {
				atmosphere_blend      = f32(0.0),
				atmosphere_rim_blend  = f32(1.0),
				atmosphere_halo_color = mln_style.color_rgba(0.0, 0.0, 0.0, 0.0),
				atmosphere_halo_size  = f32(0.08),
			}
			_, rim := update_sky_pass(gpu, context_, &state.view, rim_only)
			rim_scissor, rim_draws := rim.?
			testing.expect(t, rim_draws, "rim-only should draw atmosphere")

			// Adding an 8% halo widens the scissor beyond the 1.57% Rayleigh shell.
			with_halo := Evaluated_Sky {
				atmosphere_blend      = f32(0.0),
				atmosphere_rim_blend  = f32(0.0),
				atmosphere_halo_color = mln_style.color_rgba(0.4, 0.7, 1.0, 0.5),
				atmosphere_halo_size  = f32(0.08),
			}
			_, halo := update_sky_pass(gpu, context_, &state.view, with_halo)
			halo_scissor, halo_draws := halo.?
			testing.expect(t, halo_draws, "halo-only should draw atmosphere")
			testing.expectf(
				t,
				halo_scissor.width > rim_scissor.width && halo_scissor.height > rim_scissor.height,
				"halo scissor %v should be wider than Rayleigh scissor %v",
				halo_scissor,
				rim_scissor,
			)
		},
	)
}
