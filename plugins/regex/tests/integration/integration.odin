#+test
#+private file
package mln_plugins_regex_tests_integration

import "core:strings"
import "core:testing"

import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_regex "mln:plugins/regex"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Parses the expression `json_` (borrowed) against `functions`. `ok` is false
// once the test has failed with the combined errors. Release the expression with
// `support.arc_release`.
@(require_results)
parse :: proc(
	t: ^testing.T,
	functions: ^mln_style.Functions,
	json_: ^serde_json.Value,
	loc := #caller_location,
) -> (
	expression: ^mln_style.Shared_Expr,
	ok: bool,
) {
	ctx := mln_style.parsing_context_make(functions)
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(json_)
	expression, ok = mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
	if !ok {
		text := strings.builder_make(context.temp_allocator)
		serde_json.value_format(&text, json_^)
		testing.expectf(
			t,
			false,
			"failed to parse %s: %s",
			strings.to_string(text),
			mln_style.parsing_context_combined_errors(&ctx, context.temp_allocator),
			loc = loc,
		)
	}
	return expression, ok
}

// Whether `err` is nil; the test has failed otherwise.
@(require_results)
expect_registered :: proc(t: ^testing.T, err: mln_plugin.Error, what: string, loc := #caller_location) -> bool {
	text := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&text, err)
	return testing.expectf(t, err == nil, "%s: %s", what, strings.to_string(text), loc = loc)
}

@(test)
regex_match_and_replace :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	builtins_err := mln_style.register_builtin_functions(&builder.functions)
	if builtins_err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&text, builtins_err)
		testing.expectf(t, false, "builtins: %s", strings.to_string(text))
		return
	}
	cache := mln_regex.regex_cache_create()
	defer mln_regex.regex_cache_destroy(cache)
	match_err := mln_engine.registry_builder_add_expression_plugin(
		&builder,
		mln_regex.Regex_Match_Plugin{cache = mln_regex.regex_cache_clone(cache)},
		&mln_regex.regex_match_plugin_type,
	)
	if !expect_registered(t, match_err, "regex-match") {
		return
	}
	replace_err := mln_engine.registry_builder_add_expression_plugin(
		&builder,
		mln_regex.Regex_Replace_Plugin{cache = cache},
		&mln_regex.regex_replace_plugin_type,
	)
	cache = nil // The plugin took it over.
	if !expect_registered(t, replace_err, "regex-replace") {
		return
	}
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	functions := mln_engine.registry_functions(registry)

	matched_json := serde_json.json_array(mln_regex.REGEX_MATCH_EXPRESSION, "I-95 North", "^I-\\d+")
	defer serde_json.value_destroy(&matched_json)
	matched, matched_ok := parse(t, functions, &matched_json)
	if !matched_ok {
		return
	}
	defer support.arc_release(matched)
	testing.expect(t, mln_style.expr_literal_value(&matched.expr) != nil, "pure expression should constant-fold")
	expect_evaluates_to(t, &matched.expr, "regex-match", true)

	replaced_json := serde_json.json_array(
		mln_regex.REGEX_REPLACE_EXPRESSION,
		"Route 66 West",
		"Route (\\d+)",
		"US-$1",
	)
	defer serde_json.value_destroy(&replaced_json)
	replaced, replaced_ok := parse(t, functions, &replaced_json)
	if !replaced_ok {
		return
	}
	defer support.arc_release(replaced)
	expect_evaluates_to(t, &replaced.expr, "regex-replace", "US-66 West")

	// Invalid regex surfaces as an evaluation error rather than panicking.
	bad_re_json := serde_json.json_array(
		mln_regex.REGEX_MATCH_EXPRESSION,
		serde_json.json_array("to-string", serde_json.json_array("zoom")),
		"[unclosed",
	)
	defer serde_json.value_destroy(&bad_re_json)
	bad_re, bad_re_ok := parse(t, functions, &bad_re_json)
	if !bad_re_ok {
		return
	}
	defer support.arc_release(bad_re)
	cx := mln_style.Evaluation_Context {
		zoom = 10.0,
	}
	value, err := mln_style.expr_evaluate(&bad_re.expr, &cx)
	defer mln_style.expression_value_destroy(&value)
	if !testing.expect(t, err != nil, "an invalid regex evaluated to a value") {
		return
	}
	message := mln_style.evaluation_error_message(err)
	testing.expectf(t, strings.contains(message, "invalid regex"), "unexpected error: %s", message)
}

// Borrows `expected`.
expect_evaluates_to :: proc(
	t: ^testing.T,
	expression: ^mln_style.Expr,
	what: string,
	expected: mln_style.Expression_Value,
	loc := #caller_location,
) {
	expected := expected
	cx: mln_style.Evaluation_Context
	value, err := mln_style.expr_evaluate(expression, &cx)
	defer mln_style.expression_value_destroy(&value)
	if !testing.expectf(t, err == nil, "%s: %s", what, mln_style.evaluation_error_message(err), loc = loc) {
		return
	}
	testing.expectf(
		t,
		mln_style.expression_value_equal(&value, &expected),
		"%s: expected %v, got %v",
		what,
		expected,
		value,
		loc = loc,
	)
}
