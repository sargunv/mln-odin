package mln_third_party_font_types

// 16-bit signed and unsigned font-units.

import "core:fmt"
import "core:strings"

// 16-bit signed quantity in font design units.
F_Word :: distinct i16

// 16-bit unsigned quantity in font design units.
Uf_Word :: distinct u16

// Applies an item variation delta, returning the varied value as a
// single precision floating point number.
//
// A delta for a font unit valued target is already in font units, so
// the accumulated 48.16 delta applies unscaled. The result is
// intentionally not rounded back to an integer.
f_word_apply_delta :: #force_inline proc(self: F_Word, delta: F48_Dot16) -> f32 {
	return f32(i16(self)) + f32(f48_dot16_to_f64(delta))
}

// Applies an item variation delta, returning the varied value as a
// single precision floating point number.
//
// A delta for a font unit valued target is already in font units, so
// the accumulated 48.16 delta applies unscaled. The result is
// intentionally not rounded back to an integer.
uf_word_apply_delta :: #force_inline proc(self: Uf_Word, delta: F48_Dot16) -> f32 {
	return f32(u16(self)) + f32(f48_dot16_to_f64(delta))
}

f_word_format :: proc(b: ^strings.Builder, self: F_Word) {
	fmt.sbprintf(b, "%d", i16(self))
}

uf_word_format :: proc(b: ^strings.Builder, self: Uf_Word) {
	fmt.sbprintf(b, "%d", u16(self))
}

// impl(Scalar)
f_word_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == F_Word {
	return F_Word(transmute(i16be)raw)
}

// impl(Scalar)
f_word_to_raw :: #force_inline proc(self: F_Word) -> [2]u8 {
	return transmute([2]u8)i16be(self)
}

// impl(Scalar)
uf_word_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == Uf_Word {
	return Uf_Word(transmute(u16be)raw)
}

// impl(Scalar)
uf_word_to_raw :: #force_inline proc(self: Uf_Word) -> [2]u8 {
	return transmute([2]u8)u16be(self)
}
