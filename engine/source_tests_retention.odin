#+test
#+private file
package mln_engine

// How long a source keeps the tiles the view leaves, what they show when they
// come back, and how raster tiles fade between zoom levels.

import "core:math"
import "core:slice"
import "core:sync"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// How many tiles `frames`' source caches, each checked to wait behind the
// view's: its jobs and its request.
cached_unwanted :: proc(t: ^testing.T, frames: ^Frames, loc := #caller_location) -> int {
	unwanted := TILE_LOAD_ORDER_UNWANTED
	cached := 0
	for &slot in source_tiles_slots(frames_pyramid(frames)) {
		place := slot.place
		if !place_is_cached(place) {
			continue
		}
		cached += 1
		testing.expectf(t, place_order(place) == unwanted, "tile %v's jobs", slot.tile.id, loc = loc)
		request := &tileset_tile(&slot.tile).resource.order
		testing.expectf(t, request_order_get(request) == u32(unwanted), "tile %v's request", slot.tile.id, loc = loc)
	}
	return cached
}

// Pans to `longitude` at `zoom` for as long as the tiles the view leaves
// are held for their symbols' fade, so that they go to the cache.
pan_away :: proc(frames: ^Frames, longitude, zoom: f64) {
	for _ in 0 ..< 3 {
		frames_update(frames, longitude, zoom)
		frames.placement_commits += 1
	}
}

@(require_results)
cover_count :: proc(frames: ^Frames) -> int {
	count := 0
	it := source_tiles_cover(frames_pyramid(frames))
	for _ in source_tiles_cover_next(&it) {
		count += 1
	}
	return count
}

// A tile that enters the cache, whether the view left it or the source's
// layers were hidden, waits behind the view's tiles: its jobs, and its
// request should it revalidate.
@(test)
source__tests__retention__cached_tiles_wait_behind_the_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	panned := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&panned)
	frames_load(&panned, 0.0, 3.0)
	testing.expect_value(t, cached_unwanted(t, &panned), 0)
	pan_away(&panned, 120.0, 3.0)
	testing.expect(t, cached_unwanted(t, &panned) > 0, "the tiles the view left")

	hidden := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&hidden)
	frames_load(&hidden, 0.0, 3.0)
	cover := cover_count(&hidden)
	frames_update_rendering(&hidden, false)
	testing.expect_value(t, cover_count(&hidden), 0)
	cached := cached_unwanted(t, &hidden)
	testing.expectf(t, cached == cover, "the hidden source's tiles: %v != %v", cached, cover)
}

Caching_Rules_Entry :: struct {
	expires:         i64, // when the data expires
	must_revalidate: bool, // whether it must revalidate once stale
	reused:          bool, // whether a tile with it may show it again
}

// Data that hasn't expired, stale data that may show while it revalidates,
// and stale data that must revalidate first: whether a tile with it may
// show it again.
CACHING_RULES :: [3]Caching_Rules_Entry{{max(i64), false, true}, {0, false, true}, {0, true, false}}

// An empty answer whose data expires at `expires` seconds and must
// revalidate once stale if `must_revalidate`.
answer_expiring :: proc(frames: ^Frames, expires: i64, must_revalidate: bool) {
	response := response_no_content()
	response.caching.expires = Timestamp(expires)
	response.caching.must_revalidate = must_revalidate
	frames_answer_with(frames, response)
}

// A tile that comes back from the cache shows its data while it
// revalidates if caching rules allow it; a tile whose stale data must
// revalidate goes, and loads anew.
@(test)
source__tests__retention__a_cached_tile_shows_its_data_only_while_caching_rules_allow :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	rules := CACHING_RULES
	for rule in rules {
		expires, must_revalidate, reused := rule.expires, rule.must_revalidate, rule.reused
		frames := frames_make("mercator", {512, 512}, 0)
		defer frames_destroy(&frames)
		answer_expiring(&frames, expires, must_revalidate)
		frames_load(&frames, 0.0, 3.0)
		shown := make([dynamic]Data_Tile_ID)
		defer delete(shown)
		cover := source_tiles_cover(frames_pyramid(&frames))
		for tile in source_tiles_cover_next(&cover) {
			append(&shown, tile.id)
		}
		pan_away(&frames, 120.0, 3.0)
		testing.expect(t, cached_unwanted(t, &frames) > 0, "the tiles the view left")
		frames_update(&frames, 0.0, 3.0)
		pyramid := frames_pyramid(&frames)
		renderable := true
		for id in shown {
			tile := source_tiles_tile(pyramid, id)
			renderable &&= tile != nil && tile_is_renderable(tile)
		}
		testing.expectf(
			t,
			renderable == reused,
			"data that expires at %v, must revalidate: %v",
			expires,
			must_revalidate,
		)
	}
}

