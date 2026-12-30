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

// A cover of `tiles`, which bind no DEM, of the source "dem" with no center.
// Free it with `terrain_cover_destroy`.
cover_over :: proc(tiles: []Terrain_Tile, full_globe := false) -> Terrain_Cover {
	return Terrain_Cover {
		source_id = strings.clone("dem"),
		tile_size = 512,
		tiles = slice.clone_to_dynamic(tiles),
		center = nil,
		dem_tiles = make([dynamic]Data_Tile_ID),
		ranges = elevation_ranges_default(),
		world = {},
		full_globe = full_globe,
		allocator = context.allocator,
	}
}

// The ground of a cover of `tiles`, raised by `exaggeration`. Release it with
// `support.arc_release`.
ground_over :: proc(tiles: []Terrain_Tile, exaggeration: f32 = 1.0, full_globe := false) -> ^Terrain_Elevation {
	cover := cover_over(tiles, full_globe)
	defer terrain_cover_destroy(&cover)
	return terrain_elevation_create(&cover, nil, dem_unpack_of(mln_style.Raster_Encoding_Terrarium{}), exaggeration)
}

flat_tile :: proc(z: u8, x, y: u32) -> Terrain_Tile {
	return Terrain_Tile{id = overscaled_tile_id_make(z, 0, mln_style.canonical_tile_id_make(z, x, y))}
}

expect_height :: proc(
	t: ^testing.T,
	height: f64,
	found: bool,
	expected: Maybe(f64),
	what := "",
	at := f64(0),
	loc := #caller_location,
) {
	actual: Maybe(f64) = height if found else nil
	testing.expectf(t, actual == expected, "%s %v: expected %v, got %v", what, at, expected, actual, loc = loc)
}

// Checks that the stamps of `a` and `b` for `tile` and `bounds` are equal, or
// with `equal` false that they aren't.
expect_stamps :: proc(
	t: ^testing.T,
	a, b: ^Terrain_Elevation,
	tile: Unwrapped_Tile_ID,
	bounds: [2][2]i16,
	equal: bool,
	message: string,
	loc := #caller_location,
) {
	stamp_a := terrain_elevation_tile_stamp(a, tile, bounds)
	defer tile_ground_stamp_destroy(&stamp_a)
	stamp_b := terrain_elevation_tile_stamp(b, tile, bounds)
	defer tile_ground_stamp_destroy(&stamp_b)
	testing.expect(t, tile_ground_stamp_equal(&stamp_a, &stamp_b) == equal, message, loc = loc)
}

// A point in a world copy past the range of the tiles' wraps has no
// surface, though a tile of the last copy in range drew: no copy of
// the point's stands in for it.
@(test)
render__terrain__elevation__tests__a_point_in_a_copy_past_the_wraps_has_no_surface :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile :: proc(wrap: i16) -> Terrain_Tile {
		return Terrain_Tile{id = overscaled_tile_id_make(0, wrap, mln_style.canonical_tile_id_make(0, 0, 0))}
	}
	ground := ground_over({tile(max(i16)), tile(min(i16))})
	defer support.arc_release(ground)
	for copy_ in ([2]i16{max(i16), min(i16)}) {
		expect_height(t, elevation_surface_at(&ground.elevation, {f64(copy_) + 0.5, 0.5}), 0.0, "copy", f64(copy_))
	}
	for x in ([4]f64{f64(max(i16)) + 1.5, 1e12, f64(min(i16)) - 0.5, -1e12}) {
		expect_height(t, elevation_surface_at(&ground.elevation, {x, 0.5}), nil, "x", x)
	}
}

// A tile drawn flat before any DEM loaded has a surface, at sea level,
// but no clearance.
@(test)
render__terrain__elevation__tests__a_flat_tile_s_surface_is_not_loaded :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := ground_over({flat_tile(0, 0, 0)})
	defer support.arc_release(ground)
	expect_height(t, elevation_surface_at(&ground.elevation, {0.5, 0.5}), 0.0)
	expect_height(t, elevation_clearance_at(&ground.elevation, {0.5, 0.5}), nil)
}

// The clearance reads the finest DEM data held at a point, though the
// tile drawn there drew flat.
@(test)
render__terrain__elevation__tests__the_clearance_reads_the_finest_dem_held :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := ground_over({flat_tile(0, 0, 0)})
	defer support.arc_release(ground)
	// Terrarium heights everywhere in a DEM of 4 pixels a side (with a 2-pixel border).
	dem :: proc(red, green: u8, id: u64) -> Terrain_Elevation_Clearance {
		texels := make([dynamic]u8, 0, 8 * 8 * 4)
		for _ in 0 ..< 8 * 8 {
			append(&texels, red, green, 0, 255)
		}
		image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
			size = {8, 8},
			data = texels,
		}
		return {mln_style.shared_premultiplied_image_create(image), 4, id}
	}
	ground.clearance[mln_style.canonical_tile_id_make(1, 0, 0)] = dem(131, 232, 1)
	ground.clearance[mln_style.canonical_tile_id_make(2, 0, 0)] = dem(135, 208, 2)
	clear(&ground.clearance_zooms)
	append(&ground.clearance_zooms, 2, 1)
	expect_height(t, elevation_clearance_at(&ground.elevation, {0.1, 0.1}), 2000.0)
	expect_height(t, elevation_clearance_at(&ground.elevation, {0.4, 0.4}), 1000.0)
	expect_height(t, elevation_clearance_at(&ground.elevation, {0.6, 0.6}), nil)
	expect_height(t, elevation_surface_at(&ground.elevation, {0.1, 0.1}), 0.0)
	// In the finer tile, at about (0.08, 0.22) of the world.
	location, err := mln_style.lat_lng_make(70.0, -150.0)
	testing.expectf(t, err == nil, "a location: %v", err)
	expect_height(t, elevation_ground_at(&ground.elevation, location), 2000.0)
	expect_height(t, elevation_at(&ground.elevation, location), 0.0)
}

// `tile_ground_height` and `tile_ground_visibility` handle maximum
// canonical zoom 32 without overflowing 32-bit tile-count shifts.
@(test)
render__terrain__elevation__tests__tile_ground_at_zoom_32_does_not_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := ground_over({flat_tile(0, 0, 0)})
	defer support.arc_release(ground)
	middle := u32(1) << 31
	z32_center := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(32, middle, middle)}
	tile_ground := Tile_Ground {
		ground = ground,
		tile   = z32_center,
	}
	testing.expect_value(t, tile_ground_height(&tile_ground, {0.0, 0.0}), 0.0)

	state := transform_state_default()
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {256, 256})
	view := &state.view
	vis := tile_ground_visibility(&tile_ground, view, {0.0, 0.0}, 0.0)
	testing.expectf(t, support.is_finite(vis) && 0.0 <= vis && vis <= 1.0, "unexpected visibility %v", vis)
}

// `terrain_elevation_tile_stamp` depends only on the drawn terrain tiles
// overlapping the queried tile's point bounds, ignoring unrelated terrain tiles
// entering or leaving the cover and cover ordering changes.
@(test)
render__terrain__elevation__tests__tile_stamp_ignores_unrelated_terrain_tiles_and_detects_overlapping_changes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	target := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(2, 0, 0)}
	bounds := [2][2]i16{{0, 0}, {8192, 8192}}

	g1 := ground_over({flat_tile(2, 0, 0)})
	defer support.arc_release(g1)
	g2 := ground_over({flat_tile(2, 3, 3), flat_tile(2, 0, 0)})
	defer support.arc_release(g2)
	g3 := ground_over({flat_tile(2, 0, 0), flat_tile(2, 1, 0)})
	defer support.arc_release(g3)
	g4 := ground_over({flat_tile(2, 0, 0)}, exaggeration = 2.0)
	defer support.arc_release(g4)

	expect_stamps(t, g1, g2, target, bounds, true, "unrelated tile keeps stamp")
	expect_stamps(t, g1, g3, target, bounds, false, "adjacent tile on edge changes stamp")
	expect_stamps(t, g1, g4, target, bounds, false, "exaggeration changes stamp")
}

// On the full globe, a tile's buffer that crosses the antimeridian depends
// on the wrap-0 terrain tile on the far side of the seam.
@(test)
render__terrain__elevation__tests__tile_stamp_on_full_globe_matches_across_antimeridian :: proc(t: ^testing.T) {
	testkit.begin(t)
	target := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(2, 0, 0)}
	buffered := [2][2]i16{{-64, 0}, {8192, 8192}}
	g1 := ground_over({flat_tile(2, 0, 0)}, full_globe = true)
	defer support.arc_release(g1)
	g2 := ground_over({flat_tile(2, 0, 0), flat_tile(2, 3, 0)}, full_globe = true)
	defer support.arc_release(g2)
	expect_stamps(t, g1, g2, target, buffered, false, "tile across antimeridian overlaps west buffer")
}

