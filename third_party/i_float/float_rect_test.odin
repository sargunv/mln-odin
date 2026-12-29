#+test
#+private file
package mln_third_party_i_float

import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
port__float__rect__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := [][2]f64{{-2.0, -4.0}, {-2.0, 3.0}, {5.0, 3.0}, {5.0, -4.0}}

	maybe_rect, err := float_rect_with_iter(points)
	testing.expect_value(t, err, Float_Rect_Error.None)
	rect, ok := maybe_rect.?
	testing.expect(t, ok)

	testing.expect_value(t, abs(rect.max_x - 5.0) < 0.000_0001, true)
	testing.expect_value(t, abs(rect.min_x + 2.0) < 0.000_0001, true)
	testing.expect_value(t, abs(rect.max_y - 3.0) < 0.000_0001, true)
	testing.expect_value(t, abs(rect.min_y + 4.0) < 0.000_0001, true)
}

@(test)
port__float__rect__errors_and_validation :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	float_rect_error_format(&b, .Coordinates_Out_Of_Range)
	testing.expect_value(t, strings.to_string(b), "A coordinate is non-finite or exceeds the supported absolute limit")
	strings.builder_reset(&b)
	float_rect_error_format(&b, .Invalid_Bounds)
	testing.expect_value(t, strings.to_string(b), "A minimum bound is greater than its maximum")

	_, err := float_rect_make(1.0, 0.0, 0.0, 1.0)
	testing.expect_value(t, err, Float_Rect_Error.Invalid_Bounds)
	_, err = float_rect_make(0.0, F64_MAX_COORDINATE * 2, 0.0, 1.0)
	testing.expect_value(t, err, Float_Rect_Error.Coordinates_Out_Of_Range)
	limit, limit_err := float_rect_make(-F64_MAX_COORDINATE, F64_MAX_COORDINATE, 0.0, 0.0)
	testing.expect_value(t, limit_err, Float_Rect_Error.None)
	testing.expect(t, float_rect_is_in_safe_range(&limit))

	empty, empty_err := float_rect_with_iter(nil)
	testing.expect_value(t, empty_err, Float_Rect_Error.None)
	testing.expect(t, empty == nil)
	infinity := transmute(f64)u64(0x7FF0_0000_0000_0000)
	_, err = float_rect_with_iter([][2]f64{{0.0, 0.0}, {infinity, 0.0}})
	testing.expect_value(t, err, Float_Rect_Error.Coordinates_Out_Of_Range)

	rect := Float_Rect{}
	testing.expect_value(t, float_rect_add_point(&rect, {2.0, -1.0}), Float_Rect_Error.None)
	testing.expect_value(t, rect, Float_Rect{0.0, 2.0, -1.0, 0.0})
	testing.expect_value(t, float_rect_add_point(&rect, {infinity, 0.0}), Float_Rect_Error.Coordinates_Out_Of_Range)
	testing.expect_value(t, rect, Float_Rect{0.0, 2.0, -1.0, 0.0})
	testing.expect_value(t, float_rect_width(&rect), 2.0)
	testing.expect_value(t, float_rect_height(&rect), 1.0)
	testing.expect(t, float_rect_contains_with_radius(&rect, {2.5, 0.0}, 0.5))
	testing.expect(t, !float_rect_contains_with_radius(&rect, {2.5, 0.0}, 0.25))

	strings.builder_reset(&b)
	float_rect_format(&b, &rect)
	testing.expect_value(t, strings.to_string(b), "(0, -1)-(2, 0)")
}
