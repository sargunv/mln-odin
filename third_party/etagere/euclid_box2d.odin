package mln_third_party_etagere

// An axis-aligned rectangle. It is empty if its area is, or if `min.x > max.x`
// or `min.y > max.y`.
Box2_D :: struct {
	min: Point2_D,
	max: Point2_D,
}

box2_d_size :: proc(self: Box2_D) -> Size2_D {
	return self.max - self.min
}

box2_d_area :: proc(self: Box2_D) -> i32 {
	size := box2_d_size(self)
	return size.x * size.y
}
