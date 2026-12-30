#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// `elevation_ranges_range` as one value, nil where there is no range.
range_of :: proc(ranges: ^Elevation_Ranges, tile: mln_style.Canonical_Tile_ID) -> Maybe([2]f64) {
	low, high, ok := elevation_ranges_range(ranges, tile)
	return [2]f64{low, high} if ok else nil
}

// A point a hair west of a world copy's west edge, which `x - floor(x)`
// rounds to the copy's east edge, is on the first column of the next
// copy, as the point on the edge is.
@(test)
render__terrain__cover__tests__a_point_a_hair_west_of_a_copy_is_on_the_next_copys_first_column :: proc(t: ^testing.T) {
	testkit.begin(t)
	for x in ([2]f64{-1e-17, f64(-1.0) - f64(1e-17)}) {
		for z in ([2]u8{1, 3}) {
			last := (u32(1) << z) - 1
			world := [2]f64{x, 0.5 / f64(u32(1) << z)}
			first := testkit.maybe(place_in(mln_style.canonical_tile_id_make(z, 0, 0), world))
			testing.expect_value(t, first, Maybe([2]f64)([2]f64{0.0, 0.5}))
			testing.expect_value(t, testkit.maybe(place_in(mln_style.canonical_tile_id_make(z, last, 0), world)), nil)
		}
	}
}

// A point on an edge between two tiles is in one of them: the tile
// east of a column edge, and south of a row edge, but on the world's
// bottom edge, which is in the last row.
@(test)
render__terrain__cover__tests__a_point_on_an_edge_between_tiles_is_in_one_of_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_place :: proc(
		t: ^testing.T,
		tile: mln_style.Canonical_Tile_ID,
		world: [2]f64,
		expected: Maybe([2]f64),
		message := "",
		loc := #caller_location,
	) {
		actual := testkit.maybe(place_in(tile, world))
		testing.expectf(t, actual == expected, "%s: expected %v, got %v", message, expected, actual, loc = loc)
	}
	north, south := mln_style.canonical_tile_id_make(1, 0, 0), mln_style.canonical_tile_id_make(1, 0, 1)
	expect_place(t, north, {0.25, 0.5}, nil, "the equator")
	expect_place(t, south, {0.25, 0.5}, [2]f64{0.5, 0.0}, "the equator")
	expect_place(t, south, {0.25, 1.0}, [2]f64{0.5, 1.0}, "the world's bottom edge")
	expect_place(t, north, {0.25, 0.0}, [2]f64{0.5, 0.0}, "the world's top edge")
	west, east := mln_style.canonical_tile_id_make(1, 0, 0), mln_style.canonical_tile_id_make(1, 1, 0)
	expect_place(t, west, {0.5, 0.25}, nil)
	expect_place(t, east, {0.5, 0.25}, [2]f64{0.0, 0.5})
}

@(test)
render__terrain__cover__tests__a_tile_takes_the_range_of_the_dem_tile_it_reads_or_its_nearest_known_ancestor :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	id :: mln_style.canonical_tile_id_make
	ranges := elevation_ranges_default()
	defer elevation_ranges_destroy(&ranges)
	testing.expect_value(t, range_of(&ranges, id(3, 2, 2)), nil)
	elevation_ranges_insert(&ranges, id(1, 0, 0), -10.0, 100.0)
	elevation_ranges_insert(&ranges, id(2, 1, 1), 5.0, 50.0)
	Case :: struct {
		tile:  mln_style.Canonical_Tile_ID,
		range: Maybe([2]f64),
	}
	cases := [?]Case {
		{id(3, 2, 2), [2]f64{5.0, 50.0}},
		{id(4, 7, 7), [2]f64{5.0, 50.0}},
		{id(3, 0, 3), [2]f64{-10.0, 100.0}},
		// A tile reads the DEM a zoom coarser than its own.
		{id(2, 1, 1), [2]f64{-10.0, 100.0}},
		{id(1, 1, 1), nil},
		{id(0, 0, 0), nil},
	}
	for c_ in cases {
		actual := range_of(&ranges, c_.tile)
		testing.expectf(t, actual == c_.range, "%v: expected %v, got %v", c_.tile, c_.range, actual)
	}
}

