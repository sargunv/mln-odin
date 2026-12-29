package mln_third_party_skrifa

// PostScript hinting for a `Scaler_Font`: reading the subfonts and drawing.
//
// `Post_Script_Hinter` and `Hinted_Subfont` are declared in
// `scaler_postscript.odin`. A draw changes nothing in the hinter, so threads
// can share a configured one. Crosses threads.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Reads subfont `index` at `coords` and sets up its hints for `ppem`.
@(private)
hinted_subfont_make :: proc(
	cff: ^read_fonts.Cff_Font,
	index: u16,
	coords: []font_types.F2_Dot14,
	ppem: f32,
) -> (
	hinted: Hinted_Subfont,
	err: read_fonts.Error,
) {
	subfont, params := read_fonts.cff_font_subfont_hinted(cff, index, coords) or_return
	transform := read_fonts.cff_font_transform(cff, &subfont, ppem)
	hinter_params := hint_params(params)
	hint_state := hint_state_make(&hinter_params, scale_for_hinting(transform.scale))
	return {subfont = subfont, transform = transform, hint_state = hint_state}, .None
}

// Reads the first subfonts at the font's location and `ppem`.
@(private)
post_script_hinter_reconfigure :: proc(
	self: ^Post_Script_Hinter,
	cff: ^read_fonts.Cff_Font,
	coords: []font_types.F2_Dot14,
	ppem: f32,
) {
	self.ppem = ppem
	clear(&self.subfonts)
	for index in 0 ..< min(read_fonts.cff_font_num_subfonts(cff), CACHED_SUBFONTS) {
		hinted, err := hinted_subfont_make(cff, index, coords, ppem)
		if err != .None {
			append(&self.subfonts, nil)
		} else {
			append(&self.subfonts, hinted)
		}
	}
}

@(private)
post_script_hinter_draw :: proc(
	self: ^Post_Script_Hinter,
	font: ^read_fonts.Font,
	outline: ^read_fonts.Cff_Glyph,
	sink: ^read_fonts.Path_Sink,
) -> (
	metrics: read_fonts.Drawn_Metrics,
	err: Scale_Error,
) {
	cff := outline.cff
	glyph := outline.glyph
	coords := outline.coords
	index := outline.subfont_index
	read: Hinted_Subfont
	hinted: ^Hinted_Subfont
	if int(index) < len(self.subfonts) {
		cached, ok := &self.subfonts[index].?
		if !ok {
			return {}, scale_error_from_error(.Malformed)
		}
		hinted = cached
	} else {
		read_err: read_fonts.Error
		read, read_err = hinted_subfont_make(cff, index, coords, self.ppem)
		if read_err != .None {
			return {}, scale_error_from_error(read_err)
		}
		hinted = &read
	}
	path := read_fonts.path_command_sink_make(sink)
	filter := read_fonts.nop_filter_sink_make(&path.command_sink)
	// Hinting runs at scale, so only the matrix is left to apply.
	transform := hinted_transforming_sink_make(&filter.command_sink, hinted.transform.matrix_)
	hinted_sink := &filter.command_sink
	if hinted.transform.matrix_ != font_types.matrix_identity(font_types.Fixed) {
		hinted_sink = &transform.command_sink
	}
	hinting := hinting_sink_make(&hinted.hint_state, hinted_sink)
	width, eval_err := read_fonts.cff_font_evaluate_charstring(
		cff,
		&hinted.subfont,
		glyph,
		coords,
		&hinting.command_sink,
	)
	if eval_err != .None {
		return {}, scale_error_from_error(eval_err)
	}
	stated_width, has_width := width.?
	// A subfont with no default width leaves the metrics tables,
	// read in whole units as FreeType rounds them.
	if !has_width {
		glyph_metrics := read_fonts.font_glyph_metrics(font)
		advance := font_types.f48_dot16_round(read_fonts.glyph_metrics_h_advance_exact(&glyph_metrics, glyph))
		stated_width = font_types.fixed_from_i32(font_types.f48_dot16_to_i32(advance))
	}
	// Hinting was asked for, so the advance is rounded as FreeType
	// rounds it.
	advance_width := font_types.fixed_to_f32(
		font_types.fixed_round(read_fonts.ps_transform_h_metric(&hinted.transform, stated_width)),
	)
	metrics = read_fonts.DRAWN_METRICS_DEFAULT
	// A charstring can state a width below zero. Report none and
	// leave the caller to its linear metrics.
	if advance_width >= 0.0 {
		metrics.h_advance = advance_width
	}
	return metrics, nil
}

// Converts the parameters read by read_fonts into the hinter's parameters.
//
// The two types have the same fields.
@(private)
hint_params :: proc(params: read_fonts.Hinting_Params) -> Hint_Params {
	return {
		blues = params.blues,
		family_blues = params.family_blues,
		other_blues = params.other_blues,
		family_other_blues = params.family_other_blues,
		blue_scale = params.blue_scale,
		blue_shift = params.blue_shift,
		blue_fuzz = params.blue_fuzz,
		language_group = params.language_group,
	}
}
