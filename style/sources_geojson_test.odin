#+test
#+private file
package mln_style

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// Whether the GeoJSON source `source` lays its tiles out synchronously. Any
// other source fails the test `t`.
synchronous :: proc(t: ^testing.T, source: ^Source) -> bool {
	data := source_data_recover(Geo_Json_Source_Type, source)
	if data == nil {
		testing.fail_now(t, "a GeoJSON source")
	}
	return data.options.synchronous_update
}

// Fails the test `t` when the style has no such source.
expect_source :: proc(t: ^testing.T, source: ^Source, loc := #caller_location) -> ^Source {
	if source == nil {
		testing.fail_now(t, "the style has the source", loc)
	}
	return source
}

// An error fails the test `t`.
expect_applied :: proc(t: ^testing.T, err: Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

// The override replaces the `synchronousUpdate` option in later versions of
// the source only, and setting the mode the source has changes nothing.
@(test)
sources__geojson__tests__the_synchronous_override_replaces_the_option :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := style_make(style_registry_with_builtins())
	defer style_destroy(&style)
	options := geo_json_options_default()
	options.synchronous_update = true
	shared := support.arc_create(options, geo_json_options_destroy)
	expect_applied(t, style_apply(&style, Edit_Add_Source(geojson_source("source", shared))))
	testing.expect(t, synchronous(t, expect_source(t, style_source(&style, "source"))))

	published := source_clone(expect_source(t, style_source(&style, "source")))
	defer source_destroy(&published)
	expect_applied(t, style_apply(&style, geo_json_source_type_set_synchronous("source", false)))
	testing.expect(t, !synchronous(t, expect_source(t, style_source(&style, "source"))))
	testing.expect(t, synchronous(t, &published))

	before := style_clone(&style)
	defer style_destroy(&before)
	expect_applied(t, style_apply(&style, geo_json_source_type_set_synchronous("source", false)))
	testing.expect(t, style_is_same_version(&before, &style))

	expect_applied(t, style_apply(&style, geo_json_source_type_set_synchronous("source", true)))
	testing.expect(t, synchronous(t, expect_source(t, style_source(&style, "source"))))
}

// GeoJSON that the style gives converts with the style, and whatever it
// holds fails only the source, as it loads.
@(test)
sources__geojson__tests__inline_data_that_isnt_geojson_fails_only_the_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The inline data of the GeoJSON source `json_`, a strong reference
	// (release it with `support.arc_release`).
	inline := proc(t: ^testing.T, json_: string) -> ^Inline_Geo_Json {
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		value := parse_json(json_)
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		registry := style_registry_with_builtins()
		source, ok := convert_source(&convertible, &error, "source", registry)
		support.arc_release(registry)
		if !ok {
			testing.fail_now(t, fmt.tprintf("%s: %s", json_, error.message))
		}
		defer source_destroy(&source)
		data := source_data_recover(Geo_Json_Source_Type, &source)
		if data == nil {
			testing.fail_now(t, "a GeoJSON source")
		}
		inline, is_inline := data.options.input.(^Inline_Geo_Json)
		if !is_inline {
			testing.fail_now(t, fmt.tprintf("%s: no inline data", json_))
		}
		return support.arc_clone(inline)
	}
	point := inline(t, `{"type": "geojson", "data": {"type": "Point", "coordinates": [1, 2]}}`)
	testing.expect(t, point.err == nil)
	support.arc_release(point)
	nothing := inline(t, `{"type": "geojson", "data": {"type": "Nothing"}}`)
	testing.expect(t, nothing.err != nil)
	support.arc_release(nothing)
	// A clustered line is GeoJSON, which fails to cluster as it loads.
	clustered_line := inline(
		t,
		`{"type": "geojson", "cluster": true, "data": {"type": "Feature", "properties": {},
            "geometry": {"type": "LineString", "coordinates": [[0, 0], [1, 1]]}}}`,
	)
	defer support.arc_release(clustered_line)
	testing.expect(t, clustered_line.err == nil)
}

// The features of `text` with `options` and the height mode `mode`.
source_features_of :: proc(
	t: ^testing.T,
	text: string,
	options: ^Geo_JSON_Options,
	mode: Maybe(Height_Mode),
) -> Source_Features {
	data, data_err := geojson.geo_json_from_json_str(text)
	testing.expectf(t, data_err == nil, "%v", data_err)
	options.height_mode = mode
	features, err := source_features_make(data, options)
	testing.expectf(t, err == nil, "%v", err)
	return features
}

