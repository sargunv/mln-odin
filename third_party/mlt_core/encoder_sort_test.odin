#+test
#+private file
package mln_third_party_mlt_core

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"

import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

pt :: proc(x: i32, y: i32) -> geo_types.Geometry(i32) {
	return geo_types.Point(i32){[2]i32{x, y}}
}

poly_square :: proc(x0: i32, y0: i32, side: i32) -> geo_types.Geometry(i32) {
	ring := [][2]i32{{x0, y0}, {x0 + side, y0}, {x0 + side, y0 + side}, {x0, y0 + side}, {x0, y0}}
	return wkt_polygon({ring})
}

// Encode + serialize + parse + decode a `Geometry_Values` (round-trip).
roundtrip_geom :: proc(t: ^testing.T, decoded: ^Geometry_Values, loc := #caller_location) -> Geometry_Values {
	enc := encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	err := geometry_values_write_to(geometry_values_clone(decoded), &enc, &codecs)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("encode failed: %v", err), loc)
	}
	buf := enc.data[:]

	p := parser_default()
	rest, parsed, parse_err := raw_geometry_from_bytes(buf, &p)
	parsed = assert_empty(t, rest, parsed, parse_err, loc)
	d := decoder_default()
	defer decoder_destroy(&d)
	result, decode_err := raw_geometry_decode(parsed, &d)
	if decode_err != nil {
		testing.fail_now(t, fmt.tprintf("decode failed: %v", decode_err), loc)
	}
	testing.expect(t, d.budget.bytes_used > 0, "decoder should consume bytes after decode", loc = loc)
	return result
}

// Build the canonical (dense, wire-decoded) form of an ordered geometry sequence.
canonical :: proc(t: ^testing.T, geoms: []geo_types.Geometry(i32)) -> Geometry_Values {
	decoded: Geometry_Values
	for &g in geoms {
		geometry_values_push_geom(&decoded, &g)
	}
	return roundtrip_geom(t, &decoded)
}

// Build a `Tile_Layer` from `geoms` and `ids`, apply `tile_layer_sort`, and
// return it. The layer takes clones of the geometries.
layer_after_sort :: proc(
	t: ^testing.T,
	geoms: []geo_types.Geometry(i32),
	ids: []u64,
	strategy: Sort_Strategy,
	loc := #caller_location,
) -> Tile_Layer {
	features := make([dynamic]Tile_Feature, 0, len(geoms))
	for i in 0 ..< min(len(geoms), len(ids)) {
		append(
			&features,
			Tile_Feature {
				id = ids[i],
				geometry = geo_types.geometry_clone(&geoms[i]),
				properties = make([dynamic]Prop_Value),
				allocator = context.allocator,
			},
		)
	}

	layer, err := tile_layer_from_parts("test", 4096, make([dynamic]string), features)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("from_parts failed: %v", err), loc)
	}

	params := curve_params(&layer)
	tile_layer_sort(&layer, strategy, params)
	return layer
}

// Sort, then encode+decode the result and compare to `canonical(expected)`.
assert_sort_roundtrip :: proc(
	t: ^testing.T,
	geoms: []geo_types.Geometry(i32),
	ids: []u64,
	strategy: Sort_Strategy,
	expected: []geo_types.Geometry(i32),
	loc := #caller_location,
) {
	layer := layer_after_sort(t, geoms, ids, strategy, loc)

	sorted_decoded: Geometry_Values
	for &f in layer.features {
		geometry_values_push_geom(&sorted_decoded, &f.geometry)
	}

	after_roundtrip := roundtrip_geom(t, &sorted_decoded, loc)
	expected_canonical := canonical(t, expected)

	testing.expectf(
		t,
		geometry_values_equal(&after_roundtrip, &expected_canonical),
		"\nsorted geometry did not match expected after encode->decode round-trip" +
		"\nvector_types after sort: %v" +
		"\nvector_types expected:   %v",
		sorted_decoded.vector_types,
		expected_canonical.vector_types,
		loc = loc,
	)
}

