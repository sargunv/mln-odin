#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// `text` as JSON, in temp memory; the test fails when it isn't JSON.
json_ :: proc(t: ^testing.T, text: string, loc := #caller_location) -> serde_json.Value {
	value, err := serde_json.from_str(text, context.temp_allocator)
	testing.expectf(t, err == nil, "%s: %v", text, err, loc = loc)
	return value
}

// The collection `text` converts to, or the conversion error's message (in
// temp memory). Free the collection with
// `variable_anchor_offset_collection_destroy`.
parse :: proc(
	t: ^testing.T,
	text: string,
	loc := #caller_location,
) -> (
	value: Variable_Anchor_Offset_Collection,
	message: Maybe(string),
) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	json_value := json_(t, text, loc)
	convertible := convertible_from_t(&json_value)
	ok: bool
	if value, ok = variable_anchor_offset_collection_convert(Variable_Anchor_Offset_Collection, &convertible, &error);
	   !ok {
		return {}, strings.clone(error.message, context.temp_allocator)
	}
	return value, nil
}

// An anchor and its offset, as `collection` takes them.
Collection_Pair :: struct {
	anchor: Symbol_Anchor_Type,
	offset: [2]f32,
}

// Free it with `variable_anchor_offset_collection_destroy`.
collection :: proc(pairs: []Collection_Pair) -> Variable_Anchor_Offset_Collection {
	values := make([dynamic]Anchor_Offset_Pair, 0, len(pairs))
	for pair in pairs {
		append(&values, Anchor_Offset_Pair{anchor_type = pair.anchor, offset = pair.offset})
	}
	return Variable_Anchor_Offset_Collection{anchor_offsets = values}
}

// The collection's text, in temp memory.
display :: proc(c_: ^Variable_Anchor_Offset_Collection) -> string {
	b := strings.builder_make(context.temp_allocator)
	variable_anchor_offset_collection_format(&b, c_)
	return strings.to_string(b)
}

@(test)
types__variable_anchor_offset_collection__tests__an_anchor_without_an_offset_has_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := make([dynamic]Anchor_Offset_Pair, 0, 2)
	append(&values, Anchor_Offset_Pair{anchor_type = .Top, offset = {1.0, 2.0}})
	append(&values, Anchor_Offset_Pair{anchor_type = .Left, offset = {3.0, 4.0}})
	c := Variable_Anchor_Offset_Collection {
		anchor_offsets = values,
	}
	defer variable_anchor_offset_collection_destroy(&c)
	testing.expect_value(t, variable_anchor_offset_collection_offset_by_anchor(&c, .Left), [2]f32{3.0, 4.0})
	testing.expect_value(t, variable_anchor_offset_collection_offset_by_anchor(&c, .Bottom), [2]f32{0.0, 0.0})
	testing.expect_value(t, display(&c), `["top",[1,2],"left",[3,4]]`)
}

@(test)
types__variable_anchor_offset_collection__tests__converts_and_writes_back_anchor_offset_pairs :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := `["left",[1,2],"top",[0,0]]`
	parsed, parse_message := parse(t, text)
	defer variable_anchor_offset_collection_destroy(&parsed)
	if !testing.expect_value(t, parse_message, nil) {
		return
	}
	expected := collection({{.Left, {1.0, 2.0}}, {.Top, {0.0, 0.0}}})
	defer variable_anchor_offset_collection_destroy(&expected)
	testing.expect(t, variable_anchor_offset_collection_equal(&parsed, &expected))
	testing.expect_value(t, display(&parsed), text)
	cases := [?]struct {
		text:    string,
		message: string,
	} {
		{"{}", "value must be an array"},
		{"[]", "array must contain an even number of elements"},
		{`["test", [1, 2]]`, "anchor must be a valid anchor value"},
		{`["top", "left"]`, "anchor offset must be an array"},
		{`["top", [1, 2, 3]]`, "anchor offset must have two elements"},
		{`["top", ["test", "test"]]`, "anchor offset must have two numbers"},
	}
	for c in cases {
		value, message := parse(t, c.text)
		defer variable_anchor_offset_collection_destroy(&value)
		got, failed := message.?
		testing.expectf(t, failed && got == c.message, "%s", c.text)
	}
}

