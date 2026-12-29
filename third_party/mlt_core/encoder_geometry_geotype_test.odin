#+test
#+private file

package mln_third_party_mlt_core

import "core:fmt"
import "core:math/rand"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

PROPTEST_CASES :: 256

wound_rings :: proc(rings: [][][2]i32) -> [][][2]i32 {
	coords := make([][][2]i32, len(rings))
	for ring, i in rings {
		coords[i] = wkt_coords(ring)[:]
	}
	wound_ := wound(coords, context.allocator)
	out := make([][][2]i32, len(wound_))
	for ring, i in wound_ {
		pairs := make([][2]i32, len(ring))
		for c, j in ring {
			pairs[j] = {c.x, c.y}
		}
		out[i] = pairs
	}
	return out
}

rings_equal :: proc(a, b: [][][2]i32) -> bool {
	if len(a) != len(b) {
		return false
	}
	for ring, i in a {
		if !slice.equal(ring, b[i]) {
			return false
		}
	}
	return true
}

@(test)
port__encoder__geometry__geotype__tests__wound_geometry_rewinds_every_polygon_of_a_multi_polygon :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	against := wkt_multi_polygon(
		{{{{0, 0}, {0, 9}, {9, 9}, {9, 0}, {0, 0}}, {{2, 2}, {3, 2}, {3, 3}, {2, 3}, {2, 2}}}},
	)
	got := wound_geometry(&against)
	want := wkt_multi_polygon({{{{0, 0}, {9, 0}, {9, 9}, {0, 9}, {0, 0}}, {{2, 2}, {2, 3}, {3, 3}, {3, 2}, {2, 2}}}})
	testing.expectf(t, geo_types.geometry_equal(&got, &want), "got %v, want %v", got, want)
}

@(test)
port__encoder__geometry__geotype__tests__rings_already_wound_as_mvt_are_kept :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	got := wound_rings({{{0, 0}, {9, 0}, {9, 9}, {0, 9}, {0, 0}}, {{2, 2}, {2, 3}, {3, 3}, {3, 2}, {2, 2}}})
	want := [][][2]i32{{{0, 0}, {9, 0}, {9, 9}, {0, 9}, {0, 0}}, {{2, 2}, {2, 3}, {3, 3}, {3, 2}, {2, 2}}}
	testing.expectf(t, rings_equal(got, want), "got %v, want %v", got, want)
}

@(test)
port__encoder__geometry__geotype__tests__rings_wound_against_mvt_are_reversed_and_stay_closed :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	got := wound_rings({{{0, 0}, {0, 9}, {9, 9}, {9, 0}, {0, 0}}, {{2, 2}, {3, 2}, {3, 3}, {2, 3}, {2, 2}}})
	want := [][][2]i32{{{0, 0}, {9, 0}, {9, 9}, {0, 9}, {0, 0}}, {{2, 2}, {2, 3}, {3, 3}, {3, 2}, {2, 2}}}
	testing.expectf(t, rings_equal(got, want), "got %v, want %v", got, want)
}

@(test)
port__encoder__geometry__geotype__tests__a_wound_ring_that_revisits_its_least_vertex_is_kept :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	ring := [][2]i32{{3702, 1966}, {-64, -64}, {-64, 10}, {-64, -64}, {-64, -64}, {3702, 1966}}
	once := wound_rings({ring})
	testing.expectf(t, rings_equal(wound_rings(once), once), "%v", once)
}

@(test)
port__encoder__geometry__geotype__tests__an_open_ring_is_reversed_without_gaining_a_closing_vertex :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	got := wound_rings({{{0, 0}, {0, 9}, {9, 9}}})
	want := [][][2]i32{{{0, 0}, {9, 9}, {0, 9}}}
	testing.expectf(t, rings_equal(got, want), "got %v, want %v", got, want)
}

@(test)
port__encoder__geometry__geotype__tests__rings_far_from_the_origin_are_wound_without_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	lo, hi := min(i32), max(i32)
	got := wound_rings({{{lo, lo}, {lo, hi}, {hi, hi}, {hi, lo}}})
	want := [][][2]i32{{{lo, lo}, {hi, lo}, {hi, hi}, {lo, hi}}}
	testing.expectf(t, rings_equal(got, want), "got %v, want %v", got, want)
}

