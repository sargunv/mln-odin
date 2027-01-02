package mln_engine

import "base:runtime"
import "core:container/intrusive/list"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"

import mln_style "mln:style"
import "mln:support"
import buffa "mln:third_party/buffa"

// The store lives on the render thread, owned by the tile store. Tiles
// don't register with it: a tile waiting for glyphs asks it to
// `glyph_store_resolve` them again after it changes
// (`Glyph_Store.revision`). A tile laid out without a range that failed lays
// out again once a later request loads it: the store reports each such range
// once (`glyph_store_take_recovered`). Responses arrive in the tile store's
// inbox, from whatever thread answers, and the tile store hands them over
// (`glyph_store_take_response`).
//
// A glyph PBF is parsed on the renderer's thread pool as soon as it arrives,
// so that its bytes don't wait for the next update and its parsing stays off
// the render thread. Its glyphs go through the `Glyph_Cache` the store is
// given there (thread-safe, so renderers on other threads can share it), and
// each range keeps its glyphs in one shared map. `Entry.local` holds the
// glyphs supplied by local fonts.
//
// A character that glyph PBFs can draw takes its glyph from the first
// source that has it, in the order `glyph_store_pbf_first` gives: the stack's
// glyph PBF, unless the style has no glyph URL; and local glyphs, from the
// style's fallback font faces that cover it, then the face of the device's
// font that `Local_Glyphs`' chooser chose for it, then `Local_Glyphs`'
// rasterizer (the browser's). Local glyphs come first for CJK when
// `Local_Glyphs.ideographs` is set, and otherwise draw what the PBF lacks.
// Either way the glyph keeps its PBF glyph ID, so the layout doesn't change.
// A glyph drawn because a source before it failed stands in until a failed
// range of its stack loads; the next resolve then draws it again.
//
// Font faces: the style's "font-faces" are fetched as font files
// (`resource_font_face`), or read from the bytes a face holds (an app's
// fallback faces can), and shaped here, on the render thread, with the
// `Font_Face_Engine` (text_font_face_engine.odin): `Shaper` (HarfRust)
// natively, ready at once. An engine that needs time to get ready (the
// browser build loads its shaper as a second wasm module) is asked to as
// soon as the style has font faces; a font file that arrives before it is
// ready waits, parsed in the update after the engine reports back.
//
// The device's fonts: text that they shape (`GLYPH_FONT_SYSTEM`) is
// shaped a piece at a time, each piece the clusters (`clusters`) that one
// face was chosen for, and a local glyph comes from the face chosen for its
// character. The chooser can block on the platform's font matcher and font
// files, so it runs on a serial lane of the pool, never here: a resolve that
// meets a cluster not chosen yet asks about it and waits, as for a glyph
// range, and the answer arrives in the inbox
// (`glyph_store_take_device_fonts`). A chosen face holds its font file, and
// loads, waits for the engine and shapes as the style's faces do.
//
// The store's language (`glyph_store_set_language`) is the default for shaping
// text and rasterizing local glyphs. A label can override it for both.
//
// Shaped text is kept across the tiles that shape it (`Shape_Cache`): the
// same label is shaped once, not once per tile, and non-system font faces are
// shared across font stacks. What a text shapes to changes only when a shaper
// loads, a device font is chosen, a stack is evicted, or the style's font
// faces or the language change — each of which moves `shaping_revision`
// (while PBF range loads leave the cache intact). The cache also empties when
// it is full.

// What a glyph range's response brought. Free it with `glyph_data_destroy`.
// Crosses threads.
@(private)
Glyph_Data :: union #no_nil {
	// The glyphs of a glyph PBF, from the store's cache.
	^Shared_Glyph_Cache_Range, // Strong.
	// A font file, which the font-face engine loads on the render thread.
	Font_Data, // Owned.
	Glyph_Data_Shaper,
}

// A font face already decoded and opened off the render thread; nil where the
// file isn't a font the engine reads.
@(private)
Glyph_Data_Shaper :: distinct ^Font_Face_Shaper // Strong.

@(private)
glyph_data_destroy :: proc(self: ^Glyph_Data) {
	switch &data in self {
	case ^Shared_Glyph_Cache_Range:
		support.arc_release(data)
	case Font_Data:
		font_data_destroy(&data)
	case Glyph_Data_Shaper:
		font_face_shaper_release((^Font_Face_Shaper)(data))
	}
	self^ = {}
}

// The answer to a glyph range's request. `value` is nil for a response without
// content, or with an `err`.
//
// It owns both, as it crosses threads: `err` is a clone from
// `support.process_allocator()`. Free it with `glyph_result_destroy`.
@(private)
Glyph_Result :: struct {
	value: Maybe(Glyph_Data), // Owned.
	err:   mln_style.Error, // Owned; nil is `Ok`.
}

@(private)
glyph_result_destroy :: proc(self: ^Glyph_Result) {
	if data, ok := &self.value.?; ok {
		glyph_data_destroy(data)
	}
	mln_style.error_destroy(&self.err, support.process_allocator())
	self^ = {}
}

// Glyph ranges, each with its font stack. Make one with `glyph_ranges_default`,
// which sets the order and what frees the entries; free it with
// `mln_style.sorted_set_destroy`.
@(private)
Glyph_Ranges :: mln_style.Sorted_Set(Glyph_Ranges_Range)

@(private)
Glyph_Ranges_Range :: struct {
	font_stack: Font_Stack, // Owned.
	range:      Glyph_Range,
}

// Orders by the font stack, then the range.
@(private, require_results)
glyph_ranges_range_cmp :: proc(a, b: Glyph_Ranges_Range) -> slice.Ordering {
	if ordering := font_stack_cmp(a.font_stack, b.font_stack); ordering != .Equal {
		return ordering
	}
	return glyph_range_cmp(a.range, b.range)
}

// Returns memory from `allocator`; free it with `glyph_ranges_range_destroy`.
@(private, require_results)
glyph_ranges_range_clone :: proc(self: ^Glyph_Ranges_Range, allocator := context.allocator) -> Glyph_Ranges_Range {
	return {font_stack_clone(&self.font_stack, allocator), self.range}
}

@(private)
glyph_ranges_range_destroy :: proc(self: ^Glyph_Ranges_Range) {
	font_stack_destroy(&self.font_stack)
	self^ = {}
}

// Returns memory from `allocator`; free it with `mln_style.sorted_set_destroy`.
@(private, require_results)
glyph_ranges_default :: proc(allocator := context.allocator) -> Glyph_Ranges {
	return mln_style.sorted_set_make(Glyph_Ranges_Range, glyph_ranges_range_destroy, glyph_ranges_range_cmp, allocator)
}

// Whether a range of `font_stack` is in `self`.
@(private, require_results)
glyph_ranges_has_stack :: proc(self: ^Glyph_Ranges, font_stack: ^Font_Stack) -> bool {
	for &range in mln_style.sorted_set_iter(self) {
		if font_stack_equal(&range.font_stack, font_stack) {
			return true
		}
	}
	return false
}

// Where a glyph range is.
@(private = "file")
Range_State :: union #no_nil {
	Range_State_Loading,
	Range_State_Loaded,
	Range_State_Failed,
}

// Requested and not answered yet, by the store's `id`th request, which
// `request` holds open; nil for a font file that waits for the engine. A
// response to another request is stale. `retry` if the range's last request
// failed.
@(private = "file")
Range_State_Loading :: struct {
	id:       u64,
	// Nothing reads it: destroying the request cancels it.
	request:  Maybe(Request), // Owned.
	retry:    bool,
	// Whether text waits for it, so that its failure is the map's too.
	required: bool,
}

// Parsed: the glyphs of a glyph PBF, or nil for a font file or a response
// without content.
@(private = "file")
Range_State_Loaded :: distinct ^Shared_Glyph_Cache_Range // Strong.

// The last request failed, as the store's `at`th failure.
@(private = "file")
Range_State_Failed :: struct {
	at: u64,
}

// Cancels the request it holds open, or releases the glyphs. Whatever replaces
// or drops a state calls it.
@(private = "file")
range_state_destroy :: proc(self: ^Range_State) {
	switch &state in self {
	case Range_State_Loading:
		if request, ok := &state.request.?; ok {
			request_destroy(request)
		}
	case Range_State_Loaded:
		support.arc_release((^Shared_Glyph_Cache_Range)(state))
	case Range_State_Failed:
	}
	self^ = {}
}

// The glyph of `glyph_id` in the glyph PBF that `state` loaded. Borrowed: valid
// until the state changes. Nil where the range isn't loaded or lacks the glyph;
// `state` is nil for a range never requested.
@(private = "file", require_results)
range_state_glyph :: proc(state: ^Range_State, glyph_id: Glyph_ID) -> ^Glyph {
	if state == nil {
		return nil
	}
	loaded, _ := state.(Range_State_Loaded)
	if loaded == nil {
		return nil
	}
	glyph, found := mln_style.sorted_map_get(&loaded.glyph_cache_range, glyph_id)
	return glyph^ if found else nil
}

// Whether the range failed to load, or is loading again after it did. `state`
// is nil for a range never requested.
@(private = "file", require_results)
range_state_has_failed :: proc(state: ^Range_State) -> bool {
	if state == nil {
		return false
	}
	switch found in state {
	case Range_State_Failed:
		return true
	case Range_State_Loading:
		return found.retry
	case Range_State_Loaded:
	}
	return false
}

// A glyph to resolve in color, for one font stack.
@(private = "file")
Color_Request :: struct {
	stack:   Font_Stack_Hash,
	// The glyph that the layout asks for.
	id:      Glyph_ID,
	// The glyph of a font face that draws it.
	face_id: Glyph_ID,
	// The scales it is needed at, a mask of `COLOR_SCALE_BUCKETS`.
	mask:    u8,
	palette: Palette_Indices,
}

// How to find the bitmap of a shaped glyph, or of a local substitute for a glyph
// PBF's. Free it with `glyph_source_destroy`.
@(private = "file")
Glyph_Source :: union #no_nil {
	// The distance field, which `Glyph_Store.monochrome` and the tiles' atlases keep.
	support.Weak(Glyph), // Weak.
	// The face's glyph ID, drawn at each requested scale.
	Glyph_Source_Color,
}

@(private = "file")
Glyph_Source_Color :: distinct Glyph_ID

@(private = "file")
glyph_source_destroy :: proc(self: ^Glyph_Source) {
	if glyph, ok := &self.(support.Weak(Glyph)); ok {
		support.weak_release(glyph)
	}
	self^ = {}
}

// Whether the source still draws its glyph: a distance field that nothing keeps is
// drawn again.
@(private = "file", require_results)
glyph_source_is_live :: proc(self: Glyph_Source) -> bool {
	glyph, is_monochrome := self.(support.Weak(Glyph))
	return !is_monochrome || glyph.header != nil && support.arc_strong_count(glyph.header) != 0
}

@(private = "file")
Local_Glyph :: struct {
	source:   Glyph_Source, // Owned.
	// A preferred source failed. Retry it before reusing this glyph.
	stand_in: bool,
}

// What local fonts draw for a font stack in one language. Make one with
// `local_cache_default` and free it with `local_cache_destroy`.
@(private = "file")
Local_Cache :: struct {
	// The PBF glyph IDs that local fonts draw.
	glyphs:  map[Glyph_ID]Local_Glyph, // Owned, with its glyphs.
	// The PBF glyph IDs that no local font has, of the faces that loaded.
	missing: map[Glyph_ID]struct{}, // Owned.
}

// Returns memory from `allocator`; free it with `local_cache_destroy`.
@(private = "file", require_results)
local_cache_default :: proc(allocator := context.allocator) -> Local_Cache {
	return {glyphs = make(map[Glyph_ID]Local_Glyph, allocator), missing = make(map[Glyph_ID]struct{}, allocator)}
}

@(private = "file")
local_cache_destroy :: proc(self: ^Local_Cache) {
	for _, &glyph in self.glyphs {
		glyph_source_destroy(&glyph.source)
	}
	delete(self.glyphs)
	delete(self.missing)
	self^ = {}
}

// Keeps `glyph`, which it takes ownership of, as what draws `glyph_id`.
@(private = "file")
local_cache_set :: proc(self: ^Local_Cache, glyph_id: Glyph_ID, glyph: Local_Glyph) {
	previous := self.glyphs[glyph_id]
	self.glyphs[glyph_id] = glyph
	glyph_source_destroy(&previous.source)
}

// Drops the glyphs that `unwanted` is true for.
@(private = "file")
local_cache_remove :: proc(self: ^Local_Cache, unwanted: proc(glyph: Local_Glyph) -> bool) {
	dropped := make([dynamic]Glyph_ID, context.temp_allocator)
	for glyph_id, glyph in self.glyphs {
		if unwanted(glyph) {
			append(&dropped, glyph_id)
		}
	}
	for glyph_id in dropped {
		_, glyph := delete_key(&self.glyphs, glyph_id)
		glyph_source_destroy(&glyph.source)
	}
}

// What the store has for a font stack. Make one with `entry_default` and free it
// with `entry_destroy`.
@(private = "file")
Entry :: struct {
	ranges: mln_style.Sorted_Map(Glyph_Range, Range_State), // Owned.
	// What local fonts draw for the labels of each language, nil for those that
	// take the store's.
	local:  mln_style.Sorted_Map(Maybe(string), Local_Cache), // Owned.
	// The device fonts of the characters asked about, by their `text_key`.
	device: map[string]Device_Font, // Owned, with its keys.
}

// Returns memory from `allocator`; free it with `entry_destroy`.
@(private = "file", require_results)
entry_default :: proc(allocator := context.allocator) -> Entry {
	return {
		ranges = mln_style.sorted_map_make(
			Glyph_Range,
			Range_State,
			nil,
			range_state_destroy,
			glyph_range_cmp,
			allocator,
		),
		local = mln_style.sorted_map_make(
			Maybe(string),
			Local_Cache,
			proc(language: ^Maybe(string)) {maybe_string_destroy(language^, context.allocator)},
			local_cache_destroy,
			language_cmp,
			allocator,
		),
		device = make(map[string]Device_Font, allocator),
	}
}

// Cancels the requests under way, releases the glyphs and frees the rest, each
// container with its own allocator.
@(private = "file")
entry_destroy :: proc(self: ^Entry) {
	mln_style.sorted_map_destroy(&self.ranges)
	mln_style.sorted_map_destroy(&self.local)
	for key in self.device {
		delete(key, self.device.allocator)
	}
	delete(self.device)
	self^ = {}
}

// What local fonts draw in `language`, or nil while nothing asked. Borrowed:
// valid until the entry changes.
@(private = "file", require_results)
entry_local :: proc(self: ^Entry, language: Maybe(string)) -> ^Local_Cache {
	cache, _ := mln_style.sorted_map_get(&self.local, language)
	return cache
}

// `entry_local`, which it adds, empty, if there is none.
@(private = "file", require_results)
entry_local_or_insert :: proc(self: ^Entry, language: Maybe(string)) -> ^Local_Cache {
	if cache := entry_local(self, language); cache != nil {
		return cache
	}
	allocator := self.local.allocator
	return mln_style.entry_or_insert(
		mln_style.sorted_map_entry(&self.local, maybe_string_clone(language, allocator)),
		local_cache_default(allocator),
	)
}

// The most local forms and misses that an entry keeps for the languages of
// labels.
@(private = "file")
MAX_LOCAL_FORMS :: 8192

// Drops the local forms of the languages of labels where there are too many: a
// data-driven language can differ on every feature.
@(private = "file")
entry_trim_local_forms :: proc(self: ^Entry) {
	forms := 0
	for language, i in self.local.keys {
		if language != nil {
			cache := &self.local.values[i]
			forms += len(cache.glyphs) + len(cache.missing)
		}
	}
	if forms > MAX_LOCAL_FORMS {
		mln_style.sorted_map_retain(
			&self.local,
			proc(language: Maybe(string), _: ^Local_Cache) -> bool {return language == nil},
		)
	}
}

