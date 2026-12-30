#+test
#+private file
package mln_builtins

// The tile index and `cut_tile` on small inputs: tiles' errors, where a world
// that wraps or doesn't puts features, and what cutting keeps.

import "core:math"
import "core:slice"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"

// The features of GeoJSON text, in the world square. Free them with
// `features_destroy`.
read :: proc(t: ^testing.T, text: string, loc := #caller_location) -> Features {
	parsed, parse_err := geojson.geo_json_from_str(text)
	if !testing.expectf(t, parse_err == nil, "%v", parse_err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	features, err := mln_style.features(parsed)
	if !testing.expectf(t, err == nil, "%v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return project_features(features)
}

// A feature without properties. Takes ownership of `geometry`.
feature_make :: proc(geometry: geo_types.Geometry(f64)) -> mln_style.Feature(f64, mln_style.Property_Map) {
	return mln_style.feature_make(geometry, nil, property_map_destroy)
}

// Takes ownership of `geometry`; free the result with `features_destroy`.
one_feature :: proc(geometry: geo_types.Geometry(f64)) -> Features {
	features := make(Features)
	append(&features, feature_make(geometry))
	return features
}

line_f64 :: proc(points: [][2]f64) -> geo_types.Geometry(f64) {
	return geo_types.line_string_from_iter(points)
}

// A line in a tile's units.
line_i16 :: proc(points: [][2]i16) -> geo_types.Geometry(i16) {
	return geo_types.line_string_from_iter(points)
}

// A strong reference; an error ends the test.
tile_of :: proc(
	t: ^testing.T,
	index: ^Tile_Index,
	z: u8,
	x, y: u32,
	loc := #caller_location,
) -> ^Shared_Tile_Features {
	tile, err := tile_index_tile(index, z, x, y)
	if !testing.expectf(t, err == nil, "%d/%d/%d: %v", z, x, y, err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return tile
}

// A strong reference; an error ends the test.
parts_of :: proc(
	t: ^testing.T,
	index: ^Tile_Index,
	z: u8,
	x, y: u32,
	loc := #caller_location,
) -> ^mln_engine.Feature_Parts {
	parts, err := tile_index_parts(index, z, x, y)
	if !testing.expectf(t, err == nil, "%d/%d/%d: %v", z, x, y, err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return parts
}

// The number of features of tile `x`, `y` at zoom `z`.
expect_tile_len :: proc(t: ^testing.T, index: ^Tile_Index, z: u8, x, y: u32, expected: int, loc := #caller_location) {
	tile := tile_of(t, index, z, x, y, loc)
	defer support.arc_release(tile)
	testing.expect_value(t, len(tile.geo_json_features), expected, loc = loc)
}

// Checks that `tile` has one feature, of the geometry `expected`, which it
// takes ownership of.
expect_geometry :: proc(
	t: ^testing.T,
	tile: Tile_Features,
	expected: geo_types.Geometry(i16),
	name := "",
	loc := #caller_location,
) {
	expected := expected
	defer geo_types.geometry_destroy(&expected)
	if !testing.expectf(t, len(tile) == 1, "%s: %d features", name, len(tile), loc = loc) {
		return
	}
	geometry, ok := &tile[0].geometry.?
	if !testing.expectf(t, ok, "%s: no geometry", name, loc = loc) {
		return
	}
	testing.expectf(
		t,
		geo_types.geometry_equal(geometry, &expected),
		"%s: %v != %v",
		name,
		geometry^,
		expected,
		loc = loc,
	)
}

@(test)
sources__geojson__tile__tests__index__a_line_through_a_vertex_on_a_tile_border_is_cut_there_with_its_metrics :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// The second vertex is on the border of tile 13/2344/3134.
	line := read(
		t,
		`{"type": "Feature", "properties": {}, "geometry": {"type": "LineString", "coordinates":
            [[-77.031373697916663, 38.895516493055553], [-77.01416015625, 38.887532552083336], [-76.99, 38.87]]}}`,
	)
	defer features_destroy(&line)
	options := GEOJSON_TILE_OPTIONS_DEFAULT
	options.tile.line_metrics = true
	options.tile.buffer = 2048
	options.tile.extent = 8192
	index := geojson_tile_index_make(line[:], options)
	defer tile_index_destroy(&index)

	tile := tile_of(t, &index, 13, 2344, 3134)
	defer support.arc_release(tile)
	if !testing.expect_value(t, len(tile.geo_json_features), 1) do return
	expect_geometry(t, tile.geo_json_features, line_i16({{-2048, 2747}, {408, 5037}}))
	properties := &tile.geo_json_features[0].properties.property_map
	start_value, has_start := mln_style.sorted_map_get(properties, "mapbox_clip_start")
	if !testing.expect(t, has_start) do return
	start, start_ok := start_value.(f64)
	if !testing.expect(t, start_ok) do return
	end_value, has_end := mln_style.sorted_map_get(properties, "mapbox_clip_end")
	if !testing.expect(t, has_end) do return
	end, end_ok := end_value.(f64)
	if !testing.expect(t, end_ok) do return
	testkit.expect_abs_diff_eq(t, 0.660_622, start, epsilon = 1e-5)
	testkit.expect_abs_diff_eq(t, 1.0, end, epsilon = 1e-5)
}

// Twice the signed area of a ring, positive for clockwise with y down.
shoelace :: proc(ring: [][2]i16) -> i64 {
	sum := i64(0)
	for p, i in ring {
		q := ring[(i + 1) % len(ring)]
		sum += i64(p.x) * i64(q.y) - i64(q.x) * i64(p.y)
	}
	return sum
}

// A vertex in the middle of a straight side, which a tile's border passes
// through, ends the tile's part of it.
@(test)
sources__geojson__tile__tests__index__a_straight_side_through_a_vertex_on_a_tile_border_is_cut_there :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	features := read(
		t,
		`{"type": "GeometryCollection", "geometries": [
            {"type": "LineString", "coordinates": [[-90, 66.51326], [0, 66.51326], [90, 66.51326]]},
            {"type": "Polygon", "coordinates": [[[-90, 0], [0, 0], [90, 0], [90, 66.51326], [-90, 66.51326], [-90, 0]]]}
        ]}`,
	)
	defer features_destroy(&features)
	options := GEOJSON_TILE_OPTIONS_DEFAULT
	options.tile.buffer = 0
	index := geojson_tile_index_make(features[:], options)
	defer tile_index_destroy(&index)

	tile := tile_of(t, &index, 1, 1, 0)
	defer support.arc_release(tile)
	if !testing.expect_value(t, len(tile.geo_json_features), 2) do return
	line, _ := &tile.geo_json_features[0].geometry.?
	expected_line := line_i16({{0, 2048}, {2048, 2048}})
	defer geo_types.geometry_destroy(&expected_line)
	testing.expectf(t, geo_types.geometry_equal(line, &expected_line), "%v", line^)
	geometry, _ := &tile.geo_json_features[1].geometry.?
	polygon, is_polygon := &geometry.(geo_types.Polygon(i16))
	if !testing.expectf(t, is_polygon, "%v", geometry^) do return
	for corner in ([4][2]i16{{0, 4096}, {2048, 4096}, {2048, 2048}, {0, 2048}}) {
		testing.expectf(t, slice.contains(polygon.exterior.coords[:], corner), "%v %v", corner, polygon^)
	}
}

@(test)
sources__geojson__tile__tests__index__polygon_rings_are_closed_and_rewound :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The first polygon is wound as RFC 7946 wants, the second the other
	// way round, both with a hole. The second one's outer ring is open.
	features := read(
		t,
		`{"type": "MultiPolygon", "coordinates": [
            [[[0, 0], [40, 0], [40, 40], [0, 40], [0, 0]], [[10, 10], [10, 30], [30, 30], [30, 10], [10, 10]]],
            [[[-40, 0], [-40, 40], [-80, 40], [-80, 0]], [[-50, 10], [-70, 10], [-70, 30], [-50, 30], [-50, 10]]]
        ]}`,
	)
	defer features_destroy(&features)
	index := geojson_tile_index_make(features[:], GEOJSON_TILE_OPTIONS_DEFAULT)
	defer tile_index_destroy(&index)
	tile := tile_of(t, &index, 0, 0, 0)
	defer support.arc_release(tile)
	if !testing.expect(t, len(tile.geo_json_features) > 0) do return
	geometry, ok := &tile.geo_json_features[0].geometry.?
	if !testing.expect(t, ok) do return
	polygons, is_multi_polygon := &geometry.(geo_types.Multi_Polygon(i16))
	if !testing.expectf(t, is_multi_polygon, "%v", geometry^) do return
	testing.expect_value(t, len(polygons.polygons), 2)
	is_closed :: proc(ring: ^geo_types.Line_String(i16)) -> bool {
		return len(ring.coords) == 0 || ring.coords[0] == ring.coords[len(ring.coords) - 1]
	}
	for &polygon in polygons.polygons {
		holes := polygon.interiors[:]
		if !testing.expectf(t, len(holes) == 1, "%v", polygon) do return
		exterior := &polygon.exterior
		hole := &holes[0]
		testing.expectf(t, is_closed(exterior) && is_closed(hole), "%v", polygon)
		testing.expectf(t, shoelace(exterior.coords[:]) > 0, "outer ring %v", exterior^)
		testing.expectf(t, shoelace(hole.coords[:]) < 0, "hole %v", hole^)
	}
}

@(test)
sources__geojson__tile__tests__index__a_tile_past_the_max_zoom_or_the_last_row_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	features := read(t, `{"type": "Point", "coordinates": [0, 0]}`)
	defer features_destroy(&features)
	options := GEOJSON_TILE_OPTIONS_DEFAULT
	options.max_zoom = 4
	index := geojson_tile_index_make(features[:], options)
	defer tile_index_destroy(&index)
	past_max, past_max_err := tile_index_tile(&index, 5, 0, 0)
	defer support.arc_release(past_max)
	testing.expect(t, past_max == nil)
	testing.expect_value(t, past_max_err, Tile_Error(Tile_Error_Zoom_Past_Max(5)))
	past_end, past_end_err := tile_index_tile(&index, 2, 0, 4)
	defer support.arc_release(past_end)
	testing.expect(t, past_end == nil)
	testing.expect_value(t, past_end_err, Tile_Error(Tile_Error_Row_Past_End{z = 2, y = 4}))
	// Columns wrap around the world, and share the tile.
	tile := tile_of(t, &index, 1, 1, 1)
	defer support.arc_release(tile)
	wrapped := tile_of(t, &index, 1, 3, 1)
	defer support.arc_release(wrapped)
	testing.expect(t, wrapped == tile)
}

