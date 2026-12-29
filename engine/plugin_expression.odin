package mln_engine

// Direct in-process `mln_plugin.Expression_Plugin_Type` host adapter.

import "base:runtime"
import "core:fmt"
import "core:strings"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Registers the expression plugin `table` describes directly into `functions`,
// from `functions.contents_allocator`. Takes ownership of `plugin` on every
// path: the evaluators of its overloads share it, and the last one destroys
// it. The error lives in temp memory.
@(private)
register_expression_plugin :: proc(
	functions: ^mln_style.Functions,
	plugin: support.Erased,
	table: ^mln_plugin.Expression_Plugin_Type(struct {}),
) -> (
	err: mln_plugin.Error,
) {
	allocator := functions.contents_allocator
	plugin_ptr := (^struct{})(plugin.ptr)
	descs := table.overloads(plugin_ptr, allocator)
	defer {
		support.destroy_all(descs[:], mln_plugin.expr_overload_desc_destroy, allocator)
		delete(descs, allocator)
	}
	shared_plugin := support.arc_erased_create(plugin, allocator)
	defer support.arc_release(shared_plugin)

	overloads := make([dynamic]mln_style.Dynamic_Overload, 0, len(descs), allocator)
	for &desc, index in descs {
		params: mln_style.Params
		switch &p in desc.params {
		case [dynamic]mln_plugin.Expr_Type:
			types := make([dynamic]mln_style.Type, 0, len(p), allocator)
			for &type in p {
				append(&types, convert_type(&type, allocator))
			}
			params = types
		case mln_plugin.Expr_Params_Varargs:
			params = mln_style.Params_Varargs{convert_type((^mln_plugin.Expr_Type)(&p), allocator)}
		}
		result := convert_type(&desc.result, allocator)
		dependencies := convert_capabilities(desc.capabilities)
		evaluator := support.arc_create(
			Plugin_Evaluator {
				plugin = support.arc_clone(shared_plugin),
				table = table,
				overload_index = index,
				result_type = mln_style.type_clone(&result, allocator),
				capabilities = desc.capabilities,
			},
			plugin_evaluator_destroy,
			allocator,
		)
		evaluator.dynamic_evaluator = {
			owner  = &evaluator.arc,
			vtable = &plugin_evaluator_vtable,
		}
		append(
			&overloads,
			mln_style.Dynamic_Overload {
				result = result,
				params = params,
				dependencies = dependencies,
				eval = &evaluator.dynamic_evaluator,
			},
		)
	}

	return map_register_error(mln_style.functions_add_dynamic(functions, table.name, overloads))
}

// Returns memory from `allocator`; free it with `mln_style.type_destroy`.
@(private = "file", require_results)
convert_type :: proc(ty: ^mln_plugin.Expr_Type, allocator := context.allocator) -> mln_style.Type {
	switch &t in ty {
	case mln_plugin.Expr_Type_Null:
		return mln_style.Type_Null{}
	case mln_plugin.Expr_Type_Boolean:
		return mln_style.Type_Boolean{}
	case mln_plugin.Expr_Type_Number:
		return mln_style.Type_Number{}
	case mln_plugin.Expr_Type_String:
		return mln_style.Type_String{}
	case mln_plugin.Expr_Type_Color:
		return mln_style.Type_Color{}
	case mln_plugin.Expr_Type_Object:
		return mln_style.Type_Object{}
	case mln_plugin.Expr_Type_Value:
		return mln_style.Type_Value{}
	case mln_plugin.Expr_Type_Array:
		item := convert_type(t.item, allocator)
		if n, ok := t.len.?; ok {
			return mln_style.type_array_n(item, n, allocator)
		}
		return mln_style.type_array(item, allocator)
	}
	return {}
}

@(private = "file", require_results)
convert_capabilities :: proc(caps: mln_plugin.Expr_Capabilities) -> mln_style.Dependencies {
	deps: mln_style.Dependencies
	if .Camera in caps {
		deps |= {.Camera}
	}
	if .Host in caps {
		deps |= {.Host}
	}
	if .Tile in caps {
		deps |= {.Tile}
	}
	if .Feature in caps {
		deps |= {.Feature}
	}
	return deps
}

