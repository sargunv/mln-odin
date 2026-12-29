#+test
#+private file
package mln_ffi_c

import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// Borrows `text`.
view :: proc(text: string) -> mln_buffer_view {
	return mln_buffer_view{data = raw_data(text), size = uint(len(text))}
}

geometry_of :: proc(
	kind: mln_rendered_query_geometry_type,
	data: mln_rendered_query_geometry_data,
) -> mln_rendered_query_geometry {
	return mln_rendered_query_geometry{size = size_of(mln_rendered_query_geometry), type = kind, data = data}
}

// The message of `err`, which must be an invalid argument, in temp memory.
// Without an error the test fails, and the message is "".
message :: proc(t: ^testing.T, err: Error, loc := #caller_location) -> string {
	if !testing.expect(t, err != nil, "the call succeeded", loc = loc) {
		return ""
	}
	testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT, loc = loc)
	return err.message
}

@(test)
query__tests__cluster_feature_collections_have_no_bounding_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	Feature :: mln_style.Feature(f64, mln_style.Property_Map)
	expect_json :: proc(t: ^testing.T, features: []Feature, expected: string, loc := #caller_location) {
		collection := feature_collection(features)
		defer lent_text_destroy(&collection)
		json_, err := buffer_text(lent_text_view(&collection), "collection")
		testing.expect(t, err == nil, loc = loc)
		testing.expect_value(t, json_, expected, loc = loc)
	}
	expect_json(t, {}, `{"type":"FeatureCollection","features":[]}`)
	point_ := mln_style.feature_default(f64, mln_style.Property_Map, nil, nil)
	defer mln_style.feature_destroy(&point_)
	point_.geometry = geo_types.Geometry(f64)(geo_types.point_make(f64(1.0), 2.0))
	expect_json(
		t,
		{point_},
		`{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Point","coordinates":[1.0,2.0]},"properties":{}}]}`,
	)
}

@(test)
query__tests__geometries_become_the_runtimes :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_geometry :: proc(
		t: ^testing.T,
		geometry: ^mln_rendered_query_geometry,
		expected: ^mln_engine.Rendered_Query_Geometry,
		loc := #caller_location,
	) {
		result, err := query_geometry(geometry)
		defer mln_engine.rendered_query_geometry_destroy(&result)
		testing.expect(t, err == nil, loc = loc)
		testing.expect(t, mln_engine.rendered_query_geometry_equal(&result, expected), loc = loc)
	}
	min_ := mln_screen_point {
		x = 1.0,
		y = 2.0,
	}
	max_ := mln_screen_point {
		x = 3.0,
		y = 4.0,
	}
	points := [?]mln_screen_point{min_, max_}
	screen_box := geometry_of(.BOX, {box = mln_screen_box{min = min_, max = max_}})
	expected_box := mln_engine.Rendered_Query_Geometry(
		mln_engine.Rendered_Query_Geometry_Box{min = point(min_), max = point(max_)},
	)
	expect_geometry(t, &screen_box, &expected_box)
	line := geometry_of(
		.LINE_STRING,
		{line_string = mln_screen_line_string{points = raw_data(points[:]), point_count = 2}},
	)
	expected_points := make([dynamic]mln_engine.Screen_Coordinate)
	append(&expected_points, point(min_), point(max_))
	expected_line := mln_engine.Rendered_Query_Geometry(expected_points)
	defer mln_engine.rendered_query_geometry_destroy(&expected_line)
	expect_geometry(t, &line, &expected_line)
	empty := geometry_of(
		.LINE_STRING,
		{line_string = mln_screen_line_string{points = raw_data(points[:]), point_count = 0}},
	)
	_, err := query_geometry(&empty)
	testing.expect(t, strings.contains(message(t, err), "must contain points"))
	unknown := geometry_of(mln_rendered_query_geometry_type(9), {point = min_})
	_, err = query_geometry(&unknown)
	testing.expect(t, strings.contains(message(t, err), "geometry type is invalid"))
}

