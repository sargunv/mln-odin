package mln_engine

import "base:runtime"
import "core:slice"

import mln_style "mln:style"
import "mln:support"

// What the glyph store (text_glyph_store.odin) shapes and rasterizes font files
// with: `Shaper` behind an interface, so that a host can load it elsewhere.
//
// Natively, and for any build with the `font-face-shaper` feature, the
// engine is `Shaper` in-process, ready at once. The browser build
// (examples/web) turns the feature off, which leaves HarfRust, skrifa and
// the glyph rasterizer out of its module, and sets an engine that loads them
// as a second wasm module the first time a style declares font faces
// (ffi/web-shaper).

// The settings of a font face, which all text that it shapes and draws shares.
// Make one with `font_face_load_options_default`, and free it with
// `font_face_load_options_destroy`.
Font_Face_Load_Options :: struct {
	// The OpenType weight a variable font loads at, unless `variations` sets it.
	weight:            u16,
	// Whether a variable font loads at its italic instance.
	italic:            bool,
	// OpenType features for all its text, sorted by tag.
	features:          [dynamic]mln_style.Font_Feature, // Owned.
	// Explicit variation coordinates, sorted by axis tag.
	variations:        [dynamic]mln_style.Font_Variation, // Owned.
	// The `CPAL` palette that color glyphs draw with.
	palette:           mln_style.Font_Palette,
	// The colors in place of the palette's, as `mln_style.palette_overrides`
	// sorts them.
	palette_overrides: [dynamic]mln_style.Palette_Override, // Owned.
}

// The regular weight, upright, with the font's first palette.
@(require_results)
font_face_load_options_default :: proc() -> Font_Face_Load_Options {
	return {weight = support.saturating_cast(u16, REGULAR_WEIGHT)}
}

// Returns memory from `allocator`; free it with `font_face_load_options_destroy`.
@(require_results)
font_face_load_options_clone :: proc(
	self: ^Font_Face_Load_Options,
	allocator := context.allocator,
) -> Font_Face_Load_Options {
	options := self^
	options.features = slice.clone_to_dynamic(self.features[:], allocator)
	options.variations = slice.clone_to_dynamic(self.variations[:], allocator)
	options.palette_overrides = slice.clone_to_dynamic(self.palette_overrides[:], allocator)
	return options
}

font_face_load_options_destroy :: proc(self: ^Font_Face_Load_Options) {
	delete(self.features)
	delete(self.variations)
	delete(self.palette_overrides)
	self^ = {}
}

@(require_results)
font_face_load_options_equal :: proc(a, b: ^Font_Face_Load_Options) -> bool {
	return(
		a.weight == b.weight &&
		a.italic == b.italic &&
		slice.equal(a.features[:], b.features[:]) &&
		slice.equal(a.variations[:], b.variations[:]) &&
		a.palette == b.palette &&
		slice.equal(a.palette_overrides[:], b.palette_overrides[:]) \
	)
}

// A color glyph and the scale to draw it at, one of `COLOR_SCALE_BUCKETS`, for
// `font_face_shaper_rasterize_color_batch`.
Font_Face_Shaper_Color_Request :: Color_Glyph_Key

// A run of text for `font_face_shaper_shape_batch`.
Font_Face_Shaper_Shape_Batch_Run :: struct {
	text:      []rune, // Borrowed: valid until the call returns.
	direction: Shape_Direction,
}

// A font file loaded for shaping: what `Shaper` does for the glyph store.
//
// An implementation embeds this interface and a `support.Arc` header, which
// `owner` points at. Hold a strong `^Font_Face_Shaper`: retain it with
// `font_face_shaper_retain`, release it with `font_face_shaper_release`. One
// that `font_face_engine_load_background` returned crosses threads.
Font_Face_Shaper :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Font_Face_Shaper_VTable,
}

