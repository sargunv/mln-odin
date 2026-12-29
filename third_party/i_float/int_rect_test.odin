#+test
#+private file
package mln_third_party_i_float

import "core:testing"

import "mln:support/testkit"

assert_safe_range :: proc(t: ^testing.T, limit: i32, loc := #caller_location) {
	min_ := -limit + 1
	max_ := limit - 1
	testing.expect(
		t,
		int_rect_is_in_safe_range(Int_Rect{min_x = min_, max_x = max_, min_y = min_, max_y = max_}),
		loc = loc,
	)
	testing.expect(
		t,
		int_rect_is_in_safe_range(Int_Rect{min_x = max_, max_x = min_, min_y = max_, max_y = min_}),
		loc = loc,
	)

	for value in ([]i32{min_, 0, max_}) {
		testing.expect(t, int_rect_is_in_safe_range(int_rect_with_point(Int_Point{value, value})), loc = loc)
	}

	for value in ([]i32{I32_MIN, -limit - 1, -limit, limit, limit + 1, I32_MAX}) {
		testing.expect(
			t,
			!int_rect_is_in_safe_range(Int_Rect{min_x = value, max_x = max_, min_y = min_, max_y = max_}),
			loc = loc,
		)
		testing.expect(
			t,
			!int_rect_is_in_safe_range(Int_Rect{min_x = min_, max_x = value, min_y = min_, max_y = max_}),
			loc = loc,
		)
		testing.expect(
			t,
			!int_rect_is_in_safe_range(Int_Rect{min_x = min_, max_x = max_, min_y = value, max_y = max_}),
			loc = loc,
		)
		testing.expect(
			t,
			!int_rect_is_in_safe_range(Int_Rect{min_x = min_, max_x = max_, min_y = min_, max_y = value}),
			loc = loc,
		)
	}
}

@(test)
port__int__rect__tests__test_safe_range_i32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	assert_safe_range(t, 1_073_741_824)
}

@(test)
port__int__rect__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	rect, ok := int_rect_with_iter([]Int_Point{{0, 0}, {-7, 10}, {20, -5}})
	if !ok {
		return
	}

	testing.expect_value(t, rect.min_x, -7)
	testing.expect_value(t, rect.max_x, 20)
	testing.expect_value(t, rect.min_y, -5)
	testing.expect_value(t, rect.max_y, 10)
}

@(test)
port__int__rect__tests__test_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	rect := Int_Rect {
		min_x = -10,
		max_x = 10,
		min_y = -10,
		max_y = 10,
	}

	testing.expect_value(t, int_rect_contains(rect, Int_Point{-20, -20}), false)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{-20, -10}), false)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{-20, 0}), false)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{-20, 10}), false)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{-20, 20}), false)

	testing.expect_value(t, int_rect_contains(rect, Int_Point{-10, -20}), false)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{-10, -10}), true)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{-10, 0}), true)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{-10, 10}), true)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{-10, 20}), false)

	testing.expect_value(t, int_rect_contains(rect, Int_Point{0, -20}), false)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{0, -10}), true)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{0, 0}), true)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{0, 10}), true)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{0, 20}), false)

	testing.expect_value(t, int_rect_contains(rect, Int_Point{10, -20}), false)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{10, -10}), true)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{10, 0}), true)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{10, 10}), true)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{10, 20}), false)

	testing.expect_value(t, int_rect_contains(rect, Int_Point{20, -20}), false)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{20, -10}), false)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{20, 0}), false)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{20, 10}), false)
	testing.expect_value(t, int_rect_contains(rect, Int_Point{20, 20}), false)
}

@(test)
port__int__rect__tests__test_is_intersect_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	r0 := int_rect_with_ab(Int_Point{0, 0}, Int_Point{2, 2})
	r1 := int_rect_with_ab(Int_Point{2, 2}, Int_Point{4, 4})

	testing.expect_value(t, int_rect_is_intersect_border_include(r0, r1), true)
	testing.expect_value(t, int_rect_is_intersect_border_exclude(r0, r1), false)
}

@(test)
port__int__rect__tests__test_is_intersect_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	r0 := int_rect_with_ab(Int_Point{0, 0}, Int_Point{2, 2})
	r1 := int_rect_with_ab(Int_Point{0, 0}, Int_Point{2, 2})

	testing.expect_value(t, int_rect_is_intersect_border_include(r0, r1), true)
	testing.expect_value(t, int_rect_is_intersect_border_exclude(r0, r1), true)
}

@(test)
port__int__rect__constructors_and_combinators :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, ok := int_rect_with_iter(nil)
	testing.expect(t, !ok)
	a := Int_Rect {
		min_x = 0,
		max_x = 2,
		min_y = -1,
		max_y = 1,
	}
	b := int_rect_with_min_max(Int_Point{-3, 0}, Int_Point{1, 5})
	testing.expect_value(t, b, Int_Rect{min_x = -3, max_x = 1, min_y = 0, max_y = 5})
	testing.expect_value(t, int_rect_with_rects(a, b), Int_Rect{min_x = -3, max_x = 2, min_y = -1, max_y = 5})
	testing.expect_value(
		t,
		int_rect_with_optional_rects(a, b),
		Maybe(Int_Rect)(Int_Rect{min_x = -3, max_x = 2, min_y = -1, max_y = 5}),
	)
	testing.expect_value(t, int_rect_with_optional_rects(a, nil), Maybe(Int_Rect)(a))
	testing.expect_value(t, int_rect_with_optional_rects(nil, b), Maybe(Int_Rect)(b))
	testing.expect(t, int_rect_with_optional_rects(nil, nil) == nil)
	testing.expect(t, int_rect_contains_rect(int_rect_with_rects(a, b), a))
	testing.expect(t, !int_rect_contains_rect(a, b))
	testing.expect_value(
		t,
		int_rect_from_array2_int_point({Int_Point{4, -4}, Int_Point{-4, 4}}),
		Int_Rect{min_x = -4, max_x = 4, min_y = -4, max_y = 4},
	)
}
