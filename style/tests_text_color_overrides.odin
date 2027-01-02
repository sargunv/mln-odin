#+test
#+private file
package mln_style

// A formatted section's `text-color` overriding a symbol layer's.

import "core:fmt"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The `destroy_k` of a map, and the `destroy_t` of a set, of owned strings.
destroy_string :: proc(s: ^string) {
	delete(s^)
}

// The `destroy_v` of an `Object_Type`.
destroy_expression_value :: proc(v: ^Expression_Value) {
	expression_value_destroy(v)
}

// Takes ownership of `default`; free the result with
// `property_expression_destroy`.
text_color_override :: proc(default: Property_Value(Color)) -> Property_Expression(Color) {
	default := default
	defer property_value_destroy(&default)
	override := format_section_override(&default, "text-color")
	return override.(Property_Expression(Color)) or_else {}
}

// A state whose `labelColor` is "red". Release it with
// `support.arc_release`.
label_color_state :: proc() -> ^Shared_Global_State_Map {
	global_state_map := sorted_map_from_slices(
		[]string{strings.clone("labelColor")},
		[]Feature_Value{Feature_Value(strings.clone("red"))},
		value_object_destroy_key,
		value_object_destroy_value,
	)
	return support.arc_create(
		Shared_Global_State_Map{global_state_map = global_state_map},
		shared_global_state_map_destroy,
	)
}

// The test ends when the expression doesn't parse. Free the result with
// `property_expression_destroy`.
label_color_expression :: proc() -> Property_Expression(Color) {
	json := parse_json(`["to-color", ["global-state", "labelColor"]]`)
	defer serde_json.value_destroy(&json)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	ctx := parsing_context_with_expected(functions, Type_Color{})
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&json)
	parsed, ok := parsing_context_parse_expression(&ctx, &convertible, nil)
	if !ok {
		panic("called `Option::unwrap()` on a `None` value")
	}
	return property_expression_make(Color, parsed)
}

// Free the result with `property_value_destroy`.
feature_color :: proc() -> Property_Value(Color) {
	return property_expression_from_expr(Color, to_color(string_(get_str("color"), nil), nil))
}

// A section's `text-color` wins; elsewhere the layer's own value shows,
// with the global state it captured where the evaluation carries none.
@(test)
tests__text_color_overrides__a_section_overrides_the_layers_text_color :: proc(t: ^testing.T) {
	testkit.begin(t)
	red_feature := stub_geometry_tile_feature_make(property_map({{"color", Feature_Value("red")}}))
	defer stub_geometry_tile_feature_destroy(&red_feature)
	blue_section := expression_value_from_object(
		sorted_map_from_slices(
			[]string{strings.clone("text-color")},
			[]Expression_Value{COLOR_BLUE},
			destroy_string,
			destroy_expression_value,
		),
	)
	defer expression_value_destroy(&blue_section)
	plain := Evaluation_Context {
		feature = &red_feature.geometry_tile_feature,
	}
	in_section := plain
	in_section.formatted_section = &blue_section

	captured := label_color_expression()
	property_expression_base_capture_global_state(&captured.base, label_color_state())
	Case :: struct {
		default:     Property_Value(Color),
		plain_color: Color,
	}
	cases := [?]Case {
		{Property_Value(Color)(COLOR_GREEN), COLOR_GREEN},
		{feature_color(), COLOR_RED},
		{Property_Value(Color)(captured), COLOR_RED},
	}
	for c in cases {
		expression := text_color_override(c.default)
		defer property_expression_destroy(&expression)
		testing.expect_value(t, property_expression_evaluate(&expression, &plain, Color{}), c.plain_color)
		testing.expect_value(t, property_expression_evaluate(&expression, &in_section, Color{}), COLOR_BLUE)
	}

	// An override reads each feature's section, even over a constant.
	constant := text_color_override(Property_Value(Color)(COLOR_GREEN))
	defer property_expression_destroy(&constant)
	testing.expect_value(t, property_expression_base_dependencies(&constant.base), Dependencies{.Override, .Feature})
}

