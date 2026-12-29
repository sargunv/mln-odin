#+test
#+private file
package mln_third_party_i_key_sort

import "core:testing"

import "mln:support/testkit"

@(test)
port__sort__bin_layout__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := bin_layout_with_constraints(i32(0), i32(3), LAYOUT_CONSTRAINTS_DEFAULT)
	testing.expect_value(t, layout.power, 0)
}

@(test)
port__sort__bin_layout__tests__test_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := bin_layout_with_constraints(i32(0), i32(255), LAYOUT_CONSTRAINTS_DEFAULT)

	testing.expect_value(t, layout.power, 0)
}

@(test)
port__sort__bin_layout__tests__test_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := bin_layout_with_constraints(i32(0), i32(256), LAYOUT_CONSTRAINTS_DEFAULT)

	testing.expect_value(t, layout.power, 1)
}

@(test)
port__sort__bin_layout__tests__test_i64_full_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := bin_layout_with_constraints(min(i64), max(i64), LAYOUT_CONSTRAINTS_DEFAULT)

	testing.expect_value(t, layout.power, 56)
	testing.expect_value(t, bin_layout_index(&layout, min(i64)), 0)
	testing.expect_value(t, bin_layout_index(&layout, max(i64)), MAX_BINS_COUNT - 1)
	testing.expect_value(t, bin_layout_count(&layout), MAX_BINS_COUNT)
}

@(test)
port__sort__bin_layout__tests__test_max_split_count_is_limited_to_usize :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The full range of `u64` keys.
	layout := bin_layout_with_constraints(min(u64), max(u64), Layout_Constraints{max_split_count = max(int)})

	testing.expect_value(t, layout.power, 2)
	testing.expect_value(t, bin_layout_count(&layout), int(max(u64) >> 2) + 1)
}

@(test)
port__sort__bin_layout__tests__test_non_power_of_two_max_split_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	constraints := Layout_Constraints {
		max_split_count = 160,
	}

	layout := bin_layout_with_constraints(i64(0), i64(159), constraints)
	testing.expect_value(t, layout.power, 0)
	testing.expect_value(t, bin_layout_count(&layout), 160)

	layout = bin_layout_with_constraints(i64(0), i64(40_000), constraints)
	testing.expect_value(t, layout.power, 9)
	testing.expect_value(t, bin_layout_count(&layout), 79)
}

@(test)
port__sort__bin_layout__tests__test_zero_max_split_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	layout := bin_layout_with_constraints(min(i64), max(i64), Layout_Constraints{max_split_count = 0})

	testing.expect_value(t, bin_layout_count(&layout), 1)
}
