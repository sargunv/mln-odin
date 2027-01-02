#+test
#+private file
package mln_engine

import "base:runtime"
import "core:container/queue"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// The fixture drives a glyph store as the tile store's update does: it keeps
// the waits of its tiles, takes in what arrives in its inbox, and asks the
// store again whenever the store wakes it.

// A glyph PBF of range 0–255, with 'a', 'å', ' ', 'E' and others.
GLYPHS :: "test/fixtures/resources/glyphs.pbf"
// A glyph PBF of range 0–255 with 'E' and without 'A'.
FAKE_GLYPHS :: "test/fixtures/resources/fake_glyphs-0-255.pbf"
// A glyph PBF of the range of '々' and 'テ'.
CJK_GLYPHS :: "test/fixtures/resources/glyphs-12244-12543.pbf"

// The local fonts' glyph, whatever glyph they are asked for: a 24×24
// square of coverage on a 30×30 raster. Returns memory from `allocator`; free it
// with `glyph_destroy`.
stub_glyph :: proc(glyph_id: Glyph_ID, allocator := context.allocator) -> Glyph {
	coverage: [30 * 30]u8
	for &pixel, i in coverage {
		x, y := i % 30, i / 30
		pixel = 255 if 3 <= x && x < 27 && 3 <= y && y < 27 else 0
	}
	bitmap, err := mln_style.bitmap_image_from_slice(mln_style.Exclusive, {30, 30}, coverage[:], allocator)
	fmt.assertf(err == .None, "the coverage fills the bitmap: %v", err)
	return {
		id = glyph_id,
		metrics = Glyph_Metrics{width = 24, height = 24, left = 0.0, top = -8.0, advance = 24, texture_scale = 1.0},
		bitmap = bitmap,
	}
}

stub_metrics :: proc(glyph_id: Glyph_ID) -> Glyph_Metrics {
	return stub_glyph(glyph_id, context.temp_allocator).metrics
}

// Local fonts with the glyphs of CJK characters
// (`mln_style.allows_fixed_width_glyph_generation`).
Cjk_Rasterizer :: struct {
	using arc:              support.Arc,
	local_glyph_rasterizer: Local_Glyph_Rasterizer,
}

@(rodata)
cjk_rasterizer_vtable := Local_Glyph_Rasterizer_VTable {
	rasterize_glyph = cjk_rasterizer_rasterize_glyph,
}

cjk_rasterizer_create :: proc() -> ^Local_Glyph_Rasterizer {
	self := support.arc_create(Cjk_Rasterizer{})
	self.local_glyph_rasterizer = {&self.arc, &cjk_rasterizer_vtable}
	return &self.local_glyph_rasterizer
}

cjk_rasterizer_rasterize_glyph :: proc(
	_: ^Local_Glyph_Rasterizer,
	_: ^Font_Stack,
	glyph_id: Glyph_ID,
	_: Maybe(string),
	allocator: runtime.Allocator,
) -> Maybe(Glyph) {
	c_, ok := glyph_id_char(glyph_id)
	if ok && mln_style.allows_fixed_width_glyph_generation(c_) {
		return stub_glyph(glyph_id, allocator)
	}
	return nil
}

// Local fonts with one glyph, katakana テ.
Katakana_Rasterizer :: struct {
	using arc:              support.Arc,
	local_glyph_rasterizer: Local_Glyph_Rasterizer,
}

@(rodata)
katakana_rasterizer_vtable := Local_Glyph_Rasterizer_VTable {
	rasterize_glyph = katakana_rasterizer_rasterize_glyph,
}

katakana_rasterizer_create :: proc() -> ^Local_Glyph_Rasterizer {
	self := support.arc_create(Katakana_Rasterizer{})
	self.local_glyph_rasterizer = {&self.arc, &katakana_rasterizer_vtable}
	return &self.local_glyph_rasterizer
}

katakana_rasterizer_rasterize_glyph :: proc(
	_: ^Local_Glyph_Rasterizer,
	_: ^Font_Stack,
	glyph_id: Glyph_ID,
	_: Maybe(string),
	allocator: runtime.Allocator,
) -> Maybe(Glyph) {
	if glyph_id.code == u16('テ') {
		return stub_glyph(glyph_id, allocator)
	}
	return nil
}

// Local fonts with every glyph, with an advance of `advance`, drawn at
// twice the resolution if `double_resolution`.
Every_Rasterizer :: struct {
	using arc:              support.Arc,
	local_glyph_rasterizer: Local_Glyph_Rasterizer,
	advance:                u32,
	double_resolution:      bool,
}

@(rodata)
every_rasterizer_vtable := Local_Glyph_Rasterizer_VTable {
	rasterize_glyph = every_rasterizer_rasterize_glyph,
}

every_rasterizer_create :: proc(advance: u32, double_resolution: bool) -> ^Local_Glyph_Rasterizer {
	self := support.arc_create(Every_Rasterizer{advance = advance, double_resolution = double_resolution})
	self.local_glyph_rasterizer = {&self.arc, &every_rasterizer_vtable}
	return &self.local_glyph_rasterizer
}

every_rasterizer_rasterize_glyph :: proc(
	rasterizer: ^Local_Glyph_Rasterizer,
	_: ^Font_Stack,
	glyph_id: Glyph_ID,
	_: Maybe(string),
	allocator: runtime.Allocator,
) -> Maybe(Glyph) {
	self := container_of(rasterizer, Every_Rasterizer, "local_glyph_rasterizer")
	glyph := stub_glyph(glyph_id, allocator)
	glyph.metrics.advance = self.advance
	glyph.metrics.texture_scale = 2.0 if self.double_resolution else 1.0
	return glyph
}

// Local fonts that draw every glyph as the stub's. One strong reference.
every_glyph :: proc() -> ^Local_Glyph_Rasterizer {
	return every_rasterizer_create(24, false)
}

// Local fonts that draw every glyph wider than any other source's, so that
// a test tells their glyphs apart. One strong reference.
wide_glyphs :: proc() -> ^Local_Glyph_Rasterizer {
	return every_rasterizer_create(99, false)
}

// Local glyphs from `rasterizer`, CJK first, without device fonts, as in
// the browser. Takes ownership of `rasterizer`, a strong reference.
local :: proc(rasterizer: ^Local_Glyph_Rasterizer) -> Local_Glyphs {
	return {ideographs = true, chooser = nil, rasterizer = rasterizer}
}

// The device's fonts as faces whose files hold their names: `fonts` names
// the font of each character, if one draws it, and a cluster takes its first
// character's unless `clusters` names one for the whole cluster. Records the
// first character of each cluster it is asked about, and the thread that
// asked.
Device_Fonts :: struct {
	using arc:    support.Arc,
	font_chooser: Font_Chooser,
	fonts:        proc(c_: rune) -> (font: string, ok: bool),
	clusters:     proc(cluster: []rune) -> (font: string, ok: bool),
	weight:       u16,
	italic:       bool,
	asked_mutex:  sync.Mutex,
	asked:        [dynamic]Device_Fonts_Asked, // guarded by asked_mutex. Owned.
}

Device_Fonts_Asked :: struct {
	char:      rune,
	thread_id: int,
}

@(rodata)
device_fonts_vtable := Font_Chooser_VTable {
	choose = device_fonts_choose,
}

// One strong reference: release it with `support.arc_release`.
device_fonts_create :: proc(fonts: proc(c_: rune) -> (font: string, ok: bool)) -> ^Device_Fonts {
	self := support.arc_create(Device_Fonts {
			fonts = fonts,
			clusters = proc(_: []rune) -> (font: string, ok: bool) {return},
			weight = 400,
			italic = false,
			asked = make([dynamic]Device_Fonts_Asked),
		}, device_fonts_destroy)
	self.font_chooser = {&self.arc, &device_fonts_vtable}
	return self
}

device_fonts_destroy :: proc(self: ^Device_Fonts) {
	delete(self.asked)
}

// The characters asked about, in order, in temp memory.
device_fonts_asked :: proc(self: ^Device_Fonts) -> []rune {
	sync.mutex_guard(&self.asked_mutex)
	characters := make([dynamic]rune, context.temp_allocator)
	for asked in self.asked {
		append(&characters, asked.char)
	}
	return characters[:]
}

device_fonts_choose :: proc(
	chooser: ^Font_Chooser,
	_: ^Font_Stack,
	cluster: []rune,
	allocator: runtime.Allocator,
) -> (
	face: Font_Face,
	ok: bool,
) {
	self := container_of(chooser, Device_Fonts, "font_chooser")
	if sync.mutex_guard(&self.asked_mutex) {
		append(&self.asked, Device_Fonts_Asked{cluster[0], sync.current_thread_id()})
	}
	font, found := self.clusters(cluster)
	if !found {
		font, found = self.fonts(cluster[0])
	}
	if !found {
		return
	}
	return font_face_device(font, self.weight, self.italic, file_of(font, allocator), allocator), true
}

// Local glyphs from `fonts`, CJK first.
device :: proc(fonts: ^Device_Fonts) -> Local_Glyphs {
	return {ideographs = true, chooser = font_chooser_retain(&fonts.font_chooser), rasterizer = nil}
}

// A glyph store, the waits it hasn't answered, and what it reported and
// answered.
Store :: struct {
	using arc:   support.Arc,
	glyphs:      Glyph_Store, // Owned.
	// Where the responses arrive.
	inbox:       Inbox, // Owned.
	// Where it requests from: nil once a test takes it away.
	file_source: ^File_Source, // Strong.
	waits:       [dynamic]Store_Wait, // Owned.
	events:      [dynamic]Renderer_Event, // Owned.
	answers:     queue.Queue(Resolved_Glyphs), // Owned.
}

Store_Wait :: struct {
	dependencies: Glyph_Dependencies, // Owned.
	wait:         Glyph_Wait, // Owned.
}

store_wait_destroy :: proc(self: ^Store_Wait) {
	glyph_dependencies_destroy(&self.dependencies)
	glyph_wait_destroy(&self.wait)
}

store_destroy :: proc(self: ^Store) {
	glyph_store_destroy(&self.glyphs)
	inbox_destroy(&self.inbox)
	file_source_release(self.file_source)
	support.destroy_list(&self.waits, store_wait_destroy)
	support.destroy_list(&self.events, renderer_event_destroy)
	for queue.len(self.answers) > 0 {
		answer := queue.pop_front(&self.answers)
		resolved_glyphs_destroy(&answer)
	}
	queue.destroy(&self.answers)
}

// Keeps what the store reported since the last call.
store_report :: proc(self: ^Store) {
	events := take_all(&self.glyphs.events)
	defer delete(events)
	append(&self.events, ..events[:])
}

// Takes in the responses and device fonts that arrived.
store_take_responses :: proc(self: ^Store) {
	for {
		event := inbox_next(&self.inbox) or_break
		defer tile_event_destroy(&event)
		#partial switch &e in event {
		case Tile_Event_Glyphs:
			result := e.result
			e.result = {}
			glyph_store_take_response(&self.glyphs, &e.font_stack, e.range, e.id, result)
		case Tile_Event_Device_Fonts:
			faces := e.faces
			e.faces = nil
			glyph_store_take_device_fonts(&self.glyphs, &e.font_stack, faces)
		case:
		}
	}
	store_report(self)
}

// Answers the waits the store can answer now.
store_answer :: proc(self: ^Store) {
	waits := self.waits
	self.waits = make([dynamic]Store_Wait)
	defer delete(waits)
	file_source := file_source_retain(self.file_source)
	defer file_source_release(file_source)
	for wait in waits {
		wait := wait
		resolved, ok := glyph_store_resolve(
			&self.glyphs,
			&wait.dependencies,
			&wait.wait,
			file_source,
			&self.inbox.sender,
			.Text,
		)
		if ok {
			queue.push_back(&self.answers, resolved)
			store_wait_destroy(&wait)
		} else {
			append(&self.waits, wait)
		}
	}
	store_report(self)
}

Fixture :: struct {
	// Runs the store's wakes and the asynchronous file source's responses.
	run_loop:    Queue(support.Weak(Store)), // Owned.
	file_source: ^Stub_File_Source, // Strong.
	store:       ^Store, // Strong.
}

// A fixture with its own glyph cache and the engine of a renderer that wasn't
// given one. Takes ownership of `local_glyphs`. Free it with `fixture_destroy`.
fixture_make :: proc(local_glyphs: Local_Glyphs, response_type: Response_Type) -> Fixture {
	return fixture_with_all(local_glyphs, response_type, new_glyph_cache(), default_engine())
}

// One strong reference to an empty cache.
new_glyph_cache :: proc() -> ^Glyph_Cache {
	return support.arc_create(glyph_cache_default(), glyph_cache_destroy)
}

// What a fixture's `wake` captures.
Wake_Env :: struct {
	// The wakes before the task runs share it.
	woken: ^Woken, // Strong.
	queue: Weak_Queue(support.Weak(Store)), // Owned.
}

// Whether the fixture's run loop is to wake.
Woken :: struct {
	using arc: support.Arc,
	woken:     bool, // atomic
}

fixture_wake :: proc(env: rawptr) {
	self := (^Wake_Env)(env)
	if sync.atomic_exchange_explicit(&self.woken.woken, true, .Seq_Cst) {
		return
	}
	run_loop, ok := weak_queue_upgrade(&self.queue)
	if !ok {
		return
	}
	defer queue_destroy(&run_loop)
	queue_post(
		&run_loop,
		support.task_make(support.arc_clone(self.woken), proc(woken: ^^Woken, store: ^support.Weak(Store)) {
				sync.atomic_store_explicit(&woken^.woken, false, .Seq_Cst)
				if store_ := support.weak_upgrade(store^); store_ != nil {
					defer support.arc_release(store_)
					store_take_responses(store_)
					glyph_store_update(&store_.glyphs)
					store_report(store_)
					store_answer(store_)
				}
			}, proc(woken: ^^Woken) {support.arc_release(woken^)}),
	)
}

// Takes ownership of `local_glyphs` and strong references to `glyph_cache` and
// `engine`. Free it with `fixture_destroy`.
fixture_with_all :: proc(
	local_glyphs: Local_Glyphs,
	response_type: Response_Type,
	glyph_cache: ^Glyph_Cache,
	engine: ^Font_Face_Engine,
) -> Fixture {
	run_loop := queue_make(support.Weak(Store))
	file_source := stub_file_source_on_queue(&run_loop, response_type)
	wake := support.arc_closure_create(
		Wake_Env{support.arc_create(Woken{}), queue_downgrade(&run_loop)},
		fixture_wake,
		proc(self: ^Wake_Env) {
			support.arc_release(self.woken)
			weak_queue_destroy(&self.queue)
		},
	)
	threads := pool_make(4)
	defer pool_destroy(&threads)
	glyphs := glyph_store_make(local_glyphs, glyph_cache, task_group_make(&threads), engine, support.arc_clone(wake))
	source := file_source_retain(&file_source.file_source)
	store := support.arc_create(
		Store {
			glyphs = glyphs,
			inbox = inbox_make(wake),
			file_source = source,
			waits = make([dynamic]Store_Wait),
			events = make([dynamic]Renderer_Event),
		},
		store_destroy,
	)
	queue.init(&store.answers)
	return {run_loop, file_source, store}
}

fixture_destroy :: proc(self: ^Fixture) {
	queue_destroy(&self.run_loop)
	support.arc_release(self.file_source)
	support.arc_release(self.store)
	self^ = {}
}

fixture_glyphs :: proc(self: ^Fixture) -> ^Glyph_Store {
	return &self.store.glyphs
}

// Answers a request, or doesn't yet.
Respond :: support.Closure(proc(env: rawptr, resource: ^Resource) -> Maybe(Response))

// Serves every glyph request with `responder`, which it takes ownership of.
fixture_respond :: proc(self: ^Fixture, responder: Respond) {
	stub_file_source_set_response(self.file_source, .Glyphs, responder)
}

// A tile's wait for `dependencies_`, answered at once if the store can. Takes
// ownership of `dependencies_`.
fixture_request :: proc(self: ^Fixture, dependencies_: Glyph_Dependencies) {
	append(&self.store.waits, Store_Wait{dependencies_, glyph_wait_default()})
	store_answer(self.store)
}

// Runs one task of the test's queue, if one is there.
fixture_turn :: proc(self: ^Fixture) {
	store := support.arc_downgrade(self.store)
	defer support.weak_release(&store)
	queue_run_once(&self.run_loop, &store)
}

// Runs the test's queue until `done`, as answers arrive from the pool.
fixture_run_until :: proc(self: ^Fixture, done: proc(self: ^Fixture) -> bool) {
	store := support.arc_downgrade(self.store)
	defer support.weak_release(&store)
	for !done(self) {
		if !queue_run_once(&self.run_loop, &store) {
			queue_park(&self.run_loop)
		}
	}
}

fixture_has_answer :: proc(self: ^Fixture) -> bool {
	return queue.len(self.store.answers) > 0
}

// The oldest answer not taken yet, once there is one. The caller owns it.
fixture_next_answer :: proc(self: ^Fixture) -> Resolved_Glyphs {
	fixture_run_until(self, fixture_has_answer)
	return queue.pop_front(&self.store.answers)
}

// Requests `dependencies_`, which it takes ownership of, and runs until the
// oldest wait is answered: its answer, which the caller owns.
fixture_answered :: proc(self: ^Fixture, dependencies_: Glyph_Dependencies) -> Resolved_Glyphs {
	fixture_request(self, dependencies_)
	return fixture_next_answer(self)
}

// Loads `c_` of the font stack `font_stack`, a font's name, from the `GLYPHS`
// fixture: the store's glyph, a strong reference.
fixture_load :: proc(self: ^Fixture, font_stack: string, c_: rune) -> ^Glyph {
	fixture_respond(self, serve(GLYPHS))
	glyph_store_set_url(fixture_glyphs(self), GLYPHS)
	dependencies_ := glyph_dependencies_default()
	add_glyphs(&dependencies_, stack_of(font_stack), gid(c_))
	answer := fixture_answered(self, dependencies_)
	defer resolved_glyphs_destroy(&answer)
	found, ok := mln_style.sorted_map_index(glyphs_of_stack(&answer, font_stack), gid(c_))
	fmt.assertf(ok && found^ != nil, "fixture glyph")
	return support.arc_clone(found^)
}

Fixture_Glyph_Events_Result :: struct {
	name:       string,
	font_stack: Font_Stack, // Borrowed: valid until the store's events change.
	range:      Glyph_Range,
}

// The glyph events the store reported, in order, with their font
// stacks and ranges. The list is in temp memory.
fixture_glyph_events :: proc(self: ^Fixture) -> []Fixture_Glyph_Events_Result {
	found := make([dynamic]Fixture_Glyph_Events_Result, context.temp_allocator)
	for &event in self.store.events {
		#partial switch &e in event {
		case Renderer_Event_Glyphs_Requested:
			append(&found, Fixture_Glyph_Events_Result{"requested", e.font_stack, e.range})
		case Renderer_Event_Glyphs_Loaded:
			append(&found, Fixture_Glyph_Events_Result{"loaded", e.font_stack, e.range})
		case Renderer_Event_Glyphs_Error:
			append(&found, Fixture_Glyph_Events_Result{"error", e.font_stack, e.range})
		case:
		}
	}
	return found[:]
}

// The font stacks and ranges of the glyph events named `name`: a list in temp
// memory that borrows the font stacks.
fixture_ranges :: proc(self: ^Fixture, name: string) -> []Glyph_Ranges_Range {
	found := make([dynamic]Glyph_Ranges_Range, context.temp_allocator)
	for event in fixture_glyph_events(self) {
		if event.name == name {
			append(&found, Glyph_Ranges_Range{event.font_stack, event.range})
		}
	}
	return found[:]
}

fixture_requests :: proc(self: ^Fixture) -> int {
	return len(fixture_ranges(self, "requested"))
}

// The messages of the store's glyph errors, in temp memory.
fixture_errors :: proc(self: ^Fixture) -> []string {
	found := make([dynamic]string, context.temp_allocator)
	for &event in self.store.events {
		if e, ok := &event.(Renderer_Event_Glyphs_Error); ok {
			b := strings.builder_make(context.temp_allocator)
			mln_style.error_format(&b, e.error)
			append(&found, strings.to_string(b))
		}
	}
	return found[:]
}

// The font stack of `name`. Returns memory from `allocator`; free it with
// `font_stack_destroy`.
stack_of :: proc(name: string, allocator := context.allocator) -> Font_Stack {
	font_stack := make(Font_Stack, allocator)
	append(&font_stack, strings.clone(name, allocator))
	return font_stack
}

test_stack :: proc(allocator := context.allocator) -> Font_Stack {
	return stack_of("Test Stack", allocator)
}

gid :: proc(c_: rune) -> Glyph_ID {
	glyph_id, ok := glyph_id_from_char(c_)
	fmt.assertf(ok, "%v is a character of the BMP", c_)
	return glyph_id
}

// Puts `ids` of `font_stack`, which it takes ownership of, into
// `dependencies_.glyphs`.
add_glyphs :: proc(dependencies_: ^Glyph_Dependencies, font_stack: Font_Stack, ids: ..Glyph_ID) {
	font_stack := font_stack
	defer font_stack_destroy(&font_stack)
	glyph_dependencies_record_pbf_glyphs(dependencies_, &font_stack, 0, ids)
}

// Puts `texts` for `font`, shaped in `orientation`, of `font_stack` into
// `dependencies_.shapes`. Takes ownership of `font_stack` and `texts`.
add_texts :: proc(
	dependencies_: ^Glyph_Dependencies,
	font_stack: Font_Stack,
	font: Glyph_Font,
	orientation: Text_Orientation,
	texts: Shape_Requests_Texts,
) {
	types := mln_style.entry_or_insert_with(
		mln_style.sorted_map_entry(&dependencies_.shapes, font_stack),
		proc() -> Shape_Requests_Stack {return shape_requests_stack_default()},
	)
	mln_style.sorted_map_insert(types, Shape_Requests_Key{font, orientation, nil}, texts)
}

one_text :: proc(text: []rune) -> Shape_Requests_Texts {
	texts := shape_requests_texts_default()
	mln_style.sorted_map_insert(&texts, slice.clone_to_dynamic(text), {})
	return texts
}

// The caller owns the dependencies.
dependencies :: proc(chars: []rune) -> Glyph_Dependencies {
	dependencies_ := glyph_dependencies_default()
	ids := make([dynamic]Glyph_ID, context.temp_allocator)
	for c_ in chars {
		append(&ids, gid(c_))
	}
	add_glyphs(&dependencies_, test_stack(), ..ids[:])
	return dependencies_
}

// `text`'s characters, in temp memory.
characters_of :: proc(text: string) -> []rune {
	characters := make([dynamic]rune, context.temp_allocator)
	for c_ in text {
		append(&characters, c_)
	}
	return characters[:]
}

// The dependencies of `text`, shaped with the device's fonts. The caller owns
// them.
system_text :: proc(text: string) -> Glyph_Dependencies {
	dependencies_ := glyph_dependencies_default()
	add_texts(&dependencies_, test_stack(), GLYPH_FONT_SYSTEM, .Horizontal, one_text(characters_of(text)))
	return dependencies_
}

