package mln_style

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_wire "mln:wire"

// `["collator", options]`. Collators count as feature-dependent, so the
// parser never folds one into a literal; one whose options are literals is
// made on its first evaluation and kept.
// derive(Wire)
@(private)
Collator_Expression :: struct {
	case_sensitive:      Expr,
	diacritic_sensitive: Expr,
	locale:              Maybe(Expr),
	// The collator of literal options, once made. It crosses as whether the
	// options are literals.
	constant:            Maybe(Collator_Constant) `wire:"with=constant_cache"`,
}

// The result of the first evaluation, made once while evaluations on several
// threads may race for it.
@(private)
Collator_Constant :: struct {
	once:      sync.Once,
	result:    Evaluation_Result, // Owned, from `allocator`. Set once `once` has run.
	allocator: runtime.Allocator, // What the kept expression came from.
}

// The cache of the copy is empty.
@(private)
@(require_results)
collator_expression_clone :: proc(s: ^Collator_Expression, allocator := context.allocator) -> Collator_Expression {
	return {
		case_sensitive = expr_clone(&s.case_sensitive, allocator),
		diacritic_sensitive = expr_clone(&s.diacritic_sensitive, allocator),
		locale = maybe_expr_clone(&s.locale, allocator),
		constant = Collator_Constant{allocator = allocator} if s.constant != nil else nil,
	}
}

// Writes whether the cache exists, not its result.
@(private)
constant_cache_write :: proc(cache: ^Maybe(Collator_Constant), w: ^mln_wire.Writer) {
	cached := cache^ != nil
	mln_wire.bool_write(&cached, w)
}

// An empty cache when the options are literals, else none.
@(private)
constant_cache_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Maybe(Collator_Constant) {
	cached := mln_wire.bool_read(bool, r) or_return
	if !cached {
		return nil, true
	}
	return Collator_Constant{allocator = context.allocator}, true
}

// Compares the options, not the cached collator.
@(private)
@(require_results)
collator_expression_equal :: proc(a, b: ^Collator_Expression) -> bool {
	return(
		expr_equal(&a.case_sensitive, &b.case_sensitive) &&
		expr_equal(&a.diacritic_sensitive, &b.diacritic_sensitive) &&
		maybe_expr_equal(&a.locale, &b.locale) \
	)
}

// Parses `["collator", options]`; `ok` is false once the errors are in `ctx`.
@(private)
collator_expression_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	if convertible_array_length(value) != 2 {
		parsing_context_error(ctx, "Expected one argument.")
		return {}, false
	}

	options := convertible_array_member(value, 1)
	if !convertible_is_object(&options) {
		parsing_context_error(ctx, "Collator options argument must be an object.")
		return {}, false
	}

	form: Collator_Expression
	if option, given := convertible_object_member(&options, "case-sensitive"); given {
		form.case_sensitive = parsing_context_parse(ctx, &option, 1, Type(Type_Boolean{}), nil) or_return
	} else {
		form.case_sensitive = expr_literal(false)
	}

	if option, given := convertible_object_member(&options, "diacritic-sensitive"); given {
		form.diacritic_sensitive = parsing_context_parse(ctx, &option, 1, Type(Type_Boolean{}), nil) or_return
	} else {
		form.diacritic_sensitive = expr_literal(false)
	}

	if option, given := convertible_object_member(&options, "locale"); given {
		form.locale = parsing_context_parse(ctx, &option, 1, Type(Type_String{}), nil) or_return
	}

	locale := maybe_expr_as_ref(&form.locale)
	if expr_literal_value(&form.case_sensitive) != nil &&
	   expr_literal_value(&form.diacritic_sensitive) != nil &&
	   (locale == nil || expr_literal_value(locale) != nil) {
		form.constant = Collator_Constant {
			allocator = context.temp_allocator,
		}
	}
	return expr_make(new_clone(form, context.temp_allocator)), true
}

