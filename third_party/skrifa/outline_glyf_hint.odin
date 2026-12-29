package mln_third_party_skrifa

// TrueType hinting.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// The tables the interpreter reads from a font.
//
// The tables are borrowed, so the interpreter is the same whether a read_fonts
// `Font_Ref` or a `Font` supplies them.
Hint_Tables :: struct {
	fpgm:                 []u8, // Borrowed: valid until the font data is freed.
	prep:                 []u8, // Borrowed: valid until the font data is freed.
	cvt:                  []font_types.Big_Endian(i16), // Borrowed: valid until the font data is freed.
	cvar:                 Maybe(read_fonts.Cvar),
	max_function_defs:    u16,
	max_instruction_defs: u16,
	max_twilight_points:  u16,
	max_stack_elements:   u16,
	max_storage:          u16,
	// The number of variation axes, used to size the `cvar` deltas.
	axis_count:           u16,
}

// Outline data that is passed to the hinter.
//
// A stack-built view: every slice is borrowed for the duration of one
// glyph's hinting.
Hint_Outline :: struct {
	glyph_id:                 font_types.Glyph_Id,
	unscaled:                 []font_types.Point(i32), // Borrowed: valid until the glyph is hinted.
	scaled:                   []font_types.Point(font_types.F26_Dot6), // Borrowed: valid until the glyph is hinted.
	original_scaled:          []font_types.Point(font_types.F26_Dot6), // Borrowed: valid until the glyph is hinted.
	flags:                    []read_fonts.Point_Flags, // Borrowed: valid until the glyph is hinted.
	contours:                 []u16, // Borrowed: valid until the glyph is hinted.
	phantom:                  []font_types.Point(font_types.F26_Dot6), // Borrowed: valid until the glyph is hinted.
	bytecode:                 []u8, // Borrowed: valid until the glyph is hinted.
	stack:                    []i32, // Borrowed: valid until the glyph is hinted.
	cvt:                      []i32, // Borrowed: valid until the glyph is hinted.
	storage:                  []i32, // Borrowed: valid until the glyph is hinted.
	twilight_scaled:          []font_types.Point(font_types.F26_Dot6), // Borrowed: valid until the glyph is hinted.
	twilight_original_scaled: []font_types.Point(font_types.F26_Dot6), // Borrowed: valid until the glyph is hinted.
	twilight_flags:           []read_fonts.Point_Flags, // Borrowed: valid until the glyph is hinted.
	is_composite:             bool,
	coords:                   []font_types.F2_Dot14, // Borrowed: valid until the glyph is hinted.
}
