#+test
#+private file
package mln_third_party_vello_common

import "core:testing"

import "mln:support/testkit"

VIEW_DIM :: 100

// A tile, but for the bits that nothing reads.
Expected_Tile :: struct {
	x, y:     u16,
	line_idx: u32,
	winding:  bool,
}

// Checks the tiles that `lines` touch in a viewport of `width` by `height` pixels,
// in the order that they are made in.
expect_tiles_in :: proc(
	t: ^testing.T,
	tiles: ^Tiles,
	lines: []Line,
	width, height: u16,
	expected: []Expected_Tile,
	loc := #caller_location,
) {
	tiles_make_analytic_aa(tiles, lines, width, height)
	testing.expect_value(t, len(tiles.tiles), len(expected), loc)
	for tile, i in tiles.tiles[:min(len(tiles.tiles), len(expected))] {
		got := Expected_Tile{tile.x, tile.y, tile.line_idx, tile.winding}
		testing.expect_value(t, got, expected[i], loc)
	}
}

expect_tiles :: proc(t: ^testing.T, lines: []Line, expected: []Expected_Tile, loc := #caller_location) {
	tiles := tiles_make(VIEW_DIM, VIEW_DIM)
	defer tiles_destroy(&tiles)
	expect_tiles_in(t, &tiles, lines, VIEW_DIM, VIEW_DIM, expected, loc)
}

@(test)
port__tile__tests__cull_sloped_outside_lines :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{
			{{1.0, -7.0}, {3.0, -1.0}},
			{{1.0, -11.0}, {3.0, -1.0}},
			{{101.0, 50.0}, {103.0, 70.0}},
			{{1.0, 101.0}, {3.0, 107.0}},
			{{1.0, 101.0}, {3.0, 113.0}},
		},
		{},
	)
}

@(test)
port__tile__tests__sloped_line_crossing_top :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{
			{{-2.0, -3.0}, {2.0, 1.0}},
			{{6.0, -1.0}, {5.0, 2.0}},
			{{9.0, -10.0}, {10.0, 3.0}},
			{{2.0, 1.0}, {-2.0, -3.0}},
		},
		{{0, 0, 0, true}, {1, 0, 1, true}, {2, 0, 2, true}, {0, 0, 3, true}},
	)
}

@(test)
port__tile__tests__sloped_line_crossing_bot :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{5.0, 103.0}, {6.0, 98.0}}, {{10.0, 101.0}, {9.0, 99.0}}, {{2.0, 98.0}, {3.0, 103.0}}},
		{{1, 24, 0, false}, {2, 24, 1, false}, {0, 24, 2, false}},
	)
}

@(test)
port__tile__tests__sloped_line_crossing_top_multi_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{1.0, -5.0}, {6.0, 7.0}}, {{2.5, -10.0}, {3.5, 6.0}}},
		{{0, 0, 0, true}, {1, 0, 0, false}, {1, 1, 0, true}, {0, 0, 1, true}, {0, 1, 1, true}},
	)
}

@(test)
port__tile__tests__sloped_line_crossing_bot_multi_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{12.0, 110.0}, {2.0, 94.0}}, {{1.5, 105.0}, {3.5, 94.0}}},
		{{0, 23, 0, false}, {0, 24, 0, true}, {1, 24, 0, false}, {0, 23, 1, false}, {0, 24, 1, true}},
	)
}

@(test)
port__tile__tests__sloped_line_crossing_right :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{97.0, 1.0}, {101.0, 2.0}}, {{93.0, 1.0}, {105.0, 2.0}}},
		{{24, 0, 0, false}, {23, 0, 1, false}, {24, 0, 1, false}},
	)
}

@(test)
port__tile__tests__sloped_line_crossing_left :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{-5.0, 1.0}, {1.0, 2.0}}, {{-5.0, 1.0}, {5.0, 2.0}}, {{-5.0, 1.0}, {13.0, 9.0}}},
		{
			{0, 0, 0, false},
			{0, 0, 1, false},
			{1, 0, 1, false},
			{0, 0, 2, false},
			{0, 1, 2, true},
			{1, 1, 2, false},
			{2, 1, 2, false},
			{2, 2, 2, true},
			{3, 2, 2, false},
		},
	)
}