@(test)
sources__geojson__tile__tests__index__an_index_of_no_features_has_empty_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	index := geojson_tile_index_make(nil, GEOJSON_TILE_OPTIONS_DEFAULT)
	defer tile_index_destroy(&index)
	expect_tile_len(t, &index, 0, 0, 0, 0)
	expect_tile_len(t, &index, 7, 37, 48, 0)
}

// Geometries in the world square itself, the unit square, in a world that
// wraps or doesn't, and the one feature that a tile of theirs has, in the
// tile's units.
Wrap_Case :: struct {
	name:       string,
	geometries: []geo_types.Geometry(f64), // Owned, but for the slice.
	wraps:      bool,
	tile:       Wrap_Case_Tile,
	expected:   geo_types.Geometry(i16), // Owned.
}

// A tile's zoom, column and row.
Wrap_Case_Tile :: struct {
	z:    u8,
	x, y: u32,
}

@(test)
sources__geojson__tile__tests__index__a_tile_has_what_lies_within_its_buffer_in_a_world_that_wraps_or_not :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	cases := [4]Wrap_Case {
		{
			"without wrap, is cut at the buffer around the world",
			{line_f64({{0.25, -3.0}, {0.75, 0.5}, {1.25, 0.5}})},
			false,
			{0, 0, 0},
			line_i16({{2770, -64}, {3072, 2048}, {4160, 2048}}),
		},
		{
			"wraps around the antimeridian",
			{geo_types.point_make(f64(0.999), 0.25)},
			true,
			{1, 0, 0},
			geo_types.point_make(i16(-8), 2048),
		},
		{
			"is cut above and below the world",
			{line_f64({{0.25, -3.0}, {0.75, 3.0}})},
			true,
			{0, 0, 0},
			line_i16({{2043, -64}, {2395, 4160}}),
		},
		{
			"leaves out points outside the world",
			{
				geo_types.point_make(f64(0.5), 5.0),
				geo_types.point_make(f64(0.5), math.INF_F64),
				geo_types.point_make(f64(0.5), 0.5),
			},
			false,
			{0, 0, 0},
			geo_types.point_make(i16(2048), 2048),
		},
	}
	for c_ in cases {
		features := make(Features)
		defer features_destroy(&features)
		for geometry in c_.geometries {
			append(&features, feature_make(geometry))
		}
		options := GEOJSON_TILE_OPTIONS_DEFAULT
		options.wrap = c_.wraps
		index := geojson_tile_index_make(features[:], options)
		defer tile_index_destroy(&index)
		tile := tile_of(t, &index, c_.tile.z, c_.tile.x, c_.tile.y)
		defer support.arc_release(tile)
		expect_geometry(t, tile.geo_json_features, c_.expected, c_.name)
	}
}

