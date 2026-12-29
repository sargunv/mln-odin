package mln_style

import "core:fmt"
import "core:slice"
import "core:strings"

@(private = "file")
@(require_results)
is_comparable_type :: proc(t: ^Type) -> bool {
	#partial switch _ in t {
	case Type_Boolean, Type_String, Type_Number, Type_Null, Type_Value:
		return true
	}
	return false
}

@(private = "file")
@(require_results)
is_searchable_type :: proc(t: ^Type) -> bool {
	#partial switch _ in t {
	case Type_String, ^Array, Type_Null, Type_Value:
		return true
	}
	return false
}

// The error of a needle of type `found`, in temp memory.
@(private = "file")
@(require_results)
invalid_needle :: proc(found: string) -> Evaluation_Error {
	return evaluation_error_makef(
		"Expected first argument to be of type boolean, string, number or null, but found %s instead.",
		found,
	)
}

// The error of a haystack of type `found`, in temp memory.
@(private = "file")
@(require_results)
invalid_haystack :: proc(found: string) -> Evaluation_Error {
	return evaluation_error_makef(
		"Expected second argument to be of type array or string, but found %s instead.",
		found,
	)
}

// `["in", needle, haystack]`.
// derive(Wire)
@(private)
In :: struct {
	needle:   Expr,
	haystack: Expr,
}

@(private)
@(require_results)
in_clone :: proc(self: ^In, allocator := context.allocator) -> In {
	return In{needle = expr_clone(&self.needle, allocator), haystack = expr_clone(&self.haystack, allocator)}
}

@(private)
@(require_results)
in_equal :: proc(a, b: ^In) -> bool {
	return expr_equal(&a.needle, &b.needle) && expr_equal(&a.haystack, &b.haystack)
}

// `["in", needle, haystack]`: the needle must be comparable, the haystack
// searchable. Errors go into `ctx`.
@(private)
in_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value)) // The caller parses an array.

	length := convertible_array_length(value)
	if length != 3 {
		parsing_context_error(ctx, fmt.tprintf("Expected 2 arguments, but found %d instead.", length - 1))
		return {}, false
	}

	needle_member := convertible_array_member(value, 1)
	needle := parsing_context_parse(ctx, &needle_member, 1, Type(Type_Value{}), nil) or_return
	haystack_member := convertible_array_member(value, 2)
	haystack := parsing_context_parse(ctx, &haystack_member, 2, Type(Type_Value{}), nil) or_return

	needle_type := expr_ty(&needle, context.temp_allocator)
	haystack_type := expr_ty(&haystack, context.temp_allocator)

	if !is_comparable_type(&needle_type) {
		parsing_context_error(
			ctx,
			fmt.tprintf(
				"Expected first argument to be of type boolean, string, number or null, but found %s instead",
				type_to_string(&needle_type, context.temp_allocator),
			),
		)
		return {}, false
	}

	if !is_searchable_type(&haystack_type) {
		parsing_context_error(
			ctx,
			fmt.tprintf(
				"Expected second argument to be of type array or string, but found %s instead.",
				type_to_string(&haystack_type, context.temp_allocator),
			),
		)
		return {}, false
	}
	return expr_make(new_clone(In{needle = needle, haystack = haystack}, context.temp_allocator)), true
}

// Whether the haystack holds the needle. A null needle is found only in an
// array, and nothing is found in an empty string. An error lives in temp
// memory.
@(private)
in_eval_bool :: proc(self: ^In, params: ^Evaluation_Context) -> (result: bool, err: Evaluation_Error) {
	evaluated_haystack := expr_evaluate_ref(&self.haystack, params) or_return
	defer expr_evaluate_ref_destroy(&self.haystack, &evaluated_haystack)

	if needle, read_err, ok := read_feature(&self.needle, params); ok {
		if read_err != nil {
			return false, read_err
		}
		value := needle.? or_else Value_Ref_Null{}
		#partial switch _ in value {
		case []Feature_Value, ^Value_Object:
			return false, invalid_needle(feature_value_type_name(needle))
		}
		#partial switch &haystack in evaluated_haystack {
		case string:
			if len(haystack) == 0 {
				return false, nil
			}
			switch v in value {
			case string:
				return strings.contains(haystack, v), nil
			case bool:
				return strings.contains(haystack, "true" if v else "false"), nil
			case f64:
				return strings.contains(haystack, to_string_double(v, context.temp_allocator)), nil
			case i64:
				return strings.contains(haystack, to_string_double(f64(v), context.temp_allocator)), nil
			case u64:
				return strings.contains(haystack, to_string_double(f64(v), context.temp_allocator)), nil
			case Value_Ref_Null, []Feature_Value, ^Value_Object:
			}
			return false, nil
		case [dynamic]Expression_Value:
			for &item in haystack {
				if feature_value_eq(needle, &item) {
					return true, nil
				}
			}
			return false, nil
		case Expression_Value_Null:
			return false, nil
		}
		return false, invalid_haystack(value_type_name(&evaluated_haystack))
	}

	evaluated_needle := expr_evaluate_ref(&self.needle, params) or_return
	defer expr_evaluate_ref_destroy(&self.needle, &evaluated_needle)
	#partial switch _ in evaluated_needle {
	case bool, string, f64, Expression_Value_Null:
	case:
		return false, invalid_needle(value_type_name(&evaluated_needle))
	}

	// A null needle is found only in an array, and nothing is found in an
	// empty string.
	#partial switch &haystack in evaluated_haystack {
	case string:
		#partial switch needle in evaluated_needle {
		case Expression_Value_Null:
			return false, nil
		case string:
			return len(haystack) != 0 && strings.contains(haystack, needle), nil
		}
		needle_string := value_to_string(&evaluated_needle, context.temp_allocator)
		return len(haystack) != 0 && strings.contains(haystack, needle_string), nil
	case Expression_Value_Null:
		return false, nil
	case [dynamic]Expression_Value:
		for &item in haystack {
			if expression_value_equal(&item, &evaluated_needle) {
				return true, nil
			}
		}
		return false, nil
	}
	return false, invalid_haystack(value_type_name(&evaluated_haystack))
}

// The operand at `i`: the needle, then the haystack.
@(private, require_results)
in_operand :: proc(self: ^In, i: int) -> (operand: ^Expr, ok: bool) {
	return slice.get([]^Expr{&self.needle, &self.haystack}, i)
}
