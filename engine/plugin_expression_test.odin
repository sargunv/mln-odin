#+test
#+private file
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"

// Takes ownership of `descs`' types; returns memory from `allocator`.
overload_list :: proc(
	allocator: runtime.Allocator,
	descs: ..mln_plugin.Expr_Overload_Desc,
) -> []mln_plugin.Expr_Overload_Desc {
	return slice.clone(descs, allocator)
}

// Takes ownership of `types`; returns memory from `allocator`.
fixed_params :: proc(allocator: runtime.Allocator, types: ..mln_plugin.Expr_Type) -> mln_plugin.Expr_Params {
	return slice.clone_to_dynamic(types, allocator)
}

// A counter that a test shares with its plugin. Crosses threads.
Shared_Calls :: struct {
	using arc: support.Arc,
	calls:     int, // atomic
}

Math_Plugin :: struct {
	calls: ^Shared_Calls, // Strong.
}

@(rodata)
math_plugin_type := mln_plugin.Expression_Plugin_Type(Math_Plugin) {
	name      = "acme:sum-or-double",
	overloads = math_plugin_overloads,
	evaluate  = math_plugin_evaluate,
	destroy   = math_plugin_destroy,
}

math_plugin_destroy :: proc(plugin: ^Math_Plugin) {
	support.arc_release(plugin.calls)
	plugin^ = {}
}

math_plugin_overloads :: proc(plugin: ^Math_Plugin, allocator: runtime.Allocator) -> []mln_plugin.Expr_Overload_Desc {
	return overload_list(
		allocator,
		mln_plugin.Expr_Overload_Desc {
			params = fixed_params(allocator, mln_plugin.Expr_Type_Number{}),
			result = mln_plugin.Expr_Type_Number{},
		},
		mln_plugin.Expr_Overload_Desc {
			params = fixed_params(allocator, mln_plugin.Expr_Type_Number{}, mln_plugin.Expr_Type_Number{}),
			result = mln_plugin.Expr_Type_Number{},
		},
	)
}

math_plugin_evaluate :: proc(
	plugin: ^Math_Plugin,
	overload_index: int,
	args: []mln_plugin.Expr_Arg,
	_cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	sync.atomic_add_explicit(&plugin.calls.calls, 1, .Relaxed)
	if overload_index == 0 && len(args) == 1 {
		if x, ok := args[0].(f64); ok {
			return x * 2.0, nil
		}
	}
	if overload_index == 1 && len(args) == 2 {
		a, a_ok := args[0].(f64)
		b, b_ok := args[1].(f64)
		if a_ok && b_ok {
			return a + b, nil
		}
	}
	return {}, "unexpected arguments"
}

Sum_Plugin :: struct {}

@(rodata)
sum_plugin_type := mln_plugin.Expression_Plugin_Type(Sum_Plugin) {
	name      = "acme:sum",
	overloads = sum_plugin_overloads,
	evaluate  = sum_plugin_evaluate,
}

sum_plugin_overloads :: proc(plugin: ^Sum_Plugin, allocator: runtime.Allocator) -> []mln_plugin.Expr_Overload_Desc {
	return overload_list(
		allocator,
		mln_plugin.Expr_Overload_Desc {
			params = mln_plugin.Expr_Params_Varargs(mln_plugin.Expr_Type_Number{}),
			result = mln_plugin.Expr_Type_Number{},
		},
	)
}

sum_plugin_evaluate :: proc(
	plugin: ^Sum_Plugin,
	_overload_index: int,
	args: []mln_plugin.Expr_Arg,
	_cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	sum := 0.0
	for arg in args {
		n, ok := arg.(f64)
		if !ok {
			return {}, "expected numbers"
		}
		sum += n
	}
	return sum, nil
}

Context_Plugin :: struct {}

@(rodata)
context_plugin_type := mln_plugin.Expression_Plugin_Type(Context_Plugin) {
	name      = "acme:pitch-plus-z",
	overloads = context_plugin_overloads,
	evaluate  = context_plugin_evaluate,
}

context_plugin_overloads :: proc(
	plugin: ^Context_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	return overload_list(
		allocator,
		mln_plugin.Expr_Overload_Desc {
			params = fixed_params(allocator),
			result = mln_plugin.Expr_Type_Number{},
			capabilities = {.Camera, .Tile},
		},
	)
}

context_plugin_evaluate :: proc(
	plugin: ^Context_Plugin,
	_overload_index: int,
	_args: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	if cx.camera == nil {
		return {}, "camera missing"
	}
	pitch := cx.camera.pitch
	tile, has_tile := cx.tile.?
	if !has_tile {
		return {}, "tile missing"
	}
	z := f64(tile.z)
	return pitch + z, nil
}

Json_And_Color_Plugin :: struct {}

@(rodata)
json_and_color_plugin_type := mln_plugin.Expression_Plugin_Type(Json_And_Color_Plugin) {
	name      = "acme:wrap",
	overloads = json_and_color_plugin_overloads,
	evaluate  = json_and_color_plugin_evaluate,
}

json_and_color_plugin_overloads :: proc(
	plugin: ^Json_And_Color_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	return overload_list(
		allocator,
		mln_plugin.Expr_Overload_Desc {
			params = fixed_params(allocator, mln_plugin.expr_type_array(mln_plugin.Expr_Type_Number{}, allocator)),
			result = mln_plugin.Expr_Type_Object{},
		},
		mln_plugin.Expr_Overload_Desc {
			params = fixed_params(allocator, mln_plugin.Expr_Type_Color{}, mln_plugin.Expr_Type_Number{}),
			result = mln_plugin.Expr_Type_Color{},
		},
	)
}

json_and_color_plugin_evaluate :: proc(
	plugin: ^Json_And_Color_Plugin,
	overload_index: int,
	args: []mln_plugin.Expr_Arg,
	_cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	if overload_index == 0 && len(args) == 1 {
		if json_, ok := args[0].(mln_plugin.Expr_Arg_Array_Json); ok {
			return mln_plugin.Expr_Value_Json(strings.concatenate({`{"items":`, string(json_), "}"}, allocator)), nil
		}
	}
	if overload_index == 1 && len(args) == 2 {
		c_, c_ok := args[0].(mln_plugin.Color)
		scale, scale_ok := args[1].(f64)
		if c_ok && scale_ok {
			return mln_plugin.Color{c_.r, c_.g, c_.b, c_.a * f32(scale)}, nil
		}
	}
	return {}, "unexpected args"
}

// Registers the style spec's own functions.
add_builtin_functions :: proc(t: ^testing.T, builder: ^Registry_Builder, loc := #caller_location) {
	err := mln_style.register_builtin_functions(&builder.functions)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("refused: %v", err), loc)
	}
}

// Fails the test if a registration did.
expect_added :: proc(t: ^testing.T, err: mln_plugin.Error, loc := #caller_location) {
	if err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&b, err)
		testing.fail_now(t, strings.to_string(b), loc)
	}
}

// The expression of the JSON `text`. Release it with `support.arc_release`.
must_parse :: proc(
	t: ^testing.T,
	registry: ^Registry,
	text: string,
	loc := #caller_location,
) -> ^mln_style.Shared_Expr {
	json_, json_err := serde_json.from_str(text)
	defer serde_json.value_destroy(&json_)
	testing.expectf(t, json_err == nil, "%s: %v", text, json_err, loc = loc)
	ctx := mln_style.parsing_context_make(registry_functions(registry))
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(&json_)
	expr, ok := mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
	if !ok {
		errors := mln_style.parsing_context_combined_errors(&ctx, context.temp_allocator)
		testing.fail_now(t, fmt.tprintf("parse failed: %s", errors), loc)
	}
	return expr
}

// Free the result with `mln_style.expression_value_destroy`.
must_evaluate :: proc(
	t: ^testing.T,
	expr: ^mln_style.Expr,
	cx: ^mln_style.Evaluation_Context,
	loc := #caller_location,
) -> mln_style.Expression_Value {
	value, err := mln_style.expr_evaluate(expr, cx)
	if err != nil {
		testing.fail_now(t, mln_style.evaluation_error_message(err), loc)
	}
	return value
}

// Borrows `want`.
expect_evaluates :: proc(
	t: ^testing.T,
	expr: ^mln_style.Expr,
	cx: ^mln_style.Evaluation_Context,
	want: mln_style.Expression_Value,
	loc := #caller_location,
) {
	want := want
	value := must_evaluate(t, expr, cx, loc)
	defer mln_style.expression_value_destroy(&value)
	testing.expectf(t, mln_style.expression_value_equal(&value, &want), "got %v, want %v", value, want, loc = loc)
}

