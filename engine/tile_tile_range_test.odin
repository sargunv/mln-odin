#+test
#+private file
package mln_engine

import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

ll :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
	lat_lng, err := mln_style.lat_lng_make(lat, lon)
	if err != nil {
		panic("LatLng::new failed")
	}
	return lat_lng
}

c_ :: mln_style.canonical_tile_id_make

// The bounds from the corner `(south, west)` to `(north, east)`.
hull :: proc(south, west, north, east: f64) -> mln_style.Lat_Lng_Bounds {
	return mln_style.lat_lng_bounds_hull(ll(south, west), ll(north, east))
}

// Every tile of row `y` at zoom `z`, in temp memory.
row :: proc(z: u8, y: u32) -> []mln_style.Canonical_Tile_ID {
	tiles := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
	for x in 0 ..< u32(1) << z {
		append(&tiles, c_(z, x, y))
	}
	return tiles[:]
}

// Every tile of zoom `z`, in temp memory.
level :: proc(z: u8) -> []mln_style.Canonical_Tile_ID {
	tiles := make([dynamic]mln_style.Canonical_Tile_ID, context.temp_allocator)
	for y in 0 ..< u32(1) << z {
		append(&tiles, ..row(z, y))
	}
	return tiles[:]
}

check :: proc(
	t: ^testing.T,
	what: string,
	range: ^Tile_Range,
	inside: []mln_style.Canonical_Tile_ID,
	outside: []mln_style.Canonical_Tile_ID,
	loc := #caller_location,
) {
	for tile in inside {
		testing.expectf(t, tile_range_contains(range, tile), "%v: %v is inside", what, tile, loc = loc)
	}
	for tile in outside {
		testing.expectf(t, !tile_range_contains(range, tile), "%v: %v is outside", what, tile, loc = loc)
	}
}

mercator_range :: proc(bounds: mln_style.Lat_Lng_Bounds, min_zoom, max_zoom: u8) -> Tile_Range {
	bounds := bounds
	box := mln_style.world_mapping_lng_lat_box_to_world_box(&mln_style.mercator, &bounds)
	return tile_range_from_world_box_for(&mln_style.mercator, &box, min_zoom, max_zoom)
}

// What a range holds, and tiles inside and outside it.
Range_Case :: struct {
	what:    string,
	range:   Tile_Range,
	inside:  []mln_style.Canonical_Tile_ID,
	outside: []mln_style.Canonical_Tile_ID,
}

@(test)
tile__tile_range__tests__a_range_of_bounds_holds_the_tiles_they_reach :: proc(t: ^testing.T) {
	testkit.begin(t)
	at :: proc(bounds: mln_style.Lat_Lng_Bounds, z: u8) -> Tile_Range {
		return mercator_range(bounds, z, z)
	}
	san_francisco := hull(37.6609, -122.5744, 37.8271, -122.3204)
	across_the_antimeridian := hull(-20.9615, -214.309, 19.477, -155.830)
	tile :: proc(id: mln_style.Canonical_Tile_ID) -> mln_style.Lat_Lng_Bounds {
		return mln_style.lat_lng_bounds_from_canonical_tile(id.z, id.x, id.y)
	}
	cases := []Range_Case {
		{"the world", at(mln_style.LAT_LNG_BOUNDS_WORLD, 0), {c_(0, 0, 0)}, {c_(10, 0, 0)}},
		{"a tile's bounds", at(tile(c_(3, 7, 0)), 3), {c_(3, 7, 0)}, {c_(3, 6, 0), c_(3, 7, 1)}},
		{"a tile's bounds", at(tile(c_(10, 162, 395)), 10), {c_(10, 162, 395)}, {}},
		{
			"a city, from zoom 5 to 13",
			mercator_range(san_francisco, 5, 13),
			{c_(5, 5, 12), c_(6, 10, 24), c_(13, 1310, 3166)},
			{c_(0, 0, 0), c_(5, 3, 11), c_(6, 9, 22)},
		},
		{"a city", at(san_francisco, 13), {c_(13, 1310, 3166)}, {c_(13, 1316, 3100)}},
		{
			"a city a world east",
			at(hull(37.6609, 237.6796, 37.8271, 237.4256), 13),
			{c_(13, 1310, 3166)},
			{c_(13, 1316, 3100)},
		},
		{"across the antimeridian", at(across_the_antimeridian, 1), {c_(1, 1, 1), c_(1, 0, 0)}, {}},
		{"across the antimeridian", at(across_the_antimeridian, 6), {c_(6, 63, 28)}, {c_(6, 55, 34), c_(6, 5, 28)}},
		{"the world from the prime meridian", at(hull(-90.0, 0.0, 90.0, 360.0), 2), row(2, 1), {}},
		{"wider than the world", at(hull(10.0, 10.0, 20.0, 375.0), 2), row(2, 1), {}},
		// Less than a world wide, but from column 2 to column 2 a world east.
		{"reaching every column", at(hull(10.0, 10.0, 20.0, 365.0), 2), row(2, 1), {}},
		{
			"a world west",
			at(hull(10.0, -360.0, 20.0, -350.0), 2),
			{c_(2, 2, 1)},
			{c_(2, 0, 1), c_(2, 1, 1), c_(2, 3, 1)},
		},
		// Both edges are finite, but the width isn't.
		{"a width that overflows", at(hull(10.0, -1e308, 20.0, 1e308), 2), row(2, 1), {}},
		// Empty bounds are inverted: their east edge is west of their west edge.
		{"empty bounds", at(mln_style.lat_lng_bounds_empty(), 2), {}, level(2)},
		{"ending at 180°", at(hull(-10.0, 170.0, 10.0, 180.0), 2), {c_(2, 3, 1)}, {c_(2, 0, 1)}},
		{"ending at -180°", at(hull(-10.0, -190.0, 10.0, -180.0), 2), {c_(2, 3, 1)}, {c_(2, 0, 1)}},
	}
	for &c in cases {
		check(t, c.what, &c.range, c.inside, c.outside)
	}
	empty := at(mln_style.lat_lng_bounds_empty(), 2)
	testing.expect(t, tile_range_is_empty(&empty))
	world := at(mln_style.LAT_LNG_BOUNDS_WORLD, 0)
	testing.expect(t, !tile_range_is_empty(&world))
}

