#+test
#+private file
package mln_third_party_geojson

import "core:math"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

FEATURE_JSON_STR :: "{\"type\":\"Feature\",\"geometry\":{\"type\":\"Point\",\"coordinates\":[1.1,2.1]},\"properties\":{}}"

properties :: proc() -> Maybe(Json_Object) {
	return serde_json.object_make()
}

feature :: proc() -> Feature {
	return Feature {
		geometry = geometry_make_point(position_from_array2_f64({1.1, 2.1})),
		properties = properties(),
		bbox = nil,
		id = nil,
		foreign_members = nil,
	}
}

encode :: proc(feature: ^Feature) -> string {
	b := strings.builder_make(context.temp_allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	feature_to_json(&s, feature)
	return strings.to_string(b)
}

decode :: proc(t: ^testing.T, json_string: string) -> Geo_Json {
	geo_json, err := geo_json_from_str(json_string)
	testing.expect_value(t, err, nil)
	return geo_json
}

error_text :: proc(err: serde_json.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	serde_json.error_format(&b, err)
	return strings.to_string(b)
}

// `json!(..).to_string()` of `value`, which it frees.
json_to_string :: proc(value: serde_json.Value) -> string {
	value := value
	s := serde_json.to_string(value, context.temp_allocator)
	serde_json.value_destroy(&value)
	return s
}

point_value :: proc(x, y: f64) -> serde_json.Value {
	return serde_json.json_object({"type", "Point"}, {"coordinates", serde_json.json_array(x, y)})
}

// Decodes `json_string`, which must be a Feature, and compares it with
// `feature`.
expect_decodes_to :: proc(t: ^testing.T, json_string: string, feature: ^Feature) {
	decoded := decode(t, json_string)
	defer geo_json_destroy(&decoded)
	decoded_feature, ok := &decoded.(Feature)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, feature_equal(decoded_feature, feature))
}

@(test)
port__feature__tests__encode_decode_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := feature()
	defer feature_destroy(&feature)

	// Test encoding
	json_string := encode(&feature)
	testing.expect_value(t, json_string, FEATURE_JSON_STR)

	// Test decoding
	expect_decodes_to(t, json_string, &feature)
}

@(test)
port__feature__tests__parsing :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_str := json_to_string(serde_json.json_object({"type", "Feature"}, {"geometry", point_value(1.1, 2.1)}))
	feature_1, err_1 := feature_from_str(geojson_str)
	defer feature_destroy(&feature_1)
	testing.expect_value(t, err_1, nil)
	feature_2, err_2 := feature_from_json_str(geojson_str)
	defer feature_destroy(&feature_2)
	testing.expect_value(t, err_2, nil)
	testing.expect(t, feature_equal(&feature_1, &feature_2))

	geo_json_3, err_3 := geo_json_from_str(geojson_str)
	defer geo_json_destroy(&geo_json_3)
	testing.expect_value(t, err_3, nil)
	feature_3, ok_3 := &geo_json_3.(Feature)
	if !testing.expect(t, ok_3, "unexpected GeoJSON type") {
		return
	}
	geo_json_4, err_4 := geo_json_from_json_str(geojson_str)
	defer geo_json_destroy(&geo_json_4)
	testing.expect_value(t, err_4, nil)
	feature_4, ok_4 := &geo_json_4.(Feature)
	if !testing.expect(t, ok_4, "unexpected GeoJSON type") {
		return
	}
	testing.expect(t, feature_equal(feature_3, feature_4))

	testing.expect(t, feature_equal(&feature_1, feature_4))
}

@(test)
port__feature__tests__wrong_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_str := json_to_string(point_value(1.1, 2.1))
	geometry, geometry_err := geometry_from_str(geojson_str)
	defer geometry_destroy(&geometry)
	testing.expect_value(t, geometry_err, nil)
	_, feature_err := feature_from_str(geojson_str)
	testing.expect(t, feature_err != nil)
	_, json_err := feature_from_json_str(geojson_str)
	testing.expect(t, json_err != nil)
}

@(test)
port__feature__tests__null_bbox :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_str := `{
            "geometry": null,
            "bbox": null,
            "properties":{},
            "type":"Feature"
        }`
	geojson := decode(t, geojson_str)
	defer geo_json_destroy(&geojson)
	feature, ok := geojson.(Feature)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, feature.bbox == nil)
}

@(test)
port__feature__tests__test_display_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := feature()
	defer feature_destroy(&feature)
	b := strings.builder_make(context.temp_allocator)
	feature_format(&b, &feature)
	testing.expect_value(
		t,
		strings.to_string(b),
		"{\"type\":\"Feature\",\"geometry\":{\"type\":\"Point\",\"coordinates\":[1.1,2.1]},\"properties\":{}}",
	)
}

