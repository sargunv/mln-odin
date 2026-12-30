package mln_third_party_harfrust

// The font data that a shaping operation sees: the types, `shaper_font_make`
// and the scale setters. The font queries are in shaper_font_2.odin.

import "core:sync"
import read_fonts "mln:third_party/read_fonts"

// A font configured for shaping and font queries.
//
// Uses the font's own character map and metrics. A scale can be set to
// change the units of the results. Borrows its font: a stack value, valid
// until the font is freed.
Shaper_Font :: struct {
	font:                  ^read_fonts.Font, // Borrowed: valid until the font is freed.
	ot:                    Ot_Data,
	aat:                   Aat_Data,
	units_per_em:          u16,
	apply_trak:            bool,
	charmap:               read_fonts.Charmap,
	// Guards `glyph_metrics`.
	glyph_metrics_once:    sync.Once,
	glyph_metrics:         read_fonts.Glyph_Metrics,
	cmap_cache:            ^Charmap_Cache, // Borrowed: valid until the font is freed (its layout cache).
	// Guards `symbol_font_page`.
	symbol_font_page_once: sync.Once,
	symbol_font_page:      u16,
	// Guards `legacy_uvs`.
	legacy_uvs_once:       sync.Once,
	// The variation sequences of DMAP, then of cmap: what a legacy Arabic
	// symbol font looks default sequences up in.
	legacy_uvs:            [2]Maybe(read_fonts.Uvs_Subtable),
	scale:                 Scale,
}

// Prepares a font for shaping, reusing its cached layout data.
shaper_font_make :: proc(font: ^read_fonts.Font) -> Shaper_Font {
	self := Shaper_Font {
		font         = font,
		ot           = empty_ot_data,
		aat          = empty_aat_data,
		units_per_em = read_fonts.font_units_per_em(font),
		charmap      = read_fonts.font_charmap(font),
		scale        = SCALE_DEFAULT,
	}
	if cached := layout_cache(font); cached != nil {
		coords := read_fonts.font_normalized_coords(font)
		// The default location can select a feature variation too, and
		// shape plan keys ask the font the same way.
		variations := read_fonts.font_feature_variations(font)
		self.ot = ot_data_make(&cached.ot, coords, variations)
		self.aat = aat_data_make(&cached.aat)
		self.apply_trak = cached.apply_trak
		self.cmap_cache = &cached.cmap
	}
	return self
}

// Sets the same scale on both axes.
shaper_font_set_scale :: proc "contextless" (self: ^Shaper_Font, scale: i32) {
	shaper_font_set_scale_separate(self, scale, scale)
}

// Returns a new shaping font with the same scale applied to both axes.
shaper_font_with_scale :: proc "contextless" (self: Shaper_Font, scale: i32) -> Shaper_Font {
	self := self
	shaper_font_set_scale(&self, scale)
	return self
}

// Sets independent horizontal and vertical scales.
shaper_font_set_scale_separate :: proc "contextless" (self: ^Shaper_Font, x_scale: i32, y_scale: i32) {
	self.scale = scale_make([2]i32{x_scale, y_scale}, i32(self.units_per_em))
}

// The extents of a glyph's ink box, in the font's scale.
//
// The bearings locate the top-left corner of the ink box relative to the
// glyph origin. Height is usually negative in a Y-up coordinate system.
Glyph_Extents :: struct {
	// Horizontal bearing from glyph origin to the left side of the ink box.
	x_bearing: i32,
	// Vertical bearing from glyph origin to the top of the ink box.
	y_bearing: i32,
	// Width of the glyph ink box.
	width:     i32,
	// Height of the glyph ink box.
	height:    i32,
}

#assert(size_of(Glyph_Extents) == 16)

// A batch of codepoints and writable nominal glyphs.
//
// Nominal glyphs must be written for consecutive codepoints starting at
// the first entry; mapping stops at the first codepoint the font has no
// glyph for.
Nominal_Glyphs :: struct {
	infos: []Glyph_Info, // Borrowed: valid until the buffer next changes.
}

// Iterates over codepoints and writable glyphs: each step yields a
// codepoint and a pointer to the glyph id slot (the glyph's
// `NORMALIZER_GLYPH_INDEX_VAR`).
@(private)
Nominal_Glyphs_Iter :: struct {
	infos: []Glyph_Info, // Borrowed: valid until the buffer next changes.
	index: int,
}

// A batch of glyphs and their writable advances.
Advances :: struct {
	infos:     []Glyph_Info, // Borrowed: valid until the buffer next changes.
	positions: []Glyph_Position, // Borrowed: valid until the buffer next changes.
}

// Iterates over glyphs and their writable advances.
@(private)
Advances_Iter :: struct {
	infos:     []Glyph_Info, // Borrowed: valid until the buffer next changes.
	positions: []Glyph_Position, // Borrowed: valid until the buffer next changes.
	index:     int,
}

@(private)
Charmap_Cache :: Cache(21, 19, 256, u32)

// Font-wide layout data shared by shapers at different variation positions,
// kept in the font's read_fonts shaping-data slot.
@(private)
Layout_Cache :: struct {
	ot:         Ot_Cache,
	aat:        Aat_Cache,
	cmap:       Charmap_Cache,
	// True if the font has both `trak` and `STAT` tables.
	apply_trak: bool,
}

// Frees the font's shaping data.
@(private)
layout_cache_destroy :: proc(self: ^Layout_Cache) {
	ot_cache_destroy(&self.ot)
	aat_cache_destroy(&self.aat)
	self^ = {}
}

// Prepared, read-only data for one font and variation position.
//
// The table views borrow a long-lived `Layout_Cache`.
@(private)
Layout_Data :: struct {
	ot:           ^Ot_Data, // Borrowed: valid until the shaper font is moved or freed.
	aat:          ^Aat_Data, // Borrowed: valid until the shaper font is moved or freed.
	units_per_em: u16,
	apply_trak:   bool,
}