// The methods of `Font_Face_Shaper`. What they return comes from `allocator`, and
// the caller owns it.
Font_Face_Shaper_VTable :: struct {
	shape:                 proc(
		self: ^Font_Face_Shaper,
		text: []rune,
		direction: Shape_Direction,
		language: Maybe(string),
		shaped: ^Shaped_Text,
	),
	glyph_of:              proc(self: ^Font_Face_Shaper, c_: rune) -> (glyph: Glyph_ID, ok: bool),
	rasterize:             proc(self: ^Font_Face_Shaper, glyph: Glyph_ID, allocator: runtime.Allocator) -> Glyph,
	// nil: false.
	is_color_glyph:        proc(self: ^Font_Face_Shaper, glyph: Glyph_ID) -> bool,
	// nil: `font_face_shaper_is_color_glyph` of each glyph.
	color_glyphs:          proc(
		self: ^Font_Face_Shaper,
		glyphs: []Glyph_ID,
		allocator: runtime.Allocator,
	) -> [dynamic]Glyph_ID,
	// nil: `font_face_shaper_rasterize` of each glyph through `to_sdf_with`.
	rasterize_color_batch: proc(
		self: ^Font_Face_Shaper,
		requests: []Font_Face_Shaper_Color_Request,
		allocator: runtime.Allocator,
	) -> []Glyph,
	// nil: `font_face_shaper_shape` of each run.
	shape_batch:           proc(
		self: ^Font_Face_Shaper,
		runs: []Font_Face_Shaper_Shape_Batch_Run,
		language: Maybe(string),
		allocator: runtime.Allocator,
	) -> []Shaped_Text,
	// nil: `font_face_shaper_rasterize` of each glyph through `to_sdf_with`.
	rasterize_sdf_batch:   proc(self: ^Font_Face_Shaper, glyphs: []Glyph_ID, allocator: runtime.Allocator) -> []Glyph,
}

// Another strong reference to `self`. Nil is allowed.
font_face_shaper_retain :: proc(self: ^Font_Face_Shaper) -> ^Font_Face_Shaper {
	return support.arc_clone(self)
}

// Releases one strong reference; the last one destroys the implementation. Nil
// is allowed.
font_face_shaper_release :: proc(self: ^Font_Face_Shaper) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// Appends the glyphs of `text`, one run of one direction in logical
// order, in visual order, and their positions, with the forms the font
// draws for `language`, a BCP 47 tag (`shaper_shape`).
font_face_shaper_shape :: proc(
	self: ^Font_Face_Shaper,
	text: []rune,
	direction: Shape_Direction,
	language: Maybe(string),
	shaped: ^Shaped_Text,
) {
	self.vtable.shape(self, text, direction, language, shaped)
}

// The glyph the font maps `c_` to, unshaped; `ok` is false unless it has one
// that `font_face_shaper_rasterize` draws.
@(require_results)
font_face_shaper_glyph_of :: proc(self: ^Font_Face_Shaper, c_: rune) -> (glyph: Glyph_ID, ok: bool) {
	return self.vtable.glyph_of(self, c_)
}

// Rasterizes the glyph: its coverage at 24 px, before the SDF transform.
// Returns memory from `allocator`; free it with `glyph_destroy`.
@(require_results)
font_face_shaper_rasterize :: proc(self: ^Font_Face_Shaper, glyph: Glyph_ID, allocator := context.allocator) -> Glyph {
	return self.vtable.rasterize(self, glyph, allocator)
}

// Shapes a batch of `(text, direction)` runs in `language` in one call,
// returning one `Shaped_Text` per run in the same order. Returns memory from
// `allocator`: the caller frees each with `shaped_text_destroy`, and the list.
@(require_results)
font_face_shaper_shape_batch :: proc(
	self: ^Font_Face_Shaper,
	runs: []Font_Face_Shaper_Shape_Batch_Run,
	language: Maybe(string),
	allocator := context.allocator,
) -> []Shaped_Text {
	if self.vtable.shape_batch != nil {
		return self.vtable.shape_batch(self, runs, language, allocator)
	}
	batch := make([]Shaped_Text, len(runs), allocator)
	for run, i in runs {
		batch[i] = shaped_text_default(allocator)
		font_face_shaper_shape(self, run.text, run.direction, language, &batch[i])
	}
	return batch
}

