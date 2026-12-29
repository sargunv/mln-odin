#+test
#+private file
package mln_facade_tests_integration

// The requests of tiles and glyphs: how they are made, and how maps carry on
// when they fail.

import "core:strings"
import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A response that the server failed with `message`.
@(require_results)
server_error :: proc(message: string) -> mln_engine.Response {
	return mln_engine.response_error(mln_engine.resource_error_make(.Server, message))
}

@(require_results)
no_content :: proc() -> mln_engine.Response {
	return mln_engine.response_no_content()
}

loading_finished :: proc(events: []mln_engine.Map_Event) -> bool {
	for event in events {
		if _, ok := event.(mln_engine.Map_Event_Loading_Finished); ok {
			return true
		}
	}
	return false
}

// Draws the frames that a continuous map asks for until it has reported
// that it finished loading.
frames_until_loaded :: proc(map_: ^Display, loc := #caller_location) {
	since := display_event_count(map_)
	frames := display_frames_until(map_, since, loading_finished, loc = loc)
	render_frame_statuses_destroy(frames)
}

// The storage policies of the requests that a provider saw. Crosses threads.
Policies :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	policies:  [dynamic]mln_engine.Storage_Policy, // guarded by mutex. Owned.
}

// A volatile source's tile requests ask to stay out of the persistent
// cache.
@(test)
tile_requests__a_volatile_source_requests_its_tiles_volatile :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := display_make(still_options_default())
	defer display_destroy(&map_)
	policies := support.arc_create(
		Policies{policies = make([dynamic]mln_engine.Storage_Policy)},
		proc(self: ^Policies) {
			delete(self.policies)
			self.policies = nil
		},
	)
	defer support.arc_release(policies)
	answer := support.closure_create(
		support.arc_clone(policies),
		proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			policies := (^^Policies)(env)^
			if resource.kind == .Tile {
				sync.guard(&policies.mutex)
				append(&policies.policies, resource.storage_policy)
			}
			return no_content()
		},
		proc(env: ^^Policies) {
			support.arc_release(env^)
		},
	)
	requests := serve(&map_.context_, answer)
	defer support.arc_release(requests)
	still_map_load_json(&map_, `{"version": 8, "sources": {}, "layers": []}`)
	{
		// One group, so no frame takes the source before it is volatile.
		mln_engine.map_begin_command_group(&map_.map_)
		source := `{"type": "vector", "tiles": ["a/{z}/{x}/{y}"]}`
		expect_ok(mln_engine.map_add_style_source_json(&map_.map_, "vector", source))
		{
			edit, err := mln_engine.map_edit_loaded_style(&map_.map_)
			expect_ok(err)
			common := mln_style.style_source(edit.style, "vector").common
			common.volatile = true
			volatile := mln_style.Edit_Set_Source_Common {
				id     = strings.clone("vector", edit.style.allocator),
				common = common,
			}
			expect_ok(mln_style.style_apply(edit.style, volatile))
		}
		layer := `{"id": "water", "type": "fill", "source": "vector", "source-layer": "water"}`
		expect_ok(mln_engine.map_add_style_layer_json(&map_.map_, layer, nil))
		expect_ok(mln_engine.map_end_command_group(&map_.map_))
	}
	still_map_jump(&map_, {zoom = 16.0})
	frames_until_loaded(&map_)

	sync.guard(&policies.mutex)
	testing.expect(t, len(policies.policies) != 0, "no tile was requested")
	for policy in policies.policies {
		testing.expectf(t, policy == .Volatile, "%v", policies.policies)
	}
}

// Whether a provider fails its requests. Crosses threads.
Failing :: struct {
	using arc: support.Arc,
	flag:      bool, // atomic
}

// Counts the requests of `kind`. Call it with `fail_requests_count_call`, and
// free it with `fail_requests_count_destroy`.
Fail_Requests_Count :: struct {
	requests: ^Requests, // Strong.
	kind:     mln_engine.Kind,
}

@(require_results)
fail_requests_count_call :: proc(self: ^Fail_Requests_Count) -> int {
	return requests_count(self.requests, self.kind)
}

fail_requests_count_destroy :: proc(self: ^Fail_Requests_Count) {
	support.arc_release(self.requests)
}

// Serves requests of `kind` with an error while the returned flag is set,
// then with `response`, and every other request with not found. Returns
// the flag, a strong reference, and the count of the requests of `kind`. Takes
// ownership of `response`.
@(require_results)
fail_requests :: proc(
	map_: ^Still_Map,
	kind: mln_engine.Kind,
	response: mln_engine.Response,
) -> (
	failing: ^Failing,
	requests: Fail_Requests_Count,
) {
	// What the provider captures.
	Env :: struct {
		kind:     mln_engine.Kind,
		failing:  ^Failing, // Strong.
		response: mln_engine.Response, // Owned.
	}
	failing = support.arc_create(Failing{flag = true})
	answer := support.closure_create(
		Env{kind = kind, failing = support.arc_clone(failing), response = response},
		proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			env := (^Env)(env)
			if resource.kind != env.kind {
				return not_found()
			} else if sync.atomic_load_explicit(&env.failing.flag, .Seq_Cst) {
				return server_error("failed")
			}
			return mln_engine.response_clone(&env.response)
		},
		proc(env: ^Env) {
			support.arc_release(env.failing)
			mln_engine.response_destroy(&env.response)
		},
	)
	return failing, {requests = serve(&map_.context_, answer), kind = kind}
}

