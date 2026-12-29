package mln_third_party_read_fonts

// The [language tag](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6ltag.html) table.

import "core:unicode/utf8"

// The index and string value of each tag in the table, skipping a tag whose
// range is out of bounds or whose bytes are not UTF-8.
Ltag_Tag_Indices_Iter :: struct {
	table_data: []u8, // Borrowed: valid until the font data is freed.
	tag_ranges: []FT_String_Range, // Borrowed: valid until the font data is freed.
	index:      int,
}

// Returns an iterator yielding the index and string value of each
// tag in the table.
ltag_tag_indices :: proc(self: ^Ltag) -> Ltag_Tag_Indices_Iter {
	return {table_data = ltag_offset_data(self).bytes, tag_ranges = ltag_tag_ranges(self)}
}

// The next tag: its index and its string, which borrows the font data.
ltag_tag_indices_next :: proc(it: ^Ltag_Tag_Indices_Iter) -> (index: u32, tag: string, ok: bool) {
	for it.index < len(it.tag_ranges) {
		i := it.index
		range := it.tag_ranges[i]
		it.index += 1
		start := int(ft_string_range_offset(range))
		// These are u16 so can't overflow even in 32-bit
		end := start + int(ft_string_range_length(range))
		if end > len(it.table_data) {
			continue
		}
		s := string(it.table_data[start:end])
		if !utf8.valid_string(s) {
			continue
		}
		return u32(i), s, true
	}
	return
}

// Returns the index of the given language tag.
ltag_index_for_tag :: proc(self: ^Ltag, tag: string) -> (index: u32, ok: bool) {
	it := ltag_tag_indices(self)
	for i, s in ltag_tag_indices_next(&it) {
		if s == tag {
			return i, true
		}
	}
	return
}