// Drops the glyphs that stand in for a failed source's, in every language, so that
// the next resolve draws them again.
@(private = "file")
entry_remove_stand_ins :: proc(self: ^Entry) {
	for &cache in self.local.values {
		local_cache_remove(&cache, proc(glyph: Local_Glyph) -> bool {return glyph.stand_in})
	}
}

// Takes ownership of `state`, and drops the one it replaces.
@(private = "file")
entry_set_range :: proc(self: ^Entry, range: Glyph_Range, state: Range_State) {
	if previous, replaced := mln_style.sorted_map_insert(&self.ranges, range, state); replaced {
		range_state_destroy(&previous)
	}
}

// Where the device font of a character of a font stack stands.
@(private = "file")
Device_Font :: union #no_nil {
	Device_Font_Asked,
	Device_Font_Chosen,
}

// Asked of the chooser, not answered yet.
@(private = "file")
Device_Font_Asked :: struct {}

// The chosen face's font, or nil where no device font draws it.
@(private = "file")
Device_Font_Chosen :: struct {
	font: Maybe(Glyph_Font),
}

// The glyph PBF's glyph, or nil where its range isn't loaded or lacks it.
// Borrowed: valid until the entry changes.
@(private = "file", require_results)
entry_pbf :: proc(self: ^Entry, glyph_id: Glyph_ID) -> ^Glyph {
	state, _ := mln_style.sorted_map_get(&self.ranges, glyph_range(glyph_id))
	return range_state_glyph(state, glyph_id)
}

// `text` as a map key: its characters' memory. Borrowed: valid while `text` is;
// an entry keeps a clone.
@(private = "file", require_results)
text_key :: proc(text: []rune) -> string {
	return string(slice.reinterpret([]u8, text))
}

// The loaded shapers, shared across all font stacks by font face type. Each
// value is Strong.
@(private = "file")
Shapers :: mln_style.Sorted_Map(Glyph_Font, ^Font_Face_Shaper)

// The most texts `Shape_Cache` keeps.
@(private = "file")
SHAPE_CACHE_TEXTS :: 8192

// Texts, by their `text_key`, and their shaping by one face. It owns its keys,
// and each value is Strong.
@(private = "file")
Shaped_Texts :: map[string]^Shaped_Text

// Frees the keys, with the map's allocator, and releases the shapings.
@(private = "file")
shaped_texts_destroy :: proc(self: ^Shaped_Texts) {
	for key, shaped in self {
		delete(key, self.allocator)
		support.arc_release(shaped)
	}
	delete(self^)
	self^ = {}
}

// The texts shaped since `shaping_revision` was `revision`. Stacks of one face
// share entries by `Shape_Requests_Key`; stacks with fallback faces and
// `GLYPH_FONT_SYSTEM` are also keyed by `Font_Stack` because fallback and device
// font choices depend on the stack.
//
// Make one with `shape_cache_default` and free it with `shape_cache_destroy`.
@(private = "file")
Shape_Cache :: struct {
	revision:  u64,
	texts:     int,
	faces:     Shape_Cache_Faces, // Owned.
	per_stack: mln_style.Sorted_Map(Font_Stack, Shape_Cache_Faces), // Owned.
}

@(private = "file")
Shape_Cache_Faces :: mln_style.Sorted_Map(Shape_Requests_Key, Shaped_Texts)

@(private = "file")
shape_cache_faces_destroy :: proc(self: ^Shape_Cache_Faces) {
	mln_style.sorted_map_destroy(self)
}

@(private = "file", require_results)
shape_cache_faces_default :: proc(allocator := context.allocator) -> Shape_Cache_Faces {
	return mln_style.sorted_map_make(
		Shape_Requests_Key,
		Shaped_Texts,
		shape_requests_key_destroy,
		shaped_texts_destroy,
		shape_requests_key_cmp,
		allocator,
	)
}

// Returns memory from `allocator`; free it with `shape_cache_destroy`.
@(private = "file", require_results)
shape_cache_default :: proc(allocator := context.allocator) -> Shape_Cache {
	return {
		faces = shape_cache_faces_default(allocator),
		per_stack = mln_style.sorted_map_make(
			Font_Stack,
			Shape_Cache_Faces,
			font_stack_destroy,
			shape_cache_faces_destroy,
			font_stack_cmp,
			allocator,
		),
	}
}

// Frees both maps, with their own allocator.
@(private = "file")
shape_cache_destroy :: proc(self: ^Shape_Cache) {
	mln_style.sorted_map_destroy(&self.faces)
	mln_style.sorted_map_destroy(&self.per_stack)
	self^ = {}
}

// Empties the cache, which then keeps what is shaped at `revision`.
@(private = "file")
shape_cache_clear :: proc(self: ^Shape_Cache, revision: u64) {
	self.revision = revision
	self.texts = 0
	mln_style.sorted_map_clear(&self.faces)
	mln_style.sorted_map_clear(&self.per_stack)
}

// The shaping of `text`, or nil where the cache lacks it; `per_stack` if it is
// the font stack's own rather than its face's. Borrowed: valid until the cache
// changes.
@(private = "file", require_results)
shape_cache_get :: proc(
	self: ^Shape_Cache,
	font_stack: ^Font_Stack,
	key: Shape_Requests_Key,
	per_stack: bool,
	text: []rune,
) -> ^Shaped_Text {
	faces := &self.faces
	if per_stack || key.font == GLYPH_FONT_SYSTEM {
		faces, _ = mln_style.sorted_map_get(&self.per_stack, font_stack^)
		if faces == nil {
			return nil
		}
	}
	table, found := mln_style.sorted_map_get(faces, key)
	return table[text_key(text)] if found else nil
}

// Keeps `shaped`, the shaping of `text`, emptying the cache first if it
// is full. Takes ownership of `shaped`, a strong reference; `font_stack`, `key`
// and `text` are copied when the cache keeps them.
@(private = "file")
shape_cache_insert :: proc(
	self: ^Shape_Cache,
	font_stack: ^Font_Stack,
	key: Shape_Requests_Key,
	per_stack: bool,
	text: []rune,
	shaped: ^Shaped_Text,
) {
	if self.texts >= SHAPE_CACHE_TEXTS {
		shape_cache_clear(self, self.revision)
	}
	faces := &self.faces
	if per_stack || key.font == GLYPH_FONT_SYSTEM {
		found: bool
		if faces, found = mln_style.sorted_map_get(&self.per_stack, font_stack^); !found {
			allocator := self.per_stack.allocator
			faces = mln_style.entry_or_insert(
				mln_style.sorted_map_entry(&self.per_stack, font_stack_clone(font_stack, allocator)),
				shape_cache_faces_default(allocator),
			)
		}
	}
	table, shaped_before := mln_style.sorted_map_get(faces, key)
	if !shaped_before {
		key := key
		table = mln_style.entry_or_insert(
			mln_style.sorted_map_entry(faces, shape_requests_key_clone(&key, faces.allocator)),
			make(Shaped_Texts, faces.allocator),
		)
	}
	characters := text_key(text)
	if previous, found := &table[characters]; found {
		support.arc_release(previous^)
		previous^ = shaped
		return
	}
	table[strings.clone(characters, table.allocator)] = shaped
	self.texts += 1
}

// What the font-face engine's `font_face_engine_prepare` reported, and whether a
// font file waits for it, so that the report asks for an update; shared with its
// `ready` callback, which may run on another thread.
//
// Crosses threads.
@(private = "file")
Engine_Readiness :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	// nil until the engine reported back.
	result:    Maybe(Engine_Readiness_Result), // guarded by mutex. Owned: from `arc.allocator`.
	waiting:   bool, // guarded by mutex
}

// `err` is nil if the engine is ready, else why it isn't.
@(private = "file")
Engine_Readiness_Result :: struct {
	err: Maybe(string), // Owned.
}

// Frees the error the engine reported.
@(private = "file")
engine_readiness_destroy :: proc(self: ^Engine_Readiness) {
	if result, reported := self.result.?; reported {
		if message, failed := result.err.?; failed {
			delete(message, self.arc.allocator)
		}
	}
}

// What asks for glyphs. Both can wait for one download: text needs the file, while
// an image does without, as the app may have another for it.
@(private)
Glyph_Use :: enum u8 {
	Text,
	Sprite,
}

// One wait for glyphs, across the resolves it takes. A range that failed
// before the wait began is requested again; one that fails during it
// resolves as missing.
//
// Make one with `glyph_wait_default` and free it with `glyph_wait_destroy`.
@(private)
Glyph_Wait :: struct {
	// The store's failure count when the wait began.
	since:    Maybe(u64),
	// Local glyphs whose rasterizer returned nil during this wait while a
	// fallback face had failed, so this wait advances to PBF without
	// permanently suppressing fallback-face retries in later waits.
	no_local: mln_style.Sorted_Set(Glyph_Wait_No_Local), // Owned.
}

@(private)
Glyph_Wait_No_Local :: struct {
	stack:    Font_Stack_Hash, // The key of the glyph's request.
	glyph_id: Glyph_ID,
}

// Orders by the font stack, then the glyph.
@(private = "file", require_results)
glyph_wait_no_local_cmp :: proc(a, b: Glyph_Wait_No_Local) -> slice.Ordering {
	if ordering := slice.cmp(a.stack, b.stack); ordering != .Equal {
		return ordering
	}
	return glyph_id_cmp(a.glyph_id, b.glyph_id)
}

// A wait that hasn't begun. Returns memory from `allocator`; free it with
// `glyph_wait_destroy`.
@(private, require_results)
glyph_wait_default :: proc(allocator := context.allocator) -> Glyph_Wait {
	return {no_local = mln_style.sorted_set_make(Glyph_Wait_No_Local, nil, glyph_wait_no_local_cmp, allocator)}
}

// Frees `no_local`, with its own allocator.
@(private)
glyph_wait_destroy :: proc(self: ^Glyph_Wait) {
	mln_style.sorted_set_destroy(&self.no_local)
	self^ = {}
}

// Byte budget for the distance fields that no tile draws now. The lookups of shaped
// glyphs by face, and of local ones by font stack and language, hold weak
// references, and a tile's atlas one of its own, so that dropping a field from the
// cache never draws one that still shows a second time.
@(private = "file")
MAX_MONOCHROME_BYTES :: 8 * 1024 * 1024

// Byte budget for cached rasterized color glyph scales across styles and
// panning, preventing unbounded CPU memory growth.
@(private = "file")
MAX_COLOR_GLYPH_CACHE_BYTES :: 32 * 1024 * 1024

// Minimum storage charge per cached glyph (covering the entry and
// the glyph, so empty or fallback entries stay bounded too).
@(private = "file")
MIN_CACHE_ENTRY_BYTES :: 64

@(private = "file", require_results)
cache_entry_bytes :: proc(glyph: ^Glyph) -> int {
	return max(len(glyph_bitmap_data(&glyph.bitmap)), MIN_CACHE_ENTRY_BYTES)
}

// One glyph of a `Bitmap_Cache`.
@(private)
Bitmap_Cache_Entry :: struct($K: typeid) {
	node:  list.Node,
	key:   K,
	glyph: ^Glyph, // Strong.
}

// Byte-bounded LRU cache of glyphs by `K`, which keeps them between tiles.
//
// A movable value. Make one with `bitmap_cache_make` and free it with
// `bitmap_cache_destroy`.
@(private)
Bitmap_Cache :: struct($K: typeid) {
	entries: map[K]^Bitmap_Cache_Entry(K), // Owned, each value too.
	// The entries, the least recently used one first.
	order:   list.List,
	bytes:   int,
	budget:  int,
}

// Color glyphs (both RGBA color bitmaps and distance fields of glyphs without
// colors), each at a scale and with the coverage of palette entries.
@(private)
Color_Glyph_Cache :: Bitmap_Cache(Font_Face_Shaper_Color_Request)

// Distance fields by their own address, which no other glyph can have while the
// cache holds them.
@(private)
Monochrome_Cache :: Bitmap_Cache(^Glyph)

// Returns memory from `allocator`; free it with `bitmap_cache_destroy`.
@(private, require_results)
bitmap_cache_make :: proc($K: typeid, budget: int, allocator := context.allocator) -> Bitmap_Cache(K) {
	return {entries = make(map[K]^Bitmap_Cache_Entry(K), allocator), budget = budget}
}

// Releases the glyphs and frees the rest, with the map's allocator.
@(private)
bitmap_cache_destroy :: proc(self: ^Bitmap_Cache($K)) {
	for _, entry in self.entries {
		support.arc_release(entry.glyph)
		free(entry, self.entries.allocator)
	}
	delete(self.entries)
	self^ = {}
}

// A new strong reference to the glyph of `key`, now the most recently used, or
// nil where the cache lacks it.
@(private, require_results)
bitmap_cache_get :: proc(self: ^Bitmap_Cache($K), key: K) -> ^Glyph {
	entry, held := self.entries[key]
	if !held {
		return nil
	}
	list.remove(&self.order, &entry.node)
	list.push_back(&self.order, &entry.node)
	return support.arc_clone(entry.glyph)
}

// Keeps `glyph`, a strong reference that it takes ownership of, as the most
// recently used, dropping the least recently used ones over the budget.
@(private)
bitmap_cache_insert :: proc(self: ^Bitmap_Cache($K), key: K, glyph: ^Glyph) {
	bitmap_cache_pin(self, key, glyph)
	bitmap_cache_evict_excess(self)
}

// Like `bitmap_cache_insert`, but leaves the budget to a later
// `bitmap_cache_evict_excess`.
@(private)
bitmap_cache_pin :: proc(self: ^Bitmap_Cache($K), key: K, glyph: ^Glyph) {
	bitmap_cache_remove(self, key)
	entry := new_clone(Bitmap_Cache_Entry(K){key = key, glyph = glyph}, self.entries.allocator)
	self.entries[key] = entry
	list.push_back(&self.order, &entry.node)
	self.bytes += cache_entry_bytes(glyph)
}

@(private)
bitmap_cache_remove :: proc(self: ^Bitmap_Cache($K), key: K) {
	_, entry := delete_key(&self.entries, key)
	if entry == nil {
		return
	}
	list.remove(&self.order, &entry.node)
	self.bytes -= cache_entry_bytes(entry.glyph)
	support.arc_release(entry.glyph)
	free(entry, self.entries.allocator)
}

// Drops the glyphs that `keep` is false for, which gets `data` last.
@(private)
bitmap_cache_retain :: proc(self: ^Bitmap_Cache($K), keep: proc(key: K, glyph: ^Glyph, data: ^$D) -> bool, data: ^D) {
	for node := self.order.head; node != nil; {
		entry := container_of(node, Bitmap_Cache_Entry(K), "node")
		node = node.next
		if !keep(entry.key, entry.glyph, data) {
			bitmap_cache_remove(self, entry.key)
		}
	}
}

// Drops the least recently used glyphs over the budget. Returns how many.
@(private)
bitmap_cache_evict_excess :: proc(self: ^Bitmap_Cache($K)) -> (evicted: int) {
	for self.bytes > self.budget && self.order.head != nil {
		oldest := container_of(self.order.head, Bitmap_Cache_Entry(K), "node")
		bitmap_cache_remove(self, oldest.key)
		evicted += 1
	}
	return
}

// Keeps `glyph`, which it takes ownership of, over the budget too until the batch
// that it is of has been handed out. The caller owns the weak reference.
@(private = "file", require_results)
monochrome_cache_remember :: proc(
	self: ^Monochrome_Cache,
	glyph: Glyph,
	allocator: runtime.Allocator,
) -> support.Weak(Glyph) {
	shared := support.arc_create(glyph, glyph_destroy, allocator)
	weak := support.arc_downgrade(shared)
	bitmap_cache_pin(self, shared, shared)
	return weak
}

