#+build linux, windows
#+build !linux:android
package mln_style

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:unicode"
import "core:unicode/utf16"
import "core:unicode/utf8"

import "mln:support"
import "mln:sys/icu"
import "mln:sys/platform"

// The locale services on Linux and Windows: the system's ICU, with its locale
// data. The default locale comes from the POSIX environment, on Windows as well.
//
// Case without diacritics is ICU's primary strength with the case level on. The
// `co` extension counts as honored only when ICU has that collation type for the
// language. `Unit`s take their short names in CLDR.
//
// On a system without ICU a collator compares by code point, with or without
// the letters' case, and tells diacritics apart always, its resolved locale is
// `und`, and a number formats with American English's digits and separators but
// without its grouping, and with the currency's code or the unit's identifier
// beside it. The first use says so in the log.

// Whether this system's locale data makes collators and formats numbers.
HAS_LOCALE_SERVICES :: true

@(private = "file")
missing_logged: sync.Once

// The system's ICU, or nil after logging that there is none.
@(private = "file", require_results)
icu_api :: proc() -> ^icu.Api {
	api, problem := icu.load()
	if api == nil {
		sync.once_do(&missing_logged, proc(problem: rawptr) {
				support.log_event(
					.Warn,
					LOG_TARGET_GENERAL,
					"Without ICU, strings compare by code point and numbers format without a locale",
					{"error", (^string)(problem)^},
				)
			}, &problem)
	}
	return api
}

// The POSIX locale category whose environment variable names the default locale
// of an expression.
@(private)
Locale_Category :: enum {
	// For collators.
	Collate,
	// For number formats.
	Numeric,
}

@(private, rodata)
locale_category_variables := [Locale_Category]string {
	.Collate = "LC_COLLATE",
	.Numeric = "LC_NUMERIC",
}

// The locale that the environment names for a category when it names none that
// ICU knows, as in the browser, which has no environment.
@(private = "file")
FALLBACK_LOCALE :: "en_US"

@(private = "file")
default_locales: [Locale_Category]struct {
	once: sync.Once,
	// ICU's id, written once under `once`. Owned by `support.process_allocator()`.
	id:   cstring,
}

// The default locale of a category, as ICU's id, fixed for the process on first
// use: the one `set_default_locale` set, else the environment's. Borrowed: valid
// for the rest of the process.
@(private)
category_default_locale :: proc(api: ^icu.Api, category: Locale_Category) -> cstring {
	Request :: struct {
		api:      ^icu.Api,
		category: Locale_Category,
	}
	request := Request{api, category}
	default := &default_locales[category]
	sync.once_do(&default.once, proc(request: rawptr) {
			using request := (^Request)(request)
			allocator := support.process_allocator()
			id: cstring
			supported: bool
			if tag, ok := default_locale_override(); ok {
				id, supported = supported_locale(api, tag, allocator)
			}
			if !supported {
				id = environment_locale(api, locale_category_variables[category], proc(name: string) -> string {
						return platform.environment_lookup(name, context.temp_allocator) or_else ""
					}, allocator)
			}
			default_locales[category].id = id
		}, &request)
	return default.id
}

// The locale that the environment names for a POSIX locale category, as the
// first nonempty of `LC_ALL`, the category and `LANG`, such as `sv_SE.UTF-8` or
// `sr_RS.UTF-8@latin`: ICU's id, in memory from `allocator`. `C`, `POSIX`, and an
// unset or unsupported locale mean `en_US`.
@(private, require_results)
environment_locale :: proc(
	api: ^icu.Api,
	category: string,
	variable: proc(name: string) -> string,
	allocator := context.allocator,
) -> cstring {
	value: string
	for candidate in ([?]string{"LC_ALL", category, "LANG"}) {
		if value = variable(candidate); value != "" {
			break
		}
	}
	name, modifier, _ := support.split_once(value, "@")
	tag, _, _ := support.split_once(name, ".")
	id, ok := supported_locale(api, tag, context.temp_allocator)
	if !ok {
		return strings.clone_to_cstring(FALLBACK_LOCALE, allocator)
	}
	// glibc names a language's non-default script with a modifier.
	script: string
	switch modifier {
	case "cyrillic":
		script = "Cyrl"
	case "devanagari":
		script = "Deva"
	case "latin":
		script = "Latn"
	case:
		return strings.clone_to_cstring(string(id), allocator)
	}
	language := icu.locale_part(api.uloc_getLanguage, id, context.temp_allocator)
	written := icu.locale_part(api.uloc_getScript, id, context.temp_allocator)
	rest := string(id)[len(language):]
	if written != "" {
		rest = rest[1 + len(written):]
	}
	return strings.clone_to_cstring(fmt.tprintf("%s_%s%s", language, script, rest), allocator)
}

