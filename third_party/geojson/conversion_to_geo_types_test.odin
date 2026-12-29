#+test
#+private file
package mln_third_party_geojson

// Tests of both conversions, also against the golden testdata/conversions.tsv,
// whose values and texts the `geojson` crate, the oracle, wrote.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

pos2 :: proc(x, y: f64) -> Position {
	return position_from_array2_f64({x, y})
}

positions :: proc(coords: [][2]f64) -> []Position {
	ps := make([]Position, len(coords), context.temp_allocator)
	for c, i in coords {
		ps[i] = pos2(c[0], c[1])
	}
	return ps
}

lines :: proc(rings: [][][2]f64) -> [][]Position {
	ls := make([][]Position, len(rings), context.temp_allocator)
	for r, i in rings {
		ls[i] = positions(r)
	}
	return ls
}

// The coordinate `i` of `ls`; one that isn't there fails the test.
coord_at :: proc(t: ^testing.T, ls: ^geo_types.Line_String(f64), i: int, loc := #caller_location) -> [2]f64 {
	if !testing.expectf(
		t,
		i < len(ls.coords),
		"index %d out of bounds of %d coordinates",
		i,
		len(ls.coords),
		loc = loc,
	) {
		return {}
	}
	return ls.coords[i]
}

expect_coord :: proc(t: ^testing.T, actual, expected: [2]f64, loc := #caller_location) {
	testing.expectf(t, actual == expected, "%v != %v", actual, expected, loc = loc)
}

// The conversion to a `geo_types.Geometry(f64)`, which must be a `T`. Returns
// `ok = false` after failing the test, with nothing left to free.
convert_to :: proc(
	t: ^testing.T,
	$T: typeid,
	value: ^Geometry_Value,
	loc := #caller_location,
) -> (
	converted: T,
	ok: bool,
) {
	geometry, err := geometry_try_from_geometry_value(value)
	if !testing.expect_value(t, err, nil, loc = loc) {
		return
	}
	converted, ok = geometry.(T)
	if !testing.expectf(t, ok, "converted to %v", geometry, loc = loc) {
		geo_types.geometry_destroy(&geometry)
	}
	return
}

@(test)
port__conversion__to_geo_types__tests__geojson_point_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_point := Geometry_Value(Geometry_Value_Point{coordinates = pos2(100.0, 0.2)})
	defer geometry_value_destroy(&geojson_point)
	geo_point, ok := convert_to(t, geo_types.Point(f64), &geojson_point)
	if !ok {
		return
	}

	testing.expect(t, geo_types.point_equal(geo_point, geo_types.point_make(100.0, 0.2)))
}

@(test)
port__conversion__to_geo_types__tests__geojson_multi_point_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_multi_point := geometry_value_make_multi_point(positions({{100.0, 0.2}, {101.0, 1.0}}))
	defer geometry_value_destroy(&geojson_multi_point)
	geo_multi_point, ok := convert_to(t, geo_types.Multi_Point(f64), &geojson_multi_point)
	if !ok {
		return
	}
	defer geo_types.multi_point_destroy(&geo_multi_point)

	if !testing.expect_value(t, len(geo_multi_point.points), 2) {
		return
	}
	testing.expect(t, geo_types.point_equal(geo_multi_point.points[0], geo_types.point_make(100.0, 0.2)))
	testing.expect(t, geo_types.point_equal(geo_multi_point.points[1], geo_types.point_make(101.0, 1.0)))
}

@(test)
port__conversion__to_geo_types__tests__geojson_line_string_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_line_string := geometry_value_make_line_string(positions({{100.0, 0.2}, {101.0, 1.0}}))
	defer geometry_value_destroy(&geojson_line_string)
	geo_line_string, ok := convert_to(t, geo_types.Line_String(f64), &geojson_line_string)
	if !ok {
		return
	}
	defer geo_types.line_string_destroy(&geo_line_string)

	expect_coord(t, coord_at(t, &geo_line_string, 0), {100.0, 0.2})
	expect_coord(t, coord_at(t, &geo_line_string, 1), {101.0, 1.0})
}

@(test)
port__conversion__to_geo_types__tests__geojson_multi_line_string_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_multi_line_string := geometry_value_make_multi_line_string(
		lines({{{100.0, 0.2}, {101.0, 1.0}}, {{101.0, 1.0}, {102.0, 0.8}}}),
	)
	defer geometry_value_destroy(&geojson_multi_line_string)
	geo_multi_line_string, ok := convert_to(t, geo_types.Multi_Line_String(f64), &geojson_multi_line_string)
	if !ok {
		return
	}
	defer geo_types.multi_line_string_destroy(&geo_multi_line_string)
	if !testing.expect_value(t, len(geo_multi_line_string.lines), 2) {
		return
	}

	geo_line_string1 := &geo_multi_line_string.lines[0]
	expect_coord(t, coord_at(t, geo_line_string1, 0), {100.0, 0.2})
	expect_coord(t, coord_at(t, geo_line_string1, 1), {101.0, 1.0})

	geo_line_string2 := &geo_multi_line_string.lines[1]
	expect_coord(t, coord_at(t, geo_line_string2, 0), {101.0, 1.0})
	expect_coord(t, coord_at(t, geo_line_string2, 1), {102.0, 0.8})
}

