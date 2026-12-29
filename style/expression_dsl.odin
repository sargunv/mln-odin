package mln_style

// Used only with `FEATURE_DSL` or in a test build.
@(require) import "core:math" // feature: dsl
@(require) import "core:slice" // feature: dsl
@(require) import "mln:support" // feature: dsl

// Functions that build expressions for tests: they check little of what they
// build. The tests of other packages reach them with
// `-define:MLN_STYLE_DSL=true` (`FEATURE_DSL`).
//
// Each returns a tree in temp memory, which borrows the expressions and values it
// is given; `shared_expr_create` keeps one.

when ODIN_TEST || FEATURE_DSL {
	// The call of the built-in function `op` with `args`, for the calls this
	// module makes, which are always valid.
	@(private = "file")
	@(require_results)
	compound :: proc(op: string, args: ..Expr) -> Expr {
		functions := functions_with_builtins()
		defer support.arc_release(functions)
		ctx := parsing_context_make(functions, context.temp_allocator)
		defer parsing_context_destroy(&ctx)
		expr, ok := create_compound_expression(op, slice.clone(args, context.temp_allocator), &ctx)
		assert(ok, "the dsl builds only valid built-in calls")
		return expr
	}

	@(require_results)
	literal_str :: proc(value: string) -> Expr {
		return dsl_literal(value)
	}

	@(require_results)
	dsl_literal :: proc(value: Expression_Value) -> Expr {
		return expr_literal(value)
	}

	// `value`, and `def` after it when there is one.
	@(private = "file")
	@(require_results)
	value_and_default :: proc(value: Expr, def: Maybe(Expr)) -> []Expr {
		v := slice.clone_to_dynamic([]Expr{value}, context.temp_allocator)
		if default, ok := def.?; ok {
			append(&v, default)
		}
		return v[:]
	}

	@(require_results)
	assertion :: proc(ty: Type, value: Expr, def: Maybe(Expr)) -> Expr {
		return assertion_expr_make(ty, value_and_default(value, def))
	}

	@(require_results)
	dsl_number :: proc(value: Expr, def: Maybe(Expr)) -> Expr {
		return assertion(Type_Number{}, value, def)
	}

	@(require_results)
	string_ :: proc(value: Expr, def: Maybe(Expr)) -> Expr {
		return assertion(Type_String{}, value, def)
	}

	@(require_results)
	boolean :: proc(value: Expr, def: Maybe(Expr)) -> Expr {
		return assertion(Type_Boolean{}, value, def)
	}

	@(private = "file")
	@(require_results)
	coercion :: proc(ty: Type, value: Expr, def: Maybe(Expr)) -> Expr {
		return coercion_expr_make(ty, value_and_default(value, def))
	}

	@(require_results)
	to_color :: proc(value: Expr, def: Maybe(Expr)) -> Expr {
		return coercion(Type_Color{}, value, def)
	}

	@(require_results)
	to_variable_anchor_offset :: proc(value: Expr, def: Maybe(Expr)) -> Expr {
		return coercion(Type_Variable_Anchor_Offset_Collection{}, value, def)
	}

	@(require_results)
	dsl_to_string :: proc(value: Expr, def: Maybe(Expr)) -> Expr {
		return coercion(Type_String{}, value, def)
	}

	@(require_results)
	to_formatted :: proc(value: Expr, def: Maybe(Expr)) -> Expr {
		return coercion(Type_Formatted{}, value, def)
	}

	@(require_results)
	to_image :: proc(value: Expr, def: Maybe(Expr)) -> Expr {
		return coercion(Type_Image{}, value, def)
	}

	@(require_results)
	get_str :: proc(value: string) -> Expr {
		return dsl_get(literal_str(value))
	}

	@(require_results)
	dsl_get :: proc(property: Expr) -> Expr {
		return compound("get", property)
	}

	@(require_results)
	id :: proc() -> Expr {
		return compound("id")
	}

	@(require_results)
	zoom :: proc() -> Expr {
		return compound("zoom")
	}

	@(require_results)
	eq :: proc(lhs, rhs: Expr) -> Expr {
		return comparison_expr_make(.Eq, lhs, rhs, nil)
	}

	@(require_results)
	ne :: proc(lhs, rhs: Expr) -> Expr {
		return comparison_expr_make(.Ne, lhs, rhs, nil)
	}

	@(require_results)
	gt :: proc(lhs, rhs: Expr) -> Expr {
		return comparison_expr_make(.Gt, lhs, rhs, nil)
	}

	// A `step` expression of two outputs, or `ok = false` when the input isn't a
	// number.
	@(require_results)
	step :: proc(input: Expr, output0: Expr, input1: f64, output1: Expr) -> (expr: Expr, ok: bool) {
		input, output0 := input, output0
		number_type: Type = Type_Number{}
		if !expr_has_type(&input, &number_type) {
			return {}, false
		}
		ty := expr_ty(&output0, context.temp_allocator)
		stops := stops_make(context.temp_allocator)
		stops_insert_or_assign(&stops, math.NEG_INF_F64, output0)
		stops_insert_or_assign(&stops, input1, output1)
		return step_expr_make(ty, input, stops), true
	}

	LINEAR: Interpolator : Exponential_Interpolator{base = 1.0}

	// One stop of `dsl_interpolate`: an input and its output.
	@(private)
	Dsl_Interpolate_Stop_In :: struct {
		input:  f64,
		output: Expr,
	}

	// An `interpolate` expression, or `ok = false` when the input isn't a number,
	// there are no stops, or they can't be interpolated.
	@(require_results)
	dsl_interpolate :: proc(
		interpolator: Interpolator,
		input: Expr,
		stops_in: []Dsl_Interpolate_Stop_In,
	) -> (
		expr: Expr,
		ok: bool,
	) {
		input := input
		number_type: Type = Type_Number{}
		if !expr_has_type(&input, &number_type) || len(stops_in) == 0 {
			return {}, false
		}
		ty := expr_ty(&stops_in[0].output, context.temp_allocator)
		stops := stops_make(context.temp_allocator)
		for stop in stops_in {
			stops_insert_or_assign(&stops, stop.input, stop.output)
		}
		ctx := parsing_context_without_functions(context.temp_allocator)
		defer parsing_context_destroy(&ctx)
		return create_interpolate(ty, interpolator, .Rgb, input, stops, &ctx)
	}

	@(require_results)
	format_str :: proc(value: string) -> Expr {
		return expr_literal(formatted_from_plain(value, context.temp_allocator))
	}

	@(require_results)
	format :: proc(input: Expr) -> Expr {
		sections := slice.clone([]Format_Expression_Section{{content = input}}, context.temp_allocator)
		return format_expression_expr_make(sections)
	}

	@(require_results)
	image :: proc(expression: Expr) -> Expr {
		return image_expression_expr_make(expression)
	}
}
