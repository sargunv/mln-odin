package mln_style

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// An expression parsing error. `parsing_error_format` writes `key: message`,
// or the message alone when the key is empty.
//
// It owns heap data, so it is a pointer to its `Parsing_Error_Data`, nil for
// none. One a parse returns lives in temp memory; a keeper (the context's list
// of errors, `parsing_context_errors`) clones it with `parsing_error_clone` and
// frees that copy with `parsing_error_destroy`.
Parsing_Error :: distinct ^Parsing_Error_Data

// What a `Parsing_Error` holds: both strings, from one allocator.
Parsing_Error_Data :: struct {
	message: string, // Owned.
	key:     string, // Owned.
}

// A copy of the data and both strings, nil for nil. Returns memory from
// `allocator`; free it with `parsing_error_destroy`.
@(require_results)
parsing_error_clone :: proc(e: Parsing_Error, allocator := context.allocator) -> Parsing_Error {
	if e == nil {
		return nil
	}
	return Parsing_Error(
		new_clone(
			Parsing_Error_Data{message = strings.clone(e.message, allocator), key = strings.clone(e.key, allocator)},
			allocator,
		),
	)
}

// Frees a cloned error, which came from `allocator`, and leaves `e` nil.
parsing_error_destroy :: proc(e: ^Parsing_Error, allocator := context.allocator) {
	if e^ == nil {
		return
	}
	delete(e^.message, allocator)
	delete(e^.key, allocator)
	free((^Parsing_Error_Data)(e^), allocator)
	e^ = nil
}

// Whether the messages and keys are equal; nil equals only nil.
@(require_results)
parsing_error_equal :: proc(a, b: Parsing_Error) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.message == b.message && a.key == b.key
}

// Writes `key: message`, or the message alone when the key is empty.
parsing_error_format :: proc(b: ^strings.Builder, e: Parsing_Error) {
	if e == nil {
		return
	}
	if len(e.key) != 0 {
		strings.write_string(b, e.key)
		strings.write_string(b, ": ")
	}
	strings.write_string(b, e.message)
}

// The bindings of a `let` scope, by name.
@(private)
Bindings :: Sorted_Map(string, ^Shared_Expr)

// A `let` scope: its bindings and the scope around it.
@(private)
Scope :: struct {
	bindings: ^Bindings, // Borrowed: valid while the `let` parses.
	parent:   ^Scope, // Borrowed: valid while the `let` parses. nil: none.
}

// The expression bound to `name` in this scope or the scopes around it, or nil.
// Borrows the bindings.
@(private = "file")
@(require_results)
scope_get :: proc(s: ^Scope, name: string) -> ^Shared_Expr {
	for scope := s; scope != nil; scope = scope.parent {
		if binding, ok := sorted_map_get(scope.bindings, name); ok {
			return binding^
		}
	}
	return nil
}

// Controls the annotation behavior of the parser when encountering an
// expression whose type is not a subtype of the expected type. The default
// behavior, used when `Maybe(Type_Annotation_Option)` is nil, is as
// follows:
//
// When we expect a number, string, boolean, or array but have a value, wrap
// it in an assertion. When we expect a color or formatted string, but have a
// string or value, wrap it in a coercion. Otherwise, we do static
// type-checking.
//
// These behaviors are overridable for:
//   * The "coalesce" operator, which needs to omit type annotations.
//   * String-valued properties (e.g. `text-field`), where coercion is more
//     convenient than assertion.
Type_Annotation_Option :: enum {
	Coerce,
	Assert,
	Omit,
}

// The state of parsing one expression: the functions its names resolve
// against, where in the expression it is, what type is expected there, the
// `let` bindings in scope and the errors so far. The tree grows in temp memory;
// the expression that a parse returns is a copy from `allocator`. Free it with
// `parsing_context_destroy`.
Parsing_Context :: struct {
	// Whether the sections of a `format` expression may have
	// `TEXT_OVERRIDE_COLORS`: in the `text-field` of an experimental style.
	allow_section_palette: bool,
	// The indices of the operands the parser is in, such as `[1][2]`.
	key:                   strings.Builder, // Owned.
	expected:              Maybe(Type), // Owned, except in an operand, where it is in temp memory.
	scope:                 ^Scope, // Borrowed: valid while its `let` parses. nil: none.
	bound:                 [dynamic]^Shared_Expr, // Strong: what each `let` bound, for the tree to borrow.
	errors:                [dynamic]Parsing_Error, // Owned, each a clone from `allocator`.
	functions:             ^Functions, // Strong.
	allocator:             runtime.Allocator,
}

