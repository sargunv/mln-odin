package mln_style

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "mln:support"

// A `slice` index as JavaScript's `slice` resolves it against a length:
// truncated toward zero, counted from the end when negative, and clamped to
// `0..=len_`. NaN is 0.
@(private = "file")
@(require_results)
resolve_index :: proc(index: f64, len_: int) -> int {
	length := f64(len_)
	truncated := 0.0 if math.is_nan(index) else support.trunc(index)
	return support.saturating_cast(
		int,
		support.max_num(length + truncated, 0.0) if truncated < 0.0 else support.min_num(truncated, length),
	)
}

// `["slice", input, from, to?]`, of a string or an array.
// derive(Wire)
@(private)
Slice :: struct {
	input:      Expr,
	from_index: Expr,
	to_index:   Maybe(Expr),
}

@(private)
@(require_results)
slice_clone :: proc(self: ^Slice, allocator := context.allocator) -> Slice {
	return Slice {
		input = expr_clone(&self.input, allocator),
		from_index = expr_clone(&self.from_index, allocator),
		to_index = maybe_expr_clone(&self.to_index, allocator),
	}
}

@(private)
@(require_results)
slice_equal :: proc(a, b: ^Slice) -> bool {
	return(
		expr_equal(&a.input, &b.input) &&
		expr_equal(&a.from_index, &b.from_index) &&
		maybe_expr_equal(&a.to_index, &b.to_index) \
	)
}

// The items of `array` from `from` to `to` (nil: the end), resolved as
// `resolve_index` does. Returns memory from `allocator`; free it with
// `expression_value_destroy`.
@(private = "file")
@(require_results)
slice_evaluate_for_array_input :: proc(
	array: []Expression_Value,
	from: f64,
	to: Maybe(f64),
	allocator := context.allocator,
) -> Expression_Value {
	start := resolve_index(from, len(array))
	end := len(array)
	if to_index, ok := to.?; ok {
		end = resolve_index(to_index, len(array))
	}
	items := make([dynamic]Expression_Value, 0, max(end - start, 0), allocator)
	for i in start ..< end {
		append(&items, expression_value_clone(&array[i], allocator))
	}
	return items
}

// Slices by chars (Unicode scalar values). Returns memory from `allocator`;
// free it with `expression_value_destroy`.
@(private = "file")
@(require_results)
slice_evaluate_for_string_input :: proc(
	string_: string,
	from: f64,
	to: Maybe(f64),
	allocator := context.allocator,
) -> Expression_Value {
	length := utf8.rune_count_in_string(string_)
	start := resolve_index(from, length)
	end := length
	if to_index, ok := to.?; ok {
		end = resolve_index(to_index, length)
	}
	if start >= end {
		return ""
	}
	from_bytes := char_byte_offset(string_, start)
	to_bytes := char_byte_offset(string_, end)
	return strings.clone(string_[from_bytes:to_bytes], allocator)
}

// `["slice", input, from, to?]`. Errors go into `ctx`.
@(private)
slice_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value)) // The caller parses an array.

	length := convertible_array_length(value)
	if length != 3 && length != 4 {
		parsing_context_error(ctx, fmt.tprintf("Expected 2 or 3 arguments, but found %d instead.", length - 1))
		return {}, false
	}

	input_member := convertible_array_member(value, 1)
	input, input_ok := parsing_context_parse(ctx, &input_member, 1, nil, nil)
	from_index_member := convertible_array_member(value, 2)
	from_index, from_index_ok := parsing_context_parse(ctx, &from_index_member, 2, Type(Type_Number{}), nil)
	if !input_ok || !from_index_ok {
		return {}, false
	}

	input_type := expr_ty(&input, context.temp_allocator)
	if !(type_is_array(&input_type) || type_is(&input_type, Type_String) || type_is(&input_type, Type_Value)) {
		parsing_context_error(
			ctx,
			fmt.tprintf(
				"Expected first argument to be of type array or string, but found %s instead",
				type_to_string(&input_type, context.temp_allocator),
			),
		)
		return {}, false
	}

	to_index: Maybe(Expr)
	if length == 4 {
		to_index_member := convertible_array_member(value, 3)
		to_index = parsing_context_parse(ctx, &to_index_member, 3, Type(Type_Number{}), nil) or_return
	}

	return expr_make(
			new_clone(Slice{input = input, from_index = from_index, to_index = to_index}, context.temp_allocator),
		),
		true
}

// The slice of the input string or array. The value is from `allocator`
// (free it with `expression_value_destroy`); an error lives in temp memory.
@(private)
slice_evaluate :: proc(
	self: ^Slice,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	evaluated_input := expr_evaluate_ref(&self.input, params) or_return
	defer expr_evaluate_ref_destroy(&self.input, &evaluated_input)
	from := expr_eval_num(&self.from_index, params) or_return
	to: Maybe(f64)
	if to_index := maybe_expr_as_ref(&self.to_index); to_index != nil {
		to = expr_eval_num(to_index, params) or_return
	}

	#partial switch v in evaluated_input {
	case string:
		return slice_evaluate_for_string_input(v, from, to, allocator), nil
	case [dynamic]Expression_Value:
		return slice_evaluate_for_array_input(v[:], from, to, allocator), nil
	}
	input_type := type_of_(&evaluated_input, context.temp_allocator)
	return {}, evaluation_error_makef("Expected first argument to be of type array or string, but found %s instead.", type_to_string(&input_type, context.temp_allocator))
}

// The operand at `i`: the input, the start, then the end, nil when there is none.
@(private, require_results)
slice_operand :: proc(self: ^Slice, i: int) -> (operand: ^Expr, ok: bool) {
	return slice.get([]^Expr{&self.input, &self.from_index, maybe_expr_as_ref(&self.to_index)}, i)
}
