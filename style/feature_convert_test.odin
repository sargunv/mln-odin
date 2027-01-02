#+test
#+private file
package mln_style

import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// The rings of the points `rings`.
collection :: proc(rings: [][][2]i16) -> Tile_Feature_Geometry_Collection {
	all := make([dynamic]Geometry_Coordinates, 0, len(rings))
	for r in rings {
		ring := make(Geometry_Coordinates, 0, len(r))
		append(&ring, ..r)
		append(&all, ring)
	}
	return Tile_Feature_Geometry_Collection{rings = all}
}

// Expects two lists of geometries to be equal, and frees both.
expect_polygons :: proc(
	t: ^testing.T,
	got: []Tile_Feature_Geometry_Collection,
	want: []Tile_Feature_Geometry_Collection,
	loc := #caller_location,
) {
	equal := len(got) == len(want)
	for i in 0 ..< min(len(got), len(want)) {
		equal = equal && tile_feature_geometry_collection_equal(&got[i], &want[i])
	}
	testing.expectf(t, equal, "%v != %v", got, want, loc = loc)
	support.destroy_all(got[:], tile_feature_geometry_collection_destroy)
	delete(got, context.allocator)
	support.destroy_all(want[:], tile_feature_geometry_collection_destroy)
}

@(test)
feature__convert__tests__selecting_an_exterior_keeps_only_its_own_holes :: proc(t: ^testing.T) {
	testkit.begin(t)
	first := [][2]i16{{0, 0}, {0, 40}, {40, 40}, {40, 0}, {0, 0}}
	hole := [][2]i16{{10, 10}, {20, 10}, {20, 20}, {10, 10}}
	second := [][2]i16{{50, 0}, {50, 40}, {90, 40}, {90, 0}, {50, 0}}
	rings := collection({first, hole, second, first, hole})
	defer tile_feature_geometry_collection_destroy(&rings)
	expect_polygons(
		t,
		classify_rings_if(&rings, proc(ring: [][2]i16) -> bool {return ring[0].x == 50}),
		{collection({second})},
	)
	expect_polygons(
		t,
		classify_rings_if(&rings, proc(ring: [][2]i16) -> bool {return ring[0].x == 0}),
		{collection({first, hole}), collection({first, hole})},
	)
	only_first := collection({first})
	defer tile_feature_geometry_collection_destroy(&only_first)
	expect_polygons(t, classify_rings_if(&only_first, proc(ring: [][2]i16) -> bool {return false}), {})
}

// A ring of the first ring's winding starts a polygon; rings of the
// other winding are its holes; rings without area are dropped.
@(test)
feature__convert__tests__classify_rings_groups_holes_under_their_exterior :: proc(t: ^testing.T) {
	testkit.begin(t)
	Ring :: [][2]i16
	exterior := Ring{{0, 0}, {0, 40}, {40, 40}, {40, 0}, {0, 0}}
	hole := Ring{{10, 10}, {20, 10}, {20, 20}, {10, 10}}
	flat := Ring{{0, 0}, {10, 0}, {0, 0}}
	// (rings, the rings of each polygon)
	Case :: struct {
		rings:    []Ring,
		expected: []int,
	}
	cases := [5]Case {
		{{exterior}, {1}},
		{{exterior, hole}, {2}},
		{{exterior, hole, exterior, hole, hole}, {2, 3}},
		{{exterior, flat, hole}, {2}},
		{{hole, exterior}, {2}},
	}
	for c in cases {
		rings := collection(c.rings)
		polygons := classify_rings(&rings)
		lens := make([dynamic]int, 0, len(polygons), context.temp_allocator)
		for p in polygons {
			append(&lens, len(p.rings))
		}
		testing.expectf(t, slice.equal(lens[:], c.expected), "%v", c.rings)
		borrowed := classify_rings_borrowed(&rings)
		if testing.expect_value(t, len(borrowed), len(polygons)) {
			for &polygon, i in borrowed {
				testing.expect(t, tile_feature_geometry_collection_equal(&polygon, &polygons[i]))
			}
		}
		support.destroy_all(polygons[:], tile_feature_geometry_collection_destroy)
		delete(polygons, context.allocator)
		tile_feature_geometry_collection_destroy(&rings)
	}
}

