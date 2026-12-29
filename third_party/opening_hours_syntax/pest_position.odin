package mln_third_party_opening_hours_syntax

import "core:unicode/utf8"

// A position in the parsed input.
Position :: struct {
	input: string, // Borrowed: valid while the parsed input lives.
	pos:   int, // a byte offset at a UTF-8 boundary, 0 ..= len(input)
}

// `pos` must be a UTF-8 boundary of `input` or its end.
@(private)
position_make_internal :: proc(input: string, pos: int) -> Position {
	assert(pos >= 0 && pos <= len(input) && (pos == len(input) || utf8.rune_start(input[pos])))
	return {input, pos}
}

// `ok` is false when `pos` is not a UTF-8 boundary of `input` or its end.
//
//	heart := "💖"
//	position_make(heart, 1) // false
//	position_make(heart, len(heart)) // true
position_make :: proc(input: string, pos: int) -> (Position, bool) {
	if pos < 0 || pos > len(input) || (pos < len(input) && !utf8.rune_start(input[pos])) {
		return {}, false
	}
	return {input, pos}, true
}

position_from_start :: proc(input: string) -> Position {
	return {input, 0}
}

// The line and column of the position, both from 1. A column is a character; a
// line ends at `\n`, with or without a `\r` before it. Takes time in proportion
// to the position.
position_line_col :: proc(self: Position) -> (line: int, col: int) {
	if self.pos > len(self.input) {
		return 1, 1
	}
	pos := self.pos
	slice := self.input[:pos]
	next := 0

	line, col = 1, 1

	for pos != 0 {
		if next >= len(slice) {
			break
		}
		c, width := utf8.decode_rune_in_string(slice[next:])
		next += width
		switch c {
		case '\r':
			if next < len(slice) && slice[next] == '\n' {
				next += 1

				if pos == 1 {
					pos -= 1
				} else {
					pos -= 2
				}

				line, col = line + 1, 1
			} else {
				pos -= 1
				col = col + 1
			}
		case '\n':
			pos -= 1
			line, col = line + 1, 1
		case:
			pos -= width
			col = col + 1
		}
	}

	return
}

// The line of the input that contains the position, with its line break. It is
// a part of the input, not a copy.
position_line_of :: proc(self: Position) -> string {
	if self.pos > len(self.input) {
		return ""
	}
	return self.input[position_find_line_start(self):position_find_line_end(self)]
}

@(private)
position_find_line_start :: proc(self: Position) -> int {
	if len(self.input) == 0 {
		return 0
	}
	for i := self.pos - 1; i >= 0; i -= 1 {
		if self.input[i] == '\n' {
			return i + 1
		}
	}
	return 0
}

@(private)
position_find_line_end :: proc(self: Position) -> int {
	if len(self.input) == 0 {
		return 0
	}
	if self.pos == len(self.input) - 1 {
		return len(self.input)
	}
	for i := self.pos; i < len(self.input); i += 1 {
		if self.input[i] == '\n' {
			return i + 1
		}
	}
	return len(self.input)
}

// Whether the character at the position is `c_`.
@(private)
position_match_char :: proc(self: Position, c_: rune) -> bool {
	if self.pos >= len(self.input) {
		return false
	}
	cc, _ := utf8.decode_rune_in_string(self.input[self.pos:])
	return c_ == cc
}
