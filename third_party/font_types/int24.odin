package mln_third_party_font_types

import "core:fmt"
import "core:slice"
import "core:strings"

// 24-bit signed integer.
//
// Held as its three big-endian two's complement bytes, so the type is as long
// as its encoding. Order with `int24_cmp`.
Int24 :: struct {
	be: [3]u8,
}

// The smallest value that can be represented by this integer type.
INT24_MIN :: Int24{{0x80, 0, 0}}

// The largest value that can be represented by this integer type.
INT24_MAX :: Int24{{0x7f, 0xff, 0xff}}

// Create from a i32. Saturates on overflow.
int24_make :: proc(raw: i32) -> Int24 {
	return int24_from_i32_unchecked(clamp(raw, int24_to_i32(INT24_MIN), int24_to_i32(INT24_MAX)))
}

// Create from a i32, returning `ok = false` if the value overflows.
int24_make_checked :: proc(raw: i32) -> (value: Int24, ok: bool) {
	if raw > int24_to_i32(INT24_MAX) || raw < int24_to_i32(INT24_MIN) {
		return
	}
	return int24_from_i32_unchecked(raw), true
}

// Returns this value as a signed 32-bit integer.
int24_to_i32 :: #force_inline proc(self: Int24) -> i32 {
	// The top byte sign-extends the 24 bits.
	return i32(i8(self.be[0])) << 16 | i32(self.be[1]) << 8 | i32(self.be[2])
}

int24_from_be_bytes :: proc(bytes_: [3]u8) -> Int24 {
	return {bytes_}
}

// The low three bytes of `raw`, which is within `INT24_MIN ..= INT24_MAX`.
@(private = "file")
int24_from_i32_unchecked :: #force_inline proc(raw: i32) -> Int24 {
	bytes := transmute([4]u8)i32be(raw)
	return {{bytes[1], bytes[2], bytes[3]}}
}

int24_format :: proc(b: ^strings.Builder, self: Int24) {
	fmt.sbprintf(b, "%d", int24_to_i32(self))
}

int24_cmp :: proc(a, b: Int24) -> slice.Ordering {
	x, y := int24_to_i32(a), int24_to_i32(b)
	return .Less if x < y else .Greater if x > y else .Equal
}
