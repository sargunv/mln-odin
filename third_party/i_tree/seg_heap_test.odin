#+test
#+private file
package mln_third_party_i_tree

import "core:slice"
import "core:testing"
import "mln:support/testkit"

// Independent reference: recursively test the geometric interval of each node.
reference_masks :: proc(start: u32, end: u32, lo: u32, hi: u32, node: u32) -> (u64, u64) {
	if end < lo || hi < start {
		return 0, 0
	}
	bit := u64(1) << node
	if lo == hi {
		return bit, bit
	}
	mid := (lo + hi) / 2
	li, lp := reference_masks(start, end, lo, mid, 2 * node + 1)
	ri, rp := reference_masks(start, end, mid + 1, hi, 2 * node + 2)
	place := start <= lo && hi <= end ? bit : lp | rp
	return bit | li | ri, place
}

@(test)
port__seg__heap__tests__masks_match_interval_coverage_for_all_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	for start in u32(0) ..< 32 {
		for end in start ..< 32 {
			intersect, place := reference_masks(start, end, 0, 31, 0)
			testing.expectf(
				t,
				heap32_range_to_intersect_mask(start, end) == intersect,
				"intersection mask for [%v, %v]",
				start,
				end,
			)
			testing.expectf(
				t,
				heap32_range_to_place_mask(start, end) == place,
				"placement mask for [%v, %v]",
				start,
				end,
			)
		}
	}
}

Range_Masks :: struct {
	start:     u32,
	end:       u32,
	place:     u64,
	intersect: u64,
}

@(test)
port__seg__heap__tests__masks_detect_intersection_for_all_range_pairs :: proc(t: ^testing.T) {
	testkit.begin(t)
	ranges := make([dynamic]Range_Masks, context.temp_allocator)
	for start in u32(0) ..< 32 {
		for end in start ..< 32 {
			append(
				&ranges,
				Range_Masks {
					start,
					end,
					heap32_range_to_place_mask(start, end),
					heap32_range_to_intersect_mask(start, end),
				},
			)
		}
	}
	for r0 in ranges {
		a, b, place := r0.start, r0.end, r0.place
		for r1 in ranges {
			c, d, intersect := r1.start, r1.end, r1.intersect
			testing.expectf(t, (place & intersect != 0) == (a <= d && c <= b), "[%v, %v] against [%v, %v]", a, b, c, d)
		}
	}
}

collect_bits :: proc(m: u64) -> []int {
	indices := make([dynamic]int, context.temp_allocator)
	it := Bit_Iter {
		value = m,
	}
	for index in bit_iter_next(&it) {
		append(&indices, index)
	}
	return indices[:]
}

@(test)
port__seg__heap__tests__test_00 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := heap32_range_to_place_mask(0, 31)
	indices := collect_bits(m)
	testing.expect(t, slice.equal(indices, []int{0}))
}

@(test)
port__seg__heap__tests__test_01 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := heap32_range_to_place_mask(0, 30)
	indices := collect_bits(m)
	testing.expect(t, slice.equal(indices, []int{1, 5, 13, 29, 61}))
}

@(test)
port__seg__heap__tests__test_02 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := heap32_range_to_place_mask(30, 31)
	indices := collect_bits(m)
	testing.expect(t, slice.equal(indices, []int{30}))
}

@(test)
port__seg__heap__tests__test_03 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := heap32_range_to_place_mask(29, 31)
	indices := collect_bits(m)
	slice.sort(indices)
	testing.expect(t, slice.equal(indices, []int{30, 60}))
}

@(test)
port__seg__heap__tests__test_04 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := heap32_range_to_place_mask(15, 16)
	indices := collect_bits(m)
	slice.sort(indices)
	testing.expect(t, slice.equal(indices, []int{46, 47}))
}

@(test)
port__seg__heap__tests__test_05 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := heap32_range_to_place_mask(0, 12)
	indices := collect_bits(m)
	slice.sort(indices)
	testing.expect(t, slice.equal(indices, []int{3, 9, 43}))
}

@(test)
port__seg__heap__tests__test_06 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := heap32_range_to_intersect_mask(0, 0)
	indices := collect_bits(m)
	slice.sort(indices)
	testing.expect(t, slice.equal(indices, []int{0, 1, 3, 7, 15, 31}))
}

@(test)
port__seg__heap__tests__test_07 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := heap32_range_to_intersect_mask(1, 1)
	indices := collect_bits(m)
	slice.sort(indices)
	testing.expect(t, slice.equal(indices, []int{0, 1, 3, 7, 15, 32}))
}

@(test)
port__seg__heap__tests__test_08 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := heap32_range_to_intersect_mask(0, 1)
	indices := collect_bits(m)
	slice.sort(indices)
	testing.expect(t, slice.equal(indices, []int{0, 1, 3, 7, 15, 31, 32}))
}

@(test)
port__seg__heap__tests__test_09 :: proc(t: ^testing.T) {
	testkit.begin(t)
	m := heap32_range_to_intersect_mask(0, 31)
	indices := collect_bits(m)
	slice.sort(indices)
	template := make([dynamic]int, context.temp_allocator)
	for i in 0 ..< 63 {
		append(&template, i)
	}
	testing.expect(t, slice.equal(indices, template[:]))
}
