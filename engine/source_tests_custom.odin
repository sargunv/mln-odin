#+test
#+private file
package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// A callback-driven source of one layer kind, drawn with the camera of a
// `Source_Test`, whose provider hands its requests to the test. Free it with
// `scene_destroy`.
Scene :: struct {
	test:     Source_Test, // Owned.
	source:   mln_style.Source, // Owned.
	render:   Render_Source, // Owned.
	store:    Tile_Store, // Owned.
	requests: support.Receiver(Tile_Request), // Owned.
	refresh:  ^Tile_Invalidator, // Strong.
}

scene_destroy :: proc(self: ^Scene) {
	source_test_destroy(&self.test)
	mln_style.source_destroy(&self.source)
	render_source_destroy(&self.render)
	tile_store_destroy(&self.store)
	support.receiver_destroy(&self.requests)
	support.arc_release(self.refresh)
	self^ = {}
}

// Takes ownership of `options`. An error ends the test `t`.
scene_make :: proc(
	t: ^testing.T,
	kind: mln_style.Source_Kind,
	options: Tile_Source_Options,
	loc := #caller_location,
) -> Scene {
	builder := registry_builder()
	defer registry_builder_destroy(&builder)
	ty, register_err := tile_source_type_register(&builder, "custom", kind)
	defer tile_source_type_destroy(&ty)
	expect_ok(t, register_err, loc)
	registry_ := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry_)
	test := source_test_make()
	file_source := stub_file_source_create(.Synchronous)
	pool_ := pool()
	defer pool_destroy(&pool_)
	map_, map_err := map_with_file_source(
		&file_source.file_source,
		MAP_OPTIONS_DEFAULT,
		support.arc_clone(registry_),
		&pool_,
	)
	defer map_destroy(&map_)
	expect_ok(t, map_err, loc)
	style_err := map_set_style_json(&map_, `{"version":8,"sources":{},"layers":[]}`)
	require(t, style_err == nil, "the empty style", loc)
	send, requests := support.channel_make(Tile_Request, tile_request_destroy)
	attribution: Maybe(string)
	if text, ok := options.attribution.?; ok {
		attribution = strings.clone(text, context.temp_allocator)
	}
	made, refresh, source_err := tile_source_type_source(
		&ty,
		"source",
		options,
		support.closure_create(send, proc(env: rawptr, request: Tile_Request) {
				assert(support.sender_send((^support.Sender(Tile_Request))(env)^, request))
			}, support.sender_destroy),
	)
	expect_ok(t, source_err, loc)
	expect_ok(t, map_add_source(&map_, made), loc)
	added := map_source(&map_, "source")
	require(t, added != nil, "the map's source", loc)
	source := mln_style.source_clone(added)
	text, ok := registry_source_attribution(registry_, &source)
	defer delete(text)
	registered: Maybe(string) = text if ok else nil
	testing.expect_value(t, registered, attribution, loc = loc)
	store := source_test_store(&test)
	render, created := create(registry_, &source, &store)
	require(t, created, "a render source", loc)
	return {test = test, source = source, render = render, store = store, requests = requests, refresh = refresh}
}

scene_frame :: proc(self: ^Scene, visible: bool) {
	tile_store_receive(&self.store)
	scene_update(self, visible)
}

// The part of `scene_frame` after it takes in what arrived.
scene_update :: proc(self: ^Scene, visible: bool) {
	layers: [dynamic]^Erased_Evaluated_Layer
	#partial switch mln_style.source_info(&self.source).layer_kind {
	case .Geometry:
		layers = circle_layers()
	case .Raster_Dem:
		layers = tiled_layers(.Raster_Dem)
	case:
		layers = tiled_layers(.Raster)
	}
	defer layers_destroy(&layers)
	parameters := source_test_parameters(&self.test, .Static, nil)
	defer tile_parameters_destroy(&parameters)
	render_source_update(
		&self.render,
		&self.store,
		mln_style.source_clone(&self.source),
		layers[:],
		visible,
		false,
		&parameters,
	)
	tile_store_drive(&self.store)
}

scene_settle :: proc(self: ^Scene) {
	scene_frame(self, true)
	scene_wait_until_loaded(self)
}

scene_wait_until_loaded :: proc(self: ^Scene) {
	for !render_source_is_loaded(&self.render, &self.store) {
		source_test_turn(&self.test, &self.store)
	}
}

// The oldest request that waits, which the caller owns; the test `t` ends
// without one.
scene_request :: proc(t: ^testing.T, self: ^Scene, loc := #caller_location) -> Tile_Request {
	request, ok, _ := support.receiver_try_recv(self.requests)
	require(t, ok, "a tile fetch", loc)
	return request
}

// The oldest request that waits, if any, which the caller owns.
try_next_request :: proc(self: ^Scene) -> (request: Tile_Request, ok: bool) {
	request, ok, _ = support.receiver_try_recv(self.requests)
	return
}

// The ids of the source's features. In temp memory.
scene_ids :: proc(t: ^testing.T, self: ^Scene, loc := #caller_location) -> []mln_style.Identifier {
	tiles := scene_tiles(t, self, loc)
	options: Source_Query_Options
	features, err := source_tiles_query_source_features(tiles, &options, nil, &mln_style.mercator)
	defer {
		support.destroy_list(&features, tile_feature_destroy)
	}
	expect_ok(t, err, loc)
	ids := make([]mln_style.Identifier, len(features), context.temp_allocator)
	for &feature, i in features {
		ids[i] = mln_style.identifier_clone(&feature.id, context.temp_allocator)
	}
	return ids
}

// The source's tiles in the store. Borrowed: valid until the store changes.
scene_tiles :: proc(t: ^testing.T, self: ^Scene, loc := #caller_location) -> ^Source_Tiles {
	key, ok := render_source_tiles(&self.render)
	require(t, ok, "a source with tiles", loc)
	tiles := &self.store.sources[key]
	require(t, tiles != nil, "the source's tiles", loc)
	return tiles
}

expect_ids :: proc(t: ^testing.T, self: ^Scene, expected: []mln_style.Identifier, loc := #caller_location) {
	ids := scene_ids(t, self, loc)
	same := len(ids) == len(expected)
	for i in 0 ..< min(len(ids), len(expected)) {
		same &&= mln_style.identifier_equal(&ids[i], &expected[i])
	}
	testing.expectf(t, same, "the source's features are %v, not %v", ids, expected, loc = loc)
}

// Whether no request waits. Destroys a request that does.
no_request :: proc(self: ^Scene) -> bool {
	request, ok, _ := support.receiver_try_recv(self.requests)
	if ok {
		tile_request_destroy(&request)
	}
	return !ok
}

// The first tile of the cover of the scene's source. Borrowed: valid until the
// store changes.
first_tile :: proc(t: ^testing.T, tiles: ^Source_Tiles, loc := #caller_location) -> ^Tile {
	cover := source_tiles_cover(tiles)
	tile, ok := source_tiles_cover_next(&cover)
	require(t, ok, "a tile of the cover", loc)
	return tile
}

// Whether one of the store's events, which it takes, is an error.
took_error :: proc(store: ^Tile_Store) -> bool {
	events := tile_store_take_events(store)
	defer delete(events)
	error := false
	for &event in events {
		if _, ok := &event.(Store_Event_Error); ok {
			error = true
		}
		store_event_destroy(&event)
	}
	return error
}

// A reply of one feature with the id `n`, a point.
point :: proc(n: u64) -> Tile_Reply {
	feature := geo_json_feature_default()
	feature.id = n
	feature.geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(4096), i16(4096)))
	features := make([dynamic]Geo_Json_Feature)
	append(&features, feature)
	return Tile_Payload(Tile_Payload_Geometry{Tile_Tile_Data(shared_geo_json_features_create(features))})
}

// A reply of an image. Takes ownership of `data`, a strong reference.
image :: proc(data: Data) -> Tile_Reply {
	return Tile_Payload(Tile_Payload_Image(data))
}

// A job that sends one value. Takes ownership of `send`.
sending :: proc(send: support.Sender(struct {})) -> support.Job {
	return support.job_make(send, proc(send: ^support.Sender(struct {})) {
		assert(support.sender_send(send^))
	}, proc(send: ^support.Sender(struct {})) {
		support.sender_destroy(send)
	})
}

received :: proc(receiver: support.Receiver(struct {})) -> bool {
	_, ok, _ := support.receiver_try_recv(receiver)
	return ok
}

// An error ends the test with its text.
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

// Ends the test without `ok`.
require :: proc(t: ^testing.T, ok: bool, what: string, loc := #caller_location) {
	if !ok {
		testing.fail_now(t, what, loc)
	}
}

lat_lng :: proc(t: ^testing.T, lat, lon: f64, loc := #caller_location) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(lat, lon)
	expect_ok(t, err, loc)
	return location
}

Shared_Sender :: struct {
	using arc: support.Arc,
	sender:    support.Sender(Tile_Request), // Owned.
}