@(test)
plugin__expression__tests__pure_expression_plugin_folds_constants_and_dispatches_overloads :: proc(t: ^testing.T) {
	testkit.begin(t)
	calls := support.arc_create(Shared_Calls{})
	defer support.arc_release(calls)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	add_builtin_functions(t, &builder)
	expect_added(
		t,
		registry_builder_add_expression_plugin(
			&builder,
			Math_Plugin{calls = support.arc_clone(calls)},
			&math_plugin_type,
		),
	)
	expect_added(t, registry_builder_add_expression_plugin(&builder, Sum_Plugin{}, &sum_plugin_type))
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)

	expr := must_parse(t, registry, `["acme:sum-or-double", 21]`)
	defer support.arc_release(expr)
	// Constant folding ran once during parse.
	testing.expect_value(t, sync.atomic_load_explicit(&calls.calls, .Relaxed), 1)
	expect_evaluates(t, &expr.expr, &mln_style.Evaluation_Context{}, 42.0)
	testing.expect_value(t, sync.atomic_load_explicit(&calls.calls, .Relaxed), 1)

	two_arg_expr := must_parse(t, registry, `["acme:sum-or-double", 19, 23]`)
	defer support.arc_release(two_arg_expr)
	expect_evaluates(t, &two_arg_expr.expr, &mln_style.Evaluation_Context{}, 42.0)

	varargs_expr := must_parse(t, registry, `["acme:sum", 1, 2, 3, 4]`)
	defer support.arc_release(varargs_expr)
	expect_evaluates(t, &varargs_expr.expr, &mln_style.Evaluation_Context{}, 10.0)
}

@(test)
plugin__expression__tests__camera_and_tile_context_flow_to_expression_plugin :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_added(t, registry_builder_add_expression_plugin(&builder, Context_Plugin{}, &context_plugin_type))
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)

	expr := must_parse(t, registry, `["acme:pitch-plus-z"]`)
	defer support.arc_release(expr)

	camera := mln_style.Camera_Context{}
	camera.pitch = 35.0
	tile := mln_style.canonical_tile_id_make(12, 1, 2)
	eval_cx := mln_style.Evaluation_Context {
		camera    = camera,
		canonical = &tile,
	}
	expect_evaluates(t, &expr.expr, &eval_cx, 47.0)
}

@(test)
plugin__expression__tests__array_json_object_json_and_color_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	add_builtin_functions(t, &builder)
	expect_added(
		t,
		registry_builder_add_expression_plugin(&builder, Json_And_Color_Plugin{}, &json_and_color_plugin_type),
	)
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)

	arr_expr := must_parse(t, registry, `["acme:wrap", ["literal", [1, 2, 3]]]`)
	defer support.arc_release(arr_expr)
	out := must_evaluate(t, &arr_expr.expr, &mln_style.Evaluation_Context{})
	defer mln_style.expression_value_destroy(&out)
	testing.expect_value(t, mln_style.stringify(&out, context.temp_allocator), `{"items":[1,2,3]}`)

	color_expr := must_parse(t, registry, `["acme:wrap", ["rgba", 255, 0, 0, 1], 0.5]`)
	defer support.arc_release(color_expr)
	color_value := must_evaluate(t, &color_expr.expr, &mln_style.Evaluation_Context{})
	defer mln_style.expression_value_destroy(&color_value)
	color, ok := color_value.(mln_style.Color)
	if !ok {
		testing.fail_now(t, "expected color")
	}
	testing.expect(t, abs(mln_style.color_straight_rgba(color)[0] - 1.0) < 1e-5)
	testing.expect(t, abs(mln_style.color_straight_rgba(color)[3] - 0.5) < 1e-5)
}

@(test)
plugin__expression__tests__duplicate_expression_plugins_return_typed_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_added(t, registry_builder_add_expression_plugin(&builder, Context_Plugin{}, &context_plugin_type))
	dup := registry_builder_add_expression_plugin(&builder, Context_Plugin{}, &context_plugin_type)
	if dup == nil {
		testing.fail_now(t, "registered twice")
	}
	testing.expect_value(t, dup.status, mln_plugin.Status.Already_Exists)
}

Nan_Color_Plugin :: struct {}

@(rodata)
NAN_COLOR_PLUGIN_TYPE := mln_plugin.Expression_Plugin_Type(Nan_Color_Plugin) {
	name      = "acme:nan-color",
	overloads = nan_color_plugin_overloads,
	evaluate  = nan_color_plugin_evaluate,
}

nan_color_plugin_overloads :: proc(
	plugin: ^Nan_Color_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	return overload_list(
		allocator,
		mln_plugin.Expr_Overload_Desc {
			params = fixed_params(allocator),
			result = mln_plugin.Expr_Type_Color{},
			capabilities = {.Host},
		},
	)
}

nan_color_plugin_evaluate :: proc(
	plugin: ^Nan_Color_Plugin,
	_: int,
	_: []mln_plugin.Expr_Arg,
	_: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	return mln_plugin.Color{1.0, 0.0, 0.0, math.nan_f32()}, nil
}

Color_Array_Identity_Plugin :: struct {}

@(rodata)
COLOR_ARRAY_IDENTITY_PLUGIN_TYPE := mln_plugin.Expression_Plugin_Type(Color_Array_Identity_Plugin) {
	name      = "acme:color-array",
	overloads = color_array_identity_plugin_overloads,
	evaluate  = color_array_identity_plugin_evaluate,
}

color_array_identity_plugin_overloads :: proc(
	plugin: ^Color_Array_Identity_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	return overload_list(
		allocator,
		mln_plugin.Expr_Overload_Desc {
			params = fixed_params(allocator, mln_plugin.expr_type_array(mln_plugin.Expr_Type_Color{}, allocator)),
			result = mln_plugin.expr_type_array(mln_plugin.Expr_Type_Color{}, allocator),
		},
	)
}

color_array_identity_plugin_evaluate :: proc(
	plugin: ^Color_Array_Identity_Plugin,
	_: int,
	args: []mln_plugin.Expr_Arg,
	_: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	if len(args) == 1 {
		if json_, ok := args[0].(mln_plugin.Expr_Arg_Array_Json); ok {
			return mln_plugin.Expr_Value_Json(strings.clone(string(json_), allocator)), nil
		}
	}
	return {}, "expected array json"
}

@(test)
plugin__expression__tests__non_finite_color_returns_error_and_color_array_round_trips :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	add_builtin_functions(t, &builder)
	expect_added(t, registry_builder_add_expression_plugin(&builder, Nan_Color_Plugin{}, &NAN_COLOR_PLUGIN_TYPE))
	expect_added(
		t,
		registry_builder_add_expression_plugin(
			&builder,
			Color_Array_Identity_Plugin{},
			&COLOR_ARRAY_IDENTITY_PLUGIN_TYPE,
		),
	)
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)

	nan_expr := must_parse(t, registry, `["acme:nan-color"]`)
	defer support.arc_release(nan_expr)
	nan_value, err := mln_style.expr_evaluate(&nan_expr.expr, &mln_style.Evaluation_Context{})
	defer mln_style.expression_value_destroy(&nan_value)
	if err == nil {
		testing.fail_now(t, "evaluated")
	}
	message := mln_style.evaluation_error_message(err)
	testing.expectf(t, strings.contains(message, "non-finite color"), "%s", message)

	arr_expr := must_parse(t, registry, `["acme:color-array", ["literal", []]]`)
	defer support.arc_release(arr_expr)
	expect_evaluates(
		t,
		&arr_expr.expr,
		&mln_style.Evaluation_Context{},
		mln_style.Expression_Value([dynamic]mln_style.Expression_Value{}),
	)

	colors_expr := must_parse(
		t,
		registry,
		`[
			"acme:color-array",
			["semiliteral", [["rgba", 127.5, 64.25, 0, 0.75], ["to-color", "color(display-p3 1 0 0)"]]]
		]`,
	)
	defer support.arc_release(colors_expr)
	colors_value := must_evaluate(t, &colors_expr.expr, &mln_style.Evaluation_Context{})
	defer mln_style.expression_value_destroy(&colors_value)
	colors, ok := colors_value.([dynamic]mln_style.Expression_Value)
	if !ok {
		testing.fail_now(t, "expected color array")
	}
	testing.expect_value(t, len(colors), 2)
	if len(colors) != 2 {
		return
	}
	fractional, fractional_ok := colors[0].(mln_style.Color)
	p3_red, p3_red_ok := colors[1].(mln_style.Color)
	if !fractional_ok || !p3_red_ok {
		testing.fail_now(t, fmt.tprintf("expected two Color values: %v", colors))
	}
	rgba := mln_style.color_straight_rgba(fractional)
	r, g, b, a := rgba[0], rgba[1], rgba[2], rgba[3]
	testing.expectf(t, abs(r - f32(127.5) / f32(255.0)) < 1e-4, "fractional r lost precision: %v", r)
	testing.expectf(t, abs(g - f32(64.25) / f32(255.0)) < 1e-4, "fractional g lost precision: %v", g)
	testing.expect(t, abs(b - 0.0) < 1e-4)
	testing.expect(t, abs(a - 0.75) < 1e-4)
	expected_p3, expected_p3_ok := mln_style.color_parse("color(display-p3 1 0 0)")
	testing.expect(t, expected_p3_ok)
	testing.expectf(
		t,
		mln_style.color_straight_rgba(p3_red)[0] > 1.0,
		"wide-gamut display-p3 red was clipped to sRGB: %v",
		p3_red,
	)
	testing.expect(
		t,
		abs(mln_style.color_straight_rgba(p3_red)[0] - mln_style.color_straight_rgba(expected_p3)[0]) < 1e-4,
	)
}

