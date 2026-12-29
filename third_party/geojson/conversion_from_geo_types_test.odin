#+test
#+private file
package mln_third_party_geojson

import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

pos2 :: proc(x, y: f64) -> Position {
	return position_from_array2_f64({x, y})
}

// `[[x, y], ..]` as positions.
positions :: proc(coords: [][2]f64) -> []Position {
	ps := make([]Position, len(coords), context.temp_allocator)
	for c, i in coords {
		ps[i] = pos2(c[0], c[1])
	}
	return ps
}

// `[[[x, y], ..], ..]` as lines of positions.
lines :: proc(rings: [][][2]f64) -> [][]Position {
	ls := make([][]Position, len(rings), context.temp_allocator)
	for r, i in rings {
		ls[i] = positions(r)
	}
	return ls
}

// A `geo_types` line string of `coords` (`wkt!`'s rings and line strings).
line_string :: proc(coords: [][2]f64) -> geo_types.Line_String(f64) {
	return geo_types.line_string_from_iter(coords)
}

// `wkt!(POLYGON(..))`: `Polygon::new` of the first ring and the rest.
polygon :: proc(rings: [][][2]f64) -> geo_types.Polygon(f64) {
	interiors := make([dynamic]geo_types.Line_String(f64), 0, len(rings) - 1)
	for ring in rings[1:] {
		append(&interiors, line_string(ring))
	}
	return geo_types.polygon_make(line_string(rings[0]), interiors)
}

expect_geometry_value :: proc(t: ^testing.T, actual, expected: ^Geometry_Value, loc := #caller_location) -> bool {
	b := strings.builder_make(context.temp_allocator)
	geometry_value_format(&b, actual)
	strings.write_string(&b, " != ")
	geometry_value_format(&b, expected)
	return testing.expectf(t, geometry_value_equal(actual, expected), "%s", strings.to_string(b), loc = loc)
}

@(test)
port__conversion__from_geo_types__tests__geo_point_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test with f32 coordinates
	// dropped: the conversions take only `geo_types.Point(f64)`.

	// Test with f64 coordinates
	geo_point := geo_types.point_make(1.0, 2.0)
	geojson_point := geometry_value_from_point(geo_point)
	defer geometry_value_destroy(&geojson_point)
	expected := Geometry_Value(Geometry_Value_Point{coordinates = pos2(1.0, 2.0)})
	defer geometry_value_destroy(&expected)
	expect_geometry_value(t, &geojson_point, &expected)
}

@(test)
port__conversion__from_geo_types__tests__geo_multi_point_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geo_multi_point := geo_types.multi_point_from_dynamic([][2]f64{{1.0, 2.0}, {3.0, 4.0}})
	defer geo_types.multi_point_destroy(&geo_multi_point)
	geojson_multi_point := geometry_value_from_multi_point(&geo_multi_point)
	defer geometry_value_destroy(&geojson_multi_point)
	expected := geometry_value_make_multi_point(positions({{1.0, 2.0}, {3.0, 4.0}}))
	defer geometry_value_destroy(&expected)
	expect_geometry_value(t, &geojson_multi_point, &expected)
}

@(test)
port__conversion__from_geo_types__tests__geo_line_string_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geo_line_string := line_string({{1.0, 2.0}, {3.0, 4.0}})
	defer geo_types.line_string_destroy(&geo_line_string)
	geojson_line_string := geometry_value_from_line_string(&geo_line_string)
	defer geometry_value_destroy(&geojson_line_string)
	expected := geometry_value_make_line_string(positions({{1.0, 2.0}, {3.0, 4.0}}))
	defer geometry_value_destroy(&expected)
	expect_geometry_value(t, &geojson_line_string, &expected)
}

@(test)
port__conversion__from_geo_types__tests__geo_line_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geo_line := geo_types.Line(f64){[2]f64{1.0, 2.0}, [2]f64{3.0, 4.0}}
	geojson_line := geometry_value_from_line(&geo_line)
	defer geometry_value_destroy(&geojson_line)
	expected := geometry_value_make_line_string(positions({{1.0, 2.0}, {3.0, 4.0}}))
	defer geometry_value_destroy(&expected)
	expect_geometry_value(t, &geojson_line, &expected)
}

@(test)
port__conversion__from_geo_types__tests__geo_triangle_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	triangle := geo_types.triangle_make([2]f64{0.0, 0.0}, [2]f64{2.0, 0.0}, [2]f64{1.0, 1.0})
	geojson_polygon := geometry_value_from_triangle(&triangle)
	defer geometry_value_destroy(&geojson_polygon)
	// Triangle closes the ring by repeating the first vertex
	expected := geometry_value_make_polygon(lines({{{0.0, 0.0}, {2.0, 0.0}, {1.0, 1.0}, {0.0, 0.0}}}))
	defer geometry_value_destroy(&expected)
	expect_geometry_value(t, &geojson_polygon, &expected)
}

