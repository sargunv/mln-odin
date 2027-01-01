package mln_third_party_skrifa

// Scaled and hinted glyphs from a read_fonts `Font`.
//
// Drawing takes `^Scaler_Font` and changes nothing in it, so threads can share
// a scaler. Crosses threads.

import "base:runtime"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// The metrics of a draw by the automatic hinter, which selects no dropout
// control.
drawn_metrics_from_adjusted_metrics :: proc(metrics: Adjusted_Metrics) -> read_fonts.Drawn_Metrics {
	computed := read_fonts.DRAWN_METRICS_DEFAULT
	computed.h_advance = metrics.advance_width
	computed.x_bearing = metrics.lsb
	computed.has_overlaps = metrics.has_overlaps
	return computed
}

// Draws glyphs from a read_fonts `Font` at a size, with optional hinting.
//
// Drawing takes `^Scaler_Font` without changing it, so a scaler is cheap to
// draw from and safe to share. Working memory comes from the caller or from
// short lived scratch. Destroy with `scaler_font_destroy`.
Scaler_Font :: struct {
	// The font, with its outlines resolved once rather than for every draw:
	// `outlines` borrows `font`.
	font:         ^read_fonts.Font, // Owned.
	outlines:     read_fonts.Outline_Glyphs, // Borrowed: valid until `font` is freed.
	// The order the outline sources were resolved in, which glyph extents
	// follow too.
	order:        read_fonts.Glyph_Source_Order,
	// Pixels per em, or nil for font units.
	ppem:         Maybe(f32),
	hint_options: Maybe(Hint_Options),
	state:        Scaler_State, // Owned.
	allocator:    runtime.Allocator,
}

// A font and the order in which its outline sources are tried.
//
// A read_fonts `Font` converts to a source with read_fonts' default order
// (`scaler_source_from_font`).
Scaler_Source :: struct {
	font:  read_fonts.Font, // Owned.
	order: read_fonts.Glyph_Source_Order,
}

// `font` with read_fonts' default order. Takes ownership of `font`.
scaler_source_from_font :: proc(font: read_fonts.Font) -> Scaler_Source {
	return {font = font, order = read_fonts.GLYPH_SOURCE_ORDER_DEFAULT}
}

// The hinting engine configured for the font and size.
@(private)
Scaler_State :: union #no_nil {
	// No hinting. Hinting was not requested, there is no size, or the font
	// has no hints.
	Scaler_State_Unhinted,
	// The setup programs failed, so every draw fails too.
	// Boxed because it is rare and would otherwise double the size of every
	// state.
	^Scale_Error, // Owned.
	^True_Type_Hinter, // Owned.
	Post_Script_Hinter, // Owned.
	Instance, // Owned.
}

// No hinting.
@(private)
Scaler_State_Unhinted :: struct {}

// Destroys the engine that `self` holds, which leaves it unhinted.
@(private)
scaler_state_destroy :: proc(self: ^Scaler_State, allocator: runtime.Allocator) {
	switch &state in self {
	case Scaler_State_Unhinted:
	case ^Scale_Error:
		free(state, allocator)
	case ^True_Type_Hinter:
		true_type_hinter_destroy(state)
	case Post_Script_Hinter:
		post_script_hinter_destroy(&state)
	case Instance:
		instance_destroy(&state)
	}
	self^ = Scaler_State_Unhinted{}
}

// Creates a scaler that draws `font` at `ppem` pixels per em, hinted as
// `hint_options` asks.
//
// Hinting fits an outline to a pixel grid, so it always requires a size.
// Takes ownership of `font`. Returns memory from `allocator`; free with
// `scaler_font_destroy`. The font keeps what the automatic hinter derives
// from it, so `allocator` must also outlive every clone of `font`.
scaler_font_hinted :: proc(
	font: read_fonts.Font,
	ppem: f32,
	hint_options: Hint_Options,
	allocator := context.allocator,
) -> Scaler_Font {
	return scaler_font_make(font, ppem, hint_options, allocator)
}

// Creates a scaler that draws `font` without hinting, at `ppem` pixels per em, or
// in font units with nil.
//
// Takes ownership of `font`. Returns memory from `allocator`; free with
// `scaler_font_destroy`.
scaler_font_unhinted :: proc(font: read_fonts.Font, ppem: Maybe(f32), allocator := context.allocator) -> Scaler_Font {
	return scaler_font_make(font, ppem, nil, allocator)
}

@(private = "file")
scaler_font_make :: proc(
	font: read_fonts.Font,
	ppem: Maybe(f32),
	hint_options: Maybe(Hint_Options),
	allocator: runtime.Allocator,
) -> Scaler_Font {
	source := scaler_source_from_font(font)
	boxed, outlines := resolve_outlines(source, allocator)
	scaler := Scaler_Font {
		order        = source.order,
		font         = boxed,
		outlines     = outlines,
		ppem         = ppem,
		hint_options = hint_options,
		allocator    = allocator,
	}
	scaler_font_configure(&scaler)
	return scaler
}

