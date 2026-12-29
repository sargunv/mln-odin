package mln_style

import "core:fmt"
import "core:slice"
import "mln:support"

@(private = "file")
LOCALE_KEY :: "locale"
@(private = "file")
CURRENCY_KEY :: "currency"
@(private = "file")
UNIT_KEY :: "unit"
@(private = "file")
MIN_FRACTION_DIGITS_KEY :: "min-fraction-digits"
@(private)
MAX_FRACTION_DIGITS_KEY :: "max-fraction-digits"

// Formats `number` in a BCP 47 locale.
//
// The platform's default locale stands in when the locale is empty,
// malformed or its language unsupported. The number is rounded half to even
// to at most `max_` fraction digits and padded to at least `min_`. Omitted
// limits default to 0 and 3, or to the currency's digits for currency. The
// limits are from 0 to 100, and a minimum is at most a maximum given with
// it. With an ISO 4217 currency code, it formats as an amount of that
// currency, with the locale's pattern and symbol. Otherwise, with a unit
// `Intl.NumberFormat` takes, it formats as a measure in that unit, with the
// locale's short pattern for it. An empty currency or unit means none.
//
// Errors: when the minimum is larger than the maximum, the currency isn't
// three ASCII letters, the unit isn't one `Intl.NumberFormat` takes, or the
// platform fails to format. The text is from `allocator`; the error lives in
// temp memory.
@(private)
number_format_format_number :: proc(
	number: f64,
	locale: string,
	currency: string,
	unit: string,
	min_: Maybe(u8),
	max_: Maybe(u8),
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	code := currency_code(currency, context.temp_allocator) or_return
	parsed_unit := unit_parse(unit) or_return
	style := Locale_Style(Locale_Style_Decimal{})
	if currency_, has_currency := code.?; has_currency {
		style = currency_
	} else if unit_, has_unit := parsed_unit.?; has_unit {
		style = unit_
	}
	digits := fraction_digits_make(min_, max_) or_return
	return platform_format_number(number, locale, style, digits, allocator)
}

// `["number-format", number, options]`.
// derive(Wire)
@(private)
Number_Format :: struct {
	number:              Expr,
	locale:              Maybe(Expr),
	currency:            Maybe(Expr),
	unit:                Maybe(Expr),
	min_fraction_digits: Maybe(Expr),
	max_fraction_digits: Maybe(Expr),
}

@(private)
@(require_results)
number_format_clone :: proc(s: ^Number_Format, allocator := context.allocator) -> Number_Format {
	return Number_Format {
		number = expr_clone(&s.number, allocator),
		locale = maybe_expr_clone(&s.locale, allocator),
		currency = maybe_expr_clone(&s.currency, allocator),
		unit = maybe_expr_clone(&s.unit, allocator),
		min_fraction_digits = maybe_expr_clone(&s.min_fraction_digits, allocator),
		max_fraction_digits = maybe_expr_clone(&s.max_fraction_digits, allocator),
	}
}

@(private)
@(require_results)
number_format_equal :: proc(a, b: ^Number_Format) -> bool {
	return(
		expr_equal(&a.number, &b.number) &&
		maybe_expr_equal(&a.locale, &b.locale) &&
		maybe_expr_equal(&a.currency, &b.currency) &&
		maybe_expr_equal(&a.unit, &b.unit) &&
		maybe_expr_equal(&a.min_fraction_digits, &b.min_fraction_digits) &&
		maybe_expr_equal(&a.max_fraction_digits, &b.max_fraction_digits) \
	)
}

// A fraction digit limit: the whole part of a number from 0 to
// `MAX_FRACTION_DIGITS`.
//
// Errors: when `digits` is NaN or out of that range. The error lives in temp
// memory.
@(private)
fraction_digits :: proc(key: string, digits: f64) -> (value: u8, err: Evaluation_Error) {
	if 0.0 <= digits && digits <= f64(MAX_FRACTION_DIGITS) {
		return support.saturating_cast(u8, digits), nil
	}
	return 0, evaluation_error_makef(
		"%s must be a number from 0 to %d, but found %s instead.",
		key,
		MAX_FRACTION_DIGITS,
		to_string_double(digits, context.temp_allocator),
	)
}

// The option `key` of `options`, of type `t`, or nil when there is none. `ok`
// is false, with `message` in `ctx`, when it doesn't parse.
@(private = "file")
parse_option :: proc(
	ctx: ^Parsing_Context,
	options: ^Convertible,
	key: string,
	t: Type,
	message: string,
) -> (
	expr: Maybe(Expr),
	ok: bool,
) {
	option, given := convertible_object_member(options, key)
	if !given {
		return nil, true
	}
	r, parsed := parsing_context_parse(ctx, &option, 1, t, nil)
	if !parsed {
		parsing_context_error(ctx, message)
		return nil, false
	}
	return r, true
}