// A tile that enters the view in another world copy starts from the cached
// tile of the same place only if caching rules would let that tile come
// back from the cache itself.
@(test)
source__tests__retention__a_world_copy_of_a_cached_tile_follows_its_caching_rules :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	rules := CACHING_RULES
	for rule in rules {
		expires, must_revalidate, reused := rule.expires, rule.must_revalidate, rule.reused
		frames := frames_make("mercator", {512, 512}, 0)
		defer frames_destroy(&frames)
		answer_expiring(&frames, expires, must_revalidate)
		// At zoom 2 the view is a quarter of the world wide: the west
		// quarter's tiles go to the cache when the view moves east.
		frames_load(&frames, -120.0, 2.0)
		pan_away(&frames, 50.0, 2.0)
		west_cached := false
		for &slot in source_tiles_slots(frames_pyramid(&frames)) {
			west_cached ||= place_is_cached(slot.place) && slot.tile.id.canonical.x == 0
		}
		testing.expect(t, west_cached, "the west tiles")
		// Across the antimeridian, the west quarter of the next world copy.
		frames_update(&frames, 170.0, 2.0)
		pyramid := frames_pyramid(&frames)
		copies := 0
		renderable := true
		cover := source_tiles_cover(pyramid)
		for tile in source_tiles_cover_next(&cover) {
			if tile.id.canonical.x == 0 && tile.id.canonical.z == 2 {
				copies += 1
				renderable &&= tile_is_renderable(tile)
			}
		}
		testing.expect(t, copies > 0, "the view's west tiles across the antimeridian")
		testing.expectf(
			t,
			renderable == reused,
			"data that expires at %v, must revalidate: %v",
			expires,
			must_revalidate,
		)
		if reused {
			renders := false
			it := source_tiles_rendered(pyramid)
			for r in source_tiles_rendered_next(&it) {
				renders ||= r.id.wrap == 1 && r.id.canonical.z == 2 && r.id.canonical.x == 0
			}
			testing.expect(t, renders, "the reused tile renders in the next world copy")
		}
	}
}

// A tile the view leaves is held for its symbols' fade from the update that
// leaves it until two placements have committed since, however many
// updates come in between, and the next update drops it.
@(test)
source__tests__retention__a_tile_the_view_leaves_is_held_for_two_placements :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	layers_destroy(&frames.layers)
	frames.layers = symbol_layers()
	frames.placement_commits = 5
	frames_load(&frames, 0.0, 3.0)
	testing.expect(t, !tile_store_has_fading_tiles(&frames.store))
	frames_update(&frames, 120.0, 3.0)
	testing.expect(t, tile_store_has_fading_tiles(&frames.store), "held from the update that leaves it")
	frames_update(&frames, 120.0, 3.0)
	testing.expect(t, tile_store_has_fading_tiles(&frames.store), "held while no placement commits")
	frames.placement_commits += 1
	frames_update(&frames, 120.0, 3.0)
	testing.expect(t, tile_store_has_fading_tiles(&frames.store), "held after one placement")
	frames.placement_commits += 1
	frames_update(&frames, 120.0, 3.0)
	testing.expect(t, !tile_store_has_fading_tiles(&frames.store), "dropped after two")
}

@(test)
source__tests__retention__a_non_placing_source_does_not_hold_departing_tiles_for_fade :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	frames_load(&frames, 0.0, 3.0)
	frames_update(&frames, 120.0, 3.0)
	testing.expect(
		t,
		!tile_store_has_fading_tiles(&frames.store),
		"circle-only sources do not hold departed tiles for placement fade",
	)
}

// A rendered tile's id and its fade.
Fade :: struct {
	id:   Data_Tile_ID,
	fade: Source_Tiles_Tile_Fade,
}

// The rendered tiles and their fades; one that doesn't fade fails the test.
// Returns temp memory.
@(require_results)
fades :: proc(t: ^testing.T, frames: ^Frames, loc := #caller_location) -> []Fade {
	list := make([dynamic]Fade, context.temp_allocator)
	it := source_tiles_rendered(frames_pyramid(frames))
	for tile in source_tiles_rendered_next(&it) {
		fade, ok := tile.fade.?
		if testing.expectf(t, ok, "a fading tile: %v snapped", tile.tile.id, loc = loc) {
			append(&list, Fade{tile.tile.id, fade})
		}
	}
	return list[:]
}

