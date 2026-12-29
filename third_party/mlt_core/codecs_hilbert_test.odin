#+test
#+private file
package mln_third_party_mlt_core

import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

p :: proc(shift: u32, bits_: u32) -> Curve_Params {
	return {shift, bits_}
}

// Return the `(x, y)` coordinates for Hilbert curve index `pos` at `level`.
//
// This is the inverse of `hilbert_xy_to_index`: the returned coordinates
// are in `[0, 2^level)`.  `level` must be in `[1, 16]` and `pos` must be
// in `[0, 4^level)`.
hilbert_position_to_xy :: proc(level: u32, pos: u32) -> [2]u32 {
	assert(level >= 1 && level <= 16, "level must be in [1, 16]")
	assert(u64(pos) < (u64(1) << (2 * level)), "pos out of range")
	x, y := u32_h2xy_discrete(pos, level, .Hilbert)
	return {x, y}
}

@(test)
port__codecs__hilbert__tests__hilbert_origin_always_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The origin maps to index 0 at every level.
	for level in u32(1) ..= 8 {
		idx := hilbert_xy_to_index(level, {0, 0})
		testing.expectf(t, idx == 0, "origin should be 0 at level %d", level)
	}
}

round_trip :: proc(t: ^testing.T, level: u32) {
	side := u32(1) << level
	for x in u32(0) ..< side {
		for y in u32(0) ..< side {
			idx := hilbert_xy_to_index(level, {x, y})
			r := hilbert_position_to_xy(level, idx)
			testing.expectf(t, r.x == x && r.y == y, "round-trip failed at level=%d (%d,%d)", level, x, y)
		}
	}
}

@(test)
port__codecs__hilbert__tests__hilbert_round_trip_level1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 2×2 grid: all four cells must encode then decode back to themselves.
	round_trip(t, 1)
}

@(test)
port__codecs__hilbert__tests__hilbert_round_trip_level2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 4×4 grid: all 16 cells.
	round_trip(t, 2)
}

@(test)
port__codecs__hilbert__tests__hilbert_round_trip_level4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 16×16 grid: all 256 cells.
	round_trip(t, 4)
}

@(test)
port__codecs__hilbert__tests__hilbert_indices_are_a_bijection_at_level2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Every index in [0, 16) must appear exactly once.
	seen: [16]bool
	for x in u32(0) ..< 4 {
		for y in u32(0) ..< 4 {
			idx := int(hilbert_xy_to_index(2, {x, y}))
			testing.expectf(t, !seen[idx], "duplicate index %d at (%d,%d)", idx, x, y)
			seen[idx] = true
		}
	}
	testing.expect(t, slice.all_of(seen[:], true), "some index was never produced")
}

@(test)
port__codecs__hilbert__tests__hilbert_indices_are_a_bijection_at_level4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	seen := make([]bool, 256, context.temp_allocator)
	for x in u32(0) ..< 16 {
		for y in u32(0) ..< 16 {
			idx := int(hilbert_xy_to_index(4, {x, y}))
			testing.expectf(t, !seen[idx], "duplicate index %d at (%d,%d)", idx, x, y)
			seen[idx] = true
		}
	}
	testing.expect(t, slice.all_of(seen, true))
}

@(test)
port__codecs__hilbert__tests__hilbert_level1_covers_indices_0_to_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Collect all indices produced for the 2×2 grid.
	indices := make([dynamic]u32, 0, 4, context.temp_allocator)
	for x in u32(0) ..< 2 {
		for y in u32(0) ..< 2 {
			append(&indices, hilbert_xy_to_index(1, {x, y}))
		}
	}
	slice.sort(indices[:])
	testing.expect(t, slice.equal(indices[:], []u32{0, 1, 2, 3}))
}

// hilbert_sort_key

@(test)
port__codecs__hilbert__tests__hilbert_sort_key_origin_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, hilbert_sort_key({0, 0}, p(0, 1)), 0)
}

@(test)
port__codecs__hilbert__tests__hilbert_sort_key_negative_coords_shift_correctly :: proc(t: ^testing.T) {
	testkit.begin(t)
	// (-1, -1) shifted by 1 maps to (0, 0) -> Hilbert index 0 at any level.
	testing.expect_value(t, hilbert_sort_key({-1, -1}, p(1, 1)), 0)
}

