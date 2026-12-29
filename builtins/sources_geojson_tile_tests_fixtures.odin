#+test
#+private file
package mln_builtins

// Cuts the GeoJSON of testdata/geojson-vt. A tile compares with its expected
// one by its features' properties (numbers within 4 ULPs) and ids, not by their
// coordinates.

import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// The text lives in temp memory.
load_file :: proc(t: ^testing.T, name: string, loc := #caller_location) -> string {
	rel := fmt.tprintf("testdata/geojson-vt/%s", name)
	data, ok := testkit.read_crate_file(t, "crates/core/builtins", rel, context.temp_allocator, loc = loc)
	if !ok {
		testing.fail_now(t, loc = loc)
	}
	return string(data)
}

// The features of the fixture `name`, in the world square. Free them with
// `features_destroy`.
read :: proc(t: ^testing.T, name: string, loc := #caller_location) -> Features {
	parsed, parse_err := geojson.geo_json_from_str(load_file(t, name, loc))
	if !testing.expectf(t, parse_err == nil, "%s: %v", name, parse_err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	features, err := mln_style.features(parsed)
	if !testing.expectf(t, err == nil, "%s: %v", name, err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return project_features(features)
}

// The JSON of the fixture `name`. Free it with `serde_json.value_destroy`.
read_json :: proc(t: ^testing.T, name: string, loc := #caller_location) -> serde_json.Value {
	json, err := serde_json.from_str(load_file(t, name, loc))
	if !testing.expectf(t, err == nil, "%s: %v", name, err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return json
}

to_double :: proc(v: ^mln_style.Feature_Value) -> f64 {
	#partial switch x in v {
	case f64:
		return x
	case i64:
		return f64(x)
	case u64:
		return f64(x)
	case:
		return math.nan_f64()
	}
}

assert_properties_eq :: proc(t: ^testing.T, a, b: ^mln_style.Property_Map, loc := #caller_location) {
	testing.expectf(
		t,
		mln_style.sorted_map_len(a) == mln_style.sorted_map_len(b),
		"%v vs %v",
		a.keys,
		b.keys,
		loc = loc,
	)
	it := mln_style.sorted_map_iter(a)
	for k, v in mln_style.sorted_map_iter_next(&it) {
		found, ok := mln_style.sorted_map_get(b, k)
		if !testing.expectf(t, ok, "missing %s in %v", k, b.keys, loc = loc) {
			continue
		}
		if !mln_style.feature_value_equal(v, found) {
			testkit.expect_ulps_eq(t, to_double(v), to_double(found), loc = loc)
		}
	}
}

// A feature's properties and id.
Summary_Result :: struct {
	properties: ^mln_style.Property_Map, // Borrowed: valid while the tile lives.
	id:         ^mln_style.Identifier, // Borrowed: valid while the tile lives.
}

// The properties and id of each feature of `tile`, in temp memory.
summary :: proc(tile: Tile_Features) -> []Summary_Result {
	result := make([]Summary_Result, len(tile), context.temp_allocator)
	for &feature, i in tile {
		result[i] = {&feature.properties.property_map, &feature.id}
	}
	return result
}

// A feature's properties and id, as `Summary_Result` borrows them.
Parse_Tile_Result :: struct {
	properties: mln_style.Property_Map, // Owned.
	id:         mln_style.Identifier, // Owned.
}

expected_destroy :: proc(expected: []Parse_Tile_Result) {
	for &feature in expected {
		mln_style.sorted_map_destroy(&feature.properties)
		mln_style.identifier_destroy(&feature.id)
	}
	delete(expected, context.allocator)
}

// Free it with `expected_destroy`.
cloned :: proc(summary: []Summary_Result) -> []Parse_Tile_Result {
	result := make([dynamic]Parse_Tile_Result, 0, len(summary))
	for feature in summary {
		append(
			&result,
			Parse_Tile_Result{property_map_clone(feature.properties), mln_style.identifier_clone(feature.id)},
		)
	}
	return result[:]
}

assert_features_eq :: proc(
	t: ^testing.T,
	expected: []Parse_Tile_Result,
	actual: []Summary_Result,
	loc := #caller_location,
) {
	if !testing.expect_value(t, len(actual), len(expected), loc = loc) {
		return
	}
	for &want, i in expected {
		assert_properties_eq(t, &want.properties, actual[i].properties, loc)
		testing.expectf(
			t,
			mln_style.identifier_equal(&want.id, actual[i].id),
			"%v vs %v",
			want.id,
			actual[i].id^,
			loc = loc,
		)
	}
}

// The properties and id of each feature of a tile of an expected tiles
// fixture. Free them with `expected_destroy`.
parse_tile :: proc(tile: serde_json.Value) -> []Parse_Tile_Result {
	members, is_array := tile.(serde_json.Array)
	fmt.assertf(is_array, "a tile must be an array: %v", tile)
	result := make([dynamic]Parse_Tile_Result, 0, len(members))
	for member in members {
		feature, is_object := member.(serde_json.Object)
		fmt.assertf(is_object, "a feature must be an object: %v", member)
		properties := mln_style.value_object_make(context.allocator)
		tags, _ := serde_json.object_get(feature, "tags")
		tag_members, _ := tags.(serde_json.Object)
		for tag in tag_members {
			value: mln_style.Feature_Value
			switch v in tag.value {
			case nil:
				value = mln_style.Feature_Value_Null{}
			case bool:
				value = v
			case string:
				value = strings.clone(v)
			case u64:
				value = v
			case i64:
				value = v
			case f64:
				value = v
			case serde_json.Array, serde_json.Object:
				panic("invalid JSON type")
			}
			mln_style.sorted_map_insert(&properties, strings.clone(tag.key), value)
		}
		id: mln_style.Identifier
		if v, has_id := serde_json.object_get(feature, "id"); has_id {
			#partial switch x in v {
			case string:
				id = strings.clone(x)
			case u64:
				id = x
			case:
				fmt.panicf("id must be a string or number: %v", v)
			}
		}
		append(&result, Parse_Tile_Result{properties, id})
	}
	return result[:]
}

// Each expected tiles fixture's tiles, keyed `z{z}-{x}-{y}`, are the ones
// of its GeoJSON, with or without line metrics.
tiles_have_the_features_of_the_expected_tiles :: proc(t: ^testing.T, input, expected: string, line_metrics: bool) {
	options := GEOJSON_TILE_OPTIONS_DEFAULT
	options.tile.line_metrics = line_metrics
	options.max_zoom = 14
	features := read(t, input)
	defer features_destroy(&features)
	index := geojson_tile_index_make(features[:], options)
	defer tile_index_destroy(&index)
	tiles := read_json(t, expected)
	defer serde_json.value_destroy(&tiles)
	members, ok := tiles.(serde_json.Object)
	if !testing.expect(t, ok) do return
	for member in members {
		parts := strings.split(support.trim_start_matches(member.key, "z"), "-", context.temp_allocator)
		if !testing.expectf(t, len(parts) == 3, "%s", member.key) do return
		position: [3]u32
		for part, i in parts {
			n, parsed := support.parse_int(u32, part)
			if !testing.expectf(t, parsed, "%s", member.key) do return
			position[i] = n
		}
		actual, err := tile_index_tile(&index, u8(position[0]), position[1], position[2])
		if !testing.expectf(t, err == nil, "%s: %v", member.key, err) do return
		defer support.arc_release(actual)
		want := parse_tile(member.value)
		defer expected_destroy(want)
		assert_features_eq(t, want, summary(actual.geo_json_features))
	}
}

@(test)
sources__geojson__tile__tests__fixtures__tiles_have_the_features_of_the_expected_tiles__case_1_us_states :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tiles_have_the_features_of_the_expected_tiles(t, "us-states.json", "us-states-tiles.json", false)
}

