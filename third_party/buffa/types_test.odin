#+test
#+private file
package mln_third_party_buffa

import "core:math"
import "core:slice"
import "core:testing"

import "mln:support/testkit"

// The encoders the tests build their input with.

encode_varint :: proc(value: u64, buf: ^[dynamic]u8) {
	value := value
	for {
		if value < 0x80 {
			append(buf, u8(value))
			return
		}
		append(buf, u8((value & 0x7F) | 0x80))
		value >>= 7
	}
}

zigzag_encode_i32 :: proc(value: i32) -> u32 {
	return u32((value << 1) ~ (value >> 31))
}

zigzag_encode_i64 :: proc(value: i64) -> u64 {
	return u64((value << 1) ~ (value >> 63))
}

encode_int32 :: proc(value: i32, buf: ^[dynamic]u8) {
	// Sign-extend to i64 then reinterpret as u64 per the protobuf spec.
	encode_varint(u64(i64(value)), buf)
}

encode_int64 :: proc(value: i64, buf: ^[dynamic]u8) {
	encode_varint(u64(value), buf)
}

encode_uint32 :: proc(value: u32, buf: ^[dynamic]u8) {
	encode_varint(u64(value), buf)
}

encode_sint32 :: proc(value: i32, buf: ^[dynamic]u8) {
	encode_varint(u64(zigzag_encode_i32(value)), buf)
}

encode_sint64 :: proc(value: i64, buf: ^[dynamic]u8) {
	encode_varint(zigzag_encode_i64(value), buf)
}

encode_bool :: proc(value: bool, buf: ^[dynamic]u8) {
	append(buf, u8(value))
}

encode_float :: proc(value: f32, buf: ^[dynamic]u8) {
	bits := transmute(u32)value
	append(buf, u8(bits), u8(bits >> 8), u8(bits >> 16), u8(bits >> 24))
}

encode_double :: proc(value: f64, buf: ^[dynamic]u8) {
	bits := transmute(u64)value
	for i in uint(0) ..< 8 {
		append(buf, u8(bits >> (8 * i)))
	}
}

encode_string :: proc(value: string, buf: ^[dynamic]u8) {
	encode_varint(u64(len(value)), buf)
	append(buf, value)
}

encode_bytes :: proc(value: []u8, buf: ^[dynamic]u8) {
	encode_varint(u64(len(value)), buf)
	append(buf, ..value)
}

// ── UTF-8 validation shims ────────────────────────────────────────────

@(test)
port__types__tests__validate_str_in_slack_and_tail_paths_agree :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 8-byte slack after the field → takes the slack-buffer fast path.
	with_slack := transmute([]u8)string("hello\x00\x00\x00\x00\x00\x00\x00\x00")
	s, err := validate_str_in(with_slack, 5)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s, "hello")
	// No slack (field fills the buffer) → safe fallback.
	s, err = validate_str_in(transmute([]u8)string("hello"), 5)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s, "hello")
	// Invalid input rejected on both paths.
	bad_with_slack := transmute([]u8)string("\xC0\x80padpadpa")
	_, err = validate_str_in(bad_with_slack, 2)
	_, is_invalid := err.(Decode_Error_Invalid_Utf8)
	testing.expect(t, is_invalid)
	_, err = validate_str_in({0xC0, 0x80}, 2)
	_, is_invalid = err.(Decode_Error_Invalid_Utf8)
	testing.expect(t, is_invalid)
	// Slack region is *not* validated: trailing junk past `len` is ignored.
	junk_slack := transmute([]u8)string("ok\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF")
	s, err = validate_str_in(junk_slack, 2)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s, "ok")
}

@(test)
port__types__tests__borrow_str_uses_surrounding_buffer_for_slack :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Two length-delimited string fields back-to-back: the first has the
	// second's bytes as slack, the second falls back to the safe path.
	wire := make([dynamic]u8)
	defer delete(wire)
	for s in ([]string{"hi", "tail-no-slack"}) {
		append(&wire, u8(len(s)))
		append(&wire, s)
	}
	cur := wire[:]
	s, err := borrow_str(&cur)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s, "hi")
	s, err = borrow_str(&cur)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s, "tail-no-slack")
	testing.expect(t, len(cur) == 0)
}

// -----------------------------------------------------------------------
// ZigZag tests
// -----------------------------------------------------------------------

