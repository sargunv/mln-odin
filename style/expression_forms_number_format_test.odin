#+test
#+private file
package mln_style

import "core:math"
import "core:strings"
import "core:testing"

@(require) import "mln:support" // feature: locale
import "mln:support/testkit"
@(require) import serde_json "mln:third_party/serde_json" // feature: locale

// The text lives in temp memory. The test fails when there is none.
format :: proc(
	t: ^testing.T,
	number: f64,
	locale: string,
	currency: string,
	min_: Maybe(u8),
	max_: Maybe(u8),
) -> string {
	text, err := number_format_format_number(number, locale, currency, "", min_, max_, context.temp_allocator)
	testing.expectf(t, err == nil, "formatted number: %v", err)
	return text
}

@(test)
expression__forms__number_format__tests__decimals_round_half_to_even_within_the_fraction_limits :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	testing.expect_value(t, format(t, 123_456.789, "en-US", "", nil, nil), "123,456.789")
	testing.expect_value(t, format(t, 987_654_321.234_567, "en-US", "", 15, 20), "987,654,321.234567000000000")
	testing.expect_value(t, format(t, 987_654_321.234_567, "en-US", "", 2, 4), "987,654,321.2346")
	testing.expect_value(t, format(t, 12.3, "en-US", "", 4, nil), "12.3000")
	testing.expect_value(t, format(t, 12.345, "en-US", "", nil, 2), "12.34")
	testing.expect_value(t, format(t, 0.5, "en-US", "", nil, 0), "0")
	testing.expect_value(t, format(t, 1.5, "en-US", "", nil, 0), "2")
	testing.expect_value(t, format(t, 0.0005, "en-US", "", nil, nil), "0")
	testing.expect_value(t, format(t, -1234.5, "en-US", "", nil, nil), "-1,234.5")
}

@(test)
expression__forms__number_format__tests__decimals_follow_the_locale :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	testing.expect_value(t, format(t, 1234.5, "de-DE", "", nil, nil), "1.234,5")
	testing.expect_value(t, format(t, 1_234_567.5, "fr-FR", "", nil, nil), "1\u202f234\u202f567,5")
	testing.expect_value(t, format(t, 1_234_567.5, "hi-IN", "", nil, nil), "12,34,567.5")
	testing.expect_value(t, format(t, 1234.5, "ar-EG", "", nil, nil), "١٬٢٣٤٫٥")
	testing.expect_value(t, format(t, 1234.5, "xx-ZZ", "", nil, nil), format(t, 1234.5, "", "", nil, nil))
}

@(test)
expression__forms__number_format__tests__currencies_take_their_digits_and_the_locale_pattern :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	testing.expect_value(t, format(t, 123_456.789, "en-US", "JPY", nil, nil), "¥123,457")
	testing.expect_value(t, format(t, 123_456.789, "en-US", "EUR", nil, nil), "€123,456.79")
	testing.expect_value(t, format(t, 1234.5, "de-DE", "EUR", nil, nil), "1.234,50\u00a0€")
	// CLDR gives Japanese the full-width yen sign; macOS 27's ICU gives
	// the ordinary one.
	yen := format(t, 1234.6, "ja-JP", "JPY", nil, nil)
	when ODIN_OS == .Darwin {
		testing.expectf(t, yen == "¥1,235" || yen == "￥1,235", "%s", yen)
	} else {
		testing.expect_value(t, yen, "￥1,235")
	}
	testing.expect_value(t, format(t, 12.3, "en-US", "USD", nil, 0), "$12")
	testing.expect_value(t, format(t, 12.3, "en-US", "usd", 3, nil), "$12.300")
	testing.expect_value(t, format(t, -12.3, "en-US", "USD", nil, nil), "-$12.30")
	testing.expect_value(t, format(t, 12.0, "en-US", "XYZ", nil, nil), "XYZ\u00a012.00")
}