@(test)
query__tests__options_name_layers_and_parse_filters :: proc(t: ^testing.T) {
	testkit.begin(t)
	layers := [?]mln_buffer_view{view("circles")}
	options := mln_rendered_feature_query_options {
		size           = size_of(mln_rendered_feature_query_options),
		fields         = {.LAYER_IDS},
		layer_ids      = raw_data(layers[:]),
		layer_id_count = 1,
		filter         = view(`["==",["get","kind"],"a"]`),
	}
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)

	parsed, err := rendered_options(&options, functions)
	defer mln_engine.rendered_query_options_destroy(&parsed)
	testing.expect(t, err == nil)
	layer_ids, ok := parsed.layer_ids.?
	testing.expect(t, ok && len(layer_ids) == 1 && layer_ids[0] == "circles")
	testing.expect(t, parsed.filter != nil)

	options.filter = view("")
	unfiltered, unfiltered_err := rendered_options(&options, functions)
	defer mln_engine.rendered_query_options_destroy(&unfiltered)
	testing.expect(t, unfiltered_err == nil)
	testing.expect(t, unfiltered.filter == nil)

	options.filter = view(`["==`)
	_, err = rendered_options(&options, functions)
	testing.expect(t, strings.contains(message(t, err), "query filter"))
	options.filter = view("")
	options.layer_ids = nil
	_, err = rendered_options(&options, functions)
	message(t, err)
	no_bytes := [?]mln_buffer_view{{data = nil, size = 1}}
	options.layer_ids = raw_data(no_bytes[:])
	_, err = rendered_options(&options, functions)
	message(t, err)

	defaults, defaults_err := rendered_options(nil, functions)
	defer mln_engine.rendered_query_options_destroy(&defaults)
	testing.expect(t, defaults_err == nil)
	testing.expect(t, defaults.layer_ids == nil)
	_, err = source_id(view(""))
	testing.expect_value(t, message(t, err), "source_id must not be empty")
}

// Every refusal of a query's geometry and options, by its text.
@(test)
port__query__names_what_it_refuses :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_geometry_error :: proc(
		t: ^testing.T,
		geometry: ^mln_rendered_query_geometry,
		expected: string,
		loc := #caller_location,
	) {
		_, err := query_geometry(geometry)
		testing.expect_value(t, message(t, err, loc), expected, loc = loc)
	}
	expect_geometry_error(t, nil, "mln_rendered_query_geometry must not be null")
	line := geometry_of(.LINE_STRING, {line_string = {points = nil, point_count = 0}})
	expect_geometry_error(t, &line, "query line string must contain points")
	line.data.line_string.point_count = 1
	expect_geometry_error(t, &line, "query line string points must not be null")
	unknown := geometry_of(mln_rendered_query_geometry_type(0), {})
	expect_geometry_error(t, &unknown, "rendered query geometry type is invalid")

	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	expect_options_error :: proc(
		t: ^testing.T,
		functions: ^mln_style.Functions,
		options: mln_rendered_feature_query_options,
		expected: string,
		loc := #caller_location,
	) {
		options := options
		options.size = size_of(mln_rendered_feature_query_options)
		_, err := rendered_options(&options, functions)
		testing.expect_value(t, message(t, err, loc), expected, loc = loc)
	}
	ids := [?]mln_buffer_view{view("a"), {data = nil, size = 1}, view("a\xffb")}
	not_text := [?]mln_buffer_view{view("a"), view("a\xffb")}
	expect_options_error(
		t,
		functions,
		{fields = transmute(mln_rendered_feature_query_option_fields)u32(6), layer_id_count = 1},
		"mln_rendered_feature_query_options.fields has unknown bits 0x6",
	)
	expect_options_error(
		t,
		functions,
		{fields = {.LAYER_IDS}, layer_id_count = 1, filter = view("[")},
		"query layer IDs must not be null",
	)
	expect_options_error(
		t,
		functions,
		{fields = {.LAYER_IDS}, layer_ids = &ids[0], layer_id_count = 3},
		"query layer IDs has a view without bytes",
	)
	expect_options_error(
		t,
		functions,
		{fields = {.LAYER_IDS}, layer_ids = &not_text[0], layer_id_count = 2},
		"query layer IDs is not valid UTF-8: invalid utf-8 sequence of 1 bytes from index 1",
	)
	expect_options_error(t, functions, {filter = {data = nil, size = 1}}, "query filter is null with a nonzero size")
	// The layer IDs that were already read are freed.
	expect_options_error(
		t,
		functions,
		{fields = {.LAYER_IDS}, layer_ids = &ids[0], layer_id_count = 1, filter = view(`["=="`)},
		"query filter is not valid JSON: EOF while parsing a list at line 1 column 5",
	)
	_, err := rendered_options(
		&mln_rendered_feature_query_options {
			size = size_of(mln_rendered_feature_query_options),
			filter = view(`["nope",1]`),
		},
		functions,
	)
	testing.expect(t, strings.has_prefix(message(t, err), "query filter is invalid: "))

	// Without the option bit the IDs are unread; with it, none is a list.
	options := mln_rendered_feature_query_options {
		size           = size_of(mln_rendered_feature_query_options),
		layer_id_count = 1,
	}
	parsed, parsed_err := rendered_options(&options, functions)
	defer mln_engine.rendered_query_options_destroy(&parsed)
	testing.expect(t, parsed_err == nil)
	testing.expect(t, parsed.layer_ids == nil && parsed.filter == nil)
	options.fields = {.LAYER_IDS}
	options.layer_id_count = 0
	none, none_err := rendered_options(&options, functions)
	defer mln_engine.rendered_query_options_destroy(&none)
	testing.expect(t, none_err == nil)
	layer_ids, ok := none.layer_ids.?
	testing.expect(t, ok && len(layer_ids) == 0)
}
