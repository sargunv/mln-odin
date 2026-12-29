#+test
#+private file
package mln_engine

// Which tiles a source requests as the camera moves, in what order, and which
// it keeps requesting.

import "core:fmt"
import "core:slice"
import "core:sync"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

@(require_results)
location :: proc(lat, lng: f64) -> mln_style.Lat_Lng {
	lat_lng, err := mln_style.lat_lng_make(lat, lng)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lng)
	return lat_lng
}

resize_view :: proc(test: ^Source_Test, width, height: u32) {
	err := transform_resize(&test.transform, {width, height})
	fmt.assertf(err == nil, "the view resizes")
}

// The tiles requested so far, in temp memory.
@(require_results)
tiles_requested_of :: proc(file_source: ^Stub_File_Source) -> []Requested_Tiles_Result {
	resources := stub_file_source_requests(file_source)
	defer stub_file_source_resources_destroy(&resources)
	return requested_tiles(resources[:], context.temp_allocator)
}

expect_none_cancelled :: proc(t: ^testing.T, file_source: ^Stub_File_Source, loc := #caller_location) {
	cancelled := stub_file_source_cancelled(file_source)
	defer stub_file_source_resources_destroy(&cancelled)
	testing.expectf(t, len(cancelled) == 0, "no request is cancelled: %v are", len(cancelled), loc = loc)
}

// What the tests' updates share: a tiled source over a
// file source, with its store and layers. Borrowed.
Updating :: struct {
	file_source:         ^File_Source,
	source:              ^mln_style.Source,
	layers:              []^Erased_Evaluated_Layer,
	store:               ^Tile_Store,
	render_source:       ^Render_Source,
	prefetch_zoom_delta: u8,
}

// An update of the source at `test`'s camera.
updating_update :: proc(self: ^Updating, test: ^Source_Test, needs_relayout: bool) {
	parameters := source_test_parameters(test, .Continuous, file_source_retain(self.file_source))
	defer tile_parameters_destroy(&parameters)
	parameters.prefetch_zoom_delta = self.prefetch_zoom_delta
	render_source_update(
		self.render_source,
		self.store,
		mln_style.source_clone(self.source),
		self.layers,
		true,
		needs_relayout,
		&parameters,
	)
}

// A tile that leaves the view while it loads goes on loading, and is the
// one the view gets back when it turns back, as a map rotated back and
// forth does at its corners: its request is neither cancelled nor made
// again.
@(test)
source__tests__requests__tile_out_of_view_keeps_loading :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	limits_err := transform_set_limits(&test.transform, camera_limits_fixed())
	testing.expect(t, limits_err == nil, "the limits apply")
	resize_view(&test, 1024, 128)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	layers := tiled_layers(.Vector)
	defer layers_destroy(&layers)
	source := tiled_source(.Vector, tiles_tileset())
	defer mln_style.source_destroy(&source)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	render_source := create_render_source(&source, &store)
	defer render_source_destroy(&render_source)
	updating := Updating {
		file_source   = &file_source.file_source,
		source        = &source,
		layers        = layers[:],
		store         = &store,
		render_source = &render_source,
	}
	// Requests made so far, after an update with the camera at `bearing`.
	turn :: proc(
		updating: ^Updating,
		file_source: ^Stub_File_Source,
		test: ^Source_Test,
		bearing: f64,
		needs_relayout: bool,
	) -> []Requested_Tiles_Result {
		transform_jump_to(
			&test.transform,
			&Camera_Options{center = location(20.0, 20.0), zoom = 4.0, bearing = bearing},
		)
		updating_update(updating, test, needs_relayout)
		return tiles_requested_of(file_source)
	}

	unturned := turn(&updating, file_source, &test, 0.0, true)
	turned := turn(&updating, file_source, &test, 90.0, false)
	testing.expect(t, len(turned) > len(unturned), "turning shows other tiles")
	back := turn(&updating, file_source, &test, 0.0, false)
	testing.expectf(t, slice.equal(turned, back), "no tile is requested again: %v != %v", turned, back)
	expect_none_cancelled(t, file_source)
}

