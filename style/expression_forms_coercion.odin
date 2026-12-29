package mln_style

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import "mln:support"

// A conversion of a value to a coercion's type. The value is made in
// `allocator`; the error lives in temp memory.
@(private = "file")
Coerce_Function :: #type proc(
	v: ^Expression_Value,
	allocator: runtime.Allocator,
) -> (
	Expression_Value,
	Evaluation_Error,
)

@(private = "file")
to_boolean :: proc(v: ^Expression_Value) -> bool {
	#partial switch &x in v^ {
	case f64:
		return x != 0.0
	case string:
		return x != ""
	case bool:
		return x
	case Expression_Value_Null:
		return false
	case Expression_Image:
		return x.available
	}
	return true
}

@(private = "file")
feature_to_boolean :: proc(v: Maybe(Value_Ref)) -> bool {
	ref := v.? or_else Value_Ref_Null{}
	switch x in ref {
	case Value_Ref_Null:
		return false
	case bool:
		return x
	case f64:
		return x != 0.0
	case i64:
		return x != 0
	case u64:
		return x != 0
	case string:
		return x != ""
	case []Feature_Value, ^Value_Object:
		return true
	}
	return false
}

// A constant, or a string in temp memory.
@(private = "file")
feature_to_string :: proc(v: Maybe(Value_Ref)) -> string {
	ref := v.? or_else Value_Ref_Null{}
	switch x in ref {
	case Value_Ref_Null:
		return ""
	case bool:
		return "true" if x else "false"
	case string:
		return strings.clone(x, context.temp_allocator)
	case f64:
		return to_string_double(x, context.temp_allocator)
	case i64:
		return to_string_double(f64(x), context.temp_allocator)
	case u64:
		return to_string_double(f64(x), context.temp_allocator)
	case []Feature_Value, ^Value_Object:
		converted := from_feature_value_ref(ref, context.temp_allocator)
		return value_to_string(&converted, context.temp_allocator)
	}
	return ""
}

// A string as a number: what ECMAScript's `ToNumber` reads gives the same
// value, except `0x`, `0o` and `0b` literals above `max(u64)`, and the extras
// that `support.parse_f64` reads, such as `inf`, are accepted too. Anything
// else is NaN.
@(private)
string_to_number :: proc(s: string) -> f64 {
	is_trimmed :: proc(c_: rune) -> bool {
		return support.is_whitespace(c_) || c_ == '\ufeff'
	}
	digits := strings.trim_right_proc(strings.trim_left_proc(s, is_trimmed), is_trimmed)
	radix: int
	switch {
	case digits == "":
		return 0.0
	case strings.has_prefix(digits, "0x"), strings.has_prefix(digits, "0X"):
		radix = 16
	case strings.has_prefix(digits, "0o"), strings.has_prefix(digits, "0O"):
		radix = 8
	case strings.has_prefix(digits, "0b"), strings.has_prefix(digits, "0B"):
		radix = 2
	case:
		return support.parse_f64(digits) or_else math.nan_f64()
	}
	n, ok := support.parse_int_radix(u64, digits[2:], radix)
	return f64(n) if ok else math.nan_f64()
}

@(private = "file")
try_to_number :: proc(v: ^Expression_Value) -> (number: f64, ok: bool) {
	#partial switch x in v^ {
	case Expression_Value_Null:
		number = 0.0
	case bool:
		number = 1.0 if x else 0.0
	case f64:
		number = x
	case string:
		number = string_to_number(x)
	case:
		return 0, false
	}
	return number, !math.is_nan(number)
}

@(private = "file")
feature_to_number :: proc(v: Maybe(Value_Ref)) -> (number: f64, ok: bool) {
	ref := v.? or_else Value_Ref_Null{}
	switch x in ref {
	case Value_Ref_Null:
		number = 0.0
	case bool:
		number = 1.0 if x else 0.0
	case f64:
		number = x
	case i64:
		number = f64(x)
	case u64:
		number = f64(x)
	case string:
		number = string_to_number(x)
	case []Feature_Value, ^Value_Object:
		return 0, false
	}
	return number, !math.is_nan(number)
}

