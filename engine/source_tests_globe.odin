#+test
#+private file
package mln_engine

// On a globe, a source keeps its first zoom level loaded to stand in for the
// tiles of a far side the view turns to before they load.

import "core:fmt"
import "core:sync"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Halfway between the vertical perspective and Mercator. Free it with
// `view_projection_destroy`.
@(require_results)
half_blended :: proc() -> View_Projection {
	projection, err := view_projection_between(
		mln_style.map_projection_vertical_perspective(),
		mln_style.map_projection_mercator(),
		0.5,
	)
	fmt.assertf(err == nil, "the globe blends into Mercator")
	return projection
}

// How the rendered tiles of `frames`' source count: all of them, those at wrap
// 0, those at wrap 1, those of zoom `z`, and those held for a fade.
Rendered_Counts :: struct {
	all:    int,
	wrap_0: int,
	wrap_1: int,
	at_z:   int,
	held:   int,
}

@(require_results)
rendered_counts :: proc(frames: ^Frames, z: u8) -> (counts: Rendered_Counts) {
	it := source_tiles_rendered(frames_pyramid(frames))
	for rendered in source_tiles_rendered_next(&it) {
		counts.all += 1
		counts.wrap_0 += int(rendered.id.wrap == 0)
		counts.wrap_1 += int(rendered.id.wrap == 1)
		counts.at_z += int(rendered.id.canonical.z == z)
		counts.held += int(rendered.hold_for_fade)
	}
	return counts
}

// Whether the source renders no tile `canonical` in the world copy `wrap`.
@(require_results)
renders_none_at :: proc(frames: ^Frames, canonical: mln_style.Canonical_Tile_ID, wrap: i16) -> bool {
	it := source_tiles_rendered(frames_pyramid(frames))
	for rendered in source_tiles_rendered_next(&it) {
		if rendered.id.canonical == canonical && rendered.id.wrap == wrap {
			return false
		}
	}
	return true
}

expect_tiles_at :: proc(
	t: ^testing.T,
	frames: ^Frames,
	z: u8,
	expected: int,
	message := "the tiles of the level",
	loc := #caller_location,
) {
	tiles := frames_tiles_at(frames, z)
	defer delete(tiles, context.allocator)
	testing.expectf(t, len(tiles) == expected, "%s: %v, not %v tiles", message, tiles, expected, loc = loc)
}

expect_no_bare_tiles :: proc(t: ^testing.T, frames: ^Frames, loc := #caller_location) {
	bare := frames_bare_tiles(frames)
	defer delete(bare, context.allocator)
	testing.expectf(t, len(bare) == 0, "nothing stands in for %v", bare, loc = loc)
}

@(require_results)
requests_made :: proc(frames: ^Frames) -> int {
	return sync.atomic_load_explicit(&frames.requests.requests, .Seq_Cst)
}

// A globe turned to its far side before any tile there has loaded draws the
// source's first level in their place, for a first level of one tile or of
// four.
@(test)
source__tests__globe__globe_far_side_falls_back_to_the_first_level :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	Case :: struct {
		size:     mln_style.Size,
		min_zoom: u8,
		zoom:     f64,
	}
	cases := [?]Case{{{1920, 1080}, 0, 5.0}, {{512, 512}, 1, 3.0}}
	for c in cases {
		frames := frames_make("vertical-perspective", c.size, c.min_zoom)
		defer frames_destroy(&frames)
		frames.prefetch_zoom_delta = 4
		frames_load(&frames, 60.0, c.zoom)
		expect_tiles_at(t, &frames, c.min_zoom, 1 << uint(2 * c.min_zoom), "the whole first level is loaded")
		{
			it := source_tiles_rendered(frames_pyramid(&frames))
			for rendered in source_tiles_rendered_next(&it) {
				testing.expectf(
					t,
					rendered.id.canonical.z > c.min_zoom,
					"the loaded view draws none of level %v",
					c.min_zoom,
				)
			}
		}

		frames_update(&frames, 240.0, c.zoom)
		loading := 0
		cover := source_tiles_cover(frames_pyramid(&frames))
		for tile in source_tiles_cover_next(&cover) {
			loading += int(!tile_is_renderable(tile))
		}
		testing.expect(t, loading > 0, "the far side has tiles to load")
		expect_no_bare_tiles(t, &frames)
		testing.expect(t, rendered_counts(&frames, c.min_zoom).at_z > 0)
	}
}

