package mln_third_party_opening_hours_syntax

import "core:fmt"
import "core:strings"
import "mln:support"

@(private = "file")
REPORT_ISSUE_LINK :: "https://github.com/remi-dupre/opening-hours-rs/issues"

// Why an expression was refused; nil is success. An `Error_Syntax` points at
// temp memory: format it before the temp allocator is reset.
Error :: union {
	Error_Syntax,
	Error_Unsupported,
	Error_Overflow,
	Error_Invalid_Extended_Time,
	Error_Inverted_Year_Range,
	Error_Inverted_Week_Range,
	Error_Grammar_Unexpected_Token,
	Error_Grammar_Logic,
}

// The expression does not match the grammar of
// <https://wiki.openstreetmap.org/wiki/Key:opening_hours/specification>.
Error_Syntax :: distinct Pest_Error

// The expression uses a feature that is not supported: its description.
Error_Unsupported :: distinct string

// A number outside its bounds.
Error_Overflow :: struct {
	value:           i16,
	expected_bounds: support.Range_Inclusive(i16),
}

// A time beyond 48:00, or with more than 59 minutes.
Error_Invalid_Extended_Time :: struct {
	hour:    u8,
	minutes: u8,
}

// A year range that starts after it ends.
Error_Inverted_Year_Range :: struct {
	start: Year,
	end:   Year,
	step:  u16,
}

// A week range that starts after it ends.
Error_Inverted_Week_Range :: struct {
	start: Week_Num,
	end:   Week_Num,
	step:  u8,
}

// The builder met a rule that the grammar does not allow there: a mistake in
// this package.
Error_Grammar_Unexpected_Token :: struct {
	rule:       Rule,
	unexpected: Rule,
}

// The builder met a rule that the grammar does not allow there: a mistake in
// this package.
Error_Grammar_Logic :: struct {
	rule:      Rule,
	invariant: string,
}

// Whether the error is a mistake in this package rather than in the expression.
error_is_implementation_error :: proc(self: Error) -> bool {
	switch _ in self {
	case Error_Grammar_Unexpected_Token, Error_Grammar_Logic:
		return true
	case Error_Syntax,
	     Error_Unsupported,
	     Error_Overflow,
	     Error_Invalid_Extended_Time,
	     Error_Inverted_Year_Range,
	     Error_Inverted_Week_Range:
		return false
	}
	return false
}

// Writes the text of the error, nothing for nil.
error_format :: proc(b: ^strings.Builder, self: Error) {
	switch e in self {
	case Error_Syntax:
		pest_error_format(b, Pest_Error(e))
	case Error_Unsupported:
		fmt.sbprintf(b, "using an unsupported feature: %s", string(e))
	case Error_Invalid_Extended_Time:
		fmt.sbprintf(b, "invalid extended time for %02d:%02d", e.hour, e.minutes)
	case Error_Overflow:
		fmt.sbprintf(
			b,
			"%d is too large: expected a value between %d and %d",
			e.value,
			e.expected_bounds.start,
			e.expected_bounds.end,
		)
	case Error_Inverted_Year_Range:
		fmt.sbprintf(b, "Inverted year ranges are ambiguous, do you mean '%d-%d'?", i32(e.end), i32(e.start))
	case Error_Inverted_Week_Range:
		fmt.sbprintf(b, "Inverted week ranges are ambiguous, do you mean '%d-%d'?", u8(e.end), u8(e.start))
	case Error_Grammar_Unexpected_Token:
		fmt.sbprintf(
			b,
			"Library implementation error in %s: found unexpected child %s. ",
			rule_debug_names[e.rule],
			rule_debug_names[e.unexpected],
		)

		fmt.sbprintf(b, "Please report an issue at %s.", REPORT_ISSUE_LINK)
	case Error_Grammar_Logic:
		fmt.sbprintf(b, "Library implementation error in %s: %s. ", rule_debug_names[e.rule], e.invariant)
		fmt.sbprintf(b, "Please report an issue at %s.", REPORT_ISSUE_LINK)
	}
}

// Writes the variant and fields of the error, as `Syntax(..)` or `Overflow {
// value: 300, .. }`. Writes nothing for nil.
error_debug_format :: proc(b: ^strings.Builder, self: Error) {
	switch e in self {
	case Error_Syntax:
		strings.write_string(b, "Syntax(")
		pest_error_debug_format(b, Pest_Error(e))
		strings.write_byte(b, ')')
	case Error_Unsupported:
		strings.write_string(b, "Unsupported(")
		support.write_rust_debug_str(b, string(e))
		strings.write_byte(b, ')')
	case Error_Overflow:
		fmt.sbprintf(
			b,
			"Overflow {{ value: %d, expected_bounds: %d..=%d }",
			e.value,
			e.expected_bounds.start,
			e.expected_bounds.end,
		)
	case Error_Invalid_Extended_Time:
		fmt.sbprintf(b, "InvalidExtendedTime {{ hour: %d, minutes: %d }", e.hour, e.minutes)
	case Error_Inverted_Year_Range:
		fmt.sbprintf(
			b,
			"InvertedYearRange {{ start: Year(%d), end: Year(%d), step: %d }",
			i32(e.start),
			i32(e.end),
			e.step,
		)
	case Error_Inverted_Week_Range:
		fmt.sbprintf(
			b,
			"InvertedWeekRange {{ start: WeekNum(%d), end: WeekNum(%d), step: %d }",
			u8(e.start),
			u8(e.end),
			e.step,
		)
	case Error_Grammar_Unexpected_Token:
		fmt.sbprintf(
			b,
			"GrammarUnexpectedToken {{ rule: %s, unexpected: %s }",
			rule_debug_names[e.rule],
			rule_debug_names[e.unexpected],
		)
	case Error_Grammar_Logic:
		fmt.sbprintf(b, "GrammarLogic {{ rule: %s, invariant: ", rule_debug_names[e.rule])
		support.write_rust_debug_str(b, e.invariant)
		strings.write_string(b, " }")
	}
}

@(private)
err_empty :: proc(rule: Rule) -> Error {
	return Error_Grammar_Logic{rule = rule, invariant = "cannot be empty"}
}