// The answer's glyphs of the font stack. Borrowed: valid while `answer` is.
glyphs_of_stack :: proc(answer: ^Resolved_Glyphs, font_stack: string) -> ^Glyphs {
	stack := stack_of(font_stack, context.temp_allocator)
	glyphs, ok := mln_style.sorted_map_index(&answer.glyphs, font_stack_hash(&stack))
	fmt.assertf(ok, "no entry found for key")
	return glyphs
}

// The test stack's glyph `id` in `answer`, which names it; nil for a missing
// one. Borrowed: valid while `answer` is.
glyph_of :: proc(answer: ^Resolved_Glyphs, id: Glyph_ID) -> ^Glyph {
	found, ok := mln_style.sorted_map_get(glyphs_of_stack(answer, "Test Stack"), id)
	fmt.assertf(ok, "the answer names the glyph")
	return found^
}

// The test stack's glyph of `c_` in `answer`, which names it; nil for a missing
// one. Borrowed: valid while `answer` is.
glyph :: proc(answer: ^Resolved_Glyphs, c_: rune) -> ^Glyph {
	return glyph_of(answer, gid(c_))
}

expect_glyph :: proc(answer: ^Resolved_Glyphs, c_: rune, message: string) -> ^Glyph {
	found := glyph(answer, c_)
	fmt.assertf(found != nil, "%s", message)
	return found
}

// The answer's shaped texts of the key. Borrowed: valid while `answer` is.
shaped_texts :: proc(
	answer: ^Resolved_Glyphs,
	font_stack: string,
	font: Glyph_Font,
	orientation: Text_Orientation,
) -> ^Shape_Results_Texts {
	types, stack_ok := mln_style.sorted_map_index(&answer.shaping, stack_of(font_stack, context.temp_allocator))
	fmt.assertf(stack_ok, "no entry found for key")
	texts, font_ok := mln_style.sorted_map_index(types, Shape_Requests_Key{font, orientation, nil})
	fmt.assertf(font_ok, "no entry found for key")
	return texts
}

// The answer's shaping of `text`. Borrowed: valid while `answer` is.
shaped_text :: proc(
	answer: ^Resolved_Glyphs,
	font_stack: string,
	font: Glyph_Font,
	orientation: Text_Orientation,
	text: []rune,
) -> ^Shaped_Text {
	texts := shaped_texts(answer, font_stack, font, orientation)
	found, ok := mln_style.sorted_map_index(texts, slice.clone_to_dynamic(text, context.temp_allocator))
	fmt.assertf(ok, "no entry found for key")
	return found^
}

// The glyphs `text` was shaped as with fonts of `font` in `answer`, in temp
// memory.
shaped :: proc(answer: ^Resolved_Glyphs, font: Glyph_Font, text: []rune) -> []Glyph_ID {
	return ids_of(shaped_text(answer, "Test Stack", font, .Horizontal, text))
}

// The glyphs of `shaped`, in temp memory.
ids_of :: proc(shaped: ^Shaped_Text) -> []Glyph_ID {
	ids := make([dynamic]Glyph_ID, context.temp_allocator)
	for glyph in shaped.glyphs {
		append(&ids, glyph.id)
	}
	return ids[:]
}

// The range of the fixtures' 0–255 glyph PBFs.
pbf_range :: proc() -> Glyph_Range {
	return {first = 0, second = 255, font = Glyph_Font_Font_PBF}
}

// Takes ownership of `bytes_`, a strong reference. The caller owns the response.
data :: proc(bytes_: Data) -> Response {
	return response_ok(bytes_)
}

// The caller owns the response.
failure :: proc(reason: Reason) -> Response {
	return response_error(resource_error_make(reason, "Failed by the test case"))
}

// One strong reference to a copy of `text`.
bytes_of :: proc(text: string) -> Data {
	return mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)text))
}

// A font file that holds `text`. Returns memory from `allocator`; free it with
// `font_data_destroy`.
file_of :: proc(text: string, allocator := context.allocator) -> Font_Data {
	return font_data_from_dynamic(slice.clone_to_dynamic(transmute([]u8)text, allocator), allocator)
}

// The captures of a responder that shares some bytes.
Bytes_Env :: struct {
	bytes: Data, // Strong. nil for none.
}

bytes_env_destroy :: proc(self: ^Bytes_Env) {
	if self.bytes != nil {
		support.arc_release(&self.bytes.arc)
	}
}

// Answers every request with `bytes_`, which it takes ownership of.
answers_with :: proc(bytes_: Data) -> Respond {
	return support.closure_create(Bytes_Env{bytes_}, proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
			return data(support.arc_clone((^Bytes_Env)(env).bytes))
		}, bytes_env_destroy)
}

// Answers every request with the fixture at `path`. The caller owns the closure.
serve :: proc(path: string) -> Respond {
	return answers_with(mln_wire.shared_bytes_create(testdata(path)))
}

// Fails the first request, and answers the others with `bytes_`, which it takes
// ownership of. The caller owns the closure.
fails_first_then :: proc(bytes_: Data) -> Respond {
	Env :: struct {
		loads: u32, // atomic
		bytes: Data, // Strong.
	}
	return support.closure_create(Env{0, bytes_}, proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
		self := (^Env)(env)
		if sync.atomic_add_explicit(&self.loads, 1, .Seq_Cst) == 0 {
			return failure(.Not_Found)
		}
		return data(support.arc_clone(self.bytes))
	}, proc(env: ^Env) {support.arc_release(&env.bytes.arc)})
}

REQUESTS_NOTHING :: Respond {
	call = proc(_: rawptr, resource: ^Resource) -> Maybe(Response) {
		fmt.panicf("requested %s", resource.url)
	},
}

FAILS :: Respond {
	call = proc(_: rawptr, _: ^Resource) -> Maybe(Response) {return failure(.Other)},
}

ITS_URL :: Respond {
	call = proc(_: rawptr, resource: ^Resource) -> Maybe(Response) {return its_url(resource)},
}

// Whether `found` are the test stack's `ranges`, in order.
are_ranges :: proc(found: []Glyph_Ranges_Range, ranges: []Glyph_Range) -> bool {
	stack := test_stack(context.temp_allocator)
	if len(found) != len(ranges) {
		return false
	}
	for &range, i in found {
		if !font_stack_equal(&range.font_stack, &stack) || range.range != ranges[i] {
			return false
		}
	}
	return true
}

// Expects `found` to be the test stack's `ranges`.
expect_ranges :: proc(
	t: ^testing.T,
	found: []Glyph_Ranges_Range,
	ranges: []Glyph_Range,
	message := "",
	loc := #caller_location,
) {
	testing.expectf(t, are_ranges(found, ranges), "%s: %v != %v", message, found, ranges, loc = loc)
}

// Expects the store to report the test stack's `ranges` as recovered.
expect_recovered :: proc(
	t: ^testing.T,
	fixture_: ^Fixture,
	ranges: []Glyph_Range,
	message := "",
	loc := #caller_location,
) {
	recovered := glyph_store_take_recovered(fixture_glyphs(fixture_))
	defer mln_style.sorted_set_destroy(&recovered)
	expect_ranges(t, mln_style.sorted_set_iter(&recovered), ranges, message, loc)
}

// Evicts every font stack.
evict_all :: proc(fixture_: ^Fixture) {
	keep := mln_style.sorted_set_make(Font_Stack, font_stack_destroy, font_stack_cmp)
	defer mln_style.sorted_set_destroy(&keep)
	glyph_store_evict(fixture_glyphs(fixture_), &keep)
}

// Resolves `dependencies` and drops the answer.
answered_and_destroyed :: proc(fixture_: ^Fixture, dependencies_: Glyph_Dependencies) {
	answer := fixture_answered(fixture_, dependencies_)
	resolved_glyphs_destroy(&answer)
}

// A glyph PBF's answer has the glyphs it has and the others missing, and
// the store reports the range loaded, whether the file source answers at
// once or later.
@(test)
text__glyph_store__tests__a_glyph_pbf_answers_with_the_glyphs_it_has :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		pbf:     string,
		present: []rune,
		missing: []rune,
	}
	cases := [?]Case{{GLYPHS, {'a', 'å', ' '}, {}}, {FAKE_GLYPHS, {'E'}, {'A'}}}
	for response_type in ([]Response_Type{.Asynchronous, .Synchronous}) {
		for case_ in cases {
			fixture := fixture_make({}, response_type)
			defer fixture_destroy(&fixture)
			fixture_respond(&fixture, serve(case_.pbf))
			glyph_store_set_url(fixture_glyphs(&fixture), case_.pbf)
			chars := slice.concatenate([][]rune{case_.present, case_.missing}, context.temp_allocator)

			answer := fixture_answered(&fixture, dependencies(chars))
			defer resolved_glyphs_destroy(&answer)

			testing.expectf(
				t,
				mln_style.sorted_map_len(glyphs_of_stack(&answer, "Test Stack")) == len(chars),
				"%s",
				case_.pbf,
			)
			for c_ in case_.present {
				testing.expectf(t, glyph(&answer, c_) != nil, "%s", case_.pbf)
			}
			for c_ in case_.missing {
				testing.expectf(t, glyph(&answer, c_) == nil, "%s", case_.pbf)
			}
			expect_ranges(t, fixture_ranges(&fixture, "loaded"), {pbf_range()}, case_.pbf)
			testing.expectf(t, len(fixture_errors(&fixture)) == 0, "%s", case_.pbf)
		}
	}
}

// A range whose request fails, or whose PBF is corrupt, is reported as an
// error, and its glyphs are answered missing. A failed request's error
// carries the file source's message.
@(test)
text__glyph_store__tests__a_range_that_fails_to_load_answers_its_glyphs_as_missing :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A failed request, or the bytes of a corrupt PBF.
	for corrupt in ([]bool{false, true}) {
		fixture := fixture_make(local(cjk_rasterizer_create()), .Asynchronous)
		defer fixture_destroy(&fixture)
		fixture_respond(&fixture, answers_with(bytes_of("CORRUPTED")) if corrupt else FAILS)
		glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)

		answer := fixture_answered(&fixture, dependencies({'a', 'å'}))
		defer resolved_glyphs_destroy(&answer)

		testing.expect(t, glyph(&answer, 'a') == nil && glyph(&answer, 'å') == nil)
		expect_ranges(t, fixture_ranges(&fixture, "error"), {pbf_range()}, "corrupt" if corrupt else "failed")
		errors := fixture_errors(&fixture)
		if !testing.expectf(t, len(errors) == 1, "corrupt: %v", corrupt) {
			continue
		}
		testing.expectf(t, corrupt || errors[0] == "Failed by the test case", "%v", errors)
	}
}

// A wait answered without the glyphs of a range that failed while it
// waited names the range, so that a still image lays its tile out again. A
// later wait requests the range again, and once it loads, the store reports
// it recovered once, so that the tiles laid out without it lay out again.
@(test)
text__glyph_store__tests__a_failed_range_is_requested_again_by_a_later_wait :: proc(t: ^testing.T) {
	testkit.begin(t)
	for response_type in ([]Response_Type{.Asynchronous, .Synchronous}) {
		fixture := fixture_make(local(cjk_rasterizer_create()), response_type)
		defer fixture_destroy(&fixture)
		fixture_respond(&fixture, fails_first_then(mln_wire.shared_bytes_create(testdata(GLYPHS))))
		glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)

		first := fixture_answered(&fixture, dependencies({'a'}))
		defer resolved_glyphs_destroy(&first)
		testing.expect(t, glyph(&first, 'a') == nil)
		expect_ranges(t, mln_style.sorted_set_iter(&first.failed), {pbf_range()}, "the answer names the range")
		testing.expect_value(t, fixture_requests(&fixture), 1)
		expect_recovered(t, &fixture, {}, "nothing loaded yet")

		second := fixture_answered(&fixture, dependencies({'a'}))
		defer resolved_glyphs_destroy(&second)
		testing.expect(t, glyph(&second, 'a') != nil)
		testing.expect(t, mln_style.sorted_set_is_empty(&second.failed))
		testing.expect_value(t, fixture_requests(&fixture), 2)
		expect_recovered(t, &fixture, {pbf_range()})
		expect_recovered(t, &fixture, {}, "reported once")
	}
}

// A wait for a range that fails while it waits gets the range's glyphs as
// missing however often it asks again: a failure can't leave it waiting.
@(test)
text__glyph_store__tests__a_wait_resolves_a_range_that_failed_during_it_as_missing :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture := fixture_make(local(cjk_rasterizer_create()), .Asynchronous)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, FAILS)
	glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)

	file_source := file_source_retain(fixture.store.file_source)
	defer file_source_release(file_source)
	inbox := inbox_sender_clone(&fixture.store.inbox.sender)
	defer inbox_sender_destroy(&inbox)
	wait := glyph_wait_default()
	defer glyph_wait_destroy(&wait)
	wanted := dependencies({'a'})
	defer glyph_dependencies_destroy(&wanted)
	early, answered := glyph_store_resolve(fixture_glyphs(&fixture), &wanted, &wait, file_source, &inbox, .Text)
	defer resolved_glyphs_destroy(&early)
	testing.expect(t, !answered)
	fixture_turn(&fixture)
	store_take_responses(fixture.store)
	glyph_store_update(fixture_glyphs(&fixture))
	for _ in 0 ..< 2 {
		resolved, ok := glyph_store_resolve(fixture_glyphs(&fixture), &wanted, &wait, file_source, &inbox, .Text)
		defer resolved_glyphs_destroy(&resolved)
		if !testing.expect(t, ok, "answered") {
			return
		}
		testing.expect(t, !mln_style.sorted_set_is_empty(&resolved.failed))
		testing.expect(t, glyph(&resolved, 'a') == nil)
	}
	store_report(fixture.store)
	testing.expect_value(t, fixture_requests(&fixture), 1)
}

@(test)
text__glyph_store__tests__a_failed_range_leaves_the_other_ranges_glyphs_in_the_answer :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture := fixture_make(local(cjk_rasterizer_create()), .Asynchronous)
	defer fixture_destroy(&fixture)
	bytes_ := mln_wire.shared_bytes_create(testdata(GLYPHS))
	fixture_respond(
		&fixture,
		support.closure_create(Bytes_Env{bytes_}, proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
				if resource.url == "glyphs-0-255.pbf" {
					return data(support.arc_clone((^Bytes_Env)(env).bytes))
				}
				return failure(.Not_Found)
			}, bytes_env_destroy),
	)
	glyph_store_set_url(fixture_glyphs(&fixture), "glyphs-{range}.pbf")

	answer := fixture_answered(&fixture, dependencies({'a', 'ở'}))
	defer resolved_glyphs_destroy(&answer)

	testing.expect_value(t, mln_style.sorted_map_len(glyphs_of_stack(&answer, "Test Stack")), 2)
	testing.expect(t, glyph(&answer, 'a') != nil)
	testing.expect(t, glyph(&answer, 'ở') == nil)
}

// Stores that share a glyph cache share the glyphs they parse, across font
// stacks.
@(test)
text__glyph_store__tests__stores_that_share_a_glyph_cache_share_the_glyphs_they_parse :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := new_glyph_cache()
	defer support.arc_release(cache)
	load :: proc(cache: ^Glyph_Cache, font_stack: string) -> ^Glyph {
		engine := default_engine()
		fixture := fixture_with_all(local(cjk_rasterizer_create()), .Asynchronous, support.arc_clone(cache), engine)
		defer fixture_destroy(&fixture)
		return fixture_load(&fixture, font_stack, 'a')
	}

	first := load(cache, "Test Stack")
	defer support.arc_release(first)
	second := load(cache, "Other Stack")
	defer support.arc_release(second)
	testing.expect(t, first == second)
}

@(test)
text__glyph_store__tests__evicting_a_font_stack_releases_its_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	cache := new_glyph_cache()
	defer support.arc_release(cache)
	engine := default_engine()
	fixture := fixture_with_all(local(cjk_rasterizer_create()), .Asynchronous, support.arc_clone(cache), engine)
	defer fixture_destroy(&fixture)
	support.arc_release(fixture_load(&fixture, "Test Stack", 'a'))
	testing.expect(t, glyph_cache_live_glyphs(cache) != 0)

	evict_all(&fixture)

	testing.expect_value(t, glyph_cache_live_glyphs(cache), 0)
}

// A wait whose font stacks are evicted, the one still loading and the one it
// already has, requests them again and is answered with both.
@(test)
text__glyph_store__tests__a_wait_requests_the_font_stacks_evicted_while_it_waits_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture := fixture_make(local(cjk_rasterizer_create()), .Asynchronous)
	defer fixture_destroy(&fixture)
	support.arc_release(fixture_load(&fixture, "Loaded Stack", 'a'))

	wanted := glyph_dependencies_default()
	add_glyphs(&wanted, stack_of("Loaded Stack"), gid('a'))
	add_glyphs(&wanted, test_stack(), gid('a'))
	fixture_request(&fixture, wanted)
	evict_all(&fixture)
	// The renderer's update asks the waiting tiles again after an eviction.
	store_answer(fixture.store)

	answer := fixture_next_answer(&fixture)
	defer resolved_glyphs_destroy(&answer)
	for font_stack in ([]string{"Loaded Stack", "Test Stack"}) {
		found, ok := mln_style.sorted_map_index(glyphs_of_stack(&answer, font_stack), gid('a'))
		testing.expectf(t, ok && found^ != nil, "%s", font_stack)
	}
}

// A response that arrived for a range evicted since is stale: the range
// isn't loaded by it, and a later wait requests it again, from the glyph
// URL the store has then.
@(test)
text__glyph_store__tests__a_response_to_an_evicted_range_is_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	Urls :: struct {
		using arc: support.Arc,
		mutex:     sync.Mutex,
		urls:      [dynamic]string, // guarded by mutex. Owned.
	}
	Env :: struct {
		urls:  ^Urls, // Strong.
		serve: Respond, // Owned.
	}
	fixture := fixture_make(local(cjk_rasterizer_create()), .Synchronous)
	defer fixture_destroy(&fixture)
	urls := support.arc_create(Urls{urls = make([dynamic]string)}, proc(self: ^Urls) {
		for url in self.urls {
			delete(url)
		}
		delete(self.urls)
	})
	defer support.arc_release(urls)
	fixture_respond(
		&fixture,
		support.closure_create(
			Env{support.arc_clone(urls), serve(GLYPHS)},
			proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
				self := (^Env)(env)
				if sync.mutex_guard(&self.urls.mutex) {
					append(&self.urls.urls, strings.clone(resource.url))
				}
				return self.serve.call(self.serve.env, resource)
			},
			proc(self: ^Env) {
				support.arc_release(self.urls)
				support.closure_destroy(&self.serve)
			},
		),
	)

	glyph_store_set_url(fixture_glyphs(&fixture), "old/{fontstack}/{range}.pbf")
	fixture_request(&fixture, dependencies({'a'}))
	evict_all(&fixture)
	store_take_responses(fixture.store)

	glyph_store_set_url(fixture_glyphs(&fixture), "new/{fontstack}/{range}.pbf")
	fixture_request(&fixture, dependencies({'a'}))
	sync.mutex_guard(&urls.mutex)
	if !testing.expectf(t, len(urls.urls) == 2, "requested again: %v", urls.urls) {
		return
	}
	testing.expect(t, strings.has_prefix(urls.urls[1], "new/"))
}

// The glyphs local fonts draw, CJK ideographs and symbols, need no request,
// and are stored with the local font's metrics as SDFs of the radius a
// PBF's glyphs have, twice that for a glyph drawn at twice the resolution.
@(test)
text__glyph_store__tests__local_cjk_glyphs_are_drawn_as_sdfs_without_a_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	Case :: struct {
		double_resolution: bool,
		radius:            f64,
	}
	for case_ in ([]Case{{false, 8.0}, {true, 16.0}}) {
		rasterizer := every_rasterizer_create(24, case_.double_resolution)
		stack := test_stack(context.temp_allocator)
		raster, drew := local_glyph_rasterizer_rasterize_glyph(rasterizer, &stack, gid('中'), nil).?
		defer glyph_destroy(&raster)
		testing.expect(t, drew)
		fixture := fixture_make(local(rasterizer), .Asynchronous)
		defer fixture_destroy(&fixture)
		fixture_respond(&fixture, REQUESTS_NOTHING)
		glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)

		answer := fixture_answered(&fixture, dependencies({'中', '〒', '！'}))
		defer resolved_glyphs_destroy(&answer)

		testing.expect_value(t, fixture_requests(&fixture), 0)
		testing.expect(t, glyph(&answer, '〒') != nil && glyph(&answer, '！') != nil)
		found := expect_glyph(&answer, '中', "the local glyph")
		testing.expect_value(t, found.id, gid('中'))
		testing.expect_value(t, found.metrics, raster.metrics)
		sdf := transform_raster_to_sdf(&raster.bitmap.(mln_style.Alpha_Image), case_.radius, 0.25)
		defer mln_style.bitmap_image_destroy(&sdf)
		testing.expectf(
			t,
			mln_style.bitmap_image_equal(&found.bitmap.(mln_style.Alpha_Image), &sdf),
			"radius %v",
			case_.radius,
		)
	}
}

// A glyph the local fonts draw comes from them though a loaded PBF range
// has it.
@(test)
text__glyph_store__tests__a_local_glyph_is_drawn_locally_though_a_loaded_range_has_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture := fixture_make(local(katakana_rasterizer_create()), .Asynchronous)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, serve(CJK_GLYPHS))
	glyph_store_set_url(fixture_glyphs(&fixture), CJK_GLYPHS)

	// '々' (U+3005) isn't the local fonts', so it loads its range.
	first := fixture_answered(&fixture, dependencies({'々'}))
	defer resolved_glyphs_destroy(&first)
	testing.expect(t, glyph(&first, '々') != nil)

	// 'テ' (U+30C6), of the same range, is.
	second := fixture_answered(&fixture, dependencies({'テ'}))
	defer resolved_glyphs_destroy(&second)
	found := expect_glyph(&second, 'テ', "the local glyph")
	testing.expect_value(t, found.metrics, stub_metrics(gid('テ')))
	testing.expect_value(t, fixture_requests(&fixture), 1)
}

// What a font-face engine calls once it is ready, with nil or why it isn't.
Ready :: support.Task(Maybe(string))

// A font-face engine that is ready once the test calls back the `Ready`s it
// holds, as the browser's is once it loads its shaper's module.
Deferred_Engine :: struct {
	using arc:        support.Arc,
	font_face_engine: Font_Face_Engine,
	ready_mutex:      sync.Mutex,
	ready:            [dynamic]Ready, // guarded by ready_mutex. Owned.
	prepares:         int, // atomic
	loads:            int, // atomic
}

@(rodata)
deferred_engine_vtable := Font_Face_Engine_VTable {
	prepare = deferred_engine_prepare,
	load    = deferred_engine_load,
}