// A new strong reference to the distance field of `source`, or nil for a color
// glyph, or a field that nothing keeps any more.
@(private = "file", require_results)
monochrome_cache_lookup :: proc(self: ^Monochrome_Cache, source: Glyph_Source) -> ^Glyph {
	weak, is_monochrome := source.(support.Weak(Glyph))
	if !is_monochrome || weak.header == nil {
		return nil
	}
	if glyph := bitmap_cache_get(self, weak.ptr); glyph != nil {
		return glyph
	}
	return support.weak_upgrade(weak)
}

// What a tile's glyph dependencies resolved to. Free it with
// `resolved_glyphs_destroy`; whoever moves a field out zeroes it.
@(private)
Resolved_Glyphs :: struct {
	// The monochrome glyphs, the shaped glyphs of font-face text included:
	// nil for one that no font has or whose range failed.
	glyphs:       Glyph_Map, // Owned.
	// The glyphs of color fonts, at each scale the layout needs.
	color_glyphs: Color_Glyph_Map, // Owned.
	// The shaping of the font-face text.
	shaping:      Shape_Results, // Owned.
	// The ranges they lacked glyphs of because the ranges failed to load,
	// so that the tile lays out again once one loads.
	failed:       Glyph_Ranges, // Owned.
}

// Frees the maps and the set, each with its own allocator.
@(private)
resolved_glyphs_destroy :: proc(self: ^Resolved_Glyphs) {
	mln_style.sorted_map_destroy(&self.glyphs)
	mln_style.sorted_map_destroy(&self.color_glyphs)
	mln_style.sorted_map_destroy(&self.shaping)
	mln_style.sorted_set_destroy(&self.failed)
	self^ = {}
}

// A movable value: its procs take `^Glyph_Store`. Free it with
// `glyph_store_destroy`.
@(private)
Glyph_Store :: struct {
	glyph_url:          string, // Owned.
	entries:            mln_style.Sorted_Map(Font_Stack, Entry), // Owned.
	// What the store reported since its owner last took it: the
	// ranges it requested, loaded or failed to load.
	events:             [dynamic]Renderer_Event, // Owned.
	local:              Local_Glyphs, // Owned.
	glyph_cache:        ^Glyph_Cache, // Strong.
	// Where glyph PBFs are parsed.
	pool:               Task_Group, // Owned.
	// Where the chooser runs: one choice at a time, off the render thread.
	// Never waited on, since `task_group_wait` runs queued tasks on the
	// waiting thread.
	choices:            Task_Group, // Owned.
	// The characters to ask the chooser about at the end of this resolve.
	asks:               mln_style.Sorted_Map(Font_Stack, [dynamic][dynamic]rune), // Owned.
	// The device faces chosen so far, found by type after the style's faces.
	device_faces:       [dynamic]Font_Face, // Owned.
	// Asks the renderer for an update, from any thread, for the engine's
	// report.
	wake:               ^Inbox_Waker, // Strong.
	// How many requests failed.
	failures:           u64,
	// How many ranges were requested.
	requests:           u64,
	// Changes whenever a range is answered or dropped, so waiting tiles
	// resolve again.
	revision:           u64,
	// Changes only when a font face loads, device fonts change, or stacks are
	// evicted — not on PBF range arrivals — so `Shape_Cache` survives PBF loads.
	shaping_revision:   u64,
	// The ranges that loaded after failing, since the last
	// `glyph_store_take_recovered`.
	recovered:          Glyph_Ranges, // Owned.

	// Shaping objects
	// The language of text and glyphs that name none, a BCP 47 tag: nil for
	// the fonts' default forms.
	language:           Maybe(string), // Owned.
	font_faces:         ^Shared_Font_Faces, // Strong. nil for none.
	engine:             ^Font_Face_Engine, // Strong.
	// Whether `font_face_engine_prepare` was called.
	engine_prepared:    bool,
	engine_readiness:   ^Engine_Readiness, // Strong.
	// Font files that arrived before the engine was ready, with the
	// request each answers.
	deferred_responses: [dynamic]Glyph_Store_Deferred_Response, // Owned.
	shapers:            Shapers, // Owned.
	// The glyphs of font faces (`glyph_id.font` not `Glyph_Font_Font_PBF`),
	// shared across font stacks and languages so identical glyphs are rasterized
	// once.
	face_glyphs:        map[Glyph_ID]Glyph_Source, // Owned, each value too.
	// The distance fields that are kept for the next tiles.
	monochrome:         Monochrome_Cache, // Owned.
	// How many of them were dropped since the lookups were last swept of those
	// that are gone.
	evicted:            int,
	// The color glyphs of font faces and device fonts, at each scale they were
	// drawn at.
	color_glyphs:       Color_Glyph_Cache, // Owned.
	shape_cache:        Shape_Cache, // Owned.
	// The allocator of all of the above, but for what the events own, the
	// clusters in `asks` and `engine_readiness`: other threads may free those
	// after the store is gone, so they are from `support.process_allocator()`.
	allocator:          runtime.Allocator,
}

// No clusters to ask the chooser about. The map's arrays are from `allocator`;
// the font stacks and the clusters, which go to the pool and from there to the
// inbox, from `support.process_allocator()`.
@(private = "file", require_results)
asks_default :: proc(allocator: runtime.Allocator) -> mln_style.Sorted_Map(Font_Stack, [dynamic][dynamic]rune) {
	return mln_style.sorted_map_make(
		Font_Stack,
		[dynamic][dynamic]rune,
		font_stack_destroy,
		clusters_destroy,
		font_stack_cmp,
		allocator,
	)
}

@(private = "file")
clusters_destroy :: proc(self: ^[dynamic][dynamic]rune) {
	for cluster in self {
		delete(cluster)
	}
	delete(self^)
	self^ = {}
}

@(private = "file")
Glyph_Store_Deferred_Response :: struct {
	font_data:  Font_Data, // Owned.
	font_stack: Font_Stack, // Owned.
	range:      Glyph_Range,
	id:         u64,
}

@(private = "file")
glyph_store_deferred_response_destroy :: proc(self: ^Glyph_Store_Deferred_Response) {
	font_data_destroy(&self.font_data)
	font_stack_destroy(&self.font_stack)
	self^ = {}
}

// A store that draws `local` glyphs, shares `glyph_cache`, parses glyph
// PBFs and chooses device fonts on `pool`, and loads font faces with
// `engine`. When the engine reports back while font files wait for it,
// it calls `wake`, on the engine's thread, for the `glyph_store_update` that
// takes them in.
//
// Takes ownership of `local`, `pool` and strong references to `glyph_cache`,
// `engine` and `wake`. Returns memory from `allocator`, which the store also
// allocates from later; free it with `glyph_store_destroy`.
@(private, require_results)
glyph_store_make :: proc(
	local: Local_Glyphs,
	glyph_cache: ^Glyph_Cache,
	pool: Task_Group,
	engine: ^Font_Face_Engine,
	wake: ^Inbox_Waker,
	allocator := context.allocator,
) -> Glyph_Store {
	pool := pool
	return {
		entries = mln_style.sorted_map_make(
			Font_Stack,
			Entry,
			font_stack_destroy,
			entry_destroy,
			font_stack_cmp,
			allocator,
		),
		events = make([dynamic]Renderer_Event, allocator),
		local = local,
		glyph_cache = glyph_cache,
		choices = task_group_serial(&pool.pool, allocator),
		pool = pool,
		asks = asks_default(allocator),
		device_faces = make([dynamic]Font_Face, allocator),
		wake = wake,
		recovered = glyph_ranges_default(allocator),
		engine = engine,
		engine_readiness = support.arc_create(
			Engine_Readiness{},
			engine_readiness_destroy,
			support.process_allocator(),
		),
		deferred_responses = make([dynamic]Glyph_Store_Deferred_Response, allocator),
		shapers = mln_style.sorted_map_make(
			Glyph_Font,
			^Font_Face_Shaper,
			nil,
			proc(shaper: ^^Font_Face_Shaper) {font_face_shaper_release(shaper^)},
			allocator = allocator,
		),
		face_glyphs = make(map[Glyph_ID]Glyph_Source, allocator),
		monochrome = bitmap_cache_make(^Glyph, MAX_MONOCHROME_BYTES, allocator),
		color_glyphs = bitmap_cache_make(Font_Face_Shaper_Color_Request, MAX_COLOR_GLYPH_CACHE_BYTES, allocator),
		shape_cache = shape_cache_default(allocator),
		allocator = allocator,
	}
}

// Destroys the store, which cancels the requests under way.
@(private)
glyph_store_destroy :: proc(self: ^Glyph_Store) {
	delete(self.glyph_url, self.allocator)
	mln_style.sorted_map_destroy(&self.entries)
	support.destroy_list(&self.events, renderer_event_destroy)
	local_glyphs_destroy(&self.local)
	support.arc_release(self.glyph_cache)
	task_group_destroy(&self.pool)
	task_group_destroy(&self.choices)
	mln_style.sorted_map_destroy(&self.asks)
	support.destroy_list(&self.device_faces, font_face_destroy)
	support.arc_release(self.wake)
	mln_style.sorted_set_destroy(&self.recovered)
	maybe_string_destroy(self.language, self.allocator)
	support.arc_release(self.font_faces)
	font_face_engine_release(self.engine)
	support.arc_release(self.engine_readiness)
	support.destroy_list(&self.deferred_responses, glyph_store_deferred_response_destroy)
	mln_style.sorted_map_destroy(&self.shapers)
	for _, &glyph in self.face_glyphs {
		glyph_source_destroy(&glyph)
	}
	delete(self.face_glyphs)
	bitmap_cache_destroy(&self.monochrome)
	bitmap_cache_destroy(&self.color_glyphs)
	shape_cache_destroy(&self.shape_cache)
	self^ = {}
}

// `font_stack`'s entry, made if it has none, which copies the font stack.
// Borrowed until the store's entries change.
@(private = "file", require_results)
glyph_store_entry :: proc(self: ^Glyph_Store, font_stack: ^Font_Stack) -> ^Entry {
	if entry, held := mln_style.sorted_map_get(&self.entries, font_stack^); held {
		return entry
	}
	return mln_style.entry_or_insert(
		mln_style.sorted_map_entry(&self.entries, font_stack_clone(font_stack, self.allocator)),
		entry_default(self.allocator),
	)
}

// Where `font_stack`'s `range` is; nil: never requested. Borrowed until the
// store's entries change.
@(private = "file", require_results)
glyph_store_range_state :: proc(self: ^Glyph_Store, font_stack: ^Font_Stack, range: Glyph_Range) -> ^Range_State {
	entry, held := mln_style.sorted_map_get(&self.entries, font_stack^)
	if !held {
		return nil
	}
	state, _ := mln_style.sorted_map_get(&entry.ranges, range)
	return state
}

// The request for `range` of any font stack that is under way, or nil. Borrowed
// until the store's entries change.
@(private = "file", require_results)
glyph_store_loading_range :: proc(self: ^Glyph_Store, range: Glyph_Range) -> ^Range_State_Loading {
	for &entry in mln_style.sorted_map_values(&self.entries) {
		if state, held := mln_style.sorted_map_get(&entry.ranges, range); held {
			if loading, is_loading := &state.(Range_State_Loading); is_loading {
				return loading
			}
		}
	}
	return nil
}

// Whether the font-face engine reported back.
@(private = "file", require_results)
glyph_store_engine_reported :: proc(self: ^Glyph_Store) -> bool {
	sync.guard(&self.engine_readiness.mutex)
	return self.engine_readiness.result != nil
}

// Whether the font-face engine reported that it is ready.
@(private = "file", require_results)
glyph_store_engine_is_ready :: proc(self: ^Glyph_Store) -> bool {
	sync.guard(&self.engine_readiness.mutex)
	result, reported := self.engine_readiness.result.?
	return reported && result.err == nil
}

// What the face of `font` loads with: the default without a face. Returns
// memory from `allocator`; free it with `font_face_load_options_destroy`.
@(private = "file", require_results)
glyph_store_load_options :: proc(
	self: ^Glyph_Store,
	font: Glyph_Font,
	allocator: runtime.Allocator,
) -> Font_Face_Load_Options {
	face := glyph_store_face(self, font)
	return font_face_load_options_default() if face == nil else font_face_load_options_clone(&face.options, allocator)
}

// Sets the URL that glyph PBFs load from. What the store resolved under
// another URL goes (`glyph_store_forget_resolved`).
@(private)
glyph_store_set_url :: proc(self: ^Glyph_Store, url: string) {
	if self.glyph_url == url {
		return
	}
	glyph_url := strings.clone(url, self.allocator)
	delete(self.glyph_url, self.allocator)
	self.glyph_url = glyph_url
	glyph_store_forget_resolved(self)
}

// Forgets what the store resolved for every font stack, with the
// requests under way, and has waiting resolves look again. A glyph
// comes from the first of the glyphs URL's PBFs, the font faces and
// the device's fonts that has it, so that when the URL or the faces
// change, none of the glyphs resolved before is known to be the one
// that the font stack now draws.
@(private = "file")
glyph_store_forget_resolved :: proc(self: ^Glyph_Store) {
	mln_style.sorted_map_clear(&self.entries)
	glyph_store_drop_unknown_monochrome(self)
	// The font files that wait for the engine answer requests of the
	// entries.
	support.destroy_all(self.deferred_responses[:], glyph_store_deferred_response_destroy)
	clear(&self.deferred_responses)
	self.revision += 1
	self.shaping_revision += 1
	shape_cache_clear(&self.shape_cache, self.shaping_revision)
}

// Drops the cached distance fields that no lookup finds any more.
@(private = "file")
glyph_store_drop_unknown_monochrome :: proc(self: ^Glyph_Store) {
	bitmap_cache_retain(&self.monochrome, proc(_: ^Glyph, glyph: ^Glyph, _: ^Glyph_Store) -> bool {
			return support.arc_weak_count(glyph) > 0
		}, self)
}

// Takes the distance fields that nothing keeps any more out of the lookups.
@(private = "file")
glyph_store_sweep_glyphs :: proc(self: ^Glyph_Store) {
	self.evicted = 0
	dropped := make([dynamic]Glyph_ID, context.temp_allocator)
	for id, source in self.face_glyphs {
		if !glyph_source_is_live(source) {
			append(&dropped, id)
		}
	}
	for id in dropped {
		_, source := delete_key(&self.face_glyphs, id)
		glyph_source_destroy(&source)
	}
	for &entry in mln_style.sorted_map_values(&self.entries) {
		for &cache in mln_style.sorted_map_values(&entry.local) {
			local_cache_remove(&cache, proc(glyph: Local_Glyph) -> bool {
				return !glyph_source_is_live(glyph.source)
			})
		}
	}
}

// Releases idle bitmaps and shaped runs. Keeps loaded files, and the lookup of
// glyphs that visible tiles still hold.
@(private)
glyph_store_reduce_memory_use :: proc(self: ^Glyph_Store) {
	budget := self.monochrome.budget
	bitmap_cache_destroy(&self.monochrome)
	self.monochrome = bitmap_cache_make(^Glyph, budget, self.allocator)
	glyph_store_sweep_glyphs(self)
	shrink(&self.face_glyphs)
	bitmap_cache_retain(
		&self.color_glyphs,
		proc(_: Font_Face_Shaper_Color_Request, glyph: ^Glyph, _: ^Glyph_Store) -> bool {
			return support.arc_strong_count(glyph) > 1
		},
		self,
	)
	shape_cache_clear(&self.shape_cache, self.shaping_revision)
}

// The ranges that loaded since the last call after a request for them
// failed. A resolve that lacked one of them (`Resolved_Glyphs.failed`)
// would now have its glyphs. The caller owns the set, which is from the store's
// allocator (`mln_style.sorted_set_destroy`).
@(private, require_results)
glyph_store_take_recovered :: proc(self: ^Glyph_Store) -> Glyph_Ranges {
	recovered := self.recovered
	self.recovered = glyph_ranges_default(self.allocator)
	return recovered
}

