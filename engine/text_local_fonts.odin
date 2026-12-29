package mln_engine

import "base:runtime"
import "core:fmt"
import "core:strings"

import "mln:support"

// Text drawn with the fonts on the device rather than the style's.
//
// Text that the device's fonts shape (`font_face_system`) is shaped a
// piece at a time: each piece the clusters, a character and the marks and
// joiners after it, that the `Font_Chooser` chose one face for.
//
// A character that glyph PBFs could draw takes its glyph from local fonts,
// one at a time, when the style has no `glyphs` URL and the device's fonts
// don't shape it, when the stack's PBF lacks it, or, if
// `Local_Glyphs.ideographs` is set, first when it is a CJK ideograph,
// kana or hangul. Local glyphs come from the style's fallback font faces
// first, then the face the `Font_Chooser` chooses, then the
// `Local_Glyph_Rasterizer`.

// Chooses which of the device's fonts draws a cluster: a character and the
// marks and joiners after it (`mln_style.extends_previous`). A choice may
// block on the platform's font matcher and read font files, so the glyph
// store calls it on its thread pool, never on the render thread.
//
// An implementation embeds this interface and a `support.Arc` header, which
// `owner` points at. Hold a strong `^Font_Chooser`: retain it with
// `font_chooser_retain`, release it with `font_chooser_release`. Crosses
// threads.
Font_Chooser :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Font_Chooser_VTable,
}

// The methods of `Font_Chooser`.
Font_Chooser_VTable :: struct {
	// Returns memory from `allocator`; the caller owns the face.
	choose: proc(
		self: ^Font_Chooser,
		font_stack: ^Font_Stack,
		cluster: []rune,
		allocator: runtime.Allocator,
	) -> (
		face: Font_Face,
		ok: bool,
	),
}

// Another strong reference to `self`. Nil is allowed.
font_chooser_retain :: proc(self: ^Font_Chooser) -> ^Font_Chooser {
	return support.arc_clone(self)
}

// Releases one strong reference; the last one destroys the implementation. Nil
// is allowed.
font_chooser_release :: proc(self: ^Font_Chooser) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// The device's font that draws `cluster` in a label of `font_stack`: the
// first font the stack names that the device has and that draws all of
// it, else the font the platform picks for it at the weight and style of
// the stack's first name (text_font_name.odin), else the
// font of its first character alone. `ok` is false when no font draws that.
//
// The face is one `font_face_device` made: it holds its font file, and
// the same font at the same weight always has the same `Glyph_Font`. Returns
// memory from `allocator`; free it with `font_face_destroy`.
@(require_results)
font_chooser_choose :: proc(
	self: ^Font_Chooser,
	font_stack: ^Font_Stack,
	cluster: []rune,
	allocator := context.allocator,
) -> (
	face: Font_Face,
	ok: bool,
) {
	return self.vtable.choose(self, font_stack, cluster, allocator)
}

// Draws a character's glyph at once, without a font file, as the browser's
// canvas does. It doesn't shape.
//
// Held as a `Font_Chooser` is: retain it with `local_glyph_rasterizer_retain`,
// release it with `local_glyph_rasterizer_release`. Crosses threads.
Local_Glyph_Rasterizer :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Local_Glyph_Rasterizer_VTable,
}

// The methods of `Local_Glyph_Rasterizer`. What they return comes from
// `allocator`, and the caller owns it.
Local_Glyph_Rasterizer_VTable :: struct {
	rasterize_glyph:  proc(
		self: ^Local_Glyph_Rasterizer,
		font_stack: ^Font_Stack,
		glyph_id: Glyph_ID,
		language: Maybe(string),
		allocator: runtime.Allocator,
	) -> Maybe(Glyph),
	// nil: `local_glyph_rasterizer_rasterize_glyph` of each glyph.
	rasterize_glyphs: proc(
		self: ^Local_Glyph_Rasterizer,
		font_stack: ^Font_Stack,
		glyph_ids: []Glyph_ID,
		language: Maybe(string),
		allocator: runtime.Allocator,
	) -> []Maybe(Glyph),
}

