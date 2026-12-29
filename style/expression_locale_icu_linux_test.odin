#+build linux
#+build !linux:android
#+test
#+private file
package mln_style

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import "mln:sys/icu"

// The system's ICU; a system without it fails the test.
system_icu :: proc(t: ^testing.T) -> ^icu.Api {
	api, problem := icu.load()
	if api == nil {
		testing.fail_now(t, problem)
	}
	return api
}

@(test)
expression__locale__icu4x__tests__environment_locale_follows_posix_precedence :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		all, category, lang: string,
		tag:                 string,
	}
	@(static) current: Case
	api := system_icu(t)
	for c in ([]Case{{tag = "en-US"}, {lang = "de_DE.UTF-8", tag = "de-DE"}, {category = "sv_SE", lang = "de_DE", tag = "sv-SE"}, {category = "sv_SE@euro", tag = "sv-SE"}, {all = "C.UTF-8", lang = "de_DE", tag = "en-US"}, {all = "POSIX", tag = "en-US"}, {all = "xx_ZZ", lang = "de_DE", tag = "en-US"}, {lang = "iw_IL", tag = "he-IL"}, {lang = "sr_RS.UTF-8@latin", tag = "sr-Latn-RS"}, {lang = "sr_Cyrl_RS@latin", tag = "sr-Latn-RS"}}) {
		current = c
		id := environment_locale(api, "LC_COLLATE", proc(name: cstring) -> string {
				switch name {
				case "LC_ALL":
					return current.all
				case "LC_COLLATE":
					return current.category
				case "LANG":
					return current.lang
				}
				return ""
			}, context.temp_allocator)
		tag, ok := icu.locale_to_tag(api, id, context.temp_allocator)
		testing.expect(t, ok)
		testing.expect_value(t, tag, c.tag)
	}
}

@(test)
expression__locale__icu4x__tests__unsupported_languages_take_the_default_language :: proc(t: ^testing.T) {
	testkit.begin(t)
	api := system_icu(t)
	resolve :: proc(api: ^icu.Api, requested: string) -> string {
		id := resolve_locale(api, requested, .Collate, context.temp_allocator)
		return icu.locale_to_tag(api, id, context.temp_allocator) or_else ""
	}
	default, _ := icu.locale_to_tag(api, category_default_locale(api, .Collate), context.temp_allocator)
	testing.expect(t, default != "")
	testing.expect_value(t, resolve(api, "sv-SE"), "sv-SE")
	testing.expect_value(t, resolve(api, "iw"), "he")
	testing.expect_value(t, resolve(api, ""), default)
	testing.expect_value(t, resolve(api, "xx-ZZ"), default)
	testing.expect_value(t, resolve(api, "xx-u-kn"), strings.concatenate({default, "-u-kn"}, context.temp_allocator))
	testing.expect_value(t, resolve(api, "not a tag"), default)
}

@(test)
expression__locale__collator__tests__collation_types_select_the_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	collator, err := platform_collator_make("de-DE-u-co-phonebk", {})
	testing.expect_value(t, err, nil)
	defer platform_collator_destroy(&collator)
	testing.expect_value(t, platform_collator_compare(&collator, "ä", "ae"), slice.Ordering.Equal)
}

// The search collation of a language isn't one that sorts.
@(test)
port__expression__locale__icu__a_search_collation_is_not_honored :: proc(t: ^testing.T) {
	testkit.begin(t)
	collator, err := platform_collator_make("de-DE-u-co-search-kn", {})
	testing.expect_value(t, err, nil)
	defer platform_collator_destroy(&collator)
	testing.expect_value(t, collator.resolved_locale, "de-DE-u-kn")
	testing.expect_value(t, platform_collator_compare(&collator, "ä", "ae"), slice.Ordering.Less)
}

@(test)
port__expression__locale__icu__numbers_format_in_the_locale :: proc(t: ^testing.T) {
	testkit.begin(t)
	inf := math.inf_f64(1)
	cases := [?]struct {
		number:   f64,
		tag:      string,
		style:    Locale_Style,
		min, max: Maybe(u8),
		text:     string,
	} {
		{1234567.891, "de-DE", Locale_Style_Decimal{}, nil, nil, "1.234.567,891"},
		{1234567.891, "de-DE", Locale_Style_Decimal{}, 4, nil, "1.234.567,8910"},
		{1234567.891, "de-DE", Locale_Style_Decimal{}, nil, 0, "1.234.568"},
		{1234567.891, "hi-IN", Locale_Style_Decimal{}, 2, 100, "12,34,567.891"},
		{1234567.891, "de-DE", "EUR", nil, nil, "1.234.567,89\u00a0€"},
		{1234567.891, "de-DE", "JPY", nil, nil, "1.234.568\u00a0¥"},
		{1234567.891, "de-DE", "JPY", 4, nil, "1.234.567,8910\u00a0¥"},
		{12.345, "en-US", "BHD", nil, nil, "BHD\u00a012.345"},
		{2.5, "en-US", Locale_Style_Decimal{}, nil, 0, "2"},
		{-0.0, "en-US", Locale_Style_Decimal{}, nil, nil, "-0"},
		{-inf, "en-US", Locale_Style_Decimal{}, nil, nil, "-∞"},
		{-inf, "en-US", "USD", nil, nil, "-$∞"},
		{-math.nan_f64(), "en-US", Locale_Style_Decimal{}, nil, nil, "NaN"},
		{12.345, "en-US", Unit{unit = "percent"}, nil, nil, "12.345%"},
		{12.345, "en-US", Unit{unit = "celsius"}, nil, nil, "12.345°C"},
		{12.345, "en-US", Unit{unit = "day"}, nil, nil, "12.345 days"},
		{12.345, "en-US", Unit{unit = "kilometer", per = "hour"}, nil, nil, "12.345 km/h"},
		{12.345, "en-US", Unit{unit = "mile-scandinavian", per = "hour"}, nil, nil, "12.345 smi/h"},
	}
	for c in cases {
		digits, digits_err := fraction_digits_make(c.min, c.max)
		testing.expect_value(t, digits_err, nil)
		text, err := platform_format_number(c.number, c.tag, c.style, digits)
		defer delete(text)
		testing.expectf(t, err == nil && text == c.text, "%v %s %v: %s %v", c.number, c.tag, c.style, text, err)
	}
}

