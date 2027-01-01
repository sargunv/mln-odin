#+test
#+private file
package mln_style

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

twice :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	n := expr_eval_num(&args[0], cx) or_return
	return 2.0 * n, nil
}

spec :: proc(params: Params, role: Role) -> Overload_Spec {
	return Overload_Spec {
		result = Type_Number{},
		params = params,
		dependencies = {},
		role = role,
		eval = Eval_Number(twice),
	}
}

// The expression, or the parsing context's combined errors (temp memory). Text
// that isn't JSON fails the test. Release the expression with `support.arc_release`.
parse :: proc(
	t: ^testing.T,
	functions: ^Functions,
	json_: string,
	loc := #caller_location,
) -> (
	expression: ^Shared_Expr,
	err: Maybe(string),
) {
	document := json_value(t, json_, loc)
	defer serde_json.value_destroy(&document)
	ctx := parsing_context_make(functions)
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&document)
	if parsed, ok := parsing_context_parse_expression(&ctx, &convertible, nil); ok {
		return parsed, nil
	}
	return {}, parsing_context_combined_errors(&ctx, context.temp_allocator)
}

// `expr` on the wire. The bytes or the error are from `context.allocator`.
encode_expr :: proc(expression: ^Expr) -> (bytes_: [dynamic]u8, err: Maybe(string)) {
	w := mln_wire.writer_make()
	expr_write(expression, &w)
	return mln_wire.writer_finish(w)
}

// Reads what `encode_expr` wrote, with the parts of `context_` when it isn't
// nil. Free the expression whatever the error is.
decode_expr :: proc(bytes_: []u8, context_: mln_wire.Context) -> (value: ^Shared_Expr, err: mln_wire.Error) {
	r := mln_wire.Reader {
		bytes    = bytes_,
		context_ = context_,
	}
	read, read_ok := shared_expr_read(&r)
	switch {
	case read_ok && len(r.bytes) != 0:
		return read, mln_wire.Error("bytes after the end")
	case read_ok:
		return read, ""
	}
	return {}, mln_wire.reader_error(&r)
}

// `parse`, where an error fails the test. Release the expression
// with `support.arc_release`.
must_parse :: proc(t: ^testing.T, functions: ^Functions, json_: string, loc := #caller_location) -> ^Shared_Expr {
	expression, err := parse(t, functions, json_, loc)
	if message, failed := err.?; failed {
		testing.fail_now(t, fmt.tprintf("%s: %s", json_, message), loc)
	}
	return expression
}

// `text` as JSON. Free it with `serde_json.value_destroy`.
json_value :: proc(t: ^testing.T, text: string, loc := #caller_location) -> serde_json.Value {
	value, err := serde_json.from_str(text)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("not JSON: %s", text), loc)
	}
	return value
}

// Shares `functions`. Takes ownership of `functions`.
share :: proc(functions: Functions) -> ^Functions {
	return support.arc_create(functions, functions_destroy)
}

// The fixed parameters `types`.
fixed_params :: proc(types: ..Type) -> Params {
	params := make([dynamic]Type, 0, len(types))
	append(&params, ..types)
	return params
}

overload_specs :: proc(specs: ..Overload_Spec) -> [dynamic]Overload_Spec {
	list := make([dynamic]Overload_Spec, 0, len(specs))
	append(&list, ..specs)
	return list
}

// Fails the test when a registration was refused.
expect_registered :: proc(t: ^testing.T, err: Register_Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, fmt.tprintf("refused: %v", err), loc)
	}
}

// Expects a registration to have been refused with `want`.
expect_refused :: proc(t: ^testing.T, got: Register_Error, want: Register_Error, loc := #caller_location) {
	testing.expectf(t, register_error_equal(got, want), "got %v, want %v", got, want, loc = loc)
}

// Expects `expression` to be a literal of the number `want`.
expect_literal_number :: proc(t: ^testing.T, expression: ^Expr, want: f64, message := "", loc := #caller_location) {
	literal := expr_literal_value(expression)
	if literal == nil {
		testing.fail_now(t, fmt.tprintf("no literal: %s", message), loc)
	}
	n, is_number := literal^.(f64)
	testing.expectf(t, is_number && n == want, "%v: %s", literal^, message, loc = loc)
}

// Expects `expression` to evaluate to the number `want`.
expect_eval_num :: proc(
	t: ^testing.T,
	expression: ^Expr,
	cx: ^Evaluation_Context,
	want: f64,
	loc := #caller_location,
) {
	n, err := expr_eval_num(expression, cx)
	testing.expectf(t, err == nil && n == want, "got %v (error %v), want %v", n, err != nil, want, loc = loc)
}

@(test)
expression__functions__tests__a_registered_function_parses_and_evaluates :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_make()
	expect_registered(t, functions_add(&functions, "twice", overload_specs(spec(fixed_params(Type_Number{}), .Plain))))
	shared := share(functions)
	defer support.arc_release(shared)

	expression, err := parse(t, shared, `["twice", ["get", "x"]]`)
	support.arc_release(expression)
	testing.expect(t, err != nil, "\"get\" isn't registered")

	folded := must_parse(t, shared, `["twice", ["number", 3]]`)
	defer support.arc_release(folded)
	expect_literal_number(t, &folded.expr, 6.0, "constant calls fold")
}

@(test)
expression__functions__tests__names_resolve_against_the_context_s_functions :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := share(functions_make())
	defer support.arc_release(functions)
	expression, err := parse(t, functions, `["zoom"]`)
	support.arc_release(expression)
	message, failed := err.?
	if !failed {
		testing.fail_now(t, "parsed")
	}
	testing.expectf(t, strings.contains(message, `Unknown expression "zoom"`), "%s", message)
	builtins := functions_with_builtins()
	defer support.arc_release(builtins)
	sum, sum_err := parse(t, builtins, `["+", 1, ["zoom"]]`)
	defer support.arc_release(sum)
	testing.expect(t, sum_err == nil)
}

@(test)
expression__functions__tests__add_refuses_what_parsing_couldn_t_resolve :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixed :: proc() -> Overload_Spec {
		return spec(fixed_params(Type_Number{}), .Plain)
	}
	functions := functions_make()
	defer functions_destroy(&functions)
	expect_registered(t, functions_add(&functions, "twice", overload_specs(fixed())))
	expect_refused(t, functions_add(&functions, "twice", overload_specs(fixed())), Register_Error_Duplicate("twice"))
	expect_refused(t, functions_add(&functions, "let", overload_specs(fixed())), Register_Error_Special_Form("let"))
	expect_refused(t, functions_add(&functions, "none", overload_specs()), Register_Error_Overload_Count("none"))
	varargs := spec(Params_Varargs{Type_Number{}}, .Plain)
	expect_refused(
		t,
		functions_add(&functions, "two", overload_specs(fixed(), varargs)),
		Register_Error_Ambiguous_Arity("two"),
	)
	mismatch := fixed()
	mismatch.result = Type_String{}
	expect_refused(
		t,
		functions_add(&functions, "mismatch", overload_specs(mismatch)),
		Register_Error_Eval_Mismatch("mismatch"),
	)
	expect_registered(t, functions_add(&functions, "level", overload_specs(spec(fixed_params(), .Zoom))))
	zoom := spec(fixed_params(), .Zoom)
	expect_refused(t, functions_add(&functions, "zoom", overload_specs(zoom)), Register_Error_Role_Taken("zoom"))
}