@(test)
port__conversion__to_geo_types__tests__geojson_polygon_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_polygon := geometry_value_make_polygon(
		lines(
			{
				{{100.0, 0.0}, {101.0, 1.0}, {101.0, 1.0}, {100.0, 0.0}},
				{{104.0, 0.2}, {100.9, 0.2}, {100.9, 0.7}, {104.0, 0.2}},
			},
		),
	)
	defer geometry_value_destroy(&geojson_polygon)
	geo_polygon, ok := convert_to(t, geo_types.Polygon(f64), &geojson_polygon)
	if !ok {
		return
	}
	defer geo_types.polygon_destroy(&geo_polygon)

	exterior := &geo_polygon.exterior
	expect_coord(t, coord_at(t, exterior, 0), {100.0, 0.0})
	expect_coord(t, coord_at(t, exterior, 1), {101.0, 1.0})
	expect_coord(t, coord_at(t, exterior, 2), {101.0, 1.0})
	expect_coord(t, coord_at(t, exterior, 3), {100.0, 0.0})

	if !testing.expect_value(t, len(geo_polygon.interiors), 1) {
		return
	}
	interior := &geo_polygon.interiors[0]
	expect_coord(t, coord_at(t, interior, 0), {104.0, 0.2})
	expect_coord(t, coord_at(t, interior, 1), {100.9, 0.2})
	expect_coord(t, coord_at(t, interior, 2), {100.9, 0.7})
	expect_coord(t, coord_at(t, interior, 3), {104.0, 0.2})
}

@(test)
port__conversion__to_geo_types__tests__geojson_empty_polygon_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_polygon := geometry_value_make_polygon(nil)
	defer geometry_value_destroy(&geojson_polygon)
	geo_polygon, ok := convert_to(t, geo_types.Polygon(f64), &geojson_polygon)
	if !ok {
		return
	}
	defer geo_types.polygon_destroy(&geo_polygon)

	testing.expect(t, len(geo_polygon.exterior.coords) == 0)
}

@(test)
port__conversion__to_geo_types__tests__geojson_polygon_without_interiors_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_polygon := geometry_value_make_polygon(lines({{{100.0, 0.0}, {101.0, 1.0}, {101.0, 1.0}, {100.0, 0.0}}}))
	defer geometry_value_destroy(&geojson_polygon)
	geo_polygon, ok := convert_to(t, geo_types.Polygon(f64), &geojson_polygon)
	if !ok {
		return
	}
	defer geo_types.polygon_destroy(&geo_polygon)

	exterior := &geo_polygon.exterior
	expect_coord(t, coord_at(t, exterior, 0), {100.0, 0.0})
	expect_coord(t, coord_at(t, exterior, 1), {101.0, 1.0})
	expect_coord(t, coord_at(t, exterior, 2), {101.0, 1.0})
	expect_coord(t, coord_at(t, exterior, 3), {100.0, 0.0})

	testing.expect_value(t, len(geo_polygon.interiors), 0)
}

@(test)
port__conversion__to_geo_types__tests__geojson_multi_polygon_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_multi_polygon := geometry_value_make_multi_polygon(
		[][][]Position {
			lines({{{100.0, 0.0}, {101.0, 1.0}, {101.0, 1.0}, {100.0, 0.0}}}),
			lines({{{104.0, 0.2}, {100.9, 0.2}, {100.9, 0.7}, {104.0, 0.2}}}),
		},
	)
	defer geometry_value_destroy(&geojson_multi_polygon)
	geo_multi_polygon, ok := convert_to(t, geo_types.Multi_Polygon(f64), &geojson_multi_polygon)
	if !ok {
		return
	}
	defer geo_types.multi_polygon_destroy(&geo_multi_polygon)
	if !testing.expect_value(t, len(geo_multi_polygon.polygons), 2) {
		return
	}

	exterior1 := &geo_multi_polygon.polygons[0].exterior
	expect_coord(t, coord_at(t, exterior1, 0), {100.0, 0.0})
	expect_coord(t, coord_at(t, exterior1, 1), {101.0, 1.0})
	expect_coord(t, coord_at(t, exterior1, 2), {101.0, 1.0})
	expect_coord(t, coord_at(t, exterior1, 3), {100.0, 0.0})

	exterior2 := &geo_multi_polygon.polygons[1].exterior
	expect_coord(t, coord_at(t, exterior2, 0), {104.0, 0.2})
	expect_coord(t, coord_at(t, exterior2, 1), {100.9, 0.2})
	expect_coord(t, coord_at(t, exterior2, 2), {100.9, 0.7})
	expect_coord(t, coord_at(t, exterior2, 3), {104.0, 0.2})
}

