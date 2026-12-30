#+test
#+private file
package mln_engine

import "core:math"
import "core:slice"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support/testkit"

tile :: proc(wrap: i16, z: u8, x, y: u32) -> Unwrapped_Tile_ID {
	return {wrap, mln_style.canonical_tile_id_make(z, x, y)}
}

// A box overlaps the tiles it covers part of, in its tile's world copy: the
// neighbors it reaches into, but not those it only touches, and coarser tiles
// that hold part of it and finer tiles it covers part of.
@(test)
render__tile__tests__a_box_overlaps_the_tiles_it_covers_part_of :: proc(t: ^testing.T) {
	testkit.begin(t)
	EXTENT :: mln_style.EXTENT
	inside := [4]i32{1000, 1000, 7000, 7000}
	// From the tile's west half to a quarter into its eastern neighbor.
	east := [4]i32{EXTENT / 2, 0, EXTENT + EXTENT / 4, EXTENT}
	// West of its tile, in the next world copy's westernmost tile.
	west := [4]i32{-EXTENT / 4, 0, EXTENT / 4, EXTENT}
	// The tile's north-east quarter, and a sliver past its east edge.
	sliver := [4]i32{EXTENT / 2, 0, EXTENT + 8, EXTENT / 2}
	Case :: struct {
		tile:     Unwrapped_Tile_ID,
		bounds:   [4]i32,
		other:    Unwrapped_Tile_ID,
		expected: bool,
	}
	cases := [?]Case {
		// Each world copy of a box overlaps the tiles of its own.
		{tile(0, 3, 5, 2), inside, tile(0, 3, 5, 2), true},
		{tile(0, 3, 5, 2), inside, tile(-1, 3, 5, 2), false},
		{tile(-1, 3, 5, 2), inside, tile(-1, 3, 5, 2), true},
		{tile(-1, 3, 5, 2), inside, tile(0, 3, 5, 2), false},
		{tile(0, 3, 5, 2), east, tile(0, 3, 6, 2), true},
		{tile(0, 3, 5, 2), east, tile(0, 3, 4, 2), false},
		{tile(0, 3, 5, 2), east, tile(0, 3, 5, 3), false},
		{tile(0, 3, 5, 2), east, tile(0, 3, 5, 1), false},
		{tile(1, 3, 0, 2), west, tile(0, 3, 7, 2), true},
		{tile(1, 3, 0, 2), west, tile(1, 3, 0, 2), true},
		{tile(1, 3, 0, 2), west, tile(1, 3, 7, 2), false},
		// The parent and the world hold the sliver's box, and so does
		// the parent's eastern neighbor, which the sliver reaches.
		{tile(0, 3, 5, 2), sliver, tile(0, 2, 2, 1), true},
		{tile(0, 3, 5, 2), sliver, tile(0, 0, 0, 0), true},
		{tile(0, 3, 5, 2), sliver, tile(0, 2, 3, 1), true},
		{tile(0, 3, 5, 2), sliver, tile(0, 2, 2, 0), false},
		// Of the tile's children only the north-east one, and of the
		// eastern neighbor's only the north-west one.
		{tile(0, 3, 5, 2), sliver, tile(0, 4, 11, 4), true},
		{tile(0, 3, 5, 2), sliver, tile(0, 4, 10, 4), false},
		{tile(0, 3, 5, 2), sliver, tile(0, 4, 11, 5), false},
		{tile(0, 3, 5, 2), sliver, tile(0, 4, 12, 4), true},
		{tile(0, 3, 5, 2), sliver, tile(0, 4, 12, 5), false},
		// At zoom 10, the sliver is the first of eight columns of the
		// eastern neighbor's tiles.
		{tile(0, 3, 5, 2), sliver, tile(0, 10, 6 * 128, 2 * 128), true},
		{tile(0, 3, 5, 2), sliver, tile(0, 10, 6 * 128 + 1, 2 * 128), false},
		// 32 zooms apart, a box at a corner of the tile holds the
		// deepest tile there, and one far east of the tile doesn't.
		{tile(0, 0, 0, 0), {0, 0, 1, 1}, tile(0, 32, 0, 0), true},
		{tile(1, 0, 0, 0), {max(i32) - 10, 0, max(i32), 10}, tile(0, 32, 0, 0), false},
		// 30 zooms apart, the farthest world copies and the widest box
		// still compare exactly.
		{
			tile(max(i16), 0, 0, 0),
			{min(i32), min(i32), max(i32), max(i32)},
			tile(max(i16), 30, (1 << 30) - 1, 0),
			true,
		},
		{tile(min(i16), 0, 0, 0), {0, 0, 1, 1}, tile(max(i16), 30, 0, 0), false},
	}
	for c in cases {
		testing.expectf(
			t,
			c.expected == overlaps(c.tile, c.bounds, c.other),
			"expected %v: %v of %v over %v",
			c.expected,
			c.bounds,
			c.tile,
			c.other,
		)
	}
}