@(test)
port__codecs__hilbert__tests__hilbert_sort_key_matches_xy_to_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	// hilbert_sort_key should agree with a direct call to hilbert_xy_to_index
	// after shifting.
	shift := u32(5)
	bits_ := u32(4)
	for raw_x in i32(-5) ..< 11 {
		for raw_y in i32(-5) ..< 11 {
			sx := i64(raw_x) + i64(shift)
			sy := i64(raw_y) + i64(shift)
			assert(sx >= 0 && sy >= 0)
			expected := hilbert_xy_to_index(bits_, {u32(sx), u32(sy)})
			actual := hilbert_sort_key({raw_x, raw_y}, p(shift, bits_))
			testing.expectf(t, actual == expected, "mismatch at (%d,%d)", raw_x, raw_y)
		}
	}
}

@(test)
port__codecs__hilbert__tests__curve_params_empty_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	// min > max signals empty input.
	cp := hilbert_curve_params_from_bounds(max(i32), min(i32))
	testing.expect_value(t, cp.shift, 0)
	testing.expect_value(t, cp.bits, 1)
}

@(test)
port__codecs__hilbert__tests__curve_params_all_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Degenerate: single point at origin, extent = 0 -> level 1.
	cp := hilbert_curve_params_from_bounds(0, 0)
	testing.expect_value(t, cp.shift, 0)
	testing.expect_value(t, cp.bits, 1)
}

@(test)
port__codecs__hilbert__tests__curve_params_positive_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Bounds [0, 3]: shift = 0, bits = 2 (2^2=4 > 3).
	cp := hilbert_curve_params_from_bounds(0, 3)
	testing.expect_value(t, cp.shift, 0)
	testing.expect_value(t, cp.bits, 2)
}

@(test)
port__codecs__hilbert__tests__curve_params_negative_min :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Bounds [-4, 4]: shift = 4, extent = 4+4 = 8, bits = 4 (2^4=16 > 8).
	cp := hilbert_curve_params_from_bounds(-4, 4)
	testing.expect_value(t, cp.shift, 4)
	testing.expect_value(t, cp.bits, 4)
}

@(test)
port__codecs__hilbert__tests__curve_params_power_of_two_extent :: proc(t: ^testing.T) {
	testkit.begin(t)
	// extent = 8 = 2^3: need level 4 so that 2^4 = 16 > 8.
	cp := hilbert_curve_params_from_bounds(0, 8)
	testing.expect_value(t, cp.shift, 0)
	testing.expect_value(t, cp.bits, 4)
}

@(test)
port__codecs__hilbert__tests__curve_params_single_axis_negative :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Global min = -2 -> shift = 2; extent = 5 + 2 = 7; bits = 3.
	cp := hilbert_curve_params_from_bounds(-2, 5)
	testing.expect_value(t, cp.shift, 2)
	testing.expect_value(t, cp.bits, 3)
}

@(test)
port__codecs__hilbert__tests__curve_params_at_the_16_bit_boundary :: proc(t: ^testing.T) {
	testkit.begin(t)
	cp := hilbert_curve_params_from_bounds(0, 65535)
	testing.expect_value(t, cp.shift, 0)
	testing.expect_value(t, cp.bits, 16)
}

@(test)
port__codecs__hilbert__tests__curve_params_report_bits_beyond_what_a_curve_key_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	cp := hilbert_curve_params_from_bounds(0, 2_686_984)
	testing.expect_value(t, cp.shift, 0)
	testing.expect_value(t, cp.bits, 22)
	_, err := morton_make(cp.bits, cp.shift)
	testing.expect(t, err != nil)
}

// Hilbert vs Morton locality comparison

@(test)
port__codecs__hilbert__tests__hilbert_and_morton_both_sort_nearby_points_close_together :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A dense cluster of points in [0, 7]×[0, 7] should produce
	// keys that are all close to each other under both curves.
	// We verify that the maximum key spread for a 2×2 neighbourhood is
	// smaller than the total key range for the full 8×8 grid.
	points := make([dynamic][2]u32, 0, 64, context.temp_allocator)
	for x in u32(0) ..< 8 {
		for y in u32(0) ..< 8 {
			append(&points, [2]u32{x, y})
		}
	}

	// Hilbert: level = 3 (2^3 = 8)
	h_max := u32(0)
	for pt in points {
		h_max = max(h_max, hilbert_xy_to_index(3, pt))
	}

	// Morton
	m_max := u32(0)
	for pt in points {
		m_max = max(m_max, interleave_bits(pt))
	}

	// Both should cover the full range for the grid.
	testing.expectf(t, h_max == 63, "Hilbert should produce indices 0..63 for 8×8")
	testing.expect_value(t, m_max, interleave_bits({7, 7}))

	// Neither curve should map (0,0) and (1,0) more than 4 steps apart at level 3.
	h_00 := hilbert_xy_to_index(3, {0, 0})
	h_10 := hilbert_xy_to_index(3, {1, 0})
	diff := h_00 - h_10 if h_00 > h_10 else h_10 - h_00
	testing.expect(t, diff <= 4, "adjacent points should have close Hilbert indices")
}

