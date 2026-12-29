package mln_third_party_buffa

import "base:intrinsics"
import "mln:support"

// Protobuf scalar type decoding strategies.
//
// Each protobuf scalar type has a specific wire encoding. These are the decode
// procs, grouped by wire type:
//
// | Proto type | Odin type | Wire type        | Decode proc     |
// |------------|-----------|------------------|-----------------|
// | double     | f64       | Fixed64          | `decode_double` |
// | float      | f32       | Fixed32          | `decode_float`  |
// | int32      | i32       | Varint           | `decode_int32`  |
// | int64      | i64       | Varint           | `decode_int64`  |
// | uint32     | u32       | Varint           | `decode_uint32` |
// | uint64     | u64       | Varint           | `decode_uint64` |
// | sint32     | i32       | Varint (zigzag)  | `decode_sint32` |
// | sint64     | i64       | Varint (zigzag)  | `decode_sint64` |
// | bool       | bool      | Varint           | `decode_bool`   |
// | string     | string    | LengthDelimited  | `borrow_str`    |
// | bytes      | []u8      | LengthDelimited  | `borrow_bytes`  |
//
// Fixed-width types are encoded as little-endian bytes on the wire, per the
// protobuf encoding specification:
// <https://protobuf.dev/programming-guides/encoding/#non-varint_numbers>
//
// Varint types (wire type 0) are encoded using the variable-length base-128
// encoding. Signed types without zigzag (`int32`, `int64`) sign-extend to 64
// bits before encoding; negative `int32` values therefore always occupy 10
// bytes. <https://protobuf.dev/programming-guides/encoding/#signed-ints>

// Validate `buf[:len_]` as UTF-8, where `buf` is a surrounding wire-buffer
// slice that may extend past the field. The bytes past `len_` are not read.
//
// The caller must have established `len_ <= len(buf)`. The returned string
// borrows `buf`.
@(private)
validate_str_in :: proc(buf: []u8, len_: int) -> (s: string, err: Decode_Error) {
	assert(len_ <= len(buf))
	field := buf[:len_]
	if _, valid := support.utf8_validate(field); !valid {
		return "", Decode_Error_Invalid_Utf8{}
	}
	return string(field), nil
}

// ZigZag decode an unsigned 32-bit integer to signed.
//
// ZigZag maps signed integers to unsigned integers so that values with small
// absolute value have small varint encodings:
//   0 → 0, -1 → 1, 1 → 2, -2 → 3, 2 → 4, ...
//
// Spec: <https://protobuf.dev/programming-guides/encoding/#signed-ints>
@(private)
zigzag_decode_i32 :: proc(value: u32) -> i32 {
	return i32(value >> 1) ~ (-i32(value & 1))
}

// ZigZag decode an unsigned 64-bit integer to signed.
@(private)
zigzag_decode_i64 :: proc(value: u64) -> i64 {
	return i64(value >> 1) ~ (-i64(value & 1))
}

// Decode an `int32` value from a varint.
//
// The low 32 bits of the decoded varint are returned; upper bits are
// truncated (consistent with the protobuf spec for 32-bit integer types).
decode_int32 :: proc(buf: ^[]u8) -> (value: i32, err: Decode_Error) {
	v := decode_varint(buf) or_return
	return i32(v), nil
}

// Decode an `int64` value from a varint.
decode_int64 :: proc(buf: ^[]u8) -> (value: i64, err: Decode_Error) {
	v := decode_varint(buf) or_return
	return i64(v), nil
}

// Decode a `uint32` value from a varint.
//
// The low 32 bits of the decoded varint are returned; upper bits are
// truncated.
decode_uint32 :: proc(buf: ^[]u8) -> (value: u32, err: Decode_Error) {
	v := decode_varint(buf) or_return
	return u32(v), nil
}

// Decode a `uint64` value from a varint.
decode_uint64 :: proc(buf: ^[]u8) -> (value: u64, err: Decode_Error) {
	return decode_varint(buf)
}

// Decode a `sint32` value from a ZigZag-encoded varint.
decode_sint32 :: proc(buf: ^[]u8) -> (value: i32, err: Decode_Error) {
	v := decode_varint(buf) or_return
	// Truncate to u32 before ZigZag decode (spec: upper bits are discarded
	// for 32-bit types).
	return zigzag_decode_i32(u32(v)), nil
}

// Decode a `sint64` value from a ZigZag-encoded varint.
decode_sint64 :: proc(buf: ^[]u8) -> (value: i64, err: Decode_Error) {
	v := decode_varint(buf) or_return
	return zigzag_decode_i64(v), nil
}

// Decode a `bool` value from a varint.
//
// Per the protobuf spec, zero decodes as `false`; any non-zero value decodes
// as `true`.
decode_bool :: proc(buf: ^[]u8) -> (value: bool, err: Decode_Error) {
	v := decode_varint(buf) or_return
	return v != 0, nil
}

// Decode a `float` value from 4 bytes little-endian.
decode_float :: proc(buf: ^[]u8) -> (value: f32, err: Decode_Error) {
	if len(buf^) < 4 {
		return 0, Decode_Error_Unexpected_Eof{}
	}
	bits := u32(intrinsics.unaligned_load((^u32le)(raw_data(buf^))))
	buf^ = buf[4:]
	return transmute(f32)bits, nil
}

// Decode a `double` value from 8 bytes little-endian.
decode_double :: proc(buf: ^[]u8) -> (value: f64, err: Decode_Error) {
	if len(buf^) < 8 {
		return 0, Decode_Error_Unexpected_Eof{}
	}
	bits := u64(intrinsics.unaligned_load((^u64le)(raw_data(buf^))))
	buf^ = buf[8:]
	return transmute(f64)bits, nil
}

// Borrow a `string` value directly from the input buffer (zero-copy).
//
// Reads a varint length prefix, then borrows that many bytes from `buf` as a
// string. The returned string borrows `buf`'s bytes, so no allocation is
// required.
//
// Errors:
// - `Decode_Error_Unexpected_Eof` if the buffer has fewer bytes than the
//   declared length.
// - `Decode_Error_Invalid_Utf8` if the bytes are not valid UTF-8. The cursor
//   is advanced past the field's bytes regardless.
borrow_str :: proc(buf: ^[]u8) -> (s: string, err: Decode_Error) {
	length := decode_varint(buf) or_return
	// Compared as u64: the length may not fit in an int.
	if u64(len(buf^)) < length {
		return "", Decode_Error_Unexpected_Eof{}
	}
	n := int(length)
	// Validate, then advance the cursor unconditionally — protobuf
	// error-recovery semantics: the field payload has been consumed
	// regardless of whether its contents were valid.
	s, err = validate_str_in(buf^, n)
	buf^ = buf[n:]
	return
}

// Borrow a `bytes` value directly from the input buffer (zero-copy).
//
// Reads a varint length prefix, then borrows that many bytes from `buf`. The
// returned slice borrows `buf`'s bytes, so no allocation is required.
//
// Returns `Decode_Error_Unexpected_Eof` if the buffer has fewer bytes than
// the declared length.
borrow_bytes :: proc(buf: ^[]u8) -> (bytes_: []u8, err: Decode_Error) {
	length := decode_varint(buf) or_return
	// Compared as u64: the length may not fit in an int.
	if u64(len(buf^)) < length {
		return nil, Decode_Error_Unexpected_Eof{}
	}
	n := int(length)
	bytes_ = buf[:n]
	buf^ = buf[n:]
	return bytes_, nil
}
