#+test
#+private file
package mln_ffi_runtime_tests_integration

// Events, snapshots and style loads.

import "core:fmt"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import "mln:support"
import "mln:support/testkit"
import httpmock "mln:third_party/httpmock"

is_map_event :: proc(event: ^mln_runtime.Runtime_Event, event_type: mln_runtime.Event_Type) -> bool {
	return mln_runtime.runtime_event_kind_event_type(&event.kind) == event_type
}

// The types of the logged events, in temp memory.
event_types :: proc(log_: ^Event_Log) -> []mln_runtime.Event_Type {
	events := event_log_events(log_)
	defer runtime_events_destroy(events)
	types := make([]mln_runtime.Event_Type, len(events), context.temp_allocator)
	for &event, i in events {
		types[i] = mln_runtime.runtime_event_kind_event_type(&event.kind)
	}
	return types
}

contains :: proc(types: []mln_runtime.Event_Type, event_type: mln_runtime.Event_Type) -> bool {
	for type in types {
		if type == event_type {
			return true
		}
	}
	return false
}

@(test)
actor__events__a_command_sends_its_events_before_it_completes :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	// An event's type, or nil for the completion of the command.
	Entry :: Maybe(mln_runtime.Event_Type)
	order := shared_list_create(Entry)
	defer support.arc_release(order)
	Handler :: struct {
		events: ^Shared_List(Entry), // Strong.
	}
	handler := mln_runtime.Event_Handler(
		support.arc_closure_create(
			Handler{support.arc_clone(order)},
			proc(env: rawptr, batch: []mln_runtime.Runtime_Event) {
				for &event in batch {
					shared_list_push(
						(^Handler)(env).events,
						Entry(mln_runtime.runtime_event_kind_event_type(&event.kind)),
					)
				}
			},
			proc(env: ^Handler) {support.arc_release(env.events)},
		),
	)
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_event_handler, handler))
	Done :: struct {
		done: ^Shared_List(Entry), // Strong.
		tx:   support.Sender(mln_runtime.Reply_Result(mln_runtime.Applied)), // Owned.
	}
	tx, rx := result_channel(mln_runtime.Applied)
	defer support.receiver_destroy(&rx)
	callback := support.task_make(
		Done{support.arc_clone(order), tx},
		proc(c_: ^Done, result: mln_runtime.Reply_Result(mln_runtime.Applied)) {
			shared_list_push(c_.done, nil)
			fmt.assertf(support.sender_send(c_.tx, result_keep(result)), "unwrap: the test is gone")
		},
		proc(c_: ^Done) {
			support.arc_release(c_.done)
			support.sender_destroy(&c_.tx)
		},
	)
	expect_ok(mln_runtime.map_set_style_json(&map_, EMPTY_STYLE, mln_runtime.reply_callback(callback)))
	_, err := result_take(receive(rx))
	expect_ok(err)
	entries := shared_list_items(order)
	// The index of `entry`, or -1.
	position :: proc(entries: []Entry, entry: Entry) -> int {
		for other, i in entries {
			if other == entry {
				return i
			}
		}
		return -1
	}
	testing.expectf(t, position(entries, .Map_Loading_Started) < position(entries, .Map_Style_Loaded), "%v", entries)
	testing.expectf(t, position(entries, .Map_Style_Loaded) < position(entries, nil), "%v", entries)
}

