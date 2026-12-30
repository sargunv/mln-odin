package mln_tools_wasm_test// lint: os-token (a module for browsers alone)

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:time"

import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_style "mln:style"
import "mln:support"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

foreign import mln_wasm_test "mln_wasm_test"

@(private = "file", default_calling_convention = "contextless")
foreign mln_wasm_test {
	// The map has something to process.
	map_woken :: proc() ---
	// An event of the map, as text.
	map_event :: proc(text: [^]u8, size: i32) ---
	// The map asks for `url`, which `test_respond` answers with the same id.
	resource_requested :: proc(id: i32, url: [^]u8, size: i32) ---
	resource_cancelled :: proc(id: i32) ---
	step_ran :: proc() ---
	// The response to a request of `test_fetch`, as text.
	fetched :: proc(id: i32, text: string) ---
	// What `test_decode` found: the image's size, and the most that a byte of it
	// differs by from the engine's own decoder's. `error` is empty for none.
	image_decoded :: proc(width, height, difference: u32, error: string) ---
}

// What the module holds between the calls of the page. Only its one thread
// reads and writes it.
@(private = "file")
state: struct {
	// Counts what the engine allocates for the context and its map.
	tracking:     mem.Tracking_Allocator,
	context_:     mln_engine.Context,
	map_:         mln_engine.Map,
	// Asks for what the map's view shows, once `test_open_renderer` made it.
	renderer:     Maybe(mln_engine.Web_Test_Renderer),
	// The requests that wait for an answer.
	requests:     map[i32]mln_engine.Resource_Request,
	last_request: i32,
	// The requests of `test_fetch` that weren't dropped.
	fetches:      map[i32]mln_engine.Request,
	tasks_done:   i32,
	step:         mln_engine.Pump_Step,
	step_at:      time.Tick,
}

main :: proc() {
	context = support.thread_context(support.process_allocator())
	mln_engine.web_start()
	mem.tracking_allocator_init(&state.tracking, support.process_allocator())
	state.requests = make(map[i32]mln_engine.Resource_Request)
	state.fetches = make(map[i32]mln_engine.Request)
}

// The map of the module, 512 pixels wide and high, whose requests for `test:`
// URLs go to the page. False when it can't be made.
@(export, private = "file")
test_open :: proc "c" () -> b32 {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
	options: mln_engine.Context_Options
	made: mln_style.Error
	state.context_, made = mln_rs.context_(&options)
	if made != nil {
		return false
	}
	mln_engine.context_set_resource_provider(&state.context_, page_provider_create())
	map_options := mln_engine.MAP_OPTIONS_DEFAULT
	map_options.size = {512, 512}
	state.map_, made = mln_engine.context_create_map(&state.context_, map_options)
	if made != nil {
		mln_engine.context_destroy(&state.context_)
		return false
	}
	waker := support.arc_closure_from_proc(proc(env: rawptr) {map_woken()})
	mln_engine.map_set_waker(&state.map_, waker)
	return true
}

// Has the map's view load, and draw on a device that draws nothing.
@(export, private = "file")
test_open_renderer :: proc "c" () -> b32 {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
	renderer, err := mln_engine.web_test_renderer_make(&state.map_, {512, 512})
	if err != nil {
		return false
	}
	state.renderer = renderer
	return true
}

// Moves the map's view.
@(export, private = "file")
test_jump_to :: proc "c" (longitude, latitude, zoom: f64) {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
	camera := mln_engine.Camera_Options {
		center = mln_style.Lat_Lng{latitude, longitude},
		zoom   = zoom,
	}
	mln_engine.map_jump_to(&state.map_, &camera)
}

// Draws a frame of the map's view as far as it is loaded.
@(export, private = "file")
test_render_frame :: proc "c" () {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
	if renderer, ok := &state.renderer.?; ok {
		mln_engine.web_test_renderer_frame(renderer, &state.map_)
	}
}

// Destroys the map and its context. What they allocated is then freed, once the
// pump has run a slice (`test_allocations`).
@(export, private = "file")
test_close :: proc "c" () {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
	if renderer, ok := &state.renderer.?; ok {
		mln_engine.web_test_renderer_destroy(renderer)
		state.renderer = nil
	}
	mln_engine.map_destroy(&state.map_)
	mln_engine.context_destroy(&state.context_)
}

// How many blocks the engine holds for the module's context and map.
@(export, private = "file")
test_allocations :: proc "c" () -> i32 {
	context = support.thread_context(support.process_allocator())
	for _, entry in state.tracking.allocation_map {
		fmt.eprintfln("%d bytes at %v", entry.size, entry.location)
	}
	return i32(len(state.tracking.allocation_map))
}

