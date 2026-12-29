package mln_third_party_read_fonts

// Where outline loading gets its data.

import font_types "mln:third_party/font_types"

// Everything `outline_plan_load` needs from a font: glyphs, variation data,
// and the metrics behind the phantom points.
//
// A caller that already holds these tables implements this interface and
// hands them over. `Outline_Tables` reads them from a font instead.
//
// What it returns borrows the font data rather than the context, so glyphs
// outlive any borrow of the implementor.
//
// An implementation embeds an `Outline_Context` and finds itself from it with
// `container_of`.
Outline_Context :: struct {
	vtable: ^Outline_Context_VTable,
}

Outline_Context_VTable :: struct {
	// Returns the glyph with the given identifier, or `ok = false` if it is
	// empty.
	glyph:                proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (found: Loca_Glyph, ok: bool),
	// Variation data for a glyph, or `ok = false` if the font does not vary
	// or the glyph has none.
	glyph_variation_data: proc(
		ctx: ^Outline_Context,
		glyph: font_types.Glyph_Id,
	) -> (
		data: Glyph_Variation_Data,
		ok: bool,
	),
	// True if the font has a `gvar` table, whatever any one glyph has in it.
	//
	// Answers for the font rather than per glyph, since it decides whether
	// the delta buffers are needed at all.
	has_gvar:             proc(ctx: ^Outline_Context) -> bool,
	// Variation deltas for a glyph's four phantom points.
	//
	// `selected_gvar_phantom_point_deltas` computes these from glyf/GLYF and
	// loca/LOCA, including which glyph of a composite tree supplies the
	// metrics.
	phantom_point_deltas: proc(
		ctx: ^Outline_Context,
		glyph: font_types.Glyph_Id,
	) -> (
		deltas: [PHANTOM_POINT_COUNT]font_types.Point(font_types.Fixed),
		ok: bool,
	),
	// Normalized variation coordinates, empty for the default instance.
	//
	// The context states the location so an implementor that holds one is never
	// handed a different one. nil means empty.
	coords:               proc(ctx: ^Outline_Context) -> []font_types.F2_Dot14,
	// Scalars for `gvar`'s shared tuples at `coords`, as
	// `selected_gvar_compute_scalars` fills them.
	//
	// A scalar depends on the location and the tuple but never on the glyph,
	// so an implementor reading many glyphs at one location computes these
	// once. An empty or short slice is always correct; whatever is missing is
	// computed per glyph.
	//
	// These must be the scalars for `coords`. Scalars from another location
	// produce wrong deltas and cannot be detected. nil means empty.
	gvar_scalars:         proc(ctx: ^Outline_Context) -> []font_types.Fixed,
	// Design units per em.
	units_per_em:         proc(ctx: ^Outline_Context) -> u16,
	// Left side bearing and advance width, in font units.
	//
	// These must be unvaried, straight out of `hmtx` and never adjusted by
	// `HVAR`. The loader applies `gvar` phantom point deltas to whatever this
	// returns, so varied metrics would be varied twice.
	//
	// The phantom deltas arrive in the tuple accumulation the outline needs
	// anyway, which makes them cheaper than an `HVAR` lookup per glyph.
	h_metrics:            proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (side_bearing, advance: i32),
	// Top side bearing and vertical advance for a glyph, in font units.
	//
	// `ok = false`, the default (nil), means the font states no per glyph
	// vertical metrics. They are then derived from `h_line_metrics` and the
	// glyph's bounding box, as FreeType does for a font without `vmtx`.
	//
	// Like `h_metrics`, these must be unvaried. The vertical phantom points
	// take their variation from `gvar` deltas.
	v_metrics:            proc(
		ctx: ^Outline_Context,
		glyph: font_types.Glyph_Id,
	) -> (
		side_bearing, advance: i32,
		ok: bool,
	),
	// The ascender and descender of the line horizontal text sits on, in
	// font units.
	//
	// Only read when `v_metrics` says nothing, to derive that glyph's
	// vertical metrics.
	h_line_metrics:       proc(ctx: ^Outline_Context) -> (ascender, descender: i32),
	// True if the font has an `HVAR` table.
	//
	// Phantom point deltas apply either way, per `h_metrics`. This only tells
	// `Outline_Scale26_Dot6` to round them as FreeType rounds `HVAR` metric
	// deltas, so the output matches a FreeType build that reads `HVAR`. nil
	// means `false`.
	has_hvar:             proc(ctx: ^Outline_Context) -> bool,
}

outline_context_glyph :: #force_inline proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	found: Loca_Glyph,
	ok: bool,
) {
	return ctx.vtable.glyph(ctx, glyph)
}