parsing_context_destroy :: proc(ctx: ^Parsing_Context) {
	strings.builder_destroy(&ctx.key)
	if expected, ok := &ctx.expected.?; ok {
		type_destroy(expected, ctx.allocator)
	}
	for bound in ctx.bound {
		support.arc_release(bound)
	}
	delete(ctx.bound)
	parsing_context_clear_errors(ctx)
	delete(ctx.errors)
	support.arc_release(ctx.functions)
	ctx^ = {}
}

// What an expression can read while it evaluates that keeps it from folding
// into a literal at parse time.
//
// "is-supported-script" isn't among these, so `["is-supported-script",
// "<literal>"]` folds into a constant without font faces. Left unfolded, a
// feature-independent use in a layout property such as text-field isn't a
// literal, and property conversion rejects it. Styles in practice pass a
// feature property, which keeps the expression from folding anyway.
@(private = "file")
EVALUATION_INPUTS :: Dependencies{.Feature, .Zoom, .Elevation, .Global_State, .Property_Input, .Camera, .Host, .Tile}

@(private = "file")
@(require_results)
is_constant :: proc(expression: ^Expr) -> bool {
	#partial switch n in &expression.node {
	case ^Var:
		return is_constant(&n.value.expr)
	case ^Compound_Expression:
		if type_is(&n.overload.result, Type_Error) {
			return false
		}
	}

	if expression.deps & EVALUATION_INPUTS != {} {
		return false
	}

	is_type_annotation: bool
	#partial switch _ in &expression.node {
	case ^Coercion, ^Assertion:
		is_type_annotation = true
	}

	children := expr_children(expression)
	for child in expr_children_next(&children) {
		// We can _almost_ assume that if `expressions` children are constant,
		// they would already have been evaluated to literals when they
		// were parsed. Type annotations are the exception, because they might
		// have been inferred and added after a child was parsed.

		// So we recurse into `is_constant` for the children of type
		// annotations, but otherwise simply check whether they are literals.
		constant := is_constant(child) if is_type_annotation else expr_literal_value(child) != nil
		if !constant {
			return false
		}
	}

	return true
}

// The parser of a form: `(expr, ok)`, `ok = false` once it has recorded its
// errors in `ctx`.
@(private = "file")
Parse_Function :: #type proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool)

// The parser of each expression that isn't a compound expression, by name;
// nil for any other name.
@(private = "file")
@(require_results)
expression_registry :: proc(name: string) -> Parse_Function {
	switch name {
	case "==", "!=", ">", "<", ">=", "<=":
		return parse_comparison
	case "all":
		return parse_all
	case "any":
		return parse_any
	case "array", "boolean", "number", "object", "string":
		return assertion_parse
	case "at":
		return at_parse
	case "in":
		return in_parse
	case "case":
		return case_parse
	case "coalesce":
		return coalesce_parse
	case "collator":
		when FEATURE_LOCALE {
			return collator_expression_parse
		}
	case "distance":
		when FEATURE_SPATIAL_EXPRESSIONS {
			return distance_parse
		}
	case "format":
		return format_expression_parse
	case "image":
		return image_expression_parse
	case "interpolate", "interpolate-hcl", "interpolate-lab", "interpolate-oklch", "interpolate-oklab":
		return parse_interpolate
	case "length":
		return length_parse
	case "let":
		return let_parse
	case "literal":
		return literal_parse
	case "match":
		return parse_match
	case "number-format":
		when FEATURE_LOCALE {
			return number_format_parse
		}
	case "step":
		return step_parse
	case "to-boolean", "to-color", "to-padding", "to-number", "to-string":
		return coercion_parse
	case "var":
		return var_parse
	case "within":
		when FEATURE_SPATIAL_EXPRESSIONS {
			return within_parse
		}
	case "index-of":
		return index_of_parse
	case "slice":
		return slice_parse
	case "semiliteral":
		return semiliteral_parse
	}
	return nil
}

