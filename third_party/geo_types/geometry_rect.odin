package mln_third_party_geo_types

// An _axis-aligned_ bounded 2D rectangle whose area is defined by minimum and
// maximum coordinates.
//
// Build one with `rect_make`, which sorts the corners, so that its width,
// height and area are at least zero. Compare two with `rect_equal`, not `==`
// (see the package).
Rect :: struct($T: typeid) {
	min: [2]T,
	max: [2]T,
}

rect_equal :: proc(a, b: Rect($T)) -> bool {
	return a.min == b.min && a.max == b.max
}

// The rectangle of two corners. Each axis is ordered by itself; for a NaN, or
// an equal pair such as `-0.0` and `0.0`, `c2`'s value is the minimum.
rect_make :: proc(c1, c2: [2]$T) -> Rect(T) {
	x_ordered, y_ordered := c1.x < c2.x, c1.y < c2.y
	return {
		min = {c1.x if x_ordered else c2.x, c1.y if y_ordered else c2.y},
		max = {c2.x if x_ordered else c1.x, c2.y if y_ordered else c1.y},
	}
}

// The polygon of `r`, its exterior counter-clockwise from the corner (max.x,
// min.y).
//
// Returns memory from `allocator`; free it with `polygon_destroy`.
rect_to_polygon :: proc(r: Rect($T), allocator := context.allocator) -> Polygon(T) {
	exterior := make([dynamic][2]T, 0, 5, allocator)
	corner := [2]T{r.max.x, r.min.y}
	append(&exterior, corner, r.max, [2]T{r.min.x, r.max.y}, r.min, corner)
	return polygon_make(Line_String(T){exterior}, make([dynamic]Line_String(T), allocator))
}
