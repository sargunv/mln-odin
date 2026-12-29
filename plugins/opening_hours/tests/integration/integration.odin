#+test
#+private file
package mln_plugins_opening_hours_tests_integration

import "core:strings"
import "core:testing"

import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_opening_hours "mln:plugins/opening_hours"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// 2026-06-08T10:30:00 (Monday 10:30 local time).
MONDAY_10_30 :: i64(1_780_914_600)
// 2026-06-08T21:00:00 (Monday 21:00 local time).
MONDAY_21_00 :: i64(1_780_952_400)
// 2026-06-14T10:30:00 (Sunday 10:30 local time).
SUNDAY_10_30 :: i64(1_781_433_000)

// Whether `err` is nil; `t` has failed with the error's text otherwise.
expect_registered :: proc(t: ^testing.T, err: mln_plugin.Error, what: string, loc := #caller_location) -> bool {
	text := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&text, err)
	return testing.expectf(t, err == nil, "%s: %s", what, strings.to_string(text), loc = loc)
}

// `json_` parsed as an expression, which the caller releases with
// `support.arc_release`; `ok` is false once `t` has failed with the parsing
// errors.
parse :: proc(
	t: ^testing.T,
	functions: ^mln_style.Functions,
	json_: serde_json.Value,
	loc := #caller_location,
) -> (
	expr: ^mln_style.Shared_Expr,
	ok: bool,
) {
	json_ := json_
	ctx := mln_style.parsing_context_make(functions)
	defer mln_style.parsing_context_destroy(&ctx)
	value := mln_style.convertible_from_t(&json_)
	expr, ok = mln_style.parsing_context_parse_expression(&ctx, &value, nil)
	if !ok {
		testing.expectf(
			t,
			false,
			"failed to parse %s: %s",
			serde_json.to_string(json_, context.temp_allocator),
			mln_style.parsing_context_combined_errors(&ctx, context.temp_allocator),
			loc = loc,
		)
	}
	return
}

expect_bool :: proc(t: ^testing.T, expr: ^mln_style.Expr, what: string, expected: bool, loc := #caller_location) {
	cx: mln_style.Evaluation_Context
	value, err := mln_style.expr_evaluate(expr, &cx)
	defer mln_style.expression_value_destroy(&value)
	if !testing.expectf(t, err == nil, "%s: %s", what, mln_style.evaluation_error_message(err), loc = loc) {
		return
	}
	expected_: mln_style.Expression_Value = expected
	testing.expectf(
		t,
		mln_style.expression_value_equal(&value, &expected_),
		"%s: expected %v, got %v",
		what,
		expected,
		value,
		loc = loc,
	)
}

// The error of evaluating `expr`, in temp memory; nil once `t` has failed
// because `expr` has a value.
evaluate_err :: proc(
	t: ^testing.T,
	expr: ^mln_style.Expr,
	loc := #caller_location,
) -> (
	err: mln_style.Evaluation_Error,
) {
	cx: mln_style.Evaluation_Context
	value: mln_style.Expression_Value
	value, err = mln_style.expr_evaluate(expr, &cx)
	defer mln_style.expression_value_destroy(&value)
	testing.expectf(t, err != nil, "expected an evaluation error, got %v", value, loc = loc)
	return
}