@(test)
port__encoder__geometry__geotype__tests__a_ring_with_no_area_keeps_its_direction :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	got := wound_rings({{{0, 0}, {4, 4}, {8, 8}, {0, 0}}})
	want := [][][2]i32{{{0, 0}, {4, 4}, {8, 8}, {0, 0}}}
	testing.expectf(t, rings_equal(got, want), "got %v, want %v", got, want)
}

// Encode, serialize, parse, and decode a `Geometry_Values`.
// The input must already be in the dense canonical form that `from_encoded`
// produces (i.e. built via a previous `roundtrip` call, not via `push_*`).
roundtrip :: proc(t: ^testing.T, decoded: ^Geometry_Values) -> (out: Geometry_Values, ok: bool) {
	enc := encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	err := geometry_values_write_to(geometry_values_clone(decoded), &enc, &codecs)
	if !testing.expectf(t, err == nil, "Failed to encode: %v", err) {
		return {}, false
	}

	p := parser_default()
	rest, parsed, parse_err := raw_geometry_from_bytes(enc.data[:], &p)
	parsed = assert_empty(t, rest, parsed, parse_err)

	d := decoder_default()
	defer decoder_destroy(&d)
	decode_err: Mlt_Error
	out, decode_err = raw_geometry_decode(parsed, &d)
	if !testing.expectf(t, decode_err == nil, "Failed to decode: %v", decode_err) {
		return {}, false
	}
	return out, true
}

// Build a `Geometry_Values` from a sequence of geometries via `push_geom` and
// perform a two-cycle encode/decode:
//
// 1. push -> encode -> decode  (`canonical`): exercises `push_geom` and
//    `normalize_geometry_offsets`; normalizes the sparse push_* layout to
//    the dense form that `from_encoded` always returns.
// 2. canonical -> encode -> decode  (`output`): verifies idempotency of
//    encode/decode on the canonical form
//
// Comparing `canonical == output` catches both panics in the push path
// and silent data corruption in encode/decode
roundtrip_via_push :: proc(
	t: ^testing.T,
	geoms: []geo_types.Geometry(i32),
) -> (
	canonical, output: Geometry_Values,
	ok: bool,
) {
	pushed: Geometry_Values
	for &g in geoms {
		geometry_values_push_geom(&pushed, &g)
	}
	canonical = roundtrip(t, &pushed) or_return
	output = roundtrip(t, &canonical) or_return
	return canonical, output, true
}

// A random length from `lo` up to, not including, `hi`.
draw_len :: proc(lo, hi: int) -> int {
	return rand.int_range(lo, hi)
}

arb_coord :: proc() -> [2]i32 {
	x := i32(rand.uint32())
	y := i32(rand.uint32())
	return {x, y}
}

arb_coords :: proc(lo, hi: int) -> [dynamic][2]i32 {
	n := draw_len(lo, hi)
	out := make([dynamic][2]i32, 0, n + 1)
	for _ in 0 ..< n {
		append(&out, arb_coord())
	}
	return out
}

arb_point :: proc() -> geo_types.Geometry(i32) {
	return geo_types.Point(i32){arb_coord()}
}

arb_line_string :: proc(lo, hi: int) -> geo_types.Geometry(i32) {
	return geo_types.Line_String(i32){arb_coords(lo, hi)}
}

// A polygon of one exterior ring, closed explicitly, no holes.
arb_closed_polygon :: proc(lo, hi: int) -> geo_types.Polygon(i32) {
	coords := arb_coords(lo, hi)
	append(&coords, coords[0])
	return geo_types.polygon_make(geo_types.Line_String(i32){coords}, make([dynamic]geo_types.Line_String(i32)))
}

arb_multi_line_string :: proc() -> geo_types.Geometry(i32) {
	n := draw_len(2, 5)
	lines := make([dynamic]geo_types.Line_String(i32), 0, n)
	for _ in 0 ..< n {
		append(&lines, geo_types.Line_String(i32){arb_coords(2, 6)})
	}
	return geo_types.Multi_Line_String(i32){lines}
}

