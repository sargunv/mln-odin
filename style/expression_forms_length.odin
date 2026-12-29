package mln_style

import "core:fmt"
import "core:unicode/utf8"

// `["length", input]`, which `expr_eval_num` evaluates with `evaluate`.

// `["length", input]` of a string or array input. Errors go into `ctx`.
@(private)
length_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	length := convertible_array_length(value)

	if length != 2 {
		parsing_context_error(ctx, fmt.tprintf("Expected one argument, but found %d instead.", length))
		return {}, false
	}

	member := convertible_array_member(value, 1)
	input := parsing_context_parse(ctx, &member, 1, nil, nil) or_return

	t := expr_ty(&input, context.temp_allocator)
	if !type_is_array(&t) && !type_is(&t, Type_String) && !type_is(&t, Type_Value) {
		parsing_context_error(
			ctx,
			fmt.tprintf(
				"Expected argument of type string or array, but found %s instead.",
				type_to_string(&t, context.temp_allocator),
			),
		)
		return {}, false
	}

	return expr_make(new_clone(input, context.temp_allocator)), true
}

// The length of `input`'s string (in chars) or array. An error lives in temp
// memory.
@(private)
evaluate :: proc(input: ^Expr, params: ^Evaluation_Context) -> (length: f64, err: Evaluation_Error) {
	value := expr_evaluate_ref(input, params) or_return
	defer expr_evaluate_ref_destroy(input, &value)
	#partial switch v in value {
	case string:
		return f64(utf8.rune_count_in_string(v)), nil
	case [dynamic]Expression_Value:
		return f64(len(v)), nil
	}
	value_type := type_of_(&value, context.temp_allocator)
	return 0, evaluation_error_makef(
		"Expected value to be of type string or array, but found %s instead.",
		type_to_string(&value_type, context.temp_allocator),
	)
}

// The byte offset of the char at `char_offset` in `s`, or `len(s)` when `s`
// has no char there.
@(private)
@(require_results)
char_byte_offset :: proc(s: string, char_offset: int) -> int {
	chars := 0
	for _, i in s {
		if chars == char_offset {
			return i
		}
		chars += 1
	}
	return len(s)
}