@(test)
source__tests__custom__restyling_keeps_an_unchanged_sources_fetch_and_invalidation :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder()
	defer registry_builder_destroy(&builder)
	sender, requests := support.channel_make(Tile_Request, tile_request_destroy)
	defer support.receiver_destroy(&requests)
	send := support.arc_create(Shared_Sender{sender = sender}, proc(self: ^Shared_Sender) {
		support.sender_destroy(&self.sender)
	})
	defer support.arc_release(send)
	create_source :: proc(
		env: rawptr,
		_: string,
		_: string,
		allocator: runtime.Allocator,
	) -> (
		options: Tile_Source_Options,
		provider: support.Closure(proc(env: rawptr, request: Tile_Request)),
		err: Maybe(string),
	) {
		send := support.weak_upgrade((^support.Weak(Shared_Sender))(env)^)
		assert(send != nil)
		provider = support.closure_create(send, proc(env: rawptr, request: Tile_Request) {
				assert(support.sender_send((^^Shared_Sender)(env)^.sender, request))
			}, proc(env: ^^Shared_Sender) {
				support.arc_release(env^)
			}, allocator)
		return TILE_SOURCE_OPTIONS_DEFAULT, provider, nil
	}
	ty, register_err := tile_source_type_register_json(
		&builder,
		"custom",
		.Raster,
		support.closure_create(support.arc_downgrade(send), create_source, support.weak_release),
	)
	expect_ok(t, register_err)
	tile_source_type_destroy(&ty)
	registry_ := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry_)
	file_source := stub_file_source_create(.Synchronous)
	pool_ := pool()
	defer pool_destroy(&pool_)
	map_, map_err := map_with_file_source(
		&file_source.file_source,
		MAP_OPTIONS_DEFAULT,
		support.arc_clone(registry_),
		&pool_,
	)
	defer map_destroy(&map_)
	expect_ok(t, map_err)
	STYLE :: `{"version":8,"sources":{"source":{"type":"custom"}},"layers":[]}`
	require(t, map_set_style_json(&map_, STYLE) == nil, "the style")
	test := source_test_make()
	defer source_test_destroy(&test)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	source := map_source(&map_, "source")
	require(t, source != nil, "the map's source")
	render, created := create(registry_, source, &store)
	defer render_source_destroy(&render)
	require(t, created, "a render source")
	frame :: proc(t: ^testing.T, map_: ^Map, test: ^Source_Test, store: ^Tile_Store, render: ^Render_Source) {
		source := map_source(map_, "source")
		require(t, source != nil, "the map's source")
		layers := tiled_layers(.Raster)
		defer layers_destroy(&layers)
		parameters := source_test_parameters(test, .Static, nil)
		defer tile_parameters_destroy(&parameters)
		render_source_update(render, store, mln_style.source_clone(source), layers[:], true, false, &parameters)
		tile_store_drive(store)
	}
	frame(t, &map_, &test, &store, &render)
	pending, fetched, _ := support.receiver_try_recv(requests)
	require(t, fetched, "a tile fetch")
	defer tile_request_destroy(&pending)
	require(t, map_set_style_json(&map_, STYLE) == nil, "the style again")
	frame(t, &map_, &test, &store, &render)
	testing.expect(t, !tile_request_is_cancelled(&pending))
	again, refetched, _ := support.receiver_try_recv(requests)
	testing.expect(t, !refetched)
	tile_request_destroy(&again)

	require(t, map_set_style_json(&map_, STYLE) == nil, "the style once more")
	expect_ok(t, map_invalidate_source_tiles(&map_, "source", pending.id))
	testing.expect(t, tile_request_is_cancelled(&pending))
}

@(test)
source__tests__custom__invalidation_refreshes_the_features_a_still_image_waits_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := TILE_SOURCE_OPTIONS_DEFAULT
	options.attribution = strings.clone("Local data")
	scene := scene_make(t, .Geometry, options)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	request := scene_request(t, &scene)
	id := request.id
	responding := thread.create_and_start_with_poly_data(&request, proc(request: ^Tile_Request) {
			tile_request_respond(request^, point(1))
			request^ = {}
		}, init_context = context)
	thread.join(responding)
	thread.destroy(responding)
	scene_settle(&scene)
	expect_ids(t, &scene, {u64(1)})

	tile_invalidator_invalidate(scene.refresh, id)
	scene_frame(&scene, true)
	testing.expect(t, !render_source_is_loaded(&scene.render, &scene.store))
	tile_request_respond(scene_request(t, &scene), point(1))
	scene_settle(&scene)
	expect_ids(t, &scene, {u64(1)})

	tile_invalidator_invalidate_all(scene.refresh)
	scene_frame(&scene, true)
	tile_request_respond(scene_request(t, &scene), point(2))
	scene_settle(&scene)
	expect_ids(t, &scene, {u64(2)})
}

a_failed_refresh_keeps_geometry_available_for_a_new_filter :: proc(t: ^testing.T, filter_during_refresh: bool) {
	scene := scene_make(t, .Geometry, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	tile_request_respond(scene_request(t, &scene), point(1))
	scene_settle(&scene)
	tile_invalidator_invalidate_all(scene.refresh)
	scene_frame(&scene, true)
	if !filter_during_refresh {
		tile_request_respond(scene_request(t, &scene), {}, mln_style.error_failed("offline"))
		scene_settle(&scene)
	}

	draws_circle :: proc(t: ^testing.T, scene: ^Scene) -> bool {
		contents := tile_contents(first_tile(t, scene_tiles(t, scene)))
		require(t, contents != nil, "the tile's contents")
		geometry := contents_geometry(contents)
		require(t, geometry != nil, "the tile's geometry")
		return layout_buckets_contains_key(&geometry.result.layer_render_data, "id")
	}
	testing.expect(t, draws_circle(t, &scene))
	registry_ := registry()
	defer support.arc_release(registry_)
	layer_, layer_err := mln_style.layer_make(registry_.style, "circle", "id", "source")
	defer mln_style.layer_destroy(&layer_)
	expect_ok(t, layer_err)
	expression := mln_style.shared_expr_create(mln_style.expr_literal(false))
	filter := mln_style.Filter {
		expression    = expression,
		legacy_filter = nil,
		allocator     = context.allocator,
	}
	defer mln_style.filter_destroy(&filter)
	mln_style.layer_set_filter(&layer_, &filter)
	style_ := mln_style.layer_style_recover(mln_style.Circle, layer_.style)
	require(t, style_ != nil, "a circle layer")
	filtered := evaluated_layer_registered(style_)
	defer support.arc_release(filtered)
	{
		parameters := source_test_parameters(&scene.test, .Static, nil)
		defer tile_parameters_destroy(&parameters)
		render_source_update(
			&scene.render,
			&scene.store,
			mln_style.source_clone(&scene.source),
			{&filtered.erased_evaluated_layer},
			true,
			true,
			&parameters,
		)
	}
	tile_store_drive(&scene.store)
	if filter_during_refresh {
		for draws_circle(t, &scene) {
			source_test_turn(&scene.test, &scene.store)
		}
		testing.expect(t, !render_source_is_loaded(&scene.render, &scene.store))
		tile_request_respond(scene_request(t, &scene), {}, mln_style.error_failed("offline"))
	}
	scene_wait_until_loaded(&scene)
	testing.expect(t, !draws_circle(t, &scene))
	expect_ids(t, &scene, {u64(1)})
}

@(test)
source__tests__custom__a_failed_refresh_keeps_geometry_available_for_a_new_filter__case_1_filter_after_failure :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_failed_refresh_keeps_geometry_available_for_a_new_filter(t, false)
}

@(test)
source__tests__custom__a_failed_refresh_keeps_geometry_available_for_a_new_filter__case_2_filter_during_refresh :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_failed_refresh_keeps_geometry_available_for_a_new_filter(t, true)
}

@(test)
source__tests__custom__one_tms_row_refreshes_without_disturbing_the_other_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := TILE_SOURCE_OPTIONS_DEFAULT
	options.scheme = .Tms
	options.zoom_range = mln_style.Range(u8) {
		min = 1,
		max = 1,
	}
	options.tile_size = 256
	scene := scene_make(t, .Raster, options)
	defer scene_destroy(&scene)
	scene_frame(&scene, true)
	ids := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
	for {
		request := try_next_request(&scene) or_break
		append(&ids, request.id)
		tile_request_respond(request, Tile_Reply_Empty{})
	}
	slice.sort_by_cmp(ids[:], mln_style.canonical_tile_id_cmp)
	children := mln_style.canonical_tile_id_children(mln_style.canonical_tile_id_make(0, 0, 0))
	require(t, len(ids) == len(children), "four tile fetches")
	for child, i in children {
		testing.expect_value(t, ids[i], child)
	}
	scene_settle(&scene)
	// The southwest tile has row 0 in TMS and row 1 in the renderer.
	tile_invalidator_invalidate_region(
		scene.refresh,
		mln_style.lat_lng_bounds_hull(lat_lng(t, -40, -80), lat_lng(t, -10, -30)),
	)
	scene_frame(&scene, true)
	request := scene_request(t, &scene)
	testing.expect_value(t, request.id, ids[0])
	testing.expect(t, no_request(&scene))
	tile_request_respond(request, image(png_(4, 4)))
	scene_settle(&scene)
	refreshed: ^Tile
	cover := source_tiles_cover(scene_tiles(t, &scene))
	for tile in source_tiles_cover_next(&cover) {
		contents := tile_contents(tile)
		if contents == nil {
			continue
		}
		if _, ok := &contents.(Raster_Contents); ok {
			refreshed = tile
			break
		}
	}
	require(t, refreshed != nil, "a tile that shows an image")
	testing.expect_value(t, refreshed.id.canonical, mln_style.canonical_tile_id_make(1, 0, 1))
	tile_invalidator_invalidate_all(scene.refresh)
	scene_frame(&scene, true)
	count := 0
	for {
		dropped := try_next_request(&scene) or_break
		tile_request_destroy(&dropped)
		count += 1
	}
	testing.expect_value(t, count, 4)
}

