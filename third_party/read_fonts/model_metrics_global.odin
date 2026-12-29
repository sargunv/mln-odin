package mln_third_party_read_fonts

// Font-wide metrics.

import font_types "mln:third_party/font_types"

// The two ends of a line, in whatever unit a caller uses.
//
// Separate from `Line_Box` because the gap after a line is not part of
// where it begins and ends, and the metrics built on a line use only the
// two ends.
Line_Extents :: struct($T: typeid) {
	// Height of the line above the baseline. Never negative.
	ascender:  T,
	// Depth of the line below the baseline, as a negative value. Never
	// positive.
	descender: T,
}

// Ascender, descender and line gap from one table.
//
// In font units unless a caller names another unit. The ascender is above
// the baseline and the descender below it, whatever sign a font stores
// them with.
Line_Box :: struct($T: typeid) {
	// Height of the line above the baseline. Never negative.
	ascender:  T,
	// Depth of the line below the baseline, as a negative value. Never
	// positive.
	descender: T,
	// Extra space between the bottom of one line and the top of the next.
	line_gap:  T,
}

// Returns where this line begins and ends, without the gap after it.
//
// Text stacks by the two ends; the gap separates one run of stacked
// text from the next.
line_box_extents :: proc(self: ^Line_Box($T)) -> Line_Extents(T) {
	return {ascender = self.ascender, descender = self.descender}
}

// Returns `true` if either end of the line is away from the baseline.
//
// Some fonts leave both ends at zero, and the line is then not used.
@(private)
line_box_has_nonzero_extent :: proc(self: ^Line_Box(font_types.F48_Dot16)) -> bool {
	return self.ascender != font_types.F48_DOT16_ZERO || self.descender != font_types.F48_DOT16_ZERO
}

// Font-wide metrics.
//
// Read from `head`, `maxp`, `hhea`, `vhea` and `OS/2`, which together are a
// few hundred bytes.
//
// A font has three sets of line metrics, and they often differ.
// `hhea_line` is what macOS reads, `win_line` is what Windows reads, and
// `typo_line` is what the font asks for when `use_typo_metrics` is set.
// Choosing between them is left to the caller.
//
// A field missing from the font is nil, which is distinct from a zero
// value.
//
// `MVAR` varies most of these, so a set belongs to the location it was read
// at. The units per em, the counts, the bounding box, the widest and tallest
// advance and the average width cannot vary.
//
// # Units
//
// Measurements are in font units. They are `F48_Dot16` because a
// location can move them off a whole unit, and rounding here would decide
// for every caller how that fraction is spent.
//
// The two axes do not scale alike: `vhea_line` is
// measured across the vertical baseline rather than along it, so it scales
// on x where the horizontal sets scale on y.
Metrics :: struct {
	// Design units per em, which every measurement of the font uses.
	//
	// Always between 16 and 16384. A font with a value outside that range,
	// or with no `head`, uses 1000.
	units_per_em:       u16,
	// Design units per em as written in `head`, or zero if the font has no
	// `head`.
	//
	// Differs from `units_per_em` only for a font with
	// an unusable value, which a caller may choose to reject.
	raw_units_per_em:   u16,
	// Number of glyphs in the font.
	num_glyphs:         u32,
	// Box enclosing every glyph in the font.
	bounds:             font_types.Bounding_Box(font_types.F48_Dot16),
	// Line metrics from `hhea`.
	hhea_line:          Maybe(Line_Box(font_types.F48_Dot16)),
	// Widest advance of any glyph.
	max_h_advance:      Maybe(font_types.F48_Dot16),
	// Line metrics from `vhea`, measured across the vertical baseline.
	vhea_line:          Maybe(Line_Box(font_types.F48_Dot16)),
	// Tallest advance of any glyph.
	max_v_advance:      Maybe(font_types.F48_Dot16),
	// Typographic line metrics, from `OS/2`.
	typo_line:          Maybe(Line_Box(font_types.F48_Dot16)),
	// Whether the font asks for `typo_line` to be used
	// in preference to `hhea_line`.
	use_typo_metrics:   bool,
	// The line outside which the font asks not to be clipped.
	//
	// `OS/2` gives the descent as a positive number below the baseline.
	// This negates it, so the pair describes a line like every other pair
	// here.
	win_line:           Maybe(Line_Extents(font_types.F48_Dot16)),
	// Height of a lowercase x.
	x_height:           Maybe(font_types.F48_Dot16),
	// Height of a capital letter.
	cap_height:         Maybe(font_types.F48_Dot16),
	// Average glyph width, as the font reports it.
	average_char_width: Maybe(font_types.F48_Dot16),
}