// What `rotated`'s closures capture.
Rotation :: struct {
	sin, cos: f64,
}

// A CRS turned 30 degrees, whose world x and y both turn with longitude
// and latitude. Free it with `mln_style.world_mapping_destroy`.
rotated :: proc() -> mln_style.World_Mapping {
	sin, cos := support.sin_cos(f64(math.PI) / 6.0)
	forward := support.closure_create(Rotation{sin, cos}, proc(env: rawptr, position: [2]f64) -> [2]f64 {
		r := (^Rotation)(env)^
		lng, lat := position.x, position.y
		return {lng * r.cos - lat * r.sin, lng * r.sin + lat * r.cos}
	})
	inverse := support.closure_create(Rotation{sin, cos}, proc(env: rawptr, position: [2]f64) -> [2]f64 {
		r := (^Rotation)(env)^
		x, y := position.x, position.y
		return {x * r.cos + y * r.sin, -x * r.sin + y * r.cos}
	})
	return mapping(crs("test:rotated", forward, inverse, [2]f64{-150.0, 150.0}, 300.0))
}

// The tile at zoom `z` of the place of `lat_lng` in `world`.
tile_of :: proc(world: ^mln_style.World_Mapping, lat_lng: mln_style.Lat_Lng, z: u8) -> mln_style.Canonical_Tile_ID {
	lat_lng := lat_lng
	point := mln_style.world_mapping_world_from_lat_lng(world, &lat_lng)
	tiles := support.powi(2.0, i32(z))
	return c_(
		z,
		support.saturating_cast(u32, math.floor(point.x * tiles)),
		support.saturating_cast(u32, math.floor(point.y * tiles)),
	)
}

// The tiles at zoom `z` of the rectangle `bounds` makes in the world
// square of `world`.
range_in :: proc(world: ^mln_style.World_Mapping, bounds: mln_style.Lat_Lng_Bounds, z: u8) -> Tile_Range {
	bounds := bounds
	box := mln_style.world_mapping_lng_lat_box_to_world_box(world, &bounds)
	return tile_range_from_world_box_for(world, &box, z, z)
}

world_box :: proc(min_x, min_y, max_x, max_y: f64) -> mln_style.World_Box {
	return {min = {min_x, min_y}, max = {max_x, max_y}}
}

// `TileRange::from_world_box_for(world, &world_box, min_zoom, max_zoom)`.
range_of :: proc(world: ^mln_style.World_Mapping, box: mln_style.World_Box, min_zoom, max_zoom: u8) -> Tile_Range {
	box := box
	return tile_range_from_world_box_for(world, &box, min_zoom, max_zoom)
}

// `WorldMapping::new(Arc::new(crs))`. Takes ownership of `crs_`; free the
// mapping with `mln_style.world_mapping_destroy`.
mapping_of :: proc(crs_: mln_style.Crs) -> mln_style.World_Mapping {
	return mln_style.world_mapping_make(support.arc_create(crs_, mln_style.crs_destroy))
}

