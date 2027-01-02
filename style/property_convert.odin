package mln_style

import "base:runtime"
import "core:fmt"

// Converts a property's value: a constant, an expression, or a legacy
// function or (with `options.convert_tokens`) `{token}` string, which become
// the expressions they stand for. Expressions parse against `functions`.
//
// False once `error` says why the value doesn't convert. Returns memory from `allocator`; free it with
// `property_value_destroy`.
@(require_results)
convert_property_value :: proc(
	$T: typeid,
	value: ^Convertible,
	error: ^Convertible_Error,
	options: Parse_Options,
	functions: ^Functions,
	allocator := context.allocator,
) -> (
	property: Property_Value(T),
	ok: bool,
) {
	// What the converters return, and `error`'s message, come from
	// `context.allocator`.
	context.allocator = allocator
	if convertible_is_undefined(value) {
		return {}, true
	}
	expected :: proc(allocator: runtime.Allocator) -> Type {
		return value_converter_expression_type(T, allocator)
	}
	convert_default :: proc(
		value: ^Convertible,
		error: ^Convertible_Error,
		allocator: runtime.Allocator,
	) -> Maybe(Expression_Value) {
		context.allocator = allocator
		d, ok := conversion_convert(T, value, error)
		if !ok {
			return nil
		}
		defer converted_value_destroy(&d, allocator)
		return value_converter_to_expression_value(&d, allocator)
	}
	parsed := parse_property_value(
		value,
		expected,
		convert_default,
		options,
		functions,
		false,
		error,
		allocator,
	) or_return
	return parsed_into_property(T, parsed, value, false, error, allocator)
}

// The property that `value` is, which `parsed` was parsed from. Without
// `experimental_style`, constants that only experimental styles have become
// their replacements, and expressions don't give such values.
//
// Takes ownership of `parsed`. False once `error` says why the value doesn't
// convert. Returns memory from `allocator`, which `parsed` came from; free it
// with `property_value_destroy`.
@(private)
@(require_results)
parsed_into_property :: proc(
	$T: typeid,
	parsed: Parsed,
	value: ^Convertible,
	experimental_style: bool,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	property: Property_Value(T),
	ok: bool,
) {
	context.allocator = allocator
	constant :: proc(value: T, experimental_style: bool, allocator: runtime.Allocator) -> Property_Value(T) {
		value := value
		if !experimental_style {
			if fallback, replaced := value_converter_experimental_fallback(&value).?; replaced {
				converted_value_destroy(&value, allocator)
				return fallback
			}
		}
		return value
	}
	switch p in parsed {
	case Parsed_Undefined:
		return Property_Value_Undefined{}, true
	case Parsed_Constant:
		v := conversion_convert(T, value, error) or_return
		return constant(v, experimental_style, allocator), true
	case Parsed_Expression:
		// Feature values are known only at layout, often on a tile worker.
		base := p.expression
		base.experimental_style = experimental_style
		expression := property_expression_from_parts(T, base, p.default_value, allocator)
		// A literal with no value as `T`, such as NaN, stays an expression,
		// which evaluates to the property's default.
		if literal := expr_literal_value(&expression.base.expression.expr); literal != nil {
			if v, converts := value_converter_from_expression_value(T, literal, allocator); converts {
				property_expression_destroy(&expression, allocator)
				return constant(v, experimental_style, allocator), true
			}
		}
		return expression, true
	}
	return
}

// How `convert_property_value` reads a property's value.
Parse_Options :: struct {
	// Whether the value may be an expression that reads the feature.
	allow_data_expressions: bool,
	// Whether a string constant's `{token}`s become an expression.
	convert_tokens:         bool,
	// Whether a legacy function for this property may interpolate between stops.
	interpolated:           bool,
}

@(require_results)
parse_options_from_property_info :: proc(info: ^Property_Info) -> Parse_Options {
	return {allow_data_expressions = info.data_driven, convert_tokens = info.tokens, interpolated = info.interpolated}
}

// A property's value as `parse_property_value` leaves it for
// `convert_property_value` to give its type. Free it with `parsed_destroy`.
@(private)
Parsed :: union #no_nil {
	Parsed_Undefined,
	Parsed_Constant,
	Parsed_Expression,
}
// Undefined (`null` / missing).
@(private)
Parsed_Undefined :: struct {}
// A constant, to convert to the property's type.
@(private)
Parsed_Constant :: struct {}
// An expression, a literal if it's constant, and a legacy function's
// `default`.
@(private)
Parsed_Expression :: struct {
	expression:    Property_Expression_Base, // Owned.
	default_value: Maybe(Expression_Value), // Owned, from the allocator `parsed_destroy` takes.
}