// Takes in the answer to request `id`, for `font_stack`'s `range`,
// unless the range was dropped or requested again since. Takes ownership of
// `result` on every path.
@(private)
glyph_store_take_response :: proc(
	self: ^Glyph_Store,
	font_stack: ^Font_Stack,
	range: Glyph_Range,
	id: u64,
	result: Glyph_Result,
) {
	if glyph_store_is_loading(self, font_stack, range, id) {
		glyph_store_process_data(self, result, font_stack, range, id)
	} else {
		result := result
		glyph_result_destroy(&result)
	}
}

// Takes in the chooser's answer for clusters of `font_stack`. Each
// cluster still asked about takes its face, which the store keeps, and
// waiting resolves look again. An answer for an evicted stack, or for a
// cluster not asked about, is dropped. Takes ownership of `faces` on every
// path.
@(private)
glyph_store_take_device_fonts :: proc(
	self: ^Glyph_Store,
	font_stack: ^Font_Stack,
	faces: [dynamic]Tile_Event_Device_Fonts_Face,
) {
	faces := faces
	defer {
		for &item in faces {
			delete(item.characters)
			if face, ok := &item.font_face.?; ok {
				font_face_destroy(face)
			}
		}
		delete(faces)
	}
	entry, held := mln_style.sorted_map_get(&self.entries, font_stack^)
	if !held {
		return
	}
	changed := false
	for &item in faces {
		state, asked_about := &entry.device[text_key(item.characters[:])]
		if !asked_about {
			continue
		}
		if _, asked := state.(Device_Font_Asked); !asked {
			continue
		}
		face, ok := &item.font_face.?
		chosen: Device_Font_Chosen
		if ok {
			chosen.font = face.font
		}
		state^ = chosen
		changed = true
		if ok && find_face(self.device_faces[:], face.font) == nil {
			append(&self.device_faces, face^)
			item.font_face = nil // The store has it.
		}
	}
	if changed {
		self.revision += 1
		self.shaping_revision += 1
	}
}

// Takes in the font files that waited for the engine once it reported
// back.
@(private)
glyph_store_update :: proc(self: ^Glyph_Store) {
	if len(self.deferred_responses) == 0 || !glyph_store_engine_reported(self) {
		return
	}
	responses := take_all(&self.deferred_responses)
	for &response in responses {
		font_stack, range, id := &response.font_stack, response.range, response.id
		if glyph_store_is_loading(self, font_stack, range, id) {
			result := Glyph_Result {
				value = Glyph_Data(response.font_data),
			}
			response.font_data = {}
			glyph_store_process_data(self, result, font_stack, range, id)
		}
		glyph_store_deferred_response_destroy(&response)
	}
	delete(responses)
}

// Whether `font_stack`'s `range` waits for request `id`.
@(private = "file", require_results)
glyph_store_is_loading :: proc(self: ^Glyph_Store, font_stack: ^Font_Stack, range: Glyph_Range, id: u64) -> bool {
	state := glyph_store_range_state(self, font_stack, range)
	if state == nil {
		return false
	}
	loading, ok := state.(Range_State_Loading)
	return ok && loading.id == id
}

// The glyphs of `dependencies`, and the shaping of their font-face
// text, once every device font they need is chosen and every range
// loaded or failed during `wait`. Until then `ok` is false, having asked the
// chooser about the characters not chosen yet and requested the ranges
// not loaded from `file_source`, which answer to `inbox`. A range of a
// face that holds its font file loads at once, without a file source;
// without one (nil), the others never load. `usage` says what needs the glyphs.
//
// Returns memory from `allocator`; free it with `resolved_glyphs_destroy`.
@(private)
glyph_store_resolve :: proc(
	self: ^Glyph_Store,
	dependencies: ^Glyph_Dependencies,
	wait: ^Glyph_Wait,
	file_source: ^File_Source,
	inbox: ^Inbox_Sender,
	usage: Glyph_Use,
	allocator := context.allocator,
) -> (
	resolved: Resolved_Glyphs,
	ok: bool,
) {
	resolved, ok = glyph_store_resolve_inner(self, dependencies, wait, file_source, inbox, usage, allocator)
	// The result holds the whole batch now, even over the budget. Sweeping the
	// lookups waits for a cache's worth of glyphs dropped.
	self.evicted += bitmap_cache_evict_excess(&self.monochrome)
	if self.evicted >= max(len(self.monochrome.entries), 1024) {
		glyph_store_sweep_glyphs(self)
	}
	glyph_store_ask_device_fonts(self, inbox)
	return resolved, ok
}

// A range that a resolve needs.
@(private = "file")
Needed_Range :: struct {
	font_stack: ^Font_Stack, // Borrowed: valid until the resolve ends.
	range:      Glyph_Range,
}

// Orders by the font stack, then the range, as `mln_style.sort_by` takes it.
@(private = "file", require_results)
needed_range_cmp :: proc(a, b: ^Needed_Range) -> slice.Ordering {
	if ordering := font_stack_cmp(a.font_stack^, b.font_stack^); ordering != .Equal {
		return ordering
	}
	return glyph_range_cmp(a.range, b.range)
}

// Adds `ranges` of `font_stack`, which it copies.
@(private = "file")
extend_ranges :: proc(self: ^Glyph_Ranges, font_stack: ^Font_Stack, ranges: []Glyph_Range) {
	for range in ranges {
		mln_style.sorted_set_insert(self, Glyph_Ranges_Range{font_stack_clone(font_stack, self.allocator), range})
	}
}

// `glyph_store_resolve`, before it asks about the characters this one queued.
@(private = "file")
glyph_store_resolve_inner :: proc(
	self: ^Glyph_Store,
	dependencies: ^Glyph_Dependencies,
	wait: ^Glyph_Wait,
	file_source: ^File_Source,
	inbox: ^Inbox_Sender,
	usage: Glyph_Use,
	allocator := context.allocator,
) -> (
	resolved: Resolved_Glyphs,
	ok: bool,
) {
	since, began := wait.since.?
	if !began {
		since = self.failures
		wait.since = since
	}
	failed := glyph_ranges_default(allocator)
	defer if !ok {
		mln_style.sorted_set_destroy(&failed)
	}
	shaping: Shape_Results
	for {
		waits := false
		needed := make([dynamic]Needed_Range, context.temp_allocator)
		to_rasterize := make([dynamic]Glyph_Store_Rasterize_Local_Batch_Pending, context.temp_allocator)
		for key, i in dependencies.glyphs.keys {
			request := &dependencies.glyphs.values[i]
			font_stack := &request.fonts
			pending := make([dynamic]Pending_Glyph, context.temp_allocator)
			for glyph_id in request.ids.keys {
				source: Source
				if glyph_id.font == Glyph_Font_Font_PBF {
					rasterizer_missed := mln_style.sorted_set_contains(
						&wait.no_local,
						Glyph_Wait_No_Local{key, glyph_id},
					)
					source = glyph_store_pbf_glyph(
						self,
						request,
						glyph_id,
						since,
						rasterizer_missed,
						context.temp_allocator,
					)
				} else {
					source = glyph_range(glyph_id)
				}
				defer source_destroy(&source)
				switch found in source {
				case Source_Has:
					extend_ranges(&failed, font_stack, found.failed[:])
				case Source_Lacks:
					extend_ranges(&failed, font_stack, found.failed[:])
				case Source_Rasterize:
					had_failed := len(found.failed) > 0
					extend_ranges(&failed, font_stack, found.failed[:])
					append(&pending, Pending_Glyph{glyph_id, had_failed, found.fallback_to_pbf})
				case Glyph_Range:
					append(&needed, Needed_Range{font_stack, found})
				case Source_Waits:
					waits = true
				}
			}
			if len(pending) > 0 {
				append(&to_rasterize, Glyph_Store_Rasterize_Local_Batch_Pending{key, request, pending[:]})
			}
		}
		for &font_stack, i in dependencies.shapes.keys {
			// The clusters that `glyph_store_shape_with_system_fonts` shapes.
			types := &dependencies.shapes.values[i]
			for key, j in types.keys {
				if key.font != GLYPH_FONT_SYSTEM || key.orientation != .Horizontal {
					continue
				}
				for text in types.values[j].keys {
					for run in visual_runs(text[:], context.temp_allocator) {
						it := clusters(run.text[:])
						for cluster in clusters_next(&it) {
							switch device_font in glyph_store_device_font(self, &font_stack, cluster) {
							case Device_Font_Asked:
								waits = true
							case Device_Font_Chosen:
								if font, chosen := device_font.font.?; chosen {
									append(&needed, Needed_Range{&font_stack, glyph_range({code = 0, font = font})})
								}
							}
						}
					}
				}
			}
		}
		mln_style.sort_by(needed[:], needed_range_cmp)

		to_request := make([dynamic]Needed_Range, context.temp_allocator)
		for &item, i in needed {
			// The same range again.
			if i > 0 && needed_range_cmp(&needed[i - 1], &item) == .Equal {
				continue
			}
			font_stack, range := item.font_stack, item.range
			if range.font != Glyph_Font_Font_PBF && mln_style.sorted_map_contains_key(&self.shapers, range.font) {
				continue
			}
			state := glyph_store_range_state(self, font_stack, range)
			if state == nil {
				// Never requested.
				append(&to_request, item)
				continue
			}
			switch &found in state {
			case Range_State_Loaded:
			case Range_State_Failed:
				if found.at > since {
					extend_ranges(&failed, font_stack, {range})
				} else {
					// Failed before this wait began.
					append(&to_request, item)
				}
			case Range_State_Loading:
				found.required ||= usage == .Text
				waits = true
			}
		}
		if len(to_request) == 0 {
			if waits {
				return {}, false
			}
			if len(to_rasterize) > 0 && glyph_store_rasterize_local_batch(self, to_rasterize[:], &wait.no_local) {
				// A local-first glyph returned nil from the rasterizer
				// and needs to fall back to its PBF range.
				continue
			}
			pass := Shape_Pass {
				since  = since,
				usage  = usage,
				failed = &failed,
				needed = make([dynamic]Needed_Range, context.temp_allocator),
			}
			results, shaped := glyph_store_shape_requests(self, &dependencies.shapes, &pass, allocator)
			if shaped {
				shaping = results
				break
			}
			if len(pass.needed) == 0 {
				return {}, false
			}
			waits = pass.waits
			to_request = pass.needed
		}

		// A font file that a face holds loads at once, and the glyphs
		// that waited for it look again.
		for item in to_request {
			font_stack, range := item.font_stack, item.range
			if range.font != Glyph_Font_Font_PBF {
				if mln_style.sorted_map_contains_key(&self.shapers, range.font) {
					continue
				}
				// The whole file serves every font stack that names this face. A
				// failure or eviction wakes the other stacks to ask again.
				if loading := glyph_store_loading_range(self, range); loading != nil {
					loading.required ||= usage == .Text
					waits = true
					continue
				}
			}
			face := glyph_store_face(self, range.font)
			held: ^Font_Data
			if face != nil {
				held, _ = &face.data.?
			}
			if held != nil {
				glyph_store_load_held(self, font_stack, range, font_data_clone(held, self.allocator))
			} else if file_source != nil {
				glyph_store_request_range(self, font_stack, range, file_source, inbox, usage == .Text)
			} else {
				waits = true
				continue
			}
			if state := glyph_store_range_state(self, font_stack, range); state != nil {
				_, is_loading := state.(Range_State_Loading)
				waits |= is_loading
			}
		}
		if waits {
			return {}, false
		}
	}

	glyphs := glyph_map_default(allocator)
	colors := make([dynamic]Color_Request, context.temp_allocator)
	localized := false
	for stack, i in dependencies.glyphs.keys {
		request := &dependencies.glyphs.values[i]
		localized ||= request.language != nil
		entry := glyph_store_entry(self, &request.fonts)
		local_glyphs: map[Glyph_ID]Local_Glyph // nil without any.
		if cache := entry_local(entry, request.language); cache != nil {
			local_glyphs = cache.glyphs
		}
		font_glyphs := mln_style.entry_or_insert(mln_style.sorted_map_entry(&glyphs, stack), glyphs_default(allocator))
		for id, k in request.ids.keys {
			// A font face's glyph 0 only marks its file as a dependency.
			glyph: ^Glyph // Strong.
			if drawn(id) {
				if id.font != Glyph_Font_Font_PBF {
					glyph = monochrome_cache_lookup(&self.monochrome, self.face_glyphs[id])
				} else if local, is_local := local_glyphs[id]; is_local {
					if face_id, is_color := local.source.(Glyph_Source_Color); is_color {
						append(
							&colors,
							Color_Request{stack, id, Glyph_ID(face_id), request.ids.values[k], request.palette},
						)
						continue
					}
					glyph = monochrome_cache_lookup(&self.monochrome, local.source)
				}
				if glyph == nil && id.font == Glyph_Font_Font_PBF {
					glyph = support.arc_clone(entry_pbf(entry, id))
				}
			}
			if old, replaced := mln_style.sorted_map_insert(font_glyphs, id, glyph); replaced {
				support.arc_release(old)
			}
		}
	}
	if localized {
		// The answer holds every glyph it needs.
		for &entry in mln_style.sorted_map_values(&self.entries) {
			entry_trim_local_forms(&entry)
		}
	}
	glyph_store_rasterize_shaped_glyphs(self, &shaping, &dependencies.shapes, &glyphs, &colors)
	color_glyphs := glyph_store_resolve_colors(self, colors[:], allocator)
	return {glyphs = glyphs, color_glyphs = color_glyphs, shaping = shaping, failed = failed}, true
}

// A glyph to rasterize, whether a source before the rasterizer failed, and
// whether the glyph PBF comes after it.
@(private = "file")
Pending_Glyph :: struct {
	id:              Glyph_ID,
	had_failed:      bool,
	fallback_to_pbf: bool,
}

// The glyphs to rasterize for a font stack in a language.
@(private = "file")
Glyph_Store_Rasterize_Local_Batch_Pending :: struct {
	key:     Font_Stack_Hash,
	request: ^Glyph_Request, // Borrowed: valid until the resolve ends.
	glyphs:  []Pending_Glyph, // In temp memory.
}

// Batch-rasterizes deferred local glyphs once no network or device-font
// requests are pending. Returns `true` if any local-first glyph could not
// be drawn by the rasterizer and must fall back to its PBF range.
@(private = "file", require_results)
glyph_store_rasterize_local_batch :: proc(
	self: ^Glyph_Store,
	pending: []Glyph_Store_Rasterize_Local_Batch_Pending,
	wait_no_local: ^mln_style.Sorted_Set(Glyph_Wait_No_Local),
) -> bool {
	rasterizer := self.local.rasterizer
	if rasterizer == nil {
		return false
	}
	sdf_scratch := sdf_scratch_default(self.allocator)
	defer sdf_scratch_destroy(&sdf_scratch)
	fallback_missed := false
	for batch in pending {
		request, items := batch.request, batch.glyphs
		language := request.language if request.language != nil else self.language
		ids := make([]Glyph_ID, len(items), context.temp_allocator)
		for item, i in items {
			ids[i] = item.id
		}
		rasterized := local_glyph_rasterizer_rasterize_glyphs(
			rasterizer,
			&request.fonts,
			ids,
			language,
			self.allocator,
		)
		defer delete(rasterized, self.allocator)
		cache := entry_local_or_insert(glyph_store_entry(self, &request.fonts), request.language)
		for &maybe_glyph, i in rasterized {
			glyph, ok := &maybe_glyph.?
			if i >= len(items) {
				// One more than was asked for.
				if ok {
					glyph_destroy(glyph)
				}
				continue
			}
			item := items[i]
			if ok {
				sdf := to_sdf_with(glyph^, &sdf_scratch, self.allocator)
				sdf.id = item.id
				source := monochrome_cache_remember(&self.monochrome, sdf, self.allocator)
				local_cache_set(cache, item.id, {source, item.had_failed})
			} else {
				if item.had_failed {
					mln_style.sorted_set_insert(wait_no_local, Glyph_Wait_No_Local{batch.key, item.id})
				} else {
					cache.missing[item.id] = {}
				}
				if item.fallback_to_pbf {
					fallback_missed = true
				}
			}
		}
	}
	return fallback_missed
}