// Another strong reference to `self`. Nil is allowed.
local_glyph_rasterizer_retain :: proc(self: ^Local_Glyph_Rasterizer) -> ^Local_Glyph_Rasterizer {
	return support.arc_clone(self)
}

// Releases one strong reference; the last one destroys the implementation. Nil
// is allowed.
local_glyph_rasterizer_release :: proc(self: ^Local_Glyph_Rasterizer) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// The coverage of the character `glyph_id` names, for a label in
// `font_stack`, at 24 px, with the forms for `language` (a BCP 47 tag, or
// nil for the platform's default forms), which the glyph store turns
// into a signed distance field. A bitmap twice that size sets
// `Glyph_Metrics.is_double_resolution`, with the metrics of 24 px.
// nil when the device can't draw it. Returns memory from `allocator`; free it
// with `glyph_destroy`.
@(require_results)
local_glyph_rasterizer_rasterize_glyph :: proc(
	self: ^Local_Glyph_Rasterizer,
	font_stack: ^Font_Stack,
	glyph_id: Glyph_ID,
	language: Maybe(string),
	allocator := context.allocator,
) -> Maybe(Glyph) {
	return self.vtable.rasterize_glyph(self, font_stack, glyph_id, language, allocator)
}

// Rasterizes a batch of glyphs for `font_stack` in `language`, returning
// one result per entry in `glyph_ids` in the same order. Defaults to
// calling `local_glyph_rasterizer_rasterize_glyph` for each glyph. Returns
// memory from `allocator`: the caller frees each glyph and the list.
@(require_results)
local_glyph_rasterizer_rasterize_glyphs :: proc(
	self: ^Local_Glyph_Rasterizer,
	font_stack: ^Font_Stack,
	glyph_ids: []Glyph_ID,
	language: Maybe(string),
	allocator := context.allocator,
) -> []Maybe(Glyph) {
	if self.vtable.rasterize_glyphs != nil {
		return self.vtable.rasterize_glyphs(self, font_stack, glyph_ids, language, allocator)
	}
	glyphs := make([]Maybe(Glyph), len(glyph_ids), allocator)
	for glyph_id, i in glyph_ids {
		glyphs[i] = local_glyph_rasterizer_rasterize_glyph(self, font_stack, glyph_id, language, allocator)
	}
	return glyphs
}

// How a renderer draws glyphs from local fonts. The zero value draws none, so
// that a map draws the same everywhere.
//
// Free one with `local_glyphs_destroy`.
Local_Glyphs :: struct {
	// Whether CJK ideographs, kana and hangul
	// (`mln_style.allows_fixed_width_glyph_generation`) come from local fonts
	// before glyph PBFs: a map with such labels downloads a glyph PBF for
	// every few characters otherwise.
	ideographs: bool,
	// The device's fonts, after the style's fallback faces: they shape
	// `font_face_system` text and draw local glyphs.
	chooser:    ^Font_Chooser, // Strong. nil for none.
	// The last source of local glyphs, for a platform without font files
	// (the browser).
	rasterizer: ^Local_Glyph_Rasterizer, // Strong. nil for none.
}

// Shares the chooser and the rasterizer. Free the copy with
// `local_glyphs_destroy`.
@(require_results)
local_glyphs_clone :: proc(self: ^Local_Glyphs) -> Local_Glyphs {
	return {
		ideographs = self.ideographs,
		chooser = font_chooser_retain(self.chooser),
		rasterizer = local_glyph_rasterizer_retain(self.rasterizer),
	}
}

// Releases the chooser and the rasterizer.
local_glyphs_destroy :: proc(self: ^Local_Glyphs) {
	font_chooser_release(self.chooser)
	local_glyph_rasterizer_release(self.rasterizer)
	self^ = {}
}

// Writes `LocalGlyphs { ideographs: true, chooser: true, rasterizer: false }`,
// the last two whether there is one.
local_glyphs_debug_format :: proc(b: ^strings.Builder, self: ^Local_Glyphs) {
	fmt.sbprintf(
		b,
		"LocalGlyphs {{ ideographs: %t, chooser: %t, rasterizer: %t }}",
		self.ideographs,
		self.chooser != nil,
		self.rasterizer != nil,
	)
}