@(test)
sources__geojson__tile__tests__index__a_world_without_wrap_has_no_tile_beside_it_and_copies_nothing_across_the_antimeridian :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GEOJSON_TILE_OPTIONS_DEFAULT
	options.wrap = false
	{
		in_the_two_top_tiles := one_feature(geo_types.multi_point_from_dynamic([][2]f64{{0.25, 0.25}, {0.75, 0.25}}))
		defer features_destroy(&in_the_two_top_tiles)
		index := geojson_tile_index_make(in_the_two_top_tiles[:], options)
		defer tile_index_destroy(&index)
		expect_tile_len(t, &index, 1, 0, 0, 1)
		expect_tile_len(t, &index, 1, 2, 0, 0)
		expect_tile_len(t, &index, 1, max(u32), 0, 0)
	}

	point := project_features(one_feature(geo_types.point_make(f64(179.9), -10.0)))
	defer features_destroy(&point)
	index := geojson_tile_index_make(point[:], options)
	defer tile_index_destroy(&index)
	expect_tile_len(t, &index, 1, 0, 1, 0)
	expect_tile_len(t, &index, 1, 1, 1, 1)
}

// The least and greatest x and y of `polygon`.
bounds :: proc(polygon: ^geo_types.Polygon(i16)) -> [4]i16 {
	ring := polygon.exterior.coords[:]
	result := [4]i16{max(i16), max(i16), min(i16), min(i16)}
	for p in ring {
		result[0] = min(result[0], p.x)
		result[1] = min(result[1], p.y)
		result[2] = max(result[2], p.x)
		result[3] = max(result[3], p.y)
	}
	return result
}