// The canonical locale that a language tag names, whose language CLDR knows, as
// ICU's id. For another language ICU would take the root locale's data. Returns
// memory from `allocator`.
@(private = "file", require_results)
supported_locale :: proc(api: ^icu.Api, tag: string, allocator := context.allocator) -> (id: cstring, ok: bool) {
	parsed := icu.locale_from_tag(api, tag, context.temp_allocator) or_return
	return icu.locale_canonical(api, parsed, allocator)
}

// The locale of the language tag that an expression requests, as ICU's id. An
// empty or unsupported tag takes the default locale's language, keeping the
// requested Unicode extensions. Returns memory from `allocator`.
@(private, require_results)
resolve_locale :: proc(
	api: ^icu.Api,
	requested: string,
	category: Locale_Category,
	allocator := context.allocator,
) -> cstring {
	if id, ok := supported_locale(api, requested, allocator); ok {
		return id
	}
	keywords: string
	if id, ok := icu.locale_from_tag(api, requested, context.temp_allocator); ok {
		if at := strings.index_byte(string(id), '@'); at >= 0 {
			keywords = string(id)[at:]
		}
	}
	default := icu.locale_part(api.uloc_getBaseName, category_default_locale(api, category), context.temp_allocator)
	return strings.clone_to_cstring(fmt.tprintf("%s%s", default, keywords), allocator)
}

// Whether ICU has the collation type that the locale `id` requests, such as
// German's `phonebook`, and sorts with it.
@(private = "file", require_results)
has_collation_type :: proc(api: ^icu.Api, id: cstring) -> bool {
	buf: [64]u8
	err: icu.Error_Code
	length := api.uloc_getKeywordValue(id, "collation", &buf[0], len(buf), &err)
	requested := string(buf[:clamp(int(length), 0, len(buf))])
	if icu.failed(err) || requested == "" || strings.has_prefix(requested, "search") {
		return false
	}
	values := api.ucol_getKeywordValuesForLocale("collation", id, false, &err)
	if icu.failed(err) || values == nil {
		return false
	}
	defer api.uenum_close(values)
	for {
		value := api.uenum_next(values, nil, &err)
		if value == nil || icu.failed(err) {
			return false
		}
		if string(value) == requested {
			return true
		}
	}
}

// The name of an ICU error, such as `U_MISSING_RESOURCE_ERROR`. Borrowed: static
// memory.
@(private = "file", require_results)
error_name :: proc(api: ^icu.Api, err: icu.Error_Code) -> string {
	return string(api.u_errorName(err))
}

// An ICU collator, whose comparisons can run on several threads at once.
// `Locale_Collator.collator` shares it. Crosses threads.
@(private)
Platform_Collator :: struct {
	using arc:       support.Arc,
	api:             ^icu.Api, // nil without ICU, as is `collator`.
	collator:        ^icu.Collator, // Owned.
	resolved_locale: string, // Owned by `arc.allocator`.
	case_sensitive:  bool,
}

