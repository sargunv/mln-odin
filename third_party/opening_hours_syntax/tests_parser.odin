#+test
#+private file
package mln_third_party_opening_hours_syntax

import "core:fmt"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

parse_valid :: proc(t: ^testing.T, expr: string) {
	result, err := parse(expr)
	defer opening_hours_expression_destroy(&result)
	testing.expectf(t, err == nil, "parser fails on %q", expr)
}

@(test)
port__tests__parser__parse_valid__case_01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "12:00+")
}

@(test)
port__tests__parser__parse_valid__case_02 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "24/7")
}

@(test)
port__tests__parser__parse_valid__case_03 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "dusk-dusk+")
}

@(test)
port__tests__parser__parse_valid__case_04 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "Jun23:30+")
}

@(test)
port__tests__parser__parse_valid__case_05 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "10:00-18:00+")
}

@(test)
port__tests__parser__parse_valid__case_06 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "10:00-18:00/30")
}

@(test)
port__tests__parser__parse_valid__case_07 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "10:00-18:00/01:30")
}

@(test)
port__tests__parser__parse_valid__case_08 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, `Mo-Fr open "ring the bell"`)
}

@(test)
port__tests__parser__parse_valid__case_09 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "Jan Mo[1]-30")
}

@(test)
port__tests__parser__parse_valid__case_10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "2020 Jan week01 Mo 10:00-12:00 open")
}

@(test)
port__tests__parser__parse_valid__case_11_comment :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, `open "comment"`)
}

@(test)
port__tests__parser__parse_valid__case_12_comment :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, `"comment"`)
}

@(test)
port__tests__parser__parse_valid__case_13_comment :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, `24/7 "comment"`)
}

@(test)
port__tests__parser__parse_valid__case_14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "Feb Mo[1] +2 days")
}

@(test)
port__tests__parser__parse_valid__case_15 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "Feb Mo[1],Tu-Fr")
}

@(test)
port__tests__parser__parse_valid__case_16_relaxed :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "4:00-8:00")
}

@(test)
port__tests__parser__parse_valid__case_17_relaxed :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "04:00 - 08:00")
}

@(test)
port__tests__parser__parse_valid__case_18_relaxed :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "4:00 - 8:00")
}

@(test)
port__tests__parser__parse_valid__case_19_relaxed :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_valid(t, "Mo-Fr 10:00-18:00;Sa-Su 10:00-12:00")
}

parse_invalid :: proc(t: ^testing.T, expected_error_variant: string, expr: string) {
	result, err := parse(expr)
	if err == nil {
		opening_hours_expression_destroy(&result)
		testing.fail_now(t, fmt.tprintf("parser should have raised an error on %s", expr))
	}

	display := strings.builder_make(context.temp_allocator)
	error_format(&display, err)
	fmt.printfln("Got expected error: %s", strings.to_string(display))

	debug := strings.builder_make(context.temp_allocator)
	error_debug_format(&debug, err)
	err_debug := strings.to_string(debug)

	err_variant := err_debug
	if i := strings.index_any(err_debug, " ("); i >= 0 {
		err_variant = err_debug[:i]
	}

	testing.expect_value(t, err_variant, expected_error_variant)

	testing.expectf(
		t,
		!error_is_implementation_error(err),
		"%s should not be marked to be an implementation error",
		err_variant,
	)
}

@(test)
port__tests__parser__parse_invalid__case_01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "not a valid expression")
}

@(test)
port__tests__parser__parse_invalid__case_02 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "10:00-100:00")
}

@(test)
port__tests__parser__parse_invalid__case_03 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "10:00-12:00 tomorrow")
}

@(test)
port__tests__parser__parse_invalid__case_04 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", `Mo-Fr open "ring "the bell""`)
}

@(test)
port__tests__parser__parse_invalid__case_05 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "1975-4291/37776")
}

@(test)
port__tests__parser__parse_invalid__case_06 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "InvertedWeekRange", "week15-10")
}

@(test)
port__tests__parser__parse_invalid__case_07 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "InvertedWeekRange", "week15-10/3")
}

@(test)
port__tests__parser__parse_invalid__case_08 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "InvertedYearRange", "2020-2010")
}

@(test)
port__tests__parser__parse_invalid__case_09 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "InvertedYearRange", "2020-2010/3")
}

@(test)
port__tests__parser__parse_invalid__case_10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Overflow", "week 1-50/300")
}

@(test)
port__tests__parser__parse_invalid__case_11 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "InvalidExtendedTime", "00:00-48:01")
}

@(test)
port__tests__parser__parse_invalid__case_12 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "InvertedYearRange", "2020-2010")
}

@(test)
port__tests__parser__parse_invalid__case_13 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "InvertedWeekRange", "week 50-10")
}

@(test)
port__tests__parser__parse_invalid__case_14_comment :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", `open "comment1" "comment2"`)
}

@(test)
port__tests__parser__parse_invalid__case_15_comment :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", `"comment" open`)
}

@(test)
port__tests__parser__parse_invalid__case_16_monthday00 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "Jan 0")
}

@(test)
port__tests__parser__parse_invalid__case_17_monthday00 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "Jan 00")
}

@(test)
port__tests__parser__parse_invalid__case_18_monthday00 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "Jan 00-15")
}

@(test)
port__tests__parser__parse_invalid__case_19_extended_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "27:43+")
}

@(test)
port__tests__parser__parse_invalid__case_20_extended_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "24:11+")
}

@(test)
port__tests__parser__parse_invalid__case_21_extended_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "27:43-28:00")
}

@(test)
port__tests__parser__parse_invalid__case_22_extended_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "24:11-28:00")
}

@(test)
port__tests__parser__parse_invalid__case_23_extended_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "27:43-10:00")
}

@(test)
port__tests__parser__parse_invalid__case_24_extended_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "24:00+")
}

@(test)
port__tests__parser__parse_invalid__case_25_extended_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	parse_invalid(t, "Syntax", "24:00-10:00")
}
