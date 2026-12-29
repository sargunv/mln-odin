#+test
#+private file
package mln_builtins

import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

unwrapped_lat_lng :: proc(latitude, longitude: f64) -> mln_style.Unwrapped_Lat_Lng {
	location, err := mln_style.unwrapped_lat_lng_make(latitude, longitude)
	fmt.assertf(err == nil, "%v, %v is no location", latitude, longitude)
	return location
}

// Free the view with `mln_engine.view_destroy`.
steeply_pitched_view :: proc() -> (tile: mln_engine.Overscaled_Tile_ID, view: mln_engine.View) {
	tile = mln_engine.overscaled_tile_id_make(17, 0, mln_style.canonical_tile_id_make(14, 8192, 8192))
	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	mln_engine.transform_state_set_size(&state, {512, 512})
	limits := mln_engine.camera_limits_default()
	limits.max_pitch = f64(85.0)
	if err := mln_engine.transform_state_set_limits(&state, limits); err != nil {
		fmt.panicf("the limits: %s", err.message)
	}
	n := f64(math.PI) * (f64(1.0) - f64(2.0) * f64(8192.5) / f64(16384.0))
	center := unwrapped_lat_lng(
		math.to_degrees(libc.atan(libc.sinh(n))),
		f64(8192.5) / f64(16384.0) * f64(360.0) - f64(180.0),
	)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, 17.5)
	mln_engine.transform_state_set_pitch(&state, math.to_radians(f64(85)))
	return tile, mln_engine.view_clone(&state.view)
}

// An indexed feature with every field 0 or empty, which always overlaps, as the
// tests' collision features have. Free it with
// `mln_engine.indexed_subfeature_destroy`.
always_overlapping_subfeature :: proc() -> mln_engine.Indexed_Subfeature {
	return {
		index = 0,
		source_layer_name = support.shared_string_create(""),
		bucket_leader_id = support.shared_string_create(""),
		sort_index = 0,
		bucket_instance_id = 0,
		collision_group_id = 0,
		overlap_mode = .Always,
		stands_at = nil,
	}
}

