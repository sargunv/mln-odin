#+test
#+private file
package mln_builtins

// Clusters testdata/supercluster/places.json in Mercator, and points in a world
// that doesn't wrap.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

DEFAULT :: Cluster_Options {
	max_zoom    = 16,
	radius      = 40.0,
	extent      = 512,
	min_points  = 2,
	generate_id = false,
}

// `features` clustered in Mercator with `options` and `aggregate`, which may be
// nil. Takes ownership of `features`; free the result with `clusters_destroy`.
mercator :: proc(
	t: ^testing.T,
	features: Features,
	options: Cluster_Options,
	aggregate: ^Aggregate,
	loc := #caller_location,
) -> Clusters {
	world: mln_style.World_Mapping
	clusters, err := clusters_make(features, &world, options, aggregate)
	if !testing.expectf(t, err == nil, "%v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return clusters
}

// A point without properties. Free it with `mln_style.feature_destroy`.
point_feature :: proc(x, y: f64) -> mln_style.Feature(f64, mln_style.Property_Map) {
	return mln_style.feature_make(geo_types.Geometry(f64)(geo_types.point_make(x, y)), nil, property_map_destroy)
}

// Free them with `features_destroy`.
places :: proc(t: ^testing.T, loc := #caller_location) -> Features {
	data, ok := testkit.read_crate_file(
		t,
		"crates/core/builtins",
		"testdata/supercluster/places.json",
		context.temp_allocator,
		loc = loc,
	)
	if !ok {
		testing.fail_now(t, loc = loc)
	}
	json, err := serde_json.from_slice(data)
	defer serde_json.value_destroy(&json)
	if !testing.expectf(t, err == nil, "%v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	member :: proc(value: serde_json.Value, name: string) -> serde_json.Value {
		object, is_object := value.(serde_json.Object)
		fmt.assertf(is_object, "no object with %s: %v", name, value)
		found, has := serde_json.object_get(object, name)
		fmt.assertf(has, "no %s in %v", name, value)
		return found
	}
	number :: proc(value: serde_json.Value) -> f64 {
		n, is_number := serde_json.value_as_f64(value)
		fmt.assertf(is_number, "not a number: %v", value)
		return n
	}
	json_features, is_array := member(json, "features").(serde_json.Array)
	fmt.assertf(is_array, "features must be an array")
	features := make(Features, 0, len(json_features))
	for f in json_features {
		coords, is_position := member(member(f, "geometry"), "coordinates").(serde_json.Array)
		fmt.assertf(is_position && len(coords) >= 2, "not a position: %v", coords)
		feature := point_feature(number(coords[0]), number(coords[1]))
		properties, is_object := member(f, "properties").(serde_json.Object)
		fmt.assertf(is_object, "properties must be an object")
		for property in properties {
			value: mln_style.Feature_Value
			#partial switch v in property.value {
			case string:
				value = strings.clone(v)
			case u64:
				value = v
			case i64:
				value = f64(v)
			case f64:
				value = v
			case:
				continue
			}
			mln_style.sorted_map_insert(&feature.properties, strings.clone(property.key), value)
		}
		append(&features, feature)
	}
	return features
}

// Free it with `features_destroy`.
features_clone :: proc(features: Features) -> Features {
	result := make(Features, 0, len(features))
	for &feature in features {
		append(&result, feature_clone_of(&feature))
	}
	return result
}

// Free it with `mln_style.feature_destroy`.
feature_clone_of :: proc(
	feature: ^mln_style.Feature(f64, mln_style.Property_Map),
) -> mln_style.Feature(f64, mln_style.Property_Map) {
	return mln_style.feature_clone(
		feature,
		proc(properties: ^mln_style.Property_Map, allocator: runtime.Allocator) -> mln_style.Property_Map {
			return property_map_clone(properties, allocator)
		},
	)
}