@(test)
source__tests__custom__invalidating_a_cached_tile_wakes_the_renderer_and_defers_the_fetch_until_visible :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	request := scene_request(t, &scene)
	id := request.id
	tile_request_respond(request, Tile_Reply_Empty{})
	scene_settle(&scene)
	scene_frame(&scene, false)
	send, wakes := support.channel_make(struct {})
	defer support.receiver_destroy(&wakes)
	queue_set_waker(&scene.test.run_loop, support.arc_closure_create(send, proc(env: rawptr) {
				assert(support.sender_send((^support.Sender(struct {}))(env)^))
			}, support.sender_destroy))
	// A waker that outlives `wakes`, which goes before the scene, must not run
	// into the assertion above.
	defer queue_set_waker(&scene.test.run_loop, nil)
	tile_invalidator_invalidate(scene.refresh, id)
	testing.expect(t, received(wakes))
	scene_frame(&scene, false)
	testing.expect(t, no_request(&scene))
	scene_frame(&scene, true)
	refresh := scene_request(t, &scene)
	testing.expect_value(t, refresh.id, id)
	tile_request_respond(refresh, Tile_Reply_Empty{})
	scene_settle(&scene)
}

@(test)
source__tests__custom__world_copies_share_one_fetch_until_the_last_copy_leaves :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	expect_ok(t, transform_resize(&scene.test.transform, {1280, 256}))
	scene_frame(&scene, true)
	pending := scene_request(t, &scene)
	defer tile_request_destroy(&pending)
	count := 0
	cover := source_tiles_cover(scene_tiles(t, &scene))
	for _ in source_tiles_cover_next(&cover) {
		count += 1
	}
	testing.expect_value(t, count, 1)
	testing.expect(t, no_request(&scene))
	send, cancel := support.channel_make(struct {})
	defer support.receiver_destroy(&cancel)
	tile_request_on_cancel(&pending, sending(send))
	expect_ok(t, transform_resize(&scene.test.transform, {256, 256}))
	scene_frame(&scene, true)
	testing.expect(t, !tile_request_is_cancelled(&pending))
	scene_frame(&scene, false)
	testing.expect(t, tile_request_is_cancelled(&pending))
	testing.expect(t, received(cancel))
	scene_frame(&scene, true)
	replacement := scene_request(t, &scene)
	defer tile_request_destroy(&replacement)
	tile_request_respond(pending, {}, mln_style.error_failed("late"))
	pending = {}
	scene_frame(&scene, true)
	testing.expect(t, !render_source_is_loaded(&scene.render, &scene.store))
	send_cancelled, cancelled := support.channel_make(struct {})
	defer support.receiver_destroy(&cancelled)
	tile_request_on_cancel(&replacement, sending(send_cancelled))
	scene_destroy(&scene)
	testing.expect(t, received(cancelled))
	testing.expect(t, tile_request_is_cancelled(&replacement))
	tile_request_respond(replacement, Tile_Reply_Empty{})
	replacement = {}
}

@(test)
source__tests__custom__invalidation_discards_pending_and_already_queued_answers :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	scene_frame(&scene, true)
	pending := scene_request(t, &scene)
	tile_invalidator_invalidate(scene.refresh, pending.id)
	testing.expect(t, tile_request_is_cancelled(&pending))
	scene_frame(&scene, true)
	tile_request_respond(pending, Tile_Reply_Empty{})
	tile_request_respond(scene_request(t, &scene), {}, mln_style.error_failed("stale"))
	tile_invalidator_invalidate_all(scene.refresh)
	scene_frame(&scene, true)
	testing.expect(t, !render_source_is_loaded(&scene.render, &scene.store))
	testing.expect(t, !took_error(&scene.store))
	tile_request_respond(scene_request(t, &scene), Tile_Reply_Empty{})
	scene_settle(&scene)
}

// What a request is answered with.
Reply :: struct {
	value: Tile_Reply,
	err:   mln_style.Error,
}

// Takes ownership of `answer`'s reply; nil drops the request.
replies_settle_the_tile :: proc(t: ^testing.T, answer: Maybe(Reply), renderable: bool, failed: bool) {
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	request := scene_request(t, &scene)
	if reply, ok := answer.?; ok {
		tile_request_respond(request, reply.value, reply.err)
	} else {
		tile_request_destroy(&request)
	}
	scene_settle(&scene)
	tiles := scene_tiles(t, &scene)
	testing.expect_value(t, tile_is_renderable(first_tile(t, tiles)), renderable)
	testing.expect_value(t, took_error(&scene.store), failed)
}

@(test)
source__tests__custom__replies_settle_the_tile__case_1_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	replies_settle_the_tile(t, Reply{value = Tile_Reply_Empty{}}, true, false)
}

@(test)
source__tests__custom__replies_settle_the_tile__case_2_missing :: proc(t: ^testing.T) {
	testkit.begin(t)
	replies_settle_the_tile(t, Reply{value = Tile_Reply_Missing{}}, false, false)
}

@(test)
source__tests__custom__replies_settle_the_tile__case_3_failed :: proc(t: ^testing.T) {
	testkit.begin(t)
	replies_settle_the_tile(t, Reply{err = mln_style.error_failed("offline")}, false, true)
}

@(test)
source__tests__custom__replies_settle_the_tile__case_4_abandoned :: proc(t: ^testing.T) {
	testkit.begin(t)
	replies_settle_the_tile(t, nil, false, true)
}

@(test)
source__tests__custom__replies_settle_the_tile__case_5_wrong_kind_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	replies_settle_the_tile(t, Reply{value = point(1)}, false, true)
}

@(test)
source__tests__custom__an_inline_reply_decodes_a_dem_tile_without_cancelling_the_fetch :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder()
	defer registry_builder_destroy(&builder)
	ty, register_err := tile_source_type_register(&builder, "heights", .Raster_Dem)
	defer tile_source_type_destroy(&ty)
	expect_ok(t, register_err)
	registry_ := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry_)
	send, cancelled := support.channel_make(struct {})
	defer support.receiver_destroy(&cancelled)
	source, invalidator, source_err := tile_source_type_source(
		&ty,
		"source",
		TILE_SOURCE_OPTIONS_DEFAULT,
		support.closure_create(send, proc(env: rawptr, request: Tile_Request) {
				request := request
				send := support.sender_clone((^support.Sender(struct {}))(env)^)
				tile_request_on_cancel(&request, sending(send))
				tile_request_respond(request, image(dem_png(1)))
			}, support.sender_destroy),
	)
	expect_ok(t, source_err)
	support.arc_release(invalidator)
	test := source_test_make()
	defer source_test_destroy(&test)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	render, created := create(registry_, &source, &store)
	defer render_source_destroy(&render)
	require(t, created, "a render source")
	layers := tiled_layers(.Raster_Dem)
	defer layers_destroy(&layers)
	parameters := source_test_parameters(&test, .Continuous, nil)
	defer tile_parameters_destroy(&parameters)
	render_source_update(&render, &store, source, layers[:], true, true, &parameters)
	source_test_turn_until(&test, &store, proc(store: ^Tile_Store, render: ^Render_Source) -> bool {
			return render_source_is_loaded(render, store)
		}, &render)
	key, ok := render_source_tiles(&render)
	require(t, ok, "a source with tiles")
	tiles := &store.sources[key]
	require(t, tiles != nil, "the source's tiles")
	testing.expect(t, tile_is_renderable(first_tile(t, tiles)))
	tile_store_destroy(&store)
	testing.expect(t, !received(cancelled))
}

@(test)
source__tests__custom__invalid_types_and_grids_are_rejected_before_fetching :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A provider that destroys the request.
	destroy :: proc(env: rawptr, request: Tile_Request) {
		request := request
		tile_request_destroy(&request)
	}
	builder := registry_builder()
	defer registry_builder_destroy(&builder)
	_, any_err := tile_source_type_register(&builder, "custom", .Any)
	testing.expect(t, any_err != nil)
	ty, register_err := tile_source_type_register(&builder, "custom", .Geometry)
	defer tile_source_type_destroy(&ty)
	expect_ok(t, register_err)
	_, taken_err := tile_source_type_register(&builder, "custom", .Raster)
	testing.expect(t, taken_err != nil)
	bad_size := TILE_SOURCE_OPTIONS_DEFAULT
	bad_size.tile_size = 0
	bad_range := TILE_SOURCE_OPTIONS_DEFAULT
	bad_range.zoom_range = mln_style.Range(u8) {
		min = 2,
		max = 1,
	}
	_, _, size_err := tile_source_type_source(&ty, "source", bad_size, {call = destroy})
	testing.expect(t, size_err != nil)
	_, _, range_err := tile_source_type_source(&ty, "source", bad_range, {call = destroy})
	testing.expect(t, range_err != nil)
}

