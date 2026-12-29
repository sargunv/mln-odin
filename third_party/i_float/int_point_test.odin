#+test
#+private file
package mln_third_party_i_float

import "core:strings"
import "core:testing"

import "mln:support/testkit"

assert_safe_range :: proc(t: ^testing.T, limit: i32, loc := #caller_location) {
	testing.expect(t, int_point_is_in_safe_range(INT_POINT_ZERO), loc = loc)
	testing.expect(t, !int_point_is_in_safe_range(INT_POINT_EMPTY), loc = loc)

	for x in ([]i32{-limit + 1, 0, limit - 1}) {
		for y in ([]i32{-limit + 1, 0, limit - 1}) {
			testing.expect(t, int_point_is_in_safe_range(Int_Point{x, y}), loc = loc)
		}
	}

	// `-limit - 1` and `limit + 1` stay in range of `i32` for the limits
	// tested here.
	for value in ([]i32{I32_MIN, -limit - 1, -limit, limit, limit + 1, I32_MAX}) {
		testing.expect(t, !int_point_is_in_safe_range(Int_Point{value, 0}), loc = loc)
		testing.expect(t, !int_point_is_in_safe_range(Int_Point{0, value}), loc = loc)
	}
}

@(test)
port__int__point__tests__test_safe_range_i32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	assert_safe_range(t, 1_073_741_824)
}

@(test)
port__int__point__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := Int_Point{1, 2}
	testing.expect_value(t, p.x, 1)
	testing.expect_value(t, p.y, 2)
}

@(test)
port__int__point__tests__test_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := int_point_from_array2_i32({1, 2})
	testing.expect_value(t, p.x, 1)
	testing.expect_value(t, p.y, 2)
}

@(test)
port__int__point__tests__test_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, Int_Point{0, 0}, Int_Point{0, 0})
	testing.expect(t, int_point_cmp(Int_Point{0, 0}, Int_Point{0, 4}) == .Less)
	testing.expect(t, int_point_cmp(Int_Point{1, 0}, Int_Point{0, 4}) == .Greater)
	testing.expect(t, int_point_cmp(Int_Point{0, 4}, Int_Point{0, 0}) == .Greater)
	testing.expect(t, int_point_cmp(Int_Point{0, 4}, Int_Point{1, 0}) == .Less)
}

@(test)
port__int__point__tests__test_sub_returns_wide_vector :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Int_Point{I32_MIN, I32_MIN}
	b := Int_Point{I32_MAX, I32_MAX}
	v := int_point_sub(a, b)

	testing.expect_value(t, v.x, i64(I32_MIN) - i64(I32_MAX))
	testing.expect_value(t, v.y, i64(I32_MIN) - i64(I32_MAX))
}

@(test)
port__int__point__display_and_conversions :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	int_point_format(&b, Int_Point{1, -2})
	testing.expect_value(t, strings.to_string(b), "[1, -2]")
	strings.builder_reset(&b)
	int_vector_format(&b, Int_Vector{-4294967295, 3})
	testing.expect_value(t, strings.to_string(b), "[-4294967295, 3]")
	testing.expect_value(t, int_point_from_int_vector(Int_Vector{1 << 32 + 5, -7}), Int_Point{5, -7})
	testing.expect_value(t, int_point_add(Int_Point{I32_MAX, 1}, Int_Point{1, 2}), Int_Point{I32_MIN, 3})
}
