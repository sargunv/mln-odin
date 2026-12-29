package mln_third_party_skrifa

// Glyph specific metrics.
//
// Metrics are various measurements that define positioning and layout
// characteristics for a font. Glyph metrics apply to single glyphs. For
// example, the advance width value describes the distance between two
// consecutive glyphs on a line.
//
// ### Selecting an "instance"
// Glyph specific metrics accept two additional pieces of information
// to select the desired instance of a font:
// * Size: represented by the `Size` type, this determines the scaling factor that is
//   applied to all metrics.
// * Normalized variation coordinates: represented by the `Location_Ref` type,
//   these define the position in design space for a variable font. For a non-variable
//   font, these coordinates are ignored and you can pass `Location_Ref{}`
//   as an argument for this parameter.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Glyph specific metrics.
//
// Borrows the font's data and the location's coordinates: valid until either is
// freed.
Glyph_Metrics :: struct {
	glyph_count:           u32,
	fixed_scale:           Fixed_Scale_Factor,
	h_metrics:             []read_fonts.Long_Metric, // Borrowed: valid until the font's data is freed.
	default_advance_width: u16,
	hvar:                  Maybe(read_fonts.Hvar),
	gvar:                  Maybe(read_fonts.Selected_Gvar),
	loca_glyf:             Maybe(Glyph_Metrics_Loca_Glyf),
	coords:                []Normalized_Coord, // Borrowed: valid until the location's coordinates are freed.
}

// The tables that the phantom points of a glyph are read from.
Glyph_Metrics_Loca_Glyf :: struct {
	loca: read_fonts.Loca,
	glyf: read_fonts.Glyf,
}

// Creates new glyph metrics from the given font, size, and location in
// normalized variation space.
glyph_metrics_make :: proc(font: ^read_fonts.Font_Ref, size: Size, location: Location_Ref) -> Glyph_Metrics {
	self: Glyph_Metrics
	if maxp, err := read_fonts.table_provider_selected_maxp(font); err == nil {
		self.glyph_count = read_fonts.selected_maxp_num_glyphs(&maxp)
	}
	upem: u16
	if head, err := read_fonts.table_provider_head(font); err == nil {
		upem = read_fonts.head_units_per_em(&head)
	}
	self.fixed_scale = Fixed_Scale_Factor(size_fixed_linear_scale(size, upem))
	self.coords = location_ref_effective_coords(location)
	if hmtx, err := read_fonts.table_provider_h_glyph_metric_records(font); err == nil {
		self.h_metrics = hmtx.metrics
		if len(self.h_metrics) != 0 {
			self.default_advance_width = read_fonts.long_metric_advance(self.h_metrics[len(self.h_metrics) - 1])
		}
	}
	if hvar, err := read_fonts.table_provider_hvar(font); err == nil {
		self.hvar = hvar
	}
	if gvar, err := read_fonts.table_provider_selected_gvar(font); err == nil {
		self.gvar = gvar
	}
	if glyf, loca, err := read_fonts.table_provider_selected_glyf_loca(font, nil); err == nil {
		self.loca_glyf = Glyph_Metrics_Loca_Glyf{loca, glyf}
	}
	return self
}

// Returns the advance width for the specified glyph.
//
// If normalized coordinates were provided when constructing glyph metrics and
// an `HVAR` table is present, applies the appropriate delta.
// A varied advance below zero is clamped to zero before scaling.
//
// Returns `ok = false` if `glyph_id >= self.glyph_count` or the underlying font
// data is invalid.
glyph_metrics_advance_width :: proc(
	self: ^Glyph_Metrics,
	glyph_id: font_types.Glyph_Id,
) -> (
	advance_width: f32,
	ok: bool,
) {
	gid := u32(glyph_id)
	if gid >= self.glyph_count {
		return 0, false
	}
	advance := i32(self.default_advance_width)
	if int(gid) < len(self.h_metrics) {
		advance = i32(read_fonts.long_metric_advance(self.h_metrics[gid]))
	}
	if hvar, has_hvar := &self.hvar.?; has_hvar {
		// The delta is exact, and this rounds it to a whole design
		// unit before it is added.
		// https://github.com/freetype/freetype/blob/7838c78f53f206ac5b8e9cefde548aa81cb00cf4/src/truetype/ttgxvar.c#L1027
		if delta, has_delta := read_fonts.hvar_advance_delta(hvar, glyph_id, self.coords); has_delta {
			advance += font_types.f48_dot16_to_i32(delta)
		}
	} else if self.gvar != nil {
		deltas, _ := glyph_metrics_metric_deltas_from_gvar(self, glyph_id)
		advance += deltas[1]
	}
	return fixed_scale_factor_apply(self.fixed_scale, max(advance, 0)), true
}

// The changes `coords` makes to the glyph's left side bearing and advance.
@(private = "file")
glyph_metrics_metric_deltas_from_gvar :: proc(
	self: ^Glyph_Metrics,
	glyph_id: font_types.Glyph_Id,
) -> (
	metric_deltas: [2]i32,
	ok: bool,
) {
	loca_glyf := (&self.loca_glyf.?) or_return
	gvar := (&self.gvar.?) or_return
	deltas := read_fonts.selected_gvar_phantom_point_deltas(
		gvar,
		&loca_glyf.glyf,
		&loca_glyf.loca,
		self.coords,
		glyph_id,
	) or_return
	font_types.point_sub_assign(&deltas[1], deltas[0])
	return {font_types.fixed_to_i32(deltas[0].x), font_types.fixed_to_i32(deltas[1].x)}, true
}

// A 16.16 factor that scales font units to 26.6 pixels.
@(private)
Fixed_Scale_Factor :: distinct font_types.Fixed

@(private)
fixed_scale_factor_apply :: #force_inline proc(self: Fixed_Scale_Factor, value: i32) -> f32 {
	// Match FreeType metric scaling
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/80a507a6b8e3d2906ad2c8ba69329bd2fb2a85ef/src/base/ftadvanc.c#L50>
	return font_types.fixed_to_f32(
		font_types.fixed_mul_div(font_types.Fixed(self), font_types.Fixed(value), font_types.Fixed(64)),
	)
}