// The Terrarium texel of `meters`.
encode_terrarium :: proc(meters: f32) -> [4]u8 {
	v := support.clamp_nan(meters + 32768.0, 0.0, 65535.99)
	r := support.saturating_cast(u8, math.floor(v / 256.0))
	g := support.saturating_cast(u8, math.floor(math.mod(v, 256.0)))
	b := support.saturating_cast(u8, math.floor((v - math.floor(v)) * 256.0))
	return {r, g, b, 255}
}

// The Terrarium DEM of `pixels`, `dim` a side. Takes ownership of `pixels`.
// Free it with `dem_data_destroy`.
dem_of :: proc(t: ^testing.T, dim: int, pixels: [dynamic]u8) -> DEM_Data {
	size := mln_style.Size{u32(dim), u32(dim)}
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = size,
		data = pixels,
	}
	defer mln_style.bitmap_image_destroy(&image)
	dem, err := dem_data_make(&image, mln_style.Raster_Encoding_Terrarium{})
	testing.expectf(t, err == nil, "valid DEM: %v", err)
	return dem
}

// `terrain_elevation_range_in_world_box` scans the DEM texels covering a partial
// overlap so an interior peak is captured conservatively while distant peaks
// outside the queried box do not inflate the elevation range.
@(test)
render__terrain__elevation__tests__range_in_world_box_captures_interior_peak_and_excludes_distant_peak :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	dim := 16
	pixels := make([dynamic]u8, dim * dim * 4)
	for y in 0 ..< dim {
		for x in 0 ..< dim {
			// Interior hill at (4, 4) = 500 m; distant peak at (14, 14) = 3000 m; valley = 100 m.
			h: f32
			if x == 4 && y == 4 {
				h = 500.0
			} else if x == 14 && y == 14 {
				h = 3000.0
			} else {
				h = 100.0
			}
			start := (y * dim + x) * 4
			texel := encode_terrarium(h)
			copy(pixels[start:start + 4], texel[:])
		}
	}
	dem := dem_of(t, dim, pixels)
	defer dem_data_destroy(&dem)
	id := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
	min_, max_ := dem_data_range(&dem)
	drawn_dem := Drawn_Dem {
		id       = overscaled_tile_id_data_id(id),
		image    = support.arc_clone(dem.image),
		image_id = dem.image_id,
		dim      = u32(dim),
		coords   = DEM_COORDS_OWN,
		min      = min_,
		max      = max_,
	}
	ground := terrain_elevation_of_drawn(
		slice.clone_to_dynamic([]Drawn_Tile{{id = id, dem = drawn_dem, flat_at = nil, drawn = true}}),
		dem_unpack_of(mln_style.Raster_Encoding_Terrarium{}),
		1.0,
		{},
		false,
	)
	defer support.arc_release(ground)

	// Query box over the northwest quadrant [0.0..0.5, 0.0..0.5] contains the
	// 500 m interior hill (even though its edges and center are 100 m) and
	// excludes the 3000 m distant peak at (14, 14).
	lo, hi, overlaps := terrain_elevation_range_in_world_box(ground, 0.0, 0.0, 0.5, 0.5)
	testing.expect(t, overlaps, "overlaps tile")
	testing.expectf(t, abs(lo - 100.0) < 1.0, "expected valley floor ~100 m, got %v", lo)
	testing.expectf(t, abs(hi - 500.0) < 1.0, "expected interior peak ~500 m, got %v", hi)

	// Full-tile query returns the complete range including the 3000 m peak.
	full_lo, full_hi, full_overlaps := terrain_elevation_range_in_world_box(ground, 0.0, 0.0, 1.0, 1.0)
	testing.expect(t, full_overlaps, "overlaps tile")
	testing.expectf(t, abs(full_lo - 100.0) < 1.0, "expected full lo ~100 m, got %v", full_lo)
	testing.expectf(t, abs(full_hi - 3000.0) < 1.0, "expected full hi ~3000 m, got %v", full_hi)
}

// An 8 by 8 DEM of a slope that starts at `bias` meters. Free it with
// `dem_data_destroy`.
make_dem :: proc(t: ^testing.T, bias: f32) -> DEM_Data {
	dim := 8
	pixels := make([dynamic]u8, dim * dim * 4)
	for y in 0 ..< dim {
		for x in 0 ..< dim {
			h := bias + f32(x) * 20.0 + f32(y) * 35.0
			start := (y * dim + x) * 4
			texel := encode_terrarium(h)
			copy(pixels[start:start + 4], texel[:])
		}
	}
	return dem_of(t, dim, pixels)
}

// The tile `tz`, `tx`, `ty` as drawn with `dem`, the DEM of `dem_id`, itself or
// its ancestor, through its canonical coordinates. It holds a reference to the
// DEM's image.
drawn_over :: proc(tz: u8, tx, ty: u32, dem_id: mln_style.Canonical_Tile_ID, dem: ^DEM_Data) -> Drawn_Tile {
	dz := tz - dem_id.z
	scale := 1.0 / f32(u32(1) << dz)
	mask := (u32(1) << dz) - 1
	coords := Dem_Coords {
		scale  = scale,
		offset = {f32(tx & mask) * scale, f32(ty & mask) * scale},
	}
	min_, max_ := dem_data_range(dem)
	return Drawn_Tile {
		id = overscaled_tile_id_make(tz, 0, mln_style.canonical_tile_id_make(tz, tx, ty)),
		dem = Drawn_Dem {
			id = data_tile_id_make(dem_id.z, dem_id),
			image = support.arc_clone(dem.image),
			image_id = dem.image_id,
			dim = u32(dem.dim),
			coords = coords,
			min = min_,
			max = max_,
		},
		flat_at = nil,
		drawn = true,
	}
}

// The ground of `tiles`, whose DEM references it takes over. Release it with
// `support.arc_release`.
build :: proc(tiles: []Drawn_Tile) -> ^Terrain_Elevation {
	return terrain_elevation_of_drawn(
		slice.clone_to_dynamic(tiles),
		dem_unpack_of(mln_style.Raster_Encoding_Terrarium{}),
		1.1,
		{},
		false,
	)
}

build_globe :: proc(tiles: []Drawn_Tile, encoding: mln_style.Raster_Encoding) -> ^Terrain_Elevation {
	return terrain_elevation_of_drawn(slice.clone_to_dynamic(tiles), dem_unpack_of(encoding), 1.0, {}, true)
}

// Makes `dem`, the DEM of `id`, the one that `ground`'s clearance holds.
set_clearance :: proc(ground: ^Terrain_Elevation, id: mln_style.Canonical_Tile_ID, dem: ^DEM_Data) {
	ground.clearance[id] = {support.arc_clone(dem.image), u32(dem.dim), dem.image_id}
	clear(&ground.clearance_zooms)
	append(&ground.clearance_zooms, id.z)
}

// Checks that a sampler of `ground` under `tile` within `bounds` gives the
// heights of `tile_ground_height` at `points`.
expect_sampler_matches :: proc(
	t: ^testing.T,
	ground: ^Terrain_Elevation,
	tile: Unwrapped_Tile_ID,
	bounds: [2][2]i16,
	points: [][2]i16,
	message: string,
	loc := #caller_location,
) {
	tg := Tile_Ground {
		ground = ground,
		tile   = tile,
	}
	sampler := tile_ground_sampler(&tg, bounds)
	defer tile_ground_sampler_destroy(&sampler)
	for pt in points {
		expected := tile_ground_height(&tg, ([2]f32)(pt))
		actual := tile_ground_sampler_height(&sampler, pt)
		testing.expectf(
			t,
			abs(actual - expected) < 1e-3,
			"%s mismatch at %v: %v vs %v",
			message,
			pt,
			actual,
			expected,
			loc = loc,
		)
	}
}

