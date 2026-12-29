package mln_third_party_i_shape

import i_float "mln:third_party/i_float"

// Returns the signed double area of the path.
//
// The result is positive for a counter-clockwise path and negative for a
// clockwise path. A non-empty simple path whose coordinates satisfy the
// conservative range documented by `i_float.Int_Point` fits in `i64`. Paths
// with self-intersections or repeated winding require a separate bound on the
// accumulated area.
//
// The path must not be empty.
unsafe_area :: proc(points: []i_float.Int_Point) -> i64 {
	assert(len(points) > 0, "path iterator must not be empty")
	area: i64
	previous := points[len(points) - 1]
	for point in points {
		area += i_float.int_point_cross_product(previous, point)
		previous = point
	}
	return area
}
