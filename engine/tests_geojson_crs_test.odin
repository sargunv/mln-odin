#+test
#+private file
package mln_engine

// GeoJSON moved from lng/lat to a registered projection's world square: what a
// position without a place drops, and how edges past a projection's limits keep
// in or out of the square.

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"

// The geometry that the style's features are of.
Geometry :: geo_types.Geometry(f64)
Line_String :: geo_types.Line_String(f64)
Polygon :: geo_types.Polygon(f64)
Feature :: mln_style.Feature(f64, mln_style.Property_Map)

// The mapping of `crs_`, as a registry holds it. Takes ownership of `crs_`. Free
// it with `mln_style.world_mapping_destroy`.
@(require_results)
mapping :: proc(crs_: mln_style.Crs) -> mln_style.World_Mapping {
	return mln_style.world_mapping_make(support.arc_create(crs_, mln_style.crs_destroy))
}

@(require_results)
identity :: proc() -> mln_style.World_Mapping {
	return mapping(mln_style.crs_identity())
}

// Returns memory from `context.allocator`, as `polygon` does.
@(require_results)
line :: proc(positions: [][2]f64) -> Line_String {
	return geo_types.line_string_from_iter(positions)
}

@(require_results)
polygon :: proc(ring: [][2]f64) -> Polygon {
	return geo_types.polygon_make(line(ring), make([dynamic]Line_String))
}

// The `destroy_p` of the features made here.
properties_destroy :: proc(properties: ^mln_style.Property_Map) {
	mln_style.sorted_map_destroy(properties)
}

// A feature of `geometry`, without an id or properties. Takes ownership of
// `geometry`.
@(require_results)
feature_of :: proc(geometry: Geometry) -> Feature {
	return mln_style.feature_make(geometry, nil, properties_destroy)
}

features_destroy :: proc(features: ^[dynamic]Feature) {
	for &feature in features {
		mln_style.feature_destroy(&feature)
	}
	delete(features^)
	features^ = nil
}

// `geometry` alone, moved to the world square of `crs_`. Takes ownership of
// `geometry`. The caller owns the result.
@(require_results)
geometry_to_world :: proc(geometry: Geometry, crs_: ^mln_style.World_Mapping) -> Maybe(Geometry) {
	features := make([dynamic]Feature)
	append(&features, feature_of(geometry))
	moved := mln_style.features_to_world(features, crs_)
	defer features_destroy(&moved)
	fmt.assertf(len(moved) == 1, "%v features, not one", len(moved))
	result := moved[0].geometry
	moved[0].geometry = nil
	return result
}

// The outer ring of `geometry`, a polygon. Takes ownership of `geometry`; free
// the ring with `delete`.
@(require_results)
ring_of :: proc(geometry: Maybe(Geometry)) -> [][2]f64 {
	geometry_, ok := geometry.?
	fmt.assertf(ok, "not a polygon: None")
	defer geo_types.geometry_destroy(&geometry_)
	polygon_, is_polygon := &geometry_.(Polygon)
	fmt.assertf(is_polygon, "not a polygon: %v", geometry_)
	return slice.clone(polygon_.exterior.coords[:])
}

// The positions of `geometry`, a line. Takes ownership of `geometry`; free the
// positions with `delete`.
@(require_results)
line_of :: proc(geometry: Maybe(Geometry)) -> [][2]f64 {
	geometry_, ok := geometry.?
	fmt.assertf(ok, "not a line")
	defer geo_types.geometry_destroy(&geometry_)
	line_, is_line := &geometry_.(Line_String)
	fmt.assertf(is_line, "not a line")
	return slice.clone(line_.coords[:])
}

// Checks that `geometry` is `expected`. Takes ownership of `expected`.
expect_geometry :: proc(t: ^testing.T, geometry: ^Maybe(Geometry), expected: Geometry, loc := #caller_location) {
	expected := expected
	defer geo_types.geometry_destroy(&expected)
	geometry_, ok := &geometry.?
	testing.expectf(
		t,
		ok && geo_types.geometry_equal(geometry_, &expected),
		"%v != %v",
		geometry^,
		expected,
		loc = loc,
	)
}

