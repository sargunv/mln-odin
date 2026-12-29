package mln_third_party_i_overlay

import "core:slice"

import i_float "mln:third_party/i_float"

// A segment stored with `a` before `b` in point order.
@(private)
X_Segment :: struct {
	a: i_float.Int_Point,
	b: i_float.Int_Point,
}

// The range of `y` the segment spans.
@(private)
x_segment_y_range :: proc(self: X_Segment) -> Line_Range {
	return {min = min(self.a.y, self.b.y), max = max(self.a.y, self.b.y)}
}

@(private)
x_segment_is_not_vertical :: proc(self: X_Segment) -> bool {
	return self.a.x != self.b.x
}

// Whether `range` lies wholly above or wholly below both ends.
@(private)
x_segment_is_not_intersect_y_range :: proc(self: X_Segment, range: Line_Range) -> bool {
	return range.min > self.a.y && range.min > self.b.y || range.max < self.a.y && range.max < self.b.y
}

// Orders by `a`, then by `b`.
@(private)
x_segment_cmp :: proc(self, other: X_Segment) -> slice.Ordering {
	if self.a != other.a {
		return i_float.int_point_cmp(self.a, other.a)
	}
	return i_float.int_point_cmp(self.b, other.b)
}