@(test)
expression__forms__number_format__tests__non_finite_numbers_have_no_digits :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	testing.expect_value(t, format(t, math.nan_f64(), "en-US", "", nil, nil), "NaN")
	testing.expect_value(t, format(t, math.inf_f64(1), "en-US", "", nil, nil), "∞")
	testing.expect_value(t, format(t, math.inf_f64(-1), "en-US", "", nil, nil), "-∞")
	testing.expect_value(t, format(t, math.inf_f64(-1), "en-US", "USD", nil, nil), "-$∞")
}

// The text lives in temp memory. The test fails when there is none.
format_unit :: proc(
	t: ^testing.T,
	number: f64,
	locale: string,
	unit: string,
	min_: Maybe(u8),
	max_: Maybe(u8),
) -> string {
	text, err := number_format_format_number(number, locale, "", unit, min_, max_, context.temp_allocator)
	testing.expectf(t, err == nil, "formatted number: %v", err)
	return text
}

@(test)
expression__forms__number_format__tests__units_take_the_locale_short_pattern :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	testing.expect_value(t, format_unit(t, 1234.567, "en-US", "meter", nil, nil), "1,234.567 m")
	testing.expect_value(t, format_unit(t, 1234.567, "de-DE", "kilometer", nil, nil), "1.234,567 km")
	testing.expect_value(t, format_unit(t, 1.0, "en-US", "hour", 2, nil), "1.00 hr")
	testing.expect_value(t, format_unit(t, -1234.5678, "en-US", "meter", nil, nil), "-1,234.568 m")
	testing.expect_value(t, format_unit(t, math.nan_f64(), "en-US", "meter", nil, nil), "NaN m")
	testing.expect_value(t, format_unit(t, math.inf_f64(1), "en-US", "meter", nil, nil), "∞ m")
}

@(test)
expression__forms__number_format__tests__percent_is_already_a_percentage :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	testing.expect_value(t, format_unit(t, 0.5, "en-US", "percent", nil, nil), "0.5%")
	testing.expect_value(t, format_unit(t, 1234.567, "en-US", "percent", nil, nil), "1,234.567%")
	testing.expect_value(t, format_unit(t, 1234.567, "fr-FR", "percent", nil, 1), "1\u202f234,6\u00a0%")
}

when ODIN_OS == .Darwin {
	@(test)
	expression__forms__number_format__tests__foundation_formats_its_units :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, format_unit(t, 1234.567, "en-US", "celsius", nil, nil), "1,234.567°C")
		testing.expect_value(t, format_unit(t, 1234.567, "en-US", "kilobyte", nil, nil), "1,234.567 kB")
		testing.expect_value(t, format_unit(t, 1234.567, "de-DE", "kilometer-per-hour", nil, nil), "1.234,567 km/h")
		testing.expect_value(t, format_unit(t, 12.5, "en-US", "liter-per-kilometer", nil, nil), "12.5 L/km")
		testing.expect_value(t, format_unit(t, 1.5, "en-US", "liter-per-hour", nil, nil), "1.5 L/hr")
		testing.expect_value(t, format_unit(t, math.inf_f64(-1), "en-US", "percent", nil, nil), "-∞%")
	}

	@(test)
	expression__forms__number_format__tests__calendar_durations_fail_without_a_foundation_unit :: proc(t: ^testing.T) {
		testkit.begin(t)
		for unit in ([]string{"day", "week", "month", "year", "kilometer-per-day"}) {
			_, err := number_format_format_number(1.0, "en-US", "", unit, nil, nil, context.temp_allocator)
			testing.expectf(t, err != nil, "%s", unit)
		}
	}
}

