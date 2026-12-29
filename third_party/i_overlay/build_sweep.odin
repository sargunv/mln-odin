package mln_third_party_i_overlay

import "base:runtime"
import "core:slice"

import i_float "mln:third_party/i_float"
import i_tree "mln:third_party/i_tree"

// Sweeps the sorted `segments` from left to right through `scan` (an
// `i_tree.Key_Exp_List` or `i_tree.Key_Exp_Tree` of `V_Segment` keys and `C`
// values), handing each segment's fill to `handler`, which can stop the sweep.
//
// The fill strategy `F` is given a segment's count and the sum of the counts
// below it, and returns the sum above it and the segment's fill. `node` is
// scratch.
@(private = "file")
sweep_with_handler :: proc(
	scan: ^$S,
	node: ^[dynamic]End,
	segments: []Segment($C),
	handler: ^$H,
	$F: proc(this, bot: C) -> (C, Segment_Fill),
) {
	n := len(segments)
	i := 0

	for i < n {
		clear(node)
		p := segments[i].x_segment.a
		for i < n && segments[i].x_segment.a == p {
			append(node, End{index = i, point = segments[i].x_segment.b})
			i += 1
		}

		if len(node) > 1 {
			slice.sort_by_cmp_with_data(node[:], proc(s0, s1: End, user_data: rawptr) -> slice.Ordering {
					p := (^i_float.Int_Point)(user_data)^
					return i_float.triangle_clock_order(p, s1.point, s0.point)
				}, &p)
		}

		sum_count := i_tree.key_exp_collection_first_less_or_equal_by(
			scan,
			p.x,
			winding_count_make(C, 0, 0),
			v_segment_is_under_point_order,
			p,
		)

		for se in node {
			sid := &segments[se.index]
			new_sum, fill := F(sid.count, sum_count)
			sum_count = new_sum

			if fill_handler_handle(handler, se.index, sid, fill) {
				return
			}

			if x_segment_is_not_vertical(sid.x_segment) {
				i_tree.key_exp_collection_insert(scan, v_segment_from_x_segment(sid.x_segment), sum_count, p.x)
			}
		}
	}

	fill_handler_finalize(handler)
}

// The fill sweep's reusable arrays and segment collections. Free with
// `sweep_runner_destroy`.
@(private)
Sweep_Runner :: struct($C: typeid) {
	node:      [dynamic]End, // Owned. The ends of the segments at one point.
	list:      Maybe(i_tree.Key_Exp_List(V_Segment, i32, C)), // Owned.
	tree:      Maybe(i_tree.Key_Exp_Tree(V_Segment, i32, C)), // Owned.
	allocator: runtime.Allocator,
}

// Allocates later from `allocator`; free with `sweep_runner_destroy`.
@(private)
sweep_runner_make :: proc($C: typeid, allocator := context.allocator) -> Sweep_Runner(C) {
	return {node = make([dynamic]End, allocator), allocator = allocator}
}

@(private)
sweep_runner_destroy :: proc(self: ^Sweep_Runner($C)) {
	if list, ok := &self.list.?; ok {
		i_tree.key_exp_list_destroy(list)
	}
	if tree, ok := &self.tree.?; ok {
		i_tree.key_exp_tree_destroy(tree)
	}
	delete(self.node)
	self^ = {}
}

// Sweeps `segments` with the fill strategy `F`, handing every fill to
// `handler`.
@(private)
sweep_runner_run :: proc(
	self: ^Sweep_Runner($C),
	solver: ^Solver,
	segments: []Segment(C),
	handler: ^$H,
	$F: proc(this, bot: C) -> (C, Segment_Fill),
) {
	count := len(segments)
	if solver_is_list_fill(solver, segments) {
		capacity := max(int_log2_sqrt(count), 4) * 2
		list := sweep_runner_take_scan_list(self, capacity)
		sweep_with_handler(&list, &self.node, segments, handler, F)
		self.list = list
	} else {
		capacity := max(int_log2_sqrt(count), 8)
		tree := sweep_runner_take_scan_tree(self, capacity)
		sweep_with_handler(&tree, &self.node, segments, handler, F)
		self.tree = tree
	}
}

@(private = "file")
sweep_runner_take_scan_list :: proc(self: ^Sweep_Runner($C), capacity: int) -> i_tree.Key_Exp_List(V_Segment, i32, C) {
	if list, ok := self.list.?; ok {
		self.list = nil
		i_tree.key_exp_list_clear(&list)
		i_tree.key_exp_list_reserve_capacity(&list, capacity)
		return list
	}
	return i_tree.key_exp_list_make(
		V_Segment,
		i32,
		C,
		capacity,
		v_segment_expiration,
		v_segment_is_under_segment_order,
		self.allocator,
	)
}

@(private = "file")
sweep_runner_take_scan_tree :: proc(self: ^Sweep_Runner($C), capacity: int) -> i_tree.Key_Exp_Tree(V_Segment, i32, C) {
	if tree, ok := self.tree.?; ok {
		self.tree = nil
		i_tree.key_exp_tree_clear(&tree)
		i_tree.key_exp_tree_reserve_capacity(&tree, capacity)
		return tree
	}
	return i_tree.key_exp_tree_make(
		V_Segment,
		i32,
		C,
		capacity,
		v_segment_expiration,
		v_segment_is_under_segment_order,
		self.allocator,
	)
}