@(test)
expression__functions__tests__the_builtins_register_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_make()
	defer functions_destroy(&functions)
	first := register_builtin_functions(&functions)
	testing.expectf(t, first == nil, "%v", first)
	_, is_duplicate := register_builtin_functions(&functions).(Register_Error_Duplicate)
	testing.expect(t, is_duplicate)
	def := functions_get(&functions, "-")
	if def == nil {
		testing.fail_now(t, `no "-"`)
	}
	overloads := def.overloads
	testing.expectf(t, len(overloads) == 2, "binary minus, then negation: %d", len(overloads))
}

@(test)
expression__functions__tests__a_compound_expression_crosses_by_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	expression := must_parse(t, functions, `["-", ["get", "x"]]`)
	defer support.arc_release(expression)
	encoded, write_err := encode_expr(&expression.expr)
	defer delete(encoded)
	if message, failed := write_err.?; failed {
		testing.fail_now(t, message)
	}

	parts := [?]any{functions^}
	decoded, read_err := decode_expr(encoded[:], parts[:])
	defer support.arc_release(decoded)
	if read_err != "" {
		testing.fail_now(t, string(read_err))
	}
	testing.expect(t, expr_equal(&decoded.expr, &expression.expr))
	testing.expect_value(t, decoded.expr.deps, expression.expr.deps)

	alone, alone_err := decode_expr(encoded[:], nil)
	support.arc_release(alone)
	testing.expect(t, alone_err != "", "no functions to resolve against")
	empty := functions_make()
	defer functions_destroy(&empty)
	empty_parts := [?]any{empty}
	unresolved, unresolved_err := decode_expr(encoded[:], empty_parts[:])
	support.arc_release(unresolved)
	testing.expect(t, unresolved_err != "")
}

@(test)
expression__functions__tests__a_compound_expression_decodes_only_with_arguments_its_overload_takes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Takes ownership of `params`.
	with_twice :: proc(t: ^testing.T, params: Params) -> ^Functions {
		functions := functions_make()
		expect_registered(t, register_builtin_functions(&functions))
		expect_registered(t, functions_add(&functions, "twice", overload_specs(spec(params, .Plain))))
		return share(functions)
	}
	first := with_twice(t, fixed_params(Type_Number{}))
	expression := must_parse(t, first, `["twice", ["get", "x"]]`)
	support.arc_release(first)
	defer support.arc_release(expression)
	encoded, write_err := encode_expr(&expression.expr)
	defer delete(encoded)
	if message, failed := write_err.?; failed {
		testing.fail_now(t, message)
	}

	MISMATCH :: "arguments that don't match their function's overload"
	Case :: struct {
		params:   Params,
		expected: Maybe(string),
	}
	cases := [?]Case {
		{Params_Varargs{Type_Number{}}, nil},
		{fixed_params(), MISMATCH},
		{fixed_params(Type_Number{}, Type_Number{}), MISMATCH},
		{fixed_params(Type_String{}), MISMATCH},
		{Params_Varargs{Type_String{}}, MISMATCH},
	}
	for &c in cases {
		functions := with_twice(t, params_clone(&c.params))
		parts := [?]any{functions^}
		decoded, err := decode_expr(encoded[:], parts[:])
		support.arc_release(decoded)
		got: Maybe(string)
		if err != "" {
			got = string(err)
		}
		expected, expects_error := c.expected.?
		message, failed := got.?
		testing.expectf(
			t,
			failed == expects_error && message == expected,
			"%v: got %v, want %v",
			c.params,
			got,
			c.expected,
		)
		support.arc_release(functions)
		params_destroy(&c.params)
	}
}

// The bits of a number that several evaluators read.
Shared_Bits :: struct {
	using arc: support.Arc,
	bits:      u64, // atomic
}

shared_bits_create :: proc(bits_: u64) -> ^Shared_Bits {
	shared := support.arc_create(Shared_Bits{})
	sync.atomic_store_explicit(&shared.bits, bits_, .Relaxed)
	return shared
}

Scale_By :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: Dynamic_Evaluator,
	bits:              ^Shared_Bits, // Strong.
}

@(rodata)
scale_by_vtable := Dynamic_Evaluator_VTable {
	evaluate = scale_by_evaluate,
}

// A shared evaluator that scales by the number in `bits`. Takes ownership of
// `bits`.
scale_by_create :: proc(bits_: ^Shared_Bits) -> ^Dynamic_Evaluator {
	self := support.arc_create(Scale_By{bits = bits_}, scale_by_destroy)
	self.dynamic_evaluator = {
		owner  = &self.arc,
		vtable = &scale_by_vtable,
	}
	return &self.dynamic_evaluator
}

scale_by_destroy :: proc(self: ^Scale_By) {
	support.arc_release(self.bits)
}

scale_by_evaluate :: proc(
	de: ^Dynamic_Evaluator,
	args: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	self := container_of(de, Scale_By, "dynamic_evaluator")
	#assert(size_of(f64) == size_of(u64))
	factor := transmute(f64)sync.atomic_load_explicit(&self.bits.bits, .Relaxed)
	n := expr_eval_num(&args[0], cx) or_return
	return n * factor, nil
}

Read_Pitch :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: Dynamic_Evaluator,
}

@(rodata)
read_pitch_vtable := Dynamic_Evaluator_VTable {
	evaluate = read_pitch_evaluate,
}

read_pitch_create :: proc() -> ^Dynamic_Evaluator {
	self := support.arc_create(Read_Pitch{})
	self.dynamic_evaluator = {
		owner  = &self.arc,
		vtable = &read_pitch_vtable,
	}
	return &self.dynamic_evaluator
}

read_pitch_evaluate :: proc(
	de: ^Dynamic_Evaluator,
	_: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	camera, has_camera := cx.camera.?
	pitch := camera.pitch if has_camera else 0.0
	return pitch, nil
}

Read_Tile_Z :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: Dynamic_Evaluator,
}

@(rodata)
read_tile_z_vtable := Dynamic_Evaluator_VTable {
	evaluate = read_tile_z_evaluate,
}