// Terrain mesh splits/merges over the same canonical DEM(s) keep
// `terrain_elevation_tile_stamp` unchanged, while DEM content changes or finer
// DEMs invalidate it; `Tile_Ground_Sampler` matches `tile_ground_height`.
@(test)
render__terrain__elevation__tests__tile_stamp_and_sampler_collapse_mesh_lod_over_same_dems :: proc(t: ^testing.T) {
	testkit.begin(t)
	dem_a := make_dem(t, 100.0)
	defer dem_data_destroy(&dem_a)
	dem_a_updated := make_dem(t, 200.0)
	defer dem_data_destroy(&dem_a_updated)
	dem_b := make_dem(t, 500.0)
	defer dem_data_destroy(&dem_b)
	dem_a_id := mln_style.canonical_tile_id_make(12, 654, 1583)
	dem_b_id := mln_style.canonical_tile_id_make(12, 655, 1583)

	// Coarse z16 vs split z17 terrain tiles all reading dem_a.
	g_coarse := build(
		{
			drawn_over(16, 10478, 25334, dem_a_id, &dem_a),
			drawn_over(16, 10478, 25335, dem_a_id, &dem_a),
			drawn_over(16, 10479, 25334, dem_a_id, &dem_a),
			drawn_over(16, 10479, 25335, dem_a_id, &dem_a),
		},
	)
	defer support.arc_release(g_coarse)
	g_split := build(
		{
			drawn_over(16, 10478, 25334, dem_a_id, &dem_a),
			drawn_over(16, 10478, 25335, dem_a_id, &dem_a),
			drawn_over(17, 20958, 50668, dem_a_id, &dem_a),
			drawn_over(17, 20959, 50668, dem_a_id, &dem_a),
			drawn_over(17, 20958, 50669, dem_a_id, &dem_a),
			drawn_over(17, 20959, 50669, dem_a_id, &dem_a),
			drawn_over(16, 10479, 25335, dem_a_id, &dem_a),
		},
	)
	defer support.arc_release(g_split)
	g_changed := build(
		{
			drawn_over(16, 10478, 25334, dem_a_id, &dem_a_updated),
			drawn_over(16, 10478, 25335, dem_a_id, &dem_a_updated),
			drawn_over(16, 10479, 25334, dem_a_id, &dem_a_updated),
			drawn_over(16, 10479, 25335, dem_a_id, &dem_a_updated),
		},
	)
	defer support.arc_release(g_changed)

	tile := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(17, 20957, 50669)}
	bounds := [2][2]i16{{-256, -256}, {8448, 8448}}
	expect_stamps(t, g_coarse, g_split, tile, bounds, true, "mesh LOD split over same DEM keeps stamp")
	expect_stamps(t, g_coarse, g_changed, tile, bounds, false, "new DEM image_id invalidates stamp")

	expect_sampler_matches(
		t,
		g_split,
		tile,
		bounds,
		{{-256, -256}, {0, 0}, {100, 200}, {4096, 4096}, {8192, 8192}, {8448, 8448}},
		"single-DEM",
	)

	// Tile straddling the seam between dem_a (x=654) and dem_b (x=655).
	seam_tile := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(17, 20959, 50669)}
	g_seam_1 := build(
		{
			drawn_over(16, 10479, 25334, dem_a_id, &dem_a),
			drawn_over(16, 10479, 25335, dem_a_id, &dem_a),
			drawn_over(16, 10480, 25334, dem_b_id, &dem_b),
			drawn_over(16, 10480, 25335, dem_b_id, &dem_b),
		},
	)
	defer support.arc_release(g_seam_1)
	g_seam_2 := build(
		{
			drawn_over(17, 20958, 50668, dem_a_id, &dem_a),
			drawn_over(17, 20959, 50668, dem_a_id, &dem_a),
			drawn_over(17, 20958, 50669, dem_a_id, &dem_a),
			drawn_over(17, 20959, 50669, dem_a_id, &dem_a),
			drawn_over(16, 10479, 25335, dem_a_id, &dem_a),
			drawn_over(16, 10480, 25334, dem_b_id, &dem_b),
			drawn_over(16, 10480, 25335, dem_b_id, &dem_b),
		},
	)
	defer support.arc_release(g_seam_2)
	expect_stamps(
		t,
		g_seam_1,
		g_seam_2,
		seam_tile,
		bounds,
		true,
		"mesh LOD split over same pair of disjoint DEMs keeps stamp",
	)
	expect_sampler_matches(
		t,
		g_seam_2,
		seam_tile,
		bounds,
		{{-256, 0}, {0, 0}, {4096, 4096}, {8191, 4096}, {8192, 4096}, {8448, 8448}},
		"multi-DEM",
	)

	// Partial coverage (NE corner uncovered): mesh split inside covered area
	// still keeps the stamp equal, and boxed sampler matches uncovered 0.0.
	g_partial_1 := build(
		{
			drawn_over(16, 10478, 25334, dem_a_id, &dem_a),
			drawn_over(16, 10478, 25335, dem_a_id, &dem_a),
			drawn_over(17, 20958, 50669, dem_a_id, &dem_a),
			drawn_over(17, 20958, 50670, dem_a_id, &dem_a),
		},
	)
	defer support.arc_release(g_partial_1)
	g_partial_2 := build(
		{
			drawn_over(16, 10478, 25334, dem_a_id, &dem_a),
			drawn_over(17, 20956, 50670, dem_a_id, &dem_a),
			drawn_over(17, 20957, 50670, dem_a_id, &dem_a),
			drawn_over(17, 20956, 50671, dem_a_id, &dem_a),
			drawn_over(17, 20957, 50671, dem_a_id, &dem_a),
			drawn_over(17, 20958, 50669, dem_a_id, &dem_a),
			drawn_over(17, 20958, 50670, dem_a_id, &dem_a),
		},
	)
	defer support.arc_release(g_partial_2)
	expect_stamps(t, g_partial_1, g_partial_2, tile, bounds, true, "partial cover mesh split keeps stamp")
	expect_stamps(t, g_partial_1, g_coarse, tile, bounds, false, "filling uncovered corner invalidates stamp")
	expect_sampler_matches(
		t,
		g_partial_2,
		tile,
		bounds,
		{{-256, -256}, {4096, 4096}, {8448, -256}, {8448, 4096}, {8448, 8448}},
		"partial",
	)

	// With the same DEM loaded in `clearance`, frustum-culled corners
	// resolve to that DEM rather than `Uncovered` / 0 m, so stamps stay
	// invariant and the sampler collapses to the single-DEM fast path.
	g_partial_clearance := build(
		{
			drawn_over(16, 10478, 25334, dem_a_id, &dem_a),
			drawn_over(16, 10478, 25335, dem_a_id, &dem_a),
			drawn_over(17, 20958, 50669, dem_a_id, &dem_a),
			drawn_over(17, 20958, 50670, dem_a_id, &dem_a),
		},
	)
	defer support.arc_release(g_partial_clearance)
	set_clearance(g_partial_clearance, dem_a_id, &dem_a)
	expect_stamps(
		t,
		g_partial_clearance,
		g_coarse,
		tile,
		bounds,
		true,
		"clearance DEM keeps stamp stable when neighbor terrain tile is frustum-culled",
	)
	culled_corner := [2]i16{8448, -256}
	tg_coarse := Tile_Ground {
		ground = g_coarse,
		tile   = tile,
	}
	expected_corner := tile_ground_height(&tg_coarse, {8448.0, -256.0})
	tg_clearance := Tile_Ground {
		ground = g_partial_clearance,
		tile   = tile,
	}
	testing.expect_value(t, tile_ground_height(&tg_clearance, {8448.0, -256.0}), expected_corner)
	corner_sampler := tile_ground_sampler(&tg_clearance, bounds)
	defer tile_ground_sampler_destroy(&corner_sampler)
	testing.expect(t, abs(tile_ground_sampler_height(&corner_sampler, culled_corner) - expected_corner) < 1e-3)

	// Coarse z0 standing tile with a single fine z14 clearance DEM stays
	// bounded to the loaded DEM's edges rather than subdividing all z14 tiles.
	z0_tile := Unwrapped_Tile_ID{0, mln_style.canonical_tile_id_make(0, 0, 0)}
	z14_dem := mln_style.canonical_tile_id_make(14, 2616, 6332)
	g_coarse_with_fine_dem := build({})
	defer support.arc_release(g_coarse_with_fine_dem)
	set_clearance(g_coarse_with_fine_dem, z14_dem, &dem_a)
	coarse_stamp := terrain_elevation_tile_stamp(g_coarse_with_fine_dem, z0_tile, {{0, 0}, {8192, 8192}})
	defer tile_ground_stamp_destroy(&coarse_stamp)
	switch &coverage in coarse_stamp.coverage {
	case Surface_Grid:
		testing.expectf(t, len(coverage.cells) <= 16, "unexpected grid size: %d", len(coverage.cells))
	case Stamp_Coverage_Drawn:
		testing.expectf(t, false, "expected bounded grid, got %v", coverage)
	}

	// On full globe, `terrain_elevation_tile_stamp` tracks overlapping clearance
	// DEMs so loading or updating a fallback DEM invalidates cached heights.
	g_globe_bare := build_globe({drawn_over(16, 10478, 25334, dem_a_id, &dem_a)}, dem_a.encoding)
	defer support.arc_release(g_globe_bare)
	g_globe_clearance := build_globe({drawn_over(16, 10478, 25334, dem_a_id, &dem_a)}, dem_a.encoding)
	defer support.arc_release(g_globe_clearance)
	set_clearance(g_globe_clearance, dem_a_id, &dem_a)
	g_globe_updated := build_globe({drawn_over(16, 10478, 25334, dem_a_id, &dem_a)}, dem_a.encoding)
	defer support.arc_release(g_globe_updated)
	set_clearance(g_globe_updated, dem_a_id, &dem_b)
	expect_stamps(
		t,
		g_globe_bare,
		g_globe_clearance,
		tile,
		bounds,
		false,
		"full-globe stamp detects added clearance DEM",
	)
	expect_stamps(
		t,
		g_globe_clearance,
		g_globe_updated,
		tile,
		bounds,
		false,
		"full-globe stamp detects updated clearance DEM",
	)
}

