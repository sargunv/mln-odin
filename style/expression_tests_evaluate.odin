#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

// `text` parsed as JSON, in temp memory.
json_ :: proc(text: string) -> serde_json.Value {
	value, err := serde_json.from_str(text, context.temp_allocator)
	if err != nil {
		panic(text)
	}
	return value
}

// `value` as JSON text, in temp memory.
json_text :: proc(value: serde_json.Value) -> string {
	return serde_json.to_string(value, context.temp_allocator)
}

// Whether `result` is `expected`, without an error.
is_ok_value :: proc(value: ^Expression_Value, err: Evaluation_Error, expected: Expression_Value) -> bool {
	expected := expected
	return err == nil && expression_value_equal(value, &expected)
}

// Drops a feature's property map (its `destroy_p`).
destroy_properties :: proc(properties: ^Property_Map) {
	sorted_map_destroy(properties)
}

// Whether `["is-supported-script", ...]` accepts `text`, read from the global
// state, with `font_faces`.
evaluate_script :: proc(expression: ^Expr, text: string, font_faces: ^Font_Faces) -> bool {
	state: Global_State_Map = sorted_map_from_slices(
		[]string{strings.clone("text")},
		[]Feature_Value{strings.clone(text)},
		value_object_destroy_key,
		value_object_destroy_value,
	)
	defer sorted_map_destroy(&state)
	coverage: Font_Coverage
	if font_faces != nil {
		coverage = dynamic_font_coverage(font_faces)
	}
	cx := Evaluation_Context {
		font_faces   = coverage,
		global_state = &state,
	}
	value, err := expr_evaluate(expression, &cx)
	defer expression_value_destroy(&value)
	return is_ok_value(&value, err, true)
}

@(test)
expression__tests__evaluate__is_supported_script_accepts_scripts_that_font_faces_cover :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The text comes from the global state, as it would from a feature: a
	// literal argument folds at parse time, without font faces.
	document := json_(`["is-supported-script", ["to-string", ["global-state", "text"]]]`)
	expression, parse_err := parse_expression(&document)
	if !testing.expectf(t, parse_err == nil, "%v", parse_err) {
		return
	}
	defer support.arc_release(expression)
	myanmar := make(Font_Faces)
	defer {
		support.destroy_list(&myanmar, font_face_destroy)
	}
	ranges := make([dynamic]Font_Face_Range)
	append(&ranges, Font_Face_Range{0x1000, 0x109F})
	append(
		&myanmar,
		Font_Face{name = strings.clone("Noto Sans Regular"), url = strings.clone("myanmar.ttf"), ranges = ranges},
	)

	testing.expect(t, !evaluate_script(&expression.expr, "မြန်မာ", nil))
	testing.expect(t, evaluate_script(&expression.expr, "မြန်မာ", &myanmar))
	testing.expect(t, !evaluate_script(&expression.expr, "देवनागरी", &myanmar))
	testing.expect(t, evaluate_script(&expression.expr, "Yangon", &myanmar))
}

