package mln_style

import "core:fmt"
import "core:strings"
import "mln:support"

// `["semiliteral", [...]]`: an array whose elements are expressions.
// derive(Wire)
@(private)
Semiliteral :: struct {
	elements: []Expr,
}

@(private)
@(require_results)
semiliteral_clone :: proc(self: ^Semiliteral, allocator := context.allocator) -> Semiliteral {
	return Semiliteral{elements = exprs_clone(self.elements, allocator)}
}

// An array of the elements' count, of their type when they share one.
// Returns memory from `allocator`; free it with `type_destroy`.
@(private)
@(require_results)
semiliteral_ty :: proc(self: ^Semiliteral, allocator := context.allocator) -> Type {
	item_type := Type(Type_Value{})
	if len(self.elements) > 0 {
		item_type = expr_ty(&self.elements[0], allocator)
	}
	homogeneous := true
	for &element in self.elements {
		element_type := expr_ty(&element, context.temp_allocator)
		if !type_equal(&element_type, &item_type) {
			homogeneous = false
			break
		}
	}
	if !homogeneous {
		type_destroy(&item_type, allocator)
		item_type = Type_Value{}
	}
	return type_from_array(Array{item_type = item_type, n = len(self.elements)}, allocator)
}

// `["semiliteral", [...]]`; a second argument that is not an array parses as a
// literal. Errors go into `ctx`.
@(private)
semiliteral_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	if convertible_array_length(value) != 2 {
		parsing_context_error(
			ctx,
			fmt.tprintf(
				"'semiliteral' expression requires exactly one argument, but found %d instead.",
				convertible_array_length(value) - 1,
			),
		)
		return {}, false
	}

	array := convertible_array_member(value, 1)
	if !convertible_is_array(&array) {
		return literal_parse(value, ctx)
	}

	length := convertible_array_length(&array)
	elements := make([dynamic]Expr, 0, length, context.temp_allocator)
	for i in 0 ..< length {
		member := convertible_array_member(&array, i)
		append(&elements, parsing_context_parse(ctx, &member, i, Type(Type_Value{}), nil) or_return)
	}

	return expr_make(new_clone(Semiliteral{elements = elements[:]}, context.temp_allocator)), true
}

// The array of the elements' values, or the first element's error. The
// value is from `allocator` (free it with `expression_value_destroy`); an
// error lives in temp memory.
@(private)
semiliteral_evaluate :: proc(
	self: ^Semiliteral,
	ctx: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	values := make([dynamic]Expression_Value, 0, len(self.elements), allocator)
	defer if err != nil {
		support.destroy_list(&values, expression_value_destroy, allocator)
	}
	for &element in self.elements {
		append(&values, expr_evaluate(&element, ctx, allocator) or_return)
	}
	return values, nil
}

// `["semiliteral", [<each element serialized>]]`. Returns memory from
// `allocator`; free it with `feature_value_destroy`.
@(private)
@(require_results)
semiliteral_serialize :: proc(self: ^Semiliteral, allocator := context.allocator) -> Feature_Value {
	values := make([dynamic]Feature_Value, 0, len(self.elements), allocator)
	for &element in self.elements {
		append(&values, expr_serialize(&element, allocator))
	}
	serialized := make([dynamic]Feature_Value, 0, 2, allocator)
	append(&serialized, strings.clone("semiliteral", allocator))
	append(&serialized, values)
	return serialized
}