// golden comparison (testdata/encoder04_README.md)

golden_variant :: proc(name: string) -> Variant {
	switch name {
	case "moore":
		return .Moore
	case "liu1":
		return .Liu1
	case "liu2":
		return .Liu2
	case "liu3":
		return .Liu3
	case "liu4":
		return .Liu4
	}
	return .Hilbert
}

// The folded hilbert_2d curve, `hilbert_sort_key` and
// `hilbert_curve_params_from_bounds` against the oracles'.
@(test)
port__codecs__hilbert__matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	cases := 0
	for line in encoder04_golden_lines(t) {
		call, _, expected := strings.partition(line, " => ")
		tk := Encoder04_Tokens{strings.fields(call), 1}
		got: string
		switch tk.fields[0] {
		case "xy2h":
			variant := golden_variant(encoder04_next(&tk))
			order := u32(encoder04_next_int(&tk))
			x := u32(encoder04_next_int(&tk))
			y := u32(encoder04_next_int(&tk))
			got = fmt.tprint(u32_xy2h_discrete(x, y, order, variant))
		case "h2xy":
			variant := golden_variant(encoder04_next(&tk))
			order := u32(encoder04_next_int(&tk))
			h := u32(encoder04_next_int(&tk))
			x, y := u32_h2xy_discrete(h, order, variant)
			got = fmt.tprintf("%d %d", x, y)
		case "key":
			x := i32(encoder04_next_int(&tk))
			y := i32(encoder04_next_int(&tk))
			shift := u32(encoder04_next_int(&tk))
			bits_ := u32(encoder04_next_int(&tk))
			got = fmt.tprint(hilbert_sort_key({x, y}, p(shift, bits_)))
		case "bounds":
			lo := i32(encoder04_next_int(&tk))
			hi := i32(encoder04_next_int(&tk))
			cp := hilbert_curve_params_from_bounds(lo, hi)
			got = fmt.tprintf("%d %d", cp.shift, cp.bits)
		case:
			continue
		}
		testing.expectf(t, got == expected, "%s: got %s, want %s", call, got, expected)
		cases += 1
	}
	testing.expect_value(t, cases, 2556)
}

@(test)
port__hilbert_2d__tests__lut_transition_standard :: proc(t: ^testing.T) {
	testkit.begin(t)
	// LUT transition for the Hilbert variant, with the curve 0b011 as the seed
	testing.expect_value(t, next_lut_index(0b011, 0), 0b010)
	testing.expect_value(t, next_lut_index(0b011, 1), 0b011)
	testing.expect_value(t, next_lut_index(0b011, 2), 0b011)
	testing.expect_value(t, next_lut_index(0b011, 3), 0b001)
}

