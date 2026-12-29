package mln_third_party_skrifa

// Managing the flow of control.
//
// Implements 6 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#managing-the-flow-of-control>

import read_fonts "mln:third_party/read_fonts"

// If test.
//
// IF[] (0x58)
//
// Pops: e: stack element
//
// Tests the element popped off the stack: if it is zero (FALSE), the
// instruction pointer is jumped to the next ELSE or EIF instruction
// in the instruction stream. If the element at the top of the stack is
// nonzero (TRUE), the next instruction in the instruction stream is
// executed. Execution continues until an ELSE instruction is encountered
// or an EIF instruction ends the IF. If an else statement is found before
// the EIF, the instruction pointer is moved to the EIF statement.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#if-test>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3334>
@(private)
engine_op_if :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	if (value_stack_pop(&self.value_stack) or_return) != 0 {
		return nil
	}
	// The condition variable is false so we jump to the next
	// ELSE or EIF but we have to skip intermediate IF/ELSE/EIF
	// instructions.
	nest_depth := 1
	out := false
	for !out {
		opcode := engine_decode_next_opcode(self) or_return
		work_budget_skipping_instruction(&self.work_budget) or_return
		#partial switch opcode {
		case .IF:
			nest_depth += 1
		case .ELSE:
			out = nest_depth == 1
		case .EIF:
			nest_depth -= 1
			out = nest_depth == 0
		}
	}
	return nil
}

// Else.
//
// ELSE[] (0x1B)
//
// Marks the start of the sequence of instructions that are to be executed
// if an IF instruction encounters a FALSE value on the stack. This
// sequence of instructions is terminated with an EIF instruction.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#else>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3378>
@(private)
engine_op_else :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	nest_depth := 1
	for nest_depth != 0 {
		opcode := engine_decode_next_opcode(self) or_return
		work_budget_skipping_instruction(&self.work_budget) or_return
		#partial switch opcode {
		case .IF:
			nest_depth += 1
		case .EIF:
			nest_depth -= 1
		}
	}
	return nil
}

// End if.
//
// EIF[] (0x59)
//
// Marks the end of an IF[] instruction.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#end-if>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3411>
@(private)
engine_op_eif :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	// Nothing
	return nil
}

// Jump relative on true.
//
// JROT[] (0x78)
//
// Pops: e: stack element
//       offset: number of bytes to move the instruction pointer
//
// Pops and tests the element value, and then pops the offset. If the
// element value is non-zero (TRUE), the signed offset will be added
// to the instruction pointer and execution will be resumed at the address
// obtained. Otherwise, the jump is not taken and the next instruction in
// the instruction stream is executed. The jump is relative to the position
// of the instruction itself. That is, the instruction pointer is still
// pointing at the JROT[ ] instruction when offset is added to obtain the
// new address.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#jump-relative-on-true>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3459>
@(private)
engine_op_jrot :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	e := value_stack_pop(&self.value_stack) or_return
	return engine_do_jump(self, e != 0)
}

// Jump.
//
// JMPR[] (0x1C)
//
// Pops: offset: number of bytes to move the instruction pointer
//
// The signed offset is added to the instruction pointer and execution
// is resumed at the new location in the instruction steam. The jump is
// relative to the position of the instruction itself. That is, the
// instruction pointer is still pointing at the JROT[] instruction when
// offset is added to obtain the new address.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#jump>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3424>
@(private)
engine_op_jmpr :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return engine_do_jump(self, true)
}

// Jump relative on false.
//
// JROF[] (0x78)
//
// Pops: e: stack element
//       offset: number of bytes to move the instruction pointer
//
// Pops and tests the element value, and then pops the offset. If the element
// value is zero (FALSE), the signed offset will be added to the instruction
// pointer and execution will be resumed at the address obtained. Otherwise, the
// jump is not taken and the next instruction in the instruction stream is
// executed. The jump is relative to the position of the instruction itself.
// That is, the instruction pointer is still pointing at the JROF[ ] instruction
// when the offset is added to obtain the new address.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#jump-relative-on-false>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3474>
@(private)
engine_op_jrof :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	e := value_stack_pop(&self.value_stack) or_return
	return engine_do_jump(self, e == 0)
}

// Common code for jump instructions.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3424>
@(private = "file")
engine_do_jump :: proc(self: ^Engine, test: bool) -> read_fonts.Hint_Error_Kind {
	// Offset is relative to previous jump instruction and decoder is
	// already pointing to next instruction, so subtract one
	jump_offset := (value_stack_pop(&self.value_stack) or_return) - 1
	if !test {
		return nil
	}
	if jump_offset < 0 {
		if jump_offset == -1 {
			// If the offset is -1, we'll just loop in place... forever
			return read_fonts.Hint_Error_Kind_Invalid_Jump{}
		}
		work_budget_doing_backward_jump(&self.work_budget) or_return
	}
	// The counter may become negative: the decoder reads that as past the end.
	self.program.decoder.pc += int(jump_offset)
	return nil
}

// Decodes the opcode of the next instruction, past its inline operands.
@(private = "file")
engine_decode_next_opcode :: proc(self: ^Engine) -> (opcode: read_fonts.Opcode, err: read_fonts.Hint_Error_Kind) {
	ins, decode_err, ok := read_fonts.decoder_decode(&self.program.decoder)
	if !ok {
		return {}, read_fonts.Hint_Error_Kind_Unexpected_End_Of_Bytecode{}
	}
	read_fonts.hint_error_kind_from_decode_error(decode_err) or_return
	return ins.opcode, nil
}