// The style spec's `to-number` of one value: null and booleans convert, and
// a value that gives NaN, or isn't a string, number, boolean or null, fails.
//
// The style spec defines `to-number` on a string as ECMAScript's `ToNumber`
// (<https://maplibre.org/maplibre-style-spec/expressions/#to-number>,
// <https://tc39.es/ecma262/#sec-tonumber-applied-to-the-string-type>). As a
// consumer of styles rather than a validator, this reads a superset of it.
// The error lives in temp memory.
@(private)
to_number :: proc(v: ^Expression_Value) -> (value: f64, err: Evaluation_Error) {
	if n, ok := try_to_number(v); ok {
		return n, nil
	}
	return 0, evaluation_error_makef("Could not convert %s to number.", stringify(v, context.temp_allocator))
}

// Whether `c_` can be a red, green or blue; NaN can't.
@(private = "file")
is_channel :: proc(c_: f64) -> bool {
	return 0.0 <= c_ && c_ <= 255.0
}

// Whether `a` can be an alpha; NaN can't.
@(private = "file")
is_alpha :: proc(a: f64) -> bool {
	return 0.0 <= a && a <= 1.0
}

// The red, green, blue and alpha of an array of three or four numbers; the
// alpha is 1 when it isn't given. Not ok for another array.
@(private = "file")
rgba_components :: proc(components: []Expression_Value) -> (c_: [4]f64, ok: bool) {
	if len(components) != 3 && len(components) != 4 {
		return
	}
	c_.a = 1.0
	for component, i in components {
		c_[i] = component.(f64) or_return
	}
	return c_, true
}

// The numbers of an array of numbers, as `f32`; not ok for another array.
// Returns memory from `allocator`.
@(private = "file")
numbers_of :: proc(components: []Expression_Value, allocator: runtime.Allocator) -> (numbers: [dynamic]f32, ok: bool) {
	converted := make([dynamic]f32, 0, len(components), allocator)
	defer if !ok {
		delete(converted)
	}
	for &component in components {
		append(&converted, f32(expression_value_as_number(&component) or_return))
	}
	return converted, true
}

@(private = "file")
try_rgba :: proc(r: f64, g: f64, b: f64, a: f64) -> (color: Color, ok: bool) {
	if is_channel(r) && is_channel(g) && is_channel(b) && is_alpha(a) {
		return color_from_straight({r / 255.0, g / 255.0, b / 255.0}, a), true
	}
	return {}, false
}

@(private = "file")
try_to_color :: proc(color_value: ^Expression_Value) -> (color: Color, ok: bool) {
	#partial switch x in color_value^ {
	case Color:
		return x, true
	case string:
		return color_parse(x)
	case [dynamic]Expression_Value:
		c := rgba_components(x[:]) or_return
		return try_rgba(c.r, c.g, c.b, c.a)
	}
	return {}, false
}

@(private = "file")
feature_to_color :: proc(v: Maybe(Value_Ref)) -> (color: Color, ok: bool) {
	#partial switch x in v.? or_return {
	case string:
		return color_parse(x)
	case []Feature_Value:
		if len(x) != 3 && len(x) != 4 {
			return {}, false
		}
		c := [4]f64{0.0, 0.0, 0.0, 1.0}
		for item, i in x {
			#partial switch n in item {
			case f64:
				c[i] = n
			case i64:
				c[i] = f64(n)
			case u64:
				c[i] = f64(n)
			case:
				return {}, false
			}
		}
		return try_rgba(c.r, c.g, c.b, c.a)
	}
	return {}, false
}

// The error lives in temp memory.
@(private = "file")
to_color :: proc(color_value: ^Expression_Value) -> (value: Color, err: Evaluation_Error) {
	#partial switch x in color_value^ {
	case Color:
		return x, nil
	case string:
		if color, ok := color_parse(x); ok {
			return color, nil
		}
		return {}, evaluation_error_makef("Could not parse color from value '%s'", x)
	case [dynamic]Expression_Value:
		if c, ok := rgba_components(x[:]); ok {
			return rgba(c.r, c.g, c.b, c.a)
		}
		return {}, evaluation_error_makef("Invalid rgba value %s: expected an array containing either three or four numeric values.", stringify(color_value, context.temp_allocator))
	}
	return {}, evaluation_error_makef("Could not parse color from value '%s'", stringify(color_value, context.temp_allocator))
}

