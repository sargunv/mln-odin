#+test
#+private file
package mln_third_party_mlt_core

import "core:slice"
import "core:testing"

import "mln:support/testkit"

p :: proc(shift: u32, bits_: u32) -> Curve_Params {
	return {shift, bits_}
}

// interleave_bits / morton_sort_key

spread_bits :: proc(tx: u32) -> u32 {
	tx := tx
	tx = (tx | (tx << 8)) & 0x00FF_00FF
	tx = (tx | (tx << 4)) & 0x0F0F_0F0F
	tx = (tx | (tx << 2)) & 0x3333_3333
	tx = (tx | (tx << 1)) & 0x5555_5555
	return tx
}

compact_bits :: proc(tx: u32) -> u32 {
	tx := tx
	tx &= 0x5555_5555
	tx = (tx | (tx >> 1)) & 0x3333_3333
	tx = (tx | (tx >> 2)) & 0x0F0F_0F0F
	tx = (tx | (tx >> 4)) & 0x00FF_00FF
	tx = (tx | (tx >> 8)) & 0x0000_FFFF
	return tx
}

@(test)
port__codecs__morton__tests__spread_then_compact_is_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	for x in u32(0) ..= 0xFFFF {
		if compact_bits(spread_bits(x)) != x {
			testing.expectf(t, false, "round-trip failed for %d", x)
		}
	}
}

@(test)
port__codecs__morton__tests__spread_bits_places_bit0_at_position0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, spread_bits(1), 1)
}

@(test)
port__codecs__morton__tests__spread_bits_places_bit1_at_position2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, spread_bits(2), 4)
}

@(test)
port__codecs__morton__tests__spread_bits_places_bit2_at_position4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, spread_bits(4), 16)
}

@(test)
port__codecs__morton__tests__origin_maps_to_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, morton_sort_key({0, 0}, p(0, 16)), 0)
}

@(test)
port__codecs__morton__tests__x_axis_produces_even_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expectf(t, morton_sort_key({1, 0}, p(0, 16)) == 1, "x bit 0 lands at Morton bit 0")
	testing.expectf(t, morton_sort_key({2, 0}, p(0, 16)) == 4, "x bit 1 lands at Morton bit 2")
}

@(test)
port__codecs__morton__tests__y_axis_produces_odd_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expectf(t, morton_sort_key({0, 1}, p(0, 16)) == 2, "y bit 0 lands at Morton bit 1")
	testing.expectf(t, morton_sort_key({0, 2}, p(0, 16)) == 8, "y bit 1 lands at Morton bit 3")
}

@(test)
port__codecs__morton__tests__negative_coords_shift_correctly :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expectf(t, morton_sort_key({-1, -1}, p(1, 16)) == 0, "a shift of 1 maps (-1, -1) onto (0, 0)")
	testing.expectf(t, morton_sort_key({-1, 0}, p(1, 16)) == 2, "a shift of 1 maps (-1, 0) onto (0, 1)")
}

@(test)
port__codecs__morton__tests__spatial_locality_z_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	k00 := morton_sort_key({0, 0}, p(0, 16))
	k10 := morton_sort_key({1, 0}, p(0, 16))
	k01 := morton_sort_key({0, 1}, p(0, 16))
	k11 := morton_sort_key({1, 1}, p(0, 16))
	testing.expectf(t, k00 < k10, "(0,0) precedes (1,0) in Z-order")
	testing.expectf(t, k10 < k01, "(1,0) precedes (0,1) in Z-order")
	testing.expectf(t, k01 < k11, "(0,1) precedes (1,1) in Z-order")
}

@(test)
port__codecs__morton__tests__interleave_round_trips_via_deinterleave :: proc(t: ^testing.T) {
	testkit.begin(t)
	for x in u32(0) ..< 16 {
		for y in u32(0) ..< 16 {
			code := interleave_bits({x, y})
			rx := u32(0)
			ry := u32(0)
			for bit in u32(0) ..< 16 {
				rx |= ((code >> (2 * bit)) & 1) << bit
				ry |= ((code >> (2 * bit + 1)) & 1) << bit
			}
			testing.expectf(t, rx == x, "x mismatch for (%d, %d)", x, y)
			testing.expectf(t, ry == y, "y mismatch for (%d, %d)", x, y)
		}
	}
}