outline_context_glyph_variation_data :: #force_inline proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	data: Glyph_Variation_Data,
	ok: bool,
) {
	return ctx.vtable.glyph_variation_data(ctx, glyph)
}

outline_context_has_gvar :: #force_inline proc(ctx: ^Outline_Context) -> bool {
	return ctx.vtable.has_gvar(ctx)
}

outline_context_phantom_point_deltas :: #force_inline proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	deltas: [PHANTOM_POINT_COUNT]font_types.Point(font_types.Fixed),
	ok: bool,
) {
	return ctx.vtable.phantom_point_deltas(ctx, glyph)
}

outline_context_coords :: #force_inline proc(ctx: ^Outline_Context) -> []font_types.F2_Dot14 {
	if ctx.vtable.coords == nil {
		return {}
	}
	return ctx.vtable.coords(ctx)
}

outline_context_gvar_scalars :: #force_inline proc(ctx: ^Outline_Context) -> []font_types.Fixed {
	if ctx.vtable.gvar_scalars == nil {
		return {}
	}
	return ctx.vtable.gvar_scalars(ctx)
}

outline_context_units_per_em :: #force_inline proc(ctx: ^Outline_Context) -> u16 {
	return ctx.vtable.units_per_em(ctx)
}

outline_context_h_metrics :: #force_inline proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	side_bearing, advance: i32,
) {
	return ctx.vtable.h_metrics(ctx, glyph)
}

outline_context_v_metrics :: #force_inline proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	side_bearing, advance: i32,
	ok: bool,
) {
	if ctx.vtable.v_metrics == nil {
		return 0, 0, false
	}
	return ctx.vtable.v_metrics(ctx, glyph)
}

outline_context_h_line_metrics :: #force_inline proc(ctx: ^Outline_Context) -> (ascender, descender: i32) {
	return ctx.vtable.h_line_metrics(ctx)
}

outline_context_has_hvar :: #force_inline proc(ctx: ^Outline_Context) -> bool {
	if ctx.vtable.has_hvar == nil {
		return false
	}
	return ctx.vtable.has_hvar(ctx)
}

// An `Outline_Context` that reads the tables from a font.
//
// `outline_tables_make` reads at the default instance and `outline_tables_at`
// selects a location. Nothing is cached between glyphs; a caller reading many
// glyphs at one location is better served by a context that caches.
//
// Load through `&tables.outline_context`.
Outline_Tables :: struct {
	// The interface this implements.
	outline_context: Outline_Context,
	// Glyph outlines.
	glyf:            Glyf,
	// The index into `glyf`.
	loca:            Loca,
	// Glyph variations, absent if the font does not vary.
	gvar:            Maybe(Selected_Gvar),
	// Source of the metrics for the first two phantom points.
	hmtx:            Maybe(Glyph_Metric_Records),
	// Supplies the ascender and descender for the last two.
	os2:             Maybe(Os2),
	// Only its presence is read: it changes how deltas apply to phantom
	// points.
	hvar:            Maybe(Hvar),
	// Design units per em, from `head`.
	units_per_em:    u16,
	// Set these two with `outline_tables_at`: they are only correct together.
	coords:          []font_types.F2_Dot14, // Borrowed: valid until the font data is freed.
	gvar_scalars:    []font_types.Fixed, // Borrowed: valid until the font data is freed.
}

// Reads the tables from a font.
//
// Fails if `glyf`, `loca` or `head` is missing or malformed. The rest are
// optional: without `gvar` the font is treated as non-variable, and
// without `hmtx` or `OS/2` the corresponding phantom point metrics are
// zero.
outline_tables_make :: proc(font: ^$P) -> (tables: Outline_Tables, err: Read_Error) {
	glyf, loca := table_provider_selected_glyf_loca(font, nil) or_return
	head := table_provider_head(font) or_return
	tables = Outline_Tables {
		outline_context = {vtable = &outline_tables_vtable},
		glyf = glyf,
		loca = loca,
		units_per_em = head_units_per_em(&head),
	}
	// A table that can't be read counts as absent.
	if gvar, gvar_err := table_provider_selected_gvar(font); gvar_err == nil {
		tables.gvar = gvar
	}
	if hmtx, hmtx_err := table_provider_h_glyph_metric_records(font); hmtx_err == nil {
		tables.hmtx = hmtx
	}
	if os2, os2_err := table_provider_os2(font); os2_err == nil {
		tables.os2 = os2
	}
	if hvar, hvar_err := table_provider_hvar(font); hvar_err == nil {
		tables.hvar = hvar
	}
	return tables, nil
}