@(test)
sources__geojson__tests__filtering_keeps_heights_with_their_feature_before_numbering :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := parse_json(`["==", ["id"], 5]`)
	defer serde_json.value_destroy(&text)
	convertible := convertible_from_t(&text)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	filter, converted := convert_filter(&convertible, functions, &error)
	if !testing.expectf(t, converted, "%s", error.message) {
		return
	}
	options := geo_json_options_default()
	defer geo_json_options_destroy(&options)
	options.filter = filter
	options.generate_id = true
	DATA :: `{"type":"FeatureCollection","features":[
        {"type":"Feature","id":4,"geometry":{"type":"Point","coordinates":[0,0,50]}},
        {"type":"Feature","id":5,"geometry":{"type":"MultiLineString","coordinates":[
            [[1,2,-3],[1,2],[2,3,4,5]], [[3,3,6],[4,3,1e50]]
        ]}}
    ]}`
	flat := source_features_of(t, DATA, &options, nil)
	defer source_features_destroy(&flat)
	raised := source_features_of(t, DATA, &options, .Ground)
	defer source_features_destroy(&raised)
	if !testing.expect(t, len(flat.features) == 1 && len(raised.features) == 1) {
		return
	}
	same :: proc(a, b: ^Property_Map) -> bool {
		return sorted_map_equal(a, b, feature_value_equal)
	}
	testing.expect(t, feature_equal(&flat.features[0], &raised.features[0], same))
	testing.expect(t, flat.heights == nil)
	zero := Identifier(u64(0))
	testing.expect(t, identifier_equal(&raised.features[0].id, &zero))
	heights := raised.heights.? or_else nil
	if !testing.expect_value(t, len(heights), 1) {
		return
	}
	testing.expect_value(t, heights[0].mode, Height_Mode.Ground)
	testing.expectf(t, slice.equal(heights[0].meters[:], []f32{-3, 0, 4, 6, 0}), "%v", heights[0].meters)
}

@(test)
sources__geojson__tests__heights_follow_the_parallel_across_the_longitude_wrap :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := geo_json_options_default()
	defer geo_json_options_destroy(&options)
	features := source_features_of(
		t,
		`{"type":"GeometryCollection","geometries":[
        {"type":"Point","coordinates":[0,95,100]},
        {"type":"LineString","coordinates":[[0,89,-10],[390,89,20]]}
    ]}`,
		&options,
		.Absolute,
	)
	projected := source_features_into_world(features, &mercator)
	defer source_features_destroy(&projected)
	heights := projected.heights.? or_else nil
	if !testing.expect_value(t, len(heights), 1) {
		return
	}
	testing.expectf(t, slice.equal(heights[0].meters[:], []f32{-10, 0, 10, 20}), "%v", heights[0].meters)
}

// `features_to_world` against the oracle, over the features that the oracle of
// testdata/style-source-01 generates (its README).

@(rodata)
corpus_longitudes := [8]f64{0.0, -0.0, 180.0, -180.0, 360.0, 720.0, 45.0, -330.0}

@(rodata)
corpus_latitudes := [12]f64 {
	0.0,
	85.051128779806604,
	-85.051128779806604,
	90.0,
	-90.0,
	91.0,
	-60.0,
	70.0,
	75.0,
	-75.0,
	90.000001,
	-89.0,
}

// The oracle's generator (xorshift64).
Corpus_Rng :: distinct u64

