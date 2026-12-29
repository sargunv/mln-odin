#+test
#+private file
package mln_third_party_i_float

import "core:testing"

import "mln:support/testkit"

@(test)
port__adapter__tests__coordinate_bits_bound_integer_magnitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	rect, err := float_rect_make(-3.0, 3.0, -0.25, 0.25)
	testing.expect_value(t, err, Float_Rect_Error.None)
	adapter := float_point_adapter_with_coordinate_bits(rect, 10)

	testing.expect_value(t, adapter.dir_scale, 256.0)
	testing.expect_value(t, float_point_adapter_float_to_int(&adapter, {-3.0, -0.25}), Int_Point{-768, -64})
	testing.expect_value(t, float_point_adapter_float_to_int(&adapter, {3.0, 0.25}), Int_Point{768, 64})
}

@(test)
port__adapter__tests__coordinate_bits_include_exact_power_of_two_boundary :: proc(t: ^testing.T) {
	testkit.begin(t)
	rect, err := float_rect_make(-4.0, 4.0, -0.25, 0.25)
	testing.expect_value(t, err, Float_Rect_Error.None)
	adapter := float_point_adapter_with_coordinate_bits(rect, 10)

	testing.expect_value(t, adapter.dir_scale, 256.0)
	testing.expect_value(t, float_point_adapter_float_to_int(&adapter, {-4.0, 0.0}), Int_Point{-1024, 0})
	testing.expect_value(t, float_point_adapter_float_to_int(&adapter, {4.0, 0.0}), Int_Point{1024, 0})
}

// The zero adapter maps every point to the origin and back.
@(test)
port__adapter__invalid_bounds_give_the_zero_adapter :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan := transmute(f64)u64(0x7FF8_0000_0000_0000)
	reversed := float_point_adapter_with_coordinate_bits(Float_Rect{1.0, 0.0, 0.0, 1.0}, 10)
	testing.expect_value(t, reversed, Float_Point_Adapter{})
	out_of_range := float_point_adapter_with_coordinate_bits(Float_Rect{0.0, 1.0, nan, 1.0}, 10)
	testing.expect(t, out_of_range == Float_Point_Adapter{})
	too_many_bits := float_point_adapter_with_coordinate_bits(Float_Rect{0.0, 1.0, 0.0, 1.0}, 31)
	testing.expect_value(t, too_many_bits, Float_Point_Adapter{})
	points := [][2]f64{{0.0, 0.0}, {nan, 1.0}}
	from_points := float_point_adapter_with_iter_conservative(points)
	testing.expect(t, from_points == Float_Point_Adapter{})
	testing.expect_value(t, float_point_adapter_float_to_int(&from_points, {0.0, 0.0}), INT_POINT_ZERO)
	testing.expect_value(t, float_point_adapter_int_to_float(&from_points, INT_POINT_ZERO), [2]f64{0.0, 0.0})
	empty_with_too_many_bits := float_point_adapter_with_iter_and_coordinate_bits(nil, 31)
	testing.expect_value(t, empty_with_too_many_bits, Float_Point_Adapter{})
}
