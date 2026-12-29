#+test
#+private file
package mln_engine

// What a tile shows, and whether it can draw, as its loads end: in errors, with
// no data, or with data its jobs decode on other threads.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

// The tiles' thread pool, which their stores free on. Free it with
// `pools_destroy`, after its tiles.
Pools :: distinct Task_Group // Owned.

@(require_results)
pools_make :: proc() -> Pools {
	pool_ := pool()
	defer pool_destroy(&pool_)
	return Pools(task_group_make(&pool_))
}

// Tile `id` of `kind`, whose jobs run on `workers`, which it takes ownership of.
// Free it with `one_tile_destroy`, as the tiles below.
@(require_results)
pools_tile_at :: proc(
	self: ^Pools,
	kind: mln_style.Source_Kind,
	id: Data_Tile_ID,
	workers: ^Tile_Workers,
) -> One_Tile {
	return one_tile_make(tile_store((^Task_Group)(self), workers), kind, id, .Static)
}

// Tile 0/0/0 of `kind`, whose jobs run on `workers`, which it takes ownership of.
@(require_results)
pools_tile :: proc(self: ^Pools, kind: mln_style.Source_Kind, workers: ^Tile_Workers) -> One_Tile {
	return pools_tile_at(self, kind, data_tile_id_from_zxy(0, 0, 0), workers)
}

// Tile 0/0/0 of `kind`, whose jobs run on the thread pool.
@(require_results)
pools_pool_tile :: proc(self: ^Pools, kind: mln_style.Source_Kind) -> One_Tile {
	return one_tile_make(pool_store((^Task_Group)(self)), kind, data_tile_id_from_zxy(0, 0, 0), .Static)
}

// Tiles 1/0/0 and 1/1/0 of `kind`, whose jobs run in two worker
// instances on threads, reached only through the worker codec.
@(require_results)
pools_remote_tiles :: proc(self: ^Pools, kind: mln_style.Source_Kind) -> One_Tile {
	workers := remote_workers_create(remote_workers(2))
	tiles := pools_tile_at(self, kind, data_tile_id_from_zxy(1, 0, 0), workers)
	one_tile_add(&tiles, data_tile_id_from_zxy(1, 1, 0))
	return tiles
}

// Waits for the pool's tasks, then destroys the group.
pools_destroy :: proc(self: ^Pools) {
	task_group_wait((^Task_Group)(self))
	task_group_destroy((^Task_Group)(self))
}

KINDS :: [3]mln_style.Source_Kind{.Geometry, .Raster, .Raster_Dem}

// A circle layer on "source". A strong reference; release it with
// `erased_evaluated_layer_release`.
@(require_results)
circle_layer :: proc() -> ^Erased_Evaluated_Layer {
	registry_ := registry()
	defer support.arc_release(registry_)
	layer_, err := mln_style.layer_make(registry_.style, "circle", "circle", "source")
	defer mln_style.layer_destroy(&layer_)
	fmt.assertf(err == nil, "a circle layer")
	style_ := mln_style.layer_style_recover(mln_style.Circle, layer_.style)
	fmt.assertf(style_ != nil, "a circle layer's style")
	return &evaluated_layer_registered(style_).erased_evaluated_layer
}

// Fails the tile with `message`.
fail :: proc(tiles: ^One_Tile, message: string) {
	tile, source := one_tile_begin(tiles)
	tile_update_fail(&tile, mln_style.error_failed(message))
	source_tiles_end_update(source, &tile)
}

// Whether `contents`, which may be nil, are a decoded image.
is_image :: proc(contents: ^Contents) -> bool {
	if contents == nil {
		return false
	}
	#partial switch _ in contents {
	case Raster_Contents, Dem_Contents:
		return true
	case:
		return false
	}
}

// Whether `contents`, which may be nil, are of a tile without data.
is_empty :: proc(contents: ^Contents) -> bool {
	if contents == nil {
		return false
	}
	_, empty := contents.(Contents_Empty)
	return empty
}

// Whether `tiles`' tile shows what it laid out or decoded. Borrows `layer_`.
shows_data :: proc(tiles: ^One_Tile, kind: mln_style.Source_Kind, layer_: ^Erased_Evaluated_Layer) -> bool {
	#partial switch kind {
	case .Geometry:
		tile, source := one_tile_begin(tiles)
		defer source_tiles_end_update(source, &tile)
		_, tile_ := tile_update_parts(&tile)
		return tile_layer_properties_updated(tile_, layer_)
	case:
		return is_image(tile_contents(one_tile_tile(tiles)))
	}
}

