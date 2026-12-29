package mln_third_party_read_fonts

// TrueType bytecode decoder.

import "core:strings"

// An error returned by `decoder_decode` if the end of the bytecode
// stream is reached unexpectedly.
Decode_Error :: enum u8 {
	None,
	Invalid,
}

// Writes the error's message, and nothing for `.None`.
decode_error_format :: proc(b: ^strings.Builder, err: Decode_Error) {
	if err == .None {
		return
	}
	strings.write_string(b, "unexpected end of bytecode")
}

// Decodes instructions from TrueType bytecode.
Decoder :: struct {
	// The bytecode for the program.
	bytecode: []u8, // Borrowed: valid until the bytecode is freed.
	// The "program counter" or current offset into the bytecode.
	pc:       int,
}

// Decodes the next instruction.
//
// Returns `ok = false` at the end of the bytecode stream; otherwise the
// instruction, or `err` when its operands run past the end. An error leaves
// `pc` where it was.
decoder_decode :: proc "contextless" (self: ^Decoder) -> (instruction: Instruction, err: Decode_Error, ok: bool) {
	// A negative offset is past the end.
	if self.pc < 0 || self.pc >= len(self.bytecode) {
		return {}, .None, false
	}
	opcode := Opcode(self.bytecode[self.pc])
	instruction, err = decoder_decode_inner(self, opcode)
	return instruction, err, true
}

@(private = "file")
decoder_decode_inner :: proc "contextless" (
	self: ^Decoder,
	opcode: Opcode,
) -> (
	instruction: Instruction,
	err: Decode_Error,
) {
	size := int(opcode_len(opcode))
	count_len := 0
	// If the opcode length is negative the next byte contains the number
	// of inline operands and |opcode_len| is the size of each operand.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L7046>
	if size < 0 {
		if self.pc + 1 >= len(self.bytecode) {
			return {}, .Invalid
		}
		size = -size * int(self.bytecode[self.pc + 1]) + 2
		count_len = 1
	}
	pc := self.pc
	next_pc := pc + size
	// Skip opcode and potential inline operand count byte.
	inline_start := pc + 1 + count_len
	inline_operands: Inline_Operands
	if next_pc > inline_start {
		if next_pc > len(self.bytecode) {
			return {}, .Invalid
		}
		inline_operands = {
			bytes    = self.bytecode[inline_start:next_pc],
			is_words = opcode_is_push_words(opcode),
		}
	}
	self.pc = next_pc
	return {opcode = opcode, inline_operands = inline_operands, pc = pc}, .None
}

// Iterates over the instructions from a program counter.
Decode_All_Iter :: struct {
	decoder: Decoder,
}

// Returns an iterator that yields all instructions in the given bytecode
// starting at the specified program counter.
decode_all :: proc "contextless" (bytecode: []u8, pc: int) -> Decode_All_Iter {
	return {decoder = {bytecode = bytecode, pc = pc}}
}

// The next instruction, or its decode error; `ok = false` at the end. After an
// error, it yields the same error again.
decode_all_next :: proc "contextless" (
	it: ^Decode_All_Iter,
) -> (
	instruction: Instruction,
	err: Decode_Error,
	ok: bool,
) {
	return decoder_decode(&it.decoder)
}
