#+test
#+private file
package mln_plugins_camera_scale_tests_integration

import "core:fmt"
import "core:strings"
import "core:testing"

import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_camera_scale "mln:plugins/camera_scale"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Whether `json_` converts to a number value of the property that `info`
// describes, with `functions`.
converts :: proc(json_: ^serde_json.Value, info: ^mln_style.Property_Info, functions: ^mln_style.Functions) -> bool {
	convertible := mln_style.convertible_from_t(json_)
	value, err := mln_style.property_value_convert(mln_style.Property_Value(f32), &convertible, info, functions)
	if e, failed := &err.?; failed {
		mln_style.convertible_error_destroy(e)
		return false
	}
	mln_style.property_value_destroy(&value)
	return true
}

@(test)
camera_scale_reads_meters_per_pixel_and_enforces_placement_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	register_err := mln_style.register_builtin_functions(&builder.functions)
	if register_err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&text, register_err)
		testing.fail_now(t, fmt.tprintf("builtins: %s", strings.to_string(text)))
	}
	plugin_err := mln_engine.registry_builder_add_expression_plugin(
		&builder,
		mln_camera_scale.Camera_Scale_Plugin{},
		&mln_camera_scale.camera_scale_plugin_type,
	)
	if plugin_err != nil {
		text := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&text, plugin_err)
		testing.fail_now(t, fmt.tprintf("camera-scale: %s", strings.to_string(text)))
	}
	registry := mln_engine.registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	functions := mln_engine.registry_functions(registry)

	json_ := serde_json.json_array(mln_camera_scale.CAMERA_SCALE_EXPRESSION)
	defer serde_json.value_destroy(&json_)
	ctx := mln_style.parsing_context_make(functions)
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(&json_)
	expr, parsed := mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
	if !parsed {
		errors := mln_style.parsing_context_combined_errors(&ctx, context.temp_allocator)
		testing.fail_now(t, fmt.tprintf("parse: %s", errors))
	}
	defer support.arc_release(expr)
	testing.expect(t, mln_style.expr_literal_value(&expr.expr) == nil, "CAMERA expression must not constant-fold")

	cam := mln_style.Camera_Context{}
	cam.meters_per_pixel = 19.109
	cx := mln_style.Evaluation_Context {
		camera = cam,
	}
	value, eval_err := mln_style.expr_evaluate(&expr.expr, &cx)
	if eval_err != nil {
		testing.fail_now(t, fmt.tprintf("eval: %s", mln_style.evaluation_error_message(eval_err)))
	}
	defer mln_style.expression_value_destroy(&value)
	want := mln_style.Expression_Value(f64(19.109))
	testing.expectf(t, mln_style.expression_value_equal(&value, &want), "got %v, want %v", value, want)

	paint := mln_style.Property_Info {
		name  = "line-width",
		scope = .Paint,
	}
	layout := mln_style.Property_Info {
		name  = "text-size",
		scope = .Layout,
	}
	width_json := serde_json.json_array("/", u64(50), serde_json.json_array(mln_camera_scale.CAMERA_SCALE_EXPRESSION))
	defer serde_json.value_destroy(&width_json)
	testing.expect(t, converts(&width_json, &paint, functions))
	testing.expect(t, !converts(&width_json, &layout, functions))
}