@(test)
actor__events__an_event_comes_after_a_snapshot_that_includes_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	// The generations of an event and of the snapshot that its handler reads.
	Checked :: struct {
		event:    u64,
		snapshot: u64,
	}
	checked := shared_list_create(Checked)
	defer support.arc_release(checked)
	Handler :: struct {
		record: ^Shared_List(Checked), // Strong.
		map_:   mln_runtime.Map, // Owned.
	}
	handler := mln_runtime.Event_Handler(
		support.arc_closure_create(
			Handler{support.arc_clone(checked), mln_runtime.map_clone(&map_)},
			proc(env: rawptr, batch: []mln_runtime.Runtime_Event) {
				c_ := (^Handler)(env)
				shown := snapshot(&c_.map_)
				defer mln_engine.map_snapshot_destroy(&shown)
				for event in batch {
					if source, ok := event.source.(mln_runtime.Event_Source_Map); ok {
						shared_list_push(c_.record, Checked{source.generation, shown.generation})
					}
				}
			},
			proc(c_: ^Handler) {
				support.arc_release(c_.record)
				mln_runtime.map_destroy(&c_.map_)
			},
		),
	)
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_event_handler, handler))
	applied := wait(command(&map_, mln_runtime.map_set_style_json, EMPTY_STYLE))
	wait(command(&map_, mln_runtime.map_update_camera, mln_engine.Camera_Update{camera = {zoom = 2.0}}))
	pairs := shared_list_items(checked)
	testing.expect(t, len(pairs) != 0)
	any_applied := false
	for pair, i in pairs {
		testing.expectf(t, pair.event <= pair.snapshot, "%v", pairs)
		testing.expectf(t, i == 0 || pairs[i - 1].event <= pair.event, "%v", pairs)
		any_applied |= pair.event <= applied.generation
	}
	testing.expect(t, any_applied)
	wait(command(&runtime_.runtime, mln_runtime.runtime_clear_event_handler))
}

@(test)
actor__events__every_event_names_its_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	log_ := event_log_install(&runtime_)
	defer event_log_destroy(&log_)
	first, second := map_(&runtime_), map_(&runtime_)
	defer mln_runtime.map_destroy(&first)
	defer mln_runtime.map_destroy(&second)
	wait(command(&first, mln_runtime.map_set_style_json, EMPTY_STYLE))
	wait(command(&second, mln_runtime.map_set_style_json, EMPTY_STYLE))
	events := event_log_events(&log_)
	defer runtime_events_destroy(events)
	loaded := make([dynamic]Maybe(mln_runtime.Map_Id), context.temp_allocator)
	for &event in events {
		if is_map_event(&event, .Map_Style_Loaded) {
			append(&loaded, testkit.maybe(mln_runtime.event_source_map_id(event.source)))
		}
	}
	if testing.expectf(t, len(loaded) == 2, "%v", loaded) {
		testing.expect_value(t, loaded[0], mln_runtime.map_id(&first))
		testing.expect_value(t, loaded[1], mln_runtime.map_id(&second))
	}
}

@(test)
actor__events__the_event_mask_selects_the_events :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	log_ := event_log_install(&runtime_)
	defer event_log_destroy(&log_)
	only_loaded := mln_runtime.Event_Mask{.Map_Style_Loaded}
	all_but_loaded := mln_runtime.EVENT_MASK_ALL - {.Map_Style_Loaded}
	options := map_options()
	options.event_mask = only_loaded
	map_ := map_with(&runtime_, options)
	defer mln_runtime.map_destroy(&map_)
	testing.expect_value(t, mln_runtime.map_event_mask(&map_), only_loaded)
	wait(command(&map_, mln_runtime.map_set_style_json, EMPTY_STYLE))
	wait(command(&map_, mln_runtime.map_set_event_mask, all_but_loaded))
	testing.expect_value(t, mln_runtime.map_event_mask(&map_), all_but_loaded)
	wait(command(&map_, mln_runtime.map_set_style_json, EMPTY_STYLE))
	types := event_types(&log_)
	loaded := 0
	for type in types {
		loaded += 1 if type == .Map_Style_Loaded else 0
	}
	testing.expectf(t, loaded == 1, "%v", types)
	testing.expectf(t, contains(types, .Map_Loading_Started), "%v", types)
	testing.expectf(t, len(types) > 0 && types[0] == .Map_Style_Loaded, "%v", types)
}

