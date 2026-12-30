#+test
#+private
package mln_examples_common

// An app over a map without a renderer or a network, for the tests of the app.

import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

App_Fixture :: struct {
	app:  App,
	map_: mln_engine.Map,
	pool: mln_engine.Pool,
}

// `options.video_players`, a strong reference, goes to the map. Free it with
// `app_fixture_destroy`; `self` must not move until then.
app_fixture_init :: proc(
	t: ^testing.T,
	self: ^App_Fixture,
	options := mln_engine.MAP_OPTIONS_DEFAULT,
	loc := #caller_location,
) {
	options := options
	if options.video_players == nil {
		// The platform's need a main thread that runs its run loop.
		options.video_players = mln_engine.no_players_create()
	}
	self.pool = mln_engine.pool_make(1)
	err: mln_style.Error
	self.map_, err = offline_map_make(options, &self.pool)
	if err != nil {
		testing.fail_now(t, err.message, loc = loc)
	}
	self.app = app_make()
}

app_fixture_destroy :: proc(self: ^App_Fixture) {
	app_destroy(&self.app)
	mln_engine.map_destroy(&self.map_)
	mln_engine.pool_destroy(&self.pool)
}

// Takes ownership of `requests`.
drop_requests :: proc(requests: [dynamic]Host_Request) {
	requests := requests
	host_requests_destroy(&requests)
}

// Loads the styles that `requests` ask for, as a host does. Takes ownership of
// `requests`.
finish_load :: proc(app: ^App, map_: ^mln_engine.Map, requests: [dynamic]Host_Request) {
	for &request in requests {
		if load, ok := &request.(Host_Request_Load_Style); ok {
			app_load_style(app, &load.load, map_)
		}
	}
	drop_requests(requests)
	drop_requests(app_finish_style(app, map_, nil))
}

// Edits a control of the active demo.
app_set_control :: proc(app: ^App, id: string, value: Control_Value, map_: ^mln_engine.Map) {
	drop_requests(app_edit(app, {panel = Panel_Demo(app.visit), id = id, value = value}, map_))
}

// The controls of the active demo, in temp memory.
app_controls :: proc(t: ^testing.T, app: ^App, loc := #caller_location) -> []Control {
	snapshot := app_snapshot(app, context.temp_allocator)
	active, ok := snapshot.active.?
	if !ok {
		testing.fail_now(t, "no demo is active", loc = loc)
	}
	return active.controls
}

find_control :: proc(t: ^testing.T, controls: []Control, id: string, loc := #caller_location) -> ^Control {
	for &control in controls {
		if control.id == id {
			return &control
		}
	}
	testing.fail_now(t, id, loc = loc)
}

// The style document of the demo's own that `requests` load.
find_demo_style :: proc(t: ^testing.T, requests: []Host_Request, loc := #caller_location) -> string {
	for request in requests {
		if load, ok := request.(Host_Request_Load_Style); ok {
			if demo, own := load.load.(Style_Load_Demo); own {
				return demo.json
			}
		}
	}
	testing.fail_now(t, "no style of the demo's own", loc = loc)
}

loads_catalog_style :: proc(requests: []Host_Request, key: string) -> bool {
	for request in requests {
		if load, ok := request.(Host_Request_Load_Style); ok && load.load == Style_Load(Style_Load_Catalog(key)) {
			return true
		}
	}
	return false
}

// The ID of the document that `requests` fetch.
find_fetch :: proc(t: ^testing.T, requests: []Host_Request, loc := #caller_location) -> u64 {
	for request in requests {
		if fetch, ok := request.(Host_Request_Fetch_Json); ok {
			return fetch.request_id
		}
	}
	testing.fail_now(t, "no document is fetched", loc = loc)
}

expect_style_loads :: proc(t: ^testing.T, map_: ^mln_engine.Map, json_: string, loc := #caller_location) {
	if err := mln_engine.map_set_style_json(map_, json_); err != nil {
		testing.fail_now(t, mln_style.style_load_error_message(err), loc = loc)
	}
}

// The value of a layer's property, which must be set, in temp memory.
layer_property :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	layer, property: string,
	loc := #caller_location,
) -> serde_json.Value {
	text, ok := layer_property_text(t, map_, layer, property, loc).?
	if !ok {
		testing.fail_now(t, property, loc = loc)
	}
	return parse_json(t, text, loc)
}

// Nil when the property isn't set. In temp memory.
layer_property_text :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	layer, property: string,
	loc := #caller_location,
) -> Maybe(string) {
	style := &map_.style.style
	text, err := mln_style.style_layer_property_json(style, layer, property, context.temp_allocator)
	if err != nil {
		testing.fail_now(t, err.message, loc = loc)
	}
	return text
}

root_property :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	property: string,
	loc := #caller_location,
) -> serde_json.Value {
	text, err := mln_engine.map_style_root_property(map_, property, context.temp_allocator)
	testing.expect(t, err == nil && text != nil, property, loc = loc)
	return parse_json(t, text.? or_else "null", loc)
}

// In temp memory.
parse_json :: proc(t: ^testing.T, text: string, loc := #caller_location) -> serde_json.Value {
	value, err := serde_json.from_str(text, context.temp_allocator)
	testing.expect(t, err == nil, text, loc = loc)
	return value
}

// Whether `value` is the JSON `text`.
expect_json :: proc(t: ^testing.T, value: serde_json.Value, text: string, loc := #caller_location) {
	got := serde_json.to_string(value, context.temp_allocator)
	testing.expect(t, got == text || testkit.golden_text(got, text), got, loc = loc)
}