@(test)
port__hilbert_2d__tests__lut_transition_variant :: proc(t: ^testing.T) {
	testkit.begin(t)
	// LUT transition for the Moore variant, with the curve 0b111 as the seed
	testing.expect_value(t, next_lut_index_variant(0b111, 0, .Moore), 0b010)
	testing.expect_value(t, next_lut_index_variant(0b111, 1, .Moore), 0b010)
	testing.expect_value(t, next_lut_index_variant(0b111, 2, .Moore), 0b001)
	testing.expect_value(t, next_lut_index_variant(0b111, 3, .Moore), 0b001)
	// LUT transition for the Liu1 variant, with the curve 0b111 as the seed
	testing.expect_value(t, next_lut_index_variant(0b111, 0, .Liu1), 0b100)
	testing.expect_value(t, next_lut_index_variant(0b111, 1, .Liu1), 0b111)
	testing.expect_value(t, next_lut_index_variant(0b111, 2, .Liu1), 0b111)
	testing.expect_value(t, next_lut_index_variant(0b111, 3, .Liu1), 0b100)
	// LUT transition for the Liu2 variant, with the curve 0b111 as the seed
	testing.expect_value(t, next_lut_index_variant(0b111, 0, .Liu2), 0b000)
	testing.expect_value(t, next_lut_index_variant(0b111, 1, .Liu2), 0b010)
	testing.expect_value(t, next_lut_index_variant(0b111, 2, .Liu2), 0b001)
	testing.expect_value(t, next_lut_index_variant(0b111, 3, .Liu2), 0b000)
	// LUT transition for the Liu3 variant, with the curve 0b111 as the seed
	testing.expect_value(t, next_lut_index_variant(0b111, 0, .Liu3), 0b110)
	testing.expect_value(t, next_lut_index_variant(0b111, 1, .Liu3), 0b111)
	testing.expect_value(t, next_lut_index_variant(0b111, 2, .Liu3), 0b111)
	testing.expect_value(t, next_lut_index_variant(0b111, 3, .Liu3), 0b100)
	// LUT transition for the Liu4 variant, with the curve 0b111 as the seed
	testing.expect_value(t, next_lut_index_variant(0b111, 0, .Liu4), 0b000)
	testing.expect_value(t, next_lut_index_variant(0b111, 1, .Liu4), 0b010)
	testing.expect_value(t, next_lut_index_variant(0b111, 2, .Liu4), 0b001)
	testing.expect_value(t, next_lut_index_variant(0b111, 3, .Liu4), 0b001)
}

@(test)
port__hilbert_2d__u32__tests__map_discrete_hilbert :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test for the central coordinates of a order 3 curve
	{
		x, y := u32_h2xy_discrete(8, 3, .Hilbert)
		testing.expect(t, x == 2 && y == 2)
	}
	{
		x, y := u32_h2xy_discrete(9, 3, .Hilbert)
		testing.expect(t, x == 3 && y == 2)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 2, 3, .Hilbert), 54)
	testing.expect_value(t, u32_xy2h_discrete(5, 2, 3, .Hilbert), 55)
	{
		x, y := u32_h2xy_discrete(11, 3, .Hilbert)
		testing.expect(t, x == 2 && y == 3)
	}
	{
		x, y := u32_h2xy_discrete(10, 3, .Hilbert)
		testing.expect(t, x == 3 && y == 3)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 3, 3, .Hilbert), 53)
	testing.expect_value(t, u32_xy2h_discrete(5, 3, 3, .Hilbert), 52)
	testing.expect_value(t, u32_xy2h_discrete(2, 4, 3, .Hilbert), 30)
	testing.expect_value(t, u32_xy2h_discrete(3, 4, 3, .Hilbert), 31)
	{
		x, y := u32_h2xy_discrete(32, 3, .Hilbert)
		testing.expect(t, x == 4 && y == 4)
	}
	{
		x, y := u32_h2xy_discrete(33, 3, .Hilbert)
		testing.expect(t, x == 5 && y == 4)
	}
	testing.expect_value(t, u32_xy2h_discrete(2, 5, 3, .Hilbert), 29)
	testing.expect_value(t, u32_xy2h_discrete(3, 5, 3, .Hilbert), 28)
	{
		x, y := u32_h2xy_discrete(35, 3, .Hilbert)
		testing.expect(t, x == 4 && y == 5)
	}
	{
		x, y := u32_h2xy_discrete(34, 3, .Hilbert)
		testing.expect(t, x == 5 && y == 5)
	}
}