@(test)
render__terrain__cover__tests__dem_tiles_deduplicate_across_world_copies :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {1024, 512})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)
	center, center_err := mln_style.lat_lng_make(0.0, 179.0)
	testing.expectf(t, center_err == nil, "a location: %v", center_err)
	camera := Camera_Options {
		center = center,
		zoom   = 0.5,
	}
	transform_jump_to(&transform, &camera)
	cover := terrain_cover_make(
		&transform.state.view,
		"dem",
		256,
		mln_style.Range(u8){min = 0, max = 14},
		elevation_ranges_default(),
	)
	defer terrain_cover_destroy(&cover)
	testing.expectf(t, len(cover.tiles) > 1, "expected multiple world copies of 0/0/0, got %v", cover.tiles)
	for tile in cover.tiles {
		testing.expect_value(t, tile.id.canonical, mln_style.canonical_tile_id_make(0, 0, 0))
	}
	expected := []Data_Tile_ID{data_tile_id_from_zxy(0, 0, 0)}
	testing.expectf(t, slice.equal(cover.dem_tiles[:], expected), "expected %v, got %v", expected, cover.dem_tiles)
}

@(test)
render__terrain__cover__tests__terrain_tile_size_caps_at_512_and_shifts_dem_zoom_delta :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, terrain_tile_size(64) == 128 && dem_zoom_delta(64) == 1)
	testing.expect(t, terrain_tile_size(128) == 256 && dem_zoom_delta(128) == 1)
	testing.expect(t, terrain_tile_size(256) == 512 && dem_zoom_delta(256) == 1)
	testing.expect(t, terrain_tile_size(384) == 384 && dem_zoom_delta(384) == 2)
	testing.expect(t, terrain_tile_size(512) == 512 && dem_zoom_delta(512) == 2)
	testing.expect(t, terrain_tile_size(513) == 257 && dem_zoom_delta(513) == 3)
	testing.expect(t, terrain_tile_size(768) == 384 && dem_zoom_delta(768) == 3)
	testing.expect(t, terrain_tile_size(1024) == 512 && dem_zoom_delta(1024) == 3)
	testing.expect(t, terrain_tile_size(0) == 1 && dem_zoom_delta(0) == 1)
}

// The cover of a view of 512 × 512 pixels at `zoom` over the DEM. Free it with
// `terrain_cover_destroy`.
cover_at :: proc(t: ^testing.T, zoom: f64, dem_tile_size: u16, dem_max_zoom: u8) -> Terrain_Cover {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {512, 512})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)
	limits := transform.state.limits
	limits.max_zoom = MAX_ZOOM
	limits_err := transform_set_limits(&transform, limits)
	testing.expectf(t, limits_err == nil, "limits: %v", limits_err)
	center, center_err := mln_style.lat_lng_make(0.0, 0.0)
	testing.expectf(t, center_err == nil, "a location: %v", center_err)
	camera := Camera_Options {
		center = center,
		zoom   = zoom,
	}
	transform_jump_to(&transform, &camera)
	return terrain_cover_make(
		&transform.state.view,
		"dem",
		dem_tile_size,
		mln_style.Range(u8){min = 0, max = dem_max_zoom},
		elevation_ranges_default(),
	)
}

// The highest zoom of the DEM tiles of `cover`.
max_dem_zoom :: proc(cover: ^Terrain_Cover) -> (zoom: u8) {
	for id in cover.dem_tiles {
		zoom = max(zoom, id.canonical.z)
	}
	return
}

// Tiles of twice 384 pixels cover zoom 10.5 at zoom 9 and read the DEM at 8. So
// do those of 384 pixels, at zoom 10.
@(test)
render__terrain__cover__tests__non_power_of_two_dem_preserves_dem_zoom_selection :: proc(t: ^testing.T) {
	testkit.begin(t)
	cover := cover_at(t, 10.5, 384, 14)
	defer terrain_cover_destroy(&cover)
	testing.expect_value(t, cover.tile_size, 384)
	for tile in cover.tiles {
		testing.expect_value(t, tile.id.canonical.z, 10)
	}
	testing.expect_value(t, max_dem_zoom(&cover), 8)
}