// Draws the PBF glyph `glyph_id` of `request` from the first source
// that has it, PBF or local (`glyph_store_pbf_first`): the first source's answer
// that isn't `Source_Lacks`, else `Source_Lacks` with the ranges of either that
// failed during the wait that began at failure `since`. `rasterizer_missed`:
// the wait found that the rasterizer lacks it. Returns memory from `allocator`;
// free it with `source_destroy`.
@(private = "file", require_results)
glyph_store_pbf_glyph :: proc(
	self: ^Glyph_Store,
	request: ^Glyph_Request,
	glyph_id: Glyph_ID,
	since: u64,
	rasterizer_missed: bool,
	allocator := context.allocator,
) -> Source {
	font_stack := &request.fonts
	pbf_first := glyph_store_pbf_first(self, glyph_id)
	failed := make([dynamic]Glyph_Range, allocator)
	for pbf in ([2]bool{pbf_first, !pbf_first}) {
		source: Source
		if pbf {
			source = glyph_store_pbf_source(self, font_stack, glyph_id, since, allocator)
		} else {
			source = glyph_store_local_source(self, request, glyph_id, since, rasterizer_missed, allocator)
		}
		switch found in source {
		case Source_Lacks:
			append(&failed, ..found.failed[:])
			source_destroy(&source)
		case Source_Has:
			append(&failed, ..found.failed[:])
			source_destroy(&source)
			if entry, held := mln_style.sorted_map_get(&self.entries, font_stack^); !pbf && held {
				if cache := entry_local(entry, request.language); cache != nil {
					if local, is_local := &cache.glyphs[glyph_id]; is_local {
						local.stand_in = len(failed) > 0
					}
				}
			}
			return Source_Has{failed = failed}
		case Source_Rasterize:
			append(&failed, ..found.failed[:])
			source_destroy(&source)
			fallback_to_pbf := !pbf_first && self.glyph_url != ""
			return Source_Rasterize{failed = failed, fallback_to_pbf = fallback_to_pbf}
		case Glyph_Range, Source_Waits:
			delete(failed)
			return source
		}
	}
	return Source_Lacks{failed = failed}
}

// Whether the PBF glyph `glyph_id` comes from glyph PBFs before local
// fonts.
@(private = "file", require_results)
glyph_store_pbf_first :: proc(self: ^Glyph_Store, glyph_id: Glyph_ID) -> bool {
	if !self.local.ideographs {
		return true
	}
	c_, is_char := glyph_id_char(glyph_id)
	return !(is_char && mln_style.allows_fixed_width_glyph_generation(c_))
}

// Whether `font_stack`'s glyph PBF has `glyph_id`. Returns memory from
// `allocator`; free it with `source_destroy`.
@(private = "file", require_results)
glyph_store_pbf_source :: proc(
	self: ^Glyph_Store,
	font_stack: ^Font_Stack,
	glyph_id: Glyph_ID,
	since: u64,
	allocator := context.allocator,
) -> Source {
	if self.glyph_url == "" {
		return Source_Lacks{}
	}
	range := glyph_range(glyph_id)
	state := glyph_store_range_state(self, font_stack, range)
	if state == nil {
		return range
	}
	switch found in state {
	case Range_State_Loaded:
		if range_state_glyph(state, glyph_id) != nil {
			return Source_Has{}
		}
		return Source_Lacks{}
	case Range_State_Failed:
		if found.at > since {
			failed := make([dynamic]Glyph_Range, allocator)
			append(&failed, range)
			return Source_Lacks{failed = failed}
		}
	case Range_State_Loading:
	}
	return range
}

// Draws the PBF glyph `glyph_id` of `request` from local fonts: the
// style's fallback font faces that cover it, in order, then the device
// font chosen for it, then the rasterizer. Returns memory from `allocator`; free
// it with `source_destroy`.
@(private = "file", require_results)
glyph_store_local_source :: proc(
	self: ^Glyph_Store,
	request: ^Glyph_Request,
	glyph_id: Glyph_ID,
	since: u64,
	rasterizer_missed: bool,
	allocator := context.allocator,
) -> Source {
	font_stack := &request.fonts
	stand_in := false
	if entry, known := mln_style.sorted_map_get(&self.entries, font_stack^); known {
		if cache := entry_local(entry, request.language); cache != nil {
			// A stand-in's sources are looked at again, so that a failed
			// face is requested again.
			local, held := cache.glyphs[glyph_id]
			stand_in = held && glyph_source_is_live(local.source)
			if stand_in && !local.stand_in {
				return Source_Has{}
			}
			if glyph_id in cache.missing {
				return Source_Lacks{}
			}
		}
	}
	faces := self.font_faces.font_faces[:] if self.font_faces != nil else nil
	failed := make([dynamic]Glyph_Range, allocator)
	face_id: Glyph_ID
	found := false
	for face in faces {
		if face.name != "" ||
		   face.font == GLYPH_FONT_SYSTEM ||
		   !mln_style.ranges_cover(face.ranges[:], rune(glyph_id.code)) {
			continue
		}
		needs: Maybe(Glyph_Range)
		face_id, found, needs = glyph_store_face_source(self, font_stack, face.font, glyph_id, since, &failed)
		if range, needed := needs.?; needed {
			delete(failed)
			return range
		}
		if found {
			break
		}
	}
	if c_, ok := glyph_id_char(glyph_id); !found && ok {
		switch device_font in glyph_store_device_font(self, font_stack, {c_}) {
		case Device_Font_Asked:
			delete(failed)
			return Source_Waits{}
		case Device_Font_Chosen:
			if font, chosen := device_font.font.?; chosen {
				needs: Maybe(Glyph_Range)
				face_id, found, needs = glyph_store_face_source(self, font_stack, font, glyph_id, since, &failed)
				if range, needed := needs.?; needed {
					delete(failed)
					return range
				}
			}
		}
	}
	if !found && stand_in {
		// A stand-in can still draw while the preferred source is unavailable.
		return Source_Has{failed = failed}
	}
	if !found && self.local.rasterizer != nil && !rasterizer_missed {
		// Defer rasterization until no pending requests are in flight, so
		// the glyphs of one font stack and language rasterize in one batch.
		return Source_Rasterize{failed = failed}
	}
	entry := glyph_store_entry(self, font_stack)
	if shaper := glyph_store_shaper(self, face_id.font) if found else nil; shaper != nil {
		defer font_face_shaper_release(shaper)
		language := request.language if request.language != nil else self.language
		if c_, is_char := glyph_id_char(glyph_id); is_char && language != nil {
			// A character has one place in the atlas: it keeps the font's nominal
			// glyph where shaping makes several of it.
			shaped := shaped_text_default(self.allocator)
			defer shaped_text_destroy(&shaped)
			font_face_shaper_shape(shaper, {c_}, .Left_To_Right, language, &shaped)
			if len(shaped.glyphs) == 1 && shaped.glyphs[0].id.code != 0 {
				face_id = shaped.glyphs[0].id
			}
		}
		source: Glyph_Source
		if font_face_shaper_is_color_glyph(shaper, face_id) {
			source = Glyph_Source_Color(face_id)
		} else {
			batch := font_face_shaper_rasterize_sdf_batch(shaper, {face_id}, self.allocator)
			defer delete(batch, self.allocator)
			if len(batch) == 0 {
				return Source_Lacks{failed = failed}
			}
			batch[0].id = glyph_id
			source = monochrome_cache_remember(&self.monochrome, batch[0], self.allocator)
			for &extra in batch[1:] {
				glyph_destroy(&extra)
			}
		}
		local_cache_set(entry_local_or_insert(entry, request.language), glyph_id, {source = source})
		return Source_Has{failed = failed}
	}
	// A face that failed may have the glyph: a later wait requests
	// its file again.
	if len(failed) == 0 {
		entry_local_or_insert(entry, request.language).missing[glyph_id] = {}
	}
	return Source_Lacks{failed = failed}
}

// The face glyph ID that `font_stack`'s font face of `font` maps `glyph_id` to:
// `ok` is false when the loaded face lacks it, or when the face's file
// failed to load during the wait that began at failure `since`, which
// adds the face's range to `failed`; `err` is the face's range while
// it isn't loaded.
@(private = "file", require_results)
glyph_store_face_source :: proc(
	self: ^Glyph_Store,
	font_stack: ^Font_Stack,
	font: Glyph_Font,
	glyph_id: Glyph_ID,
	since: u64,
	failed: ^[dynamic]Glyph_Range,
) -> (
	face_id: Glyph_ID,
	ok: bool,
	err: Maybe(Glyph_Range),
) {
	if shaper := glyph_store_shaper(self, font); shaper != nil {
		defer font_face_shaper_release(shaper)
		if character, is_char := glyph_id_char(glyph_id); is_char {
			face_id, ok = font_face_shaper_glyph_of(shaper, character)
		}
		return face_id, ok, nil
	}
	range := glyph_range({code = 0, font = font})
	state := glyph_store_range_state(self, font_stack, range)
	if state == nil {
		return {}, false, range
	}
	switch found in state {
	case Range_State_Loaded:
		return {}, false, nil
	case Range_State_Failed:
		if found.at > since {
			append(failed, range)
			return {}, false, nil
		}
	case Range_State_Loading:
	}
	return {}, false, range
}

// The glyphs of `requests` at their scales, from the cache or drawn now, a batch
// per font. It holds each until the batch ends, even if inserting another glyph
// evicts it from the cache. All aliases share one glyph, so its atlas
// allocation too. Returns memory from `allocator`; free it with
// `mln_style.sorted_map_destroy`.
@(private = "file", require_results)
glyph_store_resolve_colors :: proc(
	self: ^Glyph_Store,
	requests: []Color_Request,
	allocator := context.allocator,
) -> Color_Glyph_Map {
	pinned := make(map[Font_Face_Shaper_Color_Request]^Glyph, context.temp_allocator) // Each value Strong.
	defer for _, glyph in pinned {
		support.arc_release(glyph)
	}
	missing := mln_style.sorted_map_make(
		Glyph_Font,
		[dynamic]Font_Face_Shaper_Color_Request,
		nil,
		nil,
		allocator = context.temp_allocator,
	)
	for request in requests {
		it := color_scales(request.mask)
		for scale in color_scales_next(&it) {
			key := Font_Face_Shaper_Color_Request{request.face_id, scale, request.palette}
			if key in pinned {
				continue
			}
			hit := bitmap_cache_get(&self.color_glyphs, key)
			pinned[key] = hit
			if hit == nil {
				keys := mln_style.entry_or_insert(
					mln_style.sorted_map_entry(&missing, key.id.font),
					make([dynamic]Font_Face_Shaper_Color_Request, context.temp_allocator),
				)
				append(keys, key)
			}
		}
	}
	for font, i in missing.keys {
		shaper := glyph_store_shaper(self, font)
		if shaper == nil {
			continue
		}
		defer font_face_shaper_release(shaper)
		keys := missing.values[i][:]
		batch := font_face_shaper_rasterize_color_batch(shaper, keys, self.allocator)
		for &drawn_glyph, k in batch {
			if k >= len(keys) {
				// One more than was asked for.
				glyph_destroy(&drawn_glyph)
				continue
			}
			glyph := support.arc_create(drawn_glyph, glyph_destroy, self.allocator)
			bitmap_cache_insert(&self.color_glyphs, keys[k], support.arc_clone(glyph))
			pinned[keys[k]] = glyph
		}
		delete(batch, self.allocator)
	}
	colors := color_glyph_map_default(allocator)
	for request in requests {
		it := color_scales(request.mask)
		for scale in color_scales_next(&it) {
			glyph := pinned[{request.face_id, scale, request.palette}]
			if glyph == nil {
				continue
			}
			glyphs, held := mln_style.sorted_map_get(&colors, request.stack)
			if !held {
				glyphs = mln_style.entry_or_insert(
					mln_style.sorted_map_entry(&colors, request.stack),
					color_glyphs_default(allocator),
				)
			}
			if old, replaced := mln_style.sorted_map_insert(
				glyphs,
				Color_Glyph_Key{request.id, scale},
				support.arc_clone(glyph),
			); replaced {
				support.arc_release(old)
			}
		}
	}
	return colors
}

// What one pass over the texts to shape finds that it lacks.
@(private = "file")
Shape_Pass :: struct {
	// The failure at which the wait began.
	since:  u64,
	usage:  Glyph_Use,
	// The ranges that failed during the wait.
	failed: ^Glyph_Ranges, // Borrowed: valid during the resolve.
	// The font files to load before shaping can finish, in temp memory.
	needed: [dynamic]Needed_Range,
	// Whether a font file is loading or a device font is being chosen.
	waits:  bool,
}