corpus_rng_next :: proc(r: ^Corpus_Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

corpus_rng_below :: proc(r: ^Corpus_Rng, n: u64) -> u64 {
	return (corpus_rng_next(r) >> 11) % n
}

corpus_rng_unit :: proc(r: ^Corpus_Rng) -> f64 {
	return f64(corpus_rng_next(r) >> 11) / 9007199254740992.0
}

corpus_coord :: proc(r: ^Corpus_Rng) -> [2]f64 {
	special := corpus_rng_below(r, 40)
	x, y: f64
	if corpus_rng_below(r, 2) == 0 {
		x = corpus_longitudes[corpus_rng_below(r, len(corpus_longitudes))]
	} else {
		x = corpus_rng_unit(r) * 1600.0 - 800.0
	}
	if corpus_rng_below(r, 2) == 0 {
		y = corpus_latitudes[corpus_rng_below(r, len(corpus_latitudes))]
	} else {
		y = corpus_rng_unit(r) * 200.0 - 100.0
	}
	switch special {
	case 0:
		x = math.nan_f64()
	case 1:
		y = math.nan_f64()
	case 2:
		x = math.INF_F64
	case 3:
		y = math.NEG_INF_F64
	}
	return {x, y}
}

corpus_line :: proc(r: ^Corpus_Rng) -> geo_types.Line_String(f64) {
	n := corpus_rng_below(r, 9)
	coords := make([dynamic][2]f64)
	for _ in 0 ..< n {
		append(&coords, corpus_coord(r))
	}
	return geo_types.Line_String(f64){coords}
}

corpus_lines :: proc(r: ^Corpus_Rng, below: u64) -> [dynamic]geo_types.Line_String(f64) {
	n := corpus_rng_below(r, below)
	lines := make([dynamic]geo_types.Line_String(f64))
	for _ in 0 ..< n {
		append(&lines, corpus_line(r))
	}
	return lines
}

corpus_polygon :: proc(r: ^Corpus_Rng) -> geo_types.Polygon(f64) {
	exterior := corpus_line(r)
	return geo_types.polygon_make(exterior, corpus_lines(r, 3))
}

corpus_geometry :: proc(r: ^Corpus_Rng, depth: int) -> geo_types.Geometry(f64) {
	geometry: geo_types.Geometry(f64)
	switch corpus_rng_below(r, 10 if depth == 0 else 9) {
	case 0:
		geometry = geo_types.Point(f64){corpus_coord(r)}
	case 1:
		start := corpus_coord(r)
		end := corpus_coord(r)
		geometry = geo_types.Line(f64){start, end}
	case 2:
		geometry = corpus_line(r)
	case 3:
		geometry = corpus_polygon(r)
	case 4:
		line := corpus_line(r)
		geometry = geo_types.Multi_Point(f64){geo_types.line_string_into_points(line)}
	case 5:
		geometry = geo_types.Multi_Line_String(f64){corpus_lines(r, 4)}
	case 6:
		n := corpus_rng_below(r, 3)
		polygons := make([dynamic]geo_types.Polygon(f64))
		for _ in 0 ..< n {
			append(&polygons, corpus_polygon(r))
		}
		geometry = geo_types.Multi_Polygon(f64){polygons}
	case 7:
		c1 := corpus_coord(r)
		c2 := corpus_coord(r)
		geometry = geo_types.rect_make(c1, c2)
	case 8:
		v1 := corpus_coord(r)
		v2 := corpus_coord(r)
		v3 := corpus_coord(r)
		geometry = geo_types.triangle_make(v1, v2, v3)
	case:
		n := corpus_rng_below(r, 4)
		members := geo_types.geometry_collection_make(f64)
		for _ in 0 ..< n {
			append(&members.geometries, corpus_geometry(r, depth + 1))
		}
		geometry = members
	}
	return geometry
}

write_corpus_coord :: proc(b: ^strings.Builder, c_: [2]f64) {
	for v in c_ {
		if math.is_nan(v) {
			strings.write_string(b, " nan")
		} else {
			fmt.sbprintf(b, " %016x", transmute(u64)v)
		}
	}
}

write_corpus_line :: proc(b: ^strings.Builder, line: ^geo_types.Line_String(f64)) {
	fmt.sbprintf(b, " [%d", len(line.coords))
	for c_ in line.coords {
		write_corpus_coord(b, c_)
	}
	strings.write_string(b, " ]")
}

write_corpus_polygon :: proc(b: ^strings.Builder, polygon: ^geo_types.Polygon(f64)) {
	interiors := polygon.interiors[:]
	fmt.sbprintf(b, " P%d", len(interiors))
	write_corpus_line(b, &polygon.exterior)
	for &ring in interiors {
		write_corpus_line(b, &ring)
	}
}

write_corpus_geometry :: proc(b: ^strings.Builder, geometry: ^geo_types.Geometry(f64)) {
	switch &g in geometry {
	case geo_types.Point(f64):
		strings.write_string(b, " point")
		write_corpus_coord(b, g.coord)
	case geo_types.Line(f64):
		strings.write_string(b, " line")
		write_corpus_coord(b, g.start)
		write_corpus_coord(b, g.end)
	case geo_types.Line_String(f64):
		strings.write_string(b, " linestring")
		write_corpus_line(b, &g)
	case geo_types.Polygon(f64):
		strings.write_string(b, " polygon")
		write_corpus_polygon(b, &g)
	case geo_types.Multi_Point(f64):
		fmt.sbprintf(b, " multipoint%d", len(g.points))
		for point in g.points {
			write_corpus_coord(b, point.coord)
		}
	case geo_types.Multi_Line_String(f64):
		fmt.sbprintf(b, " multiline%d", len(g.lines))
		for &line in g.lines {
			write_corpus_line(b, &line)
		}
	case geo_types.Multi_Polygon(f64):
		fmt.sbprintf(b, " multipolygon%d", len(g.polygons))
		for &polygon in g.polygons {
			write_corpus_polygon(b, &polygon)
		}
	case geo_types.Geometry_Collection(f64):
		fmt.sbprintf(b, " collection%d", len(g.geometries))
		for &member in g.geometries {
			write_corpus_geometry(b, &member)
		}
	case geo_types.Rect(f64):
		strings.write_string(b, " rect")
	case geo_types.Triangle(f64):
		strings.write_string(b, " triangle")
	}
}

// Longitude and latitude as they are, with no place for a longitude past
// 300: the oracle's `Holes`.
@(rodata)
corpus_converter_vtable := Crs_Converter_VTable {
	forward = proc(converter: ^Crs_Converter, coords: []Crs_Lat_Lng, out: []Crs_Point) {
		for at, i in coords {
			out[i] = {math.nan_f64(), 0.0} if at.longitude > 300.0 else {at.longitude, at.latitude}
		}
	},
	inverse = proc(converter: ^Crs_Converter, points: []Crs_Point, out: []Crs_Lat_Lng) {
		for point, i in points {
			out[i] = {point.y, point.x}
		}
	},
	destroy = proc(converter: ^Crs_Converter) {
		free(converter)
	},
}

corpus_world :: proc(name: string, latitude_range: [2]f64) -> World_Mapping {
	converter := new_clone(Crs_Converter{&corpus_converter_vtable})
	crs := crs_make(name, converter, Tile_Matrix_Set{{-180.0, 180.0}, 360.0}, latitude_range)
	return world_mapping_make(support.arc_create(crs, crs_destroy))
}

@(test)
port__sources__geojson__reproject__moves_features_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/style-source-01/features_to_world.txt")
	golden, read_err := os.read_entire_file(path, context.temp_allocator)
	if read_err != nil {
		testing.fail_now(t, path)
	}
	worlds := [3]World_Mapping {
		{},
		corpus_world("test:holes", {-60.0, 70.0}),
		corpus_world("test:polar", {-60.0, 90.0}),
	}
	defer for &world in worlds {
		world_mapping_destroy(&world)
	}
	r := Corpus_Rng(0x9e3779b97f4a7c15)
	rest := string(golden)
	cases := 0
	for expected in strings.split_lines_iterator(&rest) {
		n := corpus_rng_below(&r, 3)
		features := make([dynamic]Feature(f64, Property_Map))
		for _ in 0 ..< n {
			feature := feature_make(corpus_geometry(&r, 0), nil, proc(properties: ^Property_Map) {
				sorted_map_destroy(properties)
			})
			if corpus_rng_below(&r, 10) == 0 {
				geo_types.geometry_destroy(&feature.geometry.?)
				feature.geometry = nil
			}
			append(&features, feature)
		}
		moved := features_to_world(features, &worlds[cases % len(worlds)])
		b := strings.builder_make(context.temp_allocator)
		strings.write_int(&b, cases)
		for &feature in moved {
			if geometry, ok := &feature.geometry.?; ok {
				write_corpus_geometry(&b, geometry)
			} else {
				strings.write_string(&b, " none")
			}
			feature_destroy(&feature)
		}
		delete(moved)
		if actual := strings.to_string(b); !testkit.golden_text(actual, expected) {
			testing.expect_value(t, actual, expected)
			return
		}
		cases += 1
	}
	testing.expect_value(t, cases, 450)
}

