package mln_style

import "core:fmt"
import "core:math"
import "core:slice"

// `["step", input, output, label, output, ...]`.
// derive(Wire)
Step :: struct {
	ty:    Type,
	input: Expr,
	stops: Stops,
}

@(require_results)
step_clone :: proc(s: ^Step, allocator := context.allocator) -> Step {
	return Step {
		ty = type_clone(&s.ty, allocator),
		input = expr_clone(&s.input, allocator),
		stops = stops_clone(&s.stops, allocator),
	}
}

@(require_results)
step_equal :: proc(a, b: ^Step) -> bool {
	return type_equal(&a.ty, &b.ty) && expr_equal(&a.input, &b.input) && stops_equal(&a.stops, &b.stops)
}

// A step over `input`, whose type is a number or an error.
//
// The tree, in temp memory, borrows them all.
@(require_results)
step_expr_make :: proc(ty: Type, input: Expr, stops: Stops) -> Expr {
	return expr_make(new_clone(Step{ty = ty, input = input, stops = stops}, context.temp_allocator))
}

@(require_results)
step_covering_stops :: proc(self: ^Step, lower: f64, upper: f64) -> Range(f64) {
	return covering_stops(&self.stops, lower, upper)
}

// Parses `["step", ...]`; `ok` is false once the errors are in `ctx`.
@(private)
step_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value))

	length := convertible_array_length(value)

	if length - 1 < 4 {
		parsing_context_error(ctx, fmt.tprintf("Expected at least 4 arguments, but found only %d.", length - 1))
		return {}, false
	}

	// [step, input, firstOutput_value, 2 * (n pairs)...]
	if (length - 1) % 2 != 0 {
		parsing_context_error(ctx, "Expected an even number of arguments.")
		return {}, false
	}

	input_member := convertible_array_member(value, 1)
	input := parsing_context_parse(ctx, &input_member, 1, Type(Type_Number{}), nil) or_return

	stops := stops_make(context.temp_allocator)
	output_type: Maybe(Type)
	if expected, expects := parsing_context_expected(ctx); expects && !type_is(&expected, Type_Value) {
		output_type = expected
	}

	previous := math.inf_f64(-1)

	// consume the first output value, which doesn't have a corresponding
	// input value, before proceeding into the "stops" loop below.
	first_output_member := convertible_array_member(value, 2)
	first_output := parsing_context_parse(ctx, &first_output_member, 2, output_type, nil) or_return
	if output_type == nil {
		output_type = expr_ty(&first_output, context.temp_allocator)
	}
	stops_emplace(&stops, math.inf_f64(-1), first_output)

	for i := 3; i + 1 < length; i += 2 {
		label_member := convertible_array_member(value, i)
		label, has_label := convertible_to_double(&label_member)
		if !has_label {
			parsing_context_error_at(
				ctx,
				`Input/output pairs for "step" expressions must be defined using literal numeric values (not computed expressions) for the input values.`,
				i,
			)
			return {}, false
		}

		if label <= previous {
			parsing_context_error_at(
				ctx,
				`Input/output pairs for "step" expressions must be arranged with input values in strictly ascending order.`,
				i,
			)
			return {}, false
		}
		previous = label

		output_member := convertible_array_member(value, i + 1)
		output := parsing_context_parse(ctx, &output_member, i + 1, output_type, nil) or_return
		if output_type == nil {
			output_type = expr_ty(&output, context.temp_allocator)
		}

		stops_emplace(&stops, label, output)
	}

	ty, has_output_type := output_type.?
	if !has_output_type {
		parsing_context_error(ctx, fmt.tprintf("Expected at least 4 arguments, but found only %d.", length - 1))
		return {}, false
	}

	return step_expr_make(ty, input, stops), true
}

// The output of the last stop at or below the input, evaluated as a `T` of the
// `output_eval` group.
@(private)
step_eval :: proc(
	self: ^Step,
	$T: typeid,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: T,
	err: Evaluation_Error,
) {
	x := expr_eval_num(&self.input, params) or_return
	if math.is_nan(x) {
		return {}, evaluation_error_make("Input is not a number.")
	}

	if len(self.stops.keys) == 0 {
		return {}, evaluation_error_make("No stops in step curve.")
	}

	it := stops_upper_bound(&self.stops, x)
	output := &self.stops.outputs[max(it - 1, 0)]
	when T == Expression_Value {
		return output_eval(T, output, params, allocator)
	} else {
		return output_eval(T, output, params)
	}
}

// The operand at `i`: the input, then each stop's output.
@(private, require_results)
step_operand :: proc(self: ^Step, i: int) -> (operand: ^Expr, ok: bool) {
	if i == 0 {
		return &self.input, true
	}
	return slice.get_ptr(self.stops.outputs[:], i - 1)
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
step_serialize :: proc(self: ^Step, allocator := context.allocator) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, allocator)
	append(&serialized, feature_value_from_string("step", allocator), expr_serialize(&self.input, allocator))
	it := stops_iter(&self.stops)
	i := 0
	for k, v in stops_iter_next(&it) {
		// The base output's label is -infinity, which isn't written.
		if i > 0 {
			append(&serialized, k)
		}
		append(&serialized, expr_serialize(v, allocator))
		i += 1
	}
	return serialized
}
