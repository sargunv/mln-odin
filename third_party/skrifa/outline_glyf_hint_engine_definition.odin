package mln_third_party_skrifa

// Defining and using functions and instructions.
//
// Implements 5 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#defining-and-using-functions-and-instructions>

import "mln:support"
import read_fonts "mln:third_party/read_fonts"

// [Functions|Instructions] may not exceed 64K in size.
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#function-definition>
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#instruction-definition>
@(private)
MAX_DEFINITION_SIZE :: int(max(u16))

// Function definition.
//
// FDEF[] (0x2C)
//
// Pops: f: function identifier number
//
// Marks the start of a function definition. The argument f is a number
// that uniquely identifies this function. A function definition can
// appear only in the Font Program or the CVT program; attempts to invoke
// the FDEF instruction within a glyph program will result in an error.
// Functions may not exceed 64K in size.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#function-definition>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3496>
@(private)
engine_op_fdef :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	f := value_stack_pop(&self.value_stack) or_return
	return engine_do_def(self, .Function, f)
}

// End function definition.
//
// ENDF[] (0x2D)
//
// Marks the end of a function definition or an instruction definition.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#end-function-definition>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3578>
@(private)
engine_op_endf :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return program_state_leave(&self.program)
}

// Call function.
//
// CALL[] (0x2B)
//
// Pops: f: function identifier number
//
// Calls the function identified by the number f.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#call-function>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3623>
@(private)
engine_op_call :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	f := value_stack_pop(&self.value_stack) or_return
	return engine_do_call(self, .Function, 1, f)
}

// Loop and call function.
//
// LOOPCALL[] (0x2a)
//
// Pops: f: function identifier number
//       count: number of times to call the function
//
// Calls the function f, count number of times.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#loop-and-call-function>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3704>
@(private)
engine_op_loopcall :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	f := value_stack_pop(&self.value_stack) or_return
	count := value_stack_pop(&self.value_stack) or_return
	if count > 0 {
		work_budget_doing_loop_call(&self.work_budget, int(count)) or_return
		return engine_do_call(self, .Function, u32(count), f)
	}
	return nil
}

// Instruction definition.
//
// IDEF[] (0x89)
//
// Pops: opcode
//
// Begins the definition of an instruction. The instruction definition
// terminates when at ENDF, which is encountered in the instruction
// stream. Subsequent executions of the opcode popped will be directed
// to the contents of this instruction definition (IDEF). IDEFs must be
// defined in the Font Program or the CVT Program; attempts to invoke the
// IDEF instruction within a glyph program will result in an error. An
// IDEF affects only undefined opcodes. If the opcode in question is
// already defined, the interpreter will ignore the IDEF. This is to be
// used as a patching mechanism for future instructions. Instructions
// may not exceed 64K in size.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#instruction-definition>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3788>
@(private)
engine_op_idef :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	opcode := value_stack_pop(&self.value_stack) or_return
	return engine_do_def(self, .Instruction, opcode)
}

// Catch all for unhandled opcodes which will attempt to dispatch to a
// user defined instruction.
@(private)
engine_op_unknown :: proc(self: ^Engine, opcode: u8) -> read_fonts.Hint_Error_Kind {
	return engine_do_call(self, .Instruction, 1, i32(opcode))
}

// Common code for FDEF and IDEF.
@(private = "file")
engine_do_def :: proc(self: ^Engine, kind: Def_Kind, key: i32) -> read_fonts.Hint_Error_Kind {
	if self.program.initial == .Glyph {
		return read_fonts.Hint_Error_Kind_Definition_In_Glyph_Program{}
	}
	defs := &self.definitions.functions if kind == .Function else &self.definitions.instructions
	def := definition_map_allocate(defs, key) or_return
	start := self.program.decoder.pc
	for {
		ins, decode_err := read_fonts.decoder_decode(&self.program.decoder) or_break
		read_fonts.hint_error_kind_from_decode_error(decode_err) or_return
		#partial switch ins.opcode {
		case .FDEF, .IDEF:
			return read_fonts.Hint_Error_Kind_Nested_Definition{}
		case .ENDF:
			range := support.Range(int){start, ins.pc + 1}
			if self.graphics.is_pedantic && range.end - range.start > MAX_DEFINITION_SIZE {
				def^ = {}
				return read_fonts.Hint_Error_Kind_Definition_Too_Large{}
			}
			def^ = definition_make(self.program.current, range, key)
			return nil
		}
	}
	return read_fonts.Hint_Error_Kind_Unexpected_End_Of_Bytecode{}
}

// Common code for CALL, LOOPCALL and unknown opcode handling.
@(private = "file")
engine_do_call :: proc(self: ^Engine, kind: Def_Kind, count: u32, key: i32) -> read_fonts.Hint_Error_Kind {
	if count == 0 {
		return nil
	}
	def: ^Definition
	err: read_fonts.Hint_Error_Kind
	switch kind {
	case .Function:
		def, err = definition_map_get(&self.definitions.functions, key)
	case .Instruction:
		def, err = definition_map_get(&self.definitions.instructions, key)
		// Remap an invalid definition error to unhandled opcode
		if opcode, ok := err.(read_fonts.Hint_Error_Kind_Invalid_Definition); ok {
			err = read_fonts.Hint_Error_Kind_Unhandled_Opcode(read_fonts.Opcode(u8(opcode)))
		}
	}
	if err != nil {
		return err
	}
	return program_state_enter(&self.program, def^, count)
}

@(private = "file")
Def_Kind :: enum u8 {
	Function,
	Instruction,
}
