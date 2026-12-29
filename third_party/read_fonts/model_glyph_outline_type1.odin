package mln_third_party_read_fonts

// Outlines from Type 1 charstrings.
//
// The charstrings are parsed and evaluated by ps_type1.odin.

import font_types "mln:third_party/font_types"

// A charstring from a Type 1 `Font`.
//
// It borrows the font.
Type1_Glyph :: struct {
	// The font at the location the glyph is drawn at.
	font:  Type1_Instance,
	glyph: font_types.Glyph_Id,
}

@(private)
type1_glyph_draw :: proc(
	self: ^Type1_Glyph,
	options: ^Draw_Options,
	sink: ^Path_Sink,
) -> (
	metrics: Drawn_Metrics,
	err: Error,
) {
	h_advance := type1_instance_draw(&self.font, self.glyph, options.ppem, sink) or_return
	metrics = DRAWN_METRICS_DEFAULT
	metrics.h_advance = h_advance
	return metrics, .None
}
