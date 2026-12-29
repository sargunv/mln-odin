package mln_third_party_read_fonts

// Glyph outlines loaded from the sources selected by a source order.

import "core:slice"
import font_types "mln:third_party/font_types"

// Provides access to the glyph outlines in a font.
//
// The sources used for drawing are selected when this is created. It is
// cheap to create and copy because it only borrows tables that the font
// has already parsed.
Outline_Glyphs :: struct {
	font: ^Font, // Borrowed: valid until the font is destroyed.
	base: Base,
	varc: ^Outlines, // Borrowed: valid until the font is destroyed; nil for none.
}

// The source used to draw glyphs that are not `VARC` composites.
@(private = "file")
Base :: union #no_nil {
	Base_None,
	Glyf_Context,
	Base_Cff,
	Type1_Instance,
}

@(private = "file")
Base_None :: struct {}

@(private = "file")
Base_Cff :: struct {
	font:   ^Cff_Font, // Borrowed: valid until the font is destroyed.
	source: Outline_Source,
}

// The result borrows `font`, which must not move while it lives.
@(private)
outline_glyphs_make :: proc(font: ^Font, order: Glyph_Source_Order) -> Outline_Glyphs {
	self := Outline_Glyphs {
		font = font,
		base = Base_None{},
	}
	if type1, ok := font_type1_instance(font); ok {
		if glyph_source_order_contains(order, .Type1) {
			self.base = type1
		}
		return self
	}
	// A standalone CFF font has no tables, so it finds no composites or
	// `glyf` here, only its charstrings as `CFF`.
	it := glyph_source_order_iter(order)
	sources: for glyph_source in glyph_source_order_iter_next(&it) {
		source, not_outline := outline_source_try_from_glyph_source(glyph_source)
		if not_outline != nil {
			continue
		}
		#partial switch source {
		case .Varc:
			// Covers only some glyphs, so it layers over a base that
			// comes after it rather than replacing one.
			if self.varc == nil {
				self.varc = font_varc_outlines(font)
			}
		case .Glyf:
			if context_, ok := glyf_context_make(font); ok {
				self.base = context_
				break sources
			}
		case .Cff2, .Cff:
			if cff := font_charstrings(font, source); cff != nil {
				self.base = Base_Cff{cff, source}
				break sources
			}
		case:
		}
	}
	// The components of a composite come from the base, so without one
	// there is nothing to draw.
	if outline_glyphs_is_empty(&self) {
		self.varc = nil
	}
	return self
}

// Returns the table that provides the outlines.
//
// This is `.Varc` if `VARC` composites are drawn. The
// composites cover only some glyphs, and the rest come from the
// `outline_glyphs_underlying_source`. Returns nil if the
// font has no outlines from the requested sources.
outline_glyphs_source :: proc(self: ^Outline_Glyphs) -> Maybe(Outline_Source) {
	if self.varc != nil {
		return .Varc
	}
	source, ok := outline_glyphs_underlying_source(self)
	return source if ok else nil
}

// Returns the table that draws the glyphs `VARC` does not cover and the
// components of those it does.
//
// This is the same as `outline_glyphs_source` unless `VARC`
// composites are drawn, and is never `.Varc`. `ok` is
// false if the font has no outlines from the requested sources.
outline_glyphs_underlying_source :: proc(self: ^Outline_Glyphs) -> (source: Outline_Source, ok: bool) {
	switch &base in self.base {
	case Base_None:
		return
	case Glyf_Context:
		return .Glyf, true
	case Base_Cff:
		return base.source, true
	case Type1_Instance:
		return .Type1, true
	}
	return
}

// Returns true if `VARC` composites are drawn.
@(private)
outline_glyphs_has_varc :: proc(self: ^Outline_Glyphs) -> bool {
	return self.varc != nil
}

// Returns true if `glyph` is drawn as a `VARC` composite.
@(private)
outline_glyphs_varc_covers :: proc(self: ^Outline_Glyphs, glyph: font_types.Glyph_Id) -> bool {
	return self.varc != nil && outlines_covers(self.varc, glyph)
}

// Returns the `CFF` or `CFF2` font used to draw the base glyphs.
//
// Returns nil if the base source is not `CFF` or `CFF2`.
outline_glyphs_cff_font :: proc(self: ^Outline_Glyphs) -> ^Cff_Font {
	if cff, ok := self.base.(Base_Cff); ok {
		return cff.font
	}
	return nil
}