// Keeps the first `count` features.
features_truncate :: proc(features: ^Features, count: int) {
	for &feature in features[count:] {
		mln_style.feature_destroy(&feature)
	}
	resize(features, count)
}

features_equal :: proc(a, b: []mln_style.Feature(f64, mln_style.Property_Map)) -> bool {
	if len(a) != len(b) {
		return false
	}
	for &feature, i in a {
		if !mln_style.feature_equal(&feature, &b[i], property_map_equal) {
			return false
		}
	}
	return true
}

property_map_equal :: proc(a, b: ^mln_style.Property_Map) -> bool {
	return mln_style.sorted_map_equal(a, b, mln_style.feature_value_equal)
}

uint_ :: proc(properties: ^mln_style.Property_Map, key: string) -> u64 {
	value, found := mln_style.sorted_map_get(properties, key)
	fmt.assertf(found, "no %s", key)
	u, ok := value.(u64)
	fmt.assertf(ok, "%s: %v", key, value^)
	return u
}

name :: proc(feature: ^mln_style.Feature(f64, mln_style.Property_Map)) -> string {
	value, found := mln_style.sorted_map_get(&feature.properties, "name")
	fmt.assertf(found, "no name")
	s, ok := value.(string)
	fmt.assertf(ok, "name: %v", value^)
	return s
}

is_cluster :: proc(properties: ^mln_style.Property_Map) -> bool {
	value, found := mln_style.sorted_map_get(properties, "cluster")
	if !found {
		return false
	}
	b, ok := value.(bool)
	return ok && b
}

point_count :: proc(tile: Tile_Features) -> u64 {
	sum := u64(0)
	for &f in tile {
		properties := &f.properties.property_map
		sum += uint_(properties, "point_count") if is_cluster(properties) else 1
	}
	return sum
}

// Sums the points' `scalerank` into `sum`.
Sum :: struct {
	aggregate: Aggregate,
}

@(rodata)
sum_vtable := Aggregate_VTable {
	map_   = sum_map,
	reduce = sum_reduce,
}

sum_map :: proc(
	self: ^Aggregate,
	properties: ^mln_style.Property_Map,
	allocator: runtime.Allocator,
) -> mln_style.Property_Map {
	mapped := mln_style.value_object_make(allocator)
	value := mln_style.Feature_Value(uint_(properties, "scalerank"))
	mln_style.sorted_map_insert(&mapped, strings.clone("sum", allocator), value)
	return mapped
}

sum_reduce :: proc(self: ^Aggregate, accumulated: ^mln_style.Property_Map, other: ^mln_style.Property_Map) {
	sum := uint_(accumulated, "sum") + uint_(other, "sum")
	mln_style.sorted_map_insert(accumulated, strings.clone("sum", accumulated.allocator), mln_style.Feature_Value(sum))
}

expect_expansion_zoom :: proc(t: ^testing.T, clusters: ^Clusters, id: u32, expected: u8, loc := #caller_location) {
	zoom, err := clusters_expansion_zoom(clusters, id)
	testing.expectf(t, err == nil, "%d: %v", id, err, loc = loc)
	testing.expectf(t, zoom == expected, "%d: %d != %d", id, zoom, expected, loc = loc)
}

@(test)
sources__geojson__cluster__tests__clusters_every_point_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	clusters := mercator(t, places(t), DEFAULT, nil)
	defer clusters_destroy(&clusters)
	tile := clusters_tile(&clusters, 0, 0, 0)
	defer tile_features_destroy(&tile)
	testing.expect_value(t, len(tile), 39)
	testing.expect_value(t, point_count(tile), 196)
}