// A raster tile fades in for its layers' fade duration from the update
// that first shows it: from its nearest loaded parent, which stays in the
// cover until the fade ends, or from nothing.
@(test)
source__tests__retention__a_raster_tile_fades_in_from_its_loaded_parent :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_of(.Raster, "mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	start := start_time()
	frames.time = start
	frames_load(&frames, 0.0, 2.0)
	parents := frames_tiles_at(&frames, 2)
	defer delete(parents, context.allocator)
	testing.expectf(t, len(parents) == 4, "the view's tiles at zoom 2: %v", parents)
	for fading in fades(t, &frames) {
		id, fade := fading.id, fading.fade
		testing.expectf(t, fade.fade_in && fade.parent == nil, "%v: %v, with no parent loaded", id, fade)
	}
	frames.time = time.tick_add(start, time.Second)
	frames_update(&frames, 0.0, 2.0)
	testing.expect(t, !tile_store_has_tile_fades(&frames.store), "faded in")

	zoomed := time.tick_add(start, 2 * time.Second)
	frames.time = zoomed
	frames_load(&frames, 0.0, 3.0)
	for fading in fades(t, &frames) {
		id, fade := fading.id, fading.fade
		testing.expect_value(t, id.canonical.z, 3)
		testing.expectf(t, fade.fade_in, "%v", id)
		testing.expectf(t, fade.elapsed == 0, "%v: %v", id, fade.elapsed)
		parent, ok := fade.parent.?
		testing.expectf(t, ok && data_tile_id_is_child_of(id, parent), "%v fades from %v", id, fade.parent)
	}

	frames.time = time.tick_add(zoomed, 100 * time.Millisecond)
	frames_update(&frames, 0.0, 3.0)
	for fading in fades(t, &frames) {
		testing.expect_value(t, fading.fade.elapsed, 100 * time.Millisecond)
	}
	{
		kept := frames_tiles_at(&frames, 2)
		defer delete(kept, context.allocator)
		testing.expectf(
			t,
			slice.equal(kept, parents),
			"the parents stay while their children fade in: %v != %v",
			kept,
			parents,
		)
	}

	frames.time = time.tick_add(zoomed, 300 * time.Millisecond)
	frames_update(&frames, 0.0, 3.0)
	testing.expect(t, !tile_store_has_tile_fades(&frames.store), "faded in")
	left := frames_tiles_at(&frames, 2)
	defer delete(left, context.allocator)
	testing.expectf(t, len(left) == 0, "the parents leave the cover: %v", left)
}

// Zoomed back out to tiles that have faded in before, the raster tiles
// rendered meanwhile fade out to them again as they fade back in.
@(test)
source__tests__retention__zooming_back_out_fades_to_the_parents_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_of(.Raster, "mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	start := start_time()
	frames.time = start
	frames_load(&frames, 0.0, 2.0)
	frames.time = time.tick_add(start, time.Second)
	frames_load(&frames, 0.0, 3.0)
	frames.time = time.tick_add(start, 2 * time.Second)
	frames_update(&frames, 0.0, 3.0)
	testing.expect(t, !tile_store_has_tile_fades(&frames.store), "faded in")

	frames.time = time.tick_add(start, 3 * time.Second)
	frames_load(&frames, 0.0, 2.0)
	for fading in fades(t, &frames) {
		id, fade := fading.id, fading.fade
		testing.expectf(t, fade.fade_in == (id.canonical.z == 2), "%v: %v", id, fade)
	}
}

// A portrait phone's view that zooms in from zoom 10.5 to 15.5 keeps the tiles it
// started from, so that it zooms back out without loading them again.
@(test)
source__tests__retention__a_portrait_zoom_cycle_retains_tiles_without_eviction :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {384, 763}, 0)
	defer frames_destroy(&frames)
	frames.latitude = 37.788
	frames.prefetch_zoom_delta = 4
	frames_load(&frames, -122.4075, 10.5)
	tiles := make([dynamic]Data_Tile_ID, context.temp_allocator)
	it := source_tiles_cover(frames_pyramid(&frames))
	for tile in source_tiles_cover_next(&it) {
		if tile.id.canonical.z == 10 {
			append(&tiles, tile.id)
		}
	}
	testing.expect(t, len(tiles) != 0)

	for step in 1 ..= 10 {
		frames_load(&frames, -122.4075, 10.5 + 0.5 * f64(step))
	}
	requests := sync.atomic_load_explicit(&frames.requests.requests, .Seq_Cst)
	frames_update(&frames, -122.4075, 10.5)
	for id in tiles {
		tile := source_tiles_tile(frames_pyramid(&frames), id)
		testing.expectf(t, tile != nil && tile_is_renderable(tile), "%v stays through the zoom", id)
	}
	testing.expect_value(t, sync.atomic_load_explicit(&frames.requests.requests, .Seq_Cst), requests)
}