@(test)
layers__symbol__placement__collision__tests__behind_camera_and_past_horizon_symbols_are_occluded :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tile, view := steeply_pitched_view()
	defer mln_engine.view_destroy(&view)
	index := mln_engine.collision_index_make(&view, .Continuous)
	defer mln_engine.collision_index_destroy(&index)
	unwrapped := mln_engine.overscaled_tile_id_to_unwrapped(tile)
	tile_projector := mln_engine.tile_projector_make(&view, unwrapped)
	pixels_to_tile_units := mln_engine.unwrapped_tile_id_pixels_to_tile_units(
		unwrapped,
		1.0,
		f32(mln_engine.view_zoom(&view)),
	)
	label_plane := label_plane_projector_make(
		&tile_projector,
		{},
		{pitch = .Viewport, rotation = .Viewport},
		pixels_to_tile_units,
		{},
	)
	base_part := Part_Collision {
		tile_projector = &tile_projector,
		label_plane = &label_plane,
		heights = {},
		translation = {},
		pixel_ratio = 1.0,
		scale = 1.0,
		pitch_factor = f32(math.cos(mln_engine.view_pitch(&view)) * mln_engine.view_camera_to_center_distance(&view)),
		overlap_mode = .Always,
		alignment = {pitch = .Viewport, rotation = .Viewport},
		keep_upright = false,
		avoid_edges = nil,
		collision_group = mln_engine.COLLISION_GROUP_ALL,
		every_circle = false,
	}
	pools: Placed_Symbol_Pools

	cases := [?]struct {
		label:                string,
		anchor:               [2]f32,
		translation:          [2]f32,
		expect_behind_camera: bool,
	} {
		{"behind camera", {4096.0, 7500.0}, {}, true},
		{"translated behind camera", {4096.0, 4096.0}, {0.0, 3404.0}, true},
		{"past horizon", {4096.0, -100_000.0}, {}, false},
	}
	for c in cases {
		label, anchor := c.label, c.anchor
		drawn := anchor + c.translation
		projected := mln_engine.tile_projector_project(&tile_projector, &{f64(drawn.x), f64(drawn.y)}, 0.0)
		if c.expect_behind_camera {
			testing.expectf(t, projected.signed_distance_from_camera < 0.0, "%s: %v", label, projected)
		} else {
			testing.expectf(
				t,
				mln_engine.tile_projector_is_past_mercator_horizon(
					&tile_projector,
					projected.signed_distance_from_camera,
				),
				"%s: %v",
				label,
				projected,
			)
		}
		testing.expectf(t, abs(projected.point.x) < 1.0 && abs(projected.point.y) < 1.0, "%s: %v", label, projected)

		part := base_part
		part.translation = c.translation

		symbol := Placed_Symbol {
			anchor_point   = anchor,
			segment        = 0,
			lower_size     = 16.0,
			upper_size     = 16.0,
			line_offset    = {0.0, 0.0},
			writing_modes  = .Horizontal,
			line           = {},
			tile_distances = {},
			glyph_offsets  = {},
			glyph_span     = {0.0, 0.0},
			start_index    = 0,
			angle          = 0.0,
			height_offset  = 0.0,
		}
		run := Label_Run {
			symbol          = &symbol,
			vertical_symbol = nil,
			pools           = &pools,
			font_size       = 16.0,
		}
		boxes := []Collision_Box {
			{anchor = anchor, x1 = -20.0, y1 = -10.0, x2 = 20.0, y2 = 10.0, signed_distance_from_anchor = 0.0},
		}
		feature := Collision_Feature {
			boxes           = {},
			indexed_feature = always_overlapping_subfeature(),
			line_collision  = Line_Collision_None{},
		}
		defer collision_feature_destroy(&feature)
		projected_boxes: [dynamic]Maybe(mln_engine.Shape)
		defer delete(projected_boxes)
		scratch := line_placer_scratch_default()
		defer line_placer_scratch_destroy(&scratch)
		result := place_feature(&index, &part, &feature, boxes, &run, nil, &projected_boxes, &scratch)
		testing.expectf(t, !result.placed, "%s: viewport symbol must not place", label)
		testing.expectf(t, result.occluded, "%s: viewport symbol must be occluded even for Overlap::Always", label)
		testing.expectf(t, len(projected_boxes) == 0, "%s: no collision box should be reserved", label)

		// This copy borrows the names of `feature`.
		line_feature := feature
		line_feature.line_collision = Line_Collision_Prebuilt{}
		line_boxes: [dynamic]Maybe(mln_engine.Shape)
		defer delete(line_boxes)
		line_result := place_feature(&index, &part, &line_feature, boxes, &run, nil, &line_boxes, &scratch)
		testing.expectf(t, !line_result.placed, "%s: line symbol must not place", label)
		testing.expectf(t, line_result.occluded, "%s: line anchor must be occluded", label)
	}
}

// Free the view with `mln_engine.view_destroy`.
flat_tile_view :: proc() -> (tile: mln_engine.Overscaled_Tile_ID, view: mln_engine.View) {
	tile = mln_engine.overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	mln_engine.transform_state_set_size(&state, {512, 512})
	center := unwrapped_lat_lng(0.0, 0.0)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, 0.0)
	return tile, mln_engine.view_clone(&state.view)
}

make_line_symbol :: proc(
	pools: ^Placed_Symbol_Pools,
	anchor: [2]f32,
	line: [][2]i16,
	glyph_offsets: []f32,
	line_offset: [2]f32,
	writing_modes: Writing_Mode,
) -> Placed_Symbol {
	distances := make([dynamic]f32, 0, len(line), context.temp_allocator)
	for p in line {
		append(&distances, linalg.distance(([2]f32)(p), anchor))
	}
	return {
		anchor_point = anchor,
		segment = 0,
		lower_size = 24.0,
		upper_size = 24.0,
		line_offset = line_offset,
		writing_modes = writing_modes,
		line = pool_range_extend(&pools.lines, line),
		tile_distances = pool_range_extend(&pools.tile_distances, distances[:]),
		glyph_offsets = pool_range_extend(&pools.glyph_offsets, glyph_offsets),
		glyph_span = {
			glyph_offsets[0] if len(glyph_offsets) > 0 else 0.0,
			glyph_offsets[len(glyph_offsets) - 1] if len(glyph_offsets) > 0 else 0.0,
		},
		start_index = 0,
		angle = 0.0,
		height_offset = 0.0,
	}
}

