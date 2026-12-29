package mln_third_party_read_fonts

// Outlines from the `glyf` table.

import font_types "mln:third_party/font_types"

// The arithmetic used to scale an outline.
//
// Drawing uses fixed point. Floating point is used for measurements that
// match HarfBuzz, which keeps every fraction.
@(private)
Precision :: enum u8 {
	// 26.6 fixed point, as used by FreeType.
	//
	// Values are rounded to 1/64 of a pixel during scaling. Without a size,
	// this preserves implied midpoints that fall on half units.
	Fixed,
	// Single precision floating point.
	//
	// This keeps the fraction of every coordinate and variation delta.
	Float,
}

// A TrueType outline from a `Font`, ready to load.
//
// Contains the `Outline_Plan` used for both sizing and loading, so the
// glyph is only walked once no matter how many times it is drawn. The font
// is the `Outline_Context` used for loading. To hint, pass a
// `Hinter` to `outline_plan_load` with the same context.
//
// It borrows the font.
Glyf_Glyph :: struct {
	context_: Glyf_Context `debug:"context"`,
	plan:     Outline_Plan,
}

// Returns `ok = false` if the outline cannot be planned: the glyph is missing
// or its data malformed.
@(private)
glyf_glyph_make :: proc(context_: Glyf_Context, glyph: font_types.Glyph_Id) -> (self: Glyf_Glyph, ok: bool) {
	self.context_ = context_
	plan, err := outline_plan_make(&self.context_.outline_context, glyph)
	if err != .None {
		return {}, false
	}
	self.plan = plan
	return self, true
}

// Returns the size in bytes of the working memory needed for drawing.
glyf_glyph_required_memory_size :: proc(self: ^Glyf_Glyph) -> int {
	return plan_buffer_size(&self.plan)
}

@(private)
glyf_glyph_draw :: proc(
	self: ^Glyf_Glyph,
	options: ^Draw_Options,
	precision: Precision,
	buf: []u8,
	sink: ^Path_Sink,
) -> (
	metrics: Drawn_Metrics,
	err: Error,
) {
	return draw_plan(&self.plan, &self.context_.outline_context, options, precision, buf, sink)
}

// Returns the size in bytes of the working memory needed to load the
// outline in font units.
glyf_glyph_required_memory_size_unscaled :: proc(self: ^Glyf_Glyph) -> int {
	lengths := outline_plan_buffer_lengths(&self.plan, Unscaled)
	return buffer_lengths_packed_len(&lengths, Unscaled)
}

// Loads the outline in font units and sends its points to `sink`.
@(private)
glyf_glyph_draw_unscaled :: proc(
	self: ^Glyf_Glyph,
	buf: []u8,
	sink: ^Unscaled_Outline_Sink,
) -> (
	metrics: Drawn_Metrics,
	err: Error,
) {
	lengths := outline_plan_buffer_lengths(&self.plan, Unscaled)
	buffers := buffers_from_bytes(i32, font_types.Fixed, buf, &lengths) or_return
	unscaled: Unscaled
	outline := outline_plan_load(&self.plan, &self.context_.outline_context, &unscaled, buffers, nil) or_return
	points, flags := outline.points, outline.flags
	start := 0
	for contour_end in outline.contours {
		end := int(contour_end)
		if end < start || end >= len(points) {
			return {}, .Malformed
		}
		unscaled_outline_sink_start_contour(sink)
		contour_flags := flags[start:end + 1]
		for point, i in points[start:end + 1] {
			unscaled_outline_sink_point(sink, point.x, point.y, point_flags_without_markers(contour_flags[i]))
		}
		unscaled_outline_sink_end_contour(sink)
		start = end + 1
	}
	metrics = DRAWN_METRICS_DEFAULT
	metrics.h_advance = f32(outline_ref_adjusted_advance_width(&outline))
	metrics.x_bearing = f32(outline_ref_adjusted_lsb(&outline))
	metrics.has_overlaps = self.plan.has_overlaps
	return metrics, .None
}

// Returns the size in bytes of the working memory needed to draw `plan`.
//
// The size is computed for fixed point, which has the larger layout
// because it keeps a copy of the unscaled points. A floating point draw
// fits in the same buffer.
@(private)
plan_buffer_size :: proc(plan: ^Outline_Plan) -> int {
	lengths := outline_plan_buffer_lengths(plan, Outline_Scale26_Dot6)
	return buffer_lengths_packed_len(&lengths, Outline_Scale26_Dot6)
}