// Asserts whether `tiles`' tile can draw, and that its load has ended.
assert_settled :: proc(t: ^testing.T, tiles: ^One_Tile, renderable: bool, context_: string, loc := #caller_location) {
	tile := one_tile_tile(tiles)
	testing.expectf(t, renderable == tile_is_renderable(tile), "renderable, %s", context_, loc = loc)
	testing.expectf(
		t,
		tile_is_settled(tile) && tile_is_complete(tile),
		"settled and complete, %s",
		context_,
		loc = loc,
	)
}

// Checks the errors that the tiles reported.
expect_errors :: proc(t: ^testing.T, tiles: ^One_Tile, expected: []string, loc := #caller_location) {
	errors := one_tile_errors(tiles)
	defer errors_destroy(errors)
	testing.expectf(t, slice.equal(errors, expected), "%q != %q", errors, expected, loc = loc)
}

// Frees what `one_tile_errors` returned.
errors_destroy :: proc(errors: []string) {
	for error in errors {
		delete(error)
	}
	delete(errors, context.allocator)
}

// A tile that fails before it has data can't draw, and is done loading.
@(test)
tests__tile_state_test__a_tile_that_fails_before_it_has_data_cannot_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	pools := pools_make()
	defer pools_destroy(&pools)
	for kind in KINDS {
		tiles := pools_tile(&pools, kind, inline_workers_create())
		defer one_tile_destroy(&tiles)
		fail(&tiles, "test")
		assert_settled(t, &tiles, false, mln_style.source_kind_debug_names[kind])
	}
}

// A tile that has drawn keeps what it shows through the errors of later
// loads, such as a refresh that goes offline or data that doesn't parse.
@(test)
tests__tile_state_test__a_tile_that_fails_after_it_has_data_keeps_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	pools := pools_make()
	defer pools_destroy(&pools)
	layer_ := circle_layer()
	defer erased_evaluated_layer_release(layer_)
	for kind in KINDS {
		kind_name := mln_style.source_kind_debug_names[kind]
		tiles := pools_pool_tile(&pools, kind)
		defer one_tile_destroy(&tiles)
		id := tiles.id
		if kind == .Geometry {
			style_ := style({layer_})
			defer support.arc_release(style_)
			one_tile_set_style(&tiles, style_)
			point := geo_json_feature_default()
			point.geometry = geo_types.Geometry(i16)(geo_types.point_make(i16(0), i16(0)))
			one_tile_set_data(
				&tiles,
				Tile_Tile_Data(shared_geo_json_features_create(slice.clone_to_dynamic([]Geo_Json_Feature{point}))),
			)
		} else {
			one_tile_set_image(&tiles, id, png_(16, 16))
		}
		one_tile_settle(&tiles, {id})
		testing.expect(t, shows_data(&tiles, kind, layer_), kind_name)

		for error in ([2]string{"Connection offline", "Parse error"}) {
			fail(&tiles, error)
			context_ := fmt.tprintf("%s after %s", kind_name, error)
			assert_settled(t, &tiles, true, context_)
			testing.expect(t, shows_data(&tiles, kind, layer_), context_)
		}
	}
}

// A raster tile with no data draws nothing, and one the tileset doesn't
// have can't draw, so that a tile of another zoom draws in its place. Each
// replaces the image the tile had.
@(test)
tests__tile_state_test__an_empty_raster_tile_draws_nothing_and_a_missing_one_cannot_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	// A load, and what it leaves the tile showing.
	Load :: enum {
		Empty,
		Image,
		Missing,
	}
	pools := pools_make()
	defer pools_destroy(&pools)
	for kind in ([2]mln_style.Source_Kind{.Raster, .Raster_Dem}) {
		tiles := pools_pool_tile(&pools, kind)
		defer one_tile_destroy(&tiles)
		id := tiles.id
		for load, step in ([4]Load{.Empty, .Image, .Missing, .Empty}) {
			switch load {
			case .Empty:
				one_tile_set_image(&tiles, id, nil)
			case .Image:
				one_tile_set_image(&tiles, id, png_(16, 16))
			case .Missing:
				one_tile_set_missing(&tiles, id)
			}
			one_tile_settle(&tiles, {id})
			context_ := fmt.tprintf("%s, load %v, %v", mln_style.source_kind_debug_names[kind], step, load)
			contents := tile_contents(one_tile_tile(&tiles))
			switch load {
			case .Empty:
				testing.expect(t, is_empty(contents), context_)
			case .Image:
				testing.expect(t, is_image(contents), context_)
			case .Missing:
				testing.expect(t, contents == nil, context_)
			}
			assert_settled(t, &tiles, load != .Missing, context_)
		}
	}
}