// A view's tiles that load before the coarse tile prefetched for them keep
// their requests, which the file source answers again as their data
// expires: they stand in for the coarse tile until it loads, but they stay
// the view's own.
@(test)
source__tests__requests__view_tiles_loaded_before_their_prefetched_parent_keep_their_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	source_test_look_at(&test, mln_style.Lat_Lng{}, 1.0)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	layers := tiled_layers(.Raster)
	defer layers_destroy(&layers)
	source := tiled_source(.Raster, tiles_tileset())
	defer mln_style.source_destroy(&source)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	render_source := create_render_source(&source, &store)
	defer render_source_destroy(&render_source)
	key, tiled := render_source_tiles(&render_source)
	if !testing.expect(t, tiled, "a tiled source") {
		return
	}
	updating := Updating {
		file_source         = &file_source.file_source,
		source              = &source,
		layers              = layers[:],
		store               = &store,
		render_source       = &render_source,
		prefetch_zoom_delta = 4,
	}
	ideal_renderable :: proc(store: ^Tile_Store, key: ^Source_Key) -> bool {
		tiles := &store.sources[key^]
		fmt.assertf(tiles != nil, "the source's tiles")
		ideal, renderable := 0, 0
		it := source_tiles_cover(tiles)
		for tile in source_tiles_cover_next(&it) {
			if tile.id.overscaled_z == 1 {
				ideal += 1
				renderable += int(tile_is_renderable(tile))
			}
		}
		return ideal > 0 && renderable == ideal
	}

	updating_update(&updating, &test, true)
	requested := tiles_requested_of(file_source)
	at_0, at_1 := 0, 0
	for tile in requested {
		at_0 += int(tile.z == 0)
		at_1 += int(tile.z == 1)
	}
	testing.expectf(t, at_0 > 0 && at_1 > 0, "the view's tiles and their prefetched parent load: %v", requested)

	// The view's tiles load; their parent doesn't yet.
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1})
	defer mln_style.bitmap_image_destroy(&image)
	response := response_ok(mln_wire.shared_bytes_create(encode_png(&image)))
	defer response_destroy(&response)
	stub_file_source_respond_held(
		file_source,
		proc(resource: ^Resource, response: ^Response) -> (own: Response, ok: bool) {
			tile, is_tile := resource.tile_data.?
			fmt.assertf(is_tile, "only tiles are requested")
			if tile.z != 1 {
				return
			}
			return response_clone(response), true
		},
		&response,
	)
	source_test_turn_until(&test, &store, ideal_renderable, &key)
	updating_update(&updating, &test, false)

	expect_none_cancelled(t, file_source)
}