// A narrow view that turns all the way around at a steep pitch keeps the tiles of
// each bearing, even as its pitch goes back to 60 degrees.
@(test)
source__tests__retention__a_portrait_pitched_orbit_retains_tiles_across_360_degrees :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("mercator", {384, 763}, 0)
	defer frames_destroy(&frames)
	frames.zoom_tolerance = 0.0
	limits := frames.test.transform.state.limits
	limits.max_pitch = 85.0
	limits_err := transform_set_limits(&frames.test.transform, limits)
	testing.expect(t, limits_err == nil)
	center, err := mln_style.lat_lng_make(37.788, -122.4075)
	testing.expect(t, err == nil)

	load_pose :: proc(t: ^testing.T, frames: ^Frames, center: mln_style.Lat_Lng, bearing, pitch: f64) {
		transform_jump_to(
			&frames.test.transform,
			&Camera_Options{center = center, zoom = 16.0, bearing = bearing, pitch = pitch},
		)
		unit: struct{}
		for _ in 0 ..< 100 {
			frames_update_rendering(frames, true)
			stub_file_source_respond_to_all(frames.file_source)
			for queue_run_once(&frames.test.run_loop, &unit) {}
			testing.expect(t, task_group_wait(&frames.test.thread_pool))
			for queue_run_once(&frames.test.run_loop, &unit) {}
			update(&frames.store)
			if source_tiles_is_loaded(frames_pyramid(frames)) {
				return
			}
		}
		testing.fail_now(t, "the pose didn't settle")
	}

	// From 60 degrees up to 77 and back down.
	orbit :: proc(t: ^testing.T, frames: ^Frames, center: mln_style.Lat_Lng) {
		for step in 0 ..< 16 {
			at := f64(step) / 16.0
			load_pose(t, frames, center, at * 360.0, 60.0 + 17.0 * math.sin(math.PI * at))
		}
	}
	orbit(t, &frames, center)
	// The same poses again load nothing.
	requests := sync.atomic_load_explicit(&frames.requests.requests, .Seq_Cst)
	orbit(t, &frames, center)
	testing.expect_value(t, sync.atomic_load_explicit(&frames.requests.requests, .Seq_Cst), requests)
}

// A raster tile that a parent covers fades out to it for as long as the parent
// fades in, and leaves with the fade.
@(test)
port__source__tests__retention__a_covered_tile_fades_out_as_its_parent_fades_in :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_of(.Raster, "mercator", {512, 512}, 0)
	defer frames_destroy(&frames)
	start := start_time()
	frames.time = start
	frames_load(&frames, 0.0, 2.0)
	frames.time = time.tick_add(start, time.Second)
	frames_load(&frames, 0.0, 3.0)
	frames.time = time.tick_add(start, 2 * time.Second)
	frames_update(&frames, 0.0, 3.0)
	children := 0
	it := source_tiles_rendered(frames_pyramid(&frames))
	for tile in source_tiles_rendered_next(&it) {
		testing.expect_value(t, tile.tile.id.canonical.z, 3)
		children += 1
	}
	testing.expect(t, children > 0)

	zoomed := time.tick_add(start, 3 * time.Second)
	for elapsed in ([2]time.Duration{0, 100 * time.Millisecond}) {
		frames.time = time.tick_add(zoomed, elapsed)
		frames_update(&frames, 0.0, 2.0)
		fading_out := 0
		for fading in fades(t, &frames) {
			id, fade := fading.id, fading.fade
			testing.expectf(t, fade.elapsed == elapsed, "%v: %v", id, fade.elapsed)
			if fade.fade_in {
				testing.expect_value(t, id.canonical.z, 2)
				continue
			}
			parent, ok := fade.parent.?
			testing.expectf(t, ok && data_tile_id_is_child_of(id, parent), "%v fades to %v", id, fade.parent)
			testing.expect_value(t, parent.canonical.z, 2)
			fading_out += 1
		}
		testing.expect_value(t, fading_out, children)
	}

	frames.time = time.tick_add(zoomed, 300 * time.Millisecond)
	frames_update(&frames, 0.0, 2.0)
	testing.expect(t, !tile_store_has_tile_fades(&frames.store), "faded")
	it = source_tiles_rendered(frames_pyramid(&frames))
	for tile in source_tiles_rendered_next(&it) {
		testing.expect_value(t, tile.tile.id.canonical.z, 2)
	}
}