@(test)
port__conversion__from_geo_types__tests__geo_rect_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Same rect as geo_types::geometry::Rect::to_polygon doctest
	rect := geo_types.rect_make([2]f64{0., 0.}, [2]f64{1., 2.})
	geojson_polygon := geometry_value_from_rect(&rect)
	defer geometry_value_destroy(&geojson_polygon)
	expected := geometry_value_make_polygon(lines({{{1.0, 0.0}, {1.0, 2.0}, {0.0, 2.0}, {0.0, 0.0}, {1.0, 0.0}}}))
	defer geometry_value_destroy(&expected)
	expect_geometry_value(t, &geojson_polygon, &expected)
}

@(test)
port__conversion__from_geo_types__tests__geo_multi_line_string_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geo_multi_line_string := geo_types.Multi_Line_String(f64) {
		slice.clone_to_dynamic(
			[]geo_types.Line_String(f64){line_string({{1.0, 2.0}, {3.0, 4.0}}), line_string({{5.0, 6.0}, {7.0, 8.0}})},
		),
	}
	defer geo_types.multi_line_string_destroy(&geo_multi_line_string)
	geojson_multi_line_point := geometry_value_from_multi_line_string(&geo_multi_line_string)
	defer geometry_value_destroy(&geojson_multi_line_point)
	expected := geometry_value_make_multi_line_string(lines({{{1.0, 2.0}, {3.0, 4.0}}, {{5.0, 6.0}, {7.0, 8.0}}}))
	defer geometry_value_destroy(&expected)

	expect_geometry_value(t, &geojson_multi_line_point, &expected)
}

@(test)
port__conversion__from_geo_types__tests__geo_polygon_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Polygon with exterior ring and one interior hole
	geo_polygon := polygon(
		{
			{{0.0, 0.0}, {4.0, 0.0}, {4.0, 4.0}, {0.0, 4.0}, {0.0, 0.0}},
			{{1.0, 1.0}, {2.0, 1.0}, {2.0, 2.0}, {1.0, 2.0}, {1.0, 1.0}},
		},
	)
	defer geo_types.polygon_destroy(&geo_polygon)
	geojson_polygon := geometry_value_from_polygon(&geo_polygon)
	defer geometry_value_destroy(&geojson_polygon)
	expected := geometry_value_make_polygon(
		lines(
			{
				{{0.0, 0.0}, {4.0, 0.0}, {4.0, 4.0}, {0.0, 4.0}, {0.0, 0.0}},
				{{1.0, 1.0}, {2.0, 1.0}, {2.0, 2.0}, {1.0, 2.0}, {1.0, 1.0}},
			},
		),
	)
	defer geometry_value_destroy(&expected)
	expect_geometry_value(t, &geojson_polygon, &expected)
}

@(test)
port__conversion__from_geo_types__tests__geo_empty_polygon_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test that an empty polygon serializes to coordinates: [] instead of
	// coordinates: [[]]
	geo_polygon := geo_types.polygon_make(
		geo_types.Line_String(f64){make([dynamic][2]f64)},
		make([dynamic]geo_types.Line_String(f64)),
	)
	defer geo_types.polygon_destroy(&geo_polygon)
	geojson_polygon := geometry_value_from_polygon(&geo_polygon)
	defer geometry_value_destroy(&geojson_polygon)

	geometry := Geometry {
		value = geometry_value_clone(&geojson_polygon),
	}
	defer geometry_destroy(&geometry)
	b := strings.builder_make(context.temp_allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	geometry_to_json(&s, &geometry)
	json := strings.to_string(b)
	testing.expectf(
		t,
		strings.contains(json, `"coordinates":[]`),
		"Empty polygon should serialize to coordinates: [], got: %s",
		json,
	)
}

@(test)
port__conversion__from_geo_types__tests__geo_multi_polygon_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geo_multi_polygon := geo_types.Multi_Polygon(f64) {
		slice.clone_to_dynamic(
			[]geo_types.Polygon(f64) {
				polygon({{{0.0, 0.0}, {1.0, 0.0}, {1.0, 1.0}, {0.0, 0.0}}}),
				polygon({{{2.0, 2.0}, {3.0, 2.0}, {3.0, 3.0}, {2.0, 2.0}}}),
			},
		),
	}
	defer geo_types.multi_polygon_destroy(&geo_multi_polygon)
	geojson_multi_polygon := geometry_value_from_multi_polygon(&geo_multi_polygon)
	defer geometry_value_destroy(&geojson_multi_polygon)
	expected := geometry_value_make_multi_polygon(
		[][][]Position {
			lines({{{0.0, 0.0}, {1.0, 0.0}, {1.0, 1.0}, {0.0, 0.0}}}),
			lines({{{2.0, 2.0}, {3.0, 2.0}, {3.0, 3.0}, {2.0, 2.0}}}),
		},
	)
	defer geometry_value_destroy(&expected)
	expect_geometry_value(t, &geojson_multi_polygon, &expected)
}

