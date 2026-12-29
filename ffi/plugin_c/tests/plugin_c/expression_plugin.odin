#+test
#+private file
package mln_ffi_plugin_c_tests_plugin_c

// End-to-end validation of `mln_plugin.Expression_Plugin_Type` over the Plugin
// ABI (`mln_plugin_c.plugin_registrar_register_expression`).
//
// The library frees a plugin on whichever thread lets go of it last, so what a
// plugin shares with its test is from `support.process_allocator()`.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import maplibre_native_c "mln:ffi/c"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Crosses threads.
Shared_Usize :: struct {
	using arc: support.Arc,
	usize:     int, // atomic
}

shared_usize_load :: proc(self: ^Shared_Usize) -> int {
	return sync.atomic_load_explicit(&self.usize, .Seq_Cst)
}

// Crosses threads.
Shared_Bool :: struct {
	using arc: support.Arc,
	set:       bool, // atomic
}

shared_bool_load :: proc(self: ^Shared_Bool) -> bool {
	return sync.atomic_load_explicit(&self.set, .Seq_Cst)
}

NUMBER :: mln_plugin.Expr_Type_Number{}

Scale_Plugin :: struct {
	calls:   ^Shared_Usize, // Strong.
	dropped: ^Shared_Bool, // Strong.
}

scale_plugin_destroy :: proc(plugin: ^Scale_Plugin) {
	sync.atomic_store_explicit(&plugin.dropped.set, true, .Seq_Cst)
	support.arc_release(plugin.calls)
	support.arc_release(plugin.dropped)
	plugin^ = {}
}

@(rodata)
scale_plugin_type := mln_plugin.Expression_Plugin_Type(Scale_Plugin) {
	name      = "acme:scale",
	overloads = scale_plugin_overloads,
	evaluate  = scale_plugin_evaluate,
	destroy   = scale_plugin_destroy,
}

scale_plugin_overloads :: proc(
	plugin: ^Scale_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	return slice.clone(
		[]mln_plugin.Expr_Overload_Desc {
			{params = slice.clone_to_dynamic([]mln_plugin.Expr_Type{NUMBER}, allocator), result = NUMBER},
			{params = slice.clone_to_dynamic([]mln_plugin.Expr_Type{NUMBER, NUMBER}, allocator), result = NUMBER},
		},
		allocator,
	)
}

scale_plugin_evaluate :: proc(
	plugin: ^Scale_Plugin,
	overload_index: int,
	args: []mln_plugin.Expr_Arg,
	_cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	sync.atomic_add_explicit(&plugin.calls.usize, 1, .Seq_Cst)
	switch {
	case overload_index == 0 && len(args) == 1:
		if x, x_ok := args[0].(f64); x_ok {
			return x * 3.0, nil
		}
	case overload_index == 1 && len(args) == 2:
		x, x_ok := args[0].(f64)
		factor, factor_ok := args[1].(f64)
		if x_ok && factor_ok {
			return x * factor, nil
		}
	}
	return {}, "unexpected arguments"
}

Camera_Tile_Json_Plugin :: struct {}

@(rodata)
camera_tile_json_plugin_type := mln_plugin.Expression_Plugin_Type(Camera_Tile_Json_Plugin) {
	name      = "acme:inspect",
	overloads = camera_tile_json_plugin_overloads,
	evaluate  = camera_tile_json_plugin_evaluate,
}

camera_tile_json_plugin_overloads :: proc(
	plugin: ^Camera_Tile_Json_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	params := slice.clone_to_dynamic(
		[]mln_plugin.Expr_Type{mln_plugin.expr_type_array(NUMBER, allocator), mln_plugin.Expr_Type_Color{}},
		allocator,
	)
	return slice.clone(
		[]mln_plugin.Expr_Overload_Desc {
			{params = params, result = mln_plugin.Expr_Type_Object{}, capabilities = {.Camera, .Tile}},
		},
		allocator,
	)
}