// Whether `glyph` is a color glyph, of the font's `COLR`, `sbix` or `CBDT`
// table, which draws from the RGBA atlas at a scale of its label's.
@(require_results)
font_face_shaper_is_color_glyph :: proc(self: ^Font_Face_Shaper, glyph: Glyph_ID) -> bool {
	return self.vtable.is_color_glyph != nil && self.vtable.is_color_glyph(self, glyph)
}

// The color glyphs among `glyphs`, in their order. Returns memory from
// `allocator`; free it with `delete`.
@(require_results)
font_face_shaper_color_glyphs :: proc(
	self: ^Font_Face_Shaper,
	glyphs: []Glyph_ID,
	allocator := context.allocator,
) -> [dynamic]Glyph_ID {
	if self.vtable.color_glyphs != nil {
		return self.vtable.color_glyphs(self, glyphs, allocator)
	}
	color := make([dynamic]Glyph_ID, allocator)
	for glyph in glyphs {
		if font_face_shaper_is_color_glyph(self, glyph) {
			append(&color, glyph)
		}
	}
	return color
}

// Rasterizes color glyphs, each at its scale, returning one `Glyph` per request
// in the same order. A glyph that turns out to have no colors is a signed
// distance field, for the alpha atlas. Returns memory from `allocator`: the
// caller frees each glyph with `glyph_destroy`, and the list.
@(require_results)
font_face_shaper_rasterize_color_batch :: proc(
	self: ^Font_Face_Shaper,
	requests: []Font_Face_Shaper_Color_Request,
	allocator := context.allocator,
) -> []Glyph {
	if self.vtable.rasterize_color_batch != nil {
		return self.vtable.rasterize_color_batch(self, requests, allocator)
	}
	batch := make([]Glyph, len(requests), allocator)
	for request, i in requests {
		batch[i] = to_sdf(font_face_shaper_rasterize(self, request.id, allocator), allocator)
	}
	return batch
}

// Rasterizes a batch of glyphs and converts each coverage bitmap into a
// signed distance field, leaving color glyphs as RGBA, returning one `Glyph`
// per entry in the same order. Returns memory from `allocator`: the caller frees each glyph with
// `glyph_destroy`, and the list.
@(require_results)
font_face_shaper_rasterize_sdf_batch :: proc(
	self: ^Font_Face_Shaper,
	glyphs: []Glyph_ID,
	allocator := context.allocator,
) -> []Glyph {
	if self.vtable.rasterize_sdf_batch != nil {
		return self.vtable.rasterize_sdf_batch(self, glyphs, allocator)
	}
	scratch := sdf_scratch_default(allocator)
	defer sdf_scratch_destroy(&scratch)
	batch := make([]Glyph, len(glyphs), allocator)
	for glyph_id, i in glyphs {
		batch[i] = to_sdf_with(font_face_shaper_rasterize(self, glyph_id, allocator), &scratch, allocator)
	}
	return batch
}

// Loads font files as `Font_Face_Shaper`s.
//
// An implementation embeds this interface and a `support.Arc` header, which
// `owner` points at. Hold a strong `^Font_Face_Engine`: retain it with
// `font_face_engine_retain`, release it with `font_face_engine_release`.
// Crosses threads.
Font_Face_Engine :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Font_Face_Engine_VTable,
}

