package mln_third_party_i_overlay

import i_float "mln:third_party/i_float"

// The part of segment `index` inside one grid column, with a rectangle that
// encloses it.
@(private)
Fragment :: struct {
	index:     int,
	rect:      i_float.Int_Rect,
	x_segment: X_Segment,
}

// The whole segment as one fragment, enclosed by its bounding box.
@(private)
fragment_with_index_and_segment :: proc(index: int, x_segment: X_Segment) -> Fragment {
	return {index = index, rect = i_float.int_rect_with_ab(x_segment.a, x_segment.b), x_segment = x_segment}
}
