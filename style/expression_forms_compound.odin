package mln_style

// The compound expressions: calls of the functions (expression_functions.odin)
// that parsing resolves by name. A compound expression keeps the overload its
// arguments matched and evaluates through its evaluator.

import "core:fmt"
import "core:strings"
import mln_wire "mln:wire"

// A call of a function with typed arguments.
@(private)
Compound_Expression :: struct {
	overload: ^Overload, // Strong.
	args:     []Expr,
}

// The copy borrows the overload.
@(private, require_results)
compound_expression_clone :: proc(c_: ^Compound_Expression, allocator := context.allocator) -> Compound_Expression {
	return Compound_Expression{overload = c_.overload, args = exprs_clone(c_.args, allocator)}
}

// A compound expression crosses as its function's name, the overload's
// position among the name's and its arguments. Reading resolves the name
// against the functions in the reader's context, and fails when the
// arguments don't fit the overload's parameters.
// impl(Wire)
@(private)
compound_expression_write :: proc(self: ^Compound_Expression, w: ^mln_wire.Writer) {
	mln_wire.write_str(w, overload_name(self.overload))
	mln_wire.u8_write(&self.overload.index, w)
	mln_wire.write_varint(w, u64(len(self.args)))
	for &arg in self.args {
		expr_write(&arg, w)
	}
}

// The arguments are from `context.allocator`; the overload is borrowed from the
// functions.
// impl(Wire)
@(private)
compound_expression_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Compound_Expression {
	name := mln_wire.read_str(r) or_return
	index := mln_wire.u8_read(u8, r) or_return
	overload, unresolved := decoding_overload(r, name, index)
	if message, failed := unresolved.?; failed {
		mln_wire.reader_fail(r, message)
		return
	}
	len_ := mln_wire.reader_length(r) or_return
	args := make([]Expr, len_)
	for &arg in args {
		arg = expr_read(Expr, r) or_return
	}
	if check_args(&overload.params, args) != nil {
		mln_wire.reader_fail(r, "arguments that don't match their function's overload")
		return
	}
	return Compound_Expression{overload, args}, true
}

// Equal when they call the same overload of the same name with equal
// arguments, so that a decoded copy equals its original.
@(private, require_results)
compound_expression_equal :: proc(self: ^Compound_Expression, other: ^Compound_Expression) -> bool {
	return(
		self.overload.index == other.overload.index &&
		overload_name(self.overload) == overload_name(other.overload) &&
		exprs_equal(self.args, other.args) \
	)
}

// Why arguments don't fit an overload's parameters; nil: they fit.
@(private = "file")
Args_Mismatch :: union {
	Args_Mismatch_Count,
	Args_Mismatch_Types,
}

// A number of arguments other than the fixed parameters' number.
@(private = "file")
Args_Mismatch_Count :: struct {
	expected: int,
	found:    int,
}

// The arguments whose types aren't subtypes of their parameters', by
// position.
@(private = "file")
Args_Mismatch_Types :: distinct [dynamic]Args_Mismatch_Types_Entry

// An argument's position and why its type doesn't fit.
@(private = "file")
Args_Mismatch_Types_Entry :: struct {
	index:    int,
	mismatch: Type_Mismatch,
}

// The type of the parameter that takes the argument at `i`. Borrows `params`.
@(private = "file")
param_type :: proc(params: ^Params, i: int) -> ^Type {
	switch &p in params {
	case [dynamic]Type:
		return &p[i]
	case Params_Varargs:
		return &p.item_type
	}
	return nil
}

