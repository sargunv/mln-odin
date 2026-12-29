#+test
#+private file
package mln_engine

import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// A position's tile coordinate at a zoom is its place in the world square
// times the tiles across that zoom, where a view of the whole world at
// zoom 0 shows it, and where its tile coordinate at zoom 0 zooms to.
@(test)
camera__tile_coordinate__tests__a_tile_coordinate_is_the_place_in_the_world_square_times_the_tiles_across :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	LATITUDE_MAX :: mln_style.LATITUDE_MAX
	LONGITUDE_MAX :: mln_style.LONGITUDE_MAX
	Case :: struct {
		lat, lng: f64,
		screen:   [2]f64,
		place:    [2]f64,
	}
	// Positions, where a 512-pixel view of zoom 0 shows them (y down), and
	// their places in the world square (y down).
	cases := [?]Case {
		{0.0, 0.0, {256.0, 256.0}, {0.5, 0.5}},
		{LATITUDE_MAX, -LONGITUDE_MAX, {0.0, 0.0}, {0.0, 0.0}},
		{-LATITUDE_MAX, -LONGITUDE_MAX, {0.0, 512.0}, {0.0, 1.0}},
		{-LATITUDE_MAX, LONGITUDE_MAX, {512.0, 512.0}, {1.0, 1.0}},
		{LATITUDE_MAX, LONGITUDE_MAX, {512.0, 0.0}, {1.0, 0.0}},
	}
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, mln_style.Size{u32(mln_style.TILE_SIZE_D), u32(mln_style.TILE_SIZE_D)})
	testing.expect(t, resize_err == nil)

	for c in cases {
		position, position_err := mln_style.lat_lng_make(c.lat, c.lng)
		testing.expect(t, position_err == nil)
		at_zoom_0 := tile_coordinate_from_lat_lng(0.0, &position, view_world(&transform.state.view))
		for zoom in ([?]u8{0, 1, 8, 16}) {
			tiles := f64(u32(1) << zoom)
			coordinate := tile_coordinate_from_lat_lng(f64(zoom), &position, view_world(&transform.state.view))
			testing.expectf(t, coordinate.z == f64(zoom), "%v, %v at zoom %v", c.lat, c.lng, zoom)
			testkit.expect_abs_diff_eq(t, coordinate.p.x, c.place.x * tiles, epsilon = 1e-9)
			testkit.expect_abs_diff_eq(t, coordinate.p.y, c.place.y * tiles, epsilon = 1e-7)

			zoomed := tile_coordinate_zoom_to(&at_zoom_0, f64(zoom))
			testing.expectf(
				t,
				zoomed == coordinate,
				"%v, %v at zoom %v: expected %v, got %v",
				c.lat,
				c.lng,
				zoom,
				coordinate,
				zoomed,
			)

			screen := c.screen
			shown := view_tile_at_pixel(&transform.state.view, &screen, zoom)
			testing.expectf(t, shown.z == coordinate.z, "%v, %v at zoom %v", c.lat, c.lng, zoom)
			testkit.expect_abs_diff_eq(t, shown.p.x, coordinate.p.x, epsilon = 0.99)
			testkit.expect_abs_diff_eq(t, shown.p.y, coordinate.p.y, epsilon = 0.99)
		}
	}
}

// A place in the world square, in a tile's units from the tile's top left
// corner, whatever world copy the tile is in; a place far off the tile
// saturates.
@(test)
camera__tile_coordinate__tests__a_geometry_coordinate_is_the_place_in_the_tiles_units :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		z:     u8,
		x, y:  u32,
		wrap:  i16,
		world: [2]f64,
		tile:  [2]i16,
	}
	cases := [?]Case {
		{0, 0, 0, 0, {0.5, 0.5}, {4096, 4096}},
		{0, 0, 0, 0, {0.0, 0.0}, {0, 0}},
		{1, 1, 1, 0, {1.0, 1.0}, {8192, 8192}},
		{2, 1, 2, 0, {0.375, 0.5}, {4096, 0}},
		{16, 65535, 0, 0, {1.0, 0.0}, {8192, 0}},
		{0, 0, 0, 1, {1.5, 0.25}, {4096, 2048}},
		{2, 3, 0, -1, {-0.125, 0.0}, {4096, 0}},
		{0, 0, 0, 0, {10.0, -10.0}, {max(i16), min(i16)}},
	}
	for &c in cases {
		tile := Unwrapped_Tile_ID{c.wrap, mln_style.canonical_tile_id_make(c.z, c.x, c.y)}
		point := tile_coordinate_to_geometry_coordinate(tile, &c.world)
		testing.expectf(
			t,
			point == c.tile,
			"%v, %v in %v/%v/%v of wrap %v: expected %v, got %v",
			c.world.x,
			c.world.y,
			c.z,
			c.x,
			c.y,
			c.wrap,
			c.tile,
			point,
		)
	}
}
