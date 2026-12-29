package mln_third_party_regex

import "core:strings"

// A look-around assertion.
//
// An assertion matches at a position between characters in a haystack.
// Namely, it does not actually "consume" any input as most parts of a regular
// expression do. Assertions are a way of stating that some property must be
// true at a particular point during matching.
//
// For example, `(?m)^[a-z]+$` is a pattern that:
//
// * Scans the haystack for a position at which `(?m:^)` is satisfied. That
//   occurs at either the beginning of the haystack, or immediately following a
//   `\n` character.
// * Looks for one or more occurrences of `[a-z]`.
// * Once `[a-z]+` has matched as much as it can, an overall match is only
//   reported when `[a-z]+` stops just before a `\n`.
//
// So in this case, `abc` and `\nabc\n` match, but `\nabc1\n` does not.
//
// Assertions are also called "look-around," "look-behind" and "look-ahead."
// Specifically, some assertions are look-behind (like `^`), other assertions
// are look-ahead (like `$`) and yet other assertions are both look-ahead and
// look-behind (like `\b`).
//
// # Assertions in an NFA
//
// An assertion in a `NFA` can be thought of as a conditional epsilon
// transition. That is, a matching engine like the Pike VM only permits
// moving through conditional epsilon transitions when their condition
// is satisfied at whatever position the Pike VM is currently at in the
// haystack.
@(private)
Look :: enum u8 {
	// Match the beginning of text. Specifically, this matches at the starting
	// position of the input.
	Start,
	// Match the end of text. Specifically, this matches at the ending
	// position of the input.
	End,
	// Match the beginning of a line or the beginning of text. Specifically,
	// this matches at the starting position of the input, or at the position
	// immediately following a `\n` character.
	Start_LF,
	// Match the end of a line or the end of text. Specifically, this matches
	// at the end position of the input, or at the position immediately
	// preceding a `\n` character.
	End_LF,
	// Match the beginning of a line or the beginning of text. Specifically,
	// this matches at the starting position of the input, or at the position
	// immediately following either a `\r` or `\n` character, but never after
	// a `\r` when a `\n` follows.
	Start_CRLF,
	// Match the end of a line or the end of text. Specifically, this matches
	// at the end position of the input, or at the position immediately
	// preceding a `\r` or `\n` character, but never before a `\n` when a `\r`
	// precedes it.
	End_CRLF,
	// Match an ASCII-only word boundary. That is, this matches a position
	// where the left adjacent character and right adjacent character
	// correspond to a word and non-word or a non-word and word character.
	Word_Ascii,
	// Match an ASCII-only negation of a word boundary.
	Word_Ascii_Negate,
	// Match a Unicode-aware word boundary. That is, this matches a position
	// where the left adjacent character and right adjacent character
	// correspond to a word and non-word or a non-word and word character.
	Word_Unicode,
	// Match a Unicode-aware negation of a word boundary.
	Word_Unicode_Negate,
	// Match the start of an ASCII-only word boundary. That is, this matches a
	// position at either the beginning of the haystack or where the previous
	// character is not a word character and the following character is a word
	// character.
	Word_Start_Ascii,
	// Match the end of an ASCII-only word boundary. That is, this matches
	// a position at either the end of the haystack or where the previous
	// character is a word character and the following character is not a word
	// character.
	Word_End_Ascii,
	// Match the start of a Unicode word boundary. That is, this matches a
	// position at either the beginning of the haystack or where the previous
	// character is not a word character and the following character is a word
	// character.
	Word_Start_Unicode,
	// Match the end of a Unicode word boundary. That is, this matches a
	// position at either the end of the haystack or where the previous
	// character is a word character and the following character is not a word
	// character.
	Word_End_Unicode,
	// Match the start half of an ASCII-only word boundary. That is, this
	// matches a position at either the beginning of the haystack or where the
	// previous character is not a word character.
	Word_Start_Half_Ascii,
	// Match the end half of an ASCII-only word boundary. That is, this
	// matches a position at either the end of the haystack or where the
	// following character is not a word character.
	Word_End_Half_Ascii,
	// Match the start half of a Unicode word boundary. That is, this matches
	// a position at either the beginning of the haystack or where the
	// previous character is not a word character.
	Word_Start_Half_Unicode,
	// Match the end half of a Unicode word boundary. That is, this matches
	// a position at either the end of the haystack or where the following
	// character is not a word character.
	Word_End_Half_Unicode,
}

