#+test
#+private file
package mln_builtins

import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

@(test)
sources__tileset__tests__data_from_the_network_is_fresh_until_it_expires :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := Tileset_Tile {
		resource = mln_engine.resource_source("tiles"),
		fetch    = Fetch_Idle{},
	}
	defer tileset_tile_destroy(&tile)
	tile.from_network = true
	testing.expect(t, tileset_tile_is_fresh(&tile, mln_engine.Timestamp(10)), "data that never expires")
	tile.caching.expires = mln_engine.Timestamp(5)
	testing.expect(t, tileset_tile_is_fresh(&tile, mln_engine.Timestamp(4)))
	testing.expect(t, !tileset_tile_is_fresh(&tile, mln_engine.Timestamp(5)))
	testing.expect(
		t,
		!tileset_tile_is_requesting_network(&tile) && tileset_tile_is_idle(&tile),
		"a new tile asks nothing",
	)
}

@(test)
sources__tileset__tests__raw_304_from_direct_file_source_restores_withheld_bytes_before_replacing_prior :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	tile := Tileset_Tile {
		resource = mln_engine.resource_source("tiles"),
		fetch    = Fetch_Idle{},
	}
	defer tileset_tile_destroy(&tile)
	withheld_tile := make([dynamic]u8)
	append(&withheld_tile, "withheld-tile")
	cached := mln_engine.response_ok(mln_wire.shared_bytes_create(withheld_tile))
	cached.etag = strings.clone(`"v1"`)
	cached.caching.expires = mln_engine.Timestamp(10)
	cached.caching.must_revalidate = true

	decision := mln_engine.evaluate_cached(cached, mln_engine.Timestamp(20))
	withheld, is_withheld := &decision.(mln_engine.Cache_Decision_Withhold_And_Revalidate)
	if !testing.expectf(t, is_withheld, "expected WithholdAndRevalidate, got %v", decision) {
		mln_engine.cache_decision_destroy(&decision)
		return
	}
	// The tile takes the decision's prior.
	tile.resource.prior = withheld.prior

	raw_304 := mln_engine.response_not_modified()
	raw_304.caching.expires = mln_engine.Timestamp(100)
	resolved := tileset_tile_resolve_network_response(&tile, raw_304)
	defer mln_engine.response_destroy(&resolved)

	data := mln_engine.response_data(&resolved)
	testing.expect(t, data != nil && string(data.bytes[:]) == "withheld-tile")
	testing.expect_value(t, resolved.etag, Maybe(string)(`"v1"`))
	testing.expect_value(t, resolved.caching.expires, Maybe(mln_engine.Timestamp)(mln_engine.Timestamp(100)))
	prior, ok := tile.resource.prior.?
	testing.expect(t, ok && prior.withheld == nil && prior.etag == Maybe(string)(`"v1"`))
}

@(test)
sources__tileset__tests__volatile_policy_applies_to_cache_and_network_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile := Tileset_Tile {
		resource = mln_engine.resource_source("tiles"),
		fetch    = Fetch_Idle{},
	}
	defer tileset_tile_destroy(&tile)
	params := Network_Params {
		volatile                = true,
		minimum_update_interval = 0,
	}
	testing.expect_value(
		t,
		tileset_tile_resource_for(&tile, .Cache, params).storage_policy,
		mln_engine.Storage_Policy.Volatile,
	)
	testing.expect_value(
		t,
		tileset_tile_resource_for(&tile, .Network, params).storage_policy,
		mln_engine.Storage_Policy.Volatile,
	)
}

// A tile with a request with `method` under way, and the file source's side of
// that request. Free them with `tileset_tile_destroy` and
// `mln_engine.responder_destroy`.
requesting :: proc(method: Method) -> (tile: Tileset_Tile, responder: mln_engine.Responder) {
	request: mln_engine.Request
	request, responder = mln_engine.request_make({
		call = proc(env: rawptr, response: mln_engine.Response) {
			response := response
			mln_engine.response_destroy(&response)
		},
	})
	tile = Tileset_Tile {
		resource = mln_engine.resource_source("tiles"),
		fetch    = Fetch_Idle{},
	}
	switch method {
	case .Cache:
		tile.fetch = Fetch_Cache{request}
	case .Network:
		tile.fetch = Fetch_Network{request, Network_Params{}}
	}
	return tile, responder
}