// The requests for a view's tiles stand in the order the view needs them:
// the coarse cover's, then the ideal cover's from the centre outwards. A
// tile that leaves the view while it loads, and goes on loading next to it,
// stands behind them all until the view comes back to it.
@(test)
source__tests__requests__tile_requests_follow_the_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	UNWANTED :: max(u32)
	test := source_test_make()
	defer source_test_destroy(&test)
	// One ideal tile wide and several tall, so that a move of one tile to
	// the side leaves every ideal tile behind, next to the new ones.
	resize_view(&test, 256, 1024)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	layers := tiled_layers(.Vector)
	defer layers_destroy(&layers)
	source := tiled_source(.Vector, tiles_tileset())
	defer mln_style.source_destroy(&source)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	render_source := create_render_source(&source, &store)
	defer render_source_destroy(&render_source)
	updating := Updating {
		file_source         = &file_source.file_source,
		source              = &source,
		layers              = layers[:],
		store               = &store,
		render_source       = &render_source,
		prefetch_zoom_delta = 4,
	}
	// The tiles requested so far and where their requests stand now, after
	// an update with the camera at `center`. Temp memory.
	look_at :: proc(
		updating: ^Updating,
		file_source: ^Stub_File_Source,
		test: ^Source_Test,
		center: mln_style.Lat_Lng,
		needs_relayout: bool,
	) -> (
		tiles: []Requested_Tiles_Result,
		orders: [dynamic]u32,
	) {
		source_test_look_at(test, center, 6.0)
		updating_update(updating, test, needs_relayout)
		resources := stub_file_source_requests(file_source)
		defer stub_file_source_resources_destroy(&resources)
		orders = make([dynamic]u32, context.temp_allocator)
		for &r in resources {
			append(&orders, request_order_get(&r.order))
		}
		tiles = requested_tiles(resources[:], context.temp_allocator)
		return tiles, orders
	}

	// The middle of the zoom 6 tile column `x`.
	column :: proc(x: f64) -> mln_style.Lat_Lng {
		return location(20.0, -180.0 + (x + 0.5) * 360.0 / 64.0)
	}
	here := column(35.0)
	first_tiles, first := look_at(&updating, file_source, &test, here, true)
	coarse := make([dynamic]u32, context.temp_allocator)
	ideal := make([dynamic]u32, context.temp_allocator)
	for tile, i in first_tiles {
		switch tile.z {
		case 2:
			append(&coarse, first[i])
		case 6:
			append(&ideal, first[i])
		}
	}
	testing.expect_value(t, len(coarse) + len(ideal), len(first_tiles))
	if !testing.expect(t, len(coarse) > 0 && len(ideal) > 1, "the view has coarse tiles and several ideal ones") {
		return
	}
	for order in coarse {
		testing.expect(t, order > 0, "a tile's request comes after the requests that set no order")
	}
	testing.expect(t, slice.max(coarse[:]) < slice.min(ideal[:]), "the coarse tiles come first")
	for order, i in ideal {
		testing.expect(t, i == 0 || ideal[i - 1] < order, "the ideal tiles come in the cover's order")
		testing.expect(t, order < UNWANTED)
	}

	tiles, second := look_at(&updating, file_source, &test, column(36.0), false)
	if !testing.expect(t, len(tiles) > len(first), "the new view needs other tiles") {
		return
	}
	for tile, i in first_tiles {
		if tile.z == 6 {
			testing.expectf(t, second[i] == UNWANTED, "the tiles left behind come last: %v", second[i])
		} else {
			testing.expectf(t, second[i] == first[i], "the coarse tile stays in view: %v != %v", second[i], first[i])
		}
	}
	for order in second[len(first):] {
		testing.expect(t, order < UNWANTED)
	}

	back_tiles, back := look_at(&updating, file_source, &test, here, false)
	if !testing.expectf(
		t,
		slice.equal(back_tiles[:], tiles[:]),
		"no tile is requested again: %v != %v",
		back_tiles,
		tiles,
	) {
		return
	}
	testing.expectf(
		t,
		slice.equal(back[:len(first)], first[:]),
		"the first view's tiles stand as they did: %v != %v",
		back,
		first,
	)
	for order in back[len(first):] {
		testing.expect(t, order == UNWANTED)
	}
}