@(test)
port__tile__tests__horizontal_line_above_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{10.0, -5.0}, {90.0, -5.0}}}, {})
}

@(test)
port__tile__tests__horizontal_line_below_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{10.0, 105.0}, {90.0, 105.0}}}, {})
}

@(test)
port__tile__tests__horizontal_line_crossing_left_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{-10.0, 10.0}, {10.0, 10.0}}}, {{0, 2, 0, false}, {1, 2, 0, false}, {2, 2, 0, false}})
}

@(test)
port__tile__tests__horizontal_line_crossing_right_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{95.0, 10.0}, {105.0, 10.0}}}, {{23, 2, 0, false}, {24, 2, 0, false}})
}

@(test)
port__tile__tests__vertical_lines_outside_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, -5.0}, {1.0, -1.0}}, {{1.0, 101.0}, {1.0, 105.0}}}, {})
}

@(test)
port__tile__tests__vertical_line_crossing_top_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{1.0, -7.0}, {1.0, 3.0}}, {{1.0, -7.0}, {1.0, 7.0}}, {{1.0, -7.0}, {1.0, 8.0}}},
		{{0, 0, 0, true}, {0, 0, 1, true}, {0, 1, 1, true}, {0, 0, 2, true}, {0, 1, 2, true}},
	)
}

@(test)
port__tile__tests__vertical_line_crossing_bot_viewport :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{1.0, 99.0}, {1.0, 105.0}}, {{1.0, 95.0}, {1.0, 105.0}}},
		{{0, 24, 0, false}, {0, 23, 1, false}, {0, 24, 1, true}},
	)
}

@(test)
port__tile__tests__clip_top_left_corner :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{-1.0, 2.0}, {2.0, -1.0}}}, {{0, 0, 0, true}})
}

@(test)
port__tile__tests__clip_bottom_right_corner :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{101.0, 98.0}, {98.0, 101.0}}}, {{24, 24, 0, false}})
}

@(test)
port__tile__tests__horizontal_line_left_to_right_three_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.5, 1.0}, {8.5, 1.0}}}, {{0, 0, 0, false}, {1, 0, 0, false}, {2, 0, 0, false}})
}

@(test)
port__tile__tests__horizontal_line_right_to_left_three_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{8.5, 1.0}, {1.5, 1.0}}}, {{0, 0, 0, false}, {1, 0, 0, false}, {2, 0, 0, false}})
}

@(test)
port__tile__tests__horizontal_line_multi_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{1.5, 1.0}, {12.5, 1.0}}},
		{{0, 0, 0, false}, {1, 0, 0, false}, {2, 0, 0, false}, {3, 0, 0, false}},
	)
}

@(test)
port__tile__tests__vertical_line_down_three_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 1.5}, {1.0, 8.5}}}, {{0, 0, 0, false}, {0, 1, 0, true}, {0, 2, 0, true}})
}

@(test)
port__tile__tests__vertical_line_down_multi_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 1.0}, {1.0, 13.0}}}, {{0, 0, 0, false}, {0, 1, 0, true}, {0, 2, 0, true}, {0, 3, 0, true}})
}

@(test)
port__tile__tests__vertical_line_up_three_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 13.0}, {1.0, 1.0}}}, {{0, 0, 0, false}, {0, 1, 0, true}, {0, 2, 0, true}, {0, 3, 0, true}})
}

@(test)
port__tile__tests__vertical_line_up_multi_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 8.5}, {1.0, 1.5}}}, {{0, 0, 0, false}, {0, 1, 0, true}, {0, 2, 0, true}})
}

@(test)
port__tile__tests__vertical_line_touching_bot :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 1.0}, {1.0, 8.0}}}, {{0, 0, 0, false}, {0, 1, 0, true}})
}

@(test)
port__tile__tests__vertical_line_touching_top :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 0.0}, {1.0, 7.0}}}, {{0, 0, 0, true}, {0, 1, 0, true}})
}

