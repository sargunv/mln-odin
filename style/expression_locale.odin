package mln_style

import "core:fmt"
import "core:strings"
import "core:sync"
import "mln:support"

// The locale services of the locale-sensitive expressions (`collator`,
// `resolved-locale` and `number-format`), which are the platform's:
// `Platform_Collator` and `platform_format_number`. On Apple platforms they use
// Foundation (expression_locale_apple_darwin.odin), and in the browser `Intl`
// (expression_locale_js.odin). The other platforms have none, and there they
// return an error (expression_locale_stub.odin).
//
// Their contract, documented on the backend where it falls short:
//
// - An empty, malformed or unsupported language tag takes the default
//   locale: the platform's, unless `set_default_locale` replaced it.
// - A collator compares in the locale's sort order, at the strength the
//   sensitivity selects: base letters only, then diacritics, then case. It
//   never uses a search collation (ECMA-402's `usage: "search"`), whose
//   tailorings make strings equal that sorting tells apart, such as German
//   `ü` and `ue`. That suits matching what a user types, not the ordering
//   and filtering a style compares strings for.
// - The `co` (collation type), `kf` (case first) and `kn` (numeric) Unicode
//   extensions of the tag select the collator's order where the platform
//   supports them. The collator's resolved locale is the language it
//   compares in, with the extensions it honors.
// - A number formats with the locale's digits, separators and grouping,
//   rounded half to even to the fraction limits, which are at most
//   `MAX_FRACTION_DIGITS`. With a currency, it takes
//   the locale's currency pattern and symbol, and the currency's digits
//   unless the limits override them. With a unit, it takes the locale's
//   short pattern for the unit, as `Intl.NumberFormat` does by default.

// The default locale that a host set, if one did.
@(private = "file")
default_locale: struct {
	once:  sync.Once,
	// The tag that `set_default_locale` set, written once under `once`: there
	// is one once `once.done` is set. Owned by `support.process_allocator()`.
	value: string,
}

// Makes the locale that a BCP 47 language tag names the default locale, in
// place of the platform's, for the rest of the process. Call it before
// parsing an expression: parsing evaluates constant expressions, and a
// backend may keep the default it first read. A tag whose language the
// platform has no data for leaves the platform's default in place.
//
// Errors: when the default locale was set to another tag before. The error
// text lives in temp memory.
set_default_locale :: proc(tag: string) -> (err: Maybe(string)) {
	tag := tag
	default := &default_locale
	sync.once_do(&default.once, proc(data: rawptr) {
			default_locale.value = strings.clone((^string)(data)^, support.process_allocator())
		}, &tag)
	if default.value == tag {
		return nil
	}
	return fmt.tprintf("The default locale is %s already", default.value)
}

// The tag that `set_default_locale` set. Borrowed: valid for the rest of the
// process.
@(private)
default_locale_override :: proc() -> (tag: string, ok: bool) {
	default := &default_locale
	if !sync.atomic_load_explicit(&default.once.done, .Acquire) {
		return {}, false
	}
	return default.value, true
}

// What a collator tells apart beyond base letters.
@(private)
Sensitivity :: struct {
	case_:      bool `debug:"case"`,
	diacritics: bool,
}

// What `number-format` formats a number as.
@(private)
Locale_Style :: union #no_nil {
	Locale_Style_Decimal,
	// An amount of a currency, by its upper-case ISO 4217 code. Borrowed:
	// valid until the format call returns.
	string,
	// A measure in a unit.
	Unit,
}

@(private)
Locale_Style_Decimal :: struct {}

// The most fraction digits a number formats with, as in `Intl.NumberFormat`.
@(private)
MAX_FRACTION_DIGITS :: u8(100)

// The fraction digit limits of a number format, as the expression gives
// them. Each is at most `MAX_FRACTION_DIGITS`, and a minimum given with a
// maximum is at most that maximum.
@(private)
Fraction_Digits :: struct {
	min: Maybe(u8),
	max: Maybe(u8),
}

// The limits `min` and `max`.
//
// Errors: when both are given and `min_` is larger than `max_`. The error text
// lives in temp memory.
@(private)
fraction_digits_make :: proc(min_, max_: Maybe(u8)) -> (digits: Fraction_Digits, err: Maybe(string)) {
	lower, has_lower := min_.?
	upper, has_upper := max_.?
	if has_lower && has_upper && lower > upper {
		return {}, fmt.tprintf("min-fraction-digits must be at most max-fraction-digits, but found %d and %d instead.", lower, upper)
	}
	return Fraction_Digits{min = min_, max = max_}, nil
}

// The minimum and maximum, with the defaults for the omitted ones: 0
// and 3, or the currency's digits for currency. An omitted maximum is at
// least the minimum, and an omitted minimum at most the maximum.
@(private)
fraction_digits_resolve :: proc(self: Fraction_Digits, currency_digits: Maybe(u8)) -> (min_: u8, max_: u8) {
	default_min, default_max := u8(0), u8(3)
	if digits, ok := currency_digits.?; ok {
		default_min, default_max = digits, digits
	}
	max_ = self.max.? or_else max(default_max, self.min.? or_else 0)
	min_ = min(self.min.? or_else default_min, max_)
	return min_, max_
}

// A `number-format` currency as an ISO 4217 code: three ASCII letters, in
// upper case. Empty means none.
//
// Errors: when the currency isn't three ASCII letters. The code is memory
// from `allocator`; the error text lives in temp memory.
@(private)
currency_code :: proc(currency: string, allocator := context.allocator) -> (code: Maybe(string), err: Maybe(string)) {
	if len(currency) == 0 {
		return nil, nil
	}
	alphabetic := true
	for i in 0 ..< len(currency) {
		switch currency[i] {
		case 'a' ..= 'z', 'A' ..= 'Z':
		case:
			alphabetic = false
		}
	}
	if len(currency) != 3 || !alphabetic {
		return nil, fmt.tprintf("%s is not an ISO 4217 currency code", currency)
	}
	return strings.to_upper(currency, allocator), nil
}