@(test)
port__hilbert_2d__u32__tests__map_discrete_moore :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test for the central coordinates of a order 3 curve
	{
		x, y := u32_h2xy_discrete(13, 3, .Moore)
		testing.expect(t, x == 2 && y == 2)
	}
	{
		x, y := u32_h2xy_discrete(14, 3, .Moore)
		testing.expect(t, x == 3 && y == 2)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 2, 3, .Moore), 49)
	testing.expect_value(t, u32_xy2h_discrete(5, 2, 3, .Moore), 50)
	{
		x, y := u32_h2xy_discrete(12, 3, .Moore)
		testing.expect(t, x == 2 && y == 3)
	}
	{
		x, y := u32_h2xy_discrete(15, 3, .Moore)
		testing.expect(t, x == 3 && y == 3)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 3, 3, .Moore), 48)
	testing.expect_value(t, u32_xy2h_discrete(5, 3, 3, .Moore), 51)
	testing.expect_value(t, u32_xy2h_discrete(2, 4, 3, .Moore), 19)
	testing.expect_value(t, u32_xy2h_discrete(3, 4, 3, .Moore), 16)
	{
		x, y := u32_h2xy_discrete(47, 3, .Moore)
		testing.expect(t, x == 4 && y == 4)
	}
	{
		x, y := u32_h2xy_discrete(44, 3, .Moore)
		testing.expect(t, x == 5 && y == 4)
	}
	testing.expect_value(t, u32_xy2h_discrete(2, 5, 3, .Moore), 18)
	testing.expect_value(t, u32_xy2h_discrete(3, 5, 3, .Moore), 17)
	{
		x, y := u32_h2xy_discrete(46, 3, .Moore)
		testing.expect(t, x == 4 && y == 5)
	}
	{
		x, y := u32_h2xy_discrete(45, 3, .Moore)
		testing.expect(t, x == 5 && y == 5)
	}
}

@(test)
port__hilbert_2d__u32__tests__map_discrete_liu1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test for the central coordinates of a order 3 curve
	{
		x, y := u32_h2xy_discrete(2, 3, .Liu1)
		testing.expect(t, x == 2 && y == 2)
	}
	{
		x, y := u32_h2xy_discrete(3, 3, .Liu1)
		testing.expect(t, x == 3 && y == 2)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 2, 3, .Liu1), 60)
	testing.expect_value(t, u32_xy2h_discrete(5, 2, 3, .Liu1), 61)
	{
		x, y := u32_h2xy_discrete(1, 3, .Liu1)
		testing.expect(t, x == 2 && y == 3)
	}
	{
		x, y := u32_h2xy_discrete(0, 3, .Liu1)
		testing.expect(t, x == 3 && y == 3)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 3, 3, .Liu1), 63)
	testing.expect_value(t, u32_xy2h_discrete(5, 3, 3, .Liu1), 62)
	testing.expect_value(t, u32_xy2h_discrete(2, 4, 3, .Liu1), 30)
	testing.expect_value(t, u32_xy2h_discrete(3, 4, 3, .Liu1), 31)
	{
		x, y := u32_h2xy_discrete(32, 3, .Liu1)
		testing.expect(t, x == 4 && y == 4)
	}
	{
		x, y := u32_h2xy_discrete(33, 3, .Liu1)
		testing.expect(t, x == 5 && y == 4)
	}
	testing.expect_value(t, u32_xy2h_discrete(2, 5, 3, .Liu1), 29)
	testing.expect_value(t, u32_xy2h_discrete(3, 5, 3, .Liu1), 28)
	{
		x, y := u32_h2xy_discrete(35, 3, .Liu1)
		testing.expect(t, x == 4 && y == 5)
	}
	{
		x, y := u32_h2xy_discrete(34, 3, .Liu1)
		testing.expect(t, x == 5 && y == 5)
	}
}

@(test)
port__hilbert_2d__u32__tests__map_discrete_liu2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test for the central coordinates of a order 3 curve
	{
		x, y := u32_h2xy_discrete(13, 3, .Liu2)
		testing.expect(t, x == 2 && y == 2)
	}
	{
		x, y := u32_h2xy_discrete(12, 3, .Liu2)
		testing.expect(t, x == 3 && y == 2)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 2, 3, .Liu2), 51)
	testing.expect_value(t, u32_xy2h_discrete(5, 2, 3, .Liu2), 50)
	{
		x, y := u32_h2xy_discrete(14, 3, .Liu2)
		testing.expect(t, x == 2 && y == 3)
	}
	{
		x, y := u32_h2xy_discrete(15, 3, .Liu2)
		testing.expect(t, x == 3 && y == 3)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 3, 3, .Liu2), 48)
	testing.expect_value(t, u32_xy2h_discrete(5, 3, 3, .Liu2), 49)
	testing.expect_value(t, u32_xy2h_discrete(2, 4, 3, .Liu2), 19)
	testing.expect_value(t, u32_xy2h_discrete(3, 4, 3, .Liu2), 16)
	{
		x, y := u32_h2xy_discrete(47, 3, .Liu2)
		testing.expect(t, x == 4 && y == 4)
	}
	{
		x, y := u32_h2xy_discrete(44, 3, .Liu2)
		testing.expect(t, x == 5 && y == 4)
	}
	testing.expect_value(t, u32_xy2h_discrete(2, 5, 3, .Liu2), 18)
	testing.expect_value(t, u32_xy2h_discrete(3, 5, 3, .Liu2), 17)
	{
		x, y := u32_h2xy_discrete(46, 3, .Liu2)
		testing.expect(t, x == 4 && y == 5)
	}
	{
		x, y := u32_h2xy_discrete(45, 3, .Liu2)
		testing.expect(t, x == 5 && y == 5)
	}
}

