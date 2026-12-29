#+test
#+private file
package mln_engine

// feature: sqlite-cache
@(require) import "core:slice"
// feature: sqlite-cache
@(require) import "core:testing"
// feature: sqlite-cache
@(require) import mln_style "mln:style"
// feature: sqlite-cache
@(require) import "mln:support"
// feature: sqlite-cache
@(require) import "mln:support/testkit"
// feature: sqlite-cache
@(require) import geo_types "mln:third_party/geo_types"

when HAS_CACHE_DATABASE {
	// Free it with `offline_region_definition_destroy`.
	box_def :: proc(
		t: ^testing.T,
		south, west, north, east: f64,
		min_zoom, max_zoom: u8,
		loc := #caller_location,
	) -> Offline_Region_Definition {
		south_west, south_west_err := mln_style.lat_lng_make(south, west)
		north_east, north_east_err := mln_style.lat_lng_make(north, east)
		testing.expect(t, south_west_err == nil && north_east_err == nil, loc = loc)
		return Offline_Tile_Pyramid_Region_Definition {
			style_url = "",
			bounds = mln_style.lat_lng_bounds_hull(south_west, north_east),
			min_zoom = f64(min_zoom),
			max_zoom = f64(max_zoom),
			pixel_ratio = 1.0,
			include_ideographs = false,
			allocator = context.allocator,
		}
	}

	// Takes ownership of `geometry`. Free it with
	// `offline_region_definition_destroy`.
	geom_def :: proc(geometry: geo_types.Geometry(f64), z: u8) -> Offline_Region_Definition {
		return Offline_Geometry_Region_Definition {
			style_url = "",
			geometry = geometry,
			min_zoom = f64(z),
			max_zoom = f64(z),
			pixel_ratio = 1.0,
			include_ideographs = false,
			allocator = context.allocator,
		}
	}

	// Free it with `delete`.
	cover_of :: proc(
		t: ^testing.T,
		def: ^Offline_Region_Definition,
		world: ^mln_style.World_Mapping,
		z: u8,
		loc := #caller_location,
	) -> []mln_style.Canonical_Tile_ID {
		in_world := in_world_make(def, world)
		defer in_world_destroy(&in_world)
		tiles := make([dynamic]mln_style.Canonical_Tile_ID)
		cover := in_world_cover(&in_world, z)
		defer in_world_cover_destroy(&cover)
		for id in in_world_cover_next(&cover) {
			append(&tiles, id)
		}
		slice.sort_by_cmp(tiles[:], mln_style.canonical_tile_id_cmp)
		testing.expect_value(t, in_world_count(&in_world, z), u64(len(tiles)), loc)
		return tiles[:]
	}

	same_position :: proc() -> support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64) {
		return {call = proc(env: rawptr, position: [2]f64) -> [2]f64 {return position}}
	}

	Case :: struct {
		label:    string,
		world:    ^mln_style.World_Mapping, // Borrowed: valid during the test.
		def:      Offline_Region_Definition, // Owned.
		z:        u8,
		expected: []mln_style.Canonical_Tile_ID,
	}

	@(test)
	offline__offline_download__in_world_tests__offline_world_cover_respects_wrapping_valid_bounds_and_zoom_limits :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		epsg4326_crs := crs("test:4326", same_position(), same_position(), {-180.0, 90.0}, 360.0)
		epsg4326_crs.valid_bounds = mln_style.Crs_Bounds {
			mln_style.Crs_Point{-180.0, -90.0},
			mln_style.Crs_Point{180.0, 90.0},
		}
		epsg4326_crs.wraps = true
		epsg4326 := mapping(epsg4326_crs)
		defer mln_style.world_mapping_destroy(&epsg4326)

		partial_crs := crs("test:partial", same_position(), same_position(), {0.0, 1.0}, 1.0)
		partial_crs.valid_bounds = mln_style.Crs_Bounds{mln_style.Crs_Point{0.0, 0.5}, mln_style.Crs_Point{0.625, 1.0}}
		partial := mapping(partial_crs)
		defer mln_style.world_mapping_destroy(&partial)

		tile :: mln_style.canonical_tile_id_make
		cases := [?]Case {
			{
				"antimeridian box in wrapping rectangular CRS",
				&epsg4326,
				box_def(t, -90.0, 170.0, 90.0, 190.0, 1, 1),
				1,
				{tile(1, 0, 0), tile(1, 1, 0)},
			},
			{
				"antimeridian line deduplicates wrapped columns",
				&epsg4326,
				geom_def(geo_types.line_string_from_iter([][2]f64{{170.0, 10.0}, {190.0, 10.0}}), 1),
				1,
				{tile(1, 0, 0), tile(1, 1, 0)},
			},
			{
				"point on south valid edge lands in adjacent in-bounds row",
				&epsg4326,
				geom_def(geo_types.point_make(f64(10.0), -90.0), 1),
				1,
				{tile(1, 1, 0)},
			},
			{
				"point on exact column seam wraps cleanly to column 0",
				&epsg4326,
				geom_def(geo_types.point_make(f64(180.0), 10.0), 1),
				1,
				{tile(1, 0, 0)},
			},
			{
				"far world copy canonicalizes without i16 wrap overflow",
				&epsg4326,
				geom_def(geo_types.point_make(f64(32768.0) * 360.0 + 10.0, 10.0), 2),
				2,
				{tile(2, 2, 0)},
			},
			{
				"point outside valid_bounds on straddling tile is clipped out",
				&partial,
				geom_def(geo_types.point_make(f64(0.7), 0.7), 2),
				2,
				{},
			},
		}
		for &case_ in cases {
			defer offline_region_definition_destroy(&case_.def)
			tiles := cover_of(t, &case_.def, case_.world, case_.z)
			defer delete(tiles, context.allocator)
			testing.expectf(t, slice.equal(tiles, case_.expected), "%s: %v", case_.label, tiles)
		}

		// Clipping a concave U-shaped polygon into disconnected pieces must not
		// bridge the intervening columns along the clip boundary.
		u_shape := geo_types.polygon_make(
			geo_types.line_string_from_iter(
				[][2]f64 {
					{0.05, 0.95},
					{0.10, 0.95},
					{0.10, 0.40},
					{0.50, 0.40},
					{0.50, 0.95},
					{0.55, 0.95},
					{0.55, 0.30},
					{0.05, 0.30},
					{0.05, 0.95},
				},
			),
			nil,
		)
		u_def := geom_def(u_shape, 3)
		defer offline_region_definition_destroy(&u_def)
		u_tiles := cover_of(t, &u_def, &partial, 3)
		defer delete(u_tiles, context.allocator)
		bridges := false
		for id in u_tiles {
			bridges ||= id.x != 0 && id.x != 4
		}
		testing.expectf(t, !bridges, "unexpected bridge tiles: %v", u_tiles)
		testing.expect(t, slice.contains(u_tiles[:], tile(3, 0, 0)) && slice.contains(u_tiles[:], tile(3, 4, 0)))

		// Zoom 32 scans an in-bounds point without shift overflow or saturation.
		z32_def := geom_def(geo_types.point_make(f64(10.0), 10.0), 32)
		defer offline_region_definition_destroy(&z32_def)
		z32 := cover_of(t, &z32_def, &epsg4326, 32)
		defer delete(z32, context.allocator)
		if testing.expect_value(t, len(z32), 1) {
			testing.expect(t, z32[0].x > (u32(1) << 31) && z32[0].y < (u32(1) << 31))
		}

		// Multi-zoom tile totals saturate rather than overflowing across zooms
		// 31..=32.
		identity_crs := support.arc_create(mln_style.crs_identity(), mln_style.crs_destroy)
		identity_world := mln_style.world_mapping_make(identity_crs)
		defer mln_style.world_mapping_destroy(&identity_world)
		full := box_def(t, -90.0, -90.0, 90.0, 90.0, 31, 32)
		defer offline_region_definition_destroy(&full)
		testing.expect_value(
			t,
			tile_count(&full, &identity_world, false, 512, mln_style.Range(u8){min = 31, max = 32}),
			max(u64),
		)
	}
}