layer_ids :: proc(layer: ^Tile_Layer) -> []Maybe(u64) {
	out := make([]Maybe(u64), len(layer.features))
	for &f, i in layer.features {
		out[i] = f.id
	}
	return out
}

some :: proc(ids: ..u64) -> []Maybe(u64) {
	out := make([]Maybe(u64), len(ids))
	for id, i in ids {
		out[i] = id
	}
	return out
}

expect_ids :: proc(t: ^testing.T, layer: ^Tile_Layer, expected: []Maybe(u64), loc := #caller_location) {
	ids := layer_ids(layer)
	testing.expectf(t, slice.equal(ids, expected), "got %v, want %v", ids, expected, loc = loc)
}

// ── pure Points ──────────────────────────────────────────────────────────

@(test)
port__encoder__sort__tests__pure_points_id_sort_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	assert_sort_roundtrip(t, {pt(0, 0), pt(1, 1), pt(2, 2)}, {3, 2, 1}, .Id, {pt(2, 2), pt(1, 1), pt(0, 0)})
}

// ── pure LineStrings ─────────────────────────────────────────────────────

@(test)
port__encoder__sort__tests__pure_linestrings_id_sort_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	assert_sort_roundtrip(
		t,
		{wkt_line_string({{0, 0}, {0, 10}}), wkt_line_string({{5, 5}, {10, 10}})},
		{2, 1},
		.Id,
		{wkt_line_string({{5, 5}, {10, 10}}), wkt_line_string({{0, 0}, {0, 10}})},
	)
}

// ── [Point, LineString, Point] ────────────────────────────────────────────

@(test)
port__encoder__sort__tests__point_line_point_id_sort_to_line_point_point_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	assert_sort_roundtrip(
		t,
		{pt(0, 0), wkt_line_string({{1, 0}, {1, 5}}), pt(5, 5)},
		{3, 1, 2},
		.Id,
		{wkt_line_string({{1, 0}, {1, 5}}), pt(5, 5), pt(0, 0)},
	)
}

@(test)
port__encoder__sort__tests__point_line_point_id_sort_to_point_point_line_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	assert_sort_roundtrip(
		t,
		{pt(0, 0), wkt_line_string({{1, 0}, {1, 5}}), pt(5, 5)},
		{1, 3, 2},
		.Id,
		{pt(0, 0), pt(5, 5), wkt_line_string({{1, 0}, {1, 5}})},
	)
}

// ── [Point, Polygon, Point] ───────────────────────────────────────────────

@(test)
port__encoder__sort__tests__point_polygon_point_id_sort_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	assert_sort_roundtrip(
		t,
		{pt(0, 0), poly_square(10, 10, 5), pt(5, 5)},
		{2, 1, 3},
		.Id,
		{poly_square(10, 10, 5), pt(0, 0), pt(5, 5)},
	)
}

// ── spatial Morton sort ───────────────────────────────────────────────────

@(test)
port__encoder__sort__tests__point_line_point_morton_sort_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	assert_sort_roundtrip(
		t,
		{pt(2, 0), wkt_line_string({{0, 0}, {0, 5}}), pt(1, 0)},
		{1, 2, 3},
		.Spatial_Morton,
		{wkt_line_string({{0, 0}, {0, 5}}), pt(1, 0), pt(2, 0)},
	)
}

@(test)
port__encoder__sort__tests__chain_sort_starts_nearest_the_origin_and_follows_the_previous_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_after_sort(
		t,
		{pt(100, 100), wkt_line_string({{10, 0}, {10, 50}}), pt(12, 52), pt(1, 1), pt(90, 95)},
		{1, 2, 3, 4, 5},
		.Chain,
	)

	expect_ids(t, &layer, some(4, 2, 3, 5, 1))
}

