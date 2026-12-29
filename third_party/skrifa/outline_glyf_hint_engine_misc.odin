package mln_third_party_skrifa

// Miscellaneous instructions.
//
// Implements 3 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#miscellaneous-instructions>

import read_fonts "mln:third_party/read_fonts"

// Get information.
//
// GETINFO[] (0x88)
//
// Pops: selector: integer
// Pushes: result: integer
//
// GETINFO is used to obtain data about the font scaler version and the
// characteristics of the current glyph. The instruction pops a selector
// used to determine the type of information desired and pushes a result
// onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#get-information>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6689>
@(private)
engine_op_getinfo :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	selector := value_stack_pop(&self.value_stack) or_return
	result := i32(0)
	// Interpreter version (selector bit: 0, result bits: 0-7)
	if (selector & GETINFO_VERSION_SELECTOR_BIT) != 0 {
		result = 40
	}
	// Glyph rotated (selector bit: 1, result bit: 8)
	if (selector & GETINFO_GLYPH_ROTATED_SELECTOR_BIT) != 0 && self.graphics.is_rotated {
		result |= GETINFO_GLYPH_ROTATED_RESULT_BIT
	}
	// Glyph stretched (selector bit: 2, result bit: 9)
	if (selector & GETINFO_GLYPH_STRETCHED_SELECTOR_BIT) != 0 && self.graphics.is_stretched {
		result |= GETINFO_GLYPH_STRETCHED_RESULT_BIT
	}
	// Font variations (selector bit: 3, result bit: 10)
	if (selector & GETINFO_FONT_VARIATIONS_SELECTOR_BIT) != 0 && self.axis_count != 0 {
		result |= GETINFO_FONT_VARIATIONS_RESULT_BIT
	}
	// The following only apply for smooth hinting.
	if target_is_smooth(self.graphics.target) {
		// Subpixel hinting [cleartype enabled] (selector bit: 6, result bit: 13)
		// (always enabled)
		if (selector & GETINFO_SUBPIXEL_HINTING_SELECTOR_BIT) != 0 {
			result |= GETINFO_SUBPIXEL_HINTING_RESULT_BIT
		}
		// Vertical LCD subpixels? (selector bit: 8, result bit: 15)
		if (selector & GETINFO_VERTICAL_LCD_SELECTOR_BIT) != 0 && target_is_vertical_lcd(self.graphics.target) {
			result |= GETINFO_VERTICAL_LCD_RESULT_BIT
		}
		// Subpixel positioned? (selector bit: 10, result bit: 17)
		// (always enabled)
		if (selector & GETINFO_SUBPIXEL_POSITIONED_SELECTOR_BIT) != 0 {
			result |= GETINFO_SUBPIXEL_POSITIONED_RESULT_BIT
		}
		// Symmetrical smoothing (selector bit: 11, result bit: 18)
		// Note: FreeType always enables this but we allow direct control
		// with our own flag.
		// See <https://github.com/googlefonts/fontations/issues/1080>
		if (selector & GETINFO_SYMMETRICAL_SMOOTHING_SELECTOR_BIT) != 0 &&
		   target_symmetric_rendering(self.graphics.target) &&
		   clear_type_state_symmetric_smoothing(self.cleartype) {
			result |= GETINFO_SYMMETRICAL_SMOOTHING_RESULT_BIT
		}
		// ClearType hinting and grayscale rendering (selector bit: 12, result bit: 19)
		if (selector & GETINFO_GRAYSCALE_CLEARTYPE_SELECTOR_BIT) != 0 &&
		   target_is_grayscale_cleartype(self.graphics.target) {
			result |= GETINFO_GRAYSCALE_CLEARTYPE_RESULT_BIT
		}
	}
	return value_stack_push(&self.value_stack, result)
}

