#+test
#+private file
package mln_third_party_geojson

import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

encode :: proc(geometry: ^Geometry) -> string {
	b := strings.builder_make(context.temp_allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	geometry_to_json(&s, geometry)
	return strings.to_string(b)
}

decode :: proc(t: ^testing.T, json_string: string) -> Geo_Json {
	geo_json, err := geo_json_from_str(json_string)
	testing.expect_value(t, err, nil)
	return geo_json
}

display :: proc(geometry: ^Geometry) -> string {
	b := strings.builder_make(context.temp_allocator)
	geometry_format(&b, geometry)
	return strings.to_string(b)
}

error_text :: proc(err: Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	error_format(&b, err)
	return strings.to_string(b)
}

pos2 :: proc(x, y: f64) -> Position {
	return position_from_array2_f64({x, y})
}

@(test)
port__geometry__tests__encode_decode_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	geometry_json_str := "{\"type\":\"Point\",\"coordinates\":[1.1,2.1]}"
	geometry := geometry_make_point(pos2(1.1, 2.1))
	defer geometry_destroy(&geometry)

	// Test encode
	json_string := encode(&geometry)
	testing.expect_value(t, json_string, geometry_json_str)

	// Test decode
	decoded := decode(t, json_string)
	defer geo_json_destroy(&decoded)
	decoded_geometry, ok := &decoded.(Geometry)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, geometry_equal(decoded_geometry, &geometry))
}

@(test)
port__geometry__tests__parsing :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_value := serde_json.json_object(
		{"type", "Point"},
		{"coordinates", serde_json.json_array(f64(1.1), f64(2.1))},
	)
	geojson_str := serde_json.to_string(geojson_value, context.temp_allocator)
	serde_json.value_destroy(&geojson_value)
	geometry_1, err_1 := geometry_from_str(geojson_str)
	defer geometry_destroy(&geometry_1)
	testing.expect_value(t, err_1, nil)
	geometry_2, err_2 := geometry_from_json_str(geojson_str)
	defer geometry_destroy(&geometry_2)
	testing.expect_value(t, err_2, nil)
	testing.expect(t, geometry_equal(&geometry_1, &geometry_2))

	geo_json_3, err_3 := geo_json_from_str(geojson_str)
	defer geo_json_destroy(&geo_json_3)
	testing.expect_value(t, err_3, nil)
	geometry_3, ok_3 := &geo_json_3.(Geometry)
	if !testing.expect(t, ok_3, "unexpected GeoJSON type") {
		return
	}
	geo_json_4, err_4 := geo_json_from_json_str(geojson_str)
	defer geo_json_destroy(&geo_json_4)
	testing.expect_value(t, err_4, nil)
	geometry_4, ok_4 := &geo_json_4.(Geometry)
	if !testing.expect(t, ok_4, "unexpected GeoJSON type") {
		return
	}
	testing.expect(t, geometry_equal(geometry_3, geometry_4))

	testing.expect(t, geometry_equal(&geometry_1, geometry_4))
}

@(test)
port__geometry__tests__wrong_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_value := serde_json.json_object({"type", "FeatureCollection"}, {"features", serde_json.json_array()})
	geojson_str := serde_json.to_string(geojson_value, context.temp_allocator)
	serde_json.value_destroy(&geojson_value)
	fc, fc_err := feature_collection_from_str(geojson_str)
	defer feature_collection_destroy(&fc)
	testing.expect_value(t, fc_err, nil)
	_, geometry_err := geometry_from_str(geojson_str)
	testing.expect(t, geometry_err != nil)
	_, json_err := geometry_from_json_str(geojson_str)
	testing.expect(t, json_err != nil)
}

@(test)
port__geometry__tests__test_geometry_display :: proc(t: ^testing.T) {
	testkit.begin(t)
	geometry := geometry_make_line_string({pos2(0.0, 0.1), pos2(0.1, 0.2), pos2(0.2, 0.3)})
	defer geometry_destroy(&geometry)
	testing.expect_value(
		t,
		display(&geometry),
		"{\"type\":\"LineString\",\"coordinates\":[[0.0,0.1],[0.1,0.2],[0.2,0.3]]}",
	)
}

@(test)
port__geometry__tests__test_value_display :: proc(t: ^testing.T) {
	testkit.begin(t)
	v := geometry_value_make_line_string({pos2(0.0, 0.1), pos2(0.1, 0.2), pos2(0.2, 0.3)})
	defer geometry_value_destroy(&v)
	b := strings.builder_make(context.temp_allocator)
	geometry_value_format(&b, &v)
	testing.expect_value(
		t,
		`{"type":"LineString","coordinates":[[0.0,0.1],[0.1,0.2],[0.2,0.3]]}`,
		strings.to_string(b),
	)
}