arb_multi_polygon :: proc() -> geo_types.Geometry(i32) {
	polygons := make([dynamic]geo_types.Polygon(i32), 0, 1)
	append(&polygons, arb_closed_polygon(3, 6))
	return geo_types.Multi_Polygon(i32){polygons}
}

arb_geom :: proc() -> geo_types.Geometry(i32) {
	switch rand.int_max(6) {
	case 0:
		// Point
		return arb_point()
	case 1:
		// LineString
		return arb_line_string(2, 10)
	case 2:
		// Polygon (single exterior ring, no holes)
		return arb_closed_polygon(3, 8)
	case 3:
		// MultiPoint
		coords := arb_coords(2, 8)
		points := make([dynamic]geo_types.Point(i32), 0, len(coords))
		for c in coords {
			append(&points, geo_types.Point(i32){c})
		}
		return geo_types.Multi_Point(i32){points}
	case 4:
		// MultiLineString
		return arb_multi_line_string()
	case:
		// MultiPolygon
		return arb_multi_polygon()
	}
}

is_variant :: proc(g: geo_types.Geometry(i32), $T: typeid) -> bool {
	_, ok := g.(T)
	return ok
}

any_variant :: proc(geoms: []geo_types.Geometry(i32), $T: typeid) -> bool {
	for g in geoms {
		if is_variant(g, T) {
			return true
		}
	}
	return false
}

// Random geometries of the types `A` and `B`, drawn anew until both are among
// them.
arb_mixed_geoms :: proc(lo, hi: int, $A, $B: typeid) -> []geo_types.Geometry(i32) {
	for {
		n := draw_len(lo, hi)
		geoms := make([dynamic]geo_types.Geometry(i32), 0, n)
		for _ in 0 ..< n {
			g := arb_geom()
			if is_variant(g, A) || is_variant(g, B) {
				append(&geoms, g)
			}
		}
		if any_variant(geoms[:], A) && any_variant(geoms[:], B) {
			return geoms[:]
		}
	}
}

// Mixing `LineString` with `MultiLineString`
arb_mixed_linestring_geoms :: proc() -> []geo_types.Geometry(i32) {
	return arb_mixed_geoms(2, 12, geo_types.Line_String(i32), geo_types.Multi_Line_String(i32))
}

// Mixing `Point` with `MultiPoint`
arb_mixed_point_geoms :: proc() -> []geo_types.Geometry(i32) {
	return arb_mixed_geoms(2, 12, geo_types.Point(i32), geo_types.Multi_Point(i32))
}

// Mixing `Polygon` with `MultiPolygon`
arb_mixed_polygon_geoms :: proc() -> []geo_types.Geometry(i32) {
	return arb_mixed_geoms(2, 8, geo_types.Polygon(i32), geo_types.Multi_Polygon(i32))
}

// Geometries of `a` and `b` at random, drawn anew until both `A` and `B` are
// among them.
arb_cross_geoms :: proc(
	lo, hi: int,
	$A, $B: typeid,
	a: proc() -> geo_types.Geometry(i32),
	b: proc() -> geo_types.Geometry(i32),
) -> []geo_types.Geometry(i32) {
	for {
		n := draw_len(lo, hi)
		geoms := make([dynamic]geo_types.Geometry(i32), 0, n)
		for _ in 0 ..< n {
			append(&geoms, a() if rand.int_max(2) == 0 else b())
		}
		if any_variant(geoms[:], A) && any_variant(geoms[:], B) {
			return geoms[:]
		}
	}
}

// Mixing `Point` with `MultiLineString`
arb_cross_point_mls_geoms :: proc() -> []geo_types.Geometry(i32) {
	return arb_cross_geoms(
		2,
		12,
		geo_types.Point(i32),
		geo_types.Multi_Line_String(i32),
		arb_point,
		arb_multi_line_string,
	)
}

