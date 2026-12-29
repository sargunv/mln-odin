package mln_third_party_skrifa

// Types for collecting the output when drawing a glyph outline.

import read_fonts "mln:third_party/read_fonts"

// Style for path conversion.
//
// The order to process points in a glyf point stream is ambiguous when the
// first point is off-curve. Major implementations differ. Which one would you
// like to match?
Path_Style :: enum u8 {
	// If the first point is quadratic off-curve, check if the last is on-curve.
	// If it is, start there. If it isn't, start at the implied midpoint
	// between first and last.
	Free_Type,
	// If the first point is quadratic off-curve, check if the second is on-curve.
	// If it is, start there. If it isn't, start at the implied midpoint
	// between first and second.
	//
	// Matches hb-draw's interpretation of a point stream.
	Harf_Buzz,
}

// Where `style` starts a contour whose first point is off-curve.
path_contour_start_from_path_style :: proc(style: Path_Style) -> read_fonts.Path_Contour_Start {
	return .Scan_Backward if style == .Free_Type else .Scan_Forward
}
