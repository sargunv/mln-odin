package mln_third_party_read_fonts

// A loaded outline that borrows the caller's buffers.

import font_types "mln:third_party/font_types"

// A loaded outline that borrows the caller's buffers.
//
// `C` is the type of the coordinates: `F26_Dot6`, `f32` or `i32`, per the scale
// it was loaded at.
Outline_Ref :: struct($C: typeid) {
	points:   []font_types.Point(C), // Borrowed: valid until the buffers given to `outline_plan_load` are freed or reused.
	flags:    []Point_Flags, // Borrowed: valid until the buffers given to `outline_plan_load` are freed or reused.
	contours: []u16, // Borrowed: valid until the buffers given to `outline_plan_load` are freed or reused.
	phantom:  [PHANTOM_POINT_COUNT]font_types.Point(C),
}

// The left side bearing after scaling, variation and hinting.
outline_ref_adjusted_lsb :: proc(self: ^Outline_Ref($C)) -> C {
	return self.phantom[0].x
}

// The advance width after scaling, variation and hinting.
outline_ref_adjusted_advance_width :: proc(self: ^Outline_Ref($C)) -> C {
	return self.phantom[1].x - self.phantom[0].x
}

// Converts the outline to path commands, calling `sink` for each.
//
// `start` decides where a contour begins when its first point is
// off-curve. The point stream leaves that open.
//
// Returns `false` if the points do not describe a path, on the same terms
// as `outline_to_path`.
@(require_results)
outline_ref_to_path :: proc(self: ^Outline_Ref($C), start: Path_Contour_Start, sink: ^Path_Sink) -> bool {
	return outline_to_path(self.points, self.flags, self.contours, start, sink)
}
