package mln_third_party_kurbo

import "core:math/linalg"

import "mln:support"

// The point of the line segment from `p0` to `p1` that is nearest to `p`: its
// squared distance from `p`, and its parameter, from 0 at `p0` to 1 at `p1`.
line_nearest :: proc "contextless" (p0, p1, p: Point) -> (distance_sq: f64, t: f64) {
	d := p1 - p0
	v := p - p0
	// For a segment without a length this is infinite or NaN, which the clamp
	// takes to an end.
	t = linalg.dot(d, v) / linalg.dot(d, d)
	t = support.min_num(support.max_num(t, 0), 1)
	offset := v - t * d
	return linalg.dot(offset, offset), t
}

// The point at the parameter `t`, from 0 to 1, of the quadratic Bézier curve from
// `p0` to `p2` with the control point `p1`.
quad_bez_eval :: proc "contextless" (p0, p1, p2: Point, t: f64) -> Point {
	mt := 1.0 - t
	return p0 * (mt * mt) + (p1 * (mt * 2.0) + p2 * t) * t
}