// Mixing `Point` with `MultiPolygon`.
arb_cross_point_mpoly_geoms :: proc() -> []geo_types.Geometry(i32) {
	return arb_cross_geoms(2, 10, geo_types.Point(i32), geo_types.Multi_Polygon(i32), arb_point, arb_multi_polygon)
}

// Mixing `LineString` with `MultiPolygon`
arb_cross_ls_mpoly_geoms :: proc() -> []geo_types.Geometry(i32) {
	return arb_cross_geoms(
		2,
		10,
		geo_types.Line_String(i32),
		geo_types.Multi_Polygon(i32),
		proc() -> geo_types.Geometry(i32) {return arb_line_string(2, 8)},
		arb_multi_polygon,
	)
}

// One proptest case: draw the geometries, round-trip them twice, compare.
roundtrip_case :: proc(t: ^testing.T, draw: proc() -> []geo_types.Geometry(i32)) {
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geoms := draw()
	canonical, output, ok := roundtrip_via_push(t, geoms)
	if !ok {
		return
	}
	testing.expectf(t, geometry_values_equal(&output, &canonical), "output %v != canonical %v", output, canonical)
}

@(test)
port__encoder__geometry__geotype__tests__test_geometry_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		roundtrip_case(t, proc() -> []geo_types.Geometry(i32) {
			return slice.clone([]geo_types.Geometry(i32){arb_geom()})
		})
	})
}

@(test)
port__encoder__geometry__geotype__tests__test_mixed_linestring_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		roundtrip_case(t, arb_mixed_linestring_geoms)
	})
}

@(test)
port__encoder__geometry__geotype__tests__test_mixed_point_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		roundtrip_case(t, arb_mixed_point_geoms)
	})
}

@(test)
port__encoder__geometry__geotype__tests__test_mixed_polygon_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		roundtrip_case(t, arb_mixed_polygon_geoms)
	})
}

@(test)
port__encoder__geometry__geotype__tests__test_cross_point_mls_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "encoder does not implement this correctly") do return
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		roundtrip_case(t, arb_cross_point_mls_geoms)
	})
}

@(test)
port__encoder__geometry__geotype__tests__test_cross_point_mpoly_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_ignored(t, "encoder does not implement this correctly") do return
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		roundtrip_case(t, arb_cross_point_mpoly_geoms)
	})
}

@(test)
port__encoder__geometry__geotype__tests__test_cross_ls_mpoly_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		roundtrip_case(t, arb_cross_ls_mpoly_geoms)
	})
}

// Verifies that a Morton-encoded vertex dictionary is fully expanded inside `from_encoded`.
// This ensures `Geometry_Values` always holds flat `(x, y)` pairs.
@(test)
port__encoder__geometry__geotype__tests__test_morton_vertex_dictionary_expansion :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)

	// Morton vertex dictionary: 3 unique entries.
	// Raw codes [0, 16, 32] -> delta-encoded as [0, 16, 16].
	// The MortonDelta logical encoding means the decoder will undo the delta,
	// then decode each Morton code to an (x, y) pair.
	raw_bytes := make([dynamic]u8)
	for v in ([]u64{0, 16, 16}) {
		dynamic_write_varint(&raw_bytes, v)
	}

	morton_dict := Encoded_Stream {
		meta = Stream_Meta {
			stream_type = Dictionary_Type.Morton,
			encoding = Int_Encoding {
				logical = Vertex_Logical(Morton{bits = 3, shift = 0}),
				physical = Physical_Encoding_Var_Int{},
			},
			num_values = 3, // 3 dictionary entries -> 3 physical u32 values
		},
		data = raw_bytes,
	}

	// Assemble, serialize, parse, decode - same wire layout as geometry encoder:
	// stream count, then meta (geom type), parts, vertex offsets, Morton dict.
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	enc := encoder_explicit(explicit_encoder_all(INT_ENCODER_VARINT))
	defer encoder_destroy(&enc)
	dynamic_write_varint(&enc.data, u32(4))
	ctx := stream_ctx_geom(Length_Type.Var_Binary, "meta")
	testing.expect_value(t, codecs_write_int_stream(&codecs, []u32{u32(Geometry_Type.Line_String)}, &ctx, &enc), nil)
	ctx = stream_ctx_geom(Length_Type.Parts, "parts")
	testing.expect_value(t, codecs_write_int_stream(&codecs, []u32{4}, &ctx, &enc), nil)
	ctx = stream_ctx_geom(Offset_Type.Vertex, "vertex")
	testing.expect_value(t, codecs_write_int_stream(&codecs, []u32{0, 1, 2, 1}, &ctx, &enc), nil)
	testing.expect_value(t, dynamic_write_stream(&enc.data, &morton_dict), nil)
	buffer := slice.clone(enc.data[:])

	p := parser_default()
	rest, parsed, err := raw_geometry_from_bytes(buffer, &p)
	parsed = assert_empty(t, rest, parsed, err)
	testing.expect_value(t, p.budget.bytes_used, 72)

	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, decode_err := raw_geometry_decode(parsed, &d)
	if !testing.expect_value(t, decode_err, nil) {
		return
	}
	testing.expect_value(t, d.budget.bytes_used, 100)
	vertices, has_vertices := decoded.vertices.?
	testing.expect(t, has_vertices && slice.equal(vertices[:], []i32{0, 0, 4, 0, 0, 4, 4, 0}))

	geom, geom_err := geometry_values_to_geojson(&decoded, 0)
	testing.expect_value(t, geom_err, nil)
	want := wkt_line_string({{0, 0}, {4, 0}, {0, 4}, {4, 0}})
	testing.expectf(t, geo_types.geometry_equal(&geom, &want), "got %v, want %v", geom, want)
}

