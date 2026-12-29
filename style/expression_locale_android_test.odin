#+build linux:android
#+test
#+private file
package mln_style

import "core:math"
import "core:slice"
import "core:strings"
import "core:sys/android"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import "mln:sys/jni"

@(test)
port__expression__locale__android__collation_types_select_the_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	collator, err := platform_collator_make("de-DE-u-co-phonebk", {})
	testing.expect_value(t, err, nil)
	defer platform_collator_destroy(&collator)
	testing.expect_value(t, collator.resolved_locale, "de-DE-u-co-phonebk")
	testing.expect_value(t, platform_collator_compare(&collator, "ä", "ae"), slice.Ordering.Equal)
}

// Swedish has no phone book order.
@(test)
port__expression__locale__android__a_collation_type_the_language_lacks_is_left_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	collator, err := platform_collator_make("sv-SE-u-co-phonebk-kn", {})
	testing.expect_value(t, err, nil)
	defer platform_collator_destroy(&collator)
	testing.expect_value(t, collator.resolved_locale, "sv-SE-u-kn")
	testing.expect_value(t, platform_collator_compare(&collator, "2", "10"), slice.Ordering.Less)
}

// The languages without data take the default locale.
@(test)
port__expression__locale__android__unsupported_languages_take_the_default_locale :: proc(t: ^testing.T) {
	testkit.begin(t)
	default, err := platform_collator_make("", {})
	testing.expect_value(t, err, nil)
	defer platform_collator_destroy(&default)
	testing.expect(t, default.resolved_locale != "")
	for tag in ([]string{"xx-ZZ", "not a tag"}) {
		collator, collator_err := platform_collator_make(tag, {})
		testing.expect_value(t, collator_err, nil)
		defer platform_collator_destroy(&collator)
		testing.expect_value(t, collator.resolved_locale, default.resolved_locale)
	}
}

Number_Case :: struct {
	number:   f64,
	tag:      string,
	style:    Locale_Style,
	min, max: Maybe(u8),
	text:     string,
}

@(rodata)
number_cases := [?]Number_Case {
	{1234567.891, "de-DE", Locale_Style_Decimal{}, nil, nil, "1.234.567,891"},
	{1234567.891, "de-DE", Locale_Style_Decimal{}, 4, nil, "1.234.567,8910"},
	{1234567.891, "de-DE", Locale_Style_Decimal{}, nil, 0, "1.234.568"},
	{1234567.891, "hi-IN", Locale_Style_Decimal{}, 2, 100, "12,34,567.891"},
	{1234567.891, "de-DE", "EUR", nil, nil, "1.234.567,89\u00a0€"},
	{1234567.891, "de-DE", "JPY", nil, nil, "1.234.568\u00a0¥"},
	{12.345, "en-US", "BHD", nil, nil, "BHD\u00a012.345"},
	{2.5, "en-US", Locale_Style_Decimal{}, nil, 0, "2"},
	{-0.0, "en-US", Locale_Style_Decimal{}, nil, nil, "-0"},
	{math.INF_F64, "en-US", "USD", nil, nil, "$∞"},
	{math.INF_F64, "en-US", Locale_Style_Decimal{}, nil, nil, "∞"},
	{12.345, "en-US", Unit{unit = "percent"}, nil, nil, "12.345%"},
	{12.345, "en-US", Unit{unit = "celsius"}, nil, nil, "12.345°C"},
	{12.345, "en-US", Unit{unit = "day"}, nil, nil, "12.345 days"},
	{12.345, "en-US", Unit{unit = "kilometer", per = "hour"}, nil, nil, "12.345 km/h"},
	{12.345, "en-US", Unit{unit = "mile-scandinavian", per = "hour"}, nil, nil, "12.345 smi/h"},
}

@(test)
port__expression__locale__android__numbers_format_in_the_locale :: proc(t: ^testing.T) {
	testkit.begin(t)
	for c in number_cases {
		digits, digits_err := fraction_digits_make(c.min, c.max)
		testing.expect_value(t, digits_err, nil)
		// A second time with the formatter that the first one left.
		for _ in 0 ..< 2 {
			text, err := platform_format_number(c.number, c.tag, c.style, digits)
			defer delete(text)
			testing.expectf(t, err == nil && text == c.text, "%v %s %v: %s %v", c.number, c.tag, c.style, text, err)
		}
	}
}

Create :: #type proc(
	env: jni.Env,
	locale: jni.Object,
	style: Locale_Style,
	digits: Fraction_Digits,
	allocator := context.allocator,
) -> (
	^Formatter,
	Failure,
)

// `NumberFormat`, which formats on API level 29, on whatever level this is.
@(test)
port__expression__locale__android__number_format_formats_as_number_formatter_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	env, attach_err := jni.begin()
	if !testing.expect_value(t, attach_err, nil) do return
	defer jni.end(env)
	creates := [?]Create{number_format_create, number_formatter_create}
	for create in creates[:2 if android.android_get_device_api_level() >= 30 else 1] {
		for c in number_cases {
			digits, digits_err := fraction_digits_make(c.min, c.max)
			testing.expect_value(t, digits_err, nil)
			locale, locale_err := jni.call_static(
				env,
				"android/icu/util/ULocale",
				"forLanguageTag",
				"(Ljava/lang/String;)Landroid/icu/util/ULocale;",
				{l = jni.new_string(env, c.tag) or_else nil},
			)
			testing.expect_value(t, locale_err, nil)
			formatter, failure := create(env, locale, c.style, digits)
			if !testing.expect_value(t, failure, nil) do continue
			defer support.arc_release(formatter)
			text, err := formatter_format(env, formatter, c.number)
			defer delete(text)
			testing.expectf(t, err == nil && text == c.text, "%v %s %v: %s %v", c.number, c.tag, c.style, text, err)
		}
	}
}

// ICU has short names for every unit of `number-format`. API level 29 hides the
// petabyte and the percentage from an app, which gets an error, and not from the
// device's shell.
@(test)
port__expression__locale__android__every_unit_formats :: proc(t: ^testing.T) {
	testkit.begin(t)
	level := android.android_get_device_api_level()
	for name in simple_units {
		for per in ([]Maybe(string){nil, "second"}) {
			text, err := platform_format_number(12.345, "en-US", Unit{unit = name, per = per}, {})
			defer delete(text)
			if problem, failed := err.?; failed && level < 30 && (name == "petabyte" || name == "percent") {
				testing.expectf(t, strings.has_suffix(problem, " can't be formatted on this platform"), "%s", problem)
				continue
			}
			testing.expectf(t, err == nil && strings.has_prefix(text, "12.345"), "%s: %s %v", name, text, err)
		}
	}
}