@(test)
sources__geojson__cluster__tests__finds_a_clusters_children_leaves_and_expansion_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	clusters := mercator(t, places(t), DEFAULT, nil)
	defer clusters_destroy(&clusters)

	children, err := clusters_children(&clusters, 1)
	defer features_destroy(&children)
	if !testing.expectf(t, err == nil, "%v", err) do return
	counts := make([dynamic]Maybe(u64), context.temp_allocator)
	for &c_ in children {
		count: Maybe(u64)
		if mln_style.sorted_map_contains_key(&c_.properties, "point_count") {
			count = uint_(&c_.properties, "point_count")
		}
		append(&counts, count)
	}
	if !testing.expectf(t, slice.equal(counts[:], []Maybe(u64){6, 7, 2, nil}), "%v", counts) do return
	testing.expect_value(t, name(&children[3]), "Bermuda Islands")

	names_of :: proc(features: Features) -> []string {
		names := make([]string, len(features), context.temp_allocator)
		for &feature, i in features {
			names[i] = name(&feature)
		}
		return names
	}
	points, points_err := clusters_children(&clusters, 994)
	defer features_destroy(&points)
	if !testing.expectf(t, points_err == nil, "%v", points_err) do return
	names := names_of(points)
	testing.expectf(t, slice.equal(names, []string{"Cape Hope", "Point Barrow"}), "%v", names)

	expect_expansion_zoom(t, &clusters, 1, 1)
	expect_expansion_zoom(t, &clusters, 33, 1)
	expect_expansion_zoom(t, &clusters, 257, 1)
	expect_expansion_zoom(t, &clusters, 994, 2)

	leaves, leaves_err := clusters_leaves(&clusters, 1, {limit = 10, offset = 5})
	defer features_destroy(&leaves)
	if !testing.expectf(t, leaves_err == nil, "%v", leaves_err) do return
	names = names_of(leaves)
	expected := []string {
		"Niagara Falls",
		"Cape San Blas",
		"Cape Sable",
		"Cape Canaveral",
		"San  Salvador",
		"Cabo Gracias a Dios",
		"I. de Cozumel",
		"Grand Cayman",
		"Miquelon",
		"Cape Bauld",
	}
	testing.expectf(t, slice.equal(names, expected), "%v", names)
}

@(test)
sources__geojson__cluster__tests__leaves_page_through_every_point_of_a_cluster :: proc(t: ^testing.T) {
	testkit.begin(t)
	clusters := mercator(t, places(t), DEFAULT, nil)
	defer clusters_destroy(&clusters)
	all, err := clusters_leaves(&clusters, 1, {limit = max(u32), offset = 0})
	defer features_destroy(&all)
	if !testing.expectf(t, err == nil, "%v", err) do return
	children, children_err := clusters_children(&clusters, 1)
	defer features_destroy(&children)
	if !testing.expectf(t, children_err == nil, "%v", children_err) do return
	count := u64(0)
	for &c_ in children {
		if mln_style.sorted_map_contains_key(&c_.properties, "point_count") {
			count += uint_(&c_.properties, "point_count")
		} else {
			count += 1
		}
	}
	testing.expect_value(t, u64(len(all)), count)
	paged := make(Features)
	defer features_destroy(&paged)
	for offset := 0; offset < len(all); offset += 4 {
		page, page_err := clusters_leaves(&clusters, 1, {limit = 4, offset = u32(offset)})
		if !testing.expectf(t, page_err == nil, "%v", page_err) do return
		// The features move into `paged`.
		append(&paged, ..page[:])
		delete(page)
	}
	testing.expect(t, features_equal(paged[:], all[:]))
	past_end, past_end_err := clusters_leaves(&clusters, 1, {limit = 10, offset = u32(len(all))})
	defer features_destroy(&past_end)
	testing.expectf(t, past_end_err == nil, "%v", past_end_err)
	testing.expect_value(t, len(past_end), 0)
	none, none_err := clusters_leaves(&clusters, 1, {limit = 0, offset = 0})
	defer features_destroy(&none)
	testing.expectf(t, none_err == nil, "%v", none_err)
	testing.expect_value(t, len(none), 0)
}

