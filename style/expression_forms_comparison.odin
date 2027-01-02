package mln_style

import "core:fmt"
import "core:slice"

@(private = "file")
is_comparable_type :: proc(op: Cmp_Op, t: ^Type) -> bool {
	#partial switch _ in t^ {
	case Type_String, Type_Number, Type_Value:
		return true
	case Type_Boolean, Type_Null:
		return op == .Eq || op == .Ne
	}
	return false
}

// A comparison operator.
// derive(Wire)
@(private)
Cmp_Op :: enum {
	Eq,
	Ne,
	Lt,
	Gt,
	Le,
	Ge,
}

@(private = "file")
cmp_op_parse :: proc(op: string) -> (cmp_op: Cmp_Op, ok: bool) {
	switch op {
	case "==":
		return .Eq, true
	case "!=":
		return .Ne, true
	case "<":
		return .Lt, true
	case ">":
		return .Gt, true
	case "<=":
		return .Le, true
	case ">=":
		return .Ge, true
	}
	return
}

@(private)
cmp_op_as_str :: proc(self: Cmp_Op) -> string {
	switch self {
	case .Eq:
		return "=="
	case .Ne:
		return "!="
	case .Lt:
		return "<"
	case .Gt:
		return ">"
	case .Le:
		return "<="
	case .Ge:
		return ">="
	}
	return ""
}

// Whether `ordering` satisfies the operator; nil (unordered, a NaN)
// satisfies only `.Ne`.
@(private = "file")
cmp_op_holds :: proc(self: Cmp_Op, ordering: Maybe(slice.Ordering)) -> bool {
	o, ordered := ordering.?
	if !ordered {
		return self == .Ne
	}
	switch self {
	case .Eq:
		return o == .Equal
	case .Ne:
		return o != .Equal
	case .Lt:
		return o == .Less
	case .Gt:
		return o == .Greater
	case .Le:
		return o != .Greater
	case .Ge:
		return o != .Less
	}
	return false
}

// The order of `a` and `b`; nil when either is NaN.
@(private = "file")
partial_cmp :: proc(a, b: f64) -> Maybe(slice.Ordering) {
	if a != a || b != b {
		return nil
	}
	return slice.cmp(a, b)
}

// How a comparison reads its operands, from their static types.
// derive(Wire)
@(private)
Operands :: enum {
	Numbers,
	Strings,
	Booleans,
	// Either side is a value of any type (or null): compared as values,
	// and ordered only if both turn out strings or both numbers.
	Values,
	// Strings compared with the collator operand.
	Collated,
}

// `["==", a, b]` and the other comparisons, with an optional collator.
// derive(Wire)
@(private)
Comparison :: struct {
	op:       Cmp_Op,
	operands: Operands,
	lhs:      Expr,
	rhs:      Expr,
	collator: Maybe(Expr),
}

@(private, require_results)
comparison_clone :: proc(c_: ^Comparison, allocator := context.allocator) -> Comparison {
	return Comparison {
		op = c_.op,
		operands = c_.operands,
		lhs = expr_clone(&c_.lhs, allocator),
		rhs = expr_clone(&c_.rhs, allocator),
		collator = maybe_expr_clone(&c_.collator, allocator),
	}
}

@(private, require_results)
comparison_equal :: proc(a, b: ^Comparison) -> bool {
	return(
		a.op == b.op &&
		a.operands == b.operands &&
		expr_equal(&a.lhs, &b.lhs) &&
		expr_equal(&a.rhs, &b.rhs) &&
		maybe_expr_equal(&a.collator, &b.collator) \
	)
}

// The comparison expression. The tree, in temp memory, borrows the operands.
@(private)
@(require_results)
comparison_expr_make :: proc(op: Cmp_Op, lhs, rhs: Expr, collator: Maybe(Expr)) -> Expr {
	comparison := Comparison {
		op       = op,
		lhs      = lhs,
		rhs      = rhs,
		collator = collator,
	}
	lhs_type := expr_ty(&comparison.lhs, context.temp_allocator)
	rhs_type := expr_ty(&comparison.rhs, context.temp_allocator)
	assert(is_comparable_type(op, &lhs_type) && is_comparable_type(op, &rhs_type))
	comparison.operands = .Values
	if collator != nil {
		comparison.operands = .Collated
	} else if type_equal(&lhs_type, &rhs_type) {
		#partial switch _ in lhs_type {
		case Type_Number:
			comparison.operands = .Numbers
		case Type_String:
			comparison.operands = .Strings
		case Type_Boolean:
			comparison.operands = .Booleans
		}
	}
	return expr_make(new_clone(comparison, context.temp_allocator))
}

