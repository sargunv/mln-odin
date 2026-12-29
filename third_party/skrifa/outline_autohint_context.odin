package mln_third_party_skrifa

import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Provides the font data the autohinter reads at one location in the variation
// space.
//
// An implementation embeds an `Autohint_Context` and finds itself from it with
// `container_of`; callers borrow `^Autohint_Context`.
@(private)
Autohint_Context :: struct {
	vtable: ^Autohint_Context_VTable,
}

@(private)
Autohint_Context_VTable :: struct {
	// Returns the normalized variation coordinates of the location.
	coords:           proc(self: ^Autohint_Context) -> []font_types.F2_Dot14,
	// Returns the number of glyphs that can be assigned a style.
	glyph_count:      proc(self: ^Autohint_Context) -> u32,
	units_per_em:     proc(self: ^Autohint_Context) -> i32,
	style:            proc(self: ^Autohint_Context) -> Style,
	is_fixed_pitch:   proc(self: ^Autohint_Context) -> bool,
	// Returns true if the character map is a symbol map, which yields no
	// metrics.
	is_symbol:        proc(self: ^Autohint_Context) -> bool,
	map_:             proc(self: ^Autohint_Context, ch: u32) -> (glyph: font_types.Glyph_Id, ok: bool) `debug:"map"`,
	// Calls `f` with each character and its glyph, in character order.
	for_each_mapping: proc(
		self: ^Autohint_Context,
		f: support.Closure(proc(env: rawptr, ch: u32, glyph: font_types.Glyph_Id)),
	),
	// Returns the substitution table, which is read only when shaping uses
	// it.
	gsub:             proc(self: ^Autohint_Context) -> (table: read_fonts.Gsub, ok: bool),
	// Returns the glyph definition table, which provides the variation
	// store.
	gdef:             proc(self: ^Autohint_Context) -> (table: read_fonts.Gdef, ok: bool),
	// Returns the unscaled advance width of `glyph`.
	advance_width:    proc(self: ^Autohint_Context, glyph: font_types.Glyph_Id) -> (advance: f32, ok: bool),
	// Fills `outline` with `glyph` and analyzes it.
	//
	// Returns whether the glyph is flagged as having overlapping contours or
	// components, or `ok = false` if there is no outline for `glyph`.
	fill_outline:     proc(
		self: ^Autohint_Context,
		glyph: font_types.Glyph_Id,
		outline: ^Outline,
		quirks: Quirks_Mode,
	) -> (
		has_overlaps: bool,
		ok: bool,
		err: Draw_Error,
	),
	// Draws the unscaled points of `glyph` into `buf`, or returns
	// `ok = false` if there is no outline for `glyph`.
	draw_unscaled:    proc(
		self: ^Autohint_Context,
		glyph: font_types.Glyph_Id,
		buf: ^Blue_Outline_Buf,
	) -> (
		advance: i32,
		ok: bool,
		err: Draw_Error,
	),
}

// Returns the normalized variation coordinates of the location. Borrowed:
// valid while the context is.
@(private)
autohint_context_coords :: #force_inline proc(self: ^Autohint_Context) -> []font_types.F2_Dot14 {
	return self.vtable.coords(self)
}

// Returns the number of glyphs that can be assigned a style.
@(private)
autohint_context_glyph_count :: #force_inline proc(self: ^Autohint_Context) -> u32 {
	return self.vtable.glyph_count(self)
}

@(private)
autohint_context_units_per_em :: #force_inline proc(self: ^Autohint_Context) -> i32 {
	return self.vtable.units_per_em(self)
}

@(private)
autohint_context_style :: #force_inline proc(self: ^Autohint_Context) -> Style {
	return self.vtable.style(self)
}

@(private)
autohint_context_is_fixed_pitch :: #force_inline proc(self: ^Autohint_Context) -> bool {
	return self.vtable.is_fixed_pitch(self)
}

// Returns true if the character map is a symbol map, which yields no
// metrics.
@(private)
autohint_context_is_symbol :: #force_inline proc(self: ^Autohint_Context) -> bool {
	return self.vtable.is_symbol(self)
}

