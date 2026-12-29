package mln_third_party_i_overlay

import i_shape "mln:third_party/i_shape"

// Which contour a binding segment belongs to: the index of a shape (whose outer
// contour it is) or of a hole, packed as `index << 1 | is_hole`.
@(private)
Contour_Index :: struct {
	data: int,
}

// No contour.
@(private)
CONTOUR_INDEX_EMPTY :: Contour_Index {
	data = max(int),
}

@(private)
contour_index_is_hole :: proc(self: Contour_Index) -> bool {
	return self.data & 1 == 1
}

@(private)
contour_index_index :: proc(self: Contour_Index) -> int {
	return self.data >> 1
}

// The hole `index`.
@(private)
contour_index_make_hole :: proc(index: int) -> Contour_Index {
	return {data = (index << 1) | 1}
}

// The shape `index`.
@(private)
contour_index_make_shape :: proc(index: int) -> Contour_Index {
	return {data = index << 1}
}

// A contour edge as the binder scans it, left end first, with its contour.
@(private)
Id_Segment :: struct {
	contour_index: Contour_Index,
	v_segment:     V_Segment,
}

// Appends to `buffer` the closed path's non-vertical edges, each from its left
// end, that reach into the scan range `x_min < b.x`, `a.x <= x_max`, walking
// the points forward when `clockwise`, else backward.
@(private)
int_path_append_id_segments :: proc(
	self: ^i_shape.Int_Path,
	buffer: ^[dynamic]Id_Segment,
	id_data: Contour_Index,
	x_min: i32,
	x_max: i32,
	clockwise: bool,
) {
	n := len(self)
	if n == 0 {
		return
	}
	b := self[0] if clockwise else self[n - 1]
	for k in 1 ..= n {
		// The path is closed: the last edge ends at the first point.
		index := k % n
		a := self[index] if clockwise else self[n - 1 - index]
		if a.x < b.x && x_min < b.x && a.x <= x_max {
			append(buffer, Id_Segment{contour_index = id_data, v_segment = {a, b}})
		}
		b = a
	}
}
