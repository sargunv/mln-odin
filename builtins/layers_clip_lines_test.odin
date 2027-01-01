#+test
#+private file
package mln_builtins

import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Takes ownership of `lines` and `expected`.
lines_are_clipped_to_the_box_and_joined_where_they_stay_in_it :: proc(
	t: ^testing.T,
	lines, expected: mln_style.Tile_Feature_Geometry_Collection,
) {
	lines, expected := lines, expected
	defer mln_style.tile_feature_geometry_collection_destroy(&lines)
	defer mln_style.tile_feature_geometry_collection_destroy(&expected)
	clipped := clip_lines(&lines, 0, 0, 10, 10)
	rings := make([dynamic]mln_style.Geometry_Coordinates, context.temp_allocator)
	for line in clipped_lines_next(&clipped) {
		append(&rings, support.list_view(line))
	}
	collected := mln_style.Tile_Feature_Geometry_Collection {
		rings = rings,
	}
	testing.expectf(
		t,
		mln_style.tile_feature_geometry_collection_equal(&collected, &expected),
		"%v, not %v",
		rings[:],
		expected.rings[:],
	)
}

@(test)
layers__clip_lines__tests__lines_are_clipped_to_the_box_and_joined_where_they_stay_in_it__case_1_crossing_outside_and_entering_from_the_left :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	lines_are_clipped_to_the_box_and_joined_where_they_stay_in_it(
		t,
		collection({{{-10, 5}, {20, 5}}, {{-10, -10}, {-5, -5}}, {{-5, 0}, {5, 10}}}),
		collection({{{0, 5}, {10, 5}}, {{0, 5}, {5, 10}}}),
	)
}

@(test)
layers__clip_lines__tests__lines_are_clipped_to_the_box_and_joined_where_they_stay_in_it__case_2_leaving_and_coming_back :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	lines_are_clipped_to_the_box_and_joined_where_they_stay_in_it(
		t,
		collection({{{1, 1}, {2, 2}, {3, 3}, {20, 3}, {20, 4}, {4, 4}}}),
		collection({{{1, 1}, {2, 2}, {3, 3}, {10, 3}}, {{10, 4}, {4, 4}}}),
	)
}

@(test)
layers__clip_lines__tests__clip_to_box_keeps_bottom_edge_segments_only_when_requested :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_clipped :: proc(
		t: ^testing.T,
		segment: [2]mln_style.Geometry_Coordinate,
		include_bottom: bool,
		expected: Maybe([2]mln_style.Geometry_Coordinate),
		loc := #caller_location,
	) {
		clipped, ok := clip_to_box(segment, 0, 0, 10, 10, include_bottom)
		actual: Maybe([2]mln_style.Geometry_Coordinate)
		if ok {
			actual = clipped
		}
		testing.expect_value(t, actual, expected, loc)
	}
	on_bottom := [2]mln_style.Geometry_Coordinate{{2, 10}, {8, 10}}
	below_bottom := [2]mln_style.Geometry_Coordinate{{2, 11}, {8, 11}}
	crossing_bottom := [2]mln_style.Geometry_Coordinate{{0, 6}, {4, 14}}

	expect_clipped(t, on_bottom, false, nil)
	expect_clipped(t, on_bottom, true, on_bottom)
	expect_clipped(t, below_bottom, true, nil)
	expect_clipped(t, crossing_bottom, true, [2]mln_style.Geometry_Coordinate{{0, 6}, {2, 10}})
}

// A cut rounds to the nearest unit, halves away from zero, on each edge; a line
// along the lower bound is the box's and one along the upper bound isn't; and
// segments join across the input lines where they meet.
@(test)
port__layers__clip_lines__cuts_round_and_the_upper_bound_belongs_to_the_next_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines_are_clipped_to_the_box_and_joined_where_they_stay_in_it(
		t,
		collection({{{5, 0}, {15, 5}}}),
		collection({{{5, 0}, {10, 3}}}),
	)
	clip :: proc(segment: [2]mln_style.Geometry_Coordinate) -> [2]mln_style.Geometry_Coordinate {
		clipped, _ := clip_to_box(segment, 0, -10, 10, 10, false)
		return clipped
	}
	testing.expect_value(t, clip({{5, 0}, {15, -5}}), [2]mln_style.Geometry_Coordinate{{5, 0}, {10, -3}})
	testing.expect_value(t, clip({{-5, 0}, {5, 3}}), [2]mln_style.Geometry_Coordinate{{0, 2}, {5, 3}})
	testing.expect_value(t, clip({{-7, 0}, {3, -2}}), [2]mln_style.Geometry_Coordinate{{0, -1}, {3, -2}})
	// The lower and the upper horizontal edge.
	testing.expect_value(t, clip({{0, -15}, {5, -5}}), [2]mln_style.Geometry_Coordinate{{3, -10}, {5, -5}})
	testing.expect_value(t, clip({{5, 5}, {0, 15}}), [2]mln_style.Geometry_Coordinate{{5, 5}, {3, 10}})
	lines_are_clipped_to_the_box_and_joined_where_they_stay_in_it(
		t,
		collection({{{1, 0}, {9, 0}}, {{1, 10}, {9, 10}}, {{0, 1}, {0, 9}}, {{10, 1}, {10, 9}}}),
		collection({{{1, 0}, {9, 0}}, {{0, 1}, {0, 9}}}),
	)
	lines_are_clipped_to_the_box_and_joined_where_they_stay_in_it(
		t,
		collection({{{1, 1}, {2, 2}}, {{2, 2}, {3, 1}}, {{4, 4}}, {}}),
		collection({{{1, 1}, {2, 2}, {3, 1}}}),
	)
}
