#+test
#+private file
package mln_plugins_color_expressions_tests_integration

import "core:strings"
import "core:testing"

import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_color_expressions "mln:plugins/color_expressions"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// `ok` is false once `t` has failed because `json_` does not parse. Release the
// expression with `support.arc_release`.
parse :: proc(
	t: ^testing.T,
	functions: ^mln_style.Functions,
	json_: ^serde_json.Value,
	loc := #caller_location,
) -> (
	expr: ^mln_style.Shared_Expr,
	ok: bool,
) {
	ctx := mln_style.parsing_context_make(functions)
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(json_)
	expr, ok = mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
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
	return expr, ok
}

// The color that `expr` evaluates to; `ok` is false once `t` has failed because
// it has an error or another value.
evaluate_color :: proc(
	t: ^testing.T,
	expr: ^mln_style.Expr,
	message: string,
	loc := #caller_location,
) -> (
	color: mln_style.Color,
	ok: bool,
) {
	cx: mln_style.Evaluation_Context
	value, err := mln_style.expr_evaluate(expr, &cx)
	defer mln_style.expression_value_destroy(&value)
	if !testing.expectf(t, err == nil, "%s: %s", message, mln_style.evaluation_error_message(err), loc = loc) {
		return {}, false
	}
	color, ok = value.(mln_style.Color)
	testing.expect(t, ok, "expected color", loc = loc)
	return color, ok
}

// Whether `err` is nil; `t` has failed otherwise.
expect_registered :: proc(t: ^testing.T, err: mln_plugin.Error, message: string, loc := #caller_location) -> bool {
	text := strings.builder_make(context.temp_allocator)
	mln_plugin.error_format(&text, err)
	return testing.expectf(t, err == nil, "%s: %s", message, strings.to_string(text), loc = loc)
}

