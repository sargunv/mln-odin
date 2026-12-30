#+test
#+private file
package mln_builtins

import "core:math"
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

point_desired :: proc(radius: f32) -> f32 {
	return POINT_LINE_TEXELS_PER_SIGMA / (support.max_num(radius, 1.0) / 3.0)
}

polygon_desired :: proc(radius: f32) -> f32 {
	return POLYGON_TEXELS_PER_SIGMA / (support.max_num(radius, 1.0) / 3.0)
}

@(test)
layers__heatmap__layer__tests__target_scale_quantizes_and_clamps_across_radii_and_pixel_ratios :: proc(t: ^testing.T) {
	testkit.begin(t)
	scale :: proc(radius, max_scale: f32) -> f32 {
		state: Target_Scale
		return target_scale_update(&state, point_desired(radius), 1.0, max_scale)
	}
	poly_scale :: proc(radius, max_scale: f32) -> f32 {
		state: Target_Scale
		return target_scale_update(&state, polygon_desired(radius), 1.0, max_scale)
	}

	// Small radius scales up to full device resolution at both DPR 1 and DPR 3.
	testing.expect_value(t, scale(1.0, 1.0), 1.0)
	testing.expect_value(t, scale(1.0, 2.0), 2.0)
	testing.expect_value(t, scale(2.0, 3.0), 3.0)
	testing.expect_value(t, scale(3.0, 3.0), 2.0)

	// Medium point/line radii pick the same logical scale regardless of DPR.
	testing.expect_value(t, scale(6.0, 1.0), 1.0)
	testing.expect_value(t, scale(6.0, 3.0), 1.0)
	testing.expect_value(t, scale(12.0, 1.0), 0.5)
	testing.expect_value(t, scale(12.0, 3.0), 0.5)

	// Polygon edges integrate the Gaussian, so they need 1.0 texel/sigma:
	// r=1 at DPR 2 still hits full device resolution, r=6 stays at half-res,
	// and r=12..24+ coarsen to quarter and eighth resolution.
	testing.expect_value(t, poly_scale(1.0, 2.0), 2.0)
	testing.expect_value(t, poly_scale(6.0, 3.0), 0.5)
	testing.expect_value(t, poly_scale(12.0, 3.0), 0.25)
	testing.expect_value(t, poly_scale(24.0, 3.0), MIN_TARGET_SCALE)

	// Large point/line radii coarsen down to quarter and eighth resolution.
	testing.expect_value(t, scale(20.0, 1.0), 0.25)
	testing.expect_value(t, scale(30.0, 1.0), 0.25)
	testing.expect_value(t, scale(30.0, 3.0), 0.25)
	testing.expect_value(t, scale(40.0, 1.0), MIN_TARGET_SCALE)
	testing.expect_value(t, scale(120.0, 3.0), MIN_TARGET_SCALE)
}

@(test)
layers__heatmap__layer__tests__target_scale_hysteresis_avoids_oscillation_around_step_boundaries :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Boundary between 0.5 and 1.0 sits at desired = 0.5 (point radius = 9.0).
	state: Target_Scale
	testing.expect_value(t, target_scale_update(&state, point_desired(10.0), 1.0, 1.0), 0.5)

	// Shrinking radius slightly past 9.0 stays at 0.5 inside the hysteresis band
	// (desired = 4.5 / 8.0 = 0.5625 <= 0.5 * 1.15 = 0.575).
	testing.expect_value(t, target_scale_update(&state, point_desired(8.0), 1.0, 1.0), 0.5)

	// Past the upper hysteresis threshold (desired = 4.5 / 7.5 = 0.6 > 0.575), it snaps up to 1.0.
	testing.expect_value(t, target_scale_update(&state, point_desired(7.5), 1.0, 1.0), 1.0)

	// Growing radius back past 9.0 stays at 1.0 inside the downward band
	// (desired = 4.5 / 10.0 = 0.45 >= 1.0 / (2.0 * 1.15) = 0.4348).
	testing.expect_value(t, target_scale_update(&state, point_desired(10.0), 1.0, 1.0), 1.0)

	// Past the downward hysteresis threshold (desired = 4.5 / 10.5 = 0.4286 < 0.4348), it snaps down to 0.5.
	testing.expect_value(t, target_scale_update(&state, point_desired(10.5), 1.0, 1.0), 0.5)
}