@(test)
source__tests__custom__a_retry_reopens_the_failed_tile_immediately_and_shares_it_across_copies :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	expect_ok(t, transform_resize(&scene.test.transform, {1280, 256}))
	scene_frame(&scene, true)
	first := scene_request(t, &scene)
	send, released := support.channel_make(struct {})
	defer support.receiver_destroy(&released)
	tile_request_on_release(&first, sending(send))
	tile_request_fail_retrying(first, mln_style.error_failed("offline"))
	scene_settle(&scene)
	testing.expect(t, !received(released), "entry is still held until retired")
	tile_store_retry_failed(&scene.store)
	testing.expect(t, received(released), "retiring the failed entry must fire on_release")
	testing.expect(t, !render_source_is_loaded(&scene.render, &scene.store))
	retry := scene_request(t, &scene)
	testing.expect(t, no_request(&scene))
	tile_request_respond(retry, Tile_Reply_Empty{})
	scene_settle(&scene)
	all_renderable := true
	cover := source_tiles_cover(scene_tiles(t, &scene))
	for tile in source_tiles_cover_next(&cover) {
		all_renderable &&= tile_is_renderable(tile)
	}
	testing.expect(t, all_renderable)
	tile_store_retry_failed(&scene.store)
	testing.expect(t, no_request(&scene))
}

optional_tiles_are_only_requested_when_enabled :: proc(t: ^testing.T, fetches_optional: bool) {
	options := TILE_SOURCE_OPTIONS_DEFAULT
	options.fetches_optional = fetches_optional
	scene := scene_make(t, .Raster, options)
	defer scene_destroy(&scene)
	// Zooming in keeps the parent as an optional fallback while its children load.
	scene_frame(&scene, true)
	parent := scene_request(t, &scene)
	id := parent.id
	tile_request_respond(parent, Tile_Reply_Empty{})
	scene_settle(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 1)
	tile_invalidator_invalidate(scene.refresh, id)
	scene_frame(&scene, true)
	requests := make([dynamic]Tile_Request)
	defer {
		support.destroy_list(&requests, tile_request_destroy)
	}
	for {
		append(&requests, try_next_request(&scene) or_break)
	}
	required, optional := false, false
	for &request in requests {
		switch request.necessity {
		case .Required:
			required = true
		case .Optional:
			optional = true
		}
	}
	testing.expect(t, required)
	testing.expect_value(t, optional, fetches_optional)
}

@(test)
source__tests__custom__optional_tiles_are_only_requested_when_enabled__case_1_required_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	optional_tiles_are_only_requested_when_enabled(t, false)
}

@(test)
source__tests__custom__optional_tiles_are_only_requested_when_enabled__case_2_fallback :: proc(t: ^testing.T) {
	testkit.begin(t)
	optional_tiles_are_only_requested_when_enabled(t, true)
}

continuous_prefetch_tiles_respect_fetches_optional :: proc(t: ^testing.T, fetches_optional: bool) {
	options := TILE_SOURCE_OPTIONS_DEFAULT
	options.fetches_optional = fetches_optional
	scene := scene_make(t, .Raster, options)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 4)
	layers := tiled_layers(.Raster)
	defer layers_destroy(&layers)
	params := source_test_parameters(&scene.test, .Continuous, nil)
	defer tile_parameters_destroy(&params)
	params.prefetch_zoom_delta = 4
	render_source_update(
		&scene.render,
		&scene.store,
		mln_style.source_clone(&scene.source),
		layers[:],
		true,
		false,
		&params,
	)
	tile_store_drive(&scene.store)

	requested_zooms := make([dynamic]u8, context.temp_allocator)
	for {
		request := try_next_request(&scene) or_break
		append(&requested_zooms, request.id.z)
		tile_request_destroy(&request)
	}
	testing.expectf(
		t,
		slice.contains(requested_zooms[:], 4),
		"ideal zoom-4 tiles must be requested: %v",
		requested_zooms,
	)
	testing.expectf(
		t,
		slice.contains(requested_zooms[:], 0) == fetches_optional,
		"coarse zoom-0 prefetch tile should only be requested when fetches_optional is enabled: %v",
		requested_zooms,
	)
}

@(test)
source__tests__custom__continuous_prefetch_tiles_respect_fetches_optional__case_1_disabled :: proc(t: ^testing.T) {
	testkit.begin(t)
	continuous_prefetch_tiles_respect_fetches_optional(t, false)
}

@(test)
source__tests__custom__continuous_prefetch_tiles_respect_fetches_optional__case_2_enabled :: proc(t: ^testing.T) {
	testkit.begin(t)
	continuous_prefetch_tiles_respect_fetches_optional(t, true)
}

@(test)
source__tests__custom__clearing_a_source_discards_the_previous_data_even_if_the_new_request_fails :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	scene := scene_make(t, .Geometry, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	tile_request_respond(scene_request(t, &scene), point(1))
	scene_settle(&scene)
	expect_ids(t, &scene, {u64(1)})
	tile_invalidator_clear(scene.refresh)
	scene_frame(&scene, true)
	tile_request_respond(scene_request(t, &scene), {}, mln_style.error_failed("offline"))
	scene_settle(&scene)
	expect_ids(t, &scene, {})
}

Shared_Atomic_U64 :: struct {
	using arc:  support.Arc,
	atomic_u64: u64, // atomic
}

Shared_Atomic_Bool :: struct {
	using arc:   support.Arc,
	atomic_bool: bool, // atomic
}

Sync_Missing_Origin :: struct {
	version:    ^Shared_Atomic_U64, // Strong.
	missing_z1: ^Shared_Atomic_Bool, // Strong.
}

sync_missing_origin_missing_z1 :: proc(self: ^Sync_Missing_Origin) -> bool {
	return sync.atomic_load_explicit(&self.missing_z1.atomic_bool, .Acquire)
}

@(rodata)
sync_missing_origin_type := Tile_Origin_Type(Sync_Missing_Origin, struct {}, struct {}) {
	kind = proc(self: ^Sync_Missing_Origin) -> Tile_Kind {
		return .Raster
	},
	source_version = proc(self: ^Sync_Missing_Origin) -> u64 {
		return sync.atomic_load_explicit(&self.version.atomic_u64, .Acquire)
	},
	update = proc(self: ^Sync_Missing_Origin, _: ^Origin_Update) -> Maybe(Cover) {
		return Cover {
			tile_size = 512,
			zoom_range = mln_style.Range(u8){min = 0, max = 1},
			bounds = nil,
			round_zoom = true,
			overscale = false,
			prefetch = false,
			synchronous = false,
		}
	},
	start = proc(self: ^Sync_Missing_Origin, cx: ^Load_Context) -> struct{} {
		if load_context_id(cx).canonical.z == 1 && sync_missing_origin_missing_z1(self) {
			load_context_missing(cx)
		} else {
			load_context_deliver(cx, Tile_Payload(Tile_Payload_Image(png_(4, 4))))
		}
		return {}
	},
	receive = proc(self: ^Sync_Missing_Origin, _: ^struct{}, _: struct{}, _: ^Load_Context) {},
	set_necessity = proc(self: ^Sync_Missing_Origin, _: ^struct{}, _: Maybe(Tile_Necessity), _: ^Load_Context) {},
	refresh = proc(self: ^Sync_Missing_Origin, _: ^struct{}, cx: ^Load_Context) -> bool {
		if load_context_id(cx).canonical.z == 1 && sync_missing_origin_missing_z1(self) {
			load_context_missing(cx)
		}
		return true
	},
	destroy = proc(self: ^Sync_Missing_Origin) {
		support.arc_release(self.version)
		support.arc_release(self.missing_z1)
		self^ = {}
	},
}