@(test)
sources__geojson__cluster__tests__an_unknown_cluster_is_not_found :: proc(t: ^testing.T) {
	testkit.begin(t)
	clusters := mercator(t, places(t), DEFAULT, nil)
	defer clusters_destroy(&clusters)
	no_such_cluster := Cluster_Error(Cluster_Error_No_Such_Cluster{})
	for id in ([?]u32{0, 7, 32, max(u32)}) {
		children, children_err := clusters_children(&clusters, id)
		defer features_destroy(&children)
		testing.expectf(t, children_err == no_such_cluster, "%d: %v", id, children_err)
		leaves, leaves_err := clusters_leaves(&clusters, id, {limit = 0, offset = 0})
		defer features_destroy(&leaves)
		testing.expectf(t, leaves_err == no_such_cluster, "%d: %v", id, leaves_err)
		_, zoom_err := clusters_expansion_zoom(&clusters, id)
		testing.expectf(t, zoom_err == no_such_cluster, "%d: %v", id, zoom_err)
	}
}

@(test)
sources__geojson__cluster__tests__expansion_zoom_can_pass_the_max_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := DEFAULT
	options.radius = 60.0
	options.extent = 256
	options.max_zoom = 4
	clusters := mercator(t, places(t), options, nil)
	defer clusters_destroy(&clusters)
	expect_expansion_zoom(t, &clusters, 357, 5)
}

@(test)
sources__geojson__cluster__tests__aggregates_cluster_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	sum := Sum {
		aggregate = {vtable = &sum_vtable},
	}
	{
		clusters := mercator(t, places(t), DEFAULT, &sum.aggregate)
		defer clusters_destroy(&clusters)
		tile := clusters_tile(&clusters, 0, 0, 0)
		defer tile_features_destroy(&tile)
		if !testing.expect(t, len(tile) > 0) do return
		testing.expect_value(t, uint_(&tile[0].properties.property_map, "sum"), 69)
	}

	options := DEFAULT
	options.radius = 100.0
	clusters := mercator(t, places(t), options, &sum.aggregate)
	defer clusters_destroy(&clusters)
	expect_sums :: proc(t: ^testing.T, clusters: ^Clusters, z: u8, expected: []u64, loc := #caller_location) {
		tile := clusters_tile(clusters, z, 0, 0)
		defer tile_features_destroy(&tile)
		sums := make([dynamic]u64, context.temp_allocator)
		for &f in tile {
			properties := &f.properties.property_map
			if is_cluster(properties) {
				append(&sums, uint_(properties, "sum"))
			}
		}
		testing.expectf(t, slice.equal(sums[:], expected), "%v != %v", sums, expected, loc = loc)
	}
	expect_sums(t, &clusters, 0, {298, 122, 12, 36, 98, 7, 24, 8, 125, 98, 125, 12, 36, 8})
	expect_sums(t, &clusters, 1, {146, 84, 63, 23, 34, 12, 19, 29, 8, 8, 80, 35})
}

@(test)
sources__geojson__cluster__tests__keeps_clusters_to_the_min_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := DEFAULT
	options.min_points = 5
	clusters := mercator(t, places(t), options, nil)
	defer clusters_destroy(&clusters)
	tile := clusters_tile(&clusters, 0, 0, 0)
	defer tile_features_destroy(&tile)
	testing.expect_value(t, len(tile), 49)
	for &f in tile {
		properties := &f.properties.property_map
		if is_cluster(properties) {
			testing.expect(t, uint_(properties, "point_count") >= 5)
		}
	}
	testing.expect_value(t, point_count(tile), 195)
}

@(test)
sources__geojson__cluster__tests__keeps_a_points_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	features := places(t)
	defer features_destroy(&features)
	mln_style.identifier_destroy(&features[0].id)
	features[0].id = strings.clone("first")
	options := DEFAULT
	options.min_points = max(int)
	clusters := mercator(t, features_clone(features), options, nil)
	defer clusters_destroy(&clusters)
	alone := clusters_tile(&clusters, 0, 0, 0)
	defer tile_features_destroy(&alone)
	found := false
	for &f in alone {
		if mln_style.identifier_equal(&f.id, &features[0].id) {
			found = true
			testing.expect(t, property_map_equal(&f.properties.property_map, &features[0].properties))
			break
		}
	}
	testing.expect(t, found)
}