// Whether the segment from `a` to `b` reaches into the world square.
segment_intersects_world_square :: proc(a, b: [2]f64) -> bool {
	from, to := 0.0, 1.0
	sides := [4][2]f64{{-(b.x - a.x), a.x}, {b.x - a.x, 1.0 - a.x}, {-(b.y - a.y), a.y}, {b.y - a.y, 1.0 - a.y}}
	for side in sides {
		p, q := side[0], side[1]
		if p == 0.0 {
			if q < 0.0 {
				return false
			}
		} else if p < 0.0 {
			from = support.max_num(from, q / p)
		} else {
			to = support.min_num(to, q / p)
		}
	}
	return from <= to
}

line_intersects_world_square :: proc(line: [][2]f64) -> bool {
	for i in 1 ..< len(line) {
		if segment_intersects_world_square(line[i - 1], line[i]) {
			return true
		}
	}
	return false
}

ring_contains :: proc(ring: [][2]f64, point: [2]f64) -> bool {
	// An empty ring holds no answer.
	fmt.assertf(len(ring) > 0, "an empty ring")
	inside := false
	j := len(ring) - 1
	for i in 0 ..< len(ring) {
		a, b := ring[i], ring[j]
		if (a.y > point.y) != (b.y > point.y) && point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x {
			inside = !inside
		}
		j = i
	}
	return inside
}

// Free it with `mln_style.world_mapping_destroy`.
@(require_results)
polar :: proc() -> mln_style.World_Mapping {
	return mapping(polar_stereographic("test:polar"))
}

// The identity projection without a place for what lies east of Greenwich.
@(require_results)
half :: proc() -> mln_style.World_Mapping {
	return mapping(crs("test:half", {
				call = proc(env: rawptr, position: [2]f64) -> [2]f64 {
					lng, lat := position[0], position[1]
					return {math.nan_f64(), lat} if lng > 0.0 else {lng, lat}
				},
			}, {
				call = proc(env: rawptr, position: [2]f64) -> [2]f64 {return position},
			}, {-90.0, 90.0}, 180.0))
}

@(test)
tests__geojson_crs_test__moves_an_identity_position_to_its_world_coordinates :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := identity()
	defer mln_style.world_mapping_destroy(&world)
	point := geometry_to_world(geo_types.point_make(45.0, 45.0), &world)
	defer if point_, ok := &point.?; ok {
		geo_types.geometry_destroy(point_)
	}
	expect_geometry(t, &point, geo_types.point_make(0.75, 0.25))
}

@(test)
tests__geojson_crs_test__walks_features_collections_and_geometry_collections :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The properties `{"name": "a"}`, added to an empty map.
	add_name :: proc(properties: ^mln_style.Property_Map) {
		mln_style.sorted_map_insert(properties, strings.clone("name"), mln_style.Feature_Value(strings.clone("a")))
	}
	features := make([dynamic]Feature)
	first := feature_of(polygon({{0.0, 0.0}, {45.0, 0.0}, {45.0, 45.0}, {0.0, 45.0}, {0.0, 0.0}}))
	add_name(&first.properties)
	first.id = strings.clone("a")
	append(&features, first)
	collection := geo_types.geometry_collection_make(f64)
	lines := make([dynamic]Line_String)
	append(&lines, line({{0.0, 0.0}, {45.0, 45.0}}))
	append(&collection.geometries, geo_types.Multi_Line_String(f64){lines})
	append(&collection.geometries, geo_types.point_make(45.0, 0.0))
	append(&features, feature_of(collection))
	append(&features, mln_style.feature_default(f64, mln_style.Property_Map, nil, properties_destroy))

	world := identity()
	defer mln_style.world_mapping_destroy(&world)
	result := mln_style.features_to_world(features, &world)
	defer features_destroy(&result)

	if !testing.expect_value(t, len(result), 3) {
		return
	}
	first_geometry, has_first := &result[0].geometry.?
	if !testing.expect(t, has_first, "a geometry") {
		return
	}
	ring := ring_of(geo_types.geometry_clone(first_geometry))
	defer delete(ring, context.allocator)
	if !testing.expect(t, len(ring) > 2) {
		return
	}
	testing.expect(t, [2]f64{0.75, 0.25} == ring[2])
	id := mln_style.Identifier("a")
	testing.expectf(t, mln_style.identifier_equal(&id, &result[0].id), "%v != %v", id, result[0].id)
	plain := feature_of(geo_types.point_make(0.0, 0.0))
	defer mln_style.feature_destroy(&plain)
	add_name(&plain.properties)
	testing.expectf(
		t,
		mln_style.sorted_map_equal(&plain.properties, &result[0].properties, mln_style.feature_value_equal),
		"%v",
		result[0].properties,
	)
	second_geometry, has_second := &result[1].geometry.?
	if !testing.expect(t, has_second, "not a collection") {
		return
	}
	moved, is_collection := &second_geometry.(geo_types.Geometry_Collection(f64))
	if !testing.expect(t, is_collection, "not a collection") {
		return
	}
	if !testing.expect(t, len(moved.geometries) > 1) {
		return
	}
	point := Geometry(geo_types.point_make(0.75, 0.5))
	testing.expectf(t, geo_types.geometry_equal(&point, &moved.geometries[1]), "%v != %v", point, moved.geometries[1])
	testing.expect(t, result[2].geometry == nil)
}