@(test)
port__encoder__geometry__geotype__tests__tessellation_tests__a_hole_reaching_past_the_bounding_box_of_its_shell_is_tessellated :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	shell := make([dynamic][2]i32)
	for i in i32(0) ..= 100 {
		append(&shell, [2]i32{i, 0})
	}
	append(&shell, [2]i32{100, 100}, [2]i32{0, 100}, [2]i32{0, 0})
	hole := [][2]i32{{10, 40}, {40, 40}, {30, -5}, {10, 40}}
	polygon := wkt_polygon({shell[:], hole})
	g := geometry_values_make_tessellated()
	geometry_values_push_geom(&g, &polygon)
	offsets, ok := g.triangle_offsets.?
	if !testing.expect(t, ok && len(offsets) > 1, "triangle offsets") {
		return
	}
	testing.expect(t, offsets[1] > 0)
}

@(test)
port__encoder__geometry__geotype__tests__tessellation_tests__earcut_polygon_indices_in_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	polygon := wkt_polygon({{{0, 0}, {10, 0}, {10, 10}, {0, 10}, {0, 0}}})
	g := geometry_values_make_tessellated()
	geometry_values_push_geom(&g, &polygon)
	tris, has_tris := g.triangle_offsets.?
	if !testing.expect(t, has_tris && len(tris) > 1, "triangle offsets") {
		return
	}
	n := tris[1]
	testing.expect(t, n > 0, "expected at least one triangle")
	ib, has_ib := g.index_buffer.?
	if !testing.expect(t, has_ib, "index buffer") {
		return
	}
	testing.expect_value(t, len(ib), int(n) * 3)
	// 4 unique (non-closing) vertices -> indices in 0..4
	in_range := true
	for i in ib {
		in_range &&= i < 4
	}
	testing.expect(t, in_range)
}