// nil maps to nil. The error lives in temp memory.
@(private = "file", require_results)
map_register_error :: proc(err: mln_style.Register_Error) -> mln_plugin.Error {
	if err == nil {
		return nil
	}
	if name, ok := err.(mln_style.Register_Error_Duplicate); ok {
		return mln_plugin.error_already_existsf("expression function '%s' is already registered", string(name))
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.register_error_format(&b, err)
	return mln_plugin.error_invalid_argument(strings.to_string(b))
}

// One overload's evaluator, which the style holds through its
// `dynamic_evaluator`. Crosses threads.
@(private = "file")
Plugin_Evaluator :: struct {
	using arc:         support.Arc,
	dynamic_evaluator: mln_style.Dynamic_Evaluator,
	plugin:            ^support.Arc_Erased, // Strong. One plugin for every overload.
	// `plugin`'s procs, called with `plugin.erased.ptr`. Borrowed: valid while
	// `plugin` lives.
	table:             ^mln_plugin.Expression_Plugin_Type(struct {}),
	overload_index:    int,
	result_type:       mln_style.Type, // Owned, from the header's allocator.
	capabilities:      mln_plugin.Expr_Capabilities,
}

@(private = "file", rodata)
plugin_evaluator_vtable := mln_style.Dynamic_Evaluator_VTable {
	evaluate = plugin_evaluator_evaluate,
}

@(private = "file")
plugin_evaluator_destroy :: proc(self: ^Plugin_Evaluator) {
	support.arc_release(self.plugin)
	mln_style.type_destroy(&self.result_type, self.arc.allocator)
}

// Evaluated expression argument ready to be passed to a plugin or encoded over
// the Plugin ABI wire format without copying borrowed strings.
//
// Free it with `evaluated_expr_arg_destroy`.
Evaluated_Expr_Arg :: union #no_nil {
	Evaluated_Expr_Arg_Null,
	bool,
	f64,
	Evaluated_Expr_Arg_String,
	Evaluated_Expr_Arg_Color,
	Evaluated_Expr_Arg_Array_Json,
	Evaluated_Expr_Arg_Object_Json,
}

Evaluated_Expr_Arg_Null :: struct {}

// Borrowed: valid while the expression it was evaluated from lives, or until
// temp memory is reset.
Evaluated_Expr_Arg_String :: distinct string

Evaluated_Expr_Arg_Color :: distinct mln_plugin.Color

// A compact JSON array. Owned.
Evaluated_Expr_Arg_Array_Json :: distinct string

// A compact JSON object. Owned.
Evaluated_Expr_Arg_Object_Json :: distinct string

// Frees its JSON, which came from `allocator`.
evaluated_expr_arg_destroy :: proc(self: ^Evaluated_Expr_Arg, allocator := context.allocator) {
	#partial switch json_ in self {
	case Evaluated_Expr_Arg_Array_Json:
		delete(string(json_), allocator)
	case Evaluated_Expr_Arg_Object_Json:
		delete(string(json_), allocator)
	}
	self^ = Evaluated_Expr_Arg_Null{}
}

// The result's strings borrow `self`'s.
@(require_results)
evaluated_expr_arg_as_expr_arg :: proc(self: ^Evaluated_Expr_Arg) -> mln_plugin.Expr_Arg {
	switch value in self {
	case Evaluated_Expr_Arg_Null:
		return mln_plugin.Expr_Arg_Null{}
	case bool:
		return value
	case f64:
		return value
	case Evaluated_Expr_Arg_String:
		return mln_plugin.Expr_Arg_String(value)
	case Evaluated_Expr_Arg_Color:
		return mln_plugin.Color(value)
	case Evaluated_Expr_Arg_Array_Json:
		return mln_plugin.Expr_Arg_Array_Json(value)
	case Evaluated_Expr_Arg_Object_Json:
		return mln_plugin.Expr_Arg_Object_Json(value)
	}
	return {}
}

