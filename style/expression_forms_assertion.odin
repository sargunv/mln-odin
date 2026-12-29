package mln_style

import "core:fmt"
import "core:math"
import "core:slice"
import "mln:support"

// `["number", ...]` and the other type assertions: the first input whose value
// has the type, or an error.
// derive(Wire)
@(private)
Assertion :: struct {
	ty:     Type,
	inputs: []Expr,
	// Whether each input has the asserted type, so its typed evaluation
	// needs no check.
	typed:  []bool,
}

@(private, require_results)
assertion_clone :: proc(a: ^Assertion, allocator := context.allocator) -> Assertion {
	return Assertion {
		ty = type_clone(&a.ty, allocator),
		inputs = exprs_clone(a.inputs, allocator),
		typed = slice.clone(a.typed, allocator),
	}
}

@(private, require_results)
assertion_equal :: proc(a, b: ^Assertion) -> bool {
	return type_equal(&a.ty, &b.ty) && exprs_equal(a.inputs, b.inputs) && slice.equal(a.typed, b.typed)
}

// The type an assertion's name asserts; false: none.
@(private = "file")
assertion_type :: proc(name: string) -> (type: Type, ok: bool) {
	switch name {
	case "string":
		return Type_String{}, true
	case "number":
		return Type_Number{}, true
	case "boolean":
		return Type_Boolean{}, true
	case "object":
		return Type_Object{}, true
	}
	return {}, false
}

// The assertion expression. The tree, in temp memory, borrows `ty` and `inputs`.
@(private)
@(require_results)
assertion_expr_make :: proc(ty: Type, inputs: []Expr) -> Expr {
	assert(len(inputs) != 0, "Assertion without inputs")
	assertion := Assertion {
		ty     = ty,
		inputs = inputs,
		typed  = make([]bool, len(inputs), context.temp_allocator),
	}
	for &input, i in inputs {
		assertion.typed[i] = expr_has_type(&input, &assertion.ty)
	}
	return expr_make(new_clone(assertion, context.temp_allocator))
}

// `ok` is false once the errors are in `ctx`.
@(private)
assertion_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	length := convertible_array_length(value)

	if length < 2 {
		parsing_context_error(ctx, "Expected at least one argument.")
		return
	}

	first_input := 1

	name_member := convertible_array_member(value, 0)
	name, name_is_string := convertible_to_string(&name_member, context.temp_allocator)
	if !name_is_string {
		parsing_context_error(ctx, "Expected the assertion name to be a string.")
		return
	}
	ty: Type
	if name == "array" {
		item_type := Type(Type_Value{})
		if length > 2 {
			item_type_member := convertible_array_member(value, 1)
			// "" names no type.
			item_type_name, _ := convertible_to_string(&item_type_member, context.temp_allocator)
			asserted, known := assertion_type(item_type_name)
			if !known || type_is(&asserted, Type_Object) {
				parsing_context_error_at(
					ctx,
					`The item type argument of "array" must be one of string, number, boolean`,
					1,
				)
				return
			}
			item_type = asserted
			first_input += 1
		}

		n: Maybe(int)
		if length > 3 {
			m := convertible_array_member(value, 2)
			num, is_number := convertible_to_number(&m)
			if !convertible_is_undefined(&m) && (!is_number || num < 0.0 || num != math.floor(num)) {
				parsing_context_error_at(ctx, `The length argument to "array" must be a positive integer literal.`, 2)
				return
			}
			if is_number {
				n = support.saturating_cast(int, num)
			}
			first_input += 1
		}

		ty = type_from_array(Array{item_type = item_type, n = n}, context.temp_allocator)
	} else {
		asserted, known := assertion_type(name)
		if !known {
			parsing_context_error(ctx, fmt.tprintf("Unknown assertion type %s.", name))
			return
		}
		ty = asserted
	}

	inputs := make([dynamic]Expr, 0, length - first_input, context.temp_allocator)
	for i in first_input ..< length {
		member := convertible_array_member(value, i)
		append(&inputs, parsing_context_parse(ctx, &member, i, Type(Type_Value{}), nil) or_return)
	}

	return assertion_expr_make(ty, inputs[:]), true
}