// Bounds past Mercator's latitude limit end in the first or last row,
// and name only tiles of the pyramid.
@(test)
tile__tile_range__tests__bounds_past_the_latitude_limit_end_in_the_first_or_last_row :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		bounds: mln_style.Lat_Lng_Bounds,
		rows:   support.Range_Inclusive(u32),
	}
	cases := []Case{{hull(-90.0, -10.0, 10.0, 10.0), {1, 3}}, {hull(-10.0, -10.0, 90.0, 10.0), {0, 2}}}
	compare :: proc(a, b: [2]u32) -> slice.Ordering {
		by_x := slice.cmp(a.x, b.x)
		return by_x if by_x != .Equal else slice.cmp(a.y, b.y)
	}
	for c in cases {
		range := mercator_range(c.bounds, 2, 2)
		tiles := make([dynamic][2]u32)
		defer delete(tiles)
		it := tile_range_iter_at_zoom(&range, 2)
		for id in tile_range_iter_next(&it) {
			append(&tiles, [2]u32{id.x, id.y})
		}
		expected := make([dynamic][2]u32)
		defer delete(expected)
		for y in c.rows.start ..= c.rows.end {
			append(&expected, [2]u32{1, y}, [2]u32{2, y})
		}
		support.sort_unstable_by_cmp(tiles[:], compare)
		sorted := slice.clone(expected[:])
		defer delete(sorted)
		support.sort_unstable_by_cmp(sorted, compare)
		testing.expectf(t, slice.equal(tiles[:], sorted), "%v: got %v, want %v", c.bounds, tiles, sorted)
		testing.expectf(t, tile_range_count_at_zoom(&range, 2) == u64(len(expected)), "%v", c.bounds)
	}
}

