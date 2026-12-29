package mln_third_party_skrifa

// Dropout control requested by a glyph program.

import read_fonts "mln:third_party/read_fonts"

// Resolves the dropout control mode from the `scan_control` and `scan_type`
// graphics state left by a glyph program.
@(private)
from_scan_state :: proc(scan_control: bool, scan_type: i32) -> read_fonts.Dropout_Control {
	if !scan_control {
		return .Ignore
	}
	switch scan_type {
	case 0:
		return .Simple_With_Stubs
	case 1:
		return .Simple
	case 4:
		return .Smart_With_Stubs
	case 5:
		return .Smart
	}
	return .Ignore
}
