#+test
#+private file
package mln_style

import "core:testing"
import "mln:support"
import "mln:support/testkit"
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

// The style spec copy that style-codegen generates from, which lies outside
// this package, so the test carries it rather than reading it where it runs.
V8_JSON :: #load("../upstream/tools/style-codegen/v8.json", string)

@(test)
expression__tests__parse__every_operator_of_the_style_spec_is_an_expression :: proc(t: ^testing.T) {
	testkit.begin(t)
	spec := json_(V8_JSON)
	operators, is_object := serde_json.value_index(
		serde_json.value_index(spec, "expression_name"),
		"values",
	).(serde_json.Object)
	if !testing.expect(t, is_object, "expression_name.values") {
		return
	}
	for member in operators {
		document := serde_json.json_array(member.key, allocator = context.temp_allocator)
		convertible := convertible_from_t(&document)
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		want := !has_left_out_operator(member.key)
		testing.expectf(t, is_expression(&convertible, functions) == want, "%s", member.key)
	}
}

// Forms the style spec doesn't define are parse errors, and a global
// state's name is a string literal, not an expression that makes one.
@(test)
expression__tests__parse__forms_outside_the_spec_fail_to_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	for text in ([]string{`["image", "a", "b"]`, `["array", "image", ["literal", []]]`, `["global-state", ["literal", "a"]]`, `["global-state", ["get", "key"]]`}) {
		document := json_(text)
		expression, err := parse_expression(&document)
		if err == nil {
			support.arc_release(expression)
		}
		testing.expectf(t, err != nil, "%s", json_text(document))
	}
}

// Parsing folds an expression to a literal when nothing it reads can change
// between evaluations.
@(test)
expression__tests__parse__constant_expressions_fold_to_literals :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		document: string,
		folds:    bool,
	}
	for c in ([]Case{{`["+", 1, ["*", 2, 3]]`, true}, {`["semiliteral", [1, ["+", 2, 3]]]`, true}, {`["global-state", "showLabels"]`, false}, {`["resolved-locale", ["collator", {"locale": "de"}]]`, false}, {`["image", "airport-11"]`, false}}) {
		if has_left_out_operator(c.document) {
			continue
		}
		document := json_(c.document)
		expression, err := parse_expression(&document)
		if !testing.expectf(t, err == nil, "%s: %v", json_text(document), err) {
			continue
		}
		defer support.arc_release(expression)
		testing.expectf(t, (expr_literal_value(&expression.expr) != nil) == c.folds, "%s", json_text(document))
	}
}

// `at`, `index-of` and `slice` parse every operand before they fail, and
// report the errors of each: a later operand neither drops an earlier one's
// error nor fails for it.
@(test)
expression__tests__parse__every_operands_errors_are_reported_and_no_others :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	unknown :: `Unknown expression "nope". If you wanted a literal array, use ["literal", [...]].`
	not_a_number :: "Expected number but found string instead."
	Reported :: struct {
		key:     string,
		message: string,
	}
	Case :: struct {
		document: string,
		errors:   []Reported,
	}
	for c in ([]Case{{`["at", "x", ["get", "a"]]`, {{"[1]", not_a_number}}}, {`["index-of", ["nope"], ["get", "a"]]`, {{"[1][0]", unknown}}}, {`["slice", ["nope"], ["get", "a"]]`, {{"[1][0]", unknown}}}, {`["index-of", ["nope"], ["concat", ["number-format", 1, {}]]]`, {{"[1][0]", unknown}}}, {`["slice", ["nope"], "x"]`, {{"[1][0]", unknown}, {"[2]", not_a_number}}}}) {
		if has_left_out_operator(c.document) {
			continue
		}
		document := json_(c.document)
		functions := functions_with_builtins()
		ctx := parsing_context_make(functions)
		support.arc_release(functions)
		defer parsing_context_destroy(&ctx)
		convertible := convertible_from_t(&document)
		expression, ok := parsing_context_parse_expression(&ctx, &convertible, nil)
		if ok {
			support.arc_release(expression)
		}
		testing.expectf(t, !ok, "%s", json_text(document))
		reported := parsing_context_errors(&ctx, context.temp_allocator)
		same := len(reported) == len(c.errors)
		for error, i in reported {
			if !same {
				break
			}
			same = error.key == c.errors[i].key && error.message == c.errors[i].message
		}
		testing.expectf(t, same, "%s: %v", json_text(document), reported)
	}
}

// A padding that constant folding made a literal keeps its type through
// JSON where nothing expects a padding, as beside a branch that is one
// only when it is evaluated.
@(test)
expression__tests__parse__a_folded_padding_is_a_padding_again_after_a_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	document := json_(`["to-string", ["case", ["has", "x"], ["to-padding", 4], ["to-padding", ["get", "p"]]]]`)
	expression, err := parse_expression(&document)
	if !testing.expectf(t, err == nil, "%v", err) {
		return
	}
	serialized := expr_serialize(&expression.expr)
	support.arc_release(expression)
	defer feature_value_destroy(&serialized)
	functions := functions_with_builtins()
	ctx := parsing_context_make(functions)
	support.arc_release(functions)
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&serialized)
	reparsed, ok := parsing_context_parse_expression(&ctx, &convertible, nil)
	if !ok {
		testing.fail_now(t, parsing_context_combined_errors(&ctx, context.temp_allocator))
	}
	defer support.arc_release(reparsed)
	reserialized := expr_serialize(&reparsed.expr)
	defer feature_value_destroy(&reserialized)
	testing.expect(t, feature_value_equal(&reserialized, &serialized))
}