@(test)
tile__tile_range__tests__a_range_of_a_world_box_holds_the_tiles_it_covers_part_of :: proc(t: ^testing.T) {
	testkit.begin(t)
	polar: mln_style.World_Mapping = mapping(polar_stereographic("test:polar"))
	defer mln_style.world_mapping_destroy(&polar)
	turned_crs := rotated()
	defer mln_style.world_mapping_destroy(&turned_crs)
	non_wrapping := mapping_of(mln_style.crs_identity())
	defer mln_style.world_mapping_destroy(&non_wrapping)
	mercator := mln_style.World_Mapping{}
	turned := hull(40.0, 100.0, 50.0, 110.0)
	rotated_tile := tile_of(&turned_crs, ll(45.0, 105.0), 3)
	mercator_tile := tile_of(&mercator, ll(45.0, 105.0), 3)
	testing.expectf(t, rotated_tile.x != mercator_tile.x, "the CRS moves the place to another column")
	square := hull(-10.0, -10.0, 10.0, 10.0)
	corners := [4][2]f64{{-10.0, -10.0}, {-10.0, 10.0}, {10.0, 10.0}, {10.0, -10.0}}
	corner_tiles: [4]mln_style.Canonical_Tile_ID
	for corner, i in corners {
		corner_tiles[i] = tile_of(&turned_crs, ll(corner[0], corner[1]), 5)
	}
	same := support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64) {
		call = proc(env: rawptr, position: [2]f64) -> [2]f64 {return position},
	}
	half_crs: mln_style.Crs = crs("test:wrap4326", same, same, [2]f64{-180.0, 90.0}, 360.0)
	half_crs.valid_bounds = mln_style.Crs_Bounds{mln_style.Crs_Point{-180.0, -90.0}, mln_style.Crs_Point{180.0, 90.0}}
	half_crs.wraps = true
	wrapping_half: mln_style.World_Mapping = mapping(half_crs)
	defer mln_style.world_mapping_destroy(&wrapping_half)
	cases := []Range_Case {
		// Longitudes 0 to 90 and latitudes 45 to 90 of the identity.
		{
			"the top row of the north-east quarter",
			range_of(&non_wrapping, world_box(0.5, 0.0, 1.0, 0.25), 0, 2),
			{c_(2, 2, 0), c_(2, 3, 0), c_(1, 1, 0), c_(0, 0, 0)},
			{c_(2, 2, 1), c_(2, 1, 0), c_(1, 0, 0)},
		},
		{
			"a box outside the square",
			range_of(&non_wrapping, world_box(1.5, 0.0, 2.0, 1.0), 0, 2),
			{},
			{c_(0, 0, 0), c_(2, 3, 0)},
		},
		{
			"a wrapping box crossing the antimeridian at zoom 1 covers both columns in the valid half",
			range_of(&wrapping_half, world_box(f64(350.0) / f64(360.0), 0.0, f64(370.0) / f64(360.0), 1.0), 1, 1),
			{c_(1, 0, 0), c_(1, 1, 0)},
			{c_(1, 0, 1), c_(1, 1, 1)},
		},
		{
			"a wrapping box crossing the antimeridian at zoom 2 wraps columns 3 and 0",
			range_of(&wrapping_half, world_box(f64(350.0) / f64(360.0), 0.0, f64(370.0) / f64(360.0), 0.25), 2, 2),
			{c_(2, 3, 0), c_(2, 0, 0)},
			{c_(2, 1, 0), c_(2, 2, 0), c_(2, 3, 1)},
		},
		{
			"a degenerate point on the south edge of valid_bounds lands in the last valid row",
			range_of(&wrapping_half, world_box(0.52, 0.5, 0.52, 0.5), 1, 1),
			{c_(1, 1, 0)},
			{c_(1, 0, 0), c_(1, 1, 1)},
		},
		// On the edge between columns 1 and 2, it lies in column 2.
		{
			"a box as thin as a line",
			range_of(&non_wrapping, world_box(0.5, 0.25, 0.5, 0.75), 2, 2),
			{c_(2, 2, 1), c_(2, 2, 2)},
			{c_(2, 1, 1), c_(2, 1, 2), c_(2, 0, 1), c_(2, 0, 2)},
		},
		{"the polar cap north of 60°", range_in(&polar, hull(60.0, -180.0, 90.0, 180.0), 2), level(2), {}},
		// 45° E is the rightmost point of the 60° N circle, between two of the
		// box's longitude samples.
		{
			"a polar cap that no sample reaches the edge of",
			range_in(&polar, hull(60.0, -170.0, 90.0, 170.0), 13),
			{tile_of(&polar, ll(60.0, 45.0), 13)},
			{},
		},
		{"a box in a turned CRS", range_in(&turned_crs, turned, 3), {rotated_tile}, {mercator_tile}},
		{"the same bounds in Mercator", mercator_range(turned, 3, 3), {mercator_tile}, {rotated_tile}},
		{"the corners of a box that a CRS turns", range_in(&turned_crs, square, 5), corner_tiles[:], {}},
	}
	for &c in cases {
		check(t, c.what, &c.range, c.inside, c.outside)
	}

	// Wrapping range iteration and count match across zooms (including zoom 32
	// and coarser zooms where wrapped columns merge into a full row).
	wide_wrap := range_of(&wrapping_half, world_box(0.8, 0.0, 1.55, 0.25), 1, 3)
	for z in u8(1) ..= 3 {
		tiles := make([dynamic]mln_style.Canonical_Tile_ID)
		defer delete(tiles)
		it := tile_range_iter_at_zoom(&wide_wrap, z)
		for id in tile_range_iter_next(&it) {
			append(&tiles, id)
		}
		testing.expectf(t, u64(len(tiles)) == tile_range_count_at_zoom(&wide_wrap, z), "zoom %v", z)
		unique := make(map[mln_style.Canonical_Tile_ID]struct{})
		defer delete(unique)
		for tile in tiles {
			unique[tile] = {}
		}
		testing.expectf(t, len(unique) == len(tiles), "no duplicates at zoom %v", z)
	}
	z32 := range_of(&wrapping_half, world_box(0.0, 0.0, 1.0, 0.5), 32, 32)
	testing.expect_value(t, tile_range_count_at_zoom(&z32, 32), (u64(1) << 32) * (u64(1) << 31))

	// Inclusive world-box coverage includes tiles touched on an east or south
	// tile edge (for closed-region invalidation) while keeping 180° in the last
	// column rather than wrapping to column 0.
	inclusive_of :: proc(world: ^mln_style.World_Mapping, box: mln_style.World_Box, zoom: u8) -> Tile_Range {
		box := box
		return tile_range_from_world_box_inclusive_for(world, &box, zoom, zoom)
	}
	east_edge_bounds := hull(0.0, -10.0, 10.0, 0.0)
	east_edge := mln_style.world_mapping_lng_lat_box_to_world_box(&mercator, &east_edge_bounds)
	east_edge_range := inclusive_of(&mercator, east_edge, 1)
	check(
		t,
		"inclusive box ending on prime meridian and equator includes east and south neighbors",
		&east_edge_range,
		{c_(1, 0, 0), c_(1, 1, 0), c_(1, 0, 1), c_(1, 1, 1)},
		{},
	)
	end_180_bounds := hull(-10.0, 170.0, 10.0, 180.0)
	end_180 := mln_style.world_mapping_lng_lat_box_to_world_box(&mercator, &end_180_bounds)
	end_180_range := inclusive_of(&mercator, end_180, 2)
	check(
		t,
		"inclusive box ending at 180° stays in the last column without wrapping",
		&end_180_range,
		{c_(2, 3, 1), c_(2, 3, 2)},
		{c_(2, 0, 1), c_(2, 0, 2)},
	)
	interior_range := inclusive_of(&polar, world_box(0.0, 0.0, 0.5, 0.5), 1)
	check(
		t,
		"inclusive non-wrapping box ending on an interior tile edge includes the adjacent tile",
		&interior_range,
		{c_(1, 0, 0), c_(1, 1, 0), c_(1, 0, 1), c_(1, 1, 1)},
		{},
	)
}