// Flip the look-around assertion to its equivalent for reverse searches.
// For example, `.Start_LF` gets translated to `.End_LF`.
//
// Some assertions, such as `.Word_Unicode`, remain the same since they
// match the same positions regardless of the direction of the search.
@(private)
look_reversed :: proc(look: Look) -> Look {
	@(static, rodata)
	table := [Look]Look {
		.Start                   = .End,
		.End                     = .Start,
		.Start_LF                = .End_LF,
		.End_LF                  = .Start_LF,
		.Start_CRLF              = .End_CRLF,
		.End_CRLF                = .Start_CRLF,
		.Word_Ascii              = .Word_Ascii,
		.Word_Ascii_Negate       = .Word_Ascii_Negate,
		.Word_Unicode            = .Word_Unicode,
		.Word_Unicode_Negate     = .Word_Unicode_Negate,
		.Word_Start_Ascii        = .Word_End_Ascii,
		.Word_End_Ascii          = .Word_Start_Ascii,
		.Word_Start_Unicode      = .Word_End_Unicode,
		.Word_End_Unicode        = .Word_Start_Unicode,
		.Word_Start_Half_Ascii   = .Word_End_Half_Ascii,
		.Word_End_Half_Ascii     = .Word_Start_Half_Ascii,
		.Word_Start_Half_Unicode = .Word_End_Half_Unicode,
		.Word_End_Half_Unicode   = .Word_Start_Half_Unicode,
	}
	return table[look]
}

// Returns a convenient single codepoint representation of this
// look-around assertion. Each assertion is guaranteed to be represented
// by a distinct character.
//
// This is useful for succinctly representing a look-around assertion in
// human friendly but succinct output intended for a programmer working on
// regex internals.
@(private)
look_as_char :: proc(look: Look) -> rune {
	@(static, rodata)
	table := [Look]rune {
		.Start                   = 'A',
		.End                     = 'z',
		.Start_LF                = '^',
		.End_LF                  = '$',
		.Start_CRLF              = 'r',
		.End_CRLF                = 'R',
		.Word_Ascii              = 'b',
		.Word_Ascii_Negate       = 'B',
		.Word_Unicode            = '𝛃',
		.Word_Unicode_Negate     = '𝚩',
		.Word_Start_Ascii        = '<',
		.Word_End_Ascii          = '>',
		.Word_Start_Unicode      = '〈',
		.Word_End_Unicode        = '〉',
		.Word_Start_Half_Ascii   = '◁',
		.Word_End_Half_Ascii     = '▷',
		.Word_Start_Half_Unicode = '◀',
		.Word_End_Half_Unicode   = '▶',
	}
	return table[look]
}

// A set of look-around assertions, such as the ones an `NFA` or a `Hir`
// contains.
@(private)
Look_Set :: bit_set[Look;u32]

// Every look-around assertion.
@(private)
LOOK_SET_FULL :: Look_Set {
	.Start,
	.End,
	.Start_LF,
	.End_LF,
	.Start_CRLF,
	.End_CRLF,
	.Word_Ascii,
	.Word_Ascii_Negate,
	.Word_Unicode,
	.Word_Unicode_Negate,
	.Word_Start_Ascii,
	.Word_End_Ascii,
	.Word_Start_Unicode,
	.Word_End_Unicode,
	.Word_Start_Half_Ascii,
	.Word_End_Half_Ascii,
	.Word_Start_Half_Unicode,
	.Word_End_Half_Unicode,
}

// The Unicode word boundary assertions and their negation.
@(private)
LOOK_SET_WORD_UNICODE :: Look_Set {
	.Word_Unicode,
	.Word_Unicode_Negate,
	.Word_Start_Unicode,
	.Word_End_Unicode,
	.Word_Start_Half_Unicode,
	.Word_End_Half_Unicode,
}

// Checks that all assertions in this set can be matched.
//
// An engine asks this for its NFA's `look_set_any` before it is built. The
// assertions of `LOOK_SET_WORD_UNICODE` need the Unicode word tables; this
// package always has them, so `.None` is the only answer.
@(private)
look_set_available :: proc(set: Look_Set) -> Unicode_Word_Boundary_Error {
	if set & LOOK_SET_WORD_UNICODE != {} {
		return unicode_word_boundary_error_check()
	}
	return .None
}

// Writes `∅` for the empty set, else each assertion's `look_as_char`.
@(private)
look_set_debug_format :: proc(b: ^strings.Builder, set: Look_Set) {
	if set == {} {
		strings.write_string(b, "∅")
		return
	}
	for look in set {
		strings.write_rune(b, look_as_char(look))
	}
}

