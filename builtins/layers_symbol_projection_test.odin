#+test
#+private file
package mln_builtins

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:os"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

unwrapped_lat_lng :: proc(latitude, longitude: f64) -> mln_style.Unwrapped_Lat_Lng {
	location, err := mln_style.unwrapped_lat_lng_make(latitude, longitude)
	fmt.assertf(err == nil, "%v, %v is no location", latitude, longitude)
	return location
}

// Tile 12/2000/1500, in a 512 px square view of its middle at zoom
// 12.5, pitched 60° and turned 0.4 rad. Free the view with
// `mln_engine.view_destroy`.
pitched_tile :: proc() -> (tile: mln_engine.Overscaled_Tile_ID, view: mln_engine.View) {
	tile = mln_engine.overscaled_tile_id_make(12, 0, mln_style.canonical_tile_id_make(12, 2000, 1500))
	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	mln_engine.transform_state_set_size(&state, {512, 512})
	n := f64(math.PI) * (f64(1.0) - f64(2.0) * f64(1500.5) / f64(4096.0))
	center := unwrapped_lat_lng(
		math.to_degrees(support.atan(support.sinh(n))),
		f64(2000.5) / f64(4096.0) * f64(360.0) - f64(180.0),
	)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, 12.5)
	mln_engine.transform_state_set_pitch(&state, math.to_radians(f64(60)))
	mln_engine.transform_state_set_bearing_rad(&state, -0.4)
	return tile, mln_engine.view_clone(&state.view)
}

// The 24 px line label `glyph_offsets` along `line` from `anchor`, with
// its line's pools. Free the pools with `placed_symbol_pools_destroy`.
line_label :: proc(
	anchor: [2]f32,
	line: [][2]i16,
	glyph_offsets: []f32,
) -> (
	symbol: Placed_Symbol,
	pools: Placed_Symbol_Pools,
) {
	tile_distances := make([dynamic]f32, 0, len(line), context.temp_allocator)
	for p in line {
		append(&tile_distances, linalg.distance(([2]f32)(p), anchor))
	}
	symbol = Placed_Symbol {
		anchor_point      = anchor,
		segment           = 0,
		lower_size        = 24.0,
		upper_size        = 24.0,
		line_offset       = {0.0, 0.0},
		writing_modes     = .Horizontal,
		line              = pool_range_extend(&pools.lines, line),
		tile_distances    = pool_range_extend(&pools.tile_distances, tile_distances[:]),
		glyph_offsets     = pool_range_extend(&pools.glyph_offsets, glyph_offsets),
		glyph_span        = {
			glyph_offsets[0] if len(glyph_offsets) > 0 else 0.0,
			glyph_offsets[len(glyph_offsets) - 1] if len(glyph_offsets) > 0 else 0.0,
		},
		glyph_center_span = {
			glyph_offsets[0] if len(glyph_offsets) > 0 else 0.0,
			glyph_offsets[len(glyph_offsets) - 1] if len(glyph_offsets) > 0 else 0.0,
		},
		start_index       = 0,
		angle             = 0.0,
		height_offset     = 0.0,
	}
	return symbol, pools
}

@(test)
layers__symbol__projection__tests__a_reversed_tile_copy_preserves_reading_direction_only_near_vertical :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	symbol, pools := line_label({}, {{0, 10}, {0, -10}}, {0.0})
	defer placed_symbol_pools_destroy(&pools)
	line := projection_line_label_make(&symbol, &pools)
	viewport := [2]f32{800.0, 400.0}
	near := [2]f32{0.04, 1.0}
	testing.expect(t, !projection_line_label_needs_flip(&line, near, viewport))
	line.previous = Line_Orientation {
		direction = {0, 1},
	}
	testing.expect(t, projection_line_label_needs_flip(&line, near, viewport))
	testing.expect(t, !projection_line_label_needs_flip(&line, {0.05, 1.0}, viewport))
	line.previous = Line_Orientation {
		direction = {0, -1},
	}
	testing.expect(t, !projection_line_label_needs_flip(&line, -near, viewport))
	line.previous = Line_Orientation {
		direction = {1, 0},
	}
	testing.expect(t, projection_line_label_needs_flip(&line, -near, viewport))
}