@(test)
port__types__tests__test_zigzag_i32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Table from the spec:
	// https://protobuf.dev/programming-guides/encoding/#signed-ints
	testing.expect_value(t, zigzag_encode_i32(0), 0)
	testing.expect_value(t, zigzag_encode_i32(-1), 1)
	testing.expect_value(t, zigzag_encode_i32(1), 2)
	testing.expect_value(t, zigzag_encode_i32(-2), 3)
	testing.expect_value(t, zigzag_encode_i32(2147483647), 4294967294)
	testing.expect_value(t, zigzag_encode_i32(-2147483648), 4294967295)

	for v in ([]i32{0, -1, 1, -2, 2, max(i32), min(i32)}) {
		testing.expect_value(t, zigzag_decode_i32(zigzag_encode_i32(v)), v)
	}
}

@(test)
port__types__tests__test_zigzag_i64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, zigzag_encode_i64(0), 0)
	testing.expect_value(t, zigzag_encode_i64(-1), 1)
	testing.expect_value(t, zigzag_encode_i64(1), 2)
	testing.expect_value(t, zigzag_encode_i64(-2), 3)

	for v in ([]i64{0, -1, 1, -2, 2, max(i64), min(i64)}) {
		testing.expect_value(t, zigzag_decode_i64(zigzag_encode_i64(v)), v)
	}
}

// -----------------------------------------------------------------------
// Float (32-bit IEEE 754) tests
// -----------------------------------------------------------------------

@(test)
port__types__tests__test_float_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []f32 {
		0.0,
		-0.0,
		1.0,
		-1.0,
		-math.F32_MAX, // f32::MIN
		math.F32_MAX,
		math.F32_MIN, // f32::MIN_POSITIVE
		math.F32_EPSILON,
		math.inf_f32(1),
		math.inf_f32(-1),
		math.PI,
		1.0e-38, // near subnormal boundary
		1.0e38, // large value
	}
	for v in values {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_float(v, &buf)
		testing.expectf(t, len(buf) == 4, "float should encode to exactly 4 bytes")
		cur := buf[:]
		decoded, err := decode_float(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, transmute(u32)v == transmute(u32)decoded, "bit-exact roundtrip for %v", v)
	}
}

@(test)
port__types__tests__test_float_nan_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	// NaN must round-trip with the same bit pattern.
	nan := transmute(f32)u32(0x7FC0_0000) // f32::NAN
	buf := make([dynamic]u8)
	defer delete(buf)
	encode_float(nan, &buf)
	cur := buf[:]
	decoded, err := decode_float(&cur)
	testing.expect_value(t, err, nil)
	testing.expect(t, math.is_nan(decoded))
	testing.expect_value(t, transmute(u32)nan, transmute(u32)decoded)
}

@(test)
port__types__tests__test_float_decode_truncated :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := []u8{0x00, 0x00, 0x80} // only 3 bytes
	_, err := decode_float(&buf)
	testing.expect(t, err != nil)
}

// -----------------------------------------------------------------------
// Double (64-bit IEEE 754) tests
// -----------------------------------------------------------------------

@(test)
port__types__tests__test_double_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []f64 {
		0.0,
		-0.0,
		1.0,
		-1.0,
		-math.F64_MAX, // f64::MIN
		math.F64_MAX,
		math.F64_MIN, // f64::MIN_POSITIVE
		math.F64_EPSILON,
		math.inf_f64(1),
		math.inf_f64(-1),
		math.PI,
		1.0e-307, // near subnormal boundary
		1.0e308, // large value
	}
	for v in values {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_double(v, &buf)
		testing.expectf(t, len(buf) == 8, "double should encode to exactly 8 bytes")
		cur := buf[:]
		decoded, err := decode_double(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, transmute(u64)v == transmute(u64)decoded, "bit-exact roundtrip for %v", v)
	}
}

@(test)
port__types__tests__test_double_nan_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan := transmute(f64)u64(0x7FF8_0000_0000_0000) // f64::NAN
	buf := make([dynamic]u8)
	defer delete(buf)
	encode_double(nan, &buf)
	cur := buf[:]
	decoded, err := decode_double(&cur)
	testing.expect_value(t, err, nil)
	testing.expect(t, math.is_nan(decoded))
	testing.expect_value(t, transmute(u64)nan, transmute(u64)decoded)
}

@(test)
port__types__tests__test_double_decode_truncated :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := []u8{0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00} // only 7 bytes
	_, err := decode_double(&buf)
	testing.expect(t, err != nil)
}

// -----------------------------------------------------------------------
// Decode from empty buffer
// -----------------------------------------------------------------------

