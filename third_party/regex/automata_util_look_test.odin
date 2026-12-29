#+test
#+private file
package mln_third_party_regex

// The answers of regex-automata 0.4.19 are in testdata/nfa, whose README says
// how they are made.

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// Whether `look` matches at `at`, with the default line terminator.
testlook :: proc(look: Look, haystack: string, at: int) -> bool {
	m := LOOK_MATCHER_DEFAULT
	return look_matcher_matches_inline(&m, look, haystack, at)
}

@(test)
port__util__look__tests__look_matches_start_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Start_LF

	testing.expect(t, testlook(look, "", 0))
	testing.expect(t, testlook(look, "\n", 0))
	testing.expect(t, testlook(look, "\n", 1))
	testing.expect(t, testlook(look, "a", 0))
	testing.expect(t, testlook(look, "\na", 1))

	testing.expect(t, !testlook(look, "a", 1))
	testing.expect(t, !testlook(look, "a\na", 1))
}

@(test)
port__util__look__tests__look_matches_end_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.End_LF

	testing.expect(t, testlook(look, "", 0))
	testing.expect(t, testlook(look, "\n", 1))
	testing.expect(t, testlook(look, "\na", 0))
	testing.expect(t, testlook(look, "\na", 2))
	testing.expect(t, testlook(look, "a\na", 1))

	testing.expect(t, !testlook(look, "a", 0))
	testing.expect(t, !testlook(look, "\na", 1))
	testing.expect(t, !testlook(look, "a\na", 0))
	testing.expect(t, !testlook(look, "a\na", 2))
}

@(test)
port__util__look__tests__look_matches_start_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Start

	testing.expect(t, testlook(look, "", 0))
	testing.expect(t, testlook(look, "\n", 0))
	testing.expect(t, testlook(look, "a", 0))

	testing.expect(t, !testlook(look, "\n", 1))
	testing.expect(t, !testlook(look, "\na", 1))
	testing.expect(t, !testlook(look, "a", 1))
	testing.expect(t, !testlook(look, "a\na", 1))
}

@(test)
port__util__look__tests__look_matches_end_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.End

	testing.expect(t, testlook(look, "", 0))
	testing.expect(t, testlook(look, "\n", 1))
	testing.expect(t, testlook(look, "\na", 2))

	testing.expect(t, !testlook(look, "\na", 0))
	testing.expect(t, !testlook(look, "a\na", 1))
	testing.expect(t, !testlook(look, "a", 0))
	testing.expect(t, !testlook(look, "\na", 1))
	testing.expect(t, !testlook(look, "a\na", 0))
	testing.expect(t, !testlook(look, "a\na", 2))
}