// The centers of the circles among `shapes`, in temp memory.
circle_centers :: proc(shapes: []Maybe(mln_engine.Shape)) -> [][2]f32 {
	centers := make([dynamic][2]f32, context.temp_allocator)
	for s in shapes {
		shape := s.? or_continue
		if circle, ok := shape.(mln_engine.Shape_Circle); ok {
			append(&centers, circle.center)
		}
	}
	return centers[:]
}

@(test)
layers__symbol__placement__collision__tests__along_path_circles_follow_off_centre_flip_offset_and_writing_mode :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Expect :: enum {
		Placed_East,
		Placed_West,
		Unplaced,
	}
	Case :: struct {
		name:         string,
		line:         [][2]i16,
		offsets:      []f32,
		line_offset:  [2]f32,
		keep_upright: bool,
		expect:       Expect,
	}

	tile, view := flat_tile_view()
	defer mln_engine.view_destroy(&view)
	index := mln_engine.collision_index_make(&view, .Continuous)
	defer mln_engine.collision_index_destroy(&index)
	unwrapped := mln_engine.overscaled_tile_id_to_unwrapped(tile)
	tile_projector := mln_engine.tile_projector_make(&view, unwrapped)
	pixels_to_tile_units := mln_engine.unwrapped_tile_id_pixels_to_tile_units(
		unwrapped,
		1.0,
		f32(mln_engine.view_zoom(&view)),
	)
	pixel_ratio := 1.0 / pixels_to_tile_units
	label_plane := label_plane_projector_make(
		&tile_projector,
		{},
		{pitch = .Viewport, rotation = .Map},
		pixels_to_tile_units,
		{},
	)
	base_part := Part_Collision {
		tile_projector = &tile_projector,
		label_plane = &label_plane,
		heights = {},
		translation = {},
		pixel_ratio = pixel_ratio,
		scale = 1.0,
		pitch_factor = f32(math.cos(mln_engine.view_pitch(&view)) * mln_engine.view_camera_to_center_distance(&view)),
		overlap_mode = .Always,
		alignment = {pitch = .Viewport, rotation = .Map},
		keep_upright = true,
		avoid_edges = nil,
		collision_group = mln_engine.COLLISION_GROUP_ALL,
		every_circle = true,
	}
	feature := Collision_Feature {
		boxes = {},
		indexed_feature = always_overlapping_subfeature(),
		line_collision = Line_Collision_Along_Path{radius = 12.0 * pixels_to_tile_units},
	}
	defer collision_feature_destroy(&feature)
	anchor := [2]f32{4096.0, 4096.0}
	anchor_grid := mln_engine.project_anchor(&index, &tile_projector, anchor, 0.0).point

	// Horizontal cases: expected sign of circle centers relative to anchor.x.
	east_to_west := [][2]i16{{7000, 4096}, {1000, 4096}}
	// Anchor near the start of an east-to-west line: unflipped fits west,
	// flipped runs off the east start and must not place.
	short_east_start := [][2]i16{{4200, 4096}, {1000, 4096}}

	cases := []Case {
		{
			name = "east-to-west keep-upright false stays west",
			line = east_to_west,
			offsets = {12.0, 36.0, 60.0, 84.0},
			line_offset = {0.0, 0.0},
			keep_upright = false,
			expect = .Placed_West,
		},
		// line_offset.x is not negated on flip: glyph +20 flips to -20 along east-to-west (+20 east),
		// while line_offset.x = +80 moves 80 px west (along line direction), net 60 px west.
		{
			name = "east-to-west flip preserves line_offset.x direction",
			line = east_to_west,
			offsets = {10.0, 20.0},
			line_offset = {80.0, 0.0},
			keep_upright = true,
			expect = .Placed_West,
		},
		{
			name = "single-glyph east-to-west flips via segment upright",
			line = east_to_west,
			offsets = {48.0},
			line_offset = {0.0, 0.0},
			keep_upright = true,
			expect = .Placed_East,
		},
		{
			name = "flipped label off line start does not reserve ghost circles",
			line = short_east_start,
			offsets = {12.0, 36.0, 60.0, 84.0},
			line_offset = {0.0, 0.0},
			keep_upright = true,
			expect = .Unplaced,
		},
	}

	scratch := line_placer_scratch_default()
	defer line_placer_scratch_destroy(&scratch)
	for case_ in cases {
		name := case_.name
		pools: Placed_Symbol_Pools
		defer placed_symbol_pools_destroy(&pools)
		symbol := make_line_symbol(&pools, anchor, case_.line, case_.offsets, case_.line_offset, .Horizontal)
		run := Label_Run {
			symbol          = &symbol,
			vertical_symbol = nil,
			pools           = &pools,
			font_size       = 24.0,
		}
		part := base_part
		part.keep_upright = case_.keep_upright
		shapes: [dynamic]Maybe(mln_engine.Shape)
		defer delete(shapes)
		result := place_feature(&index, &part, &feature, {}, &run, nil, &shapes, &scratch)
		centers := circle_centers(shapes[:])
		switch case_.expect {
		case .Unplaced:
			testing.expectf(t, !result.placed, "%s: should not place", name)
			testing.expectf(t, len(centers) == 0, "%s: should reserve no circles: %v", name, centers)
		case .Placed_East:
			testing.expectf(t, result.placed, "%s: should place", name)
			testing.expectf(t, len(centers) != 0, "%s: should emit circles", name)
			all_east := true
			for c in centers {
				all_east &&= c.x > anchor_grid.x
			}
			testing.expectf(
				t,
				all_east,
				"%s: expected all circles east of anchor (%v), got %v",
				name,
				anchor_grid.x,
				centers,
			)
		case .Placed_West:
			testing.expectf(t, result.placed, "%s: should place", name)
			testing.expectf(t, len(centers) != 0, "%s: should emit circles", name)
			all_west := true
			for c in centers {
				all_west &&= c.x < anchor_grid.x
			}
			testing.expectf(
				t,
				all_west,
				"%s: expected all circles west of anchor (%v), got %v",
				name,
				anchor_grid.x,
				centers,
			)
		}
	}

	// Steep CJK (Writing_Mode.Both) lines switch to the vertical run:
	// north-to-south stays unflipped (circles south of anchor); south-to-north
	// flips to read top-to-bottom (circles also south of anchor). Give the
	// vertical run a longer reach than horizontal to verify it is sampled.
	steep_lines := [?]struct {
		name: string,
		line: [][2]i16,
	} {
		{"steep north-to-south", {{4096, 1000}, {4096, 7000}}},
		{"steep south-to-north flips", {{4096, 7000}, {4096, 1000}}},
	}
	for steep in steep_lines {
		name := steep.name
		pools: Placed_Symbol_Pools
		defer placed_symbol_pools_destroy(&pools)
		horiz := make_line_symbol(&pools, anchor, steep.line, {12.0, 36.0}, {0.0, 0.0}, .Both)
		vert := make_line_symbol(&pools, anchor, steep.line, {12.0, 36.0, 84.0, 120.0}, {0.0, 0.0}, .Vertical)
		run := Label_Run {
			symbol          = &horiz,
			vertical_symbol = &vert,
			pools           = &pools,
			font_size       = 24.0,
		}
		shapes: [dynamic]Maybe(mln_engine.Shape)
		defer delete(shapes)
		result := place_feature(&index, &base_part, &feature, {}, &run, nil, &shapes, &scratch)
		centers := circle_centers(shapes[:])
		testing.expectf(t, result.placed, "%s: should place", name)
		testing.expectf(t, len(centers) != 0, "%s: should emit circles", name)
		// In grid coordinates (+y is south/down on screen), both vertical
		// left-anchored labels draw south of the anchor, reaching the
		// vertical run's 120 px far end (well past horizontal's 36 px).
		all_south := true
		max_y := math.inf_f32(-1)
		for c in centers {
			all_south &&= c.y > anchor_grid.y
			max_y = support.max_num(max_y, c.y)
		}
		testing.expectf(
			t,
			all_south,
			"%s: expected all circles south of anchor (%v), got %v",
			name,
			anchor_grid.y,
			centers,
		)
		testing.expectf(
			t,
			max_y > anchor_grid.y + 100.0,
			"%s: expected circles to reach vertical run's far end (> %v), got max_y = %v",
			name,
			anchor_grid.y + 100.0,
			max_y,
		)
	}
}