// A padding from 1 to 4 values, in CSS order; false for any other count.
@(private = "file")
padding_from_span :: proc(values: []f32) -> (padding: Padding, ok: bool) {
	switch len(values) {
	case 1:
		all := values[0]
		return Padding{top = all, right = all, bottom = all, left = all}, true
	case 2:
		vertical, horizontal := values[0], values[1]
		return Padding{top = vertical, right = horizontal, bottom = vertical, left = horizontal}, true
	case 3:
		top, horizontal, bottom := values[0], values[1], values[2]
		return Padding{top = top, right = horizontal, bottom = bottom, left = horizontal}, true
	case 4:
		return Padding{top = values[0], right = values[1], bottom = values[2], left = values[3]}, true
	}
	return {}, false
}

@(private = "file")
to_projection_definition :: proc(
	value: ^Expression_Value,
	allocator: runtime.Allocator,
) -> (
	result: Expression_Value,
	err: Evaluation_Error,
) {
	#partial switch &x in value^ {
	case Projection_Definition:
		return projection_definition_clone(&x), nil
	case string:
		if is_interpolable_projection_name(x) {
			return projection_definition_make(x, allocator), nil
		}
	case [dynamic]Expression_Value:
		if len(x) != 3 {
			break
		}
		from, from_is_string := x[0].(string)
		to, to_is_string := x[1].(string)
		transition, is_number := x[2].(f64)
		if from_is_string &&
		   to_is_string &&
		   is_number &&
		   is_interpolable_projection_name(from) &&
		   is_interpolable_projection_name(to) {
			return projection_definition_between(from, to, transition, allocator), nil
		}
	}
	return {}, evaluation_error_makef("Could not parse projectionDefinition from value '%s'", stringify(value, context.temp_allocator))
}

// A string value itself, borrowed, or the value stringified in temp memory.
@(private = "file")
unquoted :: proc(value: ^Expression_Value) -> string {
	return value.(string) or_else stringify(value, context.temp_allocator)
}

@(private = "file")
to_number_array :: proc(
	value: ^Expression_Value,
	allocator: runtime.Allocator,
) -> (
	result: Expression_Value,
	err: Evaluation_Error,
) {
	#partial switch &x in value^ {
	case Number_Array:
		return number_array_clone(&x, allocator), nil
	case f64:
		numbers := make([dynamic]f32, 0, 1, allocator)
		append(&numbers, f32(x))
		return number_array_make(numbers), nil
	case [dynamic]Expression_Value:
		if numbers, ok := numbers_of(x[:], allocator); ok {
			return number_array_make(numbers), nil
		}
	}
	return {}, evaluation_error_makef("Could not parse numberArray from value '%s'", unquoted(value))
}

@(private = "file")
to_color_array :: proc(
	value: ^Expression_Value,
	allocator: runtime.Allocator,
) -> (
	result: Expression_Value,
	err: Evaluation_Error,
) {
	of_one :: proc(color: Color, allocator: runtime.Allocator) -> Color_Array {
		colors := make([dynamic]Color, 0, 1, allocator)
		append(&colors, color)
		return color_array_make(colors)
	}
	#partial switch &x in value^ {
	case Color_Array:
		return color_array_clone(&x, allocator), nil
	case Color:
		return of_one(x, allocator), nil
	case string:
		if color, ok := color_parse(x); ok {
			return of_one(color, allocator), nil
		}
	case [dynamic]Expression_Value:
		colors := make([dynamic]Color, 0, len(x), allocator)
		for item in x {
			#partial switch c in item {
			case Color:
				append(&colors, c)
			case string:
				if color, ok := color_parse(c); ok {
					append(&colors, color)
				}
			}
		}
		if len(colors) == len(x) {
			return color_array_make(colors), nil
		}
		delete(colors)
	}
	return {}, evaluation_error_makef("Could not parse colorArray from value '%s'", unquoted(value))
}

@(private = "file")
to_padding :: proc(
	padding_value: ^Expression_Value,
	allocator: runtime.Allocator,
) -> (
	result: Expression_Value,
	err: Evaluation_Error,
) {
	#partial switch &x in padding_value^ {
	case Padding:
		return x, nil
	case [dynamic]Expression_Value:
		if components_as_floats, ok := numbers_of(x[:], context.temp_allocator); ok {
			if padding, fits := padding_from_span(components_as_floats[:]); fits {
				return padding, nil
			}
		}
		return {}, evaluation_error_makef("Invalid padding value %s: expected an array containing from one to four numeric values.", stringify(padding_value, context.temp_allocator))
	case f64:
		v := f32(x)
		return Padding{top = v, right = v, bottom = v, left = v}, nil
	}
	return {}, evaluation_error_makef("Could not parse padding from value '%s'", stringify(padding_value, context.temp_allocator))
}