@(test)
port__util__look__tests__look_matches_word_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_Unicode

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, testlook(look, "a", 0))
	testing.expect(t, testlook(look, "a", 1))
	testing.expect(t, testlook(look, "a ", 1))
	testing.expect(t, testlook(look, " a ", 1))
	testing.expect(t, testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint.
	testing.expect(t, testlook(look, "𝛃", 0))
	testing.expect(t, testlook(look, "𝛃", 4))
	testing.expect(t, testlook(look, "𝛃 ", 4))
	testing.expect(t, testlook(look, " 𝛃 ", 1))
	testing.expect(t, testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints.
	testing.expect(t, testlook(look, "𝛃𐆀", 0))
	testing.expect(t, testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, !testlook(look, "", 0))
	testing.expect(t, !testlook(look, "ab", 1))
	testing.expect(t, !testlook(look, "a ", 2))
	testing.expect(t, !testlook(look, " a ", 0))
	testing.expect(t, !testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, !testlook(look, "𝛃b", 4))
	testing.expect(t, !testlook(look, "𝛃 ", 5))
	testing.expect(t, !testlook(look, " 𝛃 ", 0))
	testing.expect(t, !testlook(look, " 𝛃 ", 6))
	testing.expect(t, !testlook(look, "𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃", 2))
	testing.expect(t, !testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints.
	testing.expect(t, !testlook(look, "𝛃𐆀", 1))
	testing.expect(t, !testlook(look, "𝛃𐆀", 2))
	testing.expect(t, !testlook(look, "𝛃𐆀", 3))
	testing.expect(t, !testlook(look, "𝛃𐆀", 5))
	testing.expect(t, !testlook(look, "𝛃𐆀", 6))
	testing.expect(t, !testlook(look, "𝛃𐆀", 7))
	testing.expect(t, !testlook(look, "𝛃𐆀", 8))
}

@(test)
port__util__look__tests__look_matches_word_ascii :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_Ascii

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, testlook(look, "a", 0))
	testing.expect(t, testlook(look, "a", 1))
	testing.expect(t, testlook(look, "a ", 1))
	testing.expect(t, testlook(look, " a ", 1))
	testing.expect(t, testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint. Since this is
	// an ASCII word boundary, none of these match.
	testing.expect(t, !testlook(look, "𝛃", 0))
	testing.expect(t, !testlook(look, "𝛃", 4))
	testing.expect(t, !testlook(look, "𝛃 ", 4))
	testing.expect(t, !testlook(look, " 𝛃 ", 1))
	testing.expect(t, !testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints. Again, since
	// this is an ASCII word boundary, none of these match.
	testing.expect(t, !testlook(look, "𝛃𐆀", 0))
	testing.expect(t, !testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, !testlook(look, "", 0))
	testing.expect(t, !testlook(look, "ab", 1))
	testing.expect(t, !testlook(look, "a ", 2))
	testing.expect(t, !testlook(look, " a ", 0))
	testing.expect(t, !testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, testlook(look, "𝛃b", 4))
	testing.expect(t, !testlook(look, "𝛃 ", 5))
	testing.expect(t, !testlook(look, " 𝛃 ", 0))
	testing.expect(t, !testlook(look, " 𝛃 ", 6))
	testing.expect(t, !testlook(look, "𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃", 2))
	testing.expect(t, !testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints.
	testing.expect(t, !testlook(look, "𝛃𐆀", 1))
	testing.expect(t, !testlook(look, "𝛃𐆀", 2))
	testing.expect(t, !testlook(look, "𝛃𐆀", 3))
	testing.expect(t, !testlook(look, "𝛃𐆀", 5))
	testing.expect(t, !testlook(look, "𝛃𐆀", 6))
	testing.expect(t, !testlook(look, "𝛃𐆀", 7))
	testing.expect(t, !testlook(look, "𝛃𐆀", 8))
}

@(test)
port__util__look__tests__look_matches_word_unicode_negate :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_Unicode_Negate

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, !testlook(look, "a", 0))
	testing.expect(t, !testlook(look, "a", 1))
	testing.expect(t, !testlook(look, "a ", 1))
	testing.expect(t, !testlook(look, " a ", 1))
	testing.expect(t, !testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint.
	testing.expect(t, !testlook(look, "𝛃", 0))
	testing.expect(t, !testlook(look, "𝛃", 4))
	testing.expect(t, !testlook(look, "𝛃 ", 4))
	testing.expect(t, !testlook(look, " 𝛃 ", 1))
	testing.expect(t, !testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints.
	testing.expect(t, !testlook(look, "𝛃𐆀", 0))
	testing.expect(t, !testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, testlook(look, "", 0))
	testing.expect(t, testlook(look, "ab", 1))
	testing.expect(t, testlook(look, "a ", 2))
	testing.expect(t, testlook(look, " a ", 0))
	testing.expect(t, testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, testlook(look, "𝛃b", 4))
	testing.expect(t, testlook(look, "𝛃 ", 5))
	testing.expect(t, testlook(look, " 𝛃 ", 0))
	testing.expect(t, testlook(look, " 𝛃 ", 6))
	// These don't match because they could otherwise return an offset that
	// splits the UTF-8 encoding of a codepoint.
	testing.expect(t, !testlook(look, "𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃", 2))
	testing.expect(t, !testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints. These also don't
	// match because they could otherwise return an offset that splits the
	// UTF-8 encoding of a codepoint.
	testing.expect(t, !testlook(look, "𝛃𐆀", 1))
	testing.expect(t, !testlook(look, "𝛃𐆀", 2))
	testing.expect(t, !testlook(look, "𝛃𐆀", 3))
	testing.expect(t, !testlook(look, "𝛃𐆀", 5))
	testing.expect(t, !testlook(look, "𝛃𐆀", 6))
	testing.expect(t, !testlook(look, "𝛃𐆀", 7))
	// But this one does, since 𐆀 isn't a word codepoint, and 8 is the end
	// of the haystack. So the "end" of the haystack isn't a word and 𐆀
	// isn't a word, thus, \B matches.
	testing.expect(t, testlook(look, "𝛃𐆀", 8))
}

@(test)
port__util__look__tests__look_matches_word_ascii_negate :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_Ascii_Negate

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, !testlook(look, "a", 0))
	testing.expect(t, !testlook(look, "a", 1))
	testing.expect(t, !testlook(look, "a ", 1))
	testing.expect(t, !testlook(look, " a ", 1))
	testing.expect(t, !testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint. Since this is
	// an ASCII word boundary, none of these match.
	testing.expect(t, testlook(look, "𝛃", 0))
	testing.expect(t, testlook(look, "𝛃", 4))
	testing.expect(t, testlook(look, "𝛃 ", 4))
	testing.expect(t, testlook(look, " 𝛃 ", 1))
	testing.expect(t, testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints. Again, since
	// this is an ASCII word boundary, none of these match.
	testing.expect(t, testlook(look, "𝛃𐆀", 0))
	testing.expect(t, testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, testlook(look, "", 0))
	testing.expect(t, testlook(look, "ab", 1))
	testing.expect(t, testlook(look, "a ", 2))
	testing.expect(t, testlook(look, " a ", 0))
	testing.expect(t, testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, !testlook(look, "𝛃b", 4))
	testing.expect(t, testlook(look, "𝛃 ", 5))
	testing.expect(t, testlook(look, " 𝛃 ", 0))
	testing.expect(t, testlook(look, " 𝛃 ", 6))
	testing.expect(t, testlook(look, "𝛃", 1))
	testing.expect(t, testlook(look, "𝛃", 2))
	testing.expect(t, testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints.
	testing.expect(t, testlook(look, "𝛃𐆀", 1))
	testing.expect(t, testlook(look, "𝛃𐆀", 2))
	testing.expect(t, testlook(look, "𝛃𐆀", 3))
	testing.expect(t, testlook(look, "𝛃𐆀", 5))
	testing.expect(t, testlook(look, "𝛃𐆀", 6))
	testing.expect(t, testlook(look, "𝛃𐆀", 7))
	testing.expect(t, testlook(look, "𝛃𐆀", 8))
}

@(test)
port__util__look__tests__look_matches_word_start_ascii :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_Start_Ascii

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, testlook(look, "a", 0))
	testing.expect(t, !testlook(look, "a", 1))
	testing.expect(t, !testlook(look, "a ", 1))
	testing.expect(t, testlook(look, " a ", 1))
	testing.expect(t, !testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint. Since this is
	// an ASCII word boundary, none of these match.
	testing.expect(t, !testlook(look, "𝛃", 0))
	testing.expect(t, !testlook(look, "𝛃", 4))
	testing.expect(t, !testlook(look, "𝛃 ", 4))
	testing.expect(t, !testlook(look, " 𝛃 ", 1))
	testing.expect(t, !testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints. Again, since
	// this is an ASCII word boundary, none of these match.
	testing.expect(t, !testlook(look, "𝛃𐆀", 0))
	testing.expect(t, !testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, !testlook(look, "", 0))
	testing.expect(t, !testlook(look, "ab", 1))
	testing.expect(t, !testlook(look, "a ", 2))
	testing.expect(t, !testlook(look, " a ", 0))
	testing.expect(t, !testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, testlook(look, "𝛃b", 4))
	testing.expect(t, !testlook(look, "b𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃 ", 5))
	testing.expect(t, !testlook(look, " 𝛃 ", 0))
	testing.expect(t, !testlook(look, " 𝛃 ", 6))
	testing.expect(t, !testlook(look, "𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃", 2))
	testing.expect(t, !testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints.
	testing.expect(t, !testlook(look, "𝛃𐆀", 1))
	testing.expect(t, !testlook(look, "𝛃𐆀", 2))
	testing.expect(t, !testlook(look, "𝛃𐆀", 3))
	testing.expect(t, !testlook(look, "𝛃𐆀", 5))
	testing.expect(t, !testlook(look, "𝛃𐆀", 6))
	testing.expect(t, !testlook(look, "𝛃𐆀", 7))
	testing.expect(t, !testlook(look, "𝛃𐆀", 8))
}

@(test)
port__util__look__tests__look_matches_word_end_ascii :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_End_Ascii

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, !testlook(look, "a", 0))
	testing.expect(t, testlook(look, "a", 1))
	testing.expect(t, testlook(look, "a ", 1))
	testing.expect(t, !testlook(look, " a ", 1))
	testing.expect(t, testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint. Since this is
	// an ASCII word boundary, none of these match.
	testing.expect(t, !testlook(look, "𝛃", 0))
	testing.expect(t, !testlook(look, "𝛃", 4))
	testing.expect(t, !testlook(look, "𝛃 ", 4))
	testing.expect(t, !testlook(look, " 𝛃 ", 1))
	testing.expect(t, !testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints. Again, since
	// this is an ASCII word boundary, none of these match.
	testing.expect(t, !testlook(look, "𝛃𐆀", 0))
	testing.expect(t, !testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, !testlook(look, "", 0))
	testing.expect(t, !testlook(look, "ab", 1))
	testing.expect(t, !testlook(look, "a ", 2))
	testing.expect(t, !testlook(look, " a ", 0))
	testing.expect(t, !testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, !testlook(look, "𝛃b", 4))
	testing.expect(t, testlook(look, "b𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃 ", 5))
	testing.expect(t, !testlook(look, " 𝛃 ", 0))
	testing.expect(t, !testlook(look, " 𝛃 ", 6))
	testing.expect(t, !testlook(look, "𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃", 2))
	testing.expect(t, !testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints.
	testing.expect(t, !testlook(look, "𝛃𐆀", 1))
	testing.expect(t, !testlook(look, "𝛃𐆀", 2))
	testing.expect(t, !testlook(look, "𝛃𐆀", 3))
	testing.expect(t, !testlook(look, "𝛃𐆀", 5))
	testing.expect(t, !testlook(look, "𝛃𐆀", 6))
	testing.expect(t, !testlook(look, "𝛃𐆀", 7))
	testing.expect(t, !testlook(look, "𝛃𐆀", 8))
}

@(test)
port__util__look__tests__look_matches_word_start_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_Start_Unicode

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, testlook(look, "a", 0))
	testing.expect(t, !testlook(look, "a", 1))
	testing.expect(t, !testlook(look, "a ", 1))
	testing.expect(t, testlook(look, " a ", 1))
	testing.expect(t, !testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint.
	testing.expect(t, testlook(look, "𝛃", 0))
	testing.expect(t, !testlook(look, "𝛃", 4))
	testing.expect(t, !testlook(look, "𝛃 ", 4))
	testing.expect(t, testlook(look, " 𝛃 ", 1))
	testing.expect(t, !testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints.
	testing.expect(t, testlook(look, "𝛃𐆀", 0))
	testing.expect(t, !testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, !testlook(look, "", 0))
	testing.expect(t, !testlook(look, "ab", 1))
	testing.expect(t, !testlook(look, "a ", 2))
	testing.expect(t, !testlook(look, " a ", 0))
	testing.expect(t, !testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, !testlook(look, "𝛃b", 4))
	testing.expect(t, !testlook(look, "b𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃 ", 5))
	testing.expect(t, !testlook(look, " 𝛃 ", 0))
	testing.expect(t, !testlook(look, " 𝛃 ", 6))
	testing.expect(t, !testlook(look, "𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃", 2))
	testing.expect(t, !testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints.
	testing.expect(t, !testlook(look, "𝛃𐆀", 1))
	testing.expect(t, !testlook(look, "𝛃𐆀", 2))
	testing.expect(t, !testlook(look, "𝛃𐆀", 3))
	testing.expect(t, !testlook(look, "𝛃𐆀", 5))
	testing.expect(t, !testlook(look, "𝛃𐆀", 6))
	testing.expect(t, !testlook(look, "𝛃𐆀", 7))
	testing.expect(t, !testlook(look, "𝛃𐆀", 8))
}

@(test)
port__util__look__tests__look_matches_word_end_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_End_Unicode

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, !testlook(look, "a", 0))
	testing.expect(t, testlook(look, "a", 1))
	testing.expect(t, testlook(look, "a ", 1))
	testing.expect(t, !testlook(look, " a ", 1))
	testing.expect(t, testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint.
	testing.expect(t, !testlook(look, "𝛃", 0))
	testing.expect(t, testlook(look, "𝛃", 4))
	testing.expect(t, testlook(look, "𝛃 ", 4))
	testing.expect(t, !testlook(look, " 𝛃 ", 1))
	testing.expect(t, testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints.
	testing.expect(t, !testlook(look, "𝛃𐆀", 0))
	testing.expect(t, testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, !testlook(look, "", 0))
	testing.expect(t, !testlook(look, "ab", 1))
	testing.expect(t, !testlook(look, "a ", 2))
	testing.expect(t, !testlook(look, " a ", 0))
	testing.expect(t, !testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, !testlook(look, "𝛃b", 4))
	testing.expect(t, !testlook(look, "b𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃 ", 5))
	testing.expect(t, !testlook(look, " 𝛃 ", 0))
	testing.expect(t, !testlook(look, " 𝛃 ", 6))
	testing.expect(t, !testlook(look, "𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃", 2))
	testing.expect(t, !testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints.
	testing.expect(t, !testlook(look, "𝛃𐆀", 1))
	testing.expect(t, !testlook(look, "𝛃𐆀", 2))
	testing.expect(t, !testlook(look, "𝛃𐆀", 3))
	testing.expect(t, !testlook(look, "𝛃𐆀", 5))
	testing.expect(t, !testlook(look, "𝛃𐆀", 6))
	testing.expect(t, !testlook(look, "𝛃𐆀", 7))
	testing.expect(t, !testlook(look, "𝛃𐆀", 8))
}

@(test)
port__util__look__tests__look_matches_word_start_half_ascii :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_Start_Half_Ascii

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, testlook(look, "a", 0))
	testing.expect(t, !testlook(look, "a", 1))
	testing.expect(t, !testlook(look, "a ", 1))
	testing.expect(t, testlook(look, " a ", 1))
	testing.expect(t, !testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint. Since this is
	// an ASCII word boundary, none of these match.
	testing.expect(t, testlook(look, "𝛃", 0))
	testing.expect(t, testlook(look, "𝛃", 4))
	testing.expect(t, testlook(look, "𝛃 ", 4))
	testing.expect(t, testlook(look, " 𝛃 ", 1))
	testing.expect(t, testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints. Again, since
	// this is an ASCII word boundary, none of these match.
	testing.expect(t, testlook(look, "𝛃𐆀", 0))
	testing.expect(t, testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, testlook(look, "", 0))
	testing.expect(t, !testlook(look, "ab", 1))
	testing.expect(t, testlook(look, "a ", 2))
	testing.expect(t, testlook(look, " a ", 0))
	testing.expect(t, testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, testlook(look, "𝛃b", 4))
	testing.expect(t, !testlook(look, "b𝛃", 1))
	testing.expect(t, testlook(look, "𝛃 ", 5))
	testing.expect(t, testlook(look, " 𝛃 ", 0))
	testing.expect(t, testlook(look, " 𝛃 ", 6))
	testing.expect(t, testlook(look, "𝛃", 1))
	testing.expect(t, testlook(look, "𝛃", 2))
	testing.expect(t, testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints.
	testing.expect(t, testlook(look, "𝛃𐆀", 1))
	testing.expect(t, testlook(look, "𝛃𐆀", 2))
	testing.expect(t, testlook(look, "𝛃𐆀", 3))
	testing.expect(t, testlook(look, "𝛃𐆀", 5))
	testing.expect(t, testlook(look, "𝛃𐆀", 6))
	testing.expect(t, testlook(look, "𝛃𐆀", 7))
	testing.expect(t, testlook(look, "𝛃𐆀", 8))
}

@(test)
port__util__look__tests__look_matches_word_end_half_ascii :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_End_Half_Ascii

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, !testlook(look, "a", 0))
	testing.expect(t, testlook(look, "a", 1))
	testing.expect(t, testlook(look, "a ", 1))
	testing.expect(t, !testlook(look, " a ", 1))
	testing.expect(t, testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint. Since this is
	// an ASCII word boundary, none of these match.
	testing.expect(t, testlook(look, "𝛃", 0))
	testing.expect(t, testlook(look, "𝛃", 4))
	testing.expect(t, testlook(look, "𝛃 ", 4))
	testing.expect(t, testlook(look, " 𝛃 ", 1))
	testing.expect(t, testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints. Again, since
	// this is an ASCII word boundary, none of these match.
	testing.expect(t, testlook(look, "𝛃𐆀", 0))
	testing.expect(t, testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, testlook(look, "", 0))
	testing.expect(t, !testlook(look, "ab", 1))
	testing.expect(t, testlook(look, "a ", 2))
	testing.expect(t, testlook(look, " a ", 0))
	testing.expect(t, testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, !testlook(look, "𝛃b", 4))
	testing.expect(t, testlook(look, "b𝛃", 1))
	testing.expect(t, testlook(look, "𝛃 ", 5))
	testing.expect(t, testlook(look, " 𝛃 ", 0))
	testing.expect(t, testlook(look, " 𝛃 ", 6))
	testing.expect(t, testlook(look, "𝛃", 1))
	testing.expect(t, testlook(look, "𝛃", 2))
	testing.expect(t, testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints.
	testing.expect(t, testlook(look, "𝛃𐆀", 1))
	testing.expect(t, testlook(look, "𝛃𐆀", 2))
	testing.expect(t, testlook(look, "𝛃𐆀", 3))
	testing.expect(t, testlook(look, "𝛃𐆀", 5))
	testing.expect(t, testlook(look, "𝛃𐆀", 6))
	testing.expect(t, testlook(look, "𝛃𐆀", 7))
	testing.expect(t, testlook(look, "𝛃𐆀", 8))
}

@(test)
port__util__look__tests__look_matches_word_start_half_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_Start_Half_Unicode

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, testlook(look, "a", 0))
	testing.expect(t, !testlook(look, "a", 1))
	testing.expect(t, !testlook(look, "a ", 1))
	testing.expect(t, testlook(look, " a ", 1))
	testing.expect(t, !testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint.
	testing.expect(t, testlook(look, "𝛃", 0))
	testing.expect(t, !testlook(look, "𝛃", 4))
	testing.expect(t, !testlook(look, "𝛃 ", 4))
	testing.expect(t, testlook(look, " 𝛃 ", 1))
	testing.expect(t, !testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints.
	testing.expect(t, testlook(look, "𝛃𐆀", 0))
	testing.expect(t, !testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, testlook(look, "", 0))
	testing.expect(t, !testlook(look, "ab", 1))
	testing.expect(t, testlook(look, "a ", 2))
	testing.expect(t, testlook(look, " a ", 0))
	testing.expect(t, testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, !testlook(look, "𝛃b", 4))
	testing.expect(t, !testlook(look, "b𝛃", 1))
	testing.expect(t, testlook(look, "𝛃 ", 5))
	testing.expect(t, testlook(look, " 𝛃 ", 0))
	testing.expect(t, testlook(look, " 𝛃 ", 6))
	testing.expect(t, !testlook(look, "𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃", 2))
	testing.expect(t, !testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints.
	testing.expect(t, !testlook(look, "𝛃𐆀", 1))
	testing.expect(t, !testlook(look, "𝛃𐆀", 2))
	testing.expect(t, !testlook(look, "𝛃𐆀", 3))
	testing.expect(t, !testlook(look, "𝛃𐆀", 5))
	testing.expect(t, !testlook(look, "𝛃𐆀", 6))
	testing.expect(t, !testlook(look, "𝛃𐆀", 7))
	testing.expect(t, testlook(look, "𝛃𐆀", 8))
}

@(test)
port__util__look__tests__look_matches_word_end_half_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	look := Look.Word_End_Half_Unicode

	// \xF0\x9D\x9B\x83 = 𝛃 (in \w)
	// \xF0\x90\x86\x80 = 𐆀 (not in \w)

	// Simple ASCII word boundaries.
	testing.expect(t, !testlook(look, "a", 0))
	testing.expect(t, testlook(look, "a", 1))
	testing.expect(t, testlook(look, "a ", 1))
	testing.expect(t, !testlook(look, " a ", 1))
	testing.expect(t, testlook(look, " a ", 2))

	// Unicode word boundaries with a non-ASCII codepoint.
	testing.expect(t, !testlook(look, "𝛃", 0))
	testing.expect(t, testlook(look, "𝛃", 4))
	testing.expect(t, testlook(look, "𝛃 ", 4))
	testing.expect(t, !testlook(look, " 𝛃 ", 1))
	testing.expect(t, testlook(look, " 𝛃 ", 5))

	// Unicode word boundaries between non-ASCII codepoints.
	testing.expect(t, !testlook(look, "𝛃𐆀", 0))
	testing.expect(t, testlook(look, "𝛃𐆀", 4))

	// Non word boundaries for ASCII.
	testing.expect(t, testlook(look, "", 0))
	testing.expect(t, !testlook(look, "ab", 1))
	testing.expect(t, testlook(look, "a ", 2))
	testing.expect(t, testlook(look, " a ", 0))
	testing.expect(t, testlook(look, " a ", 3))

	// Non word boundaries with a non-ASCII codepoint.
	testing.expect(t, !testlook(look, "𝛃b", 4))
	testing.expect(t, !testlook(look, "b𝛃", 1))
	testing.expect(t, testlook(look, "𝛃 ", 5))
	testing.expect(t, testlook(look, " 𝛃 ", 0))
	testing.expect(t, testlook(look, " 𝛃 ", 6))
	testing.expect(t, !testlook(look, "𝛃", 1))
	testing.expect(t, !testlook(look, "𝛃", 2))
	testing.expect(t, !testlook(look, "𝛃", 3))

	// Non word boundaries with non-ASCII codepoints.
	testing.expect(t, !testlook(look, "𝛃𐆀", 1))
	testing.expect(t, !testlook(look, "𝛃𐆀", 2))
	testing.expect(t, !testlook(look, "𝛃𐆀", 3))
	testing.expect(t, !testlook(look, "𝛃𐆀", 5))
	testing.expect(t, !testlook(look, "𝛃𐆀", 6))
	testing.expect(t, !testlook(look, "𝛃𐆀", 7))
	testing.expect(t, testlook(look, "𝛃𐆀", 8))
}
@(test)
port__util__look__tests__look_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	f := Look_Set{}
	testing.expect(t, .Start not_in f)
	testing.expect(t, .End not_in f)
	testing.expect(t, .Start_LF not_in f)
	testing.expect(t, .End_LF not_in f)
	testing.expect(t, .Word_Unicode not_in f)
	testing.expect(t, .Word_Unicode_Negate not_in f)
	testing.expect(t, .Word_Ascii not_in f)
	testing.expect(t, .Word_Ascii_Negate not_in f)

	f += {.Start}
	testing.expect(t, .Start in f)
	f -= {.Start}
	testing.expect(t, .Start not_in f)

	f += {.End}
	testing.expect(t, .End in f)
	f -= {.End}
	testing.expect(t, .End not_in f)

	f += {.Start_LF}
	testing.expect(t, .Start_LF in f)
	f -= {.Start_LF}
	testing.expect(t, .Start_LF not_in f)

	f += {.End_LF}
	testing.expect(t, .End_LF in f)
	f -= {.End_LF}
	testing.expect(t, .End_LF not_in f)

	f += {.Start_CRLF}
	testing.expect(t, .Start_CRLF in f)
	f -= {.Start_CRLF}
	testing.expect(t, .Start_CRLF not_in f)

	f += {.End_CRLF}
	testing.expect(t, .End_CRLF in f)
	f -= {.End_CRLF}
	testing.expect(t, .End_CRLF not_in f)

	f += {.Word_Unicode}
	testing.expect(t, .Word_Unicode in f)
	f -= {.Word_Unicode}
	testing.expect(t, .Word_Unicode not_in f)

	f += {.Word_Unicode_Negate}
	testing.expect(t, .Word_Unicode_Negate in f)
	f -= {.Word_Unicode_Negate}
	testing.expect(t, .Word_Unicode_Negate not_in f)

	f += {.Word_Ascii}
	testing.expect(t, .Word_Ascii in f)
	f -= {.Word_Ascii}
	testing.expect(t, .Word_Ascii not_in f)

	f += {.Word_Ascii_Negate}
	testing.expect(t, .Word_Ascii_Negate in f)
	f -= {.Word_Ascii_Negate}
	testing.expect(t, .Word_Ascii_Negate not_in f)

	f += {.Word_Start_Ascii}
	testing.expect(t, .Word_Start_Ascii in f)
	f -= {.Word_Start_Ascii}
	testing.expect(t, .Word_Start_Ascii not_in f)

	f += {.Word_End_Ascii}
	testing.expect(t, .Word_End_Ascii in f)
	f -= {.Word_End_Ascii}
	testing.expect(t, .Word_End_Ascii not_in f)

	f += {.Word_Start_Unicode}
	testing.expect(t, .Word_Start_Unicode in f)
	f -= {.Word_Start_Unicode}
	testing.expect(t, .Word_Start_Unicode not_in f)

	f += {.Word_End_Unicode}
	testing.expect(t, .Word_End_Unicode in f)
	f -= {.Word_End_Unicode}
	testing.expect(t, .Word_End_Unicode not_in f)

	f += {.Word_Start_Half_Ascii}
	testing.expect(t, .Word_Start_Half_Ascii in f)
	f -= {.Word_Start_Half_Ascii}
	testing.expect(t, .Word_Start_Half_Ascii not_in f)

	f += {.Word_End_Half_Ascii}
	testing.expect(t, .Word_End_Half_Ascii in f)
	f -= {.Word_End_Half_Ascii}
	testing.expect(t, .Word_End_Half_Ascii not_in f)

	f += {.Word_Start_Half_Unicode}
	testing.expect(t, .Word_Start_Half_Unicode in f)
	f -= {.Word_Start_Half_Unicode}
	testing.expect(t, .Word_Start_Half_Unicode not_in f)

	f += {.Word_End_Half_Unicode}
	testing.expect(t, .Word_End_Half_Unicode in f)
	f -= {.Word_End_Half_Unicode}
	testing.expect(t, .Word_End_Half_Unicode not_in f)
}

// How many assertions a loop over `set` sees.
iter_count :: proc(set: Look_Set) -> int {
	n := 0
	for _ in set {
		n += 1
	}
	return n
}

@(test)
port__util__look__tests__look_set_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	set := Look_Set{}
	testing.expect_value(t, iter_count(set), 0)

	set = LOOK_SET_FULL
	testing.expect_value(t, iter_count(set), 18)

	set = Look_Set{.Start_LF, .Word_Unicode}
	testing.expect_value(t, iter_count(set), 2)

	set = Look_Set{.Start_LF}
	testing.expect_value(t, iter_count(set), 1)

	set = Look_Set{.Word_Ascii_Negate}
	testing.expect_value(t, iter_count(set), 1)

	set = Look_Set{.Word_End_Half_Unicode}
	testing.expect_value(t, iter_count(set), 1)
}

// The text of `look_set_debug_format`. Returns memory from the temp allocator.
look_set_debug :: proc(set: Look_Set) -> string {
	b := strings.builder_make(context.temp_allocator)
	look_set_debug_format(&b, set)
	return strings.to_string(b)
}

@(test)
port__util__look__tests__look_set_debug :: proc(t: ^testing.T) {
	testkit.begin(t)
	res := look_set_debug(Look_Set{})
	testing.expect_value(t, res, "∅")
	res = look_set_debug(LOOK_SET_FULL)
	testing.expect_value(t, res, "Az^$rRbB𝛃𝚩<>〈〉◁▷◀▶")
}

// The lines of a testdata file, without the final newline's empty line.
// Returns memory from the temp allocator.
read_lines :: proc(t: ^testing.T, name: string) -> (lines: []string, ok: bool) {
	path := testkit.package_file(name)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil, false
	}
	text := strings.trim_suffix(string(data), "\n")
	return strings.split(text, "\n", context.temp_allocator), true
}

parse_hex :: proc(s: string) -> u32 {
	v, _ := strconv.parse_uint(s, 16)
	return u32(v)
}

// The assertion a testdata file writes as `1 << look`.
look_from_repr :: proc(repr: u32) -> (look: Look, ok: bool) {
	if intrinsics.count_ones(repr) != 1 || repr >= 1 << len(Look) {
		return
	}
	return Look(intrinsics.count_trailing_zeros(repr)), true
}

// The bytes of a lowercase hex string. Returns memory from the temp
// allocator.
unhex :: proc(s: string) -> string {
	out := make([]u8, len(s) / 2, context.temp_allocator)
	for i in 0 ..< len(out) {
		v, _ := strconv.parse_uint(s[2 * i:2 * i + 2], 16)
		out[i] = u8(v)
	}
	return string(out)
}

@(test)
port__util__look__looks_and_sets_match_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/nfa/look.tsv")
	if !ok {
		return
	}
	reported := 0
	for line, n in lines {
		fields := strings.split(line, "\t", context.temp_allocator)
		got, want: string
		switch fields[0] {
		case "look":
			look, look_ok := look_from_repr(parse_hex(fields[1]))
			if !testing.expectf(t, look_ok, "line %d: no look for %s", n + 1, fields[1]) {
				return
			}
			got = fmt.tprintf(
				"%x\t%x\t%x",
				u32(1) << u32(look),
				u32(1) << u32(look_reversed(look)),
				u32(look_as_char(look)),
			)
			want = strings.join(fields[1:], "\t", context.temp_allocator)
		case "set":
			set := transmute(Look_Set)parse_hex(fields[1])
			b := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&b, "%s\t%d\t", look_set_debug(set), card(set))
			i := 0
			for look in set {
				if i > 0 {
					strings.write_byte(&b, ',')
				}
				fmt.sbprintf(&b, "%x", u32(1) << u32(look))
				i += 1
			}
			got = strings.to_string(b)
			want = strings.join(fields[2:], "\t", context.temp_allocator)
		case "match":
			m := LOOK_MATCHER_DEFAULT
			look_matcher_set_line_terminator(&m, u8(parse_hex(fields[1])))
			haystack := unhex(fields[2])
			look, look_ok := look_from_repr(parse_hex(fields[3]))
			if !testing.expectf(t, look_ok, "line %d: no look for %s", n + 1, fields[3]) {
				return
			}
			b := strings.builder_make(context.temp_allocator)
			for at in 0 ..= len(haystack) {
				strings.write_byte(&b, look_matcher_matches_inline(&m, look, haystack, at) ? '1' : '0')
			}
			got = strings.to_string(b)
			want = fields[4]
		case:
			testing.expectf(t, false, "line %d: unknown row %s", n + 1, fields[0])
			return
		}
		if got != want {
			reported += 1
			testing.expectf(t, false, "line %d (%s): got %s, want %s", n + 1, line, got, want)
			if reported >= MAX_REPORTED {
				return
			}
		}
	}
}
