package mln_third_party_read_fonts

// Outlines from `CFF` and `CFF2` charstrings.
//
// The charstrings are parsed and evaluated in ps_charstring.odin and the
// `ps_cff_*.odin` files. This file pairs a charstring with the font's location and its
// subfont.

import font_types "mln:third_party/font_types"

// A `CFF` or `CFF2` charstring from a `Font`, with its subfont.
//
// It borrows the font.
Cff_Glyph :: struct {
	cff:           ^Cff_Font, // Borrowed: valid until the font is destroyed.
	coords:        []font_types.F2_Dot14, // Borrowed: valid until the font is destroyed.
	glyph:         font_types.Glyph_Id,
	subfont_index: u16,
	subfont:       Subfont,
	source:        Outline_Source,
}

// Draws the charstring and returns its width, which can be
// negative.
@(private)
cff_glyph_draw :: proc(
	self: ^Cff_Glyph,
	options: ^Draw_Options,
	sink: ^Path_Sink,
) -> (
	metrics: Drawn_Metrics,
	err: Error,
) {
	path_sink := path_command_sink_make(sink)
	filter := nop_filter_sink_make(&path_sink.command_sink)
	transform := cff_font_transform(self.cff, &self.subfont, options.ppem)
	transformer := charstring_transform_sink_make(&filter.command_sink, transform)
	width := cff_font_evaluate_charstring(
		self.cff,
		&self.subfont,
		self.glyph,
		self.coords,
		&transformer.command_sink,
	) or_return
	metrics = DRAWN_METRICS_DEFAULT
	if w, ok := width.?; ok {
		metrics.h_advance = font_types.fixed_to_f32(ps_transform_h_metric(&transform, w))
	}
	return metrics, .None
}