// The methods of `Font_Face_Engine`.
Font_Face_Engine_VTable :: struct {
	// Takes ownership of `ready`.
	prepare:                      proc(self: ^Font_Face_Engine, ready: support.Task(Maybe(string))),
	// Takes ownership of `data`. Returns a strong reference from `allocator`.
	load:                         proc(
		self: ^Font_Face_Engine,
		font: Glyph_Font,
		data: Font_Data,
		weight: u16,
		italic: bool,
		allocator: runtime.Allocator,
	) -> ^Font_Face_Shaper,
	// nil: `load` at the options' weight and style. As `load`.
	load_with_options:            proc(
		self: ^Font_Face_Engine,
		font: Glyph_Font,
		data: Font_Data,
		options: ^Font_Face_Load_Options,
		allocator: runtime.Allocator,
	) -> ^Font_Face_Shaper,
	// nil: false.
	supports_background_load:     proc(self: ^Font_Face_Engine) -> bool,
	// nil: no font loads, and `data` is destroyed. As `load`.
	load_background:              proc(
		self: ^Font_Face_Engine,
		font: Glyph_Font,
		data: Font_Data,
		weight: u16,
		italic: bool,
		allocator: runtime.Allocator,
	) -> ^Font_Face_Shaper,
	// nil: `load_background` at the options' weight and style. As `load`.
	load_background_with_options: proc(
		self: ^Font_Face_Engine,
		font: Glyph_Font,
		data: Font_Data,
		options: ^Font_Face_Load_Options,
		allocator: runtime.Allocator,
	) -> ^Font_Face_Shaper,
}

// Another strong reference to `self`. Nil is allowed.
font_face_engine_retain :: proc(self: ^Font_Face_Engine) -> ^Font_Face_Engine {
	return support.arc_clone(self)
}

// Releases one strong reference; the last one destroys the implementation. Nil
// is allowed.
font_face_engine_release :: proc(self: ^Font_Face_Engine) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// Gets the engine ready to `font_face_engine_load`, if it isn't yet, and then
// calls `ready` with whether it is: before returning, or later from any
// thread. It may be called again, before or after `ready` was called.
//
// Takes ownership of `ready`, whose argument is nil once the engine is ready,
// else what failed, valid until `ready` returns.
font_face_engine_prepare :: proc(self: ^Font_Face_Engine, ready: support.Task(Maybe(string))) {
	self.vtable.prepare(self, ready)
}

// Loads a font, a variable font at the OpenType `weight` and `italic`
// style, once `font_face_engine_prepare` reported the engine ready: nil when
// `data` isn't a font the engine can read. The shaper may keep `data` (the
// response's bytes) instead of copying it.
//
// Takes ownership of `data`. A strong reference from `allocator`, which the shaper
// also allocates from later; release it with `font_face_shaper_release`.
@(require_results)
font_face_engine_load :: proc(
	self: ^Font_Face_Engine,
	font: Glyph_Font,
	data: Font_Data,
	weight: u16,
	italic: bool,
	allocator := context.allocator,
) -> ^Font_Face_Shaper {
	return self.vtable.load(self, font, data, weight, italic, allocator)
}

// `font_face_engine_load` with all of `options`, of which an engine without
// `load_with_options` takes only the weight and style.
@(require_results)
font_face_engine_load_with_options :: proc(
	self: ^Font_Face_Engine,
	font: Glyph_Font,
	data: Font_Data,
	options: ^Font_Face_Load_Options,
	allocator := context.allocator,
) -> ^Font_Face_Shaper {
	if self.vtable.load_with_options != nil {
		return self.vtable.load_with_options(self, font, data, options, allocator)
	}
	return font_face_engine_load(self, font, data, options.weight, options.italic, allocator)
}

// Whether `font_face_engine_load_background` can decode and open
// font files on a worker thread off the render thread.
@(require_results)
font_face_engine_supports_background_load :: proc(self: ^Font_Face_Engine) -> bool {
	if self.vtable.supports_background_load == nil {
		return false
	}
	return self.vtable.supports_background_load(self)
}