@(test)
expression__forms__number_format__tests__fraction_digit_limits_are_whole_numbers_from_0_to_100 :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		digits, err := fraction_digits(MAX_FRACTION_DIGITS_KEY, 0.0)
		testing.expect(t, err == nil)
		testing.expect_value(t, digits, 0)
	}
	{
		digits, err := fraction_digits(MAX_FRACTION_DIGITS_KEY, -0.0)
		testing.expect(t, err == nil)
		testing.expect_value(t, digits, 0)
	}
	{
		digits, err := fraction_digits(MAX_FRACTION_DIGITS_KEY, 2.9)
		testing.expect(t, err == nil)
		testing.expect_value(t, digits, 2)
	}
	{
		digits, err := fraction_digits(MAX_FRACTION_DIGITS_KEY, 100.0)
		testing.expect(t, err == nil)
		testing.expect_value(t, digits, 100)
	}
	for digits in ([]f64{-1.0, -0.5, 100.5, 256.0, math.inf_f64(1), math.nan_f64()}) {
		_, err := fraction_digits(MAX_FRACTION_DIGITS_KEY, digits)
		testing.expectf(t, err != nil, "%v", digits)
	}
	_, error := fraction_digits(MAX_FRACTION_DIGITS_KEY, 101.0)
	if !testing.expect(t, error != nil) {
		return
	}
	testing.expect_value(
		t,
		evaluation_error_message(error),
		"max-fraction-digits must be a number from 0 to 100, but found 101 instead.",
	)
}

@(test)
expression__forms__number_format__tests__a_hundred_fraction_digits_format :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	formatted := format(t, 0.5, "en-US", "", 100, 100)
	testing.expect_value(
		t,
		formatted,
		strings.concatenate({"0.5", strings.repeat("0", 99, context.temp_allocator)}, context.temp_allocator),
	)
}

when FEATURE_LOCALE {
	// A limit out of range, or a minimum larger than the maximum, fails to
	// evaluate, whatever the backend.
	@(test)
	expression__forms__number_format__tests__fraction_digit_limits_out_of_range_fail_to_evaluate :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
			return
		}
		// Whether the expression with `options` evaluates. Takes ownership of
		// `options`. The test fails when it doesn't parse.
		evaluate :: proc(t: ^testing.T, options: serde_json.Value) -> (evaluated: bool) {
			// A number from the feature, so that parsing doesn't evaluate it.
			document := serde_json.json_array(
				"number-format",
				serde_json.json_array("to-number", serde_json.json_array("get", "n"), f64(1.5)),
				options,
			)
			defer serde_json.value_destroy(&document)
			functions := functions_with_builtins()
			defer support.arc_release(functions)
			ctx := parsing_context_make(functions)
			defer parsing_context_destroy(&ctx)
			convertible := convertible_from_t(&document)
			expression, parsed := parsing_context_parse_expression(&ctx, &convertible, nil)
			defer support.arc_release(expression)
			if !testing.expect(t, parsed, "parses") {
				return false
			}
			feature := stub_geometry_tile_feature_make(value_object_make())
			defer stub_geometry_tile_feature_destroy(&feature)
			cx := Evaluation_Context {
				feature = &feature.geometry_tile_feature,
			}
			value, err := expr_evaluate(&expression.expr, &cx)
			defer expression_value_destroy(&value)
			return err == nil
		}
		testing.expect(t, evaluate(t, serde_json.json_object({"min-fraction-digits", u64(100)})))
		testing.expect(t, !evaluate(t, serde_json.json_object({"min-fraction-digits", i64(-1)})))
		testing.expect(t, !evaluate(t, serde_json.json_object({"max-fraction-digits", u64(101)})))
		testing.expect(
			t,
			!evaluate(t, serde_json.json_object({"min-fraction-digits", serde_json.json_array("/", u64(0), u64(0))})),
		)
		testing.expect(
			t,
			evaluate(t, serde_json.json_object({"min-fraction-digits", u64(2)}, {"max-fraction-digits", u64(2)})),
		)
		testing.expect(
			t,
			!evaluate(t, serde_json.json_object({"min-fraction-digits", u64(4)}, {"max-fraction-digits", u64(2)})),
		)
	}
}