// The operand and the literal of an equality between an expression
// and a literal, compared without a collator; both borrowed from `self`.
@(private)
comparison_as_equality :: proc(self: ^Comparison) -> (operand: ^Expr, literal: ^Expression_Value, ok: bool) {
	if self.op != .Eq || self.collator != nil {
		return
	}
	lhs, rhs := expr_literal_value(&self.lhs), expr_literal_value(&self.rhs)
	switch {
	case lhs == nil && rhs != nil:
		return &self.lhs, rhs, true
	case lhs != nil && rhs == nil:
		return &self.rhs, lhs, true
	}
	return
}

// The operand at `i`: the left one, the right one, then the collator, nil when there is none.
@(private, require_results)
comparison_operand :: proc(self: ^Comparison, i: int) -> (operand: ^Expr, ok: bool) {
	return slice.get([]^Expr{&self.lhs, &self.rhs, maybe_expr_as_ref(&self.collator)}, i)
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
comparison_serialize :: proc(self: ^Comparison, allocator := context.allocator) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, 0, 4, allocator)
	append(&serialized, feature_value_from_string(cmp_op_as_str(self.op), allocator))
	append(&serialized, expr_serialize(&self.lhs, allocator))
	append(&serialized, expr_serialize(&self.rhs, allocator))
	if collator := maybe_expr_as_ref(&self.collator); collator != nil {
		append(&serialized, expr_serialize(collator, allocator))
	}
	return serialized
}

@(private)
comparison_eval_bool :: proc(self: ^Comparison, params: ^Evaluation_Context) -> (value: bool, err: Evaluation_Error) {
	switch self.operands {
	case .Numbers:
		a := expr_eval_num(&self.lhs, params) or_return
		b := expr_eval_num(&self.rhs, params) or_return
		return cmp_op_holds(self.op, partial_cmp(a, b)), nil
	case .Strings:
		a := expr_eval_str(&self.lhs, params) or_return
		b := expr_eval_str(&self.rhs, params) or_return
		return cmp_op_holds(self.op, slice.cmp(a, b)), nil
	case .Booleans:
		a := expr_eval_bool(&self.lhs, params) or_return
		b := expr_eval_bool(&self.rhs, params) or_return
		return cmp_op_holds(self.op, slice.cmp(u8(a), u8(b))), nil
	case .Values:
		if equal, unavailable, read := comparison_feature_equality(self, params); read {
			return equal == (self.op == .Eq), unavailable
		}
		a := expr_evaluate_ref(&self.lhs, params) or_return
		defer expr_evaluate_ref_destroy(&self.lhs, &a)
		b := expr_evaluate_ref(&self.rhs, params) or_return
		defer expr_evaluate_ref_destroy(&self.rhs, &b)
		return comparison_compare_values(self, &a, &b)
	case .Collated:
		a := expr_evaluate_ref(&self.lhs, params) or_return
		defer expr_evaluate_ref_destroy(&self.lhs, &a)
		b := expr_evaluate_ref(&self.rhs, params) or_return
		defer expr_evaluate_ref_destroy(&self.rhs, &b)
		a_string, a_is_string := a.(string)
		b_string, b_is_string := b.(string)
		if !a_is_string || !b_is_string {
			// An equality between a value and a string that turns
			// out not to be strings compares them as values.
			return comparison_compare_values(self, &a, &b)
		}
		collator_expr := maybe_expr_as_ref(&self.collator)
		if collator_expr == nil {
			return cmp_op_holds(self.op, slice.cmp(a_string, b_string)), nil
		}
		// Without the feature nothing makes a collator.
		when FEATURE_LOCALE {
			collator := expr_evaluate_ref(collator_expr, params) or_return
			defer expr_evaluate_ref_destroy(collator_expr, &collator)
			collator_value, ok := &collator.(Locale_Collator)
			if !ok {
				expected := Type(Type_Collator{})
				return false, evaluation_error_type_mismatch(&expected, &collator)
			}
			return cmp_op_holds(self.op, platform_collator_compare(collator_value.collator, a_string, b_string)), nil
		}
	}
	return false, nil
}

// For `==` or `!=` between a feature's property or id and a literal: whether
// the two are equal, reading a string property without copying it. `ok` is
// false for another comparison.
@(private = "file")
comparison_feature_equality :: proc(
	self: ^Comparison,
	params: ^Evaluation_Context,
) -> (
	equal: bool,
	err: Evaluation_Error,
	ok: bool,
) {
	if self.op != .Eq && self.op != .Ne {
		return
	}
	lhs, rhs := expr_literal_value(&self.lhs), expr_literal_value(&self.rhs)
	input: ^Expr
	literal: ^Expression_Value
	switch {
	case lhs == nil && rhs != nil:
		input, literal = &self.lhs, rhs
	case lhs != nil && rhs == nil:
		input, literal = &self.rhs, lhs
	case:
		return
	}
	value: Maybe(Value_Ref)
	value, err, ok = read_feature(input, params)
	return ok && err == nil && feature_value_eq(value, literal), err, ok
}