@(test)
port__encoder__sort__tests__chain_sort_enters_a_multi_line_with_an_empty_first_part_at_its_first_stored_vertex :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	multi_line := wkt_multi_line_string({{}, {{2, 2}, {3, 3}}})
	layer := layer_after_sort(t, {pt(50, 50), multi_line}, {1, 2}, .Chain)

	expect_ids(t, &layer, some(2, 1))
}

@(test)
port__encoder__sort__tests__chain_sort_takes_features_sharing_a_start_in_index_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_after_sort(
		t,
		{pt(5, 5), wkt_line_string({{5, 5}, {9, 9}}), pt(5, 5), pt(9, 9)},
		{1, 2, 3, 4},
		.Chain,
	)

	expect_ids(t, &layer, some(1, 2, 4, 3))
}

@(test)
port__encoder__sort__tests__chain_sort_under_vertex_sort_follows_the_multi_point_end_it_stores :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_after_sort(
		t,
		{wkt_multi_point({{0, 0}, {100, 0}, {1, 0}}), pt(2, 0), pt(101, 0)},
		{1, 2, 3},
		.Unsorted,
	)
	params := curve_params(&layer)

	order := sort_order(&layer, .Chain, params, true)
	permuted, ok := order.(Order_Permuted)
	if !ok {
		testing.fail_now(t, "chain sort permutes the features")
	}
	testing.expect(t, slice.equal(permuted[:], []u32{0, 2, 1}))
}

@(test)
port__encoder__sort__tests__chain_sort_leaves_a_wound_polygon_at_its_stored_last_vertex :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_after_sort(
		t,
		{wkt_polygon({{{0, 0}, {0, 10}, {10, 10}, {10, 0}, {0, 0}}}), pt(3, 0), pt(1, 10)},
		{1, 2, 3},
		.Chain,
	)

	expect_ids(t, &layer, some(1, 3, 2))
}

@(test)
port__encoder__sort__tests__chain_sort_leaves_a_closed_polygon_at_its_last_stored_vertex :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_after_sort(t, {poly_square(0, 0, 10), pt(3, 0), pt(0, 12)}, {1, 2, 3}, .Chain)

	expect_ids(t, &layer, some(1, 3, 2))
}

@(test)
port__encoder__sort__tests__chain_sort_matches_a_brute_force_walk_over_scattered_lines :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	lines := make([][2][2]i32, 3000)
	for i in u32(0) ..< 3000 {
		x := i32((i * 2_654_435_761) % 64)
		y := i32((i * 40_503) % 32)
		dx := i32(i % 7) - 3
		lines[i] = {{x * 8, y * 8}, {x * 8 + dx * 9, y * 8 + 5}}
	}
	geoms := make([]geo_types.Geometry(i32), len(lines))
	for &line, i in lines {
		geoms[i] = wkt_line_string(line[:])
	}
	ids := make([]u64, len(geoms))
	for i in 0 ..< len(ids) {
		ids[i] = u64(i)
	}

	layer := layer_after_sort(t, geoms, ids, .Chain)

	left := make([dynamic]int, 0, len(lines))
	for i in 0 ..< len(lines) {
		append(&left, i)
	}
	at := [2]i32{0, 0}
	expected := make([dynamic]Maybe(u64), 0, len(lines))
	for len(left) > 0 {
		// `min_by_key` over `(distance, line)`; lines are distinct, so the
		// key has no ties.
		best := 0
		best_key := [2]int{max(int), max(int)}
		for pos in 0 ..< len(left) {
			start := lines[left[pos]][0]
			key := [2]int{int(abs(start.x - at.x) + abs(start.y - at.y)), left[pos]}
			if key[0] < best_key[0] || (key[0] == best_key[0] && key[1] < best_key[1]) {
				best, best_key = pos, key
			}
		}
		line := left[best]
		ordered_remove(&left, best)
		append(&expected, u64(line))
		at = lines[line][1]
	}
	expect_ids(t, &layer, expected[:])
}