@(private)
autohint_context_map :: #force_inline proc(
	self: ^Autohint_Context,
	ch: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	return self.vtable.map_(self, ch)
}

// Calls `f` with each character and its glyph, in character order.
@(private)
autohint_context_for_each_mapping :: #force_inline proc(
	self: ^Autohint_Context,
	f: support.Closure(proc(env: rawptr, ch: u32, glyph: font_types.Glyph_Id)),
) {
	self.vtable.for_each_mapping(self, f)
}

// Returns the substitution table, which is read only when shaping uses
// it.
@(private)
autohint_context_gsub :: #force_inline proc(self: ^Autohint_Context) -> (table: read_fonts.Gsub, ok: bool) {
	return self.vtable.gsub(self)
}

// Returns the glyph definition table, which provides the variation
// store.
@(private)
autohint_context_gdef :: #force_inline proc(self: ^Autohint_Context) -> (table: read_fonts.Gdef, ok: bool) {
	return self.vtable.gdef(self)
}

// Returns the unscaled advance width of `glyph`.
@(private)
autohint_context_advance_width :: #force_inline proc(
	self: ^Autohint_Context,
	glyph: font_types.Glyph_Id,
) -> (
	advance: f32,
	ok: bool,
) {
	return self.vtable.advance_width(self, glyph)
}

// Fills `outline` with `glyph` and analyzes it.
//
// Returns whether the glyph is flagged as having overlapping contours or
// components, or `ok = false` if there is no outline for `glyph`. `ok` is
// true when `err` is not nil.
@(private)
autohint_context_fill_outline :: #force_inline proc(
	self: ^Autohint_Context,
	glyph: font_types.Glyph_Id,
	outline: ^Outline,
	quirks: Quirks_Mode,
) -> (
	has_overlaps: bool,
	ok: bool,
	err: Draw_Error,
) {
	return self.vtable.fill_outline(self, glyph, outline, quirks)
}

// Draws the unscaled points of `glyph` into `buf`, or returns
// `ok = false` if there is no outline for `glyph`. `ok` is true when `err`
// is not nil.
@(private)
autohint_context_draw_unscaled :: #force_inline proc(
	self: ^Autohint_Context,
	glyph: font_types.Glyph_Id,
	buf: ^Blue_Outline_Buf,
) -> (
	advance: i32,
	ok: bool,
	err: Draw_Error,
) {
	return self.vtable.draw_unscaled(self, glyph, buf)
}

// An autohinting context for a read_fonts `Font` at the font's location.
//
// Pass it as `&cx.autohint_context`. It owns nothing.
@(private)
Font_Context :: struct {
	autohint_context: Autohint_Context,
	font:             ^read_fonts.Font, // Borrowed: valid while the context is.
	charmap:          read_fonts.Charmap,
	outlines:         read_fonts.Outline_Glyphs,
	// The glyph being drawn, already resolved by the caller.
	drawn:            ^read_fonts.Outline_Glyph, // Borrowed: valid while the context is; nil for none.
}

// Creates a context that reads glyphs from `outlines`. It borrows `font`.
@(private)
font_context_make :: proc(font: ^read_fonts.Font, outlines: read_fonts.Outline_Glyphs) -> Font_Context {
	return {
		autohint_context = {vtable = &font_context_vtable},
		font = font,
		charmap = read_fonts.font_charmap(font),
		outlines = outlines,
	}
}

// Creates a context for drawing `outline`, one of `outlines`. It borrows
// `font` and `outline`.
//
// The caller has already resolved `outline`, so it is not looked up
// again.
@(private)
font_context_for_glyph :: proc(
	font: ^read_fonts.Font,
	outlines: read_fonts.Outline_Glyphs,
	outline: ^read_fonts.Outline_Glyph,
) -> Font_Context {
	self := font_context_make(font, outlines)
	self.drawn = outline
	return self
}

