package mln_third_party_geo_types

// A collection of `Line_String`s.
//
// The _boundary_ of a `Multi_Line_String` is obtained by applying the "mod 2"
// union rule: a `Point` is in the boundary of a `Multi_Line_String` if it is in
// the boundaries of an odd number of its elements. The _interior_ is the union
// of the interior and boundary of the elements, except for that boundary.
//
// A `Multi_Line_String` is _simple_ if and only if all of its elements are
// simple and the only intersections between any two elements occur at `Point`s
// that are on the boundaries of both elements. It is _closed_ if all of its
// elements are closed. The boundary of a closed `Multi_Line_String` is always
// empty.
//
// Owns `lines`; free it with `multi_line_string_destroy`.
Multi_Line_String :: struct($T: typeid) {
	lines: [dynamic]Line_String(T), // Owned.
}

multi_line_string_destroy :: proc(mls: ^Multi_Line_String($T)) {
	for &ls in mls.lines {
		line_string_destroy(&ls)
	}
	delete(mls.lines)
	mls^ = {}
}

// Returns memory from `allocator`; free it with `multi_line_string_destroy`.
multi_line_string_clone :: proc(mls: ^Multi_Line_String($T), allocator := context.allocator) -> Multi_Line_String(T) {
	lines := make([dynamic]Line_String(T), 0, len(mls.lines), allocator)
	for &ls in mls.lines {
		append(&lines, line_string_clone(&ls, allocator))
	}
	return {lines}
}

// True for equal line strings in the same order.
multi_line_string_equal :: proc(a, b: ^Multi_Line_String($T)) -> bool {
	if len(a.lines) != len(b.lines) {
		return false
	}
	for &ls, i in a.lines {
		if !line_string_equal(&ls, &b.lines[i]) {
			return false
		}
	}
	return true
}
