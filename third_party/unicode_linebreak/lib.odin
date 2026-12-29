/*
Package mln_third_party_unicode_linebreak implements the Line Breaking Algorithm of Unicode
Standard Annex #14 (https://www.unicode.org/reports/tr14/), as the unicode-linebreak crate 0.1.5
(Apache-2.0 license) does.

Given an input text, locates "line break opportunities", or positions appropriate for wrapping
lines when displaying text.

Example:

	it := linebreaks("a b \nc")
	for offset, op in linebreaks_next(&it) {
		// (2, .Allowed): may break after first space
		// (5, .Mandatory): must break after line feed
		// (6, .Mandatory): must break at end of text, so that there always is at least one LB
	}
*/
package mln_third_party_unicode_linebreak

import "core:unicode/utf8"

// Returns the line break property of the specified code point.
//
// Example: `break_property(0x2CF3) == .Alphabetic`.
break_property :: #force_inline proc(codepoint: u32) -> Break_Class {
	BMP_INDEX_LENGTH :: BMP_LIMIT >> BMP_SHIFT
	OMITTED_BMP_INDEX_1_LENGTH :: BMP_LIMIT >> SHIFT_1

	if codepoint < BMP_LIMIT {
		data_block := break_prop_trie_index[codepoint >> BMP_SHIFT]
		return break_prop_trie_data[data_block + u16(codepoint & (BMP_DATA_BLOCK_LENGTH - 1))]
	}
	if codepoint >= BREAK_PROP_TRIE_HIGH_START {
		return .Unknown
	}

	i1 := codepoint >> SHIFT_1
	i2 :=
		break_prop_trie_index[i1 + BMP_INDEX_LENGTH - OMITTED_BMP_INDEX_1_LENGTH] +
		u16((codepoint >> SHIFT_2) & (INDEX_2_BLOCK_LENGTH - 1))
	i3_block := break_prop_trie_index[i2]
	i3_pos := u16((codepoint >> SHIFT_3) & (INDEX_3_BLOCK_LENGTH - 1))
	assert(i3_block & 0x8000 == 0, "18-bit indices are unexpected")
	data_block := break_prop_trie_index[i3_block + i3_pos]
	return break_prop_trie_data[data_block + u16(codepoint & (SMALL_DATA_BLOCK_LENGTH - 1))]
}

// Break opportunity type.
Break_Opportunity :: enum {
	// A line must break at this spot.
	Mandatory,
	// A line is allowed to end at this spot.
	Allowed,
}

// The cursor of `linebreaks`: the line break opportunities of `text`, in
// order. A copy goes on independently.
Linebreaks_Iter :: struct {
	// Borrowed: valid until the iteration ends.
	text:   string,
	// The byte offset of the next character to read; `len(text)` when the
	// end of the text is next, `len(text) + 1` once it has been read.
	offset: int,
	// The pair table's state after the characters read so far.
	state:  u8,
	// Whether the last character read is a zero width joiner, which the pair
	// table leaves out to reduce its size.
	zwj:    bool,
}

// The line break opportunities of `s`, for `linebreaks_next`.
//
// Uses the default Line Breaking Algorithm with the tailoring that Complex-Context Dependent
// (SA) characters get resolved to Ordinary Alphabetic and Symbol Characters (AL) regardless of
// General_Category.
//
// `s` is read as UTF-8: each byte that does not start a valid sequence reads as
// one U+FFFD.
//
// Example: `linebreaks("Hello world!")` yields `(6, .Allowed)`, then
// `(12, .Mandatory)`.
linebreaks :: proc(s: string) -> Linebreaks_Iter {
	return {text = s, state = SOT}
}

// The next line break opportunity of `it`: the byte index of the character
// succeeding the break, and its type; `ok` is false once there is none.
linebreaks_next :: proc(it: ^Linebreaks_Iter) -> (offset: int, op: Break_Opportunity, ok: bool) {
	for it.offset <= len(it.text) {
		i := it.offset
		cls: u8
		if i < len(it.text) {
			c, width := utf8.decode_rune_in_string(it.text[i:])
			cls = u8(break_property(u32(c)))
			it.offset += width
		} else {
			cls = EOT
			it.offset += 1
		}

		// ZWJ is handled outside the table to reduce its size
		val := pair_table[it.state][cls]
		is_mandatory := val & MANDATORY_BREAK_BIT != 0
		is_break := val & ALLOWED_BREAK_BIT != 0 && (!it.zwj || is_mandatory)
		it.state = val & ~(ALLOWED_BREAK_BIT | MANDATORY_BREAK_BIT)
		it.zwj = cls == u8(Break_Class.Zero_Width_Joiner)

		if is_break {
			return i, .Mandatory if is_mandatory else .Allowed, true
		}
	}
	return 0, .Mandatory, false
}