// Resolves `glyph`, using the glyph being drawn if it matches and the
// collection otherwise.
@(private = "file")
font_context_resolve :: proc(
	self: ^Font_Context,
	glyph: font_types.Glyph_Id,
) -> (
	outline: read_fonts.Outline_Glyph,
	ok: bool,
) {
	if self.drawn != nil && read_fonts.outline_glyph_glyph(self.drawn) == glyph {
		return read_fonts.outline_glyph_clone(self.drawn), true
	}
	return read_fonts.outline_glyphs_get(&self.outlines, glyph)
}

// Writes `outline` into `sink` in font units and returns its advance.
//
// A `glyf` outline provides its advance through its phantom points, with
// variations applied. The other formats read it from the metrics
// tables.
@(private = "file")
font_context_draw_unscaled_into :: proc(
	self: ^Font_Context,
	outline: ^read_fonts.Outline_Glyph,
	sink: ^read_fonts.Unscaled_Outline_Sink,
) -> (
	advance: i32,
	err: Draw_Error,
) {
	glyph := read_fonts.outline_glyph_glyph(outline)
	metrics, error := read_fonts.outline_glyph_draw_unscaled(outline, read_fonts.Draw_Memory_Scratch{}, sink)
	if error != .None {
		return 0, draw_error_from_outline_error(error, glyph)
	}
	if _, ok := outline.(read_fonts.Glyf_Glyph); ok {
		return support.saturating_cast(i32, metrics.h_advance.? or_else 0), nil
	}
	// A location can add a fraction, which FreeType rounds to a
	// whole unit.
	glyph_metrics := read_fonts.font_glyph_metrics(self.font)
	exact := read_fonts.glyph_metrics_h_advance_exact(&glyph_metrics, glyph)
	return font_types.f48_dot16_to_i32(font_types.f48_dot16_round(exact)), nil
}

@(private = "file", rodata)
font_context_vtable := Autohint_Context_VTable {
	coords           = font_context_coords,
	glyph_count      = font_context_glyph_count,
	units_per_em     = font_context_units_per_em,
	style            = font_context_style,
	is_fixed_pitch   = font_context_is_fixed_pitch,
	is_symbol        = font_context_is_symbol,
	map_             = font_context_map,
	for_each_mapping = font_context_for_each_mapping,
	gsub             = font_context_gsub,
	gdef             = font_context_gdef,
	advance_width    = font_context_advance_width,
	fill_outline     = font_context_fill_outline,
	draw_unscaled    = font_context_draw_unscaled,
}

@(private = "file")
font_context_coords :: proc(cx: ^Autohint_Context) -> []font_types.F2_Dot14 {
	self := container_of(cx, Font_Context, "autohint_context")
	return read_fonts.font_normalized_coords(self.font)
}

@(private = "file")
font_context_glyph_count :: proc(cx: ^Autohint_Context) -> u32 {
	self := container_of(cx, Font_Context, "autohint_context")
	// The style table is sized by the glyph count, which a font can
	// overstate; it never needs more entries than there are outlines.
	stored := max(u32)
	if source, ok := read_fonts.outline_glyphs_underlying_source(&self.outlines); ok {
		#partial switch source {
		case .Glyf:
			_, loca, err := read_fonts.table_provider_selected_glyf_loca(read_fonts.font_tables(self.font), nil)
			if err != nil {
				stored = 0
			} else if loca_len, fits := support.try_int_cast(u32, read_fonts.loca_len(&loca)); fits {
				stored = loca_len
			}
		case .Cff2, .Cff:
			cff := read_fonts.outline_glyphs_cff_font(&self.outlines)
			stored = read_fonts.cff_font_num_glyphs(cff) if cff != nil else 0
		}
	}
	return min(read_fonts.outline_glyphs_len(&self.outlines), stored)
}

@(private = "file")
font_context_units_per_em :: proc(cx: ^Autohint_Context) -> i32 {
	self := container_of(cx, Font_Context, "autohint_context")
	return i32(read_fonts.font_units_per_em(self.font))
}

@(private = "file")
font_context_style :: proc(cx: ^Autohint_Context) -> Style {
	self := container_of(cx, Font_Context, "autohint_context")
	// From the model, which reads a PostScript font's own dictionary
	// where an SFNT font has OS/2 and post.
	switch style in read_fonts.font_default_attributes(self.font).style {
	case read_fonts.Style_Normal:
		return Style_Normal{}
	case read_fonts.Style_Italic:
		return Style_Italic{}
	case read_fonts.Style_Oblique:
		return Style_Oblique(style.angle)
	}
	return {}
}