@(private = "file")
to_variable_anchor_offset :: proc(
	value: ^Expression_Value,
	allocator: runtime.Allocator,
) -> (
	result: Expression_Value,
	err: Evaluation_Error,
) {
	// A pair's anchor name and offset.
	pair_of :: proc(anchor, offset: ^Expression_Value) -> (name: string, xy: [2]f32, ok: bool) {
		name = anchor.(string) or_return
		components := offset.([dynamic]Expression_Value) or_return
		if len(components) != 2 {
			return
		}
		x := components[0].(f64) or_return
		y := components[1].(f64) or_return
		return name, {f32(x), f32(y)}, true
	}
	#partial switch &components in value^ {
	case Variable_Anchor_Offset_Collection:
		return variable_anchor_offset_collection_clone(&components, allocator), nil
	case [dynamic]Expression_Value:
		if len(components) % 2 != 0 {
			return {}, evaluation_error_makef("Invalid variableAnchorOffset value %s: expected an array containing an even number of values.", stringify(value, context.temp_allocator))
		}

		anchor_offsets := make([dynamic]Anchor_Offset_Pair, allocator)
		defer if err != nil {
			delete(anchor_offsets)
		}
		for i := 0; i < len(components); i += 2 {
			name, offset, ok := pair_of(&components[i], &components[i + 1])
			if !ok {
				return {}, evaluation_error_makef("Invalid variableAnchorOffset value %s: expected a string value as the first and an array with two elements as the second element of each pair.", stringify(value, context.temp_allocator))
			}

			anchor, unknown := style_enum_from_name(Symbol_Anchor_Type, name)
			if unknown != {} {
				return {}, evaluation_error_makef("Invalid variableAnchorOffsetCollection value %s: unknown anchor type '%s'", stringify(value, context.temp_allocator), name)
			}

			append(&anchor_offsets, Anchor_Offset_Pair{anchor_type = anchor, offset = offset})
		}

		return Variable_Anchor_Offset_Collection{anchor_offsets = anchor_offsets}, nil
	}
	return {}, evaluation_error_makef("Could not parse variableAnchorOffset from '%s'", stringify(value, context.temp_allocator))
}

@(private = "file")
coerce_function :: proc(t: ^Type) -> Coerce_Function {
	#partial switch _ in t^ {
	case Type_Boolean:
		return proc(v: ^Expression_Value, _: runtime.Allocator) -> (Expression_Value, Evaluation_Error) {
				return to_boolean(v), nil
			}
	case Type_Color:
		return proc(v: ^Expression_Value, _: runtime.Allocator) -> (Expression_Value, Evaluation_Error) {
				color, err := to_color(v)
				return color, err
			}
	case Type_Number_Array:
		return to_number_array
	case Type_Color_Array:
		return to_color_array
	case Type_Padding:
		return to_padding
	case Type_Projection_Definition:
		return to_projection_definition
	case Type_Variable_Anchor_Offset_Collection:
		return to_variable_anchor_offset
	case Type_Number:
		return proc(v: ^Expression_Value, _: runtime.Allocator) -> (Expression_Value, Evaluation_Error) {
				n, err := to_number(v)
				return n, err
			}
	case Type_Formatted:
		return proc(v: ^Expression_Value, allocator: runtime.Allocator) -> (Expression_Value, Evaluation_Error) {
				return formatted_from_plain(value_to_string(v, context.temp_allocator), allocator), nil
			}
	case Type_Image:
		return proc(v: ^Expression_Value, allocator: runtime.Allocator) -> (Expression_Value, Evaluation_Error) {
				return expression_image_make(value_to_string(v, context.temp_allocator), allocator), nil
			}
	case Type_String:
		return proc(v: ^Expression_Value, allocator: runtime.Allocator) -> (Expression_Value, Evaluation_Error) {
				return value_to_string(v, allocator), nil
			}
	case:
		assert(false, "no coercion to the type")
		return proc(v: ^Expression_Value, allocator: runtime.Allocator) -> (Expression_Value, Evaluation_Error) {
				return value_to_string(v, allocator), nil
			}
	}
}

// `["to-number", ...]` and the other coercions, explicit or inserted by the
// parser: the first input that converts, or the last one's error.
// derive(Wire)
@(private)
Coercion :: struct {
	ty:     Type,
	inputs: []Expr,
}