// Loads `plan` into `buf` with the given options and precision, and draws
// it into `sink`.
@(private)
draw_plan :: proc(
	plan: ^Outline_Plan,
	ctx: ^Outline_Context,
	options: ^Draw_Options,
	precision: Precision,
	buf: []u8,
	sink: ^Path_Sink,
) -> (
	metrics: Drawn_Metrics,
	err: Error,
) {
	units_per_em := outline_context_units_per_em(ctx)
	switch precision {
	case .Fixed:
		scale := outline_scale26_dot6_make(options.ppem, units_per_em)
		return load_and_draw(plan, ctx, &scale, options, buf, sink)
	case .Float:
		scale := outline_scale_f32_make(options.ppem, units_per_em)
		return load_and_draw(plan, ctx, &scale, options, buf, sink)
	}
	return {}, .None
}

// `S` is one of the scales: `Outline_Scale26_Dot6` or `Outline_Scale_F32`.
@(private = "file")
load_and_draw :: proc(
	plan: ^Outline_Plan,
	ctx: ^Outline_Context,
	scale: ^$S,
	options: ^Draw_Options,
	buf: []u8,
	sink: ^Path_Sink,
) -> (
	metrics: Drawn_Metrics,
	err: Error,
) where S == Outline_Scale26_Dot6 ||
	S == Outline_Scale_F32 {
	// The types of the scale's coordinates and deltas.
	when S == Outline_Scale26_Dot6 {
		Coord :: font_types.F26_Dot6
		Delta :: font_types.Fixed
		to_f32 :: font_types.f26_dot6_to_f32
	} else {
		Coord :: f32
		Delta :: f32
		to_f32 :: proc(value: f32) -> f32 {return value}
	}
	lengths := outline_plan_buffer_lengths(plan, S)
	buffers := buffers_from_bytes(Coord, Delta, buf, &lengths) or_return
	outline := outline_plan_load(plan, ctx, scale, buffers, nil) or_return
	metrics = DRAWN_METRICS_DEFAULT
	metrics.h_advance = to_f32(outline_ref_adjusted_advance_width(&outline))
	metrics.x_bearing = to_f32(outline_ref_adjusted_lsb(&outline))
	metrics.has_overlaps = plan.has_overlaps
	if !outline_ref_to_path(&outline, options.contour_start, sink) {
		return {}, .Malformed
	}
	return metrics, .None
}

// The tables, location and scalars a `glyf` outline loads from, looked up
// once for a font.
//
// Loading asks for these for every glyph, so a draw reads them from here
// rather than from the font's caches each time.
//
// It borrows the font. Load through `&glyf_context.outline_context`.
@(private)
Glyf_Context :: struct {
	outline_context: Outline_Context,
	font:            ^Font, // Borrowed: valid until the font is destroyed.
	tables:          ^Glyf_Loca, // Borrowed: valid until the font is destroyed.
	gvar:            ^Selected_Gvar, // Borrowed: valid until the font is destroyed; nil for none.
	h_metrics:       ^Glyph_Metric_Records, // Borrowed: valid until the font is destroyed.
	v_metrics:       ^Glyph_Metric_Records, // Borrowed: valid until the font is destroyed.
	coords:          []font_types.F2_Dot14, // Borrowed: valid until the font is destroyed.
	gvar_scalars:    []font_types.Fixed, // Borrowed: valid until the font is destroyed.
	// The ascender and descender that place vertical phantom points for a
	// font with no vertical metrics.
	h_line:          [2]i32,
	num_glyphs:      u32,
	units_per_em:    u16,
	has_hvar:        bool,
}

// Returns the context for `font`, or `ok = false` if it has no `glyf` table.
@(private)
glyf_context_make :: proc(font: ^Font) -> (self: Glyf_Context, ok: bool) {
	tables := font_selected_glyf_loca(font)
	if tables == nil {
		return {}, false
	}
	v_metrics := font_v_metric_records(font)
	h_line: [2]i32
	if glyph_metric_records_is_empty(v_metrics) {
		ctx := font_outline_context(font)
		h_line[0], h_line[1] = outline_context_h_line_metrics(&ctx.outline_context)
	}
	return {
			outline_context = {vtable = &glyf_context_vtable},
			font = font,
			tables = tables,
			gvar = font_selected_gvar(font),
			h_metrics = font_h_metric_records(font),
			v_metrics = v_metrics,
			coords = font_normalized_coords(font),
			gvar_scalars = font_gvar_scalars(font),
			h_line = h_line,
			num_glyphs = font_num_glyphs(font),
			units_per_em = font_units_per_em(font),
			has_hvar = font_hvar(font) != nil,
		},
		true
}