// Reads the metrics from `tables` at `normalized_coords`.
//
// A missing or unreadable table leaves the metrics that come from it
// unset rather than failing.
//
// Pass an empty location for the font's defaults. At any other location
// `MVAR` is read and its deltas applied.
metrics_from_sfnt :: proc(tables: ^$P, normalized_coords: []font_types.F2_Dot14) -> Metrics {
	// Only at a location, so that the common case does not reach for a
	// table it has nothing to ask.
	deltas: ^Mvar_Instance
	instance: Mvar_Instance
	if len(normalized_coords) != 0 {
		if mvar, err := table_provider_mvar(tables); err == nil {
			ok: bool
			if instance, ok = mvar_at(&mvar, normalized_coords); ok {
				deltas = &instance
			}
		}
	}
	metrics: Metrics
	head, head_err := table_provider_head(tables)
	metrics.raw_units_per_em = 0 if head_err != nil else head_units_per_em(&head)
	metrics.units_per_em = global_units_per_em(metrics.raw_units_per_em)
	if head_err == nil {
		metrics.bounds = {
			x_min = font_types.f48_dot16_from_i32(i32(head_x_min(&head))),
			y_min = font_types.f48_dot16_from_i32(i32(head_y_min(&head))),
			x_max = font_types.f48_dot16_from_i32(i32(head_x_max(&head))),
			y_max = font_types.f48_dot16_from_i32(i32(head_y_max(&head))),
		}
	}
	if maxp, err := table_provider_selected_maxp(tables); err == nil {
		metrics.num_glyphs = selected_maxp_num_glyphs(&maxp)
	}
	if hhea, err := table_provider_selected_hhea(tables); err == nil {
		// `MVAR` names one horizontal ascender, descender and line gap
		// between them, so the same delta applies to whichever of these
		// two sets a caller goes on to believe.
		metrics.hhea_line = line_box(
			metric(i32(i16(selected_hhea_ascender(&hhea))), deltas, TAGS_HASC),
			metric(i32(i16(selected_hhea_descender(&hhea))), deltas, TAGS_HDSC),
			metric(i32(i16(selected_hhea_line_gap(&hhea))), deltas, TAGS_HLGP),
		)
		metrics.max_h_advance = font_types.f48_dot16_from_i32(i32(u16(selected_hhea_advance_width_max(&hhea))))
	}
	if vhea, err := table_provider_selected_vhea(tables); err == nil {
		metrics.vhea_line = line_box(
			metric(i32(i16(selected_vhea_ascender(&vhea))), deltas, TAGS_VASC),
			metric(i32(i16(selected_vhea_descender(&vhea))), deltas, TAGS_VDSC),
			metric(i32(i16(selected_vhea_line_gap(&vhea))), deltas, TAGS_VLGP),
		)
		metrics.max_v_advance = font_types.f48_dot16_from_i32(i32(u16(selected_vhea_advance_height_max(&vhea))))
	}
	if os2, err := table_provider_os2(tables); err == nil {
		metrics.typo_line = line_box(
			metric(i32(os2_s_typo_ascender(&os2)), deltas, TAGS_HASC),
			metric(i32(os2_s_typo_descender(&os2)), deltas, TAGS_HDSC),
			metric(i32(os2_s_typo_line_gap(&os2)), deltas, TAGS_HLGP),
		)
		metrics.win_line = Line_Extents(font_types.F48_Dot16) {
			ascender  = metric(i32(os2_us_win_ascent(&os2)), deltas, TAGS_HCLA),
			descender = -metric(i32(os2_us_win_descent(&os2)), deltas, TAGS_HCLD),
		}
		metrics.use_typo_metrics = .Use_Typo_Metrics in os2_fs_selection(&os2)
		if value, ok := os2_sx_height(&os2); ok {
			metrics.x_height = metric(i32(value), deltas, TAGS_XHGT)
		}
		if value, ok := os2_s_cap_height(&os2); ok {
			metrics.cap_height = metric(i32(value), deltas, TAGS_CPHT)
		}
		metrics.average_char_width = font_types.f48_dot16_from_i32(i32(os2_x_avg_char_width(&os2)))
	}
	return metrics
}

