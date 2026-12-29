package mln_third_party_geo_types

// A line segment. Its interior and boundary are those of a `Line_String` of the
// two end points.
//
// Compare two with `line_equal`, not `==` (see the package).
Line :: struct($T: typeid) {
	start: [2]T,
	end:   [2]T,
}

line_equal :: proc(a, b: ^Line($T)) -> bool {
	return a.start == b.start && a.end == b.end
}

line_start_point :: proc(l: ^Line($T)) -> Point(T) {
	return {l.start}
}

line_end_point :: proc(l: ^Line($T)) -> Point(T) {
	return {l.end}
}
