package mln_third_party_i_overlay

import "core:slice"

import i_float "mln:third_party/i_float"
import i_key_sort "mln:third_party/i_key_sort"

// Sorts by `a.x`, then `a.y`, then `b`, which is `x_segment` order, with
// `reusable_buffer` as scratch.
@(private)
slice_sort_by_ab :: proc(self: []Segment($C), reusable_buffer: ^[dynamic]Segment(C)) {
	i_key_sort.sort_by_two_keys_then_by_and_buffer(
		self,
		reusable_buffer,
		proc(s: ^Segment(C)) -> i32 {return s.x_segment.a.x},
		proc(s: ^Segment(C)) -> i32 {return s.x_segment.a.y},
		proc(s0, s1: ^Segment(C)) -> slice.Ordering {return i_float.int_point_cmp(s0.x_segment.b, s1.x_segment.b)},
	)
}