read_tile_z_create :: proc() -> ^Dynamic_Evaluator {
	self := support.arc_create(Read_Tile_Z{})
	self.dynamic_evaluator = {
		owner  = &self.arc,
		vtable = &read_tile_z_vtable,
	}
	return &self.dynamic_evaluator
}

read_tile_z_evaluate :: proc(
	de: ^Dynamic_Evaluator,
	_: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	z := f64(cx.canonical.z) if cx.canonical != nil else -1.0
	return z, nil
}

Wrong_Return_Type :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: Dynamic_Evaluator,
}

@(rodata)
wrong_return_type_vtable := Dynamic_Evaluator_VTable {
	evaluate = wrong_return_type_evaluate,
}

wrong_return_type_create :: proc() -> ^Dynamic_Evaluator {
	self := support.arc_create(Wrong_Return_Type{})
	self.dynamic_evaluator = {
		owner  = &self.arc,
		vtable = &wrong_return_type_vtable,
	}
	return &self.dynamic_evaluator
}

wrong_return_type_evaluate :: proc(
	de: ^Dynamic_Evaluator,
	_: []Expr,
	_: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	return strings.clone("not a number", allocator), nil
}

// A list of one overload. Takes ownership of `params` and `eval`.
dynamic_overloads :: proc(
	result: Type,
	params: Params,
	dependencies: Dependencies,
	eval: ^Dynamic_Evaluator,
) -> [dynamic]Dynamic_Overload {
	list := make([dynamic]Dynamic_Overload, 0, 1)
	append(&list, Dynamic_Overload{result = result, params = params, dependencies = dependencies, eval = eval})
	return list
}

// Takes ownership of `scale_bits`.
functions_with_dynamic_extensions :: proc(t: ^testing.T, scale_bits: ^Shared_Bits) -> ^Functions {
	functions := functions_make()
	expect_registered(t, register_builtin_functions(&functions))
	expect_registered(
		t,
		functions_add_dynamic(
			&functions,
			"test:pure-scale",
			dynamic_overloads(
				Type_Number{},
				fixed_params(Type_Number{}),
				{},
				scale_by_create(shared_bits_create(transmute(u64)f64(3.0))),
			),
		),
	)
	expect_registered(
		t,
		functions_add_dynamic(
			&functions,
			"test:host-scale",
			dynamic_overloads(Type_Number{}, fixed_params(Type_Number{}), {.Host}, scale_by_create(scale_bits)),
		),
	)
	expect_registered(
		t,
		functions_add_dynamic(
			&functions,
			"test:pitch",
			dynamic_overloads(Type_Number{}, fixed_params(), {.Camera}, read_pitch_create()),
		),
	)
	expect_registered(
		t,
		functions_add_dynamic(
			&functions,
			"test:tile-z",
			dynamic_overloads(Type_Number{}, fixed_params(), {.Tile}, read_tile_z_create()),
		),
	)
	expect_registered(
		t,
		functions_add_dynamic(
			&functions,
			"test:bad-return",
			dynamic_overloads(Type_Number{}, fixed_params(), {.Host}, wrong_return_type_create()),
		),
	)
	return share(functions)
}

@(test)
expression__functions__tests__add_dynamic_validates_name_and_dependencies :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_make()
	defer functions_destroy(&functions)
	eval := read_pitch_create()
	defer dynamic_evaluator_release(eval)
	overloads_with :: proc(eval: ^Dynamic_Evaluator, deps: Dependencies) -> [dynamic]Dynamic_Overload {
		return dynamic_overloads(Type_Number{}, fixed_params(), deps, dynamic_evaluator_retain(eval))
	}
	expect_refused(
		t,
		functions_add_dynamic(&functions, "", overloads_with(eval, {})),
		Register_Error_Empty_Function_Name{},
	)
	expect_refused(
		t,
		functions_add_dynamic(&functions, "test:bad-dep", overloads_with(eval, {.Zoom})),
		Register_Error_Invalid_Dependencies{"test:bad-dep", {.Zoom}},
	)
	expect_refused(
		t,
		functions_add_dynamic(&functions, "test:bad-dep2", overloads_with(eval, {.Global_State})),
		Register_Error_Invalid_Dependencies{"test:bad-dep2", {.Global_State}},
	)
	ok_err := functions_add_dynamic(&functions, "test:ok", overloads_with(eval, {.Camera, .Host}))
	testing.expectf(t, ok_err == nil, "%v", ok_err)
	testing.expect(t, functions_contains(&functions, "test:ok"))
}

@(test)
expression__functions__tests__dynamic_functions_fold_evaluate_validate_return_type_and_preserve_filter_groups :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	scale := shared_bits_create(transmute(u64)f64(2.0))
	defer support.arc_release(scale)
	functions := functions_with_dynamic_extensions(t, support.arc_clone(scale))
	defer support.arc_release(functions)

	// Pure dynamic function folds when arguments are constant.
	folded := must_parse(t, functions, `["test:pure-scale", 4]`)
	defer support.arc_release(folded)
	expect_literal_number(t, &folded.expr, 12.0)

	// Pure dynamic function over feature property preserves feature_property_keys grouping.
	grouped := must_parse(t, functions, `["==", ["test:pure-scale", ["get", "rank"]], 12]`)
	defer support.arc_release(grouped)
	keys, has_keys := feature_property_keys(&grouped.expr, context.temp_allocator)
	testing.expectf(t, has_keys && len(keys) == 1 && keys[0] == "rank", "%v", keys)

	// HOST dynamic function does NOT constant-fold, tracks refs, and sees updated host state.
	host_expr := must_parse(t, functions, `["test:host-scale", 5]`)
	defer support.arc_release(host_expr)
	testing.expect(t, expr_literal_value(&host_expr.expr) == nil)
	testing.expect(t, expr_has(&host_expr.expr, .Host))
	host_refs := sorted_set_make(string, proc(item: ^string) {delete(item^)})
	defer sorted_set_destroy(&host_refs)
	collect_host_function_refs(&host_expr.expr, &host_refs)
	refs := sorted_set_iter(&host_refs)
	testing.expectf(t, len(refs) == 1 && refs[0] == "test:host-scale", "%v", refs)
	expect_eval_num(t, &host_expr.expr, &Evaluation_Context{}, 10.0)
	sync.atomic_store_explicit(&scale.bits, transmute(u64)f64(3.5), .Relaxed)
	expect_eval_num(t, &host_expr.expr, &Evaluation_Context{}, 17.5)

	// Wire round-trip resolves dynamic function by name and overload index.
	encoded, write_err := encode_expr(&host_expr.expr)
	defer delete(encoded)
	if message, failed := write_err.?; failed {
		testing.fail_now(t, message)
	}
	parts := [?]any{functions^}
	decoded, read_err := decode_expr(encoded[:], parts[:])
	defer support.arc_release(decoded)
	if read_err != "" {
		testing.fail_now(t, string(read_err))
	}
	expect_eval_num(t, &decoded.expr, &Evaluation_Context{}, 17.5)

	// CAMERA dynamic function reads CameraContext.
	cam_expr := must_parse(t, functions, `["test:pitch"]`)
	defer support.arc_release(cam_expr)
	testing.expect(t, expr_literal_value(&cam_expr.expr) == nil)
	camera := Camera_Context{}
	camera.pitch = 42.5
	cx := Evaluation_Context {
		camera = camera,
	}
	expect_eval_num(t, &cam_expr.expr, &cx, 42.5)

	// Runtime return type mismatch is caught as an EvaluationError.
	bad_expr := must_parse(t, functions, `["test:bad-return"]`)
	defer support.arc_release(bad_expr)
	_, err := expr_eval_num(&bad_expr.expr, &Evaluation_Context{})
	if err == nil {
		testing.fail_now(t, "evaluated")
	}
	message := evaluation_error_message(err)
	testing.expectf(t, strings.contains(message, "Expected value to be of type number"), "%s", message)
}

