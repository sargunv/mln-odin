package mln_third_party_font_types

import "core:fmt"
import "core:slice"
import "core:strings"

// 24-bit unsigned integer.
//
// Held as its three big-endian bytes, so the type is as long as its encoding.
// Order with `uint24_cmp`.
Uint24 :: struct {
	be: [3]u8,
}

// The smallest value that can be represented by this integer type.
UINT24_MIN :: Uint24{{0, 0, 0}}

// The largest value that can be represented by this integer type.
UINT24_MAX :: Uint24{{0xff, 0xff, 0xff}}

// Create from a u32. Saturates on overflow.
uint24_make :: proc(raw: u32) -> Uint24 {
	return uint24_from_u32_unchecked(min(raw, uint24_to_u32(UINT24_MAX)))
}

// Create from a u32, returning `ok = false` if the value overflows.
uint24_make_checked :: proc(raw: u32) -> (value: Uint24, ok: bool) {
	if raw > uint24_to_u32(UINT24_MAX) {
		return
	}
	return uint24_from_u32_unchecked(raw), true
}

// Returns this value as an unsigned 32-bit integer.
uint24_to_u32 :: #force_inline proc(self: Uint24) -> u32 {
	return u32(self.be[0]) << 16 | u32(self.be[1]) << 8 | u32(self.be[2])
}

uint24_from_be_bytes :: #force_inline proc(bytes_: [3]u8) -> Uint24 {
	return {bytes_}
}

// The low three bytes of `raw`, which is at most `UINT24_MAX`.
@(private = "file")
uint24_from_u32_unchecked :: #force_inline proc(raw: u32) -> Uint24 {
	bytes := transmute([4]u8)u32be(raw)
	return {{bytes[1], bytes[2], bytes[3]}}
}

// Indicates an error converting an integer value into a Uint24 due to overflow.
Try_From_Uint24_Error :: enum u8 {
	None,
	Invalid,
}

try_from_uint24_error_format :: proc(b: ^strings.Builder, err: Try_From_Uint24_Error) {
	strings.write_string(b, "failed to convert usize value into Uint24.")
}

// Create from an int. Fails if the value is negative or does not fit.
uint24_try_from_int :: proc(value: int) -> (result: Uint24, err: Try_From_Uint24_Error) {
	if value < 0 || value > int(max(u32)) {
		return {}, .Invalid
	}
	checked, ok := uint24_make_checked(u32(value))
	if !ok {
		return {}, .Invalid
	}
	return checked, .None
}

uint24_format :: proc(b: ^strings.Builder, self: Uint24) {
	fmt.sbprintf(b, "%d", uint24_to_u32(self))
}

uint24_cmp :: proc(a, b: Uint24) -> slice.Ordering {
	x, y := uint24_to_u32(a), uint24_to_u32(b)
	return .Less if x < y else .Greater if x > y else .Equal
}