camera_tile_json_plugin_evaluate :: proc(
	plugin: ^Camera_Tile_Json_Plugin,
	_overload_index: int,
	args: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	if len(args) != 2 {
		return {}, "unexpected args"
	}
	arr, arr_ok := args[0].(mln_plugin.Expr_Arg_Array_Json)
	color, color_ok := args[1].(mln_plugin.Color)
	if !arr_ok || !color_ok {
		return {}, "unexpected args"
	}
	if cx.camera == nil {
		return {}, "missing camera"
	}
	pitch := cx.camera.pitch
	tile, ok := cx.tile.?
	if !ok {
		return {}, "missing tile"
	}
	json_ := fmt.aprintf(
		`{{"arr":%s,"r":%.1f,"pitch":%.1f,"z":%d}}`, // lint: fmt-verb (the test's values are whole)
		string(arr),
		color.r,
		pitch,
		tile.z,
		allocator = allocator,
	)
	return mln_plugin.Expr_Value_Json(json_), nil
}

Panic_Plugin :: struct {}

@(rodata)
panic_plugin_type := mln_plugin.Expression_Plugin_Type(Panic_Plugin) {
	name      = "acme:panic",
	overloads = panic_plugin_overloads,
	evaluate  = panic_plugin_evaluate,
}

panic_plugin_overloads :: proc(
	plugin: ^Panic_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	return slice.clone(
		[]mln_plugin.Expr_Overload_Desc {
			{
				params = slice.clone_to_dynamic([]mln_plugin.Expr_Type{}, allocator),
				result = NUMBER,
				capabilities = {.Host},
			},
		},
		allocator,
	)
}

panic_plugin_evaluate :: proc(
	plugin: ^Panic_Plugin,
	_overload_index: int,
	_args: []mln_plugin.Expr_Arg,
	_cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	panic("boom across ffi")
}

Color_Echo_Plugin :: struct {}

@(rodata)
color_echo_plugin_type := mln_plugin.Expression_Plugin_Type(Color_Echo_Plugin) {
	name      = "acme:tint",
	overloads = color_echo_plugin_overloads,
	evaluate  = color_echo_plugin_evaluate,
}

color_echo_plugin_overloads :: proc(
	plugin: ^Color_Echo_Plugin,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	params := slice.clone_to_dynamic([]mln_plugin.Expr_Type{mln_plugin.Expr_Type_Color{}}, allocator)
	return slice.clone(
		[]mln_plugin.Expr_Overload_Desc{{params = params, result = mln_plugin.Expr_Type_Color{}}},
		allocator,
	)
}

color_echo_plugin_evaluate :: proc(
	plugin: ^Color_Echo_Plugin,
	_overload_index: int,
	args: []mln_plugin.Expr_Arg,
	_cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	if len(args) != 1 {
		return {}, "expected color"
	}
	c_, ok := args[0].(mln_plugin.Color)
	if !ok {
		return {}, "expected color"
	}
	return mln_plugin.Color{c_.r, c_.g, c_.b, c_.a * 0.25}, nil
}

Empty_Fixed_Array :: struct {}

@(rodata)
empty_fixed_array_type := mln_plugin.Expression_Plugin_Type(Empty_Fixed_Array) {
	name      = "acme:empty-fixed-array",
	overloads = empty_fixed_array_overloads,
	evaluate  = empty_fixed_array_evaluate,
}

empty_fixed_array_overloads :: proc(
	plugin: ^Empty_Fixed_Array,
	allocator: runtime.Allocator,
) -> []mln_plugin.Expr_Overload_Desc {
	params := slice.clone_to_dynamic(
		[]mln_plugin.Expr_Type{mln_plugin.expr_type_array_n(NUMBER, 0, allocator)},
		allocator,
	)
	return slice.clone([]mln_plugin.Expr_Overload_Desc{{params = params, result = NUMBER}}, allocator)
}

empty_fixed_array_evaluate :: proc(
	plugin: ^Empty_Fixed_Array,
	_overload_index: int,
	_args: []mln_plugin.Expr_Arg,
	_cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	return 0.0, nil
}

