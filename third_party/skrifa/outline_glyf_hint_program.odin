package mln_third_party_skrifa

// TrueType program management.

import read_fonts "mln:third_party/read_fonts"

// State for managing active programs and decoding instructions.
@(private)
Program_State :: struct {
	// Bytecode for each of the three program types, indexed by `Program`.
	bytecode:   [read_fonts.Program][]u8, // Borrowed: valid until the programs end.
	// The initial program when execution begins.
	initial:    read_fonts.Program,
	// The currently active program.
	current:    read_fonts.Program,
	// Instruction decoder for the currently active program.
	decoder:    read_fonts.Decoder,
	// Tracks nested function and instruction invocations.
	call_stack: Call_Stack,
}

@(private)
program_state_make :: proc(
	font_code: []u8,
	cv_code: []u8,
	glyph_code: []u8,
	initial_program: read_fonts.Program,
) -> Program_State {
	bytecode := [read_fonts.Program][]u8 {
		.Font          = font_code,
		.Control_Value = cv_code,
		.Glyph         = glyph_code,
	}
	return {
		bytecode = bytecode,
		initial = initial_program,
		current = initial_program,
		decoder = {bytecode = bytecode[initial_program]},
	}
}

// Resets the state for execution of the given program.
@(private)
program_state_reset :: proc(self: ^Program_State, program: read_fonts.Program) {
	self.initial = program
	self.current = program
	self.decoder = {
		bytecode = self.bytecode[program],
	}
	call_stack_clear(&self.call_stack)
}

// Jumps to the code in the given definition and sets it up for
// execution `count` times.
@(private)
program_state_enter :: proc(self: ^Program_State, definition: Definition, count: u32) -> read_fonts.Hint_Error_Kind {
	program := definition_program(definition)
	call_stack_push(
		&self.call_stack,
		{caller_program = self.current, return_pc = self.decoder.pc, current_count = count, definition = definition},
	) or_return
	self.current = program
	self.decoder = {
		bytecode = self.bytecode[program],
		pc       = definition_code_range(definition).start,
	}
	return nil
}

// Leaves the code from the definition on the top of the stack.
//
// If the top call record has a loop count greater than 1, restarts
// execution from the beginning of the definition. Otherwise, resumes
// execution at the previously active definition.
@(private)
program_state_leave :: proc(self: ^Program_State) -> read_fonts.Hint_Error_Kind {
	record := call_stack_pop(&self.call_stack) or_return
	if record.current_count > 1 {
		// This is a loop call with some iterations remaining.
		record.current_count -= 1
		self.decoder.pc = definition_code_range(record.definition).start
		call_stack_push(&self.call_stack, record) or_return
	} else {
		self.current = record.caller_program
		// Reset the decoder to the calling program and program counter.
		self.decoder.bytecode = self.bytecode[record.caller_program]
		self.decoder.pc = record.return_pc
	}
	return nil
}
