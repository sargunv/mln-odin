package mln_style

import "core:fmt"
import "core:math"
import "core:slice"

// The type of an interpolation's outputs.
// derive(Wire)
@(private)
Interpolate_Output :: enum {
	Number,
	Color,
	Number_Array,
	Color_Array,
	Padding,
	Projection_Definition,
	Variable_Anchor_Offset_Collection,
	Array,
}

// Returns memory from `allocator`; free it with `type_destroy`.
@(private = "file")
interpolate_output_expression_type :: proc(self: Interpolate_Output, allocator := context.allocator) -> Type {
	switch self {
	case .Number:
		return Type_Number{}
	case .Color:
		return Type_Color{}
	case .Number_Array:
		return Type_Number_Array{}
	case .Color_Array:
		return Type_Color_Array{}
	case .Padding:
		return Type_Padding{}
	case .Projection_Definition:
		return Type_Projection_Definition{}
	case .Variable_Anchor_Offset_Collection:
		return Type_Variable_Anchor_Offset_Collection{}
	case .Array:
		return type_array(Type_Value{}, allocator)
	}
	return {}
}

@(private = "file")
interpolate_output_holds :: proc(self: Interpolate_Output, v: ^Expression_Value) -> bool {
	switch self {
	case .Number:
		_, same := v.(f64)
		return same
	case .Color:
		_, same := v.(Color)
		return same
	case .Number_Array:
		_, same := v.(Number_Array)
		return same
	case .Color_Array:
		_, same := v.(Color_Array)
		return same
	case .Padding:
		_, same := v.(Padding)
		return same
	case .Projection_Definition:
		_, same := v.(Projection_Definition)
		return same
	case .Variable_Anchor_Offset_Collection:
		_, same := v.(Variable_Anchor_Offset_Collection)
		return same
	case .Array:
		_, same := v.([dynamic]Expression_Value)
		return same
	}
	return false
}

@(private = "file")
interpolate_float :: proc(a: f32, b: f32, t: f64) -> f32 {
	return f32(f64(a) * (1.0 - t) + f64(b) * t)
}

// Linear interpolation from `a` to `b`.
@(private = "file")
interpolate_double :: proc(a: f64, b: f64, t: f64) -> f64 {
	return a * (1.0 - t) + b * t
}

// `["interpolate", interpolation, input, label, output, ...]` and its color
// space variants.
// derive(Wire)
Interpolate :: struct {
	ty:           Type,
	interpolator: Interpolator,
	color_space:  Color_Space,
	input:        Expr,
	stops:        Stops,
	output:       Interpolate_Output,
}

@(require_results)
interpolate_clone :: proc(s: ^Interpolate, allocator := context.allocator) -> Interpolate {
	return Interpolate {
		ty = type_clone(&s.ty, allocator),
		interpolator = s.interpolator,
		color_space = s.color_space,
		input = expr_clone(&s.input, allocator),
		stops = stops_clone(&s.stops, allocator),
		output = s.output,
	}
}

@(require_results)
interpolate_equal :: proc(a, b: ^Interpolate) -> bool {
	return(
		type_equal(&a.ty, &b.ty) &&
		a.interpolator == b.interpolator &&
		a.color_space == b.color_space &&
		expr_equal(&a.input, &b.input) &&
		stops_equal(&a.stops, &b.stops) &&
		a.output == b.output \
	)
}

// The stops an input falls between. Both cases borrow the interpolation's
// outputs.
@(private = "file")
Located :: union #no_nil {
	^Expr, // Borrowed: valid while the interpolation lives.
	Located_Between,
}

@(private = "file")
Located_Between :: struct {
	lower:  ^Expr, // Borrowed: valid while the interpolation lives.
	upper:  ^Expr, // Borrowed: valid while the interpolation lives.
	factor: f64,
}

@(require_results)
interpolate_stop_count :: proc(self: ^Interpolate) -> int {
	return len(self.stops.keys)
}

// Return the smallest range of stops that covers the interval
// [lower, upper].
@(require_results)
interpolate_covering_stops :: proc(self: ^Interpolate, lower: f64, upper: f64) -> Range(f64) {
	return covering_stops(&self.stops, lower, upper)
}

@(require_results)
interpolate_interpolation_factor :: proc(self: ^Interpolate, input_levels: Range(f64), input_value: f64) -> f64 {
	return interpolator_interpolation_factor(&self.interpolator, input_levels, input_value)
}

// The operator's name for the interpolation's color space: a constant.
@(private)
interpolate_operator :: proc(self: ^Interpolate) -> string {
	switch self.color_space {
	case .Lab:
		return "interpolate-lab"
	case .Hcl:
		return "interpolate-hcl"
	case .Oklch:
		return "interpolate-oklch"
	case .Oklab:
		return "interpolate-oklab"
	case .Rgb:
		return "interpolate"
	}
	return ""
}