@(test)
sources__geojson__tile__tests__fixtures__tiles_have_the_features_of_the_expected_tiles__case_2_dateline :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tiles_have_the_features_of_the_expected_tiles(t, "dateline.json", "dateline-tiles.json", false)
}

@(test)
sources__geojson__tile__tests__fixtures__tiles_have_the_features_of_the_expected_tiles__case_3_dateline_with_line_metrics :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tiles_have_the_features_of_the_expected_tiles(t, "dateline.json", "dateline-metrics-tiles.json", true)
}

@(test)
sources__geojson__tile__tests__fixtures__tiles_have_the_features_of_the_expected_tiles__case_4_feature :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tiles_have_the_features_of_the_expected_tiles(t, "feature.json", "feature-tiles.json", false)
}

@(test)
sources__geojson__tile__tests__fixtures__tiles_have_the_features_of_the_expected_tiles__case_5_collection :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tiles_have_the_features_of_the_expected_tiles(t, "collection.json", "collection-tiles.json", false)
}

@(test)
sources__geojson__tile__tests__fixtures__tiles_have_the_features_of_the_expected_tiles__case_6_single_geometry :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tiles_have_the_features_of_the_expected_tiles(t, "single-geom.json", "single-geom-tiles.json", false)
}

// Construction cuts the tiles down to `index_max_zoom`, stopping at a tile
// of at most `index_max_points` points: those of us-states-tiles.json.
@(test)
sources__geojson__tile__tests__fixtures__construction_cuts_the_tiles_within_the_index_limits :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := GEOJSON_TILE_OPTIONS_DEFAULT
	options.max_zoom = 14
	options.index_max_zoom = 7
	options.index_max_points = 200
	features := read(t, "us-states.json")
	defer features_destroy(&features)
	index := geojson_tile_index_make(features[:], options)
	defer tile_index_destroy(&index)
	cut := make([dynamic]string, context.temp_allocator)
	{
		sync.rw_mutex_shared_guard(&index.mutex)
		for id in index.tiles {
			append(&cut, fmt.tprintf("z%d-%d-%d", id.z, id.x, id.y))
		}
	}
	slice.sort(cut[:])
	tiles := read_json(t, "us-states-tiles.json")
	defer serde_json.value_destroy(&tiles)
	members, ok := tiles.(serde_json.Object)
	if !testing.expect(t, ok) do return
	expected := make([dynamic]string, context.temp_allocator)
	for member in members {
		append(&expected, member.key)
	}
	slice.sort(expected[:])
	testing.expectf(t, slice.equal(expected[:], cut[:]), "%v != %v", expected, cut)
}

