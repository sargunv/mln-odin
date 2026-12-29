package mln_third_party_read_fonts

// The hook for a TrueType interpreter.

import font_types "mln:third_party/font_types"

// Receives each instructed glyph from `outline_plan_load`.
//
// `C` is the type of the coordinates. An implementation embeds a `Hinter(C)`
// and finds itself from it with `container_of`.
Hinter :: struct($C: typeid) {
	vtable: ^Hinter_VTable(C),
}

Hinter_VTable :: struct($C: typeid) {
	// Whether backward compatibility mode is active, which affects phantom
	// point rounding even for a glyph with no instructions. nil means `true`.
	backward_compatibility:   proc(hinter: ^Hinter(C)) -> bool,
	// Returns whether to round the horizontal offset of a component to the
	// pixel grid.
	//
	// This applies to composite components with the `ROUND_XY_TO_GRID` flag. If
	// true, the horizontal offset is rounded along with the vertical one.
	// Otherwise, only the vertical offset is rounded. nil means `false`.
	round_composite_x_offset: proc(hinter: ^Hinter(C)) -> bool,
	// Hints one glyph.
	//
	// A failure stops the load, which reports it as
	// `Error.Invalid_Operation`. A hinter that wants the detail keeps the
	// `Hint_Error` itself. The hinter decides whether a failure is fatal:
	// returning nil carries on with the points as the program left them.
	hint:                     proc(hinter: ^Hinter(C), zone: ^Glyph_Zone(C)) -> Maybe(Hint_Error),
}

hinter_backward_compatibility :: proc(hinter: ^Hinter($C)) -> bool {
	if hinter.vtable.backward_compatibility == nil {
		return true
	}
	return hinter.vtable.backward_compatibility(hinter)
}

hinter_round_composite_x_offset :: proc(hinter: ^Hinter($C)) -> bool {
	if hinter.vtable.round_composite_x_offset == nil {
		return false
	}
	return hinter.vtable.round_composite_x_offset(hinter)
}

hinter_hint :: proc(hinter: ^Hinter($C), zone: ^Glyph_Zone(C)) -> Maybe(Hint_Error) {
	return hinter.vtable.hint(hinter, zone)
}

// The points a `Hinter` works on, zone 1 in the specification's terms.
//
// Unlike `Outline_Ref` this is mutable, stores its phantom points alongside
// the rest, and is not shifted by the left side bearing. Every slice and
// pointer borrows the load's buffers and is valid until the hint call
// returns.
Glyph_Zone :: struct($C: typeid) {
	// The glyph being hinted.
	glyph:        font_types.Glyph_Id,
	// The glyph's TrueType instructions.
	bytecode:     []u8, // Borrowed: valid until the hint call returns.
	// Scaled points, including phantom points, which hinting moves.
	points:       []font_types.Point(C), // Borrowed: valid until the hint call returns.
	// The same points in font units.
	unscaled:     []font_types.Point(i32), // Borrowed: valid until the hint call returns.
	// The flag for each point, which hinting also marks up.
	flags:        []Point_Flags, // Borrowed: valid until the hint call returns.
	// Contour end points, relative to the start of `points`.
	contours:     []u16, // Borrowed: valid until the hint call returns.
	// The four phantom points, which hinting may move.
	phantom:      ^[PHANTOM_POINT_COUNT]font_types.Point(C), // Borrowed: valid until the hint call returns.
	// True when hinting a composite rather than a simple glyph.
	is_composite: bool,
	// Normalized variation coordinates, empty for a static instance.
	coords:       []font_types.F2_Dot14, // Borrowed: valid until the hint call returns.
}