@(private, require_results)
coercion_clone :: proc(c_: ^Coercion, allocator := context.allocator) -> Coercion {
	return Coercion{ty = type_clone(&c_.ty, allocator), inputs = exprs_clone(c_.inputs, allocator)}
}

@(private, require_results)
coercion_equal :: proc(a, b: ^Coercion) -> bool {
	return type_equal(&a.ty, &b.ty) && exprs_equal(a.inputs, b.inputs)
}

// The coercion expression. The tree, in temp memory, borrows `ty` and `inputs`.
@(private)
@(require_results)
coercion_expr_make :: proc(ty: Type, inputs: []Expr) -> Expr {
	assert(len(inputs) != 0, "Coercion without inputs")
	// A coercion to an image adds no image dependency: only an `image`
	// expression reads the available images.
	return expr_make(new_clone(Coercion{ty = ty, inputs = inputs}, context.temp_allocator))
}

// `ok` is false once the errors are in `ctx`.
@(private)
coercion_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	length := convertible_array_length(value)

	if length < 2 {
		parsing_context_error(ctx, "Expected at least one argument.")
		return
	}

	op_member := convertible_array_member(value, 0)
	op, _ := convertible_to_string(&op_member, context.temp_allocator)
	ty: Type
	switch op {
	case "to-boolean":
		ty = Type_Boolean{}
	case "to-color":
		ty = Type_Color{}
	case "to-padding":
		ty = Type_Padding{}
	case "to-number":
		ty = Type_Number{}
	case "to-string":
		ty = Type_String{}
	case:
		parsing_context_error(ctx, fmt.tprintf("Unknown coercion %s.", op))
		return
	}

	#partial switch _ in ty {
	case Type_Boolean, Type_String, Type_Formatted, Type_Image:
		if length != 2 {
			parsing_context_error(ctx, "Expected one argument.")
			return
		}
	}

	// Special form for error-coalescing coercion expressions "to-number",
	// "to-color", "to-padding". Since these coercions can fail at
	// runtime, they accept multiple arguments, only evaluating one at a
	// time until one succeeds.
	inputs := make([dynamic]Expr, 0, length - 1, context.temp_allocator)
	for i in 1 ..< length {
		member := convertible_array_member(value, i)
		append(&inputs, parsing_context_parse(ctx, &member, i, Type(Type_Value{}), nil) or_return)
	}

	return coercion_expr_make(ty, inputs[:]), true
}

// Converts each input's value with `coerce` until one converts.
//
// The value is from `allocator`; free it with `expression_value_destroy`.
@(private = "file")
coercion_coerce :: proc(
	self: ^Coercion,
	params: ^Evaluation_Context,
	coerce: Coerce_Function,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	if len(self.inputs) == 0 {
		return {}, evaluation_error_make("Coercion without inputs")
	}
	// A converted value can share a refcounted block with the evaluated one (a
	// custom projection name's), so both are from `allocator`.
	last := len(self.inputs) - 1
	for &input in self.inputs[:last] {
		evaluated := expr_literal_value(&input)
		owned: Expression_Value
		if evaluated == nil {
			owned = expr_evaluate(&input, params, allocator) or_return
			evaluated = &owned
		}
		defer expression_value_destroy(&owned, allocator)
		if coerced, failed := coerce(evaluated, allocator); failed == nil {
			return coerced, nil
		}
	}
	if literal := expr_literal_value(&self.inputs[last]); literal != nil {
		return coerce(literal, allocator)
	}
	evaluated := expr_evaluate(&self.inputs[last], params, allocator) or_return
	defer expression_value_destroy(&evaluated, allocator)
	return coerce(&evaluated, allocator)
}