// Returns the ascender, descender and gap for horizontal text.
//
// The line is the first of these that applies:
//
// 1. The typographic line, if `OS/2` sets `USE_TYPO_METRICS`.
// 2. The `hhea` line, if either end is nonzero.
// 3. The typographic line, if either end is nonzero.
// 4. The `OS/2` clipping line, with no gap.
//
// `ok` is false if the font has no line metrics.
metrics_h_line :: proc(self: ^Metrics) -> (line: Line_Box(font_types.F48_Dot16), ok: bool) {
	hhea, has_hhea := self.hhea_line.?
	typo, has_typo := self.typo_line.?
	if has_typo && self.use_typo_metrics {
		return typo, true
	}
	if has_hhea && line_box_has_nonzero_extent(&hhea) {
		return hhea, true
	}
	if has_typo && line_box_has_nonzero_extent(&typo) {
		return typo, true
	}
	// The clipping line has no gap between one line and the next, so
	// there is none to report.
	if win, has_win := self.win_line.?; has_win {
		return {ascender = win.ascender, descender = win.descender, line_gap = font_types.F48_DOT16_ZERO}, true
	}
	return hhea, has_hhea
}

// Reads the metrics from a Type 1 font.
//
// Such a font has only a bounding box, a glyph count and a matrix. The
// ascender and descender are the top and bottom of that box. Everything
// else is unset.
metrics_from_type1 :: proc(font: ^Type1_Font) -> Metrics {
	bbox := font.bbox
	bounds := font_types.Bounding_Box(font_types.F48_Dot16) {
		x_min = font_types.fixed_to_f48dot16(bbox.x_min),
		y_min = font_types.fixed_to_f48dot16(bbox.y_min),
		x_max = font_types.fixed_to_f48dot16(bbox.x_max),
		y_max = font_types.fixed_to_f48dot16(bbox.y_max),
	}
	raw_units_per_em := u16(clamp(font.matrix_.scale, 0, i32(max(u16))))
	return {
		units_per_em = global_units_per_em(raw_units_per_em),
		raw_units_per_em = raw_units_per_em,
		num_glyphs = type1_font_num_glyphs(font),
		bounds = bounds,
		hhea_line = Line_Box(font_types.F48_Dot16) {
			ascender = bounds.y_max,
			descender = bounds.y_min,
			line_gap = font_types.F48_DOT16_ZERO,
		},
	}
}

// Reads the metrics from a standalone CFF font.
metrics_from_cff :: proc(font: ^Cff_Font) -> Metrics {
	raw_units_per_em := u16(clamp(font.upem, 0, i32(max(u16))))
	metrics := Metrics {
		units_per_em     = global_units_per_em(raw_units_per_em),
		raw_units_per_em = raw_units_per_em,
		num_glyphs       = cff_font_num_glyphs(font),
	}
	if metadata, ok := cff_font_metadata(font); ok {
		bbox := metadata.bbox
		metrics.bounds = {
			x_min = font_types.fixed_to_f48dot16(bbox.x_min),
			y_min = font_types.fixed_to_f48dot16(bbox.y_min),
			x_max = font_types.fixed_to_f48dot16(bbox.x_max),
			y_max = font_types.fixed_to_f48dot16(bbox.y_max),
		}
		metrics.hhea_line = Line_Box(font_types.F48_Dot16) {
			ascender  = metrics.bounds.y_max,
			descender = metrics.bounds.y_min,
			line_gap  = font_types.F48_DOT16_ZERO,
		}
	}
	return metrics
}

// Returns a line with its ascender above the baseline and its descender
// below it.
//
// The `hhea`, `vhea` and `OS/2` descenders are negative by the
// specification, but some fonts store them positive, which would put the
// bottom of the line above the baseline. Either end is read by its size
// alone. The gap is kept as stored.
@(private = "file")
line_box :: proc(ascender, descender, line_gap: font_types.F48_Dot16) -> Line_Box(font_types.F48_Dot16) {
	return {
		ascender = font_types.f48_dot16_abs(ascender),
		descender = -font_types.f48_dot16_abs(descender),
		line_gap = line_gap,
	}
}

// Returns the design units per em to use for a font whose `head` holds
// `stated`.
//
// This is `stated` if it is between 16 and 16384, and 1000 otherwise, which
// matches HarfBuzz.
@(private)
global_units_per_em :: proc(stated: u16) -> u16 {
	if 16 <= stated && stated <= 16384 {
		return stated
	}
	return 1000
}