// The size of the image raster tile `id` shows.
image_size :: proc(tiles: ^One_Tile, id: Data_Tile_ID) -> Maybe(mln_style.Size) {
	contents := tile_contents(one_tile_tile_at(tiles, id))
	if contents == nil {
		return nil
	}
	raster, ok := &contents.(Raster_Contents)
	if !ok {
		return nil
	}
	return raster.image.premultiplied_image.size
}

// Checks that the tile `id` shows an image of `size` pixels on each side.
expect_image_size :: proc(t: ^testing.T, tiles: ^One_Tile, id: Data_Tile_ID, size: u32, loc := #caller_location) {
	testing.expect_value(t, image_size(tiles, id), {size, size}, loc = loc)
}

// The DEM raster-dem tile `id` shows. Borrowed: valid until the store changes.
dem :: proc(tiles: ^One_Tile, id: Data_Tile_ID) -> ^DEM_Data {
	if contents := tile_contents(one_tile_tile_at(tiles, id)); contents != nil {
		if shown, ok := &contents.(Dem_Contents); ok {
			return &shown.dem
		}
	}
	text := strings.builder_make(context.temp_allocator)
	data_tile_id_format(&text, id)
	fmt.panicf("tile %s shows no DEM", strings.to_string(text))
}

// Raster tiles whose jobs run in worker instances on other threads get
// their images back through the codec; an image that doesn't decode
// becomes the tile's error, and the tile keeps the image it had.
@(test)
tests__tile_state_test__raster_decodes_cross_the_worker_codec :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	pools := pools_make()
	defer pools_destroy(&pools)
	tiles := pools_remote_tiles(&pools, .Raster)
	defer one_tile_destroy(&tiles)
	ids := [2]Data_Tile_ID{data_tile_id_from_zxy(1, 0, 0), data_tile_id_from_zxy(1, 1, 0)}
	sizes := [2]u32{16, 32}
	for id, i in ids {
		one_tile_set_image(&tiles, id, png_(sizes[i], sizes[i]))
		testing.expect(t, !tile_is_complete(one_tile_tile_at(&tiles, id)))
	}
	one_tile_settle(&tiles, ids[:])
	for id, i in ids {
		testing.expect(t, tile_is_renderable(one_tile_tile_at(&tiles, id)))
		expect_image_size(t, &tiles, id, sizes[i])
	}
	expect_errors(t, &tiles, {})

	bytes_ := "not an image"
	one_tile_set_image(&tiles, ids[0], mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)bytes_)))
	one_tile_settle(&tiles, ids[:1])
	errors := one_tile_errors(&tiles)
	defer errors_destroy(errors)
	testing.expect_value(t, len(errors), 1)
	expect_image_size(t, &tiles, ids[0], 16)
}

// Raster-dem tiles whose jobs run in worker instances on other threads get
// their DEMs back through the codec, borders included, and the store
// backfills neighbours from each other as their DEMs arrive. A DEM that
// isn't square becomes the tile's error.
@(test)
tests__tile_state_test__dem_decodes_and_backfills_cross_the_worker_codec :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	pools := pools_make()
	defer pools_destroy(&pools)
	tiles := pools_remote_tiles(&pools, .Raster_Dem)
	defer one_tile_destroy(&tiles)
	ids := [2]Data_Tile_ID{data_tile_id_from_zxy(1, 0, 0), data_tile_id_from_zxy(1, 1, 0)}
	for id, seed in ids {
		one_tile_set_image(&tiles, id, dem_png(u32(seed)))
	}
	one_tile_settle(&tiles, ids[:])
	for id in ids {
		testing.expect(t, tile_is_renderable(one_tile_tile_at(&tiles, id)))
		dem_ := dem(&tiles, id)
		testing.expect_value(t, dem_.dim, 16)
		testing.expect_value(t, dem_.stride, 20)
		testing.expect_value(t, dem_.encoding, mln_style.Raster_Encoding(mln_style.Raster_Encoding_Mapbox{}))
	}
	left, right := dem(&tiles, ids[0]), dem(&tiles, ids[1])
	for y in i32(0) ..< 16 {
		testing.expect_value(t, dem_data_get(left, 16, y), dem_data_get(right, 0, y))
		testing.expect_value(t, dem_data_get(left, 17, y), dem_data_get(right, 1, y))
		testing.expect_value(t, dem_data_get(right, -1, y), dem_data_get(left, 15, y))
		testing.expect_value(t, dem_data_get(right, -2, y), dem_data_get(left, 14, y))
	}

	one_tile_set_image(&tiles, ids[1], png_(16, 8))
	one_tile_settle(&tiles, ids[1:])
	expect_errors(t, &tiles, {"raster-dem tiles must be square."})
	testing.expect(t, tile_is_renderable(one_tile_tile_at(&tiles, ids[1])))
}

