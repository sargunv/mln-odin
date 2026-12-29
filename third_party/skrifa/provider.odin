package mln_third_party_skrifa

// The metadata of a font: its variation axes, its glyph metrics and its
// character map.

import read_fonts "mln:third_party/read_fonts"

// Returns the collection of variation axes.
font_ref_axes :: proc(self: ^read_fonts.Font_Ref) -> Axis_Collection {
	return axis_collection_make(self)
}

// Returns the glyph specific metrics for the specified size and location
// in normalized variation space.
//
// The result borrows the coordinates of `location`.
font_ref_glyph_metrics :: proc(self: ^read_fonts.Font_Ref, size: Size, location: Location_Ref) -> Glyph_Metrics {
	return glyph_metrics_make(self, size, location)
}

// Returns the character to nominal glyph identifier mapping.
font_ref_charmap :: proc(self: ^read_fonts.Font_Ref) -> Charmap {
	return charmap_make(self)
}
