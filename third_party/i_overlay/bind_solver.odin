package mln_third_party_i_overlay

import "base:runtime"
import "core:slice"

import i_float "mln:third_party/i_float"
import i_key_sort "mln:third_party/i_key_sort"
import i_shape "mln:third_party/i_shape"
import i_tree "mln:third_party/i_tree"

// Which shape each child contour belongs to (`max(int)` for none) and how
// many children each shape has. Free with `bind_solution_destroy`.
@(private)
Bind_Solution :: struct {
	parent_for_child:          [dynamic]int, // Owned.
	children_count_for_parent: [dynamic]int, // Owned.
}

@(private)
bind_solution_destroy :: proc(self: ^Bind_Solution) {
	delete(self.parent_for_child)
	delete(self.children_count_for_parent)
	self^ = {}
}

// Finds the shape of every hole: the contour right under each hole's anchor
// segment is a shape's own contour, or a hole bound earlier whose shape it
// shares. `hole_segments` (one anchor per hole, indexed by
// `Contour_Index`) and `segments` (every contour's scan segments) must be
// sorted by `a`, then by angle. Takes ownership of `hole_segments` and
// `segments`. Returns memory from `allocator`; free with
// `bind_solution_destroy`.
@(private)
shape_binder_bind_required :: proc(
	shape_count: int,
	hole_segments: [dynamic]Id_Segment,
	segments: [dynamic]Id_Segment,
	allocator := context.allocator,
) -> Bind_Solution {
	if shape_count < 32 {
		capacity := max(int_log2_sqrt(len(segments)), 4) * 2
		list := i_tree.key_exp_list_make(
			V_Segment,
			i32,
			Contour_Index,
			capacity,
			v_segment_expiration,
			v_segment_is_under_segment_order,
			allocator,
		)
		defer i_tree.key_exp_list_destroy(&list)
		return shape_binder_private_solve(&list, shape_count, hole_segments, segments, allocator)
	}
	capacity := max(int_log2_sqrt(len(segments)), 8)
	tree := i_tree.key_exp_tree_make(
		V_Segment,
		i32,
		Contour_Index,
		capacity,
		v_segment_expiration,
		v_segment_is_under_segment_order,
		allocator,
	)
	defer i_tree.key_exp_tree_destroy(&tree)
	return shape_binder_private_solve(&tree, shape_count, hole_segments, segments, allocator)
}

// `scan_list` is an `i_tree.Key_Exp_List` or `i_tree.Key_Exp_Tree`. Takes
// ownership of `anchors` and `segments`.
@(private = "file")
shape_binder_private_solve :: proc(
	scan_list: ^$S,
	shape_count: int,
	anchors: [dynamic]Id_Segment,
	segments: [dynamic]Id_Segment,
	allocator: runtime.Allocator,
) -> Bind_Solution {
	anchors, segments := anchors, segments
	defer delete(anchors)
	defer delete(segments)

	parent_for_child := make([dynamic]int, len(anchors), allocator)
	slice.fill(parent_for_child[:], max(int))
	children_count_for_parent := make([dynamic]int, shape_count, allocator)

	j := 0

	for &anchor in anchors {
		p := anchor.v_segment.a

		for j < len(segments) {
			id_segment := &segments[j]
			if id_segment_cmp_by_a_then_by_angle(id_segment, &anchor) == .Greater {
				break
			}

			if id_segment.v_segment.b.x > p.x {
				i_tree.key_exp_collection_insert(scan_list, id_segment.v_segment, id_segment.contour_index, p.x)
			}
			j += 1
		}

		target_id := i_tree.key_exp_collection_first_less(
			scan_list,
			anchor.v_segment.a.x,
			CONTOUR_INDEX_EMPTY,
			anchor.v_segment,
		)
		parent_index := shape_binder_target_parent(target_id, parent_for_child[:])
		child_index := contour_index_index(anchor.contour_index)
		assert(child_index < len(parent_for_child))
		assert(parent_index < len(children_count_for_parent))

		// Without assertions, a hole that has no valid shape stays unbound.
		if child_index < 0 ||
		   child_index >= len(parent_for_child) ||
		   parent_index < 0 ||
		   parent_index >= len(children_count_for_parent) {
			continue
		}

		parent_for_child[child_index] = parent_index
		children_count_for_parent[parent_index] += 1
	}

	return {parent_for_child = parent_for_child, children_count_for_parent = children_count_for_parent}
}

@(private = "file")
shape_binder_target_parent :: proc(target_id: Contour_Index, parent_for_child: []int) -> int {
	index := contour_index_index(target_id)
	if !contour_index_is_hole(target_id) {
		return index
	}
	// The holes are bound from left to right: this one's shape is known.
	assert(index < len(parent_for_child))
	return slice.get(parent_for_child, index) or_else max(int)
}

