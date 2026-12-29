package mln_third_party_skrifa

// The error from scaling a glyph.

import "core:fmt"
import "core:strings"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// An error from drawing a glyph with a `Scaler_Font`.
//
// Each variant names the step that failed and carries what that step knows.
// `scale_error_kind` gives the same failure as a read_fonts `Error`, for a
// caller that only sorts errors. nil is success.
Scale_Error :: union {
	// The font has no outline for the glyph.
	Scale_Error_Glyph_Not_Found,
	// The memory supplied for the draw is smaller than the glyph needs.
	Scale_Error_Insufficient_Memory,
	// Reading or evaluating the outline failed.
	Scale_Error_Outline,
	// A TrueType program failed.
	//
	// This is the font or control value program when the scaler was
	// configured, or a glyph program when hinting is pedantic.
	Scale_Error_Hinting,
}

// The font has no outline for the glyph.
Scale_Error_Glyph_Not_Found :: distinct font_types.Glyph_Id

// The memory supplied for the draw is smaller than the glyph needs.
Scale_Error_Insufficient_Memory :: struct {
	// The size in bytes the glyph needs.
	required: int,
	// The size in bytes that was supplied.
	supplied: int,
}

// Reading or evaluating the outline failed. Never `.None`.
Scale_Error_Outline :: distinct read_fonts.Error

// A TrueType program failed.
Scale_Error_Hinting :: distinct read_fonts.Hint_Error

// Returns the kind of failure. `.None` for nil.
scale_error_kind :: proc(self: Scale_Error) -> read_fonts.Error {
	switch e in self {
	case Scale_Error_Glyph_Not_Found:
		return .Missing_Resource
	case Scale_Error_Insufficient_Memory:
		return .Insufficient_Memory
	case Scale_Error_Outline:
		return read_fonts.Error(e)
	case Scale_Error_Hinting:
		return .Invalid_Operation
	}
	return .None
}

// Converts an error from drawing an outline into `supplied` bytes of a
// `required` size. `.None` is nil.
@(private)
scale_error_from_outline :: proc(error: read_fonts.Error, required: int, supplied: int) -> Scale_Error {
	#partial switch error {
	case .None:
		return nil
	case .Insufficient_Memory:
		return Scale_Error_Insufficient_Memory{required = required, supplied = supplied}
	}
	return Scale_Error_Outline(error)
}

// Converts an error from the automatic hinter, which drew into `supplied` bytes
// of a `required` size. nil is nil.
@(private)
scale_error_from_draw_error :: proc(error: Draw_Error, required: int, supplied: int) -> Scale_Error {
	switch e in error {
	case Draw_Error_Glyph_Not_Found:
		return Scale_Error_Glyph_Not_Found(e)
	case Draw_Error_Hinting_Failed:
		return Scale_Error_Hinting(e)
	case Draw_Error_Post_Script:
		return Scale_Error_Outline(e)
	case Draw_Error_Insufficient_Memory:
		return Scale_Error_Insufficient_Memory{required = required, supplied = supplied}
	case Draw_Error_Recursion_Limit_Exceeded, Draw_Error_Too_Many_Points:
		return Scale_Error_Outline(.Limit_Exceeded)
	case Draw_Error_No_Sources:
		return Scale_Error_Outline(.Missing_Resource)
	case Draw_Error_Invalid_Anchor_Point, Draw_Error_Malformed, Draw_Error_Harf_Buzz_Hinting_Unsupported:
		return Scale_Error_Outline(.Malformed)
	}
	return nil
}

// Converts an error from reading or evaluating an outline. `.None` is nil.
scale_error_from_error :: proc(error: read_fonts.Error) -> Scale_Error {
	if error == .None {
		return nil
	}
	return Scale_Error_Outline(error)
}

// Writes the error's text, and nothing for nil.
scale_error_format :: proc(b: ^strings.Builder, self: Scale_Error) {
	switch e in self {
	case Scale_Error_Glyph_Not_Found:
		strings.write_string(b, "glyph ")
		font_types.glyph_id_format(b, font_types.Glyph_Id(e))
		strings.write_string(b, " has no outline")
	case Scale_Error_Insufficient_Memory:
		fmt.sbprintf(b, "the glyph needs %d bytes of memory but %d were supplied", e.required, e.supplied)
	case Scale_Error_Outline:
		read_fonts.error_format(b, read_fonts.Error(e))
	case Scale_Error_Hinting:
		read_fonts.hint_error_format(b, read_fonts.Hint_Error(e))
	}
}
