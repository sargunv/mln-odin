package mln_third_party_skrifa

// Tracking function call state.

import read_fonts "mln:third_party/read_fonts"

// FreeType provides a call stack with a depth of 32.
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L502>
@(private)
MAX_DEPTH :: 32

// Record of an active invocation of a function or instruction
// definition.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.h#L90>
@(private)
Call_Record :: struct {
	caller_program: read_fonts.Program,
	return_pc:      int,
	current_count:  u32,
	definition:     Definition,
}

// Tracker for nested active function or instruction calls.
//
// The zero value is an empty stack.
@(private)
Call_Stack :: struct {
	records: [MAX_DEPTH]Call_Record,
	len:     int,
}

@(private)
call_stack_clear :: proc(self: ^Call_Stack) {
	self.len = 0
}

@(private)
call_stack_push :: proc(self: ^Call_Stack, record: Call_Record) -> read_fonts.Hint_Error_Kind {
	if self.len >= len(self.records) {
		return read_fonts.Hint_Error_Kind_Call_Stack_Overflow{}
	}
	self.records[self.len] = record
	self.len += 1
	return nil
}

// The top record, nil for an empty stack. Borrowed: valid until the stack
// changes.
@(private)
call_stack_peek :: proc(self: ^Call_Stack) -> ^Call_Record {
	if self.len == 0 {
		return nil
	}
	return &self.records[self.len - 1]
}

@(private)
call_stack_pop :: proc(self: ^Call_Stack) -> (record: Call_Record, err: read_fonts.Hint_Error_Kind) {
	top := call_stack_peek(self)
	if top == nil {
		return {}, read_fonts.Hint_Error_Kind_Call_Stack_Underflow{}
	}
	self.len -= 1
	return top^, nil
}