// Moves every hole into the shape containing it, after the shape's contours.
// `anchors` holds one segment per hole (indexed by `Contour_Index`), sorted by
// `a`. Takes ownership of `holes` and `anchors`.
@(private)
dynamic_join_sorted_holes :: proc(
	self: ^i_shape.Int_Shapes,
	holes: [dynamic]i_shape.Int_Contour,
	anchors: [dynamic]Id_Segment,
	clockwise: bool,
) {
	if len(self) == 0 || len(holes) == 0 {
		for hole in holes {
			delete(hole)
		}
		delete(holes)
		delete(anchors)
		return
	}

	holes, anchors := holes, anchors
	if len(self) == 1 {
		append(&self[0], ..holes[:])
		delete(holes)
		delete(anchors)
		return
	}
	assert(is_sorted(anchors[:]))

	slice_add_sort_by_angle(anchors[:])
	dynamic_scan_join(self, holes, anchors, clockwise)
}

// Takes ownership of `holes` and `hole_segments`.
@(private = "file")
dynamic_scan_join :: proc(
	self: ^i_shape.Int_Shapes,
	holes: [dynamic]i_shape.Int_Path,
	hole_segments: [dynamic]Id_Segment,
	clockwise: bool,
) {
	if len(hole_segments) == 0 {
		for hole in holes {
			delete(hole)
		}
		delete(holes)
		delete(hole_segments)
		return
	}
	x_min := hole_segments[0].v_segment.a.x
	x_max := hole_segments[len(hole_segments) - 1].v_segment.a.x

	capacity := 0
	for it in self {
		if len(it) > 0 {
			capacity += len(it[0])
		}
	}
	capacity /= 2
	segments := make([dynamic]Id_Segment, 0, capacity)
	for &shape, i in self {
		for &contour in shape {
			int_path_append_id_segments(&contour, &segments, contour_index_make_shape(i), x_min, x_max, clockwise)
		}
	}

	for &hole, i in holes {
		int_path_append_id_segments(&hole, &segments, contour_index_make_hole(i), x_min, x_max, clockwise)
	}

	slice_sort_by_a_then_by_angle(segments[:])

	solution := shape_binder_bind_required(len(self), hole_segments, segments)
	defer bind_solution_destroy(&solution)

	for children_capacity, shape_index in solution.children_count_for_parent {
		reserve(&self[shape_index], len(self[shape_index]) + children_capacity)
	}

	for hole, hole_index in holes {
		shape_index := solution.parent_for_child[hole_index]
		// A hole that lies in no shape goes.
		if shape_index < 0 || shape_index >= len(self) {
			delete(hole)
			continue
		}
		append(&self[shape_index], hole)
	}
	delete(holes)
}

// The lowest edge at the contour's smallest point; the zero segment for an
// empty contour.
@(private)
int_contour_left_bottom_segment :: proc(self: ^i_shape.Int_Contour) -> V_Segment {
	if len(self) == 0 {
		return {}
	}
	a := self[0]
	for p in self[1:] {
		if i_float.int_point_cmp(p, a) == .Less {
			a = p
		}
	}

	return int_contour_left_bottom_segment_from(self, a)
}

// The lowest edge leaving the point `a` of the contour, or the empty segment at
// `a` when `a` is not on it.
@(private)
int_contour_left_bottom_segment_from :: proc(self: ^i_shape.Int_Contour, a: i_float.Int_Point) -> V_Segment {
	n := len(self)
	result: Maybe(V_Segment)

	for p, i in self {
		if p != a {
			continue
		}

		// Self-touching contours can visit the left-bottom point several times.
		// Check every incident edge at that point and keep the lowest anchor edge.
		maybe_update_if_under(&result, {a, self[(i + 1) % n]})
		maybe_update_if_under(&result, {a, self[(i + n - 1) % n]})
	}

	return result.? or_else {a, a}
}

@(private = "file")
is_sorted :: proc(segments: []Id_Segment) -> bool {
	for k in 1 ..< len(segments) {
		if i_float.int_point_cmp(segments[k - 1].v_segment.a, segments[k].v_segment.a) == .Greater {
			return false
		}
	}
	return true
}

@(private = "file")
id_segment_cmp_by_a_then_by_angle :: proc(self, other: ^Id_Segment) -> slice.Ordering {
	if self.v_segment.a != other.v_segment.a {
		return i_float.int_point_cmp(self.v_segment.a, other.v_segment.a)
	}
	return v_segment_cmp_by_angle(self.v_segment, other.v_segment)
}

@(private)
slice_sort_by_a_then_by_angle :: proc(self: []Id_Segment) {
	i_key_sort.sort_by_two_keys_then_by(
		self,
		proc(s: ^Id_Segment) -> i32 {return s.v_segment.a.x},
		proc(s: ^Id_Segment) -> i32 {return s.v_segment.a.y},
		proc(s0, s1: ^Id_Segment) -> slice.Ordering {return v_segment_cmp_by_angle(s0.v_segment, s1.v_segment)},
	)
}

// Orders each run of segments sharing `a` by angle, keeping the rest in place.
@(private)
slice_add_sort_by_angle :: proc(self: []Id_Segment) {
	// there is a very small chance that sort is required that's why we don't use regular sort

	start := 0
	for start < len(self) {
		a := self[start].v_segment.a
		end := start + 1

		for end < len(self) && self[end].v_segment.a == a {
			end += 1
		}

		if end > start + 1 {
			slice.sort_by_cmp(self[start:end], proc(s0, s1: Id_Segment) -> slice.Ordering {
				return v_segment_cmp_by_angle(s0.v_segment, s1.v_segment)
			})
		}

		start = end
	}
}