@(test)
source__tests__custom__synchronous_missing_during_refresh_re_plans_to_parent_fallback :: proc(t: ^testing.T) {
	testkit.begin(t)
	version := support.arc_create(Shared_Atomic_U64{atomic_u64 = 1})
	defer support.arc_release(version)
	missing_z1 := support.arc_create(Shared_Atomic_Bool{atomic_bool = false})
	defer support.arc_release(missing_z1)
	test := source_test_make()
	defer source_test_destroy(&test)
	expect_ok(t, transform_resize(&test.transform, {256, 256}))
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	source := tiled_source(.Raster, mln_style.Partial_Tileset{allocator = context.allocator})
	defer mln_style.source_destroy(&source)
	layers := tiled_layers(.Raster)
	defer layers_destroy(&layers)
	key := tile_store_add_source(
		&store,
		strings.clone("sync-missing"),
		erased_origin_create(
			Sync_Missing_Origin{version = support.arc_clone(version), missing_z1 = support.arc_clone(missing_z1)},
			&sync_missing_origin_type,
		),
	)

	Captures :: struct {
		t:      ^testing.T,
		source: ^mln_style.Source,
		layers: []^Erased_Evaluated_Layer,
		key:    Source_Key,
	}
	captures := Captures{t, &source, layers[:], key}
	update_cover :: proc(captures: ^Captures, test: ^Source_Test, store: ^Tile_Store) {
		params := source_test_parameters(test, .Continuous, nil)
		defer tile_parameters_destroy(&params)
		map_ := Source_Map_Settings {
			mode        = params.mode,
			pixel_ratio = params.pixel_ratio,
			world       = mln_style.world_mapping_clone(view_world(params.view)),
			max_zoom    = params.max_zoom,
			file_source = nil,
		}
		defer source_map_settings_destroy(&map_)
		tiles, found := &store.sources[captures.key]
		ctx := &store.ctx
		require(captures.t, found, "the source's tiles")
		cover, ok := source_tiles_update_origin(tiles, captures.source, ctx, &map_, false).?
		require(captures.t, ok, "cover")
		transforms := source_transforms_default()
		defer source_transforms_destroy(&transforms)
		cover_update := Cover_Update {
			layers          = captures.layers,
			transforms      = &transforms,
			needs_rendering = true,
			needs_relayout  = false,
			terrain_reads   = {},
			aux_reads       = {},
			parameters      = &params,
			style_source    = captures.source,
			cover           = cover,
		}
		source_tiles_update_cover(tiles, &cover_update, ctx)
		tile_store_drive(store)
	}
	tiles_of :: proc(t: ^testing.T, store: ^Tile_Store, key: Source_Key) -> ^Source_Tiles {
		tiles := &store.sources[key]
		require(t, tiles != nil, "the source's tiles")
		return tiles
	}

	// Load z=0 parent so it is cached and renderable.
	source_test_look_at(&test, mln_style.Lat_Lng{}, 0)
	update_cover(&captures, &test, &store)
	for !source_tiles_is_loaded(tiles_of(t, &store, key)) {
		source_test_turn(&test, &store)
	}
	update_cover(&captures, &test, &store)

	// Zoom to z=1 and load all four z=1 tiles so they are actively rendered.
	source_test_look_at(&test, mln_style.Lat_Lng{}, 1)
	update_cover(&captures, &test, &store)
	for !source_tiles_is_loaded(tiles_of(t, &store, key)) {
		source_test_turn(&test, &store)
	}
	update_cover(&captures, &test, &store)
	renders_z1 := false
	it := source_tiles_rendered(tiles_of(t, &store, key))
	for entry in source_tiles_rendered_next(&it) {
		renders_z1 ||= entry.tile.id.canonical.z == 1
	}
	testing.expect(t, renders_z1)

	// Bump source_version so refresh() calls cx.missing() synchronously on
	// every retained z=1 tile. A single cover update must re-plan away from the
	// now unrenderable z=1 tiles and render the z=0 parent fallback immediately.
	sync.atomic_store_explicit(&missing_z1.atomic_bool, true, .Seq_Cst)
	sync.atomic_add_explicit(&version.atomic_u64, 1, .Release)
	update_cover(&captures, &test, &store)

	rendered := 0
	it = source_tiles_rendered(tiles_of(t, &store, key))
	for entry in source_tiles_rendered_next(&it) {
		rendered += 1
		testing.expectf(
			t,
			tile_is_renderable(entry.tile),
			"rendered entry %v must remain renderable after synchronous missing()",
			entry.tile.id,
		)
		testing.expectf(t, entry.tile.id.canonical.z == 0, "expected z=0 parent fallback, got %v", entry.tile.id)
	}
	testing.expect(t, rendered != 0, "parent fallback must be rendered")
}

// A callback that another one replaces, and a cancellation callback of a fetch
// that is answered, are discarded unrun, once each.
@(test)
port__source__custom__callbacks_that_never_run_are_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	request := scene_request(t, &scene)
	defer tile_request_destroy(&request)

	// Whether the callback of `receiver`'s only sender dropped without running.
	dropped_unrun :: proc(receiver: support.Receiver(struct {})) -> bool {
		_, ran, disconnected := support.receiver_try_recv(receiver)
		return !ran && disconnected
	}
	first_send, first := support.channel_make(struct {})
	defer support.receiver_destroy(&first)
	second_send, second := support.channel_make(struct {})
	defer support.receiver_destroy(&second)
	tile_request_on_cancel(&request, sending(first_send))
	tile_request_on_cancel(&request, sending(second_send))
	testing.expect(t, dropped_unrun(first))
	testing.expect(t, !dropped_unrun(second))

	replaced_send, replaced := support.channel_make(struct {})
	defer support.receiver_destroy(&replaced)
	release_send, release_ := support.channel_make(struct {})
	defer support.receiver_destroy(&release_)
	tile_request_on_release(&request, sending(replaced_send))
	tile_request_on_release(&request, sending(release_send))
	testing.expect(t, dropped_unrun(replaced))

	tile_request_respond(request, Tile_Reply_Empty{})
	request = {}
	testing.expect(t, dropped_unrun(second))
	testing.expect(t, !received(release_))
	scene_destroy(&scene)
	testing.expect(t, received(release_))
}

// `tile_request_build` runs its work on the renderer's pool while the fetch is
// live, and discards it unrun once it isn't.
@(test)
port__source__custom__a_build_runs_only_while_its_fetch_is_live :: proc(t: ^testing.T) {
	testkit.begin(t)
	building :: proc(send: support.Sender(struct {})) -> support.Task(^Tile_Request_Build_Call) {
		return support.task_make(send, proc(send: ^support.Sender(struct {}), call: ^Tile_Request_Build_Call) {
			assert(!tile_request_is_cancelled(call.request))
			assert(support.sender_send(send^))
			call.reply = Tile_Reply_Empty{}
		}, proc(send: ^support.Sender(struct {})) {
			support.sender_destroy(send)
		})
	}
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	built_send, built := support.channel_make(struct {})
	defer support.receiver_destroy(&built)
	tile_request_build(scene_request(t, &scene), Tile_Times{}, building(built_send))
	scene_settle(&scene)
	testing.expect(t, received(built))
	testing.expect(t, tile_is_renderable(first_tile(t, scene_tiles(t, &scene))))

	tile_invalidator_invalidate_all(scene.refresh)
	scene_frame(&scene, true)
	late := scene_request(t, &scene)
	scene_destroy(&scene)
	late_send, late_built := support.channel_make(struct {})
	defer support.receiver_destroy(&late_built)
	tile_request_build(late, Tile_Times{}, building(late_send))
	_, ran, disconnected := support.receiver_try_recv(late_built)
	testing.expect(t, !ran)
	testing.expect(t, disconnected)
}

// The errors of `tile_source_options_validate` and of the types' registration.
@(test)
port__source__custom__refusals_have_rusts_texts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_error :: proc(
		t: ^testing.T,
		err: mln_style.Error,
		kind: mln_style.Error_Kind,
		text: string,
		loc := #caller_location,
	) {
		if testing.expect(t, err != nil, text, loc = loc) {
			testing.expect_value(t, err.kind, kind, loc = loc)
			testing.expect_value(t, err.message, text, loc = loc)
		}
	}
	SIZE :: "tile_size must be a power of two within [1, 8192]"
	for size in ([?]u32{0, 3, 511, 8191, 16384, 1 << 31}) {
		_, err := tile_source_options_tile_size(size)
		expect_error(t, err, .Invalid_Argument, SIZE)
	}
	for size in ([?]u32{1, 2, 512, 8192}) {
		tile_size, err := tile_source_options_tile_size(size)
		testing.expect(t, err == nil)
		testing.expect_value(t, u32(tile_size), size)
	}
	options := TILE_SOURCE_OPTIONS_DEFAULT
	testing.expect(t, tile_source_options_validate(&options) == nil)
	options.zoom_range = mln_style.Range(u8) {
		min = 32,
		max = 32,
	}
	testing.expect(t, tile_source_options_validate(&options) == nil)
	options.zoom_range = mln_style.Range(u8) {
		min = 0,
		max = 33,
	}
	expect_error(
		t,
		tile_source_options_validate(&options),
		.Invalid_Argument,
		"max_zoom must be an integer within [0, 32]",
	)
	options.zoom_range = mln_style.Range(u8) {
		min = 34,
		max = 33,
	}
	expect_error(
		t,
		tile_source_options_validate(&options),
		.Invalid_Argument,
		"min_zoom must be less than or equal to max_zoom",
	)
	options.tile_size = 3
	expect_error(t, tile_source_options_validate(&options), .Invalid_Argument, SIZE)

	// A refused registration drops the factory, which holds the only other
	// reference to `held`.
	register :: proc(
		builder: ^Registry_Builder,
		held: ^Shared_Atomic_Bool,
		name: string,
		kind: mln_style.Source_Kind,
	) -> (
		Tile_Source_Type,
		mln_style.Error,
	) {
		create_source :: proc(
			env: rawptr,
			_: string,
			_: string,
			_: runtime.Allocator,
		) -> (
			options: Tile_Source_Options,
			provider: support.Closure(proc(env: rawptr, request: Tile_Request)),
			err: Maybe(string),
		) {
			err = "unused"
			return
		}
		return tile_source_type_register_json(
			builder,
			name,
			kind,
			support.closure_create(support.arc_clone(held), create_source, proc(env: ^^Shared_Atomic_Bool) {
					support.arc_release(env^)
				}),
		)
	}
	held := support.arc_create(Shared_Atomic_Bool{})
	defer support.arc_release(held)
	builder := registry_builder()
	defer registry_builder_destroy(&builder)
	_, empty_err := register(&builder, held, "", .Any)
	expect_error(t, empty_err, .Invalid_Argument, "source type name cannot be empty")
	_, any_err := register(&builder, held, "custom", .Any)
	expect_error(t, any_err, .Invalid_Argument, "a tile source must feed layers of one source kind")
	testing.expect_value(t, support.arc_strong_count(held), 1)
	type, err := register(&builder, held, "custom", .Raster)
	defer tile_source_type_destroy(&type)
	testing.expect(t, err == nil)
	testing.expect_value(t, support.arc_strong_count(held), 2)
	_, taken_err := register(&builder, held, "custom", .Any)
	expect_error(t, taken_err, .Already_Exists, "source type 'custom' is already registered")
	testing.expect_value(t, support.arc_strong_count(held), 2)
}

