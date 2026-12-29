#+test
#+private file
package mln_third_party_pmtiles

import "core:fmt"
import "core:testing"

import "mln:support/testkit"

coord :: proc(t: ^testing.T, z: u8, x, y: u32) -> Tile_Coord {
	c, err := tile_coord_make(z, x, y)
	testing.expectf(t, err == nil, "TileCoord::new(%d, %d, %d) failed", z, x, y)
	return c
}

coord_to_id :: proc(t: ^testing.T, z: u8, x, y: u32) -> u64 {
	return u64(tile_id_from_tile_coord(coord(t, z, x, y)))
}

id_to_coord :: proc(t: ^testing.T, id: u64) -> (u8, u32, u32) {
	tile_id, err := tile_id_make(id)
	testing.expectf(t, err == nil, "TileId::new(%d) failed", id)
	c := tile_coord_from_tile_id(tile_id)
	return c.z, c.x, c.y
}

tile_coord_rejects_invalid :: proc(t: ^testing.T, z: u8, x, y: u32) {
	_, err := tile_coord_make(z, x, y)
	_, is_invalid := err.(Pmt_Error_Invalid_Coordinate)
	testing.expect(t, is_invalid)
}

@(test)
port__tile__test__tile_coord_rejects_invalid__case_1_zoom_too_large :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_coord_rejects_invalid(t, MAX_ZOOM + 1, 0, 0)
}

@(test)
port__tile__test__tile_coord_rejects_invalid__case_2_x_too_large :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_coord_rejects_invalid(t, 1, 2, 0)
}

@(test)
port__tile__test__tile_coord_rejects_invalid__case_3_y_too_large :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile_coord_rejects_invalid(t, 1, 0, 2)
}

@(test)
port__tile__test__tile_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	zero, zero_err := tile_id_make(0)
	testing.expect(t, zero_err == nil)
	testing.expect_value(t, u64(zero), 0)
	too_big := MAX_TILE_ID + 1
	_, too_big_err := tile_id_make(too_big)
	invalid_tile_id, ok := too_big_err.(Pmt_Error_Invalid_Tile_Id)
	if !ok {
		testing.fail_now(t, "Expected error")
	}
	testing.expect_value(t, u64(invalid_tile_id), too_big)
	max_id, max_err := tile_id_make(MAX_TILE_ID)
	testing.expect(t, max_err == nil)
	testing.expect_value(t, u64(max_id), MAX_TILE_ID)

	testing.expect_value(t, coord_to_id(t, 0, 0, 0), 0)
	testing.expect_value(t, coord_to_id(t, 1, 1, 0), 4)
	testing.expect_value(t, coord_to_id(t, 2, 1, 3), 11)
	testing.expect_value(t, coord_to_id(t, 3, 3, 0), 26)
	testing.expect_value(t, coord_to_id(t, 20, 0, 0), 366503875925)
	testing.expect_value(t, coord_to_id(t, 21, 0, 0), 1466015503701)
	testing.expect_value(t, coord_to_id(t, 22, 0, 0), 5864062014805)
	testing.expect_value(t, coord_to_id(t, 23, 0, 0), 23456248059221)
	testing.expect_value(t, coord_to_id(t, 24, 0, 0), 93824992236885)
	testing.expect_value(t, coord_to_id(t, 25, 0, 0), 375299968947541)
	testing.expect_value(t, coord_to_id(t, 26, 0, 0), 1501199875790165)
	testing.expect_value(t, coord_to_id(t, 27, 0, 0), 6004799503160661)
	testing.expect_value(t, coord_to_id(t, 28, 0, 0), 24019198012642645)
	testing.expect_value(t, coord_to_id(t, 31, 0, 0), 1537228672809129301)
	max_v: u32 = (1 << 31) - 1
	testing.expect_value(t, coord_to_id(t, 31, max_v, max_v), 4611686018427387903)
	testing.expect_value(t, coord_to_id(t, 31, 0, max_v), 3074457345618258602)
	testing.expect_value(t, coord_to_id(t, 31, max_v, 0), 6148914691236517204)
}

@(test)
port__tile__test__round_trip_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	LAST_PYRAMID_IDX :: len(PYRAMID_SIZE_BY_ZOOM) - 1
	pyramid := PYRAMID_SIZE_BY_ZOOM
	for id in ([]u64{0, 1, 2, 3, 4, 5, 6, pyramid[LAST_PYRAMID_IDX], pyramid[LAST_PYRAMID_IDX] - 1, pyramid[LAST_PYRAMID_IDX] + 1, MAX_TILE_ID - 1, MAX_TILE_ID}) {
		test_id(t, id)
	}
	for id in u64(0) ..< 1000 {
		test_id(t, id)
	}
}

test_id :: proc(t: ^testing.T, id: u64) {
	id1, err1 := tile_id_make(id)
	testing.expect(t, err1 == nil)
	coord1 := tile_coord_from_tile_id(id1)
	coord2, err2 := tile_coord_make(coord1.z, coord1.x, coord1.y)
	testing.expect(t, err2 == nil)
	id2 := tile_id_from_tile_coord(coord2)
	testing.expectf(t, id == u64(id2), "Failed round-trip for id=%d", id)
}

@(test)
port__tile__test__calc_tile_coords :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test round-trip conversion
	test_cases := [?][3]u32 {
		{0, 0, 0},
		{1, 1, 0},
		{2, 1, 3},
		{3, 3, 0},
		{20, 0, 0},
		{21, 0, 0},
		{22, 0, 0},
		{23, 0, 0},
		{24, 0, 0},
		{25, 0, 0},
		{26, 0, 0},
		{27, 0, 0},
		{28, 0, 0},
	}

	for test_case in test_cases {
		z, x, y := u8(test_case[0]), test_case[1], test_case[2]
		z2, x2, y2 := id_to_coord(t, coord_to_id(t, z, x, y))
		testing.expect(
			t,
			z == z2 && x == x2 && y == y2,
			fmt.tprintf("Failed round-trip for z=%d, x=%d, y=%d", z, x, y),
		)
	}
}