@(test)
tests__text_color_overrides__overrides_differ_by_their_default_and_property :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Takes ownership of `default`; free the result with `property_value_destroy`.
	override_of :: proc(default: Property_Value(Color), property: string) -> Property_Value(Color) {
		default := default
		defer property_value_destroy(&default)
		return format_section_override(&default, property)
	}
	red_text := override_of(COLOR_RED, "text-color")
	defer property_value_destroy(&red_text)
	green_text := override_of(COLOR_GREEN, "text-color")
	defer property_value_destroy(&green_text)
	testing.expect(t, !property_value_equal(&red_text, &green_text))
	green_halo := override_of(COLOR_GREEN, "text-halo-color")
	testing.expect(t, !property_value_equal(&green_text, &green_halo))
	property_value_destroy(&green_halo)
	red_by_feature := override_of(feature_color(), "text-color")
	testing.expect(t, !property_value_equal(&red_text, &red_by_feature))
	property_value_destroy(&red_by_feature)
	red_again := override_of(COLOR_RED, "text-color")
	testing.expect(t, property_value_equal(&red_text, &red_again))
	property_value_destroy(&red_again)
}

// A `text-field` whose section overrides `text-color`. Free it with
// `symbol_layout_properties_destroy`.
overridden_text_field :: proc() -> Symbol_Layout_Properties(.Unevaluated) {
	formatted := formatted_from_plain("")
	append(
		&formatted.sections,
		Formatted_Section {
			text = strings.clone("section text"),
			font_scale = nil,
			font_stack = nil,
			text_color = COLOR_GREEN,
		},
	)
	// Every other property is undefined.
	return Symbol_Layout_Properties(.Unevaluated){text_field = Property_Value(Formatted)(formatted)}
}

// A `text-field` overrides `text-color` where a section of it sets one: a
// constant's section, a `format` section, or one nested in another
// expression.
@(test)
tests__text_color_overrides__a_text_field_overrides_text_color_where_a_section_sets_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Free the result with `property_value_destroy`.
	field :: proc(json_: string) -> Property_Value(Formatted) {
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		parsed := parse_json(json_)
		defer serde_json.value_destroy(&parsed)
		convertible := convertible_from_t(&parsed)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		result, ok := convert_property_value(
			Formatted,
			&convertible,
			&error,
			Parse_Options {
				allow_data_expressions = true,
				convert_tokens = false,
				interpolated = value_converter_interpolated(Formatted),
			},
			functions,
		)
		if !ok {
			fmt.panicf("%s: %s", json_, error.message)
		}
		return result
	}
	overrides_value :: proc(value: ^Property_Value(Formatted)) -> bool {
		return symbol_layer_paint_property_overrides_has_overrides(property_value_as_formatted_value(value))
	}
	overrides_evaluated :: proc(value: ^Evaluated(Formatted)) -> bool {
		return symbol_layer_paint_property_overrides_has_overrides(evaluated_as_formatted_value(value))
	}
	undefined := Property_Value(Formatted)(Property_Value_Undefined{})
	testing.expect(t, !overrides_value(&undefined))
	plain := Property_Value(Formatted)(formatted_from_plain(""))
	testing.expect(t, !overrides_value(&plain))
	property_value_destroy(&plain)
	overridden := overridden_text_field()
	testing.expect(t, overrides_value(&overridden.text_field))
	symbol_layout_properties_destroy(&overridden)
	Case :: struct {
		json:     string,
		expected: bool,
	}
	cases := [?]Case {
		{`["format", ["get", "name"], {}]`, false},
		{`["format", ["get", "name"], {"text-color": "red"}]`, true},
		{`["match", ["get", "x"], "a", ["format", "first", {}], ["format", "second", {"text-color": "blue"}]]`, true},
		{`["match", ["get", "x"], "a", ["format", "first", {}], ["format", "second", {}]]`, false},
	}
	for c in cases {
		value := field(c.json)
		defer property_value_destroy(&value)
		testing.expectf(t, overrides_value(&value) == c.expected, "%s", c.json)
		expression := property_value_as_expression(&value)
		if !testing.expect(t, expression != nil, "an expression") {
			return
		}
		evaluated := per_feature_formatted(property_expression_clone(expression))
		testing.expectf(t, overrides_evaluated(&evaluated) == c.expected, "%s evaluated", c.json)
		evaluated_destroy(&evaluated)
	}
}