Undelared_Context_Probe :: struct {}

@(rodata)
UNDELARED_CONTEXT_PROBE_TYPE := mln_plugin.Expression_Plugin_Type(Undelared_Context_Probe) {
	name      = "acme:context-probe",
	overloads = undelared_context_probe_overloads,
	evaluate  = undelared_context_probe_evaluate,
}

undelared_context_probe_overloads :: proc(
	plugin: ^Undelared_Context_Probe,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	return overload_list(
		allocator,
		mln_plugin.Expr_Overload_Desc {
			params = fixed_params(allocator, mln_plugin.Expr_Type_Number{}),
			result = mln_plugin.Expr_Type_Number{},
			capabilities = {.Host},
		},
	)
}

undelared_context_probe_evaluate :: proc(
	plugin: ^Undelared_Context_Probe,
	_: int,
	args: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	if cx.camera != nil || cx.tile != nil {
		return {}, "received undeclared camera or tile context"
	}
	if len(args) == 1 {
		if x, ok := args[0].(f64); ok {
			return x + 1.0, nil
		}
	}
	return {}, "expected number"
}

Camera_Zoom_Plugin :: struct {}

@(rodata)
CAMERA_ZOOM_PLUGIN_TYPE := mln_plugin.Expression_Plugin_Type(Camera_Zoom_Plugin) {
	name      = "acme:cam-zoom",
	overloads = camera_zoom_plugin_overloads,
	evaluate  = camera_zoom_plugin_evaluate,
}

camera_zoom_plugin_overloads :: proc(
	plugin: ^Camera_Zoom_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	return overload_list(
		allocator,
		mln_plugin.Expr_Overload_Desc {
			params = fixed_params(allocator),
			result = mln_plugin.Expr_Type_Number{},
			capabilities = {.Camera},
		},
	)
}

camera_zoom_plugin_evaluate :: proc(
	plugin: ^Camera_Zoom_Plugin,
	_: int,
	_: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	camera := cx.camera
	if camera == nil {
		return {}, "missing camera"
	}
	if cx.tile != nil {
		return {}, "received undeclared tile context"
	}
	return camera.zoom, nil
}

@(test)
plugin__expression__tests__callback_context_is_gated_by_overload_capabilities :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	expect_added(
		t,
		registry_builder_add_expression_plugin(&builder, Undelared_Context_Probe{}, &UNDELARED_CONTEXT_PROBE_TYPE),
	)
	expect_added(t, registry_builder_add_expression_plugin(&builder, Camera_Zoom_Plugin{}, &CAMERA_ZOOM_PLUGIN_TYPE))
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)

	expr := must_parse(t, registry, `["acme:context-probe", ["acme:cam-zoom"]]`)
	defer support.arc_release(expr)

	camera := mln_style.Camera_Context{}
	camera.zoom = 11.5
	tile := mln_style.canonical_tile_id_make(5, 3, 2)
	eval_cx := mln_style.Evaluation_Context {
		camera    = camera,
		canonical = &tile,
	}
	expect_evaluates(t, &expr.expr, &eval_cx, 12.5)
}

// A plugin whose overloads take anything and return what a test's proc says.
Echo_Plugin :: struct {
	drops: ^int, // Borrowed: valid until the test ends.
	args:  ^[dynamic]string, // Borrowed: valid until the test ends. In temp memory.
}

@(rodata)
ECHO_PLUGIN_TYPE := mln_plugin.Expression_Plugin_Type(Echo_Plugin) {
	name = "test:echo",
	overloads = proc(plugin: ^Echo_Plugin, allocator: runtime.Allocator) -> []mln_plugin.Expr_Overload_Desc {
		return overload_list(
			allocator,
			mln_plugin.Expr_Overload_Desc {
				params = fixed_params(allocator, mln_plugin.Expr_Type_Value{}),
				result = mln_plugin.Expr_Type_Value{},
				capabilities = {.Host},
			},
			mln_plugin.Expr_Overload_Desc {
				params = fixed_params(allocator, mln_plugin.Expr_Type_String{}, mln_plugin.Expr_Type_Boolean{}),
				result = mln_plugin.expr_type_array_n(mln_plugin.Expr_Type_Color{}, 2, allocator),
				capabilities = {.Host},
			},
		)
	},
	evaluate = proc(
		plugin: ^Echo_Plugin,
		overload_index: int,
		args: []mln_plugin.Expr_Arg,
		cx: ^mln_plugin.Expr_Eval_Cx,
		allocator: runtime.Allocator,
	) -> (
		value: mln_plugin.Expr_Value,
		err: Maybe(string),
	) {
		append(plugin.args, fmt.tprint(args))
		if overload_index == 1 {
			text := args[0].(mln_plugin.Expr_Arg_String)
			return mln_plugin.Expr_Value_Json(strings.clone(string(text), allocator)), nil
		}
		#partial switch arg in args[0] {
		case mln_plugin.Expr_Arg_String:
			value = mln_plugin.Expr_Value_String(strings.clone(string(arg), allocator))
		case mln_plugin.Expr_Arg_Array_Json:
			value = mln_plugin.Expr_Value_Json(strings.clone(string(arg), allocator))
		case mln_plugin.Expr_Arg_Object_Json:
			value = mln_plugin.Expr_Value_Json(strings.clone(string(arg), allocator))
		case bool:
			value = arg
		case f64:
			value = arg
		case mln_plugin.Color:
			value = arg
		case:
			value = mln_plugin.Expr_Value_Null{}
		}
		return value, nil
	},
	destroy = proc(plugin: ^Echo_Plugin) {plugin.drops^ += 1},
}

// `functions` parses `text`, whose value is `want` as `stringify` has it, or
// whose error is `want`.
expect_echo :: proc(
	t: ^testing.T,
	functions: ^mln_style.Functions,
	text: string,
	want: string,
	loc := #caller_location,
) {
	json_, json_err := serde_json.from_str(text, context.temp_allocator)
	testing.expectf(t, json_err == nil, "%s: %v", text, json_err, loc = loc)
	ctx := mln_style.parsing_context_make(functions)
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(&json_)
	expr, ok := mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
	if !ok {
		errors := mln_style.parsing_context_combined_errors(&ctx, context.temp_allocator)
		testing.fail_now(t, fmt.tprintf("parse failed: %s", errors), loc)
	}
	defer support.arc_release(expr)
	value, err := mln_style.expr_evaluate(&expr.expr, &mln_style.Evaluation_Context{})
	defer mln_style.expression_value_destroy(&value)
	got :=
		mln_style.evaluation_error_message(err) if err != nil else mln_style.stringify(&value, context.temp_allocator)
	testing.expect_value(t, got, want, loc = loc)
}

