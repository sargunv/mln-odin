package mln_third_party_skrifa

// Managing the storage area.
//
// Implements 2 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#managing-the-storage-area>

import read_fonts "mln:third_party/read_fonts"

// Read store.
//
// RS[] (0x43)
//
// Pops: location: Storage Area location
// Pushes: value: Storage Area value
//
// This instruction reads a 32 bit value from the Storage Area location
// popped from the stack and pushes the value read onto the stack. It pops
// an address from the stack and pushes the value found in that Storage
// Area location to the top of the stack. The number of available storage
// locations is specified in the maxProfile table in the font file.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#read-store>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L2975>
@(private)
engine_op_rs :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	location := value_stack_pop_usize(&self.value_stack) or_return
	value, err := storage_get(&self.storage, location)
	if err != nil && self.graphics.is_pedantic {
		return err
	}
	return value_stack_push(&self.value_stack, value)
}

// Write store.
//
// WS[] (0x42)
//
// Pops: value: Storage Area value,
//       location: Storage Area location
//
// This instruction writes a 32 bit value into the storage location
// indexed by locations. It works by popping a value and then a location
// from the stack. The value is placed in the Storage Area location
// specified by that address. The number of storage locations is specified
// in the maxProfile table in the font file.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#write-store>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3000>
@(private)
engine_op_ws :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	value := value_stack_pop(&self.value_stack) or_return
	location := value_stack_pop_usize(&self.value_stack) or_return
	err := storage_set(&self.storage, location, value)
	if err != nil && self.graphics.is_pedantic {
		return err
	}
	return nil
}
