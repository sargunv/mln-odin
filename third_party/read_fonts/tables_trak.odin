package mln_third_party_read_fonts

// The [tracking (trak)](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6trak.html) table.

import font_types "mln:third_party/font_types"

// Returns the size table for this set of tracking data, nil if it can't be
// read.
//
// The `offset_data` parameter comes from the `Trak` table.
track_data_size_table :: proc(self: ^Track_Data, offset_data: Font_Data) -> []font_types.Big_Endian(font_types.Fixed) {
	data, ok := font_data_split_off(offset_data, int(track_data_size_table_offset(self)))
	if !ok {
		return nil
	}
	cursor := font_data_cursor(data)
	sizes, err := cursor_read_array(&cursor, font_types.Big_Endian(font_types.Fixed), int(track_data_n_sizes(self)))
	if err != nil {
		return nil
	}
	return sizes
}

// Returns the list of per-size tracking values for this entry, nil if they
// can't be read.
//
// The `offset_data` parameter comes from the `Trak` table and `n_sizes`
// parameter comes from the parent `Track_Data` table.
track_table_entry_per_size_values :: proc(
	self: Track_Table_Entry,
	offset_data: Font_Data,
	n_sizes: u16,
) -> []font_types.Big_Endian(i16) {
	data, ok := font_data_split_off(offset_data, int(track_table_entry_offset(self)))
	if !ok {
		return nil
	}
	cursor := font_data_cursor(data)
	values, err := cursor_read_array(&cursor, font_types.Big_Endian(i16), int(n_sizes))
	if err != nil {
		return nil
	}
	return values
}