// 32 zooms apart, the widest box reaches past what an `i64` holds.
@(test)
port__render__tile__the_widest_box_overlaps_32_zooms_down :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, overlaps(tile(1, 0, 0, 0), {0, 0, max(i32), max(i32)}, tile(1, 32, 0, 0)))
}

@(test)
port__render__tile__a_render_tile_keeps_its_ids_and_mask :: proc(t: ^testing.T) {
	testkit.begin(t)
	id := tile(2, 3, 5, 6)
	stored := Tile {
		id = data_tile_id_make(5, id.canonical),
	}
	of_tile := render_tile_make(id, &stored, 4, false)
	testing.expect_value(t, of_tile.slot, 4)
	testing.expect_value(t, render_tile_data_id(&of_tile), stored.id)
	testing.expect(t, !of_tile.tile_hold_for_fade)
	render_tile := render_tile_of_tile_id(id, overscaled_tile_id_make(5, 2, id.canonical), true)
	defer render_tile_destroy(&render_tile)
	testing.expect_value(t, render_tile.id, id)
	testing.expect_value(t, render_tile_data_id(&render_tile), data_tile_id_make(5, id.canonical))
	testing.expect_value(t, render_tile_overscaled_tile_id(&render_tile), overscaled_tile_id_make(5, 2, id.canonical))
	testing.expect_value(t, render_tile.slot, nil)
	testing.expect(t, render_tile.tile_hold_for_fade)
	testing.expect_value(t, render_tile.matrix_[3, 3], 0)
	render_tile = render_tile_with_mask(render_tile, tile_mask_from_iter({{z = 1, x = 0, y = 1}}))
	parts := tile_mask_parts(&render_tile.mask)
	testing.expect(t, slice.equal(parts, []mln_style.Canonical_Tile_ID{{z = 1, x = 0, y = 1}}))
}

// Pixels become the tile's units, turned with the map for the viewport's
// anchor.
@(test)
port__render__tile__a_translation_turns_with_the_map_for_the_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	params := view_params_make()
	params.pose.bearing = math.PI / 2
	params.pose.scale = 8 // zoom 3
	view := view_make(params)
	defer view_destroy(&view)
	id := tile(0, 2, 0, 0)
	// A tile of zoom 2 is 1024 pixels wide at zoom 3.
	at :: proc(
		id: Unwrapped_Tile_ID,
		translation: [2]f32,
		anchor: mln_style.Translate_Anchor_Type,
		v: ^View,
	) -> [2]f32 {
		return render_tile_tile_unit_translation(id, translation, anchor, v)
	}
	testkit.expect_abs_diff_eq(t, at(id, {10, 5}, .Map, &view), [2]f32{80, 40}, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, at(id, {10, 5}, .Viewport, &view), [2]f32{-40, 80}, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, at(id, {10, 0}, .Map, &view), [2]f32{80, 0}, epsilon = 1e-4)
	testing.expect_value(t, at(id, {0, 0}, .Viewport, &view), [2]f32{0, 0})
}

@(test)
port__render__tile__a_fade_shows_its_part_of_the_duration :: proc(t: ^testing.T) {
	testkit.begin(t)
	shown :: proc(elapsed, duration: time.Duration, fade_in: bool) -> f32 {
		return tile_tile_fade_shown(
			Tile_Tile_Fade(Dem_Tiles){parent = nil, elapsed = elapsed, fade_in = fade_in},
			duration,
		)
	}
	testing.expect_value(t, shown(75 * time.Millisecond, 300 * time.Millisecond, true), 0.25)
	testing.expect_value(t, shown(75 * time.Millisecond, 300 * time.Millisecond, false), 0.75)
	testing.expect_value(t, shown(1500 * time.Millisecond, 3 * time.Second, true), 0.5)
	testing.expect_value(t, shown(2 * time.Second, 300 * time.Millisecond, true), 1)
	testing.expect_value(t, shown(2 * time.Second, 300 * time.Millisecond, false), 0)
	testing.expect_value(t, shown(0, 0, true), 1)
	testing.expect_value(t, shown(0, 0, false), 0)

	dem: Dem_Contents
	above := overscaled_tile_id_from_zxy(1, 1, 0)
	id, data, ok := tile_tile_fade_parent(
		Tile_Tile_Fade(Dem_Tiles){parent = Tile_Tile_Fade_Parent(Dem_Tiles){above, &dem}, elapsed = 0, fade_in = true},
	)
	testing.expect(t, ok && id == above && data == &dem)
	_, _, ok = tile_tile_fade_parent(Tile_Tile_Fade(Dem_Tiles){parent = nil, elapsed = 0, fade_in = true})
	testing.expect(t, !ok)
}