// An expression's literal collections fail to parse with a message
// that names the bad value.
@(test)
types__variable_anchor_offset_collection__tests__converts_an_expression_of_collections :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The property value that a text converts to, or the conversion error's
	// message (in temp memory). Free the value with `property_value_destroy`.
	convert :: proc(
		t: ^testing.T,
		text: string,
	) -> (
		value: Property_Value(Variable_Anchor_Offset_Collection),
		message: Maybe(string),
	) {
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		json_value := json_(t, text)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		convertible := convertible_from_t(&json_value)
		ok: bool
		if value, ok = convert_property_value(
			Variable_Anchor_Offset_Collection,
			&convertible,
			&error,
			Parse_Options{allow_data_expressions = true, convert_tokens = false, interpolated = true},
			functions,
		); !ok {
			return {}, strings.clone(error.message, context.temp_allocator)
		}
		return value, nil
	}
	{
		interpolated, message := convert(
			t,
			`["interpolate", ["linear"], ["zoom"], 0, ["literal", ["left", [0, 0]]], 1, ["literal", ["left", [10, 20]]]]`,
		)
		defer property_value_destroy(&interpolated)
		expression := property_value_as_expression(&interpolated)
		if !testing.expectf(t, message == nil && expression != nil, "%v", message) {
			return
		}
		evaluation_context := Evaluation_Context {
			zoom = 0.5,
		}
		evaluated := property_expression_evaluate(expression, &evaluation_context, Variable_Anchor_Offset_Collection{})
		defer variable_anchor_offset_collection_destroy(&evaluated)
		expected := collection({{.Left, {5.0, 10.0}}})
		defer variable_anchor_offset_collection_destroy(&expected)
		testing.expect(t, variable_anchor_offset_collection_equal(&evaluated, &expected))
	}

	cases := [?]struct {
		start:   string,
		message: string,
	} {
		{
			`["left"]`,
			`[4]: Invalid variableAnchorOffset value ["left"]: expected an array containing an even number of values.`,
		},
		{
			`["left", [10]]`,
			`[4]: Invalid variableAnchorOffset value ["left",[10]]: expected a string value as the first and an array with two elements as the second element of each pair.`,
		},
		{
			`["test", [0, 0]]`,
			`[4]: Invalid variableAnchorOffsetCollection value ["test",[0,0]]: unknown anchor type 'test'`,
		},
	}
	for c in cases {
		text := strings.concatenate(
			{
				`["interpolate", ["linear"], ["zoom"], 0, ["literal", `,
				c.start,
				`], 1, ["literal", ["left", [10, 20]]]]`,
			},
			context.temp_allocator,
		)
		value, message := convert(t, text)
		defer property_value_destroy(&value)
		got, failed := message.?
		testing.expectf(t, failed && got == c.message, "%s", c.start)
	}
}

@(test)
types__variable_anchor_offset_collection__tests__interpolates_the_offsets_of_matching_anchors :: proc(t: ^testing.T) {
	testkit.begin(t)
	top, bottom := Symbol_Anchor_Type.Top, Symbol_Anchor_Type.Bottom
	from := collection({{top, {0.0, 0.0}}, {bottom, {2.0, 2.0}}})
	defer variable_anchor_offset_collection_destroy(&from)
	to := collection({{top, {1.0, 1.0}}, {bottom, {4.0, 4.0}}})
	defer variable_anchor_offset_collection_destroy(&to)
	{
		interpolated, err := variable_anchor_offset_collection_interpolate(&from, &to, 0.5)
		defer variable_anchor_offset_collection_destroy(&interpolated)
		expected := collection({{top, {0.5, 0.5}}, {bottom, {3.0, 3.0}}})
		defer variable_anchor_offset_collection_destroy(&expected)
		testing.expect(t, err == nil && variable_anchor_offset_collection_equal(&interpolated, &expected))
	}
	only_top := collection({{top, {0.0, 0.0}}})
	defer variable_anchor_offset_collection_destroy(&only_top)
	only_bottom := collection({{bottom, {1.0, 1.0}}})
	defer variable_anchor_offset_collection_destroy(&only_bottom)
	for other in ([?]^Variable_Anchor_Offset_Collection{&only_bottom, &to}) {
		interpolated, err := variable_anchor_offset_collection_interpolate(&only_top, other, 0.5)
		defer variable_anchor_offset_collection_destroy(&interpolated)
		testing.expectf(t, err != nil, "%s", display(other))
	}
}

// The messages of a failed interpolation, the pairs and the JSON form.
@(test)
port__types__variable_anchor_offset_collection__says_what_differs :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	two := collection({{.Top, {0.1, -2.5e-7}}, {.Bottom_Left, {1e22, 3.0}}})
	none := collection({})
	_, err := variable_anchor_offset_collection_interpolate(&two, &none, 0.5)
	testing.expect_value(
		t,
		err,
		Maybe(string)(
			`Cannot interpolate values of different length. from: ["top",[0.10000000149011612,-2.499999993688107e-7],"bottom-left",[9.999999778196308e+21,3]], to: []`,
		),
	)
	other := collection({{.Top, {0.0, 0.0}}, {.Bottom_Right, {0.0, 0.0}}})
	_, err = variable_anchor_offset_collection_interpolate(&two, &other, 0.5)
	testing.expect_value(
		t,
		err,
		Maybe(string)(
			"Cannot interpolate values containing mismatched anchors. index: 1, from: bottom-left, to: bottom-right",
		),
	)
	testing.expect(t, !variable_anchor_offset_collection_equal(&two, &other))

	// The first of an anchor's pairs is its offset.
	twice := collection({{.Top, {1.0, 2.0}}, {.Top, {3.0, 4.0}}})
	testing.expect_value(t, variable_anchor_offset_collection_offset_by_anchor(&twice, .Top), [2]f32{1.0, 2.0})
	testing.expect(t, variable_anchor_offset_collection_is_empty(&none))
	testing.expect(t, !variable_anchor_offset_collection_is_empty(&twice))
	testing.expect_value(t, len(variable_anchor_offset_collection_iter(&twice)), 2)
	testing.expect_value(t, len(variable_anchor_offset_collection_into_iter(&twice)), 2)

	value := variable_anchor_offset_collection_serialize(&twice)
	b := strings.builder_make()
	feature_value_debug_format(&b, &value)
	testing.expect_value(
		t,
		strings.to_string(b),
		`Array([String("top"), Array([Double(1.0), Double(2.0)]), String("top"), Array([Double(3.0), Double(4.0)])])`,
	)
}