// Frees the font and the hinting engine.
scaler_font_destroy :: proc(self: ^Scaler_Font) {
	if self.font != nil {
		read_fonts.font_destroy(self.font)
		free(self.font, self.allocator)
	}
	scaler_state_destroy(&self.state, self.allocator)
	self^ = {}
}

// Returns the table that provides the outlines.
//
// This is `.Varc` if `VARC` composites are drawn. The composites cover only
// some glyphs, and the rest come from the underlying outline source.
// `ok` is false if the font has no outlines from the scaler's sources.
scaler_font_outline_source :: proc(self: ^Scaler_Font) -> (source: read_fonts.Outline_Source, ok: bool) {
	return read_fonts.outline_glyphs_source(&self.outlines).?
}

// Returns the hinting engine the scaler runs; `ok` is false if it does not hint.
//
// A scaler does not hint without hinting options or a size, or where
// setup failed. A TrueType font can turn its hinting off at some sizes, so
// the engine can be selected where the scaler does not hint.
scaler_font_hint_engine :: proc(self: ^Scaler_Font) -> (engine: Hint_Engine, ok: bool) {
	switch _ in self.state {
	case ^True_Type_Hinter:
		return .True_Type, true
	case Post_Script_Hinter:
		return .Post_Script, true
	case Instance:
		return .Auto, true
	case Scaler_State_Unhinted, ^Scale_Error:
	}
	return
}

// Returns the glyph metrics, in pixels at the scaler's ppem, or in font
// units without a size.
//
// These are scaled linearly; hinting does not change them. For a hinted
// glyph's advance, draw its outline: `scaler_outline_draw` returns it in
// `Drawn_Metrics.h_advance`.
//
// Glyph extents are measured from the sources the scaler draws from, in
// the same order. The result borrows the scaler's font.
scaler_font_linear_glyph_metrics :: proc(
	self: ^Scaler_Font,
) -> read_fonts.Scaled_Glyph_Metrics(read_fonts.Metrics_Scale_F32, f32) {
	font := self.font
	ppem := self.ppem.? or_else f32(read_fonts.font_units_per_em(font))
	return read_fonts.glyph_metrics_scaled_f32(
		read_fonts.glyph_metrics_with_extents_source_order(read_fonts.font_glyph_metrics(font), self.order),
		ppem,
	)
}

// Returns the outline of `glyph`, resolved for drawing.
//
// `ok` is false if the font has no outline for the glyph. The outline
// borrows the scaler.
scaler_font_outline :: proc(self: ^Scaler_Font, glyph: font_types.Glyph_Id) -> (outline: Scaler_Outline, ok: bool) {
	resolved := read_fonts.outline_glyphs_get(&self.outlines, glyph) or_return
	return {scaler = self, outline = resolved}, true
}

// Sets the state up for the font, size and hinting.
@(private)
scaler_font_configure :: proc(self: ^Scaler_Font) {
	// Reuse the memory from the last configuration where the engine is
	// the same.
	previous := self.state
	self.state = Scaler_State_Unhinted{}
	hinting, has_hinting := self.hint_options.?
	ppem, has_ppem := self.ppem.?
	if !has_hinting || !has_ppem {
		scaler_state_destroy(&previous, self.allocator)
		return
	}
	choice := engine_choice_make(self.font, &self.outlines, hinting)
	switch cff in choice {
	case Engine_Choice_True_Type:
		hinter, reused := previous.(^True_Type_Hinter)
		if reused {
			previous = Scaler_State_Unhinted{}
		} else {
			hinter = true_type_hinter_default(self.allocator)
		}
		if error := true_type_hinter_reconfigure(hinter, self.font, ppem, hinting); error == nil {
			self.state = hinter
		} else {
			true_type_hinter_destroy(hinter)
			self.state = new_clone(error, self.allocator)
		}
	case ^read_fonts.Cff_Font:
		hinter, reused := previous.(Post_Script_Hinter)
		if reused {
			previous = Scaler_State_Unhinted{}
		} else {
			hinter = post_script_hinter_default(self.allocator)
		}
		post_script_hinter_reconfigure(&hinter, cff, read_fonts.font_normalized_coords(self.font), ppem)
		self.state = hinter
	case Engine_Choice_Auto:
		// The font keeps what the automatic hinter derives from it, so
		// every scaler of the font at this location shares it.
		self.state = Instance {
			state  = located_state_of_outlines(self.font, self.outlines, self.allocator),
			target = hint_options_outline_target(hinting),
		}
	case Engine_Choice_None:
	}
	scaler_state_destroy(&previous, self.allocator)
}