// Decodes and opens a font file on a worker thread. Only called when
// `font_face_engine_supports_background_load` is `true`.
//
// The arguments and the result are as `font_face_engine_load`'s, but the shaper
// may be used on any thread, so `allocator` must be one that crosses threads.
@(require_results)
font_face_engine_load_background :: proc(
	self: ^Font_Face_Engine,
	font: Glyph_Font,
	data: Font_Data,
	weight: u16,
	italic: bool,
	allocator := context.allocator,
) -> ^Font_Face_Shaper {
	if self.vtable.load_background == nil {
		data := data
		font_data_destroy(&data)
		return nil
	}
	return self.vtable.load_background(self, font, data, weight, italic, allocator)
}

// `font_face_engine_load_background` with all of `options`, of which an engine
// without `load_background_with_options` takes only the weight and style.
@(require_results)
font_face_engine_load_background_with_options :: proc(
	self: ^Font_Face_Engine,
	font: Glyph_Font,
	data: Font_Data,
	options: ^Font_Face_Load_Options,
	allocator := context.allocator,
) -> ^Font_Face_Shaper {
	if self.vtable.load_background_with_options != nil {
		return self.vtable.load_background_with_options(self, font, data, options, allocator)
	}
	return font_face_engine_load_background(self, font, data, options.weight, options.italic, allocator)
}

// The engine of a renderer that wasn't given one
// (`renderer_with_fonts`): `Shaper` with the
// `font-face-shaper` feature, else one that loads nothing.
//
// Without the shaper, a style's font faces load nothing until a host sets
// an engine: their text is left out, as for a font file that fails to
// parse.
//
// One strong reference from `allocator`; release it with
// `font_face_engine_release`.
@(require_results)
default_engine :: proc(allocator := context.allocator) -> ^Font_Face_Engine {
	when FEATURE_FONT_FACE_SHAPER {
		engine := support.arc_create(In_Process_Shaper_Engine{}, allocator)
		engine.font_face_engine = {
			owner  = &engine.arc,
			vtable = &in_process_shaper_engine_vtable,
		}
	} else {
		engine := support.arc_create(No_Engine{}, allocator)
		engine.font_face_engine = {
			owner  = &engine.arc,
			vtable = &no_engine_vtable,
		}
	}
	return &engine.font_face_engine
}

