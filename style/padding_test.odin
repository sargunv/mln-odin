#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
padding__tests__values_expand_in_css_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, padding_from_values({1.0}), Maybe(Padding)(padding_uniform(1.0)))
	testing.expect_value(
		t,
		padding_from_values({1.0, 2.0}),
		Maybe(Padding)(Padding{top = 1.0, right = 2.0, bottom = 1.0, left = 2.0}),
	)
	testing.expect_value(
		t,
		padding_from_values({1.0, 2.0, 3.0}),
		Maybe(Padding)(Padding{top = 1.0, right = 2.0, bottom = 3.0, left = 2.0}),
	)
	testing.expect_value(
		t,
		padding_from_values({1.0, 2.0, 3.0, 4.0}),
		Maybe(Padding)(Padding{top = 1.0, right = 2.0, bottom = 3.0, left = 4.0}),
	)
	testing.expect(t, padding_from_values({}) == nil)
	five := [5]f32{1.0, 1.0, 1.0, 1.0, 1.0}
	testing.expect(t, padding_from_values(five[:]) == nil)
}

@(test)
padding__tests__scales_each_side_and_is_nonzero_when_any_side_is :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		padding_mul(Padding{top = 1.0, right = 2.0, bottom = 3.0, left = 4.0}, 2.0),
		Padding{top = 2.0, right = 4.0, bottom = 6.0, left = 8.0},
	)
	testing.expect(t, !padding_is_nonzero(padding_uniform(0.0)))
	testing.expect(t, padding_is_nonzero(Padding{left = 1.0}))
}

// Padding interpolates side by side, after a number or a shorter array
// expands to four sides. Returns memory from `context.allocator`; free it with
// `property_expression_destroy`.
expression :: proc(
	t: ^testing.T,
	json_: string,
	loc := #caller_location,
) -> (
	out: Property_Expression(Padding),
	ok: bool,
) {
	value, parse_err := serde_json.from_str(json_, context.temp_allocator)
	if !testing.expect_value(t, parse_err, nil, loc = loc) {
		return
	}
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	convertible := convertible_from_t(&value)
	converted, converted_ok := convert_property_value(
		Padding,
		&convertible,
		&error,
		Parse_Options{allow_data_expressions = true, convert_tokens = false, interpolated = true},
		functions,
	)
	if !testing.expectf(t, converted_ok, "%s: %s", json_, error.message, loc = loc) {
		return
	}
	defer property_value_destroy(&converted)
	as_expression := property_value_as_expression(&converted)
	if !testing.expect(t, as_expression != nil, "not an expression", loc = loc) {
		return
	}
	return property_expression_clone(as_expression), true
}

@(test)
padding__tests__interpolates_each_side_after_expanding :: proc(t: ^testing.T) {
	testkit.begin(t)
	to_padding := `["interpolate", ["linear"], ["zoom"], 0, ["to-padding", 0], 1, ["to-padding", ["literal", [8, 16, -32]]]]`
	function := `{"type": "exponential", "stops": [[1, 2], [11, [2, 5, 2, 7]]]}`
	cases := [?]struct {
		json:    string,
		zoom:    f64,
		padding: Padding,
	} {
		{to_padding, 0.5, Padding{top = 4.0, right = 8.0, bottom = -16.0, left = 8.0}},
		{function, 0.0, padding_uniform(2.0)},
		{function, 5.0, Padding{top = 2.0, right = 3.2, bottom = 2.0, left = 4.0}},
		{function, 11.0, Padding{top = 2.0, right = 5.0, bottom = 2.0, left = 7.0}},
	}
	for c in cases {
		expr, ok := expression(t, c.json)
		if !ok {
			return
		}
		defer property_expression_destroy(&expr)
		evaluation_context := Evaluation_Context {
			zoom = c.zoom,
		}
		testing.expectf(
			t,
			property_expression_evaluate(&expr, &evaluation_context, Padding{}) == c.padding,
			"%s at %v",
			c.json,
			c.zoom,
		)
	}
}