@(test)
port__conversion__to_geo_types__tests__geojson_geometry_collection_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_multi_point := geometry_value_make_multi_point(positions({{100.0, 0.0}, {100.0, 1.0}}))
	geojson_multi_line_string := geometry_value_make_multi_line_string(
		lines({{{100.0, 0.0}, {100.0, 1.0}}, {{100.0, 1.0}, {101.0, 1.0}}}),
	)
	geojson_multi_polygon := geometry_value_make_multi_polygon(
		[][][]Position {
			lines({{{101.0, 1.0}, {102.0, 0.0}, {101.0, 0.0}, {101.0, 1.0}}}),
			lines({{{100.0, 0.0}, {101.0, 0.0}, {101.0, 1.0}, {100.0, 0.0}}}),
		},
	)

	geojson_geometry_collection := geometry_value_make_collection(
		[]Geometry {
			{value = geojson_multi_point},
			{value = geojson_multi_line_string},
			{value = geojson_multi_polygon},
		},
	)
	defer geometry_value_destroy(&geojson_geometry_collection)

	geo_geometry_collection, ok := convert_to(t, geo_types.Geometry_Collection(f64), &geojson_geometry_collection)
	if !ok {
		return
	}
	defer geo_types.geometry_collection_destroy(&geo_geometry_collection)

	testing.expect_value(t, len(geo_geometry_collection.geometries), 3)
}

@(test)
port__conversion__to_geo_types__tests__geojson_geometry_conversion :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_geometry := Geometry {
		value = Geometry_Value_Point{coordinates = pos2(100.0, 0.2)},
	}
	defer geometry_destroy(&geojson_geometry)
	geo_geometry, err := geometry_try_from_geometry(&geojson_geometry)
	if !testing.expectf(t, err == nil, "Should be able to convert to geo_types::Geometry") {
		return
	}
	defer geo_types.geometry_destroy(&geo_geometry)
	geo_point, ok := geo_geometry.(geo_types.Point(f64))
	if !testing.expectf(t, ok, "this should be a point") {
		return
	}
	testing.expect(t, geo_types.point_equal(geo_point, geo_types.point_make(100.0, 0.2)))
}

@(test)
port__conversion__to_geo_types__tests__geojson_mismatch_geometry_conversion_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_line_string := geometry_value_make_line_string(positions({{100.0, 0.2}, {101.0, 1.0}}))
	defer geometry_value_destroy(&geojson_line_string)
	error := mismatch_geom_err("Point", &geojson_line_string)
	b := strings.builder_make(context.temp_allocator)
	error_format(&b, error)
	testing.expect_value(t, strings.to_string(b), "Expected type: `Point`, but found `LineString`")
}

@(test)
port__conversion__to_geo_types__tests__feature_collection_with_geom_collection :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_value := serde_json.json_object(
		{"type", "FeatureCollection"},
		{
			"features",
			serde_json.json_array(
				serde_json.json_object(
					{"type", "Feature"},
					{
						"geometry",
						serde_json.json_object(
							{"type", "GeometryCollection"},
							{
								"geometries",
								serde_json.json_array(
									serde_json.json_object(
										{"type", "Polygon"},
										{
											"coordinates",
											serde_json.json_array(
												serde_json.json_array(
													serde_json.json_array(f64(1.0), f64(1.0)),
													serde_json.json_array(f64(2.0), f64(2.0)),
													serde_json.json_array(f64(3.0), f64(1.0)),
													serde_json.json_array(f64(1.0), f64(1.0)),
												),
											),
										},
									),
								),
							},
						),
					},
					{"properties", serde_json.json_object()},
				),
			),
		},
	)
	geojson_str := serde_json.to_string(geojson_value, context.temp_allocator)
	serde_json.value_destroy(&geojson_value)
	geojson, parse_err := geo_json_from_str(geojson_str)
	if !testing.expect_value(t, parse_err, nil) {
		return
	}
	geojson_feature_collection, fc_err := feature_collection_try_from_geo_json(geojson)
	if !testing.expect_value(t, fc_err, nil) {
		return
	}
	defer feature_collection_destroy(&geojson_feature_collection)
	if !testing.expect(t, len(geojson_feature_collection.features) > 0) {
		return
	}
	feature := geojson_feature_collection.features[0]
	ordered_remove(&geojson_feature_collection.features, 0)

	geo_geom, err := geometry_try_from_feature(feature)
	if !testing.expect_value(t, err, nil) {
		return
	}
	defer geo_types.geometry_destroy(&geo_geom)

	expected: geo_types.Geometry(f64) = geo_types.Geometry_Collection(f64) {
		geometries = slice_of_geometry(
			geo_types.polygon_make(
				geo_types.Line_String(f64) {
					slice.clone_to_dynamic([][2]f64{{1.0, 1.0}, {2.0, 2.0}, {3.0, 1.0}, {1.0, 1.0}}),
				},
				make([dynamic]geo_types.Line_String(f64)),
			),
		),
	}
	defer geo_types.geometry_destroy(&expected)
	testing.expect(t, geo_types.geometry_equal(&geo_geom, &expected))
}

