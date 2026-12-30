#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"

import "mln:support/testkit"

// The characters of `s`. The caller frees them.
u :: proc(s: string) -> [dynamic]rune {
	out := make([dynamic]rune)
	for c_ in s {
		append(&out, c_)
	}
	return out
}

@(test)
text__arabic__tests__letters_take_the_presentation_forms_of_their_joins :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		text:   string,
		shaped: string,
	}
	cases := [?]Case {
		{"اليَمَن\u200E\u200E", "ﺍﻟﻴﹷﻤﹷﻦ\u200E\u200E"},
		{"سلام۳۹", "ﺳﻼﻡ۳۹"},
		{
			"مكتبة الإسكندرية\u200E\u200E Maktabat al-Iskandarīyah",
			"ﻣﻜﺘﺒﺔ ﺍﻹﺳﻜﻨﺪﺭﻳﺔ\u200E\u200E Maktabat al-Iskandarīyah",
		},
		// A mark beyond the BMP doesn't break a join.
		{"ب\U000E0100ب", "\uFE91\U000E0100\uFE90"},
		{"ء", "\uFE80"},
		{"\uFE80", "\uFE80"},
		// Lam and alef with a mark between them.
		{"لَا", "\uFEFB\uFE76"},
		// A zero width non-joiner and a letter without forms break a join.
		{"ب\u200Cب", "\uFE8F\u200C\uFE8F"},
		{"ب\u0750ب", "\uFE8F\u0750\uFE8F"},
	}
	for case_ in cases {
		text := u(case_.text)
		defer delete(text)
		expected := u(case_.shaped)
		defer delete(expected)
		shaped := shape_arabic(text[:])
		testing.expectf(t, slice.equal(shaped, expected[:]), "%q: %v != %v", case_.text, shaped, expected)
	}
}

@(test)
text__arabic__tests__text_without_arabic_is_borrowed :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := u("Maktabat al-Iskandarīyah")
	defer delete(text)
	shaped := shape_arabic(text[:])
	// Text without Arabic comes back itself.
	testing.expect(t, raw_data(shaped) == raw_data(text) && len(shaped) == len(text))
}

// What stands between two behs that join each other but for it, and the two
// behs' forms, as an oracle gave them.
@(test)
port__text__arabic__what_stands_between_two_letters_joins_or_parts_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		middle: rune,
		shaped: [3]rune,
	}
	cases := [?]Case {
		// The format characters that don't join.
		{'\u0600', {'\uFE8F', '\u0600', '\uFE8F'}},
		{'\u0605', {'\uFE8F', '\u0605', '\uFE8F'}},
		{'\u06DD', {'\uFE8F', '\u06DD', '\uFE8F'}},
		{'\u0890', {'\uFE8F', '\u0890', '\uFE8F'}},
		{'\u0891', {'\uFE8F', '\u0891', '\uFE8F'}},
		{'\u08E2', {'\uFE8F', '\u08E2', '\uFE8F'}},
		{'\u180E', {'\uFE8F', '\u180E', '\uFE8F'}},
		{'\u200C', {'\uFE8F', '\u200C', '\uFE8F'}},
		{'\u2066', {'\uFE8F', '\u2066', '\uFE8F'}},
		{'\u2069', {'\uFE8F', '\u2069', '\uFE8F'}},
		{'\U000110BD', {'\uFE8F', '\U000110BD', '\uFE8F'}},
		{'\U000110CD', {'\uFE8F', '\U000110CD', '\uFE8F'}},
		// A letter beyond the BMP whose low 16 bits are beh's.
		{'\U00010628', {'\uFE8F', '\U00010628', '\uFE8F'}},
		// Transparent: a soft hyphen, an enclosing and a nonspacing mark.
		{'\u00AD', {'\uFE91', '\u00AD', '\uFE90'}},
		{'\u20DD', {'\uFE91', '\u20DD', '\uFE90'}},
		{'\u0670', {'\uFE91', '\u0670', '\uFE90'}},
		// Joining on both sides.
		{'\u0640', {'\uFE91', '\u0640', '\uFE90'}},
		{'\u200D', {'\uFE91', '\u200D', '\uFE90'}},
		// Marks with a form on a tatweel, and dammatan and kasratan without.
		{'\u064B', {'\uFE91', '\uFE71', '\uFE90'}},
		{'\u064C', {'\uFE91', '\uFE72', '\uFE90'}},
		{'\u064D', {'\uFE91', '\uFE74', '\uFE90'}},
		{'\u064E', {'\uFE91', '\uFE77', '\uFE90'}},
	}
	for &case_ in cases {
		text := [?]rune{'\u0628', case_.middle, '\u0628'}
		shaped := shape_arabic(text[:])
		testing.expectf(t, slice.equal(shaped, case_.shaped[:]), "U+%04X: %v", u32(case_.middle), shaped)
	}
}

@(test)
text__arabic__tests__visual_and_logical_joining_identify_connected_arabic_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Logical "الوطني": ا (isolated) | لـ + ـو (joined) | طـ + ـنـ + ـي (joined)
	testing.expect(t, !joins_logical_pair('ا', 'ل'))
	testing.expect(t, joins_logical_pair('ل', 'و'))
	testing.expect(t, !joins_logical_pair('و', 'ط'))
	testing.expect(t, joins_logical_pair('ط', 'ن'))
	testing.expect(t, joins_logical_pair('ن', 'ي'))

	visual := slice.clone(shape_arabic({'ا', 'ل', 'و', 'ط', 'ن', 'ي'}), context.temp_allocator)
	slice.reverse(visual)
	// Visual order: [ي(final), ن(medial), ط(initial), و(final), ل(initial), ا(isolated)]
	joins := [?]bool{true, true, false, true, false}
	if testing.expect_value(t, len(visual), len(joins) + 1) {
		for joined, i in joins {
			testing.expect_value(t, joins_visual_pair(visual[i], visual[i + 1]), joined)
		}
	}
}