// A viewport-pitched label along a line away from the view's center is
// spaced by the size its glyphs draw at, which the shaders scale by
// 0.5 + 0.5 × the camera's distance to the center over its distance to
// the anchor.
@(test)
layers__symbol__projection__tests__a_viewport_label_is_spaced_by_the_size_its_glyphs_draw_at :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile, view := pitched_tile()
	defer mln_engine.view_destroy(&view)
	projector := mln_engine.tile_projector_make(&view, mln_engine.overscaled_tile_id_to_unwrapped(tile))
	// Below the view's center, nearer the camera.
	anchor := [2]f32{4100.0, 7200.0}
	symbol, pools := line_label(anchor, {{1000, 7200}, {7000, 7200}}, {-40.0, 40.0})
	defer placed_symbol_pools_destroy(&pools)
	alignment := Line_Label_Alignment {
		glyphs = {pitch = .Viewport, rotation = .Map},
		keep_upright = false,
	}
	size := Symbol_Size_Binder(
		Symbol_Size_Binder_Constant {
			layout_size = 24.0,
			covering_ranges = nil,
			expression = nil,
			default_value = 16.0,
			canonical = nil,
		},
	)
	vertices: [dynamic]Symbol_Dynamic_Layout_Vertex
	defer delete(vertices)
	scratch := line_placer_scratch_default()
	defer line_placer_scratch_destroy(&scratch)
	reproject_line_labels(
		&vertices,
		4 * pool_range_len(symbol.glyph_offsets),
		{symbol},
		{},
		nil,
		&pools,
		&Line_Label_Projection {
			projector = &projector,
			heights = {},
			size_binder = &size,
			translation = {},
			alignment = alignment,
		},
		&scratch,
		nil,
	)
	glyphs := make([dynamic][2]f32, context.temp_allocator)
	for i := 0; i < len(vertices); i += 4 {
		append(&glyphs, vertices[i].a1.xy)
	}
	if len(glyphs) != 2 {
		testing.expectf(t, false, "two glyphs: %v", glyphs[:])
		return
	}
	first, last := glyphs[0], glyphs[1]
	testing.expectf(t, glam.vec2_is_finite(first) && glam.vec2_is_finite(last), "both glyphs show: %v", glyphs[:])
	font_size := linalg.distance(first, last) / 80.0 * 24.0

	projected := mln_engine.tile_projector_project(&projector, &{f64(anchor.x), f64(anchor.y)}, 0.0)
	camera_to_anchor := projected.signed_distance_from_camera / mln_engine.view_camera_to_center_distance(&view)
	drawn := 24.0 * f32(0.5 + 0.5 / camera_to_anchor)
	testkit.expect_relative_eq(t, font_size, drawn, max_relative = 1e-3)
	testing.expectf(t, camera_to_anchor < 0.8, "%v of the camera's distance to the center", camera_to_anchor)
}

