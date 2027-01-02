#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// Free the light with `mln_style.light_properties_destroy`.
eval_light :: proc(
	pos: [3]f32,
	intensity, shadow_intensity: f32,
	anchor: mln_style.Light_Anchor_Type,
) -> Evaluated_Light {
	light := mln_style.Light{}
	light.properties.position.value = mln_style.position_make(pos)
	light.properties.intensity.value = intensity
	light.properties.shadow_intensity.value = shadow_intensity
	light.properties.anchor.value = anchor
	render := render_light_make(support.arc_create(light, mln_style.light_destroy))
	defer render_light_destroy(&render)
	params := mln_style.property_evaluation_parameters_make(15.0)
	defer mln_style.property_evaluation_parameters_destroy(&params)
	render_light_evaluate(&render, &params)
	return mln_style.light_properties_clone(&render.evaluated)
}

// Ends the test where there is no such location.
place :: proc(lat, lng: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(lat, lng)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lng)
	return location
}

// Takes ownership of `projection`. Free the view with `view_destroy`.
make_view :: proc(lat, lng, zoom, pitch, bearing: f64, projection: View_Projection) -> View {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	_ = transform_resize(&transform, {512, 512})
	transform_set_projection(&transform, projection)
	transform_jump_to(&transform, &{center = place(lat, lng), zoom = zoom, pitch = pitch, bearing = bearing})
	return view_clone(&transform.state.view)
}

projection_of :: proc(view: ^View) -> matrix[4, 4]f64 {
	return view_projection_matrix_with(view, view_horizon_near_z(view), false)
}

@(test)
render__shadow__fit__tests__fit_returns_none_when_shadow_or_light_is_off_or_below_horizon :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view(37.7749, -122.4194, 15.0, 45.0, 0.0, view_projection_mercator())
	defer view_destroy(&view)
	proj := projection_of(&view)
	zero_shadow := eval_light({1.15, 210.0, 30.0}, 0.5, 0.0, .Map)
	defer mln_style.light_properties_destroy(&zero_shadow)
	testing.expect(
		t,
		testkit.maybe(
			shadow_fit_compute(&view, &zero_shadow, &proj, nil, {0.0, 100.0}, 1024, .Zero_To_One, .Top_Left),
		) ==
		nil,
	)
	zero_light := eval_light({1.15, 210.0, 30.0}, 0.0, 1.0, .Map)
	defer mln_style.light_properties_destroy(&zero_light)
	testing.expect(
		t,
		testkit.maybe(
			shadow_fit_compute(&view, &zero_light, &proj, nil, {0.0, 100.0}, 1024, .Zero_To_One, .Top_Left),
		) ==
		nil,
	)
	below_horizon := eval_light({1.15, 210.0, 95.0}, 0.5, 1.0, .Map)
	defer mln_style.light_properties_destroy(&below_horizon)
	testing.expect(
		t,
		testkit.maybe(
			shadow_fit_compute(&view, &below_horizon, &proj, nil, {0.0, 100.0}, 1024, .Zero_To_One, .Top_Left),
		) ==
		nil,
	)
}

@(test)
render__shadow__fit__tests__tower_top_casts_shadow_away_from_ssw_sun_to_nne_ground_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view(0.0, 0.0, 15.0, 45.0, 0.0, view_projection_mercator())
	defer view_destroy(&view)
	proj := projection_of(&view)
	// Azimuth 210° (SSW), polar 30° from zenith -> shadow falls NNE (+east, -south).
	light := eval_light({1.15, 210.0, 30.0}, 0.5, 1.0, .Map)
	defer mln_style.light_properties_destroy(&light)
	fit, ok := shadow_fit_compute(&view, &light, &proj, nil, {0.0, 200.0}, 2048, .Zero_To_One, .Top_Left)
	testing.expect(t, ok)

	center := mercator_center_px(&view)
	ppm := 1.0 / view_meters_per_pixel(&view)
	height_m := 100.0
	polar := math.to_radians(f64(30.0))
	az := math.to_radians(f64(210.0) + 90.0)
	expected_dx_px := math.cos(az) * support.tan(polar) * height_m * ppm
	expected_dy_px := math.sin(az) * support.tan(polar) * height_m * ppm
	testing.expect(t, expected_dx_px > 0.0 && expected_dy_px < 0.0, "shadow moves east (+x) and north (-y)")

	tower_top := glam.d_mat4_mul_vec4(fit.flat_receiver_matrix, {center.x, center.y, height_m, 1.0})
	shadow_tip := glam.d_mat4_mul_vec4(
		fit.flat_receiver_matrix,
		{center.x + expected_dx_px, center.y + expected_dy_px, 0.0, 1.0},
	)
	testing.expect(t, abs(tower_top.x - shadow_tip.x) < 1e-6, "same shadow u")
	testing.expect(t, abs(tower_top.y - shadow_tip.y) < 1e-6, "same shadow v")
	testing.expect(t, tower_top.z < shadow_tip.z, "tower top is nearer sun than ground")
	testing.expect(t, tower_top.z > 0.0 && shadow_tip.z < 1.0, "both depths strictly inside [0, 1]")
}