// A matcher for look-around assertions.
//
// It holds the line terminator used for matching multi-line anchors such as
// `(?m:^)` and `(?m:$)`.
//
// The zero value takes NUL for the line terminator: make one with
// `LOOK_MATCHER_DEFAULT`.
@(private)
Look_Matcher :: struct {
	lineterm: u8,
}

// The matcher whose lines end with `\n`.
@(private)
LOOK_MATCHER_DEFAULT :: Look_Matcher {
	lineterm = '\n',
}

// Sets the line terminator for use with `(?m:^)` and `(?m:$)`.
//
// Namely, instead of `^` matching after `\n` and `$` matching immediately
// before a `\n`, this will cause it to match after and before the byte
// given.
//
// It can occasionally be useful to use this to configure the line
// terminator to the NUL byte when searching binary data.
//
// Note that this does not apply to CRLF-aware line anchors such as
// `(?Rm:^)` and `(?Rm:$)`. CRLF-aware line anchors are hard-coded to
// use `\r` and `\n`.
@(private)
look_matcher_set_line_terminator :: proc(m: ^Look_Matcher, byte_: u8) -> ^Look_Matcher {
	m.lineterm = byte_
	return m
}

// Whether the assertion matches at the byte offset `at` of the haystack.
@(private)
look_matcher_matches_inline :: #force_inline proc(m: ^Look_Matcher, look: Look, haystack: string, at: int) -> bool {
	// The Unicode assertions never report an error: see
	// `Unicode_Word_Boundary_Error`.
	switch look {
	case .Start:
		return look_matcher_is_start(m, haystack, at)
	case .End:
		return look_matcher_is_end(m, haystack, at)
	case .Start_LF:
		return look_matcher_is_start_lf(m, haystack, at)
	case .End_LF:
		return look_matcher_is_end_lf(m, haystack, at)
	case .Start_CRLF:
		return look_matcher_is_start_crlf(m, haystack, at)
	case .End_CRLF:
		return look_matcher_is_end_crlf(m, haystack, at)
	case .Word_Ascii:
		return look_matcher_is_word_ascii(m, haystack, at)
	case .Word_Ascii_Negate:
		return look_matcher_is_word_ascii_negate(m, haystack, at)
	case .Word_Unicode:
		return look_matcher_is_word_unicode(m, haystack, at) or_else false
	case .Word_Unicode_Negate:
		return look_matcher_is_word_unicode_negate(m, haystack, at) or_else false
	case .Word_Start_Ascii:
		return look_matcher_is_word_start_ascii(m, haystack, at)
	case .Word_End_Ascii:
		return look_matcher_is_word_end_ascii(m, haystack, at)
	case .Word_Start_Unicode:
		return look_matcher_is_word_start_unicode(m, haystack, at) or_else false
	case .Word_End_Unicode:
		return look_matcher_is_word_end_unicode(m, haystack, at) or_else false
	case .Word_Start_Half_Ascii:
		return look_matcher_is_word_start_half_ascii(m, haystack, at)
	case .Word_End_Half_Ascii:
		return look_matcher_is_word_end_half_ascii(m, haystack, at)
	case .Word_Start_Half_Unicode:
		return look_matcher_is_word_start_half_unicode(m, haystack, at) or_else false
	case .Word_End_Half_Unicode:
		return look_matcher_is_word_end_half_unicode(m, haystack, at) or_else false
	}
	return false
}

// Returns true when `.Start` is satisfied `at` the given position in
// `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_start :: proc(m: ^Look_Matcher, _haystack: string, at: int) -> bool {
	return at == 0
}

// Returns true when `.End` is satisfied `at` the given position in
// `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_end :: proc(m: ^Look_Matcher, haystack: string, at: int) -> bool {
	return at == len(haystack)
}

// Returns true when `.Start_LF` is satisfied `at` the given position in
// `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_start_lf :: proc(m: ^Look_Matcher, haystack: string, at: int) -> bool {
	return look_matcher_is_start(m, haystack, at) || haystack[at - 1] == m.lineterm
}

// Returns true when `.End_LF` is satisfied `at` the given position in
// `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_end_lf :: proc(m: ^Look_Matcher, haystack: string, at: int) -> bool {
	return look_matcher_is_end(m, haystack, at) || haystack[at] == m.lineterm
}

// Returns true when `.Start_CRLF` is satisfied `at` the given position in
// `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_start_crlf :: proc(m: ^Look_Matcher, haystack: string, at: int) -> bool {
	return(
		look_matcher_is_start(m, haystack, at) ||
		haystack[at - 1] == '\n' ||
		(haystack[at - 1] == '\r' && (at >= len(haystack) || haystack[at] != '\n')) \
	)
}