// Parses `json_`, and ends the test with `what` when it is no valid expression.
// Takes ownership of `json_`. Release the result with `support.arc_release`.
must_parse :: proc(
	functions: ^mln_style.Functions,
	json_: serde_json.Value,
	what: string,
	loc := #caller_location,
) -> ^mln_style.Shared_Expr {
	json_ := json_
	defer serde_json.value_destroy(&json_)
	ctx := mln_style.parsing_context_make(functions)
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(&json_)
	expr, parsed := mln_style.parsing_context_parse_expression(&ctx, &convertible, nil)
	if !parsed {
		errors := mln_style.parsing_context_combined_errors(&ctx, context.temp_allocator)
		fmt.panicf("%s: %s", what, errors, loc = loc)
	}
	return expr
}

// Evaluates `expr`, and ends the test with `what` when that fails. Free the
// result with `mln_style.expression_value_destroy`.
must_evaluate :: proc(
	expr: ^mln_style.Expr,
	cx: mln_style.Evaluation_Context,
	what: string,
	loc := #caller_location,
) -> mln_style.Expression_Value {
	cx := cx
	value, err := mln_style.expr_evaluate(expr, &cx)
	fmt.assertf(err == nil, "%s: %s", what, mln_style.evaluation_error_message(err), loc = loc)
	return value
}

expect_number :: proc(t: ^testing.T, expr: ^mln_style.Expr, want: f64, loc := #caller_location) {
	value := must_evaluate(expr, {}, "eval", loc)
	defer mln_style.expression_value_destroy(&value)
	number, ok := value.(f64)
	testing.expectf(t, ok && number == want, "got %v, want %v", value, want, loc = loc)
}

expect_status :: proc(t: ^testing.T, err: mln_plugin.Error, want: mln_plugin.Status, loc := #caller_location) {
	if !testing.expect(t, err != nil, "the registration succeeded", loc = loc) {
		return
	}
	testing.expect_value(t, err.status, want, loc = loc)
}