// A report queued before a command goes out under the event mask before
// the command, though its waker hasn't run yet, as when the renderer's
// thread is between queueing a frame and waking the runtime.
@(test)
actor__events__a_report_queued_before_a_command_goes_out_before_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	log_ := event_log_install(&runtime_)
	defer event_log_destroy(&log_)
	options := map_options()
	options.event_mask = mln_runtime.EVENT_MASK_ALL
	map_ := map_with(&runtime_, options)
	defer mln_runtime.map_destroy(&map_)
	// Without the waker, a report waits in the queue as one whose waker
	// hasn't run.
	reports := wait_with_core(&map_, proc(core: ^mln_engine.Map) -> mln_engine.Renderer_Events {
			mln_engine.map_set_reports_waker(core, nil)
			return mln_engine.map_renderer_events(core)
		}, destroy_r = proc(reports: ^mln_engine.Renderer_Events) {mln_engine.event_queue_destroy(reports)})
	defer mln_engine.event_queue_destroy(&reports)
	mln_engine.event_queue_push(&reports, mln_engine.Renderer_Event_Render_Frame_Started{})
	mask := mln_runtime.EVENT_MASK_ALL - {.Map_Render_Frame_Started}
	wait(command(&map_, mln_runtime.map_set_event_mask, mask))
	types := event_types(&log_)
	testing.expectf(t, contains(types, .Map_Render_Frame_Started), "%v", types)
}

@(test)
actor__events__a_cleared_handler_hears_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	log_ := event_log_install(&runtime_)
	defer event_log_destroy(&log_)
	wait(command(&runtime_.runtime, mln_runtime.runtime_clear_event_handler))
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_set_style_json, EMPTY_STYLE))
	testing.expect_value(t, len(event_types(&log_)), 0)
}

expect_loaded_style :: proc(t: ^testing.T, map_: ^mln_runtime.Map, expected: string, loc := #caller_location) {
	loaded := wait(command(map_, mln_runtime.map_loaded_style_json), loc)
	defer delete(loaded)
	testing.expect_value(t, loaded, expected, loc = loc)
}

expect_style_url :: proc(t: ^testing.T, map_: ^mln_runtime.Map, expected: Maybe(string), loc := #caller_location) {
	url := wait(command(map_, mln_runtime.map_style_url), loc)
	defer delete(url.? or_else "")
	testing.expect_value(t, url, expected, loc = loc)
}

has_layer :: proc(map_: ^mln_runtime.Map, id: string, loc := #caller_location) -> bool {
	json_, ok := wait(command(map_, mln_runtime.map_style_layer_json, id), loc).?
	delete(json_)
	return ok
}

@(test)
actor__events__a_style_that_fails_to_parse_fails_its_load_and_keeps_the_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	log_ := event_log_install(&runtime_)
	defer event_log_destroy(&log_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	layer_ := `{"version":8,"sources":{},"layers":[{"id":"bg","type":"background"}]}`
	wait(command(&map_, mln_runtime.map_set_style_json, layer_))
	expect_kind(t, wait_err(command(&map_, mln_runtime.map_set_style_json, "{")), .Invalid_Argument)
	failed := event_log_wait_for(&log_, proc(event: ^mln_runtime.Runtime_Event) -> bool {
		map_event := event.kind.(mln_engine.Map_Event) or_return
		_, ok := map_event.(mln_engine.Map_Event_Loading_Failed)
		return ok
	})
	defer mln_runtime.runtime_event_destroy(&failed, context.temp_allocator)
	testing.expect(t, has_layer(&map_, "bg"))
	expect_loaded_style(t, &map_, layer_)
	empty_err := mln_runtime.map_set_style_json(&map_, "", mln_runtime.reply_ignore(mln_runtime.Applied))
	expect_kind(t, empty_err, .Invalid_Argument)
}