// A source of a map, whose type makes it from its JSON: `tile_size` 256 and zoom
// 1 alone with "z1" in it. Free it with `mapped_destroy`.
Mapped :: struct {
	map_:     Map, // Owned.
	registry: ^Registry, // Strong.
	test:     Source_Test, // Owned.
	store:    Tile_Store, // Owned.
	render:   Render_Source, // Owned.
	requests: support.Receiver(Tile_Request), // Owned.
	kind:     mln_style.Source_Kind,
	// Whether the type's next source fetches optional tiles. Set before a style
	// loads, on the test's thread.
	optional: ^Shared_Atomic_Bool, // Strong.
}

mapped_make :: proc(t: ^testing.T, kind: mln_style.Source_Kind, style_: string, loc := #caller_location) -> Mapped {
	Factory :: struct {
		sender:   support.Sender(Tile_Request), // Owned.
		optional: ^Shared_Atomic_Bool, // Strong.
	}
	create_source :: proc(
		env: rawptr,
		_: string,
		json_: string,
		allocator: runtime.Allocator,
	) -> (
		options: Tile_Source_Options,
		provider: support.Closure(proc(env: rawptr, request: Tile_Request)),
		err: Maybe(string),
	) {
		factory := (^Factory)(env)
		options = TILE_SOURCE_OPTIONS_DEFAULT
		if strings.contains(json_, "z1") {
			options.zoom_range = mln_style.Range(u8) {
				min = 1,
				max = 1,
			}
			options.tile_size = 256
		}
		options.fetches_optional = sync.atomic_load_explicit(&factory.optional.atomic_bool, .Seq_Cst)
		provider = support.closure_create(
			support.sender_clone(factory.sender),
			proc(env: rawptr, request: Tile_Request) {
				_ = support.sender_send((^support.Sender(Tile_Request))(env)^, request)
			},
			support.sender_destroy,
			allocator,
		)
		return
	}
	builder := registry_builder()
	defer registry_builder_destroy(&builder)
	sender, requests := support.channel_make(Tile_Request, tile_request_destroy)
	optional := support.arc_create(Shared_Atomic_Bool{})
	type, register_err := tile_source_type_register_json(
		&builder,
		"custom",
		kind,
		support.closure_create(Factory{sender, support.arc_clone(optional)}, create_source, proc(factory: ^Factory) {
				support.sender_destroy(&factory.sender)
				support.arc_release(factory.optional)
			}),
	)
	expect_ok(t, register_err, loc)
	tile_source_type_destroy(&type)
	registry_ := registry_builder_build(builder)
	builder = {}
	pool_ := pool()
	defer pool_destroy(&pool_)
	map_, map_err := map_with_file_source(
		&stub_file_source_create(.Synchronous).file_source,
		MAP_OPTIONS_DEFAULT,
		support.arc_clone(registry_),
		&pool_,
	)
	expect_ok(t, map_err, loc)
	require(t, map_set_style_json(&map_, style_) == nil, "the style", loc)
	test := source_test_make()
	store := source_test_store(&test)
	render, created := create(registry_, map_source(&map_, "source"), &store)
	require(t, created, "a render source", loc)
	return {
		map_ = map_,
		registry = registry_,
		test = test,
		store = store,
		render = render,
		requests = requests,
		kind = kind,
		optional = optional,
	}
}

mapped_destroy :: proc(self: ^Mapped) {
	render_source_destroy(&self.render)
	tile_store_destroy(&self.store)
	source_test_destroy(&self.test)
	map_destroy(&self.map_)
	support.arc_release(self.registry)
	support.receiver_destroy(&self.requests)
	support.arc_release(self.optional)
}

mapped_frame :: proc(self: ^Mapped) {
	tile_store_receive(&self.store)
	layers := circle_layers() if self.kind == .Geometry else tiled_layers(.Raster)
	defer layers_destroy(&layers)
	parameters := source_test_parameters(&self.test, .Static, nil)
	defer tile_parameters_destroy(&parameters)
	source := mln_style.source_clone(map_source(&self.map_, "source"))
	render_source_update(&self.render, &self.store, source, layers[:], true, false, &parameters)
	tile_store_drive(&self.store)
}

mapped_settle :: proc(self: ^Mapped) {
	mapped_frame(self)
	for !render_source_is_loaded(&self.render, &self.store) {
		source_test_turn(&self.test, &self.store)
	}
}

// The request that waits, the only one: the caller owns it.
mapped_request :: proc(t: ^testing.T, self: ^Mapped, loc := #caller_location) -> Tile_Request {
	request, ok, _ := support.receiver_try_recv(self.requests)
	require(t, ok, "a tile fetch", loc)
	expect_no_mapped_request(t, self, loc)
	return request
}

expect_no_mapped_request :: proc(t: ^testing.T, self: ^Mapped, loc := #caller_location) {
	request, ok, _ := support.receiver_try_recv(self.requests)
	testing.expect(t, !ok, "another tile fetch", loc = loc)
	tile_request_destroy(&request)
}

// How many features the source's tiles hold.
mapped_features :: proc(t: ^testing.T, self: ^Mapped, loc := #caller_location) -> int {
	key, ok := render_source_tiles(&self.render)
	require(t, ok, "a source with tiles", loc)
	options: Source_Query_Options
	features, err := source_tiles_query_source_features(&self.store.sources[key], &options, nil, &mln_style.mercator)
	expect_ok(t, err, loc)
	defer {
		support.destroy_list(&features, tile_feature_destroy)
	}
	return len(features)
}

// A restyle keeps the tiles of a source whose JSON and options are the same, and
// starts over with one that differs in either. `Tile_Selection_All` discards the
// tiles' data.
@(test)
port__source__custom__a_restyled_source_starts_over_when_it_differs :: proc(t: ^testing.T) {
	testkit.begin(t)
	PLAIN :: `{"version":8,"sources":{"source":{"type":"custom"}},"layers":[]}`
	EXTRA :: `{"version":8,"sources":{"source":{"type":"custom","extra":1}},"layers":[]}`
	scene := mapped_make(t, .Geometry, PLAIN)
	defer mapped_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	load :: proc(t: ^testing.T, scene: ^Mapped, loc := #caller_location) {
		tile_request_respond(mapped_request(t, scene, loc), point(1))
		mapped_settle(scene)
		testing.expect_value(t, mapped_features(t, scene, loc), 1, loc = loc)
	}
	mapped_frame(&scene)
	load(t, &scene)
	restyle :: proc(t: ^testing.T, scene: ^Mapped, style_: string, loc := #caller_location) {
		require(t, map_set_style_json(&scene.map_, style_) == nil, "the style", loc)
		mapped_frame(scene)
	}
	restyle(t, &scene, PLAIN)
	expect_no_mapped_request(t, &scene)
	testing.expect_value(t, mapped_features(t, &scene), 1)

	// Other JSON, though the same options.
	restyle(t, &scene, EXTRA)
	testing.expect_value(t, mapped_features(t, &scene), 0)
	load(t, &scene)
	// Other options, though the same JSON.
	sync.atomic_store_explicit(&scene.optional.atomic_bool, true, .Seq_Cst)
	restyle(t, &scene, EXTRA)
	testing.expect_value(t, mapped_features(t, &scene), 0)
	load(t, &scene)

	expect_ok(t, map_invalidate_source_tiles(&scene.map_, "source", Tile_Selection_All{}))
	mapped_frame(&scene)
	testing.expect_value(t, mapped_features(t, &scene), 0)
	load(t, &scene)
}