// Tests against an oracle, the program whose results the hashes here are of.
// Each draws the pseudo-random grounds that it drew, in its order, and
// compares, per function, the hash of the results' bits.

// The generator of what the oracle draws too.
Rng :: distinct u64

RNG_SEED :: Rng(0x1234_5678_9abc_def1)

rng_next :: proc(r: ^Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

rng_below :: proc(r: ^Rng, n: u64) -> int {
	return int((rng_next(r) >> 20) % n)
}

rng_f64 :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	unit := f64(rng_next(r) >> 11) / f64(u64(1) << 53)
	return lo + unit * (hi - lo)
}

// FNV-1a of a function's results.
Hash :: distinct u64

HASH_START :: Hash(0xcbf29ce484222325)

hash_u64 :: proc(h: ^Hash, value: u64) {
	for i in uint(0) ..< 8 {
		h^ = (h^ ~ Hash(value >> (8 * i) & 0xff)) * 0x100000001b3
	}
}

// Every NaN hashes alike.
hash_f64 :: proc(h: ^Hash, value: f64) {
	hash_u64(h, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
}

hash_maybe :: proc(h: ^Hash, value: f64, ok: bool) {
	hash_u64(h, u64(ok))
	hash_f64(h, value if ok else 0.0)
}

hash_canonical :: proc(h: ^Hash, id: mln_style.Canonical_Tile_ID) {
	hash_u64(h, u64(id.z))
	hash_u64(h, u64(id.x))
	hash_u64(h, u64(id.y))
}

hash_range :: proc(h: ^Hash, low, high: f64, ok: bool) {
	hash_maybe(h, low, ok)
	hash_maybe(h, high, ok)
}

expect_hash :: proc(t: ^testing.T, name: string, got, expected: Hash, loc := #caller_location) {
	testing.expectf(t, testkit.golden_hash(got, expected), "%s: got %#16x, not %#16x", name, got, expected, loc = loc)
}

// The part of a DEM tile that a `Drawn_Dem` holds.
Random_Dem :: struct {
	image: ^mln_style.Shared_Premultiplied_Image, // Strong.
	dim:   u32,
	min:   f32,
	max:   f32,
}

random_dem :: proc(r: ^Rng) -> Random_Dem {
	dim := 1 + u32(rng_below(r, 8))
	side := dim + 4
	data := make([dynamic]u8, side * side * 4)
	for &byte_ in data {
		byte_ = u8(rng_next(r) >> 24 & 0xff)
	}
	min_ := f32(rng_f64(r, -500.0, 500.0))
	max_ := min_ + f32(rng_f64(r, 0.0, 3000.0))
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {side, side},
		data = data,
	}
	return {mln_style.shared_premultiplied_image_create(image), dim, min_, max_}
}

// A tile up to `depth` - 1 zooms below `base`, in it or beside it.
random_near_tile :: proc(r: ^Rng, base: mln_style.Canonical_Tile_ID, depth: u64) -> mln_style.Canonical_Tile_ID {
	dz := u8(rng_below(r, depth))
	z := base.z + dz
	x := (base.x << dz) + u32(rng_below(r, u64(1) << dz))
	y := (base.y << dz) + u32(rng_below(r, u64(1) << dz))
	if rng_below(r, 4) == 0 {
		x = (x + 1) & ((u32(1) << z) - 1)
	}
	return mln_style.canonical_tile_id_make(z, x, y)
}

random_wrap :: proc(r: ^Rng) -> i16 {
	if rng_below(r, 6) == 0 {
		return i16(rng_below(r, 3)) - 1
	}
	return 0
}

// Mercator's mapping, or that of a registered projection whose valid bounds
// are part of its square. Free it with `mln_style.world_mapping_destroy`.
random_mapping :: proc(r: ^Rng) -> mln_style.World_Mapping {
	if rng_below(r, 5) != 0 {
		return {}
	}
	identity := mln_style.crs_identity()
	identity.valid_bounds = {
		min = mln_style.Crs_Point{-60.0, -70.0},
		max = mln_style.Crs_Point{80.0, 40.0},
	}
	return mln_style.world_mapping_make(support.arc_create(identity, mln_style.crs_destroy))
}

random_base_tile :: proc(r: ^Rng) -> mln_style.Canonical_Tile_ID {
	z := u8(rng_below(r, 7))
	x := u32(rng_below(r, u64(1) << z))
	y := u32(rng_below(r, u64(1) << z))
	return mln_style.canonical_tile_id_make(z, x, y)
}

// Release it with `support.arc_release`.
random_ground :: proc(r: ^Rng, base: mln_style.Canonical_Tile_ID) -> ^Terrain_Elevation {
	encoding: mln_style.Raster_Encoding
	switch rng_below(r, 3) {
	case 0:
		encoding = mln_style.Raster_Encoding_Mapbox{}
	case 1:
		encoding = mln_style.Raster_Encoding_Terrarium{}
	case:
		red_factor := f32(rng_f64(r, 0.0, 300.0))
		green_factor := f32(rng_f64(r, 0.0, 2.0))
		encoding = mln_style.Raster_Encoding_Custom {
			red_factor   = red_factor,
			green_factor = green_factor,
			blue_factor  = 0.01,
			base_shift   = 30000.0,
		}
	}
	exaggeration := f32(rng_f64(r, -0.5, 3.0))
	world := random_mapping(r)
	full_globe := rng_below(r, 4) == 0
	dem_count := 1 + rng_below(r, 3)
	dem_list: [3]Random_Dem
	dems := dem_list[:dem_count]
	for &dem in dems {
		dem = random_dem(r)
	}
	defer for dem in dems {
		support.arc_release(dem.image)
	}
	count := rng_below(r, 7)
	tiles := make([dynamic]Drawn_Tile, 0, count)
	for i in 0 ..< count {
		tile := random_near_tile(r, base, 4)
		drawn := Drawn_Tile {
			id    = overscaled_tile_id_make(tile.z, random_wrap(r), tile),
			drawn = true,
		}
		at := rng_below(r, u64(dem_count + 1))
		if at < dem_count {
			dem := dems[at]
			up := min(u8(rng_below(r, 3)), tile.z)
			scale := 1.0 / f32(u32(1) << up)
			mask := (u32(1) << up) - 1
			coords := Dem_Coords {
				scale  = scale,
				offset = {f32(tile.x & mask) * scale, f32(tile.y & mask) * scale},
			}
			if rng_below(r, 20) == 0 {
				coords.offset[0] += 0.125
			}
			drawn.dem = Drawn_Dem {
				id       = data_tile_id_make(tile.z - up, mln_style.canonical_tile_id_scaled_to(tile, tile.z - up)),
				image    = support.arc_clone(dem.image),
				image_id = u64(at),
				dim      = dem.dim,
				coords   = coords,
				min      = dem.min,
				max      = dem.max,
			}
		} else if rng_below(r, 2) == 0 {
			drawn.flat_at = tile.z
		}
		if i + 1 == count && rng_below(r, 4) == 0 {
			drawn.drawn = false
		}
		append(&tiles, drawn)
	}
	ground := terrain_elevation_of_drawn(tiles, dem_unpack_of(encoding), exaggeration, world, full_globe)
	held_count := rng_below(r, 4)
	for _ in 0 ..< held_count {
		at := rng_below(r, u64(dem_count))
		id := random_near_tile(r, base, 5)
		if replaced, ok := ground.clearance[id]; ok {
			support.arc_release(replaced.image)
		}
		ground.clearance[id] = {support.arc_clone(dems[at].image), dems[at].dim, u64(at)}
		if !slice.contains(ground.clearance_zooms[:], id.z) {
			append(&ground.clearance_zooms, id.z)
		}
	}
	slice.reverse_sort(ground.clearance_zooms[:])
	return ground
}

// A point of the world square near `base`, or anywhere.
random_place :: proc(r: ^Rng, base: mln_style.Canonical_Tile_ID) -> [2]f64 {
	if rng_below(r, 4) == 0 {
		x := rng_f64(r, -1.2, 2.2)
		y := rng_f64(r, -0.1, 1.1)
		return {x, y}
	}
	tiles := f64(u32(1) << base.z)
	// On the grid of the tiles' edges half the time.
	on_edges := rng_below(r, 2) == 0
	u := f64(rng_below(r, 9)) / 8.0 if on_edges else rng_f64(r, -0.2, 1.2)
	v := f64(rng_below(r, 9)) / 8.0 if on_edges else rng_f64(r, -0.2, 1.2)
	copy_ := f64(random_wrap(r))
	return {(f64(base.x) + u) / tiles + copy_, (f64(base.y) + v) / tiles}
}