@(private = "file")
font_context_is_fixed_pitch :: proc(cx: ^Autohint_Context) -> bool {
	self := container_of(cx, Font_Context, "autohint_context")
	return read_fonts.font_style_metrics(self.font).is_fixed_pitch.? or_else false
}

@(private = "file")
font_context_is_symbol :: proc(cx: ^Autohint_Context) -> bool {
	self := container_of(cx, Font_Context, "autohint_context")
	return read_fonts.charmap_unicode_is_symbol(self.charmap)
}

@(private = "file")
font_context_map :: proc(cx: ^Autohint_Context, ch: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	self := container_of(cx, Font_Context, "autohint_context")
	return read_fonts.charmap_map_unicode(self.charmap, ch)
}

@(private = "file")
font_context_for_each_mapping :: proc(
	cx: ^Autohint_Context,
	f: support.Closure(proc(env: rawptr, ch: u32, glyph: font_types.Glyph_Id)),
) {
	self := container_of(cx, Font_Context, "autohint_context")
	it := read_fonts.charmap_unicodes(self.charmap)
	for ch, glyph in read_fonts.charmap_unicodes_next(&it) {
		f.call(f.env, ch, glyph)
	}
}

@(private = "file")
font_context_gsub :: proc(cx: ^Autohint_Context) -> (table: read_fonts.Gsub, ok: bool) {
	self := container_of(cx, Font_Context, "autohint_context")
	value, err := read_fonts.table_provider_gsub(read_fonts.font_tables(self.font))
	return value, err == nil
}

@(private = "file")
font_context_gdef :: proc(cx: ^Autohint_Context) -> (table: read_fonts.Gdef, ok: bool) {
	self := container_of(cx, Font_Context, "autohint_context")
	value, err := read_fonts.table_provider_gdef(read_fonts.font_tables(self.font))
	return value, err == nil
}

@(private = "file")
font_context_advance_width :: proc(cx: ^Autohint_Context, glyph: font_types.Glyph_Id) -> (advance: f32, ok: bool) {
	self := container_of(cx, Font_Context, "autohint_context")
	glyph_metrics := read_fonts.font_glyph_metrics(self.font)
	return read_fonts.glyph_metrics_h_advance(&glyph_metrics, glyph), true
}

@(private = "file")
font_context_fill_outline :: proc(
	cx: ^Autohint_Context,
	glyph: font_types.Glyph_Id,
	outline: ^Outline,
	quirks: Quirks_Mode,
) -> (
	has_overlaps: bool,
	ok: bool,
	err: Draw_Error,
) {
	self := container_of(cx, Font_Context, "autohint_context")
	source, resolved := font_context_resolve(self, glyph)
	if !resolved {
		return false, false, nil
	}
	outline_reset(outline, autohint_context_units_per_em(cx))
	advance, draw_err := font_context_draw_unscaled_into(self, &source, &outline.unscaled_outline_sink)
	if draw_err != nil {
		return false, true, draw_err
	}
	outline.advance = advance
	if err = outline_analyze_and_validate(outline, glyph, quirks); err != nil {
		return false, true, err
	}
	glyf_glyph, is_glyf := &source.(read_fonts.Glyf_Glyph)
	return is_glyf && glyf_glyph.plan.has_overlaps, true, nil
}

@(private = "file")
font_context_draw_unscaled :: proc(
	cx: ^Autohint_Context,
	glyph: font_types.Glyph_Id,
	buf: ^Blue_Outline_Buf,
) -> (
	advance: i32,
	ok: bool,
	err: Draw_Error,
) {
	self := container_of(cx, Font_Context, "autohint_context")
	source, resolved := font_context_resolve(self, glyph)
	if !resolved {
		return 0, false, nil
	}
	advance, err = font_context_draw_unscaled_into(self, &source, &buf.unscaled_outline_sink)
	return advance, true, err
}
