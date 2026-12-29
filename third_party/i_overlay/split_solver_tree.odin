package mln_third_party_i_overlay

import i_tree "mln:third_party/i_tree"

// A segment and its index in the split's list, stored in the segment tree.
@(private = "file")
Solver_Tree_Id_Segment :: struct {
	id:        int,
	x_segment: X_Segment,
}

// The segment leaves the tree once the sweep passes its right end.
@(private = "file")
solver_tree_id_segment_expiration :: proc(self: Solver_Tree_Id_Segment) -> i32 {
	return self.x_segment.b.x
}

// Splits `segments` at their crossings by sweeping them in x order over a
// segment tree of y ranges, pass after pass with a growing snap radius until
// no crossing is rounded. Falls back to the list split when the y range is
// too short for a tree. Returns whether any segment was split.
@(private)
split_solver_tree_split :: proc(
	self: ^Split_Solver,
	snap_radius: Snap_Radius,
	segments: ^[dynamic]Segment($C),
	solver: ^Solver,
) -> bool {
	ver_range := dynamic_ver_range(segments[:]) or_return
	tree, ok := i_tree.seg_exp_tree_make(
		i32,
		i32,
		Solver_Tree_Id_Segment,
		seg_range_from_line_range(ver_range),
		solver_tree_id_segment_expiration,
	)
	if !ok {
		return split_solver_list_split(self, snap_radius, segments, solver)
	}
	defer i_tree.seg_exp_tree_destroy(&tree)

	reusable_buffer := make([dynamic]Line_Mark)
	defer delete(reusable_buffer)

	need_to_fix := true
	any_intersection := false

	snap_radius := snap_radius

	for need_to_fix && len(segments) > 2 {
		need_to_fix = false
		clear(&self.marks)

		for &si, i in segments {
			time := si.x_segment.a.x
			si_y_range := x_segment_y_range(si.x_segment)
			si_range := seg_range_from_line_range(si_y_range)
			it := i_tree.seg_exp_tree_iter_by_range(&tree, si_range, time)
			for sj in i_tree.seg_exp_tree_iterator_next(&it) {
				if x_segment_is_not_intersect_y_range(sj.x_segment, si_y_range) {
					continue
				}

				this_index, scan_index: int
				this, scan: X_Segment
				if x_segment_cmp(si.x_segment, sj.x_segment) == .Less {
					this_index, scan_index, this, scan = i, sj.id, si.x_segment, sj.x_segment
				} else {
					this_index, scan_index, this, scan = sj.id, i, sj.x_segment, si.x_segment
				}

				is_round := split_solver_cross(this_index, scan_index, &this, &scan, &self.marks, snap_radius)

				need_to_fix |= is_round
			}

			i_tree.seg_exp_tree_insert_by_range(
				&tree,
				si_range,
				Solver_Tree_Id_Segment{id = i, x_segment = si.x_segment},
			)
		}

		if len(self.marks) == 0 {
			return any_intersection
		}

		any_intersection = true
		i_tree.seg_exp_tree_clear(&tree)

		split_solver_apply(self, segments, &reusable_buffer, solver)

		snap_radius_increment(&snap_radius, solver.precision.progression)
	}

	return any_intersection
}

@(private)
seg_range_from_line_range :: proc(value: Line_Range) -> i_tree.Seg_Range(i32) {
	return {min = value.min, max = value.max}
}

// The y range of every segment end; `ok` is false when `self` is empty.
@(private = "file")
dynamic_ver_range :: proc(self: []Segment($C)) -> (range: Line_Range, ok: bool) {
	if len(self) == 0 {
		return
	}
	min_y := self[0].x_segment.a.y
	max_y := min_y

	for edge in self {
		min_y = min(min_y, edge.x_segment.a.y, edge.x_segment.b.y)
		max_y = max(max_y, edge.x_segment.a.y, edge.x_segment.b.y)
	}

	return {min = min_y, max = max_y}, true
}
