package mln_third_party_read_fonts

// Scalable glyph outlines.
//
// `Outline_Glyphs` loads outlines from the source selected by a
// `Glyph_Source_Order`. Each `Outline_Glyph` identifies its source: a
// `Glyf_Glyph`, `Cff_Glyph`, `Type1_Glyph` or `Outline_Varc_Glyph`.
// Each of these provides access to the source's own types, which are needed
// for hinting. These are the `glyf` loader in tables_glyf_outline.odin and
// the charstrings in ps_charstring.odin.
//
// Outlines are drawn as paths into a `Path_Sink`. A `Dynamic_Path_Sink`
// collects a path, `Path_Control_Bounds_Sink` measures it,
// `Path_Transform_Sink` transforms it, and `Path_Null_Sink` discards it.

// A table that provides outlines.
// derive(Debug)
Outline_Source :: enum u8 {
	// Variable composites in `VARC`.
	//
	// The components are drawn from one of the other outline sources.
	Varc,
	// TrueType outlines in `glyf`.
	Glyf,
	// Variable PostScript outlines in `CFF2`.
	Cff2,
	// PostScript outlines in a `CFF` table or a standalone CFF font.
	Cff,
	// Charstrings of a Type 1 font.
	Type1,
}

glyph_source_from_outline_source :: proc(source: Outline_Source) -> Glyph_Source {
	switch source {
	case .Varc:
		return .Varc
	case .Glyf:
		return .Glyf
	case .Cff2:
		return .Cff2
	case .Cff:
		return .Cff
	case .Type1:
		return .Type1
	}
	return {}
}

// `err` is `source` if that source has no outlines, nil otherwise.
outline_source_try_from_glyph_source :: proc(
	source: Glyph_Source,
) -> (
	outline_source: Outline_Source,
	err: Maybe(Glyph_Source),
) {
	#partial switch source {
	case .Varc:
		return .Varc, nil
	case .Glyf:
		return .Glyf, nil
	case .Cff2:
		return .Cff2, nil
	case .Cff:
		return .Cff, nil
	case .Type1:
		return .Type1, nil
	case:
		return {}, source
	}
}

// How an outline is drawn.
//
// A `glyf` outline is scaled in 26.6 fixed point. Without
// a size, it is drawn in font units, with an implied on-curve point between
// two off-curve points keeping its half unit.
//
// The variation location comes from the font. Hinting is done through the
// source's own types.
//
// The zero value draws in font units.
Draw_Options :: struct {
	// Pixels per em to draw at, or nil for font units.
	ppem:          Maybe(f32),
	// Where a `glyf` contour starts when its first point is off-curve.
	contour_start: Path_Contour_Start,
}

// Working memory for drawing an outline.
//
// A `glyf` outline and a `VARC` composite need working memory to draw; a
// charstring needs none. The size an outline needs is given by its
// `required_memory_size`.
//
// The zero value is scratch memory.
Draw_Memory :: union #no_nil {
	// Short-lived scratch memory of the size the outline needs, which may be
	// allocated on the heap for a large glyph.
	Draw_Memory_Scratch,
	// Memory supplied by the caller, of at least the size the outline
	// needs.
	[]u8, // Borrowed: valid until the draw returns.
}

Draw_Memory_Scratch :: struct {}

// Returns the caller's memory, or nil for scratch memory.
//
// A `Maybe`, since memory of no bytes is not scratch: a draw into it fails
// if the outline needs any.
@(private)
draw_memory_into_buffer :: proc(self: Draw_Memory) -> Maybe([]u8) {
	if buffer, ok := self.([]u8); ok {
		return buffer
	}
	return nil
}

// What drawing an outline reports about it.
//
// Values are in the units the outline was drawn in: pixels at a size, font
// units otherwise. Hinting may adjust the advance and bearing.
//
// Start from `DRAWN_METRICS_DEFAULT`, not from the zero value.
Drawn_Metrics :: struct {
	// The horizontal advance, if the outline provides one.
	//
	// A `glyf` outline provides it through its phantom points, with
	// variations applied. A charstring provides it directly. A `VARC`
	// composite has none.
	h_advance:       Maybe(f32),
	// The left side bearing, if the outline provides one.
	//
	// Only a `glyf` outline provides it, through its phantom points. A
	// hinter that does not move phantom points, such as an automatic
	// hinter, may not report it.
	x_bearing:       Maybe(f32),
	// True if the glyph is flagged as having overlapping contours or
	// components.
	//
	// Only `glyf` has these flags.
	has_overlaps:    bool,
	// The dropout control mode requested by the glyph program.
	//
	// This tells a bilevel rasterizer how to treat features thinner than a
	// pixel. It is `.Simple`, the TrueType default, when
	// no TrueType hinter ran. When one ran, it is the mode the font's
	// programs left, and `.Ignore` if they never turned
	// dropout control on.
	dropout_control: Dropout_Control,
}

// Nothing reported, and the default dropout control mode.
DRAWN_METRICS_DEFAULT :: Drawn_Metrics {
	dropout_control = DROPOUT_CONTROL_DEFAULT,
}

// The dropout control mode for a bilevel rasterizer.
//
// Dropout control defines how to treat features too thin to register on the
// pixel grid. A TrueType glyph program selects the mode with the `SCANCTRL`
// and `SCANTYPE` instructions, and may select a different mode for each
// glyph. It affects only rasterization to one bit per pixel. An antialiasing
// rasterizer uses coverage and does not need it.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#scan-conversion-control>.
//
// The default is `DROPOUT_CONTROL_DEFAULT`, not the zero value.
// derive(Debug)
Dropout_Control :: enum u8 {
	// Fills only pixels whose centers are covered. Thin features may vanish.
	Ignore,
	// Restores a dropped feature that crosses a scan line, ignoring stubs.
	//
	// This is the default when a glyph program does not set a mode.
	Simple,
	// Like `.Simple`, but also restores stubs.
	Simple_With_Stubs,
	// Restores a dropped feature at the best position chosen by the scan
	// converter rather than a fixed one, ignoring stubs.
	Smart,
	// Like `.Smart`, but also restores stubs.
	Smart_With_Stubs,
}

DROPOUT_CONTROL_DEFAULT :: Dropout_Control.Simple

// Returns true if dropped features should be restored.
dropout_control_is_enabled :: proc(self: Dropout_Control) -> bool {
	return self != .Ignore
}

// Returns true if the scan converter should choose the restore position.
dropout_control_is_smart :: proc(self: Dropout_Control) -> bool {
	return self == .Smart || self == .Smart_With_Stubs
}

// Returns true if stubs should be restored along with crossing features.
dropout_control_includes_stubs :: proc(self: Dropout_Control) -> bool {
	return self == .Simple_With_Stubs || self == .Smart_With_Stubs
}