// A tile's zoom, column and row.
Position :: struct {
	z:    u8,
	x, y: u32,
}

@(test)
sources__geojson__tile__tests__fixtures__a_tile_drilled_down_from_any_tile_the_index_holds_is_the_same :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	features := read(t, "us-states.json")
	defer features_destroy(&features)
	// A tile, its sibling, a tile below it and one of another branch, each
	// drilled down from the tiles the requests before it left.
	tiles := [?]Position{{7, 37, 48}, {7, 37, 49}, {9, 148, 192}, {10, 297, 385}, {8, 60, 95}, {7, 36, 48}}
	shared := geojson_tile_index_make(features[:], GEOJSON_TILE_OPTIONS_DEFAULT)
	defer tile_index_destroy(&shared)
	for id in tiles {
		alone := geojson_tile_index_make(features[:], GEOJSON_TILE_OPTIONS_DEFAULT)
		defer tile_index_destroy(&alone)
		tile, err := tile_index_tile(&alone, id.z, id.x, id.y)
		if !testing.expectf(t, err == nil, "%v", err) do return
		defer support.arc_release(tile)
		testing.expectf(t, len(tile.geo_json_features) != 0, "tile %d/%d/%d has features", id.z, id.x, id.y)
		expected := cloned(summary(tile.geo_json_features))
		defer expected_destroy(expected)
		actual, actual_err := tile_index_tile(&shared, id.z, id.x, id.y)
		if !testing.expectf(t, actual_err == nil, "%v", actual_err) do return
		defer support.arc_release(actual)
		assert_features_eq(t, expected, summary(actual.geo_json_features))
	}
}

// What the threads of the next test share, and which of them it is.
Cutting :: struct {
	t:        ^testing.T,
	shared:   ^Tile_Index,
	tiles:    []Position,
	expected: [][]Parse_Tile_Result,
	offset:   int,
}

