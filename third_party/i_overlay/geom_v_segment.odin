package mln_third_party_i_overlay

import "core:slice"

import i_float "mln:third_party/i_float"

// A non-vertical segment ordered from bottom to top across a sweep line.
@(private)
V_Segment :: struct {
	a: i_float.Int_Point,
	b: i_float.Int_Point,
}

@(private)
v_segment_is_under_segment_order :: proc(self, other: V_Segment) -> slice.Ordering {
	switch i_float.int_point_cmp(self.a, other.a) {
	case .Less:
		return i_float.triangle_clock_order(self.a, other.a, self.b)
	case .Equal:
		return i_float.triangle_clock_order(self.a, other.b, self.b)
	case .Greater:
		return i_float.triangle_clock_order(other.a, other.b, self.a)
	}
	return .Equal
}

// Where `p`, strictly between the ends in `x`, lies against the segment:
// `.Less` when the segment passes under it.
@(private)
v_segment_is_under_point_order :: proc(self: V_Segment, p: i_float.Int_Point) -> slice.Ordering {
	assert(self.a.x <= p.x && p.x <= self.b.x)
	assert(p != self.a && p != self.b)

	return i_float.triangle_clock_order(self.a, p, self.b)
}

@(private)
v_segment_is_under_segment :: proc(self, other: V_Segment) -> bool {
	switch i_float.int_point_cmp(self.a, other.a) {
	case .Less:
		return i_float.triangle_is_clockwise(self.a, other.a, self.b)
	case .Equal:
		return i_float.triangle_is_clockwise(self.a, other.b, self.b)
	case .Greater:
		return i_float.triangle_is_clockwise(other.a, other.b, self.a)
	}
	return false
}

// Orders segments counterclockwise by angle. They must share `a`.
@(private)
v_segment_cmp_by_angle :: proc(self, other: V_Segment) -> slice.Ordering {
	// sort angles counterclockwise
	// debug_assert!(self.a == other.a);
	v0 := i_float.int_point_sub(self.b, self.a)
	v1 := i_float.int_point_sub(other.b, other.a)
	cross := i_float.int_vector_cross_product(v0, v1)
	return slice.cmp(i64(0), cross)
}

// Keeps the lower of `self` and `segment`.
@(private)
maybe_update_if_under :: proc(self: ^Maybe(V_Segment), segment: V_Segment) {
	if best, ok := &self.?; ok {
		if v_segment_is_under_segment(segment, best^) {
			best^ = segment
		}
	} else {
		self^ = segment
	}
}

@(private)
v_segment_from_x_segment :: proc(seg: X_Segment) -> V_Segment {
	return {a = seg.a, b = seg.b}
}

// The sweep leaves the segment behind after its right end.
@(private)
v_segment_expiration :: proc(self: V_Segment) -> i32 {
	return self.b.x
}
