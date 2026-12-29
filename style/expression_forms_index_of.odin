package mln_style

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "mln:support"

// `["index-of", keyword, input, from_index?]`.
// derive(Wire)
@(private)
Index_Of :: struct {
	keyword:    Expr,
	input:      Expr,
	from_index: Maybe(Expr),
}

@(private)
@(require_results)
index_of_clone :: proc(self: ^Index_Of, allocator := context.allocator) -> Index_Of {
	return Index_Of {
		keyword = expr_clone(&self.keyword, allocator),
		input = expr_clone(&self.input, allocator),
		from_index = maybe_expr_clone(&self.from_index, allocator),
	}
}

@(private)
@(require_results)
index_of_equal :: proc(a, b: ^Index_Of) -> bool {
	return(
		expr_equal(&a.keyword, &b.keyword) &&
		expr_equal(&a.input, &b.input) &&
		maybe_expr_equal(&a.from_index, &b.from_index) \
	)
}

// The index of the first item of `array` from `from_index_value` on that
// equals `keyword_value`, or -1.
@(private = "file")
@(require_results)
index_of_evaluate_for_array_input :: proc(
	array: []Expression_Value,
	keyword_value: ^Expression_Value,
	from_index_value: int,
) -> f64 {
	for index in from_index_value ..< len(array) {
		if expression_value_equal(&array[index], keyword_value) {
			return f64(index)
		}
	}
	return -1.0
}

// The char index of the first occurrence of `keyword_value`'s text in
// `string_` from the char `from_index_value` on, or -1.
@(private = "file")
@(require_results)
index_of_evaluate_for_string_input :: proc(
	string_: string,
	keyword_value: ^Expression_Value,
	from_index_value: int,
) -> f64 {
	keyword_string: string
	#partial switch v in keyword_value {
	case string:
		keyword_string = v
	case bool:
		keyword_string = "true" if v else "false"
	case Expression_Value_Null:
		keyword_string = "null"
	case f64:
		keyword_string = to_string_double(v, context.temp_allocator)
	case:
		// Unreachable: `index_of_eval_num` checks the keyword's type.
		assert(false)
	}
	from_index_byte_offset := char_byte_offset(string_, from_index_value)
	found := strings.index(string_[from_index_byte_offset:], keyword_string)
	if found < 0 {
		return -1.0
	}
	byte_index := found + from_index_byte_offset
	return f64(utf8.rune_count_in_string(string_[:byte_index]))
}

// `["index-of", keyword, input, from_index?]`. Errors go into `ctx`.
@(private)
index_of_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value)) // The caller parses an array.

	length := convertible_array_length(value)
	if length != 3 && length != 4 {
		parsing_context_error(ctx, fmt.tprintf("Expected 2 or 3 arguments, but found %d instead.", length - 1))
		return {}, false
	}

	keyword_member := convertible_array_member(value, 1)
	keyword, keyword_ok := parsing_context_parse(ctx, &keyword_member, 1, nil, nil)
	input_member := convertible_array_member(value, 2)
	input, input_ok := parsing_context_parse(ctx, &input_member, 2, nil, nil)
	if !keyword_ok || !input_ok {
		return {}, false
	}

	keyword_type := expr_ty(&keyword, context.temp_allocator)
	#partial switch _ in keyword_type {
	case Type_Boolean, Type_String, Type_Number, Type_Null, Type_Value:
	case:
		parsing_context_error(
			ctx,
			fmt.tprintf(
				"Expected first argument to be of type boolean, string, number or null, but found %s instead",
				type_to_string(&keyword_type, context.temp_allocator),
			),
		)
		return {}, false
	}

	from_index: Maybe(Expr)
	if length == 4 {
		from_index_member := convertible_array_member(value, 3)
		from_index = parsing_context_parse(ctx, &from_index_member, 3, Type(Type_Number{}), nil) or_return
	}

	return expr_make(
			new_clone(Index_Of{keyword = keyword, input = input, from_index = from_index}, context.temp_allocator),
		),
		true
}

// The index of the keyword in the input string (in chars) or array, from the
// start index on, or -1. A NaN start index is 0. A negative one is 0 for a
// string, and counts back from the end of an array. An error lives in temp
// memory.
@(private)
index_of_eval_num :: proc(self: ^Index_Of, params: ^Evaluation_Context) -> (result: f64, err: Evaluation_Error) {
	evaluated_keyword, keyword_err := expr_evaluate_ref(&self.keyword, params)
	defer expr_evaluate_ref_destroy(&self.keyword, &evaluated_keyword)
	evaluated_input, input_err := expr_evaluate_ref(&self.input, params)
	defer expr_evaluate_ref_destroy(&self.input, &evaluated_input)
	if keyword_err != nil {
		return 0, keyword_err
	}
	if input_err != nil {
		return 0, input_err
	}

	#partial switch _ in evaluated_keyword {
	case f64, string, bool, Expression_Value_Null:
	case:
		keyword_type := type_of_(&evaluated_keyword, context.temp_allocator)
		return 0, evaluation_error_makef(
			"Expected first argument to be of type boolean, string, number or null, but found %s instead.",
			type_to_string(&keyword_type, context.temp_allocator),
		)
	}

	from_index: f64
	if from_index_expr := maybe_expr_as_ref(&self.from_index); from_index_expr != nil {
		from_index = math.trunc(expr_eval_num(from_index_expr, params) or_return)
	}

	// A NaN start index is 0. A negative one is 0 for a string, and counts
	// back from the end of an array.
	#partial switch s in evaluated_input {
	case string:
		start := support.saturating_cast(int, support.max_num(from_index, 0.0))
		return index_of_evaluate_for_string_input(s, &evaluated_keyword, start), nil
	case [dynamic]Expression_Value:
		if from_index < 0.0 {
			from_index = f64(len(s)) + from_index
		}
		start := support.saturating_cast(int, support.max_num(from_index, 0.0))
		return index_of_evaluate_for_array_input(s[:], &evaluated_keyword, start), nil
	}
	input_type := type_of_(&evaluated_input, context.temp_allocator)
	return 0, evaluation_error_makef(
		"Expected second argument to be of type array or string, but found %s instead.",
		type_to_string(&input_type, context.temp_allocator),
	)
}

// The operand at `i`: the keyword, the input, then the start index, nil when there is none.
@(private, require_results)
index_of_operand :: proc(self: ^Index_Of, i: int) -> (operand: ^Expr, ok: bool) {
	return slice.get([]^Expr{&self.keyword, &self.input, maybe_expr_as_ref(&self.from_index)}, i)
}