// Takes ownership of `expression`; free the result with `evaluated_destroy`.
per_feature_formatted :: proc(expression: Property_Expression(Formatted)) -> Evaluated(Formatted) {
	return Evaluated_Per_Feature(Formatted){expression = expression, default = Formatted{}}
}

// While a section may override it, a change of the paint `text-color` is a
// layout change.
@(test)
tests__text_color_overrides__an_overridable_text_color_change_is_a_layout_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	text_color :: proc(color: Color) -> Transitionable_Value(Property_Value(Color)) {
		return {value = Property_Value(Color)(color)}
	}
	current := layer_style_create(&symbol_style_layer_type, "", "")
	defer erased_layer_style_release(&current.erased_layer_style)
	updated := layer_style_clone(current)
	defer erased_layer_style_release(&updated.erased_layer_style)
	transitionable_value_destroy(&current.paint.text_color)
	current.paint.text_color = text_color(COLOR_GREEN)
	transitionable_value_destroy(&updated.paint.text_color)
	updated.paint.text_color = text_color(COLOR_GREEN)
	testing.expect(t, !layout_properties_differ(current, updated, true))
	transitionable_value_destroy(&current.paint.text_color)
	current.paint.text_color = text_color(COLOR_RED)
	testing.expect(t, layout_properties_differ(current, updated, true))
	testing.expect(t, !layout_properties_differ(current, updated, false))
}

// A `text-color` that reads only global state, evaluated to a constant,
// keeps that dependency, its keys and the state under the override.
@(test)
tests__text_color_overrides__an_overridden_global_state_text_color_keeps_its_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	style := layer_style_create(&symbol_style_layer_type, "", "")
	defer erased_layer_style_release(&style.erased_layer_style)
	style.layout = overridden_text_field()
	style.paint.text_color.value = Property_Value(Color)(label_color_expression())
	parameters := property_evaluation_parameters_make(0.0)
	defer property_evaluation_parameters_destroy(&parameters)
	parameters.global_state = label_color_state()
	overridden, changed := symbol_paint_for_evaluation(style)
	defer symbol_paint_properties_destroy(&overridden)
	testing.expect(t, changed)
	transitioning := symbol_paint_properties_untransitioned(&overridden)
	defer symbol_paint_properties_destroy(&transitioning)
	previous: Symbol_Paint_Properties(.Possibly_Evaluated)
	paint := symbol_paint_properties_evaluate_with_previous(&transitioning, &parameters, &previous)
	defer symbol_paint_properties_destroy(&paint)

	per_feature_value, ok := &paint.text_color.(Evaluated_Per_Feature(Color))
	if !testing.expectf(t, ok, "not per feature: %v", paint.text_color) {
		return
	}
	expression := &per_feature_value.expression
	testing.expect(t, .Global_State in property_expression_base_dependencies(&expression.base))
	expected_refs := sorted_set_from_slice([]string{strings.clone("labelColor")}, destroy_string)
	defer sorted_set_destroy(&expected_refs)
	refs := property_expression_base_global_state_refs(&expression.base)
	testing.expect(t, refs != nil && sorted_set_equal(refs, &expected_refs))
	feature := stub_geometry_tile_feature_make(property_map({}))
	defer stub_geometry_tile_feature_destroy(&feature)
	cx := Evaluation_Context {
		zoom    = 0.0,
		feature = &feature.geometry_tile_feature,
	}
	testing.expect_value(t, property_expression_evaluate(expression, &cx, COLOR_BLACK), COLOR_RED)
}