@(test)
tests__geojson_crs_test__leaves_out_positions_without_a_finite_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	half_world := half()
	defer mln_style.world_mapping_destroy(&half_world)
	features := make([dynamic]Feature)
	append(&features, feature_of(geo_types.point_make(45.0, 0.0)))
	append(&features, feature_of(geo_types.multi_point_from_dynamic([][2]f64{{-45.0, 0.0}, {45.0, 0.0}})))
	append(&features, feature_of(line({{-45.0, 0.0}, {45.0, 0.0}, {-45.0, 45.0}})))

	result := mln_style.features_to_world(features, &half_world)
	defer features_destroy(&result)

	if !testing.expect(t, len(result) > 2) {
		return
	}
	testing.expect(t, result[0].geometry == nil)
	expect_geometry(t, &result[1].geometry, geo_types.multi_point_from_dynamic([][2]f64{{0.25, 0.5}}))
	expect_geometry(t, &result[2].geometry, line({{0.25, 0.5}, {0.25, 0.25}}))
}

@(test)
tests__geojson_crs_test__keeps_a_polygon_with_an_edge_across_the_far_pole_out_of_the_world_square :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	isea4h_south_pole_cell := polygon(
		{
			{88.3853, -87.67805},
			{54.96953, -88.57819},
			{0.0, -89.52868},
			{180.0, -89.31865},
			{142.1755, -88.10424},
			{115.34565, -87.43262},
			{88.3853, -87.67805},
		},
	)

	world := polar()
	defer mln_style.world_mapping_destroy(&world)
	ring := ring_of(geometry_to_world(isea4h_south_pole_cell, &world))
	defer delete(ring, context.allocator)

	testing.expect(t, !line_intersects_world_square(ring))
	testing.expect(t, !ring_contains(ring, {0.5, 0.5}))
}

@(test)
tests__geojson_crs_test__keeps_a_line_along_a_parallel_past_the_southern_limit_out_of_the_world_square :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	world := polar()
	defer mln_style.world_mapping_destroy(&world)
	line_ := line_of(geometry_to_world(line({{0.0, -80.0}, {180.0, -80.0}}), &world))
	defer delete(line_, context.allocator)
	testing.expect(t, !line_intersects_world_square(line_))
}