// Draws `outline` unhinted at `ppem`.
//
// This is the scaler's size, except when the TrueType interpreter runs
// at a rounded size.
@(private)
scaler_font_draw_unhinted :: proc(
	self: ^Scaler_Font,
	outline: ^read_fonts.Outline_Glyph,
	ppem: Maybe(f32),
	memory: Maybe([]u8),
	sink: ^read_fonts.Path_Sink,
) -> (
	drawn: read_fonts.Drawn_Metrics,
	err: Scale_Error,
) {
	options := draw_options(ppem)
	supplied := 0
	draw_memory: read_fonts.Draw_Memory = read_fonts.Draw_Memory_Scratch{}
	if buffer, ok := memory.?; ok {
		supplied = len(buffer)
		draw_memory = buffer
	}
	metrics, error := read_fonts.outline_glyph_draw(outline, &options, draw_memory, sink)
	if error != .None {
		return {}, scale_error_from_outline(error, read_fonts.outline_glyph_required_memory_size(outline), supplied)
	}
	h_advance := metrics.h_advance
	// A charstring that states no width, in a subfont with no default,
	// falls back to the metrics tables, as FreeType does.
	charstring, is_cff := &outline.(read_fonts.Cff_Glyph)
	if is_cff && h_advance == nil {
		// In whole units, as FreeType rounds them.
		glyph_metrics := read_fonts.font_glyph_metrics(self.font)
		glyph := read_fonts.outline_glyph_glyph(outline)
		advance := font_types.f48_dot16_round(read_fonts.glyph_metrics_h_advance_exact(&glyph_metrics, glyph))
		fixed_advance := font_types.fixed_from_i32(font_types.f48_dot16_to_i32(advance))
		transform := read_fonts.cff_font_transform(charstring.cff, &charstring.subfont, options.ppem)
		h_advance = font_types.fixed_to_f32(read_fonts.ps_transform_h_metric(&transform, fixed_advance))
	}
	// A charstring can state a width below zero. Report none, as when
	// hinting, and leave the caller to its linear metrics.
	if advance, ok := h_advance.?; ok && is_cff && !(advance >= 0.0) {
		h_advance = nil
	}
	// When hinting is asked for, FreeType rounds the advance even where
	// nothing ran, which keeps a font's unhinted glyphs in step with its
	// hinted ones. A composite states no advance to round.
	_, is_varc := outline.(read_fonts.Outline_Varc_Glyph)
	if advance, ok := h_advance.?; ok && self.hint_options != nil && !is_varc {
		h_advance = support.round(advance)
	}
	metrics.h_advance = h_advance
	return metrics, nil
}

// The engine chosen to hint a font.
@(private)
Engine_Choice :: union #no_nil {
	// The TrueType interpreter.
	Engine_Choice_True_Type,
	// The PostScript hinter for these charstrings.
	^read_fonts.Cff_Font, // Borrowed: valid until the scaler's font is freed.
	// The automatic hinter.
	Engine_Choice_Auto,
	// No engine. Type 1 fonts and fonts without outlines are not hinted.
	Engine_Choice_None,
}

// The TrueType interpreter.
@(private)
Engine_Choice_True_Type :: struct {}

// The automatic hinter.
@(private)
Engine_Choice_Auto :: struct {}

// No engine.
@(private)
Engine_Choice_None :: struct {}

// Chooses the engine that `hinting` requests for `outlines`, the
// outlines of `font` that the scaler draws.
//
// Requesting the interpreter runs the font's own instructions, whichever
// kind it contains. Requesting the FreeType fallback runs the TrueType
// interpreter only when the font's programs are worth running, and
// always runs a PostScript font's own hints. A TrueType font that needs
// its instructions for correct contours always runs them.
@(private)
engine_choice_make :: proc(
	font: ^read_fonts.Font,
	outlines: ^read_fonts.Outline_Glyphs,
	hinting: Hint_Options,
) -> Engine_Choice {
	// The engine suits the outlines a composite is drawn from. Only the
	// automatic hinter hints a `VARC` composite itself; the others draw
	// it unhinted, since hints fitted to the grid would not survive the
	// components' transforms.
	source, has_source := read_fonts.outline_glyphs_underlying_source(outlines)
	is_glyf := has_source && source == .Glyf
	// A font that needs its instructions to draw correct contours is
	// always run through them, as FreeType runs one.
	if is_glyf && read_fonts.font_is_hint_reliant(font) {
		return Engine_Choice_True_Type{}
	}
	switch hinting.engine {
	case .Interpreter:
	case .Auto:
		return Engine_Choice_Auto{}
	case .Auto_Fallback:
		if is_glyf && !prefer_interpreter(read_fonts.font_tables(font)) {
			return Engine_Choice_Auto{}
		}
	}
	if !has_source {
		return Engine_Choice_None{}
	}
	#partial switch source {
	case .Glyf:
		return Engine_Choice_True_Type{}
	case .Cff2, .Cff:
		if cff := read_fonts.outline_glyphs_cff_font(outlines); cff != nil {
			return cff
		}
	}
	return Engine_Choice_None{}
}