// `vec![geometry]`.
slice_of_geometry :: proc(geometry: geo_types.Geometry(f64)) -> [dynamic]geo_types.Geometry(f64) {
	v := make([dynamic]geo_types.Geometry(f64), 0, 1)
	append(&v, geometry)
	return v
}

@(test)
port__conversion__to_geo_types__tests__borrowed_value_conversions_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	borrowed_value_conversions_test(t)
}

borrowed_value_conversions_test :: proc(t: ^testing.T) -> (ok: bool) {
	geojson_point := Geometry_Value(Geometry_Value_Point{coordinates = pos2(100.0, 0.2)})
	defer geometry_value_destroy(&geojson_point)
	_ = convert_to(t, geo_types.Point(f64), &geojson_point) or_return

	geojson_multi_point := geometry_value_make_multi_point(positions({{100.0, 0.2}, {101.0, 1.0}}))
	multi_point := convert_to(t, geo_types.Multi_Point(f64), &geojson_multi_point) or_return
	geo_types.multi_point_destroy(&multi_point)

	geojson_line_string := geometry_value_make_line_string(positions({{100.0, 0.2}, {101.0, 1.0}}))
	defer geometry_value_destroy(&geojson_line_string)
	line_string := convert_to(t, geo_types.Line_String(f64), &geojson_line_string) or_return
	geo_types.line_string_destroy(&line_string)

	geojson_multi_line_string := geometry_value_make_multi_line_string(
		lines({{{100.0, 0.2}, {101.0, 1.0}}, {{101.0, 1.0}, {102.0, 0.8}}}),
	)
	multi_line_string := convert_to(t, geo_types.Multi_Line_String(f64), &geojson_multi_line_string) or_return
	geo_types.multi_line_string_destroy(&multi_line_string)

	geojson_polygon := geometry_value_make_polygon(
		lines(
			{
				{{100.0, 0.2}, {101.0, 1.0}, {102.0, 0.8}, {100.0, 0.2}},
				{{104.0, 0.2}, {100.0, 0.2}, {101.0, 1.0}, {104.0, 0.2}},
			},
		),
	)
	defer geometry_value_destroy(&geojson_polygon)
	polygon := convert_to(t, geo_types.Polygon(f64), &geojson_polygon) or_return
	geo_types.polygon_destroy(&polygon)

	geojson_multi_polygon := geometry_value_make_multi_polygon(
		[][][]Position {
			lines({{{100.0, 0.2}, {101.0, 1.0}, {102.0, 0.8}, {100.0, 0.2}}}),
			lines({{{104.0, 0.2}, {102.0, 0.8}, {101.0, 1.0}, {104.0, 0.2}}}),
		},
	)
	multi_polygon := convert_to(t, geo_types.Multi_Polygon(f64), &geojson_multi_polygon) or_return
	geo_types.multi_polygon_destroy(&multi_polygon)

	// The collection takes the multi point, multi line string and multi
	// polygon.
	geojson_geometry_collection := geometry_value_make_collection(
		[]Geometry {
			{value = geojson_multi_point},
			{value = geojson_multi_line_string},
			{value = geojson_multi_polygon},
		},
	)
	defer geometry_value_destroy(&geojson_geometry_collection)
	geometry_collection := convert_to(t, geo_types.Geometry_Collection(f64), &geojson_geometry_collection) or_return
	geo_types.geometry_collection_destroy(&geometry_collection)

	return true
}

// ---------------------------------------------------------------------------
// Differential tests against geojson 1.0.0 (testdata/README.md).

// At most this many mismatches are logged per test.
MAX_REPORTED :: 20

read_golden :: proc(t: ^testing.T) -> []u8 {
	path := testkit.package_file("testdata/conversions.tsv")
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil
	}
	return data
}

