#+test
#+private file
package mln_facade_tests_integration

// The tiles that a map loads for its view, and what it draws while they load.

import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

@(require_results)
zoom :: proc(zoom: f64) -> mln_engine.Camera_Options {
	return {zoom = zoom}
}

@(require_results)
no_content :: proc() -> mln_engine.Response {
	return mln_engine.response_no_content()
}

// A map loads tiles only at the zooms where a layer of their source shows.
@(test)
tile_loading__a_source_loads_tiles_only_at_the_zooms_its_layers_show :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		`{
  "sources": {
    "a": { "type": "vector", "tiles": [ "a/{z}/{x}/{y}" ] }
  },
  "layers": [{
    "id": "a",
    "type": "fill",
    "source": "a",
    "source-layer": "a",
    "minzoom": 0.3,
    "maxzoom": 1.6
  }]
}`,
	)
	requests := serve(&map_.context_, {
			call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
				return no_content()
			},
		})
	defer support.arc_release(requests)

	// Each tenth of a zoom level from 0 to 3, computed from an integer so it
	// compares exactly.
	for tenths in 0 ..= 30 {
		z := f64(tenths) / 10.0
		expected: []string
		if z == 0.3 {
			// The layer's minzoom is 0.3: no tiles load below it.
			expected = {"a/0/0/0"}
		} else if z == 1.0 {
			expected = {"a/1/1/0", "a/1/0/1", "a/1/0/0", "a/1/1/1"}
		} else {
			// The layer's maxzoom is 1.6: no z2 or z3 tiles load.
			expected = {}
		}
		requests_clear(requests)
		still_map_jump(&map_, zoom(z))
		image_destroy(still_map_render(&map_))
		loaded := make(map[string]struct{}, context.temp_allocator)
		for url in requests_urls(requests, .Tile) {
			loaded[url] = {}
		}
		same := len(loaded) == len(expected)
		for url in expected {
			same &&= url in loaded
		}
		testing.expectf(t, same, "zoom level %v: %v, expected %v", z, loaded, expected)
	}
}

// A continuous map whose style switches to one without layers, past its
// tiles' zooms, goes idle: the tiles of the style before it fade out and
// leave no repaint behind.
@(test)
tile_loading__a_map_goes_idle_once_a_new_style_drops_its_fading_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := still_map_continuous()
	defer still_map_destroy(&map_)
	requests := serve(&map_.context_, {
		call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			return file_response("test/fixtures/map/issue12432/0-0-0.mvt")
		},
	})
	defer support.arc_release(requests)
	still_map_jump(&map_, zoom(3.0))
	still_map_load_json(
		&map_,
		`{
      "version": 8,
      "sources": {
        "mapbox": {
          "type": "vector",
          "tiles": ["http://example.com/{z}-{x}-{y}.vector.pbf"]
        }
      },
      "layers": [{
        "id": "water",
        "type": "fill",
        "source": "mapbox",
        "source-layer": "water"
      }]
    }`,
	)
	frame_result_destroy(still_map_settle(&map_))

	still_map_load_json(
		&map_,
		`{
      "version": 8,
      "sources": {
        "mapbox": {
          "type": "vector",
          "tiles": ["http://example.com/{z}-{x}-{y}.vector.pbf"]
        }
      },
      "layers": []
    }`,
	)
	still_map_jump(&map_, zoom(20.0))
	frame_result_destroy(still_map_settle(&map_))
}

// What a provider that holds some tiles' requests shares with its test. Crosses
// threads.
Holding :: struct {
	using arc:     support.Arc,
	hold_children: bool, // atomic
	mutex:         sync.Mutex,
	served:        map[mln_style.Canonical_Tile_ID]struct{}, // guarded by mutex. Owned.
	held:          [dynamic]mln_rs.Resource_Request, // guarded by mutex. Owned, as are the requests.
	tile:          mln_engine.Data, // Strong.
}

// Takes ownership of `tile`. A strong reference; release it with
// `support.arc_release`.
@(require_results)
holding_create :: proc(tile: mln_engine.Data) -> ^Holding {
	return support.arc_create(
		Holding {
			served = make(map[mln_style.Canonical_Tile_ID]struct{}),
			held = make([dynamic]mln_rs.Resource_Request),
			tile = tile,
		},
		proc(self: ^Holding) {
			delete(self.served)
			self.served = nil
			support.destroy_list(&self.held, mln_engine.resource_request_destroy)
			support.arc_release(self.tile)
			self.tile = nil
		},
	)
}

