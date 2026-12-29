package mln_third_party_read_fonts

// Metrics used to style text and decorations.

import font_types "mln:third_party/font_types"

// The size and placement of a subscript or superscript em box.
//
// Values are in font units unless a caller names another unit.
Script_Metrics :: struct($T: typeid) {
	// Suggested width of the script em box.
	x_size:   T,
	// Suggested height of the script em box.
	y_size:   T,
	// Horizontal offset from the base glyph.
	x_offset: T,
	// Vertical offset from the baseline. A positive subscript offset is below
	// it; a positive superscript offset is above it, as in `OS/2`.
	y_offset: T,
}

// The position and thickness of an underline or strikethrough.
//
// Position is measured from the baseline to the top of the stroke. Values are
// in font units unless a caller names another unit.
Decoration :: struct($T: typeid) {
	// Position of the top of the stroke relative to the baseline.
	position:  T,
	// Suggested stroke thickness.
	thickness: T,
}

// Font-wide style measurements from `OS/2` and `post`, or Type 1 font info.
//
// Unlike `Metrics`, reading these may require the `post` table.
// Each group is nil if its source table is missing or unreadable. At a
// non-default location, `MVAR` deltas are applied without rounding. The italic
// angle remains the value in `post`; normalized coordinates alone do not
// provide the user-space `slnt` value needed to adjust it.
Style_Metrics :: struct {
	// Design units per em, which the measurements use.
	//
	// The same as `Metrics.units_per_em`.
	units_per_em:   u16,
	// Suggested subscript em box and placement, from `OS/2`.
	subscript:      Maybe(Script_Metrics(font_types.F48_Dot16)),
	// Suggested superscript em box and placement, from `OS/2`.
	superscript:    Maybe(Script_Metrics(font_types.F48_Dot16)),
	// Suggested underline, from `post`.
	underline:      Maybe(Decoration(font_types.F48_Dot16)),
	// Suggested strikethrough, from `OS/2`.
	strike_through: Maybe(Decoration(font_types.F48_Dot16)),
	// Italic angle in degrees, from `post`. This is not a length.
	italic_angle:   Maybe(font_types.Fixed),
	// Whether `post` reports a fixed pitch.
	is_fixed_pitch: Maybe(bool),
}

// Reads style measurements from `tables` at `normalized_coords`.
//
// Pass an empty location for the font's defaults. Missing or unreadable
// tables leave their measurements unset.
style_metrics_from_sfnt :: proc(tables: ^$P, normalized_coords: []font_types.F2_Dot14) -> Style_Metrics {
	instance: Mvar_Instance
	deltas: ^Mvar_Instance
	if len(normalized_coords) != 0 {
		if mvar, err := table_provider_mvar(tables); err == nil {
			if found, ok := mvar_at(&mvar, normalized_coords); ok {
				instance = found
				deltas = &instance
			}
		}
	}
	metrics: Style_Metrics
	head, head_err := table_provider_head(tables)
	metrics.units_per_em = global_units_per_em(0 if head_err != nil else head_units_per_em(&head))
	if os2, err := table_provider_os2(tables); err == nil {
		metrics.subscript = Script_Metrics(font_types.F48_Dot16) {
			x_size   = metric(i32(os2_y_subscript_x_size(&os2)), deltas, TAGS_SBXS),
			y_size   = metric(i32(os2_y_subscript_y_size(&os2)), deltas, TAGS_SBYS),
			x_offset = metric(i32(os2_y_subscript_x_offset(&os2)), deltas, TAGS_SBXO),
			y_offset = metric(i32(os2_y_subscript_y_offset(&os2)), deltas, TAGS_SBYO),
		}
		metrics.superscript = Script_Metrics(font_types.F48_Dot16) {
			x_size   = metric(i32(os2_y_superscript_x_size(&os2)), deltas, TAGS_SPXS),
			y_size   = metric(i32(os2_y_superscript_y_size(&os2)), deltas, TAGS_SPYS),
			x_offset = metric(i32(os2_y_superscript_x_offset(&os2)), deltas, TAGS_SPXO),
			y_offset = metric(i32(os2_y_superscript_y_offset(&os2)), deltas, TAGS_SPYO),
		}
		metrics.strike_through = Decoration(font_types.F48_Dot16) {
			position  = metric(i32(os2_y_strikeout_position(&os2)), deltas, TAGS_STRO),
			thickness = metric(i32(os2_y_strikeout_size(&os2)), deltas, TAGS_STRS),
		}
	}
	if post, err := table_provider_post(tables); err == nil {
		metrics.underline = Decoration(font_types.F48_Dot16) {
			position  = metric(i32(i16(post_underline_position(&post))), deltas, TAGS_UNDO),
			thickness = metric(i32(i16(post_underline_thickness(&post))), deltas, TAGS_UNDS),
		}
		metrics.italic_angle = post_italic_angle(&post)
		metrics.is_fixed_pitch = post_is_fixed_pitch(&post) != 0
	}
	return metrics
}

// Reads the style measurements from a Type 1 font.
//
// Its underline center is converted to the top edge used by
// `Decoration`. Type 1 has no subscript, superscript or strikethrough.
style_metrics_from_type1 :: proc(font: ^Type1_Font) -> Style_Metrics {
	// Type 1 locates the underline by its center, whereas `post` locates
	// its top edge. Keep the public decoration convention consistent.
	underline_top :=
		font_types.f48_dot16_from_i32(font.underline_position) +
		font_types.F48_Dot16(i64(font.underline_thickness) << 15)
	return {
		units_per_em = global_units_per_em(u16(clamp(font.matrix_.scale, 0, i32(max(u16))))),
		underline = Decoration(font_types.F48_Dot16) {
			position = underline_top,
			thickness = font_types.f48_dot16_from_i32(font.underline_thickness),
		},
		italic_angle = font_types.fixed_from_i32(font.italic_angle),
		is_fixed_pitch = font.is_fixed_pitch,
	}
}

// Reads style measurements from a standalone CFF font.
style_metrics_from_cff :: proc(font: ^Cff_Font) -> Style_Metrics {
	units_per_em := global_units_per_em(u16(clamp(font.upem, 0, i32(max(u16)))))
	metadata, ok := cff_font_metadata(font)
	if !ok {
		return {units_per_em = units_per_em}
	}
	thickness := font_types.fixed_to_f48dot16(metadata.underline_thickness)
	return {
		units_per_em = units_per_em,
		underline = Decoration(font_types.F48_Dot16) {
			position = font_types.fixed_to_f48dot16(metadata.underline_position) +
			font_types.F48_Dot16(i64(thickness) >> 1),
			thickness = thickness,
		},
		italic_angle = metadata.italic_angle,
		is_fixed_pitch = metadata.is_fixed_pitch,
	}
}