// Whether `name` is an expression form, which parses its own arguments,
// rather than a function.
@(private)
@(require_results)
is_special_form :: proc(name: string) -> bool {
	return expression_registry(name) != nil
}

// The bytes that a context makes room for in its key: ten operands' depth.
@(private = "file")
KEY_CAPACITY :: 32

// A context that resolves names against `functions`, of which it keeps a
// strong reference. Returns memory from `allocator`; free it with
// `parsing_context_destroy`.
@(require_results)
parsing_context_make :: proc(functions: ^Functions, allocator := context.allocator) -> Parsing_Context {
	return Parsing_Context {
		key = strings.builder_make(0, KEY_CAPACITY, allocator),
		bound = make([dynamic]^Shared_Expr, allocator),
		errors = make([dynamic]Parsing_Error, allocator),
		functions = support.arc_clone(functions),
		allocator = allocator,
	}
}

// `parsing_context_make` expecting `expected`. Takes ownership of
// `expected`, which was built from `allocator`.
@(require_results)
parsing_context_with_expected :: proc(
	functions: ^Functions,
	expected: Type,
	allocator := context.allocator,
) -> Parsing_Context {
	ctx := parsing_context_make(functions, allocator)
	ctx.expected = expected
	return ctx
}

// A context that resolves no function names, for parsing values that
// have none, such as GeoJSON.
@(private)
@(require_results)
parsing_context_without_functions :: proc(allocator := context.allocator) -> Parsing_Context {
	functions := support.arc_create(functions_make(allocator), functions_destroy, allocator)
	defer support.arc_release(functions)
	return parsing_context_make(functions, allocator)
}

// A context at this one's key, for as long as the tree is parsed, with its
// functions and errors of its own, from `ctx`'s allocator.
@(private)
@(require_results)
parsing_context_detached :: proc(ctx: ^Parsing_Context) -> Parsing_Context {
	key := strings.builder_make(0, KEY_CAPACITY, context.temp_allocator)
	strings.write_string(&key, strings.to_string(ctx.key))
	return Parsing_Context {
		key = key,
		bound = make([dynamic]^Shared_Expr, ctx.allocator),
		errors = make([dynamic]Parsing_Error, ctx.allocator),
		functions = support.arc_clone(ctx.functions),
		allocator = ctx.allocator,
	}
}

// Parse `value` as the `index`th operand, temporarily switching `key`,
// `expected`, and `scope` while sharing `ctx.errors`. Borrows `expected` and
// `scope`.
@(private = "file")
parsing_context_parse_child :: proc(
	ctx: ^Parsing_Context,
	value: ^Convertible,
	index: int,
	expected: Maybe(Type),
	scope: ^Scope,
	type_annotation_option: Maybe(Type_Annotation_Option),
) -> (
	expr: Expr,
	ok: bool,
) {
	prev_key_len := strings.builder_len(ctx.key)
	strings.write_byte(&ctx.key, '[')
	strings.write_int(&ctx.key, index)
	strings.write_byte(&ctx.key, ']')
	prev_expected := ctx.expected
	ctx.expected = expected
	prev_scope := ctx.scope
	ctx.scope = scope
	expr, ok = parsing_context_parse_value(ctx, value, type_annotation_option)
	resize(&ctx.key.buf, prev_key_len)
	ctx.expected = prev_expected
	ctx.scope = prev_scope
	return expr, ok
}

// The type expected here, borrowed from `ctx`; false: none.
@(private)
@(require_results)
parsing_context_expected :: proc(ctx: ^Parsing_Context) -> (type: Type, ok: bool) {
	return ctx.expected.?
}

// A copy of the errors so far. Returns memory from `allocator`: free each
// with `parsing_error_destroy`, then the array.
@(require_results)
parsing_context_errors :: proc(ctx: ^Parsing_Context, allocator := context.allocator) -> []Parsing_Error {
	errors := make([dynamic]Parsing_Error, 0, len(ctx.errors), allocator)
	for error in ctx.errors {
		append(&errors, parsing_error_clone(error, allocator))
	}
	return errors[:]
}

@(private)
@(require_results)
parsing_context_has_errors :: proc(ctx: ^Parsing_Context) -> bool {
	return len(ctx.errors) != 0
}