@(test)
expression__tests__evaluate__evaluate_feature_with_context_uses_every_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := feature_make(geo_types.Geometry(f64)(geo_types.point_make(2.0, 2.0)), nil, destroy_properties)
	defer feature_destroy(&feature)
	_, _ = sorted_map_insert(&feature.properties, strings.clone("name"), Feature_Value(strings.clone("a")))
	feature_state: Feature_State = sorted_map_from_slices(
		[]string{strings.clone("hover")},
		[]Feature_Value{true},
		value_object_destroy_key,
		value_object_destroy_value,
	)
	defer sorted_map_destroy(&feature_state)
	global_state: Global_State_Map = sorted_map_from_slices(
		[]string{strings.clone("mode")},
		[]Feature_Value{strings.clone("dark")},
		value_object_destroy_key,
		value_object_destroy_value,
	)
	defer sorted_map_destroy(&global_state)
	params := Evaluation_Context {
		zoom          = 3.0,
		feature_state = &feature_state,
		global_state  = &global_state,
		elevation     = 10.0,
	}

	all_document := json_(
		`[
			"all",
			["==", ["get", "name"], "a"],
			["==", ["feature-state", "hover"], true],
			["==", ["global-state", "mode"], "dark"],
			["==", ["zoom"], 3],
			["==", ["elevation"], 10]
		]`,
	)
	all, all_err := parse_expression(&all_document)
	if !testing.expectf(t, all_err == nil, "%v", all_err) {
		return
	}
	defer support.arc_release(all)
	{
		value, err := evaluate_feature_with_context(&all.expr, &feature, params)
		defer expression_value_destroy(&value)
		testing.expect(t, is_ok_value(&value, err, true))
	}

	when FEATURE_SPATIAL_EXPRESSIONS {
		canonical := canonical_tile_id_make(0, 0, 0)
		polygon := json_(`{
				"type": "Polygon",
				"coordinates": [[[0, 0], [5, 0], [5, 5], [0, 5], [0, 0]]]
			}`)
		within_document := serde_json.json_array(
			serde_json.value_from_str("within", context.temp_allocator),
			polygon,
			allocator = context.temp_allocator,
		)
		within, within_err := parse_expression(&within_document)
		if !testing.expectf(t, within_err == nil, "%v", within_err) {
			return
		}
		defer support.arc_release(within)
		{
			in_tile := params
			in_tile.canonical = &canonical
			value, err := evaluate_feature_with_context(&within.expr, &feature, in_tile)
			defer expression_value_destroy(&value)
			testing.expect(t, is_ok_value(&value, err, true))
		}
		// Without a canonical tile, the feature has no tile geometry to test.
		{
			value, err := evaluate_feature_with_context(&within.expr, &feature, params)
			defer expression_value_destroy(&value)
			testing.expect(t, is_ok_value(&value, err, false))
		}
	}
}

// `upcase` and `downcase` map case with Unicode's full, locale-independent
// mappings.
@(test)
expression__tests__evaluate__upcase_and_downcase_use_full_case_mapping :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case_Mapping :: struct {
		operator: string,
		text:     string,
		expected: string,
	}
	cases := [?]Case_Mapping {
		{"upcase", "weißkopfseeadler", "WEISSKOPFSEEADLER"},
		{"upcase", "bênção ǆ", "BÊNÇÃO Ǆ"},
		{"upcase", "Ὀδυσσεύς", "ὈΔΥΣΣΕΎΣ"},
		{"downcase", "STRASSE AZƏRBAYCAN", "strasse azərbaycan"},
		// A capital sigma lowercases to the final form only at the end of a
		// word.
		{"downcase", "ὈΔΥΣΣΕΎΣ", "ὀδυσσεύς"},
		{"downcase", "Σ", "σ"},
	}
	for c in cases {
		document := serde_json.json_array(
			serde_json.value_from_str(c.operator, context.temp_allocator),
			serde_json.value_from_str(c.text, context.temp_allocator),
			allocator = context.temp_allocator,
		)
		expression, parse_err := parse_expression(&document)
		if !testing.expectf(t, parse_err == nil, "%v", parse_err) {
			return
		}
		defer support.arc_release(expression)
		cx := Evaluation_Context{}
		value, err := expr_evaluate(&expression.expr, &cx)
		defer expression_value_destroy(&value)
		testing.expectf(t, is_ok_value(&value, err, c.expected), "%s", c.text)
	}
}