// Shapes each requested text with its font face, or with the device's fonts.
// `ok` is false where a primary face lacks a glyph and the fallback faces that
// may have it must load first, or a device font must be chosen: `pass` then has
// what is missing, each range once in the order of `needed_range_cmp`.
//
// Returns memory from `allocator`; free it with `mln_style.sorted_map_destroy`.
@(private = "file", require_results)
glyph_store_shape_requests :: proc(
	self: ^Glyph_Store,
	requests: ^Shape_Requests,
	pass: ^Shape_Pass,
	allocator := context.allocator,
) -> (
	results: Shape_Results,
	ok: bool,
) {
	Resolved_Text :: struct {
		text:   ^[dynamic]rune, // Borrowed: `requests` has it.
		shaped: ^Shaped_Text, // Strong.
	}
	if self.shape_cache.revision != self.shaping_revision {
		shape_cache_clear(&self.shape_cache, self.shaping_revision)
	}
	results = shape_results_default(allocator)
	defer if !ok {
		mln_style.sorted_map_destroy(&results)
	}

	for &font_stack, i in requests.keys {
		font_types := &requests.values[i]
		for &key, j in font_types.keys {
			font, orientation := key.font, key.orientation
			language := key.language if key.language != nil else self.language
			strs := font_types.values[j].keys[:]
			resolved_texts := make([dynamic]Resolved_Text, 0, len(strs), context.temp_allocator)
			if font == GLYPH_FONT_SYSTEM {
				for &str in strs {
					shaped := support.arc_clone(shape_cache_get(&self.shape_cache, &font_stack, key, true, str[:]))
					if shaped == nil {
						text := shaped_text_default(self.allocator)
						if direction, known := text_orientation_direction(orientation); known {
							glyph_store_shape_with_system_fonts(
								self,
								&font_stack,
								str[:],
								0,
								direction,
								language,
								&text,
							)
						} else {
							for run in visual_runs(str[:], context.temp_allocator) {
								glyph_store_shape_with_system_fonts(
									self,
									&font_stack,
									run.text[:],
									run.start,
									shape_direction_horizontal(run.rtl),
									language,
									&text,
								)
							}
						}
						shaped = support.arc_create(text, shaped_text_destroy, self.allocator)
						shape_cache_insert(
							&self.shape_cache,
							&font_stack,
							key,
							true,
							str[:],
							support.arc_clone(shaped),
						)
					}
					append(&resolved_texts, Resolved_Text{&str, shaped})
				}
			} else if shaper := glyph_store_shaper(self, font); shaper != nil {
				defer font_face_shaper_release(shaper)
				fallbacks: []Glyph_Font
				if pass.usage == .Text {
					// An image has chosen a face for each of its characters.
					fallbacks = glyph_store_fallback_faces(self, &font_stack, font)
				}
				has_fallbacks := len(fallbacks) != 0
				// Snapshot cache hits before inserting new entries so a
				// mid-batch cache clear at `SHAPE_CACHE_TEXTS` never drops
				// results from this batch.
				missed_texts := make([dynamic]^[dynamic]rune, context.temp_allocator)
				all_runs := make([dynamic]Font_Face_Shaper_Shape_Batch_Run, context.temp_allocator)
				// Where each run starts in its text.
				starts := make([dynamic]int, context.temp_allocator)
				run_counts := make([dynamic]int, context.temp_allocator)
				for &str in strs {
					if shaped := shape_cache_get(&self.shape_cache, &font_stack, key, has_fallbacks, str[:]);
					   shaped != nil {
						append(&resolved_texts, Resolved_Text{&str, support.arc_clone(shaped)})
						continue
					}
					if direction, known := text_orientation_direction(orientation); known {
						append(&run_counts, 1)
						append(&all_runs, Font_Face_Shaper_Shape_Batch_Run{str[:], direction})
						append(&starts, 0)
					} else {
						runs := visual_runs(str[:], context.temp_allocator)
						append(&run_counts, len(runs))
						for run in runs {
							append(
								&all_runs,
								Font_Face_Shaper_Shape_Batch_Run{run.text[:], shape_direction_horizontal(run.rtl)},
							)
							append(&starts, run.start)
						}
					}
					append(&missed_texts, &str)
				}
				if len(missed_texts) > 0 {
					batch_out := font_face_shaper_shape_batch(shaper, all_runs[:], language, self.allocator)
					next := 0
					for str, k in missed_texts {
						combined := shaped_text_default(self.allocator)
						complete, cacheable := true, true
						for _ in 0 ..< run_counts[k] {
							if next >= len(batch_out) {
								break
							}
							part, run, start := &batch_out[next], &all_runs[next], starts[next]
							next += 1
							if has_fallbacks && shaped_text_has_missing_glyph(part) {
								resolved, kept := glyph_store_resolve_run_fallbacks(
									self,
									&font_stack,
									font,
									fallbacks,
									run,
									start,
									language,
									part,
									pass,
									&combined,
								)
								complete &&= resolved
								cacheable &&= kept
							} else {
								shaped_text_offset_clusters(part, start)
								append(&combined.glyphs, ..part.glyphs[:])
							}
						}
						if !complete {
							shaped_text_destroy(&combined)
							continue
						}
						shaped := support.arc_create(combined, shaped_text_destroy, self.allocator)
						if cacheable {
							shape_cache_insert(
								&self.shape_cache,
								&font_stack,
								key,
								has_fallbacks,
								str[:],
								support.arc_clone(shaped),
							)
						}
						append(&resolved_texts, Resolved_Text{str, shaped})
					}
					support.destroy_all(batch_out[:], shaped_text_destroy)
					delete(batch_out, self.allocator)
				}
			} else {
				empty := support.arc_create(shaped_text_default(self.allocator), shaped_text_destroy, self.allocator)
				defer support.arc_release(empty)
				for &str in strs {
					shaped := support.arc_clone(shape_cache_get(&self.shape_cache, &font_stack, key, false, str[:]))
					if shaped == nil {
						shape_cache_insert(
							&self.shape_cache,
							&font_stack,
							key,
							false,
							str[:],
							support.arc_clone(empty),
						)
						shaped = support.arc_clone(empty)
					}
					append(&resolved_texts, Resolved_Text{&str, shaped})
				}
			}

			types, held := mln_style.sorted_map_get(&results, font_stack)
			if !held {
				types = mln_style.entry_or_insert(
					mln_style.sorted_map_entry(&results, font_stack_clone(&font_stack, allocator)),
					shape_results_stack_default(allocator),
				)
			}
			texts := mln_style.entry_or_insert(
				mln_style.sorted_map_entry(types, shape_requests_key_clone(&key, allocator)),
				shape_results_texts_default(allocator),
			)
			for resolved_text in resolved_texts {
				if old, replaced := mln_style.sorted_map_insert(
					texts,
					dynamic_rune_clone(resolved_text.text, allocator),
					resolved_text.shaped,
				); replaced {
					support.arc_release(old)
				}
			}
		}
	}

	if len(pass.needed) != 0 || pass.waits {
		mln_style.sort_by(pass.needed[:], needed_range_cmp)
		kept := 0
		for i in 0 ..< len(pass.needed) {
			if kept == 0 || needed_range_cmp(&pass.needed[kept - 1], &pass.needed[i]) != .Equal {
				pass.needed[kept] = pass.needed[i]
				kept += 1
			}
		}
		resize(&pass.needed, kept)
		return results, false
	}
	return results, true
}

// Adds the glyphs that `shaping`, the shaping of `requests`, draws: the
// monochrome ones to `glyphs` and the color ones to `colors`. Rasterizes those
// that no text drew before.
@(private = "file")
glyph_store_rasterize_shaped_glyphs :: proc(
	self: ^Glyph_Store,
	shaping: ^Shape_Results,
	requests: ^Shape_Requests,
	glyphs: ^Glyph_Map,
	colors: ^[dynamic]Color_Request,
) {
	// The glyphs that a font stack's texts shaped to with one palette, each with
	// the scales of the texts.
	Requested_Glyphs :: struct {
		stack:   Font_Stack_Hash,
		palette: Palette_Indices,
		ids:     [dynamic]Glyph_ID, // In temp memory: the keys of `masks`, in the order they were met.
		masks:   map[Glyph_ID]u8, // In temp memory.
	}
	// The group of `stack` and `palette`, new if they have none. Borrowed: valid
	// until the next call.
	group_of :: proc(
		requested: ^[dynamic]Requested_Glyphs,
		stack: Font_Stack_Hash,
		palette: Palette_Indices,
	) -> ^Requested_Glyphs {
		// Most follow the group before.
		#reverse for &group in requested {
			if group.stack == stack && group.palette == palette {
				return &group
			}
		}
		group := Requested_Glyphs {
			stack,
			palette,
			make([dynamic]Glyph_ID, context.temp_allocator),
			make(map[Glyph_ID]u8, context.temp_allocator),
		}
		append(requested, group)
		return &requested[len(requested) - 1]
	}
	requested := make([dynamic]Requested_Glyphs, 0, len(requests.keys), context.temp_allocator)
	for &font_stack, i in requests.keys {
		hash := font_stack_hash(&font_stack)
		stack_results := mln_style.sorted_map_get(shaping, font_stack) or_continue
		font_types := &requests.values[i]
		for key, j in font_types.keys {
			shaped_texts := mln_style.sorted_map_get(stack_results, key) or_continue
			strs := &font_types.values[j]
			for str, k in strs.keys {
				shaped := mln_style.sorted_map_get(shaped_texts, str) or_continue
				for l := 0;; l += 1 {
					request := raster_demand_request(&strs.values[k], l) or_break
					group := group_of(&requested, palette_indices_stack(request.palette, hash), request.palette)
					for glyph in shaped^.glyphs {
						if mask, met := &group.masks[glyph.id]; met {
							mask^ |= request.scales
						} else {
							group.masks[glyph.id] = request.scales
							append(&group.ids, glyph.id)
						}
					}
				}
			}
		}
	}

	// Classify and rasterize only the new font-face glyphs, one batch per face,
	// shared across all font stacks.
	missing_by_font := mln_style.sorted_map_make(
		Glyph_Font,
		[dynamic]Glyph_ID,
		nil,
		nil,
		allocator = context.temp_allocator,
	)
	for &stack_glyphs in requested {
		for id in stack_glyphs.ids {
			if id.font == Glyph_Font_Font_PBF || !drawn(id) {
				continue
			}
			if known, held := self.face_glyphs[id]; held && glyph_source_is_live(known) {
				continue
			}
			ids := mln_style.entry_or_insert(
				mln_style.sorted_map_entry(&missing_by_font, id.font),
				make([dynamic]Glyph_ID, context.temp_allocator),
			)
			append(ids, id)
		}
	}
	missing := mln_style.sorted_map_iter(&missing_by_font)
	for font, ids in mln_style.sorted_map_iter_next(&missing) {
		shaper := glyph_store_shaper(self, font)
		if shaper == nil {
			continue
		}
		defer font_face_shaper_release(shaper)
		mln_style.sort_by(ids[:], proc(a, b: ^Glyph_ID) -> slice.Ordering {return glyph_id_cmp(a^, b^)})
		unique := slice.unique(ids[:])
		for id in font_face_shaper_color_glyphs(shaper, unique, context.temp_allocator) {
			glyph_store_set_face_glyph(self, id, Glyph_Source_Color(id))
		}
		monochrome := make([dynamic]Glyph_ID, 0, len(unique), context.temp_allocator)
		for id in unique {
			if _, is_color := self.face_glyphs[id].(Glyph_Source_Color); !is_color {
				append(&monochrome, id)
			}
		}
		batch := font_face_shaper_rasterize_sdf_batch(shaper, monochrome[:], self.allocator)
		for glyph in batch {
			source := monochrome_cache_remember(&self.monochrome, glyph, self.allocator)
			glyph_store_set_face_glyph(self, glyph.id, source)
		}
		delete(batch, self.allocator)
	}

	for &stack_glyphs in requested {
		monochrome, held := mln_style.sorted_map_get(glyphs, stack_glyphs.stack)
		if !held {
			monochrome = mln_style.entry_or_insert(
				mln_style.sorted_map_entry(glyphs, stack_glyphs.stack),
				glyphs_default(glyphs.allocator),
			)
		}
		for id in stack_glyphs.ids {
			source := self.face_glyphs[id]
			if face_id, is_color := source.(Glyph_Source_Color); is_color {
				append(
					colors,
					Color_Request {
						stack_glyphs.stack,
						id,
						Glyph_ID(face_id),
						stack_glyphs.masks[id],
						stack_glyphs.palette,
					},
				)
			} else if !mln_style.sorted_map_contains_key(monochrome, id) {
				mln_style.sorted_map_insert(monochrome, id, monochrome_cache_lookup(&self.monochrome, source))
			}
		}
	}
}

// Keeps `source`, which it takes ownership of, as what draws the glyph `id` of a
// font face.
@(private = "file")
glyph_store_set_face_glyph :: proc(self: ^Glyph_Store, id: Glyph_ID, source: Glyph_Source) {
	previous := self.face_glyphs[id]
	self.face_glyphs[id] = source
	glyph_source_destroy(&previous)
}

// A part of a text, and the font that shapes it.
@(private = "file")
Piece :: struct {
	font:  Glyph_Font,
	range: support.Range(int),
}

// Adds `range` of `font` to `pieces`: to the last piece when it has the same
// font and ends where `range` starts.
@(private = "file")
push_piece :: proc(pieces: ^[dynamic]Piece, font: Glyph_Font, range: support.Range(int)) {
	if len(pieces) != 0 {
		last := &pieces[len(pieces) - 1]
		if last.font == font && last.range.end == range.start {
			last.range.end = range.end
			return
		}
	}
	append(pieces, Piece{font, range})
}

// Shapes `text`, which starts at the character `cluster_offset` of its label,
// with the device's fonts in `direction` and `language`, a piece at a time:
// each piece the clusters that one face was chosen for. A cluster that no face
// draws, or whose face doesn't load, is left out.
@(private = "file")
glyph_store_shape_with_system_fonts :: proc(
	self: ^Glyph_Store,
	font_stack: ^Font_Stack,
	text: []rune,
	cluster_offset: int,
	direction: Shape_Direction,
	language: Maybe(string),
	shaped: ^Shaped_Text,
) {
	entry, held := mln_style.sorted_map_get(&self.entries, font_stack^)
	if !held {
		return
	}
	pieces := make([dynamic]Piece, context.temp_allocator)
	offset := 0
	it := clusters(text)
	for cluster in clusters_next(&it) {
		start := offset
		offset += len(cluster)
		chosen := entry.device[text_key(cluster)].(Device_Font_Chosen) or_continue
		font := chosen.font.? or_continue
		push_piece(&pieces, font, {start, offset})
	}
	glyph_store_shape_pieces(self, text, cluster_offset, direction, language, pieces[:], shaped)
}

// Appends to `shaped` the glyphs of `pieces` of `text`, which are in logical
// order, each shaped by its font in `direction` and `language`. `text` starts at
// the character `cluster_offset` of its label. Changes the order of `pieces`.
@(private = "file")
glyph_store_shape_pieces :: proc(
	self: ^Glyph_Store,
	text: []rune,
	cluster_offset: int,
	direction: Shape_Direction,
	language: Maybe(string),
	pieces: []Piece,
	shaped: ^Shaped_Text,
) {
	// A right-to-left run's later pieces lie to the left of its earlier
	// ones.
	if direction == .Right_To_Left {
		slice.reverse(pieces)
	}
	for piece in pieces {
		if shaper := glyph_store_shaper(self, piece.font); shaper != nil {
			before := len(shaped.glyphs)
			font_face_shaper_shape(shaper, text[piece.range.start:piece.range.end], direction, language, shaped)
			shaped_text_offset_clusters(shaped, cluster_offset + piece.range.start, before)
			font_face_shaper_release(shaper)
		}
	}
}

// The font faces of `font_stack` after `primary`, in the order of the stack and
// then of the faces without a name, in temp memory.
@(private = "file", require_results)
glyph_store_fallback_faces :: proc(self: ^Glyph_Store, font_stack: ^Font_Stack, primary: Glyph_Font) -> []Glyph_Font {
	if self.font_faces == nil || len(self.font_faces.font_faces) <= 1 {
		return nil
	}
	fallbacks := make([dynamic]Glyph_Font, context.temp_allocator)
	add :: proc(fallbacks: ^[dynamic]Glyph_Font, seen: ^bool, font, primary: Glyph_Font) {
		if font == primary {
			seen^ = true
		} else if seen^ && !slice.contains(fallbacks[:], font) {
			append(fallbacks, font)
		}
	}
	seen := false
	faces := self.font_faces.font_faces[:]
	for name in font_stack {
		for &face in faces {
			if name != "" && face.name == name {
				add(&fallbacks, &seen, face.font, primary)
			}
		}
	}
	for &face in faces {
		if face.name == "" {
			add(&fallbacks, &seen, face.font, primary)
		}
	}
	return fallbacks[:]
}

// Whether the `unicode-range` that `font`'s face declares covers every base and
// mark in `cluster`.
@(private = "file", require_results)
glyph_store_face_covers_cluster :: proc(self: ^Glyph_Store, font: Glyph_Font, cluster: []rune) -> bool {
	if font == GLYPH_FONT_SYSTEM {
		return true
	}
	face := glyph_store_face(self, font)
	if face == nil {
		return false
	}
	for c_ in cluster {
		if !mln_style.is_variation_selector(c_) && !mln_style.ranges_cover(face.ranges[:], c_) {
			return false
		}
	}
	return true
}

// Shapes `run`, which `primary` shaped to `primary_shaped` with glyphs missing
// and which starts at the character `cluster_offset` of its label, again: each
// cluster that `primary` lacks a glyph of by the first of `fallbacks` that has
// all of it, or by `primary` where none does. Appends the glyphs to `shaped`.
//
// `resolved` is false when a fallback face must load or a device font be chosen
// first, which `pass` then holds, and nothing is appended. `cacheable` is false
// when a face failed to load during the wait, which a later wait tries again.
@(private = "file", require_results)
glyph_store_resolve_run_fallbacks :: proc(
	self: ^Glyph_Store,
	font_stack: ^Font_Stack,
	primary: Glyph_Font,
	fallbacks: []Glyph_Font,
	run: ^Font_Face_Shaper_Shape_Batch_Run,
	cluster_offset: int,
	language: Maybe(string),
	primary_shaped: ^Shaped_Text,
	pass: ^Shape_Pass,
	shaped: ^Shaped_Text,
) -> (
	resolved: bool,
	cacheable: bool,
) {
	resolved, cacheable = true, true
	pieces := make([dynamic]Piece, context.temp_allocator)
	for slice_ in cluster_slices(run.text, primary_shaped) {
		chosen := primary
		cluster := run.text[slice_.range.start:slice_.range.end]
		candidates: for fallback in fallbacks[:len(fallbacks) if slice_.missing else 0] {
			candidate := fallback
			if fallback == GLYPH_FONT_SYSTEM {
				switch device_font in glyph_store_device_font(self, font_stack, cluster) {
				case Device_Font_Asked:
					pass.waits = true
					resolved = false
					break candidates
				case Device_Font_Chosen:
					candidate = device_font.font.? or_continue candidates
				}
			} else if !glyph_store_face_covers_cluster(self, fallback, cluster) {
				continue
			}

			if shaper := glyph_store_shaper(self, candidate); shaper != nil {
				defer font_face_shaper_release(shaper)
				trial := shaped_text_default(self.allocator)
				defer shaped_text_destroy(&trial)
				font_face_shaper_shape(shaper, cluster, run.direction, language, &trial)
				if len(trial.glyphs) != 0 && !shaped_text_has_missing_glyph(&trial) {
					chosen = candidate
					break
				}
				continue
			}

			range := glyph_range({code = 0, font = candidate})
			if state := glyph_store_range_state(self, font_stack, range); state != nil {
				switch &found in state {
				case Range_State_Loaded:
					continue
				case Range_State_Failed:
					if found.at > pass.since {
						extend_ranges(pass.failed, font_stack, {range})
						cacheable = false
						continue
					}
				case Range_State_Loading:
					// Only text has fallbacks.
					found.required = true
					pass.waits = true
					resolved = false
					break candidates
				}
			}
			append(&pass.needed, Needed_Range{font_stack, range})
			resolved = false
			break
		}
		if resolved {
			push_piece(&pieces, chosen, slice_.range)
		}
	}
	if resolved {
		glyph_store_shape_pieces(self, run.text, cluster_offset, run.direction, language, pieces[:], shaped)
	}
	return resolved, cacheable
}