// The bounds of the one polygon that `tile` has.
part_bounds :: proc(t: ^testing.T, tile: ^mln_engine.Feature_Parts, loc := #caller_location) -> [4]i16 {
	features := tile.features.geo_json_features
	if !testing.expect_value(t, len(features), 1, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	geometry, ok := &features[0].geometry.?
	if !testing.expect(t, ok, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	polygon, is_polygon := &geometry.(geo_types.Polygon(i16))
	if !testing.expectf(t, is_polygon, "%v", geometry^, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return bounds(polygon)
}

// A rectangle in the world square, from `x1` to `x2`, a fifth of a tile
// of zoom 2 high, in the tiles at y = 1 there. Free it with
// `features_destroy`.
rectangle :: proc(x1, x2: f64) -> Features {
	rect := geo_types.rect_make([2]f64{x1, 0.30}, [2]f64{x2, 0.35})
	return one_feature(geo_types.rect_to_polygon(rect))
}

@(test)
sources__geojson__tile__tests__index__a_tile_holds_a_polygon_under_two_tiles_across_whole_beside_its_part_of_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// 1.4 tiles of zoom 2 across, from the tile at x = 0 to the one at
	// x = 2.
	features := rectangle(0.20, 0.55)
	defer features_destroy(&features)
	index := geojson_tile_index_make(features[:], GEOJSON_TILE_OPTIONS_DEFAULT)
	defer tile_index_destroy(&index)
	Case :: struct {
		x:     u32,
		part:  [4]i16,
		whole: [4]i16,
	}
	cases := [3]Case {
		{0, {3277, 819, 4160, 1638}, {3277, 819, 9011, 1638}},
		{1, {-64, 819, 4160, 1638}, {-819, 819, 4915, 1638}},
		{2, {-64, 819, 819, 1638}, {-4915, 819, 819, 1638}},
	}
	for c_ in cases {
		tile := parts_of(t, &index, 2, c_.x, 1)
		defer support.arc_release(tile)
		if !testing.expectf(t, len(tile.whole_polygons) == 1, "%v", tile.whole_polygons) do return
		whole := &tile.whole_polygons[0]
		if !testing.expectf(t, whole.feature == 0 && whole.part == 0, "%v", whole^) do return
		part := part_bounds(t, tile)
		testing.expectf(t, part == c_.part, "the part in the tile at x = %d: %v", c_.x, part)
		whole_bounds := bounds(&whole.polygon)
		testing.expectf(t, whole_bounds == c_.whole, "the whole in the tile at x = %d: %v", c_.x, whole_bounds)
	}
}

@(test)
sources__geojson__tile__tests__index__a_tile_holds_no_polygon_whole_that_it_holds_all_of_or_that_is_two_tiles_across :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// 2.2 tiles of zoom 2 across, which a tile there holds its part of,
	// and 1.1 tiles of zoom 1.
	features := rectangle(0.20, 0.75)
	defer features_destroy(&features)
	index := geojson_tile_index_make(features[:], GEOJSON_TILE_OPTIONS_DEFAULT)
	defer tile_index_destroy(&index)
	{
		tile := parts_of(t, &index, 2, 1, 1)
		defer support.arc_release(tile)
		testing.expect_value(t, part_bounds(t, tile), [4]i16{-64, 819, 4160, 1638})
		testing.expectf(t, len(tile.whole_polygons) == 0, "%v", tile.whole_polygons)
	}
	{
		tile := parts_of(t, &index, 1, 0, 0)
		defer support.arc_release(tile)
		if !testing.expect(t, len(tile.whole_polygons) > 0) do return
		testing.expect_value(t, bounds(&tile.whole_polygons[0].polygon), [4]i16{1638, 2458, 6144, 2867})
	}

	// Within the one tile of zoom 0.
	tile := parts_of(t, &index, 0, 0, 0)
	defer support.arc_release(tile)
	testing.expectf(t, len(tile.whole_polygons) == 0, "%v", tile.whole_polygons)
}

@(test)
sources__geojson__tile__tests__index__a_tile_holds_no_polygon_whole_that_has_more_points_than_a_buildings_footprint :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// As wide as the rectangle that tiles hold whole, with 2000 points
	// along its top.
	ring := make([dynamic][2]f64, context.temp_allocator)
	for i in 0 ..< 2000 {
		append(&ring, [2]f64{0.20 + 0.35 * f64(i) / 1999.0, 0.30})
	}
	append(&ring, [2]f64{0.55, 0.35}, [2]f64{0.20, 0.35}, [2]f64{0.20, 0.30})
	features := one_feature(geo_types.polygon_make(geo_types.line_string_from_iter(ring[:]), nil))
	defer features_destroy(&features)
	index := geojson_tile_index_make(features[:], GEOJSON_TILE_OPTIONS_DEFAULT)
	defer tile_index_destroy(&index)
	tile := parts_of(t, &index, 2, 1, 1)
	defer support.arc_release(tile)
	testing.expect_value(t, part_bounds(t, tile), [4]i16{-64, 819, 4160, 1638})
	testing.expectf(t, len(tile.whole_polygons) == 0, "%v", tile.whole_polygons)
}