// Every error, formatted, one per line. Returns memory from `allocator`.
@(require_results)
parsing_context_combined_errors :: proc(ctx: ^Parsing_Context, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	for error, i in ctx.errors {
		if i > 0 {
			strings.write_byte(&b, '\n')
		}
		parsing_error_format(&b, error)
	}
	return strings.to_string(b)
}

// Parse the given style-spec JSON value as an expression: a strong reference
// from `ctx.allocator`, to release with `support.arc_release`. `ok = false`
// leaves the errors in `ctx`.
parsing_context_parse_expression :: proc(
	ctx: ^Parsing_Context,
	value: ^Convertible,
	type_annotation_option: Maybe(Type_Annotation_Option),
) -> (
	expr: ^Shared_Expr,
	ok: bool,
) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = ctx.allocator == context.temp_allocator)
	parsed := parsing_context_parse_value(ctx, value, type_annotation_option) or_return
	return shared_expr_create(parsed, ctx.allocator), true
}

// `parsing_context_parse_expression` of an expression intended to be used in a
// layout or paint property. This entails checking additional constraints that
// exist in that context but not, e.g., for filters.
parsing_context_parse_layer_property_expression :: proc(
	ctx: ^Parsing_Context,
	value: ^Convertible,
) -> (
	expr: ^Shared_Expr,
	ok: bool,
) {
	type_annotation_option: Maybe(Type_Annotation_Option)
	if expected, has_expected := &ctx.expected.?; has_expected && type_is(expected, Type_String) {
		type_annotation_option = .Coerce
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = ctx.allocator == context.temp_allocator)
	parsed := parsing_context_parse_value(ctx, value, type_annotation_option) or_return

	// A property has no symbol to measure "distance-from-camera" to.
	if expr_has(&parsed, .Symbol) {
		parsing_context_error(ctx, `"distance-from-camera" expressions are only supported in symbol layer filters.`)
		return nil, false
	}

	// If the expression is zoom-dependent, validate that we can resolve a
	// zoom curve or treat it as an error
	if expr_has(&parsed, .Zoom) {
		curve, err := find_zoom_curve(&parsed)
		if err != nil {
			parsing_context_error(ctx, err.message)
			return nil, false
		}
		if curve == nil {
			parsing_context_error(
				ctx,
				`"zoom" expression may only be used as input to a top-level "step" or "interpolate" expression.`,
			)
			return nil, false
		}
	}
	return shared_expr_create(parsed, ctx.allocator), true
}

// Parse a child expression. For use by the forms' parsers, whose trees, like
// this one, are in temp memory and borrow what `ctx` holds. Borrows `expected`.
@(private)
parsing_context_parse :: proc(
	ctx: ^Parsing_Context,
	value: ^Convertible,
	index: int,
	expected: Maybe(Type),
	type_annotation_option: Maybe(Type_Annotation_Option),
) -> (
	expr: Expr,
	ok: bool,
) {
	return parsing_context_parse_child(ctx, value, index, expected, ctx.scope, type_annotation_option)
}

// Parse a child expression with additional bindings in scope. Borrows
// `expected` and `bindings`.
@(private)
parsing_context_parse_with_bindings :: proc(
	ctx: ^Parsing_Context,
	value: ^Convertible,
	index: int,
	expected: Maybe(Type),
	bindings: ^Bindings,
) -> (
	expr: Expr,
	ok: bool,
) {
	scope := Scope{bindings, ctx.scope}
	return parsing_context_parse_child(ctx, value, index, expected, &scope, nil)
}

// Check whether `t` is a subtype of `expected`, collecting an error if not. nil
// when it is; the mismatch lives in temp memory.
@(private)
parsing_context_check_type :: proc(ctx: ^Parsing_Context, t: ^Type) -> (err: Type_Mismatch) {
	expected, ok := &ctx.expected.?
	if !ok {
		return nil
	}
	mismatch := check_subtype(expected, t)
	if mismatch != nil {
		message := strings.builder_make(context.temp_allocator)
		type_mismatch_format(&message, mismatch)
		parsing_context_error(ctx, strings.to_string(message))
	}
	return mismatch
}

