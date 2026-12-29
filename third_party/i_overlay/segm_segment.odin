package mln_third_party_i_overlay

import "core:slice"

import i_float "mln:third_party/i_float"

// Which sides of a segment are filled, by which shape: a mask of the `SUBJ_*`
// and `CLIP_*` bits.
@(private)
Segment_Fill :: u8

@(private)
NONE: Segment_Fill : 0

@(private)
SUBJ_TOP: Segment_Fill : 0b0001
@(private)
SUBJ_BOTTOM: Segment_Fill : 0b0010
@(private)
CLIP_TOP: Segment_Fill : 0b0100
@(private)
CLIP_BOTTOM: Segment_Fill : 0b1000

@(private)
SUBJ_BOTH: Segment_Fill : SUBJ_TOP | SUBJ_BOTTOM
@(private)
CLIP_BOTH: Segment_Fill : CLIP_TOP | CLIP_BOTTOM
@(private)
BOTH_TOP: Segment_Fill : SUBJ_TOP | CLIP_TOP
@(private)
BOTH_BOTTOM: Segment_Fill : SUBJ_BOTTOM | CLIP_BOTTOM

@(private)
ALL: Segment_Fill : SUBJ_BOTH | CLIP_BOTH

// An input edge with its winding count `C` (`Shape_Count_Boolean` or
// `Shape_Count_String`). `segment_equal` and `segment_cmp` compare `x_segment`
// alone.
@(private)
Segment :: struct($C: typeid) {
	x_segment: X_Segment,
	count:     C,
}

// The segment from `a` to `b` stored in point order, its count inverted when
// the ends swap. The ends must differ.
@(private)
segment_create_and_validate_with_data :: proc(a, b: i_float.Int_Point, count: $C) -> Segment(C) {
	assert(a != b, "split points must differ from the segment endpoints")
	if i_float.int_point_cmp(a, b) == .Less {
		return {x_segment = X_Segment{a = a, b = b}, count = count}
	}
	return {x_segment = X_Segment{a = b, b = a}, count = winding_count_invert(count)}
}

// Whether the `x_segment`s are equal; the counts may differ.
@(private)
segment_equal :: proc(self, other: ^Segment($C)) -> bool {
	return self.x_segment == other.x_segment
}

// Orders by `x_segment`.
@(private)
segment_cmp :: proc(self, other: ^Segment($C)) -> slice.Ordering {
	return x_segment_cmp(self.x_segment, other.x_segment)
}