// The property value that `json` converts to, or `ok` false. Free the value
// with `property_value_destroy`.
convert_f32 :: proc(
	json_: ^serde_json.Value,
	info: ^Property_Info,
	functions: ^Functions,
) -> (
	value: Property_Value(f32),
	ok: bool,
) {
	convertible := convertible_from_t(json_)
	err: Maybe(Convertible_Error)
	value, err = property_value_convert(Property_Value(f32), &convertible, info, functions)
	if e, failed := err.?; failed {
		convertible_error_destroy(&e)
		return value, false
	}
	return value, true
}

// Whether `json` converts to a property value.
converts :: proc(json_: ^serde_json.Value, info: ^Property_Info, functions: ^Functions) -> bool {
	value, ok := convert_f32(json_, info, functions)
	property_value_destroy(&value)
	return ok
}

// Whether `json` converts to a filter.
filters :: proc(json_: ^serde_json.Value, functions: ^Functions, err: ^Convertible_Error) -> bool {
	convertible := convertible_from_t(json_)
	filter, ok := convert_filter(&convertible, functions, err)
	filter_destroy(&filter)
	return ok
}

@(test)
expression__functions__tests__camera_and_tile_dependencies_enforce_property_and_filter_placement_rules :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	functions := functions_with_dynamic_extensions(t, shared_bits_create(transmute(u64)f64(1.0)))
	defer support.arc_release(functions)
	pitch_json := json_value(t, `["test:pitch"]`)
	defer serde_json.value_destroy(&pitch_json)
	pitch_data_json := json_value(t, `["+", ["test:pitch"], ["get", "x"]]`)
	defer serde_json.value_destroy(&pitch_data_json)
	host_json := json_value(t, `["test:host-scale", 2]`)
	defer serde_json.value_destroy(&host_json)
	tile_json := json_value(t, `["test:tile-z"]`)
	defer serde_json.value_destroy(&tile_json)

	paint := Property_Info {
		name  = "fill-opacity",
		scope = .Paint,
	}
	paint_dd := property_info_data_driven(Property_Info{name = "circle-radius", scope = .Paint})
	paint_cf := property_info_cross_faded(Property_Info{name = "line-dasharray", scope = .Paint})
	layout := property_info_data_driven(Property_Info{name = "text-size", scope = .Layout})

	// CAMERA allowed in non-data-driven, non-cross-faded paint properties.
	testing.expect(t, converts(&pitch_json, &paint, functions))
	testing.expect(t, converts(&pitch_json, &paint_dd, functions))
	// CAMERA rejected when combined with feature data, in layout, in cross-faded paint, and in filters.
	testing.expect(t, !converts(&pitch_data_json, &paint_dd, functions))
	testing.expect(t, !converts(&pitch_json, &layout, functions))
	testing.expect(t, !converts(&pitch_json, &paint_cf, functions))
	filter_pitch := json_value(t, `[">", ["test:pitch"], 30]`)
	defer serde_json.value_destroy(&filter_pitch)
	err: Convertible_Error
	defer convertible_error_destroy(&err)
	testing.expect(t, !filters(&filter_pitch, functions, &err))

	// HOST allowed everywhere (paint, layout, filters).
	testing.expect(t, converts(&host_json, &paint, functions))
	testing.expect(t, converts(&host_json, &layout, functions))
	filter_host := json_value(t, `[">", ["test:host-scale", 1], 0]`)
	defer serde_json.value_destroy(&filter_host)
	testing.expect(t, filters(&filter_host, functions, &err))

	// TILE allowed in layout and data-driven paint, rejected in non-data-driven paint.
	tile_layout, tile_layout_ok := convert_f32(&tile_json, &layout, functions)
	defer property_value_destroy(&tile_layout)
	if !tile_layout_ok {
		testing.fail_now(t, "TILE refused in layout")
	}
	tile_params := property_evaluation_parameters_make(5.0)
	tile_params.canonical = canonical_tile_id_make(7, 1, 2)
	evaluated_layout := evaluated_plain(&tile_layout, &tile_params, 0.0, nil)
	defer evaluated_destroy(&evaluated_layout)
	testing.expect_value(t, evaluated_constant(&evaluated_layout) or_else 0, 7.0)
	untiled_params := property_evaluation_parameters_make(5.0)
	evaluated_untiled := evaluated_plain(&tile_layout, &untiled_params, 0.0, nil)
	defer evaluated_destroy(&evaluated_untiled)
	_, untiled_per_feature := evaluated_untiled.(Evaluated_Per_Feature(f32))
	testing.expect(t, untiled_per_feature)
	tile_paint, tile_paint_ok := convert_f32(&tile_json, &paint_dd, functions)
	defer property_value_destroy(&tile_paint)
	if !tile_paint_ok {
		testing.fail_now(t, "TILE refused in data-driven paint")
	}
	testing.expect(
		t,
		property_value_is_data_driven(&tile_paint),
		"TILE paint expressions must be classified as data-driven",
	)
	cf_params := property_evaluation_parameters_make(5.0)
	evaluated_cf := evaluated_cross_faded_or_per_feature(&tile_paint, &cf_params, 0.0, nil)
	defer evaluated_destroy(&evaluated_cf)
	_, cf_per_feature := evaluated_cf.(Evaluated_Per_Feature(f32))
	testing.expect(
		t,
		cf_per_feature,
		"TILE expressions in cross-faded data-driven properties must defer to PerFeature",
	)
	testing.expect(t, !converts(&tile_json, &paint, functions))

	// CAMERA combined with deferred dependencies (TILE or ELEVATION) must be rejected.
	cam_tile_json := json_value(t, `["+", ["test:pitch"], ["test:tile-z"]]`)
	defer serde_json.value_destroy(&cam_tile_json)
	testing.expect(t, !converts(&cam_tile_json, &paint_dd, functions))
	paint_elev := property_info_elevation(
		property_info_data_driven(Property_Info{name = "fill-extrusion-height", scope = .Paint}),
	)
	cam_elev_json := json_value(t, `["+", ["test:pitch"], ["elevation"]]`)
	defer serde_json.value_destroy(&cam_elev_json)
	testing.expect(t, !converts(&cam_elev_json, &paint_elev, functions))
}