// The operand at `i`: the input, then each stop's output.
@(private, require_results)
interpolate_operand :: proc(self: ^Interpolate, i: int) -> (operand: ^Expr, ok: bool) {
	if i == 0 {
		return &self.input, true
	}
	return slice.get_ptr(self.stops.outputs[:], i - 1)
}

// The stop outputs the input selects, and how far it is between them. The
// error lives in temp memory.
@(private = "file")
interpolate_locate :: proc(
	self: ^Interpolate,
	params: ^Evaluation_Context,
) -> (
	located: Located,
	err: Evaluation_Error,
) {
	x := expr_eval_num(&self.input, params) or_return
	if math.is_nan(x) {
		return {}, evaluation_error_make("Input is not a number.")
	}

	if len(self.stops.keys) == 0 {
		return {}, evaluation_error_make("No stops in exponential curve.")
	}

	it := stops_upper_bound(&self.stops, x)
	if it == len(self.stops.keys) {
		return &self.stops.outputs[len(self.stops.keys) - 1], nil
	}
	if it == 0 {
		return &self.stops.outputs[0], nil
	}
	t := interpolate_interpolation_factor(
		self,
		Range(f64){min = self.stops.keys[it - 1], max = self.stops.keys[it]},
		x,
	)
	lower, upper := &self.stops.outputs[it - 1], &self.stops.outputs[it]
	if t == 0.0 {
		return lower, nil
	}
	if t == 1.0 {
		return upper, nil
	}
	return Located_Between{lower, upper, t}, nil
}

@(private)
interpolate_eval_num :: proc(self: ^Interpolate, params: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	located := interpolate_locate(self, params) or_return
	switch at in located {
	case ^Expr:
		return expr_eval_num(at, params)
	case Located_Between:
		lower := expr_eval_num(at.lower, params) or_return
		upper := expr_eval_num(at.upper, params) or_return
		return interpolate_double(lower, upper, at.factor), nil
	}
	return 0, nil
}

@(private)
interpolate_eval_color :: proc(
	self: ^Interpolate,
	params: ^Evaluation_Context,
) -> (
	value: Color,
	err: Evaluation_Error,
) {
	located := interpolate_locate(self, params) or_return
	switch at in located {
	case ^Expr:
		return expr_eval_color(at, params)
	case Located_Between:
		lower := expr_eval_color(at.lower, params) or_return
		upper := expr_eval_color(at.upper, params) or_return
		return color_interpolate(lower, upper, at.factor, self.color_space), nil
	}
	return {}, nil
}

// The value is from `allocator` (free it with `expression_value_destroy`);
// an error lives in temp memory.
@(private)
interpolate_evaluate :: proc(
	self: ^Interpolate,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	located := interpolate_locate(self, params) or_return
	if output, ok := located.(^Expr); ok {
		return expr_evaluate(output, params, allocator)
	}
	between, _ := located.(Located_Between)
	lower := expr_evaluate(between.lower, params, allocator) or_return
	defer expression_value_destroy(&lower, allocator)
	upper := expr_evaluate(between.upper, params, allocator) or_return
	defer expression_value_destroy(&upper, allocator)

	if !interpolate_output_holds(self.output, &lower) {
		return {}, interpolate_unexpected_type(self.output, &lower)
	}

	if !interpolate_output_holds(self.output, &upper) {
		return {}, interpolate_unexpected_type(self.output, &upper)
	}
	return interpolate_interpolate_outputs(self, &lower, &upper, between.factor, allocator)
}

// The error of a stop's output whose type isn't the interpolation's, in temp
// memory.
@(private = "file")
interpolate_unexpected_type :: proc(output: Interpolate_Output, found: ^Expression_Value) -> Evaluation_Error {
	expected_type := interpolate_output_expression_type(output, context.temp_allocator)
	found_type := type_of_(found, context.temp_allocator)
	return evaluation_error_makef(
		"Expected value to be of type %s, but found %s instead.",
		type_to_string(&expected_type, context.temp_allocator),
		type_to_string(&found_type, context.temp_allocator),
	)
}