// The labels drawn at the center of a 256 by 256 map.
@(require_results)
labels :: proc(map_: ^Still_Map) -> int {
	options: mln_rs.Rendered_Query_Options
	features := still_map_query_point(map_, 128.0, 128.0, &options)
	defer tile_features_destroy(&features)
	return len(features)
}

// A still image fails with a resource that failed to load, and the next
// one asks for it again, and draws what it then gets; the one after asks
// for nothing. A tile laid out without a glyph range lays out again with
// it.
@(test)
tile_requests__a_still_image_retries_what_failed_to_load :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	Case :: struct {
		name:     string,
		kind:     mln_engine.Kind,
		style:    string,
		response: proc() -> mln_engine.Response,
		// Whether the map draws a label once the resource loads.
		labels:   bool,
	}
	cases := [3]Case {
		{
			name = "vector tile",
			kind = .Tile,
			style = `{"version": 8,
                "sources": {"tiles": {"type": "vector", "tiles": ["http://example.com/{z}/{x}/{y}.pbf"], "maxzoom": 0}},
                "layers": [{"id": "fill", "type": "fill", "source": "tiles", "source-layer": "any"}]}`,
			response = no_content,
			labels = false,
		},
		{
			name = "raster tile",
			kind = .Tile,
			style = `{"version": 8,
                "sources": {"tiles": {"type": "raster", "tiles": ["http://example.com/{z}/{x}/{y}.png"], "maxzoom": 0}},
                "layers": [{"id": "raster", "type": "raster", "source": "tiles"}]}`,
			response = no_content,
			labels = false,
		},
		{
			name = "glyph range",
			kind = .Glyphs,
			style = `{"version": 8,
                "glyphs": "http://example.com/{fontstack}/{range}.pbf",
                "sources": {"point": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}},
                "layers": [{"id": "label", "type": "symbol", "source": "point", "layout": {"text-field": "A"}}]}`,
			response = proc() -> mln_engine.Response {
				return file_response("test/fixtures/resources/glyphs.pbf")
			},
			labels = true,
		},
	}
	// Checks that the map renders a still image; `name` is the case's.
	expect_renders :: proc(t: ^testing.T, map_: ^Still_Map, name: string, loc := #caller_location) {
		image, err := still_map_try_render(map_)
		defer mln_style.bitmap_image_destroy(&image)
		testing.expectf(t, err == nil, "%s: %s", name, err.message if err != nil else "", loc = loc)
	}
	for case_ in cases {
		map_ := still_map_still()
		defer still_map_destroy(&map_)
		failing, requests := fail_requests(&map_, case_.kind, case_.response())
		defer support.arc_release(failing)
		defer fail_requests_count_destroy(&requests)
		still_map_load_json(&map_, case_.style)

		{
			image, err := still_map_try_render(&map_)
			defer mln_style.bitmap_image_destroy(&image)
			if !testing.expect(t, err != nil, case_.name) do return
			testing.expectf(t, err.message == "failed", "%s: %s", case_.name, err.message)
		}
		failed := fail_requests_count_call(&requests)
		testing.expectf(t, failed >= 1, "%s: %d", case_.name, failed)
		if case_.labels {
			drawn := labels(&map_)
			testing.expectf(t, drawn == 0, "%s: %d", case_.name, drawn)
		}

		sync.atomic_store_explicit(&failing.flag, false, .Seq_Cst)
		expect_renders(t, &map_, case_.name)
		answered := fail_requests_count_call(&requests)
		testing.expectf(t, answered == failed + 1, "%s: %d, then %d", case_.name, failed, answered)
		if case_.labels {
			drawn := labels(&map_)
			testing.expectf(t, drawn == 1, "%s: %d", case_.name, drawn)
		}

		// Nothing failed, so nothing is asked for again.
		expect_renders(t, &map_, case_.name)
		again := fail_requests_count_call(&requests)
		testing.expectf(t, again == answered, "%s: %d, then %d", case_.name, answered, again)
	}
}

FAILING_VECTOR_STYLE :: `{
  "version": 8,
  "sources": {
    "mapbox": {"type": "vector", "tiles": ["http://example.com/{z}-{x}-{y}.vector.pbf"]}
  },
  "layers": [{"id": "water", "type": "fill", "source": "mapbox", "source-layer": "water"}]
}`

LINE_LAYER :: `{"id": "line", "type": "line", "source": "mapbox", "source-layer": "water"}`

