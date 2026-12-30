#+test
#+private file
package mln_builtins

import "core:slice"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Whether `clip` keeps a fragment at `at`, in tile units, by the arithmetic of the shaders'
// clips.
clip_accepts :: proc(clip: Tile_Clip, at: [2]f64) -> bool {
	EXTENT :: f64(mln_style.EXTENT)
	tile_at := [2]f64{(at.x - f64(clip.part[0])) * f64(clip.part[2]), (at.y - f64(clip.part[1])) * f64(clip.part[3])}
	if tile_at.x < 0.0 || tile_at.y < 0.0 || tile_at.x >= EXTENT || tile_at.y >= EXTENT {
		return false
	}
	cx := min(support.saturating_cast(u32, tile_at.x * (16.0 / EXTENT)), 15)
	cy := min(support.saturating_cast(u32, tile_at.y * (16.0 / EXTENT)), 15)
	w := cy >> 1
	word := clip.mask[1 if w & 4 != 0 else 0][w & 3]
	return word & (u32(1) << (((cy & 1) << 4) | cx)) != 0
}

mask_of :: proc(parts: []mln_style.Canonical_Tile_ID) -> mln_engine.Tile_Mask {
	return mln_engine.tile_mask_from_iter(parts)
}

// Whether a part of `mask` holds `at`.
covers :: proc(mask: ^mln_engine.Tile_Mask, at: [2]f64) -> bool {
	for part in mln_engine.tile_mask_parts(mask) {
		if tile_bounds_contains(tile_bounds_of(part), at) {
			return true
		}
	}
	return false
}

@(test)
layers__tile_coverage__tests__empty_and_whole_masks_produce_expected_clips :: proc(t: ^testing.T) {
	testkit.begin(t)
	empty := mln_engine.Tile_Mask(mln_engine.Tile_Mask_Empty{})
	testing.expect_value(t, len(tile_clips_of(&empty)), 0)
	whole := mln_engine.Tile_Mask(mln_engine.Tile_Mask_Whole{})
	testing.expect(t, slice.equal(tile_clips_of(&whole), []Tile_Clip{TILE_CLIP_WHOLE}))
}

@(test)
layers__tile_coverage__tests__mixed_depth_parts_up_to_z4_collapse_into_one_exact_bitmask_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	// What is left of a tile without its descendant 4/5/11.
	mask := mask_of(
	{
		// All but the quadrant 1/0/1.
		{z = 1, x = 0, y = 0},
		{z = 1, x = 1, y = 0},
		{z = 1, x = 1, y = 1},
		// Of that, all but 2/1/2.
		{z = 2, x = 0, y = 2},
		{z = 2, x = 0, y = 3},
		{z = 2, x = 1, y = 3},
		// Of that, all but 3/2/5.
		{z = 3, x = 3, y = 4},
		{z = 3, x = 2, y = 4},
		{z = 3, x = 3, y = 5},
		// Of that, all but 4/5/11.
		{z = 4, x = 4, y = 10},
		{z = 4, x = 5, y = 10},
		{z = 4, x = 4, y = 11},
	},
	)
	defer mln_engine.tile_mask_destroy(&mask)
	clips := tile_clips_of(&mask)
	testing.expect_value(t, len(clips), 1)
	testing.expect_value(t, clips[0].part, TILE_CLIP_WHOLE.part)
	for cy in 0 ..< 16 {
		for cx in 0 ..< 16 {
			center := [2]f64{f64(cx) + 0.5, f64(cy) + 0.5} * 512.0
			testing.expectf(t, clip_accepts(clips[0], center) == covers(&mask, center), "cell (%d, %d)", cx, cy)
		}
	}
}

@(test)
layers__tile_coverage__tests__deep_parts_beyond_z4_fall_back_alongside_coarse_bitmask :: proc(t: ^testing.T) {
	testkit.begin(t)
	mask := mask_of({{z = 1, x = 1, y = 0}, {z = 5, x = 3, y = 7}, {z = 6, x = 0, y = 0}})
	defer mln_engine.tile_mask_destroy(&mask)
	clips := tile_clips_of(&mask)
	testing.expect_value(t, len(clips), 3)
	// The centers of all the tiles six levels down.
	step := f64(mln_style.EXTENT) / 64.0
	for gy in 0 ..< 64 {
		for gx in 0 ..< 64 {
			center := [2]f64{f64(gx) + 0.5, f64(gy) + 0.5} * step
			accepted := false
			for clip in clips {
				accepted ||= clip_accepts(clip, center)
			}
			testing.expectf(t, accepted == covers(&mask, center), "cell (%d, %d) six levels down", gx, gy)
		}
	}
}

@(test)
layers__tile_coverage__tests__out_of_range_relative_parts_do_not_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	mask := mask_of({{z = 2, x = 99, y = 99}})
	defer mln_engine.tile_mask_destroy(&mask)
	testing.expect_value(t, len(tile_clips_of(&mask)), 0)
}