// Terrain tiles over a DEM of 512 pixels go down to zoom 23, so that they read
// its zoom 21.
@(test)
render__terrain__cover__tests__high_zoom_view_preserves_deepest_dem_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	cover := cover_at(t, 23.5, 512, 21)
	defer terrain_cover_destroy(&cover)
	for tile in cover.tiles {
		testing.expect_value(t, tile.id.canonical.z, 23)
	}
	testing.expect_value(t, max_dem_zoom(&cover), 21)
}

// The range that culls a tile holds sea level, the DEM tile it reads and those
// of the finer tiles in it, raised.
@(test)
port__render__terrain__cover__a_culling_range_holds_the_finer_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	id :: mln_style.canonical_tile_id_make
	culling_of :: proc(ranges: ^Elevation_Ranges, tile: mln_style.Canonical_Tile_ID) -> Maybe([2]f64) {
		low, high, ok := elevation_ranges_culling_range(ranges, tile)
		return [2]f64{low, high} if ok else nil
	}
	ranges := elevation_ranges_default()
	defer elevation_ranges_destroy(&ranges)
	testing.expect_value(t, culling_of(&ranges, id(0, 0, 0)), nil)
	ranges.exaggeration = 2.0
	elevation_ranges_insert(&ranges, id(0, 0, 0), -10.0, 20.0)
	elevation_ranges_insert(&ranges, id(3, 1, 1), 5.0, 50.0)
	elevation_ranges_insert(&ranges, id(3, 1, 0), -30.0, -20.0)
	testing.expect_value(t, elevation_ranges_len(&ranges), 3)
	// The tile at zoom 0 reads itself, and holds them all.
	testing.expect_value(t, culling_of(&ranges, id(0, 0, 0)), [2]f64{-60.0, 100.0})
	// Two zooms above them, it reads zoom 0's.
	testing.expect_value(t, culling_of(&ranges, id(1, 0, 0)), [2]f64{-60.0, 100.0})
	// It reads its own DEM tile and none finer: no sea level.
	testing.expect_value(t, culling_of(&ranges, id(4, 3, 2)), [2]f64{10.0, 100.0})
	// A tile beside them has only what it reads.
	testing.expect_value(t, culling_of(&ranges, id(1, 1, 0)), [2]f64{-20.0, 40.0})
	// The bounds only widen, though a DEM tile's range changes.
	elevation_ranges_insert(&ranges, id(3, 1, 1), 1.0, 2.0)
	testing.expect_value(t, culling_of(&ranges, id(0, 0, 0)), [2]f64{-60.0, 100.0})
	testing.expect_value(t, culling_of(&ranges, id(4, 3, 2)), [2]f64{2.0, 4.0})
	elevation_ranges_insert(&ranges, id(3, 1, 1), 1.0, 80.0)
	testing.expect_value(t, culling_of(&ranges, id(0, 0, 0)), [2]f64{-60.0, 160.0})

	// Finer ground above sea level leaves room for the sea beside it.
	high := elevation_ranges_default()
	defer elevation_ranges_destroy(&high)
	elevation_ranges_insert(&high, id(0, 0, 0), 10.0, 20.0)
	testing.expect_value(t, range_of(&high, id(0, 0, 0)), [2]f64{10.0, 20.0})
	testing.expect_value(t, culling_of(&high, id(0, 0, 0)), [2]f64{0.0, 20.0})
}

