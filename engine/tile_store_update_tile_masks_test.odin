#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

c_ :: mln_style.canonical_tile_id_make

u :: unwrapped_tile_id_make

// A tile, and the parts of its mask.
Validate_Expected :: struct {
	id:    Unwrapped_Tile_ID,
	parts: []mln_style.Canonical_Tile_ID,
}

// Checks the masks of the tiles of `expected`, all used by rendered
// layers.
validate :: proc(t: ^testing.T, expected: []Validate_Expected, loc := #caller_location) {
	entries := slice.clone(expected, context.temp_allocator)
	slice.sort_by_cmp(entries, proc(a, b: Validate_Expected) -> slice.Ordering {
		return unwrapped_tile_id_cmp(a.id, b.id)
	})
	renderables := make([]Cover_Scratch_Mask_Renderable, len(entries), context.temp_allocator)
	occluders := make([]Unwrapped_Tile_ID, len(entries), context.temp_allocator)
	for entry, i in entries {
		renderables[i] = {entry.id, true}
		occluders[i] = entry.id
	}
	masks := make([dynamic]Tile_Mask)
	defer masks_destroy(&masks)
	update_tile_masks(renderables, occluders, &masks)
	for i in 0 ..< min(len(entries), len(masks)) {
		id, mask := entries[i].id, entries[i].parts
		expected_mask := tile_mask_from_iter(mask)
		defer tile_mask_destroy(&expected_mask)
		testing.expectf(
			t,
			tile_mask_equal(&expected_mask, &masks[i]),
			"mask of %v: expected %v, got %v",
			id,
			expected_mask,
			masks[i],
			loc = loc,
		)
	}
}

masks_destroy :: proc(masks: ^[dynamic]Tile_Mask) {
	support.destroy_all(masks[:], tile_mask_destroy)
	delete(masks^)
	masks^ = nil
}

@(test)
tile_store__update_tile_masks__tests__a_tile_without_children_draws_whole :: proc(t: ^testing.T) {
	testkit.begin(t)
	validate(t, {{u(0, 0, 0), {c_(0, 0, 0)}}})
	validate(t, {{u(4, 3, 8), {c_(0, 0, 0)}}})
	validate(t, {{u(1, 0, 0), {c_(0, 0, 0)}}, {u(1, 1, 1), {c_(0, 0, 0)}}})
	validate(t, {{u(1, 0, 0), {c_(0, 0, 0)}}, {u(2, 2, 3), {c_(0, 0, 0)}}})
}

@(test)
tile_store__update_tile_masks__tests__a_tile_covered_by_its_children_draws_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	validate(
		t,
		{
			// Mask is empty (== not rendered!) because we have four covering
			// children.
			{u(0, 0, 0), {}},
			// All four covering children
			{u(1, 0, 0), {c_(0, 0, 0)}},
			{u(1, 0, 1), {c_(0, 0, 0)}},
			{u(1, 1, 0), {c_(0, 0, 0)}},
			{u(1, 1, 1), {c_(0, 0, 0)}},
		},
	)
}

@(test)
tile_store__update_tile_masks__tests__a_tile_draws_the_parts_its_children_leave_uncovered :: proc(t: ^testing.T) {
	testkit.begin(t)
	validate(
		t,
		{
			// Only render the three children that aren't covering the other
			// tile.
			{u(0, 0, 0), {c_(1, 0, 1), c_(1, 1, 0), c_(1, 1, 1)}},
			{u(1, 0, 0), {c_(0, 0, 0)}},
		},
	)
}

