package mln_third_party_read_fonts

// The [sbix (Standard Bitmap Graphics)](https://docs.microsoft.com/en-us/typography/opentype/spec/sbix) table

import font_types "mln:third_party/font_types"

// The glyph's bitmap data. `ok` is false without an error for an empty glyph.
sbix_strike_glyph_data :: proc(
	self: ^Sbix_Strike,
	glyph_id: font_types.Glyph_Id,
) -> (
	glyph: Glyph_Data,
	ok: bool,
	err: Read_Error,
) {
	offsets := sbix_strike_glyph_data_offsets(self)
	start_ix := int(glyph_id)
	if start_ix + 1 >= len(offsets) {
		return {}, false, Read_Error_Out_Of_Bounds{}
	}
	start := int(font_types.big_endian_get(offsets[start_ix]))
	end := int(font_types.big_endian_get(offsets[start_ix + 1]))
	if start == end {
		// Empty glyphs are okay
		return {}, false, nil
	}
	data := require_in_bounds(font_data_slice(sbix_strike_offset_data(self), Range(int){start, end})) or_return
	return font_read_read(Glyph_Data, data) or_return, true, nil
}
