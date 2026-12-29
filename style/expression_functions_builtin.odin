package mln_style

// The style specification's expression functions.

import "base:runtime"
import "core:math"
import "core:strings"
import "core:unicode/utf8"

import "mln:support"

// Adds the style specification's functions to `functions`, each name's
// overloads in the order parsing tries them. Fails if `functions` already
// has one of their names or roles.
register_builtin_functions :: proc(functions: ^Functions) -> (err: Register_Error) {
	// What `functions_add` takes over is from the functions' allocator.
	context.allocator = functions.contents_allocator

	fixed :: proc(types: ..Type) -> Params {
		params := make([dynamic]Type, 0, len(types))
		append(&params, ..types)
		return params
	}
	none :: proc() -> Params {return fixed()}
	num1 :: proc() -> Params {return fixed(Type_Number{})}
	num2 :: proc() -> Params {return fixed(Type_Number{}, Type_Number{})}
	str1 :: proc() -> Params {return fixed(Type_String{})}
	num_varargs :: proc() -> Params {return Params_Varargs{Type_Number{}}}
	spec :: proc(result: Type, params: Params, dependencies: Dependencies, eval: Eval) -> Overload_Spec {
		return Overload_Spec{result = result, params = params, dependencies = dependencies, role = .Plain, eval = eval}
	}
	number :: proc(params: Params, eval: Eval_Number) -> Overload_Spec {
		return spec(Type_Number{}, params, {}, eval)
	}
	with_role :: proc(role: Role, overload: Overload_Spec) -> Overload_Spec {
		overload := overload
		overload.role = role
		return overload
	}
	add :: proc(functions: ^Functions, name: string, overloads: ..Overload_Spec) -> Register_Error {
		list := make([dynamic]Overload_Spec, 0, len(overloads))
		append(&list, ..overloads)
		return functions_add(functions, name, list)
	}
	NUMBER :: Type_Number{}
	STRING :: Type_String{}

	add(functions, "e", number(none(), e)) or_return
	add(functions, "pi", number(none(), pi)) or_return
	add(functions, "ln2", number(none(), ln2)) or_return
	add(functions, "typeof", spec(STRING, fixed(Type_Value{}), {}, Eval_String(typeof_))) or_return
	add(functions, "to-rgba", spec(type_array_n(NUMBER, 4), fixed(Type_Color{}), {}, Eval_Value(to_rgba_))) or_return
	add(functions, "rgba", spec(Type_Color{}, fixed(NUMBER, NUMBER, NUMBER, NUMBER), {}, Eval_Color(rgba_))) or_return
	add(functions, "rgb", spec(Type_Color{}, fixed(NUMBER, NUMBER, NUMBER), {}, Eval_Color(rgb))) or_return
	add(functions, "zoom", with_role(.Zoom, spec(NUMBER, none(), {.Zoom}, Eval_Number(zoom)))) or_return
	add(functions, "pitch", spec(NUMBER, none(), {.Camera}, Eval_Number(pitch))) or_return
	add(functions, "bearing", spec(NUMBER, none(), {.Camera}, Eval_Number(bearing))) or_return
	add(
		functions,
		"distance-from-camera",
		spec(NUMBER, none(), {.Camera, .Symbol}, Eval_Number(distance_from_camera)),
	) or_return
	add(functions, "heatmap-density", spec(NUMBER, none(), {.Property_Input}, Eval_Number(heatmap_density))) or_return
	add(functions, "elevation", spec(NUMBER, none(), {.Elevation}, Eval_Number(elevation))) or_return
	add(functions, "line-progress", spec(NUMBER, none(), {.Property_Input}, Eval_Number(line_progress))) or_return
	add(functions, "accumulated", spec(Type_Value{}, none(), {.Property_Input}, Eval_Value(accumulated))) or_return
	add(
		functions,
		"has",
		with_role(.Feature_Property, spec(Type_Boolean{}, str1(), {.Feature}, Eval_Boolean(has))),
		spec(Type_Boolean{}, fixed(STRING, Type_Object{}), {}, Eval_Boolean(has_object)),
	) or_return
	add(
		functions,
		"get",
		with_role(.Feature_Property, spec(Type_Value{}, str1(), {.Feature}, Eval_Value(get))),
		spec(Type_Value{}, fixed(STRING, Type_Object{}), {}, Eval_Value(get_object)),
	) or_return
	add(functions, "properties", spec(Type_Object{}, none(), {.Feature}, Eval_Value(properties))) or_return
	add(
		functions,
		"geometry-type",
		with_role(.Geometry_Type, spec(STRING, none(), {.Feature}, Eval_String(geometry_type))),
	) or_return
	add(functions, "id", with_role(.Feature_Id, spec(Type_Value{}, none(), {.Feature}, Eval_Value(id)))) or_return
	add(functions, "+", number(num_varargs(), add_)) or_return
	add(functions, "-", number(num2(), sub), number(num1(), neg)) or_return
	add(functions, "*", number(num_varargs(), mul)) or_return
	add(functions, "/", number(num2(), div)) or_return
	add(functions, "%", number(num2(), rem)) or_return
	add(functions, "^", number(num2(), pow)) or_return
	add(functions, "sqrt", number(num1(), sqrt)) or_return
	add(functions, "log10", number(num1(), log10)) or_return
	add(functions, "ln", number(num1(), ln)) or_return
	add(functions, "log2", number(num1(), log2)) or_return
	add(functions, "sin", number(num1(), sin)) or_return
	add(functions, "cos", number(num1(), cos)) or_return
	add(functions, "tan", number(num1(), tan)) or_return
	add(functions, "asin", number(num1(), asin)) or_return
	add(functions, "acos", number(num1(), acos)) or_return
	add(functions, "atan", number(num1(), atan)) or_return
	add(functions, "min", number(num_varargs(), min_)) or_return
	add(functions, "max", number(num_varargs(), max_)) or_return
	add(functions, "round", number(num1(), round)) or_return
	add(functions, "floor", number(num1(), floor)) or_return
	add(functions, "ceil", number(num1(), ceil)) or_return
	add(functions, "abs", number(num1(), abs_)) or_return
	add(functions, "!", spec(Type_Boolean{}, fixed(Type_Boolean{}), {}, Eval_Boolean(not))) or_return
	add(
		functions,
		"is-supported-script",
		spec(Type_Boolean{}, str1(), {}, Eval_Boolean(is_supported_script)),
	) or_return
	add(functions, "upcase", spec(STRING, str1(), {}, Eval_String(upcase))) or_return
	add(functions, "downcase", spec(STRING, str1(), {}, Eval_String(downcase))) or_return
	add(functions, "concat", spec(STRING, Params_Varargs{Type_Value{}}, {}, Eval_String(concat))) or_return
	add(functions, "split", spec(type_array(STRING), fixed(STRING, STRING), {}, Eval_Value(split))) or_return
	add(functions, "join", spec(STRING, fixed(type_array(STRING), STRING), {}, Eval_String(join))) or_return
	add(functions, "resolved-locale", spec(STRING, fixed(Type_Collator{}), {}, Eval_String(resolved_locale))) or_return
	add(functions, "error", spec(Type_Error{}, str1(), {}, Eval_Value(error))) or_return
	add(
		functions,
		"feature-state",
		with_role(.Feature_State, spec(Type_Value{}, str1(), {.Feature, .Feature_State}, Eval_Value(feature_state))),
	) or_return
	add(
		functions,
		"global-state",
		with_role(.Global_State, spec(Type_Value{}, str1(), {.Global_State}, Eval_Value(global_state))),
	) or_return
	return nil
}