// The value between `lower` and `upper` at `t`, from `allocator` (free it
// with `expression_value_destroy`); an error lives in temp memory.
@(private = "file")
interpolate_interpolate_outputs :: proc(
	self: ^Interpolate,
	lower: ^Expression_Value,
	upper: ^Expression_Value,
	t: f64,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	#partial switch &a in lower {
	case f64:
		if b, ok := upper.(f64); ok {
			return interpolate_double(a, b, t), nil
		}
	case Color:
		if b, ok := upper.(Color); ok {
			return color_interpolate(a, b, t, self.color_space), nil
		}
	case Number_Array:
		if b, ok := &upper.(Number_Array); ok {
			v, message := number_array_interpolate_checked(&a, b, t, allocator)
			if text, failed := message.?; failed {
				return {}, evaluation_error_make(text)
			}
			return v, nil
		}
	case Color_Array:
		if b, ok := &upper.(Color_Array); ok {
			v, message := color_array_interpolate_in_space(&a, b, t, self.color_space, allocator)
			if text, failed := message.?; failed {
				return {}, evaluation_error_make(text)
			}
			return v, nil
		}
	case Padding:
		if b, ok := upper.(Padding); ok {
			return Padding {
					top = interpolate_float(a.top, b.top, t),
					right = interpolate_float(a.right, b.right, t),
					bottom = interpolate_float(a.bottom, b.bottom, t),
					left = interpolate_float(a.left, b.left, t),
				},
				nil
		}
	case Projection_Definition:
		if b, ok := upper.(Projection_Definition); ok {
			return projection_definition_interpolate(a, b, t), nil
		}
	case Variable_Anchor_Offset_Collection:
		if b, ok := &upper.(Variable_Anchor_Offset_Collection); ok {
			// The offsets are f32. Collections whose anchors differ fail
			// to evaluate.
			v, message := variable_anchor_offset_collection_interpolate(&a, b, t, allocator)
			if text, failed := message.?; failed {
				return {}, evaluation_error_make(text)
			}
			return v, nil
		}
	case [dynamic]Expression_Value:
		if b, ok := upper.([dynamic]Expression_Value); ok {
			assert(len(a) == len(b))
			result := make([dynamic]Expression_Value, 0, len(a), allocator)
			for i in 0 ..< min(len(a), len(b)) {
				ai, ai_ok := a[i].(f64)
				bi, bi_ok := b[i].(f64)
				if !ai_ok || !bi_ok {
					// The items are numbers, which own nothing.
					delete(result)
					number: Type = Type_Number{}
					return {}, evaluation_error_type_mismatch(&number, &b[i] if ai_ok else &a[i])
				}
				append(&result, interpolate_double(ai, bi, t))
			}
			return result, nil
		}
	}
	lower_type := type_of_(lower, context.temp_allocator)
	return {}, evaluation_error_type_mismatch(&lower_type, upper)
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
interpolate_serialize :: proc(self: ^Interpolate, allocator := context.allocator) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, allocator)
	append(&serialized, feature_value_from_string(interpolate_operator(self), allocator))

	interpolation := make([dynamic]Feature_Value, allocator)
	switch &i in self.interpolator {
	case Exponential_Interpolator:
		if i.base == 1.0 {
			append(&interpolation, feature_value_from_string("linear", allocator))
		} else {
			append(&interpolation, feature_value_from_string("exponential", allocator), i.base)
		}
	case Cubic_Bezier_Interpolator:
		append(&interpolation, feature_value_from_string("cubic-bezier", allocator))
		for point in i.control_points {
			append(&interpolation, point)
		}
	}
	append(&serialized, interpolation)
	append(&serialized, expr_serialize(&self.input, allocator))
	it := stops_iter(&self.stops)
	for k, v in stops_iter_next(&it) {
		append(&serialized, k)
		append(&serialized, expr_serialize(v, allocator))
	}
	return serialized
}