@(test)
expression__functions__tests__builtin_pitch_and_bearing_read_camera_context_and_respect_camera_placement :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	pitch := must_parse(t, functions, `["pitch"]`)
	defer support.arc_release(pitch)
	bearing := must_parse(t, functions, `["bearing"]`)
	defer support.arc_release(bearing)

	testing.expect_value(t, pitch.expr.deps, Dependencies{.Camera})
	testing.expect_value(t, bearing.expr.deps, Dependencies{.Camera})
	testing.expect(t, expr_literal_value(&pitch.expr) == nil)
	testing.expect(t, expr_literal_value(&bearing.expr) == nil)

	// Without camera context, both default to 0.0 per the style spec.
	expect_eval_num(t, &pitch.expr, &Evaluation_Context{}, 0.0)
	expect_eval_num(t, &bearing.expr, &Evaluation_Context{}, 0.0)

	cam := Camera_Context{}
	cam.pitch = 45.0
	cam.bearing = -135.0
	cx := Evaluation_Context {
		camera = cam,
	}
	expect_eval_num(t, &pitch.expr, &cx, 45.0)
	expect_eval_num(t, &bearing.expr, &cx, -135.0)

	// Allowed in feature-constant paint (including interpolate curves over pitch/bearing),
	// rejected in layout and layer filters.
	paint := Property_Info {
		name  = "fill-opacity",
		scope = .Paint,
	}
	layout := Property_Info {
		name  = "text-size",
		scope = .Layout,
	}
	interp := json_value(t, `["interpolate", ["linear"], ["pitch"], 0, 1, 60, 0]`)
	defer serde_json.value_destroy(&interp)
	testing.expect(t, converts(&interp, &paint, functions))
	testing.expect(t, !converts(&interp, &layout, functions))
	err: Convertible_Error
	defer convertible_error_destroy(&err)
	filter_bearing := json_value(t, `["<", ["abs", ["bearing"]], 90]`)
	defer serde_json.value_destroy(&filter_bearing)
	testing.expect(t, !filters(&filter_bearing, functions, &err))
}

// A property has no symbol to measure `distance-from-camera` to, so only a
// symbol layer's filter may read it.
@(test)
expression__functions__tests__distance_from_camera_is_refused_outside_symbol_filters :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	interp := json_value(t, `["interpolate", ["linear"], ["distance-from-camera"], 1, 1, 4, 0]`)
	defer serde_json.value_destroy(&interp)
	paint := Property_Info {
		name  = "fill-opacity",
		scope = .Paint,
	}
	testing.expect(t, !converts(&interp, &paint, functions))
}

// The type a row of the golden names.
golden_type :: proc(name: string) -> (type: Type, ok: bool) {
	switch name {
	case "number":
		return Type(Type_Number{}), true
	case "string":
		return Type(Type_String{}), true
	case "boolean":
		return Type(Type_Boolean{}), true
	case "color":
		return Type(Type_Color{}), true
	case "value":
		return Type(Type_Value{}), true
	case "object":
		return Type(Type_Object{}), true
	case "array<string>":
		return type_array(Type_String{}), true
	case "formatted":
		return Type(Type_Formatted{}), true
	case "image":
		return Type(Type_Image{}), true
	case "padding":
		return Type(Type_Padding{}), true
	case "number-array":
		return Type(Type_Number_Array{}), true
	case "color-array":
		return Type(Type_Color_Array{}), true
	case "projection-definition":
		return Type(Type_Projection_Definition{}), true
	case "variable-anchor-offset-collection":
		return Type(Type_Variable_Anchor_Offset_Collection{}), true
	}
	return {}, false
}

golden_text :: proc(row: serde_json.Value, name: string) -> string {
	return serde_json.value_index(row, name).(string) or_else ""
}

golden_number :: proc(row: serde_json.Value, name: string) -> Maybe(f64) {
	switch n in serde_json.value_index(row, name) {
	case u64:
		return f64(n)
	case i64:
		return f64(n)
	case f64:
		return n
	case bool, string, serde_json.Array, serde_json.Object:
	}
	return nil
}

// The object `name` of a scene, from `context.allocator`; `ok` false when it
// has none.
golden_object :: proc(row: serde_json.Value, name: string) -> (object: Value_Object, ok: bool) {
	member := serde_json.value_index(row, name)
	convertible := convertible_from_t(&member)
	return feature_value_into_object(convertible_clone_value(&convertible))
}

// What an evaluation gave: `value ` and its text, or `error ` and its message.
golden_result :: proc(value: ^Expression_Value, err: Evaluation_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", evaluation_error_message(err))
	}
	if n, ok := value.(f64); ok {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "value ")
		support.write_rust_debug_f64(&b, n)
		return strings.to_string(b)
	}
	return fmt.tprintf("value %s", stringify(value, context.temp_allocator))
}

// `list` with what its nulls and the results left out stand for.
golden_results :: proc(list: serde_json.Value, count: int) -> []string {
	results := make([]string, count, context.temp_allocator)
	rows, _ := list.(serde_json.Array)
	for &result, i in results {
		if i < len(rows) && rows[i] != nil {
			if message, failed := serde_json.value_index(rows[i], "error").(string); failed {
				result = fmt.tprintf("error %s", message)
			} else {
				result = fmt.tprintf("value %s", golden_text(rows[i], "value"))
			}
		} else if i > 0 {
			result = results[i - 1]
		}
	}
	return results
}