// Destroying a tile cancels the request it has under way, whichever it is.
destroying_a_tile_cancels_its_request :: proc(t: ^testing.T, method: Method, loc := #caller_location) {
	tile, responder := requesting(method)
	defer mln_engine.responder_destroy(&responder)
	testing.expect(t, !mln_engine.responder_is_cancelled(&responder), "under way", loc = loc)
	testing.expect(t, !tileset_tile_is_idle(&tile), loc = loc)
	tileset_tile_destroy(&tile)
	testing.expect(t, mln_engine.responder_is_cancelled(&responder), "cancelled", loc = loc)
	testing.expect(t, tileset_tile_is_idle(&tile), loc = loc)
	tileset_tile_destroy(&tile) // Idempotent.
}

@(test)
port__sources__tileset__destroying_a_tile_cancels_its_cache_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	destroying_a_tile_cancels_its_request(t, .Cache)
}

@(test)
port__sources__tileset__destroying_a_tile_cancels_its_network_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	destroying_a_tile_cancels_its_request(t, .Network)
}

// Every path that replaces a tile's request stops it first: a cache request's
// answer, a tile that becomes optional, a refresh and a retry.
stopping_a_tile_cancels_its_request :: proc(t: ^testing.T, method: Method, loc := #caller_location) {
	tile, responder := requesting(method)
	defer mln_engine.responder_destroy(&responder)
	defer tileset_tile_destroy(&tile)
	testing.expect_value(t, tileset_tile_is_requesting_network(&tile), method == .Network, loc)
	testing.expect(t, !mln_engine.responder_is_cancelled(&responder), "under way", loc = loc)
	tileset_tile_stop(&tile)
	testing.expect(t, mln_engine.responder_is_cancelled(&responder), "cancelled", loc = loc)
	testing.expect(t, tileset_tile_is_idle(&tile), loc = loc)
	testing.expect(t, !tileset_tile_is_requesting_network(&tile), loc = loc)
	tileset_tile_stop(&tile) // An idle tile stays idle.
	testing.expect(t, tileset_tile_is_idle(&tile), loc = loc)
}

@(test)
port__sources__tileset__stopping_a_tile_cancels_its_cache_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	stopping_a_tile_cancels_its_request(t, .Cache)
}

@(test)
port__sources__tileset__stopping_a_tile_cancels_its_network_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	stopping_a_tile_cancels_its_request(t, .Network)
}

// The device that the tests of this package draw on: of the backend that
// `MLN_RENDER_BACKEND` names, or without it the system's own.
@(private, require_results)
test_device :: proc() -> (device: mln_engine.Target_Device, err: mln_style.Error) {
	backend, options, named := mln_engine.backend_from_env() or_return
	if named {
		return mln_engine.target_device_with_backend(backend, options)
	}
	return mln_engine.target_device_make(mln_engine.DEVICE_OPTIONS_DEFAULT)
}