// A source's bounds pick its tiles in the grid of the projection the map
// draws in.
@(test)
source__tests__requests__bounds_pick_tiles_in_the_grid_of_the_maps_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	// Lng 0 to 45 and lat 45 to 80: at zoom 3, rows 0 and 1 of the identity's
	// grid, whose row 2 starts at lat 45, and rows 1 and 2 of Mercator's.
	bounds := mln_style.lat_lng_bounds_hull(location(45.0, 0.0), location(80.0, 45.0))
	// The tiles requested for a view of zoom 3 at lat 45 in `world`, which
	// shows columns 4 and 5 of rows 1 and 2 in the identity, and of rows 2
	// and 3 in Mercator. Takes ownership of `world`.
	requested_in :: proc(
		bounds: mln_style.Lat_Lng_Bounds,
		world: mln_style.World_Mapping,
	) -> []Requested_Tiles_Result {
		test := source_test_make()
		defer source_test_destroy(&test)
		transform_set_projection(&test.transform, view_projection_planar(world))
		source_test_look_at(&test, location(45.0, 22.5), 3.0)
		file_source := stub_file_source_create(.Manual)
		defer support.arc_release(file_source)
		layers := tiled_layers(.Vector)
		defer layers_destroy(&layers)
		tileset := tiles_tileset()
		tileset.bounds = bounds
		source := tiled_source(.Vector, tileset)
		defer mln_style.source_destroy(&source)
		store := source_test_store(&test)
		defer tile_store_destroy(&store)
		render_source := create_render_source(&source, &store)
		defer render_source_destroy(&render_source)
		updating := Updating {
			file_source   = &file_source.file_source,
			source        = &source,
			layers        = layers[:],
			store         = &store,
			render_source = &render_source,
		}
		updating_update(&updating, &test, true)
		return tiles_requested_of(file_source)
	}

	in_identity := requested_in(bounds, identity())
	testing.expectf(t, slice.contains(in_identity, Requested_Tiles_Result{3, 4, 1}), "%v", in_identity)
	testing.expectf(t, !slice.contains(in_identity, Requested_Tiles_Result{3, 4, 2}), "%v", in_identity)
	in_mercator := requested_in(bounds, {})
	testing.expectf(t, slice.contains(in_mercator, Requested_Tiles_Result{3, 4, 2}), "%v", in_mercator)
}

// The zoom of each request.
Recorded_Zooms :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	zooms:     [dynamic]u8, // guarded by mutex. Owned.
}

// The caller of the closure owns the response.
Answer_By_X :: support.Closure(proc(env: rawptr, x: u32) -> Response)

// A file source on `test`'s loop that answers each tile request through
// `answer`, given the tile's x, and records the zoom of each request.
//
// Takes ownership of `answer`. Returns a strong reference to each: release them
// with `file_source_release` and `support.arc_release`.
@(require_results)
recording_source :: proc(
	test: ^Source_Test,
	answer: Answer_By_X,
) -> (
	source: ^File_Source,
	recorded: ^Recorded_Zooms,
) {
	file_source := stub_file_source_on_queue(&test.run_loop, .Asynchronous)
	zooms := support.arc_create(Recorded_Zooms{zooms = make([dynamic]u8)}, proc(self: ^Recorded_Zooms) {
		delete(self.zooms)
	})
	Captures :: struct {
		recorded: ^Recorded_Zooms, // Strong.
		answer:   Answer_By_X, // Owned.
	}
	stub_file_source_set_response(
		file_source,
		.Tile,
		support.closure_create(
			Captures{support.arc_clone(zooms), answer},
			proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
				captures := (^Captures)(env)
				tile, ok := resource.tile_data.?
				if !ok {
					return nil
				}
				sync.lock(&captures.recorded.mutex)
				append(&captures.recorded.zooms, tile.z)
				sync.unlock(&captures.recorded.mutex)
				return captures.answer.call(captures.answer.env, tile.x)
			},
			proc(captures: ^Captures) {
				support.arc_release(captures.recorded)
				support.closure_destroy(&captures.answer)
			},
		),
	)
	return &file_source.file_source, zooms
}

// The zooms recorded so far, each once, in order. Temp memory.
@(require_results)
zoom_set :: proc(recorded: ^Recorded_Zooms) -> []u8 {
	sync.guard(&recorded.mutex)
	zooms := make([dynamic]u8, context.temp_allocator)
	for z in recorded.zooms {
		if !slice.contains(zooms[:], z) {
			append(&zooms, z)
		}
	}
	slice.sort(zooms[:])
	return zooms[:]
}

// An empty answer, which marks the tile missing from the tileset when
// `missing`.
@(require_results)
empty_response :: proc(missing: bool) -> Response {
	return response_absent_tile() if missing else response_no_content()
}

// Whether one of the store's events, which it takes, says that its tiles
// changed.
@(require_results)
took_a_change :: proc(store: ^Tile_Store) -> bool {
	events := tile_store_take_events(store)
	defer delete(events)
	changed := false
	for &event in events {
		if _, ok := event.(Store_Event_Changed); ok {
			changed = true
		}
		store_event_destroy(&event)
	}
	return changed
}