// Evaluates `expr` against `cx` into a plugin-ready `Evaluated_Expr_Arg`.
// Returns memory from `allocator`; free it with `evaluated_expr_arg_destroy`.
// Its string borrows `expr` or lives in temp memory, as the error does.
eval_expr_arg :: proc(
	expr: ^mln_style.Expr,
	cx: ^mln_style.Evaluation_Context,
	allocator := context.allocator,
) -> (
	arg: Evaluated_Expr_Arg,
	err: mln_style.Evaluation_Error,
) {
	ty := mln_style.expr_ty(expr, context.temp_allocator)
	#partial switch _ in ty {
	case mln_style.Type_Number:
		arg = mln_style.expr_eval_num(expr, cx) or_return
	case mln_style.Type_Boolean:
		arg = mln_style.expr_eval_bool(expr, cx) or_return
	case mln_style.Type_String:
		arg = Evaluated_Expr_Arg_String(mln_style.expr_eval_str(expr, cx) or_return)
	case mln_style.Type_Color:
		arg = Evaluated_Expr_Arg_Color(from_color(mln_style.expr_eval_color(expr, cx) or_return))
	case:
		arg = value_to_arg(mln_style.expr_evaluate(expr, cx, allocator) or_return, allocator)
	}
	return arg, nil
}

// Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
serialize_arg_json :: proc(val: ^mln_style.Expression_Value, allocator := context.allocator) -> string {
	feature_value := mln_style.to_feature_value(val, allocator)
	defer mln_style.feature_value_destroy(&feature_value, allocator)
	json_ := mln_style.value_to_json(&feature_value, allocator)
	defer serde_json.value_destroy(&json_, allocator)
	return serde_json.to_string(json_, allocator)
}

// Takes ownership of `val`, made in `allocator`, whose string the result keeps
// in temp memory. Returns memory from `allocator`; free it with
// `evaluated_expr_arg_destroy`.
@(private = "file", require_results)
value_to_arg :: proc(val: mln_style.Expression_Value, allocator := context.allocator) -> Evaluated_Expr_Arg {
	val := val
	defer mln_style.expression_value_destroy(&val, allocator)
	#partial switch v in val {
	case mln_style.Expression_Value_Null, mln_style.Locale_Collator:
		return Evaluated_Expr_Arg_Null{}
	case bool:
		return v
	case f64:
		return v
	case string:
		return Evaluated_Expr_Arg_String(strings.clone(v, context.temp_allocator))
	case mln_style.Color:
		return Evaluated_Expr_Arg_Color(from_color(v))
	case [dynamic]mln_style.Expression_Value, mln_style.Number_Array, mln_style.Color_Array:
		return Evaluated_Expr_Arg_Array_Json(serialize_arg_json(&val, allocator))
	case mln_style.Object_Type:
		return Evaluated_Expr_Arg_Object_Json(serialize_arg_json(&val, allocator))
	case:
		json_ := serialize_arg_json(&val, allocator)
		if strings.has_prefix(json_, "[") {
			return Evaluated_Expr_Arg_Array_Json(json_)
		}
		if strings.has_prefix(json_, "{") {
			return Evaluated_Expr_Arg_Object_Json(json_)
		}
		delete(json_, allocator)
		return Evaluated_Expr_Arg_Null{}
	}
	return {}
}

@(private = "file", require_results)
from_color :: proc(c_: mln_style.Color) -> mln_plugin.Color {
	rgba := mln_style.color_straight_rgba(c_)
	return {rgba[0], rgba[1], rgba[2], rgba[3]}
}

// The error, for a component that isn't finite, lives in temp memory.
@(private = "file", require_results)
to_color :: proc(c_: mln_plugin.Color) -> (color: mln_style.Color, err: mln_style.Evaluation_Error) {
	if !support.is_finite([4]f32{c_.r, c_.g, c_.b, c_.a}) {
		return {}, mln_style.evaluation_error_make("expression plugin returned non-finite color component")
	}
	return mln_style.color_rgba(c_.r, c_.g, c_.b, support.clamp_nan(c_.a, 0.0, 1.0)), nil
}