@(test)
port__encoder__geometry__geotype__tests__tessellation_tests__earcut_vertex_offset_for_multi_polygon_parts :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geom := wkt_multi_polygon(
		{{{{0, 0}, {10, 0}, {10, 10}, {0, 10}, {0, 0}}}, {{{20, 0}, {30, 0}, {30, 10}, {20, 10}, {20, 0}}}},
	)
	g := geometry_values_make_tessellated()
	geometry_values_push_geom(&g, &geom)
	ib, has_ib := g.index_buffer.?
	if !testing.expect(t, has_ib, "index buffer") {
		return
	}
	tris, has_tris := g.triangle_offsets.?
	if !testing.expect(t, has_tris, "triangle offsets") {
		return
	}
	if !testing.expect_value(t, len(tris), 2) {
		return
	}
	total := int(tris[1])
	testing.expect_value(t, len(ib), total * 3)
	// First quad: 4 verts -> 2 triangles, 6 indices
	split := 6
	if !testing.expect(t, len(ib) >= split) {
		return
	}
	first, second := ib[:split], ib[split:]
	first_ok, second_ok := true, true
	for i in first {
		first_ok &&= i < 4
	}
	for i in second {
		second_ok &&= 4 <= i && i < 8
	}
	testing.expectf(t, first_ok, "first polygon indices should reference verts 0..4: %v", first)
	testing.expectf(t, second_ok, "second polygon indices should reference verts 4..8: %v", second)
}

square :: proc(x: i32) -> geo_types.Polygon(i32) {
	return wkt_polygon_of({{{x, 0}, {x + 10, 0}, {x + 10, 10}, {x, 10}, {x, 0}}})
}

triangles :: proc(geometry: ^geo_types.Geometry(i32)) -> []u32 {
	g := geometry_values_make_tessellated()
	geometry_values_push_geom(&g, geometry)
	if ib, ok := g.index_buffer.?; ok {
		return ib[:]
	}
	return {}
}

canonical_triangles :: proc(t: ^testing.T, indices: []u32, loc := #caller_location) -> [][3]u32 {
	testing.expect_value(t, len(indices) % 3, 0, loc = loc)
	out := make([dynamic][3]u32)
	for i := 0; i + 3 <= len(indices); i += 3 {
		a, b, c := indices[i], indices[i + 1], indices[i + 2]
		rotations := [3][3]u32{{a, b, c}, {b, c, a}, {c, a, b}}
		least := rotations[0]
		for r in rotations[1:] {
			if triangle_less(r, least) {
				least = r
			}
		}
		append(&out, least)
	}
	slice.sort_by(out[:], triangle_less)
	return out[:]
}

triangle_less :: proc(a, b: [3]u32) -> bool {
	for i in 0 ..< 3 {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

@(test)
port__encoder__geometry__geotype__tests__tessellation_tests__a_polygon_of_one_repeated_coordinate_has_no_triangles :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	point := wkt_polygon({{{5, 5}, {5, 5}, {5, 5}}})
	got := triangles(&point)
	testing.expectf(t, len(got) == 0, "got %v", got)
}

@(test)
port__encoder__geometry__geotype__tests__tessellation_tests__a_one_coordinate_polygon_still_shifts_the_next_polygons_indices :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	polygons := make([dynamic]geo_types.Polygon(i32))
	append(&polygons, wkt_polygon_of({{{5, 5}}}), square(20))
	geometry: geo_types.Geometry(i32) = geo_types.Multi_Polygon(i32){polygons}
	got := canonical_triangles(t, triangles(&geometry))
	want := canonical_triangles(t, {3, 4, 1, 1, 2, 3})
	testing.expectf(t, slice.equal(got, want), "got %v, want %v", got, want)
}

@(test)
port__encoder__geometry__geotype__tests__tessellation_tests__a_self_intersecting_ring_is_cut_although_its_signed_area_is_zero :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	bowtie := wkt_polygon({{{0, 0}, {10, 10}, {0, 10}, {10, 0}, {0, 0}}})
	got := triangles(&bowtie)
	testing.expectf(t, slice.equal(got, []u32{1, 0, 3}), "got %v", got)
}

@(test)
port__encoder__geometry__geotype__tests__tessellation_tests__a_spike_with_a_hole_of_one_repeated_point_is_cut_without_the_hole :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	repeated := make([][2]i32, 8)
	for &c in repeated {
		c = {1232, 1232}
	}
	spike := wkt_polygon(
		{
			{
				{542, 543},
				{543, 543},
				{543, 2657},
				{543, 543},
				{543, 543},
				{543, 543},
				{543, 543},
				{543, 543},
				{542, 543},
			},
			repeated,
			{{1232, 1232}, {1232, 716}, {1232, 1232}, {1232, 2096}, {2096, 2096}, {2096, 2096}, {1232, 1232}},
		},
	)
	got := triangles(&spike)
	testing.expectf(t, len(got) == 0, "got %v", got)
}