// Every kind of value goes to a plugin and comes back, JSON by the overload's
// result type; a refused result is an error. The overloads share one plugin,
// which drops with the last of them, or at once when its registration fails.
@(test)
port__plugin__expression__values_cross_and_the_plugin_drops_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops: int
	args := make([dynamic]string, context.temp_allocator)
	functions := support.arc_create(mln_style.functions_make(), mln_style.functions_destroy)
	testing.expect(t, mln_style.register_builtin_functions(functions) == nil)
	register :: proc(functions: ^mln_style.Functions, plugin: Echo_Plugin) -> mln_plugin.Error {
		return register_expression_plugin(
			functions,
			support.erased_make(plugin, ECHO_PLUGIN_TYPE.destroy),
			(^mln_plugin.Expression_Plugin_Type(struct {}))(&ECHO_PLUGIN_TYPE),
		)
	}
	testing.expect(t, register(functions, {&drops, &args}) == nil)
	testing.expect_value(t, drops, 0)
	taken := register(functions, {&drops, &args})
	if testing.expect(t, taken != nil) {
		testing.expect_value(t, taken.message, "expression function 'test:echo' is already registered")
	}
	testing.expect_value(t, drops, 1)

	expect_echo(t, functions, `["test:echo", null]`, "null")
	expect_echo(t, functions, `["test:echo", true]`, "true")
	expect_echo(t, functions, `["test:echo", 1.5]`, "1.5")
	expect_echo(t, functions, `["test:echo", "a\"b"]`, `"a\"b"`)
	expect_echo(t, functions, `["test:echo", ["rgba", 255, 0, 0, 0.5]]`, `"rgba(255,0,0,0.5)"`)
	expect_echo(
		t,
		functions,
		`["test:echo", ["literal", {"b": [1, null, 0.1], "a": {"c": -1e-7}}]]`,
		`{"a":{"c":-1e-7},"b":[1,null,0.1]}`,
	)
	expect_echo(t, functions, `["test:echo", ["literal", ["x", 2]]]`, `["x",2]`)
	expect_echo(t, functions, `["test:echo", ["image", "pin"]]`, `{"available":false,"name":"pin"}`)

	// JSON for an array of colors.
	expect_echo(
		t,
		functions,
		`["test:echo", "[\"red\", [\"to-color\", \"blue\"]]", true]`,
		`["rgba(255,0,0,1)","rgba(0,0,255,1)"]`,
	)
	expect_echo(
		t,
		functions,
		`["test:echo", "[\"red\",", true]`,
		"invalid JSON expression result: EOF while parsing a value at line 1 column 7",
	)
	expect_echo(
		t,
		functions,
		`["test:echo", "[\"red\", \"nope\"]", true]`,
		"invalid color string in JSON result: 'nope'",
	)
	expect_echo(
		t,
		functions,
		`["test:echo", "[[\"to-color\", \"nope\"]]", true]`,
		"invalid to-color string in JSON result: 'nope'",
	)
	expect_echo(
		t,
		functions,
		`["test:echo", "[[\"rgba\", 1, 2, 3, \"x\"]]", true]`,
		"invalid rgba components in JSON color result",
	)
	expect_echo(
		t,
		functions,
		`["test:echo", "[[\"rgba\", 1e300, 2, 3, 1]]", true]`,
		"non-finite rgba component in JSON color result",
	)
	expect_echo(
		t,
		functions,
		`["test:echo", "[[\"rgb\", 1, 2, 3]]", true]`,
		"expected CSS color string or serialized color array in JSON result",
	)
	expect_echo(
		t,
		functions,
		`["test:echo", "[[\"rgba\", 255, 0, 0, 1.5], [\"rgba\", 0, 255, 0, -1]]", true]`,
		`["rgba(255,0,0,1)","rgba(0,255,0,0)"]`,
	)
	for other in ([?]string{`[\"rgbx\", 1, 2, 3, 4]`, `[\"to-colour\", \"red\"]`, `[]`}) {
		expect_echo(
			t,
			functions,
			fmt.tprintf(`["test:echo", "[%s]", true]`, other),
			"expected CSS color string or serialized color array in JSON result",
		)
	}
	expect_echo(t, functions, `["test:echo", "[4]", true]`, "expected color value in JSON result")
	expect_echo(
		t,
		functions,
		`["test:echo", "{\"a\": 1}", true]`,
		"Expected value to be of type array<color, 2>, but found object instead.",
	)

	support.arc_release(functions)
	testing.expect_value(t, drops, 2)
}

// An argument reaches a plugin by its value's kind: JSON for the lists and the
// objects, also those of the kinds that a plugin doesn't know, and nothing for
// what has no JSON of either.
@(test)
port__plugin__expression__arguments_are_json_by_their_shape :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := support.arc_create(mln_style.functions_make(), mln_style.functions_destroy)
	defer support.arc_release(functions)
	testing.expect(t, mln_style.register_builtin_functions(functions) == nil)
	cases := [?]struct {
		text: string,
		want: Evaluated_Expr_Arg,
	} {
		{`["literal", {"a": 1}]`, Evaluated_Expr_Arg_Object_Json(`{"a":1.0}`)},
		{`["literal", [1, 2]]`, Evaluated_Expr_Arg_Array_Json(`[1.0,2.0]`)},
		{`["literal", ["a", null]]`, Evaluated_Expr_Arg_Array_Json(`["a",null]`)},
		{`["format", "a", {}]`, Evaluated_Expr_Arg_Array_Json(`["format","a",{}]`)},
		{`["image", "pin"]`, Evaluated_Expr_Arg_Object_Json(`{"available":false,"name":"pin"}`)},
	}
	for &case_ in cases {
		json_, json_err := serde_json.from_str(case_.text, context.temp_allocator)
		testing.expect(t, json_err == nil)
		ctx := mln_style.parsing_context_make(functions)
		defer mln_style.parsing_context_destroy(&ctx)
		convertible := mln_style.convertible_from_t(&json_)
		expr, parsed := mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
		if !testing.expect(t, parsed, case_.text) {
			continue
		}
		defer support.arc_release(expr)
		arg, err := eval_expr_arg(&expr.expr, &mln_style.Evaluation_Context{})
		defer evaluated_expr_arg_destroy(&arg)
		testing.expectf(t, err == nil && arg == case_.want, "%s: %v", case_.text, arg)
	}
}

// Each component of a plugin's color must be finite, and each of a serialized one
// is a 255th.
@(test)
port__plugin__expression__each_component_of_a_color_counts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := mln_style.Type(mln_style.Type_Color{})
	for i in 0 ..< 4 {
		for bad in ([3]f32{math.nan_f32(), math.INF_F32, math.NEG_INF_F32}) {
			rgba := [4]f32{0.1, 0.2, 0.3, 0.4}
			rgba[i] = bad
			_, err := convert_expr_result(mln_plugin.Color{rgba[0], rgba[1], rgba[2], rgba[3]}, &expected)
			testing.expectf(
				t,
				mln_style.evaluation_error_message(err) == "expression plugin returned non-finite color component",
				"component %d of %v",
				i,
				bad,
			)
		}
	}
	value, err := convert_expr_result(
		mln_plugin.Expr_Value_Json(strings.clone(`["rgba", 10, 20, 30, 0.5]`)),
		&expected,
	)
	testing.expect(t, err == nil)
	testing.expect_value(
		t,
		value.(mln_style.Color),
		mln_style.color_rgba(f32(f64(10) / 255), f32(f64(20) / 255), f32(f64(30) / 255), 0.5),
	)
}

// A plugin of one overload without arguments, which declares `capabilities`,
// writes down what it is given and returns a color of alpha 2.
Reader_Plugin :: struct {
	capabilities: mln_plugin.Expr_Capabilities,
	camera:       ^Maybe(mln_plugin.Expr_Camera), // Borrowed: valid until the test ends.
	tile:         ^Maybe(mln_plugin.Canonical_Tile_Id), // Borrowed: valid until the test ends.
}

@(rodata)
READER_PLUGIN_TYPE := mln_plugin.Expression_Plugin_Type(Reader_Plugin) {
	name = "test:reader",
	overloads = proc(plugin: ^Reader_Plugin, allocator: runtime.Allocator) -> []mln_plugin.Expr_Overload_Desc {
		return overload_list(
			allocator,
			mln_plugin.Expr_Overload_Desc {
				params = fixed_params(allocator),
				result = mln_plugin.Expr_Type_Color{},
				capabilities = plugin.capabilities,
			},
		)
	},
	evaluate = proc(
		plugin: ^Reader_Plugin,
		overload_index: int,
		args: []mln_plugin.Expr_Arg,
		cx: ^mln_plugin.Expr_Eval_Cx,
		allocator: runtime.Allocator,
	) -> (
		value: mln_plugin.Expr_Value,
		err: Maybe(string),
	) {
		plugin.camera^ = cx.camera^ if cx.camera != nil else nil
		plugin.tile^ = cx.tile
		return mln_plugin.Color{0.5, 0.25, 0, 2}, nil
	},
}