@(private = "file", require_results)
from_camera :: proc(camera: mln_style.Camera_Context) -> mln_plugin.Expr_Camera {
	return mln_plugin.Expr_Camera {
		zoom = camera.zoom,
		bearing = camera.bearing,
		pitch = camera.pitch,
		roll = camera.roll,
		field_of_view = camera.field_of_view,
		center = mln_plugin.Lat_Lng{camera.center.lat, camera.center.lon},
		center_altitude = camera.center_altitude,
		viewport_width = camera.viewport_width,
		viewport_height = camera.viewport_height,
		meters_per_pixel = camera.meters_per_pixel,
		is_globe = camera.is_globe,
	}
}

// Returns memory from `allocator`; free it with
// `mln_style.expression_value_destroy`. The error lives in temp memory.
@(private = "file", require_results)
json_to_value :: proc(
	json_: ^serde_json.Value,
	allocator := context.allocator,
) -> (
	value: mln_style.Expression_Value,
	err: mln_style.Evaluation_Error,
) {
	switch &json_value in json_ {
	case nil:
		value = mln_style.Expression_Value_Null{}
	case bool:
		value = json_value
	case u64, i64, f64:
		n, ok := serde_json.value_as_f64(json_^)
		if !ok {
			return {}, mln_style.evaluation_error_make("JSON number is not representable as f64")
		}
		value = n
	case string:
		value = strings.clone(json_value, allocator)
	case serde_json.Array:
		out := make([dynamic]mln_style.Expression_Value, 0, len(json_value), allocator)
		for &item in json_value {
			converted, item_err := json_to_value(&item, allocator)
			if item_err != nil {
				value = out
				mln_style.expression_value_destroy(&value, allocator)
				return {}, item_err
			}
			append(&out, converted)
		}
		value = out
	case serde_json.Object:
		out := mln_style.object_type_make(allocator)
		for &member in json_value {
			converted, member_err := json_to_value(&member.value, allocator)
			if member_err != nil {
				value = out
				mln_style.expression_value_destroy(&value, allocator)
				return {}, member_err
			}
			// `from_str` keeps one member per key, so none replaces another.
			_, _ = mln_style.sorted_map_insert(&out, strings.clone(member.key, allocator), converted)
		}
		value = out
	}
	return value, nil
}

// The error lives in temp memory.
@(private = "file", require_results)
json_to_color :: proc(json_: ^serde_json.Value) -> (color: mln_style.Color, err: mln_style.Evaluation_Error) {
	#partial switch json_value in json_ {
	case string:
		parsed, ok := mln_style.color_parse(json_value)
		if !ok {
			return {}, mln_style.evaluation_error_makef("invalid color string in JSON result: '%s'", json_value)
		}
		return parsed, nil
	case serde_json.Array:
		items := json_value[:]
		op: string
		if len(items) > 0 {
			op, _ = items[0].(string)
		}
		if len(items) == 5 && op == "rgba" {
			r, r_ok := serde_json.value_as_f64(items[1])
			g, g_ok := serde_json.value_as_f64(items[2])
			b, b_ok := serde_json.value_as_f64(items[3])
			a, a_ok := serde_json.value_as_f64(items[4])
			if !r_ok || !g_ok || !b_ok || !a_ok {
				return {}, mln_style.evaluation_error_make("invalid rgba components in JSON color result")
			}
			rf, gf, bf, af := f32(r / 255.0), f32(g / 255.0), f32(b / 255.0), f32(support.clamp_nan(a, 0.0, 1.0))
			if !support.is_finite([4]f32{rf, gf, bf, af}) {
				return {}, mln_style.evaluation_error_make("non-finite rgba component in JSON color result")
			}
			return mln_style.color_rgba(rf, gf, bf, af), nil
		}
		if len(items) == 2 && op == "to-color" {
			if css, is_string := items[1].(string); is_string {
				parsed, ok := mln_style.color_parse(css)
				if !ok {
					return {}, mln_style.evaluation_error_makef("invalid to-color string in JSON result: '%s'", css)
				}
				return parsed, nil
			}
		}
		return {}, mln_style.evaluation_error_make("expected CSS color string or serialized color array in JSON result")
	}
	return {}, mln_style.evaluation_error_make("expected color value in JSON result")
}