@(test)
port__encoder__geometry__geotype__tests__tessellation_tests__a_hole_without_area_is_skipped_but_counted :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	holed := square(0)
	// A polygon's rings are closed.
	hole := geo_types.Line_String(i32){wkt_coords({{2, 2}, {3, 3}})}
	geo_types.line_string_close(&hole)
	append(&holed.interiors, hole)
	polygons := make([dynamic]geo_types.Polygon(i32))
	append(&polygons, holed, square(20))
	geometry: geo_types.Geometry(i32) = geo_types.Multi_Polygon(i32){polygons}
	actual := triangles(&geometry)
	expected := []u32{2, 3, 0, 0, 1, 2, 8, 9, 6, 6, 7, 8}
	if !testing.expect_value(t, len(actual), len(expected)) {
		return
	}
	testing.expect(t, slice.equal(canonical_triangles(t, actual[:6]), canonical_triangles(t, expected[:6])))
	testing.expect(t, slice.equal(canonical_triangles(t, actual[6:]), canonical_triangles(t, expected[6:])))
}

a_geometry_without_its_own_type_pushes_as_its_equivalent :: proc(
	t: ^testing.T,
	geometry: geo_types.Geometry(i32),
	equivalent: geo_types.Geometry(i32),
) {
	geometry, equivalent := geometry, equivalent
	got := geometry_values_with_geom({}, &geometry)
	want := geometry_values_with_geom({}, &equivalent)
	testing.expectf(t, geometry_values_equal(&got, &want), "got %v, want %v", got, want)
}

@(test)
port__encoder__geometry__geotype__tests__a_geometry_without_its_own_type_pushes_as_its_equivalent__case_1_line :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_geometry_without_its_own_type_pushes_as_its_equivalent(
		t,
		geo_types.Line(i32){[2]i32{0, 0}, [2]i32{5, 5}},
		wkt_line_string({{0, 0}, {5, 5}}),
	)
}

@(test)
port__encoder__geometry__geotype__tests__a_geometry_without_its_own_type_pushes_as_its_equivalent__case_2_triangle :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_geometry_without_its_own_type_pushes_as_its_equivalent(
		t,
		geo_types.triangle_make([2]i32{0, 0}, [2]i32{5, 0}, [2]i32{0, 5}),
		wkt_polygon({{{0, 0}, {5, 0}, {0, 5}, {0, 0}}}),
	)
}

@(test)
port__encoder__geometry__geotype__tests__a_geometry_without_its_own_type_pushes_as_its_equivalent__case_3_rect :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_geometry_without_its_own_type_pushes_as_its_equivalent(
		t,
		geo_types.rect_make([2]i32{0, 0}, [2]i32{5, 5}),
		wkt_polygon({{{5, 0}, {5, 5}, {0, 5}, {0, 0}, {5, 0}}}),
	)
}

@(test)
port__encoder__geometry__geotype__tests__a_geometry_collection_pushes_each_member_as_a_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	point := wkt_point(1, 2)
	line := wkt_line_string({{0, 0}, {5, 5}})
	members := make([dynamic]geo_types.Geometry(i32))
	append(&members, geo_types.geometry_clone(&point), geo_types.geometry_clone(&line))
	collection: geo_types.Geometry(i32) = geo_types.Geometry_Collection(i32){members}
	got := geometry_values_with_geom({}, &collection)
	want := geometry_values_with_geom(geometry_values_with_geom({}, &point), &line)
	testing.expectf(t, geometry_values_equal(&got, &want), "got %v, want %v", got, want)
}

// Writes `None`, or `Some([..])` of the offsets.
debug_offsets :: proc(b: ^strings.Builder, offsets: Maybe([dynamic]u32)) {
	v, ok := offsets.?
	if !ok {
		strings.write_string(b, "None")
		return
	}
	strings.write_string(b, "Some([")
	for x, i in v {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		fmt.sbprintf(b, "%d", x)
	}
	strings.write_string(b, "])")
}