// Returns true when `.End_CRLF` is satisfied `at` the given position in
// `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_end_crlf :: proc(m: ^Look_Matcher, haystack: string, at: int) -> bool {
	return(
		look_matcher_is_end(m, haystack, at) ||
		haystack[at] == '\r' ||
		(haystack[at] == '\n' && (at == 0 || haystack[at - 1] != '\r')) \
	)
}

// Returns true when `.Word_Ascii` is satisfied `at` the given position in
// `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_ascii :: proc(m: ^Look_Matcher, haystack: string, at: int) -> bool {
	word_before := at > 0 && utf8_is_word_byte(haystack[at - 1])
	word_after := at < len(haystack) && utf8_is_word_byte(haystack[at])
	return word_before != word_after
}

// Returns true when `.Word_Ascii_Negate` is satisfied `at` the given
// position in `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_ascii_negate :: proc(m: ^Look_Matcher, haystack: string, at: int) -> bool {
	return !look_matcher_is_word_ascii(m, haystack, at)
}

// Returns true when `.Word_Unicode` is satisfied `at` the given position in
// `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_unicode :: proc(
	m: ^Look_Matcher,
	haystack: string,
	at: int,
) -> (
	is_match: bool,
	err: Unicode_Word_Boundary_Error,
) {
	word_before := is_word_char_rev(haystack, at) or_return
	word_after := is_word_char_fwd(haystack, at) or_return
	return word_before != word_after, .None
}

// Returns true when `.Word_Unicode_Negate` is satisfied `at` the given
// position in `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_unicode_negate :: proc(
	m: ^Look_Matcher,
	haystack: string,
	at: int,
) -> (
	is_match: bool,
	err: Unicode_Word_Boundary_Error,
) {
	// This is pretty subtle. Why do we need to do UTF-8 decoding here? Well...
	// `is_word_char_fwd` and `is_word_char_rev` only return true if there is a
	// valid UTF-8 encoding of a "word" codepoint, and false in every other case
	// (including invalid UTF-8). This means that in regions of invalid UTF-8
	// (which might be a subset of valid UTF-8!), it would result in \B
	// matching. While this would be questionable in the context of truly
	// invalid UTF-8, it is *certainly* wrong to report match boundaries that
	// split the encoding of a codepoint. So to work around this, we ensure that
	// we can decode a codepoint on either side of `at`. If either direction
	// fails, then we don't permit \B to match at all.
	//
	// Now, this isn't exactly optimal from a perf perspective: the UTF-8
	// decoding is done twice. We could fix this with more code complexity, but
	// it just doesn't feel worth it for \B, which is rarely used.
	//
	// And in particular, we do *not* have to do this with \b, because \b
	// *requires* that at least one side of `at` be a "word" codepoint,
	// which in turn implies one side of `at` must be valid UTF-8. This in
	// turn implies that \b can never split a valid UTF-8 encoding of a
	// codepoint. In the case where one side of `at` is truly invalid UTF-8
	// and the other side IS a word codepoint, then we want \b to match
	// since it represents a valid UTF-8 boundary. It also makes sense. For
	// example, you'd want \b\w+\b to match 'abc' in '\xFFabc\xFF'.
	//
	// Note also that this is not just the negation of
	// `look_matcher_is_word_unicode` like it is for the ASCII case. For
	// example, neither \b nor \B is satisfied within invalid UTF-8 sequences.
	word_before := false
	if at > 0 {
		if _, ok := utf8_decode_last(haystack[:at]).(rune); !ok {
			return false, .None
		}
		word_before = is_word_char_rev(haystack, at) or_return
	}
	word_after := false
	if at < len(haystack) {
		if _, ok := utf8_decode(haystack[at:]).(rune); !ok {
			return false, .None
		}
		word_after = is_word_char_fwd(haystack, at) or_return
	}
	return word_before == word_after, .None
}

// Returns true when `.Word_Start_Ascii` is satisfied `at` the given
// position in `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_start_ascii :: proc(m: ^Look_Matcher, haystack: string, at: int) -> bool {
	word_before := at > 0 && utf8_is_word_byte(haystack[at - 1])
	word_after := at < len(haystack) && utf8_is_word_byte(haystack[at])
	return !word_before && word_after
}

// Returns true when `.Word_End_Ascii` is satisfied `at` the given position
// in `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_end_ascii :: proc(m: ^Look_Matcher, haystack: string, at: int) -> bool {
	word_before := at > 0 && utf8_is_word_byte(haystack[at - 1])
	word_after := at < len(haystack) && utf8_is_word_byte(haystack[at])
	return word_before && !word_after
}

