package mln_third_party_read_fonts

// What can go wrong while executing TrueType bytecode.
//
// Nothing in this package executes bytecode. These live here because the set is
// closed by the specification rather than by any one interpreter, so an
// interpreter reports what happened in terms its caller already has, and two of
// them describe the same failure the same way.

import "core:fmt"
import "core:strings"
import font_types "mln:third_party/font_types"

// What went wrong, without the context of where.
//
// nil is success.
Hint_Error_Kind :: union {
	Hint_Error_Kind_Unexpected_End_Of_Bytecode,
	Hint_Error_Kind_Unhandled_Opcode,
	Hint_Error_Kind_Definition_In_Glyph_Program,
	Hint_Error_Kind_Nested_Definition,
	Hint_Error_Kind_Definition_Too_Large,
	Hint_Error_Kind_Too_Many_Definitions,
	Hint_Error_Kind_Invalid_Definition,
	Hint_Error_Kind_Value_Stack_Overflow,
	Hint_Error_Kind_Value_Stack_Underflow,
	Hint_Error_Kind_Call_Stack_Overflow,
	Hint_Error_Kind_Call_Stack_Underflow,
	Hint_Error_Kind_Invalid_Stack_Value,
	Hint_Error_Kind_Invalid_Point_Index,
	Hint_Error_Kind_Invalid_Point_Range,
	Hint_Error_Kind_Invalid_Contour_Index,
	Hint_Error_Kind_Invalid_Cvt_Index,
	Hint_Error_Kind_Invalid_Storage_Index,
	Hint_Error_Kind_Divide_By_Zero,
	Hint_Error_Kind_Invalid_Zone_Index,
	Hint_Error_Kind_Negative_Loop_Counter,
	Hint_Error_Kind_Invalid_Jump,
	Hint_Error_Kind_Exceeded_Execution_Budget,
}
// An instruction's operands ran past the end of the bytecode.
Hint_Error_Kind_Unexpected_End_Of_Bytecode :: struct {}
// The interpreter does not implement this instruction.
Hint_Error_Kind_Unhandled_Opcode :: distinct Opcode
// A glyph program tried to define a function or instruction, which only
// the font program may do.
Hint_Error_Kind_Definition_In_Glyph_Program :: struct {}
// A function or instruction definition began inside another.
Hint_Error_Kind_Nested_Definition :: struct {}
// A definition exceeded the maximum size of 64k.
Hint_Error_Kind_Definition_Too_Large :: struct {}
// More definitions than the interpreter has room for.
Hint_Error_Kind_Too_Many_Definitions :: struct {}
// A call referenced a definition that was never made.
Hint_Error_Kind_Invalid_Definition :: distinct int
// A push exceeded the value stack.
Hint_Error_Kind_Value_Stack_Overflow :: struct {}
// A pop found the value stack empty.
Hint_Error_Kind_Value_Stack_Underflow :: struct {}
// Calls nested deeper than the interpreter allows.
Hint_Error_Kind_Call_Stack_Overflow :: struct {}
// A return found the call stack empty.
Hint_Error_Kind_Call_Stack_Underflow :: struct {}
// The value on the stack made no sense for the instruction reading it.
Hint_Error_Kind_Invalid_Stack_Value :: distinct i32
// A point index was past the end of the zone.
Hint_Error_Kind_Invalid_Point_Index :: distinct int
// A point range ran past the end of the zone.
Hint_Error_Kind_Invalid_Point_Range :: struct {
	start: int,
	end:   int,
}
// A contour index was past the end of the glyph.
Hint_Error_Kind_Invalid_Contour_Index :: distinct int
// A control value table index was out of bounds.
Hint_Error_Kind_Invalid_Cvt_Index :: distinct int
// A storage area index was out of bounds.
Hint_Error_Kind_Invalid_Storage_Index :: distinct int
// A division had a zero divisor.
Hint_Error_Kind_Divide_By_Zero :: struct {}
// A zone index other than 0 (twilight) or 1 (glyph).
Hint_Error_Kind_Invalid_Zone_Index :: distinct i32
// An attempt to set the loop counter to a negative value.
Hint_Error_Kind_Negative_Loop_Counter :: struct {}
// A jump left the bounds of the program.
Hint_Error_Kind_Invalid_Jump :: struct {}
// The program ran longer than the interpreter's budget allows.
Hint_Error_Kind_Exceeded_Execution_Budget :: struct {}