// Converts each input without formatting discarded errors on fallback
// inputs, reading feature/state properties directly when possible.
//
// `T` owns nothing (`f64`, `Color`).
@(private = "file")
coercion_coerce_fast :: proc(
	self: ^Coercion,
	$T: typeid,
	params: ^Evaluation_Context,
	$try_feature: proc(v: Maybe(Value_Ref)) -> (value: T, ok: bool),
	$try_value: proc(v: ^Expression_Value) -> (value: T, ok: bool),
	$coerce_last: proc(v: ^Expression_Value) -> (T, Evaluation_Error),
) -> (
	value: T,
	err: Evaluation_Error,
) {
	if len(self.inputs) == 0 {
		return {}, evaluation_error_make("Coercion without inputs")
	}
	last := len(self.inputs) - 1
	for &input in self.inputs[:last] {
		if value, unavailable, read := read_feature(&input, params); read {
			if unavailable != nil {
				return {}, unavailable
			}
			if coerced, ok := try_feature(value); ok {
				return coerced, nil
			}
			continue
		}
		evaluated := expr_evaluate_ref(&input, params) or_return
		defer expr_evaluate_ref_destroy(&input, &evaluated)
		if coerced, ok := try_value(&evaluated); ok {
			return coerced, nil
		}
	}
	if value, unavailable, read := read_feature(&self.inputs[last], params); read {
		if unavailable != nil {
			return {}, unavailable
		}
		if coerced, ok := try_feature(value); ok {
			return coerced, nil
		}
		converted := Expression_Value(Expression_Value_Null{})
		if ref, ok := value.?; ok {
			converted = from_feature_value_ref(ref, context.temp_allocator)
		}
		return coerce_last(&converted)
	}
	evaluated := expr_evaluate_ref(&self.inputs[last], params) or_return
	defer expr_evaluate_ref_destroy(&self.inputs[last], &evaluated)
	return coerce_last(&evaluated)
}

// The string borrows from the coercion or lives in temp memory.
@(private = "file")
coercion_eval_str_inner :: proc(
	self: ^Coercion,
	params: ^Evaluation_Context,
) -> (
	value: string,
	err: Evaluation_Error,
) {
	// The input of a string coercion that is already a string is
	// borrowed, not converted.
	if len(self.inputs) == 0 {
		return "", evaluation_error_make("Coercion without inputs")
	}
	input := &self.inputs[0]
	string_type := Type(Type_String{})
	if expr_has_type(input, &string_type) {
		return expr_eval_str(input, params)
	}
	if value, unavailable, read := read_feature(input, params); read {
		if unavailable != nil {
			return "", unavailable
		}
		return feature_to_string(value), nil
	}
	if literal := expr_literal_value(input); literal != nil {
		return value_to_string(literal, context.temp_allocator), nil
	}
	evaluated := expr_evaluate(input, params, context.temp_allocator) or_return
	if s, ok := evaluated.(string); ok {
		return s, nil
	}
	defer expression_value_destroy(&evaluated, context.temp_allocator)
	return value_to_string(&evaluated, context.temp_allocator), nil
}

// Returns memory from `allocator`; free it with `expression_value_destroy`.
@(private)
coercion_evaluate :: proc(
	self: ^Coercion,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	#partial switch _ in self.ty {
	case Type_Number:
		value = coercion_eval_num(self, params) or_return
	case Type_Boolean:
		value = coercion_eval_bool(self, params) or_return
	case Type_Color:
		value = coercion_eval_color(self, params) or_return
	case Type_String:
		s := coercion_eval_str_inner(self, params) or_return
		value = strings.clone(s, allocator)
	case Type_Formatted:
		s := coercion_eval_str_inner(self, params) or_return
		sections := make([dynamic]Formatted_Section, 0, 1, allocator)
		append(&sections, Formatted_Section{text = strings.clone(s, allocator)})
		value = Formatted {
			sections = sections,
		}
	case Type_Image:
		s := coercion_eval_str_inner(self, params) or_return
		value = expression_image_make(s, allocator)
	case:
		value = coercion_coerce(self, params, coerce_function(&self.ty), allocator) or_return
	}
	return value, nil
}

@(private)
coercion_eval_num :: proc(self: ^Coercion, params: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	assert(type_is(&self.ty, Type_Number))
	return coercion_coerce_fast(self, f64, params, feature_to_number, try_to_number, to_number)
}

@(private)
coercion_eval_bool :: proc(self: ^Coercion, params: ^Evaluation_Context) -> (value: bool, err: Evaluation_Error) {
	assert(type_is(&self.ty, Type_Boolean))
	if len(self.inputs) == 0 {
		return false, evaluation_error_make("Coercion without inputs")
	}
	input := &self.inputs[0]
	if value, unavailable, read := read_feature(input, params); read {
		if unavailable != nil {
			return false, unavailable
		}
		return feature_to_boolean(value), nil
	}
	evaluated := expr_evaluate_ref(input, params) or_return
	defer expr_evaluate_ref_destroy(input, &evaluated)
	return to_boolean(&evaluated), nil
}