@(test)
port__encoder__geometry__geotype__tests__a_multi_polygon_fills_every_offset_level :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geom := wkt_multi_polygon({{{{0, 0}, {5, 0}, {0, 5}, {0, 0}}}, {{{10, 10}, {15, 10}, {10, 15}, {10, 10}}}})
	geometry := geometry_values_with_geom({}, &geom)
	b := strings.builder_make()
	debug_offsets(&b, geometry.geometry_offsets)
	strings.write_string(&b, " ")
	debug_offsets(&b, geometry.part_offsets)
	strings.write_string(&b, " ")
	debug_offsets(&b, geometry.ring_offsets)
	testing.expect_value(t, strings.to_string(b), "Some([0, 2]) Some([0, 1, 2]) Some([0, 3, 6])")
}

@(test)
port__encoder__geometry__geotype__a_wound_layer_keeps_all_but_the_winding :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	against := [][2]i32{{0, 0}, {0, 9}, {9, 9}, {9, 0}, {0, 0}}
	builder, err := tile_layer_builder("l", 4096)
	testing.expect_value(t, err, nil)
	rank, rank_err := tile_layer_builder_add_property(&builder, "rank", .I32)
	testing.expect_value(t, rank_err, nil)
	geoms := []geo_types.Geometry(i32) {
		wkt_polygon({against}),
		wkt_line_string({{5, 5}, {1, 1}}),
		wkt_multi_polygon({{against}, {against, against}}),
	}
	for geom, i in geoms {
		feature := tile_layer_builder_feature(&builder, geom)
		tile_feature_builder_id(&feature, u64(i))
		_, prop_err := tile_feature_builder_property(&feature, rank, Prop_Value_I32(i32(i)))
		testing.expect_value(t, prop_err, nil)
		testing.expect_value(t, tile_feature_builder_finish(&feature), nil)
	}
	layer := tile_layer_builder_finish(&builder)

	track: mem.Tracking_Allocator
	got := wound_layer(&layer, tracked_begin(&track))
	want := tile_layer_clone(&layer)
	for &feature in want.features {
		feature.geometry = wound_geometry(&feature.geometry)
	}
	testing.expect(t, tile_layer_equal(&got, &want))
	testing.expect(t, !tile_layer_equal(&got, &layer))
	tile_layer_destroy(&got)
	tracked_end(t, &track, "wound_layer")
}

// `coord_count` only sizes buffers, so no layer's bytes show a wrong one.
@(test)
port__encoder__geometry__geotype__coord_count_counts_every_stored_coordinate :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	at :: proc(x, y: i32) -> [2]i32 {
		return {x, y}
	}
	ring, hole := [][2]i32{{0, 0}, {9, 0}, {9, 9}, {0, 0}}, [][2]i32{{2, 1}, {3, 1}, {3, 2}, {2, 1}}
	members := make([dynamic]geo_types.Geometry(i32))
	append(&members, wkt_point(1, 1), wkt_line_string({{0, 0}, {1, 1}}))
	Case :: struct {
		geom:  geo_types.Geometry(i32),
		count: int,
	}
	cases := []Case {
		{wkt_point(1, 2), 1},
		{geo_types.Line(i32){at(0, 0), at(1, 1)}, 2},
		{wkt_line_string({{0, 0}, {1, 1}, {2, 0}}), 3},
		{wkt_polygon({ring, hole}), 8},
		{wkt_multi_point({{0, 0}, {1, 1}}), 2},
		{wkt_multi_line_string({{{0, 0}, {1, 1}}, {}, {{4, 4}}}), 3},
		{wkt_multi_polygon({{ring}, {ring, hole}}), 12},
		{geo_types.Triangle(i32){at(0, 0), at(1, 0), at(0, 1)}, 4},
		{geo_types.Rect(i32){at(0, 0), at(1, 1)}, 5},
		{geo_types.Geometry_Collection(i32){members}, 3},
	}
	for &c in cases {
		testing.expectf(t, coord_count(&c.geom) == c.count, "%v: %d", c.geom, coord_count(&c.geom))
	}
}
