package mln_third_party_font_types

// Glyph Identifiers.
//
// Although these are treated as integers in the spec, we choose to represent
// them as distinct types.

import "core:fmt"
import "core:slice"
import "core:strings"

// A 16-bit glyph identifier.
Glyph_Id16 :: distinct u16

// The identifier reserved for unknown glyphs
GLYPH_ID16_NOTDEF :: Glyph_Id16(0)

// Writes `GID_<number>`.
glyph_id16_format :: proc(b: ^strings.Builder, self: Glyph_Id16) {
	fmt.sbprintf(b, "GID_%d", u16(self))
}

// impl(Scalar)
glyph_id16_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == Glyph_Id16 {
	return Glyph_Id16(transmute(u16be)raw)
}

// impl(Scalar)
glyph_id16_to_raw :: #force_inline proc(self: Glyph_Id16) -> [2]u8 {
	return transmute([2]u8)u16be(self)
}

// A 24-bit glyph identifier.
Glyph_Id24 :: distinct Uint24

// The identifier reserved for unknown glyphs
GLYPH_ID24_NOTDEF :: Glyph_Id24(UINT24_MIN)

// Construct a new `Glyph_Id24`, saturating on overflow.
glyph_id24_make :: #force_inline proc(raw: u32) -> Glyph_Id24 {
	return Glyph_Id24(uint24_make(raw))
}

// Construct a new `Glyph_Id24`, returning `ok = false` on overflow.
glyph_id24_make_checked :: proc(raw: u32) -> (value: Glyph_Id24, ok: bool) {
	inner := uint24_make_checked(raw) or_return
	return Glyph_Id24(inner), true
}

// The identifier as a u32.
glyph_id24_to_u32 :: #force_inline proc(self: Glyph_Id24) -> u32 {
	return uint24_to_u32(Uint24(self))
}

glyph_id24_from_be_bytes :: #force_inline proc(bytes_: [3]u8) -> Glyph_Id24 {
	return Glyph_Id24(uint24_from_be_bytes(bytes_))
}

// Writes `GID_<number>`.
glyph_id24_format :: proc(b: ^strings.Builder, self: Glyph_Id24) {
	fmt.sbprintf(b, "GID_%d", glyph_id24_to_u32(self))
}

// impl(Scalar)
glyph_id24_from_raw :: #force_inline proc($T: typeid, raw: [3]u8) -> T where T == Glyph_Id24 {
	return Glyph_Id24(uint24_from_be_bytes(raw))
}

// impl(Scalar)
glyph_id24_to_raw :: #force_inline proc(self: Glyph_Id24) -> [3]u8 {
	return Uint24(self).be
}

glyph_id24_cmp :: proc(a, b: Glyph_Id24) -> slice.Ordering {
	return uint24_cmp(Uint24(a), Uint24(b))
}

// A 32-bit glyph identifier.
Glyph_Id :: distinct u32

// The identifier reserved for unknown glyphs.
GLYPH_ID_NOTDEF :: Glyph_Id(0)

// Writes `GID_<number>`.
glyph_id_format :: proc(b: ^strings.Builder, self: Glyph_Id) {
	fmt.sbprintf(b, "GID_%d", u32(self))
}

glyph_id_from_glyph_id24 :: #force_inline proc(value: Glyph_Id24) -> Glyph_Id {
	return Glyph_Id(glyph_id24_to_u32(value))
}

// The 16-bit identifier, or an error if `value` does not fit.
glyph_id16_try_from_glyph_id :: proc(value: Glyph_Id) -> (result: Glyph_Id16, err: Try_From_Glyph_Id_Error) {
	if u32(value) > u32(max(u16)) {
		return {}, try_from_glyph_id_error_create(u32(value))
	}
	return Glyph_Id16(u16(value)), nil
}

// The 24-bit identifier, or an error if `value` does not fit.
glyph_id24_try_from_glyph_id :: proc(value: Glyph_Id) -> (result: Glyph_Id24, err: Try_From_Glyph_Id_Error) {
	id, ok := glyph_id24_make_checked(u32(value))
	if !ok {
		return {}, try_from_glyph_id_error_create(u32(value))
	}
	return id, nil
}

// The error type returned when a glyph identifier conversion fails. It lives
// in temp memory (`context.temp_allocator`); nil is success.
Try_From_Glyph_Id_Error :: distinct ^Try_From_Glyph_Id_Error_Data

// The identifier that did not fit.
Try_From_Glyph_Id_Error_Data :: struct {
	glyph_id: u32,
}

// A `Try_From_Glyph_Id_Error` for `value`, in temp memory.
@(private = "file")
try_from_glyph_id_error_create :: proc(value: u32) -> Try_From_Glyph_Id_Error {
	data := new(Try_From_Glyph_Id_Error_Data, context.temp_allocator)
	data.glyph_id = value
	return Try_From_Glyph_Id_Error(data)
}

try_from_glyph_id_error_format :: proc(b: ^strings.Builder, err: Try_From_Glyph_Id_Error) {
	fmt.sbprintf(b, "glyph identifier %d too large for conversion", err.glyph_id)
}
