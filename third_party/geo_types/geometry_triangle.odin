package mln_third_party_geo_types

// A bounded 2D area whose three vertices are defined by coordinates. The
// semantics and validity are that of the equivalent `Polygon`; in addition, the
// three vertices **must not** be collinear and they *must* be distinct.
//
// Build one with `triangle_make`, which orders the vertices counter-clockwise.
// Compare two with `triangle_equal`, not `==` (see the package).
Triangle :: struct($T: typeid) {
	v1: [2]T,
	v2: [2]T,
	v3: [2]T,
}

triangle_equal :: proc(a, b: ^Triangle($T)) -> bool {
	return a.v1 == b.v1 && a.v2 == b.v2 && a.v3 == b.v3
}

// A triangle with counter-clockwise winding: vertices given in clockwise order
// are reversed. Degenerate triangles (collinear or identical vertices) are
// stored as-is.
triangle_make :: proc(v1, v2, v3: [2]$T) -> Triangle(T) {
	// not robust against floating-point errors
	if point_cross_prod(Point(T){v1}, Point(T){v2}, Point(T){v3}) < 0 {
		return {v3, v2, v1}
	}
	// degenerate, or with a NaN: store as-is
	return {v1, v2, v3}
}

// A triangle with the vertices in the order given, for a caller that knows they
// are counter-clockwise or does not depend on it.
triangle_unchecked_winding :: proc(v1, v2, v3: [2]$T) -> Triangle(T) {
	return {v1, v2, v3}
}

triangle_to_array :: proc(t: ^Triangle($T)) -> [3][2]T {
	return {t.v1, t.v2, t.v3}
}

// The polygon of `t`: the exterior v1, v2, v3, v1.
//
// Returns memory from `allocator`; free it with `polygon_destroy`.
triangle_to_polygon :: proc(t: Triangle($T), allocator := context.allocator) -> Polygon(T) {
	exterior := make([dynamic][2]T, 0, 4, allocator)
	append(&exterior, t.v1, t.v2, t.v3, t.v1)
	return polygon_make(Line_String(T){exterior}, make([dynamic]Line_String(T), allocator))
}