// An identity function expands the feature's value as CSS does, and a
// feature without the property, or with one that isn't a padding, takes
// the function's default.
@(test)
padding__tests__identity_function_expands_the_feature_value_or_takes_its_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	expr, ok := expression(t, `{"type": "identity", "property": "foo", "default": [3, 7, 9, 11]}`)
	if !ok {
		return
	}
	defer property_expression_destroy(&expr)
	numbers :: proc(values: []f64) -> Feature_Value {
		array := make([dynamic]Feature_Value, 0, len(values), context.temp_allocator)
		for v in values {
			append(&array, Feature_Value(v))
		}
		return array
	}
	// By row; each row's properties are built when its turn comes.
	paddings := [4]Padding {
		Padding{top = 2.0, right = 4.0, bottom = 6.0, left = 4.0},
		padding_uniform(3.0),
		Padding{top = 3.0, right = 7.0, bottom = 9.0, left = 11.0},
		Padding{top = 3.0, right = 7.0, bottom = 9.0, left = 11.0},
	}
	for padding, row in paddings {
		properties: Value_Object
		switch row {
		case 0:
			properties = property_map({{"foo", numbers({2.0, 4.0, 6.0})}})
		case 1:
			properties = property_map({{"foo", Feature_Value(f64(3.0))}})
		case 2:
			properties = property_map({{"foo", Feature_Value("wide")}})
		case:
			properties = property_map({})
		}
		feature := stub_geometry_tile_feature_make(properties)
		defer stub_geometry_tile_feature_destroy(&feature)
		evaluation_context := Evaluation_Context {
			zoom    = 0.0,
			feature = &feature.geometry_tile_feature,
		}
		testing.expectf(
			t,
			property_expression_evaluate(&expr, &evaluation_context, Padding{}) == padding,
			"properties of row %d",
			row,
		)
	}
}

// A number pads every side; an array of one to four numbers pads the
// sides in CSS's order.
@(test)
padding__tests__style_json_converts_in_css_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The padding, or the error's message (in temp memory).
	convert :: proc(t: ^testing.T, json_: string) -> (padding: Padding, message: string, ok: bool) {
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		value, parse_err := serde_json.from_str(json_, context.temp_allocator)
		if !testing.expect_value(t, parse_err, nil) {
			return
		}
		convertible := convertible_from_t(&value)
		converted, converted_ok := padding_convert(Padding, &convertible, &error)
		if !converted_ok {
			return {}, strings.clone(error.message, context.temp_allocator), false
		}
		return converted, "", true
	}
	cases := [?]struct {
		json:     string,
		expected: Padding,
	} {
		{"3", Padding{top = 3.0, right = 3.0, bottom = 3.0, left = 3.0}},
		{"[3.5, 4.5]", Padding{top = 3.5, right = 4.5, bottom = 3.5, left = 4.5}},
		{"[2, 3, 1]", Padding{top = 2.0, right = 3.0, bottom = 1.0, left = 3.0}},
		{"[-2.5, -3.5, -1.0, -0.5]", Padding{top = -2.5, right = -3.5, bottom = -1.0, left = -0.5}},
	}
	for c in cases {
		padding, _, ok := convert(t, c.json)
		testing.expectf(t, ok && padding == c.expected, "%s", c.json)
	}
	error := "value must be a number or an array of numbers (between 1 and 4 elements)"
	for json in ([?]string{"null", "false", "[]", "[1, 2, 3, 4, 5]", "[true, false]", "[null]", `{"foo": 1}`}) {
		_, message, ok := convert(t, json)
		testing.expectf(t, !ok && message == error, "%s", json)
	}
}

@(test)
port__padding__each_side_counts_and_serializes_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	for side in ([]Padding{{top = 1}, {right = 1}, {bottom = 1}, {left = 1}}) {
		testing.expectf(t, padding_is_nonzero(side), "%v", side)
	}
	value := padding_serialize(Padding{top = 1, right = 2, bottom = 3.5, left = 0.1})
	defer feature_value_destroy(&value)
	b := strings.builder_make(context.temp_allocator)
	feature_value_debug_format(&b, &value)
	testing.expect_value(
		t,
		strings.to_string(b),
		"Array([Double(1.0), Double(2.0), Double(3.5), Double(0.10000000149011612)])",
	)
}