// Returns the bearing and advance in `records` for `glyph`.
@(private = "file")
glyf_context_metrics :: proc(
	self: ^Glyf_Context,
	records: ^Glyph_Metric_Records,
	glyph: font_types.Glyph_Id,
) -> (
	side_bearing, advance: i32,
) {
	stated_side_bearing := glyph_metric_records_stated_side_bearing(records, glyph) or_else 0
	return font_types.f48_dot16_to_i32(
		stated_side_bearing,
	), font_types.f48_dot16_to_i32(glyph_metric_records_stated_advance(records, self.num_glyphs, glyph))
}

@(private = "file", rodata)
glyf_context_vtable := Outline_Context_VTable {
	glyph                = glyf_context_glyph,
	glyph_variation_data = glyf_context_glyph_variation_data,
	has_gvar             = glyf_context_has_gvar,
	phantom_point_deltas = glyf_context_phantom_point_deltas,
	coords               = glyf_context_coords,
	gvar_scalars         = glyf_context_gvar_scalars,
	units_per_em         = glyf_context_units_per_em,
	h_metrics            = glyf_context_h_metrics,
	v_metrics            = glyf_context_v_metrics,
	h_line_metrics       = glyf_context_h_line_metrics,
	has_hvar             = glyf_context_has_hvar,
}

@(private = "file")
glyf_context_glyph :: proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (found: Loca_Glyph, ok: bool) {
	self := container_of(ctx, Glyf_Context, "outline_context")
	return loca_get(&self.tables.loca, glyph, &self.tables.glyf)
}

@(private = "file")
glyf_context_glyph_variation_data :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	data: Glyph_Variation_Data,
	ok: bool,
) {
	self := container_of(ctx, Glyf_Context, "outline_context")
	if self.gvar == nil {
		return {}, false
	}
	// `ok` is false on an error, and for a glyph with no data.
	data, _, ok = selected_gvar_glyph_variation_data(self.gvar, glyph)
	return data, ok
}

@(private = "file")
glyf_context_has_gvar :: proc(ctx: ^Outline_Context) -> bool {
	self := container_of(ctx, Glyf_Context, "outline_context")
	return self.gvar != nil
}

@(private = "file")
glyf_context_phantom_point_deltas :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	deltas: [PHANTOM_POINT_COUNT]font_types.Point(font_types.Fixed),
	ok: bool,
) {
	self := container_of(ctx, Glyf_Context, "outline_context")
	if self.gvar == nil {
		return {}, false
	}
	return selected_gvar_phantom_point_deltas_with_scalars(
		self.gvar,
		&self.tables.glyf,
		&self.tables.loca,
		self.coords,
		self.gvar_scalars,
		glyph,
	)
}

@(private = "file")
glyf_context_gvar_scalars :: proc(ctx: ^Outline_Context) -> []font_types.Fixed {
	self := container_of(ctx, Glyf_Context, "outline_context")
	return self.gvar_scalars
}

@(private = "file")
glyf_context_coords :: proc(ctx: ^Outline_Context) -> []font_types.F2_Dot14 {
	self := container_of(ctx, Glyf_Context, "outline_context")
	return self.coords
}

@(private = "file")
glyf_context_units_per_em :: proc(ctx: ^Outline_Context) -> u16 {
	self := container_of(ctx, Glyf_Context, "outline_context")
	return self.units_per_em
}

@(private = "file")
glyf_context_h_metrics :: proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (side_bearing, advance: i32) {
	self := container_of(ctx, Glyf_Context, "outline_context")
	return glyf_context_metrics(self, self.h_metrics, glyph)
}

@(private = "file")
glyf_context_v_metrics :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	side_bearing, advance: i32,
	ok: bool,
) {
	self := container_of(ctx, Glyf_Context, "outline_context")
	if glyph_metric_records_is_empty(self.v_metrics) {
		return 0, 0, false
	}
	side_bearing, advance = glyf_context_metrics(self, self.v_metrics, glyph)
	return side_bearing, advance, true
}