// Returns true if the font has no outlines from the requested sources.
outline_glyphs_is_empty :: proc(self: ^Outline_Glyphs) -> bool {
	_, none := self.base.(Base_None)
	return none
}

// Returns the number of glyphs in the font.
//
// Returns zero if the font has no outlines from the requested sources.
outline_glyphs_len :: proc(self: ^Outline_Glyphs) -> u32 {
	if outline_glyphs_is_empty(self) {
		return 0
	}
	return font_num_glyphs(self.font)
}

// Returns the outline for `glyph`, or `ok = false` if it has no outline or
// its data in the base source cannot be read.
//
// If `VARC` is enabled and the table covers the glyph, this returns a
// `VARC` composite. Otherwise, the outline comes from the base source.
// A composite that is malformed or nests past the recursion or edge
// limits returns an error when it is drawn.
//
// The outline borrows the font, not `self`.
outline_glyphs_get :: proc(self: ^Outline_Glyphs, glyph: font_types.Glyph_Id) -> (outline: Outline_Glyph, ok: bool) {
	if u32(glyph) >= outline_glyphs_len(self) {
		return {}, false
	}
	if self.varc != nil {
		if composite, covered := outlines_outline(self.varc, glyph); covered {
			return Outline_Varc_Glyph{outlines = self.varc, outline = composite, base = self^}, true
		}
	}
	return outline_glyphs_get_base(self, glyph)
}

// Returns the outline for `glyph` from the base source only.
@(private = "file")
outline_glyphs_get_base :: proc(
	self: ^Outline_Glyphs,
	glyph: font_types.Glyph_Id,
) -> (
	outline: Outline_Glyph,
	ok: bool,
) {
	switch &base in self.base {
	case Base_None:
	case Glyf_Context:
		return glyf_glyph_make(base, glyph) or_return, true
	case Base_Cff:
		cff, source := base.font, base.source
		subfont_index := cff_font_subfont_index(cff, glyph) or_return
		subfont := font_cff_subfont(self.font, source, subfont_index) or_return
		return Cff_Glyph {
				cff = cff,
				coords = font_normalized_coords(self.font),
				glyph = glyph,
				subfont_index = subfont_index,
				subfont = subfont,
				source = source,
			},
			true
	case Type1_Instance:
		return Type1_Glyph{font = base, glyph = glyph}, true
	}
	return {}, false
}

// The cursor of `outline_glyphs_iter`.
Outline_Glyphs_Iter :: struct {
	outlines: Outline_Glyphs,
	next:     u32, // the next glyph identifier to look at
	len:      u32, // `outline_glyphs_len(&outlines)`
}

// Returns an iterator over every glyph that has an outline, in glyph
// identifier order. Advance it with `outline_glyphs_iter_next`.
outline_glyphs_iter :: proc(self: ^Outline_Glyphs) -> Outline_Glyphs_Iter {
	return {outlines = self^, len = outline_glyphs_len(self)}
}

// The next glyph that has an outline, or `ok = false` past the last one.
outline_glyphs_iter_next :: proc(
	it: ^Outline_Glyphs_Iter,
) -> (
	glyph_id: font_types.Glyph_Id,
	glyph: Outline_Glyph,
	ok: bool,
) {
	for it.next < it.len {
		glyph_id = font_types.Glyph_Id(it.next)
		it.next += 1
		glyph = outline_glyphs_get(&it.outlines, glyph_id) or_continue
		return glyph_id, glyph, true
	}
	return {}, {}, false
}