// Whether this machine has it: only a machine without one skips a test, and a device
// that fails otherwise fails it.
@(private, require_results)
has_test_device :: proc() -> bool {
	device, err := test_device()
	if err != nil {
		return !testkit.device_missing(err.message)
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// A continuous map of 64 by 64 points, drawn on this thread, whose tile
// requests wait in `stub`, a file source with a cache, for the test to answer.
Tile_Map :: struct {
	stub:       ^mln_engine.Stub_File_Source, // Strong.
	// The stub's own, which says that it answers cache-only requests.
	vtable:     mln_engine.File_Source_VTable,
	pool:       mln_engine.Pool, // Owned; without threads.
	ctx:        mln_engine.Context, // Owned.
	map_:       mln_engine.Map, // Owned.
	// What the tiles reported since `tile_map_operations` last took it.
	operations: [dynamic]mln_engine.Tile_Operation, // Owned.
}

// The map must stay where it is: its stub reads `vtable`. Free it with
// `tile_map_destroy`, whether or not this succeeds.
tile_map_init :: proc(t: ^testing.T, self: ^Tile_Map, style: string, zoom: f64, loc := #caller_location) -> bool {
	self.stub = mln_engine.stub_file_source_create(.Manual)
	self.vtable = self.stub.file_source.vtable^
	self.vtable.supports_cache_only = proc(_: ^mln_engine.File_Source) -> bool {return true}
	self.stub.file_source.vtable = &self.vtable
	self.pool = mln_engine.pool_local()
	self.ctx = mln_engine.context_with_pool_and_file_source(
		registry(),
		mln_engine.pool_clone(&self.pool),
		mln_engine.file_source_retain(&self.stub.file_source),
	)
	err: mln_style.Error
	self.map_, err = mln_engine.context_create_map(&self.ctx, mln_engine.MAP_OPTIONS_DEFAULT)
	testing.expect(t, err == nil, "map", loc = loc) or_return
	size := mln_style.Size{64, 64}
	device: mln_engine.Target_Device
	device, err = test_device()
	testing.expect(t, err == nil, "device", loc = loc) or_return
	err = mln_engine.map_set_target(&self.map_, mln_engine.Map_Target_Offscreen{size = size, device = device})
	testing.expect(t, err == nil, "target", loc = loc) or_return
	load_err := mln_engine.map_set_style_json(&self.map_, style)
	testing.expect(t, load_err == nil, "style", loc = loc) or_return
	mln_engine.map_jump_to(&self.map_, &mln_engine.Camera_Options{zoom = zoom})
	return tile_map_run(t, self, loc)
}

tile_map_destroy :: proc(self: ^Tile_Map) {
	mln_engine.map_destroy(&self.map_)
	mln_engine.context_destroy(&self.ctx)
	mln_engine.pool_destroy(&self.pool)
	support.arc_release(self.stub)
	delete(self.operations)
}

// Draws the frames and runs the tasks that the map has now, and those they
// lead to.
tile_map_run :: proc(t: ^testing.T, self: ^Tile_Map, loc := #caller_location) -> bool {
	for _ in 0 ..< 8 {
		result, err := mln_engine.map_render(&self.map_, .Force)
		testing.expectf(t, err == nil, "render: %v", err, loc = loc) or_return
		mln_engine.frame_result_destroy(&result)
		mln_engine.pool_run_all(&self.pool)
		events := mln_engine.map_drain_events(&self.map_)
		defer delete(events, context.allocator)
		for &event in events {
			if action, ok := event.(mln_engine.Map_Event_Tile_Action); ok {
				append(&self.operations, action.op)
			}
			mln_engine.map_event_destroy(&event)
		}
	}
	return true
}

// How many times the tiles reported `op` since this was last asked of any.
tile_map_operations :: proc(self: ^Tile_Map, op: mln_engine.Tile_Operation) -> (count: int) {
	for reported in self.operations {
		count += int(reported == op)
	}
	clear(&self.operations)
	return count
}

// The ids of the features that the source "tiles" shows, in temp memory.
tile_map_ids :: proc(t: ^testing.T, self: ^Tile_Map, loc := #caller_location) -> []u64 {
	layers := make([dynamic]string)
	append(&layers, strings.clone("points"))
	options := mln_engine.source_query_options_make(layers, nil)
	defer mln_engine.source_query_options_destroy(&options)
	features, err := mln_engine.map_query_source_features(&self.map_, "tiles", &options)
	testing.expectf(t, err == nil, "query: %v", err, loc = loc)
	defer delete(features)
	ids := make([dynamic]u64, context.temp_allocator)
	for &feature in features {
		append(&ids, feature.id.(u64) or_else max(u64))
		mln_engine.tile_feature_destroy(&feature)
	}
	return ids[:]
}

// Takes the oldest request that waits, which must be `method`'s for `url`.
// Free both with their `_destroy` procs.
tile_map_take :: proc(
	t: ^testing.T,
	self: ^Tile_Map,
	method: mln_engine.Loading_Method,
	url: string,
	loc := #caller_location,
) -> (
	resource: mln_engine.Resource,
	responder: mln_engine.Responder,
	ok: bool,
) {
	resource, responder, ok = mln_engine.stub_file_source_take_first(self.stub, proc(_: ^mln_engine.Resource) -> bool {
		return true
	})
	testing.expect(t, ok, "a request waits", loc = loc) or_return
	testing.expect_value(t, resource.loading_method, method, loc)
	testing.expect_value(t, resource.url, url, loc)
	return
}

// A vector tile whose layer "points" has a point in the middle with the id `id`.
point_tile :: proc(id: u8) -> mln_engine.Response {
	tile := make([dynamic]u8)
	append(&tile, 0x1a, 0x1b) // layers: 27 bytes
	append(&tile, 0x78, 2) // version
	append(&tile, 0x0a, 6) // name
	append(&tile, "points")
	append(&tile, 0x12, 11) // features: 11 bytes
	append(&tile, 0x08, id, 0x18, 1) // id, and the type POINT
	append(&tile, 0x22, 5, 0x09, 0x80, 0x20, 0x80, 0x20) // MoveTo(2048, 2048)
	append(&tile, 0x28, 0x80, 0x20) // extent: 4096
	tile[1] = u8(len(tile) - 2)
	return mln_engine.response_ok(mln_wire.shared_bytes_create(tile))
}

VECTOR_STYLE :: `{"version":8,"sources":{"tiles":{"type":"vector","tiles":["{z}/{x}/{y}"]}},"layers":[{"id":"points","type":"circle","source":"tiles","source-layer":"points"}]}`
CUT_STYLE :: `{"version":8,"sources":{"tiles":{"type":"vector","tiles":["{z}/{x}/{y}"],"maxzoom":0}},"layers":[{"id":"points","type":"circle","source":"tiles","source-layer":"points"}]}`

// The whole life of a tile's requests: the cache first, its copy shown while
// the network revalidates it, and then one network request that stays open for
// new data, for errors, which report once each streak, and for its source's
// new settings.
@(test)
port__sources__tileset__a_tile_asks_the_cache_and_then_keeps_one_network_request :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_test_device()) do return
	tiles: Tile_Map
	defer tile_map_destroy(&tiles)
	if !tile_map_init(t, &tiles, VECTOR_STYLE, 0) do return

	resource, responder, ok := tile_map_take(t, &tiles, .Cache_Only, "0/0/0")
	if !ok do return
	testing.expect(t, resource.prior == nil, "the first request revalidates nothing")
	mln_engine.resource_destroy(&resource)
	cached := point_tile(1)
	cached.etag = strings.clone("a")
	mln_engine.responder_send(&responder, cached)
	mln_engine.responder_destroy(&responder)
	if !tile_map_run(t, &tiles) do return
	testing.expect_value(t, len(tile_map_ids(t, &tiles)), 1)
	testing.expect_value(t, tile_map_operations(&tiles, .Load_From_Cache), 1)

	resource, responder, ok = tile_map_take(t, &tiles, .Network_Only, "0/0/0")
	if !ok do return
	prior, has_prior := resource.prior.?
	testing.expect(t, has_prior && prior.etag == Maybe(string)("a") && prior.withheld == nil)
	testing.expect_value(t, resource.storage_policy, mln_engine.Storage_Policy.Permanent)
	mln_engine.resource_destroy(&resource)

	// A 304, and then the bytes that the tile has, keep its data.
	mln_engine.responder_send(&responder, mln_engine.response_not_modified())
	mln_engine.responder_send(&responder, point_tile(1))
	if !tile_map_run(t, &tiles) do return
	testing.expect(t, slice.equal(tile_map_ids(t, &tiles), []u64{1}))
	testing.expect_value(t, tile_map_operations(&tiles, .Start_Parse), 0)

	mln_engine.responder_send(&responder, point_tile(2))
	if !tile_map_run(t, &tiles) do return
	testing.expect(t, slice.equal(tile_map_ids(t, &tiles), []u64{2}))

	// Each streak of errors reports once.
	clear(&tiles.operations)
	for _ in 0 ..< 2 {
		mln_engine.responder_send(
			&responder,
			mln_engine.response_error(mln_engine.resource_error_make(.Server, "down")),
		)
	}
	if !tile_map_run(t, &tiles) do return
	testing.expect_value(t, tile_map_operations(&tiles, .Error), 1)
	mln_engine.responder_send(&responder, point_tile(2))
	mln_engine.responder_send(&responder, mln_engine.response_error(mln_engine.resource_error_make(.Server, "down")))
	mln_engine.responder_send(&responder, point_tile(3))
	if !tile_map_run(t, &tiles) do return
	testing.expect_value(t, tile_map_operations(&tiles, .Error), 1)
	testing.expect(t, slice.equal(tile_map_ids(t, &tiles), []u64{3}))
	testing.expect(t, !mln_engine.responder_is_cancelled(&responder), "the request stays open")
	resource, _, ok = mln_engine.stub_file_source_take_newest(tiles.stub)
	testing.expect(t, !ok, "one request at a time")

	// New settings replace the request, which carries them.
	err := map_set_style_source_options(&tiles.map_, "tiles", {volatile = true})
	testing.expect(t, err == nil, "volatile")
	if !tile_map_run(t, &tiles) do return
	testing.expect(t, mln_engine.responder_is_cancelled(&responder), "the old request")
	mln_engine.responder_destroy(&responder)
	resource, responder, ok = tile_map_take(t, &tiles, .Network_Only, "0/0/0")
	if !ok do return
	testing.expect_value(t, resource.storage_policy, mln_engine.Storage_Policy.Volatile)
	mln_engine.resource_destroy(&resource)
	mln_engine.responder_destroy(&responder)
}