// The error in temp memory.
@(private = "file")
feature_unavailable :: proc() -> Evaluation_Error {
	return evaluation_error_make("Feature data is unavailable in the current evaluation context.")
}

// The context's feature, borrowed from the context.
@(private = "file")
feature :: proc(cx: ^Evaluation_Context) -> (f: ^Geometry_Tile_Feature, err: Evaluation_Error) {
	if cx.feature == nil {
		return nil, feature_unavailable()
	}
	return cx.feature, nil
}

// Destroys the `value` that `expr_evaluate_ref(e, ..)` returned, unless it is a
// literal's own. An evaluated one is made in temp memory, but it can hold
// references that must be released (a collator's, a custom projection name's).
@(private)
expr_evaluate_ref_destroy :: proc(e: ^Expr, value: ^Expression_Value) {
	if expr_literal_value(e) == nil {
		expression_value_destroy(value, context.temp_allocator)
	}
}

// What `input` reads from the feature or state, when `input` is `["get", key]`,
// `["feature-state", key]`, `["global-state", key]` with a literal key, or
// `["id"]`: the value, or nil when absent or `Value_Ref_Null`. `ok` is false
// when `input` is another expression. The value borrows from `cx`, or is in
// temp memory.
//
// Inlined into its callers, the evaluations that filters run on every feature,
// so that the value is not passed through memory.
@(private)
read_feature :: #force_inline proc(
	input: ^Expr,
	cx: ^Evaluation_Context,
) -> (
	value: Maybe(Value_Ref),
	err: Evaluation_Error,
	ok: bool,
) {
	// The first argument, when it is a literal string.
	literal_key :: proc(compound: ^Compound_Expression) -> (key: string, ok: bool) {
		literal := expr_literal_value(&compound.args[0]) // The overload takes one.
		if literal == nil {
			return
		}
		return expression_value_as_str(literal)
	}
	// The value under `key`; nil: none, or null.
	state_value :: proc(state: ^Value_Object, key: string) -> (value: Maybe(Value_Ref)) {
		if state == nil {
			return nil
		}
		member, found := sorted_map_get(state, key)
		if !found {
			return nil
		}
		ref := value_ref_from_value(member)
		if _, null := ref.(Value_Ref_Null); null {
			return nil
		}
		return ref
	}

	compound := expr_as_compound(input)
	if compound == nil {
		return
	}
	overload := compound.overload
	#partial switch overload.role {
	case .Feature_Property:
		if !type_is(&overload.result, Type_Value) {
			return
		}
		key := literal_key(compound) or_return
		f, unavailable := feature(cx)
		if unavailable != nil {
			return nil, unavailable, true
		}
		if ref, found := geometry_tile_feature_value_ref(f, key); found {
			if _, null := ref.(Value_Ref_Null); !null {
				return ref, nil, true
			}
		}
		return nil, nil, true
	case .Feature_Id:
		f, unavailable := feature(cx)
		if unavailable != nil {
			return nil, unavailable, true
		}
		switch v in geometry_tile_feature_id(f, context.temp_allocator) {
		case Identifier_Null:
		case u64:
			return Value_Ref(v), nil, true
		case i64:
			return Value_Ref(v), nil, true
		case f64:
			return Value_Ref(v), nil, true
		case string:
			return Value_Ref(v), nil, true
		}
		return nil, nil, true
	case .Feature_State:
		key := literal_key(compound) or_return
		return state_value(cx.feature_state, key), nil, true
	case .Global_State:
		key := literal_key(compound) or_return
		return state_value(cx.global_state, key), nil, true
	}
	return
}

