package mln_third_party_geo_types

import "core:slice"

// A collection of geometries. Owns `geometries`; free it with
// `geometry_collection_destroy`.
Geometry_Collection :: struct($T: typeid) {
	geometries: [dynamic]Geometry(T), // Owned.
}

// An empty collection, whose array is made with `allocator`.
geometry_collection_make :: proc($T: typeid, allocator := context.allocator) -> Geometry_Collection(T) {
	return {make([dynamic]Geometry(T), allocator)}
}

// A collection of the elements of `iter`, which it takes ownership of (not of
// their backing memory). Returns memory from `allocator`; free it with
// `geometry_collection_destroy`.
geometry_collection_from_iter :: proc(iter: []Geometry($T), allocator := context.allocator) -> Geometry_Collection(T) {
	return {slice.clone_to_dynamic(iter, allocator)}
}

geometry_collection_iter :: proc(gc: ^Geometry_Collection($T)) -> []Geometry(T) {
	return gc.geometries[:]
}

geometry_collection_destroy :: proc(gc: ^Geometry_Collection($T)) {
	for &g in gc.geometries {
		geometry_destroy(&g)
	}
	delete(gc.geometries)
	gc^ = {}
}

// Returns memory from `allocator`; free it with `geometry_collection_destroy`.
geometry_collection_clone :: proc(
	gc: ^Geometry_Collection($T),
	allocator := context.allocator,
) -> Geometry_Collection(T) {
	geometries := make([dynamic]Geometry(T), 0, len(gc.geometries), allocator)
	for &g in gc.geometries {
		append(&geometries, geometry_clone(&g, allocator))
	}
	return {geometries}
}

// True for equal geometries in the same order.
geometry_collection_equal :: proc(a, b: ^Geometry_Collection($T)) -> bool {
	if len(a.geometries) != len(b.geometries) {
		return false
	}
	for &g, i in a.geometries {
		if !geometry_equal(&g, &b.geometries[i]) {
			return false
		}
	}
	return true
}