// Each capability is a dependency of the expression, and the camera and the
// tile reach only an overload that declares them, whole. A color's alpha is
// clamped.
@(test)
port__plugin__expression__an_overload_reads_what_it_declares :: proc(t: ^testing.T) {
	testkit.begin(t)
	camera := mln_style.Camera_Context {
		zoom             = 1,
		bearing          = 2,
		pitch            = 3,
		roll             = 4,
		field_of_view    = 5,
		center_altitude  = 6,
		viewport_width   = 7,
		viewport_height  = 8,
		meters_per_pixel = 9,
		is_globe         = true,
	}
	center, center_err := mln_style.lat_lng_make(10, 20)
	testing.expect(t, center_err == nil)
	camera.center = center
	tile := mln_style.canonical_tile_id_make(12, 34, 56)
	eval_cx := mln_style.Evaluation_Context {
		camera    = camera,
		canonical = &tile,
	}

	Declared :: struct {
		capabilities: mln_plugin.Expr_Capabilities,
		dependencies: mln_style.Dependencies,
	}
	for declared in ([?]Declared{{{.Camera}, {.Camera}}, {{.Host}, {.Host}}, {{.Tile}, {.Tile}}, {{.Feature}, {.Feature}}, {mln_plugin.Expr_Capabilities{.Camera, .Tile}, {.Camera, .Tile}}}) {
		functions := support.arc_create(mln_style.functions_make(), mln_style.functions_destroy)
		defer support.arc_release(functions)
		given_camera: Maybe(mln_plugin.Expr_Camera)
		given_tile: Maybe(mln_plugin.Canonical_Tile_Id)
		register_err := register_expression_plugin(
			functions,
			support.erased_make(Reader_Plugin{declared.capabilities, &given_camera, &given_tile}),
			(^mln_plugin.Expression_Plugin_Type(struct {}))(&READER_PLUGIN_TYPE),
		)
		testing.expect(t, register_err == nil)

		json_, json_err := serde_json.from_str(`["test:reader"]`, context.temp_allocator)
		testing.expect(t, json_err == nil)
		ctx := mln_style.parsing_context_make(functions)
		defer mln_style.parsing_context_destroy(&ctx)
		convertible := mln_style.convertible_from_t(&json_)
		expr, parsed := mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
		if !testing.expect(t, parsed) {
			return
		}
		defer support.arc_release(expr)
		testing.expect_value(t, expr.expr.deps, declared.dependencies)
		value, err := mln_style.expr_evaluate(&expr.expr, &eval_cx)
		testing.expect(t, err == nil)
		testing.expect_value(t, value.(mln_style.Color), mln_style.color_rgba(0.5, 0.25, 0, 1))

		if .Camera in declared.capabilities {
			testing.expect_value(
				t,
				given_camera,
				mln_plugin.Expr_Camera {
					zoom = 1,
					bearing = 2,
					pitch = 3,
					roll = 4,
					field_of_view = 5,
					center = {latitude = 10, longitude = 20},
					center_altitude = 6,
					viewport_width = 7,
					viewport_height = 8,
					meters_per_pixel = 9,
					is_globe = true,
				},
			)
		} else {
			testing.expect(t, given_camera == nil)
		}
		if .Tile in declared.capabilities {
			testing.expect_value(t, given_tile, mln_plugin.Canonical_Tile_Id{12, 34, 56})
		} else {
			testing.expect(t, given_tile == nil)
		}
	}
}

// Tests of plugin_extension.odin.

// A legacy function of a type that interpolates does so without naming its kind.
@(test)
port__plugin__extension__a_legacy_function_interpolates :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := support.arc_create(mln_style.functions_make(), mln_style.functions_destroy)
	defer support.arc_release(functions)
	testing.expect(t, mln_style.register_builtin_functions(functions) == nil)
	compiled, err := compile_property_value(f32, `{"stops": [[0, 0], [10, 10]]}`, functions)
	if !testing.expect(t, err == nil) {
		return
	}
	defer mln_style.property_value_destroy(&compiled.property)
	testing.expect_value(t, compiled.dependencies, mln_style.Dependencies{.Zoom})
	parameters := mln_style.property_evaluation_parameters_make(5)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	testing.expect_value(t, eval_property_value(&compiled.property, &parameters, -1), 5)
}

// A compiled value is evaluated with the camera and the tile of the
// parameters.
@(test)
port__plugin__extension__a_value_reads_the_camera_and_the_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := support.arc_create(mln_style.functions_make(), mln_style.functions_destroy)
	defer support.arc_release(functions)
	camera: Maybe(mln_plugin.Expr_Camera)
	tile: Maybe(mln_plugin.Canonical_Tile_Id)
	capabilities := mln_plugin.Expr_Capabilities{.Camera, .Tile}
	register_err := register_expression_plugin(
		functions,
		support.erased_make(Reader_Plugin{capabilities, &camera, &tile}),
		(^mln_plugin.Expression_Plugin_Type(struct {}))(&READER_PLUGIN_TYPE),
	)
	testing.expect(t, register_err == nil)
	compiled, err := compile_property_value(mln_style.Color, `["test:reader"]`, functions)
	if !testing.expect(t, err == nil) {
		return
	}
	defer mln_style.property_value_destroy(&compiled.property)
	testing.expect_value(t, compiled.dependencies, mln_style.Dependencies{.Camera, .Tile})
	parameters := mln_style.property_evaluation_parameters_make(5)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	fallback := mln_style.color_rgba(0, 0, 1, 1)
	half := mln_style.color_rgba(0.5, 0.25, 0, 1)
	testing.expect_value(t, eval_property_value(&compiled.property, &parameters, fallback), half)
	testing.expect(t, camera == nil && tile == nil)
	given := mln_style.Camera_Context{}
	given.pitch = 35
	parameters.camera = given
	parameters.canonical = mln_style.canonical_tile_id_make(5, 3, 2)
	testing.expect_value(t, eval_property_value(&compiled.property, &parameters, fallback), half)
	got, ok := camera.?
	testing.expect(t, ok && got.pitch == 35)
	testing.expect_value(t, tile, mln_plugin.Canonical_Tile_Id{5, 3, 2})
}

// A member whose value is an object of a number "width", a color "color" and a
// pair "offset", each compiled by the host.
Paint_Member :: struct {
	name:  string, // A constant.
	place: mln_plugin.Member_Place,
	drops: ^int, // Borrowed: valid until the test ends. Counts the member's and its values' drops.
}

@(rodata)
PAINT_MEMBER_TYPE := mln_plugin.Style_Member_Type(Paint_Member) {
	place = proc(member: ^Paint_Member) -> mln_plugin.Member_Place {return member.place},
	parse = paint_member_parse,
	destroy = proc(member: ^Paint_Member) {member.drops^ += 1},
}

Paint_Value :: struct {
	width:  mln_plugin.Compiled_Expr(f32), // Owned.
	color:  mln_plugin.Compiled_Expr(mln_plugin.Color), // Owned.
	offset: mln_plugin.Compiled_Expr([2]f32), // Owned.
	drops:  ^int, // Borrowed: valid until the test ends.
}

paint_value_destroy :: proc(value: ^Paint_Value) {
	mln_plugin.compiled_expr_destroy(&value.width)
	mln_plugin.compiled_expr_destroy(&value.color)
	mln_plugin.compiled_expr_destroy(&value.offset)
	value.drops^ += 1
}

paint_member_parse :: proc(
	member: ^Paint_Member,
	json_: string,
	cx: ^mln_plugin.Expr_Compile_Cx,
	allocator: runtime.Allocator,
) -> (
	value: support.Erased,
	err: mln_plugin.Error,
) {
	member_text :: proc(document: serde_json.Value, name: string) -> string {
		return serde_json.to_string(serde_json.value_index(document, name), context.temp_allocator)
	}
	document, json_err := serde_json.from_str(json_, context.temp_allocator)
	fmt.assertf(json_err == nil, "%s: %v", json_, json_err)
	paint := Paint_Value {
		drops = member.drops,
	}
	compiled: bool
	defer if !compiled {
		paint_value_destroy(&paint)
	}
	paint.width = mln_plugin.expr_compile_cx_compile_f32(cx, member_text(document, "width")) or_return
	paint.color = mln_plugin.expr_compile_cx_compile_color(cx, member_text(document, "color")) or_return
	paint.offset = mln_plugin.expr_compile_cx_compile_vec2(cx, member_text(document, "offset")) or_return
	compiled = true
	return support.erased_make(paint, paint_value_destroy, allocator), nil
}

// `member` as an engine member: a strong reference.
paint_member :: proc(member: Paint_Member) -> (erased: ^mln_style.Erased_Member, err: mln_plugin.Error) {
	type := new_clone(PAINT_MEMBER_TYPE, context.temp_allocator)
	type.name = member.name
	return build_member_plugin(
		support.erased_make(member, type.destroy),
		(^mln_plugin.Style_Member_Type(struct {}))(type),
	)
}

// `member`'s value that `text` gives.
parse_paint :: proc(
	member: ^mln_style.Erased_Member,
	text: string,
) -> (
	parsed: ^support.Arc_Erased,
	dependencies: mln_style.Dependencies,
	err: Maybe(mln_style.Convertible_Error),
) {
	json_, json_err := serde_json.from_str(text, context.temp_allocator)
	fmt.assertf(json_err == nil, "%s: %v", text, json_err)
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	convertible := mln_style.convertible_from_t(&json_)
	return mln_style.erased_member_parse_with_dependencies(member, &convertible, functions)
}