// A raster-dem source covers a fractional zoom with the tiles of the
// nearest whole one.
@(test)
source__tests__requests__raster_dem_sources_request_the_tiles_of_the_rounded_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	source_test_look_at(&test, mln_style.Lat_Lng{}, 4.6)
	file_source, recorded := recording_source(&test, {
		call = proc(env: rawptr, x: u32) -> Response {return empty_response(false)},
	})
	defer support.arc_release(recorded)
	defer file_source_release(file_source)
	source := tiled_source(.Raster_Dem, tiles_tileset())
	defer mln_style.source_destroy(&source)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	render_source := create_render_source(&source, &store)
	defer render_source_destroy(&render_source)
	layers := tiled_layers(.Raster_Dem)
	defer layers_destroy(&layers)
	updating := Updating {
		file_source   = file_source,
		source        = &source,
		layers        = layers[:],
		store         = &store,
		render_source = &render_source,
	}
	updating_update(&updating, &test, true)
	source_test_turn_until(&test, &store, proc(store: ^Tile_Store) -> bool {return took_a_change(store)})

	sync.guard(&recorded.mutex)
	testing.expect(t, len(recorded.zooms) > 0)
	for z in recorded.zooms {
		testing.expectf(t, z == 5, "%v", recorded.zooms)
	}
}

// A tile that a raster, raster-dem, or sparse vector tileset doesn't have
// looks for an ancestor to draw in its place up to ten zoom levels up, and
// neither below the tileset's minimum zoom nor further up than the source's
// maximum overscale factor. A non-sparse vector tileset draws such a tile
// empty, and looks for none.
//
// The zooms from `first` to `last` are requested.
the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have :: proc(
	t: ^testing.T,
	kind: Tiled,
	sparse: bool,
	min_zoom: u8,
	max_overscale_factor: Maybe(u8),
	first, last: u8,
) {
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	source_test_look_at(&test, mln_style.Lat_Lng{}, 14.0)
	file_source, recorded := recording_source(&test, {
		call = proc(env: rawptr, x: u32) -> Response {return empty_response(true)},
	})
	defer support.arc_release(recorded)
	defer file_source_release(file_source)
	layers := tiled_layers(kind)
	defer layers_destroy(&layers)
	tileset := tiles_tileset()
	tileset.min_zoom = min_zoom
	tileset.sparse = sparse
	uncapped := tiled_source(kind, tileset)
	defer mln_style.source_destroy(&uncapped)
	common := uncapped.common
	common.max_overscale_factor = max_overscale_factor
	source := mln_style.source_with_common(&uncapped, common)
	defer mln_style.source_destroy(&source)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	render_source := create_render_source(&source, &store)
	defer render_source_destroy(&render_source)
	parameters := source_test_parameters(&test, .Continuous, file_source_retain(file_source))
	defer tile_parameters_destroy(&parameters)
	render_source_update(&render_source, &store, mln_style.source_clone(&source), layers[:], true, true, &parameters)

	// Each tile that changes updates the source again, until no tile it
	// wants loads.
	Env :: struct {
		render_source: ^Render_Source,
		source:        ^mln_style.Source,
		layers:        []^Erased_Evaluated_Layer,
		parameters:    ^Tile_Parameters,
	}
	env := Env{&render_source, &source, layers[:], &parameters}
	source_test_turn_until(&test, &store, proc(store: ^Tile_Store, env: ^Env) -> bool {
			if !took_a_change(store) {
				return false
			}
			render_source_update(
				env.render_source,
				store,
				mln_style.source_clone(env.source),
				env.layers,
				true,
				true,
				env.parameters,
			)
			return render_source_is_loaded(env.render_source, store)
		}, &env)

	requested := make([dynamic]u8, context.temp_allocator)
	for z in first ..= last {
		append(&requested, z)
	}
	zooms := zoom_set(recorded)
	testing.expectf(t, slice.equal(requested[:], zooms), "%v != %v", requested, zooms)
}

@(test)
source__tests__requests__the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have__case_1_raster_ten_levels_up :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have(t, .Raster, false, 0, nil, 4, 14)
}