// Past a turn, an edge along the southern limit traces the same parallel
// again: however far it reaches, it gets the positions of a turn at most.
@(test)
tests__geojson_crs_test__an_edge_along_the_southern_limit_gets_the_positions_of_a_turn_at_most :: proc(t: ^testing.T) {
	testkit.begin(t)
	along_60_s_to :: proc(east: f64) -> [][2]f64 {
		world := polar()
		defer mln_style.world_mapping_destroy(&world)
		return line_of(geometry_to_world(line({{0.0, -60.0}, {east, -60.0}}), &world))
	}
	for east in ([2]f64{3600.0, 1e12}) {
		line_ := along_60_s_to(east)
		defer delete(line_, context.allocator)
		testing.expectf(t, len(line_) <= 37, "to %v E: %v positions", east, len(line_))
		testing.expectf(t, !line_intersects_world_square(line_), "to %v E", east)
	}
}

@(test)
tests__geojson_crs_test__fills_an_edge_along_the_southern_limit_so_a_polygon_of_the_whole_globe_covers_the_world_square :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	whole_globe := polygon({{-180.0, -90.0}, {180.0, -90.0}, {180.0, 90.0}, {-180.0, 90.0}, {-180.0, -90.0}})

	world := polar()
	defer mln_style.world_mapping_destroy(&world)
	ring := ring_of(geometry_to_world(whole_globe, &world))
	defer delete(ring, context.allocator)

	testing.expect(t, ring_contains(ring, {0.75, 0.75}))
}

@(test)
tests__geojson_crs_test__keeps_a_polygon_that_covers_a_small_grid_over_all_of_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	grid := polar_stereographic("test:grid")
	center := [1]mln_style.Crs_Point{mln_style.CRS_POINT_INVALID}
	mln_style.crs_converter_forward(
		grid.converter,
		[]mln_style.Crs_Lat_Lng{mln_style.Crs_Lat_Lng{70.0, -5.0}},
		center[:],
	)
	pt := center[0]
	grid.tile_matrix_set = mln_style.Tile_Matrix_Set{mln_style.Crs_Point{pt.x - 500.0, pt.y + 500.0}, 1000.0}
	grid.valid_bounds = mln_style.tile_matrix_set_full_bounds(&grid.tile_matrix_set)
	rectangle := polygon({{-20.0, 60.0}, {10.0, 60.0}, {10.0, 80.0}, {-20.0, 80.0}, {-20.0, 60.0}})

	world := mapping(grid)
	defer mln_style.world_mapping_destroy(&world)
	ring := ring_of(geometry_to_world(rectangle, &world))
	defer delete(ring, context.allocator)

	for position in ([5][2]f64{{0.5, 0.5}, {0.01, 0.01}, {0.99, 0.01}, {0.99, 0.99}, {0.01, 0.99}}) {
		x, y := position[0], position[1]
		testing.expectf(t, ring_contains(ring, {x, y}), "%v, %v", x, y)
	}
}

@(test)
tests__geojson_crs_test__losing_a_ring_endpoint_recloses_the_heights_without_shifting_later_geometries :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	half_world := half()
	defer mln_style.world_mapping_destroy(&half_world)
	data, data_err := geojson.geo_json_from_json_str(
		`{"type":"GeometryCollection","geometries":[
        {"type":"MultiPolygon","coordinates":[[
            [[1,0,9],[0,0,1],[-30,0,2],[0,30,3],[1,0,9]],
            [[-5,5,4],[-5,10,5],[-10,5,6]]
        ]]},
        {"type":"GeometryCollection","geometries":[
            {"type":"LineString","coordinates":[[-1,1,7],[1,1,9],[0,1,8]]}
        ]}
    ]}`,
	)
	testing.expect(t, data_err == nil)
	options := mln_style.geo_json_options_default()
	defer mln_style.geo_json_options_destroy(&options)
	options.height_mode = .Absolute
	features, err := mln_style.source_features_make(data, &options)
	testing.expect(t, err == nil)
	projected := mln_style.source_features_into_world(features, &half_world)
	defer mln_style.source_features_destroy(&projected)
	heights := projected.heights.? or_else nil
	if !testing.expect_value(t, len(heights), 1) {
		return
	}
	testing.expectf(t, slice.equal(heights[0].meters[:], []f32{1, 2, 3, 1, 4, 5, 6, 4, 7, 8}), "%v", heights[0].meters)
}