@(test)
mix_color_and_contrast_color :: proc(t: ^testing.T) {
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
	if !expect_registered(
		t,
		mln_engine.registry_builder_add_expression_plugin(
			&builder,
			mln_color_expressions.Mix_Color_Plugin{},
			&mln_color_expressions.mix_color_plugin_type,
		),
		"mix-color",
	) {
		return
	}
	if !expect_registered(
		t,
		mln_engine.registry_builder_add_expression_plugin(
			&builder,
			mln_color_expressions.Contrast_Color_Plugin{},
			&mln_color_expressions.contrast_color_plugin_type,
		),
		"contrast-color",
	) {
		return
	}
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	functions := mln_engine.registry_functions(registry)

	// mix-color: pure, constant-folds.
	mixed_json := serde_json.json_array(mln_color_expressions.MIX_COLOR_EXPRESSION, "#ff0000", "#0000ff", f64(0.5))
	defer serde_json.value_destroy(&mixed_json)
	mixed, mixed_ok := parse(t, functions, &mixed_json)
	defer support.arc_release(mixed)
	if !mixed_ok do return
	testing.expect(t, mln_style.expr_literal_value(&mixed.expr) != nil, "pure expression should constant-fold")
	mixed_color, mixed_color_ok := evaluate_color(t, &mixed.expr, "mix-color")
	if !mixed_color_ok do return
	rgba := mln_style.color_straight_rgba(mixed_color)
	r, g, b, a := rgba[0], rgba[1], rgba[2], rgba[3]
	testing.expect(t, abs(r - 0.5) < 1e-4 && abs(g) < 1e-4 && abs(b - 0.5) < 1e-4 && abs(a - 1.0) < 1e-4)

	// contrast-color: 1-arg overload picks white on dark, black on light.
	on_dark_json := serde_json.json_array(mln_color_expressions.CONTRAST_COLOR_EXPRESSION, "#101820")
	defer serde_json.value_destroy(&on_dark_json)
	on_dark, on_dark_ok := parse(t, functions, &on_dark_json)
	defer support.arc_release(on_dark)
	if !on_dark_ok do return
	on_dark_color, on_dark_color_ok := evaluate_color(t, &on_dark.expr, "on dark")
	if !on_dark_color_ok do return
	testing.expect_value(t, mln_style.color_straight_rgba(on_dark_color), [4]f32{1.0, 1.0, 1.0, 1.0})

	on_light_json := serde_json.json_array(mln_color_expressions.CONTRAST_COLOR_EXPRESSION, "#f8fafc")
	defer serde_json.value_destroy(&on_light_json)
	on_light, on_light_ok := parse(t, functions, &on_light_json)
	defer support.arc_release(on_light)
	if !on_light_ok do return
	on_light_color, on_light_color_ok := evaluate_color(t, &on_light.expr, "on light")
	if !on_light_color_ok do return
	testing.expect_value(t, mln_style.color_straight_rgba(on_light_color), [4]f32{0.0, 0.0, 0.0, 1.0})

	// contrast-color: 3-arg overload picks the better candidate.
	picked_json := serde_json.json_array(
		mln_color_expressions.CONTRAST_COLOR_EXPRESSION,
		"#202020",
		"#303030",
		"#ffee00",
	)
	defer serde_json.value_destroy(&picked_json)
	picked, picked_ok := parse(t, functions, &picked_json)
	defer support.arc_release(picked)
	if !picked_ok do return
	picked_color, picked_color_ok := evaluate_color(t, &picked.expr, "picked")
	if !picked_color_ok do return
	testing.expect(
		t,
		abs(mln_style.color_straight_rgba(picked_color)[0] - 1.0) < 1e-4,
		"should pick bright yellow over dark gray",
	)

	// Translucent candidate is composited over bg, so near-transparent white loses to opaque 50% gray on black.
	translucent_json := serde_json.json_array(
		mln_color_expressions.CONTRAST_COLOR_EXPRESSION,
		serde_json.json_array("rgba", u64(0), u64(0), u64(0), u64(1)),
		serde_json.json_array("rgba", u64(255), u64(255), u64(255), f64(0.01)),
		serde_json.json_array("rgba", u64(128), u64(128), u64(128), u64(1)),
	)
	defer serde_json.value_destroy(&translucent_json)
	translucent, translucent_ok := parse(t, functions, &translucent_json)
	defer support.arc_release(translucent)
	if !translucent_ok do return
	translucent_color, translucent_color_ok := evaluate_color(t, &translucent.expr, "translucent")
	if !translucent_color_ok do return
	testing.expect(
		t,
		abs(mln_style.color_straight_rgba(translucent_color)[3] - 1.0) < 1e-4,
		"opaque gray should beat 1% alpha white on black",
	)

	// Non-opaque background is rejected in both overloads (including near-1.0 alpha).
	expr_jsons := [?]serde_json.Value {
		serde_json.json_array(mln_color_expressions.CONTRAST_COLOR_EXPRESSION, black_with_zoom_alpha(0.1)),
		serde_json.json_array(mln_color_expressions.CONTRAST_COLOR_EXPRESSION, black_with_zoom_alpha(0.999_995)),
		serde_json.json_array(
			mln_color_expressions.CONTRAST_COLOR_EXPRESSION,
			black_with_zoom_alpha(0.1),
			serde_json.json_array("rgba", u64(255), u64(255), u64(255), u64(1)),
			serde_json.json_array("rgba", u64(0), u64(0), u64(0), u64(1)),
		),
	}
	defer for &expr_json in expr_jsons {
		serde_json.value_destroy(&expr_json)
	}
	for &expr_json in expr_jsons {
		expr, expr_ok := parse(t, functions, &expr_json)
		defer support.arc_release(expr)
		if !expr_ok do return
		cx := mln_style.Evaluation_Context {
			zoom = 10.0,
		}
		value, err := mln_style.expr_evaluate(&expr.expr, &cx)
		defer mln_style.expression_value_destroy(&value)
		if !testing.expect(t, err != nil, "expected an evaluation error") do return
		message := mln_style.evaluation_error_message(err)
		testing.expectf(t, strings.contains(message, "opaque"), "unexpected error: %s", message)
	}
}

// `["rgba", 0, 0, 0, ["min", alpha, ["zoom"]]]`.
black_with_zoom_alpha :: proc(alpha: f64) -> serde_json.Value {
	return serde_json.json_array(
		"rgba",
		u64(0),
		u64(0),
		u64(0),
		serde_json.json_array("min", alpha, serde_json.json_array("zoom")),
	)
}