// A cover without the tile under the view's center keeps it, for the camera to
// stand on, and loads its DEM too; a tile loads the DEM tile it reads and a
// coarser one that culls it.
@(test)
port__render__terrain__cover__the_center_and_the_culling_dem_tiles_load :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	center, _ := mln_style.lat_lng_make(10.0, 20.0)
	camera := Camera_Options {
		center = center,
		zoom   = 9.5,
	}
	transform_jump_to(&transform, &camera)
	make_cover :: proc(transform: ^Transform, dem_zooms: mln_style.Range(u8)) -> Terrain_Cover {
		return terrain_cover_make(&transform.state.view, "dem", 256, dem_zooms, elevation_ranges_default())
	}
	cover := make_cover(&transform, mln_style.Range(u8){min = 0, max = 14})
	defer terrain_cover_destroy(&cover)
	testing.expect(t, len(cover.tiles) > 0 && cover.center == nil && !cover.full_globe)
	testing.expect_value(t, cover.tile_size, 512)
	z := cover.tiles[0].id.canonical.z
	testing.expect_value(t, z, 9)
	testing.expect_value(t, len(cover.dem_tiles) >= 2, true)
	testing.expect_value(t, cover.dem_tiles[0].canonical.z, z - 1)
	testing.expect_value(t, cover.dem_tiles[1].canonical.z, CULLING_ZOOM)
	first := mln_style.canonical_tile_id_scaled_to(cover.tiles[0].id.canonical, CULLING_ZOOM)
	testing.expect_value(t, cover.dem_tiles[1].canonical, first)
	for id, i in cover.dem_tiles {
		testing.expect(t, !slice.contains(cover.dem_tiles[:i], id), "each once")
	}

	// A DEM that starts at the tiles' zoom has no coarser one to cull with, and
	// one that starts past it none to read.
	deep := make_cover(&transform, mln_style.Range(u8){min = 9, max = 14})
	defer terrain_cover_destroy(&deep)
	testing.expect(t, len(deep.dem_tiles) > 0)
	for id in deep.dem_tiles {
		testing.expect_value(t, id.canonical.z, 9)
	}
	deeper := make_cover(&transform, mln_style.Range(u8){min = 10, max = 14})
	defer terrain_cover_destroy(&deeper)
	testing.expect_value(t, len(deeper.dem_tiles), 0)

	// One whose tiles read a zoom at or above the culling one loads no other.
	camera.zoom = 4.5
	transform_jump_to(&transform, &camera)
	coarse := make_cover(&transform, mln_style.Range(u8){min = 0, max = 14})
	defer terrain_cover_destroy(&coarse)
	testing.expect(t, len(coarse.dem_tiles) > 0)
	for id in coarse.dem_tiles {
		testing.expect_value(t, id.canonical.z, 3)
	}

	// Ground above the camera culls every tile, but not the one under the center.
	camera.zoom = 9.5
	transform_jump_to(&transform, &camera)
	raised := elevation_ranges_default()
	raised.exaggeration = 1e6
	elevation_ranges_insert(&raised, mln_style.canonical_tile_id_make(0, 0, 0), 9000.0, 9001.0)
	below := terrain_cover_make(&transform.state.view, "dem", 256, mln_style.Range(u8){min = 0, max = 14}, raised)
	defer terrain_cover_destroy(&below)
	testing.expect_value(t, len(below.tiles), 0)
	// 20 degrees east and 10 north: (200 / 360, 0.472) of the world.
	under, kept := below.center.?
	testing.expect(t, kept)
	testing.expect_value(t, under.id.canonical, mln_style.canonical_tile_id_make(9, 284, 241))
	expected := []Data_Tile_ID{data_tile_id_from_zxy(8, 142, 120), data_tile_id_from_zxy(5, 17, 15)}
	testing.expectf(t, slice.equal(below.dem_tiles[:], expected), "%v", below.dem_tiles)

	// In the next copy of the world, it is the same tile.
	params := view_params_make()
	params.size = {512, 512}
	params.pose.center_point = {f64(200.0) / 360.0 + 0.5, f64(241.5) / 512.0 - 0.5}
	params.pose.scale = 700.0
	next := view_make(params)
	defer view_destroy(&next)
	over := elevation_ranges_default()
	over.exaggeration = 1e6
	elevation_ranges_insert(&over, mln_style.canonical_tile_id_make(0, 0, 0), 9000.0, 9001.0)
	beyond := terrain_cover_make(&next, "dem", 256, mln_style.Range(u8){min = 0, max = 14}, over)
	defer terrain_cover_destroy(&beyond)
	under, kept = beyond.center.?
	testing.expect(t, kept && len(beyond.tiles) == 0)
	testing.expect_value(t, under.id.canonical, mln_style.canonical_tile_id_make(9, 284, 241))

	// Without tiles bound, a source that isn't there binds none.
	cover.tiles[0].dem = Terrain_Tile_Dem{cover.dem_tiles[0], DEM_COORDS_OWN}
	terrain_cover_bind(&cover, nil)
	testing.expect(t, cover.tiles[0].dem == nil)
}

// `CULLING_DEM_MAX_ZOOM`, which is private to its file.
CULLING_ZOOM :: u8(5)