tile_failed :: proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
	return server_error("Tile failed")
}

// A still image after one that a tile's error failed fails with the error
// again, though a new layer lays the errored tile out again first.
@(test)
tile_requests__a_still_image_after_a_tile_error_reports_it_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	requests := serve(&map_.context_, {call = tile_failed})
	defer support.arc_release(requests)
	still_map_load_json(&map_, FAILING_VECTOR_STYLE)
	expect_tile_failed :: proc(t: ^testing.T, map_: ^Still_Map, loc := #caller_location) {
		image, err := still_map_try_render(map_)
		defer mln_style.bitmap_image_destroy(&image)
		if testing.expect(t, err != nil, "the still image fails", loc = loc) {
			testing.expect_value(t, err.message, "Tile failed", loc)
		}
	}
	expect_tile_failed(t, &map_)

	expect_ok(mln_engine.map_add_style_layer_json(&map_.map_, LINE_LAYER, nil))
	expect_tile_failed(t, &map_)
}

// A continuous map whose vector tile requests fail finishes loading, and
// draws a full frame again after a new layer lays the failed tiles out
// again.
@(test)
tile_requests__a_continuous_map_finishes_loading_when_its_tile_requests_fail :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := display_make(still_options_default())
	defer display_destroy(&map_)
	requests := serve(&map_.context_, {call = tile_failed})
	defer support.arc_release(requests)
	still_map_load_json(&map_, FAILING_VECTOR_STYLE)
	frames_until_loaded(&map_)

	expect_ok(mln_engine.map_add_style_layer_json(&map_.map_, LINE_LAYER, nil))
	since := display_event_count(&map_)
	frames := display_frames_until(&map_, since, nil, proc(status: ^mln_engine.Render_Frame_Status) -> bool {
		return status.mode == .Full
	})
	render_frame_statuses_destroy(frames)
}

// The tile requests the map made, until the map stopped drawing frames: then
// nil, and the requests from then on are answered at once. Crosses threads.
Held :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	requests:  Maybe([dynamic]mln_rs.Resource_Request), // guarded by mutex. Owned, as are the requests.
}

@(require_results)
invalid :: proc() -> mln_engine.Response {
	return file_response("test/fixtures/map/invalid_utf8/invalidutf8feature.mvt")
}

// A continuous map whose tiles all fail to parse finishes loading, even
// when they fail after the map stopped drawing frames.
@(test)
tile_requests__a_continuous_map_finishes_loading_when_its_tiles_fail :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := display_make(still_options_default())
	defer display_destroy(&map_)
	held := support.arc_create(Held{requests = make([dynamic]mln_rs.Resource_Request)}, proc(self: ^Held) {
		if requests, ok := &self.requests.?; ok {
			support.destroy_all(requests[:], mln_engine.resource_request_destroy)
			delete(requests^)
		}
		self.requests = nil
	})
	defer support.arc_release(held)
	provider := support.closure_create(
	support.arc_clone(held),
	proc(env: rawptr, request: mln_rs.Resource_Request) {
		held := (^^Held)(env)^
		request := request
		if request.resource.kind != .Tile {
			_ = mln_engine.resource_request_respond(request, not_found())
			return
		}
		// The lock is held while it answers, too.
		sync.guard(&held.mutex)
		if requests, ok := &held.requests.?; ok {
			append(requests, request)
		} else {
			_ = mln_engine.resource_request_respond(request, invalid())
		}
	},
	proc(env: ^^Held) {
		support.arc_release(env^)
	},
	)
	mln_engine.context_set_resource_provider(&map_.context_, mln_engine.resource_provider_from_closure(provider))
	still_map_jump(&map_, {zoom = 11.0})
	still_map_load_json(
		&map_,
		`{
      "version": 8,
      "sources": {
        "invalidutf8": {"type": "vector", "tiles": ["http://example.com/{z}-{x}-{y}.vector.pbf"]}
      },
      "layers": [{
        "id": "mountain_peak", "type": "symbol", "source": "invalidutf8", "source-layer": "points",
        "layout": {"text-field": "{name}"}
      }]
    }`,
	)

	// The tiles are answered once a frame needed no repaint, so no frame is
	// coming when they fail.
	since := display_event_count(&map_)
	quiet := display_frames_until(&map_, since, nil, proc(status: ^mln_engine.Render_Frame_Status) -> bool {
			return !status.needs_repaint
		})
	render_frame_statuses_destroy(quiet)
	since = display_event_count(&map_)
	taken: Maybe([dynamic]mln_rs.Resource_Request)
	if sync.guard(&held.mutex) {
		taken = held.requests
		held.requests = nil
	}
	requests, ok := taken.?
	defer delete(requests)
	if !testing.expect(t, ok, "the held requests") do return
	for request in requests {
		_ = mln_engine.resource_request_respond(request, invalid())
	}
	frames := display_frames_until(&map_, since, loading_finished)
	render_frame_statuses_destroy(frames)
}