// What a layer sees of a frame's tile: its data, in the passes it was laid out
// for, under the id of the world copy it draws the tile in.
@(test)
port__render__tile__a_frame_tile_shows_its_data_in_its_passes :: proc(t: ^testing.T) {
	testkit.begin(t)
	id := tile(1, 3, 5, 6)
	render_tile := render_tile_of_tile_id(id, overscaled_tile_id_make(4, 1, id.canonical), false)
	Input :: Features(Test_Layout(mln_style.Circle), mln_style.Circle, int)
	layer := Evaluated_Layer(mln_style.Circle) {
		render_passes = {.Translucent},
	}
	frame_tile := Frame_Tile(Input) {
		tile = &render_tile,
		wrap = 1,
		data = Layer_Bucket(mln_style.Circle, int){bucket_index = 9, layer = &layer, passes = layer.render_passes},
	}
	testing.expect(t, frame_tile.tile == &render_tile)
	testing.expect(t, &frame_tile.tile.mask == &render_tile.mask)
	in_copy := frame_tile_in_copy(frame_tile, -2)
	testing.expect_value(t, frame_tile_id(in_copy), overscaled_tile_id_make(4, 1, id.canonical))
	testing.expect_value(t, frame_tile_draw_id(in_copy), overscaled_tile_id_make(4, -2, id.canonical))
	fade := Tile_Tile_Fade(Input) {
		parent  = nil,
		elapsed = 7,
		fade_in = true,
	}
	testing.expect_value(t, frame_tile.fade, nil)
	testing.expect_value(t, frame_tile_with_fade(frame_tile, fade).fade.?.elapsed, 7)

	data, ok := frame_tile.data.?
	testing.expect(t, ok && data.bucket_index == 9)
	data, ok = frame_tile_data_for_pass(frame_tile, .Translucent)
	testing.expect(t, ok && data.bucket_index == 9)
	_, ok = frame_tile_data_for_pass(frame_tile, .Opaque)
	testing.expect(t, !ok)
	data, ok = frame_tile_data_for_any_pass(frame_tile, PASSES_ALL)
	testing.expect(t, ok && data.bucket_index == 9)
	_, ok = frame_tile_data_for_any_pass(frame_tile, {.Opaque})
	testing.expect(t, !ok)
	frame_tile.data = nil
	_, ok = frame_tile_data_for_any_pass(frame_tile, PASSES_ALL)
	testing.expect(t, !ok)
}

// A layer finds what a tile holds for it, again where it found it.
@(test)
port__render__tile__a_frame_tile_is_found_again_at_its_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	id := tile(1, 3, 5, 6)
	render_tile := render_tile_of_tile_id(id, overscaled_tile_id_make(4, 1, id.canonical), false)
	contents := Contents(Dem_Contents{id = simple_identity_make(), generation = 3})
	dem, _ := &contents.(Dem_Contents)
	found, view := frame_tile_find(Dem_Tiles, &render_tile, Tile_Content(&contents), "layer")
	testing.expect(t, found.tile == &render_tile && found.wrap == 1)
	testing.expect(t, found.data == dem)
	testing.expect_value(t, view, View_Place(View_Place_Own{}))
	again := frame_tile_at(Dem_Tiles, &render_tile, Tile_Content(&contents), "layer", view)
	testing.expect(t, again.data == dem && again.wrap == 1)
	made_from, ok := frame_tile_made_from(again).?
	testing.expect(t, ok && made_from.id == dem.id && made_from.generations == {0, 3})
	testing.expect_value(t, tile_content_stamp(&contents, View_Place_Own{}, &render_tile.mask), made_from)
	testing.expect_value(t, tile_content_bounds(&contents), TILE_BOUNDS)

	contents = Contents_Empty{}
	found, view = frame_tile_find(Dem_Tiles, &render_tile, Tile_Content(&contents), "layer")
	testing.expect(t, found.data == nil && view == nil)
	testing.expect_value(t, frame_tile_made_from(found), nil)
	found, view = frame_tile_find(Dem_Tiles, &render_tile, nil, "layer")
	testing.expect(t, found.data == nil && view == nil && found.wrap == 1)

	image := Image_Tile {
		bounds = {1, 2, 3, 4},
	}
	testing.expect_value(t, tile_content_bounds(&image), [4]i32{1, 2, 3, 4})
	testing.expect_value(t, tile_content_stamp(&image, 0, &render_tile.mask), nil)
}

// The geometry that draws share (crates/core/engine/src/render/static_data.rs,
// which has no tests).
@(test)
port__render__static_data__quads_fill_the_16_bit_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	vertices := render_static_data_tile_vertices()
	defer delete(vertices, context.allocator)
	testing.expect(t, slice.equal(vertices, [][2]i16{{0, 0}, {8192, 0}, {0, 8192}, {8192, 8192}}))
	triangles := render_static_data_quad_triangle_indices()
	defer delete(triangles)
	testing.expect(t, slice.equal(triangles[:], []u16{0, 1, 2, 1, 2, 3}))
	quads := render_static_data_quads_indices()
	defer delete(quads)
	testing.expect_value(t, len(quads), 6 * 16383)
	testing.expect(t, slice.equal(quads[:12], []u16{0, 2, 1, 1, 2, 3, 4, 6, 5, 5, 6, 7}))
	testing.expect(t, slice.equal(quads[len(quads) - 6:], []u16{65528, 65530, 65529, 65529, 65530, 65531}))
}