@(test)
is_open_now_tracks_host_clock_and_errors_on_invalid_syntax :: proc(t: ^testing.T) {
	testkit.begin(t)
	clock := mln_opening_hours.opening_hours_clock_create(MONDAY_10_30)
	defer mln_opening_hours.opening_hours_clock_destroy(clock)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	builtins_err := mln_style.register_builtin_functions(&builder.functions)
	if builtins_err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&text, builtins_err)
		testing.expectf(t, false, "builtins: %s", strings.to_string(text))
		return
	}
	plugin_err := mln_engine.registry_builder_add_expression_plugin(
		&builder,
		mln_opening_hours.is_open_now_plugin_make(mln_opening_hours.opening_hours_clock_clone(clock)),
		&mln_opening_hours.is_open_now_plugin_type,
	)
	if !expect_registered(t, plugin_err, "is-open-now") {
		return
	}
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	functions := mln_engine.registry_functions(registry)

	open_expr, open_ok := parse(
		t,
		functions,
		serde_json.json_array(
			mln_opening_hours.IS_OPEN_NOW_EXPRESSION,
			"Mo-Fr 09:00-17:00",
			allocator = context.temp_allocator,
		),
	)
	if !open_ok {
		return
	}
	defer support.arc_release(open_expr)
	testing.expect(t, mln_style.expr_literal_value(&open_expr.expr) == nil, "HOST expression must not constant-fold")
	expect_bool(t, &open_expr.expr, "mon 10:30", true)

	mln_opening_hours.opening_hours_clock_set_unix_seconds(clock, MONDAY_21_00)
	expect_bool(t, &open_expr.expr, "mon 21:00", false)

	mln_opening_hours.opening_hours_clock_set_unix_seconds(clock, SUNDAY_10_30)
	expect_bool(t, &open_expr.expr, "sun 10:30", false)

	always_open, always_ok := parse(
		t,
		functions,
		serde_json.json_array(mln_opening_hours.IS_OPEN_NOW_EXPRESSION, "24/7", allocator = context.temp_allocator),
	)
	if !always_ok {
		return
	}
	defer support.arc_release(always_open)
	expect_bool(t, &always_open.expr, "24/7", true)

	// Invalid OSM opening_hours syntax returns an evaluation error rather than panicking.
	bad_oh, bad_ok := parse(
		t,
		functions,
		serde_json.json_array(
			mln_opening_hours.IS_OPEN_NOW_EXPRESSION,
			"not valid hours ???",
			allocator = context.temp_allocator,
		),
	)
	if !bad_ok {
		return
	}
	defer support.arc_release(bad_oh)
	message := mln_style.evaluation_error_message(evaluate_err(t, &bad_oh.expr))
	testing.expectf(t, strings.contains(message, "invalid opening_hours"), "unexpected error: %s", message)

	// HOST expressions are allowed in paint and layout and record host_function_refs.
	paint := mln_style.Property_Info {
		name  = "circle-opacity",
		scope = .Paint,
	}
	host_prop_json := serde_json.json_array(
		"case",
		serde_json.json_array(
			mln_opening_hours.IS_OPEN_NOW_EXPRESSION,
			"Mo-Fr 09:00-17:00",
			allocator = context.temp_allocator,
		),
		f64(1.0),
		f64(0.3),
		allocator = context.temp_allocator,
	)
	host_prop_value := mln_style.convertible_from_t(&host_prop_json)
	host_prop, host_prop_err := mln_style.property_value_convert(
		mln_style.Property_Value(f32),
		&host_prop_value,
		&paint,
		functions,
	)
	if err, failed := host_prop_err.?; failed {
		testing.expectf(t, false, "circle-opacity: %s", err.message)
		return
	}
	defer mln_style.property_value_destroy(&host_prop)
	refs := mln_style.property_value_host_function_refs(&host_prop)
	testing.expect(t, refs != nil && mln_style.sorted_set_contains(refs, mln_opening_hours.IS_OPEN_NOW_EXPRESSION))
}

// 9999-12-31T23:59:59, the last second of the dates that `opening_hours`
// schedules cover.
LAST_SECOND :: i64(253_402_300_799)
// +262142-12-31T23:59:59, the last second that the clock's date type holds.
LAST_DATE_TIME :: i64(8_210_266_876_799)

@(test)
a_clock_past_the_dates_schedules_cover_is_an_evaluation_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	clock := mln_opening_hours.opening_hours_clock_create(LAST_SECOND)
	defer mln_opening_hours.opening_hours_clock_destroy(clock)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	plugin_err := mln_engine.registry_builder_add_expression_plugin(
		&builder,
		mln_opening_hours.is_open_now_plugin_make(mln_opening_hours.opening_hours_clock_clone(clock)),
		&mln_opening_hours.is_open_now_plugin_type,
	)
	if !expect_registered(t, plugin_err, "is-open-now") {
		return
	}
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	always_open, always_ok := parse(
		t,
		mln_engine.registry_functions(registry),
		serde_json.json_array(mln_opening_hours.IS_OPEN_NOW_EXPRESSION, "24/7", allocator = context.temp_allocator),
	)
	if !always_ok {
		return
	}
	defer support.arc_release(always_open)
	expect_bool(t, &always_open.expr, "the last second", true)

	for past in ([]i64{LAST_SECOND + 1, LAST_DATE_TIME, max(i64)}) {
		mln_opening_hours.opening_hours_clock_set_unix_seconds(clock, past)
		message := mln_style.evaluation_error_message(evaluate_err(t, &always_open.expr))
		testing.expectf(t, strings.contains(message, "timestamp out of range"), "at %d: %s", past, message)
	}
}