hash_stamp :: proc(h: ^Hash, stamp: ^Tile_Ground_Stamp) {
	for weight in stamp.unpack.weights {
		hash_f64(h, f64(weight))
	}
	hash_u64(h, u64(stamp.exaggeration_bits))
	hash_u64(h, stamp.valid_y_bits[0])
	hash_u64(h, stamp.valid_y_bits[1])
	hash_u64(h, u64(stamp.full_globe))
	switch &coverage in stamp.coverage {
	case Surface_Grid:
		hash_u64(h, 0)
		for at in coverage.xs {
			hash_u64(h, at)
		}
		for at in coverage.ys {
			hash_u64(h, at)
		}
		for cell in coverage.cells {
			switch surface in cell {
			case Cell_Surface_Uncovered:
				hash_u64(h, 0)
			case Cell_Surface_Flat:
				hash_u64(h, 1)
			case Cell_Surface_Dem:
				hash_u64(h, 2)
				hash_canonical(h, surface.tile_id.canonical)
				hash_u64(h, surface.image_id)
			}
		}
	case Stamp_Coverage_Drawn:
		hash_u64(h, 1)
		for tile in coverage.tiles {
			hash_u64(h, u64(u16(tile.tile.wrap)))
			hash_canonical(h, tile.tile.canonical)
			hash_u64(h, u64(tile.dem != nil))
			if dem, ok := tile.dem.?; ok {
				hash_canonical(h, dem.tile_id.canonical)
				hash_f64(h, f64(dem.coords.offset[0]))
				hash_u64(h, dem.image_id)
			}
		}
		for held in coverage.clearance {
			hash_canonical(h, held.tile_id)
			hash_u64(h, held.image_id)
		}
	}
}

// Stamps, samplers, heights and ranges, bit for bit; a stamp's clone equals it.
@(test)
port__render__terrain__elevation__heights_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := RNG_SEED
	stamps, sampled, heights, ranges, places := HASH_START, HASH_START, HASH_START, HASH_START, HASH_START
	for _ in 0 ..< 4000 {
		defer free_all(context.temp_allocator)
		base := random_base_tile(&r)
		ground := random_ground(&r, base)
		defer support.arc_release(ground)
		for _ in 0 ..< 4 {
			canonical := random_near_tile(&r, base, 6)
			tile := Unwrapped_Tile_ID{random_wrap(&r), canonical}
			x := i16(rng_below(&r, 8500)) - 300
			y := i16(rng_below(&r, 8500)) - 300
			reach := u64(600) if rng_below(&r, 2) == 0 else u64(9000)
			to_x := x + i16(rng_below(&r, reach))
			to_y := y + i16(rng_below(&r, 9000))
			bounds := [2][2]i16{{x, y}, {to_x, to_y}}

			stamp := terrain_elevation_tile_stamp(ground, tile, bounds)
			defer tile_ground_stamp_destroy(&stamp)
			hash_stamp(&stamps, &stamp)
			clone := tile_ground_stamp_clone(&stamp)
			defer tile_ground_stamp_destroy(&clone)
			testing.expect(t, tile_ground_stamp_equal(&stamp, &clone), "a clone equals its stamp")

			tile_ground := Tile_Ground {
				ground = ground,
				tile   = tile,
			}
			sampler := tile_ground_sampler(&tile_ground, bounds)
			defer tile_ground_sampler_destroy(&sampler)
			for _ in 0 ..< 6 {
				px := x + i16(rng_below(&r, u64(to_x - x) + 1))
				py := y + i16(rng_below(&r, u64(to_y - y) + 1))
				hash_f64(&sampled, f64(tile_ground_sampler_height(&sampler, {px, py})))
				fraction := f32(rng_f64(&r, 0.0, 1.0))
				hash_f64(&heights, f64(tile_ground_height(&tile_ground, {f32(px) + fraction, f32(py)})))
			}
			a := random_place(&r, base)
			b := random_place(&r, base)
			hash_range(
				&ranges,
				terrain_elevation_range_in_world_box(
					ground,
					min(a.x, b.x),
					min(a.y, b.y),
					max(a.x, b.x),
					max(a.y, b.y),
				),
			)
		}
		hash_range(&ranges, elevation_range(&ground.elevation))
		for _ in 0 ..< 8 {
			world := random_place(&r, base)
			hash_maybe(&places, elevation_surface_at(&ground.elevation, world))
			hash_maybe(&places, elevation_clearance_at(&ground.elevation, world))
			lat := 90.0 - world.y * 180.0
			lon := world.x * 360.0 - 180.0
			location := mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
			hash_maybe(&places, elevation_at(&ground.elevation, location))
			hash_maybe(&places, elevation_ground_at(&ground.elevation, location))
			hash_maybe(&places, elevation_min_at(&ground.elevation, location))
		}
	}
	expect_hash(t, "stamp", stamps, 0x416c5cddccdaca94)
	expect_hash(t, "sampler", sampled, 0x0cfe67071f10aea2)
	expect_hash(t, "height", heights, 0x16b230024d60895f)
	expect_hash(t, "range", ranges, 0xab3fdf1b07768be2)
	expect_hash(t, "places", places, 0x9f546a10c211efe9)
}

// `place_in`, `world_copy` and `dem_zoom`, bit for bit.
@(test)
port__render__terrain__elevation__cover_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := RNG_SEED
	places, copies, zooms := HASH_START, HASH_START, HASH_START
	for _ in 0 ..< 50_000 {
		base := random_base_tile(&r)
		world := random_place(&r, base)
		place, placed := place_in(base, world)
		hash_maybe(&places, place[0], placed)
		hash_maybe(&places, place[1], placed)
		copy_, across := world_copy(world.x)
		hash_f64(&copies, copy_)
		hash_f64(&copies, across)
		z := u8(rng_below(&r, 33))
		min_ := u8(rng_below(&r, 24))
		max_ := u8(rng_below(&r, 24))
		zoom, reads := dem_zoom(z, 1, mln_style.Range(u8){min = min_, max = max_})
		hash_maybe(&zooms, f64(zoom), reads)
	}
	expect_hash(t, "place_in", places, 0x57590c22572fb323)
	expect_hash(t, "world_copy", copies, 0x3c0275dbbac6b1bb)
	expect_hash(t, "dem_zoom", zooms, 0xcbed82295b58ae8c)
}

// A view over `base`, on each projection, or on Mercator where `flat`, its center
// above sea level where `raised`. Free it with `view_destroy`.
random_view :: proc(r: ^Rng, base: mln_style.Canonical_Tile_ID, flat := false, raised := false) -> View {
	params := view_params_make()
	view_projection_destroy(&params.projection)
	switch rng_below(r, 4) {
	case 0:
		params.projection = view_projection_vertical_perspective()
	case 1:
		transition := rng_f64(r, 0.0, 1.0)
		err: mln_style.Error
		params.projection, err = view_projection_between(
			mln_style.map_projection_mercator(),
			mln_style.map_projection_vertical_perspective(),
			transition,
		)
		assert(err == nil)
	case:
		params.projection = view_projection_mercator()
	}
	if flat {
		view_projection_destroy(&params.projection)
		params.projection = view_projection_mercator()
	}
	width := 100 + u32(rng_below(r, 900))
	height := 100 + u32(rng_below(r, 900))
	params.size = {width, height}
	tiles := f64(u32(1) << base.z)
	x := (f64(base.x) + rng_f64(r, 0.0, 1.0)) / tiles - 0.5
	y := (f64(base.y) + rng_f64(r, 0.0, 1.0)) / tiles - 0.5
	params.pose.center_point = {x, y}
	params.pose.scale = support.exp2(f64(base.z) + rng_f64(r, -0.5, 3.0))
	params.pose.bearing = rng_f64(r, -3.2, 3.2)
	params.pose.pitch = rng_f64(r, 0.0, 1.3)
	if raised {
		params.pose.center_altitude = rng_f64(r, -300.0, 4000.0)
	}
	return view_make(params)
}

@(test)
port__render__terrain__elevation__visibility_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := RNG_SEED
	visibilities := HASH_START
	for _ in 0 ..< 3000 {
		defer free_all(context.temp_allocator)
		base := random_base_tile(&r)
		ground := random_ground(&r, base)
		defer support.arc_release(ground)
		view := random_view(&r, base)
		defer view_destroy(&view)
		for _ in 0 ..< 6 {
			tile := Unwrapped_Tile_ID{0, random_near_tile(&r, base, 4)}
			x := rng_f64(&r, -100.0, 8292.0)
			y := rng_f64(&r, -100.0, 8292.0)
			tile_ground := Tile_Ground {
				ground = ground,
				tile   = tile,
			}
			lift := rng_f64(&r, -1000.0, 3000.0)
			elevation := f64(tile_ground_height(&tile_ground, {f32(x), f32(y)})) + lift
			hash_f64(&visibilities, tile_ground_visibility(&tile_ground, &view, {x, y}, elevation))
		}
	}
	expect_hash(t, "visibility", visibilities, 0x838ee8b6d44c6b80)
}