// The string borrows from the coercion or lives in temp memory.
@(private)
coercion_eval_str :: proc(self: ^Coercion, params: ^Evaluation_Context) -> (value: string, err: Evaluation_Error) {
	assert(type_is(&self.ty, Type_String))
	return coercion_eval_str_inner(self, params)
}

@(private)
coercion_eval_color :: proc(self: ^Coercion, params: ^Evaluation_Context) -> (value: Color, err: Evaluation_Error) {
	assert(type_is(&self.ty, Type_Color))
	return coercion_coerce_fast(self, Color, params, feature_to_color, try_to_color, to_color)
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
coercion_serialize :: proc(self: ^Coercion, allocator := context.allocator) -> Feature_Value {
	#partial switch _ in self.ty {
	case Type_Formatted:
		// Since there's no explicit "to-formatted" coercion, the only
		// coercions should be created by string expressions that get
		// implicitly coerced to "formatted".
		serialized := make([dynamic]Feature_Value, 0, 3, allocator)
		append(&serialized, feature_value_from_string("format", allocator))
		append(&serialized, expr_serialize(&self.inputs[0], allocator))
		append(&serialized, feature_value_from_object(value_object_make(allocator), allocator))
		return serialized
	case Type_Image:
		// There is no "to-image" either, and `["image", input]` would
		// parse back to an image expression that asserts a string and
		// checks availability, where the coercion takes any value. The
		// parser makes the coercion implicitly where an image is expected
		// and the input is a string or a value, so the input alone parses
		// back to it. Later inputs never matter, since every value converts
		// to an image.
		return expr_serialize(&self.inputs[0], allocator)
	case Type_Projection_Definition, Type_Variable_Anchor_Offset_Collection, Type_Number_Array, Type_Color_Array:
		// There is no coercion operator to these types either. The parser
		// makes the coercion implicitly where one is expected and the
		// input is an array or a value (or a string, for a projection
		// definition), so the input alone parses back to it.
		if len(self.inputs) == 1 {
			return expr_serialize(&self.inputs[0], allocator)
		}
	}
	serialized := make([dynamic]Feature_Value, 0, 1 + len(self.inputs), allocator)
	append(&serialized, feature_value_from_string(coercion_operator(self), allocator))
	for &input in self.inputs {
		append(&serialized, expr_serialize(&input, allocator))
	}
	return serialized
}

@(private)
coercion_operator :: proc(self: ^Coercion) -> string {
	#partial switch _ in self.ty {
	case Type_Boolean:
		return "to-boolean"
	case Type_Color:
		return "to-color"
	case Type_Number_Array:
		return "to-number-array"
	case Type_Color_Array:
		return "to-color-array"
	case Type_Padding:
		return "to-padding"
	case Type_Projection_Definition:
		return "to-projection-definition"
	case Type_Number:
		return "to-number"
	case Type_String:
		return "to-string"
	case Type_Variable_Anchor_Offset_Collection:
		return "to-variableanchoroffset"
	case:
		assert(false, "coercion to a type that has no operator")
	}
	return ""
}

// The components joined for a message. Returns memory from `allocator`.
@(private = "file")
stringify_color :: proc(r: f64, g: f64, b: f64, a: f64, allocator := context.allocator) -> string {
	components := [4]string {
		to_string_double(r, context.temp_allocator),
		to_string_double(g, context.temp_allocator),
		to_string_double(b, context.temp_allocator),
		to_string_double(a, context.temp_allocator),
	}
	return strings.join(components[:], ", ", allocator)
}

// The error lives in temp memory.
@(private)
rgba :: proc(r: f64, g: f64, b: f64, a: f64) -> (value: Color, err: Evaluation_Error) {
	// NaN is in neither range.
	if !(is_channel(r) && is_channel(g) && is_channel(b)) {
		return {}, evaluation_error_makef("Invalid rgba value [%s]: 'r', 'g', and 'b' must be between 0 and 255.", stringify_color(r, g, b, a, context.temp_allocator))
	}
	if !is_alpha(a) {
		return {}, evaluation_error_makef("Invalid rgba value [%s]: 'a' must be between 0 and 1.", stringify_color(r, g, b, a, context.temp_allocator))
	}
	return color_from_straight({r / 255.0, g / 255.0, b / 255.0}, a), nil
}