@(test)
sources__geojson__cluster__tests__rejects_a_feature_that_isnt_a_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	features := places(t)
	geometry, ok := &features[3].geometry.?
	if !testing.expect(t, ok) do return
	geo_types.geometry_destroy(geometry)
	features[3].geometry = nil
	world: mln_style.World_Mapping
	clusters, err := clusters_make(features, &world, DEFAULT, nil)
	defer clusters_destroy(&clusters)
	testing.expect_value(t, err, Cluster_Error(Cluster_Error_Not_A_Point(3)))
}

@(test)
sources__geojson__cluster__tests__clusters_no_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	clusters := mercator(t, make(Features), DEFAULT, nil)
	defer clusters_destroy(&clusters)
	tile := clusters_tile(&clusters, 0, 0, 0)
	defer tile_features_destroy(&tile)
	testing.expect_value(t, len(tile), 0)
}

@(test)
sources__geojson__cluster__tests__abbreviates_counts_from_a_thousand :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_abbreviation :: proc(
		t: ^testing.T,
		count: u32,
		expected: mln_style.Feature_Value,
		loc := #caller_location,
	) {
		expected := expected
		value := abbreviate(count)
		defer mln_style.feature_value_destroy(&value)
		testing.expectf(
			t,
			mln_style.feature_value_equal(&value, &expected),
			"%d: %v != %v",
			count,
			value,
			expected,
			loc = loc,
		)
	}
	expect_abbreviation(t, 999, u64(999))
	expect_abbreviation(t, 1000, "1k")
	expect_abbreviation(t, 1249, "1.2k")
	expect_abbreviation(t, 1250, "1.3k")
	expect_abbreviation(t, 9999, "10k")
	expect_abbreviation(t, 12_345, "12k")
}

@(test)
sources__geojson__cluster__tests__a_cluster_that_takes_nothing_stays_as_it_is :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Two points in one place cluster at the max zoom, and the cluster
	// stays the same below it. A max zoom past the highest counts as it.
	{
		features := places(t)
		defer features_destroy(&features)
		features_truncate(&features, 1)
		append(&features, feature_clone_of(&features[0]))
		cases := [2][2]u8{{DEFAULT.max_zoom, DEFAULT.max_zoom + 1}, {max(u8), CLUSTER_MAX_ZOOM + 1}}
		for c_ in cases {
			max_zoom, expansion_zoom := c_[0], c_[1]
			options := DEFAULT
			options.max_zoom = max_zoom
			clusters := mercator(t, features_clone(features), options, nil)
			defer clusters_destroy(&clusters)
			tile := clusters_tile(&clusters, 0, 0, 0)
			defer tile_features_destroy(&tile)
			if !testing.expectf(t, len(tile) == 1, "%d: %d features", max_zoom, len(tile)) do return
			id := u32(uint_(&tile[0].properties.property_map, "cluster_id"))
			children, err := clusters_children(&clusters, id)
			defer features_destroy(&children)
			testing.expectf(t, err == nil && len(children) == 2, "%d: %v, %d", max_zoom, err, len(children))
			expect_expansion_zoom(t, &clusters, id, expansion_zoom)
		}
	}

	// A point alone isn't a cluster, whatever the min points.
	features := places(t)
	features_truncate(&features, 1)
	options := DEFAULT
	options.min_points = 1
	clusters := mercator(t, features, options, nil)
	defer clusters_destroy(&clusters)
	tile := clusters_tile(&clusters, 0, 0, 0)
	defer tile_features_destroy(&tile)
	if !testing.expect(t, len(tile) > 0) do return
	testing.expect(t, !is_cluster(&tile[0].properties.property_map))
}