// Sets the provider of `context_` to `serve_request` over `holding`, of which
// it takes a reference of its own.
holding_install :: proc(
	context_: ^mln_rs.Context,
	holding: ^Holding,
	serve_request: proc(env: rawptr, request: mln_rs.Resource_Request),
) {
	provider := support.closure_create(support.arc_clone(holding), serve_request, proc(env: ^^Holding) {
		support.arc_release(env^)
	})
	mln_engine.context_set_resource_provider(context_, mln_engine.resource_provider_from_closure(provider))
}

@(require_results)
holding_is_empty :: proc(self: ^Holding) -> bool {
	sync.guard(&self.mutex)
	return len(self.held) == 0
}

// On the globe, a tile drawn in place of children that never arrive meets
// its finer neighbor without a gap, though it draws their shared edge as one
// chord and the neighbor as two.
@(test)
tile_loading__globe_tile_drawn_for_its_children_meets_finer_tiles_without_a_gap :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	options := still_options_default()
	options.size = {512, 512}
	map_ := display_make(options)
	defer display_destroy(&map_)
	ocean := mln_wire.shared_bytes_create(read_bytes("test/fixtures/map/globe_tile_masks/ocean.mvt"))
	holding := holding_create(ocean)
	defer support.arc_release(holding)
	holding_install(
		&map_.context_,
		holding,
		proc(env: rawptr, request: mln_rs.Resource_Request) {
			holding := (^^Holding)(env)^
			request := request
			tile, ok := request.resource.tile_data.?
			if !ok {
				_ = mln_engine.resource_request_respond(request, not_found())
				return
			}
			z, x, y := tile.z, tile.x, tile.y
			// The children of tile 7/20/49.
			if sync.atomic_load_explicit(&holding.hold_children, .Seq_Cst) && z == 8 && x / 2 == 20 && y / 2 == 49 {
				sync.guard(&holding.mutex)
				append(&holding.held, request)
				return
			}
			if sync.guard(&holding.mutex) {
				holding.served[mln_style.canonical_tile_id_make(z, x, y)] = {}
			}
			_ = mln_engine.resource_request_respond(request, mln_engine.response_ok(support.arc_clone(holding.tile)))
		},
	)
	still_map_load_json(
		&map_,
		`{"version": 8, "projection": {"type": "vertical-perspective"},
                 "sources": {"ocean": {"type": "vector", "tiles": ["a/{z}/{x}/{y}"]}},
                 "layers": [{"id": "background", "type": "background", "paint": {"background-color": "red"}},
                            {"id": "ocean", "type": "fill", "source": "ocean", "source-layer": "water",
                             "paint": {"fill-color": "blue"}}]}`,
	)

	// The view's center is the corner of tile 7/20/49.
	still_map_jump(&map_, {center = ll(36.6026, -120.9375), zoom = 7.6})
	render_frame_statuses_destroy(display_settle(&map_))

	sync.atomic_store_explicit(&holding.hold_children, true, .Seq_Cst)
	if sync.guard(&holding.mutex) {
		clear(&holding.served)
	}
	events_before := len(map_.events)
	still_map_jump(&map_, zoom(8.2))
	// The frames the map asks for until every tile served has parsed, and
	// one after.
	frames := display_frames_until(
		&map_,
		events_before,
		proc(events: []mln_engine.Map_Event, holding: ^Holding) -> bool {
			parsed := make(map[mln_style.Canonical_Tile_ID]struct{})
			defer delete(parsed)
			for event in events {
				if action, ok := event.(mln_engine.Map_Event_Tile_Action); ok && action.op == .End_Parse {
					parsed[action.id.canonical] = {}
				}
			}
			sync.guard(&holding.mutex)
			if len(holding.served) == 0 {
				return false
			}
			for id in holding.served {
				if id not_in parsed {
					return false
				}
			}
			return true
		},
		holding,
	)
	render_frame_statuses_destroy(frames)
	display_frame_destroy(display_frame(&map_, .Force))
	image := still_map_image(&map_)
	defer mln_style.bitmap_image_destroy(&image)

	testing.expect(t, !holding_is_empty(holding))
	background := 0
	for i := 0; i + 4 <= len(image.data); i += 4 {
		background += int(image.data[i] > 128 && image.data[i + 2] < 128)
	}
	testing.expect_value(t, background, 0)
}