fnv :: proc(bytes_: string) -> u64 {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for i in 0 ..< len(bytes_) {
		h ~= u64(bytes_[i])
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

escape :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in s {
		switch c {
		case '\\':
			strings.write_string(&b, `\\`)
		case '\t':
			strings.write_string(&b, `\t`)
		case '\n':
			strings.write_string(&b, `\n`)
		case '\r':
			strings.write_string(&b, `\r`)
		case:
			strings.write_rune(&b, c)
		}
	}
	return strings.to_string(b)
}

unescape :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(s); i += 1 {
		if s[i] != '\\' || i + 1 == len(s) {
			strings.write_byte(&b, s[i])
			continue
		}
		i += 1
		switch s[i] {
		case 't':
			strings.write_byte(&b, '\t')
		case 'n':
			strings.write_byte(&b, '\n')
		case 'r':
			strings.write_byte(&b, '\r')
		case:
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

// The dumps (the oracle's `geo_dump` and `gj_dump`): every `f64` as its bit
// pattern in 16 hex digits.
write_hex :: proc(b: ^strings.Builder, x: f64) {
	fmt.sbprintf(b, "%016x", transmute(u64)x)
}

geo_write_coord :: proc(b: ^strings.Builder, c_: [2]f64) {
	write_hex(b, c_.x)
	strings.write_byte(b, ' ')
	write_hex(b, c_.y)
}

geo_write_coords :: proc(b: ^strings.Builder, coords: [][2]f64) {
	strings.write_byte(b, '(')
	for c, i in coords {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		geo_write_coord(b, c)
	}
	strings.write_byte(b, ')')
}

geo_write_polygon :: proc(b: ^strings.Builder, p: ^geo_types.Polygon(f64)) {
	strings.write_byte(b, '(')
	geo_write_coords(b, p.exterior.coords[:])
	for ring in p.interiors {
		strings.write_byte(b, ',')
		geo_write_coords(b, ring.coords[:])
	}
	strings.write_byte(b, ')')
}

geo_dump :: proc(b: ^strings.Builder, g: ^geo_types.Geometry(f64)) {
	switch &x in g {
	case geo_types.Point(f64):
		strings.write_string(b, "Point(")
		geo_write_coord(b, x.coord)
		strings.write_byte(b, ')')
	case geo_types.Line(f64):
		strings.write_string(b, "Line")
		geo_write_coords(b, [][2]f64{x.start, x.end})
	case geo_types.Line_String(f64):
		strings.write_string(b, "LineString")
		geo_write_coords(b, x.coords[:])
	case geo_types.Polygon(f64):
		strings.write_string(b, "Polygon")
		geo_write_polygon(b, &x)
	case geo_types.Multi_Point(f64):
		strings.write_string(b, "MultiPoint(")
		for p, i in x.points {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			geo_write_coord(b, p.coord)
		}
		strings.write_byte(b, ')')
	case geo_types.Multi_Line_String(f64):
		strings.write_string(b, "MultiLineString(")
		for ls, i in x.lines {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			geo_write_coords(b, ls.coords[:])
		}
		strings.write_byte(b, ')')
	case geo_types.Multi_Polygon(f64):
		strings.write_string(b, "MultiPolygon(")
		for &p, i in x.polygons {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			geo_write_polygon(b, &p)
		}
		strings.write_byte(b, ')')
	case geo_types.Geometry_Collection(f64):
		strings.write_string(b, "GeometryCollection(")
		for &member, i in x.geometries {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			geo_dump(b, &member)
		}
		strings.write_byte(b, ')')
	case geo_types.Rect(f64):
		strings.write_string(b, "Rect")
		geo_write_coords(b, [][2]f64{x.min, x.max})
	case geo_types.Triangle(f64):
		strings.write_string(b, "Triangle")
		geo_write_coords(b, [][2]f64{x.v1, x.v2, x.v3})
	}
}

gj_write_position :: proc(b: ^strings.Builder, p: []f64) {
	strings.write_byte(b, '[')
	for x, i in p {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		write_hex(b, x)
	}
	strings.write_byte(b, ']')
}

gj_write_positions :: proc(b: ^strings.Builder, ps: []Position) {
	strings.write_byte(b, '(')
	for &p, i in ps {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		gj_write_position(b, position_as_slice(&p))
	}
	strings.write_byte(b, ')')
}

gj_write_lines :: proc(b: ^strings.Builder, ls: []Line_String_Type) {
	strings.write_byte(b, '(')
	for l, i in ls {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		gj_write_positions(b, l[:])
	}
	strings.write_byte(b, ')')
}

gj_dump :: proc(b: ^strings.Builder, v: ^Geometry_Value) {
	switch &x in v {
	case Geometry_Value_Point:
		strings.write_string(b, "Point")
		gj_write_position(b, position_as_slice(&x.coordinates))
	case Geometry_Value_Multi_Point:
		strings.write_string(b, "MultiPoint")
		gj_write_positions(b, x.coordinates[:])
	case Geometry_Value_Line_String:
		strings.write_string(b, "LineString")
		gj_write_positions(b, x.coordinates[:])
	case Geometry_Value_Multi_Line_String:
		strings.write_string(b, "MultiLineString")
		gj_write_lines(b, x.coordinates[:])
	case Geometry_Value_Polygon:
		strings.write_string(b, "Polygon")
		gj_write_lines(b, x.coordinates[:])
	case Geometry_Value_Multi_Polygon:
		strings.write_string(b, "MultiPolygon(")
		for p, i in x.coordinates {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			gj_write_lines(b, p[:])
		}
		strings.write_byte(b, ')')
	case Geometry_Value_Geometry_Collection:
		strings.write_string(b, "GeometryCollection(")
		for &g, i in x.geometries {
			if i > 0 {
				strings.write_byte(b, ',')
			}
			gj_dump(b, &g.value)
			if g.bbox != nil {
				strings.write_string(b, "+bbox")
			}
			if g.foreign_members != nil {
				strings.write_string(b, "+foreign")
			}
		}
		strings.write_byte(b, ')')
	}
}

geo_dump_string :: proc(g: ^geo_types.Geometry(f64)) -> string {
	b := strings.builder_make(context.temp_allocator)
	geo_dump(&b, g)
	return strings.to_string(b)
}

gj_dump_string :: proc(v: ^Geometry_Value) -> string {
	b := strings.builder_make(context.temp_allocator)
	gj_dump(&b, v)
	return strings.to_string(b)
}

hashed :: proc(s: string) -> string {
	return fmt.tprintf("%d:%016x", len(s), fnv(s))
}

// The oracle's outcome of one geometry, as `<to>\t<back>`: `ok`, the dump of
// `geometry_try_from_geometry` and of `geometry_value_from_geometry` of that
// (or their lengths and hashes); `panic\t<len>\t<message>` where the oracle
// ended on a position of `len` numbers, which must be
// `Error_Position_Too_Short` here (the message is the oracle's and is not
// compared).
geometry_outcome :: proc(geometry: ^Geometry, want: string, short: bool) -> string {
	geo, err := geometry_try_from_geometry(geometry)
	defer geo_types.geometry_destroy(&geo)
	if err != nil {
		too_short, ok := err.(Error_Position_Too_Short)
		if !ok {
			b := strings.builder_make(context.temp_allocator)
			error_format(&b, err)
			return fmt.tprintf("err\t%s\t-", escape(strings.to_string(b)))
		}
		// The oracle's message: echo the golden's when the length agrees.
		message := ""
		if f := strings.split_n(want, "\t", 4, context.temp_allocator); len(f) == 4 {
			message = f[2]
		}
		return fmt.tprintf("panic\t%d\t%s\t-", int(too_short), message)
	}
	back := geometry_value_from_geometry(&geo)
	defer geometry_value_destroy(&back)
	to, back_dump := geo_dump_string(&geo), gj_dump_string(&back)
	if short {
		return fmt.tprintf("ok\t%s\t%s", hashed(to), hashed(back_dump))
	}
	return fmt.tprintf("ok\t%s\t%s", to, back_dump)
}

// The geometries of `gj` in order: the geometry, the feature's, or each
// feature's that has one.
geometries_of :: proc(gj: ^Geo_Json) -> []^Geometry {
	gs := make([dynamic]^Geometry, context.temp_allocator)
	switch &x in gj {
	case Geometry:
		append(&gs, &x)
	case Feature:
		if g, ok := &x.geometry.?; ok {
			append(&gs, g)
		}
	case Feature_Collection:
		for &f in x.features {
			if g, ok := &f.geometry.?; ok {
				append(&gs, g)
			}
		}
	}
	return gs[:]
}

// A parser of the oracle's `geo_dump`, building the geometry it describes
// field by field (no constructor runs).
Geo_Parser :: struct {
	s: string,
	i: int,
}

parser_eat :: proc(p: ^Geo_Parser, c_: u8) -> bool {
	if p.i < len(p.s) && p.s[p.i] == c_ {
		p.i += 1
		return true
	}
	return false
}

parse_hex :: proc(p: ^Geo_Parser) -> (x: f64, ok: bool) {
	if p.i + 16 > len(p.s) {
		return
	}
	bits := strconv.parse_u64_of_base(p.s[p.i:p.i + 16], 16) or_return
	p.i += 16
	return transmute(f64)bits, true
}

parse_coord :: proc(p: ^Geo_Parser) -> (c_: [2]f64, ok: bool) {
	c_.x = parse_hex(p) or_return
	parser_eat(p, ' ') or_return
	c_.y = parse_hex(p) or_return
	return c_, true
}

parse_coords :: proc(p: ^Geo_Parser) -> (coords: [dynamic][2]f64, ok: bool) {
	parser_eat(p, '(') or_return
	coords = make([dynamic][2]f64)
	if parser_eat(p, ')') {
		return coords, true
	}
	for {
		c, c_ok := parse_coord(p)
		if !c_ok {
			delete(coords)
			return nil, false
		}
		append(&coords, c)
		if parser_eat(p, ')') {
			return coords, true
		}
		if !parser_eat(p, ',') {
			delete(coords)
			return nil, false
		}
	}
}

parse_polygon :: proc(p: ^Geo_Parser) -> (polygon: geo_types.Polygon(f64), ok: bool) {
	parser_eat(p, '(') or_return
	exterior := parse_coords(p) or_return
	polygon.exterior = geo_types.Line_String(f64){exterior}
	polygon.interiors = make([dynamic]geo_types.Line_String(f64))
	for parser_eat(p, ',') {
		ring, ring_ok := parse_coords(p)
		if !ring_ok {
			geo_types.polygon_destroy(&polygon)
			return {}, false
		}
		append(&polygon.interiors, geo_types.Line_String(f64){ring})
	}
	if !parser_eat(p, ')') {
		geo_types.polygon_destroy(&polygon)
		return {}, false
	}
	return polygon, true
}

// `(item,item,..)` of `parse_item`, into `out`.
parse_list :: proc(p: ^Geo_Parser, out: ^[dynamic]$T, parse_item: proc(p: ^Geo_Parser) -> (T, bool)) -> bool {
	parser_eat(p, '(') or_return
	if parser_eat(p, ')') {
		return true
	}
	for {
		item := parse_item(p) or_return
		append(out, item)
		if parser_eat(p, ')') {
			return true
		}
		parser_eat(p, ',') or_return
	}
}

parse_line_string :: proc(p: ^Geo_Parser) -> (ls: geo_types.Line_String(f64), ok: bool) {
	coords := parse_coords(p) or_return
	return geo_types.Line_String(f64){coords}, true
}

parse_point :: proc(p: ^Geo_Parser) -> (point: geo_types.Point(f64), ok: bool) {
	c := parse_coord(p) or_return
	return geo_types.Point(f64){c}, true
}

// One geometry; on failure what was built is leaked (the test has failed).
parse_geometry :: proc(p: ^Geo_Parser) -> (g: geo_types.Geometry(f64), ok: bool) {
	start := p.i
	for p.i < len(p.s) && (p.s[p.i] >= 'A' && p.s[p.i] <= 'Z' || p.s[p.i] >= 'a' && p.s[p.i] <= 'z') {
		p.i += 1
	}
	switch p.s[start:p.i] {
	case "Point":
		parser_eat(p, '(') or_return
		point := parse_point(p) or_return
		parser_eat(p, ')') or_return
		return point, true
	case "Line":
		coords := parse_coords(p) or_return
		defer delete(coords)
		if len(coords) != 2 {
			return
		}
		return geo_types.Line(f64){start = coords[0], end = coords[1]}, true
	case "LineString":
		return parse_line_string(p)
	case "Polygon":
		return parse_polygon(p)
	case "MultiPoint":
		mp := geo_types.Multi_Point(f64){make([dynamic]geo_types.Point(f64))}
		parse_list(p, &mp.points, parse_point) or_return
		return mp, true
	case "MultiLineString":
		mls := geo_types.Multi_Line_String(f64){make([dynamic]geo_types.Line_String(f64))}
		parse_list(p, &mls.lines, parse_line_string) or_return
		return mls, true
	case "MultiPolygon":
		mp := geo_types.Multi_Polygon(f64){make([dynamic]geo_types.Polygon(f64))}
		parse_list(p, &mp.polygons, parse_polygon) or_return
		return mp, true
	case "GeometryCollection":
		gc := geo_types.Geometry_Collection(f64){make([dynamic]geo_types.Geometry(f64))}
		parse_list(p, &gc.geometries, parse_geometry) or_return
		return gc, true
	case "Rect":
		coords := parse_coords(p) or_return
		defer delete(coords)
		if len(coords) != 2 {
			return
		}
		return geo_types.Rect(f64){min = coords[0], max = coords[1]}, true
	case "Triangle":
		coords := parse_coords(p) or_return
		defer delete(coords)
		if len(coords) != 3 {
			return
		}
		return geo_types.Triangle(f64){coords[0], coords[1], coords[2]}, true
	}
	return
}

// Every generated `geo_types` geometry of the golden (`from` rows: Rect,
// Triangle and Line among them, which no GeoJSON converts to) converts to
// the `Geometry_Value` geojson 1.0.0 makes of it, bit for bit.
@(test)
port__conversion__geo_types_cases_convert :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_golden(t)
	defer delete(data)
	text := string(data)
	rows, failed := 0, 0
	for line in strings.split_lines_iterator(&text) {
		if !strings.has_prefix(line, "from\t") {
			continue
		}
		f := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(f) == 4, "malformed golden line: %s", line) {
			return
		}
		rows += 1
		p := Geo_Parser {
			s = f[2],
		}
		input, ok := parse_geometry(&p)
		if !testing.expectf(t, ok && p.i == len(p.s), "%s: unreadable input %s", f[1], f[2]) {
			continue
		}
		testing.expectf(t, geo_dump_string(&input) == f[2], "%s: the input does not dump as it reads", f[1])
		value := geometry_value_from_geometry(&input)
		got := gj_dump_string(&value)
		geometry_value_destroy(&value)
		geo_types.geometry_destroy(&input)
		if got != f[3] {
			failed += 1
			if failed <= MAX_REPORTED {
				testing.expectf(t, false, "%s:\n got: %s\nwant: %s", f[1], got, f[3])
			}
		}
		free_all(context.temp_allocator)
	}
	testing.expectf(t, failed == 0, "%d of %d rows differ", failed, rows)
	testing.expect(t, rows >= 30)
}

// Every generated GeoJSON input of the golden (`case` rows, with the inputs of
// testdata/cases.tsv that read as GeoJSON) converts each of its geometries to
// the `geo_types` geometry the oracle makes, and that back to the same
// `Geometry_Value`, bit for bit; a position the oracle ended on is
// `Error_Position_Too_Short`.
@(test)
port__conversion__geojson_cases_convert :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_golden(t)
	defer delete(data)
	text := string(data)
	cases, rows, failed := 0, 0, 0
	name: string
	geo_json: Geo_Json
	geometries: []^Geometry
	defer geo_json_destroy(&geo_json)
	for line in strings.split_lines_iterator(&text) {
		switch {
		case strings.has_prefix(line, "case\t"):
			geo_json_destroy(&geo_json)
			free_all(context.temp_allocator)
			f := strings.split_n(line, "\t", 3, context.temp_allocator)
			if !testing.expectf(t, len(f) == 3, "malformed golden line: %s", line) {
				return
			}
			cases += 1
			name = f[1]
			err: Error
			geo_json, err = geo_json_from_str(unescape(f[2]))
			geometries = nil
			if !testing.expectf(t, err == nil, "%s: does not read as GeoJSON", name) {
				continue
			}
			geometries = geometries_of(&geo_json)
		case strings.has_prefix(line, "geometry\t"):
			f := strings.split_n(line, "\t", 3, context.temp_allocator)
			if !testing.expectf(t, len(f) == 3, "malformed golden line: %s", line) {
				return
			}
			rows += 1
			index, index_ok := strconv.parse_int(f[1])
			if !testing.expectf(t, index_ok && index < len(geometries), "%s: no geometry %s", name, f[1]) {
				failed += 1
				continue
			}
			got := geometry_outcome(geometries[index], f[2], false)
			if got != f[2] {
				failed += 1
				if failed <= MAX_REPORTED {
					testing.expectf(t, false, "%s geometry %d:\n got: %s\nwant: %s", name, index, got, f[2])
				}
			}
		}
	}
	testing.expectf(t, failed == 0, "%d of %d rows differ", failed, rows)
	testing.expect(t, cases > 100)
	testing.expect(t, rows > 100)
}