// A projection whose world square is lng/lat itself, with latitude growing
// down it: a world that doesn't wrap.
//
// Boxed by `unit_square_create`.
Unit_Square :: struct {
	crs_converter: mln_style.Crs_Converter,
	allocator:     runtime.Allocator,
}

@(rodata)
unit_square_vtable := mln_style.Crs_Converter_VTable {
	forward = unit_square_forward,
	inverse = unit_square_inverse,
	destroy = unit_square_destroy,
}

unit_square_create :: proc(allocator := context.allocator) -> ^mln_style.Crs_Converter {
	self := new(Unit_Square, allocator)
	self^ = {
		crs_converter = {vtable = &unit_square_vtable},
		allocator = allocator,
	}
	return &self.crs_converter
}

unit_square_destroy :: proc(converter: ^mln_style.Crs_Converter) {
	self := container_of(converter, Unit_Square, "crs_converter")
	free(self, self.allocator)
}

unit_square_forward :: proc(
	converter: ^mln_style.Crs_Converter,
	coords: []mln_style.Crs_Lat_Lng,
	out: []mln_style.Crs_Point,
) {
	for coord, i in coords {
		out[i] = mln_style.Crs_Point{coord.longitude, -coord.latitude}
	}
}

unit_square_inverse :: proc(
	converter: ^mln_style.Crs_Converter,
	points: []mln_style.Crs_Point,
	out: []mln_style.Crs_Lat_Lng,
) {
	for position, i in points {
		out[i] = mln_style.Crs_Lat_Lng{-position.y, position.x}
	}
}

// Points at `positions`, clustered where `Unit_Square` puts them. Free the
// result with `clusters_destroy`.
in_unit_square :: proc(t: ^testing.T, positions: [][2]f64, loc := #caller_location) -> Clusters {
	points := make(Features, 0, len(positions))
	for position in positions {
		append(&points, point_feature(position.x, position.y))
	}
	tile_matrix_set := mln_style.Tile_Matrix_Set{mln_style.Crs_Point{0.0, 0.0}, 1.0}
	crs := mln_style.crs_make("test:unit-square", unit_square_create(), tile_matrix_set, {-90.0, 90.0})
	shared := support.arc_create(crs, mln_style.crs_destroy)
	world := mln_style.world_mapping_make(shared)
	defer mln_style.world_mapping_destroy(&world)
	clusters, err := clusters_make(points, &world, DEFAULT, nil)
	if !testing.expectf(t, err == nil, "%v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return clusters
}

@(test)
sources__geojson__cluster__tests__unit_square_without_wrap_leaves_out_points_outside_the_world :: proc(t: ^testing.T) {
	testkit.begin(t)
	clusters := in_unit_square(t, {{0.99, 0.5}, {1.03, 0.5}})
	defer clusters_destroy(&clusters)

	tile := clusters_tile(&clusters, 0, 0, 0)
	defer tile_features_destroy(&tile)
	if !testing.expect_value(t, len(tile), 1) do return
	expected := geo_types.Geometry(i16)(geo_types.point_make(i16(507), 256))
	geometry, ok := &tile[0].geometry.?
	if !testing.expect(t, ok) do return
	testing.expectf(t, geo_types.geometry_equal(geometry, &expected), "%v", geometry^)
}

@(test)
sources__geojson__cluster__tests__unit_square_without_wrap_has_no_tile_beside_the_world_and_copies_nothing_across_its_edges :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	clusters := in_unit_square(t, {{0.01, 0.5}, {0.99, 0.5}, {0.5, 0.01}, {0.5, 0.99}})
	defer clusters_destroy(&clusters)

	beside := clusters_tile(&clusters, 0, 1, 0)
	defer tile_features_destroy(&beside)
	testing.expect_value(t, len(beside), 0)
	below := clusters_tile(&clusters, 0, 0, 1)
	defer tile_features_destroy(&below)
	testing.expect_value(t, len(below), 0)
	corner := clusters_tile(&clusters, 1, 0, 0)
	defer tile_features_destroy(&corner)
	testing.expect_value(t, len(corner), 2)
}