// `e` evaluated in `scene`, by value and typed.
golden_evaluate :: proc(e: ^Expr, scene: serde_json.Value) -> (evaluated, typed: string) {
	Results :: struct {
		expression:       ^Expr,
		evaluated, typed: string,
	}
	evaluate :: proc(results: ^Results, cx: ^Evaluation_Context) {
		value, err := expr_evaluate(results.expression, cx)
		results.evaluated = golden_result(&value, err)
		expression_value_destroy(&value)
		typed, typed_err := expr_evaluate_typed(results.expression, cx)
		results.typed = golden_result(&typed, typed_err)
		expression_value_destroy(&typed)
	}

	state, has_state := golden_object(scene, "state")
	defer sorted_map_destroy(&state)
	global_state, has_global_state := golden_object(scene, "global")
	defer sorted_map_destroy(&global_state)
	cx := Evaluation_Context {
		zoom                 = golden_number(scene, "zoom"),
		color_ramp_parameter = golden_number(scene, "ramp"),
		feature_state        = &state if has_state else nil,
		global_state         = &global_state if has_global_state else nil,
		distance_from_camera = golden_number(scene, "distance"),
	}
	if pitch, ok := golden_number(scene, "pitch").?; ok {
		camera := Camera_Context{}
		camera.pitch = pitch
		camera.bearing = -pitch
		cx.camera = camera
	}
	if elevation, ok := golden_number(scene, "elevation").?; ok {
		cx.elevation = f32(elevation)
	}
	accumulated: Feature_Value
	defer feature_value_destroy(&accumulated)
	if member := serde_json.value_index(scene, "accumulated"); member != nil {
		convertible := convertible_from_t(&member)
		accumulated = convertible_clone_value(&convertible)
		cx.accumulated = &accumulated
	}
	fonts := make(Font_Faces)
	defer delete(fonts)
	if serde_json.value_index(scene, "fonts").(bool) or_else false {
		ranges := make([dynamic]Font_Face_Range, context.temp_allocator)
		append(&ranges, Font_Face_Range{0x600, 0x6ff}, Font_Face_Range{0x1000, 0x109f})
		append(&fonts, Font_Face{ranges = ranges})
		cx.font_faces = dynamic_font_coverage(&fonts)
	}

	results := Results {
		expression = e,
	}
	properties, has_feature := golden_object(scene, "properties")
	if !has_feature {
		evaluate(&results, &cx)
		return results.evaluated, results.typed
	}
	feature := Feature(f64, Property_Map) {
		properties = properties,
		destroy_p = proc(properties: ^Property_Map) {sorted_map_destroy(properties)},
	}
	defer feature_destroy(&feature)
	switch golden_text(scene, "geometry") {
	case "Point":
		feature.geometry = geo_types.Geometry(f64)(geo_types.Point(f64){{1.0, 2.0}})
	case "LineString":
		line := make([dynamic][2]f64)
		append(&line, [2]f64{1.0, 2.0}, [2]f64{3.0, 4.0})
		feature.geometry = geo_types.Geometry(f64)(geo_types.Line_String(f64){line})
	}
	switch id in serde_json.value_index(scene, "id") {
	case u64:
		feature.id = id
	case i64:
		feature.id = id
	case f64:
		feature.id = id
	case string:
		feature.id = strings.clone(id)
	case bool, serde_json.Array, serde_json.Object:
	}
	view := geo_json_feature_placed(&feature, cx)
	defer geo_json_feature_destroy(&view)
	cx = evaluation_context_with_geo_json_feature(cx, &view)
	evaluate(&results, &cx)
	return results.evaluated, results.typed
}

expect_golden_row :: proc(t: ^testing.T, functions: ^Functions, scenes: serde_json.Array, row: serde_json.Value) {
	expected_name := golden_text(row, "expected")
	document := serde_json.value_index(row, "document")
	name := fmt.tprintf("%s as %s", serde_json.to_string(document, context.temp_allocator), expected_name)

	ctx: Parsing_Context
	if expected, ok := golden_type(expected_name); ok {
		ctx = parsing_context_with_expected(functions, expected)
	} else {
		ctx = parsing_context_make(functions)
	}
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&document)
	e, ok := parsing_context_parse_expression(&ctx, &convertible, nil)
	defer support.arc_release(e)
	errors := parsing_context_combined_errors(&ctx, context.temp_allocator)
	if want, failed := serde_json.value_index(row, "errors").(string); failed {
		testing.expectf(t, !ok && errors == want, "%s: %q, want %q", name, errors, want)
		return
	}
	if lacks_locale_services(errors) || !testing.expectf(t, ok, "%s: %s", name, errors) {
		return
	}

	debug := strings.builder_make(context.temp_allocator)
	expr_debug_format(&debug, &e.expr)
	testing.expectf(
		t,
		testkit.golden_text(strings.to_string(debug), golden_text(row, "debug")),
		"%s: %s",
		name,
		strings.to_string(debug),
	)
	ty := expr_ty(&e.expr, context.temp_allocator)
	testing.expectf(t, type_to_string(&ty, context.temp_allocator) == golden_text(row, "type"), "%s: type", name)
	dependencies := strings.builder_make(context.temp_allocator)
	dependencies_format(&dependencies, e.expr.deps)
	testing.expectf(t, strings.to_string(dependencies) == golden_text(row, "dependencies"), "%s: dependencies", name)

	evaluated := golden_results(serde_json.value_index(row, "evaluated"), len(scenes))
	typed := evaluated
	if list := serde_json.value_index(row, "typed"); list != nil {
		typed = golden_results(list, len(scenes))
	}
	for scene, i in scenes {
		by_value, by_type := golden_evaluate(&e.expr, scene)
		if lacks_locale_services(by_value) {
			continue
		}
		testing.expectf(
			t,
			testkit.golden_text(by_value, evaluated[i]),
			"%s in scene %d: %s, want %s",
			name,
			i,
			by_value,
			evaluated[i],
		)
		testing.expectf(
			t,
			testkit.golden_text(by_type, typed[i]),
			"%s in scene %d, typed: %s, want %s",
			name,
			i,
			by_type,
			typed[i],
		)
	}

	// A NaN literal equals nothing.
	same := expr_equal(&e.expr, &e.expr)
	testing.expectf(t, same || strings.contains(strings.to_string(debug), "NaN"), "%s: it equals itself", name)
	copy_ := shared_expr_create(e.expr)
	defer support.arc_release(copy_)
	testing.expectf(t, expr_equal(&copy_.expr, &e.expr) == same, "%s: its clone equals it", name)
	encoded, write_err := encode_expr(&e.expr)
	defer delete(encoded)
	parts := [?]any{functions^}
	decoded, read_err := decode_expr(encoded[:], parts[:])
	defer support.arc_release(decoded)
	testing.expectf(t, write_err == nil && read_err == "", "%s: %v %s", name, write_err, read_err)
	testing.expectf(t, expr_equal(&decoded.expr, &e.expr) == same, "%s: its wire copy equals it", name)
}

