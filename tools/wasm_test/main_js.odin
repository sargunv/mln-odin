package mln_tools_wasm_test// lint: os-token (a module for browsers alone)

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:time"

import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_style "mln:style"
import "mln:support"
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
}

// What the module holds between the calls of the page. Only its one thread
// reads and writes it.
@(private = "file")
state: struct {
	// Counts what the engine allocates for the context and its map.
	tracking:     mem.Tracking_Allocator,
	context_:     mln_engine.Context,
	map_:         mln_engine.Map,
	// The requests that wait for an answer.
	requests:     map[i32]mln_engine.Resource_Request,
	last_request: i32,
	tasks_done:   i32,
	step:         mln_engine.Pump_Step,
	step_at:      time.Tick,
}

main :: proc() {
	context = support.thread_context(support.process_allocator())
	mln_engine.web_start()
	mem.tracking_allocator_init(&state.tracking, support.process_allocator())
	state.requests = make(map[i32]mln_engine.Resource_Request)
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

// Destroys the map and its context. What they allocated is then freed, once the
// pump has run a slice (`test_allocations`).
@(export, private = "file")
test_close :: proc "c" () {
	context = support.thread_context(mem.tracking_allocator(&state.tracking))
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
		mln_engine.mln_js_free(memory)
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