// `cluster`'s device font for `font_stack`: `Device_Font_Chosen{nil}` without a
// chooser; `Device_Font_Asked` while it is being chosen, which asks the chooser
// about it at the end of the resolve the first time.
@(private = "file", require_results)
glyph_store_device_font :: proc(self: ^Glyph_Store, font_stack: ^Font_Stack, cluster: []rune) -> Device_Font {
	if self.local.chooser == nil {
		return Device_Font_Chosen{nil}
	}
	entry := glyph_store_entry(self, font_stack)
	characters := text_key(cluster)
	if state, known := entry.device[characters]; known {
		return state
	}
	entry.device[strings.clone(characters, entry.device.allocator)] = Device_Font_Asked{}
	// What is asked goes to the pool, then to the inbox.
	allocator := support.process_allocator()
	asked, held := mln_style.sorted_map_get(&self.asks, font_stack^)
	if !held {
		asked = mln_style.entry_or_insert(
			mln_style.sorted_map_entry(&self.asks, font_stack_clone(font_stack, allocator)),
			make([dynamic][dynamic]rune, allocator),
		)
	}
	append(asked, slice.clone_to_dynamic(cluster, allocator))
	return Device_Font_Asked{}
}

// What a task that asks the chooser captures. Crosses threads.
@(private = "file")
Ask_Captures :: struct {
	chooser:    ^Font_Chooser, // Strong.
	inbox:      Inbox_Sender, // Owned.
	font_stack: Font_Stack, // Owned, from `support.process_allocator()`.
	clusters:   [dynamic][dynamic]rune, // Owned, from `support.process_allocator()`.
}

@(private = "file")
ask_captures_destroy :: proc(self: ^Ask_Captures) {
	font_chooser_release(self.chooser)
	inbox_sender_destroy(&self.inbox)
	font_stack_destroy(&self.font_stack)
	clusters_destroy(&self.clusters)
	self^ = {}
}

// Chooses the clusters' faces, on the pool, and sends them.
@(private = "file")
ask_run :: proc(captures: ^Ask_Captures) {
	allocator := support.process_allocator()
	faces := make([dynamic]Tile_Event_Device_Fonts_Face, 0, len(captures.clusters), allocator)
	for &cluster in captures.clusters {
		face, chosen := font_chooser_choose(captures.chooser, &captures.font_stack, cluster[:], allocator)
		append(&faces, Tile_Event_Device_Fonts_Face{cluster, face if chosen else nil})
		cluster = {} // The event has it.
	}
	font_stack := captures.font_stack
	captures.font_stack = {}
	inbox_sender_send(&captures.inbox, Tile_Event_Device_Fonts{font_stack = font_stack, faces = faces})
}

// Has the chooser choose the device fonts of the clusters asked about
// since the last call, one task per font stack on `choices`, each of
// which sends its answer to `inbox`.
@(private = "file")
glyph_store_ask_device_fonts :: proc(self: ^Glyph_Store, inbox: ^Inbox_Sender) {
	if self.local.chooser == nil {
		return
	}
	asks := mln_style.sorted_map_into_entries(self.asks)
	self.asks = asks_default(self.allocator)
	for font_stack, i in asks.keys {
		captures := Ask_Captures {
			chooser    = font_chooser_retain(self.local.chooser),
			inbox      = inbox_sender_clone(inbox),
			font_stack = font_stack,
			clusters   = asks.values[i],
		}
		task_group_spawn(
			&self.choices,
			support.job_make(captures, ask_run, ask_captures_destroy, support.process_allocator()),
		)
	}
	delete(asks.keys)
	delete(asks.values)
}

// Loads `range` of `font_stack` from `data`, the font file its face
// holds, without a request. Takes ownership of `data`.
@(private = "file")
glyph_store_load_held :: proc(self: ^Glyph_Store, font_stack: ^Font_Stack, range: Glyph_Range, data: Font_Data) {
	self.requests += 1
	id := self.requests
	retry := glyph_store_has_failed(self, font_stack, range)
	glyph_store_set_range(self, font_stack, range, Range_State_Loading{id = id, retry = retry, required = true})
	append(
		&self.events,
		Renderer_Event_Glyphs_Requested{font_stack_clone(font_stack, support.process_allocator()), range},
	)
	glyph_store_process_data(self, Glyph_Result{value = Glyph_Data(data)}, font_stack, range, id)
}

// Where a request parses the glyph PBF that answers it.
@(private = "file")
Request_Pbf_Pool :: struct {
	tasks: Task_Group, // Owned.
	cache: ^Glyph_Cache, // Strong.
}

// Where a request loads the font file that answers it.
@(private = "file")
Request_Font_Pool :: struct {
	tasks:   Task_Group, // Owned.
	engine:  ^Font_Face_Engine, // Strong.
	options: Font_Face_Load_Options, // Owned, from `support.process_allocator()`.
}

// What the callback of a range's request captures. Crosses threads.
@(private = "file")
Request_Captures :: struct {
	inbox:      Inbox_Sender, // Owned.
	font_stack: Font_Stack, // Owned.
	range:      Glyph_Range,
	id:         u64,
	pbf_pool:   Maybe(Request_Pbf_Pool), // Owned.
	font_pool:  Maybe(Request_Font_Pool), // Owned.
	// Only the first answer applies: the range is no longer loading once
	// it has one. A revalidation's not-modified isn't an answer.
	answered:   bool,
}

@(private = "file")
request_captures_destroy :: proc(self: ^Request_Captures) {
	inbox_sender_destroy(&self.inbox)
	font_stack_destroy(&self.font_stack)
	if pool, ok := &self.pbf_pool.?; ok {
		task_group_destroy(&pool.tasks)
		support.arc_release(pool.cache)
	}
	if pool, ok := &self.font_pool.?; ok {
		task_group_destroy(&pool.tasks)
		font_face_engine_release(pool.engine)
		font_face_load_options_destroy(&pool.options)
	}
	self^ = {}
}

// What a task that turns a range's response into glyphs or a shaper captures.
// Crosses threads.
@(private = "file")
Load_Captures :: struct {
	inbox:      Inbox_Sender, // Owned.
	font_stack: Font_Stack, // Owned, from `support.process_allocator()`.
	range:      Glyph_Range,
	id:         u64,
	data:       Font_Data, // Owned.
	// Where a glyph PBF's glyphs go; nil for a font file.
	cache:      ^Glyph_Cache, // Strong.
	// What loads a font file; nil for a glyph PBF.
	engine:     ^Font_Face_Engine, // Strong.
	options:    Font_Face_Load_Options, // Owned, from `support.process_allocator()`.
}

@(private = "file")
load_captures_destroy :: proc(self: ^Load_Captures) {
	inbox_sender_destroy(&self.inbox)
	font_stack_destroy(&self.font_stack)
	font_data_destroy(&self.data)
	support.arc_release(self.cache)
	font_face_engine_release(self.engine)
	font_face_load_options_destroy(&self.options)
	self^ = {}
}

// Parses a glyph PBF, on the pool, and sends its glyphs.
@(private = "file")
load_glyphs_run :: proc(captures: ^Load_Captures) {
	result := parse_glyphs(captures.range, &captures.data, captures.cache, support.process_allocator())
	load_send(captures, result)
}

// Loads a font file, on the pool, and sends its shaper.
@(private = "file")
load_font_run :: proc(captures: ^Load_Captures) {
	data := captures.data
	captures.data = {}
	shaper := font_face_engine_load_background_with_options(
		captures.engine,
		captures.range.font,
		data,
		&captures.options,
		support.process_allocator(),
	)
	load_send(captures, Glyph_Result{value = Glyph_Data(Glyph_Data_Shaper(shaper))})
}

// Sends `result`, which it takes ownership of, with the font stack.
@(private = "file")
load_send :: proc(captures: ^Load_Captures, result: Glyph_Result) {
	font_stack := captures.font_stack
	captures.font_stack = {}
	inbox_sender_send(
		&captures.inbox,
		Tile_Event_Glyphs{font_stack = font_stack, range = captures.range, id = captures.id, result = result},
	)
}

// The callback of a range's request, on whichever thread answers it: hands the
// response to the pool, or sends what it brought to the inbox.
@(private = "file")
request_answer :: proc(env: rawptr, response: Response) {
	self := (^Request_Captures)(env)
	response := response
	if response_is_not_modified(&response) || self.answered {
		response_destroy(&response)
		return
	}
	self.answered = true
	allocator := support.process_allocator()
	font_stack := font_stack_clone(&self.font_stack, allocator)
	data, some, err := font_data(response, allocator)
	if some && err == nil {
		captures := Load_Captures {
			font_stack = font_stack,
			range      = self.range,
			id         = self.id,
			data       = data,
		}
		if pool, parses := &self.pbf_pool.?; parses {
			captures.inbox = inbox_sender_clone(&self.inbox)
			captures.cache = support.arc_clone(pool.cache)
			task_group_spawn(
				&pool.tasks,
				support.job_make(captures, load_glyphs_run, load_captures_destroy, allocator),
			)
			return
		}
		if pool, loads := &self.font_pool.?; loads {
			captures.inbox = inbox_sender_clone(&self.inbox)
			captures.engine = font_face_engine_retain(pool.engine)
			captures.options = pool.options // Moved: only the first answer loads.
			pool.options = {}
			task_group_spawn(&pool.tasks, support.job_make(captures, load_font_run, load_captures_destroy, allocator))
			return
		}
	}
	result := Glyph_Result {
		err = mln_style.error_clone(err, allocator),
	}
	if some {
		result.value = Glyph_Data(data)
	}
	inbox_sender_send(
		&self.inbox,
		Tile_Event_Glyphs{font_stack = font_stack, range = self.range, id = self.id, result = result},
	)
}

@(private = "file")
glyph_store_request_range :: proc(
	self: ^Glyph_Store,
	font_stack: ^Font_Stack,
	range: Glyph_Range,
	file_source: ^File_Source,
	inbox: ^Inbox_Sender,
	required: bool,
) {
	// The answer comes on any thread, and what it brings crosses to this one.
	allocator := support.process_allocator()
	self.requests += 1
	id := self.requests
	resource: Resource
	if range.font == Glyph_Font_Font_PBF {
		resource = resource_glyphs(self.glyph_url, font_stack, {range.first, range.second}, self.allocator)
	} else {
		face := glyph_store_face(self, range.font)
		url := face.url if face != nil else ""
		if url == "" {
			// The request of an empty URL fails, as the glyphs do.
			support.log_event(.Error, LOG_TARGET_STYLE, "A font face has no URL", {"font_face", u64(u16(range.font))})
		}
		resource = resource_font_face(url, self.allocator)
	}
	defer resource_destroy(&resource)

	append(&self.events, Renderer_Event_Glyphs_Requested{font_stack_clone(font_stack, allocator), range})

	captures := Request_Captures {
		inbox      = inbox_sender_clone(inbox),
		font_stack = font_stack_clone(font_stack, allocator),
		range      = range,
		id         = id,
	}
	if range.font == Glyph_Font_Font_PBF {
		captures.pbf_pool = Request_Pbf_Pool{task_group_clone(&self.pool), support.arc_clone(self.glyph_cache)}
	} else if font_face_engine_supports_background_load(self.engine) {
		captures.font_pool = Request_Font_Pool {
			task_group_clone(&self.pool),
			font_face_engine_retain(self.engine),
			glyph_store_load_options(self, range.font, allocator),
		}
	}
	request, responder := request_make(
		support.closure_create(captures, request_answer, request_captures_destroy, allocator),
		allocator,
	)
	retry := glyph_store_has_failed(self, font_stack, range)
	file_source_load(file_source, &resource, responder)
	glyph_store_set_range(
		self,
		font_stack,
		range,
		Range_State_Loading{id = id, request = request, retry = retry, required = required},
	)
}

// Whether `font_stack`'s `range` failed to load, or is loading again
// after it did.
@(private = "file", require_results)
glyph_store_has_failed :: proc(self: ^Glyph_Store, font_stack: ^Font_Stack, range: Glyph_Range) -> bool {
	return range_state_has_failed(glyph_store_range_state(self, font_stack, range))
}

// Takes ownership of `state`, and drops the one it replaces.
@(private = "file")
glyph_store_set_range :: proc(self: ^Glyph_Store, font_stack: ^Font_Stack, range: Glyph_Range, state: Range_State) {
	entry_set_range(glyph_store_entry(self, font_stack), range, state)
}

// Takes in the answer to request `id`, the glyphs of `range` of
// `font_stack` or the error that failed it. Takes ownership of `result`.
@(private = "file")
glyph_store_process_data :: proc(
	self: ^Glyph_Store,
	result: Glyph_Result,
	font_stack: ^Font_Stack,
	range: Glyph_Range,
	id: u64,
) {
	result := result
	defer glyph_result_destroy(&result)
	range_glyphs: ^Shared_Glyph_Cache_Range
	if value, ok := &result.value.?; ok {
		switch &data in value {
		case ^Shared_Glyph_Cache_Range:
			range_glyphs = data
			data = nil
		case Font_Data:
			if glyph_store_defer_until_engine_ready(self, &data, font_stack, range, id) {
				return
			}
			font := data
			data = {}
			glyph_store_load_shaper(self, range.font, font)
		case Glyph_Data_Shaper:
			if data != nil {
				shaper := (^Font_Face_Shaper)(data)
				data = nil
				if old, replaced := mln_style.sorted_map_insert(&self.shapers, range.font, shaper); replaced {
					font_face_shaper_release(old)
				}
			}
		}
	}

	self.revision += 1
	if range.font != Glyph_Font_Font_PBF {
		self.shaping_revision += 1
	}
	// What an event owns.
	event_allocator := support.process_allocator()
	if result.err != nil {
		required := false
		if state := glyph_store_range_state(self, font_stack, range); state != nil {
			loading := state.(Range_State_Loading) or_else {}
			required = loading.required
		}
		self.failures += 1
		glyph_store_set_range(self, font_stack, range, Range_State_Failed{at = self.failures})
		range_name: string
		if range.font == Glyph_Font_Font_PBF {
			range_name = fmt.tprintf("%d-%d", range.first, range.second)
		} else {
			range_name = fmt.tprintf("%d (font file)", u16(range.font))
		}
		error_text := strings.builder_make(context.temp_allocator)
		mln_style.error_format(&error_text, result.err)
		support.log_event(
			.Error,
			LOG_TARGET_STYLE,
			"Failed to load a glyph range",
			{"range", support.Str(range_name)},
			{"font_stack", support.Str(font_stack_to_string(font_stack, context.temp_allocator))},
			{"error", strings.to_string(error_text)},
		)
		append(
			&self.events,
			Renderer_Event_Glyphs_Error {
				font_stack = font_stack_clone(font_stack, event_allocator),
				range = range,
				error = mln_style.error_clone(result.err, event_allocator),
			},
		)
		if required {
			append(&self.events, Renderer_Event_Resource_Error(result.err))
			result.err = nil // The event has it.
		}
		return
	}
	if range.font == Glyph_Font_Font_PBF {
		if glyph_store_has_failed(self, font_stack, range) {
			extend_ranges(&self.recovered, font_stack, {range})
			if entry, held := mln_style.sorted_map_get(&self.entries, font_stack^); held {
				entry_remove_stand_ins(entry)
			}
		}
	} else {
		// Shared font faces satisfy every stack that previously failed
		// to load `range`, so report recovery and clear stand-ins for
		// all affected stacks.
		for &stack, i in self.entries.keys {
			entry := &self.entries.values[i]
			state, _ := mln_style.sorted_map_get(&entry.ranges, range)
			if range_state_has_failed(state) {
				extend_ranges(&self.recovered, &stack, {range})
				entry_remove_stand_ins(entry)
				if !font_stack_equal(&stack, font_stack) {
					entry_set_range(entry, range, Range_State_Loaded(nil))
				}
			}
		}
	}
	glyph_store_set_range(self, font_stack, range, Range_State_Loaded(range_glyphs))
	append(&self.events, Renderer_Event_Glyphs_Loaded{font_stack_clone(font_stack, event_allocator), range})
}