// Parses `["interpolate", ...]` and its color space variants; `ok` is false
// once the errors are in `ctx`.
@(private)
parse_interpolate :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value))

	length := convertible_array_length(value)

	if length < 2 {
		parsing_context_error(ctx, "Expected an interpolation type expression.")
		return {}, false
	}

	interp := convertible_array_member(value, 1)
	if !convertible_is_array(&interp) || convertible_array_length(&interp) == 0 {
		parsing_context_error(ctx, "Expected an interpolation type expression.")
		return {}, false
	}

	op_member := convertible_array_member(value, 0)
	// "" names no operator.
	op, _ := convertible_to_string(&op_member, context.temp_allocator)
	color_space: Color_Space
	switch op {
	case "interpolate-lab":
		color_space = .Lab
	case "interpolate-hcl":
		color_space = .Hcl
	case "interpolate-oklch":
		color_space = .Oklch
	case "interpolate-oklab":
		color_space = .Oklab
	case:
		color_space = .Rgb
	}

	interpolator: Interpolator

	interp_name_member := convertible_array_member(&interp, 0)
	// "" names no interpolation.
	interp_name, _ := convertible_to_string(&interp_name_member, context.temp_allocator)
	switch interp_name {
	case "linear":
		interpolator = Exponential_Interpolator {
			base = 1.0,
		}
	case "exponential":
		base: f64
		has_base: bool
		if convertible_array_length(&interp) >= 2 {
			base_member := convertible_array_member(&interp, 1)
			base, has_base = convertible_to_double(&base_member)
		}
		if !has_base {
			parsing_context_error_at2(ctx, "Exponential interpolation requires a numeric base.", 1, 1)
			return {}, false
		}
		interpolator = Exponential_Interpolator {
			base = base,
		}
	case "cubic-bezier":
		points: [4]f64
		in_unit := false
		if convertible_array_length(&interp) == 5 {
			in_unit = true
			for &point, i in points {
				member := convertible_array_member(&interp, i + 1)
				number, is_number := convertible_to_double(&member)
				in_unit &&= is_number && 0.0 <= number && number <= 1.0
				point = number
			}
		}
		if !in_unit {
			parsing_context_error_at(
				ctx,
				"Cubic bezier interpolation requires four numeric arguments with values between 0 and 1.",
				1,
			)
			return {}, false
		}
		interpolator = cubic_bezier_interpolator_make(points[0], points[1], points[2], points[3])
	case:
		parsing_context_error_at2(ctx, fmt.tprintf("Unknown interpolation type %s", interp_name), 1, 0)
		return {}, false
	}

	if length - 1 < 4 {
		parsing_context_error(ctx, fmt.tprintf("Expected at least 4 arguments, but found only %d.", length - 1))
		return {}, false
	}

	// [interpolation, interp_type, input, 2 * (n pairs)...]
	if (length - 1) % 2 != 0 {
		parsing_context_error(ctx, "Expected an even number of arguments.")
		return {}, false
	}

	input_member := convertible_array_member(value, 2)
	input := parsing_context_parse(ctx, &input_member, 2, Type(Type_Number{}), nil) or_return

	stops := stops_make(context.temp_allocator)
	output_type: Maybe(Type)
	expected, expects := parsing_context_expected(ctx)
	if expects {
		output_type = expected
	}
	if color_space != .Rgb {
		is_color_array := expects && type_is(&expected, Type_Color_Array)
		output_type = Type(Type_Color_Array{}) if is_color_array else Type(Type_Color{})
	} else if expects && type_is(&expected, Type_Value) {
		output_type = nil
	}

	previous := math.inf_f64(-1)

	for i := 3; i + 1 < length; i += 2 {
		label_member := convertible_array_member(value, i)
		label, has_label := convertible_to_double(&label_member)
		if !has_label {
			parsing_context_error_at(
				ctx,
				`Input/output pairs for "interpolate" expressions must be defined using literal numeric values (not computed expressions) for the input values.`,
				i,
			)
			return {}, false
		}

		if label <= previous {
			parsing_context_error_at(
				ctx,
				`Input/output pairs for "interpolate" expressions must be arranged with input values in strictly ascending order.`,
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

	return create_interpolate(ty, interpolator, color_space, input, stops, ctx)
}

// The interpolation of `ty` outputs. `ok` is false, with an error in `ctx`,
// when `ty` isn't interpolatable. The tree, in temp memory, borrows `ty`, `input`
// and `stops`.
@(private)
create_interpolate :: proc(
	ty: Type,
	interpolator: Interpolator,
	color_space: Color_Space,
	input: Expr,
	stops: Stops,
	ctx: ^Parsing_Context,
) -> (
	expr: Expr,
	ok: bool,
) {
	ty := ty
	assert(color_space == .Rgb || type_is(&ty, Type_Color) || type_is(&ty, Type_Color_Array))
	output: Interpolate_Output
	interpolatable := true
	#partial switch array_type in ty {
	case Type_Number:
		output = .Number
	case Type_Color:
		output = .Color
	case Type_Number_Array:
		output = .Number_Array
	case Type_Color_Array:
		output = .Color_Array
	case Type_Padding:
		output = .Padding
	case Type_Projection_Definition:
		output = .Projection_Definition
	case Type_Variable_Anchor_Offset_Collection:
		output = .Variable_Anchor_Offset_Collection
	case ^Array:
		interpolatable = type_is(&array_type.item_type, Type_Number) && array_type.n != nil
		output = .Array
	case:
		interpolatable = false
	}
	if !interpolatable {
		parsing_context_error(
			ctx,
			fmt.tprintf("Type %s is not interpolatable.", type_to_string(&ty, context.temp_allocator)),
		)
		return {}, false
	}
	return expr_make(
			new_clone(
				Interpolate {
					ty = ty,
					interpolator = interpolator,
					color_space = color_space,
					input = input,
					stops = stops,
					output = output,
				},
				context.temp_allocator,
			),
		),
		true
}