@(test)
port__tile__tests__top_left_to_bottom_right :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{1.0, 1.0}, {11.0, 9.0}}},
		{{0, 0, 0, false}, {1, 0, 0, false}, {1, 1, 0, true}, {2, 1, 0, false}, {2, 2, 0, true}},
	)
}

@(test)
port__tile__tests__bottom_right_to_top_left :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{11.0, 9.0}, {1.0, 1.0}}},
		{{0, 0, 0, false}, {1, 0, 0, false}, {1, 1, 0, true}, {2, 1, 0, false}, {2, 2, 0, true}},
	)
}

@(test)
port__tile__tests__bottom_left_to_top_right :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{2.0, 11.0}, {14.0, 6.0}}},
		{{2, 1, 0, false}, {3, 1, 0, false}, {0, 2, 0, false}, {1, 2, 0, false}, {2, 2, 0, true}},
	)
}

@(test)
port__tile__tests__top_right_to_bottom_left :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(
		t,
		{{{14.0, 6.0}, {2.0, 11.0}}},
		{{2, 1, 0, false}, {3, 1, 0, false}, {0, 2, 0, false}, {1, 2, 0, false}, {2, 2, 0, true}},
	)
}

@(test)
port__tile__tests__two_lines_in_single_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 3.0}, {3.0, 3.0}}, {{3.0, 3.0}, {0.0, 1.0}}}, {{0, 0, 0, false}, {0, 0, 1, false}})
}

@(test)
port__tile__tests__diagonal_cross_corner :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{3.0, 5.0}, {5.0, 3.0}}}, {{1, 0, 0, false}, {0, 1, 0, false}, {1, 1, 0, true}})
}

@(test)
port__tile__tests__diagonal_cross_corner_two :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{7.9, 7.9}, {0.1, 0.1}}}, {{0, 0, 0, false}, {1, 0, 0, false}, {1, 1, 0, true}})
}

@(test)
port__tile__tests__diagonal_down_slope_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{5.0, 5.0}, {9.0, 9.0}}}, {{1, 1, 0, false}, {2, 1, 0, false}, {2, 2, 0, true}})
}

@(test)
port__tile__tests__diagonal_up_slope_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{5.0, 9.0}, {9.0, 5.0}}}, {{1, 1, 0, false}, {2, 1, 0, false}, {1, 2, 0, true}})
}

@(test)
port__tile__tests__diagonal_down_one_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{0.0, 0.0}, {4.0, 4.0}}}, {{0, 0, 0, true}, {1, 0, 0, false}})
}

@(test)
port__tile__tests__diagonal_up_one_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{0.0, 4.0}, {4.0, 0.0}}}, {{0, 0, 0, false}, {1, 0, 0, true}})
}

@(test)
port__tile__tests__diagonal_down_two_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{0.0, 0.0}, {8.0, 8.0}}}, {{0, 0, 0, true}, {1, 0, 0, false}, {1, 1, 0, true}, {2, 1, 0, false}})
}

@(test)
port__tile__tests__diagonal_up_two_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{0.0, 8.0}, {8.0, 0.0}}}, {{1, 0, 0, false}, {2, 0, 0, true}, {0, 1, 0, false}, {1, 1, 0, true}})
}

@(test)
port__tile__tests__sloped_ending_right :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 1.0}, {8.0, 2.0}}}, {{0, 0, 0, false}, {1, 0, 0, false}, {2, 0, 0, false}})
}

@(test)
port__tile__tests__sloped_touching_top :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{0.0, 8.0}, {4.0, 0.0}}}, {{0, 0, 0, false}, {1, 0, 0, true}, {0, 1, 0, true}})
}

@(test)
port__tile__tests__sloped_touching_bot :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{0.0, 0.0}, {4.0, 8.0}}}, {{0, 0, 0, true}, {0, 1, 0, true}, {1, 1, 0, false}})
}

@(test)
port__tile__tests__same_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 1.0}, {3.0, 3.0}}}, {{0, 0, 0, false}})
}

@(test)
port__tile__tests__same_tile_left :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{0.0, 1.0}, {3.0, 1.0}}}, {{0, 0, 0, false}})
}

