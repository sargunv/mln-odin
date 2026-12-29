#+test
#+private file
package mln_style

import "core:slice"
import "core:testing"
import "mln:support/testkit"

@(test)
types__color_array__tests__interpolates_element_wise_and_rejects_mismatched_lengths :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := color_array_make(slice.clone_to_dynamic([]Color{COLOR_BLACK, COLOR_WHITE}))
	defer color_array_destroy(&a)
	b := color_array_make(slice.clone_to_dynamic([]Color{COLOR_WHITE, COLOR_BLACK}))
	defer color_array_destroy(&b)
	short := color_array_make(slice.clone_to_dynamic([]Color{COLOR_WHITE}))
	defer color_array_destroy(&short)
	gray := color_rgba(0.5, 0.5, 0.5, 1.0)

	{
		interpolated, err := color_array_interpolate_in_space(&a, &b, 0.5, .Rgb)
		defer color_array_destroy(&interpolated)
		expected := color_array_make(slice.clone_to_dynamic([]Color{gray, gray}))
		defer color_array_destroy(&expected)
		testing.expect(t, err == nil && color_array_equal(&interpolated, &expected))
	}
	{
		mismatched, err := color_array_interpolate_in_space(&a, &short, 0.5, .Rgb)
		defer color_array_destroy(&mismatched)
		testing.expect(t, err != nil)
	}
	{
		interpolated := color_array_interpolate(a, b, 0.5)
		defer color_array_destroy(&interpolated)
		expected := color_array_make(slice.clone_to_dynamic([]Color{gray, gray}))
		defer color_array_destroy(&expected)
		testing.expect(t, color_array_equal(&interpolated, &expected))
	}
	{
		kept := color_array_interpolate(a, short, 0.5)
		defer color_array_destroy(&kept)
		testing.expect(t, color_array_equal(&kept, &a))
	}
}

@(test)
types__color_array__tests__serialize_round_trip_preserves_fractional_colors :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The color, or the test fails.
	parse :: proc(t: ^testing.T, s: string, loc := #caller_location) -> Color {
		color, ok := color_parse(s)
		testing.expectf(t, ok, "%s", s, loc = loc)
		return color
	}
	original := color_array_make(
		slice.clone_to_dynamic(
			[]Color {
				color_rgba(0.5, 0.5, 0.5, 1.0),
				parse(t, "rgba(1, 2, 3, 0.678)"),
				parse(t, "rgba(9, 0, 0, 0.2)"),
				parse(t, "rgba(255, 0, 0, 0)"),
				parse(t, "color(display-p3 0 1 0)"),
				parse(t, "color(display-p3 0 1 0 / 0.5)"),
				parse(t, "color(display-p3 0 1 0 / 0)"),
				parse(t, "color(display-p3 -0.1 -0.1 -0.1)"),
				parse(t, "oklch(0.7 0.3 140)"),
			},
		),
	)
	defer color_array_destroy(&original)
	serialized := color_array_serialize(&original)
	defer feature_value_destroy(&serialized)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	convertible := convertible_from_t(&serialized)
	reparsed, ok := conversion_convert(Color_Array, &convertible, &error)
	defer color_array_destroy(&reparsed)
	if !testing.expectf(t, ok, "%s", error.message) {
		return
	}
	testing.expect(t, color_array_equal(&reparsed, &original))
	reserialized := color_array_serialize(&reparsed)
	defer feature_value_destroy(&reserialized)
	testing.expect(t, feature_value_equal(&reserialized, &serialized))
}

@(test)
port__types__color_array__blends_in_the_given_space_and_says_what_differs :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	a := color_array_make(slice.clone_to_dynamic([]Color{COLOR_RED, COLOR_BLUE}))
	b := color_array_make(slice.clone_to_dynamic([]Color{COLOR_BLUE, COLOR_GREEN}))
	for space in Color_Space {
		blend, err := color_array_interpolate_in_space(&a, &b, 0.25, space)
		if !testing.expect(t, err == nil && len(blend) == 2) {
			return
		}
		testing.expect_value(t, blend[0], color_interpolate(COLOR_RED, COLOR_BLUE, 0.25, space))
		testing.expect_value(t, blend[1], color_interpolate(COLOR_BLUE, COLOR_GREEN, 0.25, space))
	}
	longer := color_array_make(make([dynamic]Color, 3))
	_, err := color_array_interpolate_in_space(&a, &longer, 0.5, .Rgb)
	testing.expect_value(t, err, Maybe(string)("Cannot interpolate values of different length. from: 2, to: 3"))
	testing.expect(t, !color_array_equal(&a, &b) && !color_array_equal(&a, &longer))
}