@(test)
render__shadow__fit__tests__compact_tile_receiver_matches_world_receiver_matrices_on_flat_and_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	light := eval_light({1.15, 210.0, 30.0}, 0.5, 1.0, .Map)
	defer mln_style.light_properties_destroy(&light)
	projections := [2]View_Projection{view_projection_mercator(), view_projection_vertical_perspective()}
	for projection in projections {
		view := make_view(37.7749, -122.4194, 15.0, 45.0, 20.0, projection)
		defer view_destroy(&view)
		proj := projection_of(&view)
		fit, ok := shadow_fit_compute(&view, &light, &proj, nil, {0.0, 200.0}, 2048, .Zero_To_One, .Top_Left)
		testing.expect(t, ok)
		tile := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(15, 5240, 12666)}
		tile_rx := shadow_fit_tile_receiver(&fit, tile, &view, TILE_TRANSFORM_NONE)
		frame_rx := fit.frame_receiver

		if view_is_globe(&view) {
			offset := [3]f32{1e-4, -2e-4, 3e-4}
			anchor := tile_sphere_anchor(&view, tile)
			full := ([3]f32)(glam.d_mat4_transform_point3(fit.globe_receiver_matrix, anchor + ([3]f64)(offset)))
			compact :=
				tile_rx.globe.xyz +
				[3]f32 {
						linalg.dot(frame_rx.globe_rows[0].xyz, offset),
						linalg.dot(frame_rx.globe_rows[1].xyz, offset),
						linalg.dot(frame_rx.globe_rows[2].xyz, offset),
					}
			testing.expectf(t, linalg.length(full - compact) < 1e-6, "globe mismatch: %v vs %v", full, compact)
		} else {
			pos := [2]f32{2345.0, 6123.0}
			elev := f32(75.0)
			tile_to_world := translated_tile_matrix(tile, &view, TILE_TRANSFORM_NONE)
			full := ([3]f32)(
				glam.d_mat4_transform_point3(
					glam.d_mat4_mul_mat4(fit.flat_receiver_matrix, tile_to_world),
					{f64(pos.x), f64(pos.y), f64(elev)},
				),
			)
			compact := [3]f32 {
				tile_rx.flat[0] + pos.x * tile_rx.flat[2] + pos.y * tile_rx.flat[3],
				tile_rx.flat[1] +
				(pos.y * tile_rx.flat[2] - pos.x * tile_rx.flat[3]) * frame_rx.flat_z[0] +
				frame_rx.flat_z[1] * elev,
				frame_rx.flat_z[3] + frame_rx.flat_z[2] * elev,
			}
			testing.expectf(t, linalg.length(full - compact) < 1e-6, "flat mismatch: %v vs %v", full, compact)
		}
	}
}

@(test)
render__shadow__fit__tests__flat_texel_grid_stays_locked_under_sub_texel_pan :: proc(t: ^testing.T) {
	testkit.begin(t)
	light := eval_light({1.15, 210.0, 30.0}, 0.5, 1.0, .Map)
	defer mln_style.light_properties_destroy(&light)
	view_a := make_view(37.7749, -122.4194, 15.0, 45.0, 0.0, view_projection_mercator())
	defer view_destroy(&view_a)
	view_b := make_view(37.774_901, -122.419_399, 15.0, 45.0, 0.0, view_projection_mercator())
	defer view_destroy(&view_b)
	proj_a := projection_of(&view_a)
	proj_b := projection_of(&view_b)
	fit_a, ok_a := shadow_fit_compute(&view_a, &light, &proj_a, nil, {0.0, 100.0}, 1024, .Zero_To_One, .Top_Left)
	testing.expect(t, ok_a)
	fit_b, ok_b := shadow_fit_compute(&view_b, &light, &proj_b, nil, {0.0, 100.0}, 1024, .Zero_To_One, .Top_Left)
	testing.expect(t, ok_b)
	testing.expect_value(t, fit_a.flat_side, fit_b.flat_side)
	texel := fit_a.flat_side / 1024.0
	shift_x := (fit_b.flat_center.x - fit_a.flat_center.x) / texel
	shift_y := (fit_b.flat_center.y - fit_a.flat_center.y) / texel
	testing.expectf(t, abs(shift_x - math.round(shift_x)) < 1e-9, "x snaps to whole texels: %v", shift_x)
	testing.expectf(t, abs(shift_y - math.round(shift_y)) < 1e-9, "y snaps to whole texels: %v", shift_y)
}

@(test)
render__shadow__fit__tests__globe_and_flat_receiver_matrices_agree_at_map_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view(37.7749, -122.4194, 15.0, 45.0, 20.0, view_projection_vertical_perspective())
	defer view_destroy(&view)
	proj := projection_of(&view)
	light := eval_light({1.15, 210.0, 30.0}, 0.5, 1.0, .Map)
	defer mln_style.light_properties_destroy(&light)
	fit, ok := shadow_fit_compute(&view, &light, &proj, nil, {0.0, 200.0}, 2048, .Zero_To_One, .Top_Left)
	testing.expect(t, ok)

	center_px := mercator_center_px(&view)
	_, _, up := globe_tangent_frame(&view)
	elev_m := 80.0
	flat_pt := glam.d_mat4_mul_vec4(fit.flat_receiver_matrix, {center_px.x, center_px.y, elev_m, 1.0})
	raised := up * (1.0 + elev_m / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS)
	globe_pt := glam.d_mat4_mul_vec4(fit.globe_receiver_matrix, {raised.x, raised.y, raised.z, 1.0})
	testing.expectf(t, abs(flat_pt.x - globe_pt.x) < 1e-4, "u mismatch: %v vs %v", flat_pt.x, globe_pt.x)
	testing.expectf(t, abs(flat_pt.y - globe_pt.y) < 1e-4, "v mismatch: %v vs %v", flat_pt.y, globe_pt.y)
	testing.expect(t, globe_pt.z > 0.0 && globe_pt.z < 1.0)
}