deferred_engine_create :: proc() -> ^Deferred_Engine {
	self := support.arc_create(Deferred_Engine{ready = make([dynamic]Ready)}, deferred_engine_destroy)
	self.font_face_engine = {&self.arc, &deferred_engine_vtable}
	return self
}

deferred_engine_destroy :: proc(self: ^Deferred_Engine) {
	for &ready in self.ready {
		support.task_discard(&ready)
	}
	delete(self.ready)
}

// Calls back what waits with `result`, nil for `Ok(())`.
deferred_engine_report :: proc(self: ^Deferred_Engine, result: Maybe(string)) {
	readies: [dynamic]Ready
	if sync.mutex_guard(&self.ready_mutex) {
		readies = self.ready
		self.ready = make([dynamic]Ready)
	}
	defer delete(readies)
	for &ready in readies {
		support.task_run(&ready, result)
	}
}

deferred_engine_loads :: proc(self: ^Deferred_Engine) -> int {
	return sync.atomic_load_explicit(&self.loads, .Seq_Cst)
}

deferred_engine_prepare :: proc(engine: ^Font_Face_Engine, ready: Ready) {
	self := container_of(engine, Deferred_Engine, "font_face_engine")
	sync.atomic_add_explicit(&self.prepares, 1, .Seq_Cst)
	sync.mutex_guard(&self.ready_mutex)
	append(&self.ready, ready)
}

deferred_engine_load :: proc(
	engine: ^Font_Face_Engine,
	font: Glyph_Font,
	data_: Font_Data,
	_: u16,
	_: bool,
	allocator: runtime.Allocator,
) -> ^Font_Face_Shaper {
	self := container_of(engine, Deferred_Engine, "font_face_engine")
	data_ := data_
	defer font_data_destroy(&data_)
	sync.atomic_add_explicit(&self.loads, 1, .Seq_Cst)
	if string(font_data_as_bytes(&data_)) != "font" {
		return nil
	}
	return letter_shaper_create(font, false, allocator)
}

// A font face id allocated from the process-wide table so it never collides
// with `font_face_device` ids when tests share a process.
font_face :: proc() -> Glyph_Font {
	return face_type("test://glyph-store-test-face.ttf", "", {})
}

// The text the font-face tests shape.
@(rodata)
face_text := [2]rune{'\u0005', '\u0006'}

// A face with `file` in it, unless that is nil. Takes ownership of `file`. The
// caller owns the face.
face_of :: proc(
	font: Glyph_Font,
	name: string,
	url: string,
	ranges: []mln_style.Font_Face_Range,
	file: Maybe(Font_Data) = nil,
) -> Font_Face {
	face := font_face_make(name, url, slice.clone_to_dynamic(ranges))
	face.font = font
	if held, holds := file.?; holds {
		face = font_face_with_data(face, held)
	}
	return face
}

// Makes `face` the style's only one. Takes ownership of `face`.
set_face :: proc(fixture_: ^Fixture, face: Font_Face) {
	faces := slice.clone_to_dynamic([]Font_Face{face})
	glyph_store_set_font_faces(fixture_glyphs(fixture_), shared_font_faces_create(faces))
}

// A store on `engine` with one font face of the test stack, and a
// synchronous file source that answers its file with "font". The caller owns the
// fixture, which takes a reference to `engine` of its own.
font_face_fixture :: proc(engine: ^Deferred_Engine) -> Fixture {
	fixture_ := fixture_with_all(
		local(cjk_rasterizer_create()),
		.Synchronous,
		new_glyph_cache(),
		font_face_engine_retain(&engine.font_face_engine),
	)
	fixture_respond(
		&fixture_,
		support.closure_create(Bytes_Env{bytes_of("font")}, proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
				fmt.assertf(resource.url == "test://face.ttf", "%s != test://face.ttf", resource.url)
				return data(support.arc_clone((^Bytes_Env)(env).bytes))
			}, bytes_env_destroy),
	)
	set_face(&fixture_, face_of(font_face(), "Test Stack", "test://face.ttf", {}))
	return fixture_
}

// The font face's file and the shaping of `face_text` with it, of the font stack
// `font_stack`, a font's name. The caller owns them.
font_face_dependencies :: proc(font_stack := "Test Stack") -> Glyph_Dependencies {
	dependencies_ := glyph_dependencies_default()
	add_glyphs(&dependencies_, stack_of(font_stack), Glyph_ID{code = 0, font = font_face()})
	add_texts(&dependencies_, stack_of(font_stack), font_face(), .Horizontal, one_text(face_text[:]))
	return dependencies_
}

// The codes of `glyphs`, in temp memory.
codes_of :: proc(glyphs: []Glyph_ID) -> []u16 {
	codes := make([dynamic]u16, context.temp_allocator)
	for glyph_id in glyphs {
		append(&codes, glyph_id.code)
	}
	return codes[:]
}

// The codes that `face_text` was shaped as, in temp memory.
face_codes :: proc(answer: ^Resolved_Glyphs) -> []u16 {
	return codes_of(shaped(answer, font_face(), face_text[:]))
}

expect_codes :: proc(t: ^testing.T, found: []u16, codes: []u16, loc := #caller_location) {
	testing.expectf(t, slice.equal(found, codes), "%v != %v", found, codes, loc = loc)
}

@(test)
text__glyph_store__tests__a_font_face_waits_for_the_engine :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	// Asked to get ready by the font faces, before any file arrives.
	testing.expect_value(t, sync.atomic_load_explicit(&engine.prepares, .Seq_Cst), 1)

	// The file arrived (synchronously), but the engine isn't ready: the
	// wait waits, and the file isn't parsed.
	fixture_request(&fixture, font_face_dependencies())
	fixture_turn(&fixture)
	testing.expect(t, !fixture_has_answer(&fixture))
	testing.expect_value(t, deferred_engine_loads(engine), 0)

	// Once it is, the store wakes the renderer, which parses the file and
	// answers the wait.
	deferred_engine_report(engine, nil)
	testing.expect(t, !fixture_has_answer(&fixture))
	answer := fixture_next_answer(&fixture)
	defer resolved_glyphs_destroy(&answer)
	testing.expect_value(t, deferred_engine_loads(engine), 1)
	testing.expect_value(t, sync.atomic_load_explicit(&engine.prepares, .Seq_Cst), 1)
	// The file's glyph 0 only marks it as a dependency; the shaped glyphs
	// are drawn.
	testing.expect(t, glyph_of(&answer, Glyph_ID{code = 0, font = font_face()}) == nil)
	expect_codes(t, face_codes(&answer), {5, 6})
	found := glyph_of(&answer, Glyph_ID{code = 5, font = font_face()})
	if !testing.expect(t, found != nil, "the shaped glyph") {
		return
	}
	testing.expect_value(t, found.metrics.advance, 5)

	// A later wait is answered at once.
	fixture_request(&fixture, font_face_dependencies())
	testing.expect(t, fixture_has_answer(&fixture))
}

// An engine that fails to get ready leaves the face out, as a file that
// isn't a font does: the wait is answered without its shaping.
@(test)
text__glyph_store__tests__a_font_face_engine_failure_leaves_the_face_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	fixture_request(&fixture, font_face_dependencies())
	deferred_engine_report(engine, "no shaper")
	answer := fixture_next_answer(&fixture)
	defer resolved_glyphs_destroy(&answer)
	testing.expect_value(t, deferred_engine_loads(engine), 0)
	expect_codes(t, face_codes(&answer), {})
}

// An icon's face is optional, and a label's is not. A label that needs the face that an
// icon asked for first, under `text_stack`, still reports its file's failure.
expect_text_reports_the_icons_download :: proc(t: ^testing.T, text_stack: string, loc := #caller_location) {
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	fixture_respond(
		&fixture,
		support.closure_create(int(0), proc(_: rawptr, _: ^Resource) -> Maybe(Response) {return failure(.Other)}),
	)
	for usage in ([]Glyph_Use{.Sprite, .Text}) {
		deps := glyph_dependencies_default()
		defer glyph_dependencies_destroy(&deps)
		add_glyphs(&deps, stack_of("Icon" if usage == .Sprite else text_stack), Glyph_ID{code = 0, font = font_face()})
		wait := glyph_wait_default()
		defer glyph_wait_destroy(&wait)
		_, ok := glyph_store_resolve(
			fixture_glyphs(&fixture),
			&deps,
			&wait,
			fixture.store.file_source,
			&fixture.store.inbox.sender,
			usage,
		)
		testing.expect(t, !ok, loc = loc)
	}
	store_take_responses(fixture.store)
	reported := false
	for event in fixture.store.events {
		_, is_error := event.(Renderer_Event_Resource_Error)
		reported ||= is_error
	}
	testing.expect(t, reported, "the failure is reported", loc = loc)
}

@(test)
text__glyph_store__tests__text_joining_an_optional_icon_download_still_reports_a_resource_error__case_1_same_stack :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_text_reports_the_icons_download(t, "Icon")
}

@(test)
text__glyph_store__tests__text_joining_an_optional_icon_download_still_reports_a_resource_error__case_2_alias :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	expect_text_reports_the_icons_download(t, "Label")
}

// A face whose file fails to load while a wait shapes text with it leaves
// the wait answered without its shaping, naming the face's range failed.
@(test)
text__glyph_store__tests__a_font_face_whose_file_fails_is_answered_without_its_shaping :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, FAILS)
	deferred_engine_report(engine, nil)

	answer := fixture_answered(&fixture, font_face_dependencies())
	defer resolved_glyphs_destroy(&answer)

	expect_codes(t, face_codes(&answer), {})
	range := glyph_range(Glyph_ID{code = 0, font = font_face()})
	expect_ranges(t, mln_style.sorted_set_iter(&answer.failed), {range})
	expect_ranges(t, fixture_ranges(&fixture, "error"), {range})
}

// A text is shaped once for the waits that ask for it, and again once a face
// it shaped without loads.
@(test)
text__glyph_store__tests__shaped_text_is_shared_until_its_face_loads :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, fails_first_then(bytes_of("font")))
	deferred_engine_report(engine, nil)
	shaping :: proc(answer: ^Resolved_Glyphs) -> ^Shaped_Text {
		return shaped_text(answer, "Test Stack", font_face(), .Horizontal, face_text[:])
	}

	failed := fixture_answered(&fixture, font_face_dependencies())
	defer resolved_glyphs_destroy(&failed)
	expect_codes(t, face_codes(&failed), {})

	// A later wait requests the face again, which loads.
	loaded := fixture_answered(&fixture, font_face_dependencies())
	defer resolved_glyphs_destroy(&loaded)
	again := fixture_answered(&fixture, font_face_dependencies())
	defer resolved_glyphs_destroy(&again)
	expect_codes(t, face_codes(&loaded), {5, 6})
	testing.expect(t, shaping(&loaded) == shaping(&again))
	testing.expect_value(t, deferred_engine_loads(engine), 1)
}

// Font-face text shapes in the store's language, and again when it changes.
@(test)
text__glyph_store__tests__font_face_text_shapes_in_the_stores_language :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	deferred_engine_report(engine, nil)
	codes :: proc(fixture_: ^Fixture) -> []u16 {
		answer := fixture_answered(fixture_, font_face_dependencies())
		defer resolved_glyphs_destroy(&answer)
		return face_codes(&answer)
	}

	expect_codes(t, codes(&fixture), {5, 6})
	glyph_store_set_language(fixture_glyphs(&fixture), "sr")
	expect_codes(t, codes(&fixture), {0x15, 0x16})
	glyph_store_set_language(fixture_glyphs(&fixture), nil)
	expect_codes(t, codes(&fixture), {5, 6})
}

// A face that holds its font file, as an app's fallback faces can, loads it
// without a request.
@(test)
text__glyph_store__tests__a_font_face_with_its_data_needs_no_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, REQUESTS_NOTHING)
	set_face(&fixture, face_of(font_face(), "", "app://face.ttf", {{0, 0xFFFF}}, file_of("font")))
	deferred_engine_report(engine, nil)
	fixture_turn(&fixture)

	fixture_request(&fixture, font_face_dependencies())
	testing.expect(t, fixture_has_answer(&fixture), "answered at once")
	testing.expect_value(t, deferred_engine_loads(engine), 1)
	answer := fixture_next_answer(&fixture)
	defer resolved_glyphs_destroy(&answer)
	expect_codes(t, face_codes(&answer), {5, 6})
}

// A style without a glyph URL draws its text from local fonts, and requests
// no glyph PBF.
@(test)
text__glyph_store__tests__without_a_glyph_url_glyphs_come_from_local_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		local: Local_Glyphs, // Owned.
		drawn: bool,
	}
	for case_ in ([]Case{{local(every_glyph()), true}, {Local_Glyphs{}, false}}) {
		fixture := fixture_make(case_.local, .Asynchronous)
		defer fixture_destroy(&fixture)
		glyph_store_set_url(fixture_glyphs(&fixture), "")

		fixture_request(&fixture, dependencies({'a', '中'}))
		testing.expect(t, fixture_has_answer(&fixture), "answered at once")

		answer := fixture_next_answer(&fixture)
		defer resolved_glyphs_destroy(&answer)
		testing.expect_value(t, glyph(&answer, 'a') != nil, case_.drawn)
		testing.expect_value(t, glyph(&answer, '中') != nil, case_.drawn)
		testing.expect_value(t, fixture_requests(&fixture), 0)
	}
}

// A glyph that the stack's PBF lacks comes from local fonts, and the PBF's
// glyphs stay the PBF's.
@(test)
text__glyph_store__tests__a_glyph_the_pbf_lacks_comes_from_local_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture := fixture_make(local(every_glyph()), .Asynchronous)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, serve(FAKE_GLYPHS))
	glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)

	answer := fixture_answered(&fixture, dependencies({'A', 'E'}))
	defer resolved_glyphs_destroy(&answer)

	testing.expect_value(t, expect_glyph(&answer, 'A', "a local 'A'").metrics, stub_metrics(gid('A')))
	testing.expect(t, expect_glyph(&answer, 'E', "the PBF's 'E'").metrics != stub_metrics(gid('E')))
}

// Without local ideographs, a CJK glyph comes from the PBF first.
@(test)
text__glyph_store__tests__ideographs_come_from_pbfs_first_unless_local_ideographs_are_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	local_glyphs := local(cjk_rasterizer_create())
	local_glyphs.ideographs = false
	fixture := fixture_make(local_glyphs, .Asynchronous)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, serve(CJK_GLYPHS))
	glyph_store_set_url(fixture_glyphs(&fixture), CJK_GLYPHS)

	answer := fixture_answered(&fixture, dependencies({'々'}))
	defer resolved_glyphs_destroy(&answer)

	testing.expect(t, expect_glyph(&answer, '々', "the PBF's glyph").metrics != stub_metrics(gid('々')))
	testing.expect_value(t, fixture_requests(&fixture), 1)
}

only_katakana :: proc(c_: rune) -> (font: string, ok: bool) {
	if c_ == 'テ' {
		return "font", true
	}
	return
}

always_font :: proc(_: rune) -> (font: string, ok: bool) {return "font", true}

always_latin :: proc(_: rune) -> (font: string, ok: bool) {return "latin", true}

no_font :: proc(_: rune) -> (font: string, ok: bool) {return}

// A local glyph comes from the fallback font faces that cover it before the
// device's fonts, one glyph at a time, and the device's are asked only about
// what the faces lack.
@(test)
text__glyph_store__tests__a_fallback_face_draws_local_glyphs_before_the_device :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	katakana := device_fonts_create(only_katakana)
	defer support.arc_release(katakana)
	fixture := fixture_with_all(
		device(katakana),
		.Synchronous,
		new_glyph_cache(),
		font_face_engine_retain(&engine.font_face_engine),
	)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, REQUESTS_NOTHING)
	set_face(&fixture, face_of(font_face(), "", "app://face.ttf", {{0x4E2D, 0x4E2D}}, file_of("font")))
	deferred_engine_report(engine, nil)
	fixture_turn(&fixture)
	glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)

	// The device's fonts have only テ.
	answer := fixture_answered(&fixture, dependencies({'中', 'テ'}))
	defer resolved_glyphs_destroy(&answer)
	testing.expect_value(t, expect_glyph(&answer, '中', "the face's glyph").id, gid('中'))
	testing.expect_value(t, expect_glyph(&answer, 'テ', "the device's glyph").id, gid('テ'))
	testing.expect(t, slice.equal(device_fonts_asked(katakana), []rune{'テ'}))
	// The fallback face and the device's font.
	testing.expect_value(t, deferred_engine_loads(engine), 2)
}

// The glyphs that fallback font faces drew go with them: other faces draw
// what they cover, and nothing of what only the faces before covered.
@(test)
text__glyph_store__tests__other_fallback_faces_draw_local_glyphs_anew :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	fonts := device_fonts_create(no_font)
	defer support.arc_release(fonts)
	fixture, engine := letter_fixture(fonts, {})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, REQUESTS_NOTHING)
	covering :: proc(c_: rune, url: string) -> Font_Face {
		return face_of(face_type(url, "", {}), "", url, {{u32(c_), u32(c_)}}, file_of("font"))
	}

	set_face(&fixture, covering('中', "app://one.ttf"))
	first := fixture_answered(&fixture, dependencies({'中', '文'}))
	defer resolved_glyphs_destroy(&first)
	testing.expect(t, glyph(&first, '中') != nil && glyph(&first, '文') == nil)

	set_face(&fixture, covering('文', "app://two.ttf"))
	second := fixture_answered(&fixture, dependencies({'中', '文'}))
	defer resolved_glyphs_destroy(&second)
	testing.expect(t, glyph(&second, '中') == nil, "the faces before drew it")
	testing.expect(t, glyph(&second, '文') != nil)
}

// Equal font faces in a list of their own, as a style that loads again
// has, leave what the store loaded.
@(test)
text__glyph_store__tests__equal_font_faces_keep_what_the_store_loaded :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	deferred_engine_report(engine, nil)
	answered_and_destroyed(&fixture, font_face_dependencies())
	loads, requests := deferred_engine_loads(engine), fixture_requests(&fixture)

	faces: ^Shared_Font_Faces
	if held := fixture_glyphs(&fixture).font_faces; held != nil {
		copies := make(Font_Faces)
		for &face in held.font_faces {
			append(&copies, font_face_clone(&face))
		}
		faces = shared_font_faces_create(copies)
	}
	glyph_store_set_font_faces(fixture_glyphs(&fixture), faces)
	answered_and_destroyed(&fixture, font_face_dependencies())

	testing.expect_value(t, deferred_engine_loads(engine), loads)
	testing.expect_value(t, fixture_requests(&fixture), requests)
}

// The device's fonts as three: one for Hebrew, one for Arabic and one for
// everything else but marks, which none has on its own.
script_fonts :: proc(c_: rune) -> (font: string, ok: bool) {
	switch c_ {
	case '\u0300' ..= '\u036F':
		return
	case '\u0590' ..= '\u05FF':
		return "hebrew", true
	case '\u0600' ..= '\u06FF':
		return "arabic", true
	}
	return "latin", true
}

// Loads each font as a shaper that maps each character to the glyph of
// that index, in its font's type, and shapes it as that glyph, reversed for
// right-to-left text, and as the glyph 0x10 past it in a language.
Letter_Engine :: struct {
	using arc:        support.Arc,
	font_face_engine: Font_Face_Engine,
	loads_mutex:      sync.Mutex,
	// The type, weight and style of each font loaded.
	loads:            [dynamic]Letter_Engine_Load, // guarded by loads_mutex. Owned.
	// Whether its fonts fail to load, as files that aren't fonts do.
	invalid:          bool,
	// Whether shaping splits each character into its glyph and glyph 1, as
	// `ccmp` splits a dotted Arabic letter into its dotless form and dots.
	splits:           bool,
}

Letter_Engine_Load :: struct {
	font:   Glyph_Font,
	weight: u16,
	italic: bool,
}

letter_engine_load_cmp :: proc(a, b: Letter_Engine_Load) -> slice.Ordering {
	if by_font := slice.cmp(a.font, b.font); by_font != .Equal {
		return by_font
	}
	if by_weight := slice.cmp(a.weight, b.weight); by_weight != .Equal {
		return by_weight
	}
	return slice.cmp(int(a.italic), int(b.italic))
}

@(rodata)
letter_engine_vtable := Font_Face_Engine_VTable {
	prepare = letter_engine_prepare,
	load    = letter_engine_load,
}

letter_engine_create :: proc(engine: Letter_Engine) -> ^Letter_Engine {
	self := support.arc_create(engine, letter_engine_destroy)
	self.font_face_engine = {&self.arc, &letter_engine_vtable}
	self.loads = make([dynamic]Letter_Engine_Load)
	return self
}

letter_engine_destroy :: proc(self: ^Letter_Engine) {
	delete(self.loads)
}

letter_engine_prepare :: proc(_: ^Font_Face_Engine, ready: Ready) {
	ready := ready
	support.task_run(&ready, nil)
}

letter_engine_load :: proc(
	engine: ^Font_Face_Engine,
	font: Glyph_Font,
	data_: Font_Data,
	weight: u16,
	italic: bool,
	allocator: runtime.Allocator,
) -> ^Font_Face_Shaper {
	self := container_of(engine, Letter_Engine, "font_face_engine")
	data_ := data_
	defer font_data_destroy(&data_)
	if sync.mutex_guard(&self.loads_mutex) {
		append(&self.loads, Letter_Engine_Load{font, weight, italic})
	}
	if self.invalid {
		return nil
	}
	return letter_shaper_create(font, self.splits, allocator)
}

Letter_Shaper :: struct {
	using arc:        support.Arc,
	font_face_shaper: Font_Face_Shaper,
	font:             Glyph_Font,
	splits:           bool,
}

// The `rasterize_sdf_batch` of a shaper that draws one glyph with `rasterize`.
rasterize_each :: proc(
	shaper: ^Font_Face_Shaper,
	ids: []Glyph_ID,
	allocator: runtime.Allocator,
	$rasterize: proc(shaper: ^Font_Face_Shaper, id: Glyph_ID, allocator: runtime.Allocator) -> Glyph,
) -> []Glyph {
	batch := make([]Glyph, len(ids), allocator)
	for id, i in ids {
		batch[i] = rasterize(shaper, id, allocator)
	}
	return batch
}

letter_shaper_rasterize_batch :: proc(
	shaper: ^Font_Face_Shaper,
	ids: []Glyph_ID,
	allocator: runtime.Allocator,
) -> []Glyph {
	return rasterize_each(shaper, ids, allocator, letter_shaper_rasterize)
}

@(rodata)
letter_shaper_vtable := Font_Face_Shaper_VTable {
	shape               = letter_shaper_shape,
	glyph_of            = letter_shaper_glyph_of,
	rasterize_sdf_batch = letter_shaper_rasterize_batch,
}

letter_shaper_create :: proc(font: Glyph_Font, splits: bool, allocator: runtime.Allocator) -> ^Font_Face_Shaper {
	self := support.arc_create(Letter_Shaper{font = font, splits = splits}, allocator)
	self.font_face_shaper = {&self.arc, &letter_shaper_vtable}
	return &self.font_face_shaper
}

