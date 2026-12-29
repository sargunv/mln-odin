// Package kurbo has 2D paths of lines and Bézier curves, and affine transforms
// of them, in `f64`: the parts of the kurbo crate 0.13.2 (Apache-2.0 or MIT)
// that filling a path takes. `third_party/vello_common` rasterizes the paths.
//
//     path := bez_path_make()
//     defer bez_path_destroy(&path)
//     bez_path_move_to(&path, {0, 0})
//     bez_path_quad_to(&path, {10, 0}, {10, 10})
//     bez_path_close_path(&path)
package mln_third_party_kurbo

import "mln:support"

// A point, or the vector between two: x and y.
Point :: [2]f64

// Whether both coordinates are finite.
point_is_finite :: proc "contextless" (p: Point) -> bool {
	return support.is_finite(p.x) && support.is_finite(p.y)
}

// An axis-aligned rectangle between two corners.
Rect :: struct {
	x0, y0, x1, y1: f64,
}

// The smallest rectangle that has the points `p0` and `p1`.
rect_from_points :: proc "contextless" (p0, p1: Point) -> Rect {
	return {
		support.min_num(p0.x, p1.x),
		support.min_num(p0.y, p1.y),
		support.max_num(p0.x, p1.x),
		support.max_num(p0.y, p1.y),
	}
}

// The smallest rectangle that has `self` and the point `p`. The corners of
// `self` are in order.
rect_union_pt :: proc "contextless" (self: Rect, p: Point) -> Rect {
	return {
		support.min_num(self.x0, p.x),
		support.min_num(self.y0, p.y),
		support.max_num(self.x1, p.x),
		support.max_num(self.y1, p.y),
	}
}
