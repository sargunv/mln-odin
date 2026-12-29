package mln_third_party_i_overlay

import "core:slice"

import i_float "mln:third_party/i_float"
import i_key_sort "mln:third_party/i_key_sort"

// A point at which the segment `index` must be split.
@(private)
Line_Mark :: struct {
	index: int,
	point: i_float.Int_Point,
}

// Sorts by `index`, then by `point`, with `reusable_buffer` as scratch.
@(private)
slice_sort_by_index_and_point :: proc(self: []Line_Mark, reusable_buffer: ^[dynamic]Line_Mark) {
	i_key_sort.sort_by_one_key_then_by_and_buffer(
		self,
		reusable_buffer,
		proc(m: ^Line_Mark) -> int {return m.index},
		proc(m0, m1: ^Line_Mark) -> slice.Ordering {return i_float.int_point_cmp(m0.point, m1.point)},
	)
}