// Returns memory from `allocator`; free it with `expression_value_destroy`.
@(private)
assertion_evaluate :: proc(
	self: ^Assertion,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	// The parser makes an assertion of at least one input.
	mismatch := Expression_Value(Expression_Value_Null{})
	defer expression_value_destroy(&mismatch, allocator)
	for &input in self.inputs {
		evaluated := expr_evaluate(&input, params, allocator) or_return
		ty := type_of_(&evaluated, context.temp_allocator)
		if check_subtype(&self.ty, &ty) == nil {
			return evaluated, nil
		}
		expression_value_destroy(&mismatch, allocator)
		mismatch = evaluated
	}
	return {}, evaluation_error_type_mismatch(&self.ty, &mismatch)
}

// The error in temp memory.
@(private = "file")
assertion_mismatch_type :: proc(self: ^Assertion, found: string) -> Evaluation_Error {
	return evaluation_error_makef(
		"Expected value to be of type %s, but found %s instead.",
		type_to_string(&self.ty, context.temp_allocator),
		found,
	)
}

// The typed evaluations: an input of the asserted type evaluates typed,
// and a feature accessor (`["get", k]`, `["id"]`, `["feature-state", k]`,
// `["global-state", k]`) is read without building a value first.
//
// `T` is `f64`, `bool` or `string`. A string borrows from `self` or is in temp
// memory.
@(private)
assertion_eval_typed :: proc(
	self: ^Assertion,
	$T: typeid,
	params: ^Evaluation_Context,
) -> (
	value: T,
	err: Evaluation_Error,
) {
	null := Expression_Value(Expression_Value_Null{})
	if len(self.inputs) == 0 {
		return {}, evaluation_error_type_mismatch(&self.ty, &null)
	}
	last_idx := len(self.inputs) - 1
	for &input, idx in self.inputs[:min(len(self.inputs), len(self.typed))] {
		if self.typed[idx] {
			return output_eval(T, &input, params)
		}
		is_last := idx == last_idx
		if feature_value, unavailable, read := read_feature(&input, params); read {
			if unavailable != nil {
				return {}, unavailable
			}
			if ref, ok := feature_value.?; ok {
				if typed, converts := output_from_feature(T, ref); converts {
					return typed, nil
				}
			}
			if is_last {
				return {}, assertion_mismatch_type(self, feature_value_type_name(feature_value))
			}
			continue
		}
		evaluated := expr_evaluate(&input, params, context.temp_allocator) or_return
		ty := type_of_(&evaluated, context.temp_allocator)
		if check_subtype(&self.ty, &ty) == nil {
			return output_from_value(T, evaluated, context.temp_allocator)
		}
		if is_last {
			err = evaluation_error_type_mismatch(&self.ty, &evaluated)
		}
		expression_value_destroy(&evaluated, context.temp_allocator)
		if is_last {
			return {}, err
		}
	}
	return {}, evaluation_error_type_mismatch(&self.ty, &null)
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
assertion_serialize :: proc(self: ^Assertion, allocator := context.allocator) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, allocator)
	append(&serialized, feature_value_from_string(assertion_operator(self), allocator))

	if array, ok := self.ty.(^Array); ok {
		#partial switch _ in array.item_type {
		case Type_String, Type_Number, Type_Boolean:
			append(&serialized, type_to_string(&array.item_type, allocator))
			if n, has_length := array.n.?; has_length {
				append(&serialized, u64(n))
			} else if len(self.inputs) > 1 {
				append(&serialized, Feature_Value_Null{})
			}
		}
	}

	for &input in self.inputs {
		append(&serialized, expr_serialize(&input, allocator))
	}

	return serialized
}

@(private)
assertion_operator :: proc(self: ^Assertion) -> string {
	#partial switch _ in self.ty {
	case ^Array:
		return "array"
	case Type_String:
		return "string"
	case Type_Number:
		return "number"
	case Type_Boolean:
		return "boolean"
	case Type_Object:
		return "object"
	case:
		assert(false, "assertion to a type that has none")
	}
	return ""
}
