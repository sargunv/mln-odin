#+test
#+private file
package mln_third_party_i_overlay

import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"

// A subject edge from `p0` to `p1`.
segment_subject :: proc(p0, p1: i_float.Int_Point) -> Segment(Shape_Count_Boolean) {
	assert(p0 != p1, "zero-length edges must be filtered before construction")
	if i_float.int_point_cmp(p0, p1) == .Less {
		return Segment(Shape_Count_Boolean) {
			x_segment = X_Segment{a = p0, b = p1},
			count = Shape_Count_Boolean{subj = 1, clip = 0},
		}
	}
	return Segment(Shape_Count_Boolean) {
		x_segment = X_Segment{a = p1, b = p0},
		count = Shape_Count_Boolean{subj = -1, clip = 0},
	}
}

@(test)
port__split__solver__non_degenerate_tests__grid_intersections_do_not_create_zero_length_segments :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	points := make([dynamic]i_float.Int_Point)
	defer delete(points)
	for x in i32(-2) ..= 2 {
		for y in i32(-2) ..= 2 {
			append(&points, i_float.Int_Point{x, y})
		}
	}
	edges := make([dynamic]Segment(Shape_Count_Boolean))
	defer delete(edges)
	for a, i in points {
		for b in points[i + 1:] {
			append(&edges, segment_subject(a, b))
		}
	}
	splitter := split_solver_make()
	defer split_solver_destroy(&splitter)
	buffer := sort_buffer_make(Shape_Count_Boolean, context.allocator)
	defer sort_buffer_destroy(&buffer)
	for a, i in edges {
		for b in edges[i + 1:] {
			for radius_squared in ([]u64{1, 2, 4, 16}) {
				clear(&splitter.marks)
				a_segment, b_segment := a.x_segment, b.x_segment
				split_solver_cross(0, 1, &a_segment, &b_segment, &splitter.marks, snap_radius_make(radius_squared))
				segments := make([dynamic]Segment(Shape_Count_Boolean))
				defer delete(segments)
				append(&segments, a, b)
				for mark in splitter.marks {
					edge := segments[mark.index].x_segment
					if !testing.expectf(
						t,
						mark.point != edge.a && mark.point != edge.b,
						"endpoint split: %v, %v",
						edge,
						mark.point,
					) {
						return
					}
				}
				// Multiple intersections can produce the same mark.
				marks_len := len(splitter.marks)
				for k in 0 ..< marks_len {
					append(&splitter.marks, splitter.marks[k])
				}
				split_solver_apply(&splitter, &segments, &solver_list, &buffer)
				all_ordered := true
				for s in segments {
					if i_float.int_point_cmp(s.x_segment.a, s.x_segment.b) != .Less {
						all_ordered = false
					}
				}
				if !testing.expect(t, all_ordered) {
					return
				}
			}
		}
	}
}