@(test)
sources__geojson__cluster__tests__unit_square_clusters_come_back_in_the_square :: proc(t: ^testing.T) {
	testkit.begin(t)
	clusters := in_unit_square(t, {{0.5, 0.5}, {0.5001, 0.5}, {0.52, 0.5}})
	defer clusters_destroy(&clusters)

	tile := clusters_tile(&clusters, 1, 1, 1)
	defer tile_features_destroy(&tile)
	if !testing.expect_value(t, len(tile), 1) do return
	id := u32(uint_(&tile[0].properties.property_map, "cluster_id"))
	children, err := clusters_children(&clusters, id)
	defer features_destroy(&children)
	if !testing.expectf(t, err == nil, "%v", err) do return
	testing.expect_value(t, len(children), 2)
	for &inner in children {
		if !is_cluster(&inner.properties) {
			continue
		}
		geometry, ok := inner.geometry.?
		if !testing.expect(t, ok) do return
		position, is_point := geometry.(geo_types.Point(f64))
		if !testing.expectf(t, is_point, "%v", geometry) do return
		testkit.expect_abs_diff_eq(t, position.coord.x, 0.50005, epsilon = 1e-12)
		testing.expect_value(t, position.coord.y, 0.5)
		return
	}
	testing.expect(t, false, "no child is a cluster")
}

@(test)
sources__geojson__cluster__tests__mercator_clusters_retain_points_at_and_beyond_latitude_limits :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	features := make(Features)
	for lat in ([?]f64{85.051_128_779_806_59, -85.051_128_779_806_59, 90.0, -90.0}) {
		append(&features, point_feature(0.0, lat))
	}
	clusters := mercator(t, features, DEFAULT, nil)
	defer clusters_destroy(&clusters)
	tile := clusters_tile(&clusters, 0, 0, 0)
	defer tile_features_destroy(&tile)
	testing.expect_value(t, point_count(tile), 4)
}

@(test)
sources__geojson__cluster__tests__mercator_clusters_points_past_the_antimeridian_at_their_place_in_the_world :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Two points at each longitude, at latitude 10.
	at :: proc(t: ^testing.T, longitude: f64) -> Clusters {
		features := make(Features)
		append(&features, point_feature(longitude, 10.0), point_feature(longitude, 10.0))
		return mercator(t, features, DEFAULT, nil)
	}
	clusters := at(t, 190.0)
	defer clusters_destroy(&clusters)

	// Tile 2/0/1 holds longitude -170, which is longitude 190.
	tile := clusters_tile(&clusters, 2, 0, 1)
	defer tile_features_destroy(&tile)
	if !testing.expect_value(t, len(tile), 1) do return
	inside := at(t, -170.0)
	defer clusters_destroy(&inside)
	inside_tile := clusters_tile(&inside, 2, 0, 1)
	defer tile_features_destroy(&inside_tile)
	if !testing.expect(t, len(inside_tile) > 0) do return
	geometry, ok := &tile[0].geometry.?
	inside_geometry, inside_some := &inside_tile[0].geometry.?
	if !testing.expect(t, ok && inside_some) do return
	testing.expectf(t, geo_types.geometry_equal(geometry, inside_geometry), "%v != %v", geometry^, inside_geometry^)
	id, id_ok := support.try_int_cast(u32, uint_(&tile[0].properties.property_map, "cluster_id"))
	if !testing.expect(t, id_ok) do return
	leaves, err := clusters_leaves(&clusters, id, {limit = max(u32), offset = 0})
	defer features_destroy(&leaves)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(leaves), 2)
	// Points at one place never part.
	expect_expansion_zoom(t, &clusters, id, DEFAULT.max_zoom + 1)
}
