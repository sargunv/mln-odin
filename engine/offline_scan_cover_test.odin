#+test
#+private file
package mln_engine

@(require) import "core:fmt" // feature: sqlite-cache
@(require) import "core:math" // feature: sqlite-cache
@(require) import "core:os" // feature: sqlite-cache
@(require) import "core:slice" // feature: sqlite-cache
@(require) import "core:testing" // feature: sqlite-cache
@(require) import mln_style "mln:style" // feature: sqlite-cache
@(require) import "mln:support" // feature: sqlite-cache
@(require) import "mln:support/testkit" // feature: sqlite-cache
import geo_types "mln:third_party/geo_types"

// Free it with `line_string_destroy`.
//
// Outside the `when` below, where Odin would reject it for sharing the name of
// the package's `line` (gestures_recognizer_test.odin).
line :: proc(coords: [][2]f64) -> geo_types.Line_String(f64) {
	return geo_types.line_string_from_iter(coords)
}

when HAS_CACHE_DATABASE {
	// The cover at zoom `z` of `geom` in tile coordinates. Free it with
	// `scan_cover_destroy`.
	scan_cover_make :: proc(z: u8, geom: ^geo_types.Geometry(f64)) -> Scan_Cover {
		return scan_cover_build(z, geom, {scale = 1})
	}

	// A tile that a `Scan_Cover` gives.
	Cover_Tile :: struct {
		x: i64,
		y: u32,
	}

	// The tiles of `cover`. Takes ownership of `cover`; free the result with
	// `delete`.
	collect_cover :: proc(cover: Scan_Cover) -> []Cover_Tile {
		cover := cover
		defer scan_cover_destroy(&cover)
		tiles := make([dynamic]Cover_Tile)
		for raw_x, y in scan_cover_next(&cover) {
			append(&tiles, Cover_Tile{raw_x, y})
		}
		return tiles[:]
	}

	cn :: proc(z: u8, x, y: u32) -> mln_style.Canonical_Tile_ID {
		return mln_style.canonical_tile_id_make(z, x, y)
	}

	// The polygon of an exterior and its interiors. Takes ownership of each of
	// `rings`; free the result with `polygon_destroy`.
	polygon :: proc(rings: []geo_types.Line_String(f64)) -> geo_types.Polygon(f64) {
		return geo_types.polygon_make(rings[0], slice.clone_to_dynamic(rings[1:]))
	}

	// Appends the tiles of `world` that `geom` covers at zoom `z`.
	append_cover :: proc(
		tiles: ^[dynamic]mln_style.Canonical_Tile_ID,
		geom: ^geo_types.Geometry(f64),
		world: ^mln_style.World_Mapping,
		z: u8,
	) {
		cover := world_cover_make(geom, world, z)
		defer world_cover_destroy(&cover)
		for id in world_cover_next(&cover) {
			append(tiles, id)
		}
	}

	properties_destroy :: proc(properties: ^mln_style.Property_Map) {
		mln_style.sorted_map_destroy(properties)
	}

	// Takes ownership of `geom`; free the result with `delete`.
	cover_lng_lat :: proc(geom: geo_types.Geometry(f64), z: u8) -> []mln_style.Canonical_Tile_ID {
		lng_lat := make([dynamic]mln_style.Feature(f64, mln_style.Property_Map))
		append(&lng_lat, mln_style.feature_make(geom, nil, properties_destroy))
		features := mln_style.features_to_world(lng_lat, &mln_style.mercator)
		defer {
			for &feature in features {
				mln_style.feature_destroy(&feature)
			}
			delete(features)
		}
		tiles := make([dynamic]mln_style.Canonical_Tile_ID)
		if len(features) > 0 {
			if world_geom, ok := &features[0].geometry.?; ok {
				append_cover(&tiles, world_geom, &mln_style.mercator, z)
			}
		}
		return tiles[:]
	}

	@(test)
	offline__scan_cover__tests__a_span_inside_another_keeps_the_outer_end :: proc(t: ^testing.T) {
		testkit.begin(t)
		lines: geo_types.Geometry(f64) = geo_types.Multi_Line_String(f64) {
			slice.clone_to_dynamic(
				[]geo_types.Line_String(f64) {
					geo_types.line_string_from_iter([][2]f64{{0.5, 0.5}, {9.5, 0.5}}),
					geo_types.line_string_from_iter([][2]f64{{2.5, 0.5}, {3.5, 0.5}}),
				},
			),
		}
		defer geo_types.geometry_destroy(&lines)
		tiles := collect_cover(scan_cover_make(4, &lines))
		defer delete(tiles, context.allocator)
		expected := make([dynamic]Cover_Tile)
		defer delete(expected)
		for x in i64(0) ..< 10 {
			append(&expected, Cover_Tile{x, 0})
		}
		testing.expectf(t, slice.equal(tiles, expected[:]), "got %v, want %v", tiles, expected)
	}

	@(test)
	offline__scan_cover__tests__a_span_west_of_the_world_ends_at_its_last_tile :: proc(t: ^testing.T) {
		testkit.begin(t)
		line: geo_types.Geometry(f64) = geo_types.line_string_from_iter([][2]f64{{-5.5, 0.5}, {-3.5, 0.5}})
		defer geo_types.geometry_destroy(&line)
		tiles := collect_cover(scan_cover_make(4, &line))
		defer delete(tiles, context.allocator)
		expected := []Cover_Tile{{-6, 0}, {-5, 0}, {-4, 0}}
		testing.expectf(t, slice.equal(tiles, expected), "got %v, want %v", tiles, expected)
	}

	@(test)
	offline__scan_cover__tests__a_cover_of_a_geometry_lists_the_tiles_it_touches :: proc(t: ^testing.T) {
		testkit.begin(t)
		// Appends the tiles of row `y` whose columns are `first..=last`.
		row :: proc(tiles: ^[dynamic]mln_style.Canonical_Tile_ID, z: u8, y: u32, first, last: u32) {
			for x in first ..= last {
				append(tiles, cn(z, x, y))
			}
		}
		lines_tiles := make([dynamic]mln_style.Canonical_Tile_ID)
		defer delete(lines_tiles)
		row(&lines_tiles, 14, 6333, 2616, 2621)
		row(&lines_tiles, 14, 6335, 2616, 2621)
		Case :: struct {
			what:     string,
			geometry: geo_types.Geometry(f64), // Owned.
			zoom:     u8,
			expected: []mln_style.Canonical_Tile_ID,
		}
		cases := []Case {
			{"a point", geo_types.point_make(f64(-122.5744), 37.6609), 2, {cn(2, 0, 1)}},
			{
				"points",
				geo_types.Multi_Point(f64) {
					geo_types.line_string_into_points(line({{-122.5, 37.76}, {-122.4, 37.76}})),
				},
				20,
				{cn(20, 167_480, 405_351), cn(20, 167_772, 405_351)},
			},
			{
				"a line",
				line(
					{
						{-121.493_682_861_328_12, 38.579_037_146_674_59},
						{-122.442_283_630_371_1, 37.773_157_169_570_695},
					},
				),
				10,
				{
					cn(10, 166, 392),
					cn(10, 165, 393),
					cn(10, 166, 393),
					cn(10, 164, 394),
					cn(10, 165, 394),
					cn(10, 163, 395),
					cn(10, 164, 395),
				},
			},
			{
				"a line crossing the antimeridian",
				line(
					{{-179.933_429_145_813, 38.892_101_707_724_315}, {-180.023_944_854_736_33, 38.892_034_903_118_32}},
				),
				10,
				{cn(10, 1023, 391), cn(10, 0, 391)},
			},
			{
				"lines",
				geo_types.Multi_Line_String(f64) {
					slice.clone_to_dynamic(
						[]geo_types.Line_String(f64) {
							line({{-122.5, 37.76}, {-122.4, 37.76}}),
							line({{-122.5, 37.72}, {-122.4, 37.72}}),
						},
					),
				},
				14,
				lines_tiles[:],
			},
			{
				"an open polygon",
				polygon({line({{1.0, 34.2}, {1.0, 34.4}, {0.5, 34.3}})}),
				10,
				{cn(10, 513, 407), cn(10, 514, 407), cn(10, 513, 408), cn(10, 514, 408)},
			},
			{"a line of one point", line({{1.0, 35.0}}), 16, {}},
			{"a polygon of one point", polygon({line({{1.0, 35.0}})}), 16, {}},
		}
		for c in cases {
			tiles := cover_lng_lat(c.geometry, c.zoom)
			defer delete(tiles, context.allocator)
			testing.expectf(t, slice.equal(c.expected, tiles), "%s: want %v, got %v", c.what, c.expected, tiles)
		}
	}

	@(test)
	offline__scan_cover__tests__a_cover_of_a_polygon_leaves_out_its_holes :: proc(t: ^testing.T) {
		testkit.begin(t)
		europe := line(
			{
				{5.097_656_25, 53.067_626_642_387_374},
				{2.373_046_875, 43.389_081_939_117_496},
				{-4.746_093_75, 48.458_351_882_808_66},
				{-1.494_140_625, 37.090_239_803_072_08},
				{22.587_890_625, 36.244_273_184_939_09},
				{31.640_625, 46.134_170_046_243_26},
				{17.841_796_875, 54.724_620_194_924_5},
				{5.097_656_25, 53.067_626_642_387_374},
			},
		)
		hole := line(
			{
				{19.6875, 49.667_627_822_621_94},
				{22.851_562_5, 43.516_688_535_029_06},
				{13.623_046_875, 45.089_035_564_831_036},
				{16.347_656_25, 39.095_962_936_305_476},
				{5.185_546_875, 41.244_772_343_082_076},
				{8.701_171_874_999_998, 50.233_151_832_472_245},
				{19.6875, 49.667_627_822_621_94},
			},
		)
		asia := line(
			{
				{59.150_390_625, 45.460_130_637_921_004},
				{65.126_953_125, 41.112_468_789_180_88},
				{69.169_921_875, 47.457_808_530_750_31},
				{63.896_484_375, 50.064_191_736_659_104},
				{59.150_390_625, 45.460_130_637_921_004},
			},
		)

		holed := cover_lng_lat(polygon({geo_types.line_string_clone(&europe), hole}), 8)
		defer delete(holed, context.allocator)
		testing.expect(t, slice.contains(holed, cn(8, 134, 87)))
		testing.expect(t, slice.contains(holed, cn(8, 139, 87)))
		testing.expect(t, !slice.contains(holed, cn(8, 136, 87)), "in the hole")

		multi := geo_types.Multi_Polygon(f64) {
			slice.clone_to_dynamic([]geo_types.Polygon(f64){polygon({europe}), polygon({asia})}),
		}
		both := cover_lng_lat(multi, 8)
		defer delete(both, context.allocator)
		testing.expect_value(t, len(both), 424)
		for tile in ([]mln_style.Canonical_Tile_ID{cn(8, 139, 87), cn(8, 136, 87), cn(8, 174, 94)}) {
			testing.expectf(t, slice.contains(both, tile), "%v", tile)
		}
	}

	// Clipping polygons against valid bounds uses the same non-zero winding
	// fill rule as the scanline pass, so concentric same-winding rings stay
	// filled instead of turning into an even-odd hole.
	@(test)
	offline__scan_cover__tests__clipped_same_winding_rings_keep_nonzero_interior :: proc(t: ^testing.T) {
		testkit.begin(t)
		// Outer ring extends past y < 0 to force clipping; inner ring has the
		// same winding direction as the outer ring.
		outer := line({{0.1, -0.1}, {0.9, -0.1}, {0.9, 0.9}, {0.1, 0.9}, {0.1, -0.1}})
		inner := line({{0.3, 0.3}, {0.7, 0.3}, {0.7, 0.7}, {0.3, 0.7}, {0.3, 0.3}})
		poly: geo_types.Geometry(f64) = polygon({outer, inner})
		defer geo_types.geometry_destroy(&poly)
		tiles := make([dynamic]mln_style.Canonical_Tile_ID)
		defer delete(tiles)
		world: mln_style.World_Mapping
		append_cover(&tiles, &poly, &world, 4)
		// Tile (4, 8, 8) lies strictly inside the inner ring [0.3, 0.7]^2 -> [4.8, 11.2]^2.
		testing.expect(
			t,
			slice.contains(tiles[:], cn(4, 8, 8)),
			"interior tile must remain filled under non-zero rule",
		)
	}

	@(test)
	offline__scan_cover__tests__geometry_collection_covers_union_of_members_preserving_fill_semantics :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		pt: geo_types.Geometry(f64) = geo_types.point_make(f64(-122.5744), 37.6609)
		poly: geo_types.Geometry(f64) = polygon(
			{line({{0.0, 0.0}, {45.0, 0.0}, {45.0, 45.0}, {0.0, 45.0}, {0.0, 0.0}})},
		)
		gc := geo_types.Geometry_Collection(f64) {
			geometries = slice.clone_to_dynamic(
				[]geo_types.Geometry(f64){geo_types.geometry_clone(&pt), geo_types.geometry_clone(&poly)},
			),
		}
		tiles := cover_lng_lat(gc, 2)
		defer delete(tiles, context.allocator)
		pt_tiles := cover_lng_lat(pt, 2)
		defer delete(pt_tiles, context.allocator)
		poly_tiles := cover_lng_lat(poly, 2)
		defer delete(poly_tiles, context.allocator)
		expected := slice.concatenate([][]mln_style.Canonical_Tile_ID{pt_tiles, poly_tiles})
		defer delete(expected, context.allocator)
		slice.sort_by_cmp(expected, mln_style.canonical_tile_id_cmp)
		unique := slice.unique(expected)
		testing.expectf(t, slice.equal(tiles, unique), "got %v, want %v", tiles, unique)
	}

	// How `Random_Geometry` spreads its coordinates.
	Mode :: enum {
		Grid, // On sixteenths of the world, its edges and past them.
		Fine,
		Far, // Over many copies of the world.
		Deep, // Within a few tiles of zoom 32.
		Raw, // In tile coordinates.
	}

	// The geometries that the oracle's covers in testdata/offline_scan_cover
	// are of.
	Random_Geometry :: struct {
		state: u64,
		mode:  Mode,
		base:  [2]f64,
		// Whether a line is being made, whose ends may lie far outside.
		huge:  bool,
	}

	random_below :: proc(r: ^Random_Geometry, n: u64) -> u64 {
		r.state = r.state * 6364136223846793005 + 1442695040888963407
		return (r.state >> 33) % n
	}

	random_unit :: proc(r: ^Random_Geometry, axis: int) -> f64 {
		switch r.mode {
		case .Grid:
			return (f64(random_below(r, 33)) - 8.0) / 16.0
		case .Far:
			if axis == 0 {
				return (f64(random_below(r, 641)) - 320.0) / 64.0
			} else {
				return (f64(random_below(r, 4096)) - 1024.0) / 2048.0
			}
		case .Fine:
			return (f64(random_below(r, 4096)) - 1024.0) / 2048.0
		case .Deep:
			return r.base[axis] + (f64(random_below(r, 33)) - 16.0) / 4294967296.0
		case .Raw:
			return (f64(random_below(r, 161)) - 40.0) / 4.0
		}
		return {}
	}

	random_coord :: proc(r: ^Random_Geometry) -> [2]f64 {
		x := random_unit(r, 0)
		y := random_unit(r, 1)
		if r.mode != .Raw {
			switch random_below(r, 400) {
			case 0:
				x = math.nan_f64()
			case 1:
				y = math.INF_F64
			case 2:
				x = math.NEG_INF_F64
			case 3:
				if r.huge && r.mode != .Deep {
					y = 1e300
				}
			case 4:
				if r.huge && r.mode != .Deep {
					y = -1e300
				}
			}
		}
		return {x, y}
	}

	random_line :: proc(r: ^Random_Geometry, most: u64) -> geo_types.Line_String(f64) {
		count := random_below(r, most + 1)
		coords := make([dynamic][2]f64)
		for _ in 0 ..< count {
			append(&coords, random_coord(r))
		}
		return {coords}
	}

	random_polygon :: proc(r: ^Random_Geometry) -> geo_types.Polygon(f64) {
		exterior := random_line(r, 8)
		holes := random_below(r, 3)
		interiors := make([dynamic]geo_types.Line_String(f64))
		for _ in 0 ..< holes {
			append(&interiors, random_line(r, 6))
		}
		return geo_types.polygon_make(exterior, interiors)
	}

	random_geometry :: proc(r: ^Random_Geometry, depth: int) -> geo_types.Geometry(f64) {
		kind := random_below(r, 10 if depth < 2 else 9)
		r.huge = kind < 5
		switch kind {
		case 0:
			return geo_types.Point(f64){random_coord(r)}
		case 1:
			points := make([dynamic]geo_types.Point(f64))
			count := random_below(r, 6)
			for _ in 0 ..< count {
				append(&points, geo_types.Point(f64){random_coord(r)})
			}
			return geo_types.Multi_Point(f64){points}
		case 2:
			start := random_coord(r)
			end := random_coord(r)
			return geo_types.Line(f64){start, end}
		case 3:
			return random_line(r, 8)
		case 4:
			lines := make([dynamic]geo_types.Line_String(f64))
			count := random_below(r, 4)
			for _ in 0 ..< count {
				append(&lines, random_line(r, 6))
			}
			return geo_types.Multi_Line_String(f64){lines}
		case 5:
			a := random_coord(r)
			b := random_coord(r)
			return geo_types.rect_make(a, b)
		case 6:
			a := random_coord(r)
			b := random_coord(r)
			c := random_coord(r)
			return geo_types.Triangle(f64){a, b, c}
		case 7:
			return random_polygon(r)
		case 8:
			polygons := make([dynamic]geo_types.Polygon(f64))
			count := random_below(r, 4)
			for _ in 0 ..< count {
				append(&polygons, random_polygon(r))
			}
			return geo_types.Multi_Polygon(f64){polygons}
		case:
			members := make([dynamic]geo_types.Geometry(f64))
			count := random_below(r, 5)
			for _ in 0 ..< count {
				append(&members, random_geometry(r, depth + 1))
			}
			return geo_types.Geometry_Collection(f64){members}
		}
	}

	// A world of the identity projection, of which only a part is valid.
	limited_world :: proc(wraps: bool) -> mln_style.World_Mapping {
		crs_ := mln_style.crs_identity()
		west, east := -45.0, 45.0
		if wraps {
			west, east = -90.0, 90.0
		}
		crs_.valid_bounds = mln_style.Crs_Bounds{{west, -67.5}, {east, 45.0}}
		crs_.wraps = wraps
		return mapping(crs_)
	}

	// How many tiles a cover has, and the FNV-1a hash of them.
	Cover_Digest :: struct {
		count: int,
		hash:  u64,
	}

	cover_digest_add :: proc(digest: ^Cover_Digest, values: ..u64) {
		digest.count += 1
		for value in values {
			for i in 0 ..< uint(8) {
				digest.hash = (digest.hash ~ (value >> (8 * i) & 0xff)) * 0x100000001b3
			}
		}
	}

	// The covers of random geometries of every kind, valid or not, are the
	// oracle's, tile by tile (testdata/offline_scan_cover/README.md).
	@(test)
	port__offline__scan_cover__covers_what_rust_covers :: proc(t: ^testing.T) {
		testkit.begin(t)
		path := testkit.package_file("testdata/offline_scan_cover/covers.txt")
		golden, read_err := os.read_entire_file(path, context.allocator)
		if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) {
			return
		}
		defer delete(golden)
		worlds := [4]mln_style.World_Mapping{{}, identity(), limited_world(false), limited_world(true)}
		defer for &world in worlds {
			mln_style.world_mapping_destroy(&world)
		}
		random := Random_Geometry {
			state = 1,
		}
		rest := string(golden)
		number := 0
		for line in support.lines_next(&rest) {
			defer number += 1
			random.mode = Mode(random_below(&random, 5))
			z: u8
			switch random.mode {
			case .Grid, .Fine:
				z = u8(random_below(&random, 7))
			case .Far, .Raw:
				z = u8(random_below(&random, 5))
			case .Deep:
				z = 28 + u8(random_below(&random, 7))
				random.base.x = f64(random_below(&random, 17)) / 16.0
				random.base.y = f64(random_below(&random, 17)) / 16.0
			}
			world := &worlds[random_below(&random, 4)]
			geometry := random_geometry(&random, 0)
			defer geo_types.geometry_destroy(&geometry)
			digest := Cover_Digest {
				hash = 0xcbf29ce484222325,
			}
			if random.mode == .Raw {
				cover := scan_cover_make(z, &geometry)
				defer scan_cover_destroy(&cover)
				for x, y in scan_cover_next(&cover) {
					cover_digest_add(&digest, u64(x), u64(y))
					if digest.count == 500 {
						break
					}
				}
			} else {
				cover := world_cover_make(&geometry, world, z)
				defer world_cover_destroy(&cover)
				for id in world_cover_next(&cover) {
					cover_digest_add(&digest, u64(id.z), u64(id.x), u64(id.y))
				}
			}
			got := fmt.tprintf("%d %016x", digest.count, digest.hash)
			if got != line {
				testing.expectf(t, false, "case %d: got %s, want %s: %d %v", number, got, line, z, geometry)
				return
			}
		}
		testing.expect_value(t, number, 2000)
	}

	// A polygon too large for i_overlay's adapter, which an app's region can
	// have, covers nothing.
	@(test)
	port__offline__scan_cover__a_polygon_too_large_to_clip_covers_nothing :: proc(t: ^testing.T) {
		testkit.begin(t)
		poly: geo_types.Geometry(f64) = polygon({line({{0.1, 0.1}, {0.9, 0.1}, {0.5, 1e300}})})
		defer geo_types.geometry_destroy(&poly)
		tiles := make([dynamic]mln_style.Canonical_Tile_ID)
		defer delete(tiles)
		append_cover(&tiles, &poly, &mln_style.mercator, 2)
		testing.expect_value(t, len(tiles), 0)

		// One within the limit is clipped.
		large: geo_types.Geometry(f64) = polygon({line({{0.1, 0.1}, {0.9, 0.1}, {0.5, 1e5}})})
		defer geo_types.geometry_destroy(&large)
		append_cover(&tiles, &large, &mln_style.mercator, 2)
		testing.expect(t, len(tiles) > 0)
	}
}