@(test)
sources__geojson__tile__tests__index__cut_tile_puts_a_feature_in_its_tiles_units :: proc(t: ^testing.T) {
	testkit.begin(t)
	features := one_feature(geo_types.point_make(f64(0.75), 0.25))
	defer features_destroy(&features)
	options := TILE_OPTIONS_DEFAULT
	tile := cut_tile(features[:], 1, 1, 0, &options, false, false)
	defer tile_features_destroy(&tile)
	expect_geometry(t, tile, geo_types.point_make(i16(2048), 2048))
}

// The points of the line that is the tile's only feature, borrowed.
only_line :: proc(t: ^testing.T, tile: Tile_Features, loc := #caller_location) -> (line: [][2]i16, ok: bool) {
	if !testing.expect_value(t, len(tile), 1, loc = loc) {
		return
	}
	geometry, has_geometry := &tile[0].geometry.?
	if !testing.expect(t, has_geometry, loc = loc) {
		return
	}
	line_string, is_line := &geometry.(geo_types.Line_String(i16))
	if !testing.expectf(t, is_line, "%v", geometry^, loc = loc) {
		return
	}
	return line_string.coords[:], true
}

// A line that ends past the coordinates that a tile's vertices hold is cut
// where they end, so that it keeps its direction: without clipping, and
// with a buffer that reaches farther than they do.
cut_tile_keeps_the_direction_of_a_line_that_ends_far_from_the_tile :: proc(t: ^testing.T, buffer: u16, clip: bool) {
	// From the middle of tile 5/10/10 to 10 tiles east and 2 south of it.
	features := one_feature(line_f64({{10.5 / 32.0, 10.5 / 32.0}, {20.5 / 32.0, 12.5 / 32.0}}))
	defer features_destroy(&features)
	options := TILE_OPTIONS_DEFAULT
	options.extent = 8192
	options.buffer = buffer
	tile := cut_tile(features[:], 5, 10, 10, &options, false, clip)
	defer tile_features_destroy(&tile)
	line, ok := only_line(t, tile)
	if !ok do return
	if !testing.expectf(t, len(line) == 2, "%v", line) do return
	start, end := line[0], line[1]
	testing.expect_value(t, start, [2]i16{4096, 4096})
	// The farthest coordinate of a vertex that keeps a flag beside it.
	testing.expect_value(t, end.x, max(i16) / 2)
	slope := f64(end.y - start.y) / f64(end.x - start.x)
	testkit.expect_abs_diff_eq(t, slope, 0.2, epsilon = 1e-3)
}