@(test)
render__shadow__fit__tests__oblique_camera_and_horizon_fade_stay_valid :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	_ = transform_resize(&transform, {512, 512})
	transform_set_camera_projection(&transform, Camera_Projection_Oblique{height_offset = {0.25, -0.5}})
	transform_jump_to(&transform, &{center = place(40.7128, -74.0060), zoom = 15.0, pitch = 0.0})
	view := view_clone(&transform.state.view)
	defer view_destroy(&view)
	proj := projection_of(&view)
	grazing := eval_light({1.15, 180.0, 87.5}, 0.5, 1.0, .Map)
	defer mln_style.light_properties_destroy(&grazing)
	fit, ok := shadow_fit_compute(&view, &grazing, &proj, nil, {0.0, 150.0}, 1024, .Negative_One_To_One, .Bottom_Left)
	testing.expect(t, ok)
	testing.expect(t, fit.params.intensity > 0.0 && fit.params.intensity < 1.0, "fades near horizon")
	tile := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(15, 9649, 12320)}
	ubo := shadow_fit_caster_projection(&fit, tile, &view, TILE_TRANSFORM_NONE)
	finite := true
	for v in ubo.matrix_ {
		finite &&= support.is_finite(v)
	}
	testing.expect(t, finite)
}

// The size, pitch, field of view and focus of the case's view of New York, where
// the near map doesn't hold the ground that it sees.
@(test)
render__shadow__fit__tests__off_center_focus_enables_far_cascade_to_cover_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		size:    mln_style.Size,
		pitch:   f64,
		fov:     Maybe(f64),
		focus:   Maybe(Focus),
		azimuth: f32,
		what:    string,
	}
	cases := [?]Case {
		{{1200, 600}, 0.0, nil, Focus{0.25, 0.5}, 180.0, "asymmetric padding extends ground past the near cascade"},
		{{400, 800}, 14.0, 90.0, nil, 180.0, "wide-FOV perspective reach extends ground past the near cascade"},
		// A square viewport at a 90° FOV and 14° pitch magnifies far corners laterally.
		{{800, 800}, 14.0, 90.0, nil, 45.0, "wide-FOV far corners extend past the near cascade"},
	}
	for test_case in cases {
		transform := transform_make(.Height_Only)
		defer transform_destroy(&transform)
		_ = transform_resize(&transform, test_case.size)
		transform_jump_to(
			&transform,
			&{
				center = place(40.7128, -74.0060),
				zoom = 16.0,
				pitch = test_case.pitch,
				fov = test_case.fov,
				focus = test_case.focus,
			},
		)
		view := view_clone(&transform.state.view)
		defer view_destroy(&view)
		proj := projection_of(&view)
		light := eval_light({1.15, test_case.azimuth, 30.0}, 0.5, 1.0, .Map)
		defer mln_style.light_properties_destroy(&light)
		fit, ok := shadow_fit_compute(&view, &light, &proj, nil, {0.0, 10.0}, 2048, .Zero_To_One, .Top_Left)
		testing.expect(t, ok)
		testing.expect(t, fit.cascades, test_case.what)
	}
}

// Differential tests of the shadow fit, the globe and the sky pass against the
// oracle.
//
// Each test draws the pseudo-random views, lights and tiles that the oracle
// drew, in its order, and compares, per function, the hash of the results' bits
// with the one that it printed.

// The generator of the views that the oracle draws too.
Rng :: distinct u64

rng_next :: proc(r: ^Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

rng_below :: proc(r: ^Rng, n: u64) -> int {
	return int((rng_next(r) >> 20) % n)
}

rng_f64 :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	unit := f64(rng_next(r) >> 11) / f64(u64(1) << 53)
	return lo + unit * (hi - lo)
}

// FNV-1a of a group's results.
Hash :: distinct u64

HASH_START :: Hash(0xcbf29ce484222325)

hash_u64 :: proc(h: ^Hash, value: u64) {
	for i in uint(0) ..< 8 {
		h^ = (h^ ~ Hash(value >> (8 * i) & 0xff)) * 0x100000001b3
	}
}

