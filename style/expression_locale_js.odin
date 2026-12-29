package mln_style

import "core:slice"
import "core:strings"

import "mln:support"
import mln_sys_web "mln:sys/web"

// The locale services in the browser: its `Intl.Collator` and
// `Intl.NumberFormat`, with the browser's locale data. The default locale is the
// browser's.
//
// The collation keywords go to `Intl.Collator` as options, so they apply in the
// default locale too; the resolved locale keeps those that the collator's
// `resolvedOptions()` reports as applied. `Intl.NumberFormat` rounds the double's
// exact binary value, so a decimal tie that the double can't represent, such as
// 2.675, rounds by its nearest double (2.67).
//
// web.js has the JavaScript. It keeps each `Intl.NumberFormat` for the next number
// of the same settings.

// Whether this system's locale data makes collators and formats numbers.
HAS_LOCALE_SERVICES :: true

foreign import mln_intl "mln_intl"

// `Intl.NumberFormat`'s styles. web.js knows them by these numbers.
@(private = "file")
Number_Format_Style :: enum i32 {
	Decimal,
	Currency,
	Unit,
}

// Each takes a language tag and the tag of the default locale that a host set,
// either of which may be empty: the first that `Intl` accepts counts, else the
// browser's default locale.
@(private = "file", default_calling_convention = "contextless")
foreign mln_intl {
	// An `Intl.Collator` that sorts, or 0 where the browser makes none
	// (`intl_error`). A `collation` or `case_first` that is empty, and a `numeric`
	// below 0, aren't among its options.
	collator_make :: proc(tag, default, sensitivity, collation, case_first: string, numeric: i32) -> mln_sys_web.Object ---
	// The collator's resolved locale, collation, case first and numeric, each on a
	// line. Text for `support.js_text_take`.
	collator_resolved :: proc(collator: mln_sys_web.Object) -> cstring ---
	// Below 0, 0 or above it, as `lhs` sorts before `rhs`, with it or after it.
	collator_compare :: proc(collator: mln_sys_web.Object, lhs, rhs: string) -> i32 ---
	// Formats `number`. `subject` is the currency or the unit. A limit below 0
	// isn't among the options. Text for `support.js_text_take`; nil where the
	// browser refuses (`intl_error`).
	number_format :: proc(number: f64, tag, default: string, style: Number_Format_Style, subject: string, min_digits, max_digits: i32) -> cstring ---
	// Why the last call made nothing. Text for `support.js_text_take`.
	intl_error :: proc() -> cstring ---
}

// The text of `intl_error`, in temp memory.
@(private = "file", require_results)
last_error :: proc() -> string {
	return support.js_text_take(intl_error(), context.temp_allocator) or_else "Intl failed"
}

// An `Intl.Collator`. `Locale_Collator.collator` shares it.
@(private)
Platform_Collator :: struct {
	using arc:       support.Arc,
	collator:        mln_sys_web.Object, // Owned.
	resolved_locale: string, // Owned by `arc.allocator`.
}

// A collator for `tag` at `sensitivity`. Fails where the browser makes none; the
// error text lives in temp memory. Returns memory from `allocator`, which must be
// that of the block it goes into; free it with `platform_collator_destroy`.
@(private)
platform_collator_make :: proc(
	tag: string,
	sensitivity: Sensitivity,
	allocator := context.allocator,
) -> (
	collator: Platform_Collator,
	err: Maybe(string),
) {
	// Unlike a `usage` of "search", see the contract in expression_locale.odin.
	strength: string
	switch {
	case !sensitivity.diacritics && !sensitivity.case_:
		strength = "base"
	case !sensitivity.diacritics:
		strength = "case"
	case !sensitivity.case_:
		strength = "accent"
	case:
		strength = "variant"
	}
	keywords := collation_keywords_parse(tag, context.temp_allocator)
	default, _ := default_locale_override()
	collation := keywords.collation.? or_else ""
	case_first: string
	if value, ok := keywords.case_first.?; ok {
		case_first = case_first_as_str(value)
	}
	numeric := i32(-1)
	if value, ok := keywords.numeric.?; ok {
		numeric = i32(value)
	}
	object := collator_make(tag, default, strength, collation, case_first, numeric)
	if object == 0 {
		return {}, last_error()
	}

	resolved, _ := support.js_text_take(collator_resolved(object), context.temp_allocator)
	language, _ := strings.split_iterator(&resolved, "\n")
	resolved_collation, _ := strings.split_iterator(&resolved, "\n")
	resolved_case_first, _ := strings.split_iterator(&resolved, "\n")
	honored: Collation_Keywords
	if collation != "" && resolved_collation == collation {
		honored.collation = collation
	}
	if case_first != "" && resolved_case_first == case_first {
		honored.case_first = keywords.case_first
	}
	if value, ok := keywords.numeric.?; ok && resolved == ("true" if value else "false") {
		honored.numeric = value
	}
	if extension := strings.index(language, "-u-"); extension >= 0 {
		language = language[:extension]
	}
	return Platform_Collator {
			arc = {allocator = allocator},
			collator = object,
			resolved_locale = collation_keywords_append_to(&honored, language, allocator),
		},
		nil
}

@(private)
platform_collator_compare :: proc(self: ^Platform_Collator, lhs, rhs: string) -> slice.Ordering {
	return slice.cmp(collator_compare(self.collator, lhs, rhs), 0)
}

@(private)
platform_collator_destroy :: proc(self: ^Platform_Collator) {
	mln_sys_web.object_destroy(&self.collator)
	delete(self.resolved_locale, self.allocator)
}

// Formats with an `Intl.NumberFormat` in the decimal, currency or unit style,
// which applies the default fraction limits itself. Returns memory from
// `allocator`; the error text lives in temp memory.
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
	kind: Number_Format_Style
	subject: string
	switch value in style {
	case Locale_Style_Decimal:
	case string:
		kind, subject = .Currency, value
	case Unit:
		unit := value
		identifier := strings.builder_make(context.temp_allocator)
		unit_format(&identifier, &unit)
		kind, subject = .Unit, strings.to_string(identifier)
	}
	limit :: proc(digits: Maybe(u8)) -> i32 {
		value, ok := digits.?
		return i32(value) if ok else -1
	}
	default, _ := default_locale_override()
	formatted := number_format(number, tag, default, kind, subject, limit(digits.min), limit(digits.max))
	ok: bool
	if text, ok = support.js_text_take(formatted, allocator); !ok {
		return "", last_error()
	}
	return text, nil
}