@(test)
sources__geojson__tile__tests__index__cut_tile_keeps_the_direction_of_a_line_that_ends_far_from_the_tile__case_1_unclipped :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	cut_tile_keeps_the_direction_of_a_line_that_ends_far_from_the_tile(t, 64, false)
}

@(test)
sources__geojson__tile__tests__index__cut_tile_keeps_the_direction_of_a_line_that_ends_far_from_the_tile__case_2_unclipped_with_a_wide_buffer :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	cut_tile_keeps_the_direction_of_a_line_that_ends_far_from_the_tile(t, 16384, false)
}

@(test)
sources__geojson__tile__tests__index__cut_tile_keeps_the_direction_of_a_line_that_ends_far_from_the_tile__case_3_clipped_at_a_wide_buffer :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	cut_tile_keeps_the_direction_of_a_line_that_ends_far_from_the_tile(t, 16384, true)
}

// A tile keeps what its vertices' coordinates reach whole, which is
// farther before its edges than after them: two tiles before.
cut_tile_keeps_an_unclipped_line_as_far_before_the_tile_as_its_vertices_reach :: proc(
	t: ^testing.T,
	from: f64,
	x: i16,
) {
	// Along the middle of tile 5/10/10, from column `from` to the tile's own.
	features := one_feature(line_f64({{from / 32.0, 10.5 / 32.0}, {10.5 / 32.0, 10.5 / 32.0}}))
	defer features_destroy(&features)
	options := TILE_OPTIONS_DEFAULT
	options.extent = 8192
	tile := cut_tile(features[:], 5, 10, 10, &options, false, false)
	defer tile_features_destroy(&tile)
	line, ok := only_line(t, tile)
	if !ok do return
	expected := [2][2]i16{{x, 4096}, {4096, 4096}}
	testing.expectf(t, slice.equal(line, expected[:]), "%v != %v", line, expected)
}