@(test)
port__geometry__tests__encode_decode_geometry_with_foreign_member :: proc(t: ^testing.T) {
	testkit.begin(t)
	geometry_json_str := "{\"type\":\"Point\",\"coordinates\":[1.1,2.1],\"other_member\":true}"
	foreign_members := serde_json.object_make()
	serde_json.object_insert(&foreign_members, strings.clone("other_member"), true)
	geometry := Geometry {
		value = Geometry_Value_Point{coordinates = pos2(1.1, 2.1)},
		bbox = nil,
		foreign_members = foreign_members,
	}
	defer geometry_destroy(&geometry)

	// Test encode
	json_string := encode(&geometry)
	testing.expect_value(t, json_string, geometry_json_str)

	// Test decode
	decoded := decode(t, geometry_json_str)
	defer geo_json_destroy(&decoded)
	decoded_geometry, ok := &decoded.(Geometry)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, geometry_equal(decoded_geometry, &geometry))
}

@(test)
port__geometry__tests__encode_decode_geometry_collection :: proc(t: ^testing.T) {
	testkit.begin(t)
	geometry_collection := geometry_make_collection(
		{geometry_make_point(pos2(100.0, 0.0)), geometry_make_line_string({pos2(101.0, 0.0), pos2(102.0, 1.0)})},
	)
	defer geometry_destroy(&geometry_collection)

	geometry_collection_string := "{\"type\":\"GeometryCollection\",\"geometries\":[{\"type\":\"Point\",\"coordinates\":[100.0,0.0]},{\"type\":\"LineString\",\"coordinates\":[[101.0,0.0],[102.0,1.0]]}]}"
	// Test encode
	json_string := encode(&geometry_collection)
	testing.expect_value(t, json_string, geometry_collection_string)

	// Test decode
	decoded := decode(t, geometry_collection_string)
	defer geo_json_destroy(&decoded)
	decoded_geometry, ok := &decoded.(Geometry)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, geometry_equal(decoded_geometry, &geometry_collection))
}

@(test)
port__geometry__tests__test_from_str_ok :: proc(t: ^testing.T) {
	testkit.begin(t)
	geometry_value := serde_json.json_object(
		{"type", "Point"},
		{"coordinates", serde_json.json_array(f64(125.6), f64(10.1))},
	)
	geometry_json := serde_json.to_string(geometry_value, context.temp_allocator)
	serde_json.value_destroy(&geometry_value)

	geometry, err := geometry_from_str(geometry_json)
	defer geometry_destroy(&geometry)
	testing.expect_value(t, err, nil)
	_, is_point := geometry.value.(Geometry_Value_Point)
	testing.expect(t, is_point)
}

@(test)
port__geometry__tests__test_reject_too_few_coordinates :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := geometry_from_str(`{"type": "Point", "coordinates": []}`)
	testing.expect(t, strings.contains(error_text(err), "A position must contain two or more elements, but got `0`"))

	_, err = geometry_from_str(`{"type": "Point", "coordinates": [23.42]}`)
	testing.expect(t, strings.contains(error_text(err), "A position must contain two or more elements, but got `1`"))
}

// A position of two numbers makes no allocation, and one of more keeps them all,
// in a block that its copy doesn't share.
@(test)
port__position__more_than_two_numbers_move_to_a_block :: proc(t: ^testing.T) {
	testkit.begin(t)
	numbers := make(serde_json.Array, context.temp_allocator)
	append(&numbers, f64(1), f64(2))
	pair, pair_err := position_from_json(numbers, mem.panic_allocator())
	testing.expect_value(t, pair_err, nil)
	testing.expect(t, slice.equal(position_as_slice(&pair), []f64{1, 2}))
	position_destroy(&pair)

	decoded := decode(t, `{"type":"Point","coordinates":[1,2,3,4,5]}`)
	defer geo_json_destroy(&decoded)
	point := &(&decoded.(Geometry)).value.(Geometry_Value_Point)
	copy_ := position_clone(&point.coordinates)
	defer position_destroy(&copy_)
	testing.expect(t, position_equal(&copy_, &point.coordinates))
	position_as_slice(&copy_)[4] = 6
	testing.expect(t, !position_equal(&copy_, &point.coordinates))
	testing.expect(t, slice.equal(position_as_slice(&point.coordinates), []f64{1, 2, 3, 4, 5}))
}