// Every NaN hashes alike.
hash_f64s :: proc(h: ^Hash, values: ..f64) {
	for value in values {
		hash_u64(h, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
	}
}

hash_f32s :: proc(h: ^Hash, values: ..f32) {
	for value in values {
		hash_u64(h, 0x7fc00000 if math.is_nan(value) else u64(transmute(u32)value))
	}
}

hash_mat4 :: proc(h: ^Hash, m: matrix[4, 4]f64) {
	values := glam.d_mat4_to_cols_array(m)
	hash_f64s(h, ..values[:])
}

hash_ubo :: proc(h: ^Hash, ubo: mln_gfx.Projection_UBO) {
	ubo := ubo
	hash_f32s(h, ..ubo.matrix_[:])
	hash_f32s(h, ..ubo.fallback_matrix[:])
	hash_f32s(h, ..ubo.tile_mercator_coords[:])
	hash_f32s(h, ..ubo.clipping_plane[:])
	hash_f32s(h, ubo.projection_transition, ubo.depth_offset)
	hash_f32s(h, ..ubo.translate[:])
	hash_f32s(h, ..ubo.anchor[:])
	hash_f32s(h, ..ubo.anchor_angles[:])
}

// Takes ownership of `projection`.
random_view :: proc(r: ^Rng, projection: View_Projection) -> View {
	params := view_params_make()
	view_projection_destroy(&params.projection)
	params.projection = projection
	width := u32(1 + rng_below(r, 2000))
	height := u32(1 + rng_below(r, 1500))
	params.size = {width, height}
	switch rng_below(r, 8) {
	case 0:
		params.north_orientation = .Rightwards
	case 1:
		params.north_orientation = .Downwards
	case 2:
		params.north_orientation = .Leftwards
	}
	if rng_below(r, 5) == 0 {
		x := rng_f64(r, -1.0, 1.0)
		y := rng_f64(r, -1.0, 1.0)
		params.camera_projection = Camera_Projection_Oblique {
			height_offset = {x, y},
		}
	}
	pose := &params.pose
	pose.center_point.x = rng_f64(r, -0.6, 0.6)
	pose.center_point.y = rng_f64(r, -0.5, 0.5)
	if rng_below(r, 3) == 0 {
		pose.center_altitude = rng_f64(r, -300.0, 4000.0)
	}
	pose.scale = zoom_scale(rng_f64(r, -1.0, 22.0))
	if rng_below(r, 3) != 0 {
		pose.bearing = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 4) != 0 {
		pose.pitch = rng_f64(r, 0.0, 1.56)
	}
	if rng_below(r, 4) == 0 {
		pose.roll = rng_f64(r, -3.2, 3.2)
	}
	return view_make(params)
}

random_light :: proc(r: ^Rng) -> Evaluated_Light {
	radial := f32(rng_f64(r, 0.5, 2.0))
	azimuthal := f32(rng_f64(r, 0.0, 360.0))
	polar := f32(rng_f64(r, 78.0, 92.0) if rng_below(r, 4) == 0 else rng_f64(r, 0.0, 80.0))
	anchor := mln_style.Light_Anchor_Type.Map if rng_below(r, 2) == 0 else mln_style.Light_Anchor_Type.Viewport
	intensity := f32(rng_f64(r, -0.05, 1.1))
	shadow_intensity := f32(rng_f64(r, -0.05, 1.1))
	return {
		anchor = anchor,
		position = mln_style.position_make({radial, azimuthal, polar}),
		intensity = intensity,
		ambient_color = mln_style.COLOR_NONE,
		ambient_intensity = mln_style.NO_NUMBER,
		shadow_intensity = shadow_intensity,
	}
}

// The functions that are hashed apart, as the oracle prints them.
Function :: enum {
	Light,
	Globe_Light,
	Params,
	Matrices,
	Tile_Receiver,
	Caster,
	Ground,
}

VIEWS :: 20_000

// `projection` draws what the next view draws in, owned. A function without a
// hash in `expected` is not called.
expect_views :: proc(
	t: ^testing.T,
	expected: [Function]Hash,
	clip_depth: mln_gfx.Clip_Depth_Range,
	projection: proc(r: ^Rng) -> View_Projection,
) {
	r := Rng(0x1234_5678_9abc_def1)
	h: [Function]Hash
	for &hash in h {
		hash = HASH_START
	}
	for _ in 0 ..< VIEWS {
		defer free_all(context.temp_allocator)
		view := random_view(&r, projection(&r))
		defer view_destroy(&view)
		light := random_light(&r)
		blend := f32(rng_f64(&r, 0.0, 1.0))
		low := 0.0 if rng_below(&r, 2) == 0 else rng_f64(&r, -500.0, 0.0)
		high := rng_f64(&r, 0.0, 1500.0)
		map_sizes := [4]u32{0, 512, 1024, 2048}
		map_size := map_sizes[rng_below(&r, 4)]
		origin := mln_gfx.Framebuffer_Origin.Top_Left if rng_below(&r, 2) == 0 else .Bottom_Left

		// A tile within a few of the center's.
		z := view_integer_zoom(&view)
		location := view_center(&view, .Unwrapped)
		center := mln_style.world_mapping_project(view_world(&view), &location, f64(u64(1) << z) / 512.0)
		x := support.saturating_cast(i64, math.floor(center.x)) + i64(rng_below(&r, 5)) - 2
		y := support.saturating_cast(i64, math.floor(center.y)) + i64(rng_below(&r, 5)) - 2
		tile := unwrapped_tile_id_make(z, x, y)
		transform := TILE_TRANSFORM_NONE
		if rng_below(&r, 3) == 0 {
			transform.translate[0] = f32(rng_f64(&r, -30.0, 30.0))
			transform.translate[1] = f32(rng_f64(&r, -30.0, 30.0))
			transform.anchor = .Map if rng_below(&r, 2) == 0 else .Viewport
		}

		if expected[.Light] != 0 {
			position := light_position(&light, &view)
			hash_f32s(&h[.Light], ..position[:])
		}
		if expected[.Globe_Light] != 0 {
			position := globe_light_position(&light, &view)
			hash_f32s(&h[.Globe_Light], ..position[:])
		}
		proj := view_projection_matrix_with(&view, view_horizon_near_z(&view), false)
		if expected[.Params] != 0 {
			fit, ok := shadow_fit_compute(&view, &light, &proj, nil, {low, high}, map_size, clip_depth, origin)
			hash_u64(&h[.Params], u64(ok))
			if ok {
				hash_fit(&h, &fit)
				receiver := shadow_fit_tile_receiver(&fit, tile, &view, transform)
				hash_f32s(&h[.Tile_Receiver], ..receiver.flat[:])
				hash_f32s(&h[.Tile_Receiver], ..receiver.globe[:])
				if expected[.Caster] != 0 {
					hash_ubo(&h[.Caster], shadow_fit_caster_projection(&fit, tile, &view, transform))
				}
			}
		}
		overscaled := overscaled_tile_id_make(tile.canonical.z, tile.wrap, tile.canonical)
		matrix_ := &proj if rng_below(&r, 2) != 0 else nil
		if expected[.Ground] != 0 {
			hash_ubo(&h[.Ground], globe_ground_projection(&view, matrix_, overscaled, f64(blend)))
		}
	}
	for hash, function in h {
		if expected[function] != 0 {
			testing.expectf(
				t,
				testkit.golden_hash(hash, expected[function]),
				"%v: got %#16x, not %#16x",
				function,
				hash,
				expected[function],
			)
		}
	}
}

hash_fit :: proc(h: ^[Function]Hash, fit: ^Shadow_Fit) {
	p := fit.params
	hash_f32s(
		&h[.Params],
		p.intensity,
		p.ground_darkening,
		p.depth_bias,
		p.penumbra,
		p.texel_size,
		f32(int(fit.cascades)),
	)
	hash_f32s(&h[.Matrices], ..fit.frame_receiver.flat_z[:])
	for &row in fit.frame_receiver.globe_rows {
		hash_f32s(&h[.Matrices], ..row[:])
	}
	hash_mat4(&h[.Matrices], fit.flat_caster_matrix)
	hash_mat4(&h[.Matrices], fit.flat_receiver_matrix)
	hash_mat4(&h[.Matrices], fit.globe_caster_matrix)
	hash_mat4(&h[.Matrices], fit.globe_receiver_matrix)
	bounds := fit.flat_ground_bounds
	hash_f64s(&h[.Matrices], bounds.min.x, bounds.min.y, bounds.max.x, bounds.max.y)
}

mercator :: proc(_: ^Rng) -> View_Projection {
	return view_projection_mercator()
}

globe :: proc(_: ^Rng) -> View_Projection {
	return view_projection_vertical_perspective()
}

transition :: proc(r: ^Rng) -> View_Projection {
	projection, err := view_projection_between(
		mln_style.map_projection_mercator(),
		mln_style.map_projection_vertical_perspective(),
		rng_f64(r, 0.0, 1.0),
	)
	assert(err == nil)
	return projection
}

@(test)
port__render__shadow__fit__mercator_fits_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_views(
		t,
		#partial [Function]Hash {
			.Light = 0xfa72c06734bee57d,
			.Globe_Light = 0xebb203bfeb9147bc,
			.Params = 0x90931d1c7237d818,
			.Matrices = 0x4e8ca189cf8fd897,
			.Tile_Receiver = 0x92ee0a21fdcb9088,
		},
		.Zero_To_One,
		mercator,
	)
}

