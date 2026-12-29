#+test
#+private file
package mln_builtins

// GeoJSON sources on maps drawn in a registered projection: their data is tiled
// and clustered where the projection puts it, and handed back in lng/lat.

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import mln_wire "mln:wire"

POINT_AT_45 :: `{"type": "Point", "coordinates": [45, 45]}`

// Where tile 0/0/0 has the point at 45 E, 45 N in the identity projection,
// whose square spans -90 to 90 on both axes.
IDENTITY_45 :: geo_types.Point(i16){[2]i16{6144, 2048}}

// Where tile 0/0/0 has the point at 45 E, 45 N in Mercator.
MERCATOR_45 :: geo_types.Point(i16){[2]i16{5120, 2947}}

// Free it with `mln_style.world_mapping_destroy`.
identity :: proc(t: ^testing.T, loc := #caller_location) -> mln_style.World_Mapping {
	builtins := registry()
	defer support.arc_release(builtins)
	projection := mln_style.style_registry_projection(builtins.style, "identity")
	if !testing.expect(t, projection != nil, "identity", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	world := mln_style.map_projection_world(projection) // Borrowed from the registry.
	return mln_style.world_mapping_clone(&world)
}

// Free it with `geojson.geo_json_destroy`, or hand it over.
geojson_ :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> geojson.Geo_Json {
	parsed, err := geojson.geo_json_from_str(json_)
	if !testing.expectf(t, err == nil, "GeoJSON: %v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return parsed
}

// A strong reference to `options`, which it takes ownership of; release it with
// `support.arc_release`.
shared_options :: proc(options: mln_style.Geo_JSON_Options) -> ^mln_style.Geo_JSON_Options {
	return support.arc_create(options, mln_style.geo_json_options_destroy)
}

// The data of `json_`, built with `options` in `world`. Takes ownership of
// `options`; release the result with `geo_json_data_release`.
build :: proc(
	t: ^testing.T,
	json_: string,
	options: mln_style.Geo_JSON_Options,
	world: ^mln_style.World_Mapping,
	loc := #caller_location,
) -> ^Geo_JSON_Data {
	shared := shared_options(options)
	defer support.arc_release(shared)
	data, err := create_geojson_data_in(geojson_(t, json_, loc), shared, world)
	if !testing.expectf(t, err == nil, "data: %v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return data
}

// The points of tile 0/0/0 of `data`, in temp memory.
root_points :: proc(t: ^testing.T, data: ^Geo_JSON_Data, loc := #caller_location) -> []geo_types.Point(i16) {
	tile := geo_json_data_tile(data, mln_style.canonical_tile_id_make(0, 0, 0))
	defer support.arc_release(tile)
	points := make([dynamic]geo_types.Point(i16), context.temp_allocator)
	for feature in tile.geo_json_features {
		point, is_point := feature.geometry.?.(geo_types.Point(i16))
		if !testing.expectf(t, is_point, "not a point: %v", feature.geometry, loc = loc) {
			testing.fail_now(t, loc = loc)
		}
		append(&points, point)
	}
	return points[:]
}

// A projection that scales lng/lat by ten, over a square 2000 units wide.
Times_Ten :: struct {
	crs_converter: mln_style.Crs_Converter,
	allocator:     runtime.Allocator, // the box's allocator
}

@(rodata)
times_ten_vtable := mln_style.Crs_Converter_VTable {
	forward = times_ten_forward,
	inverse = times_ten_inverse,
	destroy = proc(converter: ^mln_style.Crs_Converter) {
		self := container_of(converter, Times_Ten, "crs_converter")
		free(self, self.allocator)
	},
}

times_ten_forward :: proc(
	converter: ^mln_style.Crs_Converter,
	coords: []mln_style.Crs_Lat_Lng,
	positions: []mln_style.Crs_Point,
) {
	for i in 0 ..< min(len(positions), len(coords)) {
		coord := coords[i]
		positions[i] = mln_style.Crs_Point{coord.longitude * 10.0, coord.latitude * 10.0}
	}
}

times_ten_inverse :: proc(
	converter: ^mln_style.Crs_Converter,
	positions: []mln_style.Crs_Point,
	coords: []mln_style.Crs_Lat_Lng,
) {
	for i in 0 ..< min(len(coords), len(positions)) {
		position := positions[i]
		coords[i] = mln_style.Crs_Lat_Lng{position.y / 10.0, position.x / 10.0}
	}
}

@(test)
sources__geojson__crs_test__geojson_data_is_tiled_where_its_projection_puts_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	converter := new_clone(Times_Ten{crs_converter = {vtable = &times_ten_vtable}, allocator = context.allocator})
	times_ten := mln_style.crs_make(
		"test:times-ten",
		&converter.crs_converter,
		mln_style.Tile_Matrix_Set{mln_style.Crs_Point{-1000.0, 1000.0}, 2000.0},
		{-90.0, 90.0},
	)
	Case :: struct {
		name:  string,
		world: mln_style.World_Mapping, // Owned.
		at_45: geo_types.Point(i16),
	}
	cases := [?]Case {
		{"identity", identity(t), IDENTITY_45},
		{"mercator", {}, MERCATOR_45},
		// 450, 450 is 0.725 across the square and 0.275 down it.
		{
			"times ten",
			mln_style.world_mapping_make(support.arc_create(times_ten, mln_style.crs_destroy)),
			geo_types.point_make(i16(5939), i16(2253)),
		},
	}
	defer for &c_ in cases {
		mln_style.world_mapping_destroy(&c_.world)
	}
	for &c_ in cases {
		data := build(t, POINT_AT_45, mln_style.geo_json_options_default(), &c_.world)
		defer geo_json_data_release(data)
		points := root_points(t, data)
		testing.expectf(
			t,
			slice.equal(points, []geo_types.Point(i16){c_.at_45}),
			"%s: %v != %v",
			c_.name,
			points,
			c_.at_45,
		)
		testing.expectf(t, mln_style.world_mapping_equal(c_.world, geo_json_data_world(data)^), "%s", c_.name)
	}
}

// Points outside the world square aren't wrapped around or clamped onto its
// edges.
@(test)
sources__geojson__crs_test__geojson_data_leaves_out_points_outside_the_world_square_of_a_registered_projection :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	world := identity(t)
	defer mln_style.world_mapping_destroy(&world)
	data := build(
		t,
		`{"type": "FeatureCollection", "features": [
            {"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [-30, -30]}},
            {"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [150, 30]}},
            {"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [45, 135]}}]}`,
		mln_style.geo_json_options_default(),
		&world,
	)
	defer geo_json_data_release(data)
	points := root_points(t, data)
	expected := []geo_types.Point(i16){geo_types.point_make(i16(2731), i16(5461))}
	testing.expectf(t, slice.equal(points, expected), "%v != %v", points, expected)
}

// Two points at 45 E, 45 N, clustered in the identity projection, and the
// ID of their cluster. Release the data with `geo_json_data_release`.
cluster_at_45 :: proc(t: ^testing.T) -> (data: ^Geo_JSON_Data, id: u32) {
	world := identity(t)
	defer mln_style.world_mapping_destroy(&world)
	options := mln_style.geo_json_options_default()
	options.cluster = true
	data = build(
		t,
		`{"type": "FeatureCollection", "features": [
            {"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [45, 45]}},
            {"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [45, 45]}}]}`,
		options,
		&world,
	)
	tile := geo_json_data_tile(data, mln_style.canonical_tile_id_make(0, 0, 0))
	defer support.arc_release(tile)
	if !testing.expectf(t, len(tile.geo_json_features) == 1, "one cluster: %v", tile.geo_json_features) {
		testing.fail_now(t)
	}
	cluster := &tile.geo_json_features[0]
	point, is_point := cluster.geometry.?.(geo_types.Point(i16))
	testing.expectf(t, is_point && point == IDENTITY_45, "%v != %v", cluster.geometry, IDENTITY_45)
	value, found := mln_style.sorted_map_get(&cluster.properties.property_map, "cluster_id")
	if !testing.expect(t, found, "a cluster ID") {
		testing.fail_now(t)
	}
	cluster_id, is_uint := value.(u64)
	if !testing.expect(t, is_uint, "a cluster ID") {
		testing.fail_now(t)
	}
	return data, u32(cluster_id)
}

// Asserts that every feature of `features` is a point at 45 E, 45 N.
assert_at_45 :: proc(
	t: ^testing.T,
	features: []mln_style.Feature(f64, mln_style.Property_Map),
	loc := #caller_location,
) {
	for feature in features {
		point, is_point := feature.geometry.?.(geo_types.Point(f64))
		if !testing.expectf(t, is_point, "not a point: %v", feature.geometry, loc = loc) {
			testing.fail_now(t, loc = loc)
		}
		testkit.expect_abs_diff_eq(t, point.coord.x, 45.0, epsilon = 1e-9, loc = loc)
		testkit.expect_abs_diff_eq(t, point.coord.y, 45.0, epsilon = 1e-9, loc = loc)
	}
}

@(test)
sources__geojson__crs_test__geojson_data_returns_a_clusters_children_and_leaves_in_lng_lat_in_a_registered_projection :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	data, id := cluster_at_45(t)
	defer geo_json_data_release(data)
	clusters := geo_json_data_clusters(data)
	if !testing.expect(t, clusters != nil, "clusters") do return
	children, children_err := cluster_queries_children(clusters, id)
	defer features_destroy(&children)
	if !testing.expectf(t, children_err == nil, "children: %v", children_err) do return
	testing.expect_value(t, len(children), 2)
	assert_at_45(t, children[:])
	leaves, leaves_err := cluster_queries_leaves(clusters, id, Page{limit = 10, offset = 0})
	defer features_destroy(&leaves)
	if !testing.expectf(t, leaves_err == nil, "leaves: %v", leaves_err) do return
	testing.expect_value(t, len(leaves), 2)
	assert_at_45(t, leaves[:])
}