// Parses `["number-format", number, options]`; `ok` is false once the errors
// are in `ctx`.
@(private)
number_format_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	length := convertible_array_length(value)

	if length != 3 {
		parsing_context_error(ctx, fmt.tprintf("Expected two arguments, but found %d instead.", length))
		return {}, false
	}

	form: Number_Format
	number_member := convertible_array_member(value, 1)
	number_result, number_parsed := parsing_context_parse(ctx, &number_member, 1, Type(Type_Number{}), nil)
	if !number_parsed {
		parsing_context_error(ctx, "Failed to parse the number.")
		return {}, false
	}
	form.number = number_result

	t := expr_ty(&form.number, context.temp_allocator)
	if !type_is(&t, Type_Number) {
		parsing_context_error(
			ctx,
			fmt.tprintf(
				"Expected argument of type number, but found %s instead.",
				type_to_string(&t, context.temp_allocator),
			),
		)
		return {}, false
	}

	options := convertible_array_member(value, 2)
	if !convertible_is_object(&options) {
		parsing_context_error(ctx, "Number-format options argument must be an object.")
		return {}, false
	}

	form.locale = parse_option(
		ctx,
		&options,
		LOCALE_KEY,
		Type_String{},
		"Number-format locale parsing failed.",
	) or_return
	form.currency = parse_option(
		ctx,
		&options,
		CURRENCY_KEY,
		Type_String{},
		"Number-format currency parsing failed.",
	) or_return
	form.unit = parse_option(ctx, &options, UNIT_KEY, Type_String{}, "Number-format unit parsing failed.") or_return
	if form.currency != nil && form.unit != nil {
		parsing_context_error(ctx, "NumberFormat options `currency` and `unit` are mutually exclusive")
		return {}, false
	}
	form.min_fraction_digits = parse_option(
		ctx,
		&options,
		MIN_FRACTION_DIGITS_KEY,
		Type_Number{},
		"Number-format min-fraction-digits parsing failed.",
	) or_return
	form.max_fraction_digits = parse_option(
		ctx,
		&options,
		MAX_FRACTION_DIGITS_KEY,
		Type_Number{},
		"Number-format max-fraction-digits parsing failed.",
	) or_return

	return expr_make(new_clone(form, context.temp_allocator)), true
}

// The formatted number. The text is from `allocator`; an error lives in
// temp memory.
@(private)
number_format_eval_str :: proc(
	self: ^Number_Format,
	params: ^Evaluation_Context,
	allocator := context.allocator,
) -> (
	value: string,
	err: Evaluation_Error,
) {
	evaluated_number := expr_eval_num(&self.number, params) or_return

	evaluated_locale: string
	if locale := maybe_expr_as_ref(&self.locale); locale != nil {
		result := expr_evaluate_ref(locale, params) or_return
		evaluated_locale = value_to_string(&result, context.temp_allocator)
	}

	evaluated_currency: string
	if currency := maybe_expr_as_ref(&self.currency); currency != nil {
		result := expr_evaluate_ref(currency, params) or_return
		evaluated_currency = value_to_string(&result, context.temp_allocator)
	}

	evaluated_unit: string
	if unit := maybe_expr_as_ref(&self.unit); unit != nil {
		result := expr_evaluate_ref(unit, params) or_return
		evaluated_unit = value_to_string(&result, context.temp_allocator)
	}

	evaluated_min_fraction_digits: Maybe(u8)
	if min_ := maybe_expr_as_ref(&self.min_fraction_digits); min_ != nil {
		digits := expr_eval_num(min_, params) or_return
		evaluated_min_fraction_digits = fraction_digits(MIN_FRACTION_DIGITS_KEY, digits) or_return
	}

	evaluated_max_fraction_digits: Maybe(u8)
	if max_ := maybe_expr_as_ref(&self.max_fraction_digits); max_ != nil {
		digits := expr_eval_num(max_, params) or_return
		evaluated_max_fraction_digits = fraction_digits(MAX_FRACTION_DIGITS_KEY, digits) or_return
	}

	text, format_err := number_format_format_number(
		evaluated_number,
		evaluated_locale,
		evaluated_currency,
		evaluated_unit,
		evaluated_min_fraction_digits,
		evaluated_max_fraction_digits,
		allocator,
	)
	if message, failed := format_err.?; failed {
		return "", evaluation_error_make(message)
	}
	return text, nil
}

// The operand at `i`: the number, then the options in declaration order, nil for
// one that isn't given.
@(private, require_results)
number_format_operand :: proc(self: ^Number_Format, i: int) -> (operand: ^Expr, ok: bool) {
	return slice.get(
		[]^Expr {
			&self.number,
			maybe_expr_as_ref(&self.locale),
			maybe_expr_as_ref(&self.currency),
			maybe_expr_as_ref(&self.unit),
			maybe_expr_as_ref(&self.min_fraction_digits),
			maybe_expr_as_ref(&self.max_fraction_digits),
		},
		i,
	)
}

// Returns memory from `allocator`; free it with `feature_value_destroy`.
@(private)
number_format_serialize :: proc(self: ^Number_Format, allocator := context.allocator) -> Feature_Value {
	options := value_object_make(allocator)
	value_object_insert_option(&options, LOCALE_KEY, &self.locale, allocator)
	value_object_insert_option(&options, CURRENCY_KEY, &self.currency, allocator)
	value_object_insert_option(&options, UNIT_KEY, &self.unit, allocator)
	value_object_insert_option(&options, MIN_FRACTION_DIGITS_KEY, &self.min_fraction_digits, allocator)
	value_object_insert_option(&options, MAX_FRACTION_DIGITS_KEY, &self.max_fraction_digits, allocator)
	serialized := make([dynamic]Feature_Value, allocator)
	append(
		&serialized,
		feature_value_from_string("number-format", allocator),
		expr_serialize(&self.number, allocator),
		feature_value_from_object(options, allocator),
	)
	return serialized
}