// Zero-allocation equality check between a borrowed feature value (from
// `read_feature`) and an expression `Expression_Value`.
@(private)
feature_value_eq :: proc(value: Maybe(Value_Ref), other: ^Expression_Value) -> bool {
	ref := value.? or_else Value_Ref_Null{}
	switch a in ref {
	case Value_Ref_Null:
		_, same := other^.(Expression_Value_Null)
		return same
	case bool:
		b, same := other^.(bool)
		return same && a == b
	case f64:
		b, same := other^.(f64)
		return same && a == b
	case i64:
		b, same := other^.(f64)
		return same && f64(a) == b
	case u64:
		b, same := other^.(f64)
		return same && f64(a) == b
	case string:
		b, same := other^.(string)
		return same && a == b
	case []Feature_Value:
		if _, same := other^.([dynamic]Expression_Value); same {
			converted := from_feature_value_ref(ref, context.temp_allocator)
			return expression_value_equal(&converted, other)
		}
	case ^Value_Object:
		if _, same := other^.(^Object_Type); same {
			converted := from_feature_value_ref(ref, context.temp_allocator)
			return expression_value_equal(&converted, other)
		}
	}
	return false
}

// The style spec's `typeof` name for a borrowed feature value without
// allocating for scalars: a constant, or an array's in temp memory.
@(private)
feature_value_type_name :: proc(value: Maybe(Value_Ref)) -> string {
	ref := value.? or_else Value_Ref_Null{}
	switch _ in ref {
	case Value_Ref_Null:
		return "null"
	case bool:
		return "boolean"
	case u64, i64, f64:
		return "number"
	case string:
		return "string"
	case ^Value_Object:
		return "object"
	case []Feature_Value:
		converted := from_feature_value_ref(ref, context.temp_allocator)
		type := type_of_(&converted, context.temp_allocator)
		return type_to_string(&type, context.temp_allocator)
	}
	return ""
}

