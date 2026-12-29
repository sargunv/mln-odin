package mln_style

import "core:fmt"
import "core:math"
import "core:slice"
import "mln:support"

// `["at", index, array]`.
// derive(Wire)
@(private)
At :: struct {
	index: Expr,
	input: Expr,
}

@(private)
@(require_results)
at_clone :: proc(self: ^At, allocator := context.allocator) -> At {
	return At{index = expr_clone(&self.index, allocator), input = expr_clone(&self.input, allocator)}
}

@(private)
@(require_results)
at_equal :: proc(a, b: ^At) -> bool {
	return expr_equal(&a.index, &b.index) && expr_equal(&a.input, &b.input)
}

// `["at", index, array]`. Errors go into `ctx`.
@(private)
at_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value)) // The caller parses an array.
	length := convertible_array_length(value)
	if length != 3 {
		parsing_context_error(ctx, fmt.tprintf("Expected 2 arguments, but found %d instead.", length - 1))
		return {}, false
	}

	index_member := convertible_array_member(value, 1)
	index, index_ok := parsing_context_parse(ctx, &index_member, 1, Type(Type_Number{}), nil)
	input_type := type_array(parsing_context_expected(ctx) or_else Type(Type_Value{}), context.temp_allocator)
	input_member := convertible_array_member(value, 2)
	input, input_ok := parsing_context_parse(ctx, &input_member, 2, input_type, nil)

	if !index_ok || !input_ok {
		return {}, false
	}
	return expr_make(new_clone(At{index = index, input = input}, context.temp_allocator)), true
}

// The array's item type. Returns memory from `allocator`; free it with
// `type_destroy`.
@(private)
@(require_results)
at_ty :: proc(self: ^At, allocator := context.allocator) -> Type {
	input_type := expr_ty(&self.input, context.temp_allocator)
	array := type_as_array(&input_type)
	if array == nil {
		return Type_Value{}
	}
	return type_clone(&array.item_type, allocator)
}

// The operand at `i`: the index, then the input.
@(private, require_results)
at_operand :: proc(self: ^At, i: int) -> (operand: ^Expr, ok: bool) {
	return slice.get([]^Expr{&self.index, &self.input}, i)
}

// The input array's item at the index, which must be an integer in the
// array's bounds. The value is from `allocator` (free it with
// `expression_value_destroy`); an error lives in temp memory.
@(private)
at_evaluate :: proc(
	self: ^At,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	i, index_err := expr_eval_num(&self.index, params)
	evaluated_input, input_err := expr_evaluate_ref(&self.input, params)
	defer expr_evaluate_ref_destroy(&self.input, &evaluated_input)
	if index_err != nil {
		return {}, index_err
	}
	if input_err != nil {
		return {}, input_err
	}
	input_array, ok := evaluated_input.([dynamic]Expression_Value)
	if !ok {
		input_type := expr_ty(&self.input, context.temp_allocator)
		return {}, evaluation_error_type_mismatch(&input_type, &evaluated_input)
	}

	if i < 0.0 {
		return {}, evaluation_error_makef("Array index out of bounds: %s < 0.", to_string_double(i, context.temp_allocator))
	}

	if i >= f64(len(input_array)) {
		return {}, evaluation_error_makef("Array index out of bounds: %s > %s.", to_string_double(i, context.temp_allocator), to_string_double(f64(len(input_array)) - 1.0, context.temp_allocator))
	}
	if i != math.floor(i) {
		return {}, evaluation_error_makef("Array index must be an integer, but found %s instead.", to_string_double(i, context.temp_allocator))
	}
	return expression_value_clone(&input_array[support.saturating_cast(int, i)], allocator), nil
}
