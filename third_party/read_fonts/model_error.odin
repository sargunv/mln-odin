package mln_third_party_read_fonts

// The error type for reading glyphs and evaluating font programs.

import "core:strings"

// An error from reading a glyph or evaluating a program in the font.
//
// It identifies only the kind of failure. The caller already knows which
// glyph or table was requested. `.None` is success.
Error :: enum u8 {
	None,
	// The font data is too short, inconsistent, or refers past the end of
	// something that is present.
	Malformed,
	// A required part of the font is absent, such as a glyph, a table, or a
	// CFF dictionary, subroutine index or charset.
	Missing_Resource,
	// A program in the font, a charstring or TrueType instructions, did
	// something that is not valid, such as popping an empty stack.
	Invalid_Operation,
	// The font exceeds a limit this package sets, such as a nesting depth or a
	// count of points, components or paints. A cycle in a color glyph's
	// paint graph exceeds the nesting depth.
	//
	// The limits are in limits.odin.
	Limit_Exceeded,
	// The memory supplied by the caller is too small.
	Insufficient_Memory,
}

// Every read error is `.Malformed`; nil is `.None`.
error_from_read_error :: proc "contextless" (err: Read_Error) -> Error {
	if err == nil {
		return .None
	}
	return .Malformed
}

// Writes the text of the error, and nothing for `.None`.
error_format :: proc(b: ^strings.Builder, err: Error) {
	switch err {
	case .None:
	case .Malformed:
		strings.write_string(b, "font data was malformed")
	case .Missing_Resource:
		strings.write_string(b, "a required part of the font was missing")
	case .Invalid_Operation:
		strings.write_string(b, "a program in the font did something invalid")
	case .Limit_Exceeded:
		strings.write_string(b, "the font exceeded a processing limit")
	case .Insufficient_Memory:
		strings.write_string(b, "the supplied memory was too small")
	}
}