// The collator of the evaluated options: the cached one, made on the first
// evaluation, when the options are literals. The value is from `allocator`
// (free it with `expression_value_destroy`); an error lives in temp memory.
@(private)
collator_expression_evaluate :: proc(
	self: ^Collator_Expression,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	constant, ok := &self.constant.?
	if !ok {
		return collator_expression_make(self, params, allocator)
	}
	Env :: struct {
		self:     ^Collator_Expression,
		params:   ^Evaluation_Context,
		constant: ^Collator_Constant,
	}
	env := Env{self, params, constant}
	sync.once_do(&constant.once, proc(data: rawptr) {
			env := (^Env)(data)
			made, make_err := collator_expression_make(env.self, env.params, env.constant.allocator)
			env.constant.result = {
				value = made,
				err   = evaluation_error_clone(make_err, env.constant.allocator),
			}
		}, &env)
	if constant.result.err != nil {
		return {}, evaluation_error_clone(constant.result.err, context.temp_allocator)
	}
	return expression_value_clone(&constant.result.value, allocator), nil
}

// Makes the collator of the evaluated options. The value is from
// `allocator` (free it with `expression_value_destroy`); an error lives in
// temp memory.
@(private = "file")
collator_expression_make :: proc(
	self: ^Collator_Expression,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: Expression_Value,
	err: Evaluation_Error,
) {
	case_sensitive_result := expr_evaluate(&self.case_sensitive, params, allocator) or_return
	defer expression_value_destroy(&case_sensitive_result, allocator)
	diacritic_sensitive_result := expr_evaluate(&self.diacritic_sensitive, params, allocator) or_return
	defer expression_value_destroy(&diacritic_sensitive_result, allocator)

	evaluated_locale: Expression_Value
	defer expression_value_destroy(&evaluated_locale, allocator)
	locale: Maybe(string)
	if expression := maybe_expr_as_ref(&self.locale); expression != nil {
		evaluated_locale = expr_evaluate(expression, params, allocator) or_return
		text, ok := expression_value_as_str(&evaluated_locale)
		if !ok {
			string_type: Type = Type_String{}
			return {}, evaluation_error_type_mismatch(&string_type, &evaluated_locale)
		}
		locale = text
	}

	boolean :: proc(result: ^Expression_Value) -> (b: bool, err: Evaluation_Error) {
		as_bool, ok := expression_value_as_bool(result)
		if !ok {
			boolean_type: Type = Type_Boolean{}
			return false, evaluation_error_type_mismatch(&boolean_type, result)
		}
		return as_bool, nil
	}
	case_sensitive := boolean(&case_sensitive_result) or_return
	diacritic_sensitive := boolean(&diacritic_sensitive_result) or_return
	collator, collator_err := locale_collator_make(case_sensitive, diacritic_sensitive, locale, allocator)
	if message, failed := collator_err.?; failed {
		return {}, evaluation_error_make(message)
	}
	return collator, nil
}

// The operand at `i`: the case and diacritic sensitivities, then the locale, nil
// when there is none.
@(private, require_results)
collator_expression_operand :: proc(self: ^Collator_Expression, i: int) -> (operand: ^Expr, ok: bool) {
	return slice.get([]^Expr{&self.case_sensitive, &self.diacritic_sensitive, maybe_expr_as_ref(&self.locale)}, i)
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
collator_expression_serialize :: proc(self: ^Collator_Expression, allocator := context.allocator) -> Feature_Value {
	options := value_object_make(allocator)
	sorted_map_insert(
		&options,
		strings.clone("case-sensitive", allocator),
		expr_serialize(&self.case_sensitive, allocator),
	)
	sorted_map_insert(
		&options,
		strings.clone("diacritic-sensitive", allocator),
		expr_serialize(&self.diacritic_sensitive, allocator),
	)
	value_object_insert_option(&options, "locale", &self.locale, allocator)
	serialized := make([dynamic]Feature_Value, allocator)
	append(
		&serialized,
		feature_value_from_string("collator", allocator),
		feature_value_from_object(options, allocator),
	)
	return serialized
}