@(test)
sources__geojson__tile__tests__index__cut_tile_keeps_an_unclipped_line_as_far_before_the_tile_as_its_vertices_reach__case_1_within_reach :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	cut_tile_keeps_an_unclipped_line_as_far_before_the_tile_as_its_vertices_reach(t, 8.5, -12288)
}

@(test)
sources__geojson__tile__tests__index__cut_tile_keeps_an_unclipped_line_as_far_before_the_tile_as_its_vertices_reach__case_2_past_reach :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	cut_tile_keeps_an_unclipped_line_as_far_before_the_tile_as_its_vertices_reach(t, 0.5, min(i16) / 2)
}

// Free it with `tile_index_destroy`.
raised_index :: proc(t: ^testing.T, data: string, tile: Tile_Options, loc := #caller_location) -> Tile_Index {
	parsed, parse_err := geojson.geo_json_from_str(data)
	if !testing.expectf(t, parse_err == nil, "%v", parse_err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	source_options := mln_style.geo_json_options_default()
	defer mln_style.geo_json_options_destroy(&source_options)
	source_options.height_mode = .Absolute
	source, err := mln_style.source_features_make(parsed, &source_options)
	if !testing.expectf(t, err == nil, "%v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	world := mln_style.mercator
	source = mln_style.source_features_into_world(source, &world)
	defer mln_style.source_features_destroy(&source)
	options := GEOJSON_TILE_OPTIONS_DEFAULT
	options.tile = tile
	return tile_index_from_source(&source, &world, options)
}

// Checks the heights of feature `feature` of `tile`.
expect_heights :: proc(
	t: ^testing.T,
	tile: ^mln_engine.Feature_Parts,
	feature: int,
	expected: []f32,
	loc := #caller_location,
) {
	if !testing.expect(t, feature < len(tile.heights), "no heights", loc = loc) do return
	meters := tile.heights[feature].meters[:]
	testing.expectf(t, slice.equal(meters, expected), "%v != %v", meters, expected, loc = loc)
}

// The property `name` of feature `feature` of `tile`, if it is a number.
double_property :: proc(
	t: ^testing.T,
	tile: ^mln_engine.Feature_Parts,
	feature: int,
	name: string,
	loc := #caller_location,
) -> f64 {
	property, found := mln_style.sorted_map_get(
		&tile.features.geo_json_features[feature].properties.property_map,
		name,
	)
	if !testing.expect(t, found, name, loc = loc) do return 0.0
	number, is_number := property.(f64)
	testing.expect(t, is_number, name, loc = loc)
	return number
}

@(test)
sources__geojson__tile__tests__index__a_summit_on_a_straight_line_appears_when_its_height_exceeds_the_tolerance :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := TILE_OPTIONS_DEFAULT
	options.tolerance = 0.01
	options.buffer = 0
	// At the equator the tolerance is about 98 meters at zoom 0 and 49 at zoom 1.
	index := raised_index(t, `{"type":"LineString","coordinates":[[-120,0],[-90,0,70],[-60,0]]}`, options)
	defer tile_index_destroy(&index)
	root := parts_of(t, &index, 0, 0, 0)
	defer support.arc_release(root)
	expect_heights(t, root, 0, {0.0, 0.0})
	left := parts_of(t, &index, 1, 0, 1)
	defer support.arc_release(left)
	expect_heights(t, left, 0, {0.0, 70.0, 0.0})
}

@(test)
sources__geojson__tile__tests__index__adjacent_tiles_agree_on_height_and_progress_after_a_vertical_climb :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := TILE_OPTIONS_DEFAULT
	options.line_metrics = true
	options.tolerance = 0.0
	options.buffer = 0
	index := raised_index(t, `{"type":"LineString","coordinates":[[-90,0,-20],[-90,0,80],[90,0,120]]}`, options)
	defer tile_index_destroy(&index)
	left := parts_of(t, &index, 1, 0, 1)
	defer support.arc_release(left)
	right := parts_of(t, &index, 1, 1, 1)
	defer support.arc_release(right)
	expect_heights(t, left, 0, {-20.0, 80.0, 100.0})
	expect_heights(t, right, 0, {100.0, 120.0})
	end := double_property(t, left, 0, "mapbox_clip_end")
	testing.expect_value(t, end, double_property(t, right, 0, "mapbox_clip_start"))
	testing.expectf(t, end > 0.5 && end < 1.0, "%v", end)
}