// Every built-in function, comparison, assertion and coercion against
// mln-rs's (see the golden's README): how it parses, what it evaluates to in
// each scene, and that a clone and a copy through the wire are the same
// expression.
@(test)
port__expression__functions__evaluate_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/style-expression-functions-01/functions.jsonl")
	text, file_err := os.read_entire_file_from_path(path, context.allocator)
	defer delete(text)
	if !testing.expectf(t, file_err == nil, "%s: %v", path, file_err) {
		return
	}
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	rest := string(text)
	header, _ := strings.split_lines_iterator(&rest)
	scenes_row := json_value(t, header)
	defer serde_json.value_destroy(&scenes_row)
	scenes, has_scenes := serde_json.value_index(scenes_row, "scenes").(serde_json.Array)
	testing.expect(t, has_scenes && len(scenes) == 21)
	rows := 0
	for line in strings.split_lines_iterator(&rest) {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		row, json_err := serde_json.from_str(line, context.temp_allocator)
		if !testing.expect(t, json_err == nil, line) {
			return
		}
		rows += 1
		if has_left_out_operator(line) {
			continue
		}
		expect_golden_row(t, functions, scenes, row)
	}
	testing.expect_value(t, rows, 2402)
}

// The text of each `Register_Error`, and that a copy equals its original.
@(test)
port__expression__functions__register_errors_format_and_clone :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		err:  Register_Error,
		text: string,
	}
	for c_ in ([]Case{{Register_Error_Duplicate("a"), `"a" is already registered`}, {Register_Error_Special_Form("let"), `"let" is an expression form, not a function`}, {Register_Error_Overload_Count("a"), `"a" needs between 1 and 256 overloads`}, {Register_Error_Ambiguous_Arity("a"), `two overloads of "a" take the same number of arguments`}, {Register_Error_Eval_Mismatch("a"), `an overload of "a" evaluates to another type than its result`}, {Register_Error_Role_Taken("a"), `"a" claims a role that another function has`}, {Register_Error_Projection_Name("a"), `the projection name "a" must be non-empty, at most 127 bytes, free of NUL bytes, and contain a colon or dot (such as "EPSG:2193" or "org.maplibre.mlnrs.plugin.planar")`}, {Register_Error_Invalid_Projection{"a", "b"}, `the projection "a" is invalid: b`}, {Register_Error_Empty_Function_Name{}, `expression function name must not be empty`}, {Register_Error_Invalid_Dependencies{"a", {.Zoom, .Feature}}, `an overload of "a" declares unsupported dependencies (Feature|Zoom)`}}) {
		b := strings.builder_make(context.temp_allocator)
		register_error_format(&b, c_.err)
		testing.expect_value(t, strings.to_string(b), c_.text)
		copy_ := register_error_clone(c_.err)
		testing.expect(t, register_error_equal(copy_, c_.err), c_.text)
		register_error_destroy(&copy_)
		testing.expect(t, copy_ == nil && !register_error_equal(copy_, c_.err), c_.text)
	}
	testing.expect(t, !register_error_equal(Register_Error_Duplicate("a"), Register_Error_Special_Form("a")))
	testing.expect(t, !register_error_equal(Register_Error_Duplicate("a"), Register_Error_Duplicate("b")))
}

// The remainder of a division by zero has the bits of the C library's NaN,
// which the hash of an expression folded to it reads.
@(test)
port__expression__functions__an_undefined_remainder_is_the_c_librarys_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	e := must_parse(t, functions, `["%", 5, 0]`)
	defer support.arc_release(e)
	value, is_literal := expr_literal_value(&e.expr).(f64)
	testing.expect(t, is_literal)
	// x86 gives the sign bit to the NaN of an undefined operation, but Windows' library
	// and Android's return one without it.
	SIGNED :: ODIN_ARCH == .amd64 && ODIN_OS != .Windows && ODIN_PLATFORM_SUBTARGET != .Android
	bits: u64 = 0xfff8_0000_0000_0000 when SIGNED else 0x7ff8_0000_0000_0000
	testing.expect_value(t, transmute(u64)value, bits)
}

// A host function's name is collected wherever the call stands, once.
@(test)
port__expression__dependency__host_functions_are_found_inside_other_expressions :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_dynamic_extensions(t, shared_bits_create(transmute(u64)f64(1.0)))
	defer support.arc_release(functions)
	e := must_parse(
		t,
		functions,
		`["+", ["test:pitch"], ["case", ["has", "x"], ["test:host-scale", ["test:host-scale", 1]], 2]]`,
	)
	defer support.arc_release(e)
	refs := sorted_set_make(string, proc(item: ^string) {delete(item^)})
	defer sorted_set_destroy(&refs)
	collect_host_function_refs(&e.expr, &refs)
	names := sorted_set_iter(&refs)
	testing.expectf(t, len(names) == 1 && names[0] == "test:host-scale", "%v", names)
	other := sorted_set_make(string, proc(item: ^string) {delete(item^)})
	defer sorted_set_destroy(&other)
	testing.expect(t, !host_function_refs_intersect(&refs, &other))
	sorted_set_insert(&other, strings.clone("test:host-scale"))
	testing.expect(t, host_function_refs_intersect(&refs, &other))
	testing.expect(t, host_function_refs_intersect(nil, &other) && host_function_refs_intersect(&refs, nil))
}