// On the full globe every rendered tile lives at wrap 0, so the zoom-0 tile
// stands in for unloaded tiles past the antimeridian directly, and is drawn
// once.
@(test)
source__tests__globe__globe_fallback_crosses_the_antimeridian :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("vertical-perspective", {512, 512}, 0)
	defer frames_destroy(&frames)
	frames_load(&frames, 90.0, 2.0)
	loaded := rendered_counts(&frames, 2)
	testing.expect(t, loaded.at_z == loaded.all && loaded.wrap_0 == loaded.all)

	frames_update(&frames, 150.0, 2.0)
	turned := rendered_counts(&frames, 0)
	testing.expect_value(t, turned.wrap_0, turned.all)
	expect_no_bare_tiles(t, &frames)
	testing.expect_value(t, turned.at_z, 1)
}

// Leaving and re-entering the full globe across a Mercator blend reuses
// canonical tiles across wrap changes without reloading them.
@(test)
source__tests__globe__globe_blend_reuses_loaded_tiles_across_wrap_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("vertical-perspective", {512, 512}, 0)
	defer frames_destroy(&frames)
	frames_load(&frames, 179.0, 2.0)
	loaded := rendered_counts(&frames, 0)
	testing.expect_value(t, loaded.wrap_0, loaded.all)
	before := requests_made(&frames)

	transform_set_projection(&frames.test.transform, half_blended())
	frames_update(&frames, 179.0, 2.0)
	testing.expect(t, rendered_counts(&frames, 0).wrap_1 > 0)
	testing.expect_value(t, requests_made(&frames), before)

	transform_set_projection(&frames.test.transform, view_projection_vertical_perspective())
	frames_update(&frames, 179.0, 2.0)
	back := rendered_counts(&frames, 0)
	testing.expect_value(t, back.wrap_0, back.all)
	testing.expect_value(t, requests_made(&frames), before)
}

// In continuous mode with placing layers, moving a globe tile to another wrap
// during globe-to-Mercator blending relocates it directly instead of holding
// the departed wrap for fade-out alongside the new wrap.
@(test)
source__tests__globe__globe_blend_relocates_wraps_without_holding_old_wrap_for_fade :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("vertical-perspective", {512, 512}, 0)
	defer frames_destroy(&frames)
	layers_destroy(&frames.layers)
	frames.layers = symbol_layers()
	frames_load(&frames, 179.0, 2.0)
	loaded := rendered_counts(&frames, 0)
	testing.expect(t, loaded.wrap_0 == loaded.all && loaded.held == 0)

	transform_set_projection(&frames.test.transform, half_blended())
	frames_update(&frames, 179.0, 2.0)
	moved_to_wrap_1 := make([dynamic]mln_style.Canonical_Tile_ID)
	defer delete(moved_to_wrap_1)
	it := source_tiles_rendered(frames_pyramid(&frames))
	for rendered in source_tiles_rendered_next(&it) {
		if rendered.id.wrap == 1 && !rendered.hold_for_fade {
			append(&moved_to_wrap_1, rendered.id.canonical)
		}
	}
	testing.expect(t, len(moved_to_wrap_1) > 0, "expected tiles east of the antimeridian to move to wrap 1")
	for canonical in moved_to_wrap_1 {
		testing.expectf(
			t,
			renders_none_at(&frames, canonical, 0),
			"relocated tile %v must not leave a held wrap-0 entry alongside wrap 1",
			canonical,
		)
	}

	// Transitioning back to the full globe moves those tiles back to wrap 0
	// without leaving held wrap-1 entries.
	transform_set_projection(&frames.test.transform, view_projection_vertical_perspective())
	frames_update(&frames, 179.0, 2.0)
	for canonical in moved_to_wrap_1 {
		testing.expectf(
			t,
			renders_none_at(&frames, canonical, 1),
			"relocated tile %v must not leave a held wrap-1 entry alongside wrap 0",
			canonical,
		)
	}
	back := rendered_counts(&frames, 0)
	testing.expect_value(t, back.wrap_0, back.all)

	// Genuinely departing tiles (panning away on the globe) are still held for fade.
	frames_update(&frames, 0.0, 3.0)
	testing.expect(
		t,
		tile_store_has_fading_tiles(&frames.store),
		"departing globe tiles should still be held for fade",
	)
}