// Morton encode/decode tests

NUM_BITS :: u32(15)
COORD_SHIFT :: u32(1) << (NUM_BITS - 1)
MORTON :: Morton {
	bits  = NUM_BITS,
	shift = COORD_SHIFT,
}

encode_morton_15 :: proc(coord: [2]u32) -> u32 {
	code := u32(0)
	for bit in u32(0) ..< 15 {
		code |= ((coord.x >> bit) & 1) << (2 * bit)
		code |= ((coord.y >> bit) & 1) << (2 * bit + 1)
	}
	return code
}

// Free with `delete`.
codes_of :: proc(pairs: [][2]u32) -> []u32 {
	codes := make([dynamic]u32, 0, len(pairs))
	for pair in pairs {
		append(&codes, encode_morton_15(pair))
	}
	return codes[:]
}

@(test)
port__codecs__morton__tests__test_decode_morton_delta_origin :: proc(t: ^testing.T) {
	testkit.begin(t)
	code := encode_morton_15({COORD_SHIFT, COORD_SHIFT})
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, err := morton_decode_delta(MORTON, {code}, &d)
	defer delete(decoded)
	testing.expectf(t, err == nil, "%v", err)
	testing.expectf(
		t,
		slice.equal(decoded[:], []i32{0, 0}),
		"the code for (COORD_SHIFT, COORD_SHIFT) sits at the origin",
	)
}

@(test)
port__codecs__morton__tests__test_decode_morton_delta_known_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	x: u32 = 1
	y: u32 = 2
	code := encode_morton_15({x, y})
	expected_x := i32(x) - i32(COORD_SHIFT)
	expected_y := i32(y) - i32(COORD_SHIFT)
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, err := morton_decode_delta(MORTON, {code}, &d)
	defer delete(decoded)
	testing.expectf(t, err == nil, "%v", err)
	testing.expectf(
		t,
		slice.equal(decoded[:], []i32{expected_x, expected_y}),
		"decoding subtracts COORD_SHIFT from each axis",
	)
}

@(test)
port__codecs__morton__tests__test_decode_morton_delta_scalar_tail :: proc(t: ^testing.T) {
	testkit.begin(t)
	pairs := [?][2]u32{{0, 1}, {2, 3}, {4, 5}}
	codes := codes_of(pairs[:])
	defer delete(codes, context.allocator)
	deltas := signed_deltas(codes)
	defer delete(deltas, context.allocator)
	d := decoder_default()
	defer decoder_destroy(&d)
	result, err := morton_decode_delta(MORTON, deltas, &d)
	defer delete(result)
	testing.expectf(t, err == nil, "%v", err)
	expected := expected_coords(pairs[:])
	defer delete(expected, context.allocator)
	testing.expectf(t, slice.equal(result[:], expected), "3 codes take the scalar tail alone")
}

@(test)
port__codecs__morton__tests__test_decode_morton_delta_full_simd_chunk :: proc(t: ^testing.T) {
	testkit.begin(t)
	pairs := [?][2]u32{{0, 0}, {1, 0}, {0, 1}, {1, 1}, {2, 3}, {7, 5}, {10, 9}, {15, 15}}
	codes := codes_of(pairs[:])
	defer delete(codes, context.allocator)
	deltas := signed_deltas(codes)
	defer delete(deltas, context.allocator)
	d := decoder_default()
	defer decoder_destroy(&d)
	result, err := morton_decode_delta(MORTON, deltas, &d)
	defer delete(result)
	testing.expectf(t, err == nil, "%v", err)
	expected := expected_coords(pairs[:])
	defer delete(expected, context.allocator)
	testing.expectf(t, slice.equal(result[:], expected), "8 codes fill one SIMD chunk with no tail")
}

@(test)
port__codecs__morton__tests__test_decode_morton_delta_simd_plus_tail :: proc(t: ^testing.T) {
	testkit.begin(t)
	pairs := make([dynamic][2]u32)
	defer delete(pairs)
	for i in u32(0) ..< 11 {
		append(&pairs, [2]u32{i * 3 % 100, i * 7 % 100})
	}
	codes := codes_of(pairs[:])
	defer delete(codes, context.allocator)
	deltas := signed_deltas(codes)
	defer delete(deltas, context.allocator)
	d := decoder_default()
	defer decoder_destroy(&d)
	result, err := morton_decode_delta(MORTON, deltas, &d)
	defer delete(result)
	testing.expectf(t, err == nil, "%v", err)
	expected := expected_coords(pairs[:])
	defer delete(expected, context.allocator)
	testing.expectf(t, slice.equal(result[:], expected), "11 codes take one SIMD chunk plus a tail of 3")
}