@(test)
sources__geojson__tile__tests__fixtures__tiles_cut_on_several_threads_at_once_are_the_tiles_cut_on_one :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	features := read(t, "us-states.json")
	defer features_destroy(&features)
	// Neighbors share the tiles above them that they're cut from.
	tiles := make([dynamic]Position, context.temp_allocator)
	for x in u32(36) ..< 40 {
		for y in u32(46) ..< 50 {
			append(&tiles, Position{7, x, y}, Position{8, 2 * x, 2 * y + 1}, Position{9, 4 * x + 1, 4 * y})
		}
	}
	alone := geojson_tile_index_make(features[:], GEOJSON_TILE_OPTIONS_DEFAULT)
	defer tile_index_destroy(&alone)
	expected := make([dynamic][]Parse_Tile_Result, context.temp_allocator)
	defer for tile in expected {
		expected_destroy(tile)
	}
	for id in tiles {
		tile, err := tile_index_tile(&alone, id.z, id.x, id.y)
		if !testing.expectf(t, err == nil, "%v", err) do return
		defer support.arc_release(tile)
		append(&expected, cloned(summary(tile.geo_json_features)))
	}

	shared := geojson_tile_index_make(features[:], GEOJSON_TILE_OPTIONS_DEFAULT)
	defer tile_index_destroy(&shared)
	threads: [8]^thread.Thread
	for &started, offset in threads {
		cutting := Cutting{t, &shared, tiles[:], expected[:], offset}
		started = thread.create_and_start_with_poly_data(cutting, proc(c_: Cutting) {
				for n in 0 ..< len(c_.tiles) {
					i := (n + c_.offset * 5) % len(c_.tiles)
					id := c_.tiles[i]
					tile, err := tile_index_tile(c_.shared, id.z, id.x, id.y)
					if !testing.expectf(c_.t, err == nil, "%v", err) {
						continue
					}
					defer support.arc_release(tile)
					assert_features_eq(c_.t, c_.expected[i], summary(tile.geo_json_features))
				}
			}, init_context = context)
	}
	for started in threads {
		thread.join(started)
		thread.destroy(started)
	}
}

@(test)
sources__geojson__tile__tests__fixtures__a_triangle_across_the_antimeridian_reaches_each_tile_of_zoom_1 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	features := read(t, "dateline-triangle.json")
	defer features_destroy(&features)
	index := geojson_tile_index_make(features[:], GEOJSON_TILE_OPTIONS_DEFAULT)
	defer tile_index_destroy(&index)
	for id in ([?]Position{{1, 0, 0}, {1, 0, 1}, {1, 1, 0}, {1, 1, 1}}) {
		tile, err := tile_index_tile(&index, id.z, id.x, id.y)
		if !testing.expectf(t, err == nil, "%v", err) do return
		defer support.arc_release(tile)
		testing.expectf(t, len(tile.geo_json_features) == 1, "%v: %d", id, len(tile.geo_json_features))
	}
}

@(test)
sources__geojson__tile__tests__fixtures__a_polygon_that_covers_a_tile_is_its_square_within_the_buffer :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GEOJSON_TILE_OPTIONS_DEFAULT
	options.tile.buffer = 1024
	features := read(t, "polygon-bug.json")
	defer features_destroy(&features)
	index := geojson_tile_index_make(features[:], options)
	defer tile_index_destroy(&index)
	tile, err := tile_index_tile(&index, 5, 19, 9)
	if !testing.expectf(t, err == nil, "%v", err) do return
	defer support.arc_release(tile)
	if !testing.expect_value(t, len(tile.geo_json_features), 1) do return
	exterior := [][2]i16{{3072, 3072}, {5120, 3072}, {5120, 5120}, {3072, 5120}, {3072, 3072}}
	expected := geo_types.Geometry(i16)(geo_types.polygon_make(geo_types.line_string_from_iter(exterior), nil))
	defer geo_types.geometry_destroy(&expected)
	geometry, ok := &tile.geo_json_features[0].geometry.?
	if !testing.expect(t, ok) do return
	testing.expectf(t, geo_types.geometry_equal(geometry, &expected), "%v != %v", geometry^, expected)
}

