#+test
#+private file
package mln_plugins_debug_overlays_tests_tile_debug_color

import "core:strings"
import "core:testing"

import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_debug_overlays "mln:plugins/debug_overlays"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
tile_debug_color_hashes_canonical_tiles_and_enforces_placement_rules :: proc(t: ^testing.T) {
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
	plugin_err := mln_engine.registry_builder_add_expression_plugin(
		&builder,
		mln_debug_overlays.Tile_Debug_Color_Plugin{},
		&mln_debug_overlays.tile_debug_color_plugin_type,
	)
	if plugin_err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&text, plugin_err)
		testing.expectf(t, false, "tile-debug-color: %s", strings.to_string(text))
		return
	}
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	functions := mln_engine.registry_functions(registry)

	json_ := serde_json.json_array(mln_debug_overlays.TILE_DEBUG_COLOR_EXPRESSION, f64(0.75))
	defer serde_json.value_destroy(&json_)
	convertible := mln_style.convertible_from_t(&json_)
	ctx := mln_style.parsing_context_make(functions)
	defer mln_style.parsing_context_destroy(&ctx)
	expr, parsed := mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
	defer support.arc_release(expr)
	if !testing.expect(t, parsed, "parse") do return
	testing.expect(t, mln_style.expr_literal_value(&expr.expr) == nil, "TILE expression must not constant-fold")

	t1 := mln_style.canonical_tile_id_make(10, 500, 300)
	t2 := mln_style.canonical_tile_id_make(10, 501, 300)
	cx1 := mln_style.Evaluation_Context {
		canonical = &t1,
	}
	v1, err1 := mln_style.expr_evaluate(&expr.expr, &cx1)
	defer mln_style.expression_value_destroy(&v1)
	if !testing.expectf(t, err1 == nil, "t1: %s", mln_style.evaluation_error_message(err1)) do return
	c1, is_color1 := v1.(mln_style.Color)
	if !testing.expect(t, is_color1, "expected color") do return
	cx2 := mln_style.Evaluation_Context {
		canonical = &t2,
	}
	v2, err2 := mln_style.expr_evaluate(&expr.expr, &cx2)
	defer mln_style.expression_value_destroy(&v2)
	if !testing.expectf(t, err2 == nil, "t2: %s", mln_style.evaluation_error_message(err2)) do return
	c2, is_color2 := v2.(mln_style.Color)
	if !testing.expect(t, is_color2, "expected color") do return
	testing.expect(t, c1 != c2, "neighboring tiles should hash to distinct colors")
	testing.expect(t, abs(mln_style.color_straight_rgba(c1)[3] - 0.75) < 1e-4)

	// TILE allowed in data-driven paint, rejected in non-data-driven paint.
	paint_dd := mln_style.property_info_data_driven(mln_style.Property_Info{name = "fill-color", scope = .Paint})
	paint_const := mln_style.Property_Info {
		name  = "background-color",
		scope = .Paint,
	}
	accepted, accepted_err := mln_style.property_value_convert(
		mln_style.Property_Value(mln_style.Color),
		&convertible,
		&paint_dd,
		functions,
	)
	defer mln_style.property_value_destroy(&accepted)
	testing.expect(t, accepted_err == nil)
	rejected, rejected_err := mln_style.property_value_convert(
		mln_style.Property_Value(mln_style.Color),
		&convertible,
		&paint_const,
		functions,
	)
	defer mln_style.property_value_destroy(&rejected)
	testing.expect(t, rejected_err != nil)
}