// Draws `glyph` from the base source at `coords`.
//
// This is used for the components of a composite. The `coords` may
// differ from the font's location.
@(private)
outline_glyphs_draw_base :: proc(
	self: ^Outline_Glyphs,
	glyph: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	options: ^Draw_Options,
	precision: Precision,
	buf: []u8,
	sink: ^Path_Sink,
) -> Error {
	font := self.font
	at_own_location := same_location(coords, font_normalized_coords(font))
	switch &base in self.base {
	case Base_None:
		return .Missing_Resource
	case Glyf_Context:
		if at_own_location {
			plan := outline_plan_make(&base.outline_context, glyph) or_return
			_ = draw_plan(&plan, &base.outline_context, options, precision, buf, sink) or_return
		} else {
			at := font_at_make(base, coords)
			plan := outline_plan_make(&at.outline_context, glyph) or_return
			_ = draw_plan(&plan, &at.outline_context, options, precision, buf, sink) or_return
		}
	case Base_Cff:
		cff, source := base.font, base.source
		index, has_index := cff_font_subfont_index(cff, glyph)
		if !has_index {
			return .Missing_Resource
		}
		subfont: Subfont
		if at_own_location {
			has_subfont: bool
			subfont, has_subfont = font_cff_subfont(font, source, index)
			if !has_subfont {
				return .Malformed
			}
		} else {
			subfont = cff_font_subfont(cff, index, coords) or_return
		}
		_ = cff_font_draw(cff, &subfont, glyph, coords, options.ppem, sink) or_return
	case Type1_Instance:
		_ = type1_instance_draw(&base, glyph, options.ppem, sink) or_return
	}
	return .None
}

// Returns the size in bytes of the working memory needed to draw
// `glyph` from the base source.
@(private)
outline_glyphs_base_buffer_size :: proc(self: ^Outline_Glyphs, glyph: font_types.Glyph_Id) -> int {
	context_, ok := &self.base.(Glyf_Context)
	if !ok {
		return 0
	}
	plan, err := outline_plan_make(&context_.outline_context, glyph)
	if err != .None {
		return 0
	}
	// A component may be drawn away from the font's location, so the deltas
	// need room whenever the font has any.
	plan.applies_variations = outline_context_has_gvar(&context_.outline_context)
	return plan_buffer_size(&plan)
}

// Returns true if two coordinate lists define the same location.
//
// A missing axis is treated as its default value.
@(private = "file")
same_location :: proc(a, b: []font_types.F2_Dot14) -> bool {
	short, long := a, b
	if len(a) > len(b) {
		short, long = b, a
	}
	if !slice.equal(short, long[:len(short)]) {
		return false
	}
	for c in long[len(short):] {
		if c != font_types.F2_DOT14_ZERO {
			return false
		}
	}
	return true
}

// A glyph outline from a specific source.
//
// Each variant contains the data needed to draw that source: a `glyf`
// plan, a CFF subfont, or a composite tree. To hint an outline, match on
// the variant and use the source's own types.
//
// It borrows the font. Copy one that other threads may be measuring with
// `outline_glyph_clone`: a composite keeps what measuring its tree found in
// atomics.
Outline_Glyph :: union #no_nil {
	// A TrueType outline.
	Glyf_Glyph,
	// A `CFF` or `CFF2` charstring.
	Cff_Glyph,
	// A Type 1 charstring.
	Type1_Glyph,
	// A `VARC` composite.
	Outline_Varc_Glyph,
}

// A copy that keeps what measuring a composite's tree found.
outline_glyph_clone :: proc(self: ^Outline_Glyph) -> Outline_Glyph {
	switch &glyph in self {
	case Glyf_Glyph:
		return glyph
	case Cff_Glyph:
		return glyph
	case Type1_Glyph:
		return glyph
	case Outline_Varc_Glyph:
		return outline_varc_glyph_clone(&glyph)
	}
	return {}
}

// Returns the glyph identifier.
outline_glyph_glyph :: proc(self: ^Outline_Glyph) -> font_types.Glyph_Id {
	switch &glyph in self {
	case Glyf_Glyph:
		return glyph.plan.glyph
	case Cff_Glyph:
		return glyph.glyph
	case Type1_Glyph:
		return glyph.glyph
	case Outline_Varc_Glyph:
		return glyph.outline.glyph
	}
	return {}
}

// Returns the table that provides the outline.
outline_glyph_source :: proc(self: ^Outline_Glyph) -> Outline_Source {
	switch &glyph in self {
	case Glyf_Glyph:
		return .Glyf
	case Cff_Glyph:
		return glyph.source
	case Type1_Glyph:
		return .Type1
	case Outline_Varc_Glyph:
		return .Varc
	}
	return {}
}