@(test)
port__feature__tests__feature_json_null_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_str := json_to_string(
		serde_json.json_object({"type", "Feature"}, {"geometry", nil}, {"properties", serde_json.json_object()}),
	)
	geojson := decode(t, geojson_str)
	defer geo_json_destroy(&geojson)
	feature, ok := geojson.(Feature)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect(t, feature.geometry == nil)
}

@(test)
port__feature__tests__feature_json_invalid_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_str := json_to_string(
		serde_json.json_object({"type", "Feature"}, {"geometry", f64(3.15)}, {"properties", serde_json.json_object()}),
	)
	_, err := geo_json_from_str(geojson_str)
	serde_err, ok := err.(Error_Malformed_Geo_Json)
	if !testing.expect(t, ok, "expected serde error") {
		return
	}
	testing.expect(t, strings.contains(error_text(serde_json.Error(serde_err)), "expected Geometry object"))
}

@(test)
port__feature__tests__encode_decode_feature_with_id_number :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature_json_str := `{"type":"Feature","geometry":{"type":"Point","coordinates":[1.1,2.1]},"id":0,"properties":{}}`
	feature := Feature {
		geometry        = geometry_make_point(position_from_array2_f64({1.1, 2.1})),
		properties      = properties(),
		bbox            = nil,
		id              = Id(u64(0)),
		foreign_members = nil,
	}
	defer feature_destroy(&feature)
	// Test encode
	json_string := encode(&feature)
	testing.expect_value(t, json_string, feature_json_str)

	// Test decode
	expect_decodes_to(t, feature_json_str, &feature)
}

@(test)
port__feature__tests__encode_decode_feature_with_id_string :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature_json_str := `{"type":"Feature","geometry":{"type":"Point","coordinates":[1.1,2.1]},"id":"foo","properties":{}}`
	feature := Feature {
		geometry        = geometry_make_point(position_from_array2_f64({1.1, 2.1})),
		properties      = properties(),
		bbox            = nil,
		id              = Id(strings.clone("foo")),
		foreign_members = nil,
	}
	defer feature_destroy(&feature)
	// Test encode
	json_string := encode(&feature)
	testing.expect_value(t, json_string, feature_json_str)

	// Test decode
	expect_decodes_to(t, feature_json_str, &feature)
}

@(test)
port__feature__tests__decode_feature_with_invalid_id_type_object :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_str := json_to_string(
		serde_json.json_object(
			{"type", "Feature"},
			{"id", serde_json.json_object()},
			{
				"geometry",
				serde_json.json_object({"coordinates", serde_json.json_array(f64(1.1), f64(2.1))}, {"type", "Point"}),
			},
			{"properties", serde_json.json_object()},
		),
	)
	_, err := geo_json_from_str(geojson_str)
	serde_err, ok := err.(Error_Malformed_Geo_Json)
	if !testing.expect(t, ok, "expected serde error") {
		return
	}
	testing.expect(
		t,
		strings.contains(error_text(serde_json.Error(serde_err)), "Feature 'id' must be a string or a number"),
	)
}

@(test)
port__feature__tests__decode_feature_with_id_null :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The spec states that feature id is optional, and that "is either a JSON
	// string or number". So the spec doesn't explicitly allow "null" but we
	// treat `"id": null` as if no id were set.
	geojson_str := json_to_string(
		serde_json.json_object(
			{"type", "Feature"},
			{"id", nil},
			{"geometry", point_value(1.1, 2.1)},
			{"properties", serde_json.json_object()},
		),
	)
	geojson := decode(t, geojson_str)
	defer geo_json_destroy(&geojson)
	feature, ok := geojson.(Feature)
	if !testing.expect(t, ok, "expected Feature") {
		return
	}
	testing.expect(t, feature.id == nil, "Expected id to be None for null id")
}

@(test)
port__feature__tests__encode_decode_feature_with_foreign_member :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature_json_str := "{\"type\":\"Feature\",\"geometry\":{\"type\":\"Point\",\"coordinates\":[1.1,2.1]},\"properties\":{},\"other_member\":\"some_value\"}"

	foreign_members := serde_json.object_make()
	serde_json.object_insert(&foreign_members, strings.clone("other_member"), serde_json.value_from_str("some_value"))
	feature := Feature {
		geometry        = geometry_make_point(position_from_array2_f64({1.1, 2.1})),
		properties      = properties(),
		bbox            = nil,
		id              = nil,
		foreign_members = foreign_members,
	}
	defer feature_destroy(&feature)
	// Test encode
	json_string := encode(&feature)
	testing.expect_value(t, json_string, feature_json_str)

	// Test decode
	expect_decodes_to(t, feature_json_str, &feature)
}