@(test)
layers__symbol__projection__tests__line_label_behind_the_camera_is_hidden :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := mln_engine.overscaled_tile_id_make(17, 0, mln_style.canonical_tile_id_make(14, 8192, 8192))
	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	mln_engine.transform_state_set_size(&state, {512, 512})
	limits := mln_engine.camera_limits_default()
	limits.max_pitch = f64(85.0)
	if err := mln_engine.transform_state_set_limits(&state, limits); err != nil {
		testing.fail_now(t, err.message)
	}
	// Look north at 85° tilt from the center of tile 14/8192/8192.
	n := f64(math.PI) * (f64(1.0) - f64(2.0) * f64(8192.5) / f64(16384.0))
	center := unwrapped_lat_lng(
		math.to_degrees(support.atan(support.sinh(n))),
		f64(8192.5) / f64(16384.0) * f64(360.0) - f64(180.0),
	)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, 17.5)
	mln_engine.transform_state_set_pitch(&state, math.to_radians(f64(85)))
	view := &state.view
	projector := mln_engine.tile_projector_make(view, mln_engine.overscaled_tile_id_to_unwrapped(tile))

	// South of the camera at zoom 17.5: negative w, inverted clip coords land in the sky.
	anchor := [2]f32{4096.0, 7500.0}
	projected := mln_engine.tile_projector_project(&projector, &{f64(anchor.x), f64(anchor.y)}, 0.0)
	testing.expectf(t, projected.signed_distance_from_camera < 0.0, "expected behind camera: %v", projected)
	testing.expectf(
		t,
		abs(projected.point.x) < 1.0 && abs(projected.point.y) < 1.0,
		"inverted into sky: %v",
		projected,
	)

	symbol, pools := line_label(anchor, {{2000, 7500}, {6000, 7500}}, {-20.0, 20.0})
	defer placed_symbol_pools_destroy(&pools)
	alignment := Line_Label_Alignment {
		glyphs = {pitch = .Viewport, rotation = .Map},
		keep_upright = false,
	}
	size := Symbol_Size_Binder(
		Symbol_Size_Binder_Constant {
			layout_size = 24.0,
			covering_ranges = nil,
			expression = nil,
			default_value = 16.0,
			canonical = nil,
		},
	)
	vertices: [dynamic]Symbol_Dynamic_Layout_Vertex
	defer delete(vertices)
	scratch := line_placer_scratch_default()
	defer line_placer_scratch_destroy(&scratch)
	reproject_line_labels(
		&vertices,
		4 * pool_range_len(symbol.glyph_offsets),
		{symbol},
		{},
		nil,
		&pools,
		&Line_Label_Projection {
			projector = &projector,
			heights = {},
			size_binder = &size,
			translation = {},
			alignment = alignment,
		},
		&scratch,
		nil,
	)
	hidden := true
	for v in vertices {
		hidden &&= !support.is_finite(v.a1[0]) && !support.is_finite(v.a1[1])
	}
	testing.expect(t, hidden, "glyphs should be hidden")
}

// The next number of a golden line, whose floats are the hexadecimal digits of
// their bits.
Golden_Line :: struct {
	rest: string, // Borrowed: valid until the golden file is freed.
}

golden_int :: proc(line: ^Golden_Line) -> int {
	word, _ := support.split_whitespace_next(&line.rest)
	value, ok := support.parse_int(int, word)
	fmt.assertf(ok, "%q is no integer of the golden file", word)
	return value
}

golden_f32 :: proc(line: ^Golden_Line) -> f32 {
	word, _ := support.split_whitespace_next(&line.rest)
	bits, ok := support.parse_int_radix(u32, word, 16)
	fmt.assertf(ok, "%q is no f32 of the golden file", word)
	return transmute(f32)bits
}

golden_f64 :: proc(line: ^Golden_Line) -> f64 {
	word, _ := support.split_whitespace_next(&line.rest)
	bits, ok := support.parse_int_radix(u64, word, 16)
	fmt.assertf(ok, "%q is no f64 of the golden file", word)
	return transmute(f64)bits
}

golden_vec2 :: proc(line: ^Golden_Line) -> [2]f32 {
	x := golden_f32(line)
	y := golden_f32(line)
	return {x, y}
}

// Expects `actual` to be the next number bit for bit, any NaN for a NaN.
expect_golden_f32 :: proc(t: ^testing.T, line: ^Golden_Line, actual: f32, what: string, loc := #caller_location) {
	expected := golden_f32(line)
	same := testkit.golden_float(actual, expected) || (actual != actual && expected != expected)
	testing.expectf(t, same, "%s: %v (%x), expected %v", what, actual, transmute(u32)actual, expected, loc = loc)
}