// The checks of a dynamic registration, in order, and the names of the
// functions that pass them, in registration order.
@(test)
port__expression__functions__dynamic_registrations_are_refused_by_reason :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_make()
	defer functions_destroy(&functions)
	eval := read_pitch_create()
	defer dynamic_evaluator_release(eval)
	overload :: proc(eval: ^Dynamic_Evaluator, result: Type, params: Params) -> Dynamic_Overload {
		return {result = result, params = params, dependencies = {}, eval = dynamic_evaluator_retain(eval)}
	}
	list :: proc(items: ..Dynamic_Overload) -> [dynamic]Dynamic_Overload {
		overloads := make([dynamic]Dynamic_Overload, 0, len(items))
		append(&overloads, ..items)
		return overloads
	}
	number: Type = Type_Number{}
	expect_registered(t, functions_add_dynamic(&functions, "b", list(overload(eval, number, fixed_params()))))
	expect_registered(
		t,
		functions_add_dynamic(
			&functions,
			"a",
			list(overload(eval, number, fixed_params()), overload(eval, Type_String{}, fixed_params(Type_Number{}))),
		),
	)
	expect_refused(
		t,
		functions_add_dynamic(&functions, "let", list(overload(eval, number, fixed_params()))),
		Register_Error_Special_Form("let"),
	)
	expect_refused(
		t,
		functions_add_dynamic(
			&functions,
			"a",
			list(overload(eval, type_array(Type_Number{}), fixed_params(type_array(Type_Number{})))),
		),
		Register_Error_Duplicate("a"),
	)
	expect_refused(t, functions_add_dynamic(&functions, "c", list()), Register_Error_Overload_Count("c"))
	many := make([dynamic]Dynamic_Overload, 0, 257)
	for i in 0 ..< 257 {
		params := make([dynamic]Type, i)
		for &param in params {
			param = Type_Number{}
		}
		append(&many, overload(eval, number, params))
	}
	expect_registered(t, functions_validate_dynamic(&functions, "c", many[:256]))
	expect_refused(t, functions_add_dynamic(&functions, "c", many), Register_Error_Overload_Count("c"))
	expect_refused(
		t,
		functions_add_dynamic(
			&functions,
			"c",
			list(overload(eval, number, fixed_params()), overload(eval, number, Params_Varargs{Type_Number{}})),
		),
		Register_Error_Ambiguous_Arity("c"),
	)
	expect_refused(
		t,
		functions_add_dynamic(&functions, "c", list(overload(eval, Type_Collator{}, fixed_params()))),
		Register_Error_Eval_Mismatch("c"),
	)
	expect_refused(
		t,
		functions_add_dynamic(&functions, "c", list(overload(eval, Type_Error{}, fixed_params()))),
		Register_Error_Eval_Mismatch("c"),
	)
	// The name is checked first, and an overload's result last.
	expect_refused(
		t,
		functions_add_dynamic(&functions, "a", list(overload(eval, Type_Error{}, fixed_params()))),
		Register_Error_Duplicate("a"),
	)

	// A cloned overload registers as the original does, which then drops alone.
	original := overload(eval, type_array(Type_Number{}), fixed_params(type_array(Type_Number{})))
	expect_registered(t, functions_add_dynamic(&functions, "c", list(dynamic_overload_clone(&original))))
	original_spec := Overload_Spec {
		result       = original.result,
		params       = original.params,
		dependencies = {.Camera},
		role         = .Plain,
		eval         = original.eval,
	}
	expect_registered(t, functions_add(&functions, "d", overload_specs(overload_spec_clone(&original_spec))))
	overload_spec_destroy(&original_spec)
	testing.expect_value(t, support.arc_strong_count(eval.owner), 6) // `eval` and five overloads.
	for name in ([]string{"c", "d"}) {
		def := functions_get(&functions, name)
		if testing.expect(t, def != nil && len(def.overloads) == 1) {
			made := def.overloads[0]
			testing.expect(t, made.eval == Eval(eval), name)
			testing.expect_value(t, type_to_string(&made.result, context.temp_allocator), "array<number>")
			testing.expect(t, made.dependencies == (Dependencies{.Camera} if name == "d" else {}), name)
		}
	}

	names := functions_names(&functions)
	for want in ([]string{"b", "a", "c", "d"}) {
		name, ok := functions_names_next(&names)
		testing.expectf(t, ok && name == want, "%q, want %q", name, want)
	}
	_, more := functions_names_next(&names)
	testing.expect(t, !more)
}

@(test)
port__expression__functions__params_equal_only_the_same_params :: proc(t: ^testing.T) {
	testkit.begin(t)
	list := []Params {
		fixed_params(),
		fixed_params(Type_Number{}),
		fixed_params(Type_String{}),
		fixed_params(Type_Number{}, Type_String{}),
		fixed_params(Type_String{}, Type_Number{}),
		fixed_params(type_array(Type_Number{})),
		Params_Varargs{Type_Number{}},
		Params_Varargs{Type_String{}},
		Params_Varargs{type_array(Type_Number{})},
	}
	defer for &params in list {
		params_destroy(&params)
	}
	for &a, i in list {
		copy_ := params_clone(&a)
		defer params_destroy(&copy_)
		for &b, j in list {
			testing.expectf(t, params_equal(&copy_, &b) == (i == j), "%d and %d", i, j)
		}
	}
}

// A borrowed feature value equals the expression value it converts to, and
// no other.
@(test)
port__expression__functions__a_feature_value_equals_the_value_it_converts_to :: proc(t: ^testing.T) {
	testkit.begin(t)
	texts := []string {
		`null`,
		`true`,
		`false`,
		`1.5`,
		`-2`,
		`3`,
		`"a"`,
		`"b"`,
		`[]`,
		`[1, "a"]`,
		`[1, "b"]`,
		`{}`,
		`{"a": 1}`,
		`{"a": 2}`,
	}
	for a_text, i in texts {
		json := json_value(t, a_text)
		defer serde_json.value_destroy(&json)
		a := json_to_value(&json)
		defer feature_value_destroy(&a)
		for b_text, j in texts {
			other_json := json_value(t, b_text)
			defer serde_json.value_destroy(&other_json)
			other := json_to_value(&other_json)
			defer feature_value_destroy(&other)
			b := from_feature_value(&other)
			defer expression_value_destroy(&b)
			equal := feature_value_eq(value_ref_from_value(&a), &b)
			testing.expectf(t, equal == (i == j), "%s and %s", a_text, b_text)
		}
	}
	null: Expression_Value = Expression_Value_Null{}
	testing.expect(t, feature_value_eq(nil, &null), "an absent value is null")
}

// An overload whose value isn't of its type fails and frees the value, and an
// expression of a function that the reader doesn't know says which is missing.
@(test)
port__expression__functions__a_call_that_breaks_its_contract_says_so :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_dynamic_extensions(t, shared_bits_create(transmute(u64)f64(2.0)))
	defer support.arc_release(functions)
	expression := must_parse(t, functions, `["test:bad-return"]`)
	defer support.arc_release(expression)
	value, err := expr_evaluate(&expression.expr, &Evaluation_Context{})
	expression_value_destroy(&value)
	testing.expect_value(
		t,
		evaluation_error_message(err),
		"Expected value to be of type number, but found string instead.",
	)

	encoded, write_err := encode_expr(&expression.expr)
	defer delete(encoded)
	testing.expect(t, write_err == nil)
	_, alone_err := decode_expr(encoded[:], nil)
	testing.expect_value(
		t,
		alone_err,
		mln_wire.Error("an expression function without functions to resolve it against"),
	)
	builtins := functions_with_builtins()
	defer support.arc_release(builtins)
	builtin_parts := [?]any{builtins^}
	_, unknown_err := decode_expr(encoded[:], builtin_parts[:])
	testing.expect_value(t, unknown_err, mln_wire.Error("unknown expression function"))
}

// What a grouping by property keys can't cover gives no keys, and frees those
// found before.
@(test)
port__expression__dependency__property_keys_are_all_or_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	for text in ([]string{`["concat", ["get", "x"], ["id"]]`, `["concat", ["get", "x"], ["get", ["get", "y"]]]`}) {
		expression := must_parse(t, functions, text)
		defer support.arc_release(expression)
		_, all := feature_property_keys(&expression.expr)
		testing.expect(t, !all, text)
	}
	expression := must_parse(t, functions, `["concat", ["get", "y"], ["get", "x"], ["has", "y"], ["geometry-type"]]`)
	defer support.arc_release(expression)
	keys, ok := feature_property_keys(&expression.expr)
	defer {
		for key in keys {
			delete(key)
		}
		delete(keys, context.allocator)
	}
	testing.expect(t, ok && len(keys) == 2 && keys[0] == "x" && keys[1] == "y")
}