// `map_invalidate_source_tiles` picks one tile, those of a region or all, and
// refuses a source it doesn't know or that has no provider.
@(test)
port__source__custom__a_map_invalidates_the_tiles_it_selects :: proc(t: ^testing.T) {
	testkit.begin(t)
	STYLE ::
		`{"version":8,"sources":{"source":{"type":"custom","z1":true},` +
		`"plain":{"type":"raster","tiles":["a"]}},"layers":[]}`
	scene := mapped_make(t, .Raster, STYLE)
	defer mapped_destroy(&scene)
	mapped_frame(&scene)
	requests: [4]Tile_Request
	defer for &request in requests {
		tile_request_destroy(&request)
	}
	for _ in 0 ..< len(requests) {
		request, ok, _ := support.receiver_try_recv(scene.requests)
		require(t, ok, "four tile fetches")
		id := request.id
		requests[id.y * 2 + id.x] = request
	}
	expect_no_mapped_request(t, &scene)
	expect_cancelled :: proc(t: ^testing.T, requests: ^[4]Tile_Request, expected: [4]bool, loc := #caller_location) {
		cancelled: [4]bool
		for &request, i in requests {
			cancelled[i] = tile_request_is_cancelled(&request)
		}
		testing.expect_value(t, cancelled, expected, loc = loc)
	}
	expect_cancelled(t, &requests, {})
	expect_ok(t, map_invalidate_source_tiles(&scene.map_, "source", mln_style.canonical_tile_id_make(1, 1, 0)))
	expect_cancelled(t, &requests, {false, true, false, false})
	southwest := mln_style.lat_lng_bounds_hull(lat_lng(t, -40, -80), lat_lng(t, -10, -30))
	expect_ok(t, map_invalidate_source_tiles(&scene.map_, "source", southwest))
	expect_cancelled(t, &requests, {false, true, true, false})
	expect_ok(t, map_invalidate_source_tiles(&scene.map_, "source", Tile_Selection_All{}))
	expect_cancelled(t, &requests, true)

	unknown := map_invalidate_source_tiles(&scene.map_, "nope", Tile_Selection_All{})
	if testing.expect(t, unknown != nil) {
		testing.expect_value(t, unknown.kind, mln_style.Error_Kind.Not_Found)
		testing.expect_value(t, unknown.message, `source "nope" does not exist`)
	}
	plain := map_invalidate_source_tiles(&scene.map_, "plain", Tile_Selection_All{})
	if testing.expect(t, plain != nil) {
		testing.expect_value(t, plain.kind, mln_style.Error_Kind.Invalid_Argument)
		testing.expect_value(t, plain.message, `source "plain" does not support tile invalidation`)
	}
}

// A request that another fetch replaced stays cancelled: its callbacks run at
// once and touch nothing of the replacement's, and its build drops unrun.
@(test)
port__source__custom__a_replaced_request_stays_cancelled :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	old := scene_request(t, &scene)
	tile_invalidator_invalidate(scene.refresh, old.id)
	scene_frame(&scene, true)
	replacement := scene_request(t, &scene)
	defer tile_request_destroy(&replacement)
	testing.expect_value(t, replacement.id, old.id)
	testing.expect(t, tile_request_is_cancelled(&old))
	testing.expect(t, !tile_request_is_cancelled(&replacement))

	kept_send, kept := support.channel_make(struct {})
	defer support.receiver_destroy(&kept)
	tile_request_on_cancel(&replacement, sending(support.sender_clone(kept_send)))
	tile_request_on_release(&replacement, sending(kept_send))
	for on in ([?]proc(self: ^Tile_Request, callback: support.Job){tile_request_on_cancel, tile_request_on_release}) {
		send, ran := support.channel_make(struct {})
		defer support.receiver_destroy(&ran)
		on(&old, sending(send))
		testing.expect(t, received(ran), "a cancelled fetch's callback runs at once")
	}
	_, _, dropped := support.receiver_try_recv(kept)
	testing.expect(t, !dropped, "the replacement keeps its callbacks")

	send, built := support.channel_make(struct {})
	defer support.receiver_destroy(&built)
	tile_request_build(
		old,
		{},
		support.task_make(send, proc(send: ^support.Sender(struct {}), call: ^Tile_Request_Build_Call) {
				_ = support.sender_send(send^)
				call.reply = Tile_Reply_Empty{}
			}, proc(send: ^support.Sender(struct {})) {
				support.sender_destroy(send)
			}),
	)
	// Waits for the pool to run or drop it.
	_, ran := support.receiver_recv(built)
	testing.expect(t, !ran, "a cancelled fetch isn't built")
	testing.expect(t, !tile_request_is_cancelled(&replacement))

	live, has_pool := tile_request_pool(&replacement)
	testing.expect(t, has_pool)
	pool_destroy(&live)
	scene_destroy(&scene)
	_, has_pool = tile_request_pool(&replacement)
	testing.expect(t, !has_pool)
}

// An invalidation runs a fetch's callbacks before it lets go of the fetch: they
// find it cancelled, and what they install runs at once.
@(test)
port__source__custom__callbacks_see_their_fetch_cancelled :: proc(t: ^testing.T) {
	testkit.begin(t)
	Seen :: struct {
		request:  Tile_Request, // Owned.
		cancels:  int,
		releases: int,
		live:     bool,
		nested:   int,
	}
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	seen := Seen {
		request = scene_request(t, &scene),
	}
	defer tile_request_destroy(&seen.request)
	nested :: proc(seen: ^Seen) -> support.Job {
		return support.job_make(seen, proc(seen: ^^Seen) {seen^.nested += 1})
	}
	tile_request_on_cancel(&seen.request, support.job_make(&seen, proc(seen: ^^Seen) {
			self := seen^
			self.cancels += 1
			self.live ||= !tile_request_is_cancelled(&self.request)
			tile_request_on_cancel(&self.request, nested(self))
			tile_request_on_release(&self.request, nested(self))
		}))
	tile_request_on_release(&seen.request, support.job_make(&seen, proc(seen: ^^Seen) {
			self := seen^
			self.releases += 1
			self.live ||= !tile_request_is_cancelled(&self.request)
		}))
	tile_invalidator_invalidate_all(scene.refresh)
	testing.expect_value(t, seen.cancels, 1)
	testing.expect_value(t, seen.releases, 1)
	testing.expect_value(t, seen.nested, 2)
	testing.expect(t, !seen.live)
	// Queued: the tile's frame.
	for &event in tile_store_take_events_owned(&scene.store) {
		store_event_destroy(&event)
	}
	tile_store_receive(&scene.store)
	testing.expect(t, took_changed(&scene.store), "an invalidated tile needs a frame")

	// An answer that arrives while the invalidation runs the callbacks is the
	// cancelled fetch's: the tile waits for the next frame.
	scene_frame(&scene, true)
	answered := scene_request(t, &scene)
	Late :: struct {
		store:   ^Tile_Store,
		changed: bool,
	}
	late := Late {
		store = &scene.store,
	}
	tile_request_on_release(&answered, support.job_make(&late, proc(late: ^^Late) {
			tile_store_receive(late^.store)
			late^.changed = took_changed(late^.store)
		}))
	tile_request_respond(answered, Tile_Reply_Empty{})
	_ = took_changed(&scene.store)
	tile_invalidator_invalidate_all(scene.refresh)
	testing.expect(t, late.changed, "a cancelled fetch's answer needs a frame")
	testing.expect(t, !render_source_is_loaded(&scene.render, &scene.store))
}

// The store's events, in temp memory; the caller destroys them.
tile_store_take_events_owned :: proc(store: ^Tile_Store) -> []Store_Event {
	events := tile_store_take_events(store)
	defer delete(events)
	return slice.clone(events[:], context.temp_allocator)
}

took_changed :: proc(store: ^Tile_Store) -> bool {
	changed := false
	for &event in tile_store_take_events_owned(store) {
		_, is_changed := event.(Store_Event_Changed)
		changed ||= is_changed
		store_event_destroy(&event)
	}
	return changed
}

// A fetch that starts while an invalidation runs the callbacks of the one before
// is not the one it lets go of.
@(test)
port__source__custom__an_invalidation_keeps_the_fetch_its_callback_starts :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	old := scene_request(t, &scene)
	defer tile_request_destroy(&old)
	// The renderer drops the tile and fetches it again.
	tile_request_on_cancel(&old, support.job_make(&scene, proc(scene: ^^Scene) {
			scene_frame(scene^, false)
			scene_frame(scene^, true)
		}))
	tile_invalidator_invalidate_all(scene.refresh)
	replacement := scene_request(t, &scene)
	testing.expect(t, !tile_request_is_cancelled(&replacement))
	tile_request_respond(replacement, Tile_Reply_Empty{})
	scene_settle(&scene)
	testing.expect(t, no_request(&scene))
	testing.expect(t, tile_is_renderable(first_tile(t, scene_tiles(t, &scene))))
}