@(test)
sources__geojson__tile__tests__index__reversing_a_polygon_ring_reverses_its_heights_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	index := raised_index(
		t,
		`{"type":"Polygon","coordinates":[
            [[0,0,1],[30,0,2],[30,30,3],[0,30,4],[0,0,1]],
            [[10,10,5],[20,10,6],[20,20,7],[10,20,8],[10,10,5]]
        ]}`,
		TILE_OPTIONS_DEFAULT,
	)
	defer tile_index_destroy(&index)
	tile := parts_of(t, &index, 0, 0, 0)
	defer support.arc_release(tile)
	expect_heights(t, tile, 0, {1.0, 4.0, 3.0, 2.0, 1.0, 5.0, 6.0, 7.0, 8.0, 5.0})
}

@(test)
sources__geojson__tile__tests__index__a_vertical_line_in_a_collection_keeps_its_length_and_its_own_heights :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := TILE_OPTIONS_DEFAULT
	options.line_metrics = true
	options.tolerance = 0.0
	index := raised_index(
		t,
		`{"type":"GeometryCollection","geometries":[
            {"type":"Point","coordinates":[0,0,17]},
            {"type":"MultiLineString","coordinates":[[[0,0,1],[0,0,1]],[[0,0,-3],[0,0,42]]]}
        ]}`,
		options,
	)
	defer tile_index_destroy(&index)
	tile := parts_of(t, &index, 0, 0, 0)
	defer support.arc_release(tile)
	if !testing.expect_value(t, len(tile.features.geo_json_features), 2) do return
	expect_heights(t, tile, 0, {17.0})
	expect_heights(t, tile, 1, {-3.0, 42.0})
	testing.expect_value(t, double_property(t, tile, 1, "mapbox_clip_start"), 0.0)
	testing.expect_value(t, double_property(t, tile, 1, "mapbox_clip_end"), 1.0)
}