@(test)
port__render__shadow__fit__mercator_projections_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_views(
		t,
		#partial [Function]Hash {
			.Params = 0x90931d1c7237d818,
			.Caster = 0x545b99ae0b329342,
			.Ground = 0xbb4cb1641d2eaaa8,
		},
		.Zero_To_One,
		mercator,
	)
}

@(test)
port__render__shadow__fit__globe_lights_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_views(
		t,
		#partial [Function]Hash{.Light = 0xfa72c06734bee57d, .Globe_Light = 0xebb203bfeb9147bc},
		.Negative_One_To_One,
		globe,
	)
}

@(test)
port__render__shadow__fit__globe_fits_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_views(
		t,
		#partial [Function]Hash {
			.Params = 0xd23050b3cde78adb,
			.Matrices = 0x5bb6fa98edd0d665,
			.Tile_Receiver = 0xe58f61bdfbfebd7e,
			.Caster = 0x271c26c696ebe66d,
			.Ground = 0xf3885d8d730b0a81,
		},
		.Negative_One_To_One,
		globe,
	)
}

@(test)
port__render__shadow__fit__transition_fits_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_views(
		t,
		#partial [Function]Hash {
			.Light = 0x8dc73424415a5e73,
			.Globe_Light = 0x7c8a93070787c586,
			.Params = 0x4cb1e971e5138ab0,
			.Matrices = 0x1852581bdf6a5fde,
			.Tile_Receiver = 0xbfbf5df5eab85363,
			.Caster = 0xc05730eda33f691c,
			.Ground = 0xa732403c01b8f06c,
		},
		.Zero_To_One,
		transition,
	)
}