@(test)
port__types__tests__test_decode_empty_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	empty: []u8 = {}
	// Fixed-width types
	{cur := empty; _, err := decode_float(&cur); testing.expect(t, err != nil)}
	{cur := empty; _, err := decode_double(&cur); testing.expect(t, err != nil)}
	// Varint types
	{cur := empty; _, err := decode_int32(&cur); testing.expect(t, err != nil)}
	{cur := empty; _, err := decode_int64(&cur); testing.expect(t, err != nil)}
	{cur := empty; _, err := decode_uint32(&cur); testing.expect(t, err != nil)}
	{cur := empty; _, err := decode_uint64(&cur); testing.expect(t, err != nil)}
	{cur := empty; _, err := decode_sint32(&cur); testing.expect(t, err != nil)}
	{cur := empty; _, err := decode_sint64(&cur); testing.expect(t, err != nil)}
	{cur := empty; _, err := decode_bool(&cur); testing.expect(t, err != nil)}
}

// -----------------------------------------------------------------------
// int32 / int64 / uint32 / uint64 / sint32 / sint64 / bool tests
// -----------------------------------------------------------------------

@(test)
port__types__tests__test_int32_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []i32{0, 1, -1, 127, -128, max(i32), min(i32), 300, -300}
	for v in values {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_int32(v, &buf)
		cur := buf[:]
		decoded, err := decode_int32(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, v == decoded, "int32 roundtrip failed for %d", v)
	}
}

@(test)
port__types__tests__test_int64_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []i64{0, 1, -1, 127, -128, max(i64), min(i64), 300, -300}
	for v in values {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_int64(v, &buf)
		cur := buf[:]
		decoded, err := decode_int64(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, v == decoded, "int64 roundtrip failed for %d", v)
	}
}

@(test)
port__types__tests__test_uint32_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []u32{0, 1, 127, 128, 255, 300, max(u32)}
	for v in values {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_uint32(v, &buf)
		cur := buf[:]
		decoded, err := decode_uint32(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, v == decoded, "uint32 roundtrip failed for %d", v)
	}
}

@(test)
port__types__tests__test_uint64_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []u64{0, 1, 127, 128, u64(max(u32)), max(u64)}
	for v in values {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_varint(v, &buf)
		cur := buf[:]
		decoded, err := decode_uint64(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, v == decoded, "uint64 roundtrip failed for %d", v)
	}
}

@(test)
port__types__tests__test_sint32_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []i32{0, -1, 1, -2, 2, max(i32), min(i32), -300, 300}
	for v in values {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_sint32(v, &buf)
		cur := buf[:]
		decoded, err := decode_sint32(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, v == decoded, "sint32 roundtrip failed for %d", v)
	}
}

@(test)
port__types__tests__test_sint64_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := []i64{0, -1, 1, -2, 2, max(i64), min(i64), -300, 300}
	for v in values {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_sint64(v, &buf)
		cur := buf[:]
		decoded, err := decode_sint64(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, v == decoded, "sint64 roundtrip failed for %d", v)
	}
}

@(test)
port__types__tests__test_bool_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	for v in ([]bool{true, false}) {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_bool(v, &buf)
		testing.expectf(t, len(buf) == 1, "bool should encode to exactly 1 byte")
		cur := buf[:]
		decoded, err := decode_bool(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, v == decoded, "bool roundtrip failed for %v", v)
	}
}

@(test)
port__types__tests__test_bool_nonzero_decodes_as_true :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Spec: any non-zero varint decodes as true.
	for byte_ in ([]u8{0x02, 0x7F, 0xFF}) {
		// Encode a raw varint whose low byte is `byte` (with continuation
		// bit clear so it's a 1-byte varint).
		raw := byte_ & 0x7F
		buf := [1]u8{raw}
		cur := buf[:]
		decoded, err := decode_bool(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, decoded, "0x%02X should decode as true", raw)
	}
}

@(test)
port__types__tests__test_bool_multibyte_varint_decodes_as_true :: proc(t: ^testing.T) {
	testkit.begin(t)
	// [0x80, 0x01] is a two-byte varint encoding of 128, which is non-zero
	// and must decode as true. Conforming encoders always write 0x00/0x01,
	// but the decoder must accept any non-zero varint per the spec.
	buf := []u8{0x80, 0x01}
	decoded, err := decode_bool(&buf)
	testing.expect_value(t, err, nil)
	testing.expect(t, decoded)
}

