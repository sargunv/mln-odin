// Package mln_third_party_unicode_properties has the general category of a
// character (https://www.unicode.org/reports/tr44/#General_Category_Values), as
// the unicode-properties crate 0.1.5 (MIT or Apache-2.0, and Unicode-3.0
// license) does. Its emoji properties are left out.
//
//	ch := '🦀' // U+1F980 CRAB
//	group := rune_general_category_group(ch) // .Symbol
package mln_third_party_unicode_properties

// Queries the most general classification of a character.
rune_general_category :: proc "contextless" (self: rune) -> General_Category {
	return general_category_of_char(self)
}

// Queries the grouping of the most general classification of a character.
rune_general_category_group :: proc "contextless" (self: rune) -> General_Category_Group {
	return general_category_group(rune_general_category(self))
}

// Whether the character is a cased letter: `.Uppercase_Letter`,
// `.Lowercase_Letter` or `.Titlecase_Letter`.
rune_is_letter_cased :: proc "contextless" (self: rune) -> bool {
	return general_category_is_letter_cased(rune_general_category(self))
}