expect_golden_vec2 :: proc(t: ^testing.T, line: ^Golden_Line, actual: [2]f32, what: string, loc := #caller_location) {
	expect_golden_f32(t, line, actual.x, what, loc)
	expect_golden_f32(t, line, actual.y, what, loc)
}

expect_golden_matrix :: proc(
	t: ^testing.T,
	line: ^Golden_Line,
	actual: matrix[4, 4]f64,
	what: string,
	loc := #caller_location,
) {
	for x in glam.d_mat4_to_cols_array(actual) {
		expected := golden_f64(line)
		same := testkit.golden_float(x, expected) || (x != x && expected != expected)
		testing.expectf(t, same, "%s: %v, expected %v", what, x, expected, loc = loc)
	}
}

expect_golden_glyph :: proc(
	t: ^testing.T,
	line: ^Golden_Line,
	actual: Placed_Glyph,
	what: string,
	loc := #caller_location,
) {
	expect_golden_vec2(t, line, actual.point, what, loc)
	expect_golden_f32(t, line, actual.height, what, loc)
	expect_golden_f32(t, line, actual.angle, what, loc)
	expect_golden_f32(t, line, actual.tile_distance.prev_tile_distance, what, loc)
	expect_golden_f32(t, line, actual.tile_distance.last_segment_viewport_distance, what, loc)
}

// What the oracle records in testdata/symbol_projection, bit for bit: the
// matrices, the vertices of `reproject_line_labels`, and each label's glyphs,
// heights and orientation, over drawn views, tiles, alignments and lines.
@(test)
port__layers__symbol__projection__matches_rust_over_drawn_line_labels :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes, read_err := os.read_entire_file(
		testkit.package_file("testdata/symbol_projection/cases.txt"),
		context.allocator,
	)
	if !testing.expectf(t, read_err == nil, "no golden file: %v", read_err) {
		return
	}
	defer delete(bytes)
	rest := string(bytes)
	cases := 0
	for header in support.lines_next(&rest) {
		line := Golden_Line{header}
		projection_golden_case(t, &line, &rest, cases)
		cases += 1
		if testing.failed(t) {
			return
		}
	}
	testing.expect_value(t, cases, 96)
}