@(test)
port__encoder__sort__tests__chain_sort_breaks_ties_by_stored_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_after_sort(t, {pt(5, 0), pt(0, 5), pt(0, 5)}, {1, 2, 3}, .Chain)

	expect_ids(t, &layer, some(1, 2, 3))
}

// ── already-sorted is identity ────────────────────────────────────────────

@(test)
port__encoder__sort__tests__id_sort_already_sorted_is_identity_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geoms := []geo_types.Geometry(i32){pt(0, 0), wkt_line_string({{1, 0}, {1, 5}}), pt(5, 5)}
	assert_sort_roundtrip(t, geoms, {1, 2, 3}, .Id, geoms)
}

// ── ID column co-permuted with geometry ───────────────────────────────────

@(test)
port__encoder__sort__tests__id_column_co_permuted_with_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_after_sort(t, {pt(0, 0), wkt_line_string({{1, 0}, {1, 5}}), pt(5, 5)}, {3, 1, 2}, .Id)

	expect_ids(t, &layer, some(1, 2, 3))

	// Verify geometry types match expected order
	geom_types := make([dynamic]Geometry_Type)
	for &f in layer.features {
		gt, ok := geometry_type_try_from_geometry(&f.geometry)
		testing.expect(t, ok)
		append(&geom_types, gt)
	}
	testing.expect(t, slice.equal(geom_types[:], []Geometry_Type{.Line_String, .Point, .Point}))
}

// Build row-oriented tile layer from geometries and IDs (one feature per geometry).
build_tile_layer :: proc(
	t: ^testing.T,
	geoms: []geo_types.Geometry(i32),
	ids: []Maybe(u64),
	loc := #caller_location,
) -> Tile_Layer {
	testing.expect_value(t, len(geoms), len(ids), loc = loc)
	features := make([dynamic]Tile_Feature, 0, len(geoms))
	for i in 0 ..< min(len(geoms), len(ids)) {
		append(
			&features,
			Tile_Feature {
				id = ids[i],
				geometry = geo_types.geometry_clone(&geoms[i]),
				properties = make([dynamic]Prop_Value),
				allocator = context.allocator,
			},
		)
	}
	layer, err := tile_layer_from_parts("test", 4096, make([dynamic]string), features)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("from_parts failed: %v", err), loc)
	}
	return layer
}

// Use `id_enc` for the ID stream; `varint` for all other streams.
//
// The captures are from the context allocator, the test's arena.
for_id :: proc(id_enc: Int_Encoder) -> Explicit_Encoder {
	explicit := explicit_encoder_all(INT_ENCODER_VARINT)
	support.closure_destroy(&explicit.get_int_encoder)
	explicit.get_int_encoder = support.closure_create(id_enc, proc(env: rawptr, ctx: ^Stream_Ctx) -> Int_Encoder {
		return (^Int_Encoder)(env)^ if ctx.kind == .Id else INT_ENCODER_VARINT
	})
	return explicit
}