// -----------------------------------------------------------------------
// borrow_str / borrow_bytes tests
// -----------------------------------------------------------------------

@(test)
port__types__tests__borrow_str_valid_borrows_from_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Encode "hello" and verify the borrowed slice points into the same bytes.
	encoded := make([dynamic]u8)
	defer delete(encoded)
	encode_string("hello", &encoded)
	source := encoded[:]
	cur := source
	s, err := borrow_str(&cur)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s, "hello")
	// Verify zero-copy: the returned string must be a sub-slice of the input buffer.
	testing.expect(t, raw_data(s) == raw_data(source[1:]))
	// Cursor should be advanced past the string payload.
	testing.expect(t, len(cur) == 0)
}

@(test)
port__types__tests__borrow_str_empty_string :: proc(t: ^testing.T) {
	testkit.begin(t)
	encoded := make([dynamic]u8)
	defer delete(encoded)
	encode_string("", &encoded)
	cur := encoded[:]
	s, err := borrow_str(&cur)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s, "")
	testing.expect(t, len(cur) == 0)
}

@(test)
port__types__tests__borrow_str_advances_cursor :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Two strings back-to-back; each borrow_str call should advance past its own payload.
	encoded := make([dynamic]u8)
	defer delete(encoded)
	encode_string("ab", &encoded)
	encode_string("cd", &encoded)
	cur := encoded[:]
	s, err := borrow_str(&cur)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s, "ab")
	s, err = borrow_str(&cur)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, s, "cd")
	testing.expect(t, len(cur) == 0)
}

@(test)
port__types__tests__borrow_str_invalid_utf8_returns_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Length prefix 2, then two invalid UTF-8 bytes.
	buf := []u8{0x02, 0xFF, 0xFE}
	cur := buf
	_, err := borrow_str(&cur)
	testing.expect_value(t, err, Decode_Error(Decode_Error_Invalid_Utf8{}))
	// Cursor is advanced past the bytes even on error.
	testing.expect(t, len(cur) == 0)
}

@(test)
port__types__tests__borrow_str_truncated_returns_eof :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := []u8{0x04, 0x61, 0x62} // length 4, only 2 bytes
	cur := buf
	_, err := borrow_str(&cur)
	testing.expect_value(t, err, Decode_Error(Decode_Error_Unexpected_Eof{}))
}

@(test)
port__types__tests__borrow_bytes_valid_borrows_from_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	encoded := make([dynamic]u8)
	defer delete(encoded)
	encode_bytes({0xDE, 0xAD, 0xBE, 0xEF}, &encoded)
	source := encoded[:]
	cur := source
	b, err := borrow_bytes(&cur)
	testing.expect_value(t, err, nil)
	testing.expectf(t, slice.equal(b, []u8{0xDE, 0xAD, 0xBE, 0xEF}), "got %v", b)
	// Verify zero-copy: the returned slice must be a sub-slice of the input buffer.
	testing.expect(t, raw_data(b) == raw_data(source[1:]))
	testing.expect(t, len(cur) == 0)
}

@(test)
port__types__tests__borrow_bytes_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	encoded := make([dynamic]u8)
	defer delete(encoded)
	encode_bytes({}, &encoded)
	cur := encoded[:]
	b, err := borrow_bytes(&cur)
	testing.expect_value(t, err, nil)
	testing.expect(t, len(b) == 0)
	testing.expect(t, len(cur) == 0)
}

@(test)
port__types__tests__borrow_bytes_advances_cursor :: proc(t: ^testing.T) {
	testkit.begin(t)
	encoded := make([dynamic]u8)
	defer delete(encoded)
	encode_bytes({1, 2}, &encoded)
	encode_bytes({3, 4, 5}, &encoded)
	cur := encoded[:]
	b, err := borrow_bytes(&cur)
	testing.expect_value(t, err, nil)
	testing.expectf(t, slice.equal(b, []u8{1, 2}), "got %v", b)
	b, err = borrow_bytes(&cur)
	testing.expect_value(t, err, nil)
	testing.expectf(t, slice.equal(b, []u8{3, 4, 5}), "got %v", b)
	testing.expect(t, len(cur) == 0)
}

@(test)
port__types__tests__borrow_bytes_truncated_returns_eof :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := []u8{0x05, 0xAA, 0xBB} // length 5, only 2 bytes
	cur := buf
	_, err := borrow_bytes(&cur)
	testing.expect_value(t, err, Decode_Error(Decode_Error_Unexpected_Eof{}))
}