// Clustered data that isn't all points fails in a registered projection as
// it does in Mercator.
@(test)
sources__geojson__crs_test__clustered_data_with_a_feature_that_is_not_a_point_fails_as_in_mercator :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	line :: `{"type": "FeatureCollection", "features": [
        {"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [0, 0]}},
        {"type": "Feature", "properties": {}, "geometry": {"type": "LineString", "coordinates": [[0, 0], [1, 1]]}}]}`
	options := shared_options(mln_style.geo_json_options_default())
	defer support.arc_release(options)
	options.cluster = true
	// The error lives in temp memory.
	error :: proc(
		t: ^testing.T,
		options: ^mln_style.Geo_JSON_Options,
		world: ^mln_style.World_Mapping,
		loc := #caller_location,
	) -> mln_style.Error {
		data, err := create_geojson_data_in(geojson_(t, line, loc), options, world)
		if !testing.expect(t, err != nil, "clustered a line", loc = loc) {
			geo_json_data_release(data)
			testing.fail_now(t, loc = loc)
		}
		return err
	}
	mercator: mln_style.World_Mapping
	registered := identity(t)
	defer mln_style.world_mapping_destroy(&registered)
	mercator_error := error(t, options, &mercator)
	registered_error := error(t, options, &registered)
	testing.expect_value(t, registered_error.message, mercator_error.message)
}

