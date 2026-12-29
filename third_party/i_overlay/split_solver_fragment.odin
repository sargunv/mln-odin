package mln_third_party_i_overlay

import "core:slice"

import "mln:support"
import i_float "mln:third_party/i_float"

// Splits `segments` at their crossings by grid columns: each pass crosses
// only the fragments that share a column, then splits the segments at the
// marks. Falls back to the tree split when the x range is too narrow for a
// grid. Returns whether any segment was split.
@(private)
split_solver_fragment_split :: proc(
	self: ^Split_Solver,
	snap_radius: Snap_Radius,
	segments: ^[dynamic]Segment($C),
	solver: ^Solver,
) -> bool {
	x_segments := make([dynamic]X_Segment, 0, len(segments))
	defer delete(x_segments)
	for segment in segments {
		append(&x_segments, segment.x_segment)
	}
	layout, ok := grid_layout_make(x_segments[:], len(segments))
	if !ok {
		return split_solver_tree_split(self, snap_radius, segments, solver)
	}

	reusable_buffer := make([dynamic]Line_Mark)
	defer delete(reusable_buffer)
	buffer := fragment_buffer_make(layout)
	defer fragment_buffer_destroy(&buffer)

	need_to_fix := true
	any_intersection := false
	snap_radius := snap_radius

	for need_to_fix && len(segments) > 2 {
		clear(&self.marks)

		clear(&x_segments)
		for segment in segments {
			append(&x_segments, segment.x_segment)
		}
		fragment_buffer_init_fragment_buffer(&buffer, x_segments[:])
		for segment, i in segments {
			fragment_buffer_add_segment(&buffer, i, segment.x_segment)
		}

		need_to_fix = split_solver_serial_split(self, snap_radius, &buffer)

		when !ODIN_DISABLE_ASSERT {
			assert(fragment_buffer_is_on_border_sorted(&buffer))
		}
		j := 0
		for j < len(buffer.on_border) {
			j0 := j
			x := buffer.on_border[j].x
			j += 1
			for j < len(buffer.on_border) && x == buffer.on_border[j].x {
				j += 1
			}

			// Segments ending at the border are stored in the left group.
			// on_border contains only borders with a positive group index.
			index := grid_layout_index(buffer.layout, x) - 1
			if index >= 0 && index < len(buffer.groups) {
				split_solver_on_border_split(self, x, buffer.groups[index][:], buffer.on_border[j0:j])
			}
		}

		if len(self.marks) == 0 {
			return any_intersection
		}

		any_intersection = true
		fragment_buffer_clear(&buffer)

		split_solver_apply(self, segments, &reusable_buffer, solver)

		snap_radius_increment(&snap_radius, solver.precision.progression)
	}

	return any_intersection
}

@(private = "file")
split_solver_serial_split :: proc(self: ^Split_Solver, snap_radius: Snap_Radius, buffer: ^Fragment_Buffer) -> bool {
	is_any_round := false
	for group in buffer.groups {
		is_any_round |= split_solver_bin_split(snap_radius, group[:], &self.marks)
	}
	return is_any_round
}

// Marks the crossings of the fragments of one column, sorting them by
// `rect.min_y`. Returns whether any crossing was rounded.
@(private)
split_solver_bin_split :: proc(snap_radius: Snap_Radius, fragments: []Fragment, marks: ^[dynamic]Line_Mark) -> bool {
	if len(fragments) < 2 {
		return false
	}

	support.sort_unstable_by_key(
		fragments,
		proc(a: Fragment) -> i32 {return a.rect.min_y},
		support.Sort_Element{not_copy = true},
	)

	any_round := false

	for i in 0 ..< len(fragments) - 1 {
		fi := &fragments[i]
		for j in i + 1 ..< len(fragments) {
			fj := &fragments[j]
			if fi.rect.max_y < fj.rect.min_y {
				break
			}
			if !i_float.int_rect_is_intersect_border_include(fi.rect, fj.rect) {
				continue
			}

			// In `x_segment` order, for deterministic results.

			is_round: bool
			if x_segment_cmp(fi.x_segment, fj.x_segment) == .Less {
				is_round = split_solver_cross_fragments(fi, fj, snap_radius, marks)
			} else {
				is_round = split_solver_cross_fragments(fj, fi, snap_radius, marks)
			}

			any_round |= is_round
		}
	}

	return any_round
}

@(private = "file")
split_solver_on_border_split :: proc(
	self: ^Split_Solver,
	border_x: i32,
	fragments: []Fragment,
	vertical_segments: []Border_V_Segment,
) {
	points := make([dynamic]i_float.Int_Point)
	defer delete(points)
	for fragment in fragments {
		if fragment.x_segment.b.x == border_x {
			append(&points, fragment.x_segment.b)
		}
	}

	if len(points) == 0 {
		return
	}

	support.sort_unstable_by_key(points[:], proc(p0: i_float.Int_Point) -> i32 {return p0.y})
	slice.stable_sort_by(vertical_segments, proc(a, b: Border_V_Segment) -> bool {
		return a.y_range.min < b.y_range.min
	})

	i := 0
	for s in vertical_segments {
		for i < len(points) && points[i].y <= s.y_range.min {
			i += 1
		}
		j := i
		for j < len(points) && points[j].y < s.y_range.max {
			append(&self.marks, Line_Mark{index = s.id, point = points[j]})
			j += 1
		}
	}
}

@(private = "file")
split_solver_cross_fragments :: proc(
	fi: ^Fragment,
	fj: ^Fragment,
	snap_radius: Snap_Radius,
	marks: ^[dynamic]Line_Mark,
) -> bool {
	// Fragments select candidate pairs; marks belong to the complete segments.
	// Repeated marks from different columns are deduplicated in
	// `split_solver_apply`.
	return split_solver_cross(fi.index, fj.index, &fi.x_segment, &fj.x_segment, marks, snap_radius)
}