@(private = "file")
glyf_context_h_line_metrics :: proc(ctx: ^Outline_Context) -> (ascender, descender: i32) {
	self := container_of(ctx, Glyf_Context, "outline_context")
	return self.h_line[0], self.h_line[1]
}

@(private = "file")
glyf_context_has_hvar :: proc(ctx: ^Outline_Context) -> bool {
	self := container_of(ctx, Glyf_Context, "outline_context")
	return self.has_hvar
}

// A font read at a location other than its own.
//
// A `VARC` component defines its own coordinates, so its glyph is loaded
// through this type rather than the font. The font's cached scalars only
// apply to its own location, so this type does not provide them.
//
// Made with `font_at_make`; load through `&font_at.outline_context`.
@(private)
Font_At :: struct {
	outline_context: Outline_Context,
	context_:        Glyf_Context `debug:"context"`,
	coords:          []font_types.F2_Dot14, // Borrowed: valid while the location is used.
}

@(private)
font_at_make :: proc(context_: Glyf_Context, coords: []font_types.F2_Dot14) -> Font_At {
	return {outline_context = {vtable = &font_at_vtable}, context_ = context_, coords = coords}
}

@(private = "file", rodata)
font_at_vtable := Outline_Context_VTable {
	glyph                = font_at_glyph,
	glyph_variation_data = font_at_glyph_variation_data,
	has_gvar             = font_at_has_gvar,
	phantom_point_deltas = font_at_phantom_point_deltas,
	coords               = font_at_coords,
	units_per_em         = font_at_units_per_em,
	h_metrics            = font_at_h_metrics,
	v_metrics            = font_at_v_metrics,
	h_line_metrics       = font_at_h_line_metrics,
	has_hvar             = font_at_has_hvar,
}

@(private = "file")
font_at_glyph :: proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (found: Loca_Glyph, ok: bool) {
	self := container_of(ctx, Font_At, "outline_context")
	return glyf_context_glyph(&self.context_.outline_context, glyph)
}

@(private = "file")
font_at_glyph_variation_data :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	data: Glyph_Variation_Data,
	ok: bool,
) {
	self := container_of(ctx, Font_At, "outline_context")
	return glyf_context_glyph_variation_data(&self.context_.outline_context, glyph)
}

@(private = "file")
font_at_has_gvar :: proc(ctx: ^Outline_Context) -> bool {
	self := container_of(ctx, Font_At, "outline_context")
	return glyf_context_has_gvar(&self.context_.outline_context)
}

@(private = "file")
font_at_phantom_point_deltas :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	deltas: [PHANTOM_POINT_COUNT]font_types.Point(font_types.Fixed),
	ok: bool,
) {
	self := container_of(ctx, Font_At, "outline_context")
	if self.context_.gvar == nil {
		return {}, false
	}
	return selected_gvar_phantom_point_deltas_with_scalars(
		self.context_.gvar,
		&self.context_.tables.glyf,
		&self.context_.tables.loca,
		self.coords,
		nil,
		glyph,
	)
}

@(private = "file")
font_at_coords :: proc(ctx: ^Outline_Context) -> []font_types.F2_Dot14 {
	self := container_of(ctx, Font_At, "outline_context")
	return self.coords
}

@(private = "file")
font_at_units_per_em :: proc(ctx: ^Outline_Context) -> u16 {
	self := container_of(ctx, Font_At, "outline_context")
	return self.context_.units_per_em
}

@(private = "file")
font_at_h_metrics :: proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (side_bearing, advance: i32) {
	self := container_of(ctx, Font_At, "outline_context")
	return glyf_context_h_metrics(&self.context_.outline_context, glyph)
}

@(private = "file")
font_at_v_metrics :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	side_bearing, advance: i32,
	ok: bool,
) {
	self := container_of(ctx, Font_At, "outline_context")
	return glyf_context_v_metrics(&self.context_.outline_context, glyph)
}

@(private = "file")
font_at_h_line_metrics :: proc(ctx: ^Outline_Context) -> (ascender, descender: i32) {
	self := container_of(ctx, Font_At, "outline_context")
	return self.context_.h_line[0], self.context_.h_line[1]
}

@(private = "file")
font_at_has_hvar :: proc(ctx: ^Outline_Context) -> bool {
	self := container_of(ctx, Font_At, "outline_context")
	return self.context_.has_hvar
}
