package mln_third_party_skrifa

// Logical functions.
//
// Implements 11 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#logical-functions>

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Less than.
//
// LT[] (0x50)
//
// Pops: e1, e2
// Pushes: Boolean value
//
// First pops e2, then pops e1 off the stack and compares them: if e1 is
// less than e2, 1, signifying TRUE, is pushed onto the stack. If e1 is
// not less than e2, 0, signifying FALSE, is placed onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#less-than>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2721>
@(private)
engine_op_lt :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return i32(a < b), nil
		},
	)
}

// Less than or equal.
//
// LTEQ[] (0x51)
//
// Pops: e1, e2
// Pushes: Boolean value
//
// Pops e2 and e1 off the stack and compares them. If e1 is less than or
// equal to e2, 1, signifying TRUE, is pushed onto the stack. If e1 is
// not less than or equal to e2, 0, signifying FALSE, is placed onto the
// stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#less-than-or-equal>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2734>
@(private)
engine_op_lteq :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return i32(a <= b), nil
		},
	)
}

// Greater than.
//
// GT[] (0x52)
//
// Pops: e1, e2
// Pushes: Boolean value
//
// First pops e2 then pops e1 off the stack and compares them. If e1 is
// greater than e2, 1, signifying TRUE, is pushed onto the stack. If e1
// is not greater than e2, 0, signifying FALSE, is placed onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#greater-than>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2747>
@(private)
engine_op_gt :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return i32(a > b), nil
		},
	)
}

// Greater than or equal.
//
// GTEQ[] (0x53)
//
// Pops: e1, e2
// Pushes: Boolean value
//
// Pops e1 and e2 off the stack and compares them. If e1 is greater than
// or equal to e2, 1, signifying TRUE, is pushed onto the stack. If e1
// is not greater than or equal to e2, 0, signifying FALSE, is placed
// onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#greater-than-or-equal>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2760>
@(private)
engine_op_gteq :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return i32(a >= b), nil
		},
	)
}

// Equal.
//
// EQ[] (0x54)
//
// Pops: e1, e2
// Pushes: Boolean value
//
// Pops e1 and e2 off the stack and compares them. If they are equal, 1,
// signifying TRUE is pushed onto the stack. If they are not equal, 0,
// signifying FALSE is placed onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#equal>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2773>
@(private)
engine_op_eq :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return i32(a == b), nil
		},
	)
}

// Not equal.
//
// NEQ[] (0x55)
//
// Pops: e1, e2
// Pushes: Boolean value
//
// Pops e1 and e2 from the stack and compares them. If they are not equal,
// 1, signifying TRUE, is pushed onto the stack. If they are equal, 0,
// signifying FALSE, is placed on the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#not-equal>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2786>
@(private)
engine_op_neq :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return i32(a != b), nil
		},
	)
}

// Odd.
//
// ODD[] (0x56)
//
// Pops: e1
// Pushes: Boolean value
//
// Tests whether the number at the top of the stack is odd. Pops e1 from
// the stack and rounds it as specified by the round_state before testing
// it. After the value is rounded, it is shifted from a fixed point value
// to an integer value (any fractional values are ignored). If the integer
// value is odd, one, signifying TRUE, is pushed onto the stack. If it is
// even, zero, signifying FALSE is placed onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#odd>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/47d80cf27b05d1062fbe5d3d368c1bac7ff1a20c/src/truetype/ttinterp.c#L2567>
@(private)
engine_op_odd :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_unary(
		&self.value_stack,
		proc(e1: i32, round_state: Round_State) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			rounded := round_state_round(round_state, font_types.F26_Dot6(e1))
			return i32(i32(rounded) & 64 == 64), nil
		},
		self.graphics.round_state,
	)
}

// Even.
//
// EVEN[] (0x57)
//
// Pops: e1
// Pushes: Boolean value
//
// Tests whether the number at the top of the stack is even. Pops e1 off
// the stack and rounds it as specified by the round_state before testing
// it. If the rounded number is even, one, signifying TRUE, is pushed onto
// the stack if it is odd, zero, signifying FALSE, is placed onto the
// stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#even>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/47d80cf27b05d1062fbe5d3d368c1bac7ff1a20c/src/truetype/ttinterp.c#L2581>
@(private)
engine_op_even :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_unary(
		&self.value_stack,
		proc(e1: i32, round_state: Round_State) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			rounded := round_state_round(round_state, font_types.F26_Dot6(e1))
			return i32(i32(rounded) & 64 == 0), nil
		},
		self.graphics.round_state,
	)
}

// Logical and.
//
// AND[] (0x5A)
//
// Pops: e1, e2
// Pushes: Boolean value
//
// Pops e1 and e2 off the stack and pushes onto the stack the result of a
// logical and of the two elements. Zero is returned if either or both of
// the elements are FALSE (have the value zero). One is returned if both
// elements are TRUE (have a non zero value).
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#logical-and>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2827>
@(private)
engine_op_and :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return i32(a != 0 && b != 0), nil
		},
	)
}

// Logical or.
//
// OR[] (0x5B)
//
// Pops: e1, e2
// Pushes: Boolean value
//
// Pops e1 and e2 off the stack and pushes onto the stack the result of a
// logical or operation between the two elements. Zero is returned if both
// of the elements are FALSE. One is returned if either one or both of the
// elements are TRUE (has a nonzero value).
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#logical-or>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2840>
@(private)
engine_op_or :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_binary(
		&self.value_stack,
		proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
			return i32(a != 0 || b != 0), nil
		},
	)
}

// Logical not.
//
// NOT[] (0x5C)
//
// Pops: e
// Pushes: (not e): logical negation of e
//
// Pops e off the stack and returns the result of a logical NOT operation
// performed on e. If originally zero, one is pushed onto the stack if
// originally nonzero, zero is pushed onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#logical-not>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2853>
@(private)
engine_op_not :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_apply_unary(&self.value_stack, proc(e: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
		return i32(e == 0), nil
	})
}