// While the globe blends into Mercator, unloaded tiles past the antimeridian
// fall back to the loaded canonical zoom-0 tile rendered at their wrap (1),
// not wrap 0.
@(test)
source__tests__globe__globe_fallback_places_ancestor_at_targets_wrap_while_blending_into_mercator :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("vertical-perspective", {512, 512}, 0)
	defer frames_destroy(&frames)
	transform_set_projection(&frames.test.transform, half_blended())
	frames_load(&frames, 90.0, 2.0)
	expect_tiles_at(t, &frames, 0, 1)

	frames_update(&frames, 150.0, 2.0)
	expect_no_bare_tiles(t, &frames)
	fallback_wraps := make([dynamic]i16)
	defer delete(fallback_wraps)
	it := source_tiles_rendered(frames_pyramid(&frames))
	for rendered in source_tiles_rendered_next(&it) {
		if rendered.id.canonical.z == 0 {
			append(&fallback_wraps, rendered.id.wrap)
		}
	}
	testing.expectf(t, len(fallback_wraps) == 1 && fallback_wraps[0] == 1, "%v, not [1]", fallback_wraps)
}

// The first level costs a source that starts at zoom 1 the tiles of it that
// the view doesn't show, and a Mercator map nothing.
@(test)
source__tests__globe__globe_first_level_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	globe := frames_make("vertical-perspective", {512, 512}, 1)
	defer frames_destroy(&globe)
	frames_load(&globe, 60.0, 3.0)
	mercator := frames_make("mercator", {512, 512}, 1)
	defer frames_destroy(&mercator)
	frames_load(&mercator, 60.0, 3.0)
	expect_tiles_at(t, &mercator, 1, 0)
	expect_tiles_at(t, &globe, 1, 4)
	cover := 0
	it := source_tiles_cover(frames_pyramid(&globe))
	for _ in source_tiles_cover_next(&it) {
		cover += 1
	}
	view := cover - 4
	testing.expect_value(t, requests_made(&globe), view + 4)
}

// The first level goes once the planet's radius passes twice the
// viewport's side, and on a flat map, and comes back as the globe shrinks
// again.
@(test)
source__tests__globe__globe_first_level_is_released :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("vertical-perspective", {512, 512}, 1)
	defer frames_destroy(&frames)
	frames_load(&frames, 60.0, 3.0)
	expect_tiles_at(t, &frames, 1, 4)

	// The planet's radius passes twice the viewport's side between these.
	frames_update(&frames, 60.0, 3.6)
	expect_tiles_at(t, &frames, 1, 4)
	frames_update(&frames, 60.0, 3.7)
	expect_tiles_at(t, &frames, 1, 0)

	frames_update(&frames, 60.0, 3.0)
	expect_tiles_at(t, &frames, 1, 4)
	transform_set_projection(&frames.test.transform, view_projection_mercator())
	frames_update(&frames, 60.0, 3.0)
	expect_tiles_at(t, &frames, 1, 0)
}

// The globe is larger away from the equator at the same zoom, so the first
// level is let go of at a lower zoom there.
@(test)
source__tests__globe__globe_first_level_is_released_sooner_away_from_the_equator :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	frames := frames_make("vertical-perspective", {512, 512}, 1)
	defer frames_destroy(&frames)
	frames.latitude = 60.0
	frames_load(&frames, 60.0, 2.6)
	expect_tiles_at(t, &frames, 1, 4)

	// At 60 degrees the planet is twice its size at the equator: its radius
	// passes twice the viewport's side a zoom lower.
	frames_update(&frames, 60.0, 2.7)
	expect_tiles_at(t, &frames, 1, 0)
}

// A first level of sixteen tiles is not kept, nor one that the search for a
// loaded parent would not reach.
@(test)
source__tests__globe__globe_first_level_is_not_kept_where_it_is_large_or_out_of_reach :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	large := frames_make("vertical-perspective", {512, 512}, 2)
	defer frames_destroy(&large)
	frames_load(&large, 60.0, 3.0)
	expect_tiles_at(t, &large, 2, 0)

	out_of_reach := frames_make("vertical-perspective", {512, 512}, 1)
	defer frames_destroy(&out_of_reach)
	frames_set_max_overscale_factor(&out_of_reach, 1)
	frames_load(&out_of_reach, 60.0, 3.0)
	expect_tiles_at(t, &out_of_reach, 1, 0)
	frames_set_max_overscale_factor(&out_of_reach, 2)
	frames_load(&out_of_reach, 60.0, 3.0)
	expect_tiles_at(t, &out_of_reach, 1, 4)
}
