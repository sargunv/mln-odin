#+test
#+private file
package mln_third_party_i_overlay

import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"

@(test)
port__segm__merge__tests__test_merge_if_needed_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	segments := make([dynamic]Segment(Shape_Count_Boolean))
	defer delete(segments)
	dynamic_merge_if_needed(&segments)
	testing.expect(t, len(segments) == 0, "Empty vector should remain empty after merge")
}

@(test)
port__segm__merge__tests__test_merge_if_needed_single_element :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := i_float.Int_Point{1, 2}
	b := i_float.Int_Point{3, 4}
	count := winding_count_make(Shape_Count_Boolean, 1, 1)
	segment := segment_create_and_validate_with_data(a, b, count)
	segments := make([dynamic]Segment(Shape_Count_Boolean))
	defer delete(segments)
	append(&segments, segment)
	dynamic_merge_if_needed(&segments)
	testing.expect_value(t, len(segments), 1)
	testing.expect(t, segment_equal(&segments[0], &segment), "Segment should be unchanged after merge")
}

@(test)
port__segm__merge__tests__test_merge_if_needed_no_merge :: proc(t: ^testing.T) {
	testkit.begin(t)
	a1 := i_float.Int_Point{1, 2}
	b1 := i_float.Int_Point{3, 4}
	count1 := winding_count_make(Shape_Count_Boolean, 1, 0)
	segment1 := segment_create_and_validate_with_data(a1, b1, count1)

	a2 := i_float.Int_Point{5, 6}
	b2 := i_float.Int_Point{7, 8}
	count2 := winding_count_make(Shape_Count_Boolean, 0, 1)
	segment2 := segment_create_and_validate_with_data(a2, b2, count2)

	segments := make([dynamic]Segment(Shape_Count_Boolean))
	defer delete(segments)
	append(&segments, segment1, segment2)
	dynamic_merge_if_needed(&segments)

	testing.expect_value(t, len(segments), 2)
	if len(segments) != 2 {
		return
	}
	testing.expect(t, segment_equal(&segments[0], &segment1), "First segment should remain unchanged")
	testing.expect(t, segment_equal(&segments[1], &segment2), "Second segment should remain unchanged")
}

@(test)
port__segm__merge__tests__test_merge_if_needed_single_merge :: proc(t: ^testing.T) {
	testkit.begin(t)
	a1 := i_float.Int_Point{1, 2}
	b1 := i_float.Int_Point{3, 4}
	count1 := winding_count_make(Shape_Count_Boolean, 1, 0)
	segment1 := segment_create_and_validate_with_data(a1, b1, count1)

	a2 := i_float.Int_Point{1, 2}
	b2 := i_float.Int_Point{3, 4}
	count2 := winding_count_make(Shape_Count_Boolean, 0, 1)
	segment2 := segment_create_and_validate_with_data(a2, b2, count2)

	segments := make([dynamic]Segment(Shape_Count_Boolean))
	defer delete(segments)
	append(&segments, segment1, segment2)
	dynamic_merge_if_needed(&segments)

	testing.expect_value(t, len(segments), 1)
	if len(segments) != 1 {
		return
	}
	merged_count := winding_count_make(Shape_Count_Boolean, 1, 1)
	expected_segment := segment_create_and_validate_with_data(a1, b1, merged_count)
	testing.expect(t, segment_equal(&segments[0], &expected_segment), "Merged segment should have combined counts")
}

@(test)
port__segm__merge__tests__test_merge_if_needed_multiple_merges :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := i_float.Int_Point{1, 2}
	b := i_float.Int_Point{3, 4}

	count1 := winding_count_make(Shape_Count_Boolean, 1, 0)
	count2 := winding_count_make(Shape_Count_Boolean, 0, 1)
	count3 := winding_count_make(Shape_Count_Boolean, 2, 2)

	segment1 := segment_create_and_validate_with_data(a, b, count1)
	segment2 := segment_create_and_validate_with_data(a, b, count2)
	segment3 := segment_create_and_validate_with_data(a, b, count3)

	segments := make([dynamic]Segment(Shape_Count_Boolean))
	defer delete(segments)
	append(&segments, segment1, segment2, segment3)
	dynamic_merge_if_needed(&segments)

	testing.expect_value(t, len(segments), 1)
	if len(segments) != 1 {
		return
	}
	merged_count := winding_count_make(Shape_Count_Boolean, 3, 3)
	expected_segment := segment_create_and_validate_with_data(a, b, merged_count)
	testing.expect(t, segment_equal(&segments[0], &expected_segment), "Merged segment should have combined counts")
}

@(test)
port__segm__merge__tests__test_merge_if_needed_segments_with_inverted_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	a1 := i_float.Int_Point{3, 4}
	b1 := i_float.Int_Point{1, 2}
	count1 := winding_count_make(Shape_Count_Boolean, 1, 0)
	// create_and_validate should order the points
	segment1 := segment_create_and_validate_with_data(a1, b1, count1)

	a2 := i_float.Int_Point{1, 2}
	b2 := i_float.Int_Point{3, 4}
	count2 := winding_count_make(Shape_Count_Boolean, 0, 1)
	segment2 := segment_create_and_validate_with_data(a2, b2, count2)

	segments := make([dynamic]Segment(Shape_Count_Boolean))
	defer delete(segments)
	append(&segments, segment1, segment2)
	dynamic_merge_if_needed(&segments)

	// Both segments should have the same ordered x_segment
	testing.expect_value(t, len(segments), 1)
	if len(segments) != 1 {
		return
	}

	merged_count := winding_count_make(Shape_Count_Boolean, 1, 1)
	expected_segment := segment_create_and_validate_with_data(
		i_float.Int_Point{1, 2},
		i_float.Int_Point{3, 4},
		merged_count,
	)
	testing.expect(
		t,
		segment_equal(&segments[0], &expected_segment),
		"Merged segment should have combined counts and ordered points",
	)
}

@(test)
port__segm__merge__tests__test_merge_if_needed_no_merge_different_x_segments :: proc(t: ^testing.T) {
	testkit.begin(t)
	a1 := i_float.Int_Point{1, 1}
	b1 := i_float.Int_Point{2, 2}
	count1 := winding_count_make(Shape_Count_Boolean, 1, 1)
	segment1 := segment_create_and_validate_with_data(a1, b1, count1)

	a2 := i_float.Int_Point{3, 3}
	b2 := i_float.Int_Point{4, 4}
	count2 := winding_count_make(Shape_Count_Boolean, 2, 2)
	segment2 := segment_create_and_validate_with_data(a2, b2, count2)

	a3 := i_float.Int_Point{5, 5}
	b3 := i_float.Int_Point{6, 6}
	count3 := winding_count_make(Shape_Count_Boolean, 3, 3)
	segment3 := segment_create_and_validate_with_data(a3, b3, count3)

	segments := make([dynamic]Segment(Shape_Count_Boolean))
	defer delete(segments)
	append(&segments, segment1, segment2, segment3)
	dynamic_merge_if_needed(&segments)

	testing.expect_value(t, len(segments), 3)
	if len(segments) != 3 {
		return
	}
	testing.expect(t, segment_equal(&segments[0], &segment1), "First segment should remain unchanged")
	testing.expect(t, segment_equal(&segments[1], &segment2), "Second segment should remain unchanged")
	testing.expect(t, segment_equal(&segments[2], &segment3), "Third segment should remain unchanged")
}