// Get variation.
//
// GETVARIATION[] (0x91)
//
// Pushes: Normalized axes coordinates, one for each axis in the font.
//
// GETVARIATION is used to obtain the current normalized variation
// coordinates for each axis. The coordinate for the first axis, as
// defined in the 'fvar' table, is pushed first on the stack, followed
// by each consecutive axis until the coordinate for the last axis is
// on the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#get-variation>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6813>
@(private)
engine_op_getvariation :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	// For non-variable fonts, this falls back to IDEF resolution.
	if self.axis_count == 0 {
		return engine_op_unknown(self, 0x91)
	}
	// Make sure we push `axis_count` coords regardless of the value
	// provided by the user.
	for i in 0 ..< int(self.axis_count) {
		coord := self.coords[i] if i < len(self.coords) else {}
		value_stack_push(&self.value_stack, i32(i16(coord))) or_return
	}
	return nil
}

// Get data.
//
// GETDATA[] (0x92)
//
// Pushes: 17
//
// Undocumented and nobody knows what this does. FreeType just
// returns 17 for variable fonts and falls back to IDEF lookup
// otherwise.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L6851>
@(private)
engine_op_getdata :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	if self.axis_count != 0 {
		return value_stack_push(&self.value_stack, 17)
	}
	return engine_op_unknown(self, 0x92)
}

// Constants for the GETINFO instruction. Extracted here
// to enable access from tests.

// Interpreter version (selector bit: 0, result bits: 0-7)
@(private)
GETINFO_VERSION_SELECTOR_BIT :: i32(1 << 0)

// Glyph rotated (selector bit: 1, result bit: 8)
@(private)
GETINFO_GLYPH_ROTATED_SELECTOR_BIT :: i32(1 << 1)
@(private)
GETINFO_GLYPH_ROTATED_RESULT_BIT :: i32(1 << 8)

// Glyph stretched (selector bit: 2, result bit: 9)
@(private)
GETINFO_GLYPH_STRETCHED_SELECTOR_BIT :: i32(1 << 2)
@(private)
GETINFO_GLYPH_STRETCHED_RESULT_BIT :: i32(1 << 9)

// Font variations (selector bit: 3, result bit: 10)
@(private)
GETINFO_FONT_VARIATIONS_SELECTOR_BIT :: i32(1 << 3)
@(private)
GETINFO_FONT_VARIATIONS_RESULT_BIT :: i32(1 << 10)

// Subpixel hinting [cleartype enabled] (selector bit: 6, result bit: 13)
// (always enabled)
@(private)
GETINFO_SUBPIXEL_HINTING_SELECTOR_BIT :: i32(1 << 6)
@(private)
GETINFO_SUBPIXEL_HINTING_RESULT_BIT :: i32(1 << 13)

// Vertical LCD subpixels? (selector bit: 8, result bit: 15)
@(private)
GETINFO_VERTICAL_LCD_SELECTOR_BIT :: i32(1 << 8)
@(private)
GETINFO_VERTICAL_LCD_RESULT_BIT :: i32(1 << 15)

// Subpixel positioned? (selector bit: 10, result bit: 17)
// (always enabled)
@(private)
GETINFO_SUBPIXEL_POSITIONED_SELECTOR_BIT :: i32(1 << 10)
@(private)
GETINFO_SUBPIXEL_POSITIONED_RESULT_BIT :: i32(1 << 17)

// Symmetrical smoothing (selector bit: 11, result bit: 18)
// Note: FreeType always enables this but we deviate when our own
// preserve linear metrics flag is enabled.
@(private)
GETINFO_SYMMETRICAL_SMOOTHING_SELECTOR_BIT :: i32(1 << 11)
@(private)
GETINFO_SYMMETRICAL_SMOOTHING_RESULT_BIT :: i32(1 << 18)

// ClearType hinting and grayscale rendering (selector bit: 12, result bit: 19)
@(private)
GETINFO_GRAYSCALE_CLEARTYPE_SELECTOR_BIT :: i32(1 << 12)
@(private)
GETINFO_GRAYSCALE_CLEARTYPE_RESULT_BIT :: i32(1 << 19)
