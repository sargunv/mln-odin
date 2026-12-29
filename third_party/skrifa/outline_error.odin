package mln_third_party_skrifa

// Error types associated with outlines.

import "core:fmt"
import "core:strings"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Errors that may occur when drawing glyphs. nil is success.
Draw_Error :: union {
	// No viable sources were available.
	Draw_Error_No_Sources,
	// The requested glyph was not present in the font.
	Draw_Error_Glyph_Not_Found,
	// Exceeded memory limits when loading a glyph.
	Draw_Error_Insufficient_Memory,
	// Exceeded a recursion limit when loading a glyph.
	Draw_Error_Recursion_Limit_Exceeded,
	// Glyph outline contains too many points.
	Draw_Error_Too_Many_Points,
	// Error occurred during hinting.
	Draw_Error_Hinting_Failed,
	// An anchor point had invalid indices.
	Draw_Error_Invalid_Anchor_Point,
	// Error occurred while loading a PostScript (CFF/CFF2) glyph.
	Draw_Error_Post_Script,
	// The font data does not make sense: absent where it was required, too
	// short, or self-inconsistent.
	//
	// Carries nothing. A table that is missing, one that is truncated and one
	// whose offsets do not resolve are the same answer to "can this glyph be
	// drawn", and there is nothing a caller can do differently between them.
	Draw_Error_Malformed,
	// HarfBuzz style drawing with hints is not supported
	Draw_Error_Harf_Buzz_Hinting_Unsupported,
}

// No viable sources were available.
Draw_Error_No_Sources :: struct {}

// The requested glyph was not present in the font.
Draw_Error_Glyph_Not_Found :: distinct font_types.Glyph_Id

// Exceeded memory limits when loading a glyph.
Draw_Error_Insufficient_Memory :: struct {}

// Exceeded a recursion limit when loading a glyph.
Draw_Error_Recursion_Limit_Exceeded :: distinct font_types.Glyph_Id

// Glyph outline contains too many points.
Draw_Error_Too_Many_Points :: distinct font_types.Glyph_Id

// Error occurred during hinting.
Draw_Error_Hinting_Failed :: distinct read_fonts.Hint_Error

// An anchor point had invalid indices: the composite glyph and the point
// index.
Draw_Error_Invalid_Anchor_Point :: struct {
	glyph: font_types.Glyph_Id,
	point: u16,
}

// Error occurred while loading a PostScript (CFF/CFF2) glyph. Never `.None`.
Draw_Error_Post_Script :: distinct read_fonts.Error

// The font data does not make sense.
Draw_Error_Malformed :: struct {}

// HarfBuzz style drawing with hints is not supported
Draw_Error_Harf_Buzz_Hinting_Unsupported :: struct {}

// Converts an error from loading `glyph` through read_fonts.
//
// read_fonts errors do not include the glyph, since the caller already
// has it. This adds the glyph to the error. `.None` is nil.
@(private)
draw_error_from_outline_error :: proc(error: read_fonts.Error, glyph: font_types.Glyph_Id) -> Draw_Error {
	switch error {
	case .None:
		return nil
	case .Missing_Resource:
		return Draw_Error_Glyph_Not_Found(glyph)
	case .Limit_Exceeded:
		return Draw_Error_Recursion_Limit_Exceeded(glyph)
	case .Insufficient_Memory:
		return Draw_Error_Insufficient_Memory{}
	case .Invalid_Operation:
		// Only a charstring fails this way; a TrueType hinter reports its
		// own error.
		return Draw_Error_Post_Script(error)
	case .Malformed:
	}
	return Draw_Error_Malformed{}
}

// Converts an error from a PostScript glyph. `.None` is nil.
draw_error_from_cff_error :: proc(value: read_fonts.Error) -> Draw_Error {
	if value == .None {
		return nil
	}
	return Draw_Error_Post_Script(value)
}

// Writes the error's message, nothing for nil.
draw_error_format :: proc(b: ^strings.Builder, self: Draw_Error) {
	switch e in self {
	case Draw_Error_No_Sources:
		strings.write_string(b, "No glyph sources are available for the given font")
	case Draw_Error_Glyph_Not_Found:
		strings.write_string(b, "Glyph ")
		font_types.glyph_id_format(b, font_types.Glyph_Id(e))
		strings.write_string(b, " was not found in the given font")
	case Draw_Error_Insufficient_Memory:
		strings.write_string(b, "exceeded memory limits")
	case Draw_Error_Recursion_Limit_Exceeded:
		fmt.sbprintf(
			b,
			"Recursion limit (%d) exceeded when loading composite component ",
			read_fonts.MAX_RECURSION_DEPTH,
		)
		font_types.glyph_id_format(b, font_types.Glyph_Id(e))
	case Draw_Error_Too_Many_Points:
		strings.write_string(b, "Glyph ")
		font_types.glyph_id_format(b, font_types.Glyph_Id(e))
		strings.write_string(b, " contains more than 64k points")
	case Draw_Error_Hinting_Failed:
		read_fonts.hint_error_format(b, read_fonts.Hint_Error(e))
	case Draw_Error_Invalid_Anchor_Point:
		fmt.sbprintf(b, "Invalid anchor point index (%d) for composite glyph ", e.point)
		font_types.glyph_id_format(b, e.glyph)
	case Draw_Error_Post_Script:
		read_fonts.error_format(b, read_fonts.Error(e))
	case Draw_Error_Malformed:
		strings.write_string(b, "font data was absent or malformed")
	case Draw_Error_Harf_Buzz_Hinting_Unsupported:
		strings.write_string(b, "HarfBuzz style paths with hinting is not (yet?) supported")
	}
}
