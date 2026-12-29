#+test
#+private file
package mln_style

import "core:testing"
import "mln:support"
import "mln:support/testkit"

@(test)
expression__locale__keywords__tests__collation_keywords_come_from_the_unicode_extension :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		keywords := collation_keywords_parse("de-DE-u-co-phonebk-kn")
		defer collation_keywords_destroy(&keywords)
		testing.expect_value(t, keywords.collation, Maybe(string)("phonebk"))
		testing.expect_value(t, keywords.numeric, Maybe(bool)(true))
		testing.expect_value(
			t,
			collation_keywords_append_to(&keywords, "de-DE", context.temp_allocator),
			"de-DE-u-co-phonebk-kn",
		)
	}

	{
		keywords := collation_keywords_parse("en-US-u-ca-buddhist-KF-Upper-kn-false-x-u-co-x")
		defer collation_keywords_destroy(&keywords)
		testing.expect_value(
			t,
			collation_keywords_append_to(&keywords, "en-US", context.temp_allocator),
			"en-US-u-kf-upper-kn-false",
		)
	}
	{
		keywords := collation_keywords_parse("en-US-u-kn-true")
		defer collation_keywords_destroy(&keywords)
		testing.expect_value(t, collation_keywords_append_to(&keywords, "en-US", context.temp_allocator), "en-US-u-kn")
	}
	{
		keywords := collation_keywords_parse("en-u-kf-sideways-kn-maybe")
		defer collation_keywords_destroy(&keywords)
		testing.expect_value(t, collation_keywords_append_to(&keywords, "en", context.temp_allocator), "en")
	}
	{
		keywords := collation_keywords_parse("en-a-co-xyz-u-co-big5han")
		defer collation_keywords_destroy(&keywords)
		testing.expect_value(t, keywords.collation, Maybe(string)("big5han"))
	}
	{
		keywords := collation_keywords_parse("en-co-phonebk")
		defer collation_keywords_destroy(&keywords)
		default_keywords := Collation_Keywords{}
		testing.expect(t, collation_keywords_equal(&keywords, &default_keywords))
	}
	{
		keywords := collation_keywords_parse("not a tag")
		defer collation_keywords_destroy(&keywords)
		default_keywords := Collation_Keywords{}
		testing.expect(t, collation_keywords_equal(&keywords, &default_keywords))
	}
}

// What malformed, repeated and foreign keywords give, and the hash of the
// result. The oracle wrote the values.
@(test)
port__expression__locale__keywords__match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		tag, appended: string,
		hash:          u64,
	} {
		{"", "en", 0xf9003207cf9e4d4c},
		{"en-US", "en", 0xf9003207cf9e4d4c},
		{"de-AT-u-kn", "en-u-kn", 0xcc0d05f2faac1db9},
		{"en-US-u-kn-false-co-phonebk", "en-u-co-phonebk-kn-false", 0x7219a380bd5919fe},
		{"de-DE-u-co-phonebk-kn", "en-u-co-phonebk-kn", 0xd7fe4415d325f550},
		{"not a tag", "en", 0xf9003207cf9e4d4c},
		{"en-u-ca-buddhist", "en", 0xf9003207cf9e4d4c},
		{"-", "en", 0xf9003207cf9e4d4c},
		{"en-US-x-u-kn", "en", 0xf9003207cf9e4d4c},
		{"de@collation=phonebook", "en", 0xf9003207cf9e4d4c},
		{"en-US-u-ca-buddhist-KF-Upper-kn-false-x-u-co-x", "en-u-kf-upper-kn-false", 0xf5ccb3bfb48ab0d7},
		{"en-u-co-abcdefghi", "en", 0xf9003207cf9e4d4c},
		{"en-u-co-a1b-cde-kf-false-kn-true", "en-u-co-a1b-cde-kf-false-kn", 0x1cb15ca60e0fec1b},
		{"en-u-co-\u00e9\u00e9", "en", 0xf9003207cf9e4d4c},
		{"en-u-kf-upper-lower-kf-lower", "en-u-kf-lower", 0xa5fffd73254f53b2},
		{"en--u-kn", "en-u-kn", 0xcc0d05f2faac1db9},
		{"en-u-kn-", "en-u-kn", 0xcc0d05f2faac1db9},
		{"u-kn", "en-u-kn", 0xcc0d05f2faac1db9},
		{"en-u-kn-t-kn", "en-u-kn", 0xcc0d05f2faac1db9},
		{"en-a-co-xyz-u-co-big5han", "en-u-co-big5han", 0xbe6c73ce2604c55f},
		{"en-u-abc-kn", "en-u-kn", 0xcc0d05f2faac1db9},
		{"EN_U_KN_FALSE", "en-u-kn-false", 0x65364cc4826f3550},
		{"en-u-co", "en", 0xf9003207cf9e4d4c},
		{"en-u-kf-sideways-kf-upper", "en-u-kf-upper", 0xdb3cdc20358b2d1a},
		{"K-u-kn", "en-u-kn", 0xcc0d05f2faac1db9},
		{"en-u-kn-true-false", "en", 0xf9003207cf9e4d4c},
		{"en-u-co-aaa-co-bbb", "en-u-co-aaa", 0xcd78cac3585805e7},
		{"en-u-kn-kn-false", "en-u-kn", 0xcc0d05f2faac1db9},
		{"en-u-co-a-foo", "en", 0xf9003207cf9e4d4c},
		{"en-u-kf-upper-kf-lower", "en-u-kf-upper", 0xdb3cdc20358b2d1a},
	}
	for c in cases {
		keywords := collation_keywords_parse(c.tag)
		defer collation_keywords_destroy(&keywords)
		appended := collation_keywords_append_to(&keywords, "en", context.temp_allocator)
		testing.expectf(t, appended == c.appended, "%s: %s", c.tag, appended)
		h := support.hasher_make()
		collation_keywords_hash(&keywords, &h)
		testing.expectf(t, support.hasher_finish(&h) == c.hash, "%s", c.tag)
		clone := collation_keywords_clone(&keywords)
		testing.expectf(t, collation_keywords_equal(&clone, &keywords), "%s", c.tag)
		collation_keywords_destroy(&clone)
	}
	a := Collation_Keywords {
		collation  = "x",
		case_first = .Upper,
		numeric    = true,
	}
	for b in ([]Collation_Keywords{{collation = "y", case_first = .Upper, numeric = true}, {collation = "x", case_first = .Lower, numeric = true}, {collation = "x", case_first = .Upper, numeric = false}, {collation = "x", case_first = .Upper}}) {
		b := b
		testing.expect(t, !collation_keywords_equal(&a, &b))
	}
}
