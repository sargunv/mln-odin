package mln_third_party_geo_types

// A bounded two-dimensional area. Its outer boundary (_exterior ring_) is a
// `Line_String`, and it may contain holes (_interior rings_), also
// `Line_String`s. Every ring is _closed_: its first and last coordinates have
// the same value. `polygon_make` closes the rings by appending the first
// coordinate where the last one differs; change them only through
// `polygon_change_exterior` and `polygon_change_interiors`, which close them
// again.
//
// The _boundary_ of the polygon is the union of the boundaries of the exterior
// and interiors. The interior is all the points inside the polygon (not on the
// boundary).
//
// A polygon is valid (section 6.1.11.1 of the OGC-SFA) if:
//
// - the exterior and interior rings are valid `LinearRing`s (see
//   `Line_String`);
// - no two rings cross, and they intersect at a `Point` only as a tangent;
// - the closure of its interior equals the polygon itself. For instance, the
//   exterior may not contain a spike;
// - its interior is connected.
//
// Besides the closed rings, validity is not enforced: a ring may have fewer
// than 3 coordinates, and interior rings may intersect each other or extend
// beyond the exterior ring.
//
// Owns both; free them with `polygon_destroy`.
Polygon :: struct($T: typeid) {
	exterior:  Line_String(T), // Owned.
	interiors: [dynamic]Line_String(T), // Owned.
}

// A polygon of the given rings, which it closes. Takes ownership of `exterior`
// and `interiors`.
polygon_make :: proc(exterior: Line_String($T), interiors: [dynamic]Line_String(T)) -> Polygon(T) {
	exterior, interiors := exterior, interiors
	line_string_close(&exterior)
	for &interior in interiors {
		line_string_close(&interior)
	}
	return {exterior = exterior, interiors = interiors}
}

// The rings of `p`. Takes ownership of `p`; the caller owns both results.
polygon_into_inner :: proc(p: Polygon($T)) -> (exterior: Line_String(T), interiors: [dynamic]Line_String(T)) {
	return p.exterior, p.interiors
}

// Calls `f` with the exterior ring, to change it, and closes the ring after.
polygon_change_exterior :: proc(p: ^Polygon($T), f: proc(exterior: ^Line_String(T), data: $D), data: D) {
	f(&p.exterior, data)
	line_string_close(&p.exterior)
}

// Calls `f` with the interior rings, to change them, and closes each of them after.
polygon_change_interiors :: proc(p: ^Polygon($T), f: proc(interiors: []Line_String(T), data: $D), data: D) {
	f(p.interiors[:], data)
	for &interior in p.interiors {
		line_string_close(&interior)
	}
}

polygon_destroy :: proc(p: ^Polygon($T)) {
	line_string_destroy(&p.exterior)
	for &interior in p.interiors {
		line_string_destroy(&interior)
	}
	delete(p.interiors)
	p^ = {}
}

// Returns memory from `allocator`; free it with `polygon_destroy`.
polygon_clone :: proc(p: ^Polygon($T), allocator := context.allocator) -> Polygon(T) {
	exterior := line_string_clone(&p.exterior, allocator)
	interiors := make([dynamic]Line_String(T), 0, len(p.interiors), allocator)
	for &interior in p.interiors {
		append(&interiors, line_string_clone(&interior, allocator))
	}
	return {exterior = exterior, interiors = interiors}
}

// True for equal exteriors and equal interiors in the same order.
polygon_equal :: proc(a, b: ^Polygon($T)) -> bool {
	if !line_string_equal(&a.exterior, &b.exterior) {
		return false
	}
	if len(a.interiors) != len(b.interiors) {
		return false
	}
	for &interior, i in a.interiors {
		if !line_string_equal(&interior, &b.interiors[i]) {
			return false
		}
	}
	return true
}
