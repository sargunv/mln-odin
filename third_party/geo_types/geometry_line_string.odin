package mln_third_party_geo_types

import "core:slice"

// An ordered collection of coordinates, representing a path between locations.
//
// Semantics:
//
// 1. A `Line_String` is _closed_ if it is empty, **or** if the first and last
// coordinates are the same.
// 2. The _boundary_ of a `Line_String` is empty if it is _closed_, or else the
// start and end coordinates.
// 3. The _interior_ is the (infinite) set of all coordinates along the
// `Line_String`, _not including_ the boundary.
// 4. A `Line_String` is _simple_ if it does not intersect except **optionally**
// at the first and last coordinates (in which case it is also _closed_).
// 5. A _simple_ **and** _closed_ `Line_String` is a `LinearRing` as defined in
// the OGC-SFA.
//
// A `Line_String` is valid if it is either empty or contains 2 or more
// coordinates, and a closed one does not intersect itself. Its validity is
// **not** enforced, and operations and predicates are **undefined** on invalid
// `Line_String`s.
//
// `Line_String(T){coords}` takes ownership of a `[dynamic][2]T`,
// `line_string_from_iter` copies a slice. Free it with `line_string_destroy`.
Line_String :: struct($T: typeid) {
	coords: [dynamic][2]T, // Owned.
}

// The coordinates of `ls` as `Point`s.
//
// Takes ownership of `ls`. Returns memory from `allocator`; free it with
// `delete`.
line_string_into_points :: proc(ls: Line_String($T), allocator := context.allocator) -> [dynamic]Point(T) {
	ls := ls
	defer line_string_destroy(&ls)
	points := make([dynamic]Point(T), 0, len(ls.coords), allocator)
	for c in ls.coords {
		append(&points, Point(T){c})
	}
	return points
}

// Appends the first coordinate, unless the last one equals it already or there
// is none.
line_string_close :: proc(ls: ^Line_String($T)) {
	if !line_string_is_closed(ls) {
		append(&ls.coords, ls.coords[0])
	}
}

// True if it is either empty or its first and last points are the same.
//
// Some libraries (JTS et al) have a `LinearRing` type and treat an empty one as
// closed, but an empty `LineString` as open. A `Line_String` takes the place of
// both here, and an empty one is always closed.
line_string_is_closed :: proc(ls: ^Line_String($T)) -> bool {
	return len(ls.coords) == 0 || ls.coords[0] == ls.coords[len(ls.coords) - 1]
}

// A `Line_String` of the coordinates of `iter`, copied. Returns memory from
// `allocator`; free it with `line_string_destroy`.
line_string_from_iter :: proc(iter: [][2]$T, allocator := context.allocator) -> Line_String(T) {
	return {slice.clone_to_dynamic(iter, allocator)}
}

line_string_destroy :: proc(ls: ^Line_String($T)) {
	delete(ls.coords)
	ls^ = {}
}

// Returns memory from `allocator`; free it with `line_string_destroy`.
line_string_clone :: proc(ls: ^Line_String($T), allocator := context.allocator) -> Line_String(T) {
	return line_string_from_iter(ls.coords[:], allocator)
}

// True for the same coordinates in the same order.
line_string_equal :: proc(a, b: ^Line_String($T)) -> bool {
	if len(a.coords) != len(b.coords) {
		return false
	}
	for c, i in a.coords {
		if c != b.coords[i] {
			return false
		}
	}
	return true
}
