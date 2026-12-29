package mln_third_party_skrifa

// Compensating for the engine characteristics (rounding).
//
// Implements 4 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#compensating-for-the-engine-characteristics>

import read_fonts "mln:third_party/read_fonts"

// Round value.
//
// ROUND[ab] (0x68 - 0x6B)
//
// Pops: n1
// Pushes: n2
//
// Rounds a value according to the state variable round_state while
// compensating for the engine. n1 is popped off the stack and,
// depending on the engine characteristics, is increased or decreased
// by a set amount. The number obtained is then rounded and pushed
// back onto the stack as n2.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#round-value>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3143>
@(private)
engine_op_round :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	// ClearType rounds to its own finer horizontal grid, which the
	// interpreter approximates by not rounding at all.
	native_cleartype_x := engine_native_cleartype_x(self)
	n1 := value_stack_pop_f26dot6(&self.value_stack) or_return
	n2 := n1 if native_cleartype_x else graphics_state_round(&self.graphics, n1)
	return value_stack_push(&self.value_stack, i32(n2))
}
