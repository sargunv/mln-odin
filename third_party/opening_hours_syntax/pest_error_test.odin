#+test
#+private file
package mln_third_party_opening_hours_syntax

// The rules 1 ..= 6 of the grammar (`input_opening_hours` ..=
// `additional_rule_separator`) stand for any rules here.

import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
port__pest_error__tests__display_parsing_error_mixed :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab\ncd\nef"
	pos, pos_ok := position_make(input, 4)
	if !testing.expect(t, pos_ok) {
		return
	}
	error := pest_error_make_from_pos(
		Pest_Error_Variant_Parsing_Error {
			positives = []Rule{.Input_Opening_Hours, .Opening_Hours, .Rule_Sequence},
			negatives = []Rule{.Any_Rule_Separator, .Normal_Rule_Separator, .Additional_Rule_Separator},
		},
		pos,
	)

	text := strings.builder_make(context.temp_allocator)
	pest_error_format(&text, error)
	expected := strings.join(
		{
			" --> 2:2",
			"  |",
			"2 | cd",
			"  |  ^---",
			"  |",
			"  = unexpected any_rule_separator, normal_rule_separator, or additional_rule_separator; expected input_opening_hours, opening_hours, or rule_sequence",
		},
		"\n",
		context.temp_allocator,
	)
	testing.expect_value(t, strings.to_string(text), expected)
}

@(test)
port__pest_error__tests__display_parsing_error_positives :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab\ncd\nef"
	pos, pos_ok := position_make(input, 4)
	if !testing.expect(t, pos_ok) {
		return
	}
	error := pest_error_make_from_pos(
		Pest_Error_Variant_Parsing_Error {
			positives = []Rule{.Input_Opening_Hours, .Opening_Hours},
			negatives = []Rule{},
		},
		pos,
	)

	text := strings.builder_make(context.temp_allocator)
	pest_error_format(&text, error)
	expected := strings.join(
		{" --> 2:2", "  |", "2 | cd", "  |  ^---", "  |", "  = expected input_opening_hours or opening_hours"},
		"\n",
		context.temp_allocator,
	)
	testing.expect_value(t, strings.to_string(text), expected)
}

@(test)
port__pest_error__tests__display_parsing_error_negatives :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab\ncd\nef"
	pos, pos_ok := position_make(input, 4)
	if !testing.expect(t, pos_ok) {
		return
	}
	error := pest_error_make_from_pos(
		Pest_Error_Variant_Parsing_Error {
			positives = []Rule{},
			negatives = []Rule{.Any_Rule_Separator, .Normal_Rule_Separator, .Additional_Rule_Separator},
		},
		pos,
	)

	text := strings.builder_make(context.temp_allocator)
	pest_error_format(&text, error)
	expected := strings.join(
		{
			" --> 2:2",
			"  |",
			"2 | cd",
			"  |  ^---",
			"  |",
			"  = unexpected any_rule_separator, normal_rule_separator, or additional_rule_separator",
		},
		"\n",
		context.temp_allocator,
	)
	testing.expect_value(t, strings.to_string(text), expected)
}

@(test)
port__pest_error__tests__display_parsing_error_unknown :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := "ab\ncd\nef"
	pos, pos_ok := position_make(input, 4)
	if !testing.expect(t, pos_ok) {
		return
	}
	error := pest_error_make_from_pos(
		Pest_Error_Variant_Parsing_Error{positives = []Rule{}, negatives = []Rule{}},
		pos,
	)

	text := strings.builder_make(context.temp_allocator)
	pest_error_format(&text, error)
	expected := strings.join(
		{" --> 2:2", "  |", "2 | cd", "  |  ^---", "  |", "  = unknown parsing error"},
		"\n",
		context.temp_allocator,
	)
	testing.expect_value(t, strings.to_string(text), expected)
}