@(test)
port__tile__tests__same_tile_top :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 0.0}, {1.0, 3.0}}}, {{0, 0, 0, true}})
}

@(test)
port__tile__tests__same_tile_right :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 1.0}, {4.0, 1.0}}}, {{0, 0, 0, false}, {1, 0, 0, false}})
}

@(test)
port__tile__tests__same_tile_bottom :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{1.0, 1.0}, {1.0, 4.0}}, {{1.0, 1.0}, {2.0, 4.0}}}, {{0, 0, 0, false}, {0, 0, 1, false}})
}

@(test)
port__tile__tests__same_tile_top_left :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_tiles(t, {{{0.0, 1.0}, {1.0, 0.0}}, {{0.0, 0.0001}, {0.0001, 0.0}}}, {{0, 0, 0, true}, {0, 0, 1, true}})
}


@(test)
port__tile__tests__resize_works_correctly :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := []Line{{{1.5, 1}, {8.5, 1}}, {{1.5, 13}, {8.5, 13}}}
	expected := []Expected_Tile {
		{0, 0, 0, false},
		{1, 0, 0, false},
		{2, 0, 0, false},
		{0, 3, 1, false},
		{1, 3, 1, false},
		{2, 3, 1, false},
	}
	tiles := tiles_make(12, 8)
	defer tiles_destroy(&tiles)
	expect_tiles_in(t, &tiles, lines, 12, 8, expected[:3])
	expect_tiles_in(t, &tiles, lines, 12, 16, expected)
	expect_tiles_in(t, &tiles, lines, 12, 8, expected[:3])
}

// The line's x at y = 8 is close to the edge of the tiles 32 and 33. A tile 32
// with a winding there would fill it.
@(test)
port__tile__tests__issue_early_winding_emission :: proc(t: ^testing.T) {
	testkit.begin(t)
	tiles := tiles_make(28, 28)
	defer tiles_destroy(&tiles)
	line := Line{{32.89 * TILE_WIDTH, 0.9 * TILE_HEIGHT}, {33.5 * TILE_WIDTH, 7.0 * TILE_HEIGHT}}
	tiles_make_analytic_aa(&tiles, {line}, 140, 28)
	in_row := 0
	for tile in tiles.tiles {
		if tile.y == 2 {
			in_row += 1
			testing.expect_value(t, tile.x, 33)
			testing.expect(t, tile.winding)
		}
	}
	testing.expect_value(t, in_row, 1)
}

@(test)
port__tile__tests__test_culled_windings_new_and_reset :: proc(t: ^testing.T) {
	testkit.begin(t)
	windings := culled_windings_make(8)
	defer culled_windings_destroy(&windings)
	testing.expect_value(t, len(windings.partial), 2)
	testing.expect_value(t, len(windings.coarse), 2)
	testing.expect_value(t, len(windings.active), 1)

	windings.coarse[0] = 1
	windings.active[0] = 0xff
	windings.culled = true
	culled_windings_reset(&windings, 8)
	testing.expect_value(t, windings.coarse[0], 0)
	testing.expect_value(t, windings.active[0], 0)

	windings.coarse[0] = 1
	windings.active[0] = 0xff
	windings.culled = false
	culled_windings_reset(&windings, 8)
	testing.expect_value(t, windings.coarse[0], 1)
	testing.expect_value(t, windings.active[0], 0xff)

	windings.culled = true
	culled_windings_reset(&windings, 12)
	testing.expect_value(t, windings.coarse[0], 0)
	testing.expect_value(t, windings.active[0], 0)
}

@(test)
port__tile__tests__test_mark_row_active :: proc(t: ^testing.T) {
	testkit.begin(t)
	windings := culled_windings_make(200)
	defer culled_windings_destroy(&windings)
	for row in ([]int{0, 5, 31, 32}) {
		culled_windings_mark_row_active(&windings, row)
	}
	testing.expect_value(t, windings.active[0], 1 << 0 | 1 << 5 | 1 << 31)
	testing.expect_value(t, windings.active[1], 1)
}

