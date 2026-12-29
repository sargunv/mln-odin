package mln_plugins_debug_overlays

// A 5×7 bitmap font of the characters tile labels use, drawn as quads.

import mln_plugin "mln:plugin_sdk"

// How many dots wide and high a glyph is.
@(private = "file")
GLYPH_WIDTH :: u8(5)
@(private = "file")
GLYPH_HEIGHT :: 7
// How far one glyph's left edge is from the next's, in dots.
@(private = "file")
ADVANCE :: f32(6.0)

// The rows of `c_`'s glyph, top first, each a dot per bit from the left
// (bit 4) to the right (bit 0); `ok` is false for a character the font lacks.
@(private = "file")
glyph :: proc(c_: rune) -> (rows: [GLYPH_HEIGHT]u8, ok: bool) {
	switch c_ {
	case '0':
		return {0b01110, 0b10001, 0b10011, 0b10101, 0b11001, 0b10001, 0b01110}, true
	case '1':
		return {0b00100, 0b01100, 0b00100, 0b00100, 0b00100, 0b00100, 0b01110}, true
	case '2':
		return {0b01110, 0b10001, 0b00001, 0b00010, 0b00100, 0b01000, 0b11111}, true
	case '3':
		return {0b11111, 0b00010, 0b00100, 0b00010, 0b00001, 0b10001, 0b01110}, true
	case '4':
		return {0b00010, 0b00110, 0b01010, 0b10010, 0b11111, 0b00010, 0b00010}, true
	case '5':
		return {0b11111, 0b10000, 0b11110, 0b00001, 0b00001, 0b10001, 0b01110}, true
	case '6':
		return {0b00110, 0b01000, 0b10000, 0b11110, 0b10001, 0b10001, 0b01110}, true
	case '7':
		return {0b11111, 0b00001, 0b00010, 0b00100, 0b01000, 0b01000, 0b01000}, true
	case '8':
		return {0b01110, 0b10001, 0b10001, 0b01110, 0b10001, 0b10001, 0b01110}, true
	case '9':
		return {0b01110, 0b10001, 0b10001, 0b01111, 0b00001, 0b00010, 0b01100}, true
	case '/':
		return {0b00000, 0b00001, 0b00010, 0b00100, 0b01000, 0b10000, 0b00000}, true
	case '-':
		return {0b00000, 0b00000, 0b00000, 0b11111, 0b00000, 0b00000, 0b00000}, true
	case 'z':
		return {0b00000, 0b00000, 0b11111, 0b00010, 0b00100, 0b01000, 0b11111}, true
	case 'w':
		return {0b00000, 0b00000, 0b10001, 0b10001, 0b10101, 0b10101, 0b01010}, true
	case ' ':
		return {}, true
	}
	return {}, false
}

// The size of `text` drawn with dots `dot` pixels wide, from the left edge
// of its first glyph to the right edge of its last.
@(private)
text_size :: proc(text: string, dot: f32) -> [2]f32 {
	glyphs := 0
	for c_ in text {
		if _, ok := glyph(c_); ok {
			glyphs += 1
		}
	}
	width := f32(0.0) if glyphs == 0 else (f32(glyphs) - 1.0) * ADVANCE + f32(GLYPH_WIDTH)
	return {width * dot, f32(GLYPH_HEIGHT) * dot}
}

// Draws `text` with its top-left corner at `at`, with dots `dot` pixels
// wide, in `color`. Leaves out the characters the font lacks.
@(private)
text :: proc(quads: ^Quads, at: [2]f32, dot: f32, text: string, color: mln_plugin.Color) {
	lit :: proc(bits_, column: u8) -> bool {
		return bits_ & (1 << (GLYPH_WIDTH - 1 - column)) != 0
	}
	index := 0
	for c_ in text {
		rows := glyph(c_) or_continue
		left := at.x + f32(index) * ADVANCE * dot
		index += 1
		for bits_, row in rows {
			top := at.y + f32(row) * dot
			// Each run of dots in a row is one quad.
			column := u8(0)
			for column < GLYPH_WIDTH {
				if !lit(bits_, column) {
					column += 1
					continue
				}
				start := column
				for column < GLYPH_WIDTH && lit(bits_, column) {
					column += 1
				}
				min_ := [2]f32{left + f32(start) * dot, top}
				max_ := [2]f32{left + f32(column) * dot, top + dot}
				quads_rect(quads, min_, max_, color)
			}
		}
	}
}