// Writes the error's message, and nothing for nil.
hint_error_kind_format :: proc(b: ^strings.Builder, self: Hint_Error_Kind) {
	switch kind in self {
	case Hint_Error_Kind_Unexpected_End_Of_Bytecode:
		strings.write_string(b, "unexpected end of bytecode")
	case Hint_Error_Kind_Unhandled_Opcode:
		strings.write_string(b, "unhandled instruction opcode ")
		opcode_format(b, Opcode(kind))
	case Hint_Error_Kind_Definition_In_Glyph_Program:
		strings.write_string(b, "function or instruction definition present in glyph program")
	case Hint_Error_Kind_Nested_Definition:
		strings.write_string(b, "nested function or instruction definition")
	case Hint_Error_Kind_Definition_Too_Large:
		strings.write_string(b, "function or instruction definition exceeded the maximum size of 64k")
	case Hint_Error_Kind_Too_Many_Definitions:
		strings.write_string(b, "too many function or instruction definitions")
	case Hint_Error_Kind_Invalid_Definition:
		fmt.sbprintf(b, "function or instruction definition %d not found", uint(kind))
	case Hint_Error_Kind_Value_Stack_Overflow:
		strings.write_string(b, "value stack overflow")
	case Hint_Error_Kind_Value_Stack_Underflow:
		strings.write_string(b, "value stack underflow")
	case Hint_Error_Kind_Call_Stack_Overflow:
		strings.write_string(b, "call stack overflow")
	case Hint_Error_Kind_Call_Stack_Underflow:
		strings.write_string(b, "call stack underflow")
	case Hint_Error_Kind_Invalid_Stack_Value:
		fmt.sbprintf(b, "stack value %d was invalid for the current operation", i32(kind))
	case Hint_Error_Kind_Invalid_Point_Index:
		fmt.sbprintf(b, "point index %d was out of bounds", uint(kind))
	case Hint_Error_Kind_Invalid_Point_Range:
		fmt.sbprintf(b, "point range %d..%d was out of bounds", uint(kind.start), uint(kind.end))
	case Hint_Error_Kind_Invalid_Contour_Index:
		fmt.sbprintf(b, "contour index %d was out of bounds", uint(kind))
	case Hint_Error_Kind_Invalid_Cvt_Index:
		fmt.sbprintf(b, "cvt index %d was out of bounds", uint(kind))
	case Hint_Error_Kind_Invalid_Storage_Index:
		fmt.sbprintf(b, "storage area index %d was out of bounds", uint(kind))
	case Hint_Error_Kind_Divide_By_Zero:
		strings.write_string(b, "attempt to divide by 0")
	case Hint_Error_Kind_Invalid_Zone_Index:
		fmt.sbprintf(b, "zone index %d was invalid (only 0 or 1 are permitted)", i32(kind))
	case Hint_Error_Kind_Negative_Loop_Counter:
		strings.write_string(b, "attempt to set the loop counter to a negative value")
	case Hint_Error_Kind_Invalid_Jump:
		strings.write_string(b, "the target of a jump instruction was invalid")
	case Hint_Error_Kind_Exceeded_Execution_Budget:
		strings.write_string(b, "too many instructions executed")
	}
}

// A truncated instruction reads as running out of bytecode. `.None` gives nil.
hint_error_kind_from_decode_error :: proc "contextless" (err: Decode_Error) -> Hint_Error_Kind {
	if err == .None {
		return nil
	}
	return Hint_Error_Kind_Unexpected_End_Of_Bytecode{}
}

// What went wrong, and where.
//
// A proc that fails with one returns `Maybe(Hint_Error)`.
Hint_Error :: struct {
	// The program that was running.
	program:  Program,
	// The glyph being hinted, if this was a glyph program.
	glyph_id: Maybe(font_types.Glyph_Id),
	// Offset of the instruction within its program.
	pc:       int,
	// The instruction being executed, if the failure had reached one.
	opcode:   Maybe(Opcode),
	// What went wrong.
	kind:     Hint_Error_Kind,
}

// Writes the program, the glyph, the offset and the opcode, then the kind, as
// `glyf[42]@17:SVTCA[y]: attempt to divide by 0`.
hint_error_format :: proc(b: ^strings.Builder, self: Hint_Error) {
	switch self.program {
	case .Font:
		strings.write_string(b, "fpgm")
	case .Control_Value:
		strings.write_string(b, "prep")
	case .Glyph:
		strings.write_string(b, "glyf")
	}
	if glyph_id, ok := self.glyph_id.?; ok {
		fmt.sbprintf(b, "[%d]", u32(glyph_id))
	}
	opcode, colon := "", ""
	if op, ok := self.opcode.?; ok {
		opcode, colon = opcode_name(op), ":"
	}
	fmt.sbprintf(b, "@%d:%s%s ", uint(self.pc), opcode, colon)
	hint_error_kind_format(b, self.kind)
}

// A failed program is an invalid operation.
error_from_hint_error :: proc "contextless" (_: Hint_Error) -> Error {
	return .Invalid_Operation
}