// A collator for `tag` at `sensitivity`. Fails when ICU can't make one; the error
// text lives in temp memory. Returns memory from `allocator`, which must be that
// of the block it goes into; free it with `platform_collator_destroy`.
@(private)
platform_collator_make :: proc(
	tag: string,
	sensitivity: Sensitivity,
	allocator := context.allocator,
) -> (
	collator: Platform_Collator,
	err: Maybe(string),
) {
	api := icu_api()
	if api == nil {
		return code_point_collator_make(sensitivity, allocator), nil
	}

	locale := resolve_locale(api, tag, .Collate, context.temp_allocator)
	base := icu.locale_part(api.uloc_getBaseName, locale, context.temp_allocator)
	language, language_ok := icu.locale_to_tag(api, base, context.temp_allocator)
	if !language_ok {
		return {}, fmt.tprintf("ICU has no language tag for %s", base)
	}
	honored := collation_keywords_parse(tag, context.temp_allocator)
	if !has_collation_type(api, locale) {
		honored.collation = nil
	}
	resolved := collation_keywords_append_to(&honored, language, context.temp_allocator)
	id, id_ok := icu.locale_from_tag(api, resolved, context.temp_allocator)
	if !id_ok {
		return {}, fmt.tprintf("ICU has no locale %s", resolved)
	}

	code: icu.Error_Code
	object := api.ucol_open(id, &code)
	strength := icu.Collation_Attribute_Value.PRIMARY
	if sensitivity.diacritics {
		strength = .TERTIARY if sensitivity.case_ else .SECONDARY
	}
	case_level: icu.Collation_Attribute_Value = .ON if sensitivity.case_ && !sensitivity.diacritics else .OFF
	api.ucol_setAttribute(object, .STRENGTH, strength, &code)
	api.ucol_setAttribute(object, .CASE_LEVEL, case_level, &code)
	if icu.failed(code) || object == nil {
		if object != nil {
			api.ucol_close(object)
		}
		return {}, fmt.tprintf("ICU has no collator for %s: %s", resolved, error_name(api, code))
	}
	return Platform_Collator {
			arc = {allocator = allocator},
			api = api,
			collator = object,
			resolved_locale = strings.clone(resolved, allocator),
			case_sensitive = sensitivity.case_,
		},
		nil
}

// The collator of a system without ICU.
@(private)
code_point_collator_make :: proc(sensitivity: Sensitivity, allocator := context.allocator) -> Platform_Collator {
	return {
		arc = {allocator = allocator},
		resolved_locale = strings.clone("und", allocator),
		case_sensitive = sensitivity.case_,
	}
}

@(private)
platform_collator_compare :: proc(self: ^Platform_Collator, lhs, rhs: string) -> slice.Ordering {
	if self.collator == nil {
		return compare_code_points(lhs, rhs, self.case_sensitive)
	}
	err: icu.Error_Code
	order := self.api.ucol_strcollUTF8(self.collator, raw_data(lhs), i32(len(lhs)), raw_data(rhs), i32(len(rhs)), &err)
	return slice.cmp(order, 0)
}

// Compares by code point, of the letters in lower case unless `case_sensitive`.
@(private = "file", require_results)
compare_code_points :: proc(lhs, rhs: string, case_sensitive: bool) -> slice.Ordering {
	if case_sensitive {
		return slice.cmp(lhs, rhs)
	}
	lhs, rhs := lhs, rhs
	for {
		if lhs == "" || rhs == "" {
			return slice.cmp(len(lhs), len(rhs))
		}
		left, left_size := utf8.decode_rune(lhs)
		right, right_size := utf8.decode_rune(rhs)
		lhs, rhs = lhs[left_size:], rhs[right_size:]
		if order := slice.cmp(unicode.to_lower(left), unicode.to_lower(right)); order != .Equal {
			return order
		}
	}
}

@(private)
platform_collator_destroy :: proc(self: ^Platform_Collator) {
	if self.collator != nil {
		self.api.ucol_close(self.collator)
	}
	delete(self.resolved_locale, self.allocator)
}

