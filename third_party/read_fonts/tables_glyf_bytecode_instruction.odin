package mln_third_party_read_fonts

// Decoded representation of a TrueType instruction.

import "core:fmt"
import "core:strings"

// Decoded TrueType instruction.
Instruction :: struct {
	// Operation code.
	opcode:          Opcode,
	// Instruction operands that were decoded from the bytecode.
	inline_operands: Inline_Operands,
	// Program counter -- offset into the bytecode where this
	// instruction was decoded.
	pc:              int,
}

// Writes the opcode's name, then each operand after a space.
instruction_format :: proc(b: ^strings.Builder, self: Instruction) {
	strings.write_string(b, opcode_name(self.opcode))
	values := inline_operands_values(self.inline_operands)
	for value in inline_operands_values_next(&values) {
		fmt.sbprintf(b, " %d", value)
	}
}

// Sequence of instruction operands that are encoded directly in the bytecode.
//
// This is only used for push instructions. The zero value has no operands.
Inline_Operands :: struct {
	bytes:    []u8, // Borrowed: valid until the bytecode is freed.
	is_words: bool,
}

// Returns the number of operands.
inline_operands_len :: #force_inline proc "contextless" (self: Inline_Operands) -> int {
	if self.is_words {
		return len(self.bytes) / 2
	}
	return len(self.bytes)
}

// Returns true if there are no operands.
inline_operands_is_empty :: proc "contextless" (self: Inline_Operands) -> bool {
	return len(self.bytes) == 0
}

// Iterates over operands: the bytes, each zero-extended, then the big-endian
// words, each sign-extended. A trailing odd byte of words is skipped.
Inline_Operands_Values_Iter :: struct {
	bytes: []u8, // Borrowed: valid until the bytecode is freed.
	words: []u8, // Borrowed: valid until the bytecode is freed.
}

// Returns an iterator over the operand values.
inline_operands_values :: #force_inline proc "contextless" (self: Inline_Operands) -> Inline_Operands_Values_Iter {
	if self.is_words {
		return {words = self.bytes}
	}
	return {bytes = self.bytes}
}

// The next operand value; `ok = false` after the last.
inline_operands_values_next :: #force_inline proc "contextless" (
	it: ^Inline_Operands_Values_Iter,
) -> (
	value: i32,
	ok: bool,
) {
	if len(it.bytes) > 0 {
		value = i32(it.bytes[0])
		it.bytes = it.bytes[1:]
		return value, true
	}
	if len(it.words) >= 2 {
		word := (u16(it.words[0]) << 8) | u16(it.words[1])
		it.words = it.words[2:]
		// Double cast to ensure sign extension
		return i32(i16(word)), true
	}
	return 0, false
}

when ODIN_TEST {
	// Mock for testing inline operands.
	Mock_Inline_Operands :: struct {
		bytes:    [dynamic]u8, // Owned (the array keeps its allocator).
		is_words: bool,
	}

	// Returns memory from `allocator`; free with `mock_inline_operands_destroy`.
	mock_inline_operands_from_bytes :: proc(bytes_: []u8, allocator := context.allocator) -> Mock_Inline_Operands {
		owned := make([dynamic]u8, 0, len(bytes_), allocator)
		append(&owned, ..bytes_)
		return {bytes = owned}
	}

	// Returns memory from `allocator`; free with `mock_inline_operands_destroy`.
	mock_inline_operands_from_words :: proc(words: []i16, allocator := context.allocator) -> Mock_Inline_Operands {
		owned := make([dynamic]u8, 0, 2 * len(words), allocator)
		for word in words {
			bits := u16(word)
			append(&owned, u8(bits >> 8), u8(bits))
		}
		return {bytes = owned, is_words = true}
	}

	mock_inline_operands_operands :: proc(self: ^Mock_Inline_Operands) -> Inline_Operands {
		return {bytes = self.bytes[:], is_words = self.is_words}
	}

	// Frees the bytes.
	mock_inline_operands_destroy :: proc(self: ^Mock_Inline_Operands) {
		delete(self.bytes)
		self^ = {}
	}
}
