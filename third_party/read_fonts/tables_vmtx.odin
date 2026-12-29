package mln_third_party_read_fonts

// The [vmtx (Vertical Metrics)](https://docs.microsoft.com/en-us/typography/opentype/spec/vmtx) table

import font_types "mln:third_party/font_types"

// Returns the advance height for the given glyph identifier.
vmtx_advance :: proc(self: ^Vmtx, glyph_id: font_types.Glyph_Id) -> (value: u16, ok: bool) {
	return advance(vmtx_v_metrics(self), glyph_id)
}

// Returns the top side bearing for the given glyph identifier.
vmtx_side_bearing :: proc(self: ^Vmtx, glyph_id: font_types.Glyph_Id) -> (value: i16, ok: bool) {
	return side_bearing(vmtx_v_metrics(self), vmtx_top_side_bearings(self), glyph_id)
}

// Returns the advance height for the given glyph identifier.
vmtx_extended_advance :: proc(self: ^Vmtx_Extended, glyph_id: font_types.Glyph_Id) -> (value: u16, ok: bool) {
	return advance(vmtx_extended_v_metrics(self), glyph_id)
}

// Returns the top side bearing for the given glyph identifier.
vmtx_extended_side_bearing :: proc(self: ^Vmtx_Extended, glyph_id: font_types.Glyph_Id) -> (value: i16, ok: bool) {
	return side_bearing(vmtx_extended_v_metrics(self), vmtx_extended_top_side_bearings(self), glyph_id)
}
