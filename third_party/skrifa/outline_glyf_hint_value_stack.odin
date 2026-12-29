package mln_third_party_skrifa

// Value stack for TrueType interpreter.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Value stack for the TrueType interpreter.
//
// This uses a slice as the backing store rather than a `[dynamic]` array to
// enable support for allocation from user buffers.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#managing-the-stack>
@(private)
Value_Stack :: struct {
	values:      []i32, // Borrowed: valid until the program ends.
	len:         int,
	is_pedantic: bool,
}

// This is used in tests and also useful for tracing.
//
// Borrowed: valid until the stack changes.
@(private)
value_stack_values :: proc(self: ^Value_Stack) -> []i32 {
	return self.values[:self.len]
}

@(private)
value_stack_push :: proc(self: ^Value_Stack, value: i32) -> read_fonts.Hint_Error_Kind {
	if self.len >= len(self.values) {
		return read_fonts.Hint_Error_Kind_Value_Stack_Overflow{}
	}
	self.values[self.len] = value
	self.len += 1
	return nil
}

// Pushes values that have been decoded from the instruction stream
// onto the stack.
//
// Implements the PUSHB[], PUSHW[], NPUSHB[] and NPUSHW[] instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#pushing-data-onto-the-interpreter-stack>
@(private)
value_stack_push_inline_operands :: proc(
	self: ^Value_Stack,
	operands: read_fonts.Inline_Operands,
) -> read_fonts.Hint_Error_Kind {
	push_count := read_fonts.inline_operands_len(operands)
	stack_base := self.len
	if stack_base + push_count > len(self.values) {
		return read_fonts.Hint_Error_Kind_Value_Stack_Overflow{}
	}
	values := read_fonts.inline_operands_values(operands)
	for &stack_value in self.values[stack_base:][:push_count] {
		stack_value = read_fonts.inline_operands_values_next(&values) or_break
	}
	self.len += push_count
	return nil
}

// The top value; `ok` is false on an empty stack.
@(private)
value_stack_peek :: proc(self: ^Value_Stack) -> (value: i32, ok: bool) {
	if self.len > 0 {
		return self.values[self.len - 1], true
	}
	return 0, false
}

// Pops a value from the stack.
//
// Implements the POP[] instruction.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#pop-top-stack-element>
@(private)
value_stack_pop :: proc(self: ^Value_Stack) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
	if top, ok := value_stack_peek(self); ok {
		self.len -= 1
		return top, nil
	}
	if self.is_pedantic {
		return 0, read_fonts.Hint_Error_Kind_Value_Stack_Underflow{}
	}
	return 0, nil
}

// Convenience method for instructions that expect values in 26.6 format.
@(private)
value_stack_pop_f26dot6 :: proc(self: ^Value_Stack) -> (value: font_types.F26_Dot6, err: read_fonts.Hint_Error_Kind) {
	popped := value_stack_pop(self) or_return
	return font_types.F26_Dot6(popped), nil
}

// Convenience method for instructions that pop values that are used as an
// index.
//
// A negative value stays negative: whatever takes the index treats it as out of
// bounds.
@(private)
value_stack_pop_usize :: proc(self: ^Value_Stack) -> (value: int, err: read_fonts.Hint_Error_Kind) {
	popped := value_stack_pop(self) or_return
	return int(popped), nil
}

// Convenience method for popping a value intended as a count.
//
// When a negative value is encountered, returns an error in pedantic mode
// or 0 otherwise.
@(private)
value_stack_pop_count_checked :: proc(self: ^Value_Stack) -> (value: int, err: read_fonts.Hint_Error_Kind) {
	popped := value_stack_pop(self) or_return
	if popped < 0 && self.is_pedantic {
		return 0, read_fonts.Hint_Error_Kind_Invalid_Stack_Value(popped)
	}
	return int(max(popped, 0)), nil
}

// Applies a unary operation.
//
// Pops `a` from the stack and pushes `op(a)`, or `op(a, data)`.
@(private)
value_stack_apply_unary :: proc {
	value_stack_apply_unary_plain,
	value_stack_apply_unary_data,
}