// Returns the size in bytes of the working memory needed by
// `outline_glyph_draw`.
//
// This is zero for charstrings.
outline_glyph_required_memory_size :: proc(self: ^Outline_Glyph) -> int {
	switch &glyph in self {
	case Glyf_Glyph:
		return glyf_glyph_required_memory_size(&glyph)
	case Cff_Glyph, Type1_Glyph:
		return 0
	case Outline_Varc_Glyph:
		return outline_varc_glyph_required_memory_size(&glyph)
	}
	return 0
}

// Draws the unhinted outline into `sink` with the given options.
//
// Supplied `memory` must hold at least
// `outline_glyph_required_memory_size` bytes, or the draw
// fails with `.Insufficient_Memory`.
//
// Returns any metrics provided by the outline.
outline_glyph_draw :: proc(
	self: ^Outline_Glyph,
	options: ^Draw_Options,
	memory: Draw_Memory,
	sink: ^Path_Sink,
) -> (
	metrics: Drawn_Metrics,
	err: Error,
) {
	return outline_glyph_draw_with_buffer(self, options, .Fixed, draw_memory_into_buffer(memory), sink)
}

// Implements `outline_glyph_draw` with the given arithmetic precision.
// `memory` is nil for scratch memory.
//
// Package-visible so that this file's tests can draw in floating point.
@(private)
outline_glyph_draw_with_buffer :: proc(
	self: ^Outline_Glyph,
	options: ^Draw_Options,
	precision: Precision,
	memory: Maybe([]u8),
	sink: ^Path_Sink,
) -> (
	metrics: Drawn_Metrics,
	err: Error,
) {
	Glyf_Env :: struct {
		glyph:     ^Glyf_Glyph,
		options:   ^Draw_Options,
		precision: Precision,
		sink:      ^Path_Sink,
	}
	Varc_Env :: struct {
		glyph:     ^Outline_Varc_Glyph,
		options:   ^Draw_Options,
		precision: Precision,
		sink:      ^Path_Sink,
	}
	switch &glyph in self {
	case Cff_Glyph:
		return cff_glyph_draw(&glyph, options, sink)
	case Type1_Glyph:
		return type1_glyph_draw(&glyph, options, sink)
	case Glyf_Glyph:
		if buf, ok := memory.?; ok {
			return glyf_glyph_draw(&glyph, options, precision, buf, sink)
		}
		env := Glyf_Env{&glyph, options, precision, sink}
		size := glyf_glyph_required_memory_size(&glyph)
		drawn := with_scratch(size, proc(buf: []u8, e: ^Glyf_Env) -> Drawn_Metrics_Result {
				value, draw_err := glyf_glyph_draw(e.glyph, e.options, e.precision, buf, e.sink)
				return {value, draw_err}
			}, &env)
		return drawn.value, drawn.err
	case Outline_Varc_Glyph:
		if buf, ok := memory.?; ok {
			return outline_varc_glyph_draw(&glyph, options, precision, buf, sink)
		}
		env := Varc_Env{&glyph, options, precision, sink}
		size := outline_varc_glyph_required_memory_size(&glyph)
		drawn := with_scratch(size, proc(buf: []u8, e: ^Varc_Env) -> Drawn_Metrics_Result {
				value, draw_err := outline_varc_glyph_draw(e.glyph, e.options, e.precision, buf, e.sink)
				return {value, draw_err}
			}, &env)
		return drawn.value, drawn.err
	}
	return {}, .None
}

// Returns the size in bytes of the working memory needed by
// `outline_glyph_draw_unscaled`.
outline_glyph_required_memory_size_unscaled :: proc(self: ^Outline_Glyph) -> int {
	switch &glyph in self {
	case Glyf_Glyph:
		return glyf_glyph_required_memory_size_unscaled(&glyph)
	case Cff_Glyph, Type1_Glyph:
		return 0
	case Outline_Varc_Glyph:
		return outline_varc_glyph_required_memory_size(&glyph)
	}
	return 0
}