// One case, whose first line is `line` and whose others are the next of `rest`.
projection_golden_case :: proc(t: ^testing.T, line: ^Golden_Line, rest: ^string, number: int) {
	next_line :: proc(rest: ^string) -> Golden_Line {
		text, ok := support.lines_next(rest)
		fmt.assertf(ok, "the golden file ends early")
		return {text}
	}
	name :: proc(number: int, what: string, label := -1) -> string {
		return fmt.tprintf("case %d, label %d, %s", number, label, what)
	}

	globe := golden_int(line) == 1
	width := u32(golden_int(line))
	height := u32(golden_int(line))
	latitude := golden_f64(line)
	longitude := golden_f64(line)
	zoom := golden_f64(line)
	pitch := golden_f64(line)
	bearing := golden_f64(line)
	z := u8(golden_int(line))
	x := u32(golden_int(line))
	y := u32(golden_int(line))
	alignment: Line_Label_Alignment
	alignment.glyphs.pitch = Alignment(golden_int(line))
	alignment.glyphs.rotation = Alignment(golden_int(line))
	alignment.keep_upright = golden_int(line) == 1
	translation := golden_vec2(line)
	size := golden_f32(line)
	label_count := golden_int(line)

	state := mln_engine.transform_state_default()
	defer mln_engine.transform_state_destroy(&state)
	if globe {
		mln_engine.transform_state_set_projection(&state, mln_engine.view_projection_vertical_perspective())
	}
	mln_engine.transform_state_set_size(&state, {width, height})
	limits := mln_engine.camera_limits_default()
	limits.max_pitch = f64(85.0)
	if err := mln_engine.transform_state_set_limits(&state, limits); err != nil {
		testing.fail_now(t, err.message)
	}
	center := unwrapped_lat_lng(latitude, longitude)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, zoom)
	mln_engine.transform_state_set_pitch(&state, pitch)
	mln_engine.transform_state_set_bearing_rad(&state, bearing)
	view := &state.view
	tile := mln_engine.Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(z, x, y)}
	projector := mln_engine.tile_projector_make(view, tile)

	pools: Placed_Symbol_Pools
	defer placed_symbol_pools_destroy(&pools)
	symbols := make([]Placed_Symbol, label_count, context.temp_allocator)
	hidden := make([]bool, label_count, context.temp_allocator)
	follows := make([]bool, label_count, context.temp_allocator)
	for &symbol, i in symbols {
		label := next_line(rest)
		symbol.anchor_point = golden_vec2(&label)
		symbol.segment = golden_int(&label)
		symbol.lower_size = size
		symbol.upper_size = size
		symbol.line_offset = golden_vec2(&label)
		symbol.writing_modes = Writing_Mode(golden_int(&label))
		hidden[i] = golden_int(&label) == 1
		follows[i] = golden_int(&label) == 1
		points := make([][2]i16, golden_int(&label), context.temp_allocator)
		for &p in points {
			p.x = i16(golden_int(&label))
			p.y = i16(golden_int(&label))
		}
		symbol.line = pool_range_extend(&pools.lines, points)
		distances := make([]f32, golden_int(&label), context.temp_allocator)
		for &distance in distances {
			distance = golden_f32(&label)
		}
		symbol.tile_distances = pool_range_extend(&pools.tile_distances, distances)
		offsets := make([]f32, golden_int(&label), context.temp_allocator)
		for &offset in offsets {
			offset = golden_f32(&label)
		}
		symbol.glyph_offsets = pool_range_extend(&pools.glyph_offsets, offsets)
	}

	pixels_to_tile_units := mln_engine.unwrapped_tile_id_pixels_to_tile_units(tile, 1.0, f32(zoom))
	matrices := next_line(rest)
	expect_golden_matrix(t, &matrices, tile_skew_matrix(view), name(number, "the skew matrix"))
	expect_golden_matrix(
		t,
		&matrices,
		label_plane_matrix(alignment.glyphs, view, pixels_to_tile_units),
		name(number, "the label plane's matrix"),
	)
	expect_golden_matrix(
		t,
		&matrices,
		gl_coord_matrix(alignment.glyphs, view, pixels_to_tile_units),
		name(number, "the GL coordinates' matrix"),
	)

	size_binder := Symbol_Size_Binder(Symbol_Size_Binder_Constant{layout_size = size, default_value = 16.0})
	vertices: [dynamic]Symbol_Dynamic_Layout_Vertex
	defer delete(vertices)
	scratch := line_placer_scratch_default()
	defer line_placer_scratch_destroy(&scratch)
	reproject_line_labels(
		&vertices,
		4 * len(pools.glyph_offsets),
		symbols,
		hidden,
		nil,
		&pools,
		&Line_Label_Projection {
			projector = &projector,
			heights = {},
			size_binder = &size_binder,
			translation = translation,
			alignment = alignment,
		},
		&scratch,
		follows,
	)
	reprojected := next_line(rest)
	vertex_count := golden_int(&reprojected)
	testing.expect_value(t, len(vertices), vertex_count)
	if len(vertices) != vertex_count {
		return
	}
	for vertex, i in vertices {
		if i % 4 == 0 {
			for value in vertex.a1 {
				expect_golden_f32(t, &reprojected, value, name(number, "a vertex"))
			}
		} else {
			testing.expect_value(t, transmute([4]u32)vertex.a1, transmute([4]u32)vertices[i - i % 4].a1)
		}
	}

	plane := label_plane_projector_make(&projector, {}, alignment.glyphs, pixels_to_tile_units, translation)
	raised := label_plane_projector_raised(&plane, 12.5)
	for &symbol, i in symbols {
		probe := next_line(rest)
		heights := make([]Maybe(f32), len(placed_symbol_pools_line(&pools, &symbol)), context.temp_allocator)
		for &h in heights {
			h = golden_f32(&probe)
		}
		placer := Line_Placer {
			label_plane = &raised,
			scratch     = &scratch,
		}
		label := line_placer_begin(&placer, projection_line_label_make(&symbol, &pools), size)
		// The golden answers are over drawn heights of the ground.
		label.heights = heights
		label.anchor_height = golden_f32(&probe)
		for _ in 0 ..< 5 {
			offset := golden_f32(&probe)
			flip := golden_int(&probe) == 1
			glyph, placed := label_placer_glyph_at(&label, offset, flip)
			what := name(number, fmt.tprintf("the glyph at %x, flip %v", transmute(u32)offset, flip), i)
			fits := golden_int(&probe) == 1
			if !testing.expectf(t, placed == fits, "%s: fits %v, expected %v", what, placed, fits) {
				return
			}
			if placed {
				expect_golden_glyph(t, &probe, glyph, what)
				clip := label_plane_projector_to_clip_space(&raised, glyph.point, glyph.height)
				expect_golden_vec2(t, &probe, clip, what)
			}
			expect_golden_f32(t, &probe, label_placer_line_height(&label, offset * 20.0), what)
		}
		for keep_upright in ([2]bool{false, true}) {
			what := name(number, fmt.tprintf("oriented, keep_upright %v", keep_upright), i)
			outcome := golden_int(&probe)
			placement, unplaced := label_placer_orient(&label, keep_upright)
			actual: int
			switch unplaced {
			case .None:
				switch _ in placement {
				case Line_Placement_Empty:
					actual = 0
				case Line_Placement_Single:
					actual = 1
				case Line_Placement_Span:
					actual = 2
				}
			case .Not_Enough_Room:
				actual = 3
			case .Use_Vertical:
				actual = 4
			}
			if !testing.expectf(t, actual == outcome, "%s: outcome %d, expected %d", what, actual, outcome) {
				return
			}
			if unplaced != .None {
				continue
			}
			switch p in placement {
			case Line_Placement_Empty:
			case Line_Placement_Single:
				testing.expect_value(t, p.flip, golden_int(&probe) == 1)
				expect_golden_glyph(t, &probe, p.glyph, what)
			case Line_Placement_Span:
				testing.expect_value(t, p.flip, golden_int(&probe) == 1)
				expect_golden_glyph(t, &probe, p.first, what)
				expect_golden_glyph(t, &probe, p.last, what)
			}
		}
		projected := [3]Projected_Point {
			label_plane_projector_project(&raised, symbol.anchor_point),
			label_plane_projector_project_at(&raised, symbol.anchor_point, 300.0),
			label_plane_projector_to_clip_space_from_tile(&raised, symbol.anchor_point),
		}
		for p in projected {
			what := name(number, "a projected anchor", i)
			expect_golden_vec2(t, &probe, p.point, what)
			expect_golden_f32(t, &probe, p.camera_distance, what)
			testing.expectf(t, p.occluded == (golden_int(&probe) == 1), "%s: occluded %v", what, p.occluded)
		}
	}
}

// Each kind of size reads its own fields: `size` where the feature doesn't
// matter, `lower_size` where the zoom doesn't, and else both sizes.
@(test)
port__layers__symbol__projection__a_size_is_evaluated_by_its_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	symbol := Placed_Symbol {
		lower_size = 10.0,
		upper_size = 18.0,
	}
	expected := [Size_Kind]f32 {
		.Constant  = 24.0,
		.Camera    = 24.0,
		.Source    = 10.0,
		.Composite = 12.0,
	}
	for size, kind in expected {
		evaluated := Zoom_Evaluated_Size {
			kind   = kind,
			size_t = 0.25,
			size   = 24.0,
		}
		testing.expectf(t, evaluate_size_for_feature(&evaluated, &symbol) == size, "%v", kind)
	}
}