letter_shaper_shape :: proc(
	shaper: ^Font_Face_Shaper,
	text: []rune,
	direction: Shape_Direction,
	language: Maybe(string),
	shaped: ^Shaped_Text,
) {
	self := container_of(shaper, Letter_Shaper, "font_face_shaper")
	// Upright glyphs advance an em down the line.
	adjust := Glyph_Adjust {
		advance = 24.0 if direction == .Top_To_Bottom else 10.0,
	}
	before := len(shaped.glyphs)
	for c_, i in text {
		// In a language, a letter takes another form: the glyph 0x10
		// past its own.
		form := u16(0x10) if language != nil else 0
		id := Glyph_ID {
			code = u16(c_) + form,
			font = self.font,
		}
		append(&shaped.glyphs, Shaped_Glyph{id = id, cluster = u16(i), adjust = adjust})
		if self.splits {
			id.code = 1
			append(&shaped.glyphs, Shaped_Glyph{id = id, cluster = u16(i), adjust = adjust})
		}
	}
	if direction == .Right_To_Left {
		slice.reverse(shaped.glyphs[before:])
	}
}

letter_shaper_glyph_of :: proc(shaper: ^Font_Face_Shaper, c_: rune) -> (glyph: Glyph_ID, ok: bool) {
	self := container_of(shaper, Letter_Shaper, "font_face_shaper")
	return {code = u16(c_), font = self.font}, true
}

// Its advance is the glyph's code: the store may give the drawn glyph the
// character's code point as its id.
letter_shaper_rasterize :: proc(_: ^Font_Face_Shaper, glyph_id: Glyph_ID, allocator: runtime.Allocator) -> Glyph {
	raster := stub_glyph(glyph_id, allocator)
	raster.metrics.advance = u32(glyph_id.code)
	return raster
}

// A store on `engine` that draws from `fonts`, with a synchronous file
// source. The caller owns the fixture and the strong reference to the engine;
// `fonts` is borrowed.
letter_fixture :: proc(fonts: ^Device_Fonts, engine: Letter_Engine) -> (Fixture, ^Letter_Engine) {
	shared := letter_engine_create(engine)
	fixture_ := fixture_with_all(
		device(fonts),
		.Synchronous,
		new_glyph_cache(),
		font_face_engine_retain(&shared.font_face_engine),
	)
	return fixture_, shared
}

// The glyph type of the device's `font` at `weight` and `italic`.
device_type_at :: proc(font: string, weight: u16, italic: bool) -> Glyph_Font {
	face := font_face_device(font, weight, italic, font_data_default())
	defer font_face_destroy(&face)
	return face.font
}

// The glyph type of the device's `font` at regular weight.
device_type :: proc(font: string) -> Glyph_Font {
	return device_type_at(font, 400, false)
}

Shape_With_Device_Fonts_Result :: struct {
	char: rune,
	font: Glyph_Font,
}

// The glyphs that the device's `fonts` shape `text` as, by character and
// font, in temp memory.
shape_with_device_fonts :: proc(fonts: ^Device_Fonts, text: string) -> []Shape_With_Device_Fonts_Result {
	fixture_, engine := letter_fixture(fonts, {})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture_)
	answer := fixture_answered(&fixture_, system_text(text))
	defer resolved_glyphs_destroy(&answer)
	found := make([dynamic]Shape_With_Device_Fonts_Result, context.temp_allocator)
	for glyph_id in shaped(&answer, GLYPH_FONT_SYSTEM, characters_of(text)) {
		append(&found, Shape_With_Device_Fonts_Result{rune(glyph_id.code), glyph_id.font})
	}
	return found[:]
}

// The characters of `glyphs`, in temp memory.
text_of :: proc(glyphs: []Shape_With_Device_Fonts_Result) -> string {
	b := strings.builder_make(context.temp_allocator)
	for found in glyphs {
		strings.write_rune(&b, found.char)
	}
	return strings.to_string(b)
}

@(test)
text__glyph_store__tests__the_devices_fonts_shape_each_piece_with_its_font :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := device_fonts_create(script_fonts)
	defer support.arc_release(fonts)
	glyphs := shape_with_device_fonts(fonts, "ab \u05D0\u05D1\u062C c\u0301")
	// The right-to-left run's pieces in visual order: the Arabic after the
	// Hebrew comes first; the mark stays with the letter before it.
	testing.expect_value(t, text_of(glyphs), "ab \u062C\u05D1\u05D0 c\u0301")
	font_of :: proc(glyphs: []Shape_With_Device_Fonts_Result, c_: rune) -> Glyph_Font {
		for found in glyphs {
			if found.char == c_ {
				return found.font
			}
		}
		fmt.panicf("no glyph of %v", c_)
	}
	testing.expect_value(t, font_of(glyphs, 'a'), font_of(glyphs, 'c'))
	testing.expect_value(t, font_of(glyphs, '\u0301'), font_of(glyphs, 'c'))
	testing.expect(t, font_of(glyphs, '\u05D0') != font_of(glyphs, 'a'))
	testing.expect(t, font_of(glyphs, '\u062C') != font_of(glyphs, '\u05D0'))
	for found in glyphs {
		testing.expect(t, found.font != Glyph_Font_Font_PBF && found.font != GLYPH_FONT_SYSTEM)
	}
}

// A mark that its character's font lacks takes the cluster to a font that
// draws both, rather than splitting it across two.
@(test)
text__glyph_store__tests__a_cluster_takes_a_font_that_draws_all_of_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := device_fonts_create(always_latin)
	defer support.arc_release(fonts)
	fonts.clusters = proc(cluster: []rune) -> (font: string, ok: bool) {
		if slice.equal(cluster, []rune{'c', '\u20E3'}) {
			return "symbols", true
		}
		return
	}
	glyphs := shape_with_device_fonts(fonts, "bc\u20E3")
	if !testing.expect_value(t, text_of(glyphs), "bc\u20E3") {
		return
	}
	testing.expect_value(t, glyphs[0].font, device_type("latin"))
	testing.expect_value(t, glyphs[1].font, device_type("symbols"))
	testing.expect_value(t, glyphs[2].font, device_type("symbols"))
}

@(test)
text__glyph_store__tests__a_character_that_no_device_font_draws_is_left_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := device_fonts_create(proc(c_: rune) -> (font: string, ok: bool) {
		if c_ != 'b' {
			return "latin", true
		}
		return
	})
	defer support.arc_release(fonts)
	testing.expect_value(t, text_of(shape_with_device_fonts(fonts, "abc")), "ac")
}

@(test)
text__glyph_store__tests__the_devices_fonts_wait_for_the_engine :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fonts := device_fonts_create(always_font)
	defer support.arc_release(fonts)
	fixture := fixture_with_all(
		device(fonts),
		.Synchronous,
		new_glyph_cache(),
		font_face_engine_retain(&engine.font_face_engine),
	)
	defer fixture_destroy(&fixture)
	fixture_request(&fixture, system_text("\u0005\u0006"))
	// Chosen, and the chosen face's file parked for the engine.
	fixture_run_until(&fixture, proc(self: ^Fixture) -> bool {return fixture_requests(self) > 0})
	testing.expect(t, !fixture_has_answer(&fixture))
	testing.expect_value(t, deferred_engine_loads(engine), 0)

	deferred_engine_report(engine, nil)
	answer := fixture_next_answer(&fixture)
	defer resolved_glyphs_destroy(&answer)
	testing.expect_value(t, deferred_engine_loads(engine), 1)
	expect_codes(t, codes_of(shaped(&answer, GLYPH_FONT_SYSTEM, face_text[:])), {5, 6})
}

@(test)
text__glyph_store__tests__a_chooser_never_runs_on_the_render_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	fonts := device_fonts_create(always_latin)
	defer support.arc_release(fonts)
	fixture, engine := letter_fixture(fonts, {})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture)
	glyph_store_set_url(fixture_glyphs(&fixture), "")
	wanted := system_text("ab")
	add_glyphs(&wanted, test_stack(), gid('中'))
	answered_and_destroyed(&fixture, wanted)
	sync.mutex_guard(&fonts.asked_mutex)
	testing.expect(t, len(fonts.asked) > 0)
	for asked in fonts.asked {
		testing.expect(t, asked.thread_id != sync.current_thread_id())
	}
}

// Whether `event` is `name` of the test stack's `range`.
is_event :: proc(event: Fixture_Glyph_Events_Result, name: string, range: Glyph_Range) -> bool {
	event := event
	stack := test_stack(context.temp_allocator)
	return event.name == name && font_stack_equal(&event.font_stack, &stack) && event.range == range
}

// A glyph of the device's fonts waits for the choice of its font, which the
// store reports requested and loaded as a range of the font's.
@(test)
text__glyph_store__tests__a_glyph_waits_for_its_device_font_then_draws_from_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	fonts := device_fonts_create(always_font)
	defer support.arc_release(fonts)
	fixture, engine := letter_fixture(fonts, {})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture)
	glyph_store_set_url(fixture_glyphs(&fixture), "")

	fixture_request(&fixture, dependencies({'a'}))
	testing.expect(t, !fixture_has_answer(&fixture), "waits for the choice")
	testing.expect_value(t, len(fixture_glyph_events(&fixture)), 0)

	answer := fixture_next_answer(&fixture)
	defer resolved_glyphs_destroy(&answer)
	found := expect_glyph(&answer, 'a', "the device's glyph")
	testing.expect_value(t, found.id, gid('a'))
	testing.expect_value(t, found.metrics.advance, u32('a'))
	range := glyph_range(Glyph_ID{code = 0, font = device_type("font")})
	events := fixture_glyph_events(&fixture)
	testing.expectf(
		t,
		len(events) == 2 && is_event(events[0], "requested", range) && is_event(events[1], "loaded", range),
		"%v",
		events,
	)
}

@(test)
text__glyph_store__tests__a_device_face_loads_at_its_weight_and_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	bold_italic := device_fonts_create(proc(_: rune) -> (font: string, ok: bool) {return "bold", true})
	defer support.arc_release(bold_italic)
	bold_italic.weight = 700
	bold_italic.italic = true
	fixture, engine := letter_fixture(bold_italic, {})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture)
	set_face(&fixture, face_of(font_face(), "Test Stack", "app://face.ttf", {{0, 0xFFFF}}, file_of("font")))
	wanted := system_text("a")
	add_glyphs(&wanted, test_stack(), Glyph_ID{code = 0, font = font_face()})
	answered_and_destroyed(&fixture, wanted)
	upright := device_type_at("bold", 700, false)
	italic := device_type_at("bold", 700, true)
	testing.expect(t, upright != italic)
	loads := make([dynamic]Letter_Engine_Load, context.temp_allocator)
	if sync.mutex_guard(&engine.loads_mutex) {
		append(&loads, ..engine.loads[:])
	}
	slice.sort_by_cmp(loads[:], letter_engine_load_cmp)
	expected := [?]Letter_Engine_Load{{font_face(), 400, false}, {italic, 700, true}}
	slice.sort_by_cmp(expected[:], letter_engine_load_cmp)
	testing.expectf(t, slice.equal(loads[:], expected[:]), "%v != %v", loads, expected)
}

// Without a file source, the faces that hold their font files, an app's
// fallback faces and the device's, still load; a glyph PBF never does, and
// a wait for it waits.
@(test)
text__glyph_store__tests__without_a_file_source_only_faces_that_hold_their_files_load :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	katakana := device_fonts_create(only_katakana)
	defer support.arc_release(katakana)
	fixture, engine := letter_fixture(katakana, {})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture)
	file_source_release(fixture.store.file_source)
	fixture.store.file_source = nil
	set_face(&fixture, face_of(font_face(), "", "app://face.ttf", {{0x4E2D, 0x4E2D}}, file_of("font")))
	glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)

	answer := fixture_answered(&fixture, dependencies({'中', 'テ'}))
	defer resolved_glyphs_destroy(&answer)
	testing.expect(t, glyph(&answer, '中') != nil, "the fallback face's glyph")
	testing.expect(t, glyph(&answer, 'テ') != nil, "the device's glyph")
	if sync.mutex_guard(&engine.loads_mutex) {
		testing.expect_value(t, len(engine.loads), 2)
	}

	fixture_request(&fixture, dependencies({'a'}))
	testing.expect(t, !fixture_has_answer(&fixture))
	for requested in fixture_ranges(&fixture, "requested") {
		testing.expect(t, requested.range != pbf_range())
	}
}

// A later wait requests a fallback face's file that failed to load again,
// and draws the face's glyphs once it loads. Until then, a local glyph, if
// the local fonts have one, stands in for the face's.
@(test)
text__glyph_store__tests__a_fallback_face_that_failed_to_load_is_requested_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	fonts := device_fonts_create(no_font)
	defer support.arc_release(fonts)
	Case :: struct {
		local:    Local_Glyphs, // Owned.
		stand_in: bool,
	}
	for case_ in ([]Case{{device(fonts), false}, {local(wide_glyphs()), true}}) {
		fixture := fixture_with_all(
			case_.local,
			.Synchronous,
			new_glyph_cache(),
			&letter_engine_create({}).font_face_engine,
		)
		defer fixture_destroy(&fixture)
		fixture_respond(&fixture, fails_first_then(bytes_of("font")))
		set_face(&fixture, face_of(font_face(), "", "app://face.ttf", {{0x4E2D, 0x4E2D}}))
		glyph_store_set_url(fixture_glyphs(&fixture), "")
		range := glyph_range(Glyph_ID{code = 0, font = font_face()})

		first := fixture_answered(&fixture, dependencies({'中'}))
		defer resolved_glyphs_destroy(&first)
		found := glyph(&first, '中')
		testing.expect(t, (found != nil) == case_.stand_in, "the rasterizer's glyph or none")
		testing.expect(t, found == nil || found.metrics.advance == 99, "the rasterizer's glyph or none")
		expect_ranges(t, mln_style.sorted_set_iter(&first.failed), {range}, "the answer names the face")

		second := fixture_answered(&fixture, dependencies({'中'}))
		defer resolved_glyphs_destroy(&second)
		face_glyph := expect_glyph(&second, '中', "the face's glyph")
		testing.expect(t, face_glyph.metrics.advance != 99)
		testing.expect_value(t, fixture_requests(&fixture), 2)
		expect_recovered(t, &fixture, {range})
	}
}

// A local glyph stands in for a glyph PBF that failed to load, until a
// later wait loads the PBF and draws its glyph.
@(test)
text__glyph_store__tests__a_local_glyph_stands_in_for_a_range_that_failed_to_load :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture := fixture_make(local(wide_glyphs()), .Synchronous)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, fails_first_then(mln_wire.shared_bytes_create(testdata(GLYPHS))))
	glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)

	first := fixture_answered(&fixture, dependencies({'a'}))
	defer resolved_glyphs_destroy(&first)
	testing.expect(t, expect_glyph(&first, 'a', "a glyph").metrics.advance == 99, "the rasterizer's glyph")
	expect_ranges(t, mln_style.sorted_set_iter(&first.failed), {pbf_range()}, "the answer names the range")

	second := fixture_answered(&fixture, dependencies({'a'}))
	defer resolved_glyphs_destroy(&second)
	testing.expect(t, expect_glyph(&second, 'a', "a glyph").metrics.advance != 99, "the PBF's glyph")
	expect_recovered(t, &fixture, {pbf_range()})
}

// Each request's answer: the fixture its URL names, or a failure. The caller owns
// it.
its_url :: proc(resource: ^Resource) -> Response {
	if resource.url == "missing" {
		return failure(.Not_Found)
	}
	return data(mln_wire.shared_bytes_create(testdata(resource.url)))
}

// A new glyphs URL's PBFs answer the waits after it. What the local fonts
// drew in place of the URL before, for a glyph its PBF lacked or a range
// that failed, goes with that URL's ranges.
@(test)
text__glyph_store__tests__a_new_url_answers_with_its_own_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		before: string,
		c:      rune,
	}
	for case_ in ([]Case{{FAKE_GLYPHS, 'A'}, {"missing", 'a'}}) {
		before, c_ := case_.before, case_.c
		fixture := fixture_make(local(wide_glyphs()), .Synchronous)
		defer fixture_destroy(&fixture)
		fixture_respond(&fixture, ITS_URL)
		glyph_store_set_url(fixture_glyphs(&fixture), before)
		first := fixture_answered(&fixture, dependencies({c_, 'E'}))
		defer resolved_glyphs_destroy(&first)
		testing.expectf(
			t,
			expect_glyph(&first, c_, "a glyph").metrics.advance == 99,
			"%s: the rasterizer's glyph",
			before,
		)
		e_before := glyph(&first, 'E')

		glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)
		second := fixture_answered(&fixture, dependencies({c_, 'E'}))
		defer resolved_glyphs_destroy(&second)
		testing.expectf(
			t,
			expect_glyph(&second, c_, "a glyph").metrics.advance != 99,
			"%s: the new URL's glyph",
			before,
		)
		e_after := glyph(&second, 'E')
		same :=
			(e_after == nil && e_before == nil) ||
			(e_after != nil && e_before != nil && glyph_equal(e_after, e_before))
		testing.expectf(t, !same, "%s: the new URL's 'E'", before)
		expect_ranges(t, fixture_ranges(&fixture, "requested"), {pbf_range(), pbf_range()}, before)
		expect_recovered(t, &fixture, {}, "a new URL's range didn't fail")
	}
}

// A wait that began under one glyphs URL is answered with the glyphs of
// the URL set while it waited.
@(test)
text__glyph_store__tests__a_wait_is_answered_from_the_url_set_while_it_waited :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture := fixture_make({}, .Asynchronous)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, ITS_URL)
	glyph_store_set_url(fixture_glyphs(&fixture), FAKE_GLYPHS)
	fixture_request(&fixture, dependencies({'A'}))
	revision := fixture_glyphs(&fixture).revision
	glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)
	// The revision tells a tile that waits to resolve again.
	testing.expect(t, fixture_glyphs(&fixture).revision != revision)
	store_answer(fixture.store)

	answer := fixture_next_answer(&fixture)
	defer resolved_glyphs_destroy(&answer)

	testing.expect(t, glyph(&answer, 'A') != nil, "the first URL's PBF has no 'A'")
	expect_ranges(t, fixture_ranges(&fixture, "loaded"), {pbf_range()})
}

@(test)
text__glyph_store__tests__a_device_glyph_keeps_its_nominal_form_when_shaping_splits_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	fonts := device_fonts_create(proc(_: rune) -> (font: string, ok: bool) {return "arabic", true})
	defer support.arc_release(fonts)
	fixture, engine := letter_fixture(fonts, {splits = true})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture)
	glyph_store_set_url(fixture_glyphs(&fixture), "")
	glyph_store_set_language(fixture_glyphs(&fixture), "ar")
	answer := fixture_answered(&fixture, dependencies({'\u0628'}))
	defer resolved_glyphs_destroy(&answer)
	found := expect_glyph(&answer, '\u0628', "the device's glyph")
	testing.expect_value(t, found.metrics.advance, 0x0628)
}

@(test)
text__glyph_store__tests__a_cjk_glyph_without_a_device_font_comes_from_the_pbf :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := device_fonts_create(no_font)
	defer support.arc_release(fonts)
	fixture, engine := letter_fixture(fonts, {})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, serve(GLYPHS))
	glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)
	answered_and_destroyed(&fixture, dependencies({'中'}))
	expect_ranges(t, fixture_ranges(&fixture, "requested"), {glyph_range(gid('中'))})
}

@(test)
text__glyph_store__tests__a_device_face_that_fails_to_load_draws_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := device_fonts_create(always_font)
	defer support.arc_release(fonts)
	fixture, engine := letter_fixture(fonts, {invalid = true})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture)
	glyph_store_set_url(fixture_glyphs(&fixture), "")
	wanted := system_text("b")
	add_glyphs(&wanted, test_stack(), gid('a'))

	answer := fixture_answered(&fixture, wanted)
	defer resolved_glyphs_destroy(&answer)
	testing.expect(t, glyph(&answer, 'a') == nil)
	testing.expect_value(t, len(shaped(&answer, GLYPH_FONT_SYSTEM, {'b'})), 0)
	expect_ranges(t, fixture_ranges(&fixture, "loaded"), {glyph_range(Glyph_ID{code = 0, font = device_type("font")})})
}

// The device's fonts chosen for a font stack evicted since don't change
// the store; a wait that asks again has them chosen again.
@(test)
text__glyph_store__tests__an_answer_for_an_evicted_stack_is_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := device_fonts_create(always_latin)
	defer support.arc_release(fonts)
	fixture, engine := letter_fixture(fonts, {})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture)
	fixture_request(&fixture, system_text("a"))
	evict_all(&fixture)

	revision := fixture_glyphs(&fixture).revision
	// What a `Tile_Event` owns comes from the process's allocator.
	allocator := support.process_allocator()
	face := font_face_device("latin", 400, false, file_of("latin", allocator), allocator)
	stack := test_stack(context.temp_allocator)
	glyph_store_take_device_fonts(
		fixture_glyphs(&fixture),
		&stack,
		slice.clone_to_dynamic(
			[]Tile_Event_Device_Fonts_Face{{slice.clone_to_dynamic([]rune{'a'}, allocator), face}},
			allocator,
		),
	)
	testing.expect_value(t, fixture_glyphs(&fixture).revision, revision)

	// The wait resolves again, asks again, and is answered.
	store_answer(fixture.store)
	answer := fixture_next_answer(&fixture)
	defer resolved_glyphs_destroy(&answer)
	asked := device_fonts_asked(fonts)
	testing.expect(t, len(asked) > 0 && asked[len(asked) - 1] == 'a')
}

@(test)
text__glyph_store__tests__characters_are_asked_once_per_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := device_fonts_create(always_latin)
	defer support.arc_release(fonts)
	fixture, engine := letter_fixture(fonts, {})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture)
	fixture_request(&fixture, system_text("ab"))
	answered_and_destroyed(&fixture, system_text("ab"))
	asked := device_fonts_asked(fonts)
	support.sort_unstable(asked)
	testing.expectf(t, slice.equal(asked, []rune{'a', 'b'}), "%v", asked)
}

// PBF glyph range arrivals don't invalidate cached font-face shaping.
@(test)
text__glyph_store__tests__pbf_range_loads_preserve_shape_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, {
		call = proc(_: rawptr, resource: ^Resource) -> Maybe(Response) {
			if resource.kind == .Glyphs {
				glyphs := serve(GLYPHS)
				defer support.closure_destroy(&glyphs)
				return glyphs.call(glyphs.env, resource)
			}
			return data(bytes_of("font"))
		},
	})
	deferred_engine_report(engine, nil)

	first := fixture_answered(&fixture, font_face_dependencies())
	defer resolved_glyphs_destroy(&first)
	first_shaped := shaped_text(&first, "Test Stack", font_face(), .Horizontal, face_text[:])

	// Loading a PBF glyph range bumps `revision`, not `shaping_revision`.
	answered_and_destroyed(&fixture, dependencies({'a'}))
	second := fixture_answered(&fixture, font_face_dependencies())
	defer resolved_glyphs_destroy(&second)
	second_shaped := shaped_text(&second, "Test Stack", font_face(), .Horizontal, face_text[:])
	testing.expect(t, first_shaped == second_shaped)
}