@(test)
sources__geojson__tile__tests__fixtures__a_line_stays_where_it_is_down_to_zoom_20 :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := GEOJSON_TILE_OPTIONS_DEFAULT
	options.tile.extent = 8192
	options.tile.tolerance = 0.0
	options.max_zoom = 20
	features := read(t, "linestring.json")
	defer features_destroy(&features)
	index := geojson_tile_index_make(features[:], options)
	defer tile_index_destroy(&index)
	ends := [2][2]f64 {
		{-122.418_224_215_507_51, 37.778_525_145_991_72},
		{-122.417_070_865_631_09, 37.780_424_620_898_664},
	}
	// The tile at each zoom whose buffer has the whole line.
	tiles := [21][2]u32 {
		{0, 0},
		{0, 0},
		{0, 1},
		{1, 3},
		{2, 6},
		{5, 12},
		{10, 24},
		{20, 49},
		{40, 98},
		{81, 197},
		{163, 395},
		{327, 791},
		{655, 1583},
		{1310, 3166},
		{2620, 6332},
		{5241, 12664},
		{10482, 25329},
		{20964, 50660},
		{41929, 101_320},
		{83859, 202_640},
		{167_719, 405_281},
	}
	for column_row, z in tiles {
		x, y := column_row.x, column_row.y
		tile, err := tile_index_tile(&index, u8(z), x, y)
		if !testing.expectf(t, err == nil, "%v", err) do return
		defer support.arc_release(tile)
		if !testing.expectf(t, len(tile.geo_json_features) == 1, "%d/%d/%d", z, x, y) do return
		geometry, ok := &tile.geo_json_features[0].geometry.?
		if !testing.expect(t, ok) do return
		line, is_line := geometry.(geo_types.Line_String(i16))
		if !testing.expect(t, is_line, "not a line string") do return
		size := f64(u32(1) << uint(z)) * 8192.0
		tolerance := 0.1 / (1.0 + f64(z))
		if !testing.expect_value(t, len(line.coords), 2) do return
		for point, i in line.coords {
			actual_lng := (8192.0 * f64(x) + f64(point.x)) * 360.0 / size - 180.0
			projected := 180.0 - (8192.0 * f64(y) + f64(point.y)) * 360.0 / size
			actual_lat := f64(360.0) / math.PI * libc.atan(math.exp(projected * math.PI / 180.0)) - 90.0
			testkit.expect_abs_diff_eq(t, ends[i].x, actual_lng, epsilon = tolerance)
			testkit.expect_abs_diff_eq(t, ends[i].y, actual_lat, epsilon = tolerance)
		}
	}
}

name :: proc(properties: ^mln_style.Property_Map) -> string {
	value, _ := mln_style.sorted_map_get(properties, "name")
	fmt.assertf(value != nil, "no name")
	text, ok := value.(string)
	fmt.assertf(ok, "name is %v", value^)
	return text
}

@(test)
sources__geojson__tile__tests__fixtures__cut_tile_keeps_the_features_that_reach_the_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		input: string,
		clip:  bool,
		count: int,
		first: string,
	}
	cases := [?]Case {
		{"single-tile.json", false, 1, "P Street Northwest - Massachusetts Avenue Northwest"},
		{"us-states.json", true, 2, "District of Columbia"},
	}
	for c_ in cases {
		features := read(t, c_.input)
		defer features_destroy(&features)
		options := TILE_OPTIONS_DEFAULT
		tile := cut_tile(features[:], 12, 1171, 1566, &options, false, c_.clip)
		defer tile_features_destroy(&tile)
		if !testing.expectf(t, len(tile) == c_.count, "%s: %d", c_.input, len(tile)) do continue
		first := name(&tile[0].properties.property_map)
		testing.expectf(t, first == c_.first, "%s: %s", c_.input, first)
	}
}

@(test)
sources__geojson__tile__tests__fixtures__cut_tile_gives_a_lines_pieces_where_along_the_line_they_lie :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	line := read(t, "single-tile.json")
	defer features_destroy(&line)
	// Where the piece in column `x` starts and ends.
	metrics :: proc(t: ^testing.T, line: Features, x: u32) -> (start, end: f64, ok: bool) {
		options := TILE_OPTIONS_DEFAULT
		options.line_metrics = true
		options.buffer = 64
		options.tolerance = 3.0
		tile := cut_tile(line[:], 13, x, 3133, &options, false, false)
		defer tile_features_destroy(&tile)
		if !testing.expect_value(t, len(tile), 1) do return
		metric :: proc(t: ^testing.T, properties: ^mln_style.Property_Map, key: string) -> (d: f64, ok: bool) {
			value, found := mln_style.sorted_map_get(properties, key)
			if !testing.expectf(t, found, "no %s", key) do return
			d, ok = value.(f64)
			testing.expectf(t, ok, "%s is %v", key, value^)
			return
		}
		properties := &tile[0].properties.property_map
		start = metric(t, properties, "mapbox_clip_start") or_return
		end = metric(t, properties, "mapbox_clip_end") or_return
		return start, end, true
	}
	left_start, left_end, left_ok := metrics(t, line, 2342)
	if !left_ok do return
	testkit.expect_ulps_eq(t, left_start, 0.0)
	testkit.expect_abs_diff_eq(t, left_end, 0.42103, epsilon = 1e-5)
	right_start, right_end, right_ok := metrics(t, line, 2343)
	if !right_ok do return
	testkit.expect_abs_diff_eq(t, right_start, 0.40349, epsilon = 1e-5)
	testkit.expect_ulps_eq(t, right_end, 1.0)
}