@(test)
port__render__terrain__elevation__debug_format :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := ground_over({flat_tile(0, 0, 0)}, exaggeration = 1.5)
	defer support.arc_release(ground)
	b := strings.builder_make(context.temp_allocator)
	terrain_elevation_debug_format(&b, ground)
	testing.expect_value(
		t,
		strings.to_string(b),
		"TerrainElevation { tiles: 1, unpack: DemUnpack { weights: [65536.0, 256.0, 1.0], base: -8388608.0, " +
		"scale: 0.00390625 }, exaggeration: 1.5, .. }",
	)
}

// `terrain_cover_make`, of random views; `ranged`, over random ranges on every
// projection, else flat and without ranges. Hashes the covers, and the ranges
// and culling ranges of random tiles.
expect_covers :: proc(t: ^testing.T, ranged: bool, expected_covers, expected_ranges: Hash, loc := #caller_location) {
	r := RNG_SEED
	covers, hashed_ranges := HASH_START, HASH_START
	for _ in 0 ..< 2000 {
		defer free_all(context.temp_allocator)
		base := random_base_tile(&r)
		view := random_view(&r, base, flat = !ranged)
		defer view_destroy(&view)
		size := u16(128) << uint(rng_below(&r, 3))
		min_ := u8(rng_below(&r, 8))
		max_ := u8(max(int(min_) + rng_below(&r, 10) - 1, 0))
		ranges := elevation_ranges_default()
		if ranged {
			// One in four raises all the ground there is above most views.
			lift := 1e6 if rng_below(&r, 4) == 0 else 0.0
			world := mln_style.canonical_tile_id_make(0, 0, 0)
			elevation_ranges_insert(&ranges, world, f32(lift), f32(lift + 1000.0))
			count := rng_below(&r, 12)
			for _ in 0 ..< count {
				id := random_near_tile(&r, base, 5)
				low := lift + rng_f64(&r, -1000.0, 4000.0)
				high := low + rng_f64(&r, 0.0, 4000.0)
				elevation_ranges_insert(&ranges, id, f32(low), f32(high))
			}
			for _ in 0 ..< 8 {
				id := random_near_tile(&r, base, 6)
				hash_range(&hashed_ranges, elevation_ranges_range(&ranges, id))
				hash_range(&hashed_ranges, elevation_ranges_culling_range(&ranges, id))
			}
		}
		cover := terrain_cover_make(&view, "dem", size, mln_style.Range(u8){min = min_, max = max_}, ranges)
		defer terrain_cover_destroy(&cover)
		hash_u64(&covers, u64(cover.tile_size))
		hash_u64(&covers, u64(cover.full_globe))
		hash_u64(&covers, u64(len(cover.tiles)))
		hash_u64(&covers, u64(cover.center != nil))
		hash_tile :: proc(h: ^Hash, tile: Terrain_Tile) {
			hash_u64(h, u64(u16(tile.id.wrap)))
			hash_u64(h, u64(tile.id.overscaled_z))
			hash_canonical(h, tile.id.canonical)
		}
		for tile in cover.tiles {
			hash_tile(&covers, tile)
		}
		if center, ok := cover.center.?; ok {
			hash_tile(&covers, center)
		}
		hash_u64(&covers, u64(len(cover.dem_tiles)))
		for id in cover.dem_tiles {
			hash_u64(&covers, u64(id.overscaled_z))
			hash_canonical(&covers, id.canonical)
		}
	}
	expect_hash(t, "covers", covers, expected_covers, loc)
	expect_hash(t, "ranges", hashed_ranges, expected_ranges, loc)
}

@(test)
port__render__terrain__elevation__flat_covers_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_covers(t, false, 0x2ac62825eccab49c, HASH_START)
}

@(test)
port__render__terrain__elevation__covers_over_ranges_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_covers(t, true, 0x3177448c8d7af292, 0x286688adbe020d81)
}

// The spans of random tiles on screen, and the sides that their drapes take for
// them.
@(test)
port__render__terrain__drapes__drape_sizes_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := RNG_SEED
	spans, sides := HASH_START, HASH_START
	for _ in 0 ..< 3000 {
		defer free_all(context.temp_allocator)
		base := random_base_tile(&r)
		view := random_view(&r, base, raised = true)
		defer view_destroy(&view)
		transform := transform_parameters_make(&view)
		defer transform_parameters_destroy(&transform)
		pixel_ratio := f32(rng_f64(&r, 0.5, 4.0))
		for _ in 0 ..< 4 {
			tile := Unwrapped_Tile_ID{random_wrap(&r), random_near_tile(&r, base, 5)}
			tile_size := u16(128) << uint(rng_below(&r, 3))
			max_texture_size := u32(512) << uint(rng_below(&r, 4))
			current: Maybe(u32)
			if rng_below(&r, 3) != 0 {
				current = u32(256) << uint(rng_below(&r, 4))
			}
			span := tile_physical_span_px(&view, transform.proj_matrix, pixel_ratio, tile)
			hash_f64(&spans, span)
			side := drape_size_for_span(tile_size, pixel_ratio, span, current, max_texture_size)
			hash_u64(&sides, u64(side))
		}
	}
	expect_hash(t, "spans", spans, 0x1544995b183af5d5)
	expect_hash(t, "sides", sides, 0x83b595b15ad0fa05)
}

// Two grounds draw alike where nothing that `terrain_elevation_draws_as`
// compares differs.
@(test)
port__render__terrain__elevation__draws_as_compares_what_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	dem := make_dem(t, 100.0)
	defer dem_data_destroy(&dem)
	other := make_dem(t, 100.0)
	defer dem_data_destroy(&other)
	Change :: struct {
		what:  string,
		alike: bool,
		apply: proc(ground: ^Terrain_Elevation, other: ^mln_style.Shared_Premultiplied_Image),
	}
	changes := [?]Change {
		{"the clearance and the id", true, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				append(&g.clearance_zooms, 3)
			}},
		{"the decode", false, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				g.unpack.scale = 1.0
			}},
		{"the exaggeration", false, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				g.exaggeration = 2.0
			}},
		{"the globe", false, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				g.full_globe = true
			}},
		{"the number of tiles", false, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				pop(&g.tiles)
			}},
		{"a tile", false, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				g.tiles[1].id.wrap = 1
			}},
		{"what drew", false, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				g.tiles[1].drawn = false
			}},
		{"a resolved flat read", false, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				g.tiles[1].flat_at = nil
			}},
		{"a flat read's zoom", false, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				g.tiles[1].flat_at = 2
			}},
		{"a DEM tile", false, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				dem := &g.tiles[0].dem.?
				dem.id.overscaled_z += 1
			}},
		{"where it reads", false, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				dem := &g.tiles[0].dem.?
				dem.coords.offset[1] += 0.25
			}},
		{"an equal image elsewhere", false, proc(g: ^Terrain_Elevation, o: ^mln_style.Shared_Premultiplied_Image) {
				dem := &g.tiles[0].dem.?
				support.arc_release(dem.image)
				dem.image = support.arc_clone(o)
			}},
		{"a DEM or none", false, proc(g: ^Terrain_Elevation, _: ^mln_style.Shared_Premultiplied_Image) {
				dem := &g.tiles[0].dem.?
				support.arc_release(dem.image)
				g.tiles[0].dem = nil
			}},
	}
	ground_of :: proc(dem: ^DEM_Data) -> ^Terrain_Elevation {
		flat := Drawn_Tile {
			id      = overscaled_tile_id_make(3, 0, mln_style.canonical_tile_id_make(3, 0, 0)),
			flat_at = u8(3),
			drawn   = true,
		}
		return build({drawn_over(3, 2, 2, mln_style.canonical_tile_id_make(2, 1, 1), dem), flat})
	}
	ground := ground_of(&dem)
	defer support.arc_release(ground)
	for change in changes {
		changed := ground_of(&dem)
		defer support.arc_release(changed)
		testing.expect(t, changed.id > ground.id, "ids are unique")
		testing.expect(t, terrain_elevation_draws_as(ground, changed), "the same tiles draw alike")
		change.apply(changed, other.image)
		testing.expect(t, terrain_elevation_draws_as(ground, changed) == change.alike, change.what)
		testing.expect(t, terrain_elevation_draws_as(changed, ground) == change.alike, change.what)
	}
}

// What a DEM source's tile shows in the tests of what the terrain reads of it.
Shown_Dem :: enum {
	// Its answer hasn't come.
	Loading,
	// It has none, and draws flat.
	Empty,
	// Heights from 10 to 20 meters.
	Heights,
	// A DEM without an image.
	No_Data,
	// The source has no such tile, and only an ancestor from zoom 1 up stands in.
	Missing,
}

Dem_Origin :: struct {}

