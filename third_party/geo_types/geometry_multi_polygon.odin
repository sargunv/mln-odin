package mln_third_party_geo_types

// A collection of `Polygon`s. Its interior and boundary are the union of the
// interiors and of the boundaries of its polygons.
//
// It is valid if the interiors of no two polygons intersect, and the boundaries
// of two of them meet at finitely many points only (section 6.1.14 of the
// OGC-SFA). The validity is not enforced, but expected by the operations and
// predicates that operate on it.
//
// Owns `polygons`; free it with `multi_polygon_destroy`.
Multi_Polygon :: struct($T: typeid) {
	polygons: [dynamic]Polygon(T), // Owned.
}

multi_polygon_destroy :: proc(mp: ^Multi_Polygon($T)) {
	for &p in mp.polygons {
		polygon_destroy(&p)
	}
	delete(mp.polygons)
	mp^ = {}
}

// Returns memory from `allocator`; free it with `multi_polygon_destroy`.
multi_polygon_clone :: proc(mp: ^Multi_Polygon($T), allocator := context.allocator) -> Multi_Polygon(T) {
	polygons := make([dynamic]Polygon(T), 0, len(mp.polygons), allocator)
	for &p in mp.polygons {
		append(&polygons, polygon_clone(&p, allocator))
	}
	return {polygons}
}

// True for equal polygons in the same order.
multi_polygon_equal :: proc(a, b: ^Multi_Polygon($T)) -> bool {
	if len(a.polygons) != len(b.polygons) {
		return false
	}
	for &p, i in a.polygons {
		if !polygon_equal(&p, &b.polygons[i]) {
			return false
		}
	}
	return true
}
