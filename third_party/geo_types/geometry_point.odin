package mln_third_party_geo_types

// A single point in 2D space. For a geographic point `x` is the longitude and
// `y` the latitude.
//
// Compare two with `point_equal`, not `==` (see the package).
Point :: struct($T: typeid) {
	coord: [2]T,
}

point_equal :: proc(a, b: Point($T)) -> bool {
	return a.coord == b.coord
}

point_make :: proc(x, y: $T) -> Point(T) {
	return {{x, y}}
}

// The cross product of 3 points. A positive value implies `p` → `point_b` →
// `point_c` is counter-clockwise, negative implies clockwise. It is **not**
// robust against floating-point errors.
point_cross_prod :: proc(p, point_b, point_c: Point($T)) -> T {
	ccw := (point_b.coord.x - p.coord.x) * (point_c.coord.y - p.coord.y)
	cw := (point_b.coord.y - p.coord.y) * (point_c.coord.x - p.coord.x)
	return ccw - cw
}