// Frees an expression's base and its default, whose value tree came from
// `allocator`.
@(private)
parsed_destroy :: proc(p: ^Parsed, allocator := context.allocator) {
	if expression, ok := &p.(Parsed_Expression); ok {
		property_expression_base_destroy(&expression.expression)
		if default_value, has_default := &expression.default_value.?; has_default {
			expression_value_destroy(default_value, allocator)
		}
	}
	p^ = Parsed_Undefined{}
}

// Converts and validates a style property value against `info`, running all
// non-type-specific parsing and dependency checks once.
//
// `expected` gives the type an expression must have, and `convert_default`
// converts a legacy function's `default` to the property's type; what they
// return comes from the allocator they get. With `experimental_style`, the
// sections of a `text-field` may override palette colors. Returns memory from `allocator`;
// free it with `parsed_destroy`. On failure `err` holds why, from `allocator`;
// free it with `convertible_error_destroy`.
@(private)
parse_property_for_info :: proc(
	value: ^Convertible,
	expected: proc(allocator: runtime.Allocator) -> Type,
	convert_default: proc(
		value: ^Convertible,
		error: ^Convertible_Error,
		allocator: runtime.Allocator,
	) -> Maybe(Expression_Value),
	info: ^Property_Info,
	functions: ^Functions,
	experimental_style: bool,
	allocator := context.allocator,
) -> (
	parsed: Parsed,
	err: Maybe(Convertible_Error),
) {
	// `error`'s message comes from `context.allocator`.
	context.allocator = allocator
	if convertible_is_undefined(value) {
		return Parsed_Undefined{}, nil
	}
	error: Convertible_Error
	result, ok := parse_property_value(
		value,
		expected,
		convert_default,
		parse_options_from_property_info(info),
		functions,
		experimental_style && info.name == "text-field",
		&error,
		allocator,
	)
	if !ok {
		return {}, error
	}
	convertible_error_destroy(&error)
	if expression, is_expr := &result.(Parsed_Expression); is_expr {
		deps := property_expression_base_dependencies(&expression.expression)
		if err = check_dependencies(deps, info, allocator); err != nil {
			parsed_destroy(&result, allocator)
			return {}, err
		}
	}
	return result, nil
}

// The checks of `parse_property_for_info`: whether a property of `info` allows
// what an expression of `deps` reads. The error's message comes from
// `allocator`; free it with `convertible_error_destroy`.
@(private = "file")
check_dependencies :: proc(
	deps: Dependencies,
	info: ^Property_Info,
	allocator: runtime.Allocator,
) -> Maybe(Convertible_Error) {
	check_elevation(deps, info.elevation, allocator) or_return
	defers_to_tile := deps & {.Feature, .Image, .Elevation, .Tile} != {}
	allow_camera := info.scope == .Paint && !info.cross_faded && !defers_to_tile
	check_camera(deps, allow_camera, allocator) or_return
	allow_tile := info.scope == .Layout || info.data_driven
	check_tile(deps, allow_tile, allocator) or_return
	allow_feature_state := info.scope == .Paint && info.data_driven && !info.cross_faded
	return check_feature_state(deps, allow_feature_state, allocator)
}