// Encode the layer with a given sort strategy, decode it back, and return what
// its tile holds.
// This tests the full encode->decode roundtrip, verifying that sorting was applied.
sort_encode_decode :: proc(
	t: ^testing.T,
	tile: ^Tile_Layer,
	sort_: Sort_Strategy,
	loc := #caller_location,
) -> Encoder04_Tile {
	enc_cfg := encoder_config_from_profile(Profile_Native(.Cellular4_G))
	enc := encoder_with_explicit(enc_cfg, for_id(INT_ENCODER_VARINT))
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	analysis, analyze_err := tile_layer_analyze(tile, false)
	testing.expectf(t, analyze_err == nil, "analyze tile: %v", analyze_err, loc = loc)
	staged := staged_layer_from_tile(tile, sort_, &analysis, false, curve_params(tile))
	out, err := staged_layer_encode_into(staged, enc, &codecs)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("encode failed: %v", err), loc)
	}

	// Serialize to bytes and reparse to get a `Layer01`.
	buf, buf_err := encoder_into_layer_bytes(out)
	if buf_err != nil {
		testing.fail_now(t, fmt.tprintf("into_layer_bytes failed: %v", buf_err), loc)
	}

	p := parser_default()
	rest, layer_back, parse_err := layer_from_bytes(buf[:], &p)
	layer_back = assert_empty(t, rest, layer_back, parse_err, loc)
	testing.expect(t, p.budget.bytes_used > 0, "parser should reserve bytes after parse", loc = loc)

	layer01 := into_layer01(t, layer_back, loc)

	d := decoder_default()
	defer decoder_destroy(&d)
	decoded := encoder04_into_tile(t, layer01, &d, loc)
	testing.expect(t, d.budget.bytes_used > 0, "decoder should consume bytes after decode", loc = loc)
	return decoded
}

encode_decode :: proc(
	t: ^testing.T,
	tile: ^Tile_Layer,
	cfg: Encoder_Config,
	loc := #caller_location,
) -> Encoder04_Tile {
	buf, err := tile_layer_encode(tile, cfg)
	if err != nil {
		testing.fail_now(t, fmt.tprintf("encode failed: %v", err), loc)
	}
	p := parser_default()
	rest, layer, parse_err := layer_from_bytes(buf[:], &p)
	layer = assert_empty(t, rest, layer, parse_err, loc)
	d := decoder_default()
	defer decoder_destroy(&d)
	return encoder04_into_tile(t, into_layer01(t, layer, loc), &d, loc)
}

scattered_points :: proc(count: u32) -> []geo_types.Geometry(i32) {
	out := make([]geo_types.Geometry(i32), count)
	for i in 0 ..< count {
		x := i32((i * 2_654_435_761) % 4096)
		y := i32((i * 40_503) % 4096)
		out[i] = pt(x, y)
	}
	return out
}

@(test)
port__encoder__sort__tests__chain_sort_encodes_scattered_points_in_the_chain_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geoms := scattered_points(600)
	ids := make([]Maybe(u64), len(geoms))
	expected := build_tile_layer(t, geoms, ids)
	params := curve_params(&expected)
	tile_layer_sort(&expected, .Chain, params)

	layer := build_tile_layer(t, geoms, ids)
	cfg := encoder_config_from_profile(Profile_Native(.Cellular4_G))
	decoded := encode_decode(t, &layer, encoder_config_with_chain_sort(cfg, true))

	expect_vertices(t, &decoded, vertices_from_source(&expected))
}

@(test)
port__encoder__sort__tests__default_config_keeps_the_source_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geoms := scattered_points(600)
	ids := make([]Maybe(u64), 600)
	for &id, i in ids {
		id = u64(599 - i)
	}
	layer := build_tile_layer(t, geoms, ids)
	decoded := encode_decode(t, &layer, encoder_config_from_profile(Profile_Native(.Cellular4_G)))

	testing.expectf(t, slice.equal(decoded.ids, ids), "got %v, want %v", decoded.ids, ids)
}

@(test)
port__encoder__sort__tests__hilbert_sort_reaches_a_layer_spread_over_the_whole_extent :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geoms := scattered_points(600)
	ids := make([]Maybe(u64), len(geoms))
	expected := build_tile_layer(t, geoms, ids)
	params := curve_params(&expected)
	tile_layer_sort(&expected, .Spatial_Hilbert, params)

	layer := build_tile_layer(t, geoms, ids)
	cfg := encoder_config_from_profile(Profile_Native(.Cellular4_G))
	decoded := encode_decode(t, &layer, encoder_config_with_spatial_hilbert_sort(cfg, true))

	expect_vertices(t, &decoded, vertices_from_source(&expected))
}