@(test)
text__glyph_store__tests__aliases_in_one_tile_share_the_font_file_and_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	names := [2]string{"Heading", "Label"}
	faces := make([dynamic]Font_Face)
	deps := glyph_dependencies_default()
	for name in names {
		face := font_face_make(name, "test://face.ttf", nil)
		add_glyphs(&deps, stack_of(name), Glyph_ID{code = 0, font = face.font})
		add_texts(&deps, stack_of(name), face.font, .Horizontal, one_text(face_text[:]))
		append(&faces, face)
	}
	id := Glyph_ID {
		code = 5,
		font = faces[0].font,
	}
	glyph_store_set_font_faces(fixture_glyphs(&fixture), shared_font_faces_create(faces))
	deferred_engine_report(engine, nil)
	answer := fixture_answered(&fixture, deps)
	defer resolved_glyphs_destroy(&answer)
	testing.expect_value(t, fixture_requests(&fixture), 1)
	heading := mln_style.sorted_map_get(glyphs_of_stack(&answer, names[0]), id) or_else nil
	label := mln_style.sorted_map_get(glyphs_of_stack(&answer, names[1]), id) or_else nil
	testing.expect(t, heading != nil && label != nil && heading^ != nil && heading^ == label^)
}

// A weak reference to the glyph `id` of `answer`, which has it. The caller owns it.
weak_glyph_of :: proc(answer: ^Resolved_Glyphs, id: Glyph_ID) -> support.Weak(Glyph) {
	found := glyph_of(answer, id)
	fmt.assertf(found != nil, "the answer has the glyph")
	return support.arc_downgrade(found)
}

@(test)
text__glyph_store__tests__a_tile_keeps_its_whole_batch_while_the_cache_keeps_only_what_fits :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := device_fonts_create(proc(_: rune) -> (font: string, ok: bool) {return "font", true})
	defer support.arc_release(fonts)
	fixture, engine := letter_fixture(fonts, {})
	defer support.arc_release(engine)
	defer fixture_destroy(&fixture)
	ids := [2]Glyph_ID{{code = 'a', font = device_type("font")}, {code = 'b', font = device_type("font")}}
	stub := stub_glyph(ids[0], context.temp_allocator)
	glyph_store_set_monochrome_cache_budget(fixture_glyphs(&fixture), len(glyph_bitmap_data(&stub.bitmap)))
	answer := fixture_answered(&fixture, system_text("ab"))
	a, b := weak_glyph_of(&answer, ids[0]), weak_glyph_of(&answer, ids[1])
	defer support.weak_release(&a)
	defer support.weak_release(&b)
	resolved_glyphs_destroy(&answer)
	testing.expect_value(t, support.arc_strong_count(a.header), 0)
	testing.expect_value(t, support.arc_strong_count(b.header), 1)
	glyph_store_reduce_memory_use(fixture_glyphs(&fixture))
	testing.expect_value(t, support.arc_strong_count(b.header), 0)
	again := fixture_answered(&fixture, system_text("ab"))
	defer resolved_glyphs_destroy(&again)
	testing.expect(t, glyph_of(&again, ids[0]) != nil && glyph_of(&again, ids[1]) != nil)
}

@(test)
text__glyph_store__tests__pressure_releases_idle_local_glyphs_and_reuses_live_atlas_bins :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture := fixture_make(local(cjk_rasterizer_create()), .Synchronous)
	defer fixture_destroy(&fixture)
	atlas := dynamic_texture_atlas_make(512)
	defer dynamic_texture_atlas_destroy(&atlas)
	idle_answer := fixture_answered(&fixture, dependencies({'文'}))
	idle := weak_glyph_of(&idle_answer, gid('文'))
	defer support.weak_release(&idle)
	resolved_glyphs_destroy(&idle_answer)
	first := fixture_answered(&fixture, dependencies({'中'}))
	live := glyph(&first, '中')
	glyph_page, image_page := pack_answer(&atlas, &first)
	defer glyph_page_destroy(&glyph_page)
	defer image_page_destroy(&image_page)
	resolved_glyphs_destroy(&first)
	glyph_store_reduce_memory_use(fixture_glyphs(&fixture))
	testing.expect_value(t, support.arc_strong_count(idle.header), 0)
	next := fixture_answered(&fixture, dependencies({'中', '文'}))
	defer resolved_glyphs_destroy(&next)
	testing.expect(t, live == glyph(&next, '中'))
	testing.expect(t, glyph(&next, '文') != nil)
}

// Distinct font stacks referencing the same font face share one loaded shaper
// and one cached shaping entry.
@(test)
text__glyph_store__tests__font_face_shaper_and_shaping_are_shared_across_font_stacks :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, answers_with(bytes_of("font")))
	deferred_engine_report(engine, nil)

	first := fixture_answered(&fixture, font_face_dependencies())
	defer resolved_glyphs_destroy(&first)
	second := fixture_answered(&fixture, font_face_dependencies("Another Stack"))
	defer resolved_glyphs_destroy(&second)

	testing.expect_value(t, deferred_engine_loads(engine), 1)
	testing.expect(
		t,
		shaped_text(&first, "Test Stack", font_face(), .Horizontal, face_text[:]) ==
		shaped_text(&second, "Another Stack", font_face(), .Horizontal, face_text[:]),
	)
}

// A text that a face shapes both upright and horizontally takes a shaping
// in each orientation: upright, top to bottom.
@(test)
text__glyph_store__tests__upright_and_horizontal_shapings_of_a_text_stay_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, answers_with(bytes_of("font")))
	deferred_engine_report(engine, nil)

	wanted := font_face_dependencies()
	add_texts(&wanted, test_stack(), font_face(), .Upright, one_text(face_text[:]))
	answer := fixture_answered(&fixture, wanted)
	defer resolved_glyphs_destroy(&answer)

	expect_advances :: proc(
		t: ^testing.T,
		answer: ^Resolved_Glyphs,
		orientation: Text_Orientation,
		advances: []f32,
		loc := #caller_location,
	) {
		glyphs := shaped_text(answer, "Test Stack", font_face(), orientation, face_text[:]).glyphs[:]
		if !testing.expect_value(t, len(glyphs), len(advances), loc) {
			return
		}
		for glyph, i in glyphs {
			testing.expect_value(t, glyph.adjust.advance, advances[i], loc)
		}
	}
	expect_advances(t, &answer, .Horizontal, {10.0, 10.0})
	expect_advances(t, &answer, .Upright, {24.0, 24.0})
}

// Local rasterization waits until pending PBF requests finish, then batches
// all needed local glyphs for the font stack into one
// `local_glyph_rasterizer_rasterize_glyphs` call.
@(test)
text__glyph_store__tests__local_rasterization_defers_while_waiting_and_batches_when_ready :: proc(t: ^testing.T) {
	testkit.begin(t)
	Batch_Recorder :: struct {
		using arc:              support.Arc,
		local_glyph_rasterizer: Local_Glyph_Rasterizer,
		mutex:                  sync.Mutex,
		batches:                [dynamic][]Glyph_ID, // guarded by mutex. Owned.
	}
	@(static, rodata)
	vtable := Local_Glyph_Rasterizer_VTable {
		rasterize_glyph = proc(
			rasterizer: ^Local_Glyph_Rasterizer,
			_: ^Font_Stack,
			glyph_id: Glyph_ID,
			_: Maybe(string),
			allocator: runtime.Allocator,
		) -> Maybe(Glyph) {
			self := container_of(rasterizer, Batch_Recorder, "local_glyph_rasterizer")
			sync.mutex_guard(&self.mutex)
			append(&self.batches, slice.clone([]Glyph_ID{glyph_id}))
			return stub_glyph(glyph_id, allocator)
		},
		rasterize_glyphs = proc(
			rasterizer: ^Local_Glyph_Rasterizer,
			_: ^Font_Stack,
			glyph_ids: []Glyph_ID,
			_: Maybe(string),
			allocator: runtime.Allocator,
		) -> []Maybe(Glyph) {
			self := container_of(rasterizer, Batch_Recorder, "local_glyph_rasterizer")
			sync.mutex_guard(&self.mutex)
			append(&self.batches, slice.clone(glyph_ids))
			glyphs := make([dynamic]Maybe(Glyph), allocator)
			for glyph_id in glyph_ids {
				append(&glyphs, stub_glyph(glyph_id, allocator))
			}
			return glyphs[:]
		},
	}
	recorder := support.arc_create(Batch_Recorder{batches = make([dynamic][]Glyph_ID)}, proc(self: ^Batch_Recorder) {
		for batch in self.batches {
			delete(batch)
		}
		delete(self.batches)
	})
	defer support.arc_release(recorder)
	recorder.local_glyph_rasterizer = {&recorder.arc, &vtable}

	fixture := fixture_with_all(
		local(local_glyph_rasterizer_retain(&recorder.local_glyph_rasterizer)),
		.Manual,
		new_glyph_cache(),
		default_engine(),
	)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, serve(GLYPHS))
	glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)

	// Request Latin 'a' (needs PBF) alongside two local CJK glyphs.
	fixture_request(&fixture, dependencies({'a', 'テ', '々'}))
	if sync.mutex_guard(&recorder.mutex) {
		testing.expect(t, len(recorder.batches) == 0, "must not rasterize while PBF request is pending")
	}

	stub_file_source_respond_to_all(fixture.file_source)
	answer := fixture_next_answer(&fixture)
	defer resolved_glyphs_destroy(&answer)
	testing.expect(t, glyph(&answer, 'a') != nil)
	testing.expect(t, glyph(&answer, 'テ') != nil)
	testing.expect(t, glyph(&answer, '々') != nil)
	sync.mutex_guard(&recorder.mutex)
	if !testing.expect_value(t, len(recorder.batches), 1) {
		return
	}
	testing.expect_value(t, len(recorder.batches[0]), 2)
}

// An engine supporting background loading decodes font files off the render
// thread.
@(test)
text__glyph_store__tests__background_font_face_loading_runs_off_render_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	Background_Engine :: struct {
		using arc:         support.Arc,
		font_face_engine:  Font_Face_Engine,
		load_thread_mutex: sync.Mutex,
		load_thread:       Maybe(int), // guarded by load_thread_mutex
	}
	Bg_Shaper :: struct {
		using arc:        support.Arc,
		font_face_shaper: Font_Face_Shaper,
	}
	@(static, rodata)
	shaper_vtable := Font_Face_Shaper_VTable {
		shape = proc(_: ^Font_Face_Shaper, _: []rune, _: Shape_Direction, _: Maybe(string), _: ^Shaped_Text) {},
		glyph_of = proc(_: ^Font_Face_Shaper, _: rune) -> (glyph: Glyph_ID, ok: bool) {return},
		rasterize_sdf_batch = letter_shaper_rasterize_batch,
	}
	@(static, rodata)
	engine_vtable := Font_Face_Engine_VTable {
		prepare = proc(_: ^Font_Face_Engine, ready: Ready) {
			ready := ready
			support.task_run(&ready, nil)
		},
		load = proc(
			_: ^Font_Face_Engine,
			_: Glyph_Font,
			_: Font_Data,
			_: u16,
			_: bool,
			_: runtime.Allocator,
		) -> ^Font_Face_Shaper {
			panic("should use load_background")
		},
		supports_background_load = proc(_: ^Font_Face_Engine) -> bool {return true},
		load_background = proc(
			engine: ^Font_Face_Engine,
			_: Glyph_Font,
			data_: Font_Data,
			_: u16,
			_: bool,
			allocator: runtime.Allocator,
		) -> ^Font_Face_Shaper {
			self := container_of(engine, Background_Engine, "font_face_engine")
			data_ := data_
			defer font_data_destroy(&data_)
			if sync.mutex_guard(&self.load_thread_mutex) {
				self.load_thread = sync.current_thread_id()
			}
			shaper := support.arc_create(Bg_Shaper{}, allocator)
			shaper.font_face_shaper = {&shaper.arc, &shaper_vtable}
			return &shaper.font_face_shaper
		},
	}

	engine := support.arc_create(Background_Engine{})
	defer support.arc_release(engine)
	engine.font_face_engine = {&engine.arc, &engine_vtable}
	fixture := fixture_with_all(
		{},
		.Asynchronous,
		new_glyph_cache(),
		font_face_engine_retain(&engine.font_face_engine),
	)
	defer fixture_destroy(&fixture)
	set_face(&fixture, face_of(font_face(), "", "face.ttf", {{0, 0xFFFF}}))
	fixture_respond(&fixture, answers_with(bytes_of("font")))

	render_thread := sync.current_thread_id()
	answered_and_destroyed(&fixture, font_face_dependencies())
	sync.mutex_guard(&engine.load_thread_mutex)
	loaded_on, loaded := engine.load_thread.?
	testing.expect(t, loaded, "loaded in background")
	testing.expect(t, loaded_on != render_thread)
}

// With local-first ideographs and a failed fallback font face, a local
// rasterizer miss advances to the PBF fallback instead of looping, while a
// later wait still retries the failed fallback face.
@(test)
text__glyph_store__tests__failed_fallback_face_and_missing_local_glyph_falls_back_to_pbf :: proc(t: ^testing.T) {
	testkit.begin(t)
	Empty_Rasterizer :: struct {
		using arc:              support.Arc,
		local_glyph_rasterizer: Local_Glyph_Rasterizer,
		calls:                  int, // atomic
	}
	@(static, rodata)
	vtable := Local_Glyph_Rasterizer_VTable {
		rasterize_glyph = proc(
			rasterizer: ^Local_Glyph_Rasterizer,
			_: ^Font_Stack,
			_: Glyph_ID,
			_: Maybe(string),
			_: runtime.Allocator,
		) -> Maybe(Glyph) {
			self := container_of(rasterizer, Empty_Rasterizer, "local_glyph_rasterizer")
			sync.atomic_add_explicit(&self.calls, 1, .Relaxed)
			return nil
		},
	}

	rasterizer := support.arc_create(Empty_Rasterizer{})
	defer support.arc_release(rasterizer)
	rasterizer.local_glyph_rasterizer = {&rasterizer.arc, &vtable}
	fixture := fixture_with_all(
		local(local_glyph_rasterizer_retain(&rasterizer.local_glyph_rasterizer)),
		.Asynchronous,
		new_glyph_cache(),
		default_engine(),
	)
	defer fixture_destroy(&fixture)
	glyph_store_set_url(fixture_glyphs(&fixture), CJK_GLYPHS)
	set_face(&fixture, face_of(font_face(), "", "missing-fallback.ttf", {{0x3000, 0x30FF}}))
	fixture_respond(&fixture, {
		call = proc(_: rawptr, resource: ^Resource) -> Maybe(Response) {
			if resource.url == "missing-fallback.ttf" {
				return response_not_found("missing")
			}
			glyphs := serve(CJK_GLYPHS)
			defer support.closure_destroy(&glyphs)
			return glyphs.call(glyphs.env, resource)
		},
	})

	answer := fixture_answered(&fixture, dependencies({'テ'}))
	defer resolved_glyphs_destroy(&answer)
	testing.expect(t, glyph(&answer, 'テ') != nil, "should fall back to PBF glyph")
	testing.expect_value(t, sync.atomic_load_explicit(&rasterizer.calls, .Relaxed), 1)
	recorded := false
	for failed in mln_style.sorted_set_iter(&answer.failed) {
		recorded ||= failed.range.font == font_face()
	}
	testing.expect(t, recorded, "failed fallback face range stays recorded so a later wait can retry it")

	// A later wait must retry the failed fallback font face rather than
	// permanently suppressing it via `no_local`.
	before := fixture_requests(&fixture)
	second := fixture_answered(&fixture, dependencies({'テ'}))
	defer resolved_glyphs_destroy(&second)
	testing.expect(t, glyph(&second, 'テ') != nil)
	testing.expect(t, fixture_requests(&fixture) > before, "later wait must retry the failed fallback face")
}

// Clearing `Shape_Cache` mid-batch at its capacity limit must not drop earlier
// batch entries or fall back to system-font shaping for explicit font faces.
@(test)
text__glyph_store__tests__font_face_batch_preserves_shaping_when_shape_cache_clears_mid_batch :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, answers_with(bytes_of("font")))
	deferred_engine_report(engine, nil)

	// Seed one cached entry before submitting a batch large enough to cross
	// `SHAPE_CACHE_TEXTS` (8192) and trigger a mid-batch cache clear.
	first := fixture_answered(&fixture, font_face_dependencies())
	defer resolved_glyphs_destroy(&first)
	testing.expect(t, len(shaped(&first, font_face(), face_text[:])) != 0)

	texts := one_text(face_text[:])
	for i in 0 ..< 8200 {
		mln_style.sorted_map_insert(&texts, slice.clone_to_dynamic(characters_of(fmt.tprintf("l%d", i))), {})
	}
	wanted := glyph_dependencies_default()
	add_glyphs(&wanted, test_stack(), Glyph_ID{code = 0, font = font_face()})
	add_texts(&wanted, test_stack(), font_face(), .Horizontal, texts)
	answer := fixture_answered(&fixture, wanted)
	defer resolved_glyphs_destroy(&answer)
	found := shaped_texts(&answer, "Test Stack", font_face(), .Horizontal)
	testing.expect_value(t, mln_style.sorted_map_len(found), 8201)
	every := true
	for entry in mln_style.sorted_map_values(found) {
		every &&= len(entry.glyphs) > 0
	}
	testing.expect(t, every, "every explicit font-face text in the batch must stay shaped after cache eviction")
}

// Replacing the style's `font-faces` invalidates cached style face ranges so
// retained font stacks reload their shapers instead of returning empty text.
@(test)
text__glyph_store__tests__replacing_font_faces_reloads_shapers_for_retained_stacks :: proc(t: ^testing.T) {
	testkit.begin(t)
	engine := deferred_engine_create()
	defer support.arc_release(engine)
	fixture := font_face_fixture(engine)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, answers_with(bytes_of("font")))
	deferred_engine_report(engine, nil)

	first := fixture_answered(&fixture, font_face_dependencies())
	defer resolved_glyphs_destroy(&first)
	testing.expect(t, len(shaped(&first, font_face(), face_text[:])) != 0)
	testing.expect_value(t, deferred_engine_loads(engine), 1)

	// Setting a fresh `^Shared_Font_Faces` simulates loading another style that
	// reuses the same font stack and face ID.
	set_face(&fixture, face_of(font_face(), "", "face-v2.ttf", {{0, 0xFFFF}}))

	second := fixture_answered(&fixture, font_face_dependencies())
	defer resolved_glyphs_destroy(&second)
	testing.expect_value(t, deferred_engine_loads(engine), 2)
	testing.expect(t, len(shaped(&second, font_face(), face_text[:])) != 0)
}

// Varies each glyph's advance by language so tests can distinguish glyphs
// rasterized under different tags.
Language_Rasterizer :: struct {
	using arc:              support.Arc,
	local_glyph_rasterizer: Local_Glyph_Rasterizer,
}

@(rodata)
language_rasterizer_vtable := Local_Glyph_Rasterizer_VTable {
	rasterize_glyph = language_rasterizer_rasterize_glyph,
}

language_rasterizer_create :: proc() -> ^Local_Glyph_Rasterizer {
	self := support.arc_create(Language_Rasterizer{})
	self.local_glyph_rasterizer = {&self.arc, &language_rasterizer_vtable}
	return &self.local_glyph_rasterizer
}

language_rasterizer_advance_for :: proc(language: Maybe(string)) -> u32 {
	tag, ok := language.?
	if !ok {
		return 24
	}
	switch tag {
	case "ja":
		return 25
	case "zh-Hant":
		return 26
	}
	return 27
}

language_rasterizer_rasterize_glyph :: proc(
	_: ^Local_Glyph_Rasterizer,
	_: ^Font_Stack,
	glyph_id: Glyph_ID,
	language: Maybe(string),
	allocator: runtime.Allocator,
) -> Maybe(Glyph) {
	drawn_ := stub_glyph(glyph_id, allocator)
	drawn_.metrics.advance = language_rasterizer_advance_for(language)
	return drawn_
}

// Changing the store's language invalidates locally rasterized glyphs so they
// re-rasterize under the new language, while keeping loaded PBF glyphs intact.
@(test)
text__glyph_store__tests__changing_language_re_rasterizes_local_glyphs_and_preserves_pbf_glyphs :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture := fixture_make(local(language_rasterizer_create()), .Asynchronous)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, serve(GLYPHS))
	glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)

	initial := fixture_answered(&fixture, dependencies({'a', '中'}))
	defer resolved_glyphs_destroy(&initial)
	pbf_a := expect_glyph(&initial, 'a', "PBF 'a'")
	local_cjk := expect_glyph(&initial, '中', "local '中'")
	testing.expect_value(t, local_cjk.metrics.advance, 24)
	testing.expect_value(t, fixture_requests(&fixture), 1)

	// Setting the same language keeps cached local glyphs.
	glyph_store_set_language(fixture_glyphs(&fixture), nil)
	same := fixture_answered(&fixture, dependencies({'a', '中'}))
	defer resolved_glyphs_destroy(&same)
	testing.expect(t, local_cjk == expect_glyph(&same, '中', "cached local '中'"))

	// Changing language re-rasterizes local glyphs without re-fetching PBFs.
	Case :: struct {
		language:         Maybe(string),
		expected_advance: u32,
	}
	for case_ in ([]Case{{"ja", 25}, {"zh-Hant", 26}, {nil, 24}}) {
		glyph_store_set_language(fixture_glyphs(&fixture), case_.language)
		answer := fixture_answered(&fixture, dependencies({'a', '中'}))
		defer resolved_glyphs_destroy(&answer)
		testing.expect(t, pbf_a == expect_glyph(&answer, 'a', "PBF 'a' preserved"))
		testing.expect_value(
			t,
			expect_glyph(&answer, '中', "re-rasterized '中'").metrics.advance,
			case_.expected_advance,
		)
		testing.expect(t, fixture_requests(&fixture) == 1, "PBF range must not be re-requested")
	}
}