@(test)
actor__events__a_style_url_loads_and_names_the_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server, server_err := httpmock.mock_server_start()
	testing.expect(t, server_err == nil)
	defer httpmock.mock_server_destroy(server)
	httpmock.mock_server_mock(server, {method = "GET", path = "/style.json"}, {status = 200, body = EMPTY_STYLE})
	httpmock.mock_server_mock(server, {method = "GET", path = "/broken.json"}, {status = 200, body = "{"})
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	url := httpmock.mock_server_url(server, "/style.json", context.temp_allocator)
	wait(command(&map_, mln_runtime.map_set_style_url, url))
	expect_style_url(t, &map_, url)
	expect_loaded_style(t, &map_, EMPTY_STYLE)

	wait(command(&map_, mln_runtime.map_set_style_json, EMPTY_STYLE))
	expect_style_url(t, &map_, nil)
	missing := httpmock.mock_server_url(server, "/missing.json", context.temp_allocator)
	expect_kind(t, wait_err(command(&map_, mln_runtime.map_set_style_url, missing)), .Failed)
	// The URL is the argument, which a document that fails to parse doesn't
	// make invalid.
	broken := httpmock.mock_server_url(server, "/broken.json", context.temp_allocator)
	expect_kind(t, wait_err(command(&map_, mln_runtime.map_set_style_url, broken)), .Failed)
}

@(test)
actor__events__a_new_style_load_cancels_the_one_in_progress :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	// The provider holds every request, so a style from a URL loads until
	// something cancels it.
	held, requests := support.channel_make(mln_engine.Resource_Request, mln_engine.resource_request_destroy)
	defer support.receiver_destroy(&requests)
	provider := mln_engine.resource_provider_from_closure(
		support.closure_create(held, proc(env: rawptr, request: mln_engine.Resource_Request) {
				support.sender_send((^support.Sender(mln_engine.Resource_Request))(env)^, request)
			}, support.sender_destroy),
	)
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_resource_provider, provider))
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	slow := start(command(&map_, mln_runtime.map_set_style_url, "custom://held.json"))
	fast := start(command(&map_, mln_runtime.map_set_style_json, EMPTY_STYLE))
	_, slow_err := reply_waiter_wait(slow)
	expect_kind(t, slow_err, .Cancelled)
	_, fast_err := reply_waiter_wait(fast)
	expect_ok(fast_err)

	pending := start(command(&map_, mln_runtime.map_set_style_url, "custom://held.json"))
	wait(command(&map_, mln_runtime.map_release))
	_, pending_err := reply_waiter_wait(pending)
	expect_kind(t, pending_err, .Cancelled)
}

@(test)
actor__events__style_commands_fail_with_the_kind_of_their_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	source := `{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}`
	add_source := mln_runtime.map_add_style_source_json
	add_layer_json := mln_runtime.map_add_style_layer_json
	remove_layer := mln_runtime.map_remove_style_layer
	remove_source := mln_runtime.map_remove_style_source
	expect_kind(t, wait_err(command(&map_, add_source, "points", source)), .Invalid_State)
	expect_kind(t, wait_err(command(&map_, remove_layer, "none")), .Invalid_State)

	wait(command(&map_, mln_runtime.map_set_style_json, EMPTY_STYLE))
	wait(command(&map_, add_source, "points", source))
	expect_kind(t, wait_err(command(&map_, add_source, "points", source)), .Already_Exists)
	wait(command(&map_, add_layer_json, `{"id":"dots","type":"circle","source":"points"}`, nil))
	wait(command(&map_, add_layer_json, `{"id":"bg","type":"background"}`, "dots"))
	expect_kind(t, wait_err(command(&map_, remove_source, "points")), .Invalid_State)
	expect_kind(t, wait_err(command(&map_, remove_source, "lines")), .Not_Found)

	wait(command(&map_, mln_runtime.map_set_style_layer_property, "dots", "circle-radius", "4.5"))
	radius := wait(command(&map_, mln_runtime.map_style_layer_property, "dots", "circle-radius"))
	defer delete(radius.? or_else "")
	testing.expect_value(t, radius, "4.5")

	wait(command(&map_, remove_layer, "dots"))
	testing.expect(t, !has_layer(&map_, "dots"))
	expect_kind(t, wait_err(command(&map_, remove_layer, "dots")), .Not_Found)
	wait(command(&map_, remove_source, "points"))
}