@(test)
port__codecs__morton__tests__test_decode_morton_delta_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	result, err := morton_decode_delta(MORTON, {}, &d)
	defer delete(result)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(result), 0)
}

@(test)
port__codecs__morton__tests__test_decode_morton_delta_identity_with_zero_deltas :: proc(t: ^testing.T) {
	testkit.begin(t)
	deltas := [3]u32{}
	d := decoder_default()
	defer decoder_destroy(&d)
	result, err := morton_decode_delta(MORTON, deltas[:], &d)
	defer delete(result)
	testing.expectf(t, err == nil, "%v", err)
	shift := -i32(COORD_SHIFT)
	testing.expectf(
		t,
		slice.equal(result[:], []i32{shift, shift, shift, shift, shift, shift}),
		"zero deltas resolve every code to 0, which decodes to (-COORD_SHIFT, -COORD_SHIFT)",
	)
}

@(test)
port__codecs__morton__tests__test_decode_morton_delta_matches_codes_after_prefix_sum :: proc(t: ^testing.T) {
	testkit.begin(t)
	pairs := make([dynamic][2]u32)
	defer delete(pairs)
	for i in u32(0) ..< 11 {
		append(&pairs, [2]u32{i * 5 % 200, i * 9 % 200})
	}
	codes := codes_of(pairs[:])
	defer delete(codes, context.allocator)
	deltas := signed_deltas(codes)
	defer delete(deltas, context.allocator)
	d := decoder_default()
	defer decoder_destroy(&d)
	result, err := morton_decode_delta(MORTON, deltas, &d)
	defer delete(result)
	testing.expectf(t, err == nil, "%v", err)
	expected := expected_coords(pairs[:])
	defer delete(expected, context.allocator)
	testing.expectf(t, slice.equal(result[:], expected), "the prefix sum rebuilds the absolute codes")
}

@(test)
port__codecs__morton__tests__test_decode_morton_delta_wrapping :: proc(t: ^testing.T) {
	testkit.begin(t)
	pairs := [?][2]u32{{500, 300}, {10, 10}}
	codes := codes_of(pairs[:])
	defer delete(codes, context.allocator)
	deltas := signed_deltas(codes)
	defer delete(deltas, context.allocator)
	d := decoder_default()
	defer decoder_destroy(&d)
	result, err := morton_decode_delta(MORTON, deltas, &d)
	defer delete(result)
	testing.expectf(t, err == nil, "%v", err)
	expected := expected_coords(pairs[:])
	defer delete(expected, context.allocator)
	testing.expectf(t, slice.equal(result[:], expected), "a delta onto a smaller code wraps and still resolves")
}

@(test)
port__codecs__morton__tests__decode_delta_past_the_memory_budget_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := starved_dec()
	defer decoder_destroy(&d)
	_, err := morton_decode_delta(MORTON, {0, 1}, &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%v", err)
}

// from_vertices / encode_morton

from_vertices_derives_shift_and_bits :: proc(t: ^testing.T, vertices: []i32, shift: u32, bits_: u32) {
	morton, err := morton_from_vertices(vertices)
	testing.expectf(t, err == nil, "%v", err)
	testing.expectf(
		t,
		morton.shift == shift && morton.bits == bits_,
		"shift cancels a negative min, bits covers max + shift: got (%d, %d), want (%d, %d)",
		morton.shift,
		morton.bits,
		shift,
		bits_,
	)
}

@(test)
port__codecs__morton__tests__from_vertices_derives_shift_and_bits__case_1_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	from_vertices_derives_shift_and_bits(t, {}, 0, 0)
}

@(test)
port__codecs__morton__tests__from_vertices_derives_shift_and_bits__case_2_non_negative_needs_no_shift :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	from_vertices_derives_shift_and_bits(t, {0, 100}, 0, 7)
}

@(test)
port__codecs__morton__tests__from_vertices_derives_shift_and_bits__case_3_negative_min_shifts_onto_zero :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	from_vertices_derives_shift_and_bits(t, {-5, 10}, 5, 4)
}