// The fits over the ground of a z0 tile that draws, or of a z1 tile that reads
// the same DEM, whose edges some views look past.
expect_ground_fits :: proc(t: ^testing.T, expected: Hash, projection: proc() -> View_Projection) {
	r := Rng(0x0fed_cba9_8765_4321)
	DIM :: 64
	pixels := make([dynamic]u8, 0, DIM * DIM * 4)
	for _ in 0 ..< DIM * DIM {
		red := u8(126 + rng_below(&r, 20))
		green := u8(rng_below(&r, 256))
		blue := u8(rng_below(&r, 256))
		append(&pixels, red, green, blue, 255)
	}
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {DIM, DIM},
		data = pixels,
	}
	defer mln_style.bitmap_image_destroy(&image)
	dem, err := dem_data_make(&image, mln_style.Raster_Encoding_Terrarium{})
	if !testing.expect(t, err == nil, "valid DEM") {
		return
	}
	defer dem_data_destroy(&dem)
	whole := ground_of_tile(&dem, {0, 0, 0}, DEM_COORDS_OWN, 1.3)
	defer support.arc_release(whole)
	quarter := ground_of_tile(&dem, {1, 1, 0}, {scale = 0.5, offset = {0.5, 0.0}}, 0.7)
	defer support.arc_release(quarter)
	grounds := [2]^Terrain_Elevation{whole, quarter}

	h: [Function]Hash
	h[.Params] = HASH_START
	for _ in 0 ..< VIEWS {
		defer free_all(context.temp_allocator)
		view := random_view(&r, projection())
		defer view_destroy(&view)
		light := random_light(&r)
		low := 0.0 if rng_below(&r, 2) == 0 else rng_f64(&r, -500.0, 0.0)
		high := rng_f64(&r, 0.0, 1500.0)
		ground := grounds[rng_below(&r, 2)]
		proj := projection_of(&view)
		fit, ok := shadow_fit_compute(&view, &light, &proj, ground, {low, high}, 2048, .Zero_To_One, .Top_Left)
		hash_u64(&h[.Params], u64(ok))
		if ok {
			p := fit.params
			hash_f32s(
				&h[.Params],
				p.intensity,
				p.ground_darkening,
				p.depth_bias,
				p.penumbra,
				p.texel_size,
				f32(int(fit.cascades)),
			)
			hash_mat4(&h[.Params], fit.flat_caster_matrix)
			hash_mat4(&h[.Params], fit.globe_caster_matrix)
		}
	}
	testing.expectf(t, testkit.golden_hash(h[.Params], expected), "got %#16x, not %#16x", h[.Params], expected)
}

// The ground of the one tile `tile`, over a z0 DEM. A strong reference.
ground_of_tile :: proc(
	dem: ^DEM_Data,
	tile: mln_style.Canonical_Tile_ID,
	coords: Dem_Coords,
	exaggeration: f32,
) -> ^Terrain_Elevation {
	min_, max_ := dem_data_range(dem)
	tiles := make([dynamic]Drawn_Tile)
	append(
		&tiles,
		Drawn_Tile {
			id = overscaled_tile_id_make(tile.z, 0, tile),
			dem = Drawn_Dem {
				id = overscaled_tile_id_data_id(overscaled_tile_id_make(0, 0, {0, 0, 0})),
				image = support.arc_clone(dem.image),
				image_id = dem.image_id,
				dim = u32(dem.dim),
				coords = coords,
				min = min_,
				max = max_,
			},
			drawn = true,
		},
	)
	return terrain_elevation_of_drawn(tiles, dem_unpack_of(dem.encoding), exaggeration, {}, false)
}

@(test)
port__render__shadow__fit__mercator_fits_over_terrain_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_ground_fits(t, 0x7323109008ad691f, view_projection_mercator)
}

@(test)
port__render__shadow__fit__globe_fits_over_terrain_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_ground_fits(t, 0xf77d0b47dd320e2f, view_projection_vertical_perspective)
}

// A ground that drew no tile is at sea level.
@(test)
port__render__shadow__fit__a_ground_without_tiles_is_at_sea_level :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := make_view(37.7749, -122.4194, 15.0, 45.0, 0.0, view_projection_mercator())
	defer view_destroy(&view)
	proj := projection_of(&view)
	light := eval_light({1.15, 210.0, 30.0}, 0.5, 1.0, .Map)
	defer mln_style.light_properties_destroy(&light)
	ground := terrain_elevation_of_drawn(
		make([dynamic]Drawn_Tile),
		dem_unpack_of(mln_style.Raster_Encoding_Terrarium{}),
		1.0,
		{},
		false,
	)
	defer support.arc_release(ground)
	over, ok_over := shadow_fit_compute(&view, &light, &proj, ground, {0.0, 90.0}, 1024, .Zero_To_One, .Top_Left)
	flat, ok_flat := shadow_fit_compute(&view, &light, &proj, nil, {0.0, 90.0}, 1024, .Zero_To_One, .Top_Left)
	testing.expect(t, ok_over && ok_flat)
	testing.expect(t, shadow_fit_equal(&over, &flat))
}