@(test)
feature__convert__tests__tile_geometry_flattens_multi_ring_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	one := collection({{{10, 20}}})
	defer tile_feature_geometry_collection_destroy(&one)
	single, single_err := tile_geometry(.Point, &one, {size = 1})
	defer geo_types.geometry_destroy(&single)
	if !testing.expect(t, single_err == nil) {
		return
	}
	single_want := geo_types.Geometry(f64)(geo_types.point_make(10.0, 20.0))
	testing.expectf(t, geo_types.geometry_equal(&single, &single_want), "%v != %v", single, single_want)

	two := collection({{{10, 20}}, {{30, 40}}})
	defer tile_feature_geometry_collection_destroy(&two)
	multi, multi_err := tile_geometry(.Point, &two, {size = 1})
	defer geo_types.geometry_destroy(&multi)
	if !testing.expect(t, multi_err == nil) {
		return
	}
	multi_want := geo_types.Geometry(f64)(
	geo_types.Multi_Point(f64) {
		points = slice.clone_to_dynamic(
			[]geo_types.Point(f64){geo_types.point_make(10.0, 20.0), geo_types.point_make(30.0, 40.0)},
		),
	},
	)
	defer geo_types.geometry_destroy(&multi_want)
	testing.expectf(t, geo_types.geometry_equal(&multi, &multi_want), "%v != %v", multi, multi_want)
}

// Rings that point into one list of points, as those of a cut tile's features do.
@(test)
feature__convert__tests__tile_geometry_classifies_flat_polygons_matching_classify_rings :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := [?][2]i16 {
		// The first polygon.
		{0, 0},
		{0, 40},
		{40, 40},
		{40, 0},
		{0, 0},
		// Its hole.
		{10, 10},
		{20, 10},
		{20, 20},
		{10, 10},
		// The second polygon.
		{50, 0},
		{50, 40},
		{90, 40},
		{90, 0},
		{50, 0},
	}
	rings := [?]Geometry_Coordinates {
		support.list_view(points[:5]),
		support.list_view(points[5:9]),
		support.list_view(points[9:]),
	}
	flat := Tile_Feature_Geometry_Collection {
		rings = support.list_view(rings[:]),
	}
	owned := tile_feature_geometry_collection_clone(&flat)
	defer tile_feature_geometry_collection_destroy(&owned)
	tile := canonical_tile_id_make(14, 100, 200)
	worlds: [2]geo_types.Geometry(f64)
	defer for &world in worlds {
		geo_types.geometry_destroy(&world)
	}
	for geometry, i in ([2]^Tile_Feature_Geometry_Collection{&flat, &owned}) {
		err: Out_Of_Range
		worlds[i], err = convert_geometry_to_world(.Polygon, geometry, tile)
		testing.expect(t, err == nil)
	}
	testing.expectf(t, geo_types.geometry_equal(&worlds[0], &worlds[1]), "%v != %v", worlds[0], worlds[1])
	polygons, ok := worlds[0].(geo_types.Multi_Polygon(f64))
	if !testing.expectf(t, ok && len(polygons.polygons) == 2, "two polygons: %v", worlds[0]) {
		return
	}
	testing.expect_value(t, len(polygons.polygons[0].interiors), 1)
}

// The error's text; nil, success, writes nothing.
@(test)
port__feature__convert__out_of_range_displays_as_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	none: Tile_Feature_Geometry_Collection
	_, err := convert_geometry_to_world(.Point, &none, {0, 0, 0})
	b := strings.builder_make(context.temp_allocator)
	out_of_range_format(&b, nil)
	testing.expect_value(t, strings.to_string(b), "")
	out_of_range_format(&b, err)
	testing.expect_value(t, strings.to_string(b), "index 0 is out of range for 0 elements")
}

// The hashes are the oracle's, of the same random geometries.

FNV_OFFSET :: u64(0xcbf29ce484222325)

hash_u64 :: proc(h: ^u64, value: u64) {
	for b in transmute([8]u8)u64le(value) {
		h^ = (h^ ~ u64(b)) * 0x100000001b3
	}
}

