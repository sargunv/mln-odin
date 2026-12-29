package mln_third_party_mlt_core

// Variable-length integers, seven bits to a byte and the lowest first, after the
// integer-encoding crate 4.1.0. A signed integer is zigzag-coded before.
//
// `var_int_required_space`, `var_int_decode_var` and `var_int_encode_var` are
// generated proc groups over the integer types below.

// Most-significant byte, == 0x80
MSB :: u8(0b1000_0000)
// All bits except for the most significant. Can be used as bitmask to drop the most-significant
// bit using `&` (binary-and).
@(private = "file")
DROP_MSB :: u8(0b0111_1111)

// How many bytes `v` takes as a varint.
@(private = "file")
required_encoded_space_unsigned :: #force_inline proc(v: u64) -> int {
	v := v
	if v == 0 {
		return 1
	}

	logcounter := 0
	for v > 0 {
		logcounter += 1
		v >>= 7
	}
	return logcounter
}

// How many bytes `v` takes as a varint.
@(private = "file")
required_encoded_space_signed :: #force_inline proc(v: i64) -> int {
	return required_encoded_space_unsigned(i64_encode(v))
}

// The `var_int_required_space(self)` bytes of the varint.
//
// Returns memory from `allocator`; free with `delete`.
var_int_encode_var_bytes :: proc(self: $T, allocator := context.allocator) -> [dynamic]u8 {
	v := make([dynamic]u8, var_int_required_space(self), allocator)
	var_int_encode_var(self, v[:])
	return v
}

// impl(VarInt)
u32_required_space :: proc(self: u32) -> int {
	return required_encoded_space_unsigned(u64(self))
}

// impl(VarInt)
u32_decode_var :: proc($T: typeid, src: []u8) -> (value: u32, consumed: int, ok: bool) where T == u32 {
	n, s := u64_decode_var(u64, src) or_return
	if n > u64(max(u32)) {
		return 0, 0, false
	}
	return u32(n), s, true
}

// impl(VarInt)
u32_encode_var :: proc(self: u32, dst: []u8) -> int {
	return u64_encode_var(u64(self), dst)
}

// impl(VarInt)
i32_required_space :: proc(self: i32) -> int {
	return required_encoded_space_signed(i64(self))
}

// impl(VarInt)
i32_decode_var :: proc($T: typeid, src: []u8) -> (value: i32, consumed: int, ok: bool) where T == i32 {
	n, s := i64_decode_var(i64, src) or_return
	if n < i64(min(i32)) || n > i64(max(i32)) {
		return 0, 0, false
	}
	return i32(n), s, true
}

// impl(VarInt)
i32_encode_var :: proc(self: i32, dst: []u8) -> int {
	return i64_encode_var(i64(self), dst)
}

// Below are the "base implementations" doing the actual encodings; all other integer types are
// first cast to these biggest types before being encoded.

// impl(VarInt)
u64_required_space :: proc(self: u64) -> int {
	return required_encoded_space_unsigned(self)
}

// impl(VarInt)
u64_decode_var :: #force_inline proc($T: typeid, src: []u8) -> (value: u64, consumed: int, ok: bool) where T == u64 {
	result: u64
	shift: uint
	for b in src {
		result |= u64(b & DROP_MSB) << shift
		shift += 7

		if b & MSB == 0 || shift > 9 * 7 {
			// Only one bit is left for the tenth byte.
			if shift > 9 * 7 && b > 1 {
				break
			}
			return result, int(shift / 7), true
		}
	}
	return 0, 0, false
}

// impl(VarInt)
u64_encode_var :: #force_inline proc(self: u64, dst: []u8) -> int {
	// A `dst` that is too short is left untouched, and nothing is reported written.
	if len(dst) < u64_required_space(self) {
		return 0
	}
	n := self
	i := 0

	for n >= 0x80 {
		dst[i] = MSB | u8(n & 0xff)
		i += 1
		n >>= 7
	}

	dst[i] = u8(n)
	return i + 1
}

// impl(VarInt)
i64_required_space :: proc(self: i64) -> int {
	return required_encoded_space_signed(self)
}

// impl(VarInt)
i64_decode_var :: #force_inline proc($T: typeid, src: []u8) -> (value: i64, consumed: int, ok: bool) where T == i64 {
	n, s := u64_decode_var(u64, src) or_return
	return i64_decode(i64, n), s, true
}

// impl(VarInt)
i64_encode_var :: #force_inline proc(self: i64, dst: []u8) -> int {
	return u64_encode_var(i64_encode(self), dst)
}