@(test)
source__tests__requests__the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have__case_2_raster_down_to_the_minimum_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have(t, .Raster, false, 8, nil, 8, 14)
}

@(test)
source__tests__requests__the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have__case_3_raster_up_to_a_nearer_max_overscale_factor :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have(t, .Raster, false, 0, 3, 11, 14)
}

@(test)
source__tests__requests__the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have__case_4_raster_ten_levels_up_within_a_further_max_overscale_factor :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have(t, .Raster, false, 0, 12, 4, 14)
}

@(test)
source__tests__requests__the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have__case_5_raster_dem_ten_levels_up :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have(t, .Raster_Dem, false, 0, nil, 4, 14)
}

@(test)
source__tests__requests__the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have__case_6_sparse_vector_ten_levels_up :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have(t, .Vector, true, 0, nil, 4, 14)
}

@(test)
source__tests__requests__the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have__case_7_dense_vector_none :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_parents_a_source_requests_for_a_tile_the_tileset_doesnt_have(t, .Vector, false, 0, nil, 14, 14)
}

// How many tile requests the file source answered.
Request_Count :: struct {
	using arc: support.Arc,
	count:     int, // atomic
}

// A raster-dem source seen past its maxzoom draws its deepest tiles
// larger, as a raster source does: zooming in keeps the maxzoom's tiles,
// each with that zoom in its id, and requests none again.
@(test)
source__tests__requests__raster_dem_tiles_past_the_maxzoom_stay_at_their_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	test := source_test_make()
	defer source_test_destroy(&test)
	resize_view(&test, 256, 256)
	requests := support.arc_create(Request_Count{})
	defer support.arc_release(requests)
	Captures :: struct {
		counted: ^Request_Count, // Strong.
	}
	file_source, recorded := recording_source(
		&test,
		support.closure_create(Captures{support.arc_clone(requests)}, proc(env: rawptr, x: u32) -> Response {
				sync.atomic_add_explicit(&(^Captures)(env).counted.count, 1, .Seq_Cst)
				return response_ok(dem_png(x))
			}, proc(env: ^Captures) {
				support.arc_release(env.counted)
			}),
	)
	defer file_source_release(file_source)
	support.arc_release(recorded)
	layers := tiled_layers(.Raster_Dem)
	defer layers_destroy(&layers)
	tileset := tiles_tileset()
	tileset.max_zoom = 3
	source := tiled_source(.Raster_Dem, tileset)
	defer mln_style.source_destroy(&source)
	store := source_test_store(&test)
	defer tile_store_destroy(&store)
	render_source := create_render_source(&source, &store)
	defer render_source_destroy(&render_source)
	updating := Updating {
		file_source   = file_source,
		source        = &source,
		layers        = layers[:],
		store         = &store,
		render_source = &render_source,
	}

	relayout := true
	// The view sees the middle of tile 3/4/3 alone.
	zooms := [?]f64{3.0, 4.0, 5.0, 6.0}
	for zoom in zooms {
		source_test_look_at(&test, location(21.9, 22.5), zoom)
		for {
			updating_update(&updating, &test, relayout)
			relayout = false
			if render_source_is_loaded(&render_source, &store) {
				break
			}
			source_test_turn(&test, &store)
		}
		key, tiled := render_source_tiles(&render_source)
		tiles := &store.sources[key] if tiled else nil
		if !testing.expect(t, tiles != nil, "the source's tiles") {
			return
		}
		cover := make([dynamic]Data_Tile_ID, context.temp_allocator)
		it := source_tiles_cover(tiles)
		for tile in source_tiles_cover_next(&it) {
			append(&cover, tile.id)
		}
		testing.expectf(
			t,
			len(cover) == 1 && cover[0] == data_tile_id_with_zxy(3, 3, 4, 3),
			"at zoom %v: %v",
			zoom,
			cover,
		)
		count := sync.atomic_load_explicit(&requests.count, .Seq_Cst)
		testing.expectf(t, count == 1, "tile requests by zoom %v: %v", zoom, count)
	}
}
