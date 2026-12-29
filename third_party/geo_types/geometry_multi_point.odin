package mln_third_party_geo_types

import "core:slice"

// A collection of `Point`s. Its interior is the union of the points, and its
// boundary is empty.
//
// Owns `points`; free it with `multi_point_destroy`.
Multi_Point :: struct($T: typeid) {
	points: [dynamic]Point(T), // Owned.
}

// The points of the pairs `{x, y}` in `v`. Returns memory from `allocator`;
// free it with `multi_point_destroy`.
multi_point_from_dynamic :: proc(v: [][2]$T, allocator := context.allocator) -> Multi_Point(T) {
	points := make([dynamic]Point(T), 0, len(v), allocator)
	for p in v {
		append(&points, Point(T){p})
	}
	return {points}
}

multi_point_destroy :: proc(mp: ^Multi_Point($T)) {
	delete(mp.points)
	mp^ = {}
}

// Returns memory from `allocator`; free it with `multi_point_destroy`.
multi_point_clone :: proc(mp: ^Multi_Point($T), allocator := context.allocator) -> Multi_Point(T) {
	return {slice.clone_to_dynamic(mp.points[:], allocator)}
}

// True for the same points in the same order.
multi_point_equal :: proc(a, b: ^Multi_Point($T)) -> bool {
	if len(a.points) != len(b.points) {
		return false
	}
	for p, i in a.points {
		if !point_equal(p, b.points[i]) {
			return false
		}
	}
	return true
}
