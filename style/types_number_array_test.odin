#+test
#+private file
package mln_style

import "core:math"
import "core:slice"
import "core:testing"
import "mln:support/testkit"

@(test)
types__number_array__tests__interpolates_element_wise_and_rejects_mismatched_lengths :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := number_array_make(slice.clone_to_dynamic([]f32{0.0, 10.0}))
	defer number_array_destroy(&a)
	b := number_array_make(slice.clone_to_dynamic([]f32{20.0, 30.0}))
	defer number_array_destroy(&b)
	short := number_array_make(slice.clone_to_dynamic([]f32{5.0}))
	defer number_array_destroy(&short)

	{
		checked, err := number_array_interpolate_checked(&a, &b, 0.25)
		defer number_array_destroy(&checked)
		expected := number_array_make(slice.clone_to_dynamic([]f32{5.0, 15.0}))
		defer number_array_destroy(&expected)
		testing.expect(t, err == nil && number_array_equal(&checked, &expected))
	}
	{
		mismatched, err := number_array_interpolate_checked(&a, &short, 0.5)
		defer number_array_destroy(&mismatched)
		testing.expect(t, err != nil)
	}
	{
		interpolated := number_array_interpolate(a, b, 0.5)
		defer number_array_destroy(&interpolated)
		expected := number_array_make(slice.clone_to_dynamic([]f32{10.0, 20.0}))
		defer number_array_destroy(&expected)
		testing.expect(t, number_array_equal(&interpolated, &expected))
	}
	{
		kept := number_array_interpolate(a, short, 0.5)
		defer number_array_destroy(&kept)
		testing.expect(t, number_array_equal(&kept, &a))
	}
}

@(test)
port__types__number_array__writes_its_numbers_and_says_what_differs :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	a := number_array_make(slice.clone_to_dynamic([]f32{0.1}))
	none: Number_Array
	_, err := number_array_interpolate_checked(&a, &none, 0.5)
	testing.expect_value(t, err, Maybe(string)("Cannot interpolate values of different length. from: 1, to: 0"))
	value := number_array_serialize(&a)
	items, ok := value.([dynamic]Feature_Value)
	if !testing.expect(t, ok && len(items) == 1) {
		return
	}
	testing.expect_value(t, items[0].(f64) or_else 0, f64(f32(0.1)))
	other := number_array_make(slice.clone_to_dynamic([]f32{0.2}))
	testing.expect(t, !number_array_equal(&a, &none) && !number_array_equal(&a, &other))
	// Nothing blends with `NO_NUMBER`: the result is the other end.
	unset := number_array_make(slice.clone_to_dynamic([]f32{NO_NUMBER}))
	set, set_err := number_array_interpolate_checked(&unset, &other, 0.25)
	testing.expect(t, set_err == nil && number_array_equal(&set, &other))
	nan := number_array_make(slice.clone_to_dynamic([]f32{math.nan_f32()}))
	testing.expect(t, !number_array_equal(&nan, &nan))
}