@(test)
layers__heatmap__layer__tests__target_scale_hysteresis_works_at_non_power_of_two_max_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	state: Target_Scale
	testing.expect_value(t, target_scale_update(&state, point_desired(2.0), 1.0, 3.0), 3.0)

	// Desired drops to 1.5 (above 3.0 / (2.0 * 1.15) ≈ 1.304): stays at 3.0.
	testing.expect_value(t, target_scale_update(&state, point_desired(3.0), 1.0, 3.0), 3.0)

	// Desired drops to 1.125 (< 1.304): coarsens to 2.0.
	testing.expect_value(t, target_scale_update(&state, point_desired(4.0), 1.0, 3.0), 2.0)

	// Desired rises to 2.25 (<= 2.0 * 1.15 = 2.30): stays at 2.0.
	testing.expect_value(t, target_scale_update(&state, point_desired(2.0), 1.0, 3.0), 2.0)

	// Desired rises to 2.5 (> 2.30): snaps back up to 3.0.
	testing.expect_value(t, target_scale_update(&state, point_desired(1.8), 1.0, 3.0), 3.0)
}

@(test)
layers__heatmap__layer__tests__target_scale_preserves_scale_when_empty_and_clamps_on_max_scale_change :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state: Target_Scale
	// First empty frame falls back to default radius (30 -> 0.25).
	testing.expect_value(t, target_scale_update(&state, nil, 1.0, 2.0), 0.25)

	// Once sized for small radius, panning over empty space keeps the current scale.
	testing.expect_value(t, target_scale_update(&state, point_desired(2.0), 1.0, 2.0), 2.0)
	testing.expect_value(t, target_scale_update(&state, nil, 1.0, 2.0), 2.0)

	// Moving to a lower-DPR display (or tighter max_texture_size) clamps immediately.
	testing.expect_value(t, target_scale_update(&state, nil, 1.0, 1.0), 1.0)
	testing.expect_value(t, target_scale_update(&state, point_desired(2.0), 1.0, 0.5), 0.5)
}

@(test)
layers__heatmap__layer__tests__pitch_foreshortening_compresses_distant_kernels_and_saturates_at_horizon :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fov := math.to_radians(f64(36.869_897_6))
	testing.expect_value(t, pitch_foreshortening(0.0, fov), 1.0)

	p30 := pitch_foreshortening(math.to_radians(f64(30.0)), fov)
	p60 := pitch_foreshortening(math.to_radians(f64(60.0)), fov)
	p75 := pitch_foreshortening(math.to_radians(f64(75.0)), fov)
	testing.expect(t, p30 < 1.0 && p30 > p60)
	testing.expect(t, p60 > p75 && p75 > 0.0)

	// At extreme pitch where pitch + fov / 4 >= 90 deg, foreshortening hits 0
	// and Target_Scale snaps up to full device resolution.
	testing.expect_value(t, pitch_foreshortening(math.to_radians(f64(85.0)), fov), 0.0)
	state: Target_Scale
	testing.expect_value(t, target_scale_update(&state, point_desired(80.0), 0.0, 2.0), 2.0)
}