// The style spec's `typeof` name for an `Expression_Value`, a constant for
// every non-array value; an array's lives in temp memory.
@(private)
value_type_name :: proc(value: ^Expression_Value) -> string {
	switch _ in value^ {
	case Expression_Value_Null:
		return "null"
	case f64:
		return "number"
	case bool:
		return "boolean"
	case string:
		return "string"
	case Color:
		return "color"
	case Number_Array:
		return "numberArray"
	case Color_Array:
		return "colorArray"
	case Padding:
		return "padding"
	case Projection_Definition:
		return "projectionDefinition"
	case Variable_Anchor_Offset_Collection:
		return "variableAnchorOffsetCollection"
	case ^Object_Type:
		return "object"
	case Locale_Collator:
		return "collator"
	case Formatted:
		return "formatted"
	case Expression_Image:
		return "resolvedImage"
	case [dynamic]Expression_Value:
		type := type_of_(value, context.temp_allocator)
		return type_to_string(&type, context.temp_allocator)
	}
	return ""
}

// Takes ownership of `id`. Returns memory from `allocator`; free it with
// `expression_value_destroy`.
@(private = "file")
identifier_to_expression_value :: proc(id: Identifier, allocator := context.allocator) -> Expression_Value {
	switch v in id {
	case Identifier_Null:
		return Expression_Value_Null{}
	case u64:
		return f64(v)
	case i64:
		return f64(v)
	case f64:
		return v
	case string:
		return v
	}
	return {}
}

@(private = "file")
feature_type_as_string :: proc(t: Feature_Type) -> string {
	switch t {
	case .Point:
		return "Point"
	case .Line_String:
		return "LineString"
	case .Polygon:
		return "Polygon"
	case .Unknown:
		return "Unknown"
	}
	return ""
}

// Numbers.

@(private = "file")
e :: proc(_: []Expr, _: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	return math.E, nil
}

@(private = "file")
pi :: proc(_: []Expr, _: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	return math.PI, nil
}

@(private = "file")
ln2 :: proc(_: []Expr, _: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	return math.LN2, nil
}

@(private = "file")
zoom :: proc(_: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	if z, ok := cx.zoom.?; ok {
		return z, nil
	}
	return 0, evaluation_error_make("The 'zoom' expression is unavailable in the current evaluation context.")
}

@(private = "file")
pitch :: proc(_: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	if camera, ok := cx.camera.?; ok {
		return camera.pitch, nil
	}
	return 0.0, nil
}

@(private = "file")
bearing :: proc(_: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	if camera, ok := cx.camera.?; ok {
		return camera.bearing, nil
	}
	return 0.0, nil
}

@(private = "file")
distance_from_camera :: proc(_: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	return cx.distance_from_camera.? or_else 1.0, nil
}

@(private = "file")
heatmap_density :: proc(_: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	if density, ok := cx.color_ramp_parameter.?; ok {
		return density, nil
	}
	return 0, evaluation_error_make(
		"The 'heatmap-density' expression is unavailable in the current evaluation context.",
	)
}

// For color-relief, elevation comes as the color ramp parameter; for 3D
// terrain, as the elevation. While parsing, 0 lets parsing succeed: the
// elevation dependency keeps the expression from folding into a constant.
@(private = "file")
elevation :: proc(_: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	if parameter, ok := cx.color_ramp_parameter.?; ok {
		return parameter, nil
	}
	return f64(cx.elevation.? or_else 0.0), nil
}

@(private = "file")
line_progress :: proc(_: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	if progress, ok := cx.color_ramp_parameter.?; ok {
		return progress, nil
	}
	return 0, evaluation_error_make("The 'line-progress' expression is unavailable in the current evaluation context.")
}

@(private = "file")
add_ :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	sum := f64(0.0)
	for &arg in args {
		sum += expr_eval_num(&arg, cx) or_return
	}
	return sum, nil
}

@(private = "file")
mul :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	product := f64(1.0)
	for &arg in args {
		product *= expr_eval_num(&arg, cx) or_return
	}
	return product, nil
}

@(private = "file")
min_ :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	result := math.INF_F64
	for &arg in args {
		result = fmin(expr_eval_num(&arg, cx) or_return, result)
	}
	return result, nil
}