// Hashes the bits, every NaN as one.
hash_f64 :: proc(h: ^u64, value: f64) {
	hash_u64(h, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
}

hash_coords :: proc(h: ^u64, coords: [][2]f64) {
	hash_u64(h, u64(len(coords)))
	for c in coords {
		hash_f64(h, c.x)
		hash_f64(h, c.y)
	}
}

hash_polygon :: proc(h: ^u64, p: ^geo_types.Polygon(f64)) {
	hash_coords(h, p.exterior.coords[:])
	interiors := p.interiors[:]
	hash_u64(h, u64(len(interiors)))
	for ring in interiors {
		hash_coords(h, ring.coords[:])
	}
}

hash_geometry :: proc(h: ^u64, geometry_: ^geo_types.Geometry(f64)) {
	#partial switch &g in geometry_ {
	case geo_types.Point(f64):
		hash_coords(h, {g.coord})
	case geo_types.Multi_Point(f64):
		hash_u64(h, 1)
		hash_u64(h, u64(len(g.points)))
		for point in g.points {
			hash_f64(h, point.coord.x)
			hash_f64(h, point.coord.y)
		}
	case geo_types.Line_String(f64):
		hash_u64(h, 2)
		hash_coords(h, g.coords[:])
	case geo_types.Multi_Line_String(f64):
		hash_u64(h, 3)
		hash_u64(h, u64(len(g.lines)))
		for line in g.lines {
			hash_coords(h, line.coords[:])
		}
	case geo_types.Polygon(f64):
		hash_u64(h, 4)
		hash_polygon(h, &g)
	case geo_types.Multi_Polygon(f64):
		hash_u64(h, 5)
		hash_u64(h, u64(len(g.polygons)))
		for &polygon in g.polygons {
			hash_polygon(h, &polygon)
		}
	case:
		panic("the conversion makes no other kind")
	}
}

hash_rings :: proc(h: ^u64, collection_: ^Tile_Feature_Geometry_Collection) {
	hash_u64(h, u64(len(collection_.rings)))
	for ring in collection_.rings {
		hash_u64(h, u64(len(ring)))
		for p in ring {
			hash_u64(h, u64(u16(p.x)))
			hash_u64(h, u64(u16(p.y)))
		}
	}
}

// The oracle's xorshift64.
rng_next :: proc(r: ^u64) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return r^
}

rng_below :: proc(r: ^u64, n: int) -> int {
	return int((rng_next(r) >> 32) % u64(n))
}

// In [0, 1).
rng_unit :: proc(r: ^u64) -> f64 {
	return f64(rng_next(r) >> 11) / 9_007_199_254_740_992.0
}

rng_tile_coord :: proc(r: ^u64) -> i16 {
	switch rng_below(r, 16) {
	case 0:
		return i16(u16(rng_next(r) & 0xffff))
	case 1 ..< 4:
		return i16(rng_below(r, 8192))
	}
	return i16(rng_below(r, 6)) - 2
}

rng_tile_rings :: proc(r: ^u64) -> Tile_Feature_Geometry_Collection {
	rings := make([dynamic]Geometry_Coordinates)
	count := rng_below(r, 6)
	for _ in 0 ..< count {
		ring := make(Geometry_Coordinates)
		length := rng_below(r, 6)
		for _ in 0 ..< length {
			x := rng_tile_coord(r)
			y := rng_tile_coord(r)
			append(&ring, [2]i16{x, y})
		}
		if len(ring) > 0 && rng_below(r, 2) == 0 {
			append(&ring, ring[0])
		}
		append(&rings, ring)
	}
	return Tile_Feature_Geometry_Collection{rings = rings}
}

rng_place :: proc(r: ^u64) -> [2]f64 {
	x := rng_unit(r) - 0.5
	x *= 360.0 if rng_below(r, 2) == 0 else 1000.0
	y := rng_unit(r) - 0.5
	y *= 170.0 if rng_below(r, 2) == 0 else 200.0
	return {x, y}
}

rng_places :: proc(r: ^u64) -> geo_types.Line_String(f64) {
	coords := make([dynamic][2]f64)
	count := rng_below(r, 5)
	for _ in 0 ..< count {
		append(&coords, rng_place(r))
	}
	return {coords}
}

rng_lines :: proc(r: ^u64, n: int) -> [dynamic]geo_types.Line_String(f64) {
	lines := make([dynamic]geo_types.Line_String(f64))
	for _ in 0 ..< n {
		append(&lines, rng_places(r))
	}
	return lines
}

rng_polygon :: proc(r: ^u64) -> geo_types.Polygon(f64) {
	exterior := rng_places(r)
	return geo_types.polygon_make(exterior, rng_lines(r, rng_below(r, 3)))
}

rng_geometry :: proc(r: ^u64) -> geo_types.Geometry(f64) {
	switch rng_below(r, 10) {
	case 0:
		return geo_types.Point(f64){rng_place(r)}
	case 1:
		a := rng_place(r)
		b := rng_place(r)
		return geo_types.Line(f64){a, b}
	case 2:
		return rng_places(r)
	case 3:
		return rng_polygon(r)
	case 4:
		line := rng_places(r)
		defer geo_types.line_string_destroy(&line)
		return geo_types.Multi_Point(f64){geo_types.line_string_into_points(geo_types.line_string_clone(&line))}
	case 5:
		return geo_types.Multi_Line_String(f64){rng_lines(r, rng_below(r, 4))}
	case 6:
		polygons := make([dynamic]geo_types.Polygon(f64))
		count := rng_below(r, 4)
		for _ in 0 ..< count {
			append(&polygons, rng_polygon(r))
		}
		return geo_types.Multi_Polygon(f64){polygons}
	case 7:
		point := geo_types.Geometry(f64)(geo_types.Point(f64){rng_place(r)})
		return geo_types.geometry_collection_from_iter([]geo_types.Geometry(f64){point})
	case 8:
		a := rng_place(r)
		b := rng_place(r)
		return geo_types.rect_make(a, b)
	}
	a := rng_place(r)
	b := rng_place(r)
	c := rng_place(r)
	return geo_types.triangle_make(a, b, c)
}