// The constant slots are the ones their programs give.
@(test)
port__layers__heatmap__layer__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_slot :: proc(
		t: ^testing.T,
		program: ^mln_gfx.Program,
		name: string,
		expected: mln_gfx.Texture_Slot,
		loc := #caller_location,
	) {
		slot, ok := mln_gfx.program_texture_slot(program, name)
		testing.expect(t, ok, name, loc = loc)
		testing.expect_value(t, slot, expected, loc)
	}
	expect_slot(t, &programs_heatmap_texture, "color_ramp", HEATMAP_COLOR_RAMP_SLOT)
	expect_slot(t, &programs_heatmap_texture, "image", HEATMAP_IMAGE_SLOT)
	expect_slot(t, &programs_heatmap_texture, "ground_depth", HEATMAP_GROUND_DEPTH_SLOT)
	expect_slot(t, &programs_heatmap_shape, "integral", HEATMAP_INTEGRAL_SLOT)
	for program in ([?]^mln_gfx.Program{&programs_heatmap, &programs_heatmap_grid, &programs_heatmap_shape}) {
		expect_slot(t, program, "feature_rows", HEATMAP_ROW_TEXTURE)
	}
	for program in ([?]^mln_gfx.Program{&programs_heatmap_buffer, &programs_heatmap_grid_buffer, &programs_heatmap_shape_buffer}) {
		buffer, ok := mln_gfx.program_vertices_binding(program, "featureRows")
		testing.expect(t, ok)
		testing.expect_value(t, buffer, HEATMAP_ROW_BUFFER)
	}
}

// Each constant define is one of its program's.
@(test)
port__layers__heatmap__programs__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	shapes, has_shapes := mln_gfx.program_define(&programs_heatmap_texture, "HEATMAP_SHAPES")
	testing.expect(t, has_shapes)
	testing.expect_value(t, shapes, SHAPES)
	polygon, has_polygon := mln_gfx.program_define(&programs_heatmap_shape, "HEATMAP_POLYGON")
	testing.expect(t, has_polygon)
	testing.expect_value(t, polygon, POLYGON)
}

// A query hits, in the middle of the tile and of an upright view, what draws
// heat there, as far as its radius reaches, which is a pixel at least for lines
// and polygons.
@(test)
port__layers__heatmap__layer__a_query_hits_heat_where_it_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	// In tile units from the tile's middle; a pixel is 16.
	SQUARE :: [][2]i16{{-320, -320}, {320, -320}, {320, 320}, {-320, 320}}
	HOLE :: [][2]i16{{-240, -240}, {-240, 240}, {240, 240}, {240, -240}}
	CORNER :: [][2]i16{{-320, 0}, {0, -320}, {320, 0}}
	Case :: struct {
		mode:     mln_style.Heatmap_Geometry_Mode_Type,
		kind:     mln_style.Feature_Type,
		geometry: [][][2]i16,
		radius:   f32,
		query:    [2]i16,
		hits:     bool,
	}
	cases := [?]Case {
		{.Point, .Point, {{{0, 0}}}, 10, {159, 0}, true},
		{.Point, .Point, {{{0, 0}}}, 10, {0, -161}, false},
		{.Point, .Point, {{{0, 0}}}, 0.25, {5, 0}, false},
		// A point past the tile's edge is another tile's.
		{.Point, .Point, {{{4096, 0}}}, 10, {4095, 0}, false},
		{.Point, .Point, {{{4095, -4096}}}, 10, {4095, -4096}, true},
		// Every vertex is a point.
		{.Point, .Polygon, {SQUARE}, 10, {320, 200}, true},
		{.Point, .Polygon, {SQUARE}, 10, {320, 0}, false},
		{.Line, .Point, {{{0, 0}}}, 10, {159, 0}, true},
		{.Line, .Line_String, {{{-320, 0}, {320, 0}}}, 10, {0, 159}, true},
		{.Line, .Line_String, {{{-320, 0}, {320, 0}}}, 10, {0, 161}, false},
		{.Line, .Line_String, {{{-320, 0}, {320, 0}}}, 10, {479, 0}, true},
		{.Line, .Line_String, {{{-320, 0}, {320, 0}}}, 10, {481, 0}, false},
		{.Line, .Line_String, {{{-320, 0}, {320, 0}}}, 0.25, {0, 15}, true},
		{.Line, .Line_String, {{{-320, 0}, {320, 0}}}, 0.25, {0, 17}, false},
		// A line of one place draws nothing.
		{.Line, .Line_String, {{{0, 0}, {0, 0}}}, 10, {0, 0}, false},
		{.Line, .Line_String, {{{0, 0}}}, 10, {0, 0}, false},
		// A line stays open and a polygon's outline closes.
		{.Line, .Line_String, {CORNER}, 5, {0, 0}, false},
		{.Line, .Polygon, {CORNER}, 5, {0, 0}, true},
		{.Line, .Polygon, {SQUARE}, 10, {-161, 0}, true},
		{.Line, .Polygon, {SQUARE}, 10, {0, 0}, false},
		{.Polygon, .Line_String, {CORNER}, 5, {0, 0}, false},
		{.Polygon, .Polygon, {SQUARE}, 10, {0, 0}, true},
		{.Polygon, .Polygon, {SQUARE}, 10, {-479, 0}, true},
		{.Polygon, .Polygon, {SQUARE}, 10, {-481, 0}, false},
		{.Polygon, .Polygon, {SQUARE, HOLE}, 10, {0, 0}, false},
		{.Polygon, .Polygon, {SQUARE, HOLE}, 10, {81, 0}, true},
		{.Polygon, .Polygon, {SQUARE, HOLE}, 0, {280, 0}, true},
		// A polygon without area draws nothing.
		{.Polygon, .Polygon, {{{-320, 0}, {320, 0}, {0, 0}}}, 10, {0, 0}, false},
	}
	for c in cases {
		testing.expectf(t, hits_at(c.mode, c.kind, c.geometry, c.radius, c.query) == c.hits, "%v", c)
	}
}