// An outline from a `Scaler_Font`, resolved for drawing.
//
// Holds the outline in its source format. A caller can size its own
// working memory and then draw without looking up the glyph again.
Scaler_Outline :: struct {
	scaler:  ^Scaler_Font, // Borrowed: valid until the scaler is destroyed.
	outline: read_fonts.Outline_Glyph,
}

// Returns the glyph identifier.
scaler_outline_glyph :: proc(self: ^Scaler_Outline) -> font_types.Glyph_Id {
	return read_fonts.outline_glyph_glyph(&self.outline)
}

// Returns the table that contains the outline.
scaler_outline_source :: proc(self: ^Scaler_Outline) -> read_fonts.Outline_Source {
	return read_fonts.outline_glyph_source(&self.outline)
}

// Draws the outline into `sink` with the scaler's size and hinting.
//
// With `Draw_Memory_Scratch`, working memory comes from short lived
// scratch, which may be allocated on the heap for a large glyph program.
// A supplied buffer must hold at least the bytes the glyph needs, or the
// draw fails with `Scale_Error_Insufficient_Memory`.
scaler_outline_draw :: proc(
	self: ^Scaler_Outline,
	memory: read_fonts.Draw_Memory,
	sink: ^read_fonts.Path_Sink,
) -> (
	metrics: read_fonts.Drawn_Metrics,
	err: Scale_Error,
) {
	if buffer, ok := memory.([]u8); ok {
		return scaler_outline_draw_scaled(self, buffer, sink)
	}
	return scaler_outline_draw_scaled(self, nil, sink)
}

// Dispatches a draw to the engine the scaler runs. `memory` nil is scratch
// memory; an empty buffer is not.
@(private)
scaler_outline_draw_scaled :: proc(
	self: ^Scaler_Outline,
	memory: Maybe([]u8),
	sink: ^read_fonts.Path_Sink,
) -> (
	metrics: read_fonts.Drawn_Metrics,
	err: Scale_Error,
) {
	scaler := self.scaler
	switch &state in scaler.state {
	case ^Scale_Error:
		return {}, state^
	case Instance:
		ctx := font_context_for_glyph(scaler.font, scaler.outlines, &self.outline)
		adjusted, error := instance_draw(
			&state,
			&ctx.autohint_context,
			Size(scaler.ppem),
			scaler_outline_glyph(self),
			.Free_Type,
			sink,
		)
		if error != nil {
			return {}, scale_error_from_draw_error(error, 0, len(memory.? or_else nil))
		}
		metrics = drawn_metrics_from_adjusted_metrics(adjusted)
		// A composite states no advance, whatever hints it.
		if _, ok := self.outline.(read_fonts.Outline_Varc_Glyph); ok {
			metrics.h_advance = nil
		}
		return metrics, nil
	case ^True_Type_Hinter:
		if glyf, ok := &self.outline.(read_fonts.Glyf_Glyph); ok {
			if true_type_hinter_is_enabled(state) {
				return true_type_hinter_draw(state, glyf, memory, sink)
			}
			ppem := true_type_hinter_program_unhinted_ppem(state)
			if ppem == nil {
				ppem = scaler.ppem
			}
			return scaler_font_draw_unhinted(scaler, &self.outline, ppem, memory, sink)
		}
	case Post_Script_Hinter:
		if charstring, ok := &self.outline.(read_fonts.Cff_Glyph); ok {
			return post_script_hinter_draw(&state, scaler.font, charstring, sink)
		}
	case Scaler_State_Unhinted:
	}
	return scaler_font_draw_unhinted(scaler, &self.outline, scaler.ppem, memory, sink)
}

// Keeps the font with its outlines, resolved once for every draw: boxes
// `source.font` and resolves its outlines in `source.order`. Takes ownership
// of `source`; the returned font is from `allocator` and owns the font.
@(private)
resolve_outlines :: proc(
	source: Scaler_Source,
	allocator := context.allocator,
) -> (
	font: ^read_fonts.Font,
	outlines: read_fonts.Outline_Glyphs,
) {
	font = new_clone(source.font, allocator)
	return font, read_fonts.font_outline_glyphs_with(font, source.order)
}

// Returns the read_fonts draw options for a size, with FreeType's contour
// start points.
@(private)
draw_options :: proc(ppem: Maybe(f32)) -> read_fonts.Draw_Options {
	return {ppem = ppem, contour_start = .Scan_Backward}
}