@(private = "file")
value_stack_apply_unary_plain :: proc(
	self: ^Value_Stack,
	$op: proc(a: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind),
) -> read_fonts.Hint_Error_Kind {
	a := value_stack_pop(self) or_return
	value := op(a) or_return
	return value_stack_push(self, value)
}

@(private = "file")
value_stack_apply_unary_data :: proc(
	self: ^Value_Stack,
	$op: proc(a: i32, data: $D) -> (value: i32, err: read_fonts.Hint_Error_Kind),
	data: D,
) -> read_fonts.Hint_Error_Kind {
	a := value_stack_pop(self) or_return
	value := op(a, data) or_return
	return value_stack_push(self, value)
}

// Applies a binary operation.
//
// Pops `b` and `a` from the stack and pushes `op(a, b)`.
@(private)
value_stack_apply_binary :: proc(
	self: ^Value_Stack,
	$op: proc(a, b: i32) -> (value: i32, err: read_fonts.Hint_Error_Kind),
) -> read_fonts.Hint_Error_Kind {
	b := value_stack_pop(self) or_return
	a := value_stack_pop(self) or_return
	value := op(a, b) or_return
	return value_stack_push(self, value)
}

// Clear the entire stack.
//
// Implements the CLEAR[] instruction.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#clear-the-entire-stack>
@(private)
value_stack_clear :: proc(self: ^Value_Stack) {
	self.len = 0
}

// Duplicate top stack element.
//
// Implements the DUP[] instruction.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#duplicate-top-stack-element>
@(private)
value_stack_dup :: proc(self: ^Value_Stack) -> read_fonts.Hint_Error_Kind {
	value, ok := value_stack_peek(self)
	if !ok && self.is_pedantic {
		return read_fonts.Hint_Error_Kind_Value_Stack_Underflow{}
	}
	return value_stack_push(self, value)
}

// Swap the top two elements on the stack.
//
// Implements the SWAP[] instruction.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#swap-the-top-two-elements-on-the-stack>
@(private)
value_stack_swap :: proc(self: ^Value_Stack) -> read_fonts.Hint_Error_Kind {
	a := value_stack_pop(self) or_return
	b := value_stack_pop(self) or_return
	value_stack_push(self, a) or_return
	return value_stack_push(self, b)
}

// Copy the indexed element to the top of the stack.
//
// Implements the CINDEX[] instruction.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#copy-the-indexed-element-to-the-top-of-the-stack>
@(private)
value_stack_copy_index :: proc(self: ^Value_Stack) -> read_fonts.Hint_Error_Kind {
	if self.len == 0 {
		return read_fonts.Hint_Error_Kind_Value_Stack_Underflow{}
	}
	top_ix := self.len - 1
	index := int(self.values[top_ix])
	// A negative index is past the bottom of the stack.
	if index < 0 || index > top_ix {
		return read_fonts.Hint_Error_Kind_Value_Stack_Underflow{}
	}
	self.values[top_ix] = self.values[top_ix - index]
	return nil
}

// Moves the indexed element to the top of the stack.
//
// Implements the MINDEX[] instruction.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#move-the-indexed-element-to-the-top-of-the-stack>
@(private)
value_stack_move_index :: proc(self: ^Value_Stack) -> read_fonts.Hint_Error_Kind {
	if self.len == 0 {
		return read_fonts.Hint_Error_Kind_Value_Stack_Underflow{}
	}
	top_ix := self.len - 1
	index := int(self.values[top_ix])
	// A negative index is past the bottom of the stack.
	if top_ix == 0 || index < 0 || index > top_ix {
		return read_fonts.Hint_Error_Kind_Value_Stack_Underflow{}
	}
	element_ix := top_ix - index
	value := self.values[element_ix]
	copy(self.values[element_ix:], self.values[element_ix + 1:self.len])
	self.values[top_ix - 1] = value
	self.len -= 1
	return nil
}

// Roll the top three stack elements.
//
// Implements the ROLL[] instruction.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#roll-the-top-three-stack-elements>
@(private)
value_stack_roll :: proc(self: ^Value_Stack) -> read_fonts.Hint_Error_Kind {
	a := value_stack_pop(self) or_return
	b := value_stack_pop(self) or_return
	c := value_stack_pop(self) or_return
	value_stack_push(self, b) or_return
	value_stack_push(self, a) or_return
	return value_stack_push(self, c)
}