// Whether a query at the tile units `query` from the middle of the tile 0/0/0,
// which the view fills at 16 units a pixel, hits the heat of a feature of `kind`
// with `geometry`, from there too.
hits_at :: proc(
	mode: mln_style.Heatmap_Geometry_Mode_Type,
	kind: mln_style.Feature_Type,
	geometry: [][][2]i16,
	radius: f32,
	query: [2]i16,
) -> bool {
	SIZE :: 512
	CENTER :: i16(mln_style.EXTENT / 2)
	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	mln_engine.transform_state_set_size(&state, {SIZE, SIZE})
	center, _ := mln_style.unwrapped_lat_lng_make(0.0, 0.0)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, 0.0)
	view := mln_engine.view_clone(&state.view)
	defer mln_engine.view_destroy(&view)

	tile := mln_engine.Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(0, 0, 0)}
	projector := mln_engine.tile_projector_make(&view, tile)
	region := mln_engine.Query_Region {
		geometry             = {CENTER + query},
		view                 = &view,
		projector            = &projector,
		pixels_to_tile_units = f32(mln_style.EXTENT / SIZE),
	}

	type := &render_heatmap_layer_type
	style := mln_style.Layer_Style(mln_style.Heatmap) {
		layout = {heatmap_geometry_mode = mode},
	}
	evaluated := mln_engine.Evaluated_Layer(mln_style.Heatmap) {
		paint = {heatmap_radius = radius},
	}
	values := mln_engine.Layer_Values(mln_style.Heatmap) {
		style     = &style,
		evaluated = &evaluated,
	}
	layer: Render_Heatmap_Layer
	rings := mln_style.tile_feature_geometry_collection_make()
	defer mln_style.tile_feature_geometry_collection_destroy(&rings)
	for points in geometry {
		ring := make(mln_style.Geometry_Coordinates)
		for p in points {
			append(&ring, CENTER + p)
		}
		append(&rings.rings, ring)
	}
	feature := test_feature_make(kind, &rings)
	defer test_feature_destroy(&feature)
	feature_state: mln_style.Feature_State
	hit := type.hit(&layer, &values, &region, &feature.geometry_tile_feature, &rings, &feature_state)
	_, in_place := hit.(mln_engine.Hit_In_Place)
	return in_place
}