// Rebuild a flat vertex buffer from the feature geometries in source order.
vertices_from_source :: proc(source: ^Tile_Layer) -> []i32 {
	geom: Geometry_Values
	for &f in source.features {
		geometry_values_push_geom(&geom, &f.geometry)
	}
	return geometry_values_vertices(&geom)
}

// For the points and lines these tests encode, the decoded vertex buffer holds
// each feature's vertices in feature order.
expect_vertices :: proc(t: ^testing.T, decoded: ^Encoder04_Tile, want: []i32, loc := #caller_location) {
	for type in decoded.geometry.vector_types {
		testing.expect(t, type == .Point || type == .Line_String, "only points and lines", loc = loc)
	}
	got := geometry_values_vertices(&decoded.geometry)
	testing.expectf(t, slice.equal(got, want), "vertices: got %v, want %v", got, want, loc = loc)
}

@(test)
port__encoder__sort__tests__test_shared_morton_shift :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	// P1 at (0, -10), P2 at (-10, 0).
	// With shared shift = 10:
	// P1 shifted: (10, 0) -> interleave(10, 0) = 68
	// P2 shifted: (0, 10) -> interleave(0, 10) = 136
	// P1 (key 68) < P2 (key 136), so expected order: [P1(0,-10), P2(-10,0)].

	tile := build_tile_layer(t, {pt(0, -10), pt(-10, 0)}, {1, 2})
	source := sort_encode_decode(t, &tile, .Spatial_Morton)

	expect_vertices(t, &source, {0, -10, -10, 0})
}

@(test)
port__encoder__sort__tests__test_id_sort_nulls_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	tile := build_tile_layer(t, {pt(2, 2), pt(1, 1), pt(0, 0)}, {10, nil, 5})
	source := sort_encode_decode(t, &tile, .Id)

	// Expected order: [nil, 5, 10]
	testing.expectf(t, slice.equal(source.ids, []Maybe(u64){nil, 5, 10}), "got %v", source.ids)

	// Corresponding verts: [pt(1,1), pt(0,0), pt(2,2)] -> [1,1, 0,0, 2,2]
	expect_vertices(t, &source, {1, 1, 0, 0, 2, 2})
}

@(test)
port__encoder__sort__tests__test_mixed_geometry_morton_sort :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	// [Point(2,0), LineString(0,0 -> 0,5), Point(1,0)]
	// Morton keys (assuming shift 0):
	// P1(2,0) -> 4
	// LS(0,0) -> 0
	// P2(1,0) -> 1
	// Expected order: [LS, P2, P1]

	tile := build_tile_layer(t, {pt(2, 0), wkt_line_string({{0, 0}, {0, 5}}), pt(1, 0)}, {1, 2, 3})
	source := sort_encode_decode(t, &tile, .Spatial_Morton)

	types := source.geometry.vector_types[:]
	testing.expectf(t, slice.equal(types, []Geometry_Type{.Line_String, .Point, .Point}), "got %v", types)

	// Expected vertices: LS(0,0,0,5), P2(1,0), P1(2,0)
	expect_vertices(t, &source, {0, 0, 0, 5, 1, 0, 2, 0})
}

@(test)
port__encoder__sort__tests__id_sort_separates_the_two_largest_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := layer_after_sort(t, {pt(0, 0), pt(1, 1)}, {max(u64), max(u64) - 1}, .Id)

	expect_ids(t, &layer, some(max(u64) - 1, max(u64)))
}

@(test)
port__encoder__sort__tests__id_sort_puts_the_missing_id_before_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := build_tile_layer(t, {pt(0, 0), pt(1, 1)}, {0, nil})
	tile_layer_sort(&layer, .Id, Curve_Params{shift = 0, bits = 1})

	expect_ids(t, &layer, {nil, 0})
}