dem_origin_type := Tile_Origin_Type(Dem_Origin, struct {}, struct {}) {
	kind = proc(self: ^Dem_Origin) -> Tile_Kind {return .Dem},
	update = proc(self: ^Dem_Origin, update: ^Origin_Update) -> Maybe(Cover) {return nil},
	start = proc(self: ^Dem_Origin, cx: ^Load_Context) -> struct{} {return {}},
	receive = proc(self: ^Dem_Origin, tile: ^struct{}, reply: struct{}, cx: ^Load_Context) {},
}

// The tiles of the raster-dem source `key`, none yet. Free them with
// `source_tiles_destroy`.
dem_source :: proc(key: Source_Key, data_version := u64(0)) -> Source_Tiles {
	info := source_info_make(key, strings.clone("dem"), erased_origin_create(Dem_Origin{}, &dem_origin_type))
	info.data_version = data_version
	return source_tiles_make(info)
}

// Adds the tile `z`, `x`, `y` to `source`, or has the one that it has show
// `shown` instead.
show_dem :: proc(t: ^testing.T, source: ^Source_Tiles, z: u8, x, y: u32, shown: Shown_Dem, loc := #caller_location) {
	pipeline := pipeline_make(.Dem, mln_style.Raster_Encoding_Terrarium{}, 0, {})
	id := data_tile_id_make(z, mln_style.Canonical_Tile_ID{z = z, x = x, y = y})
	tile := Tile {
		id       = id,
		load     = tile_store_loading_load_make(),
		pipeline = pipeline,
	}
	switch shown {
	case .Loading:
	case .Empty:
		tile.shown = shown_make(Contents_Empty{}, 0)
	case .Heights, .No_Data:
		image := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2})
		defer mln_style.bitmap_image_destroy(&image)
		for i in 0 ..< len(image.data) / 4 {
			texel := encode_terrarium(10.0 if i == 0 else 20.0)
			copy(image.data[4 * i:], texel[:])
		}
		dem, err := dem_data_make(&image, mln_style.Raster_Encoding_Terrarium{})
		testing.expectf(t, err == nil, "a DEM: %v", err, loc = loc)
		if shown == .No_Data {
			none := mln_style.bitmap_image_make(mln_style.Premultiplied, {0, 0})
			support.arc_release(dem.image)
			dem.image = mln_style.shared_premultiplied_image_create(none)
		}
		tile.shown = shown_make(dem_contents_make(dem), 0)
	case .Missing:
		tile.load.stand_in = Stand_In_Missing {
			lowest_zoom = 1,
		}
	}
	source_tiles_insert(source, tile)
}

// `elevation_ranges_update`: the ranges are those of what the source's tiles
// show, remembered after it lets go of them, until its data changes.
@(test)
port__render__terrain__cover__the_ranges_are_those_of_what_the_dem_tiles_show :: proc(t: ^testing.T) {
	testkit.begin(t)
	id :: mln_style.canonical_tile_id_make
	expect_range :: proc(
		t: ^testing.T,
		ranges: ^Elevation_Ranges,
		tile: mln_style.Canonical_Tile_ID,
		expected: Maybe([2]f64),
		loc := #caller_location,
	) {
		low, high, ok := elevation_ranges_range(ranges, tile)
		actual: Maybe([2]f64) = [2]f64{low, high} if ok else nil
		testing.expectf(t, actual == expected, "%v: expected %v, got %v", tile, expected, actual, loc = loc)
	}
	// Whether anything is known of the ground under `tile` or in it.
	is_culled :: proc(ranges: ^Elevation_Ranges, tile: mln_style.Canonical_Tile_ID) -> bool {
		_, _, ok := elevation_ranges_culling_range(ranges, tile)
		return ok
	}
	zooms := mln_style.Range(u8) {
		min = 0,
		max = 14,
	}
	ranges := elevation_ranges_default()
	defer elevation_ranges_destroy(&ranges)
	source := dem_source(7)
	defer source_tiles_destroy(&source)
	show_dem(t, &source, 0, 0, 0, .Heights)
	show_dem(t, &source, 1, 1, 0, .Empty)
	show_dem(t, &source, 1, 0, 1, .Loading)
	show_dem(t, &source, 1, 1, 1, .No_Data)
	show_dem(t, &source, 2, 0, 0, .Missing)
	show_dem(t, &source, 2, 2, 0, .Missing)
	elevation_ranges_update(&ranges, &source, zooms, 1, nil, 2.0)
	testing.expect_value(t, elevation_ranges_len(&ranges), 4)
	expect_range(t, &ranges, id(1, 0, 0), [2]f64{20.0, 40.0})
	expect_range(t, &ranges, id(2, 2, 0), [2]f64{0.0, 0.0})
	// Under tiles without an answer or without data, their ancestor's.
	expect_range(t, &ranges, id(2, 0, 2), [2]f64{20.0, 40.0})
	expect_range(t, &ranges, id(2, 2, 2), [2]f64{20.0, 40.0})
	// Under a tile that the source doesn't have, an ancestor's from zoom 1 up, or
	// sea level.
	expect_range(t, &ranges, id(3, 0, 0), [2]f64{0.0, 0.0})
	expect_range(t, &ranges, id(3, 4, 0), [2]f64{0.0, 0.0})
	show_dem(t, &source, 1, 0, 0, .Heights)
	// A tile takes no ancestor's more than one zoom up, and the exaggeration is
	// the update's.
	elevation_ranges_update(&ranges, &source, zooms, 1, u8(1), 3.0)
	expect_range(t, &ranges, id(3, 0, 0), [2]f64{30.0, 60.0})
	expect_range(t, &ranges, id(2, 0, 2), [2]f64{30.0, 60.0})
	expect_range(t, &ranges, id(3, 0, 4), nil)

	// A missing tile's node holds sea level, though its ground is higher.
	low, high, _ := elevation_ranges_culling_range(&ranges, id(2, 0, 0))
	testing.expect_value(t, [2]f64{low, high}, [2]f64{0.0, 60.0})

	// The source lets go of its tiles; what they showed is remembered.
	let_go := dem_source(7)
	defer source_tiles_destroy(&let_go)
	elevation_ranges_update(&ranges, &let_go, zooms, 1, nil, 1.0)
	testing.expect_value(t, elevation_ranges_len(&ranges), 5)
	expect_range(t, &ranges, id(1, 0, 0), [2]f64{10.0, 20.0})

	// Another version of its data, another source and other zooms forget it all.
	changed := dem_source(7, data_version = 1)
	defer source_tiles_destroy(&changed)
	show_dem(t, &changed, 1, 1, 1, .Empty)
	elevation_ranges_update(&ranges, &changed, zooms, 1, nil, 1.0)
	testing.expect_value(t, elevation_ranges_len(&ranges), 1)
	testing.expect(t, is_culled(&ranges, id(0, 0, 0)) && !is_culled(&ranges, id(1, 0, 0)))
	elevation_ranges_insert(&ranges, id(1, 0, 0), 1.0, 2.0)
	elevation_ranges_update(&ranges, &changed, zooms, 1, nil, 1.0)
	testing.expect_value(t, elevation_ranges_len(&ranges), 2)
	other := dem_source(8, data_version = 1)
	defer source_tiles_destroy(&other)
	show_dem(t, &other, 1, 1, 1, .Empty)
	elevation_ranges_update(&ranges, &other, zooms, 1, nil, 1.0)
	testing.expect_value(t, elevation_ranges_len(&ranges), 1)
	testing.expect(t, !is_culled(&ranges, id(1, 0, 0)))
	elevation_ranges_insert(&ranges, id(1, 0, 0), 1.0, 2.0)
	elevation_ranges_update(&ranges, &other, mln_style.Range(u8){min = 1, max = 14}, 1, nil, 1.0)
	testing.expect_value(t, elevation_ranges_len(&ranges), 1)
	expect_range(t, &ranges, id(0, 0, 0), nil)

	// Past the most it remembers, it keeps those of the tiles that the source has.
	for i in elevation_ranges_len(&ranges) ..< REMEMBERED_RANGES {
		elevation_ranges_insert(&ranges, id(7, u32(i % 128), u32(i / 128)), 1.0, 2.0)
	}
	testing.expect_value(t, elevation_ranges_len(&ranges), REMEMBERED_RANGES)
	elevation_ranges_update(&ranges, &other, mln_style.Range(u8){min = 1, max = 14}, 1, nil, 1.0)
	testing.expect_value(t, elevation_ranges_len(&ranges), REMEMBERED_RANGES)
	elevation_ranges_insert(&ranges, id(8, 0, 0), 1.0, 2.0)
	elevation_ranges_update(&ranges, &other, mln_style.Range(u8){min = 1, max = 14}, 1, nil, 1.0)
	testing.expect_value(t, elevation_ranges_len(&ranges), 1)
	testing.expect(t, is_culled(&ranges, id(1, 1, 1)) && !is_culled(&ranges, id(1, 0, 0)))
}