// The tiles of a map's view load once while its render data stays, and
// again for each image after the render data is cleared.
@(test)
tile_loading__a_map_loads_its_tiles_again_after_its_render_data_is_cleared :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	requests := serve(&map_.context_, {
		call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			#partial switch resource.kind {
			case .Tile:
				return file_response("test/fixtures/resources/vector.tile")
			case .Glyphs:
				return file_response("test/fixtures/resources/glyphs.pbf")
			case .Style:
				return file_response("test/fixtures/resources/style_vector.json")
			case .Source:
				return file_response("test/fixtures/resources/source_vector.json")
			case .Sprite_JSON:
				return file_response("test/fixtures/resources/sprite.json")
			case .Sprite_Image:
				return file_response("test/fixtures/resources/sprite.png")
			}
			return not_found()
		},
	})
	defer support.arc_release(requests)
	loads :: proc(requests: ^Requests) -> int {
		return requests_count(requests, .Tile) + requests_count(requests, .Glyphs)
	}

	still_map_jump(&map_, zoom(10.0))
	still_map_load_url(&map_, "https://example.com/maps/streets")
	ITERATIONS :: 3
	// The view's tiles.
	RESOURCES :: 4

	requests_clear(requests)
	for _ in 1 ..= ITERATIONS {
		image_destroy(still_map_render(&map_))
		testing.expectf(t, loads(requests) == RESOURCES, "%v", requests_all(requests))
	}

	requests_clear(requests)
	for i in 1 ..= ITERATIONS {
		mln_engine.map_clear_data(&map_.map_)
		image_destroy(still_map_render(&map_))
		testing.expectf(t, loads(requests) == RESOURCES * i, "%v", requests_all(requests))
	}
}

