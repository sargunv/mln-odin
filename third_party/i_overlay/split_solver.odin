package mln_third_party_i_overlay

import "core:slice"

// Splits segments at their intersections: holds the split marks between passes.
// Free with `split_solver_destroy`.
@(private)
Split_Solver :: struct {
	marks: [dynamic]Line_Mark, // Owned.
}

// Allocates later from `allocator`; free with `split_solver_destroy`.
@(private)
split_solver_make :: proc(allocator := context.allocator) -> Split_Solver {
	return {marks = make([dynamic]Line_Mark, allocator)}
}

@(private)
split_solver_destroy :: proc(self: ^Split_Solver) {
	delete(self.marks)
	self^ = {}
}

// Sorts and merges `segments`, and splits them where they cross. Returns
// whether that changed them. `buffer` is scratch.
@(private)
split_solver_split_segments_with_store :: proc(
	self: ^Split_Solver,
	segments: ^[dynamic]Segment($C),
	solver: ^Solver,
	buffer: ^Sort_Buffer(C),
) -> bool {
	if len(segments) == 0 {
		return false
	}

	slice_sort_by_ab(segments[:], &buffer.segments)
	any_merged := dynamic_merge_if_needed_with_store(segments)
	if len(segments) == 0 {
		return true
	}

	any_intersection := split_solver_split(self, segments, solver, buffer)
	return any_merged | any_intersection
}

@(private = "file")
split_solver_split :: proc(
	self: ^Split_Solver,
	segments: ^[dynamic]Segment($C),
	solver: ^Solver,
	buffer: ^Sort_Buffer(C),
) -> bool {
	snap_radius := solver_snap_radius(solver)
	if solver_is_list_split(solver, segments[:]) {
		return split_solver_list_split(self, snap_radius, segments, solver, buffer)
	}
	if solver_is_fragmentation_required(solver, segments[:]) {
		return split_solver_fragment_split(self, snap_radius, segments, solver, buffer)
	}
	return split_solver_tree_split(self, snap_radius, segments, solver, buffer)
}

// Marks where `ei` (segment `i`) and `ej` (segment `j`) must be split for their
// crossing, snapping within `snap_radius`. Returns whether the crossing point
// was rounded.
@(private)
split_solver_cross :: proc(
	i: int,
	j: int,
	ei: ^X_Segment,
	ej: ^X_Segment,
	marks: ^[dynamic]Line_Mark,
	snap_radius: Snap_Radius,
) -> bool {
	cross, ok := cross_solver_cross(ei, ej, snap_radius)
	if !ok {
		return false
	}

	switch cross.cross_type {
	case .Pure:
		append(marks, Line_Mark{index = i, point = cross.point})
		append(marks, Line_Mark{index = j, point = cross.point})
	case .Target_End:
		append(marks, Line_Mark{index = j, point = cross.point})
	case .Other_End:
		append(marks, Line_Mark{index = i, point = cross.point})
	case .Overlay:
		mask := cross_solver_collinear(ei, ej)
		if mask == 0 {
			return false
		}

		if u8_is_target_a(mask) {
			append(marks, Line_Mark{index = j, point = ei.a})
		}

		if u8_is_target_b(mask) {
			append(marks, Line_Mark{index = j, point = ei.b})
		}

		if u8_is_other_a(mask) {
			append(marks, Line_Mark{index = i, point = ej.a})
		}

		if u8_is_other_b(mask) {
			append(marks, Line_Mark{index = i, point = ej.b})
		}
	}

	return cross.is_round
}

// Splits `segments` at the solver's marks, then sorts and merges them again.
// `buffer` is scratch.
@(private)
split_solver_apply :: proc(
	self: ^Split_Solver,
	segments: ^[dynamic]Segment($C),
	solver: ^Solver,
	buffer: ^Sort_Buffer(C),
) {
	slice_sort_by_index_and_point(self.marks[:], &buffer.marks)
	resize(&self.marks, len(slice.unique(self.marks[:])))

	reserve(segments, len(segments) + len(self.marks))

	// split segments

	i := 0
	for i < len(self.marks) {
		start := i
		m0 := self.marks[i]

		i += 1
		for i < len(self.marks) && self.marks[i].index == m0.index {
			i += 1
		}

		// Not used after the appends below, which may move the segments.
		s0 := &segments[m0.index]

		count := s0.count
		x_seg := s0.x_segment

		if start + 1 == i {
			// single split
			s0^ = segment_create_and_validate_with_data(x_seg.a, m0.point, count)
			append(segments, segment_create_and_validate_with_data(m0.point, x_seg.b, count))
			continue
		}

		// we have several points
		sub_marks := self.marks[start:i]
		split_solver_sort_sub_marks(sub_marks, x_seg)

		p0 := sub_marks[0].point
		s0^ = segment_create_and_validate_with_data(x_seg.a, p0, count)
		for mi in sub_marks[1:] {
			append(segments, segment_create_and_validate_with_data(p0, mi.point, count))
			p0 = mi.point
		}

		append(segments, segment_create_and_validate_with_data(p0, x_seg.b, count))
	}

	slice_sort_by_ab(segments[:], &buffer.segments)
	dynamic_merge_if_needed_with_store(segments)
}

// Orders the marks of one segment along it from `x_seg.a` to `x_seg.b`:
// marks sharing an `x` run toward `b` in `y`.
@(private = "file")
split_solver_sort_sub_marks :: proc(marks: []Line_Mark, x_seg: X_Segment) {
	j0 := 0
	j := 1

	x0 := marks[0].point.x
	for j < len(marks) {
		xi := marks[j].point.x
		if x0 == xi {
			j += 1
			continue
		}

		if j0 + 1 < j {
			y0, y1 := split_solver_y_range(j0, j, x_seg, marks)
			split_solver_sort_sub_marks_by_y(y0, y1, marks[j0:j])
		}

		x0 = xi
		j0 = j
		j += 1
	}

	if j0 + 1 < j {
		y0, y1 := split_solver_y_range(j0, j, x_seg, marks)
		split_solver_sort_sub_marks_by_y(y0, y1, marks[j0:j])
	}
}

@(private = "file")
split_solver_y_range :: proc(j0, j1: int, s: X_Segment, marks: []Line_Mark) -> (y0: i32, y1: i32) {
	y0 = s.a.y if j0 == 0 else marks[j0 - 1].point.y
	y1 = s.b.y if j1 == len(marks) else marks[j1].point.y
	return y0, y1
}

@(private = "file")
split_solver_sort_sub_marks_by_y :: proc(y0, y1: i32, marks: []Line_Mark) {
	// The x-coordinate is the same for every point
	// By default, the range should be sorted in ascending order by the y-coordinate.
	if y0 > y1 {
		// reverse the order to sort the range in descending order by the y-coordinate.
		slice.reverse(marks)
	}
}
