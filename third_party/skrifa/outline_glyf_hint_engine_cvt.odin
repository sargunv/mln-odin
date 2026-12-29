package mln_third_party_skrifa

// Managing the control value table.
//
// Implements 3 instructions.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#managing-the-control-value-table>

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Write control value table in pixel units.
//
// WCVTP[] (0x44)
//
// Pops: value: number in pixels (F26Dot6 fixed point number),
//       location: Control Value Table location (uint32)
//
// Pops a location and a value from the stack and puts that value in the
// specified location in the Control Value Table. This instruction assumes
// the value is in pixels and not in FUnits.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#write-control-value-table-in-pixel-units>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3044>
@(private)
engine_op_wcvtp :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	value := value_stack_pop_f26dot6(&self.value_stack) or_return
	location := value_stack_pop_usize(&self.value_stack) or_return
	result := cvt_set(&self.cvt, location, value)
	if self.graphics.is_pedantic {
		return result
	}
	return nil
}

// Write control value table in font units.
//
// WCVTF[] (0x70)
//
// Pops: value: number in pixels (F26Dot6 fixed point number),
//       location: Control Value Table location (uint32)
//
// Pops a location and a value from the stack and puts the specified
// value in the specified address in the Control Value Table. This
// instruction assumes the value is expressed in FUnits and not pixels.
// The value is scaled before being written to the table.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#write-control-value-table-in-funits>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3067>
@(private)
engine_op_wcvtf :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	value := value_stack_pop(&self.value_stack) or_return
	location := value_stack_pop_usize(&self.value_stack) or_return
	result := cvt_set(&self.cvt, location, font_types.F26_Dot6(mul(value, self.graphics.scale)))
	if self.graphics.is_pedantic {
		return result
	}
	return nil
}

// Read control value table.
//
// RCVT[] (0x45)
//
// Pops: location: CVT entry number
// Pushes: value: CVT value (F26Dot6)
//
// Pops a location from the stack and pushes the value in the location
// specified in the Control Value Table onto the stack.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/tt_instructions#read-control-value-table>
// and <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttinterp.c#L3090>
@(private)
engine_op_rcvt :: proc(self: ^Engine) -> read_fonts.Hint_Error_Kind {
	location := int(value_stack_pop(&self.value_stack) or_return)
	value, err := cvt_get(&self.cvt, location)
	if err != nil && self.graphics.is_pedantic {
		return err
	}
	// A failed read has given zero.
	return value_stack_push(&self.value_stack, i32(value))
}
