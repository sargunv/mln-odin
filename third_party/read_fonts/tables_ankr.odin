package mln_third_party_read_fonts

// The [anchor point](https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6ankr.html) table.

import font_types "mln:third_party/font_types"

// Returns the set of anchor points for the given glyph.
ankr_anchor_points :: proc(
	self: ^Ankr,
	glyph_id: font_types.Glyph_Id,
) -> (
	points: []Ankr_Anchor_Point,
	err: Read_Error,
) {
	glyph_id, try_err := font_types.glyph_id16_try_from_glyph_id(glyph_id)
	if try_err != nil {
		return nil, Read_Error_Out_Of_Bounds{}
	}
	lookup_table := ankr_lookup_table(self) or_return
	entry_offset := typed_lookup_value(&lookup_table, u16(glyph_id)) or_return
	full_offset := int(ankr_glyph_data_table_offset(self)) + int(entry_offset)
	data := require_in_bounds(font_data_split_off(ankr_offset_data(self), full_offset)) or_return
	entry := font_read_read(Glyph_Data_Entry, data) or_return
	return glyph_data_entry_anchor_points(&entry), nil
}