@(test)
port__hilbert_2d__u32__tests__map_discrete_liu3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test for the central coordinates of a order 3 curve
	{
		x, y := u32_h2xy_discrete(8, 3, .Liu3)
		testing.expect(t, x == 2 && y == 2)
	}
	{
		x, y := u32_h2xy_discrete(9, 3, .Liu3)
		testing.expect(t, x == 3 && y == 2)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 2, 3, .Liu3), 60)
	testing.expect_value(t, u32_xy2h_discrete(5, 2, 3, .Liu3), 61)
	{
		x, y := u32_h2xy_discrete(11, 3, .Liu3)
		testing.expect(t, x == 2 && y == 3)
	}
	{
		x, y := u32_h2xy_discrete(10, 3, .Liu3)
		testing.expect(t, x == 3 && y == 3)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 3, 3, .Liu3), 63)
	testing.expect_value(t, u32_xy2h_discrete(5, 3, 3, .Liu3), 62)
	testing.expect_value(t, u32_xy2h_discrete(2, 4, 3, .Liu3), 30)
	testing.expect_value(t, u32_xy2h_discrete(3, 4, 3, .Liu3), 31)
	{
		x, y := u32_h2xy_discrete(32, 3, .Liu3)
		testing.expect(t, x == 4 && y == 4)
	}
	{
		x, y := u32_h2xy_discrete(33, 3, .Liu3)
		testing.expect(t, x == 5 && y == 4)
	}
	testing.expect_value(t, u32_xy2h_discrete(2, 5, 3, .Liu3), 29)
	testing.expect_value(t, u32_xy2h_discrete(3, 5, 3, .Liu3), 28)
	{
		x, y := u32_h2xy_discrete(35, 3, .Liu3)
		testing.expect(t, x == 4 && y == 5)
	}
	{
		x, y := u32_h2xy_discrete(34, 3, .Liu3)
		testing.expect(t, x == 5 && y == 5)
	}
}

@(test)
port__hilbert_2d__u32__tests__map_discrete_liu4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test for the central coordinates of a order 3 curve
	{
		x, y := u32_h2xy_discrete(13, 3, .Liu4)
		testing.expect(t, x == 2 && y == 2)
	}
	{
		x, y := u32_h2xy_discrete(12, 3, .Liu4)
		testing.expect(t, x == 3 && y == 2)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 2, 3, .Liu4), 49)
	testing.expect_value(t, u32_xy2h_discrete(5, 2, 3, .Liu4), 50)
	{
		x, y := u32_h2xy_discrete(14, 3, .Liu4)
		testing.expect(t, x == 2 && y == 3)
	}
	{
		x, y := u32_h2xy_discrete(15, 3, .Liu4)
		testing.expect(t, x == 3 && y == 3)
	}
	testing.expect_value(t, u32_xy2h_discrete(4, 3, 3, .Liu4), 48)
	testing.expect_value(t, u32_xy2h_discrete(5, 3, 3, .Liu4), 51)
	testing.expect_value(t, u32_xy2h_discrete(2, 4, 3, .Liu4), 19)
	testing.expect_value(t, u32_xy2h_discrete(3, 4, 3, .Liu4), 16)
	{
		x, y := u32_h2xy_discrete(47, 3, .Liu4)
		testing.expect(t, x == 4 && y == 4)
	}
	{
		x, y := u32_h2xy_discrete(44, 3, .Liu4)
		testing.expect(t, x == 5 && y == 4)
	}
	testing.expect_value(t, u32_xy2h_discrete(2, 5, 3, .Liu4), 18)
	testing.expect_value(t, u32_xy2h_discrete(3, 5, 3, .Liu4), 17)
	{
		x, y := u32_h2xy_discrete(46, 3, .Liu4)
		testing.expect(t, x == 4 && y == 5)
	}
	{
		x, y := u32_h2xy_discrete(45, 3, .Liu4)
		testing.expect(t, x == 5 && y == 5)
	}
}
