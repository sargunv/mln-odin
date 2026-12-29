package mln_third_party_i_overlay

// Splits `segments` at their crossings by comparing every pair whose x
// ranges overlap, pass after pass with a growing snap radius until no
// crossing is rounded; hands over to the tree split once splitting has made
// the list too long. Returns whether any segment was split.
@(private)
split_solver_list_split :: proc(
	self: ^Split_Solver,
	snap_radius: Snap_Radius,
	segments: ^[dynamic]Segment($C),
	solver: ^Solver,
) -> bool {
	need_to_fix := true

	snap_radius := snap_radius
	any_intersection := false
	reusable_buffer := make([dynamic]Line_Mark)
	defer delete(reusable_buffer)

	for need_to_fix && len(segments) > 1 {
		need_to_fix = false
		clear(&self.marks)

		for &si, i in segments {
			xsi := &si.x_segment
			ri := x_segment_y_range(xsi^)
			for j in i + 1 ..< len(segments) {
				xsj := &segments[j].x_segment
				if xsi.b.x < xsj.a.x {
					break
				}

				if x_segment_is_not_intersect_y_range(xsj^, ri) {
					continue
				}

				is_round := split_solver_cross(i, j, xsi, xsj, &self.marks, snap_radius)
				need_to_fix |= is_round
			}
		}

		if len(self.marks) == 0 {
			return any_intersection
		}
		any_intersection = true
		split_solver_apply(self, segments, &reusable_buffer, solver)

		snap_radius_increment(&snap_radius, solver.precision.progression)

		if need_to_fix && !solver_is_list_split(solver, segments[:]) {
			// finish with tree solver if edges is become large
			split_solver_tree_split(self, snap_radius, segments, solver)
			return true
		}
	}

	return any_intersection
}
