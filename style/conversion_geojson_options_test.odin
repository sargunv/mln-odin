#+test
#+private file
package mln_style

import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Returns memory from `context.allocator`; free it with
// `geo_json_options_destroy`. The error lives in temp memory.
convert :: proc(json_: string) -> (options: Geo_JSON_Options, err: Maybe(string)) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	convertible := convertible_from_t(&value)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	converted, ok := convert_geojson_options(&convertible, functions, &error)
	if !ok {
		return {}, strings.clone(error.message, context.temp_allocator)
	}
	return converted, nil
}

@(test)
conversion__geojson_options__tests__height_mode_defaults_to_ignoring_z :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		json_: string,
		mode:  Maybe(Height_Mode),
	}
	cases := []Case {
		{`{}`, nil},
		{`{"heightMode":"none"}`, nil},
		{`{"heightMode":"absolute"}`, .Absolute},
		{`{"heightMode":"ground"}`, .Ground},
	}
	for c in cases {
		converted, err := convert(c.json_)
		defer geo_json_options_destroy(&converted)
		testing.expectf(t, err == nil, "%s: %v", c.json_, err)
		testing.expect_value(t, converted.height_mode, c.mode)
	}
	for json_ in ([]string{`{"heightMode":"sea"}`, `{"heightMode":true}`}) {
		_, err := convert(json_)
		testing.expect(t, err != nil, json_)
	}
}

@(test)
conversion__geojson_options__tests__options_read_the_members_they_have :: proc(t: ^testing.T) {
	testkit.begin(t)
	converted, err := convert(
		`{"maxzoom": 1, "buffer": 2, "tolerance": 3, "cluster": true, "clusterRadius": 4, "clusterMaxZoom": 5,
            "clusterMinPoints": 6, "lineMetrics": true, "generateId": true,
            "clusterProperties": {
                "max": ["max", ["get", "scalerank"]],
                "sum": [["+", ["accumulated"], ["get", "sum"]], ["get", "scalerank"]]
            }}`,
	)
	defer geo_json_options_destroy(&converted)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}
	defaults := geo_json_options_default()
	defer geo_json_options_destroy(&defaults)
	testing.expect_value(t, converted.minzoom, defaults.minzoom)
	testing.expect_value(t, converted.maxzoom, 1)
	testing.expect_value(t, converted.buffer, 2)
	testing.expect_value(t, converted.tolerance, 3.0)
	testing.expect_value(t, converted.line_metrics, true)
	testing.expect_value(t, converted.cluster, true)
	testing.expect_value(t, converted.cluster_radius, 4)
	testing.expect_value(t, converted.cluster_max_zoom, 5)
	testing.expect_value(t, converted.cluster_min_points, 6)
	testing.expect_value(t, converted.generate_id, true)
	keys := make([dynamic]string, context.temp_allocator)
	it := sorted_map_iter(&converted.cluster_properties)
	for key, _ in sorted_map_iter_next(&it) {
		append(&keys, key)
	}
	testing.expect(t, slice.equal(keys[:], []string{"max", "sum"}))

	empty, empty_err := convert("{}")
	defer geo_json_options_destroy(&empty)
	if !testing.expectf(t, empty_err == nil, "%v", empty_err) {
		return
	}
	testing.expect_value(t, empty.maxzoom, defaults.maxzoom)
	testing.expect_value(t, empty.buffer, defaults.buffer)
	testing.expect_value(t, empty.tolerance, defaults.tolerance)
	testing.expect_value(t, empty.cluster, defaults.cluster)
	testing.expect_value(t, empty.cluster_radius, defaults.cluster_radius)
	testing.expect(t, sorted_map_is_empty(&empty.cluster_properties) && empty.filter == nil && empty.promote_id == nil)
}

// A cluster property's operator reduces the property its key names,
// whatever the key's characters.
@(test)
conversion__geojson_options__tests__a_cluster_operator_reduces_the_property_its_key_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	converted, err := convert(`{"clusterProperties": {"a\"b": ["+", ["get", "n"]]}}`)
	defer geo_json_options_destroy(&converted)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}
	property, found := sorted_map_get(&converted.cluster_properties, `a"b`)
	if !testing.expect(t, found) {
		return
	}
	reduce := property.reduce_expression
	serialized := expr_serialize(&reduce.expr)
	defer feature_value_destroy(&serialized)
	actual := value_to_json(&serialized)
	defer serde_json.value_destroy(&actual)
	expected := serde_json.json_array(
		"+",
		serde_json.json_array("number", serde_json.json_array("accumulated")),
		serde_json.json_array("number", serde_json.json_array("get", `a"b`)),
	)
	defer serde_json.value_destroy(&expected)
	testing.expect(t, serde_json.value_equal(actual, expected))
}

// `promoteId` names a property, or an object of one source layer's, whose
// key the source's one unnamed layer doesn't read.
@(test)
conversion__geojson_options__tests__promote_id_names_one_property :: proc(t: ^testing.T) {
	testkit.begin(t)
	for json_ in ([]string{`{"promoteId": "foo"}`, `{"promoteId": {"any layer": "foo"}}`}) {
		converted, err := convert(json_)
		defer geo_json_options_destroy(&converted)
		promote_id, has_promote_id := converted.promote_id.?
		testing.expectf(t, err == nil && has_promote_id && promote_id == "foo", "%s", json_)
	}
}

// `filter` is an expression or a legacy filter.
@(test)
conversion__geojson_options__tests__filter_takes_either_filter_syntax :: proc(t: ^testing.T) {
	testkit.begin(t)
	for json_ in ([]string{`{"filter": ["==", ["get", "a"], 1]}`, `{"filter": ["==", "a", 1]}`, `{"filter": true}`}) {
		converted, err := convert(json_)
		defer geo_json_options_destroy(&converted)
		if !testing.expectf(t, err == nil, "%s: %v", json_, err) {
			continue
		}
		filter, has_filter := converted.filter.?
		testing.expectf(t, has_filter && filter.expression != nil, "%s", json_)
	}
}

@(test)
conversion__geojson_options__tests__an_invalid_option_fails_the_options_and_names_itself :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		json:  string,
		error: string,
	}
	cases := [?]Case {
		{`{"maxzoom": "should not be a string"}`, "GeoJSON source maxzoom"},
		{`{"generateId": "yes"}`, "GeoJSON source generateId"},
		{`{"promoteId": 1}`, "GeoJSON source promoteId"},
		{`{"promoteId": {}}`, "GeoJSON source promoteId"},
		{`{"promoteId": {"a": "foo", "b": "bar"}}`, "GeoJSON source promoteId"},
		{`{"promoteId": {"a": 1}}`, "GeoJSON source promoteId"},
		{`{"filter": ["+", 1, 2]}`, "GeoJSON source filter"},
		{`{"filter": ["nope"]}`, "GeoJSON source filter"},
		{`{"filter": 1}`, "GeoJSON source filter"},
		{`{"clusterProperties": {"a": ["+"]}}`, "GeoJSON source clusterProperties"},
	}
	for c in cases {
		options, err := convert(c.json)
		defer geo_json_options_destroy(&options)
		converted, is_err := err.?
		if !testing.expectf(t, is_err, "%s converts", c.json) {
			continue
		}
		testing.expectf(t, strings.has_prefix(converted, c.error), "%s: %s", c.json, converted)
	}
}