// A source's zooms, and so its tiles', can be past 32.
@(test)
port__render__terrain__cover__a_dem_tile_past_zoom_32_is_no_crash :: proc(t: ^testing.T) {
	testkit.begin(t)
	zooms := mln_style.Range(u8) {
		min = 0,
		max = 40,
	}
	source := dem_source(1)
	defer source_tiles_destroy(&source)
	show_dem(t, &source, 34, 5, 6, .Heights)
	ranges := elevation_ranges_default()
	defer elevation_ranges_destroy(&ranges)
	elevation_ranges_update(&ranges, &source, zooms, 1, nil, 1.0)
	testing.expect_value(t, elevation_ranges_len(&ranges), 1)
	low, high, ok := elevation_ranges_culling_range(&ranges, mln_style.canonical_tile_id_make(0, 0, 0))
	testing.expect(t, ok && low == 0.0 && high == 20.0)
	low, high, ok = elevation_ranges_range(&ranges, mln_style.Canonical_Tile_ID{z = 35, x = 10, y = 13})
	testing.expect(t, ok && low == 10.0 && high == 20.0)

	ground := terrain_elevation_with_clearance(ground_over({flat_tile(0, 0, 0)}), &source)
	defer support.arc_release(ground)
	expect_height(t, elevation_clearance_at(&ground.elevation, {0.5, 0.5}), nil)
	expect_height(t, elevation_clearance_at(&ground.elevation, {0.0, 0.0}), nil)
	// In the DEM tile, whose place wraps to that at zoom 34 - 32.
	tiles := f64(u64(1) << 34)
	expect_height(t, elevation_clearance_at(&ground.elevation, {5.5 / tiles, 6.5 / tiles}), nil)
}

// `terrain_cover_bind`, `terrain_elevation_create` and
// `terrain_elevation_with_clearance`: a tile reads the DEM that the source's
// cover chose for it, where in it the tile is.
@(test)
port__render__terrain__elevation__a_ground_reads_the_dem_tiles_that_its_cover_bound :: proc(t: ^testing.T) {
	testkit.begin(t)
	id :: data_tile_id_from_zxy
	source := dem_source(1)
	defer source_tiles_destroy(&source)
	show_dem(t, &source, 1, 0, 0, .Heights)
	show_dem(t, &source, 2, 1, 1, .Heights)
	show_dem(t, &source, 2, 2, 1, .Empty)
	show_dem(t, &source, 1, 1, 0, .Loading)
	show_dem(t, &source, 2, 0, 3, .No_Data)
	// What each tile reads, a zoom above its own, and what serves it.
	terrain := &source.scratch.plan.terrain
	terrain[id(2, 1, 0)] = id(1, 0, 0)
	terrain[id(2, 1, 1)] = id(2, 1, 1)
	terrain[id(2, 2, 1)] = id(2, 2, 1)
	terrain[id(2, 0, 3)] = id(2, 0, 3)

	cover := cover_over(
		{flat_tile(3, 3, 1), flat_tile(3, 4, 3), flat_tile(3, 7, 7), flat_tile(3, 1, 6)},
		full_globe = true,
	)
	defer terrain_cover_destroy(&cover)
	cover.center = flat_tile(3, 2, 3)
	terrain_cover_bind(&cover, &source)
	expected := [4]Maybe(Terrain_Tile_Dem) {
		Terrain_Tile_Dem{id(1, 0, 0), {scale = 0.25, offset = {0.75, 0.25}}},
		Terrain_Tile_Dem{id(2, 2, 1), {scale = 0.5, offset = {0.0, 0.5}}},
		nil,
		Terrain_Tile_Dem{id(2, 0, 3), {scale = 0.5, offset = {0.5, 0.0}}},
	}
	for read, i in expected {
		actual := cover.tiles[i].dem
		testing.expectf(t, actual == read, "tile %d: expected %v, got %v", i, read, actual)
	}
	center, _ := cover.center.?
	in_own := Maybe(Terrain_Tile_Dem)(Terrain_Tile_Dem{id(2, 1, 1), {scale = 0.5, offset = {0.0, 0.5}}})
	testing.expectf(t, center.dem == in_own, "the center: %v", center.dem)

	unpack := dem_unpack_of(mln_style.Raster_Encoding_Terrarium{})
	ground := terrain_elevation_create(&cover, &source, unpack, 1.0)
	defer support.arc_release(ground)
	testing.expect(t, ground.full_globe)
	testing.expect_value(t, len(ground.tiles), 5)
	testing.expect_value(t, slice.equal(ground.zooms[:], []u8{3}), true)
	for &tile, i in ground.tiles {
		testing.expect_value(t, tile.drawn, i < 4)
		testing.expect_value(t, tile.dem != nil, i == 0 || i == 4)
		// What an empty tile or one without an image answers draws flat, at its zoom.
		testing.expect_value(t, tile.flat_at, Maybe(u8)(u8(2)) if i == 1 || i == 3 else nil)
	}
	held := &dem_contents(source_tiles_tile(&source, id(1, 0, 0))).dem
	drawn, _ := ground.tiles[0].dem.?
	testing.expect(t, drawn.id == id(1, 0, 0) && drawn.image == held.image)
	testing.expect_value(t, drawn.image_id, held.image_id)
	testing.expect_value(t, drawn.dim, 2)
	testing.expect(t, drawn.coords == {scale = 0.25, offset = {0.75, 0.25}})
	testing.expect_value(t, [2]f32{drawn.min, drawn.max}, [2]f32{10.0, 20.0})

	// The clearance has each DEM with data once, the finest first.
	ground = terrain_elevation_with_clearance(terrain_elevation_with_clearance(ground, &source), &source)
	testing.expect_value(t, len(ground.clearance), 2)
	testing.expectf(t, slice.equal(ground.clearance_zooms[:], []u8{2, 1}), "%v", ground.clearance_zooms)
	clearance := ground.clearance[mln_style.canonical_tile_id_make(1, 0, 0)]
	testing.expect(t, clearance.image == held.image && clearance.size == 2)
	testing.expect_value(t, clearance.image_id, held.image_id)
	// The source's, the drawn tile's and the clearance's references.
	testing.expect_value(t, support.arc_strong_count(clearance.image), 3)

	// Without its source, a bound tile is flat where it bound its DEM.
	alone := terrain_elevation_create(&cover, nil, unpack, 1.0)
	defer support.arc_release(alone)
	testing.expect_value(t, alone.tiles[0].flat_at, Maybe(u8)(u8(1)))
	testing.expect(t, alone.tiles[0].dem == nil && alone.tiles[2].flat_at == nil)
}

when FEATURE_BENCH {
	// The ground of one tile reads its ancestor's DEM as the tile drawn over it does.
	@(test)
	port__render__terrain__elevation__of_tile_reads_its_ancestors_dem :: proc(t: ^testing.T) {
		testkit.begin(t)
		dem := make_dem(t, 100.0)
		defer dem_data_destroy(&dem)
		dem_id := mln_style.canonical_tile_id_make(2, 1, 1)
		tile := overscaled_tile_id_make(4, 0, mln_style.canonical_tile_id_make(4, 6, 5))
		alone := terrain_elevation_of_tile(tile, overscaled_tile_id_make(2, 0, dem_id), &dem, 1.1)
		defer support.arc_release(alone)
		drawn := build({drawn_over(4, 6, 5, dem_id, &dem)})
		defer support.arc_release(drawn)
		testing.expect(t, terrain_elevation_draws_as(alone, drawn))
	}
}

// Returns memory from `allocator`; free it with `tile_ground_stamp_destroy`.
@(require_results)
tile_ground_stamp_clone :: proc(self: ^Tile_Ground_Stamp, allocator := context.allocator) -> Tile_Ground_Stamp {
	return {
		unpack = self.unpack,
		exaggeration_bits = self.exaggeration_bits,
		valid_y_bits = self.valid_y_bits,
		full_globe = self.full_globe,
		coverage = stamp_coverage_clone(&self.coverage, allocator),
	}
}

// Returns memory from `allocator`; free it with `stamp_coverage_destroy`.
@(require_results)
stamp_coverage_clone :: proc(self: ^Stamp_Coverage, allocator := context.allocator) -> Stamp_Coverage {
	switch &coverage in self {
	case Surface_Grid:
		return surface_grid_clone(&coverage, allocator)
	case Stamp_Coverage_Drawn:
		return Stamp_Coverage_Drawn {
			tiles = slice.clone_to_dynamic(coverage.tiles[:], allocator),
			clearance = slice.clone_to_dynamic(coverage.clearance[:], allocator),
		}
	}
	return {}
}

// Returns memory from `allocator`; free it with `surface_grid_destroy`.
@(require_results)
surface_grid_clone :: proc(self: ^Surface_Grid, allocator := context.allocator) -> Surface_Grid {
	return {
		xs = slice.clone_to_dynamic(self.xs[:], allocator),
		ys = slice.clone_to_dynamic(self.ys[:], allocator),
		cells = slice.clone_to_dynamic(self.cells[:], allocator),
	}
}
