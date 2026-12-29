package mln_style


// `["coalesce", ...]`: the first operand that is not null.
// derive(Wire)
@(private)
Coalesce :: struct {
	ty:   Type,
	args: []Expr,
}

@(private)
@(require_results)
coalesce_clone :: proc(self: ^Coalesce, allocator := context.allocator) -> Coalesce {
	return Coalesce{ty = type_clone(&self.ty, allocator), args = exprs_clone(self.args, allocator)}
}

@(private)
@(require_results)
coalesce_equal :: proc(a, b: ^Coalesce) -> bool {
	return type_equal(&a.ty, &b.ty) && exprs_equal(a.args, b.args)
}

// A `coalesce` of `ty` over `args`. The tree, in temp memory, borrows both.
@(private)
@(require_results)
coalesce_expr_make :: proc(ty: Type, args: []Expr) -> Expr {
	return expr_make(new_clone(Coalesce{ty = ty, args = args}, context.temp_allocator))
}

// `["coalesce", ...]`, whose operands parse without type annotations; a
// coalesce whose operands would have needed one is a value. Errors go into
// `ctx`.
@(private)
coalesce_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value)) // The caller parses an array.
	length := convertible_array_length(value)
	if length < 2 {
		parsing_context_error(ctx, "Expected at least one argument.")
		return {}, false
	}

	output_type: Maybe(Type) // In temp memory.
	expected_type, expects := parsing_context_expected(ctx)
	if expects && !type_is(&expected_type, Type_Value) {
		output_type = expected_type
	}

	args := make([dynamic]Expr, 0, length - 1, context.temp_allocator)
	for i in 1 ..< length {
		member := convertible_array_member(value, i)
		parsed := parsing_context_parse(ctx, &member, i, output_type, .Omit) or_return
		if output_type == nil {
			output_type = expr_ty(&parsed, context.temp_allocator)
		}
		append(&args, parsed)
	}
	if output_type == nil {
		parsing_context_error(ctx, "Expected at least one argument.")
		return {}, false
	}

	// Above, we parse arguments without inferred type annotation so that
	// they don't produce a runtime error for `null` input, which would
	// preempt the desired null-coalescing behavior. Thus, if any of our
	// arguments would have needed an annotation, we need to wrap the
	// enclosing coalesce expression with it instead.
	needs_annotation := false
	if expects {
		for &arg in args {
			arg_type := expr_ty(&arg, context.temp_allocator)
			if check_subtype(&expected_type, &arg_type) != nil {
				needs_annotation = true
				break
			}
		}
	}

	ty := Type(Type_Value{})
	if !needs_annotation {
		// `output_type` is set: there is at least one argument.
		ty = output_type.? or_else Type(Type_Value{})
	}
	return coalesce_expr_make(ty, args[:]), true
}

// The first operand's value that is not null (or an error), else null; of an
// image coalesce, the first available image, else the first requested one.
// The value is from `allocator` (free it with `expression_value_destroy`);
// an error lives in temp memory.
@(private)
coalesce_evaluate :: proc(
	self: ^Coalesce,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	args_count := len(self.args)
	requested_image: Expression_Image // In temp memory.
	has_requested_image := false
	for &arg in self.args {
		args_count -= 1
		expression_value_destroy(&value, allocator)
		value, err = expr_evaluate(&arg, params, allocator)
		// We need to keep track of the first requested image in a
		// coalesce statement. If coalesce can't find a valid image, we
		// return the first requested image.
		if type_is(&self.ty, Type_Image) && err == nil {
			image, ok := from_expression_value(Expression_Image, &value, context.temp_allocator)
			if ok && !image.available {
				if !has_requested_image {
					requested_image = expression_image_make(image.image_id, context.temp_allocator)
					has_requested_image = true
				}
				if args_count == 0 {
					expression_value_destroy(&value, allocator)
					value = expression_image_clone(&requested_image, allocator)
				}
				continue
			}
		}

		if err != nil {
			break
		}
		if _, is_null := value.(Expression_Value_Null); !is_null {
			break
		}
	}
	return
}

// The typed evaluation, for a coalesce of type `ty`. An operand of that type
// is never null, so the first one decides; an operand that the parser left a
// value (it omits annotations here) is skipped while it is null. A result
// that owns memory is from `allocator` (an `Expression_Value`: free it with
// `expression_value_destroy`); an error lives in temp memory.
@(private)
coalesce_eval_typed :: proc(
	$T: typeid,
	self: ^Coalesce,
	params: ^Evaluation_Context,
	ty: ^Type,
	allocator := context.allocator,
) -> (
	result: T,
	err: Evaluation_Error,
) {
	assert(type_equal(&self.ty, ty)) // The caller passes the coalesce's type.
	for &arg in self.args {
		if expr_has_type(&arg, ty) {
			when T == Expression_Value {
				return output_eval(T, &arg, params, allocator)
			} else {
				return output_eval(T, &arg, params)
			}
		}
		if value, read_err, ok := read_feature(&arg, params); ok {
			if read_err != nil {
				return {}, read_err
			}
			v := value.? or_continue
			if typed, converts := output_from_feature(T, v); converts {
				return typed, nil
			}
			return output_from_value(T, from_feature_value_ref(v, allocator), allocator)
		}
		value := expr_evaluate(&arg, params, allocator) or_return
		if _, is_null := value.(Expression_Value_Null); !is_null {
			return output_from_value(T, value, allocator)
		}
	}
	return output_from_value(T, Expression_Value_Null{}, allocator)
}