// The labels of each language share the glyphs of glyph PBFs, whose bitmaps have
// no forms, and draw their own local ones, whatever the store's language is.
@(test)
text__glyph_store__tests__label_languages_share_pbf_glyphs_and_cache_separate_local_forms :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture := fixture_make(local(language_rasterizer_create()), .Asynchronous)
	defer fixture_destroy(&fixture)
	fixture_respond(&fixture, serve(GLYPHS))
	glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)
	stack := test_stack(context.temp_allocator)
	wanted := dependencies({'a', '中'})
	for language in ([2]string{"ja", "zh-Hant"}) {
		section := section_options_make(1.0, test_stack(), Glyph_Font_Font_PBF, nil)
		defer section_options_destroy(&section)
		glyph_dependencies_record_section_glyphs(&wanted, &section, language, {gid('a'), gid('中')})
		testing.expect_value(t, section.font_stack_hash, glyph_stack_hash(&stack, language))
	}
	first := fixture_answered(&fixture, glyph_dependencies_clone(&wanted))
	defer resolved_glyphs_destroy(&first)
	pbf := expect_glyph(&first, 'a', "PBF 'a'")
	glyph_store_set_language(fixture_glyphs(&fixture), "fr")
	second := fixture_answered(&fixture, wanted)
	defer resolved_glyphs_destroy(&second)
	testing.expect_value(t, expect_glyph(&second, '中', "local '中'").metrics.advance, 27)
	Case :: struct {
		language: string,
		advance:  u32,
	}
	for case_ in ([]Case{{"ja", 25}, {"zh-Hant", 26}}) {
		key := glyph_stack_hash(&stack, case_.language)
		of_key :: proc(answer: ^Resolved_Glyphs, key: Font_Stack_Hash, c_: rune) -> ^Glyph {
			glyphs, _ := mln_style.sorted_map_index(&answer.glyphs, key)
			found, ok := mln_style.sorted_map_index(glyphs, gid(c_))
			return found^ if ok else nil
		}
		drawn_ := of_key(&first, key, '中')
		if !testing.expect(t, drawn_ != nil, case_.language) {
			continue
		}
		testing.expect_value(t, drawn_.metrics.advance, case_.advance)
		testing.expect(t, drawn_ == of_key(&second, key, '中'), case_.language)
		testing.expect(t, pbf == of_key(&second, key, 'a'), case_.language)
	}
	testing.expect_value(t, fixture_requests(&fixture), 1)
}

@(test)
text__glyph_store__tests__changing_language_updates_fallback_forms_and_retries_missing_local_glyphs :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	Call :: struct {
		glyph_id: Glyph_ID,
		language: Maybe(string), // Owned.
	}
	Japanese_Only_Katakana :: struct {
		using arc:              support.Arc,
		local_glyph_rasterizer: Local_Glyph_Rasterizer,
		mutex:                  sync.Mutex,
		calls:                  [dynamic]Call, // guarded by mutex. Owned.
	}
	@(static, rodata)
	vtable := Local_Glyph_Rasterizer_VTable {
		rasterize_glyph = proc(
			rasterizer: ^Local_Glyph_Rasterizer,
			_: ^Font_Stack,
			glyph_id: Glyph_ID,
			language: Maybe(string),
			allocator: runtime.Allocator,
		) -> Maybe(Glyph) {
			self := container_of(rasterizer, Japanese_Only_Katakana, "local_glyph_rasterizer")
			tag, tagged := language.?
			if sync.mutex_guard(&self.mutex) {
				call := Call {
					glyph_id = glyph_id,
				}
				if tagged {
					call.language = strings.clone(tag)
				}
				append(&self.calls, call)
			}
			if glyph_id.code == u16('テ') && tag == "ja" {
				drawn_ := stub_glyph(glyph_id, allocator)
				drawn_.metrics.advance = 25
				return drawn_
			}
			return nil
		},
	}

	rasterizer := support.arc_create(
		Japanese_Only_Katakana{calls = make([dynamic]Call)},
		proc(self: ^Japanese_Only_Katakana) {
			for call in self.calls {
				delete(call.language.? or_else "")
			}
			delete(self.calls)
		},
	)
	defer support.arc_release(rasterizer)
	rasterizer.local_glyph_rasterizer = {&rasterizer.arc, &vtable}
	fixture := fixture_with_all(
		local(local_glyph_rasterizer_retain(&rasterizer.local_glyph_rasterizer)),
		.Synchronous,
		new_glyph_cache(),
		&letter_engine_create({}).font_face_engine,
	)
	defer fixture_destroy(&fixture)
	set_face(&fixture, face_of(font_face(), "", "app://face.ttf", {{0x4E2D, 0x4E2D}}, file_of("font")))
	glyph_store_set_url(fixture_glyphs(&fixture), "")

	first := fixture_answered(&fixture, dependencies({'中', 'テ'}))
	defer resolved_glyphs_destroy(&first)
	testing.expect_value(t, expect_glyph(&first, '中', "fallback face '中'").metrics.advance, u32('中'))
	testing.expect(t, glyph(&first, 'テ') == nil)

	glyph_store_set_language(fixture_glyphs(&fixture), "ja")
	second := fixture_answered(&fixture, dependencies({'中', 'テ'}))
	defer resolved_glyphs_destroy(&second)
	testing.expect_value(t, expect_glyph(&second, '中', "fallback face '中'").metrics.advance, u32('中') + 0x10)
	testing.expect_value(t, expect_glyph(&second, 'テ', "rasterized 'テ' under ja").metrics.advance, 25)
	sync.mutex_guard(&rasterizer.mutex)
	calls := rasterizer.calls[:]
	testing.expectf(t, slice.equal(calls, []Call{{gid('テ'), nil}, {gid('テ'), "ja"}}), "%v", calls)
}

// Labels in too many languages empty the cache of their local forms, once the
// wait that asks for them is answered; the forms of the store's language stay.
@(test)
port__text__glyph_store__the_local_forms_of_label_languages_are_bounded :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture := fixture_make(local(language_rasterizer_create()), .Asynchronous)
	defer fixture_destroy(&fixture)
	wanted := dependencies({'中'})
	ids := make([]Glyph_ID, 8191, context.temp_allocator)
	for &id, i in ids {
		id.code = 0x4E00 + u16(i)
	}
	stack := test_stack(context.temp_allocator)
	// One more form than fits.
	for asked, i in ([2][]Glyph_ID{ids, ids[:2]}) {
		section := section_options_make(1.0, test_stack(), Glyph_Font_Font_PBF, nil)
		defer section_options_destroy(&section)
		language := [2]string{"ja", "zh-Hant"}
		glyph_dependencies_record_section_glyphs(&wanted, &section, language[i], asked)
	}
	answer := fixture_answered(&fixture, wanted)
	defer resolved_glyphs_destroy(&answer)
	glyphs, _ := mln_style.sorted_map_index(&answer.glyphs, glyph_stack_hash(&stack, "ja"))
	if testing.expect(t, glyphs != nil) && testing.expect_value(t, mln_style.sorted_map_len(glyphs), len(ids)) {
		last, _ := mln_style.sorted_map_index(glyphs, ids[len(ids) - 1])
		testing.expect(t, last^ != nil && last^.metrics.advance == 25)
	}
	languages := mln_style.sorted_map_values(&fixture_glyphs(&fixture).entries)[0].local.keys
	testing.expectf(t, len(languages) == 1 && languages[0] == nil, "%v", languages)
}

// A range still loading holds its request open, so whatever drops the range
// cancels it: an eviction, another glyphs URL, other font faces, and the
// store's own destruction.
@(test)
port__text__glyph_store__what_drops_a_loading_range_cancels_its_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		name:    string,
		destroy: proc(fixture_: ^Fixture),
	}
	cases := [?]Case {
		{"evict", evict_all},
		{"set_url", proc(fixture_: ^Fixture) {glyph_store_set_url(fixture_glyphs(fixture_), FAKE_GLYPHS)}},
		{"set_font_faces", proc(fixture_: ^Fixture) {
				set_face(fixture_, face_of(font_face(), "Test Stack", "test://face.ttf", {}))
			}},
		{"destroy", fixture_destroy},
	}
	for case_ in cases {
		fixture := fixture_make({}, .Manual)
		defer if fixture.store != nil {
			fixture_destroy(&fixture)
		}
		file_source := support.arc_clone(fixture.file_source)
		defer support.arc_release(file_source)
		glyph_store_set_url(fixture_glyphs(&fixture), GLYPHS)
		fixture_request(&fixture, dependencies({'a'}))
		held := stub_file_source_cancelled(file_source)
		defer stub_file_source_resources_destroy(&held)
		testing.expectf(t, len(held) == 0, "%s: the store holds the request", case_.name)

		case_.destroy(&fixture)

		cancelled := stub_file_source_cancelled(file_source)
		defer stub_file_source_resources_destroy(&cancelled)
		testing.expectf(t, len(cancelled) == 1, "%s: %d cancelled", case_.name, len(cancelled))
	}
}

// Tests against an oracle, the program whose results the hashes here are of.
//
// `port__text__glyph_store__scripts_match_rust` drives a glyph store with
// pseudo-random scripts: waits that resolve again and again, answers of every
// kind, late, repeated and to dropped requests, a thread pool that runs now and
// then, other URLs, faces and languages, and evictions. Each script mixes into
// one hash all that the store reports, answers and asks of its hosts, and the
// counts that its caches keep. The oracle printed a hash for each group of scripts.
// Since then the store asks once for a font file that several font stacks name; but
// for that, this tree's hashes are the oracle's.

SCRIPT_GROUPS :: [4]u64{0x4604cdd180384263, 0x6e8dd02cd3b05f4a, 0x2a421b47b208d422, 0x2c5efdce88626cd7}

SCRIPTS_PER_GROUP :: 400

// The generator that the oracle draws from too.
Script_Rng :: distinct u64

rng_next :: proc(r: ^Script_Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

rng_below :: proc(r: ^Script_Rng, n: u64) -> u64 {
	return (rng_next(r) >> 20) % n
}

// Splitmix64's `index`th output, so that no script draws another's numbers.
script_seed :: proc(index: u64) -> u64 {
	z := (index + 1) * 0x9e3779b97f4a7c15
	z = (z ~ z >> 30) * 0xbf58476d1ce4e5b9
	z = (z ~ z >> 27) * 0x94d049bb133111eb
	return z ~ z >> 31
}

// What everything of a script is mixed into.
Script_Log :: struct {
	hash: u64,
}

mix :: proc(log_: ^Script_Log, value: u64) {
	h := (log_.hash ~ value) * 0x100000001b3
	log_.hash = h ~ (h >> 29)
}

mix_text :: proc(log_: ^Script_Log, text: string) {
	mix(log_, u64(len(text)))
	for i in 0 ..< len(text) {
		mix(log_, u64(text[i]))
	}
}

mix_chars :: proc(log_: ^Script_Log, text: []rune) {
	mix(log_, u64(len(text)))
	for c_ in text {
		mix(log_, u64(c_))
	}
}

mix_stack :: proc(log_: ^Script_Log, stack: ^Font_Stack) {
	mix(log_, u64(len(stack)))
	for name in stack {
		mix_text(log_, name)
	}
}

mix_id :: proc(log_: ^Script_Log, id: Glyph_ID) {
	mix(log_, u64(id.code) | u64(u16(id.font)) << 16)
}

mix_range :: proc(log_: ^Script_Log, range: Glyph_Range) {
	mix(log_, u64(range.first) | u64(range.second) << 16 | u64(u16(range.font)) << 32)
}

mix_ranges :: proc(log_: ^Script_Log, ranges: ^Glyph_Ranges) {
	items := mln_style.sorted_set_iter(ranges)
	mix(log_, u64(len(items)))
	for &item in items {
		mix_stack(log_, &item.font_stack)
		mix_range(log_, item.range)
	}
}

mix_glyph :: proc(log_: ^Script_Log, glyph: ^Glyph) {
	mix_id(log_, glyph.id)
	m := &glyph.metrics
	size := glyph_bitmap_size(&glyph.bitmap)
	mix(log_, u64(m.width) | u64(m.height) << 32)
	mix(log_, u64(transmute(u32)m.left) | u64(transmute(u32)m.top) << 32)
	mix(log_, u64(m.advance) | u64(m.texture_scale == 2.0) << 32)
	mix(log_, u64(size.width) | u64(size.height) << 32)
	for b in glyph_bitmap_data(&glyph.bitmap) {
		mix(log_, u64(b))
	}
}

mix_language :: proc(log_: ^Script_Log, language: Maybe(string)) -> u32 {
	tag, ok := language.?
	mix_text(log_, tag if ok else "-")
	return u32(len(tag)) if ok else 0
}

mix_error :: proc(log_: ^Script_Log, err: mln_style.Error) {
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	mix_text(log_, strings.to_string(b))
}

script_coverage :: proc(seed: u32, allocator: runtime.Allocator) -> mln_style.Alpha_Image {
	pixels: [16]u8
	for &pixel, i in pixels {
		pixel = u8((seed * 17 + u32(i) * 31) & 0xff)
	}
	image, err := mln_style.bitmap_image_from_slice(mln_style.Exclusive, {4, 4}, pixels[:], allocator)
	fmt.assertf(err == .None, "the coverage fills the bitmap: %v", err)
	return image
}

Script_Engine :: struct {
	using arc:        support.Arc,
	font_face_engine: Font_Face_Engine,
	log:              ^Script_Log, // Borrowed: valid until the script ends.
	background:       bool,
	mode:             int,
	ready:            [dynamic]Ready, // Owned.
}

script_engine_open :: proc(
	engine: ^Font_Face_Engine,
	tag: u64,
	font: Glyph_Font,
	data: Font_Data,
	weight: u16,
	italic: bool,
	allocator: runtime.Allocator,
) -> ^Font_Face_Shaper {
	self := container_of(engine, Script_Engine, "font_face_engine")
	data := data
	defer font_data_destroy(&data)
	mix(self.log, tag)
	mix(self.log, u64(u16(font)) | u64(weight) << 16 | u64(italic) << 32)
	bytes_ := font_data_as_bytes(&data)
	mix_text(self.log, string(bytes_))
	if bytes_[0] == 'x' {
		return nil
	}
	shaper := support.arc_create(Script_Shaper{log = self.log, font = font, kind = bytes_[0]}, allocator)
	shaper.font_face_shaper = {&shaper.arc, &script_shaper_vtable}
	return &shaper.font_face_shaper
}

@(rodata)
script_engine_vtable := Font_Face_Engine_VTable {
	prepare = proc(engine: ^Font_Face_Engine, ready: Ready) {
		self := container_of(engine, Script_Engine, "font_face_engine")
		ready := ready
		mix(self.log, 1)
		switch self.mode {
		case 0:
			support.task_run(&ready, nil)
		case 1:
			append(&self.ready, ready)
		case:
			support.task_run(&ready, "no engine")
		}
	},
	load = proc(
		engine: ^Font_Face_Engine,
		font: Glyph_Font,
		data: Font_Data,
		weight: u16,
		italic: bool,
		allocator: runtime.Allocator,
	) -> ^Font_Face_Shaper {
		return script_engine_open(engine, 2, font, data, weight, italic, allocator)
	},
	supports_background_load = proc(engine: ^Font_Face_Engine) -> bool {
		return container_of(engine, Script_Engine, "font_face_engine").background
	},
	load_background = proc(
		engine: ^Font_Face_Engine,
		font: Glyph_Font,
		data: Font_Data,
		weight: u16,
		italic: bool,
		allocator: runtime.Allocator,
	) -> ^Font_Face_Shaper {
		return script_engine_open(engine, 3, font, data, weight, italic, allocator)
	},
}

Script_Shaper :: struct {
	using arc:        support.Arc,
	font_face_shaper: Font_Face_Shaper,
	log:              ^Script_Log, // Borrowed: valid until the script ends.
	font:             Glyph_Font,
	kind:             u8,
}

@(rodata)
script_shaper_vtable := Font_Face_Shaper_VTable {
	shape = proc(
		shaper: ^Font_Face_Shaper,
		text: []rune,
		direction: Shape_Direction,
		language: Maybe(string),
		shaped: ^Shaped_Text,
	) {
		self := container_of(shaper, Script_Shaper, "font_face_shaper")
		mix(self.log, 4)
		mix(self.log, u64(u16(self.font)))
		mix_chars(self.log, text)
		mix(self.log, u64(direction))
		form := mix_language(self.log, language)
		if self.kind == 'g' {
			// It has the character that the others lack.
			form += 1
		}
		before := len(shaped.glyphs)
		cluster := 0
		for c_, i in text {
			// A mark is one cluster with its base, but for a font that
			// splits letters.
			if self.kind == 's' || (c_ != '\u0301' && c_ != '\u20E3') {
				cluster = i
			}
			id := Glyph_ID {
				code = u16(u32(c_) % 9 + form),
				font = self.font,
			}
			append(&shaped.glyphs, Shaped_Glyph{id = id, cluster = u16(cluster)})
			if self.kind == 's' {
				id.code = 1
				append(&shaped.glyphs, Shaped_Glyph{id = id, cluster = u16(cluster)})
			}
		}
		if direction == .Right_To_Left {
			slice.reverse(shaped.glyphs[before:])
		}
		advance := f32(24.0) if direction == .Top_To_Bottom else 10.0
		for &glyph, i in shaped.glyphs[before:] {
			glyph.adjust = {f32(i), f32(glyph.id.code), advance}
		}
	},
	glyph_of = proc(shaper: ^Font_Face_Shaper, c_: rune) -> (glyph: Glyph_ID, ok: bool) {
		self := container_of(shaper, Script_Shaper, "font_face_shaper")
		mix(self.log, 10)
		mix(self.log, u64(c_))
		if u32(c_) % 5 == 0 {
			return
		}
		return {code = u16(u32(c_) % 11), font = self.font}, true
	},
	rasterize_sdf_batch = proc(shaper: ^Font_Face_Shaper, ids: []Glyph_ID, allocator: runtime.Allocator) -> []Glyph {
		return rasterize_each(shaper, ids, allocator, script_shaper_rasterize)
	},
}

// The coverage of the script's glyph as a distance field.
script_shaper_rasterize :: proc(shaper: ^Font_Face_Shaper, glyph_id: Glyph_ID, allocator: runtime.Allocator) -> Glyph {
	self := container_of(shaper, Script_Shaper, "font_face_shaper")
	mix(self.log, 5)
	mix_id(self.log, glyph_id)
	code := u32(glyph_id.code)
	glyph := Glyph {
		id = glyph_id,
		metrics = {
			width = 2 + code % 3,
			height = 2,
			left = f32(code),
			top = -1.0,
			advance = 5 + code,
			texture_scale = 2.0 if code % 2 == 1 else 1.0,
		},
		bitmap = script_coverage(code + u32(u16(glyph_id.font)), allocator),
	}
	return to_sdf(glyph, allocator)
}

Script_Rasterizer :: struct {
	using arc:              support.Arc,
	local_glyph_rasterizer: Local_Glyph_Rasterizer,
	log:                    ^Script_Log, // Borrowed: valid until the script ends.
}

@(rodata)
script_rasterizer_vtable := Local_Glyph_Rasterizer_VTable {
	rasterize_glyph = proc(
		rasterizer: ^Local_Glyph_Rasterizer,
		font_stack: ^Font_Stack,
		glyph_id: Glyph_ID,
		language: Maybe(string),
		allocator: runtime.Allocator,
	) -> Maybe(Glyph) {
		log_ := container_of(rasterizer, Script_Rasterizer, "local_glyph_rasterizer").log
		mix(log_, 6)
		mix_stack(log_, font_stack)
		mix_id(log_, glyph_id)
		form := mix_language(log_, language)
		code := u32(glyph_id.code)
		if (code + form) % 4 == 0 {
			return nil
		}
		return Glyph {
			id = Glyph_ID{code = 7, font = Glyph_Font_Font_PBF},
			metrics = {
				width = 3,
				height = 1,
				left = 0.5,
				top = 2.0,
				advance = 50 + form,
				texture_scale = 2.0 if code % 2 == 1 else 1.0,
			},
			bitmap = script_coverage(code + form, allocator),
		}
	},
}

script_file :: proc(url: string) -> string {
	switch url {
	case "f200":
		return "font"
	case "f200b":
		return "sfont"
	case "f201":
		return "gfont"
	}
	return "x"
}

// The caller owns the face, which is from `allocator`.
script_face :: proc(
	font: Glyph_Font,
	name, url: string,
	ranges: []mln_style.Font_Face_Range,
	data := "",
	weight := u16(400),
	italic := false,
	allocator := context.allocator,
) -> Font_Face {
	face := font_face_make(name, url, slice.clone_to_dynamic(ranges, allocator), allocator)
	face.font = font
	face.options.weight = weight
	face.options.italic = italic
	if data != "" {
		file := font_data_from_dynamic(slice.clone_to_dynamic(transmute([]u8)data, allocator), allocator)
		face = font_face_with_data(face, file)
	}
	return face
}

Script_Chooser :: struct {
	using arc:    support.Arc,
	font_chooser: Font_Chooser,
	log:          ^Script_Log, // Borrowed: valid until the script ends.
}

@(rodata)
script_chooser_vtable := Font_Chooser_VTable {
	choose = proc(
		chooser: ^Font_Chooser,
		font_stack: ^Font_Stack,
		cluster: []rune,
		allocator: runtime.Allocator,
	) -> (
		face: Font_Face,
		ok: bool,
	) {
		log_ := container_of(chooser, Script_Chooser, "font_chooser").log
		mix(log_, 7)
		mix_stack(log_, font_stack)
		mix_chars(log_, cluster)
		sum: u32
		for c_ in cluster {
			sum += u32(c_)
		}
		switch sum % 4 {
		case 1:
			face = script_face(300, "A", "font://A", {}, "fontA", allocator = allocator)
			ok = true
		case 2:
			face = script_face(301, "B", "font://B", {}, "sB", 700, true, allocator)
			ok = true
		case 3:
			face = script_face(302, "C", "font://C", {}, "x", allocator = allocator)
			ok = true
		}
		return face, ok
	},
}

Script_Request :: struct {
	url:       string, // Owned.
	responder: Responder, // Owned.
}

Script_Source :: struct {
	using arc:   support.Arc,
	file_source: File_Source,
	log:         ^Script_Log, // Borrowed: valid until the script ends.
	pending:     [dynamic]Script_Request, // Owned.
}

@(rodata)
script_source_vtable := File_Source_VTable {
	load = proc(source: ^File_Source, resource: ^Resource, responder: Responder) {
		self := container_of(source, Script_Source, "file_source")
		mix(self.log, 8)
		mix_text(self.log, resource.url)
		append(&self.pending, Script_Request{strings.clone(resource.url), responder})
	},
	can_request = proc(_: ^File_Source, _: ^Resource) -> bool {return true},
}

script_request_destroy :: proc(request: ^Script_Request) {
	delete(request.url)
	responder_destroy(&request.responder)
}

@(rodata)
script_alphabet := [9]rune{'a', 'b', 'd', 'å', 'E', '中', '々', 'テ', 'ở'}
@(rodata)
script_letters := [10]rune{'a', 'b', 'c', ' ', '\u05D0', '\u05D1', '\u062C', '\u0301', '中', '\u20E3'}

// A glyph PBF of the alphabet's characters in a range, but every third.
script_pbf :: proc(first, second, seed: u32) -> [dynamic]u8 {
	varint :: proc(out: ^[dynamic]u8, value: u32) {
		value := value
		for value >= 0x80 {
			append(out, u8(value & 0x7f) | 0x80)
			value >>= 7
		}
		append(out, u8(value))
	}
	stack := make([dynamic]u8, context.temp_allocator)
	for c_ in script_alphabet {
		code := u32(c_)
		if code < first || code > second || (code + seed) % 3 == 0 {
			continue
		}
		glyph := make([dynamic]u8, context.temp_allocator)
		append(&glyph, 0x08)
		varint(&glyph, code)
		append(&glyph, 0x12, 56)
		for i in u32(0) ..< 56 {
			append(&glyph, u8((code * 7 + i * 13 + seed) & 0xff))
		}
		append(&glyph, 0x18, 2, 0x20, 1, 0x28, 3, 0x30, 4, 0x38, u8(10 + (code + seed) % 20))
		append(&stack, 0x1a)
		varint(&stack, u32(len(glyph)))
		append(&stack, ..glyph[:])
	}
	out := make([dynamic]u8)
	append(&out, 0x0a)
	varint(&out, u32(len(stack)))
	append(&out, ..stack[:])
	return out
}

script_answer :: proc(r: ^Script_Rng, url: string) -> Response {
	bytes_: [dynamic]u8
	switch rng_below(r, 9) {
	case 0:
		return response_error(resource_error_make(.Other, "it failed"))
	case 1:
		return response_not_modified()
	case 2:
		return response_no_content()
	case 3:
		bytes_ = slice.clone_to_dynamic(transmute([]u8)string("x corrupt"))
	case 4:
		return response_error(resource_error_make(.Not_Found, "it is missing"))
	case:
		if strings.has_prefix(url, "u") {
			range := url[strings.last_index_byte(url, '/') + 1:]
			dash := strings.index_byte(range, '-')
			first, _ := strconv.parse_uint(range[:dash], 10)
			second, _ := strconv.parse_uint(range[dash + 1:], 10)
			bytes_ = script_pbf(u32(first), u32(second), u32(url[1]))
		} else {
			bytes_ = slice.clone_to_dynamic(transmute([]u8)script_file(url))
		}
	}
	return response_ok(mln_wire.shared_bytes_create(bytes_))
}

// The caller owns the stack.
script_stack :: proc(index: int, allocator := context.allocator) -> Font_Stack {
	stack := make(Font_Stack, allocator)
	add :: proc(stack: ^Font_Stack, names: ..string) {
		for name in names {
			append(stack, strings.clone(name, stack.allocator))
		}
	}
	switch index {
	case 0:
		add(&stack, "S0")
	case 1:
		add(&stack, "S1", "S0")
	case:
		add(&stack, "S2")
	}
	return stack
}

// Asks for `ids`, which it takes ownership of, of the stack `index` in
// `language`.
script_ask :: proc(deps: ^Glyph_Dependencies, index: int, language: Maybe(string), ids: Glyph_I_Ds) {
	fonts := script_stack(index)
	key := glyph_stack_hash(&fonts, language)
	request := Glyph_Request {
		fonts    = fonts,
		language = maybe_string_clone(language, context.allocator),
		ids      = ids,
	}
	mln_style.sorted_map_insert(&deps.glyphs, key, request)
}

script_language :: proc(r: ^Script_Rng) -> Maybe(string) {
	languages := [4]Maybe(string){nil, nil, "ja", "zh"}
	return languages[rng_below(r, 4)]
}

// The caller owns the key.
script_key :: proc(font: Glyph_Font, orientation: Text_Orientation, language: Maybe(string)) -> Shape_Requests_Key {
	key := Shape_Requests_Key{font, orientation, language}
	return shape_requests_key_clone(&key)
}

script_dependencies :: proc(r: ^Script_Rng) -> Glyph_Dependencies {
	deps := glyph_dependencies_default()
	if rng_below(r, 60) == 0 {
		first := int(rng_below(r, 3)) * 5000
		texts := shape_requests_texts_default()
		for i in first ..< first + 5000 {
			text := make([dynamic]rune)
			for c_ in fmt.tprintf("%d", i) {
				append(&text, c_)
			}
			mln_style.sorted_map_insert(&texts, text, {})
		}
		types := shape_requests_stack_default()
		mln_style.sorted_map_insert(&types, Shape_Requests_Key{200, .Horizontal, nil}, texts)
		mln_style.sorted_map_insert(&deps.shapes, script_stack(0), types)
		return deps
	}
	if rng_below(r, 3) == 0 {
		// Little, so that waits that overlap ask for the same.
		index := int(rng_below(r, 2))
		characters := [3]rune{'a', '中', 'テ'}
		ids := glyph_i_ds_default()
		mln_style.sorted_map_insert(&ids, glyph_id_from_char(characters[rng_below(r, 3)]) or_else {}, 0)
		language := script_language(r)
		script_ask(&deps, index, language, ids)
		if rng_below(r, 2) == 0 {
			fonts := [2]Glyph_Font{GLYPH_FONT_SYSTEM, 200}
			font := fonts[rng_below(r, 2)]
			labels := [3]string{"ab", "a \u05D0\u062C", "c\u0301"}
			text := make([dynamic]rune)
			for c_ in labels[rng_below(r, 3)] {
				append(&text, c_)
			}
			texts := shape_requests_texts_default()
			mln_style.sorted_map_insert(&texts, text, {})
			types := shape_requests_stack_default()
			mln_style.sorted_map_insert(&types, script_key(font, .Horizontal, language), texts)
			mln_style.sorted_map_insert(&deps.shapes, script_stack(index), types)
		}
		return deps
	}
	for index in 0 ..< 3 {
		for language in ([3]Maybe(string){nil, "ja", "zh"}) {
			if rng_below(r, 2 if language == nil else 6) != 0 {
				continue
			}
			ids := glyph_i_ds_default()
			for c_ in script_alphabet {
				if rng_below(r, 4) == 0 {
					mln_style.sorted_map_insert(&ids, glyph_id_from_char(c_) or_else {}, 0)
				}
			}
			for id in Glyph_Font(200) ..< Glyph_Font(204) {
				if rng_below(r, 6) == 0 {
					mln_style.sorted_map_insert(&ids, Glyph_ID{code = 0, font = id}, 0)
				}
				if rng_below(r, 12) == 0 {
					mln_style.sorted_map_insert(&ids, Glyph_ID{code = 3, font = id}, 0)
				}
			}
			script_ask(&deps, index, language, ids)
		}
		types := shape_requests_stack_default()
		for font in ([4]Glyph_Font{GLYPH_FONT_SYSTEM, 200, 201, 203}) {
			for orientation in ([2]Text_Orientation{.Horizontal, .Upright}) {
				if rng_below(r, 8) != 0 {
					continue
				}
				texts := shape_requests_texts_default()
				count := 1 + rng_below(r, 3)
				for _ in 0 ..< count {
					text := make([dynamic]rune)
					length := 1 + rng_below(r, 6)
					for _ in 0 ..< length {
						append(&text, script_letters[rng_below(r, 10)])
					}
					mln_style.sorted_map_insert(&texts, text, {})
				}
				mln_style.sorted_map_insert(&types, script_key(font, orientation, script_language(r)), texts)
			}
		}
		if mln_style.sorted_map_is_empty(&types) {
			mln_style.sorted_map_destroy(&types)
		} else {
			mln_style.sorted_map_insert(&deps.shapes, script_stack(index), types)
		}
	}
	return deps
}

// The caller owns the faces.
script_font_faces :: proc(r: ^Script_Rng) -> ^Shared_Font_Faces {
	faces: []Font_Face
	switch rng_below(r, 7) {
	case 0:
		return nil
	case 1:
		faces = {script_face(200, "S0", "f200", {{0, 0xFFFF}})}
	case 2:
		faces = {
			script_face(200, "", "f200", {{0x61, 0x9FFF}}),
			script_face(201, "", "f201", {{0x3000, 0x3005}, {0x61, 0x64}}),
		}
	case 3:
		faces = {
			script_face(200, "S0", "f200b", {{0x61, 0x61}}),
			script_face(202, "", "", {{0, 0xFFFF}}, "font"),
			script_face(300, "", "", {}, "gfont"),
		}
	case 4:
		faces = {script_face(202, "", "", {{0, 0xFFFF}}, "x"), script_face(201, "", "", {{0, 0xFFFF}})}
	case 5:
	case:
		faces = {
			script_face(GLYPH_FONT_SYSTEM, "", "f200", {{0, 0xFFFF}}),
			script_face(201, "", "f201", {{0, 0xFFFF}}, "", 600, true),
		}
	}
	return shared_font_faces_create(slice.clone_to_dynamic(faces))
}

// Mixes in what a wait asks for, so that a script that strays shows it.
mix_dependencies :: proc(log_: ^Script_Log, deps: ^Glyph_Dependencies) {
	for hash, i in deps.glyphs.keys {
		request := &deps.glyphs.values[i]
		mix(log_, u64(hash))
		mix_stack(log_, &request.fonts)
		mix_language(log_, request.language)
		for id in mln_style.sorted_map_keys(&request.ids) {
			mix_id(log_, id)
		}
	}
	for &stack, i in deps.shapes.keys {
		mix_stack(log_, &stack)
		types := mln_style.sorted_map_iter(&deps.shapes.values[i])
		for key, texts in mln_style.sorted_map_iter_next(&types) {
			mix(log_, u64(u16(key.font)) | u64(key.orientation == .Upright) << 16)
			mix_language(log_, key.language)
			for text in mln_style.sorted_map_keys(texts) {
				mix_chars(log_, text[:])
			}
		}
	}
}

mix_resolved :: proc(log_: ^Script_Log, resolved: ^Resolved_Glyphs) {
	mix(log_, u64(mln_style.sorted_map_len(&resolved.glyphs)))
	stacks := mln_style.sorted_map_iter(&resolved.glyphs)
	for hash, glyphs in mln_style.sorted_map_iter_next(&stacks) {
		mix(log_, u64(hash))
		mix(log_, u64(mln_style.sorted_map_len(glyphs)))
		it := mln_style.sorted_map_iter(glyphs)
		for id, glyph in mln_style.sorted_map_iter_next(&it) {
			mix_id(log_, id)
			mix(log_, u64(glyph^ != nil))
			if glyph^ != nil {
				mix_glyph(log_, glyph^)
			}
		}
	}
	mix(log_, u64(mln_style.sorted_map_len(&resolved.shaping)))
	for &stack, i in resolved.shaping.keys {
		mix_stack(log_, &stack)
		types := mln_style.sorted_map_iter(&resolved.shaping.values[i])
		for key, texts in mln_style.sorted_map_iter_next(&types) {
			mix(log_, u64(u16(key.font)) | u64(key.orientation == .Upright) << 16)
			mix_language(log_, key.language)
			it := mln_style.sorted_map_iter(texts)
			for text, shaped in mln_style.sorted_map_iter_next(&it) {
				mix_chars(log_, text[:])
				mix(log_, u64(len(shaped^.glyphs)))
				for glyph in shaped^.glyphs {
					adjust := glyph.adjust
					mix_id(log_, glyph.id)
					mix(log_, u64(glyph.cluster))
					mix(log_, u64(transmute(u32)adjust.x_offset) | u64(transmute(u32)adjust.y_offset) << 32)
					mix(log_, u64(transmute(u32)adjust.advance))
				}
			}
		}
	}
	mix_ranges(log_, &resolved.failed)
}

// Mixes in, and drops, what the store reported.
mix_reports :: proc(log_: ^Script_Log, store: ^Glyph_Store) {
	recovered := glyph_store_take_recovered(store)
	defer mln_style.sorted_set_destroy(&recovered)
	mix_ranges(log_, &recovered)
	events := take_all(&store.events)
	defer delete(events)
	mix(log_, u64(len(events)))
	for &event in events {
		#partial switch &e in event {
		case Renderer_Event_Glyphs_Requested:
			mix(log_, 20)
			mix_stack(log_, &e.font_stack)
			mix_range(log_, e.range)
		case Renderer_Event_Glyphs_Loaded:
			mix(log_, 21)
			mix_stack(log_, &e.font_stack)
			mix_range(log_, e.range)
		case Renderer_Event_Glyphs_Error:
			mix(log_, 22)
			mix_stack(log_, &e.font_stack)
			mix_range(log_, e.range)
			mix_error(log_, e.error)
		case Renderer_Event_Resource_Error:
			mix(log_, 23)
			mix_error(log_, mln_style.Error(e))
		case:
			mix(log_, 24)
		}
		renderer_event_destroy(&event)
	}
}