@(private = "file")
max_ :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	result := math.NEG_INF_F64
	for &arg in args {
		result = fmax(expr_eval_num(&arg, cx) or_return, result)
	}
	return result, nil
}

@(private = "file")
sub :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	y := expr_eval_num(&args[1], cx) or_return
	return x - y, nil
}

@(private = "file")
neg :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return -x, nil
}

@(private = "file")
div :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	y := expr_eval_num(&args[1], cx) or_return
	return x / y, nil
}

// The remainder takes the dividend's sign, as JavaScript's `%` does. It is the
// C library's `fmod`: core:math's `mod` gives the same numbers, but a NaN of
// other bits, which an expression folded to it hashes by.
@(private = "file")
rem :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	y := expr_eval_num(&args[1], cx) or_return
	return support.fmod(x, y), nil
}

@(private = "file")
pow :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	y := expr_eval_num(&args[1], cx) or_return
	return math.pow(x, y), nil
}

// Functions of one number argument.

@(private = "file")
sqrt :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return math.sqrt(x), nil
}

@(private = "file")
log10 :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return support.log10(x), nil
}

@(private = "file")
ln :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return support.ln(x), nil
}

@(private = "file")
log2 :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return support.log2(x), nil
}

@(private = "file")
sin :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return math.sin(x), nil
}

@(private = "file")
cos :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return math.cos(x), nil
}

@(private = "file")
tan :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return support.tan(x), nil
}

@(private = "file")
asin :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return support.asin(x), nil
}

@(private = "file")
acos :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return support.acos(x), nil
}

@(private = "file")
atan :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return support.atan(x), nil
}

// Rounds half away from zero, as the style spec's `round` does.
@(private = "file")
round :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return support.round(x), nil
}

@(private = "file")
floor :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return support.floor(x), nil
}

@(private = "file")
ceil :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return support.ceil(x), nil
}

@(private = "file")
abs_ :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	x := expr_eval_num(&args[0], cx) or_return
	return abs(x), nil
}

// Booleans.

@(private = "file")
not :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: bool, err: Evaluation_Error) {
	x := expr_eval_bool(&args[0], cx) or_return
	return !x, nil
}

@(private = "file")
has :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: bool, err: Evaluation_Error) {
	key := expr_eval_str(&args[0], cx) or_return
	f := feature(cx) or_return
	_, found := geometry_tile_feature_value_ref(f, key)
	return found, nil
}

@(private = "file")
has_object :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: bool, err: Evaluation_Error) {
	key := expr_eval_str(&args[0], cx) or_return
	object := expr_evaluate_ref(&args[1], cx) or_return
	defer expr_evaluate_ref_destroy(&args[1], &object)
	members, ok := object.(^Object_Type)
	if !ok {
		expected := Type(Type_Object{})
		return false, evaluation_error_type_mismatch(&expected, &object)
	}
	return sorted_map_contains_key(members, key), nil
}

@(private = "file")
is_supported_script :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: bool, err: Evaluation_Error) {
	x := expr_eval_str(&args[0], cx) or_return
	if cx.font_faces.vtable == nil {
		return is_string_in_supported_script(x), nil
	}
	for chr in x {
		if !(char_in_supported_script(chr) || font_coverage_covers(&cx.font_faces, chr)) {
			return false, nil
		}
	}
	return true, nil
}

// Strings. Each returns a string borrowed from `args` or in temp memory.

@(private = "file")
typeof_ :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: string, err: Evaluation_Error) {
	if value, unavailable, read := read_feature(&args[0], cx); read {
		if unavailable != nil {
			return "", unavailable
		}
		return feature_value_type_name(value), nil
	}
	evaluated := expr_evaluate_ref(&args[0], cx) or_return
	defer expr_evaluate_ref_destroy(&args[0], &evaluated)
	return value_type_name(&evaluated), nil
}

@(private = "file")
geometry_type :: proc(_: []Expr, cx: ^Evaluation_Context) -> (value: string, err: Evaluation_Error) {
	f := feature(cx) or_return
	return feature_type_as_string(geometry_tile_feature_feature_type(f)), nil
}

@(private = "file")
upcase :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: string, err: Evaluation_Error) {
	x := expr_eval_str(&args[0], cx) or_return
	return support.string_to_uppercase(x, context.temp_allocator), nil
}