@(private = "file")
comparison_compare_values :: proc(
	self: ^Comparison,
	a: ^Expression_Value,
	b: ^Expression_Value,
) -> (
	value: bool,
	err: Evaluation_Error,
) {
	#partial switch self.op {
	case .Eq:
		return expression_value_equal(a, b), nil
	case .Ne:
		return !expression_value_equal(a, b), nil
	}
	#partial switch x in a^ {
	case f64:
		if y, ok := b.(f64); ok {
			return cmp_op_holds(self.op, partial_cmp(x, y)), nil
		}
	case string:
		if y, ok := b.(string); ok {
			return cmp_op_holds(self.op, slice.cmp(x, y)), nil
		}
	}
	a_type := type_of_(a, context.temp_allocator)
	b_type := type_of_(b, context.temp_allocator)
	return false, evaluation_error_makef(
		`Expected arguments for "%s" to be (string, string) or (number, number), but found (%s, %s) instead.`,
		cmp_op_as_str(self.op),
		type_to_string(&a_type, context.temp_allocator),
		type_to_string(&b_type, context.temp_allocator),
	)
}

// The assertion that `input` has type `ty`. The tree borrows both.
@(private = "file", require_results)
assertion_of :: proc(ty: Type, input: Expr) -> Expr {
	return assertion_expr_make(ty, slice.clone([]Expr{input}, context.temp_allocator))
}

// `ok` is false once the errors are in `ctx`.
@(private)
parse_comparison :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	length := convertible_array_length(value)

	if length != 3 && length != 4 {
		parsing_context_error(ctx, "Expected two or three arguments.")
		return
	}

	op_member := convertible_array_member(value, 0)
	op_str, op_is_string := convertible_to_string(&op_member, context.temp_allocator)
	if !op_is_string {
		parsing_context_error(ctx, "Expected the comparison operator to be a string.")
		return
	}
	op, op_known := cmp_op_parse(op_str)
	if !op_known {
		parsing_context_error(ctx, fmt.tprintf("Unknown comparison operator \"%s\".", op_str))
		return
	}

	lhs_member := convertible_array_member(value, 1)
	lhs := parsing_context_parse(ctx, &lhs_member, 1, Type(Type_Value{}), nil) or_return
	lhs_type := expr_ty(&lhs, context.temp_allocator)
	if !is_comparable_type(op, &lhs_type) {
		parsing_context_error_at(
			ctx,
			fmt.tprintf(
				`"%s" comparisons are not supported for type '%s'.`,
				cmp_op_as_str(op),
				type_to_string(&lhs_type, context.temp_allocator),
			),
			1,
		)
		return
	}

	rhs_member := convertible_array_member(value, 2)
	rhs := parsing_context_parse(ctx, &rhs_member, 2, Type(Type_Value{}), nil) or_return
	rhs_type := expr_ty(&rhs, context.temp_allocator)
	if !is_comparable_type(op, &rhs_type) {
		parsing_context_error_at(
			ctx,
			fmt.tprintf(
				`"%s" comparisons are not supported for type '%s'.`,
				cmp_op_as_str(op),
				type_to_string(&rhs_type, context.temp_allocator),
			),
			2,
		)
		return
	}

	lhs_is_value, rhs_is_value := type_is(&lhs_type, Type_Value), type_is(&rhs_type, Type_Value)
	if !type_equal(&lhs_type, &rhs_type) && !lhs_is_value && !rhs_is_value {
		parsing_context_error(
			ctx,
			fmt.tprintf(
				"Cannot compare types '%s' and '%s'.",
				type_to_string(&lhs_type, context.temp_allocator),
				type_to_string(&rhs_type, context.temp_allocator),
			),
		)
		return
	}

	if op != .Eq && op != .Ne {
		// typing rules specific to less/greater than operators
		if lhs_is_value && !rhs_is_value {
			// (value, T)
			lhs = assertion_of(rhs_type, lhs)
		} else if !lhs_is_value && rhs_is_value {
			// (T, value)
			rhs = assertion_of(lhs_type, rhs)
		}
	}

	collator: Maybe(Expr)
	if length == 4 {
		if !type_is(&lhs_type, Type_String) && !type_is(&rhs_type, Type_String) && !lhs_is_value && !rhs_is_value {
			parsing_context_error(ctx, "Cannot use collator to compare non-string types.")
			return
		}
		collator_member := convertible_array_member(value, 3)
		collator = parsing_context_parse(ctx, &collator_member, 3, Type(Type_Collator{}), nil) or_return
	}

	return comparison_expr_make(op, lhs, rhs, collator), true
}