@(test)
port__encoder__sort__tests__spatial_sort_reads_the_first_vertex_of_every_geometry_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	at :: proc(k: i32) -> [2]i32 {
		return {k, k}
	}
	collection := make([dynamic]geo_types.Geometry(i32))
	append(&collection, pt(9, 9))
	geoms := []geo_types.Geometry(i32) {
		geo_types.Rect(i32){at(0), at(20)},
		geo_types.Triangle(i32){at(1), at(11), at(21)},
		wkt_multi_polygon({{{at(2), at(12), at(22), at(2)}}}),
		wkt_multi_line_string({{at(3), at(13)}}),
		wkt_multi_point({at(4), at(14)}),
		wkt_polygon({{at(5), at(15), at(25), at(5)}}),
		wkt_line_string({at(6), at(16)}),
		geo_types.Line(i32){at(7), at(17)},
		pt(8, 8),
		geo_types.Geometry_Collection(i32){collection},
		wkt_line_string({}),
	}
	ids := make([]Maybe(u64), len(geoms))
	for i in 0 ..< len(ids) {
		ids[i] = u64(i)
	}

	layer := build_tile_layer(t, geoms, ids)
	params := curve_params(&layer)
	// Morton keys interleave the bits of x and y
	// This means the diagonal they rise with the coordinate and the sorted order is the vertex order.
	tile_layer_sort(&layer, .Spatial_Morton, params)

	expect_ids(t, &layer, ids)
}

@(test)
port__encoder__sort__tests__curve_params_of_a_vertexless_layer_is_the_degenerate_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	layer := build_tile_layer(t, {wkt_line_string({})}, {nil})
	testing.expect_value(t, curve_params(&layer), Curve_Params{shift = 0, bits = 1})
}

spatial_sort_of_the_unit_square_follows_the_chosen_curve :: proc(
	t: ^testing.T,
	strategy: Sort_Strategy,
	expected: []Maybe(u64),
) {
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geoms := []geo_types.Geometry(i32){pt(0, 0), pt(1, 0), pt(0, 1), pt(1, 1)}
	ids := some(0, 1, 2, 3)

	layer := build_tile_layer(t, geoms, ids)
	params := curve_params(&layer)
	testing.expect_value(t, params, Curve_Params{shift = 0, bits = 1})
	tile_layer_sort(&layer, strategy, params)

	expect_ids(t, &layer, expected)
}

@(test)
port__encoder__sort__tests__spatial_sort_of_the_unit_square_follows_the_chosen_curve__case_1_morton :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	spatial_sort_of_the_unit_square_follows_the_chosen_curve(t, .Spatial_Morton, {0, 1, 2, 3})
}

@(test)
port__encoder__sort__tests__spatial_sort_of_the_unit_square_follows_the_chosen_curve__case_2_hilbert :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	spatial_sort_of_the_unit_square_follows_the_chosen_curve(t, .Spatial_Hilbert, {0, 2, 3, 1})
}

@(test)
port__encoder__sort__tests__unsorted_leaves_the_feature_order_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geoms := []geo_types.Geometry(i32){pt(9, 9), pt(0, 0), pt(5, 5)}
	ids := []Maybe(u64){3, 1, 2}

	layer := build_tile_layer(t, geoms, ids)
	params := curve_params(&layer)
	tile_layer_sort(&layer, .Unsorted, params)

	expect_ids(t, &layer, ids)
}