@(test)
expression_plugin__expression_plugins_round_trip_and_drop_cleanly_over_c_plugin_abi :: proc(t: ^testing.T) {
	testkit.begin(t)
	calls := support.arc_create(Shared_Usize{usize = 0}, support.process_allocator())
	defer support.arc_release(calls)
	dropped := support.arc_create(Shared_Bool{set = false}, support.process_allocator())
	defer support.arc_release(dropped)

	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "builder")
	defer registry_builder_destroy(&builder)
	scale := Scale_Plugin {
		calls   = support.arc_clone(calls),
		dropped = support.arc_clone(dropped),
	}
	expect_ok(registry_builder_register_expression(&builder, scale, &scale_plugin_type), "scale")
	inspect_err := registry_builder_register_expression(
		&builder,
		Camera_Tile_Json_Plugin{},
		&camera_tile_json_plugin_type,
	)
	expect_ok(inspect_err, "inspect")
	expect_ok(registry_builder_register_expression(&builder, Panic_Plugin{}, &panic_plugin_type), "panic")
	expect_ok(registry_builder_register_expression(&builder, Color_Echo_Plugin{}, &color_echo_plugin_type), "tint")

	// Duplicate registration fails with `.Already_Exists`.
	dup := registry_builder_register_expression(&builder, Color_Echo_Plugin{}, &color_echo_plugin_type)
	expect_status(t, dup, .Already_Exists)

	// Fixed zero-length array signature is rejected rather than silently widened.
	bad_empty := registry_builder_register_expression(&builder, Empty_Fixed_Array{}, &empty_fixed_array_type)
	expect_status(t, bad_empty, .Invalid_Argument)

	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build")
	defer registry_destroy(&registry)
	extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
	assert(resolved, "extract")
	defer maplibre_native_c.extracted_registry_destroy(&extracted)
	{
		engine_registry := maplibre_native_c.extracted_registry_registry(&extracted)
		defer support.arc_release(engine_registry)
		functions := mln_engine.registry_functions(engine_registry)

		// Pure function constant-folds once during parsing.
		once := must_parse(functions, serde_json.json_array("acme:scale", u64(14)), "parse scale")
		defer support.arc_release(once)
		testing.expect_value(t, shared_usize_load(calls), 1)
		expect_number(t, &once.expr, 42.0)
		testing.expect_value(t, shared_usize_load(calls), 1)

		// Two-arg overload dispatch.
		twice := must_parse(functions, serde_json.json_array("acme:scale", u64(6), u64(7)), "parse scale 2")
		defer support.arc_release(twice)
		expect_number(t, &twice.expr, 42.0)

		// Camera + tile + array JSON + color + object JSON result.
		inspect_json := serde_json.json_array(
			"acme:inspect",
			serde_json.json_array("literal", serde_json.json_array(u64(1), u64(2))),
			serde_json.json_array("rgba", u64(255), u64(0), u64(0), u64(1)),
		)
		inspect := must_parse(functions, inspect_json, "parse inspect")
		defer support.arc_release(inspect)
		camera := mln_style.Camera_Context{}
		camera.pitch = 45.0
		tile := mln_style.canonical_tile_id_make(9, 10, 11)
		cx := mln_style.Evaluation_Context {
			camera    = camera,
			canonical = &tile,
		}
		out := must_evaluate(&inspect.expr, cx, "eval inspect")
		defer mln_style.expression_value_destroy(&out)
		testing.expect_value(
			t,
			mln_style.stringify(&out, context.temp_allocator),
			`{"arr":[1,2],"pitch":45,"r":1,"z":9}`,
		)

		// Color return value.
		tint_json := serde_json.json_array(
			"acme:tint",
			serde_json.json_array("rgba", u64(0), u64(255), u64(0), u64(1)),
		)
		tint := must_parse(functions, tint_json, "parse tint")
		defer support.arc_release(tint)
		tinted := must_evaluate(&tint.expr, {}, "eval tint")
		defer mln_style.expression_value_destroy(&tinted)
		if c_, ok := tinted.(mln_style.Color); testing.expect(t, ok, "expected color") {
			testing.expect(t, abs(mln_style.color_straight_rgba(c_)[1] - 1.0) < 1e-5)
			testing.expect(t, abs(mln_style.color_straight_rgba(c_)[3] - 0.25) < 1e-5)
		}

		// A plugin's panic ends the process: it never unwinds, across the FFI
		// boundary or elsewhere, so a child evaluates the expression.
		panicking := must_parse(functions, serde_json.json_array("acme:panic"), "parse panic")
		defer support.arc_release(panicking)
		if testkit.in_child_run() {
			value := must_evaluate(&panicking.expr, {}, "eval panic")
			mln_style.expression_value_destroy(&value)
			return
		}
		run, ran := testkit.child_run(t, {#procedure})
		if ran {
			testing.expectf(t, !run.exited || run.exit_code != 0, "the child passed:\n%s", run.output)
			testing.expectf(t, strings.contains(run.output, "boom across ffi"), "the child printed:\n%s", run.output)
		}
	}

	testing.expect(t, !shared_bool_load(dropped))
	maplibre_native_c.extracted_registry_destroy(&extracted)
	registry_destroy(&registry)
	testing.expect(t, shared_bool_load(dropped), "plugin user_data should drop once every owner drops")
}

// Functions whose answers show what crossed the ABI: the order of the
// arguments, each kind of value both ways, every field of the context, and what
// an overload that doesn't declare a context gets.
Probe :: enum {
	Echo,
	Subtract,
	Join,
	Context,
	Blind,
	Fail,
}

// The camera that `Probe.Context` expects, each field unlike the others.
PROBE_CAMERA :: mln_plugin.Expr_Camera {
	zoom = 1.5,
	bearing = 2.5,
	pitch = 3.5,
	roll = 4.5,
	field_of_view = 5.5,
	center = {latitude = 6.5, longitude = 7.5},
	center_altitude = 8.5,
	viewport_width = 9.5,
	viewport_height = 10.5,
	meters_per_pixel = 11.5,
	is_globe = true,
}

// Owns nothing, so `destroy` is nil.
@(rodata)
probe_type := mln_plugin.Expression_Plugin_Type(Probe) {
	overloads = probe_overloads,
	evaluate  = probe_evaluate,
}

@(rodata)
probe_names := [Probe]string {
	.Echo     = "acme:echo",
	.Subtract = "acme:subtract",
	.Join     = "acme:join",
	.Context  = "acme:context",
	.Blind    = "acme:blind",
	.Fail     = "acme:fail",
}

probe_overloads :: proc(plugin: ^Probe, allocator: runtime.Allocator) -> []mln_plugin.Expr_Overload_Desc {
	params: mln_plugin.Expr_Params
	result: mln_plugin.Expr_Type = mln_plugin.Expr_Type_Boolean{}
	capabilities := mln_plugin.Expr_Capabilities{}
	switch plugin^ {
	case .Echo:
		params = slice.clone_to_dynamic([]mln_plugin.Expr_Type{mln_plugin.Expr_Type_Value{}}, allocator)
		result = mln_plugin.Expr_Type_Value{}
	case .Subtract:
		params = slice.clone_to_dynamic([]mln_plugin.Expr_Type{NUMBER, NUMBER}, allocator)
		result = NUMBER
	case .Join:
		params = mln_plugin.Expr_Params_Varargs(mln_plugin.Expr_Type_String{})
		result = mln_plugin.Expr_Type_String{}
	case .Context:
		params = slice.clone_to_dynamic([]mln_plugin.Expr_Type{}, allocator)
		capabilities = {.Camera, .Tile}
	case .Blind:
		params = slice.clone_to_dynamic([]mln_plugin.Expr_Type{}, allocator)
		capabilities = {.Feature}
	case .Fail:
		params = slice.clone_to_dynamic([]mln_plugin.Expr_Type{}, allocator)
		capabilities = {.Host}
	}
	overload := mln_plugin.Expr_Overload_Desc {
		params       = params,
		result       = result,
		capabilities = capabilities,
	}
	return slice.clone([]mln_plugin.Expr_Overload_Desc{overload}, allocator)
}

probe_evaluate :: proc(
	plugin: ^Probe,
	_overload_index: int,
	args: []mln_plugin.Expr_Arg,
	cx: ^mln_plugin.Expr_Eval_Cx,
	allocator: runtime.Allocator,
) -> (
	value: mln_plugin.Expr_Value,
	err: Maybe(string),
) {
	switch plugin^ {
	case .Echo:
		if len(args) != 1 {
			return {}, "expected one argument"
		}
		switch arg in args[0] {
		case mln_plugin.Expr_Arg_Null:
			value = mln_plugin.Expr_Value_Null{}
		case bool:
			value = arg
		case f64:
			value = arg
		case mln_plugin.Expr_Arg_String:
			value = mln_plugin.Expr_Value_String(strings.clone(string(arg), allocator))
		case mln_plugin.Color:
			value = arg
		case mln_plugin.Expr_Arg_Array_Json:
			value = mln_plugin.Expr_Value_Json(strings.clone(string(arg), allocator))
		case mln_plugin.Expr_Arg_Object_Json:
			value = mln_plugin.Expr_Value_Json(strings.clone(string(arg), allocator))
		}
	case .Subtract:
		if len(args) != 2 {
			return {}, "expected two numbers"
		}
		a, a_ok := args[0].(f64)
		b, b_ok := args[1].(f64)
		if !a_ok || !b_ok {
			return {}, "expected two numbers"
		}
		value = a - b
	case .Join:
		joined := strings.builder_make(context.temp_allocator)
		for arg in args {
			text, ok := arg.(mln_plugin.Expr_Arg_String)
			if !ok {
				return {}, "expected strings"
			}
			strings.write_string(&joined, string(text))
			strings.write_byte(&joined, ';')
		}
		value = mln_plugin.Expr_Value_String(strings.clone(strings.to_string(joined), allocator))
	case .Context:
		if cx.camera == nil {
			return {}, "missing camera"
		}
		if camera := cx.camera^; camera != PROBE_CAMERA {
			return {}, fmt.tprintf("the camera is %v", camera)
		}
		tile, ok := cx.tile.?
		if !ok {
			return {}, "missing tile"
		}
		if (tile != mln_plugin.Canonical_Tile_Id{z = 9, x = 10, y = 11}) {
			return {}, fmt.tprintf("the tile is %v", tile)
		}
		value = true
	case .Blind:
		value = cx.camera == nil && cx.tile == nil
	case .Fail:
		return {}, `no "answer" today`
	}
	return value, nil
}

@(test)
port__expression_plugin__values_and_contexts_cross_the_c_plugin_abi :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder, builder_err := registry_builder_with_builtins()
	expect_ok(builder_err, "builder")
	defer registry_builder_destroy(&builder)
	for probe in Probe {
		type := new_clone(probe_type, context.temp_allocator)
		type.name = probe_names[probe]
		expect_ok(registry_builder_register_expression(&builder, probe, type), "probe")
	}
	registry, build_err := registry_builder_build(builder)
	builder = {}
	expect_ok(build_err, "build")
	defer registry_destroy(&registry)
	extracted, resolved := maplibre_native_c.extract_registry(u64(registry.raw))
	assert(resolved, "extract")
	defer maplibre_native_c.extracted_registry_destroy(&extracted)
	engine_registry := maplibre_native_c.extracted_registry_registry(&extracted)
	defer support.arc_release(engine_registry)
	functions := mln_engine.registry_functions(engine_registry)

	given := PROBE_CAMERA
	center, center_err := mln_style.lat_lng_make(given.center.latitude, given.center.longitude)
	assert(center_err == nil, "center")
	camera := mln_style.Camera_Context {
		zoom             = given.zoom,
		bearing          = given.bearing,
		pitch            = given.pitch,
		roll             = given.roll,
		field_of_view    = given.field_of_view,
		center           = center,
		center_altitude  = given.center_altitude,
		viewport_width   = given.viewport_width,
		viewport_height  = given.viewport_height,
		meters_per_pixel = given.meters_per_pixel,
		is_globe         = given.is_globe,
	}
	tile := mln_style.canonical_tile_id_make(9, 10, 11)
	cx := mln_style.Evaluation_Context {
		camera    = camera,
		canonical = &tile,
	}

	Case :: struct {
		json, want: string,
	}
	cases := [?]Case {
		{`["acme:echo", ["literal", null]]`, `null`},
		{`["acme:echo", true]`, `true`},
		{`["acme:echo", false]`, `false`},
		{`["acme:echo", -2.5]`, `-2.5`},
		{`["acme:echo", ""]`, `""`},
		{`["acme:echo", "né\"e"]`, `"né\"e"`},
		{`["acme:echo", ["rgba", 0, 51, 255, 1]]`, `"rgba(0,51,255,1)"`},
		{`["acme:echo", ["literal", [1, "a", null, [true]]]]`, `[1,"a",null,[true]]`},
		{`["acme:echo", ["literal", {"b": {"c": 1}, "a": "x"}]]`, `{"a":"x","b":{"c":1}}`},
		{`["acme:subtract", 10, 4]`, `6`},
		{`["acme:join"]`, `""`},
		{`["acme:join", "x", "", "yz"]`, `"x;;yz;"`},
		{`["acme:context"]`, `true`},
		{`["acme:blind"]`, `true`},
	}
	for c_ in cases {
		json_, json_err := serde_json.from_str(c_.json)
		assert(json_err == nil, c_.json)
		expr := must_parse(functions, json_, c_.json)
		defer support.arc_release(expr)
		value := must_evaluate(&expr.expr, cx, c_.json)
		defer mln_style.expression_value_destroy(&value)
		got := mln_style.stringify(&value, context.temp_allocator)
		testing.expectf(t, got == c_.want, "%s: got %s, want %s", c_.json, got, c_.want)
	}

	// A plugin's error is the evaluation's, word for word.
	failing := must_parse(functions, serde_json.json_array("acme:fail"), "parse fail")
	defer support.arc_release(failing)
	value, err := mln_style.expr_evaluate(&failing.expr, &cx)
	defer mln_style.expression_value_destroy(&value)
	if testing.expect(t, err != nil, "the evaluation succeeded") {
		testing.expect_value(t, mln_style.evaluation_error_message(err), `no "answer" today`)
	}
}
