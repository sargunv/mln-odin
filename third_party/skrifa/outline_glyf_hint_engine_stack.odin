package mln_third_party_skrifa

// Managing the stack and pushing data onto the interpreter stack.
//
// Implements 26 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#managing-the-stack>
// and <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#pushing-data-onto-the-interpreter-stack>

import read_fonts "mln:third_party/read_fonts"

// Duplicate top stack element.
//
// DUP[] (0x20)
//
// Pops: e
// Pushes: e, e
//
// Duplicates the element at the top of the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#duplicate-top-stack-element>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2650>
@(private)
engine_op_dup :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_dup(&self.value_stack)
}

// Pop top stack element.
//
// POP[] (0x21)
//
// Pops: e
//
// Pops the top element of the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#pop-top-stack-element>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2663>
@(private)
engine_op_pop :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	_ = value_stack_pop(&self.value_stack) or_return
	return nil
}

// Clear the entire stack.
//
// CLEAR[] (0x22)
//
// Pops: all the items on the stack
//
// Clears all elements from the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#clear-the-entire-stack>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2676>
@(private)
engine_op_clear :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	value_stack_clear(&self.value_stack)
	return nil
}

// Swap the top two elements on the stack.
//
// SWAP[] (0x23)
//
// Pops: e2, e1
// Pushes: e1, e2
//
// Swaps the top two elements of the stack making the old top element the
// second from the top and the old second element the top element.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#swap-the-top-two-elements-on-the-stack>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2689>
@(private)
engine_op_swap :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_swap(&self.value_stack)
}

// Returns the depth of the stack.
//
// DEPTH[] (0x24)
//
// Pushes: n; number of elements
//
// Pushes n, the number of elements currently in the stack onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#returns-the-depth-of-the-stack>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2707>
@(private)
engine_op_depth :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_push(&self.value_stack, i32(self.value_stack.len))
}

// Copy the indexed element to the top of the stack.
//
// CINDEX[] (0x25)
//
// Pops: k: stack element number
// Pushes: ek: indexed element
//
// Puts a copy of the kth stack element on the top of the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#copy-the-indexed-element-to-the-top-of-the-stack>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3232>
@(private)
engine_op_cindex :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_copy_index(&self.value_stack)
}

// Move the indexed element to the top of the stack.
//
// MINDEX[] (0x26)
//
// Pops: k: stack element number
// Pushes: ek: indexed element
//
// Moves the indexed element to the top of the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#move-the-indexed-element-to-the-top-of-the-stack>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3199>
@(private)
engine_op_mindex :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_move_index(&self.value_stack)
}

// Roll the top three stack elements.
//
// ROLL[] (0x8a)
//
// Pops: a, b, c (top three stack elements)
// Pushes: b, a, c (elements reordered)
//
// Performs a circular shift of the top three objects on the stack with
// the effect being to move the third element to the top of the stack
// and to move the first two elements down one position. ROLL is
// equivalent to MINDEX[] 3.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#roll-the-top-three-stack-elements>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3258>
@(private)
engine_op_roll :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	return value_stack_roll(&self.value_stack)
}

// Push data onto the interpreter stack.
//
// NPUSHB[] (0x8a)
//
// Takes n unsigned bytes from the instruction stream, where n is an
// unsigned integer in the range (0..255), and pushes them onto the stack.
// n itself is not pushed onto the stack.
//
// NPUSHW[] (0x41)
//
// Takes n 16-bit signed words from the instruction stream, where n is an
// unsigned integer in the range (0..255), and pushes them onto the stack.
// n itself is not pushed onto the stack.
//
// PUSHB[abc] (0xB0 - 0xB7)
//
// Takes the specified number of bytes from the instruction stream and
// pushes them onto the interpreter stack.
// The variables a, b, and c are binary digits representing numbers from
// 000 to 111 (0-7 in binary). Because the actual number of bytes (n) is
// from 1 to 8, 1 is automatically added to the ABC figure to obtain the
// actual number of bytes pushed.
//
// PUSHW[abc] (0xB8 - 0xBF)
//
// Takes the specified number of words from the instruction stream and
// pushes them onto the interpreter stack.
// The variables a, b, and c are binary digits representing numbers from
// 000 to 111 (0-7 binary). Because the actual number of bytes (n) is from
// 1 to 8, 1 is automatically added to the abc figure to obtain the actual
// number of bytes pushed.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#pushing-data-onto-the-interpreter-stack>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3858>
@(private)
engine_op_push :: proc(self: ^Engine, operands: read_fonts.Inline_Operands) -> read_fonts.Hint_Error_Kind {
	return value_stack_push_inline_operands(&self.value_stack, operands)
}
