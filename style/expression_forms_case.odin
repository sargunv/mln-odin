package mln_style

import "core:fmt"
import "core:slice"

// `["case", test, output, ..., otherwise]`.
// derive(Wire)
Case :: struct {
	ty:        Type,
	branches:  []Case_Branch,
	otherwise: Expr,
}

// A test and the output it selects.
// derive(Wire)
@(private)
Case_Branch :: struct {
	test:   Expr,
	output: Expr,
}

@(require_results)
case_clone :: proc(self: ^Case, allocator := context.allocator) -> Case {
	branches := make([]Case_Branch, len(self.branches), allocator)
	for &branch, i in self.branches {
		branches[i] = {expr_clone(&branch.test, allocator), expr_clone(&branch.output, allocator)}
	}
	return Case {
		ty = type_clone(&self.ty, allocator),
		branches = branches,
		otherwise = expr_clone(&self.otherwise, allocator),
	}
}

@(require_results)
case_equal :: proc(a, b: ^Case) -> bool {
	type_equal(&a.ty, &b.ty) or_return
	if len(a.branches) != len(b.branches) {
		return false
	}
	for &branch, i in a.branches {
		expr_equal(&branch.test, &b.branches[i].test) or_return
		expr_equal(&branch.output, &b.branches[i].output) or_return
	}
	return expr_equal(&a.otherwise, &b.otherwise)
}

// A `case` of `ty`, with `(test, output)` branches. The tree, in temp memory,
// borrows them all.
@(require_results)
case_expr_make :: proc(ty: Type, branches: []Case_Branch, otherwise: Expr) -> Expr {
	return expr_make(new_clone(Case{ty = ty, branches = branches, otherwise = otherwise}, context.temp_allocator))
}

// `["case", test, output, ..., otherwise]`. Errors go into `ctx`.
@(private)
case_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value)) // The caller parses an array.
	length := convertible_array_length(value)
	if length < 4 {
		parsing_context_error(ctx, fmt.tprintf("Expected at least 3 arguments, but found only %d.", length - 1))
		return {}, false
	}

	// Expect even-length array: ["case", 2 * (n pairs)..., otherwise]
	if length % 2 != 0 {
		parsing_context_error(ctx, "Expected an odd number of arguments")
		return {}, false
	}

	output_type: Maybe(Type) // In temp memory.
	if expected, expects := parsing_context_expected(ctx); expects && !type_is(&expected, Type_Value) {
		output_type = expected
	}

	branches := make([dynamic]Case_Branch, 0, (length - 2) / 2, context.temp_allocator)
	for i := 1; i + 1 < length; i += 2 {
		test_member := convertible_array_member(value, i)
		test := parsing_context_parse(ctx, &test_member, i, Type(Type_Boolean{}), nil) or_return
		output_member := convertible_array_member(value, i + 1)
		output := parsing_context_parse(ctx, &output_member, i + 1, output_type, nil) or_return

		if output_type == nil {
			output_type = expr_ty(&output, context.temp_allocator)
		}

		append(&branches, Case_Branch{test, output})
	}

	otherwise_member := convertible_array_member(value, length - 1)
	otherwise := parsing_context_parse(ctx, &otherwise_member, length - 1, output_type, nil) or_return
	ty := output_type.? or_else expr_ty(&otherwise, context.temp_allocator)

	return case_expr_make(ty, branches[:], otherwise), true
}

// The output of the first branch whose test passes, or the fallback's. A
// result that owns memory is from `allocator` (an `Expression_Value`: free
// it with `expression_value_destroy`); an error lives in temp memory.
@(private)
case_eval :: proc(
	$T: typeid,
	self: ^Case,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	result: T,
	err: Evaluation_Error,
) {
	selected := &self.otherwise
	for &branch in self.branches {
		if expr_eval_bool(&branch.test, params) or_return {
			selected = &branch.output
			break
		}
	}
	when T == Expression_Value {
		return output_eval(T, selected, params, allocator)
	} else {
		return output_eval(T, selected, params)
	}
}

// The operand at `i`: each branch's test and output, then the fallback.
@(private, require_results)
case_operand :: proc(self: ^Case, i: int) -> (operand: ^Expr, ok: bool) {
	if branch, found := slice.get_ptr(self.branches, i / 2); found {
		return &branch.test if i % 2 == 0 else &branch.output, true
	}
	return &self.otherwise, i == 2 * len(self.branches)
}