@(test)
tile_loading__a_heatmap_uses_parent_heat_only_where_children_are_still_loading :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := display_make(still_options_default())
	defer display_destroy(&map_)
	// Parent heat is green, child heat is blue, and counting both would give red.
	holding := holding_create(mln_wire.shared_bytes_create(full_tile_with_id(2)))
	defer support.arc_release(holding)
	holding_install(
		&map_.context_,
		holding,
		proc(env: rawptr, request: mln_rs.Resource_Request) {
			holding := (^^Holding)(env)^
			request := request
			id, ok := request.resource.tile_data.?
			assert(ok)
			response: mln_engine.Response
			switch ([3]i64{i64(id.z), i64(id.x), i64(id.y)}) {
			case {0, 0, 0}:
				response = mln_engine.response_ok(mln_wire.shared_bytes_create(full_tile_with_id(1)))
			case {1, 1, 0}:
				response = point_tile() // No features for this layer.
			case {1, 1, 1}:
				sync.guard(&holding.mutex)
				append(&holding.held, request)
				return
			case:
				response = mln_engine.response_ok(support.arc_clone(holding.tile))
			}
			_ = mln_engine.resource_request_respond(request, response)
		},
	)
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "sources": {"a": {"type": "vector", "tiles": ["a/{z}/{x}/{y}"]}},
        "layers": [{"id":"heat","type":"heatmap","source":"a","source-layer":"l",
            "layout":{"heatmap-geometry-mode":"polygon"},
            "paint":{"heatmap-weight":["case",["==",["id"],1],0.4,0.6],"heatmap-radius":12,
                "heatmap-color":["interpolate",["linear"],["heatmap-density"],0,"transparent",0.35,"lime",0.45,"lime",0.55,"blue",0.65,"blue",0.75,"red"]}}]
    }`,
	)
	still_map_jump(&map_, zoom(0.5))
	render_frame_statuses_destroy(display_settle(&map_))
	sample :: proc(map_: ^Display) -> [4][4]u8 {
		image := still_map_image(map_)
		defer mln_style.bitmap_image_destroy(&image)
		return {pixel(&image, 64, 64), pixel(&image, 192, 64), pixel(&image, 64, 192), pixel(&image, 192, 192)}
	}
	before := sample(&map_)
	// Hold the southeast child so the parent still has to draw there.
	since := display_event_count(&map_)
	still_map_jump(&map_, zoom(1.1))
	frames := display_frames_until(&map_, since, proc(events: []mln_engine.Map_Event, holding: ^Holding) -> bool {
			if holding_is_empty(holding) {
				return false
			}
			parsed := make(map[mln_style.Canonical_Tile_ID]struct{})
			defer delete(parsed)
			for event in events {
				action, ok := event.(mln_engine.Map_Event_Tile_Action)
				if ok && action.op == .End_Parse && action.id.canonical.z == 1 {
					parsed[action.id.canonical] = {}
				}
			}
			return len(parsed) == 3
		}, holding)
	render_frame_statuses_destroy(frames)
	display_frame_destroy(display_frame(&map_, .Force))
	during := sample(&map_)
	requests: [dynamic]mln_rs.Resource_Request
	if sync.guard(&holding.mutex) {
		requests = holding.held
		holding.held = make([dynamic]mln_rs.Resource_Request)
	}
	defer delete(requests)
	for request in requests {
		response := mln_engine.response_ok(support.arc_clone(holding.tile))
		expect_ok(mln_engine.resource_request_respond(request, response))
	}
	render_frame_statuses_destroy(display_settle(&map_))
	after := sample(&map_)
	GREEN :: [4]u8{0, 255, 0, 255}
	BLUE :: [4]u8{0, 0, 255, 255}
	testing.expect_value(t, before, [4][4]u8{GREEN, GREEN, GREEN, GREEN})
	testing.expect_value(t, during, [4][4]u8{BLUE, {}, BLUE, GREEN})
	testing.expect_value(t, after, [4][4]u8{BLUE, {}, BLUE, BLUE})
}

// A tile that has loaded replaces its part of the extrusions of the tile above
// it, though it has none itself and its siblings still load.
@(test)
tile_loading__a_loaded_child_replaces_parent_extrusions_while_its_siblings_load :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := display_make(still_options_default())
	defer display_destroy(&map_)
	holding := holding_create(mln_wire.shared_bytes_create(read_bytes("test/fixtures/map/globe_tile_masks/ocean.mvt")))
	defer support.arc_release(holding)
	holding_install(&map_.context_, holding, proc(env: rawptr, request: mln_rs.Resource_Request) {
		holding := (^^Holding)(env)^
		request := request
		id, ok := request.resource.tile_data.?
		assert(ok)
		if id.z == 0 {
			_ = mln_engine.resource_request_respond(request, mln_engine.response_ok(support.arc_clone(holding.tile)))
		} else if id.z == 1 && id.x == 0 && id.y == 0 {
			_ = mln_engine.resource_request_respond(request, point_tile())
		} else {
			sync.guard(&holding.mutex)
			append(&holding.held, request)
		}
	})
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "sources": {"a": {"type": "vector", "tiles": ["a/{z}/{x}/{y}"]}},
        "layers": [{"id":"volume","type":"fill-extrusion","source":"a","source-layer":"water",
            "paint":{"fill-extrusion-height":100}}]
    }`,
	)
	still_map_jump(&map_, zoom(0.5))
	render_frame_statuses_destroy(display_settle(&map_))
	since := display_event_count(&map_)
	still_map_jump(&map_, zoom(1.1))
	frames := display_frames_until(&map_, since, proc(events: []mln_engine.Map_Event) -> bool {
		for event in events {
			action := event.(mln_engine.Map_Event_Tile_Action) or_continue
			if action.op == .End_Parse && action.id.canonical.z == 1 {
				return true
			}
		}
		return false
	})
	render_frame_statuses_destroy(frames)
	display_frame_destroy(display_frame(&map_, .Force))
	image := still_map_image(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, pixel(&image, 64, 64).a, 0)
	testing.expect_value(t, pixel(&image, 192, 64).a, 255)

	requests: [dynamic]mln_rs.Resource_Request
	if sync.guard(&holding.mutex) {
		requests = holding.held
		holding.held = make([dynamic]mln_rs.Resource_Request)
	}
	defer delete(requests)
	for request in requests {
		expect_ok(mln_engine.resource_request_respond(request, no_content()))
	}
	render_frame_statuses_destroy(display_settle(&map_))
}