@(test)
port__encoder__sort__tests__every_vertexless_geometry_kind_sorts_after_the_one_feature_with_a_vertex :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	empty_ring :: proc() -> geo_types.Polygon(i32) {
		return wkt_polygon_of({})
	}
	empty_poly_list := make([dynamic]geo_types.Polygon(i32))
	append(&empty_poly_list, empty_ring())
	collection := make([dynamic]geo_types.Geometry(i32))
	append(&collection, wkt_line_string({}))
	geoms := []geo_types.Geometry(i32) {
		wkt_line_string({}),
		empty_ring(),
		wkt_multi_point({}),
		wkt_multi_line_string({}),
		wkt_multi_line_string({{}}),
		wkt_multi_polygon({}),
		geo_types.Multi_Polygon(i32){empty_poly_list},
		geo_types.Geometry_Collection(i32){make([dynamic]geo_types.Geometry(i32))},
		geo_types.Geometry_Collection(i32){collection},
		pt(1, 1),
	}
	ids := make([]Maybe(u64), len(geoms))
	for i in 0 ..< len(ids) {
		ids[i] = u64(i)
	}

	layer := build_tile_layer(t, geoms, ids)
	params := curve_params(&layer)
	tile_layer_sort(&layer, .Spatial_Morton, params)

	expect_ids(t, &layer, some(9, 0, 1, 2, 3, 4, 5, 6, 7, 8))
}

// ── golden comparison (testdata/encoder04_README.md) ────────────────────────

golden_strategies := [?]struct {
	name:     string,
	strategy: Sort_Strategy,
}{{"unsorted", .Unsorted}, {"morton", .Spatial_Morton}, {"hilbert", .Spatial_Hilbert}, {"id", .Id}, {"chain", .Chain}}

// `curve_params` and the order of every strategy against mlt-core 0.26.0's.
@(test)
port__encoder__sort__matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	lines := encoder04_golden_lines(t)
	cases := 0
	for i := 0; i < len(lines); i += 1 {
		if !strings.has_prefix(lines[i], "layer ") {
			continue
		}
		head := strings.fields(lines[i])
		name := head[1]
		n := 0
		for ch in head[2] {
			n = n * 10 + int(ch - '0')
		}
		geoms := make([]geo_types.Geometry(i32), n)
		ids := make([]Maybe(u64), n)
		for f in 0 ..< n {
			i += 1
			tk := Encoder04_Tokens{strings.fields(lines[i]), 1}
			id := encoder04_next(&tk)
			if id != "-" {
				v: u64
				for ch in id {
					v = v * 10 + u64(ch - '0')
				}
				ids[f] = v
			}
			geoms[f] = encoder04_geom(&tk)
		}
		layer := build_tile_layer(t, geoms, ids)
		i += 1
		_, _, want_params := strings.partition(lines[i], " => ")
		params := curve_params(&layer)
		got_params := fmt.tprintf("%d %d", params.shift, params.bits)
		testing.expectf(t, got_params == want_params, "%s params: got %s, want %s", name, got_params, want_params)
		for s in golden_strategies {
			i += 1
			call, _, expected := strings.partition(lines[i], " => ")
			testing.expect_value(t, call, fmt.tprintf("sort %s", s.name))
			track: mem.Tracking_Allocator
			tracked := tracked_begin(&track)
			order: Order
			// `tile_layer_sort` moves the features into that order.
			sorted := tile_layer_clone(&layer, tracked)
			{
				context.allocator = tracked
				order = sort_order(&layer, s.strategy, params, false)
				tile_layer_sort(&sorted, s.strategy, params)
			}
			position := 0
			it := order_iter(&order)
			b := strings.builder_make(context.temp_allocator)
			for f in order_iter_next(&it) {
				if strings.builder_len(b) > 0 {
					strings.write_byte(&b, ',')
				}
				fmt.sbprint(&b, f)
				testing.expectf(
					t,
					tile_feature_equal(&sorted.features[position], &layer.features[f]),
					"%s %s: feature %d",
					name,
					s.name,
					position,
				)
				position += 1
			}
			testing.expect_value(t, position, len(sorted.features))
			got := strings.to_string(b) if strings.builder_len(b) > 0 else "."
			testing.expectf(
				t,
				got == expected,
				"%s %s:\n  got      %.300s\n  expected %.300s",
				name,
				s.name,
				got,
				expected,
			)
			order_destroy(&order)
			tile_layer_destroy(&sorted)
			tracked_end(t, &track, call)
			cases += 1
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, cases, 235)
}