// A clone of the options has all of them, and no edit changes the options that
// sources share.
@(test)
port__sources__geojson__options_clone_whole :: proc(t: ^testing.T) {
	testkit.begin(t)
	document := parse_json(
		`{"type": "geojson", "minzoom": 1, "maxzoom": 12, "buffer": 64, "tolerance": 0.1, "lineMetrics": true,
            "cluster": true, "clusterRadius": 60, "clusterMaxZoom": 9, "clusterMinPoints": 4,
            "clusterProperties": {"total": ["+", ["get", "weight"]]}, "generateId": true, "promoteId": "pid",
            "filter": ["==", ["get", "kind"], "a"], "synchronousUpdate": true, "attribution": "G"}`,
	)
	defer serde_json.value_destroy(&document)
	convertible := convertible_from_t(&document)
	registry := style_registry_with_builtins()
	defer support.arc_release(registry)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	source, ok := convert_source(&convertible, &error, "source", registry)
	defer source_destroy(&source)
	if !testing.expect(t, ok, error.message) {
		return
	}
	text :: proc(options: ^Geo_JSON_Options) -> string {
		b := strings.builder_make(context.temp_allocator)
		geo_json_options_debug_format(&b, options)
		return strings.to_string(b)
	}
	options := source_data_recover(Geo_Json_Source_Type, &source).options.options
	clone := geo_json_options_clone(options)
	defer geo_json_options_destroy(&clone)
	testing.expect(t, strings.contains(text(options), `promote_id: Some("pid"), filter: Some(`))
	testing.expect_value(t, text(&clone), text(options))
	filter, filtered := &options.filter.?
	testing.expect(t, filtered && support.arc_strong_count(filter.expression) == 2)

	shared := geo_json_options_default_options()
	defer support.arc_release(shared)
	again := geo_json_options_default_options()
	defer support.arc_release(again)
	testing.expect(t, shared == again)
	default := geo_json_options_default()
	defer geo_json_options_destroy(&default)
	testing.expect_value(t, text(shared), text(&default))
}