Script_Wait :: struct {
	deps: Glyph_Dependencies, // Owned.
	wait: Glyph_Wait, // Owned.
}

script_wait_destroy :: proc(self: ^Script_Wait) {
	glyph_dependencies_destroy(&self.deps)
	glyph_wait_destroy(&self.wait)
}

script :: proc(seed: u64) -> u64 {
	rng := Script_Rng(seed)
	r := &rng
	log_ := Script_Log{0xcbf29ce484222325}
	background := rng_below(r, 3) == 0
	modes := [5]int{0, 0, 1, 1, 2}
	mode := modes[rng_below(r, 5)]
	engine := support.arc_create(
		Script_Engine{log = &log_, background = background, mode = mode, ready = make([dynamic]Ready)},
		proc(self: ^Script_Engine) {
			for &ready in self.ready {
				support.task_discard(&ready)
			}
			delete(self.ready)
		},
	)
	engine.font_face_engine = {&engine.arc, &script_engine_vtable}
	defer support.arc_release(engine)
	local := Local_Glyphs {
		ideographs = rng_below(r, 2) == 0,
	}
	if rng_below(r, 2) == 0 {
		chooser := support.arc_create(Script_Chooser{log = &log_})
		chooser.font_chooser = {&chooser.arc, &script_chooser_vtable}
		local.chooser = &chooser.font_chooser
	}
	if rng_below(r, 2) == 0 {
		rasterizer := support.arc_create(Script_Rasterizer{log = &log_})
		rasterizer.local_glyph_rasterizer = {&rasterizer.arc, &script_rasterizer_vtable}
		local.rasterizer = &rasterizer.local_glyph_rasterizer
	}
	wake := support.arc_closure_create(&log_, proc(env: rawptr) {mix((^^Script_Log)(env)^, 9)})
	pool := pool_local()
	defer pool_destroy(&pool)
	source := support.arc_create(
		Script_Source{log = &log_, pending = make([dynamic]Script_Request)},
		proc(self: ^Script_Source) {
			support.destroy_list(&self.pending, script_request_destroy)
		},
	)
	source.file_source = {&source.arc, &script_source_vtable}
	defer support.arc_release(source)
	store := glyph_store_make(
		local,
		support.arc_create(glyph_cache_default(), glyph_cache_destroy),
		task_group_make(&pool),
		font_face_engine_retain(&engine.font_face_engine),
		support.arc_clone(wake),
	)
	defer glyph_store_destroy(&store)
	inbox := inbox_make(wake)
	defer inbox_destroy(&inbox)
	waits: [3]Maybe(Script_Wait)
	defer for &wait in waits {
		if held, ok := &wait.?; ok {
			script_wait_destroy(held)
		}
	}

	for _ in 0 ..< 80 {
		defer free_all(context.temp_allocator)
		op := rng_below(r, 32)
		mix(&log_, 100 + op)
		switch op {
		case 0 ..= 9:
			slot := rng_below(r, 3)
			if waits[slot] == nil {
				deps := script_dependencies(r)
				mix_dependencies(&log_, &deps)
				waits[slot] = Script_Wait{deps, glyph_wait_default()}
			}
			from := &source.file_source if rng_below(r, 12) != 0 else nil
			wait := &waits[slot].?
			resolved, ok := glyph_store_resolve(&store, &wait.deps, &wait.wait, from, &inbox.sender, .Text)
			mix(&log_, u64(ok))
			if ok {
				mix_resolved(&log_, &resolved)
				resolved_glyphs_destroy(&resolved)
				script_wait_destroy(wait)
				waits[slot] = nil
			}
		case 10 ..= 16:
			if count := len(source.pending); count > 0 {
				i := int(rng_below(r, u64(count)))
				request := source.pending[i]
				ordered_remove(&source.pending, i)
				responder_send(&request.responder, script_answer(r, request.url))
				mix(&log_, u64(responder_is_cancelled(&request.responder)))
				if rng_below(r, 3) == 0 {
					append(&source.pending, request)
				} else {
					script_request_destroy(&request)
				}
			}
		case 17 ..= 19:
			pool_run_all(&pool)
		case 20 ..= 24:
			count := rng_below(r, 6)
			for _ in 0 ..< count {
				event := inbox_next(&inbox) or_break
				#partial switch &e in event {
				case Tile_Event_Glyphs:
					mix(&log_, e.id)
					result := e.result
					e.result = {}
					glyph_store_take_response(&store, &e.font_stack, e.range, e.id, result)
				case Tile_Event_Device_Fonts:
					faces := e.faces
					e.faces = nil
					glyph_store_take_device_fonts(&store, &e.font_stack, faces)
				case:
				}
				tile_event_destroy(&event)
			}
		case 25:
			glyph_store_update(&store)
		case 26:
			urls := [3]string{"", "u1/{fontstack}/{range}", "u2/{range}"}
			glyph_store_set_url(&store, urls[rng_below(r, 3)])
		case 27:
			languages := [3]Maybe(string){nil, "ja", "zh-Hant"}
			glyph_store_set_language(&store, languages[rng_below(r, 3)])
		case 28:
			glyph_store_set_font_faces(&store, script_font_faces(r))
		case 29:
			keep := mln_style.sorted_set_make(Font_Stack, font_stack_destroy, font_stack_cmp)
			for index in 0 ..< 3 {
				if rng_below(r, 2) == 0 {
					mln_style.sorted_set_insert(&keep, script_stack(index))
				}
			}
			glyph_store_evict(&store, &keep)
			mln_style.sorted_set_destroy(&keep)
		case 30:
			result: Maybe(string)
			if rng_below(r, 4) == 0 {
				result = "no font"
			}
			readies := engine.ready
			engine.ready = make([dynamic]Ready)
			for &ready in readies {
				support.task_run(&ready, result)
			}
			delete(readies)
		case:
			mix_reports(&log_, &store)
		}
		mix(&log_, store.revision)
		mix(&log_, store.shaping_revision)
		mix(&log_, store.requests)
		mix(&log_, store.failures)
		mix(&log_, u64(mln_style.sorted_map_len(&store.entries)))
		mix(&log_, u64(store.shape_cache.texts))
		mix(&log_, u64(len(store.face_glyphs)))
		mix(&log_, u64(len(store.device_faces)))
		mix(&log_, u64(len(store.deferred_responses)))
		mix(&log_, u64(mln_style.sorted_map_len(&store.shapers)))
		cancelled := u64(0)
		for &request in source.pending {
			cancelled += u64(responder_is_cancelled(&request.responder))
		}
		mix(&log_, cancelled)
	}
	mix_reports(&log_, &store)
	return log_.hash
}

@(test)
port__text__glyph_store__scripts_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	hashes: [4]u64
	for &hash, group in hashes {
		for index in 0 ..< SCRIPTS_PER_GROUP {
			hash = (hash ~ script(script_seed(u64(group * SCRIPTS_PER_GROUP + index)))) * 0x100000001b3
		}
	}
	testing.expectf(t, hashes == SCRIPT_GROUPS, "got %w, not %w", hashes, SCRIPT_GROUPS)
}

// `count` texts from the number `first` on, shaped with the face 200 of the
// stack `index`.
script_numbers :: proc(index, first, count: int) -> Glyph_Dependencies {
	texts := shape_requests_texts_default()
	for i in first ..< first + count {
		text := make([dynamic]rune)
		for c_ in fmt.tprintf("%d", i) {
			append(&text, c_)
		}
		mln_style.sorted_map_insert(&texts, text, {})
	}
	types := shape_requests_stack_default()
	mln_style.sorted_map_insert(&types, Shape_Requests_Key{200, .Horizontal, nil}, texts)
	deps := glyph_dependencies_default()
	mln_style.sorted_map_insert(&deps.shapes, script_stack(index), types)
	return deps
}

// The cache of shaped texts holds 8192: the text after them empties it, and it
// keeps what is shaped from there on, whatever font stack asks.
@(test)
port__text__glyph_store__a_full_shape_cache_starts_over :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	pool := pool_local()
	defer pool_destroy(&pool)
	wake := support.arc_closure_create(int(0), proc(_: rawptr) {})
	store := glyph_store_make(
		{},
		support.arc_create(glyph_cache_default(), glyph_cache_destroy),
		task_group_make(&pool),
		default_engine(),
		support.arc_clone(wake),
	)
	defer glyph_store_destroy(&store)
	inbox := inbox_make(wake)
	defer inbox_destroy(&inbox)
	Case :: struct {
		index, first, count: int,
		cached:              int, // The texts that the cache holds after it.
	}
	// The last asks for the one text held and for as many others as empty the
	// cache once more.
	for case_ in ([]Case{{0, 0, 8192, 8192}, {1, 100, 50, 8192}, {0, 8192, 1, 1}, {0, 8000, 8193, 1}}) {
		deps := script_numbers(case_.index, case_.first, case_.count)
		defer glyph_dependencies_destroy(&deps)
		wait := glyph_wait_default()
		defer glyph_wait_destroy(&wait)
		resolved, ok := glyph_store_resolve(&store, &deps, &wait, nil, &inbox.sender, .Text)
		defer resolved_glyphs_destroy(&resolved)
		testing.expect(t, ok)
		testing.expect_value(t, store.shape_cache.texts, case_.cached)
	}
}

// Two waits that overlap ask for a glyph whose fallback face fails: what the
// rasterizer draws for the first stands in for the second too, which asks no
// host again and names the failed face's range as well.
@(test)
port__text__glyph_store__a_stand_in_answers_the_waits_that_overlap :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	log_: Script_Log
	engine := support.arc_create(Script_Engine{log = &log_, ready = make([dynamic]Ready)})
	engine.font_face_engine = {&engine.arc, &script_engine_vtable}
	defer support.arc_release(engine)
	rasterizer := support.arc_create(Script_Rasterizer{log = &log_})
	rasterizer.local_glyph_rasterizer = {&rasterizer.arc, &script_rasterizer_vtable}
	source := support.arc_create(Script_Source{log = &log_, pending = make([dynamic]Script_Request)})
	source.file_source = {&source.arc, &script_source_vtable}
	defer support.arc_release(source)
	defer delete(source.pending)
	pool := pool_local()
	defer pool_destroy(&pool)
	wake := support.arc_closure_create(int(0), proc(_: rawptr) {})
	store := glyph_store_make(
		{ideographs = true, rasterizer = &rasterizer.local_glyph_rasterizer},
		support.arc_create(glyph_cache_default(), glyph_cache_destroy),
		task_group_make(&pool),
		font_face_engine_retain(&engine.font_face_engine),
		support.arc_clone(wake),
	)
	defer glyph_store_destroy(&store)
	inbox := inbox_make(wake)
	defer inbox_destroy(&inbox)
	faces := slice.clone_to_dynamic([]Font_Face{script_face(201, "", "f201", {{0, 0xFFFF}})})
	glyph_store_set_font_faces(&store, shared_font_faces_create(faces))

	deps := glyph_dependencies_default()
	defer glyph_dependencies_destroy(&deps)
	ids := glyph_i_ds_default()
	glyph_id := glyph_id_from_char('中') or_else {}
	mln_style.sorted_map_insert(&ids, glyph_id, 0)
	script_ask(&deps, 0, nil, ids)
	waits: [2]Glyph_Wait
	for &wait in waits {
		wait = glyph_wait_default()
		_, ok := glyph_store_resolve(&store, &deps, &wait, &source.file_source, &inbox.sender, .Text)
		testing.expect(t, !ok)
	}
	defer for &wait in waits {
		glyph_wait_destroy(&wait)
	}

	if !testing.expect_value(t, len(source.pending), 1) {
		return
	}
	request := pop(&source.pending)
	responder_send(&request.responder, response_error(resource_error_make(.Other, "it failed")))
	script_request_destroy(&request)
	event, arrived := inbox_next(&inbox)
	defer tile_event_destroy(&event)
	if e, ok := &event.(Tile_Event_Glyphs); testing.expect(t, arrived && ok) {
		result := e.result
		e.result = {}
		glyph_store_take_response(&store, &e.font_stack, e.range, e.id, result)
	}

	asked: [2]u64
	for &wait, i in waits {
		resolved, ok := glyph_store_resolve(&store, &deps, &wait, &source.file_source, &inbox.sender, .Text)
		defer resolved_glyphs_destroy(&resolved)
		asked[i] = log_.hash
		if !testing.expect(t, ok) {
			return
		}
		failed := mln_style.sorted_set_iter(&resolved.failed)
		testing.expect(t, len(failed) == 1 && failed[0].range.font == 201, "the answer names the face")
		glyphs := mln_style.sorted_map_values(&resolved.glyphs)
		glyph, _ := mln_style.sorted_map_get(&glyphs[0], glyph_id)
		testing.expect(t, glyph != nil && glyph^ != nil && glyph^.metrics.advance == 50, "the rasterizer's glyph")
	}
	testing.expect(t, asked[0] == asked[1], "the second wait asked a host")
}