@(test)
port__feature__tests__encode_decode_feature_with_null_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature_json_str := `{"type":"Feature","geometry":{"type":"Point","coordinates":[1.1,2.1]},"properties":null}`

	feature := Feature {
		geometry        = geometry_make_point(position_from_array2_f64({1.1, 2.1})),
		properties      = nil,
		bbox            = nil,
		id              = nil,
		foreign_members = nil,
	}
	defer feature_destroy(&feature)
	// Test encode
	json_string := encode(&feature)
	testing.expect_value(t, json_string, feature_json_str)

	// Test decode
	expect_decodes_to(t, feature_json_str, &feature)
}

@(test)
port__feature__tests__test_from_str_ok :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature_json := json_to_string(
		serde_json.json_object(
			{"type", "Feature"},
			{"geometry", point_value(125.6, 10.1)},
			{"properties", serde_json.json_object({"name", "Dinagat Islands"})},
		),
	)

	feature, err := feature_from_str(feature_json)
	defer feature_destroy(&feature)
	testing.expect_value(t, err, nil)
	properties, has_properties := feature.properties.?
	if !testing.expect(t, has_properties) {
		return
	}
	name, has_name := serde_json.object_get(properties, "name")
	testing.expect(t, has_name)
	testing.expect(t, serde_json.value_equal(name, "Dinagat Islands"))
}

@(test)
port__feature__tests__test_id_serialize_string :: proc(t: ^testing.T) {
	testkit.begin(t)
	id := Id("foo")
	b := strings.builder_make(context.temp_allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	id_to_json(&s, &id)
	testing.expect_value(t, strings.to_string(b), "\"foo\"")
}

@(test)
port__feature__tests__test_id_serialize_number_integer :: proc(t: ^testing.T) {
	testkit.begin(t)
	id := Id(u64(42))
	b := strings.builder_make(context.temp_allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	id_to_json(&s, &id)
	testing.expect_value(t, strings.to_string(b), "42")
}

// The expected texts are the oracle's. A foreign member named like an earlier
// member replaces its value in that member's place; a non-finite number is
// null.
@(test)
port__feature__json_object_from_feature_is_its_serde_json_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	negative_zero := math.copy_sign_f64(0, -1)

	foreign_members := serde_json.object_make()
	serde_json.object_insert(&foreign_members, strings.clone("id"), serde_json.value_from_str("foreign"))
	serde_json.object_insert(&foreign_members, strings.clone("type"), u64(5))
	serde_json.object_insert(&foreign_members, strings.clone("z"), serde_json.json_array(u64(1), i64(-2), 3.5))
	bbox := make(Bbox, 0, 4)
	append(&bbox, math.nan_f64(), negative_zero, 1e300, math.inf_f64(1))
	full := Feature {
		bbox            = bbox,
		geometry        = geometry_make_point(position_from_array2_f64({1.5, negative_zero})),
		id              = Id(u64(7)),
		properties      = nil,
		foreign_members = foreign_members,
	}
	defer feature_destroy(&full)
	testing.expect_value(
		t,
		json_to_string(serde_json.Value(json_object_from_feature(&full))),
		"{\"type\":5,\"bbox\":[null,-0.0,1e+300,null],\"geometry\":{\"type\":\"Point\",\"coordinates\":[1.5,-0.0]},\"id\":\"foreign\",\"properties\":null,\"z\":[1,-2,3.5]}",
	)

	bare := Feature {
		bbox            = nil,
		geometry        = nil,
		id              = Id(strings.clone("x")),
		properties      = properties(),
		foreign_members = nil,
	}
	defer feature_destroy(&bare)
	testing.expect_value(
		t,
		json_to_string(serde_json.Value(json_object_from_feature(&bare))),
		"{\"type\":\"Feature\",\"geometry\":null,\"id\":\"x\",\"properties\":{}}",
	)

	// A feature read from text has no foreign member named like another
	// member, so its object writes as the feature does.
	for text in ([]string{"{\"type\":\"Feature\",\"bbox\":[0,1,2,3],\"id\":-4,\"geometry\":{\"type\":\"GeometryCollection\",\"bbox\":[1,2],\"geometries\":[{\"type\":\"MultiPolygon\",\"coordinates\":[[[[0,0],[1,0],[1,1],[0,0]]]],\"g\":true}]},\"properties\":{\"a\":[1,{\"b\":null}]},\"f\":\"x\"}", "{\"properties\":null,\"geometry\":{\"type\":\"LineString\",\"coordinates\":[[1e-7,2.5],[3,4,5]]},\"type\":\"Feature\",\"id\":1.5}"}) {
		feature, err := feature_from_str(text)
		defer feature_destroy(&feature)
		if !testing.expect_value(t, err, nil) {
			continue
		}
		testing.expect_value(t, json_to_string(serde_json.Value(json_object_from_feature(&feature))), encode(&feature))
	}
}