@(test)
expression__tests__evaluate__typed_fast_paths_match_value_evaluation_across_feature_and_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := feature_make(geo_types.Geometry(f64)(geo_types.point_make(0.0, 0.0)), nil, destroy_properties)
	defer feature_destroy(&feature)
	_, _ = sorted_map_insert(&feature.properties, strings.clone("class"), Feature_Value(strings.clone("motorway")))
	_, _ = sorted_map_insert(&feature.properties, strings.clone("rank"), Feature_Value(i64(2)))
	_, _ = sorted_map_insert(&feature.properties, strings.clone("bad_num"), Feature_Value(strings.clone("nope")))
	_, _ = sorted_map_insert(&feature.properties, strings.clone("flag"), Feature_Value(true))

	feature_state: Feature_State = sorted_map_from_slices(
		[]string{strings.clone("hover"), strings.clone("weight"), strings.clone("tint")},
		[]Feature_Value{true, f64(3.5), strings.clone("#ff0000")},
		value_object_destroy_key,
		value_object_destroy_value,
	)
	defer sorted_map_destroy(&feature_state)
	global_state: Global_State_Map = sorted_map_from_slices(
		[]string{strings.clone("prefix")},
		[]Feature_Value{strings.clone("road:")},
		value_object_destroy_key,
		value_object_destroy_value,
	)
	defer sorted_map_destroy(&global_state)

	params := Evaluation_Context {
		zoom          = 14.0,
		feature_state = &feature_state,
		global_state  = &global_state,
	}

	red, red_ok := color_parse("#ff0000")
	if !testing.expect(t, red_ok) {
		return
	}
	Typed_Case :: struct {
		json:     string,
		expected: Expression_Value,
	}
	cases := [?]Typed_Case {
		{`["in", ["get", "class"], ["literal", ["motorway", "trunk"]]]`, true},
		{`["in", ["get", "missing"], ["literal", ["motorway", null]]]`, true},
		{`["in", ["get", "missing"], "motorway"]`, false},
		{`["in", ["get", "class"], "my motorway"]`, true},
		{`["in", ["feature-state", "hover"], ["literal", [true, false]]]`, true},
		{`["typeof", ["get", "rank"]]`, "number"},
		{`["typeof", ["feature-state", "hover"]]`, "boolean"},
		{`["typeof", ["get", "missing"]]`, "null"},
		{`["concat", ["global-state", "prefix"], ["get", "class"], "-", ["get", "rank"]]`, "road:motorway-2"},
		{`["coalesce", ["get", "missing"], ["feature-state", "weight"], 0]`, f64(3.5)},
		{`["to-number", ["get", "bad_num"], ["feature-state", "weight"], 0]`, f64(3.5)},
		{`["to-color", ["get", "bad_num"], ["feature-state", "tint"], "#000000"]`, red},
		{`["match", ["get", "rank"], 1, "one", 2, "two", "other"]`, "two"},
		{`["number", ["get", "bad_num"], ["get", "rank"]]`, f64(2.0)},
	}

	for c in cases {
		document := json_(c.json)
		expr, parse_err := parse_expression(&document)
		if !testing.expectf(t, parse_err == nil, "%v", parse_err) {
			return
		}
		defer support.arc_release(expr)
		{
			value, err := evaluate_feature_with_context(&expr.expr, &feature, params)
			defer expression_value_destroy(&value)
			testing.expectf(t, is_ok_value(&value, err, c.expected), "%s", json_text(document))
		}
		view := geo_json_feature_placed(&feature, params)
		defer geo_json_feature_destroy(&view)
		cx := evaluation_context_with_geo_json_feature(params, &view)
		typed_result: Evaluation_Result
		typed_result.value, typed_result.err = expr_evaluate_typed(&expr.expr, &cx)
		defer expression_value_destroy(&typed_result.value)
		testing.expectf(
			t,
			is_ok_value(&typed_result.value, typed_result.err, c.expected),
			"typed mismatch for %s",
			json_text(document),
		)
	}
}

// An `error` fits where any type is expected, so it reaches the forms that
// check their inputs' types.
@(test)
expression__tests__evaluate__an_error_typed_input_parses_and_evaluates_to_its_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	for text in ([?]string{`["step", ["error", "x"], 0, 1, 1]`, `["interpolate", ["linear"], ["error", "x"], 0, 0, 1, 1]`, `["at", 0, ["error", "x"]]`}) {
		document := json_(text)
		expression, parse_err := parse_expression(&document)
		if !testing.expectf(t, parse_err == nil, "%v", parse_err) {
			return
		}
		defer support.arc_release(expression)
		cx := Evaluation_Context{}
		value, err := expr_evaluate(&expression.expr, &cx)
		defer expression_value_destroy(&value)
		testing.expectf(
			t,
			err != nil && evaluation_error_equal(err, evaluation_error_make("x")),
			"%s",
			json_text(document),
		)
	}
}