// Formats with an ICU number formatter, whose skeleton says the precision and the
// currency or unit. Returns memory from `allocator`; the error text lives in temp
// memory.
@(private)
platform_format_number :: proc(
	number: f64,
	tag: string,
	style: Locale_Style,
	digits: Fraction_Digits,
	allocator := context.allocator,
) -> (
	text: string,
	err: Maybe(string),
) {
	api := icu_api()
	if api == nil {
		return format_number_without_locale(number, style, digits, allocator), nil
	}

	skeleton := strings.builder_make(context.temp_allocator)
	currency_digits: Maybe(u8)
	switch value in style {
	case Locale_Style_Decimal:
	case string:
		code: icu.Error_Code
		count := api.ucurr_getDefaultFractionDigits(wide_text(value), &code)
		currency_digits = 2 if icu.failed(code) else u8(clamp(count, 0, i32(MAX_FRACTION_DIGITS)))
		fmt.sbprintf(&skeleton, "currency/%s ", value)
	case Unit:
		unit := value
		if unit == {unit = "percent"} {
			strings.write_string(&skeleton, "percent ")
		} else {
			strings.write_string(&skeleton, "unit/")
			unit_format(&skeleton, &unit)
			strings.write_byte(&skeleton, ' ')
		}
	}
	lower, upper := fraction_digits_resolve(digits, currency_digits)
	if upper == 0 {
		strings.write_string(&skeleton, "precision-integer")
	} else {
		strings.write_byte(&skeleton, '.')
		for i in 0 ..< upper {
			strings.write_byte(&skeleton, '0' if i < lower else '#')
		}
	}

	code: icu.Error_Code
	locale := resolve_locale(api, tag, .Numeric, context.temp_allocator)
	formatter := api.unumf_openForSkeletonAndLocale(
		wide_text(strings.to_string(skeleton)),
		i32(strings.builder_len(skeleton)),
		locale,
		&code,
	)
	defer api.unumf_close(formatter)
	result := api.unumf_openResult(&code)
	defer api.unumf_closeResult(result)
	// ICU writes the sign of a negative NaN.
	api.unumf_formatDouble(formatter, math.nan_f64() if math.is_nan(number) else number, result, &code)
	length := api.unumf_resultToString(result, nil, 0, &code)
	if code == .BUFFER_OVERFLOW_ERROR {
		code = .ZERO_ERROR
	}
	wide := make([]u16, max(int(length), 0) + 1, context.temp_allocator)
	api.unumf_resultToString(result, raw_data(wide), i32(len(wide)), &code)
	if icu.failed(code) {
		return "", fmt.tprintf(
			"ICU can't format a number as %s: %s",
			strings.trim_space(strings.to_string(skeleton)),
			error_name(api, code),
		)
	}
	// A UTF-16 unit is at most three bytes of UTF-8.
	buf := make([]u8, 3 * len(wide), context.temp_allocator)
	written := utf16.decode_to_utf8(buf, wide[:length])
	return strings.clone(string(buf[:written]), allocator), nil
}

// An ASCII text as ICU takes it, ending in a zero, in temp memory.
@(private = "file", require_results)
wide_text :: proc(text: string) -> [^]u16 {
	wide := make([]u16, len(text) + 1, context.temp_allocator)
	for i in 0 ..< len(text) {
		wide[i] = u16(text[i])
	}
	return raw_data(wide)
}

// Formats a number on a system without ICU: `-1234.5`, `USD 1234.50`, `12.3%`,
// `12.3 kilometer-per-hour`. Returns memory from `allocator`.
@(private, require_results)
format_number_without_locale :: proc(
	number: f64,
	style: Locale_Style,
	digits: Fraction_Digits,
	allocator := context.allocator,
) -> string {
	text := strings.builder_make(allocator)
	if number < 0 || (number == 0 && math.sign_bit(number)) {
		strings.write_byte(&text, '-')
	}
	currency, is_currency := style.(string)
	if is_currency {
		fmt.sbprintf(&text, "%s ", currency)
	}
	switch {
	case math.is_nan(number):
		strings.write_string(&text, "NaN")
	case math.is_inf(number):
		strings.write_string(&text, "∞")
	case:
		lower, upper := fraction_digits_resolve(digits, 2 if is_currency else nil)
		// The largest number has 309 digits before the point.
		buf: [512]u8
		written := strconv.write_float(buf[:], math.abs(number), 'f', int(upper), 64)
		written = strings.trim_prefix(written, "+")
		for _ in lower ..< upper {
			if !strings.has_suffix(written, "0") {
				break
			}
			written = written[:len(written) - 1]
		}
		strings.write_string(&text, strings.trim_suffix(written, "."))
	}
	if unit, is_unit := style.(Unit); is_unit {
		if unit == {unit = "percent"} {
			strings.write_byte(&text, '%')
		} else {
			strings.write_byte(&text, ' ')
			unit_format(&text, &unit)
		}
	}
	return strings.to_string(text)
}