// Whether `args` fit `params`; the mismatch is in temp memory.
@(private = "file", require_results)
check_args :: proc(params: ^Params, args: []Expr) -> (err: Args_Mismatch) {
	if fixed, ok := params.([dynamic]Type); ok && len(fixed) != len(args) {
		return Args_Mismatch_Count{expected = len(fixed), found = len(args)}
	}
	mismatches := Args_Mismatch_Types(make([dynamic]Args_Mismatch_Types_Entry, context.temp_allocator))
	for &arg, i in args {
		ty := expr_ty(&arg, context.temp_allocator)
		if mismatch := check_subtype(param_type(params, i), &ty); mismatch != nil {
			append(&mismatches, Args_Mismatch_Types_Entry{i, mismatch})
		}
	}
	if len(mismatches) == 0 {
		return nil
	}
	return mismatches
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
compound_expression_serialize :: proc(self: ^Compound_Expression, allocator := context.allocator) -> Feature_Value {
	serialized := make([dynamic]Feature_Value, 0, 1 + len(self.args), allocator)
	append(&serialized, feature_value_from_string(overload_name(self.overload), allocator))
	for &arg in self.args {
		append(&serialized, expr_serialize(&arg, allocator))
	}
	return serialized
}

@(private)
compound_expression_eval_num :: proc(
	self: ^Compound_Expression,
	cx: ^Evaluation_Context,
) -> (
	value: f64,
	err: Evaluation_Error,
) {
	if f, ok := self.overload.eval.(Eval_Number); ok {
		return f(self.args, cx)
	}
	evaluated := compound_expression_evaluate(self, cx, context.temp_allocator) or_return
	return f64_from_value(type_of(value), evaluated, context.temp_allocator)
}

@(private)
compound_expression_eval_bool :: proc(
	self: ^Compound_Expression,
	cx: ^Evaluation_Context,
) -> (
	value: bool,
	err: Evaluation_Error,
) {
	if f, ok := self.overload.eval.(Eval_Boolean); ok {
		return f(self.args, cx)
	}
	evaluated := compound_expression_evaluate(self, cx, context.temp_allocator) or_return
	return bool_from_value(type_of(value), evaluated, context.temp_allocator)
}

// The string borrows from the expression or lives in temp memory.
@(private)
compound_expression_eval_str :: proc(
	self: ^Compound_Expression,
	cx: ^Evaluation_Context,
) -> (
	value: string,
	err: Evaluation_Error,
) {
	if f, ok := self.overload.eval.(Eval_String); ok {
		return f(self.args, cx)
	}
	evaluated := compound_expression_evaluate(self, cx, context.temp_allocator) or_return
	return string_from_value(type_of(value), evaluated, context.temp_allocator)
}

@(private)
compound_expression_eval_color :: proc(
	self: ^Compound_Expression,
	cx: ^Evaluation_Context,
) -> (
	value: Color,
	err: Evaluation_Error,
) {
	if f, ok := self.overload.eval.(Eval_Color); ok {
		return f(self.args, cx)
	}
	evaluated := compound_expression_evaluate(self, cx, context.temp_allocator) or_return
	return color_from_value(type_of(value), evaluated, context.temp_allocator)
}

// Returns memory from `allocator`; free it with `expression_value_destroy`.
@(private)
compound_expression_evaluate :: proc(
	self: ^Compound_Expression,
	cx: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	switch f in self.overload.eval {
	case Eval_Number:
		value = f(self.args, cx) or_return
	case Eval_Boolean:
		value = f(self.args, cx) or_return
	case Eval_String:
		s := f(self.args, cx) or_return
		value = strings.clone(s, allocator)
	case Eval_Color:
		value = f(self.args, cx) or_return
	case Eval_Value:
		value = f(self.args, cx, allocator) or_return
	case ^Dynamic_Evaluator:
		evaluated := dynamic_evaluator_evaluate(f, self.args, cx, allocator) or_return
		ty := type_of_(&evaluated, context.temp_allocator)
		if check_subtype(&self.overload.result, &ty) != nil {
			mismatch := evaluation_error_type_mismatch(&self.overload.result, &evaluated)
			expression_value_destroy(&evaluated, allocator)
			return {}, mismatch
		}
		value = evaluated
	}
	return value, nil
}

// The message for arguments that no overload takes, in temp memory.
@(private = "file")
expected_types_error :: proc(overloads: []^Overload, args: []Expr) -> string {
	write_types :: proc(b: ^strings.Builder, types: []Type) {
		for &t, i in types {
			if i > 0 {
				strings.write_string(b, ", ")
			}
			strings.write_string(b, type_to_string(&t, context.temp_allocator))
		}
	}

	// Only used if there are no overloads with matching number of args
	available := make([dynamic]string, context.temp_allocator)
	matching := make([dynamic]string, context.temp_allocator)
	for overload in overloads {
		types := strings.builder_make(context.temp_allocator)
		strings.write_byte(&types, '(')
		matches := true
		switch &params in overload.params {
		case Params_Varargs:
			strings.write_string(&types, type_to_string(&params.item_type, context.temp_allocator))
		case [dynamic]Type:
			write_types(&types, params[:])
			matches = len(params) == len(args)
		}
		strings.write_byte(&types, ')')
		append(&matching if matches else &available, strings.to_string(types))
	}

	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "Expected arguments of type ")
	signatures := available[:] if len(matching) == 0 else matching[:]
	for signature, i in signatures {
		if i > 0 {
			strings.write_string(&b, " | ")
		}
		strings.write_string(&b, signature)
	}
	strings.write_string(&b, ", but found (")
	for &arg, i in args {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		ty := expr_ty(&arg, context.temp_allocator)
		strings.write_string(&b, type_to_string(&ty, context.temp_allocator))
	}
	strings.write_string(&b, ") instead.")
	return strings.to_string(b)
}