// A constant compiles inline and an expression to one that the engine evaluates
// with the frame's inputs, which the member's dependencies name; the parsed
// value and the member drop with their last references.
@(test)
port__plugin__extension__a_member_compiles_constants_and_expressions :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops: int
	member, err := paint_member({"test:paint", .Layer, &drops})
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, mln_style.erased_member_name(member), "test:paint")
	testing.expect_value(t, mln_style.erased_member_place(member), mln_style.Place.Layer)

	constants, constant_dependencies, constants_err := parse_paint(
		member,
		`{"width": 2.5, "color": "rgba(255, 0, 0, 0.5)", "offset": [1, -2]}`,
	)
	testing.expect(t, constants_err == nil)
	testing.expect_value(t, constant_dependencies, mln_style.Dependencies{})
	parameters := mln_style.property_evaluation_parameters_make(5)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	if paint, ok := support.arc_erased_get(constants, Paint_Value); testing.expect(t, ok) {
		testing.expect(t, mln_plugin.compiled_expr_constant_value(&paint.width) != nil)
		testing.expect(t, mln_plugin.compiled_expr_constant_value(&paint.color) != nil)
		testing.expect(t, mln_plugin.compiled_expr_constant_value(&paint.offset) != nil)
		testing.expect_value(t, eval_compiled_f32(&paint.width, &parameters, 9), 2.5)
		testing.expect_value(t, eval_compiled_color(&paint.color, &parameters, {}), mln_plugin.Color{1, 0, 0, 0.5})
		testing.expect_value(t, eval_compiled_vec2(&paint.offset, &parameters, {}), [2]f32{1, -2})
	}
	support.arc_release(constants)
	testing.expect_value(t, drops, 1)

	expressions, dependencies, expressions_err := parse_paint(
		member,
		`{
			"width": ["interpolate", ["linear"], ["zoom"], 0, 0, 10, 20],
			"color": ["step", ["zoom"], "red", 5, "rgba(0, 0, 255, 0.25)"],
			"offset": ["global-state", "offset"]
		}`,
	)
	testing.expect(t, expressions_err == nil)
	testing.expect_value(t, dependencies, mln_style.Dependencies{.Zoom, .Global_State})
	paint, ok := support.arc_erased_get(expressions, Paint_Value)
	if testing.expect(t, ok) {
		testing.expect(t, mln_plugin.compiled_expr_handle(&paint.width) != nil)
		testing.expect_value(t, eval_compiled_f32(&paint.width, &parameters, 9), 10)
		testing.expect_value(t, eval_compiled_color(&paint.color, &parameters, {}), mln_plugin.Color{0, 0, 1, 0.25})
		// A plugin's fallback may have an alpha that is no number.
		testing.expect_value(
			t,
			eval_compiled_color(&paint.color, &parameters, {0, 0, 0, math.nan_f32()}),
			mln_plugin.Color{0, 0, 1, 0.25},
		)
		// Without a value, the fallback.
		testing.expect_value(t, eval_compiled_vec2(&paint.offset, &parameters, {7, 8}), [2]f32{7, 8})

		state := mln_style.value_object_make()
		pair := make([dynamic]mln_style.Feature_Value)
		append(&pair, mln_style.Feature_Value(f64(3)), mln_style.Feature_Value(f64(4)))
		_, _ = mln_style.sorted_map_insert(&state, strings.clone("offset"), mln_style.Feature_Value(pair))
		parameters.global_state = support.arc_create(
			mln_style.Shared_Global_State_Map{global_state_map = state},
			mln_style.shared_global_state_map_destroy,
		)
		testing.expect_value(t, eval_compiled_vec2(&paint.offset, &parameters, {7, 8}), [2]f32{3, 4})

		// An expression of no host is the fallback too, and so is another host's.
		none := mln_plugin.compiled_expr_from_handle(f32, nil)
		testing.expect_value(t, eval_compiled_f32(&none, &parameters, 9), 9)
		foreign_vtable := mln_plugin.Compiled_Expr_Handle_VTable{}
		foreign_handle := mln_plugin.Compiled_Expr_Handle{&foreign_vtable}
		foreign_expr := mln_plugin.compiled_expr_from_handle(f32, &foreign_handle)
		testing.expect_value(t, eval_compiled_f32(&foreign_expr, &parameters, 9), 9)
	}
	// Each of the three counts what it reads.
	for text in ([?]string{`{"width": ["step", ["zoom"], 1, 5, 2], "color": "red", "offset": [0, 0]}`, `{"width": 1, "color": ["step", ["zoom"], "red", 5, "blue"], "offset": [0, 0]}`, `{"width": 1, "color": "red", "offset": ["step", ["zoom"], ["literal", [0, 0]], 5, ["literal", [1, 1]]]}`}) {
		one, one_dependencies, one_err := parse_paint(member, text)
		testing.expect(t, one_err == nil)
		testing.expect_value(t, one_dependencies, mln_style.Dependencies{.Zoom})
		support.arc_release(one)
	}
	testing.expect_value(t, drops, 4)
	mln_style.erased_member_release(member)
	testing.expect_value(t, drops, 5)
	// The value outlives its member.
	support.arc_release(expressions)
	testing.expect_value(t, drops, 6)
}

// A fallback color comes back with its alpha clamped, and an expression of
// another type than the one asked for is the fallback.
@(test)
port__plugin__extension__a_fallback_color_is_clamped :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops: int
	member, err := paint_member({"test:paint", .Layer, &drops})
	if !testing.expect(t, err == nil) {
		return
	}
	defer mln_style.erased_member_release(member)
	parsed, _, parse_err := parse_paint(
		member,
		`{"width": ["step", ["zoom"], 1, 5, 2], "color": ["global-state", "color"], "offset": ["global-state", "offset"]}`,
	)
	defer support.arc_release(parsed)
	testing.expect(t, parse_err == nil)
	parameters := mln_style.property_evaluation_parameters_make(5)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	paint, ok := support.arc_erased_get(parsed, Paint_Value)
	if !testing.expect(t, ok) {
		return
	}
	for alphas in ([?][2]f32{{2, 1}, {0.5, 0.5}, {1, 1}}) {
		testing.expect_value(
			t,
			eval_compiled_color(&paint.color, &parameters, {0.5, 0.25, 1, alphas[0]}),
			mln_plugin.Color{0.5, 0.25, 1, alphas[1]},
		)
	}
	fallback := eval_compiled_color(&paint.color, &parameters, {0, 0, 0, math.nan_f32()})
	testing.expect(t, math.is_nan(fallback.a))

	numbers := mln_plugin.compiled_expr_from_handle(f32, mln_plugin.compiled_expr_handle(&paint.color))
	testing.expect_value(t, eval_compiled_f32(&numbers, &parameters, 9), 9)
	pairs := mln_plugin.compiled_expr_from_handle([2]f32, mln_plugin.compiled_expr_handle(&paint.width))
	testing.expect_value(t, eval_compiled_vec2(&pairs, &parameters, {7, 8}), [2]f32{7, 8})
	colors := mln_plugin.compiled_expr_from_handle(mln_plugin.Color, mln_plugin.compiled_expr_handle(&paint.offset))
	testing.expect_value(t, eval_compiled_color(&colors, &parameters, {1, 2, 3, 4}), mln_plugin.Color{1, 2, 3, 4})
}

// What doesn't compile is the member's error, with what compiled before it
// dropped, and a member without a namespace is refused, and dropped.
@(test)
port__plugin__extension__a_member_reports_what_it_refuses :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops: int
	plain, plain_err := paint_member({"paint", .Root, &drops})
	testing.expect(t, plain == nil && plain_err != nil)
	testing.expect_value(t, plain_err.status, mln_plugin.Status.Invalid_Argument)
	testing.expect_value(t, plain_err.message, "extension member name 'paint' must have the form `<namespace>:<name>`")
	testing.expect_value(t, drops, 1)

	member, err := paint_member({"test:paint", .Root, &drops})
	if !testing.expect(t, err == nil) {
		return
	}
	defer mln_style.erased_member_release(member)
	testing.expect_value(t, mln_style.erased_member_place(member), mln_style.Place.Root)
	parsed, _, data_err := parse_paint(
		member,
		`{"width": ["step", ["zoom"], 1, 5, 2], "color": ["step", ["zoom"], "red", 5, "blue"], "offset": ["get", "offset"]}`,
	)
	testing.expect(t, parsed == nil)
	refused, failed := data_err.?
	testing.expect(t, failed)
	testing.expect_value(t, refused.message, "data expressions not supported")
	testing.expect_value(t, drops, 2)

	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	_, json_err := compile_property_value(f32, "[1,", functions)
	if testing.expect(t, json_err != nil) {
		testing.expect_value(t, json_err.message, "invalid JSON: EOF while parsing a value at line 1 column 3")
	}
}

// A transform that a test's procs plan and run.
Script_Transform :: struct {
	name:  string, // A constant.
	t:     ^testing.T, // Borrowed: valid until the test ends.
	plan:  proc(t: ^testing.T, style: ^mln_plugin.Style_View, plan: ^mln_plugin.Transform_Plan),
	run:   proc(
		t: ^testing.T,
		cx: ^mln_plugin.Feature_Transform_Cx,
		out: ^mln_plugin.Feature_Transform_Builder,
	) -> mln_plugin.Error,
	drops: ^int, // Borrowed: valid until the test ends.
}