// Keeps what a `let` binds for as long as `ctx` lives. The result borrows from
// `ctx`.
@(private)
@(require_results)
parsing_context_bind :: proc(ctx: ^Parsing_Context, value: Expr) -> ^Shared_Expr {
	bound := shared_expr_create(value, ctx.allocator)
	append(&ctx.bound, bound)
	return bound
}

// The expression bound to `name` in scope, or nil. Borrows the binding.
@(private)
@(require_results)
parsing_context_binding :: proc(ctx: ^Parsing_Context, name: string) -> ^Shared_Expr {
	return scope_get(ctx.scope, name)
}

// Records a copy of `message` at the current key and `path`, which goes on from
// it.
@(private = "file")
push_error :: proc(ctx: ^Parsing_Context, message, path: string) {
	key := strings.concatenate({strings.to_string(ctx.key), path}, ctx.allocator)
	error := Parsing_Error_Data {
		message = strings.clone(message, ctx.allocator),
		key     = key,
	}
	append(&ctx.errors, Parsing_Error(new_clone(error, ctx.allocator)))
}

// Records a copy of `message` at the current key.
@(private)
parsing_context_error :: proc(ctx: ^Parsing_Context, message: string) {
	push_error(ctx, message, "")
}

// Records a copy of `message` at the current key's operand `child`.
@(private)
parsing_context_error_at :: proc(ctx: ^Parsing_Context, message: string, child: int) {
	push_error(ctx, message, fmt.tprintf("[%d]", child))
}

// Records a copy of `message` at the current key's operand `child`'s own operand
// `grandchild`.
@(private)
parsing_context_error_at2 :: proc(ctx: ^Parsing_Context, message: string, child: int, grandchild: int) {
	push_error(ctx, message, fmt.tprintf("[%d][%d]", child, grandchild))
}

// Moves `other`'s errors to the end of `ctx`'s, leaving `other` none. Both
// contexts share an allocator.
@(private)
parsing_context_append_errors :: proc(ctx: ^Parsing_Context, other: ^Parsing_Context) {
	append(&ctx.errors, ..other.errors[:])
	clear(&other.errors)
}

@(private)
parsing_context_clear_errors :: proc(ctx: ^Parsing_Context) {
	support.destroy_all(ctx.errors[:], parsing_error_destroy, ctx.allocator)
	clear(&ctx.errors)
}

// Whether a value where `expected` is expected is annotated with an assertion
// by default.
@(private = "file")
@(require_results)
is_asserted :: proc(expected: ^Type) -> bool {
	return(
		type_is(expected, Type_String) ||
		type_is(expected, Type_Number) ||
		type_is(expected, Type_Boolean) ||
		type_is(expected, Type_Object) ||
		type_is_array(expected) \
	)
}

// Whether an `actual` where `expected` is expected is annotated with a
// coercion by default.
@(private = "file")
@(require_results)
coerces :: proc(expected, actual: ^Type) -> bool {
	#partial switch _ in expected {
	case Type_Color, Type_Formatted, Type_Image:
		return type_is(actual, Type_Value) || type_is(actual, Type_String)
	case Type_Padding, Type_Number_Array:
		return type_is(actual, Type_Value) || type_is(actual, Type_Number) || type_is_array(actual)
	case Type_Color_Array:
		return(
			type_is(actual, Type_Value) ||
			type_is(actual, Type_Color) ||
			type_is(actual, Type_String) ||
			type_is_array(actual) \
		)
	case Type_Projection_Definition:
		return type_is(actual, Type_Value) || type_is(actual, Type_String) || type_is_array(actual)
	case Type_Variable_Anchor_Offset_Collection:
		return type_is(actual, Type_Value) || type_is_array(actual)
	}
	return false
}

// `expression` annotated as `ty`. Borrows both.
@(private = "file")
@(require_results)
annotate :: proc(expression: Expr, ty: Type, type_annotation: Type_Annotation_Option) -> Expr {
	inputs := slice.clone([]Expr{expression}, context.temp_allocator)
	switch type_annotation {
	case .Assert:
		return assertion_expr_make(ty, inputs)
	case .Coerce:
		return coercion_expr_make(ty, inputs)
	case .Omit:
		return expression
	}
	return {}
}