// Loads the style document `text`. False when it doesn't parse.
@(export, private = "file")
test_set_style_json :: proc "c" (text: [^]u8, size: i32) -> b32 {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
	return mln_engine.map_set_style_json(&state.map_, string(text[:size])) == nil
}

@(export, private = "file")
test_set_style_url :: proc "c" (url: [^]u8, size: i32) {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
	mln_engine.map_set_style_url(&state.map_, string(url[:size]))
}

// Gives the page each event of the map, through `map_event`.
@(export, private = "file")
test_drain_events :: proc "c" () {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
	events := mln_engine.map_drain_events(&state.map_)
	defer delete(events)
	for &event in events {
		text := event_text(event)
		map_event(raw_data(text), i32(len(text)))
		mln_engine.map_event_destroy(&event)
	}
}

@(private = "file")
event_text :: proc(event: mln_engine.Map_Event) -> string {
	#partial switch e in event {
	case mln_engine.Map_Event_Style_Loaded:
		return "style loaded"
	case mln_engine.Map_Event_Loading_Failed:
		text := strings.builder_make(context.temp_allocator)
		strings.write_string(&text, "loading failed: ")
		mln_style.style_load_error_format(&text, e.error)
		return strings.to_string(text)
	case mln_engine.Map_Event_Source_Changed:
		return fmt.tprintf("source changed: %s", e.source_id)
	case mln_engine.Map_Event_Loading_Finished:
		return "loading finished"
	case mln_engine.Render_Frame_Status:
		return fmt.tprintf("frame: %v%s", e.mode, ", with another to come" if e.needs_repaint else "")
	case mln_engine.Map_Event_Idle:
		return "idle"
	case mln_engine.Map_Event_Sprite_Loaded:
		return "sprite loaded"
	case mln_engine.Map_Event_Sprite_Error:
		return fmt.tprintf("sprite error: %s", e.error.message)
	case mln_engine.Map_Event_Glyphs_Loaded:
		return fmt.tprintf("glyphs loaded: %d-%d", e.range.first, e.range.second)
	case mln_engine.Map_Event_Glyphs_Error:
		return fmt.tprintf("glyphs error: %s", e.error.message)
	case mln_engine.Map_Event_Tile_Action:
		id := e.id.canonical
		return fmt.tprintf("tile %v: %s/%d/%d/%d", e.op, e.source_id, id.z, id.x, id.y)
	case mln_engine.Map_Event_Render_Error:
		return fmt.tprintf("render error: %s", mln_style.Error(e).message)
	}
	return "another"
}

// Asks for a frame of the map, which has no target. Whether the map says so.
@(export, private = "file")
test_render_unready :: proc "c" () -> b32 {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
	result, err := mln_engine.map_render(&state.map_, .Force)
	defer mln_engine.frame_result_destroy(&result)
	return err == nil && result.disposition == .Target_Not_Ready
}

// Answers the request `id` with the `size` bytes at `memory`, which this takes
// ownership of (`mln_js_allocate`), or with an error for a negative size.
@(export, private = "file")
test_respond :: proc "c" (id: i32, memory: [^]u8, size: i32) {
	context = support.thread_context(support.process_allocator())
	_, request := delete_key(&state.requests, id)
	allocator := mem.tracking_allocator(&state.tracking)
	response: mln_engine.Response
	if size < 0 {
		response = mln_engine.response_not_found("the page has none", allocator)
	} else {
		bytes := make([dynamic]u8, allocator)
		append(&bytes, ..memory[:size])
		support.mln_js_free(memory)
		response = mln_engine.response_ok(mln_wire.shared_bytes_create(bytes, allocator), allocator)
	}
	_ = mln_engine.resource_request_respond(request, response)
}

// Has the context's pool run `count` tasks that each take `milliseconds`.
@(export, private = "file")
test_spawn_tasks :: proc "c" (count, milliseconds: i32) {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
	pool := mln_engine.context_pool(&state.context_)
	for _ in 0 ..< count {
		mln_engine.pool_spawn(pool, support.job_make(milliseconds, proc(milliseconds: ^i32) {
				until := time.tick_add(mln_style.clock_now(nil), time.Duration(milliseconds^) * time.Millisecond)
				for mln_style.clock_now(nil)._nsec < until._nsec {}
				state.tasks_done += 1
			}))
	}
}

@(export, private = "file")
test_tasks_done :: proc "c" () -> i32 {
	return state.tasks_done
}

