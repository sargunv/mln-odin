package mln_third_party_skrifa

// Styles, scripts and glyph style mapping.
//
// The classes of styles and scripts and most procs of these types are in
// `outline_autohint_style_2.odin`.

import "mln:support"

// Defines the script and style associated with a single glyph.
//
// A glyph without a style has `GLYPH_STYLE_DEFAULT`, not the zero value.
Glyph_Style :: distinct u16

// Sentinel for unused styles in `Glyph_Style_Map.metrics_map`.
@(private)
UNMAPPED_STYLE :: u8(0xFF)

// Maps glyph identifiers to glyph styles.
//
// Also keeps track of the styles that are actually used so we can allocate
// an appropriately sized metrics array.
//
// The empty map is `glyph_style_map_default()`, not the zero value.
// `Glyph_Styles` shares it: `support.arc_create(map_, glyph_style_map_destroy,
// allocator)`. Crosses threads.
@(private)
Glyph_Style_Map :: struct {
	using arc:     support.Arc,
	// List of styles, indexed by glyph id.
	styles:        [dynamic]Glyph_Style, // Owned.
	// Maps an actual style class index into a compacted index for the
	// metrics table.
	//
	// Uses `0xFF` to signify unused styles.
	metrics_map:   [MAX_STYLES]u8,
	// Number of metrics styles in use.
	metrics_count: u8,
}

// Frees the styles. Leaves the zero value but for `arc`.
@(private)
glyph_style_map_destroy :: proc(self: ^Glyph_Style_Map) {
	delete(self.styles)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// The number of style classes in `generated_autohint_styles.odin`, which
// asserts it.
@(private)
MAX_STYLES :: 91