// Every geometry of every JSON file of mln-rs that reads as GeoJSON,
// and of every inline GeoJSON source of its styles, converts to `geo_types`
// and back as geojson 1.0.0 converts it (the dumps' lengths and hashes).
@(test)
port__conversion__repository_corpus_converts :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_golden(t)
	defer delete(data)
	text := string(data)
	rows, failed := 0, 0
	current_path, current_kind: string
	file_text: []u8
	file_value: serde_json.Value
	geo_json: Geo_Json
	geometries: []^Geometry
	defer delete(file_text)
	defer serde_json.value_destroy(&file_value)
	defer geo_json_destroy(&geo_json)
	for line in strings.split_lines_iterator(&text) {
		if !strings.has_prefix(line, "corpus\t") {
			continue
		}
		f := strings.split_n(line, "\t", 5, context.temp_allocator)
		if !testing.expectf(t, len(f) == 5, "malformed golden line: %s", line) {
			return
		}
		// The fields point into `data`; `f` itself is temp memory, freed below.
		path, kind, index_text, want := f[1], f[2], f[3], f[4]
		if path != current_path {
			delete(file_text)
			serde_json.value_destroy(&file_value)
			file_text = nil
			current_path = path
			current_kind = ""
			ok: bool
			file_text, ok = testkit.read_crate_file(t, "", path)
			if !ok {
				continue
			}
			value_err: serde_json.Error
			file_value, value_err = serde_json.from_slice(file_text)
			testing.expectf(t, value_err == nil, "%s does not read as a Value", path)
		}
		if file_text == nil {
			continue
		}
		if kind != current_kind {
			geo_json_destroy(&geo_json)
			free_all(context.temp_allocator)
			current_kind = kind
			geometries = nil
			input: string
			if kind == "file" {
				input = string(file_text)
			} else {
				source_name := unescape(strings.trim_prefix(kind, "source:"))
				sources, _ := serde_json.value_get(file_value, "sources")
				source, _ := serde_json.value_get(sources, source_name)
				source_data, _ := serde_json.value_get(source, "data")
				input = serde_json.to_string(source_data, context.temp_allocator)
			}
			err: Error
			geo_json, err = geo_json_from_str(input)
			if !testing.expectf(t, err == nil, "%s %s: does not read as GeoJSON", path, kind) {
				continue
			}
			geometries = geometries_of(&geo_json)
		}
		rows += 1
		index, index_ok := strconv.parse_int(index_text)
		if !testing.expectf(t, index_ok && index < len(geometries), "%s %s: no geometry %s", path, kind, index_text) {
			failed += 1
			continue
		}
		got := geometry_outcome(geometries[index], want, true)
		if got != want {
			failed += 1
			if failed <= MAX_REPORTED {
				testing.expectf(t, false, "%s %s geometry %d:\n got: %s\nwant: %s", path, kind, index, got, want)
			}
		}
	}
	testing.expectf(t, failed == 0, "%d of %d rows differ", failed, rows)
	testing.expect(t, rows > 1000)
}