// The style of `json_`, against the built-ins' registry. Free it with
// `mln_style.style_destroy`.
style :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> mln_style.Style {
	builtins := registry()
	defer support.arc_release(builtins)
	parsed, err := mln_style.style_from_json(builtins.style, json_)
	if !testing.expectf(t, err == nil, "a style: %v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return parsed
}

// The data of the style's GeoJSON source `id`. Borrowed: valid while
// `style_` lives.
source_data :: proc(
	t: ^testing.T,
	style_: ^mln_style.Style,
	id: string,
	loc := #caller_location,
) -> ^mln_style.Source_Data(mln_style.Geo_Json_Source_Type) {
	source := mln_style.style_source(style_, id)
	if !testing.expect(t, source != nil, "the source", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	data := mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, source)
	if !testing.expect(t, data != nil, "a GeoJSON source", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return data
}

// What describing the style's GeoJSON source `id`'s options and `fetched`, if
// any, gives on a map drawn in the style's projection. Release it with
// `geo_json_data_release`.
describe :: proc(
	t: ^testing.T,
	style_: ^mln_style.Style,
	id: string,
	fetched: Maybe(string),
	loc := #caller_location,
) -> ^Geo_JSON_Data {
	Described :: mln_engine.Described(^Geo_JSON_Data)
	sender, receiver := support.channel_make(Described, proc(described: ^Described) {
		data, _ := described.value.?
		geo_json_data_release(data)
		mln_style.error_destroy(&described.err)
	})
	defer support.receiver_destroy(&receiver)
	fetched_data: mln_engine.Data
	if json_, ok := fetched.?; ok {
		bytes_ := make([dynamic]u8, 0, len(json_))
		append(&bytes_, json_)
		fetched_data = mln_wire.shared_bytes_create(bytes_)
	}
	world := mln_style.style_world(style_)
	defer mln_style.world_mapping_destroy(&world)
	source_type := &geo_json_source_type
	source_type.describe(
		&source_data(t, style_, id, loc).options,
		&world,
		fetched_data,
		support.task_make(
			sender,
			proc(sender: ^support.Sender(Described), described: Described) {
				// The channel keeps the error, which lives in temp memory for the
				// call alone.
				support.sender_send(sender^, Described{described.value, mln_style.error_clone(described.err)})
			},
			support.sender_destroy,
		),
	)
	described, answered := support.receiver_recv(receiver)
	defer mln_style.error_destroy(&described.err)
	if !testing.expect(t, answered, "an answer", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	if !testing.expectf(t, described.err == nil, "described: %v", described.err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	data, ok := described.value.?
	if !testing.expect(t, ok && data != nil, "data", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return data
}

// Inline and fetched data alike.
@(test)
sources__geojson__crs_test__a_sources_geojson_is_tiled_in_its_styles_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		projection: string,
		at_45:      geo_types.Point(i16),
	}
	cases := [?]Case{{`"identity"`, IDENTITY_45}, {`"mercator"`, MERCATOR_45}}
	for c_ in cases {
		json_ := strings.concatenate(
			{
				`{"version": 8, "projection": {"type": `,
				c_.projection,
				`},
                "sources": {
                    "inline": {"type": "geojson", "data": `,
				POINT_AT_45,
				`},
                    "url": {"type": "geojson", "data": "http://example.com/point.geojson"}},
                "layers": []}`,
			},
			context.temp_allocator,
		)
		style_ := style(t, json_)
		defer mln_style.style_destroy(&style_)
		expected := []geo_types.Point(i16){c_.at_45}
		inline := describe(t, &style_, "inline", nil)
		defer geo_json_data_release(inline)
		inline_points := root_points(t, inline)
		testing.expectf(
			t,
			slice.equal(inline_points, expected),
			"%s: %v != %v",
			c_.projection,
			inline_points,
			expected,
		)
		url := describe(t, &style_, "url", POINT_AT_45)
		defer geo_json_data_release(url)
		url_points := root_points(t, url)
		testing.expectf(t, slice.equal(url_points, expected), "%s: %v != %v", c_.projection, url_points, expected)
	}
}