// The tiles cut from one tile at the tileset's last zoom ask for it, and take
// it from memory once the network brought it to one of them.
@(test)
port__sources__tileset__cut_tiles_share_the_tile_that_the_network_brought :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_test_device()) do return
	tiles: Tile_Map
	defer tile_map_destroy(&tiles)
	if !tile_map_init(t, &tiles, CUT_STYLE, 1) do return
	cached := mln_engine.stub_file_source_take_held(tiles.stub)
	defer {
		support.destroy_all(cached[:], mln_engine.stub_file_source_take_held_result_destroy)
		delete(cached, context.allocator)
	}
	testing.expect(t, len(cached) >= 4)
	for &held in cached {
		testing.expect_value(t, held.resource.url, "0/0/0")
		testing.expect_value(t, held.resource.loading_method, mln_engine.Loading_Method.Cache_Only)
	}
	if len(cached) == 0 do return

	mln_engine.responder_send(&cached[0].responder, mln_engine.response_not_found("miss"))
	if !tile_map_run(t, &tiles) do return
	resource, responder, ok := tile_map_take(t, &tiles, .Network_Only, "0/0/0")
	if !ok do return
	defer mln_engine.responder_destroy(&responder)
	testing.expect(t, resource.prior == nil, "a miss leaves nothing to revalidate")
	mln_engine.resource_destroy(&resource)
	mln_engine.responder_send(&responder, point_tile(7))
	if !tile_map_run(t, &tiles) do return

	// The network's data never expires, so it is all that the others need.
	for &held in cached[1:] {
		mln_engine.responder_send(&held.responder, mln_engine.response_not_found("miss"))
	}
	if !tile_map_run(t, &tiles) do return
	held := mln_engine.stub_file_source_held(tiles.stub)
	defer mln_engine.stub_file_source_resources_destroy(&held)
	testing.expect_value(t, len(held), 0)
	ids := tile_map_ids(t, &tiles)
	testing.expect(t, len(ids) > 0)
	for id in ids {
		testing.expect_value(t, id, 7)
	}
}