// Loads any font as a shaper that maps each character to the glyph of that
// index and calls every glyph a color glyph.
Color_Engine :: struct {
	using arc:        support.Arc,
	font_face_engine: Font_Face_Engine,
	kind:             Color_Engine_Kind,
}

Color_Engine_Kind :: enum {
	Color,
	// It draws its color glyphs as outlines, as a font with paint that can't be
	// drawn does.
	Outline_Fallback,
	// It draws in color and answers nothing about color glyphs.
	Undeclared,
}

@(rodata)
color_engine_vtable := Font_Face_Engine_VTable {
	prepare = letter_engine_prepare,
	load    = color_engine_load,
}

color_engine_load :: proc(
	engine: ^Font_Face_Engine,
	font: Glyph_Font,
	data_: Font_Data,
	_: u16,
	_: bool,
	allocator: runtime.Allocator,
) -> ^Font_Face_Shaper {
	data_ := data_
	font_data_destroy(&data_)
	kind := container_of(engine, Color_Engine, "font_face_engine").kind
	self := support.arc_create(Color_Shaper{font = font, outline_fallback = kind == .Outline_Fallback}, allocator)
	self.font_face_shaper = {
		&self.arc,
		&undeclared_color_shaper_vtable if kind == .Undeclared else &color_shaper_vtable,
	}
	return &self.font_face_shaper
}

Color_Shaper :: struct {
	using arc:        support.Arc,
	font_face_shaper: Font_Face_Shaper,
	font:             Glyph_Font,
	outline_fallback: bool,
}

@(rodata)
color_shaper_vtable := Font_Face_Shaper_VTable {
	shape = color_shaper_shape,
	glyph_of = color_shaper_glyph_of,
	rasterize_sdf_batch = color_shaper_rasterize_batch,
	is_color_glyph = proc(_: ^Font_Face_Shaper, _: Glyph_ID) -> bool {return true},
}

@(rodata)
undeclared_color_shaper_vtable := Font_Face_Shaper_VTable {
	shape               = color_shaper_shape,
	glyph_of            = color_shaper_glyph_of,
	rasterize_sdf_batch = color_shaper_rasterize_batch,
}

color_shaper_rasterize_batch :: proc(
	shaper: ^Font_Face_Shaper,
	ids: []Glyph_ID,
	allocator: runtime.Allocator,
) -> []Glyph {
	return rasterize_each(shaper, ids, allocator, color_shaper_rasterize)
}

color_shaper_shape :: proc(
	shaper: ^Font_Face_Shaper,
	text: []rune,
	_: Shape_Direction,
	_: Maybe(string),
	shaped_: ^Shaped_Text,
) {
	self := container_of(shaper, Color_Shaper, "font_face_shaper")
	for c_, i in text {
		id := Glyph_ID {
			code = u16(c_),
			font = self.font,
		}
		append(&shaped_.glyphs, Shaped_Glyph{id = id, cluster = u16(i), adjust = {advance = 24.0}})
	}
}

color_shaper_glyph_of :: proc(shaper: ^Font_Face_Shaper, c_: rune) -> (glyph_: Glyph_ID, ok: bool) {
	return {code = u16(c_), font = container_of(shaper, Color_Shaper, "font_face_shaper").font}, true
}

// 10×10 red pixels, or the field of the stub's coverage for an engine that falls
// back.
color_shaper_rasterize :: proc(shaper: ^Font_Face_Shaper, id: Glyph_ID, allocator: runtime.Allocator) -> Glyph {
	if container_of(shaper, Color_Shaper, "font_face_shaper").outline_fallback {
		return to_sdf(stub_glyph(id, allocator), allocator)
	}
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {10, 10}, allocator)
	slice.fill(slice.reinterpret([][4]u8, image.data[:]), [4]u8{255, 0, 0, 255})
	return {
		id = id,
		bitmap = image,
		metrics = {width = 10, height = 10, texture_scale = 1.0, paint = GLYPH_PAINT_FIXED},
	}
}

// A store without a glyph URL, on a color engine of `kind`, with one font face
// named `name` that holds its file. The caller owns the fixture.
color_fixture :: proc(kind: Color_Engine_Kind, name: string, response_type: Response_Type) -> Fixture {
	engine := support.arc_create(Color_Engine{kind = kind})
	engine.font_face_engine = {&engine.arc, &color_engine_vtable}
	fixture_ := fixture_with_all({}, response_type, new_glyph_cache(), &engine.font_face_engine)
	set_face(&fixture_, face_of(font_face(), name, "app://color.ttf", {{0, 0xFFFF}}, file_of("font")))
	glyph_store_set_url(fixture_glyphs(&fixture_), "")
	return fixture_
}

// The font face's file and an `a` of it at `scales`. The caller owns them.
color_dependencies :: proc(scales: u8) -> Glyph_Dependencies {
	dependencies_ := glyph_dependencies_default()
	add_glyphs(&dependencies_, test_stack(), Glyph_ID{code = 0, font = font_face()})
	record_color_shape(&dependencies_, {{}, scales})
	return dependencies_
}

// Asks for the font face's shape of an `a`, drawn as `request`.
record_color_shape :: proc(dependencies_: ^Glyph_Dependencies, request: Raster_Request) {
	stack := test_stack()
	defer font_stack_destroy(&stack)
	glyph_dependencies_record_shape(dependencies_, &stack, {font_face(), .Horizontal, nil}, {'a'}, request)
}

// The answer's glyph of `key` of the test stack's color glyphs, or nil.
color_glyph_of :: proc(answer: ^Resolved_Glyphs, key: Color_Glyph_Key) -> ^Glyph {
	glyphs := mln_style.sorted_map_get(&answer.color_glyphs, test_stack_hash()) or_else nil
	if glyphs == nil {
		return nil
	}
	found := mln_style.sorted_map_get(glyphs, key) or_else nil
	return found^ if found != nil else nil
}

test_stack_hash :: proc() -> Font_Stack_Hash {
	stack := test_stack()
	defer font_stack_destroy(&stack)
	return font_stack_hash(&stack)
}

// The pages of a tile with the glyphs of `answer` and no images.
pack_answer :: proc(atlas: ^Dynamic_Texture_Atlas, answer: ^Resolved_Glyphs) -> (Glyph_Page, Image_Page) {
	none: Image_Map
	return dynamic_texture_atlas_pack_tile(atlas, &answer.glyphs, &answer.color_glyphs, &none, &none)
}

@(test)
text__glyph_store__tests__a_shaped_run_returns_each_palette_at_its_requested_scales :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture_ := color_fixture(.Color, "Test Stack", .Synchronous)
	defer fixture_destroy(&fixture_)
	wanted := color_dependencies(1)
	// The CPAL entry 2 in the first channel.
	palette := Palette_Indices{{3, 0, 0}}
	for scale in ([?]u8{2, 4}) {
		record_color_shape(&wanted, {palette, scale})
	}
	answer := fixture_answered(&fixture_, wanted)
	defer resolved_glyphs_destroy(&answer)
	stack := test_stack_hash()
	id := Glyph_ID{'a', font_face()}
	plain := mln_style.sorted_map_get(&answer.color_glyphs, stack) or_else nil
	tinted := mln_style.sorted_map_get(&answer.color_glyphs, palette_indices_stack(palette, stack)) or_else nil
	if !testing.expect(t, plain != nil && tinted != nil, "the glyphs of each palette") {
		return
	}
	for scale, i in ([3]u8{1, 2, 4}) {
		testing.expect_value(t, mln_style.sorted_map_contains_key(plain, Color_Glyph_Key{id, scale}), i == 0)
		testing.expect_value(t, mln_style.sorted_map_contains_key(tinted, Color_Glyph_Key{id, scale}), i != 0)
	}
}

@(test)
text__glyph_store__tests__color_glyph_outline_fallback_stays_scale_scoped :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture_ := color_fixture(.Outline_Fallback, "Test Stack", .Synchronous)
	defer fixture_destroy(&fixture_)
	answer := fixture_answered(&fixture_, color_dependencies(2))
	defer resolved_glyphs_destroy(&answer)
	stack := test_stack_hash()
	id := Glyph_ID{'a', font_face()}
	if monochrome, has_stack := mln_style.sorted_map_get(&answer.glyphs, stack); has_stack {
		testing.expect(t, !mln_style.sorted_map_contains_key(monochrome, id), "the fallback serves every scale")
	}
	fallback := color_glyph_of(&answer, {id, 2})
	if !testing.expect(t, fallback != nil, "the fallback of the scale") {
		return
	}
	testing.expect(t, !glyph_paint_is_color(fallback.metrics.paint) && !glyph_bitmap_is_color(&fallback.bitmap))

	// It packs onto the alpha page, for the scale that was asked alone.
	atlas := dynamic_texture_atlas_make(512)
	defer dynamic_texture_atlas_destroy(&atlas)
	glyph_page, image_page := pack_answer(&atlas, &answer)
	defer glyph_page_destroy(&glyph_page)
	defer image_page_destroy(&image_page)
	placed := glyph_positions_for_stack(&glyph_page.positions, stack)
	position, found := stack_glyphs_lookup(placed, id, 2)
	testing.expect(t, found && !glyph_paint_is_color(position.metrics.paint))
	testing.expect(t, position.rect.w > 0 && position.rect.h > 0)
	testing.expect(t, !stack_glyphs_has_glyph(placed, id, 4), "the fallback at 2x answers a request at 4x")
}

when FEATURE_FONT_FACE_SHAPER {
	@(test)
	text__glyph_store__tests__tiles_share_the_atlas_bin_of_a_local_color_fallback :: proc(t: ^testing.T) {
		testkit.begin(t)
		fixture_ := fixture_make({}, .Synchronous)
		defer fixture_destroy(&fixture_)
		font := #load("../upstream/crates/core/engine/tests/fixtures/colr-mvg.ttf") // lint: load-path (the font of the color font tests)
		ranges := slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0, 0xFFFF}})
		face := font_face_with_data(
			font_face_fallback("app://color.ttf", ranges),
			font_data_from_dynamic(slice.clone_to_dynamic(font)),
		)
		set_face(&fixture_, face)
		glyph_store_set_url(fixture_glyphs(&fixture_), "")

		atlas := dynamic_texture_atlas_make(512)
		defer dynamic_texture_atlas_destroy(&atlas)
		glyph_pages: [2]Glyph_Page
		image_pages: [2]Image_Page
		rects: [2]Rect_U16
		for i in 0 ..< 2 {
			answer := fixture_answered(&fixture_, dependencies({'V'}))
			defer resolved_glyphs_destroy(&answer)
			glyph_pages[i], image_pages[i] = pack_answer(&atlas, &answer)
			placed := glyph_positions_for_stack(&glyph_pages[i].positions, test_stack_hash())
			position, found := stack_glyphs_lookup(placed, gid('V'), DEFAULT_COLOR_SCALE)
			testing.expect(t, found && glyph_paint_is_color(position.metrics.paint))
			rects[i] = position.rect
		}
		testing.expect_value(t, image_pages[0].lease.page, image_pages[1].lease.page)
		testing.expect_value(t, rects[0], rects[1])
		for i in 0 ..< 2 {
			glyph_page_destroy(&glyph_pages[i])
			image_page_destroy(&image_pages[i])
		}
	}
}

@(test)
text__glyph_store__tests__pbf_recovery_clears_color_stand_in_and_uses_recovered_pbf_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture_ := color_fixture(.Color, "", .Asynchronous)
	defer fixture_destroy(&fixture_)
	glyph_store_set_url(fixture_glyphs(&fixture_), GLYPHS)

	// The range fails, and the fallback face stands in for it.
	fixture_respond(&fixture_, FAILS)
	first := fixture_answered(&fixture_, dependencies({'a'}))
	defer resolved_glyphs_destroy(&first)
	testing.expect(t, color_glyph_of(&first, {gid('a'), DEFAULT_COLOR_SCALE}) != nil, "the stand-in")

	// Once the range loads, its glyph replaces the stand-in.
	fixture_respond(&fixture_, serve(GLYPHS))
	second := fixture_answered(&fixture_, dependencies({'a'}))
	defer resolved_glyphs_destroy(&second)
	if colors, has_stack := mln_style.sorted_map_get(&second.color_glyphs, test_stack_hash()); has_stack {
		testing.expect(t, mln_style.sorted_map_is_empty(colors), "the stand-in is still there")
	}
	testing.expect(t, !glyph_paint_is_color(expect_glyph(&second, 'a', "the range's glyph").metrics.paint))
}

@(test)
text__glyph_store__tests__color_glyph_cache_evicts_least_recently_used_entries_within_byte_budget :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// A strong reference to a glyph of `pixels` RGBA pixels.
	row_of :: proc(pixels: u32) -> ^Glyph {
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, {pixels, 1})
		return support.arc_create(Glyph{bitmap = image, metrics = {paint = GLYPH_PAINT_FIXED}}, glyph_destroy)
	}
	keys: [3]Font_Face_Shaper_Color_Request
	for &key, i in keys {
		key = {
			id    = {1, font_face()},
			scale = 1 << uint(i),
		}
	}

	// Each glyph has 200 bytes, so that two fit.
	cache := bitmap_cache_make(Font_Face_Shaper_Color_Request, 400)
	defer bitmap_cache_destroy(&cache)
	bitmap_cache_insert(&cache, keys[0], row_of(50))
	bitmap_cache_insert(&cache, keys[1], row_of(50))
	testing.expect_value(t, len(cache.entries), 2)
	testing.expect_value(t, cache.bytes, 400)

	// The use of the first makes the second the least recently used.
	hit := bitmap_cache_get(&cache, keys[0])
	testing.expect(t, hit != nil)
	support.arc_release(hit)
	bitmap_cache_insert(&cache, keys[2], row_of(50))
	testing.expect_value(t, len(cache.entries), 2)
	testing.expect_value(t, cache.bytes, 400)
	testing.expect(t, keys[0] in cache.entries && keys[1] not_in cache.entries && keys[2] in cache.entries)

	// Empty glyphs count too, so that the budget bounds their number.
	small := bitmap_cache_make(Font_Face_Shaper_Color_Request, 128)
	defer bitmap_cache_destroy(&small)
	for key in keys {
		bitmap_cache_insert(&small, key, support.arc_create(Glyph{}, glyph_destroy))
	}
	testing.expect_value(t, len(small.entries), 2)
	testing.expect_value(t, small.bytes, 128)
	testing.expect(t, keys[0] not_in small.entries)

	cache.budget = 200
	bitmap_cache_evict_excess(&cache)
	testing.expect_value(t, len(cache.entries), 1)
	testing.expect_value(t, cache.bytes, 200)
	testing.expect(t, keys[2] in cache.entries)
}

// A tile whose color glyphs exceed the cache's budget gets every one of them.
@(test)
text__glyph_store__tests__color_glyph_resolve_returns_complete_batch_even_when_exceeding_cache_budget :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture_ := color_fixture(.Color, "Test Stack", .Synchronous)
	defer fixture_destroy(&fixture_)
	// One 10×10 RGBA image fits, and the tile needs three scales.
	glyph_store_set_color_cache_budget(fixture_glyphs(&fixture_), 400)
	answer := fixture_answered(&fixture_, color_dependencies(1 | 2 | 4))
	defer resolved_glyphs_destroy(&answer)
	for scale in ([?]u8{1, 2, 4}) {
		testing.expectf(t, color_glyph_of(&answer, {{'a', font_face()}, scale}) != nil, "scale %d", scale)
	}
}

// A shaper that answers nothing about color glyphs and draws one in color in a batch
// has it on the RGBA page.
@(test)
text__glyph_store__tests__a_color_glyph_in_a_default_scale_batch_packs_onto_the_rgba_page :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture_ := color_fixture(.Undeclared, "Test Stack", .Synchronous)
	defer fixture_destroy(&fixture_)
	answer := fixture_answered(&fixture_, color_dependencies(2))
	defer resolved_glyphs_destroy(&answer)
	atlas := dynamic_texture_atlas_make(512)
	defer dynamic_texture_atlas_destroy(&atlas)
	glyph_page, image_page := pack_answer(&atlas, &answer)
	defer glyph_page_destroy(&glyph_page)
	defer image_page_destroy(&image_page)
	placed := glyph_positions_for_stack(&glyph_page.positions, test_stack_hash())
	position, found := stack_glyphs_lookup(placed, {'a', font_face()}, 2)
	testing.expect(t, found && glyph_paint_is_color(position.metrics.paint))
	testing.expect(t, position.rect.w > 0 && position.rect.h > 0)
	testing.expect_value(t, len(image_page.lease.texture_handles), 1)
}

// Loads fonts of which only `primary` lacks the combining acute accent.
Mark_Engine :: struct {
	using arc:        support.Arc,
	font_face_engine: Font_Face_Engine,
	primary:          Glyph_Font,
}

@(rodata)
mark_engine_vtable := Font_Face_Engine_VTable {
	prepare = letter_engine_prepare,
	load = proc(
		engine: ^Font_Face_Engine,
		font: Glyph_Font,
		data_: Font_Data,
		_: u16,
		_: bool,
		allocator: runtime.Allocator,
	) -> ^Font_Face_Shaper {
		data_ := data_
		font_data_destroy(&data_)
		has_marks := font != container_of(engine, Mark_Engine, "font_face_engine").primary
		self := support.arc_create(Mark_Shaper{font = font, has_marks = has_marks}, allocator)
		self.font_face_shaper = {&self.arc, &mark_shaper_vtable}
		return &self.font_face_shaper
	},
}

Mark_Shaper :: struct {
	using arc:        support.Arc,
	font_face_shaper: Font_Face_Shaper,
	font:             Glyph_Font,
	has_marks:        bool,
}

@(rodata)
mark_shaper_vtable := Font_Face_Shaper_VTable {
	shape = proc(shaper: ^Font_Face_Shaper, text: []rune, _: Shape_Direction, _: Maybe(string), shaped: ^Shaped_Text) {
		self := container_of(shaper, Mark_Shaper, "font_face_shaper")
		cluster := 0
		for c_, i in text {
			is_mark := c_ == '\u0301'
			if !is_mark {
				cluster = i
			}
			glyph := Shaped_Glyph {
				id = {code = 0 if is_mark && !self.has_marks else u16(c_), font = self.font},
				cluster = u16(cluster),
				adjust = {advance = 0.0 if is_mark else 12.0},
			}
			append(&shaped.glyphs, glyph)
		}
	},
	glyph_of = proc(shaper: ^Font_Face_Shaper, c_: rune) -> (glyph: Glyph_ID, ok: bool) {
		self := container_of(shaper, Mark_Shaper, "font_face_shaper")
		return {code = u16(c_), font = self.font}, self.has_marks || c_ != '\u0301'
	},
	rasterize_sdf_batch = letter_shaper_rasterize_batch,
}

@(test)
text__glyph_store__tests__missing_mark_in_primary_face_falls_back_whole_cluster_per_font_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	face_at :: proc(name, url: string) -> Font_Face {
		return font_face_make(name, url, slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0, 0x10_FFFF}}))
	}
	faces := make([dynamic]Font_Face)
	append(
		&faces,
		face_at("Limited", "local://limited.ttf"),
		face_at("FallbackA", "local://fallback-a.ttf"),
		face_at("FallbackB", "local://fallback-b.ttf"),
	)
	primary := faces[0].font
	fallbacks := [2]Glyph_Font{faces[1].font, faces[2].font}

	engine := support.arc_create(Mark_Engine{primary = primary})
	engine.font_face_engine = {&engine.arc, &mark_engine_vtable}
	fixture := fixture_with_all({}, .Synchronous, new_glyph_cache(), &engine.font_face_engine)
	defer fixture_destroy(&fixture)
	glyph_store_set_font_faces(fixture_glyphs(&fixture), shared_font_faces_create(faces))
	glyph_store_set_url(fixture_glyphs(&fixture), "")
	fixture_respond(&fixture, answers_with(bytes_of("font")))

	text := [3]rune{'H', 'I', '\u0301'}
	// The second stack shares `Limited` and has another fallback: its text comes
	// from that one, not from the first stack's cached shaping.
	for name, i in ([2]string{"FallbackA", "FallbackB"}) {
		stack :: proc(fallback: string, allocator := context.allocator) -> Font_Stack {
			names := make(Font_Stack, allocator)
			append(&names, strings.clone("Limited", allocator), strings.clone(fallback, allocator))
			return names
		}
		wanted := glyph_dependencies_default()
		add_glyphs(&wanted, stack(name), Glyph_ID{code = 0, font = primary})
		add_texts(&wanted, stack(name), primary, .Horizontal, one_text(text[:]))
		answer := fixture_answered(&fixture, wanted)
		defer resolved_glyphs_destroy(&answer)
		types, _ := mln_style.sorted_map_index(&answer.shaping, stack(name, context.temp_allocator))
		texts, _ := mln_style.sorted_map_index(types, Shape_Requests_Key{primary, .Horizontal, nil})
		shaping, _ := mln_style.sorted_map_index(texts, slice.clone_to_dynamic(text[:], context.temp_allocator))
		// 'H' stays on `Limited`, while 'I' and its mark both come from the
		// fallback.
		expected := [3]Glyph_ID{{u16('H'), primary}, {u16('I'), fallbacks[i]}, {0x0301, fallbacks[i]}}
		found := ids_of(shaping^)
		testing.expectf(t, slice.equal(found, expected[:]), "%s: %v != %v", name, found, expected)
	}
}