// The call of the first of `overloads` that takes `args`. `ok` is false once the
// errors are in `ctx`. The tree, in temp memory, borrows the overload and `args`.
@(private = "file")
create_compound_expression_from :: proc(
	overloads: []^Overload,
	args: []Expr,
	ctx: ^Parsing_Context,
) -> (
	expr: Expr,
	ok: bool,
) {
	signature_context := parsing_context_detached(ctx)
	defer parsing_context_destroy(&signature_context)

	for overload in overloads {
		parsing_context_clear_errors(&signature_context)

		mismatch := check_args(&overload.params, args)
		if mismatch == nil {
			return expr_make(new_clone(Compound_Expression{overload, args}, context.temp_allocator)), true
		}
		switch &m in mismatch {
		case Args_Mismatch_Count:
			parsing_context_error(
				&signature_context,
				fmt.tprintf("Expected %d arguments, but found %d instead.", m.expected, m.found),
			)
		case Args_Mismatch_Types:
			for entry in m {
				message := strings.builder_make(context.temp_allocator)
				type_mismatch_format(&message, entry.mismatch)
				parsing_context_error_at(&signature_context, strings.to_string(message), entry.index + 1)
			}
		}
	}

	if len(overloads) == 1 {
		parsing_context_append_errors(ctx, &signature_context)
	} else {
		parsing_context_error(ctx, expected_types_error(overloads, args))
	}

	return {}, false
}

// `ok` is false once the errors are in `ctx`.
@(private)
parse_compound_expression :: proc(name: string, value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	assert(convertible_is_array(value) && convertible_array_length(value) > 0)

	function := functions_get(ctx.functions, name)
	if function == nil {
		parsing_context_error_at(
			ctx,
			fmt.tprintf(`Unknown expression "%s". If you wanted a literal array, use ["literal", [...]].`, name),
			0,
		)
		return
	}
	overloads := function.overloads

	length := convertible_array_length(value)

	// Per the style specification, the "global-state" property name must be
	// a string literal, not the result of a sub-expression.
	reads_global_state := false
	for overload in overloads {
		reads_global_state |= overload.role == .Global_State
	}
	if reads_global_state && length == 2 {
		property := convertible_array_member(value, 1)
		if _, is_string := convertible_to_string(&property, context.temp_allocator); !is_string {
			parsing_context_error_at(ctx, "Global state property must be a string literal.", 1)
			return
		}
	}

	// Each failed overload parses its arguments, so two overloads of one arity
	// would make parsing a nested chain of them exponential in its depth.
	overload_matched_arity := false
	for overload in overloads {
		if fixed, is_fixed := overload.params.([dynamic]Type); is_fixed && len(fixed) != length - 1 {
			continue
		}
		assert(!overload_matched_arity)
		overload_matched_arity = true

		// First parse all the args, potentially coercing to the types
		// expected by this overload.
		arg_parse_failed := false
		args := make([dynamic]Expr, 0, length - 1, context.temp_allocator)

		for i in 1 ..< length {
			expected := param_type(&overload.params, i - 1)^
			member := convertible_array_member(value, i)
			parsed, parsed_ok := parsing_context_parse(ctx, &member, i, expected, nil)
			if !parsed_ok {
				arg_parse_failed = true
				break
			}
			append(&args, parsed)
		}
		// When the args couldn't be coerced to this overload's expected
		// types, move on to the next one.
		if arg_parse_failed {
		} else if parsed, parsed_ok := create_compound_expression_from(overloads, args[:], ctx); parsed_ok {
			return parsed, true
		}
	}
	// The overload that takes this many arguments failed, and its errors say
	// why. Parsing the arguments again would double the work at every level.
	if overload_matched_arity {
		return
	}

	// No overload takes this many arguments. Parse the arguments without
	// expected types just for the error message
	args := make([dynamic]Expr, 0, length - 1, context.temp_allocator)

	for i in 1 ..< length {
		member := convertible_array_member(value, i)
		parsed := parsing_context_parse(ctx, &member, i, nil, nil) or_return
		append(&args, parsed)
	}

	parsing_context_error(ctx, expected_types_error(overloads, args[:]))

	return
}

// The call of the function `name` of `ctx`'s functions with `args`, through the
// first of its overloads whose parameters the arguments' types match. `ok` is
// false once the errors are in `ctx`. The tree, in temp memory, borrows `args`
// and what `ctx` holds.
create_compound_expression :: proc(name: string, args: []Expr, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	overloads: []^Overload
	if function := functions_get(ctx.functions, name); function != nil {
		overloads = function.overloads
	}
	return create_compound_expression_from(overloads, args, ctx)
}