// Marks the rows from `start` up to `end` of a viewport of 500 pixels, and checks
// the words of the active rows and the rows that come back.
expect_marked :: proc(t: ^testing.T, start, end: int, expected: [4]u32, loc := #caller_location) {
	windings := culled_windings_make(500)
	defer culled_windings_destroy(&windings)
	culled_windings_mark_row_range_active(&windings, start, end)
	testing.expect_value(t, len(windings.active), 4, loc)
	for word, i in expected {
		testing.expect_value(t, windings.active[i], word, loc)
	}
	rows := culled_windings_active_rows(&windings, 0, len(windings.coarse))
	row := start
	for got in active_rows_next(&rows) {
		testing.expect_value(t, got, row, loc)
		row += 1
	}
	testing.expect_value(t, row, max(start, end), loc)
}

@(test)
port__tile__tests__test_mark_row_range_single_word :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_marked(t, 5, 10, {0b11111 << 5, 0, 0, 0})
}

@(test)
port__tile__tests__test_mark_row_range_full_word :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_marked(t, 0, 32, {max(u32), 0, 0, 0})
}

@(test)
port__tile__tests__test_mark_row_range_spanning_two_words :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_marked(t, 30, 35, {0b11 << 30, 0b111, 0, 0})
}

@(test)
port__tile__tests__test_mark_row_range_spanning_multiple_words :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_marked(t, 10, 80, {0xffff_fc00, max(u32), 0xffff, 0})
}

@(test)
port__tile__tests__test_mark_row_range_empty_or_invalid :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_marked(t, 10, 10, {})
	expect_marked(t, 15, 10, {})
}

@(test)
port__tile__active_rows_are_those_of_the_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	windings := culled_windings_make(500)
	defer culled_windings_destroy(&windings)
	marked := []int{0, 3, 31, 32, 64, 70, 95, 96, 124}
	for row in marked {
		culled_windings_mark_row_active(&windings, row)
	}
	for start in 0 ..= 125 {
		for end in 0 ..= 125 {
			rows := culled_windings_active_rows(&windings, start, end)
			for row in marked {
				if start <= row && row < end {
					got, ok := active_rows_next(&rows)
					testing.expect(t, ok)
					testing.expect_value(t, got, row)
				}
			}
			_, ok := active_rows_next(&rows)
			testing.expect(t, !ok)
		}
	}
}

@(test)
port__tile__tests__infinite_loop :: proc(t: ^testing.T) {
	testkit.begin(t)
	tiles := tiles_make(VIEW_DIM, VIEW_DIM)
	defer tiles_destroy(&tiles)
	tiles_make_analytic_aa(&tiles, {{{22, 552}, {224, 388}}}, 600, 600)
	testing.expect(t, len(tiles.tiles) > 0)
}

@(test)
port__tile__tests__overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	tiles := tiles_make(VIEW_DIM, VIEW_DIM)
	defer tiles_destroy(&tiles)
	tiles_make_analytic_aa(&tiles, {{{59.60001, 40.78}, {520599.6, 100.18}}}, 200, 100)
	testing.expect(t, len(tiles.tiles) > 0)
}

@(test)
port__tile__tests__sort_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := make([dynamic]Line)
	defer delete(lines)
	for y: f32 = VIEW_DIM - 10; y > 10; y -= 4 {
		append(&lines, Line{{VIEW_DIM - 10, y}, {10, y}}, Line{{VIEW_DIM - 12, y}, {12, y}})
	}
	tiles := tiles_make(VIEW_DIM, VIEW_DIM)
	defer tiles_destroy(&tiles)
	tiles_make_analytic_aa(&tiles, lines[:], VIEW_DIM, VIEW_DIM)
	testing.expect(t, tiles.tiles[0].y > tiles.tiles[len(tiles.tiles) - 1].y)
	tiles_sort(&tiles)
	for tile, i in tiles.tiles[1:] {
		before := tiles.tiles[i]
		sorted :=
			before.y < tile.y ||
			before.y == tile.y && (before.x < tile.x || before.x == tile.x && before.line_idx <= tile.line_idx)
		testing.expectf(t, sorted, "the tiles %d and %d", i, i + 1)
	}
}