// Bit for bit: ring areas and classification, and the conversions of random
// geometries, both ways.
@(test)
port__feature__convert__random_geometries_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := u64(0x9e3779b97f4a7c15)
	r := &state
	areas, classified, worlds, lat_lngs, tiles, collections :=
		FNV_OFFSET, FNV_OFFSET, FNV_OFFSET, FNV_OFFSET, FNV_OFFSET, FNV_OFFSET
	mapping: World_Mapping
	defer world_mapping_destroy(&mapping)
	for _ in 0 ..< 50_000 {
		rings := rng_tile_rings(r)
		defer tile_feature_geometry_collection_destroy(&rings)
		for ring in rings.rings {
			hash_f64(&areas, signed_area(ring[:]))
		}
		polygons := classify_rings_if(&rings, proc(ring: [][2]i16) -> bool {return len(ring) == 0 || ring[0].x >= 0})
		hash_u64(&classified, u64(len(polygons)))
		for &polygon in polygons {
			hash_rings(&classified, &polygon)
			tile_feature_geometry_collection_destroy(&polygon)
		}
		delete(polygons, context.allocator)

		feature_type := Feature_Type(rng_below(r, 4))
		z := uint(rng_below(r, 24))
		x := rng_below(r, 1 << z)
		y := rng_below(r, 1 << z)
		tile := Canonical_Tile_ID{u8(z), u32(x), u32(y)}
		world, world_err := convert_geometry_to_world(feature_type, &rings, tile)
		defer geo_types.geometry_destroy(&world)
		if world_err == nil {
			hash_geometry(&worlds, &world)
		} else {
			hash_u64(&worlds, u64(world_err.index + world_err.len))
		}
		lat_lng, lat_lng_err := convert_geometry(feature_type, &rings, tile, &mapping)
		defer geo_types.geometry_destroy(&lat_lng)
		if lat_lng_err == nil {
			hash_geometry(&lat_lngs, &lat_lng)
			back := convert_geometry_to_tile(&lat_lng, tile)
			defer tile_feature_geometry_collection_destroy(&back)
			hash_rings(&tiles, &back)
		} else {
			hash_u64(&lat_lngs, u64(lat_lng_err.index + lat_lng_err.len))
		}

		g := rng_geometry(r)
		defer geo_types.geometry_destroy(&g)
		far := convert_geometry_to_tile(&g, {u8(z / 4), 0, 0})
		defer tile_feature_geometry_collection_destroy(&far)
		hash_rings(&tiles, &far)

		a := rng_tile_coord(r)
		b := rng_tile_coord(r)
		c := rng_tile_coord(r)
		d := rng_tile_coord(r)
		tile_geometry_: geo_types.Geometry(i16)
		if a % 2 == 0 {
			tile_geometry_ = geo_types.rect_make([2]i16{a, b}, [2]i16{c, d})
		} else {
			tile_geometry_ = geo_types.Line(i16){[2]i16{a, b}, [2]i16{c, d}}
		}
		converted := to_geometry_collection(&tile_geometry_)
		defer tile_feature_geometry_collection_destroy(&converted)
		hash_rings(&collections, &converted)
	}
	testing.expectf(t, areas == 0xac27b67320879c3a, "areas: 0x%x", areas)
	testing.expectf(t, classified == 0x612174bc60cc0db4, "classified: 0x%x", classified)
	testing.expectf(t, testkit.golden_hash(worlds, 0xa60a2e68a0795ba6), "worlds: 0x%x", worlds)
	testing.expectf(t, testkit.golden_hash(lat_lngs, 0xbf825e41b0efe718), "lat_lngs: 0x%x", lat_lngs)
	testing.expectf(t, testkit.golden_hash(tiles, 0xf6ad2fbe5805e162), "tiles: 0x%x", tiles)
	testing.expectf(t, collections == 0x10209261e3a8aee5, "collections: 0x%x", collections)
}