@(private = "file")
downcase :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: string, err: Evaluation_Error) {
	x := expr_eval_str(&args[0], cx) or_return
	return support.string_to_lowercase(x, context.temp_allocator), nil
}

// Writes `value` as `concat` joins it. At file scope, not nested in `concat`:
// the compiler's parallel code generation crashes at random on a nested proc
// that only a proc literal passed to a parametric proc calls.
@(private = "file")
push_feature_value :: proc(s: ^strings.Builder, value: Maybe(Value_Ref)) {
	ref := value.? or_else Value_Ref_Null{}
	switch v in ref {
	case Value_Ref_Null:
	case string:
		strings.write_string(s, v)
	case bool:
		strings.write_string(s, "true" if v else "false")
	case f64:
		strings.write_string(s, to_string_double(v, context.temp_allocator))
	case i64:
		strings.write_string(s, to_string_double(f64(v), context.temp_allocator))
	case u64:
		strings.write_string(s, to_string_double(f64(v), context.temp_allocator))
	case []Feature_Value, ^Value_Object:
		converted := from_feature_value_ref(ref, context.temp_allocator)
		strings.write_string(s, value_to_string(&converted, context.temp_allocator))
	}
}

@(private = "file")
concat :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: string, err: Evaluation_Error) {
	s := strings.builder_make(context.temp_allocator)
	string_type := Type(Type_String{})
	for &arg in args {
		if expr_has_type(&arg, &string_type) {
			strings.write_string(&s, expr_eval_str(&arg, cx) or_return)
			continue
		}
		if value, unavailable, read := read_feature(&arg, cx); read {
			if unavailable != nil {
				return "", unavailable
			}
			push_feature_value(&s, value)
			continue
		}
		evaluated := expr_evaluate_ref(&arg, cx) or_return
		defer expr_evaluate_ref_destroy(&arg, &evaluated)
		#partial switch part in evaluated {
		case Expression_Value_Null:
		case string:
			strings.write_string(&s, part)
		case bool:
			strings.write_string(&s, "true" if part else "false")
		case f64:
			strings.write_string(&s, to_string_double(part, context.temp_allocator))
		case:
			strings.write_string(&s, value_to_string(&evaluated, context.temp_allocator))
		}
	}
	return strings.to_string(s), nil
}

@(private = "file")
join :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: string, err: Evaluation_Error) {
	input := expr_evaluate_ref(&args[0], cx) or_return
	defer expr_evaluate_ref_destroy(&args[0], &input)
	expected := type_array(Type_String{}, context.temp_allocator)
	items, ok := &input.([dynamic]Expression_Value)
	if !ok {
		return "", evaluation_error_type_mismatch(&expected, &input)
	}
	parts := make([dynamic]string, 0, len(items), context.temp_allocator)
	for &item in items {
		part, is_string := expression_value_as_str(&item)
		if !is_string {
			return "", evaluation_error_type_mismatch(&expected, &input)
		}
		append(&parts, part)
	}
	separator := expr_eval_str(&args[1], cx) or_return
	return strings.join(parts[:], separator, context.temp_allocator), nil
}

@(private = "file")
resolved_locale :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: string, err: Evaluation_Error) {
	collator := expr_evaluate_ref(&args[0], cx) or_return
	defer expr_evaluate_ref_destroy(&args[0], &collator)
	collator_value, ok := &collator.(Locale_Collator)
	if !ok {
		expected := Type(Type_Collator{})
		return "", evaluation_error_type_mismatch(&expected, &collator)
	}
	return strings.clone(collator_value.collator.resolved_locale, context.temp_allocator), nil
}

// Colors.

@(private = "file")
rgba_ :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: Color, err: Evaluation_Error) {
	r := expr_eval_num(&args[0], cx) or_return
	g := expr_eval_num(&args[1], cx) or_return
	b := expr_eval_num(&args[2], cx) or_return
	a := expr_eval_num(&args[3], cx) or_return
	return rgba(r, g, b, a)
}

@(private = "file")
rgb :: proc(args: []Expr, cx: ^Evaluation_Context) -> (value: Color, err: Evaluation_Error) {
	r := expr_eval_num(&args[0], cx) or_return
	g := expr_eval_num(&args[1], cx) or_return
	b := expr_eval_num(&args[2], cx) or_return
	return rgba(r, g, b, 1.0)
}