// Returns memory from `allocator`; free it with
// `mln_style.expression_value_destroy`. The error lives in temp memory.
@(private = "file", require_results)
json_to_value_for_type :: proc(
	json_: ^serde_json.Value,
	expected: ^mln_style.Type,
	allocator := context.allocator,
) -> (
	value: mln_style.Expression_Value,
	err: mln_style.Evaluation_Error,
) {
	#partial switch arr in expected {
	case mln_style.Type_Color:
		value = json_to_color(json_) or_return
	case ^mln_style.Array:
		items, ok := json_.(serde_json.Array)
		if !ok {
			return json_to_value(json_, allocator)
		}
		out := make([dynamic]mln_style.Expression_Value, 0, len(items), allocator)
		for &item in items {
			converted, item_err := json_to_value_for_type(&item, &arr.item_type, allocator)
			if item_err != nil {
				value = out
				mln_style.expression_value_destroy(&value, allocator)
				return {}, item_err
			}
			append(&out, converted)
		}
		value = out
	case:
		value, err = json_to_value(json_, allocator)
	}
	return value, err
}

// Converts a plugin `mln_plugin.Expr_Value` into a style
// `mln_style.Expression_Value`, parsing JSON payloads according to the
// overload's declared `expected` result type.
//
// Takes ownership of `value`, made in `allocator`, on every path. Returns
// memory from `allocator`; free it with `mln_style.expression_value_destroy`.
// The error lives in temp memory.
convert_expr_result :: proc(
	value: mln_plugin.Expr_Value,
	expected: ^mln_style.Type,
	allocator := context.allocator,
) -> (
	result: mln_style.Expression_Value,
	err: mln_style.Evaluation_Error,
) {
	switch v in value {
	case mln_plugin.Expr_Value_Null:
		result = mln_style.Expression_Value_Null{}
	case bool:
		result = v
	case f64:
		result = v
	case mln_plugin.Expr_Value_String:
		result = string(v)
	case mln_plugin.Color:
		result = to_color(v) or_return
	case mln_plugin.Expr_Value_Json:
		defer delete(string(v), allocator)
		parsed, json_err := serde_json.from_str(string(v), allocator)
		if json_err != nil {
			message := fmt.tprintf("invalid JSON expression result: %s", serde_json.error_text(json_err))
			return {}, mln_style.evaluation_error_make(message)
		}
		defer serde_json.value_destroy(&parsed, allocator)
		result = json_to_value_for_type(&parsed, expected, allocator) or_return
	}
	return result, nil
}

@(private = "file")
plugin_evaluator_evaluate :: proc(
	de: ^mln_style.Dynamic_Evaluator,
	args: []mln_style.Expr,
	cx: ^mln_style.Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: mln_style.Expression_Value,
	err: mln_style.Evaluation_Error,
) {
	self := container_of(de, Plugin_Evaluator, "dynamic_evaluator")
	evaluated := make([dynamic]Evaluated_Expr_Arg, 0, len(args), context.temp_allocator)
	defer for &arg in evaluated {
		evaluated_expr_arg_destroy(&arg, allocator)
	}
	for &expr in args {
		append(&evaluated, eval_expr_arg(&expr, cx, allocator) or_return)
	}
	plugin_args := make([dynamic]mln_plugin.Expr_Arg, 0, len(evaluated), context.temp_allocator)
	for &arg in evaluated {
		append(&plugin_args, evaluated_expr_arg_as_expr_arg(&arg))
	}
	eval_cx: mln_plugin.Expr_Eval_Cx
	plugin_camera: mln_plugin.Expr_Camera
	if .Camera in self.capabilities {
		if camera, ok := cx.camera.?; ok {
			plugin_camera = from_camera(camera)
			eval_cx.camera = &plugin_camera
		}
	}
	if .Tile in self.capabilities && cx.canonical != nil {
		id := cx.canonical^
		eval_cx.tile = mln_plugin.Canonical_Tile_Id{u32(id.z), id.x, id.y}
	}
	returned, message := self.table.evaluate(
		(^struct{})(self.plugin.erased.ptr),
		self.overload_index,
		plugin_args[:],
		&eval_cx,
		allocator,
	)
	if text, ok := message.?; ok {
		return {}, mln_style.evaluation_error_make(text)
	}
	return convert_expr_result(returned, &self.result_type, allocator)
}