// Sends the outline's points to `sink` in font units.
//
// A `glyf` outline provides its points as stored, with variations
// applied. Other sources are drawn as a path in font units and converted
// to points. When a contour closes at its start point, that point is not
// repeated.
//
// `memory` works as in `outline_glyph_draw`, with a size given by
// `outline_glyph_required_memory_size_unscaled`.
//
// A `VARC` composite has no advance of its own, so the returned metrics
// have none. Its advance is the one in the font's metrics tables, from
// `glyph_metrics_h_advance`.
outline_glyph_draw_unscaled :: proc(
	self: ^Outline_Glyph,
	memory: Draw_Memory,
	sink: ^Unscaled_Outline_Sink,
) -> (
	metrics: Drawn_Metrics,
	err: Error,
) {
	return outline_glyph_draw_unscaled_with_buffer(self, draw_memory_into_buffer(memory), sink)
}

@(private = "file")
outline_glyph_draw_unscaled_with_buffer :: proc(
	self: ^Outline_Glyph,
	memory: Maybe([]u8),
	sink: ^Unscaled_Outline_Sink,
) -> (
	metrics: Drawn_Metrics,
	err: Error,
) {
	Glyf_Env :: struct {
		glyph: ^Glyf_Glyph,
		sink:  ^Unscaled_Outline_Sink,
	}
	Varc_Env :: struct {
		glyph:   ^Outline_Varc_Glyph,
		options: ^Draw_Options,
		pen:     ^Path_Sink,
	}
	options: Draw_Options
	switch &glyph in self {
	case Glyf_Glyph:
		if buf, ok := memory.?; ok {
			return glyf_glyph_draw_unscaled(&glyph, buf, sink)
		}
		env := Glyf_Env{&glyph, sink}
		size := glyf_glyph_required_memory_size_unscaled(&glyph)
		drawn := with_scratch(size, proc(buf: []u8, e: ^Glyf_Env) -> Drawn_Metrics_Result {
				value, draw_err := glyf_glyph_draw_unscaled(e.glyph, buf, e.sink)
				return {value, draw_err}
			}, &env)
		return drawn.value, drawn.err
	case Cff_Glyph:
		pen := points_from_path_make(sink)
		metrics = cff_glyph_draw(&glyph, &options, &pen.path_sink) or_return
		points_from_path_close_contour(&pen)
	case Type1_Glyph:
		pen := points_from_path_make(sink)
		metrics = type1_glyph_draw(&glyph, &options, &pen.path_sink) or_return
		points_from_path_close_contour(&pen)
	case Outline_Varc_Glyph:
		pen := points_from_path_make(sink)
		if buf, ok := memory.?; ok {
			metrics = outline_varc_glyph_draw(&glyph, &options, .Fixed, buf, &pen.path_sink) or_return
		} else {
			env := Varc_Env{&glyph, &options, &pen.path_sink}
			size := outline_varc_glyph_required_memory_size(&glyph)
			drawn := with_scratch(size, proc(buf: []u8, e: ^Varc_Env) -> Drawn_Metrics_Result {
					value, draw_err := outline_varc_glyph_draw(e.glyph, e.options, .Fixed, buf, e.pen)
					return {value, draw_err}
				}, &env)
			if drawn.err != .None {
				return {}, drawn.err
			}
			metrics = drawn.value
		}
		points_from_path_close_contour(&pen)
	}
	return metrics, .None
}

// Returns the extents of the outline in font units.
//
// The extents are computed from the control points, so a curve's
// control points are included rather than the curve itself. An empty
// glyph has zero extents.
outline_glyph_extents :: proc(self: ^Outline_Glyph) -> (extents: Glyph_Extents(f32), err: Error) {
	bounding_box, ok := outline_glyph_control_box(self) or_return
	if ok {
		extents = glyph_extents_from_bounding_box(bounding_box)
	}
	return extents, .None
}

// Returns the bounding box of the control points; `ok` is false if nothing
// is drawn.
//
// This is used for clips that intersect boxes.
@(private)
outline_glyph_control_box :: proc(
	self: ^Outline_Glyph,
) -> (
	bounding_box: font_types.Bounding_Box(f32),
	ok: bool,
	err: Error,
) {
	pen := path_control_bounds_sink_make()
	// HarfBuzz keeps every fraction of a varied point.
	options: Draw_Options
	_ = outline_glyph_draw_with_buffer(self, &options, .Float, nil, &pen.path_sink) or_return
	bounding_box, ok = pen.bounds.?
	return bounding_box, ok, .None
}

// What a draw with scratch memory returns.
@(private = "file")
Drawn_Metrics_Result :: struct {
	value: Drawn_Metrics,
	err:   Error,
}