// Returns true when `.Word_Start_Unicode` is satisfied `at` the given
// position in `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_start_unicode :: proc(
	m: ^Look_Matcher,
	haystack: string,
	at: int,
) -> (
	is_match: bool,
	err: Unicode_Word_Boundary_Error,
) {
	word_before := is_word_char_rev(haystack, at) or_return
	word_after := is_word_char_fwd(haystack, at) or_return
	return !word_before && word_after, .None
}

// Returns true when `.Word_End_Unicode` is satisfied `at` the given
// position in `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_end_unicode :: proc(
	m: ^Look_Matcher,
	haystack: string,
	at: int,
) -> (
	is_match: bool,
	err: Unicode_Word_Boundary_Error,
) {
	word_before := is_word_char_rev(haystack, at) or_return
	word_after := is_word_char_fwd(haystack, at) or_return
	return word_before && !word_after, .None
}

// Returns true when `.Word_Start_Half_Ascii` is satisfied `at` the given
// position in `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_start_half_ascii :: proc(m: ^Look_Matcher, haystack: string, at: int) -> bool {
	return at <= 0 || !utf8_is_word_byte(haystack[at - 1])
}

// Returns true when `.Word_End_Half_Ascii` is satisfied `at` the given
// position in `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_end_half_ascii :: proc(m: ^Look_Matcher, haystack: string, at: int) -> bool {
	return at >= len(haystack) || !utf8_is_word_byte(haystack[at])
}

// Returns true when `.Word_Start_Half_Unicode` is satisfied `at` the given
// position in `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_start_half_unicode :: proc(
	m: ^Look_Matcher,
	haystack: string,
	at: int,
) -> (
	is_match: bool,
	err: Unicode_Word_Boundary_Error,
) {
	// See `look_matcher_is_word_unicode_negate` for why we need to do this. We
	// don't need to do it for `.Word_Start_Unicode` because that guarantees
	// that the position matched falls on a valid UTF-8 boundary given that the
	// right side must be in \w.
	word_before := false
	if at > 0 {
		if _, ok := utf8_decode_last(haystack[:at]).(rune); !ok {
			return false, .None
		}
		word_before = is_word_char_rev(haystack, at) or_return
	}
	return !word_before, .None
}

// Returns true when `.Word_End_Half_Unicode` is satisfied `at` the given
// position in `haystack`.
//
// `at > len(haystack)` may be a bounds failure. Note that `at ==
// len(haystack)` is legal.
@(private)
look_matcher_is_word_end_half_unicode :: proc(
	m: ^Look_Matcher,
	haystack: string,
	at: int,
) -> (
	is_match: bool,
	err: Unicode_Word_Boundary_Error,
) {
	// See `look_matcher_is_word_unicode_negate` for why we need to do this. We
	// don't need to do it for `.Word_End_Unicode` because that guarantees that
	// the position matched falls on a valid UTF-8 boundary given that the left
	// side must be in \w.
	word_after := false
	if at < len(haystack) {
		if _, ok := utf8_decode(haystack[at:]).(rune); !ok {
			return false, .None
		}
		word_after = is_word_char_fwd(haystack, at) or_return
	}
	return !word_after, .None
}

// An error that occurs when the Unicode-aware `\w` class is unavailable.
//
// This package always has the tables, so no proc returns `.Invalid`. `.None` is
// success.
@(private)
Unicode_Word_Boundary_Error :: enum u8 {
	None,
	Invalid,
}

// Returns an error if and only if Unicode word boundary data is unavailable,
// which it never is.
@(private)
unicode_word_boundary_error_check :: proc() -> Unicode_Word_Boundary_Error { 	// lint: static-getter (the tables are always there)
	return .None
}

// Whether a word codepoint starts at `at`; false for invalid UTF-8.
@(private = "file")
is_word_char_fwd :: #force_inline proc(
	haystack: string,
	at: int,
) -> (
	is_word: bool,
	err: Unicode_Word_Boundary_Error,
) {
	ch, ok := utf8_decode(haystack[at:]).(rune)
	return ok && is_word_character(ch), .None
}

// Whether a word codepoint ends at `at`; false for invalid UTF-8.
@(private = "file")
is_word_char_rev :: #force_inline proc(
	haystack: string,
	at: int,
) -> (
	is_word: bool,
	err: Unicode_Word_Boundary_Error,
) {
	ch, ok := utf8_decode_last(haystack[:at]).(rune)
	return ok && is_word_character(ch), .None
}