// The overscaled copies of a tile share its fetch, before and after its answer,
// and a copy of an earlier one joins the fetch that replaced it.
@(test)
port__source__custom__overscaled_copies_share_a_fetch :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := TILE_SOURCE_OPTIONS_DEFAULT
	options.zoom_range = mln_style.Range(u8) {
		min = 0,
		max = 0,
	}
	scene := scene_make(t, .Geometry, options)
	defer scene_destroy(&scene)
	look :: proc(scene: ^Scene, zoom: f64) {
		source_test_look_at(&scene.test, mln_style.Lat_Lng{}, zoom)
		scene_frame(scene, true)
	}
	// Every copy shows the feature `n`.
	expect_each :: proc(t: ^testing.T, scene: ^Scene, n: u64, loc := #caller_location) {
		ids := scene_ids(t, scene, loc)
		testing.expect(t, len(ids) != 0, loc = loc)
		for id in ids {
			testing.expectf(t, id == n, "%v, not %v", id, n, loc = loc)
		}
	}
	look(&scene, 0.25)
	request := scene_request(t, &scene)
	look(&scene, 1.25)
	testing.expect(t, no_request(&scene))
	testing.expect(t, !tile_request_is_cancelled(&request), "the copy that stays holds the fetch")
	copy_ := source_tiles_tile(scene_tiles(t, &scene), data_tile_id_make(1, request.id))
	testing.expect(t, copy_ != nil, "a copy of zoom 1")
	tile_request_respond(request, point(1))
	scene_settle(&scene)
	expect_each(t, &scene, 1)

	look(&scene, 0.25)
	testing.expect(t, no_request(&scene), "the fetch has its answer")
	scene_wait_until_loaded(&scene)
	expect_each(t, &scene, 1)
	look(&scene, 1.25)
	scene_wait_until_loaded(&scene)

	tile_invalidator_invalidate_all(scene.refresh)
	scene_frame(&scene, true)
	tile_request_respond(scene_request(t, &scene), point(2))
	scene_settle(&scene)
	expect_each(t, &scene, 2)
	look(&scene, 0.25)
	testing.expect(t, no_request(&scene))
	scene_wait_until_loaded(&scene)
	expect_each(t, &scene, 2)
}

// An invalidation that comes as a frame updates the tiles, too late for it to
// take in the wakes, leaves each copy with the old fetch: the first one starts
// another, which the second joins.
@(test)
port__source__custom__copies_of_a_lost_fetch_join_its_replacement :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := TILE_SOURCE_OPTIONS_DEFAULT
	options.zoom_range = mln_style.Range(u8) {
		min = 0,
		max = 0,
	}
	// The fallback's copy keeps its fetch too.
	options.fetches_optional = true
	scene := scene_make(t, .Geometry, options)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	old := scene_request(t, &scene)
	defer tile_request_destroy(&old)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 1.25)
	scene_frame(&scene, true)
	testing.expect(t, no_request(&scene))
	for overscaled_z in u8(0) ..= 1 {
		copy_ := source_tiles_tile(scene_tiles(t, &scene), data_tile_id_make(overscaled_z, old.id))
		testing.expectf(t, copy_ != nil, "the copy of zoom %d", overscaled_z)
	}
	tile_invalidator_invalidate_all(scene.refresh)
	scene_update(&scene, true)
	replacement := scene_request(t, &scene)
	testing.expect(t, no_request(&scene))
	tile_request_respond(replacement, point(3))
	scene_settle(&scene)
	expect_ids(t, &scene, {u64(3), u64(3)})
}

// The cover follows the source's kind and options: its rounding, bounds and DEM
// encoding.
@(test)
port__source__custom__covers_follow_the_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	requested :: proc(scene: ^Scene) -> []mln_style.Canonical_Tile_ID {
		ids := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
		for {
			request := try_next_request(scene) or_break
			append(&ids, request.id)
			tile_request_destroy(&request)
		}
		slice.sort_by_cmp(ids[:], mln_style.canonical_tile_id_cmp)
		return ids[:]
	}
	// Images load at the nearest zoom, geometry at the one below.
	for kind in ([?]mln_style.Source_Kind{.Raster, .Geometry}) {
		scene := scene_make(t, kind, TILE_SOURCE_OPTIONS_DEFAULT)
		defer scene_destroy(&scene)
		source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.75)
		scene_frame(&scene, true)
		ids := requested(&scene)
		if testing.expect(t, len(ids) != 0) {
			testing.expect_value(t, ids[0].z, 1 if kind == .Raster else 0)
		}
	}

	options := TILE_SOURCE_OPTIONS_DEFAULT
	options.zoom_range = mln_style.Range(u8) {
		min = 1,
		max = 1,
	}
	options.tile_size = 256
	options.bounds = mln_style.lat_lng_bounds_hull(lat_lng(t, 1, -179), lat_lng(t, 80, -1))
	scene := scene_make(t, .Raster, options)
	defer scene_destroy(&scene)
	scene_frame(&scene, true)
	ids := requested(&scene)
	testing.expectf(
		t,
		slice.equal(ids, []mln_style.Canonical_Tile_ID{mln_style.canonical_tile_id_make(1, 0, 0)}),
		"%v",
		ids,
	)

	heights := TILE_SOURCE_OPTIONS_DEFAULT
	heights.dem_encoding = mln_style.Raster_Encoding_Terrarium{}
	dem := scene_make(t, .Raster_Dem, heights)
	defer scene_destroy(&dem)
	source_test_look_at(&dem.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&dem, true)
	tile_request_respond(scene_request(t, &dem), image(dem_png(1)))
	scene_settle(&dem)
	contents := tile_contents(first_tile(t, scene_tiles(t, &dem)))
	require(t, contents != nil, "the tile's contents")
	shown, is_dem := &contents.(Dem_Contents)
	if testing.expect(t, is_dem) {
		_, terrarium := shown.dem.encoding.(mln_style.Raster_Encoding_Terrarium)
		testing.expect(t, terrarium)
	}
}

// A tile keeps the times its answer came with, and whether its failure is to be
// tried again.
@(test)
port__source__custom__answers_set_times_and_retries :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	times := Tile_Times {
		modified = Timestamp(100),
		expires  = Timestamp(200),
	}
	tile_request_deliver(scene_request(t, &scene), Tile_Reply_Empty{}, times)
	scene_settle(&scene)
	testing.expect_value(t, first_tile(t, scene_tiles(t, &scene)).load.times, times)
	for retrying in ([?]bool{true, false}) {
		tile_invalidator_invalidate_all(scene.refresh)
		scene_frame(&scene, true)
		request := scene_request(t, &scene)
		if retrying {
			tile_request_fail_retrying(request, mln_style.error_failed("offline"))
		} else {
			tile_request_respond(request, {}, mln_style.error_failed("gone"))
		}
		scene_settle(&scene)
		load := &first_tile(t, scene_tiles(t, &scene)).load
		testing.expect_value(t, load.times, Tile_Times{})
		failed, has_failed := load.status.(Load_Status_Failed)
		testing.expect(t, has_failed)
		testing.expect_value(t, failed.retrying, retrying)
		tile_store_retry_failed(&scene.store)
		again, tried := try_next_request(&scene)
		testing.expect_value(t, tried, retrying)
		if tried {
			tile_request_respond(again, Tile_Reply_Empty{})
			scene_settle(&scene)
		}
	}
}

// A tile that becomes a fallback lets go of a fetch still open, and keeps the
// data it has.
@(test)
port__source__custom__a_fallback_drops_its_open_fetch :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	scene_frame(&scene, true)
	parent := scene_request(t, &scene)
	id := parent.id
	tile_request_respond(parent, image(png_(4, 4)))
	scene_settle(&scene)
	tile_invalidator_invalidate(scene.refresh, id)
	scene_frame(&scene, true)
	refresh := scene_request(t, &scene)
	defer tile_request_destroy(&refresh)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 1)
	scene_frame(&scene, true)
	testing.expect(t, tile_request_is_cancelled(&refresh))
	tile := source_tiles_tile(scene_tiles(t, &scene), data_tile_id_make(0, id))
	if testing.expect(t, tile != nil, "the fallback") {
		testing.expect_value(t, tile.load.necessity, Tile_Necessity.Optional)
		testing.expect_value(t, tile.load.status, Load_Status(Load_Status_Ready{}))
		testing.expect(t, tile_is_renderable(tile))
	}
}

// A map in another projection fetches the tiles again, for its world, and a
// renderer that ended is not kept for later invalidations.
@(test)
port__source__custom__another_world_or_renderer_fetches_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene := scene_make(t, .Raster, TILE_SOURCE_OPTIONS_DEFAULT)
	defer scene_destroy(&scene)
	source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
	scene_frame(&scene, true)
	previous := scene_request(t, &scene)
	defer tile_request_destroy(&previous)
	worlds := [?]View_Projection {
		view_projection_planar(identity()),
		view_projection_mercator(),
		view_projection_planar(identity()),
	}
	for world in worlds {
		transform_set_projection(&scene.test.transform, world)
		source_test_look_at(&scene.test, mln_style.Lat_Lng{}, 0.25)
		scene_frame(&scene, true)
		testing.expect(t, tile_request_is_cancelled(&previous))
		request := scene_request(t, &scene)
		view := &scene.test.transform.state.view
		testing.expect(t, mln_style.world_mapping_equal(request.world, view_world(view)^))
		testing.expect(t, !mln_style.world_mapping_equal(request.world, previous.world))
		tile_request_destroy(&previous)
		previous = request
	}
	// The latest world's, and the one that made way for it.
	testing.expect_value(t, len(scene.refresh.renderers), 2)
}