// Parse the given style-spec JSON value as an expression: a literal, or
// the form or function that `value[0]` names.
@(private = "file")
parsing_context_parse_value :: proc(
	ctx: ^Parsing_Context,
	value: ^Convertible,
	type_annotation_option: Maybe(Type_Annotation_Option),
) -> (
	expr: Expr,
	ok: bool,
) {
	if convertible_is_array(value) {
		length := convertible_array_length(value)
		if length == 0 {
			parsing_context_error(
				ctx,
				`Expected an array with at least one element. If you wanted a literal array, use ["literal", []].`,
			)
			return {}, false
		}

		first := convertible_array_member(value, 0)
		op, is_string := convertible_to_string(&first, context.temp_allocator)
		if !is_string {
			parsing_context_error_at(
				ctx,
				fmt.tprintf(
					`Expression name must be a string, but found %s instead. If you wanted a literal array, use ["literal", [...]].`,
					json_type(&first),
				),
				0,
			)
			return {}, false
		}

		if parse_function := expression_registry(op); parse_function != nil {
			expr, ok = parse_function(value, ctx)
		} else {
			expr, ok = parse_compound_expression(op, value, ctx)
		}
	} else {
		expr, ok = literal_parse(value, ctx)
	}

	if !ok {
		assert(parsing_context_has_errors(ctx)) // A form's parser records why it fails.
		return {}, false
	}

	if expected, is_expected := &ctx.expected.?; is_expected {
		actual := expr_ty(&expr, context.temp_allocator)
		if is_asserted(expected) && type_is(&actual, Type_Value) {
			expr = annotate(expr, expected^, type_annotation_option.? or_else .Assert)
		} else if coerces(expected, &actual) {
			expr = annotate(expr, expected^, type_annotation_option.? or_else .Coerce)
		} else if parsing_context_check_type(ctx, &actual) != nil {
			return {}, false
		}
	}

	// If an expression's arguments are all constant, we can evaluate it
	// immediately and replace it with a literal value in the
	// parsed/compiled result. Expressions that expect an image should not
	// be resolved here so we can later get the available images.
	image_type: Type = Type_Image{}
	if expr_literal_value(&expr) == nil && !expr_has_type(&expr, &image_type) && is_constant(&expr) {
		params := Evaluation_Context{}
		evaluated, err := expr_evaluate(&expr, &params, context.temp_allocator)
		if err != nil {
			parsing_context_error(ctx, evaluation_error_message(err))
			return {}, false
		}

		// Keep the original expression's array type, even if the
		// evaluated type is more specific.
		ty := expr_ty(&expr, context.temp_allocator)
		array, is_array := ty.(^Array)
		items, are_items := evaluated.([dynamic]Expression_Value)
		if is_array && are_items {
			return literal_array(array^, items), true
		}
		return expr_literal(evaluated), true
	}

	return expr, true
}

// Parses an expression from JSON text against `functions`: a strong reference
// from `allocator`, to release with `support.arc_release`.
@(require_results)
create_expression_from_str :: proc(
	expr: string,
	functions: ^Functions,
	allocator := context.allocator,
) -> (
	expression: ^Shared_Expr,
	ok: bool,
) {
	document, json_err := serde_json.from_str(expr, allocator)
	if json_err != nil {
		return nil, false
	}
	defer serde_json.value_destroy(&document, allocator)
	convertible := convertible_from_t(&document)
	return create_expression(&convertible, functions, allocator)
}

// Parses an expression against `functions`: a strong reference from
// `allocator`, to release with `support.arc_release`.
@(require_results)
create_expression :: proc(
	expr: ^Convertible,
	functions: ^Functions,
	allocator := context.allocator,
) -> (
	expression: ^Shared_Expr,
	ok: bool,
) {
	ctx := parsing_context_make(functions, allocator)
	defer parsing_context_destroy(&ctx)
	return parsing_context_parse_expression(&ctx, expr, nil)
}

// Whether `value` is an expression: an array whose first member names an
// expression form or one of `functions`.
@(require_results)
is_expression :: proc(value: ^Convertible, functions: ^Functions) -> bool {
	if !convertible_is_array(value) || convertible_array_length(value) == 0 {
		return false
	}
	first := convertible_array_member(value, 0)
	name, ok := convertible_to_string(&first)
	if !ok {
		return false
	}
	defer delete(name)

	return is_special_form(name) || functions_contains(functions, name)
}