@(test)
tile_store__update_tile_masks__tests__descendants_at_several_zooms_carve_up_their_ancestors :: proc(t: ^testing.T) {
	testkit.begin(t)
	validate(
		t,
		{
			{u(0, 0, 0), {c_(1, 0, 1), c_(1, 1, 0), c_(2, 2, 3), c_(2, 3, 2), c_(3, 6, 7), c_(3, 7, 6)}},
			{Unwrapped_Tile_ID{0, c_(1, 0, 0)}, {c_(0, 0, 0)}},
			{Unwrapped_Tile_ID{0, c_(2, 2, 2)}, {c_(0, 0, 0)}},
			{Unwrapped_Tile_ID{0, c_(3, 7, 7)}, {c_(0, 0, 0)}},
			{Unwrapped_Tile_ID{0, c_(3, 6, 6)}, {c_(0, 0, 0)}},
		},
	)

	validate(
		t,
		{
			{
				u(0, 0, 0),
				{
					c_(1, 0, 1),
					c_(1, 1, 0),
					c_(1, 1, 1),
					c_(2, 0, 0),
					c_(2, 0, 1),
					c_(2, 1, 0),
					c_(3, 2, 3),
					c_(3, 3, 2),
					c_(3, 3, 3),
					c_(4, 4, 5),
					c_(4, 5, 4),
					c_(4, 5, 5),
				},
			},
			{u(4, 4, 4), {c_(0, 0, 0)}},
		},
	)

	validate(
		t,
		{
			{u(12, 1028, 1456), {c_(1, 1, 1), c_(2, 3, 0), c_(2, 3, 1)}},
			{u(13, 2056, 2912), {c_(1, 0, 1), c_(1, 1, 0), c_(1, 1, 1)}},
			{u(13, 2056, 2913), {c_(1, 0, 0), c_(1, 1, 0), c_(1, 1, 1)}},
			{u(14, 4112, 5824), {c_(0, 0, 0)}},
			{u(14, 4112, 5827), {c_(0, 0, 0)}},
			{u(14, 4114, 5824), {c_(0, 0, 0)}},
			{u(14, 4114, 5825), {c_(0, 0, 0)}},
		},
	)
}

@(test)
tile_store__update_tile_masks__tests__empty_and_uncovered_occluders_carve_ancestors_without_needing_masks :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	renderables := []Cover_Scratch_Mask_Renderable{{u(0, 0, 0), true}, {u(1, 0, 0), false}}
	occluders := []Unwrapped_Tile_ID{u(0, 0, 0), u(1, 0, 0), u(1, 1, 1)}
	masks := make([dynamic]Tile_Mask)
	defer masks_destroy(&masks)
	update_tile_masks(renderables, occluders, &masks)
	expected := [2]Tile_Mask{tile_mask_from_iter({c_(1, 0, 1), c_(1, 1, 0)}), Tile_Mask_Whole{}}
	defer tile_mask_destroy(&expected[0])
	if !testing.expect_value(t, len(masks), len(expected)) {
		return
	}
	for &mask, i in expected {
		testing.expectf(t, tile_mask_equal(&mask, &masks[i]), "mask %d: expected %v, got %v", i, mask, masks[i])
	}
}

// A TileJSON can give a source zooms past 32.
@(test)
port__tile_store__update_tile_masks__masks_tiles_past_zoom_32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	coarse := Unwrapped_Tile_ID{0, {z = 33, x = 1, y = 1}}
	fine := Unwrapped_Tile_ID{0, {z = 35, x = 5, y = 6}}
	validate(
		t,
		{
			{coarse, {c_(1, 0, 0), c_(1, 1, 0), c_(1, 1, 1), c_(2, 0, 2), c_(2, 0, 3), c_(2, 1, 3)}},
			{fine, {c_(0, 0, 0)}},
		},
	)
}

// Masks replace those of the last frame, and a tile that needs none draws whole
// though its children draw too.
@(test)
port__tile_store__update_tile_masks__masks_replace_those_there_were :: proc(t: ^testing.T) {
	testkit.begin(t)
	masks := make([dynamic]Tile_Mask)
	defer masks_destroy(&masks)
	occluders := []Unwrapped_Tile_ID{u(0, 0, 0), u(1, 0, 0), u(2, 0, 0)}
	update_tile_masks({{u(0, 0, 0), true}, {u(1, 0, 0), true}, {u(2, 0, 0), true}}, occluders, &masks)
	testing.expect_value(t, len(masks), 3)
	testing.expect_value(t, len(tile_mask_parts(&masks[0])), 3)
	testing.expect_value(t, len(tile_mask_parts(&masks[1])), 3)

	update_tile_masks({{u(0, 0, 0), true}, {u(1, 0, 0), false}}, occluders, &masks)
	if !testing.expect_value(t, len(masks), 2) {
		return
	}
	testing.expect_value(t, len(tile_mask_parts(&masks[0])), 3)
	testing.expect(t, tile_mask_is_whole(&masks[1]))

	update_tile_masks({{u(1, 0, 0), true}}, {u(1, 0, 0), u(1, 1, 1)}, &masks)
	testing.expect(t, len(masks) == 1 && tile_mask_is_whole(&masks[0]))
}
