#+test
#+private file
package mln_third_party_geojson

import "core:strings"
import "core:testing"

import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

bbox_of :: proc(values: ..f64) -> Bbox {
	b := make(Bbox, len(values), len(values))
	copy(b[:], values)
	return b
}

@(test)
port__feature_collection__tests__test_fc_from_iterator :: proc(t: ^testing.T) {
	testkit.begin(t)
	features := [2]Feature{{}, {}}
	{
		feat := feature_from_geometry(geometry_make_point(position_from_array3_f64({0., 0., 0.})))
		feat.bbox = bbox_of(-1., -1., -1., 1., 1., 1.)
		features[0] = feat
	}
	{
		feat := feature_from_geometry(
			geometry_make_multi_point(
				{position_from_array3_f64({10., 10., 10.}), position_from_array3_f64({11., 11., 11.})},
			),
		)
		feat.bbox = bbox_of(10., 10., 10., 11., 11., 11.)
		features[1] = feat
	}

	fc := feature_collection_make(features[:])
	defer feature_collection_destroy(&fc)
	testing.expect_value(t, len(fc.features), 2)
	want: Maybe(Bbox) = bbox_of(-1., -1., -1., 11., 11., 11.)
	defer maybe_bbox_destroy(&want)
	testing.expect(t, maybe_bbox_equal(fc.bbox, want))
}

feature_collection_json :: proc() -> string {
	value := serde_json.json_object(
		{"type", "FeatureCollection"},
		{
			"features",
			serde_json.json_array(
				serde_json.json_object(
					{"type", "Feature"},
					{
						"geometry",
						serde_json.json_object(
							{"type", "Point"},
							{"coordinates", serde_json.json_array(f64(11.1), f64(22.2))},
						),
					},
					{"properties", serde_json.json_object({"name", "Downtown"})},
				),
				serde_json.json_object(
					{"type", "Feature"},
					{
						"geometry",
						serde_json.json_object(
							{"type", "Point"},
							{"coordinates", serde_json.json_array(f64(33.3), f64(44.4))},
						),
					},
					{"properties", serde_json.json_object({"name", "Uptown"})},
				),
			),
		},
	)
	s := serde_json.to_string(value, context.temp_allocator)
	serde_json.value_destroy(&value)
	return s
}

@(test)
port__feature_collection__tests__parsing :: proc(t: ^testing.T) {
	testkit.begin(t)
	geojson_str := feature_collection_json()
	feature_collection_1, err_1 := feature_collection_from_str(geojson_str)
	defer feature_collection_destroy(&feature_collection_1)
	testing.expect_value(t, err_1, nil)
	feature_collection_2, err_2 := feature_collection_from_json_str(geojson_str)
	defer feature_collection_destroy(&feature_collection_2)
	testing.expect_value(t, err_2, nil)
	testing.expect(t, feature_collection_equal(&feature_collection_1, &feature_collection_2))

	geo_json_3, err_3 := geo_json_from_str(geojson_str)
	defer geo_json_destroy(&geo_json_3)
	testing.expect_value(t, err_3, nil)
	feature_collection_3, ok_3 := &geo_json_3.(Feature_Collection)
	if !testing.expect(t, ok_3, "unexpected GeoJSON type") {
		return
	}
	geo_json_4, err_4 := geo_json_from_json_str(geojson_str)
	defer geo_json_destroy(&geo_json_4)
	testing.expect_value(t, err_4, nil)
	feature_collection_4, ok_4 := &geo_json_4.(Feature_Collection)
	if !testing.expect(t, ok_4, "unexpected GeoJSON type") {
		return
	}
	testing.expect(t, feature_collection_equal(feature_collection_3, feature_collection_4))

	testing.expect(t, feature_collection_equal(&feature_collection_1, feature_collection_4))
}

@(test)
port__feature_collection__tests__test_from_str_ok :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature_collection, err := feature_collection_from_str(feature_collection_json())
	defer feature_collection_destroy(&feature_collection)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, 2, len(feature_collection.features))
}

@(test)
port__feature_collection__tests__wrong_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	value := serde_json.json_object({"type", "Point"}, {"coordinates", serde_json.json_array(f64(1.1), f64(2.1))})
	geojson_str := serde_json.to_string(value, context.temp_allocator)
	serde_json.value_destroy(&value)
	geometry, geometry_err := geometry_from_str(geojson_str)
	defer geometry_destroy(&geometry)
	testing.expect_value(t, geometry_err, nil)
	_, fc_err := feature_collection_from_str(geojson_str)
	testing.expect(t, fc_err != nil)
	_, json_err := feature_collection_from_json_str(geojson_str)
	testing.expect(t, json_err != nil)
}

@(test)
port__feature_collection__tests__iter_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature_collection, err := feature_collection_from_str(feature_collection_json())
	defer feature_collection_destroy(&feature_collection)
	testing.expect_value(t, err, nil)

	names := make([dynamic]string, context.temp_allocator)
	for feature in feature_collection.features {
		properties, has_properties := feature.properties.?
		if !testing.expect(t, has_properties) {
			return
		}
		name, has_name := serde_json.object_get(properties, "name")
		if !testing.expect(t, has_name) {
			return
		}
		s, is_str := name.(string)
		if !testing.expect(t, is_str) {
			return
		}
		append(&names, strings.clone(s, context.temp_allocator))
	}

	testing.expect_value(t, len(names), 2)
	if len(names) == 2 {
		testing.expect_value(t, names[0], "Downtown")
		testing.expect_value(t, names[1], "Uptown")
	}
}

@(test)
port__feature_collection__tests__encode_decode_feature_collection_with_foreign_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	foreign_members := serde_json.object_make()
	serde_json.object_insert(&foreign_members, strings.clone("extra"), serde_json.value_from_str("data"))

	feature_collection := Feature_Collection {
		bbox            = nil,
		features        = nil,
		foreign_members = foreign_members,
	}
	defer feature_collection_destroy(&feature_collection)

	b := strings.builder_make(context.temp_allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	feature_collection_to_json(&s, &feature_collection)
	json_string := strings.to_string(b)
	decoded, err := feature_collection_from_str(json_string)
	defer feature_collection_destroy(&decoded)
	testing.expect_value(t, err, nil)
	testing.expect(t, feature_collection_equal(&decoded, &feature_collection))
}
