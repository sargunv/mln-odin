package mln_third_party_i_float

import "core:slice"

triangle_area_two :: proc(p0, p1, p2: Int_Point) -> i64 {
	return int_vector_cross_product(int_point_sub(p1, p0), int_point_sub(p2, p0))
}

triangle_is_clockwise :: proc(p0, p1, p2: Int_Point) -> bool {
	return triangle_area_two(p0, p1, p2) < 0
}

triangle_is_cw_or_line :: proc(p0, p1, p2: Int_Point) -> bool {
	return triangle_area_two(p0, p1, p2) <= 0
}

triangle_is_not_line :: proc(p0, p1, p2: Int_Point) -> bool {
	return triangle_area_two(p0, p1, p2) != 0
}

triangle_is_line :: proc(p0, p1, p2: Int_Point) -> bool {
	return triangle_area_two(p0, p1, p2) == 0
}

triangle_clock_direction :: proc(p0, p1, p2: Int_Point) -> i64 {
	return i64_signum(triangle_area_two(p0, p2, p1))
}

// Tests whether the point is inside the triangle, including its border.
//
// # Preconditions
// The triangle must be non-degenerate: `triangle_area_two(p0, p1, p2) != 0`.
// Collinear or coincident vertices are unsupported and may produce
// incorrect containment results. Use `triangle_is_not_line` to check first.
triangle_is_contain :: proc(p, p0, p1, p2: Int_Point) -> bool {
	q0 := int_vector_cross_product(int_point_sub(p, p1), int_point_sub(p0, p1))
	q1 := int_vector_cross_product(int_point_sub(p, p2), int_point_sub(p1, p2))
	q2 := int_vector_cross_product(int_point_sub(p, p0), int_point_sub(p2, p0))

	has_neg := q0 < 0 || q1 < 0 || q2 < 0
	has_pos := q0 > 0 || q1 > 0 || q2 > 0

	return !(has_neg && has_pos)
}

// Tests whether the point is outside the triangle's strict interior,
// including points on its border.
//
// # Preconditions
// The triangle must be non-degenerate. Collinear or coincident vertices
// are unsupported; see `triangle_is_contain` for the containment contract.
triangle_is_not_contain :: proc(p, p0, p1, p2: Int_Point) -> bool {
	q0 := int_vector_cross_product(int_point_sub(p, p1), int_point_sub(p0, p1))
	q1 := int_vector_cross_product(int_point_sub(p, p2), int_point_sub(p1, p2))
	q2 := int_vector_cross_product(int_point_sub(p, p0), int_point_sub(p2, p0))

	has_neg := q0 <= 0 || q1 <= 0 || q2 <= 0
	has_pos := q0 >= 0 || q1 >= 0 || q2 >= 0

	return has_neg && has_pos
}

// Tests whether the point is strictly inside the triangle, excluding its
// border.
//
// # Preconditions
// The triangle must be non-degenerate. Collinear or coincident vertices
// are unsupported; see `triangle_is_contain` for the containment contract.
triangle_is_contain_exclude_borders :: proc(p, p0, p1, p2: Int_Point) -> bool {
	q0 := int_vector_cross_product(int_point_sub(p, p1), int_point_sub(p0, p1))
	q1 := int_vector_cross_product(int_point_sub(p, p2), int_point_sub(p1, p2))
	q2 := int_vector_cross_product(int_point_sub(p, p0), int_point_sub(p2, p0))

	has_neg := q0 < 0 || q1 < 0 || q2 < 0
	has_pos := q0 > 0 || q1 > 0 || q2 > 0

	return !(has_neg && has_pos) && q0 != 0 && q1 != 0 && q2 != 0
}

triangle_clock_order :: proc(p0, p1, p2: Int_Point) -> slice.Ordering {
	return slice.cmp(triangle_area_two(p0, p1, p2), 0)
}