// Other values. Each returns memory from `allocator`; free it with
// `expression_value_destroy`.

@(private = "file")
to_rgba_ :: proc(
	args: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	color := expr_eval_color(&args[0], cx) or_return
	components := color_to_array(color)
	array := make([dynamic]Expression_Value, 0, len(components), allocator)
	for v in components {
		append(&array, Expression_Value(v))
	}
	return array, nil
}

@(private = "file")
accumulated :: proc(
	_: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	if cx.accumulated == nil {
		return {}, evaluation_error_make("The 'accumulated' expression is unavailable in the current evaluation context.")
	}
	return from_feature_value(cx.accumulated, allocator), nil
}

@(private = "file")
get :: proc(
	args: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	key := expr_eval_str(&args[0], cx) or_return
	f := feature(cx) or_return
	if ref, found := geometry_tile_feature_value_ref(f, key); found {
		return from_feature_value_ref(ref, allocator), nil
	}
	return Expression_Value_Null{}, nil
}

@(private = "file")
get_object :: proc(
	args: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	key := expr_eval_str(&args[0], cx) or_return
	// A clone can share a refcounted block with its original, so an evaluated
	// object is from `allocator` too, not from temp memory.
	object := expr_literal_value(&args[1])
	evaluated: Expression_Value
	if object == nil {
		evaluated = expr_evaluate(&args[1], cx, allocator) or_return
		object = &evaluated
	}
	defer expression_value_destroy(&evaluated, allocator)
	members, ok := object.(^Object_Type)
	if !ok {
		expected := Type(Type_Object{})
		return {}, evaluation_error_type_mismatch(&expected, object)
	}
	if member, found := sorted_map_get(members, key); found {
		return expression_value_clone(member, allocator), nil
	}
	return Expression_Value_Null{}, nil
}

@(private = "file")
properties :: proc(
	_: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	f := feature(cx) or_return
	result := object_type_make(allocator)
	it := sorted_map_iter(geometry_tile_feature_properties(f))
	for k, v in sorted_map_iter_next(&it) {
		sorted_map_insert(&result, strings.clone(k, allocator), from_feature_value(v, allocator))
	}
	return expression_value_from_object(result, allocator), nil
}

@(private = "file")
id :: proc(
	_: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	f := feature(cx) or_return
	return identifier_to_expression_value(geometry_tile_feature_id(f, allocator), allocator), nil
}

@(private = "file")
split :: proc(
	args: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	input := expr_eval_str(&args[0], cx) or_return
	delimiter := expr_eval_str(&args[1], cx) or_return
	return split_str(input, delimiter, allocator), nil
}

@(private = "file")
feature_state :: proc(
	args: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	key := expr_eval_str(&args[0], cx) or_return
	if cx.feature_state != nil {
		if state, found := sorted_map_get(cx.feature_state, key); found {
			return from_feature_value(state, allocator), nil
		}
	}
	return Expression_Value_Null{}, nil
}

@(private = "file")
global_state :: proc(
	args: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	key := expr_eval_str(&args[0], cx) or_return
	if cx.global_state != nil {
		if state, found := sorted_map_get(cx.global_state, key); found {
			return from_feature_value(state, allocator), nil
		}
	}
	return Expression_Value_Null{}, nil
}

// `["error", message]` fails with its message.
@(private = "file")
error :: proc(
	args: []Expr,
	cx: ^Evaluation_Context,
	allocator: runtime.Allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	message := expr_eval_str(&args[0], cx) or_return
	return {}, evaluation_error_make(message)
}

// The parts of `input` between the occurrences of `delimiter`, or its
// characters when `delimiter` is empty, as strings. Returns memory from
// `allocator`.
@(private = "file")
split_str :: proc(input: string, delimiter: string, allocator := context.allocator) -> [dynamic]Expression_Value {
	result := make([dynamic]Expression_Value, allocator)
	if delimiter == "" {
		for _, i in input {
			_, size := utf8.decode_rune_in_string(input[i:])
			append(&result, strings.clone(input[i:i + size], allocator))
		}
		return result
	}
	start := 0
	for {
		offset := strings.index(input[start:], delimiter)
		if offset < 0 {
			append(&result, strings.clone(input[start:], allocator))
			break
		}
		position := start + offset
		append(&result, strings.clone(input[start:position], allocator))
		start = position + len(delimiter)
	}
	return result
}