@(rodata)
SCRIPT_TRANSFORM_TYPE := mln_plugin.Feature_Transform_Type(Script_Transform) {
	plan = proc(script: ^Script_Transform, style: ^mln_plugin.Style_View, plan: ^mln_plugin.Transform_Plan) {
		script.plan(script.t, style, plan)
	},
	transform = proc(
		script: ^Script_Transform,
		cx: ^mln_plugin.Feature_Transform_Cx,
		out: ^mln_plugin.Feature_Transform_Builder,
	) -> mln_plugin.Error {
		return script.run(script.t, cx, out)
	},
	destroy = proc(script: ^Script_Transform) {script.drops^ += 1},
}

// `script` as an engine transformer: a strong reference.
script_transform :: proc(script: Script_Transform) -> (transformer: ^Feature_Transformer, err: mln_plugin.Error) {
	type := new_clone(SCRIPT_TRANSFORM_TYPE, context.temp_allocator)
	type.name = script.name
	return build_feature_transform_plugin(
		support.erased_make(script, type.destroy),
		(^mln_plugin.Feature_Transform_Type(struct {}))(type),
	)
}

// A plugin's plan reads the style's layers and members, and what it attaches
// reaches the engine's planner.
@(test)
port__plugin__extension__a_transform_plans_from_the_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops: int
	nameless, nameless_err := script_transform({name = "", drops = &drops})
	testing.expect(t, nameless == nil && nameless_err != nil)
	testing.expect_value(t, nameless_err.message, "feature transform name must not be empty")
	testing.expect_value(t, drops, 1)

	member, member_err := paint_member({"test:paint", .Layer, &drops})
	root_member, root_member_err := paint_member({"test:theme", .Root, &drops})
	if !testing.expect(t, member_err == nil && root_member_err == nil) {
		return
	}
	registry := support.arc_create(
		mln_style.style_registry_make(
			mln_style.functions_with_builtins(),
			{
				mln_style.style_entry(&mln_style.circle_style_layer_type),
				mln_style.style_entry(&mln_style.background_style_layer_type),
			},
			{mln_style.style_source_entry(mln_style.Geo_Json_Source_Type)},
			{member, root_member},
			{},
		),
		mln_style.style_registry_destroy,
	)
	defer support.arc_release(registry)
	style, style_err := mln_style.style_from_json(
		registry,
		`{
			"version": 8,
			"test:theme": {"width": 1, "color": "red", "offset": [0, 0]},
			"sources": {"a": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}}},
			"layers": [
				{"id": "background", "type": "background"},
				{"id": "points", "type": "circle", "source": "a", "source-layer": "clip", "minzoom": 3,
					"maxzoom": 9.5, "test:paint": {"width": 4, "color": "red", "offset": [0, 0]}},
				{"id": "hidden", "type": "circle", "source": "a", "layout": {"visibility": "none"}}
			]
		}`,
	)
	if style_err != nil {
		testing.fail_now(t, style_err.message)
	}
	defer mln_style.style_destroy(&style)

	transformer, err := script_transform({
		name = "test.script",
		t = t,
		drops = &drops,
		plan = proc(t: ^testing.T, style: ^mln_plugin.Style_View, plan: ^mln_plugin.Transform_Plan) {
			testing.expect_value(t, mln_plugin.style_view_layer_count(style), 3)
			none: Maybe(string)
			testing.expect_value(t, testkit.maybe(mln_plugin.style_view_layer_id(style, 0)), "background")
			testing.expect_value(t, testkit.maybe(mln_plugin.style_view_layer_id(style, 2)), "hidden")
			testing.expect_value(t, testkit.maybe(mln_plugin.style_view_layer_id(style, 3)), none)
			testing.expect_value(t, testkit.maybe(mln_plugin.style_view_layer_id(style, -1)), none)
			testing.expect_value(t, testkit.maybe(mln_plugin.style_view_layer_type(style, 1)), "circle")
			testing.expect_value(t, testkit.maybe(mln_plugin.style_view_layer_type(style, 3)), none)
			testing.expect_value(t, testkit.maybe(mln_plugin.style_view_layer_source(style, 0)), none)
			testing.expect_value(t, testkit.maybe(mln_plugin.style_view_layer_source(style, 1)), "a")
			testing.expect_value(t, testkit.maybe(mln_plugin.style_view_layer_source_layer(style, 1)), "clip")
			testing.expect_value(t, testkit.maybe(mln_plugin.style_view_layer_source_layer(style, 2)), none)
			testing.expect(t, mln_plugin.style_view_layer_visible(style, 1))
			testing.expect(t, !mln_plugin.style_view_layer_visible(style, 2))
			testing.expect(t, !mln_plugin.style_view_layer_visible(style, 3))
			min_zoom, max_zoom, ok := mln_plugin.style_view_layer_zoom_range(style, 1)
			testing.expect(t, ok && min_zoom == 3 && max_zoom == 9.5)
			_, _, past := mln_plugin.style_view_layer_zoom_range(style, 3)
			testing.expect(t, !past)
			paint := mln_plugin.style_view_layer_member(style, Paint_Value, 1, "test:paint")
			if testing.expect(t, paint != nil) {
				width := mln_plugin.compiled_expr_constant_value(&paint.width)
				testing.expect(t, width != nil && width^ == 4)
			}
			testing.expect(t, mln_plugin.style_view_layer_member(style, int, 1, "test:paint") == nil)
			testing.expect(t, mln_plugin.style_view_layer_member(style, Paint_Value, 0, "test:paint") == nil)
			testing.expect(t, mln_plugin.style_view_layer_member(style, Paint_Value, 3, "test:paint") == nil)
			testing.expect(t, mln_plugin.style_view_root_member(style, Paint_Value, "test:theme") != nil)
			testing.expect(t, mln_plugin.style_view_root_member(style, Paint_Value, "test:paint") == nil)

			config := []u8{1, 2}
			testing.expect(
				t,
				mln_plugin.transform_plan_attach(
					plan,
					"points",
					mln_plugin.Transform_Aux_None{},
					config,
					.Pass_Through,
				) ==
				nil,
			)
			testing.expect(t, mln_plugin.transform_plan_attach(plan, "points", "hidden", {}, .Run) == nil)
			aux := mln_plugin.Transform_Aux_Source{"a", "clip"}
			testing.expect(t, mln_plugin.transform_plan_attach(plan, "hidden", aux, {}, .Pass_Through) == nil)
		},
	})
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, feature_transformer_name(transformer), "test.script")
	planner := Transform_Planner {
		allocator = context.allocator,
	}
	planner.attachments.allocator = context.allocator
	defer transform_planner_destroy(&planner)
	feature_transformer_plan(transformer, &style, &planner)
	if testing.expect_value(t, len(planner.attachments), 3) {
		testing.expect_value(t, planner.attachments[0].target_layer, "points")
		testing.expect_value(t, planner.attachments[2].target_layer, "hidden")
		testing.expect(t, slice.equal(support.shared_slice_items(planner.attachments[0].config), []u8{1, 2}))
		testing.expect_value(t, planner.attachments[0].empty_aux, Empty_Aux_Behavior.Pass_Through)
		testing.expect_value(t, planner.attachments[1].empty_aux, Empty_Aux_Behavior.Run)
		// `Owned_Aux` is private to its file.
		testing.expect_value(t, fmt.tprint(planner.attachments[0].aux), "Owned_Aux_None{}")
		testing.expect_value(t, fmt.tprint(planner.attachments[1].aux), "hidden")
		testing.expect_value(
			t,
			fmt.tprint(planner.attachments[2].aux),
			`Owned_Aux_Source{source = "a", source_layer = "clip"}`,
		)
	}
	before := drops
	feature_transformer_release(transformer)
	testing.expect_value(t, drops, before + 1)
}

// A tile of `count` points, each at (10, 20) with its index as its id. Free it
// with `tile_tile_data_destroy`.
points :: proc(count: int) -> Tile_Tile_Data {
	features := make([dynamic]Geo_Json_Feature)
	for i in 0 ..< count {
		append(
			&features,
			Geo_Json_Feature {
				geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(10), i16(20))),
				properties = mln_style.shared_property_map_create(mln_style.value_object_make()),
				id = u64(i),
				destroy_p = mln_style.shared_property_map_release,
			},
		)
	}
	return shared_geo_json_features_create(features)
}