@(test)
port__conversion__from_geo_types__tests__geo_geometry_collection_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geo_geometry_collection := geo_types.Geometry_Collection(f64) {
		geometries = slice.clone_to_dynamic(
			[]geo_types.Geometry(f64) {
				geo_types.multi_point_from_dynamic([][2]f64{{0.0, 0.0}, {1.0, 1.0}}),
				geo_types.Multi_Line_String(f64) {
					slice.clone_to_dynamic(
						[]geo_types.Line_String(f64) {
							line_string({{0.0, 0.0}, {1.0, 1.0}}),
							line_string({{2.0, 2.0}, {3.0, 3.0}}),
						},
					),
				},
				geo_types.Multi_Polygon(f64) {
					slice.clone_to_dynamic(
						[]geo_types.Polygon(f64){polygon({{{0.0, 0.0}, {1.0, 0.0}, {1.0, 1.0}, {0.0, 0.0}}})},
					),
				},
			},
		),
	}
	defer geo_types.geometry_collection_destroy(&geo_geometry_collection)
	geojson_geometry_collection := geometry_value_from_geometry_collection(&geo_geometry_collection)
	defer geometry_value_destroy(&geojson_geometry_collection)

	collection, ok := geojson_geometry_collection.(Geometry_Value_Geometry_Collection)
	if !ok {
		b := strings.builder_make(context.temp_allocator)
		geometry_value_format(&b, &geojson_geometry_collection)
		testing.expectf(t, false, "Not valid geometry %s", strings.to_string(b))
		return
	}
	geometries := collection.geometries

	testing.expect_value(t, geometry_value_type_name(&geometries[0].value), "MultiPoint")
	testing.expect_value(t, geometry_value_type_name(&geometries[1].value), "MultiLineString")
	testing.expect_value(t, geometry_value_type_name(&geometries[2].value), "MultiPolygon")
}

@(test)
port__conversion__from_geo_types__tests__test_from_geo_type_to_geojson :: proc(t: ^testing.T) {
	testkit.begin(t)
	point := geo_types.point_make(1.0, 2.0)
	geo_json: Geo_Json = Geometry {
		value = geometry_value_from_point(point),
	}
	defer geo_json_destroy(&geo_json)
	actual := to_value(t, &geo_json)
	defer serde_json.value_destroy(&actual)
	expected := serde_json.json_object({"coordinates", serde_json.json_array(f64(1.0), f64(2.0))}, {"type", "Point"})
	defer serde_json.value_destroy(&expected)
	testing.expect(t, serde_json.value_equal(actual, expected))
}

@(test)
port__conversion__from_geo_types__tests__test_from_iter_geo_type_to_geojson :: proc(t: ^testing.T) {
	testkit.begin(t)
	p1 := geo_types.point_make(1.0, 2.0)
	p2 := geo_types.point_make(3.0, 4.0)
	points := [?]geo_types.Point(f64){p1, p2}

	// Each point as a `Geometry`, collected into a GeometryCollection.
	actual := geo_json_from_iter(point_geometries(points[:]))
	defer geo_json_destroy(&actual)
	actual2 := geo_json_from_iter(point_geometries(points[:]))
	defer geo_json_destroy(&actual2)
	testing.expect(t, geo_json_equal(&actual, &actual2))

	expected := serde_json.json_object(
		{"type", "GeometryCollection"},
		{
			"geometries",
			serde_json.json_array(
				serde_json.json_object({"coordinates", serde_json.json_array(f64(1.0), f64(2.0))}, {"type", "Point"}),
				serde_json.json_object({"coordinates", serde_json.json_array(f64(3.0), f64(4.0))}, {"type", "Point"}),
			),
		},
	)
	defer serde_json.value_destroy(&expected)
	actual_value := to_value(t, &actual)
	defer serde_json.value_destroy(&actual_value)
	testing.expect(t, serde_json.value_equal(actual_value, expected))
}

// Each point as a `Geometry`.
point_geometries :: proc(points: []geo_types.Point(f64)) -> []Geometry {
	geometries := make([]Geometry, len(points), context.temp_allocator)
	for p, i in points {
		geometries[i] = Geometry {
			value = geometry_value_from_point(p),
		}
	}
	return geometries
}

// `geo_json` as a `Value`: its compact text read back.
to_value :: proc(t: ^testing.T, geo_json: ^Geo_Json) -> serde_json.Value {
	b := strings.builder_make(context.temp_allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	geo_json_to_json(&s, geo_json)
	value, err := serde_json.from_str(strings.to_string(b))
	testing.expect_value(t, err, nil)
	return value
}
