#+test
#+private file
package mln_third_party_i_overlay

import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"

@(test)
port__segm__build__tests__repeated_path_points_do_not_create_zero_length_segments :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := [4]i_float.Int_Point{{0, 0}, {1, 0}, {2, 0}, {1, 1}}
	// All six-point paths on this grid include duplicates or collinear runs.
	for code_start in 0 ..< 4 * 4 * 4 * 4 * 4 * 4 {
		code := code_start
		path: [6]i_float.Int_Point
		for &p in path {
			p = points[code % 4]
			code /= 4
		}
		for keep in ([]bool{false, true}) {
			segments := make([dynamic]Segment(Shape_Count_Boolean))
			defer delete(segments)
			dynamic_append_path_iter(&segments, path[:], .Subject, keep)
			all_ordered := true
			for s in segments {
				if i_float.int_point_cmp(s.x_segment.a, s.x_segment.b) != .Less {
					all_ordered = false
				}
			}
			if !testing.expectf(t, all_ordered, "path=%v, keep=%v", path, keep) {
				return
			}
		}
	}
}

@(test)
port__segm__build__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{2, 0}, {0, 0}, {2, 0}, {2, 2}}

	test_count(t, points, 0, false)
}

@(test)
port__segm__build__tests__test_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 0}, {2, 0}, {2, 2}, {2, 0}}

	test_count(t, points, 0, false)
}

@(test)
port__segm__build__tests__test_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 0}, {0, 2}, {2, 2}, {2, 0}}

	test_count(t, points, 4, true)
}

@(test)
port__segm__build__tests__test_roll_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{1, 0}, {1, 0}, {1, 0}, {1, 0}}

	test_roll_count(t, points, 0, false)
	test_roll_count(t, points, 0, true)
}

@(test)
port__segm__build__tests__test_roll_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 0}, {2, 0}, {0, 0}, {2, 0}}

	test_roll_count(t, points, 0, false)
	test_roll_count(t, points, 0, true)
}

@(test)
port__segm__build__tests__test_roll_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 0}, {2, 0}, {0, 0}, {2, 0}, {0, 0}}

	test_roll_count(t, points, 0, false)
	test_roll_count(t, points, 0, true)
}

@(test)
port__segm__build__tests__test_roll_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 0}, {0, 0}, {2, 0}, {2, 0}, {2, 2}, {2, 2}}

	test_roll_count(t, points, 3, false)
	test_roll_count(t, points, 3, true)
}

@(test)
port__segm__build__tests__test_roll_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 0}, {0, 2}, {2, 2}, {2, 0}}

	test_roll_count(t, points, 4, false)
	test_roll_count(t, points, 4, true)
}

@(test)
port__segm__build__tests__test_roll_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 0}, {1, 0}, {2, 0}}

	test_roll_count(t, points, 0, false)
	test_roll_count(t, points, 0, true)
}

@(test)
port__segm__build__tests__test_roll_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 0}, {1, 0}, {2, 0}, {3, 0}}

	test_roll_count(t, points, 0, false)
	test_roll_count(t, points, 0, true)
}

@(test)
port__segm__build__tests__test_roll_7 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 0}, {2, 0}, {2, 2}, {2, 0}}

	test_roll_count(t, points, 0, false)
	test_roll_count(t, points, 0, true)
}

@(test)
port__segm__build__tests__test_roll_8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 3}, {-4, -3}, {4, -3}, {3, -3}, {0, 3}}

	test_roll_count(t, points, 3, false)
	test_roll_count(t, points, 3, true)
}

@(test)
port__segm__build__tests__test_roll_9 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 0}, {2, 0}, {2, 2}, {4, 2}, {2, 2}, {2, 0}}

	test_roll_count(t, points, 0, false)
	test_roll_count(t, points, 0, true)
}

@(test)
port__segm__build__tests__test_roll_10 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{-10, 0}, {-10, -10}, {0, -10}, {10, -10}, {10, 0}, {10, 10}, {0, 10}, {-10, 10}}

	test_roll_count(t, points, 4, false)
	test_roll_count(t, points, 8, true)
}

@(test)
port__segm__build__tests__test_roll_11 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point {
		{-1, 2},
		{-1, 1},
		{-2, 1},
		{-1, 1},
		{-1, -1},
		{-1, -2},
		{-1, -1},
		{-2, -1},
		{-1, -1},
		{1, -1},
		{2, -1},
		{1, -1},
		{1, -2},
		{1, -1},
		{1, 1},
		{1, 2},
		{1, 1},
		{2, 1},
		{1, 1},
		{-1, 1},
	}

	test_roll_count(t, points, 4, false)
	test_roll_count(t, points, 4, true)
}

@(test)
port__segm__build__tests__test_roll_12 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 0}, {0, 2}, {1, 2}, {2, 2}, {3, 2}, {4, 2}, {5, 0}}

	test_roll_count(t, points, 4, false)
	test_roll_count(t, points, 7, true)
}

@(test)
port__segm__build__tests__test_roll_13 :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := []i_float.Int_Point{{0, 2}, {5, 2}, {4, 2}, {4, 0}, {1, 0}, {1, 2}}

	test_roll_count(t, points, 4, false)
	test_roll_count(t, points, 4, true)
}

test_count :: proc(t: ^testing.T, points: []i_float.Int_Point, count: int, keep_same_line_points: bool) {
	segments := make([dynamic]Segment(Shape_Count_Boolean))
	defer delete(segments)
	dynamic_append_path_iter(&segments, points, .Subject, keep_same_line_points)
	dynamic_merge_if_needed(&segments)

	testing.expect_value(t, len(segments), count)
}

test_roll_count :: proc(t: ^testing.T, slice_: []i_float.Int_Point, count: int, keep_same_line_points: bool) {
	points := make([dynamic]i_float.Int_Point, 0, len(slice_))
	defer delete(points)
	append(&points, ..slice_)
	n := len(points)
	segments := make([dynamic]Segment(Shape_Count_Boolean), 0, n)
	defer delete(segments)
	for _ in 0 ..< n {
		dynamic_append_path_iter(&segments, points[:], .Subject, keep_same_line_points)
		dynamic_merge_if_needed(&segments)

		if !testing.expect_value(t, len(segments), count) {
			return
		}

		clear(&segments)
		roll_points(&points)
	}
}

roll_points :: proc(points: ^[dynamic]i_float.Int_Point) {
	if len(points) <= 1 {
		return
	}

	if last, ok := pop_safe(points); ok {
		inject_at(points, 0, last)
	}
}