// Fits are equal by value, as `f64`s are: 0 is -0, and NaN is no number.
@(test)
port__render__shadow__fit__fits_are_equal_by_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	fit := Shadow_Fit {
		globe_caster_matrix = linalg.MATRIX4F64_IDENTITY,
	}
	other := fit
	testing.expect(t, shadow_fit_equal(&fit, &other))
	other.flat_caster_matrix[2, 1] = math.copy_sign(f64(0.0), -1.0)
	other.flat_receiver_matrix[2, 1] = math.copy_sign(f64(0.0), -1.0)
	testing.expect(t, shadow_fit_equal(&fit, &other))

	changes := [10]proc(fit: ^Shadow_Fit) {
		proc(fit: ^Shadow_Fit) {fit.params.penumbra = 1.0},
		proc(fit: ^Shadow_Fit) {fit.frame_receiver.globe_rows[2][1] = 1.0},
		proc(fit: ^Shadow_Fit) {fit.cascades = true},
		proc(fit: ^Shadow_Fit) {fit.flat_caster_matrix[3, 3] = 1.0},
		proc(fit: ^Shadow_Fit) {fit.flat_receiver_matrix[0, 3] = 1.0},
		proc(fit: ^Shadow_Fit) {fit.globe_caster_matrix[0, 0] = 2.0},
		proc(fit: ^Shadow_Fit) {fit.globe_receiver_matrix[1, 2] = 1.0},
		proc(fit: ^Shadow_Fit) {fit.flat_ground_bounds.max.y = 1.0},
		proc(fit: ^Shadow_Fit) {fit.flat_center.x = 1.0},
		proc(fit: ^Shadow_Fit) {fit.flat_side = 1.0},
	}
	for change, index in changes {
		changed := fit
		change(&changed)
		testing.expectf(t, !shadow_fit_equal(&fit, &changed), "change %d", index)
	}
	fit.flat_caster_matrix[0, 0] = math.nan_f64()
	testing.expect(t, !shadow_fit_equal(&fit, &fit))
}

// The sum of the hashes of every live buffer's bytes, whatever their order.
buffers :: proc(gpu: ^Fake_Gpu) -> (sum: u64) {
	for _, bytes_ in gpu.buffer_bytes {
		h := HASH_START
		hash_u64(&h, u64(len(bytes_)))
		for word in slice.reinterpret([]u32le, bytes_[:]) {
			h = (h ~ Hash(word)) * 0x100000001b3
		}
		sum += u64(h)
	}
	return sum
}

random_color :: proc(r: ^Rng) -> mln_style.Color {
	red := f32(rng_f64(r, 0.0, 1.0))
	green := f32(rng_f64(r, 0.0, 1.0))
	blue := f32(rng_f64(r, 0.0, 1.0))
	alpha := f32(rng_f64(r, 0.0, 1.0))
	return mln_style.color_rgba(red, green, blue, alpha)
}

// What the sky pass, the globe's depth pass and the ground shadow pass write
// into a fake GPU's buffers over frames of random views, of those up to
// `max_zoom`: a pitched view between the projections covers millions of tiles
// near the ground.
expect_passes :: proc(
	t: ^testing.T,
	expected_sky, expected_depth, expected_ground: Hash,
	max_zoom: u8,
	projection: proc(r: ^Rng) -> View_Projection,
) {
	r := Rng(0x2468_ace0_1357_9bdf)
	sky_hash, depth_hash, ground_hash := HASH_START, HASH_START, HASH_START
	sky_gpu, depth_gpu, ground_gpu := fake_gpu_default(), fake_gpu_default(), fake_gpu_default()
	defer {
		fake_gpu_destroy(&sky_gpu)
		fake_gpu_destroy(&depth_gpu)
		fake_gpu_destroy(&ground_gpu)
	}
	sky_context := draw_context_make(mln_gfx.gpu_caps(&sky_gpu.gpu)^)
	defer draw_context_destroy(&sky_context)
	depth_context := draw_context_make(mln_gfx.gpu_caps(&depth_gpu.gpu)^)
	defer draw_context_destroy(&depth_context)
	ground_context := draw_context_make(mln_gfx.gpu_caps(&ground_gpu.gpu)^)
	defer draw_context_destroy(&ground_context)
	defer {
		draw_context_tear_down(&sky_context, &sky_gpu.gpu)
		draw_context_tear_down(&depth_context, &depth_gpu.gpu)
		draw_context_tear_down(&ground_context, &ground_gpu.gpu)
	}
	sky_pass: Sky_Pass
	defer sky_pass_destroy(&sky_pass)
	depth_pass := globe_depth_pass_default()
	defer globe_depth_pass_destroy(&depth_pass)
	ground_pass := ground_shadow_pass_default()
	defer ground_shadow_pass_destroy(&ground_pass)
	shadow_pass: Shadow_Pass
	defer shadow_pass_destroy(&shadow_pass)
	update := Update_Parameters {
		tile_lod_zoom_tolerance = 4.0,
	}
	for _ in 0 ..< 200 {
		defer free_all(context.temp_allocator)
		view := random_view(&r, projection(&r))
		defer view_destroy(&view)
		if view_integer_zoom(&view) > max_zoom {
			continue
		}
		light := random_light(&r)
		transform := transform_parameters_make(&view)
		defer transform_parameters_destroy(&transform)
		sky_color := random_color(&r)
		horizon_color := random_color(&r)
		sky_horizon_blend := f32(rng_f64(&r, 0.0, 1.0))
		atmosphere_blend := f32(rng_f64(&r, -0.2, 1.0))
		sky := Evaluated_Sky {
			sky_color         = sky_color,
			horizon_color     = horizon_color,
			sky_horizon_blend = sky_horizon_blend,
			atmosphere_blend  = atmosphere_blend,
		}
		pixel_ratio := f32(rng_f64(&r, 0.5, 3.0))
		width := u32(rng_below(&r, 3000))
		height := u32(1 + rng_below(&r, 2000))
		size := mln_gfx.Size{width, height}
		high := rng_f64(&r, 0.0, 1500.0)
		needed := rng_below(&r, 5) != 0
		terrain := rng_below(&r, 8) == 0

		parameters := Paint_Parameters {
			context_         = &sky_context,
			transform_params = &transform,
			light            = &light,
			pixel_ratio      = pixel_ratio,
			renderable_size  = size,
			frame_scissor    = mln_gfx.scissor_whole(size),
		}
		sky_pass_update(&sky_pass, &sky_gpu.gpu, &parameters, &sky)
		if draw := sky_pass_sky(&sky_pass); draw != nil {
			single_draw_upload(draw, &sky_gpu.gpu, &sky_context)
		}
		if draw := sky_pass_atmosphere(&sky_pass); draw != nil {
			single_draw_upload(draw, &sky_gpu.gpu, &sky_context)
		}
		hash_u64(&sky_hash, buffers(&sky_gpu))

		cover := globe_depth_pass_update(&depth_pass, &depth_gpu.gpu, &depth_context, &view, &update, needed)
		defer delete(cover, context.allocator)
		globe_depth_pass_upload(&depth_pass, &depth_gpu.gpu, &depth_context)
		hash_u64(&depth_hash, u64(len(cover)))
		for id in cover {
			hash_u64(&depth_hash, u64(id.canonical.z))
			hash_u64(&depth_hash, u64(id.canonical.x))
			hash_u64(&depth_hash, u64(id.canonical.y))
		}
		hash_u64(&depth_hash, buffers(&depth_gpu))

		shadow := shadow_pass_update(
			&shadow_pass,
			&ground_context,
			&view,
			&light,
			&transform.proj_matrix,
			size,
			nil,
			{0.0, high},
			true,
			true,
		)
		defer support.arc_release(shadow)
		caster: Ground_Layer
		ground_layer_init(&caster, true)
		defer ground_layer_destroy(&caster)
		ground_parameters := Paint_Parameters {
			context_         = &ground_context,
			transform_params = &transform,
			light            = &light,
			shadow           = shadow,
			terrain          = terrain,
		}
		ground_shadow_pass_update(
			&ground_pass,
			&ground_gpu.gpu,
			&ground_parameters,
			&update,
			nil,
			{&caster.render_layer},
			cover,
		)
		ground_shadow_pass_upload(&ground_pass, &ground_gpu.gpu, &ground_context)
		hash_u64(&ground_hash, shadow.epoch if shadow != nil else 0)
		hash_u64(&ground_hash, u64(ground_shadow_pass_is_active(&ground_pass)))
		hash_u64(&ground_hash, buffers(&ground_gpu))

		draw_context_destroy_released(&sky_context, &sky_gpu.gpu)
		draw_context_destroy_released(&depth_context, &depth_gpu.gpu)
		draw_context_destroy_released(&ground_context, &ground_gpu.gpu)
	}
	testing.expectf(
		t,
		testkit.golden_hash(sky_hash, expected_sky),
		"sky: got %#16x, not %#16x",
		sky_hash,
		expected_sky,
	)
	testing.expectf(
		t,
		testkit.golden_hash(depth_hash, expected_depth),
		"depth: got %#16x, not %#16x",
		depth_hash,
		expected_depth,
	)
	testing.expectf(
		t,
		testkit.golden_hash(ground_hash, expected_ground),
		"ground: got %#16x, not %#16x",
		ground_hash,
		expected_ground,
	)
}