// The part of `convert_property_value` that doesn't depend on the
// property's type, compiled once rather than for each type.
//
// `ok` is false once `error` says why. Returns memory from `allocator`; free it
// with `parsed_destroy`.
@(private = "file")
parse_property_value :: proc(
	value: ^Convertible,
	expected: proc(allocator: runtime.Allocator) -> Type,
	convert_default: proc(
		value: ^Convertible,
		error: ^Convertible_Error,
		allocator: runtime.Allocator,
	) -> Maybe(Expression_Value),
	options: Parse_Options,
	functions: ^Functions,
	allow_section_palette: bool,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	parsed: Parsed,
	ok: bool,
) {
	default_value: Maybe(Expression_Value)
	// Frees the default unless the `Parsed` below takes it.
	defer if default, has_default := &default_value.?; has_default {
		expression_value_destroy(default, allocator)
	}
	expr: ^Shared_Expr
	if is_expression(value, functions) {
		ctx := parsing_context_with_expected(functions, expected(allocator), allocator)
		defer parsing_context_destroy(&ctx)
		ctx.allow_section_palette = allow_section_palette
		expr, ok = parsing_context_parse_layer_property_expression(&ctx, value)
		if !ok {
			convertible_error_set(error, parsing_context_combined_errors(&ctx, context.temp_allocator))
			return {}, false
		}
	} else if convertible_is_object(value) {
		if default, has_default := convertible_object_member(value, "default"); has_default {
			default_value = convert_default(&default, error, allocator)
			if default_value == nil {
				convertible_error_set(error, fmt.tprintf(`wrong type for "default": %s`, error.message))
				return {}, false
			}
		}
		ty := expected(allocator)
		defer type_destroy(&ty, allocator)
		expr = parse_function(
			value,
			&ty,
			options.interpolated,
			options.convert_tokens,
			functions,
			error,
			allocator,
		) or_return
	} else {
		text, is_string := convertible_to_string(value, context.temp_allocator)
		if !is_string || !options.convert_tokens || !has_tokens(text) {
			return Parsed_Constant{}, true
		}
		expression := token_string_expression(text, context.temp_allocator)
		ty := expected(allocator)
		defer type_destroy(&ty, allocator)
		expr = parse_converted(&expression, &ty, functions, error, allocator) or_return
	}
	base := property_expression_base_make(expr, allocator)
	if !options.allow_data_expressions && !base.is_feature_constant {
		property_expression_base_destroy(&base)
		convertible_error_set(error, "data expressions not supported")
		return {}, false
	}
	if !base.is_feature_constant ||
	   !base.is_zoom_constant ||
	   !base.is_runtime_constant ||
	   .Elevation in property_expression_base_dependencies(&base) ||
	   expr_literal_value(&base.expression.expr) != nil {
		parsed = Parsed_Expression {
			expression    = base,
			default_value = default_value,
		}
		default_value = nil
		return parsed, true
	}
	assert(false, "expected a literal expression")
	property_expression_base_destroy(&base)
	convertible_error_set(error, "expected a literal expression")
	return {}, false
}

// Fails for a value of `dependencies` that reads `["elevation"]` in a
// property that doesn't `allow` it, which has no elevation to give it.
//
// The error's message comes from `allocator`; free it with
// `convertible_error_destroy`.
@(private)
check_elevation :: proc(
	dependencies: Dependencies,
	allow: bool,
	allocator := context.allocator,
) -> Maybe(Convertible_Error) {
	if !allow && .Elevation in dependencies {
		return convertible_error_make(`"elevation" expressions not supported`, allocator)
	}
	return nil
}

// Fails for a value of `dependencies` that reads camera state in a property
// that doesn't `allow` it (layout properties, cross-faded properties, or
// feature-dependent expressions).
//
// The error's message comes from `allocator`; free it with
// `convertible_error_destroy`.
@(private)
check_camera :: proc(
	dependencies: Dependencies,
	allow: bool,
	allocator := context.allocator,
) -> Maybe(Convertible_Error) {
	if !allow && .Camera in dependencies {
		return convertible_error_make(
			"camera expressions are only supported in non-data-driven paint properties",
			allocator,
		)
	}
	return nil
}

// Fails for a value of `dependencies` that reads tile state in a property
// that doesn't evaluate per tile.
//
// The error's message comes from `allocator`; free it with
// `convertible_error_destroy`.
@(private)
check_tile :: proc(
	dependencies: Dependencies,
	allow: bool,
	allocator := context.allocator,
) -> Maybe(Convertible_Error) {
	if !allow && .Tile in dependencies {
		return convertible_error_make("tile expressions not supported", allocator)
	}
	return nil
}

// Fails for a value of `dependencies` that reads `["feature-state", ...]` in
// a property that doesn't support feature state (layout or cross-faded
// properties).
//
// The error's message comes from `allocator`; free it with
// `convertible_error_destroy`.
@(private)
check_feature_state :: proc(
	dependencies: Dependencies,
	allow: bool,
	allocator := context.allocator,
) -> Maybe(Convertible_Error) {
	if !allow && .Feature_State in dependencies {
		return convertible_error_make(`"feature-state" expressions not supported`, allocator)
	}
	return nil
}