when FEATURE_FONT_FACE_SHAPER {
	// `Shaper` in this thread.
	@(private = "file")
	In_Process_Shaper_Engine :: struct {
		using arc:        support.Arc,
		font_face_engine: Font_Face_Engine,
	}

	@(private = "file", rodata)
	in_process_shaper_engine_vtable := Font_Face_Engine_VTable {
		prepare = in_process_shaper_engine_prepare,
		load = in_process_shaper_engine_load,
		supports_background_load = proc(self: ^Font_Face_Engine) -> bool {return true},
		load_background = in_process_shaper_engine_load,
		load_with_options = in_process_shaper_engine_load_with_options,
		load_background_with_options = in_process_shaper_engine_load_with_options,
	}

	@(private = "file")
	in_process_shaper_engine_prepare :: proc(self: ^Font_Face_Engine, ready: support.Task(Maybe(string))) {
		ready := ready
		support.task_run(&ready, nil)
	}

	@(private = "file")
	in_process_shaper_engine_load :: proc(
		self: ^Font_Face_Engine,
		font: Glyph_Font,
		data: Font_Data,
		weight: u16,
		italic: bool,
		allocator: runtime.Allocator,
	) -> ^Font_Face_Shaper {
		options := Font_Face_Load_Options {
			weight = weight,
			italic = italic,
		}
		return in_process_shaper_engine_load_with_options(self, font, data, &options, allocator)
	}

	@(private = "file")
	in_process_shaper_engine_load_with_options :: proc(
		self: ^Font_Face_Engine,
		font: Glyph_Font,
		data: Font_Data,
		options: ^Font_Face_Load_Options,
		allocator: runtime.Allocator,
	) -> ^Font_Face_Shaper {
		shaper := shaper_with_options(font, data, options, allocator)
		if !shaper_valid(shaper) {
			support.arc_release(shaper)
			return nil
		}
		return shaper_font_face_shaper(shaper)
	}

	@(private = "file", rodata)
	shaper_font_face_shaper_vtable := Font_Face_Shaper_VTable {
		shape = shaper_font_face_shaper_shape,
		glyph_of = shaper_font_face_shaper_glyph_of,
		rasterize = shaper_rasterize,
		is_color_glyph = proc(self: ^Font_Face_Shaper, glyph: Glyph_ID) -> bool {
			return shaper_is_color_glyph(container_of(self, Shaper, "font_face_shaper"), glyph)
		},
		rasterize_color_batch = shaper_rasterize_color_batch,
	}

	// `shaper`, which only the caller holds, as a `Font_Face_Shaper`: the same
	// reference.
	@(private = "file", require_results)
	shaper_font_face_shaper :: proc(shaper: ^Shaper) -> ^Font_Face_Shaper {
		shaper.font_face_shaper = {
			owner  = &shaper.arc,
			vtable = &shaper_font_face_shaper_vtable,
		}
		return &shaper.font_face_shaper
	}

	@(private = "file")
	shaper_font_face_shaper_shape :: proc(
		self: ^Font_Face_Shaper,
		text: []rune,
		direction: Shape_Direction,
		language: Maybe(string),
		shaped: ^Shaped_Text,
	) {
		shaper_shape(container_of(self, Shaper, "font_face_shaper"), text, direction, language, shaped)
	}

	@(private = "file")
	shaper_font_face_shaper_glyph_of :: proc(self: ^Font_Face_Shaper, c_: rune) -> (glyph: Glyph_ID, ok: bool) {
		return shaper_glyph_of(container_of(self, Shaper, "font_face_shaper"), c_)
	}

	@(private = "file")
	shaper_rasterize :: proc(self: ^Font_Face_Shaper, glyph: Glyph_ID, allocator: runtime.Allocator) -> Glyph {
		return shaper_rasterize_glyph(container_of(self, Shaper, "font_face_shaper"), glyph, allocator)
	}

	@(private = "file")
	shaper_rasterize_color_batch :: proc(
		self: ^Font_Face_Shaper,
		requests: []Font_Face_Shaper_Color_Request,
		allocator: runtime.Allocator,
	) -> []Glyph {
		shaper := container_of(self, Shaper, "font_face_shaper")
		batch := make([]Glyph, len(requests), allocator)
		for request, i in requests {
			batch[i] = to_sdf(shaper_rasterize_color_glyph(shaper, request.id, request.scale, allocator), allocator)
		}
		return batch
	}
} else {
	// The engine of a build without the shaper.
	@(private = "file")
	No_Engine :: struct {
		using arc:        support.Arc,
		font_face_engine: Font_Face_Engine,
	}

	@(private = "file", rodata)
	no_engine_vtable := Font_Face_Engine_VTable {
		prepare = no_engine_prepare,
		load    = no_engine_load,
	}

	@(private = "file")
	no_engine_prepare :: proc(self: ^Font_Face_Engine, ready: support.Task(Maybe(string))) {
		ready := ready
		support.task_run(
			&ready,
			"this build has no font-face shaper (mln_engine's font-face-shaper feature), " +
			"and the renderer was given no engine",
		)
	}

	@(private = "file")
	no_engine_load :: proc(
		self: ^Font_Face_Engine,
		font: Glyph_Font,
		data: Font_Data,
		weight: u16,
		italic: bool,
		allocator: runtime.Allocator,
	) -> ^Font_Face_Shaper {
		data := data
		font_data_destroy(&data)
		return nil
	}
}