// A load without an image while the tile decodes shows nothing at once, and
// the decode in flight stays the tile's one job: an image that comes before
// it replies decodes after.
@(test)
tests__tile_state_test__an_empty_load_during_a_decode_keeps_one_decode_in_flight :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	pools := pools_make()
	defer pools_destroy(&pools)
	manual := manual_default()
	defer manual_destroy(&manual)
	tiles := pools_tile(&pools, .Raster, manual_create(manual_clone(&manual)))
	defer one_tile_destroy(&tiles)
	id := tiles.id
	one_tile_set_image(&tiles, id, png_(16, 16))
	one_tile_update(&tiles)
	testing.expect_value(t, manual_submitted(&manual), 1)
	decode := manual_take(&manual)

	one_tile_set_image(&tiles, id, nil)
	testing.expect(t, is_empty(tile_contents(one_tile_tile(&tiles))))
	testing.expect(t, tile_is_complete(one_tile_tile(&tiles)))
	one_tile_set_image(&tiles, id, png_(8, 8))
	one_tile_update(&tiles)
	testing.expectf(t, manual_submitted(&manual) == 1, "one decode in flight: %v != 1", manual_submitted(&manual))

	manual_reply(&manual, inline_workers_run(decode))
	one_tile_update(&tiles)
	testing.expect(t, is_empty(tile_contents(one_tile_tile(&tiles))), "the stale decode isn't shown")
	testing.expect_value(t, manual_submitted(&manual), 2)
	manual_run(&manual)
	one_tile_update(&tiles)
	expect_image_size(t, &tiles, id, 8)
	testing.expect(t, tile_is_complete(one_tile_tile(&tiles)))
}

when FEATURE_MLT {
	// A query of a vector tile's source, here of MLT data, finds the features
	// of the source layers it names, each labeled with its layer, and nothing
	// before the tile has data or without a source layer.
	@(test)
	tests__tile_state_test__a_source_query_finds_the_features_of_the_source_layers_it_names :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The MLT decoder keeps a codec per thread.
		defer support.run_thread_destructors()
		pools := pools_make()
		defer pools_destroy(&pools)
		tiles := pools_pool_tile(&pools, .Geometry)
		defer one_tile_destroy(&tiles)
		// The features that a query of `source_layers` finds, the caller's to free
		// with `found_destroy`.
		query :: proc(
			t: ^testing.T,
			tiles: ^One_Tile,
			source_layers: Maybe([]string),
			loc := #caller_location,
		) -> [dynamic]Tile_Feature {
			owned: Maybe([dynamic]string)
			if layers, ok := source_layers.?; ok {
				copies := make([dynamic]string)
				for layer_ in layers {
					append(&copies, strings.clone(layer_))
				}
				owned = copies
			}
			options := source_query_options_make(owned, nil)
			defer source_query_options_destroy(&options)
			source := &tiles.store.sources[tiles.key]
			if !testing.expect(t, source != nil, "the source", loc = loc) {
				return nil
			}
			found, err := source_tiles_query_source_features(source, &options, nil, &mln_style.mercator)
			testing.expectf(t, err == nil, "%v", err, loc = loc)
			return found
		}
		found_destroy :: proc(found: ^[dynamic]Tile_Feature) {
			support.destroy_all(found[:], tile_feature_destroy)
			delete(found^)
		}
		before := query(t, &tiles, []string{"water"})
		defer found_destroy(&before)
		testing.expectf(t, len(before) == 0, "before data: %v features", len(before))

		registry_ := registry()
		defer support.arc_release(registry_)
		layer_, layer_err := mln_style.layer_make(registry_.style, "fill", "water", "source")
		defer mln_style.layer_destroy(&layer_)
		if !testing.expectf(t, layer_err == nil, "%v", layer_err) {
			return
		}
		mln_style.layer_set_source_layer(&layer_, "water")
		recovered := mln_style.layer_style_recover(mln_style.Fill, layer_.style)
		if !testing.expect(t, recovered != nil, "a fill layer") {
			return
		}
		tile_test_set_layers(&tiles, &evaluated_layer_registered(recovered).erased_evaluated_layer)
		data := testdata("test/fixtures/map/issue12432/0-0-0.mlt")
		one_tile_set_data(&tiles, Tile_Tile_Data(mlt_tile_create(mln_wire.shared_bytes_create(data))))
		id := tiles.id
		one_tile_settle(&tiles, {id})

		water := query(t, &tiles, []string{"water", "nowhere"})
		defer found_destroy(&water)
		testing.expect(t, len(water) != 0)
		for feature in water {
			testing.expect(t, feature.source_layer == "water")
		}
		unnamed := query(t, &tiles, nil)
		defer found_destroy(&unnamed)
		testing.expectf(t, len(unnamed) == 0, "without a source layer: %v features", len(unnamed))
	}
}