// `contains` handles zoom differences of 32 or more without wrapping the shift
// amount modulo 32.
@(test)
tile__tile_range__tests__contains_handles_large_zoom_deltas :: proc(t: ^testing.T) {
	testkit.begin(t)
	range := range_of(&mln_style.mercator, world_box(0.0, 0.0, 0.25, 0.25), 1, 33)
	testing.expect(t, tile_range_contains(&range, c_(1, 0, 0)))
	testing.expect(t, !tile_range_contains(&range, c_(1, 1, 1)))
}

expect_cover :: proc(
	t: ^testing.T,
	want: []Unwrapped_Tile_ID,
	world: ^mln_style.World_Mapping,
	box: mln_style.World_Box,
	zoom: u8,
	loc := #caller_location,
) {
	box := box
	cover := tile_range_unwrapped_for_world_box(world, &box, zoom)
	defer delete(cover)
	testing.expectf(t, slice.equal(cover[:], want), "got %v, want %v", cover, want, loc = loc)
}

@(test)
tile__tile_range__tests__unwrapped_cover_preserves_world_copy_offsets_and_valid_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	non_wrapping := mapping_of(mln_style.crs_identity())
	defer mln_style.world_mapping_destroy(&non_wrapping)
	expect_cover(
		t,
		{unwrapped_tile_id_make(2, 1, 1), unwrapped_tile_id_make(2, 1, 2)},
		&non_wrapping,
		world_box(0.25, 0.4, 0.5, 0.6),
		2,
	)
	expect_cover(t, {}, &non_wrapping, world_box(1.1, 0.4, 1.2, 0.6), 2)

	half_crs := mln_style.crs_identity()
	delete(half_crs.name, half_crs.name_allocator)
	half_crs.name = strings.clone("test:wrap-half", half_crs.name_allocator)
	half_crs.wraps = true
	// Top half of identity's `[-90, -90]..[90, 90]` square -> world y in `[0.0, 0.5]`.
	half_crs.valid_bounds = mln_style.Crs_Bounds{mln_style.Crs_Point{-90.0, 0.0}, mln_style.Crs_Point{90.0, 90.0}}
	testing.expect(t, mln_style.crs_validate(&half_crs) == nil)
	wrapping := mapping_of(half_crs)
	defer mln_style.world_mapping_destroy(&wrapping)

	// Entirely past x = 1 stays in wrap = 1 rather than being dropped.
	expect_cover(t, {Unwrapped_Tile_ID{1, c_(2, 0, 1)}}, &wrapping, world_box(1.05, 0.3, 1.15, 0.4), 2)

	// Crossing the antimeridian preserves both world-copy offsets.
	expect_cover(
		t,
		{Unwrapped_Tile_ID{0, c_(2, 3, 0)}, Unwrapped_Tile_ID{1, c_(2, 0, 0)}},
		&wrapping,
		world_box(0.9, 0.1, 1.1, 0.2),
		2,
	)

	// Rows outside valid_bounds are still excluded.
	expect_cover(t, {}, &wrapping, world_box(1.05, 0.6, 1.15, 0.7), 2)
}

// A source can say that it has zooms past 32, whose rows and columns a `u32`
// doesn't hold: a point still has one tile there, the last a `u32` counts.
@(test)
port__tile__tile_range__a_zoom_past_32_has_a_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	range := range_of(&mln_style.mercator, world_box(0.25, 0.25, 0.25, 0.25), 0, 40)
	testing.expect_value(t, tile_range_count_at_zoom(&range, 40), 1)
	seen: Maybe(mln_style.Canonical_Tile_ID)
	it := tile_range_iter_at_zoom(&range, 40)
	for id in tile_range_iter_next(&it) {
		seen = id
	}
	testing.expect_value(t, seen, mln_style.Canonical_Tile_ID{z = 40, x = max(u32), y = max(u32)})
}
