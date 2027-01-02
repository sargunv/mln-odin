#+test
#+private file
package mln_style

import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// A collator that can't be made fails the test.
collator :: proc(t: ^testing.T, locale: string, case_sensitive, diacritic_sensitive: bool) -> Locale_Collator {
	c, err := locale_collator_make(case_sensitive, diacritic_sensitive, locale)
	if err != nil {
		testing.fail_now(t, "collator")
	}
	return c
}

// `{c:?}`, in temp memory.
debug_text :: proc(c_: ^Locale_Collator) -> string {
	b := strings.builder_make(context.temp_allocator)
	locale_collator_debug_format(&b, c_)
	return strings.to_string(b)
}

@(test)
expression__locale__collator__tests__locale__sensitivity_selects_what_tells_strings_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	Case :: struct {
		case_sensitive:      bool,
		diacritic_sensitive: bool,
	}
	for s in ([]Case{{false, false}, {true, false}, {false, true}, {true, true}}) {
		c := collator(t, "en-US", s.case_sensitive, s.diacritic_sensitive)
		defer locale_collator_destroy(&c)
		testing.expectf(
			t,
			(platform_collator_compare(c.collator, "A", "a") == .Equal) == !s.case_sensitive,
			"%s",
			debug_text(&c),
		)
		testing.expectf(
			t,
			(platform_collator_compare(c.collator, "é", "e") == .Equal) == !s.diacritic_sensitive,
			"%s",
			debug_text(&c),
		)
		testing.expectf(t, platform_collator_compare(c.collator, "a", "b") == .Less, "%s", debug_text(&c))
	}
}

@(test)
expression__locale__collator__tests__locale__locale_and_extensions_select_the_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	Case :: struct {
		locale:   string,
		a, b:     string,
		expected: slice.Ordering,
	}
	cases := []Case {
		{"sv-SE", "ä", "z", .Greater},
		{"de-DE", "ä", "z", .Less},
		{"de-DE", "ä", "ae", .Less},
		{"en-US", "2", "10", .Greater},
		{"en-US-u-kn", "2", "10", .Less},
	}
	for c in cases {
		collator_ := collator(t, c.locale, false, false)
		defer locale_collator_destroy(&collator_)
		testing.expectf(t, platform_collator_compare(collator_.collator, c.a, c.b) == c.expected, "%v", c)
	}
}

@(test)
expression__locale__collator__tests__locale__resolved_locale_keeps_the_honored_extensions :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	// V8 resolves to the locale of its collation data, without the region that
	// doesn't change the order.
	swedish, german := "sv-SE", "de-DE-u-co-phonebk-kn"
	when ODIN_OS == .Darwin {
		german = "de-DE-u-kn"
	} else when ODIN_OS == .JS {
		swedish, german = "sv", "de-u-co-phonebk-kn"
	}
	default, err := locale_collator_make(false, false, nil)
	if err != nil {
		testing.fail_now(t, "collator")
	}
	defer locale_collator_destroy(&default)
	{
		c := collator(t, "sv-SE", false, false)
		defer locale_collator_destroy(&c)
		testing.expect_value(t, c.collator.resolved_locale, swedish)
	}
	{
		c := collator(t, "de-DE-u-co-phonebk-kn", false, false)
		defer locale_collator_destroy(&c)
		testing.expect_value(t, c.collator.resolved_locale, german)
	}
	{
		c := collator(t, "en-US-u-co-phonebk", false, false)
		defer locale_collator_destroy(&c)
		testing.expect_value(t, c.collator.resolved_locale, "en-US")
	}
	{
		c := collator(t, "en-u-ca-buddhist", false, false)
		defer locale_collator_destroy(&c)
		testing.expect_value(t, c.collator.resolved_locale, "en")
	}
	{
		c := collator(t, "xx-ZZ", false, false)
		defer locale_collator_destroy(&c)
		testing.expect_value(t, c.collator.resolved_locale, default.collator.resolved_locale)
	}
	{
		c := collator(t, "xx-ZZ", false, false)
		defer locale_collator_destroy(&c)
		testing.expect(t, locale_collator_equal(&c, &default))
	}
	{
		c := collator(t, "xx-ZZ", true, false)
		defer locale_collator_destroy(&c)
		testing.expect(t, !locale_collator_equal(&c, &default))
	}
}

@(test)
port__expression__locale__collator__differs_by_every_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	a := collator(t, "en-US", true, false)
	defer locale_collator_destroy(&a)
	testing.expect_value(
		t,
		debug_text(&a),
		`Collator { resolved_locale: "en-US", case_sensitive: true, diacritic_sensitive: false, .. }`,
	)
	clone := locale_collator_clone(&a)
	defer locale_collator_destroy(&clone)
	testing.expect(t, clone.collator == a.collator && locale_collator_equal(&a, &clone))
	others := [?]Locale_Collator {
		collator(t, "sv-SE", true, false),
		collator(t, "en-US", false, false),
		collator(t, "en-US", true, true),
	}
	for &other in others {
		testing.expect(t, !locale_collator_equal(&a, &other))
		locale_collator_destroy(&other)
	}
}

// The locale each tag resolves to.
@(test)
port__expression__locale__collator__resolves_a_tag_to_its_base :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, HAS_LOCALE_SERVICES, "locale services") {
		return
	}
	// Android's ICU takes no underscore in a tag, so this one names the default locale.
	underscored := "en-GB"
	when ODIN_PLATFORM_SUBTARGET == .Android {
		default := collator(t, "", false, false)
		defer locale_collator_destroy(&default)
		underscored = default.collator.resolved_locale
	}
	cases := [?][2]string {
		{"zh-Hant-TW", "zh-Hant-TW"},
		{"sr-Latn-RS", "sr-Latn-RS"},
		{"en-US-u-kn-false-co-phonebk", "en-US-u-kn-false"},
		{"en_GB", underscored},
		{"es-419", "es-419"},
		{"en-US-x-u-kn", "en-US"},
		{"th-TH-u-nu-thai", "th-TH"},
	}
	for c in cases {
		resolved := collator(t, c[0], false, false)
		defer locale_collator_destroy(&resolved)
		testing.expect_value(t, resolved.collator.resolved_locale, c[1])
	}
}