// Has the pump call `step_ran` once, `milliseconds` from now.
@(export, private = "file")
test_step_after :: proc "c" (milliseconds: i32) {
	context = support.thread_context(support.process_allocator())
	state.step_at = time.tick_add(mln_style.clock_now(nil), time.Duration(milliseconds) * time.Millisecond)
	mln_engine.pump_step_destroy(&state.step)
	state.step = mln_engine.pump_add({
		call = proc(env: rawptr, deadline: time.Tick) -> bool {
			if mln_style.clock_now(nil)._nsec < state.step_at._nsec {
				mln_engine.pump_wake_at(state.step_at)
				return true
			}
			step_ran()
			return false
		},
	})
}

// Gives a tile worker a frame that it can't read. How many replies it has: one,
// which tells the map's side that the worker is lost.
@(export, private = "file")
test_tile_worker :: proc "c" () -> i32 {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
	replies: i32
	host := mln_engine.tile_worker_host_make(
		mln_rs.registry(),
		support.arc_closure_create(&replies, proc(env: rawptr, reply: mln_engine.Encoded) {
				reply := reply
				(^^i32)(env)^^ += 1
				mln_engine.encoded_destroy(&reply)
			}),
	)
	mln_engine.tile_worker_host_handle(&host, {})
	mln_engine.tile_worker_host_destroy(&host)
	return replies
}

// Panics.
@(export, private = "file")
test_panic :: proc "c" () {
	context = support.thread_context(support.process_allocator())
	panic("the page asked for it")
}

// Serves the `test:` URLs by asking the page.
@(private = "file", require_results)
page_provider_create :: proc(allocator := context.allocator) -> ^mln_engine.Resource_Provider {
	@(static, rodata)
	vtable := mln_engine.Resource_Provider_VTable {
		serves = proc(self: ^mln_engine.Resource_Provider, kind: mln_engine.Kind, url: string) -> bool {
			return strings.has_prefix(url, "test:")
		},
		request = proc(self: ^mln_engine.Resource_Provider, request: mln_engine.Resource_Request) {
			request := request
			state.last_request += 1
			id := state.last_request
			_ = mln_engine.resource_request_on_cancel(&request, support.job_make(id, proc(id: ^i32) {
					resource_cancelled(id^)
				}))
			url := request.resource.url
			resource_requested(id, raw_data(url), i32(len(url)))
			state.requests[id] = request
		},
		destroy = proc(self: ^mln_engine.Resource_Provider) {free(self, mem.tracking_allocator(&state.tracking))},
	}
	provider := new(mln_engine.Resource_Provider, allocator)
	provider.vtable = &vtable
	return provider
}

// Has the engine's HTTP transport fetch what the lines of `text` say: the URL, a
// header's name and its value, the ETag of a copy, the first byte and the last,
// and "image" for an image. An empty line is none. Answers `fetched` with `id` later,
// unless `test_fetch_drop` drops the request first.
@(export, private = "file")
test_fetch :: proc "c" (id: i32, text: [^]u8, size: i32) {
	context = support.thread_context(support.process_allocator())
	lines := strings.split(string(text[:size]), "\n", context.temp_allocator)
	fetch := mln_engine.Web_Test_Fetch {
		url          = lines[0],
		header_name  = lines[1],
		header_value = lines[2],
		image        = lines[6] == "image",
	}
	if lines[3] != "" {
		fetch.etag = lines[3]
	}
	first, ranged := support.parse_int(u64, lines[4])
	last, _ := support.parse_int(u64, lines[5])
	if ranged {
		fetch.range = [2]u64{first, last}
	}
	state.fetches[id] = mln_engine.web_test_fetch(
		fetch,
		support.task_make(id, proc(id: ^i32, response: mln_engine.Response) {
				response := response
				defer mln_engine.response_destroy(&response)
				fetched(id^, response_text(&response))
			}),
	)
}

// Drops the request `id` of `test_fetch`, whether it was answered or not.
@(export, private = "file")
test_fetch_drop :: proc "c" (id: i32) {
	context = support.thread_context(support.process_allocator())
	_, request := delete_key(&state.fetches, id)
	mln_engine.request_destroy(&request)
}