@(test)
port__render__sky_pass__mercator_passes_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_passes(t, 0x549b458d86e2d4ee, 0x13f631ef6a6fdd25, 0xe88eb3b26e004c8a, 22, mercator)
}

@(test)
port__render__sky_pass__globe_passes_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_passes(t, 0x1da3a07eb10cdde4, 0xd829f5107edfbdbe, 0xfaa91f9cf0d6549e, 22, globe)
}

@(test)
port__render__sky_pass__transition_passes_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_passes(t, 0xbf36ca27040be0ef, 0xb847e8e5e20e6bb3, 0xff430c2a1bfb91e2, 5, transition)
}

@(test)
port__render__globe__depth_pass__setbacks_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	h := HASH_START
	for zoom in u8(0) ..= 30 {
		hash_f64s(&h, ground_setback(zoom))
	}
	testing.expectf(t, h == 0x6ba94bba068c7852, "got %#16x", h)
}

@(test)
port__render__globe__tile_mesh__meshes_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	h := HASH_START
	for granularity in ([9]u32{0, 1, 2, 3, 7, 32, 128, 254, 1000}) {
		for flags in 0 ..< 8 {
			mesh := create_tile_mesh(
				{
					granularity = granularity,
					generate_borders = flags & 1 != 0,
					extend_to_north_pole = flags & 2 != 0,
					extend_to_south_pole = flags & 4 != 0,
				},
			)
			defer tile_mesh_destroy(&mesh)
			hash_u64(&h, u64(len(mesh.vertices)))
			for vertex in mesh.vertices {
				hash_u64(&h, u64(i64(vertex.x)))
				hash_u64(&h, u64(i64(vertex.y)))
			}
			hash_u64(&h, u64(len(mesh.triangles)))
			for triangle in mesh.triangles {
				for index in triangle {
					hash_u64(&h, u64(index))
				}
			}

			copy_ := tile_mesh_clone(&mesh)
			defer tile_mesh_destroy(&copy_)
			testing.expect(t, tile_mesh_equal(&mesh, &copy_))
			copy_.vertices[0].x += 1
			testing.expect(t, !tile_mesh_equal(&mesh, &copy_))
		}
	}
	testing.expectf(t, h == 0x989e30666e7b4cd5, "got %#16x", h)
}