@(test)
port__codecs__morton__tests__from_vertices_derives_shift_and_bits__case_4_widest_accepted_extent :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	from_vertices_derives_shift_and_bits(t, {0, 65_535}, 0, 16)
}

from_vertices_rejects_an_extent_wider_than_sixteen_bits :: proc(t: ^testing.T, vertices: []i32) {
	_, err := morton_from_vertices(vertices)
	e, ok := err.(Mlt_Error_Vertex_Morton_Not_Compatible_With_Extent)
	testing.expectf(t, ok && e.extent == 65_536 && e.required_bits == 17, "%v", err)
}

@(test)
port__codecs__morton__tests__from_vertices_rejects_an_extent_wider_than_sixteen_bits__case_1_past_the_cap_outright :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	from_vertices_rejects_an_extent_wider_than_sixteen_bits(t, {0, 65_536})
}

@(test)
port__codecs__morton__tests__from_vertices_rejects_an_extent_wider_than_sixteen_bits__case_2_pushed_past_the_cap_by_the_shift :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	from_vertices_rejects_an_extent_wider_than_sixteen_bits(t, {-1, 65_535})
}

encode_morton_round_trips_through_decode_delta :: proc(t: ^testing.T, x: i32, y: i32) {
	code, err := morton_encode_morton(MORTON, x, y)
	testing.expectf(t, err == nil, "%v", err)
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, decode_err := morton_decode_delta(MORTON, {code}, &d)
	defer delete(decoded)
	testing.expectf(t, decode_err == nil, "%v", decode_err)
	testing.expectf(t, slice.equal(decoded[:], []i32{x, y}), "got %v, want [%d, %d]", decoded[:], x, y)
}

@(test)
port__codecs__morton__tests__encode_morton_round_trips_through_decode_delta__case_1_origin :: proc(t: ^testing.T) {
	testkit.begin(t)
	encode_morton_round_trips_through_decode_delta(t, 0, 0)
}

@(test)
port__codecs__morton__tests__encode_morton_round_trips_through_decode_delta__case_2_x_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	encode_morton_round_trips_through_decode_delta(t, 1, 0)
}

@(test)
port__codecs__morton__tests__encode_morton_round_trips_through_decode_delta__case_3_y_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	encode_morton_round_trips_through_decode_delta(t, 0, 1)
}

@(test)
port__codecs__morton__tests__encode_morton_round_trips_through_decode_delta__case_4_both_axes :: proc(t: ^testing.T) {
	testkit.begin(t)
	encode_morton_round_trips_through_decode_delta(t, 500, 300)
}

@(test)
port__codecs__morton__tests__encode_morton_round_trips_through_decode_delta__case_5_negative_coords :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	encode_morton_round_trips_through_decode_delta(t, -4000, -9000)
}

encode_morton_rejects_a_coordinate_the_shift_cannot_lift :: proc(t: ^testing.T, x: i32, y: i32) {
	_, err := morton_encode_morton(MORTON, x, y)
	_, ok := err.(Mlt_Error_Try_From_Int_Error)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__codecs__morton__tests__encode_morton_rejects_a_coordinate_the_shift_cannot_lift__case_1_x_below_the_shift :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	encode_morton_rejects_a_coordinate_the_shift_cannot_lift(t, -20_000, 0)
}

@(test)
port__codecs__morton__tests__encode_morton_rejects_a_coordinate_the_shift_cannot_lift__case_2_y_below_the_shift :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	encode_morton_rejects_a_coordinate_the_shift_cannot_lift(t, 0, -20_000)
}

// Free with `delete`.
expected_coords :: proc(pairs: [][2]u32) -> []i32 {
	out := make([dynamic]i32, 0, 2 * len(pairs))
	for pair in pairs {
		append(&out, i32(pair.x) - i32(COORD_SHIFT), i32(pair.y) - i32(COORD_SHIFT))
	}
	return out[:]
}

// Free with `delete`.
signed_deltas :: proc(codes: []u32) -> []u32 {
	prev := i32(0)
	out := make([dynamic]u32, 0, len(codes))
	for code in codes {
		delta := u32(i32(code) - prev)
		prev = i32(code)
		append(&out, delta)
	}
	return out[:]
}