// ICU has short names for every unit of `number-format`.
@(test)
port__expression__locale__icu__every_unit_formats :: proc(t: ^testing.T) {
	testkit.begin(t)
	for name in simple_units {
		for per in ([]Maybe(string){nil, "second"}) {
			text, err := platform_format_number(12.345, "en-US", Unit{unit = name, per = per}, {})
			defer delete(text)
			testing.expectf(t, err == nil && strings.has_prefix(text, "12.345"), "%s: %s %v", name, text, err)
		}
	}
}

@(test)
port__expression__locale__icu__without_icu_strings_compare_by_code_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	folded := code_point_collator_make({})
	defer platform_collator_destroy(&folded)
	exact := code_point_collator_make({case_ = true, diacritics = true})
	defer platform_collator_destroy(&exact)
	testing.expect_value(t, folded.resolved_locale, "und")
	testing.expect_value(t, platform_collator_compare(&folded, "É", "é"), slice.Ordering.Equal)
	testing.expect_value(t, platform_collator_compare(&exact, "É", "é"), slice.Ordering.Less)
	testing.expect_value(t, platform_collator_compare(&folded, "é", "z"), slice.Ordering.Greater)
	testing.expect_value(t, platform_collator_compare(&folded, "a", "AB"), slice.Ordering.Less)
	testing.expect_value(t, platform_collator_compare(&exact, "a", "B"), slice.Ordering.Greater)
}

@(test)
port__expression__locale__icu__without_icu_numbers_format_plainly :: proc(t: ^testing.T) {
	testkit.begin(t)
	inf := math.inf_f64(1)
	cases := [?]struct {
		number:   f64,
		style:    Locale_Style,
		min, max: Maybe(u8),
		text:     string,
	} {
		{1234567.891, Locale_Style_Decimal{}, nil, nil, "1234567.891"},
		{1234567.891, Locale_Style_Decimal{}, 4, nil, "1234567.8910"},
		{1200, Locale_Style_Decimal{}, nil, nil, "1200"},
		{1200, Locale_Style_Decimal{}, nil, 0, "1200"},
		{-0.0, Locale_Style_Decimal{}, nil, nil, "-0"},
		{-1234.5, "USD", nil, nil, "-USD 1234.50"},
		{inf, "USD", nil, nil, "USD ∞"},
		{math.nan_f64(), Locale_Style_Decimal{}, nil, nil, "NaN"},
		{12.345, Unit{unit = "percent"}, nil, nil, "12.345%"},
		{12.345, Unit{unit = "kilometer", per = "hour"}, nil, 1, "12.3 kilometer-per-hour"},
		{math.F64_MAX, Locale_Style_Decimal{}, 100, 100, ""},
	}
	for c in cases {
		digits, digits_err := fraction_digits_make(c.min, c.max)
		testing.expect_value(t, digits_err, nil)
		text := format_number_without_locale(c.number, c.style, digits)
		defer delete(text)
		if c.text == "" {
			testing.expect_value(t, len(text), 309 + 1 + 100)
			continue
		}
		testing.expect_value(t, text, c.text)
	}
}

// Without ICU the library starts, and `collator` and `number-format` still give a
// result.
@(test)
port__expression__locale__icu__without_icu_the_services_fall_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.in_child_run() {
		names := make([dynamic]string, context.temp_allocator)
		for version in 62 ..< 100 {
			append(&names, fmt.tprintf("libicui18n.so.%d", version))
		}
		hidden := testkit.hidden_libraries(t, names[:])
		run, ran := testkit.child_run(
			t,
			{"mln_style.port__expression__locale__icu__without_icu_the_services_fall_back"},
			{hidden},
		)
		if ran {
			testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
		}
		return
	}
	_, problem := icu.load()
	testing.expect(t, problem != "")
	collator, collator_err := platform_collator_make("de-DE", {})
	testing.expect_value(t, collator_err, nil)
	defer platform_collator_destroy(&collator)
	testing.expect_value(t, collator.resolved_locale, "und")
	testing.expect_value(t, platform_collator_compare(&collator, "ä", "z"), slice.Ordering.Greater)
	text, err := platform_format_number(1234.5, "de-DE", "EUR", {})
	defer delete(text)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, text, "EUR 1234.50")
}