// Drops the glyphs and pending requests of the font stacks not in
// `keep`. A tile still waiting for them requests them again.
@(private)
glyph_store_evict :: proc(self: ^Glyph_Store, keep: ^mln_style.Sorted_Set(Font_Stack)) {
	before := mln_style.sorted_map_len(&self.entries)
	mln_style.sorted_map_retain(
		&self.entries,
		proc(font_stack: Font_Stack, _: ^Entry, keep: ^mln_style.Sorted_Set(Font_Stack)) -> bool {
			return mln_style.sorted_set_contains(keep, font_stack)
		},
		keep,
	)
	if mln_style.sorted_map_len(&self.entries) != before {
		glyph_store_drop_unknown_monochrome(self)
		self.revision += 1
		self.shaping_revision += 1
	}
}

when ODIN_TEST {
	// Drops the least recently used color glyphs over `budget` bytes, now and
	// from now on.
	@(private)
	glyph_store_set_color_cache_budget :: proc(self: ^Glyph_Store, budget: int) {
		self.color_glyphs.budget = budget
		bitmap_cache_evict_excess(&self.color_glyphs)
	}

	// `glyph_store_set_color_cache_budget` for the distance fields.
	@(private)
	glyph_store_set_monochrome_cache_budget :: proc(self: ^Glyph_Store, budget: int) {
		self.monochrome.budget = budget
		self.evicted += bitmap_cache_evict_excess(&self.monochrome)
	}
}

// Shapes text from font files and rasterizes local glyphs in `language`,
// a BCP 47 tag, from now on: nil for the fonts' default forms. Copies
// `language`. Whether it was another before.
@(private)
glyph_store_set_language :: proc(self: ^Glyph_Store, language: Maybe(string)) -> (changed: bool) {
	if self.language == language {
		return false
	}
	previous := self.language
	self.language = maybe_string_clone(language, self.allocator)
	maybe_string_destroy(previous, self.allocator)
	self.revision += 1
	self.shaping_revision += 1
	shape_cache_clear(&self.shape_cache, self.shaping_revision)
	for &entry in mln_style.sorted_map_values(&self.entries) {
		if cache, held := mln_style.sorted_map_remove(&entry.local, nil); held {
			local_cache_destroy(&cache)
		}
	}
	return true
}

// Sets the style's font faces. Once a style has font faces, the engine
// gets ready to load them while their files download. What the store
// resolved with other faces goes (`glyph_store_forget_resolved`),
// with the faces it loaded but the device's; equal faces, as a style
// that loads again has, change nothing.
//
// Takes ownership of `faces`, a strong reference, or nil for none. Whether the
// faces were others before.
@(private)
glyph_store_set_font_faces :: proc(self: ^Glyph_Store, faces: ^Shared_Font_Faces) -> (changed: bool) {
	has_faces := faces != nil && len(faces.font_faces) > 0
	changed = !same_font_faces(self.font_faces, faces)
	if changed {
		// A style's face types can be other faces' in the next style.
		mln_style.sorted_map_retain(
			&self.shapers,
			proc(font: Glyph_Font, _: ^^Font_Face_Shaper, self: ^Glyph_Store) -> bool {
				return find_face(self.device_faces[:], font) != nil
			},
			self,
		)
		dropped := make([dynamic]Glyph_ID, context.temp_allocator)
		for id in self.face_glyphs {
			if find_face(self.device_faces[:], id.font) == nil {
				append(&dropped, id)
			}
		}
		for id in dropped {
			_, source := delete_key(&self.face_glyphs, id)
			glyph_source_destroy(&source)
		}
		bitmap_cache_retain(
			&self.color_glyphs,
			proc(key: Font_Face_Shaper_Color_Request, _: ^Glyph, self: ^Glyph_Store) -> bool {
				return find_face(self.device_faces[:], key.id.font) != nil
			},
			self,
		)
		glyph_store_forget_resolved(self)
	}
	support.arc_release(self.font_faces)
	self.font_faces = faces
	if has_faces {
		glyph_store_prepare_engine(self)
	}
	return changed
}

// The font of the style's first face called `name` that covers `c_`. Not ok for
// none, and for an empty name, which fallback faces have.
@(private, require_results)
glyph_store_named_face :: proc(self: ^Glyph_Store, name: string, c_: rune) -> (font: Glyph_Font, ok: bool) {
	if name == "" || self.font_faces == nil {
		return
	}
	for face in self.font_faces.font_faces {
		if face.name == name && mln_style.ranges_cover(face.ranges[:], c_) {
			return face.font, true
		}
	}
	return
}

// What the engine's `ready` callback captures. Crosses threads.
@(private = "file")
Ready_Captures :: struct {
	readiness: ^Engine_Readiness, // Strong.
	wake:      ^Inbox_Waker, // Strong.
}

// Keeps what the engine reported, `result`, and wakes the renderer if a font
// file waits for it.
@(private = "file")
engine_ready :: proc(captures: ^Ready_Captures, result: Maybe(string)) {
	readiness := captures.readiness
	report: Engine_Readiness_Result
	if message, failed := result.?; failed {
		support.log_event(.Error, LOG_TARGET_GLYPH, "Font faces can't be loaded", {"error", message})
		report.err = strings.clone(message, readiness.arc.allocator)
	}
	waiting: bool
	if sync.guard(&readiness.mutex) {
		readiness.result = report
		waiting = readiness.waiting
		readiness.waiting = false
	}
	if waiting {
		captures.wake.closure.call(captures.wake.closure.env)
	}
}

// Asks the engine to get ready, once.
@(private = "file")
glyph_store_prepare_engine :: proc(self: ^Glyph_Store) {
	if self.engine_prepared {
		return
	}
	self.engine_prepared = true
	captures := Ready_Captures {
		readiness = support.arc_clone(self.engine_readiness),
		wake      = support.arc_clone(self.wake),
	}
	font_face_engine_prepare(self.engine, support.task_make(captures, engine_ready, proc(captures: ^Ready_Captures) {
				support.arc_release(captures.readiness)
				support.arc_release(captures.wake)
			}, support.process_allocator()))
}

// Whether `data`, a font file, has to wait for the engine: if so, keeps a clone
// of it for `glyph_store_update`, which parses it once the engine reports back.
@(private = "file", require_results)
glyph_store_defer_until_engine_ready :: proc(
	self: ^Glyph_Store,
	data: ^Font_Data,
	font_stack: ^Font_Stack,
	range: Glyph_Range,
	id: u64,
) -> bool {
	glyph_store_prepare_engine(self)
	sync.guard(&self.engine_readiness.mutex)
	if self.engine_readiness.result != nil {
		return false
	}
	append(
		&self.deferred_responses,
		Glyph_Store_Deferred_Response {
			font_data_clone(data, self.allocator),
			font_stack_clone(font_stack, self.allocator),
			range,
			id,
		},
	)
	self.engine_readiness.waiting = true
	return true
}

// The loaded shaper of the face `font`, shared across font stacks; nil where it
// isn't loaded. A new strong reference; release it with
// `font_face_shaper_release`.
@(private = "file", require_results)
glyph_store_shaper :: proc(self: ^Glyph_Store, font: Glyph_Font) -> ^Font_Face_Shaper {
	shaper, loaded := mln_style.sorted_map_get(&self.shapers, font)
	return font_face_shaper_retain(shaper^) if loaded else nil
}

// Loads the font face `data`, unless it is loaded, isn't a font the engine
// reads, or the engine failed to get ready. Takes ownership of `data` on every
// path.
@(private = "file")
glyph_store_load_shaper :: proc(self: ^Glyph_Store, font: Glyph_Font, data: Font_Data) {
	data := data
	if mln_style.sorted_map_contains_key(&self.shapers, font) || !glyph_store_engine_is_ready(self) {
		font_data_destroy(&data)
		return
	}
	options := glyph_store_load_options(self, font, context.temp_allocator)
	if shaper := font_face_engine_load_with_options(self.engine, font, data, &options, self.allocator); shaper != nil {
		mln_style.sorted_map_insert(&self.shapers, font, shaper)
	}
}

// The style's or app's face of `font`, else the device's. Borrowed until the
// store's faces change; nil where there is none.
@(private = "file", require_results)
glyph_store_face :: proc(self: ^Glyph_Store, font: Glyph_Font) -> ^Font_Face {
	if font == Glyph_Font_Font_PBF {
		return nil
	}
	if self.font_faces != nil {
		if face := find_face(self.font_faces.font_faces[:], font); face != nil {
			return face
		}
	}
	return find_face(self.device_faces[:], font)
}

// The face of `font` in `faces`, or nil.
@(private = "file", require_results)
find_face :: proc(faces: []Font_Face, font: Glyph_Font) -> ^Font_Face {
	for &face in faces {
		if face.font == font {
			return &face
		}
	}
	return nil
}

// A cluster of a shaped text, and whether a glyph of it is `.notdef`.
@(private = "file")
Cluster_Slice :: struct {
	range:   support.Range(int),
	missing: bool,
}

// The clusters of `text` by those of its glyphs `shaped`, in order. A cluster
// that starts with a combining mark or a variation selector is one with the
// cluster before it, so that a base and its marks always fall back together. In
// temp memory.
@(private = "file", require_results)
cluster_slices :: proc(text: []rune, shaped: ^Shaped_Text) -> []Cluster_Slice {
	if len(text) == 0 {
		return nil
	}
	// Whether a cluster starts at each character, and lacks a glyph.
	Start :: struct {
		starts:  bool,
		missing: bool,
	}
	starts := make([]Start, len(text), context.temp_allocator)
	starts[0].starts = true
	for glyph in shaped.glyphs {
		start := &starts[min(int(glyph.cluster), len(text) - 1)]
		start.starts = true
		start.missing ||= glyph.id.code == 0
	}
	slices := make([dynamic]Cluster_Slice, 0, len(text), context.temp_allocator)
	for start, i in starts {
		extends := mln_style.extends_previous(text[i]) || mln_style.is_variation_selector(text[i])
		if start.starts && (i == 0 || !extends) {
			append(&slices, Cluster_Slice{range = {i, i + 1}, missing = start.missing})
		} else {
			last := &slices[len(slices) - 1]
			last.range.end = i + 1
			last.missing ||= start.missing
		}
	}
	return slices[:]
}

// `text`'s clusters, which one font draws: each character with the marks
// and joiners after it (`mln_style.extends_previous`).
@(private = "file", require_results)
clusters :: proc(text: []rune) -> Clusters_Iter {
	return {text = text}
}

// `clusters`' iterator: the text not visited yet.
@(private = "file")
Clusters_Iter :: struct {
	text: []rune, // Borrowed: valid while the text is.
}

// The next cluster. Borrowed: valid while the text is.
@(private = "file")
clusters_next :: proc(it: ^Clusters_Iter) -> (cluster: []rune, ok: bool) {
	if len(it.text) == 0 {
		return nil, false
	}
	end := 1
	for end < len(it.text) && mln_style.extends_previous(it.text[end]) {
		end += 1
	}
	cluster = it.text[:end]
	it.text = it.text[end:]
	return cluster, true
}

// What `response`, which isn't a not-modified one, brought: `ok` is false when
// it had no content. Takes ownership of `response`. The data is from
// `allocator`; free it with `font_data_destroy`.
@(private = "file", require_results)
font_data :: proc(
	response: Response,
	allocator := context.allocator,
) -> (
	data: Font_Data,
	ok: bool,
	err: mln_style.Error,
) {
	response := response
	defer response_destroy(&response)
	switch &body in response.body {
	case Resource_Error:
		return {}, false, mln_style.error_failed(body.message)
	case Response_Body_Data:
		bytes_ := Data(body)
		response.body = Response_Body_No_Content{} // The font data has the bytes.
		return font_data_from_shared_bytes(bytes_, allocator), true, nil
	case Response_Body_No_Content, Response_Body_Absent_Tile, Response_Body_Not_Modified:
	}
	return {}, false, nil
}

// The glyphs of `range`'s glyph PBF `data`, interned in `cache`. The bitmaps are
// from `allocator`, which must live as long as the cache's glyphs, whatever
// thread frees them; free the result with `glyph_result_destroy`.
@(private = "file", require_results)
parse_glyphs :: proc(
	range: Glyph_Range,
	data: ^Font_Data,
	cache: ^Glyph_Cache,
	allocator := context.allocator,
) -> Glyph_Result {
	glyphs, err := parse_glyph_pbf(range, font_data_as_bytes(data), allocator)
	if err != nil {
		text := strings.builder_make(context.temp_allocator)
		buffa.decode_error_format(&text, err)
		return {
			err = mln_style.error_clone(mln_style.error_failed(strings.to_string(text)), support.process_allocator()),
		}
	}
	return {value = Glyph_Data(glyph_cache_intern_range(cache, glyphs))}
}

// Whether `glyph_id` is a glyph a layout draws: a font face's glyph 0 only
// marks its font file as a dependency.
@(private = "file", require_results)
drawn :: proc(glyph_id: Glyph_ID) -> bool {
	return glyph_id.code != 0 || glyph_id.font == Glyph_Font_Font_PBF
}

// What a source of a PBF glyph has of it. Free it with `source_destroy`.
@(private = "file")
Source :: union #no_nil {
	Source_Has,
	Source_Lacks,
	Source_Rasterize,
	// The range it waits for.
	Glyph_Range,
	Source_Waits,
}

// The glyph, now in the store: `failed` holds the ranges of the
// sources before it that failed during the wait.
@(private = "file")
Source_Has :: struct {
	failed: [dynamic]Glyph_Range, // Owned.
}

// Not the glyph: `failed` holds the ranges that would have had it
// and failed during the wait.
@(private = "file")
Source_Lacks :: struct {
	failed: [dynamic]Glyph_Range, // Owned.
}

// Deferred to the local glyph rasterizer once no requests are pending.
@(private = "file")
Source_Rasterize :: struct {
	failed:          [dynamic]Glyph_Range, // Owned.
	fallback_to_pbf: bool,
}

// Its device font is being chosen.
@(private = "file")
Source_Waits :: struct {}

@(private = "file")
source_destroy :: proc(self: ^Source) {
	switch source in self {
	case Source_Has:
		delete(source.failed)
	case Source_Lacks:
		delete(source.failed)
	case Source_Rasterize:
		delete(source.failed)
	case Glyph_Range, Source_Waits:
	}
	self^ = {}
}