// Reads at `coords` instead of the default instance.
//
// `gvar_scalars` are the shared tuple scalars for `coords`, from
// `selected_gvar_compute_scalars`; pass `{}` to compute them per glyph
// instead. They are taken together because scalars for another location
// produce wrong deltas and nothing can detect it. Both are borrowed.
outline_tables_at :: proc(
	self: Outline_Tables,
	coords: []font_types.F2_Dot14,
	gvar_scalars: []font_types.Fixed,
) -> Outline_Tables {
	tables := self
	tables.coords = coords
	tables.gvar_scalars = gvar_scalars
	return tables
}

// `Outline_Tables`'s implementation of `Outline_Context`.
@(private, rodata)
outline_tables_vtable := Outline_Context_VTable {
	glyph                = outline_tables_glyph,
	glyph_variation_data = outline_tables_glyph_variation_data,
	has_gvar             = outline_tables_has_gvar,
	phantom_point_deltas = outline_tables_phantom_point_deltas,
	coords               = outline_tables_coords,
	gvar_scalars         = outline_tables_gvar_scalars,
	units_per_em         = outline_tables_units_per_em,
	h_metrics            = outline_tables_h_metrics,
	// `v_metrics` is left at its default on purpose, so vertical metrics are
	// derived from the ascender and descender below. Reading `vmtx` and
	// `VVAR` means two more tables for a type that caches nothing, and the
	// fallback chain a font missing them still needs is involved enough to
	// be worth writing once. A context that caches, and pays for both, is
	// where that belongs.
	v_metrics            = nil,
	h_line_metrics       = outline_tables_h_line_metrics,
	has_hvar             = outline_tables_has_hvar,
}

@(private = "file")
outline_tables_glyph :: proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (found: Loca_Glyph, ok: bool) {
	self := container_of(ctx, Outline_Tables, "outline_context")
	return loca_get(&self.loca, glyph, &self.glyf)
}

@(private = "file")
outline_tables_glyph_variation_data :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	data: Glyph_Variation_Data,
	ok: bool,
) {
	self := container_of(ctx, Outline_Tables, "outline_context")
	// Missing or malformed variation data for a glyph is not an error; it
	// simply does not vary.
	gvar := (&self.gvar.?) or_return
	data, _, ok = selected_gvar_glyph_variation_data(gvar, glyph)
	return data, ok
}

@(private = "file")
outline_tables_has_gvar :: proc(ctx: ^Outline_Context) -> bool {
	self := container_of(ctx, Outline_Tables, "outline_context")
	_, ok := self.gvar.?
	return ok
}

@(private = "file")
outline_tables_phantom_point_deltas :: proc(
	ctx: ^Outline_Context,
	glyph: font_types.Glyph_Id,
) -> (
	deltas: [PHANTOM_POINT_COUNT]font_types.Point(font_types.Fixed),
	ok: bool,
) {
	self := container_of(ctx, Outline_Tables, "outline_context")
	gvar := (&self.gvar.?) or_return
	return selected_gvar_phantom_point_deltas_with_scalars(
		gvar,
		&self.glyf,
		&self.loca,
		self.coords,
		self.gvar_scalars,
		glyph,
	)
}

@(private = "file")
outline_tables_coords :: proc(ctx: ^Outline_Context) -> []font_types.F2_Dot14 {
	self := container_of(ctx, Outline_Tables, "outline_context")
	return self.coords
}

@(private = "file")
outline_tables_gvar_scalars :: proc(ctx: ^Outline_Context) -> []font_types.Fixed {
	self := container_of(ctx, Outline_Tables, "outline_context")
	return self.gvar_scalars
}

@(private = "file")
outline_tables_units_per_em :: proc(ctx: ^Outline_Context) -> u16 {
	self := container_of(ctx, Outline_Tables, "outline_context")
	return self.units_per_em
}

@(private = "file")
outline_tables_h_metrics :: proc(ctx: ^Outline_Context, glyph: font_types.Glyph_Id) -> (side_bearing, advance: i32) {
	self := container_of(ctx, Outline_Tables, "outline_context")
	if hmtx, ok := &self.hmtx.?; ok {
		// A glyph the records do not cover reads as zero.
		bearing, _ := glyph_metric_records_side_bearing(hmtx, glyph)
		width, _ := glyph_metric_records_advance(hmtx, glyph)
		return i32(bearing), i32(width)
	}
	return 0, 0
}

@(private = "file")
outline_tables_h_line_metrics :: proc(ctx: ^Outline_Context) -> (ascender, descender: i32) {
	self := container_of(ctx, Outline_Tables, "outline_context")
	if os2, ok := &self.os2.?; ok {
		return i32(os2_s_typo_ascender(os2)), i32(os2_s_typo_descender(os2))
	}
	return 0, 0
}

@(private = "file")
outline_tables_has_hvar :: proc(ctx: ^Outline_Context) -> bool {
	self := container_of(ctx, Outline_Tables, "outline_context")
	_, ok := self.hvar.?
	return ok
}
