package mln_third_party_skrifa

// Control value table.

import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Backing store for the control value table.
//
// This is just a wrapper for `Overlay_Slice` that converts out of bounds
// accesses to appropriate errors.
@(private)
Cvt :: distinct Overlay_Slice

@(private)
cvt_get :: proc(self: ^Cvt, index: int) -> (value: font_types.F26_Dot6, err: read_fonts.Hint_Error_Kind) {
	bits_, ok := overlay_slice_get((^Overlay_Slice)(self), index)
	if !ok {
		return {}, read_fonts.Hint_Error_Kind_Invalid_Cvt_Index(index)
	}
	return font_types.F26_Dot6(bits_), nil
}

@(private)
cvt_set :: proc(self: ^Cvt, index: int, value: font_types.F26_Dot6) -> read_fonts.Hint_Error_Kind {
	if !overlay_slice_set((^Overlay_Slice)(self), index, i32(value)) {
		return read_fonts.Hint_Error_Kind_Invalid_Cvt_Index(index)
	}
	return nil
}

@(private)
cvt_len :: proc(self: ^Cvt) -> int {
	return overlay_slice_len((^Overlay_Slice)(self))
}