// An edit changes a source in the allocator of the source's data, wherever the
// edit was made, and one that isn't made frees what it holds.
@(test)
port__sources__geojson__an_edit_keeps_to_the_allocator_of_the_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	trackings: [2]mem.Tracking_Allocator
	for &tracking in trackings {
		mem.tracking_allocator_init(&tracking, context.allocator)
		tracking.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
	}
	defer for &tracking in trackings {
		mem.tracking_allocator_destroy(&tracking)
	}
	sources, edits := mem.tracking_allocator(&trackings[0]), mem.tracking_allocator(&trackings[1])

	geojson := geojson_source("source", geo_json_options_default_options(), sources)
	image := image_source("source", {}, sources)
	for url in ([]string{"first", "second"}) {
		changes := [?]struct {
			source: ^Source,
			edit:   Edit,
		} {
			{&geojson, geo_json_source_type_set_url("source", url, edits)},
			{&geojson, geo_json_source_type_set_synchronous("source", url == "first", edits)},
			{&image, image_source_type_set_url("source", url, edits)},
			{&image, image_source_type_set_coordinates("source", {}, edits)},
		}
		for &change in changes {
			call := Source_Update_Call {
				source = change.source,
			}
			update := &change.edit.(Edit_Update_Source)
			support.task_run(&update.update, &call)
			updated, changed := call.updated.?
			testing.expect(t, changed)
			edit_destroy(&change.edit, edits)
			source_destroy(change.source)
			change.source^ = updated
			testing.expect(t, updated.data.owner.allocator == sources)
		}
		input := source_data_recover(Geo_Json_Source_Type, &geojson).options.input
		testing.expect_value(t, input.(string) or_else "", url)
		image_url := source_data_recover(Image_Source_Type, &image).options.url
		testing.expect_value(t, image_url.? or_else "", url)
	}
	testing.expect(t, source_data_recover(Geo_Json_Source_Type, &geojson).options.allocator == sources)
	testing.expect(t, source_data_recover(Image_Source_Type, &image).options.allocator == sources)
	unmade := geo_json_source_type_set_url("source", "third", edits)
	edit_destroy(&unmade, edits)
	source_destroy(&geojson)
	source_destroy(&image)
	for tracking, i in trackings {
		testing.expectf(t, len(tracking.allocation_map) == 0, "leaks of %d: %v", i, tracking.allocation_map)
		testing.expectf(t, len(tracking.bad_free_array) == 0, "bad frees of %d: %v", i, tracking.bad_free_array)
	}
}

// An edge along a limit of the range follows its parallel, but not at a pole,
// where the projection has no parallel to follow.
@(test)
port__sources__geojson__reproject__an_edge_at_a_pole_gets_no_positions :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := []struct {
		range:     Onto_Latitude_Range,
		latitude:  f64,
		positions: int,
	}{{{-90, 60}, -100, 2}, {{-60, 90}, 100, 2}, {{-60, 60}, -100, 5}, {{-60, 60}, 100, 5}}
	for &c in cases {
		line := make([dynamic][2]f64)
		append(&line, [2]f64{0, c.latitude}, [2]f64{40, c.latitude})
		flat: Elevations
		moved := onto_latitude_range_line(&c.range, line, &flat)
		defer delete(moved)
		testing.expect_value(t, len(moved), c.positions)
	}
}