// Runs `script` alone over a tile of three points, with two auxiliary ones, and
// a config of one 9. Release the edits with `support.arc_release`.
run_script :: proc(
	t: ^testing.T,
	run: proc(
		t: ^testing.T,
		cx: ^mln_plugin.Feature_Transform_Cx,
		out: ^mln_plugin.Feature_Transform_Builder,
	) -> mln_plugin.Error,
) -> (
	edits: ^Transformed_Features,
	err: mln_style.Error,
) {
	drops: int
	transformer, transformer_err := script_transform({name = "test.script", t = t, drops = &drops, run = run})
	fmt.assertf(transformer_err == nil, "%v", transformer_err)
	defer feature_transformer_release(transformer)
	config := support.shared_slice_create([]u8{9})
	defer support.arc_release(config)
	primary := points(3)
	defer tile_tile_data_destroy(&primary)
	aux_tiles := [1]Transform_Chain_Input_Aux_Tile{{2, points(2)}}
	defer tile_tile_data_destroy(&aux_tiles[0].tile_data.?)
	base_layer, ok, layer_err := tile_tile_data_layer(&primary, "l")
	fmt.assertf(ok && layer_err == nil, "no layer")
	defer tile_layer_destroy(&base_layer)
	input := Transform_Chain_Input {
		tile_id = {overscaled_z = 4, wrap = -1, canonical = {z = 3, x = 1, y = 2}},
		primary_source = 1,
		primary_data = &primary,
		aux_tiles = aux_tiles[:],
		world = &mln_style.mercator,
	}
	chain := [1]Attached_Transform{{transformer = transformer, config = config, aux = Attached_Aux{source = 2}}}
	return run_transform_chain(chain[:], &base_layer, &input)
}

// A plugin's transform reads the tile and edits its features through the
// engine's context and edits, whose errors are the plugin's.
@(test)
port__plugin__extension__a_transform_edits_a_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	edits, err := run_script(
		t,
		proc(
			t: ^testing.T,
			cx: ^mln_plugin.Feature_Transform_Cx,
			out: ^mln_plugin.Feature_Transform_Builder,
		) -> mln_plugin.Error {
			testing.expect_value(
				t,
				mln_plugin.feature_transform_cx_tile_id(cx),
				mln_plugin.Tile_Id{overscaled_z = 4, wrap = -1, canonical_z = 3, canonical_x = 1, canonical_y = 2},
			)
			testing.expect_value(t, mln_plugin.feature_transform_cx_zoom(cx), 4)
			testing.expect(t, slice.equal(mln_plugin.feature_transform_cx_config(cx), []u8{9}))
			testing.expect_value(t, mln_plugin.feature_transform_cx_feature_count(cx), 3)
			testing.expect_value(t, mln_plugin.feature_transform_cx_aux_feature_count(cx), 2)
			_, target := mln_plugin.feature_transform_cx_feature_ring(cx, 0)
			_, aux := mln_plugin.feature_transform_cx_aux_feature_ring(cx, 0)
			testing.expect(t, !target && !aux)
			_, load_err := mln_plugin.feature_transform_cx_load_feature(cx, 3)
			if testing.expect(t, load_err != nil) {
				testing.expect_value(t, load_err.message, "target feature index 3 out of range (count 3)")
			}
			drop_err := mln_plugin.feature_transform_builder_drop_feature(out, 5)
			if testing.expect(t, drop_err != nil) {
				testing.expect_value(t, drop_err.status, mln_plugin.Status.Invalid_Argument)
				testing.expect_value(t, drop_err.message, "feature index 5 out of range (count 3)")
			}
			ring := [][2]i16{{0, 0}, {5, 0}, {5, 5}, {0, 0}}
			mln_plugin.feature_transform_builder_drop_feature(out, 0) or_return
			mln_plugin.feature_transform_builder_replace_geometry(out, 2, .Polygon, {ring, ring[:2]}) or_return
			return nil
		},
	)
	defer support.arc_release(edits)
	testing.expect(t, err == nil)
	if testing.expect(t, edits != nil) && testing.expect_value(t, len(edits.edits), 2) {
		testing.expect(t, transformed_features_is_dropped(edits, 0))
		replaced, ok := &transformed_features_get(edits, 2).(Feature_Edit_Geometry)
		if testing.expect(t, ok) && testing.expect_value(t, len(replaced.rings.rings), 2) {
			testing.expect_value(t, replaced.feature_type, mln_style.Feature_Type.Polygon)
			testing.expect(
				t,
				slice.equal(
					replaced.rings.rings[0][:],
					[]mln_style.Geometry_Coordinate{{0, 0}, {5, 0}, {5, 5}, {0, 0}},
				),
			)
			testing.expect_value(t, len(replaced.rings.rings[1]), 2)
		}
	}

	// The other types, and what the engine refuses, which frees its copy.
	typed, typed_err := run_script(
		t,
		proc(
			t: ^testing.T,
			cx: ^mln_plugin.Feature_Transform_Cx,
			out: ^mln_plugin.Feature_Transform_Builder,
		) -> mln_plugin.Error {
			ring := [][2]i16{{1, 2}, {3, 4}}
			refused := mln_plugin.feature_transform_builder_replace_geometry(out, 3, .Point, {ring})
			if testing.expect(t, refused != nil) {
				testing.expect_value(t, refused.message, "feature index 3 out of range (count 3)")
			}
			_, load_err := mln_plugin.feature_transform_cx_load_aux_feature(cx, 2)
			if testing.expect(t, load_err != nil) {
				testing.expect_value(t, load_err.message, "auxiliary feature index 2 out of range (count 2)")
			}
			mln_plugin.feature_transform_builder_replace_geometry(out, 0, .Point, {ring}) or_return
			mln_plugin.feature_transform_builder_replace_geometry(out, 1, .Line_String, {ring}) or_return
			return mln_plugin.feature_transform_builder_replace_geometry(out, 2, .Unknown, {ring})
		},
	)
	defer support.arc_release(typed)
	testing.expect(t, typed_err == nil)
	if testing.expect(t, typed != nil) && testing.expect_value(t, len(typed.edits), 3) {
		point, is_point := &transformed_features_get(typed, 0).(Feature_Edit_Geometry)
		testing.expect(t, is_point && point.feature_type == .Point)
		line, is_line := &transformed_features_get(typed, 1).(Feature_Edit_Geometry)
		testing.expect(t, is_line && line.feature_type == .Line_String)
		testing.expect(t, transformed_features_is_dropped(typed, 2))
	}

	failed, failed_err := run_script(
		t,
		proc(
			_: ^testing.T,
			_: ^mln_plugin.Feature_Transform_Cx,
			_: ^mln_plugin.Feature_Transform_Builder,
		) -> mln_plugin.Error {
			return mln_plugin.error_unsupported("no")
		},
	)
	testing.expect(t, failed == nil)
	if testing.expect(t, failed_err != nil) {
		testing.expect_value(t, failed_err.kind, mln_style.Error_Kind.Failed)
		testing.expect_value(t, failed_err.message, "no")
	}
}

// A loaded feature's metadata and rings are the engine's, as the plugin SDK has
// them.
@(test)
port__plugin__extension__a_transform_loads_features :: proc(t: ^testing.T) {
	testkit.begin(t)
	edits, err := run_script(
		t,
		proc(
			t: ^testing.T,
			cx: ^mln_plugin.Feature_Transform_Cx,
			_: ^mln_plugin.Feature_Transform_Builder,
		) -> mln_plugin.Error {
			target := mln_plugin.feature_transform_cx_load_feature(cx, 1) or_return
			defer mln_plugin.transform_feature_info_destroy(&target)
			expected := mln_plugin.Transform_Feature_Info {
				1,
				.Point,
				1,
				mln_plugin.Feature_Id(u64(1)),
				[4]i16{10, 20, 10, 20},
			}
			testing.expect(t, mln_plugin.transform_feature_info_equal(&target, &expected))
			ring, ok := mln_plugin.feature_transform_cx_feature_ring(cx, 0)
			testing.expect(t, ok && slice.equal(ring, [][2]i16{{10, 20}}))
			_, no_aux := mln_plugin.feature_transform_cx_aux_feature_ring(cx, 0)
			testing.expect(t, !no_aux, "no auxiliary feature is loaded")
			_, past := mln_plugin.feature_transform_cx_feature_ring(cx, 1)
			testing.expect(t, !past)
			aux := mln_plugin.feature_transform_cx_load_aux_feature(cx, 0) or_return
			defer mln_plugin.transform_feature_info_destroy(&aux)
			expected.feature_index = 0
			expected.id = mln_plugin.Feature_Id(u64(0))
			testing.expect(t, mln_plugin.transform_feature_info_equal(&aux, &expected))
			aux_ring, aux_some := mln_plugin.feature_transform_cx_aux_feature_ring(cx, 0)
			testing.expect(t, aux_some && slice.equal(aux_ring, [][2]i16{{10, 20}}))
			return nil
		},
	)
	testing.expect(t, edits == nil && err == nil)
}