// Lines that say what `response` holds. Returns temp memory.
@(private = "file", require_results)
response_text :: proc(response: ^mln_engine.Response) -> string {
	b := strings.builder_make(context.temp_allocator)
	switch body in response.body {
	case mln_engine.Response_Body_No_Content:
		strings.write_string(&b, "no content")
	case mln_engine.Response_Body_Absent_Tile:
		strings.write_string(&b, "absent tile")
	case mln_engine.Response_Body_Not_Modified:
		strings.write_string(&b, "not modified")
	case mln_engine.Response_Body_Data:
		fmt.sbprintf(&b, "data: %s", string(body.bytes[:]))
	case mln_engine.Resource_Error:
		fmt.sbprintf(&b, "%v error: %s", body.reason, body.message)
	}
	if etag, ok := response.etag.?; ok {
		fmt.sbprintf(&b, "\netag: %s", etag)
	}
	if size, ok := response.total_size.?; ok {
		fmt.sbprintf(&b, "\ntotal size: %d", size)
	}
	if !mln_engine.caching_is_fresh(&response.caching, mln_engine.now()) {
		strings.write_string(&b, "\nexpired")
	}
	return strings.to_string(b)
}

// Whether the engine's network status is online, which follows the browser's
// while a context needs the network.
@(export, private = "file")
test_network_online :: proc "c" () -> b32 {
	context = support.thread_context(support.process_allocator())
	return mln_engine.network_status() == .Online
}

// Decodes the image in `data` as the map does, and calls `image_decoded` later.
@(export, private = "file")
test_decode :: proc "c" (data: [^]u8, size: i32) {
	context = support.thread_context(support.process_allocator())
	mln_engine.web_test_decode(data[:size], support.task_from_proc(proc(decoded: mln_engine.Web_Test_Decoded) {
			error := decoded.err.message if decoded.err != nil else ""
			image_decoded(decoded.size.width, decoded.size.height, decoded.difference, error)
		}))
}

// The glyph that the browser draws of `character` in the font `name`, as a line of
// text for `Module.takeText`: its size and advance, its top, how many of its texels
// have ink, and a sum over them that tells glyphs apart. "none" for no glyph.
@(export, private = "file")
test_glyph :: proc "c" (name: [^]u8, name_size: i32, character: u32, language: [^]u8, language_size: i32) -> cstring {
	context = support.thread_context(support.process_allocator())
	glyph, ok := mln_engine.web_test_rasterize(
		string(name[:name_size]),
		u16(character),
		string(language[:language_size]) if language_size > 0 else Maybe(string)(nil),
	)
	if !ok {
		return strings.clone_to_cstring("none")
	}
	defer mln_engine.glyph_destroy(&glyph)
	inked, sum: u32
	for alpha, i in mln_engine.glyph_bitmap_data(&glyph.bitmap) {
		inked += 1 if alpha > 0 else 0
		sum = sum * 31 + u32(alpha) * u32(i)
	}
	size := mln_engine.glyph_bitmap_size(&glyph.bitmap)
	return fmt.caprintf(
		"%dx%d advance %d top %d inked %d sum %d",
		size.width,
		size.height,
		glyph.metrics.advance,
		support.saturating_cast(i32, glyph.metrics.top * 2),
		inked,
		sum,
	)
}

// What the expression in the JSON `text` evaluates to at zoom 0 without a feature,
// or why it doesn't, for `Module.takeText`.
@(export, private = "file")
test_evaluate :: proc "c" (text: [^]u8, size: i32) -> cstring {
	context = support.thread_context(support.process_allocator())
	b := strings.builder_make()
	evaluate(&b, string(text[:size]))
	return strings.to_cstring(&b)
}

@(private = "file")
evaluate :: proc(b: ^strings.Builder, text: string) {
	json, json_err := serde_json.from_str(text)
	defer serde_json.value_destroy(&json)
	if json_err != nil {
		strings.write_string(b, "error: no JSON")
		return
	}
	functions := mln_style.functions_with_builtins()
	defer support.arc_release(functions)
	ctx := mln_style.parsing_context_make(functions)
	defer mln_style.parsing_context_destroy(&ctx)
	convertible := mln_style.convertible_from_t(&json)
	expression, ok := mln_style.parsing_context_parse_layer_property_expression(&ctx, &convertible)
	if !ok {
		strings.write_string(b, "error: ")
		for error in mln_style.parsing_context_errors(&ctx, context.temp_allocator) {
			strings.write_string(b, error.message)
		}
		return
	}
	defer support.arc_release(expression)
	cx := mln_style.Evaluation_Context {
		zoom = 0.0,
	}
	value, err := mln_style.expr_evaluate(&expression.expr, &cx)
	defer mln_style.expression_value_destroy(&value)
	if err != nil {
		strings.write_string(b, "error: ")
		mln_style.evaluation_error_debug_format(b, err)
		return
	}
	mln_style.expression_value_debug_format(b, &value)
}
