#+test
#+private file
package mln_third_party_buffa

import "base:intrinsics"
import "core:testing"

import "mln:support/testkit"

// The encoders the tests build their input with.

// The maximum valid protobuf field number, 2^29 − 1.
MAX_FIELD_NUMBER :: u32((1 << 29) - 1)

// Create a new tag. Panics if `field_number` is not in the valid range `[1,
// MAX_FIELD_NUMBER]`.
tag_make :: proc(field_number: u32, wire_type: Wire_Type) -> Tag {
	if field_number < 1 || field_number > MAX_FIELD_NUMBER {
		panic("field_number must be in [1, MAX_FIELD_NUMBER]")
	}
	return Tag{field_number = field_number, wire_type = wire_type}
}

// Encode a tag to a buffer.
tag_encode :: proc(tag: Tag, buf: ^[dynamic]u8) {
	value := (u64(tag.field_number) << 3) | u64(tag.wire_type)
	encode_varint(value, buf)
}

// Encode a varint to a buffer.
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

// Compute the encoded length of a varint.
varint_len :: proc(value: u64) -> int {
	if value == 0 {
		return 1
	}
	bits := 64 - int(intrinsics.count_leading_zeros(value))
	return (bits + 6) / 7
}

@(test)
port__encoding__tests__test_check_wire_type_match :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag := tag_make(3, .Varint)
	testing.expect(t, check_wire_type(tag, .Varint) == nil)
}

@(test)
port__encoding__tests__test_check_wire_type_mismatch :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag := tag_make(3, .Varint)
	switch e in check_wire_type(tag, .Length_Delimited) {
	case Decode_Error_Wire_Type_Mismatch:
		testing.expect_value(t, e.field_number, 3)
		testing.expect_value(t, e.expected, u8(Wire_Type.Length_Delimited))
		testing.expect_value(t, e.actual, u8(Wire_Type.Varint))
	case Decode_Error_Unexpected_Eof,
	     Decode_Error_Varint_Too_Long,
	     Decode_Error_Invalid_Wire_Type,
	     Decode_Error_Invalid_Field_Number,
	     Decode_Error_Message_Too_Large,
	     Decode_Error_Invalid_Utf8,
	     Decode_Error_Recursion_Limit_Exceeded,
	     Decode_Error_Invalid_End_Group,
	     Decode_Error_Element_Memory_Limit_Exceeded:
		testing.expectf(t, false, "expected WireTypeMismatch, got %v", e)
	case:
		testing.expect(t, false, "expected WireTypeMismatch, got Ok(())")
	}
}

@(test)
port__encoding__tests__test_wire_type_mismatch_constructor :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag := tag_make(7, .Fixed32)
	err := wire_type_mismatch(tag, .Fixed64)
	e, ok := err.(Decode_Error_Wire_Type_Mismatch)
	if !ok {
		testing.expectf(t, false, "expected WireTypeMismatch, got %v", err)
		return
	}
	testing.expect_value(t, e.field_number, 7)
	testing.expect_value(t, e.expected, 1)
	testing.expect_value(t, e.actual, 5)
}

@(test)
port__encoding__tests__test_varint_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_values := []u64{0, 1, 127, 128, 255, 300, 16384, max(u64)}
	for v in test_values {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_varint(v, &buf)
		testing.expectf(t, len(buf) == varint_len(v), "varint_len mismatch for %d", v)
		cur := buf[:]
		decoded, err := decode_varint(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, v == decoded, "roundtrip failed for %d", v)
	}
}

@(test)
port__encoding__tests__test_tag_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag := tag_make(1, .Varint)
	buf := make([dynamic]u8)
	defer delete(buf)
	tag_encode(tag, &buf)
	cur := buf[:]
	decoded, err := tag_decode(&cur)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, tag, decoded)
}

@(test)
port__encoding__tests__test_tag_high_field_number :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag := tag_make(MAX_FIELD_NUMBER, .Length_Delimited)
	buf := make([dynamic]u8)
	defer delete(buf)
	tag_encode(tag, &buf)
	cur := buf[:]
	decoded, err := tag_decode(&cur)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, tag, decoded)
}

@(test)
port__encoding__tests__test_zero_field_number_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Field number 0 is invalid in protobuf
	buf := make([dynamic]u8)
	defer delete(buf)
	encode_varint(0b0000_0000, &buf) // field 0, wire type 0
	cur := buf[:]
	_, err := tag_decode(&cur)
	testing.expect(t, err != nil)
}

@(test)
port__encoding__tests__test_oversize_field_number_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Field number 2^29 = 536_870_912 encodes to a tag value of 536_870_912 <<
	// 3 = 2^32, which a u32 can't hold.
	buf := make([dynamic]u8)
	defer delete(buf)
	encode_varint(u64(536_870_912) << 3, &buf)
	cur := buf[:]
	_, err := tag_decode(&cur)
	testing.expect_value(t, err, Decode_Error(Decode_Error_Invalid_Field_Number{}))
}

@(test)
port__encoding__tests__test_tag_single_byte_fast_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The fast path handles all one-byte tags: field numbers 1-15,
	// any wire type. Verify the boundary at both ends and that invalid
	// wire types / field 0 are still rejected through the fast path.
	Expected :: struct {
		field_number: u32,
		wire_type:    Wire_Type,
	}
	Case :: struct {
		byte_:    u8,
		expected: Maybe(Expected),
	}
	// odinfmt: disable
	cases := []Case{
		{0x08, Expected{1,  .Varint}},           // field 1, wire 0 — smallest valid
		{0x0A, Expected{1,  .Length_Delimited}}, // field 1, wire 2
		{0x7D, Expected{15, .Fixed32}},          // field 15, wire 5 — largest one-byte
		{0x78, Expected{15, .Varint}},           // field 15, wire 0
		{0x00, nil},                             // field 0 — invalid through fast path
		{0x07, nil},                             // field 0, wire 7 — invalid wire type also caught
		{0x0E, nil},                             // field 1, wire 6 — invalid wire type
	}
	// odinfmt: enable
	for c in cases {
		buf := [1]u8{c.byte_}
		cur := buf[:]
		result, err := tag_decode(&cur)
		if expected, ok := c.expected.?; ok {
			if err != nil {
				testing.expectf(t, false, "byte %#02x: %v", c.byte_, err)
				continue
			}
			testing.expectf(
				t,
				result.field_number == expected.field_number,
				"byte %#02x: field number %d, expected %d",
				c.byte_,
				result.field_number,
				expected.field_number,
			)
			testing.expectf(
				t,
				result.wire_type == expected.wire_type,
				"byte %#02x: wire type %v, expected %v",
				c.byte_,
				result.wire_type,
				expected.wire_type,
			)
		} else {
			testing.expectf(t, err != nil, "byte %#02x should be rejected", c.byte_)
		}
	}
}

@(test)
port__encoding__tests__test_tag_field_16_takes_slow_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Field number 16 with wire type 0 encodes as [0x80, 0x01] — two
	// bytes, so it should take the multi-byte path via decode_varint.
	tag := tag_make(16, .Varint)
	buf := make([dynamic]u8)
	defer delete(buf)
	tag_encode(tag, &buf)
	testing.expect_value(t, len(buf), 2) // continuation bit set on first byte
	testing.expect_value(t, buf[0], 0x80)
	testing.expect_value(t, buf[1], 0x01)
	cur := buf[:]
	decoded, err := tag_decode(&cur)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, decoded.field_number, 16)
	testing.expect_value(t, decoded.wire_type, Wire_Type.Varint)
}

@(test)
port__encoding__tests__test_varint_u64_max_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	// u64::MAX requires all 10 bytes with the 10th byte == 0x01.
	buf := make([dynamic]u8)
	defer delete(buf)
	encode_varint(max(u64), &buf)
	testing.expect_value(t, len(buf), 10)
	testing.expect_value(t, buf[9], 0x01) // 10th byte must be exactly 0x01
	cur := buf[:]
	decoded, err := decode_varint(&cur)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, decoded, max(u64))
}

@(test)
port__encoding__tests__test_varint_10th_byte_overflow_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 10th byte with overflow bits set (0x02–0x7F) must be rejected.
	// This encodes a value that would overflow u64.
	buf := [10]u8{0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x02} // 9 continuation bytes, then bit 1 set → overflow
	cur := buf[:]
	_, err := decode_varint(&cur)
	testing.expect_value(t, err, Decode_Error(Decode_Error_Varint_Too_Long{}))
}

@(test)
port__encoding__tests__test_varint_11th_byte_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 10th byte with continuation bit set implies an 11th byte → always malformed.
	buf := [10]u8{0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF} // 10 continuation bytes
	cur := buf[:]
	_, err := decode_varint(&cur)
	testing.expect_value(t, err, Decode_Error(Decode_Error_Varint_Too_Long{}))
}

@(test)
port__encoding__tests__test_skip_field_varint :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Encode field 1 = varint 300, then check skip consumes it.
	buf := make([dynamic]u8)
	defer delete(buf)
	tag := tag_make(1, .Varint)
	tag_encode(tag, &buf)
	encode_varint(300, &buf)
	// Prepend a second tag/value to verify skip stops at the right byte.
	combined := make([dynamic]u8)
	defer delete(combined)
	append(&combined, ..buf[:])
	tag2 := tag_make(2, .Varint)
	tag_encode(tag2, &combined)
	encode_varint(1, &combined)

	slice := combined[:]
	t1, err := tag_decode(&slice)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, skip_field(t1, &slice), nil)
	// After skipping field 1, we should see tag 2.
	t2: Tag
	t2, err = tag_decode(&slice)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, t2.field_number, 2)
}

@(test)
port__encoding__tests__test_skip_field_fixed32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := make([dynamic]u8)
	defer delete(buf)
	tag_encode(tag_make(1, .Fixed32), &buf)
	append(&buf, 0xAA, 0xBB, 0xCC, 0xDD)

	slice := buf[:]
	t1, err := tag_decode(&slice)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, skip_field(t1, &slice), nil)
	testing.expect(t, len(slice) == 0)
}

@(test)
port__encoding__tests__test_skip_field_fixed64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := make([dynamic]u8)
	defer delete(buf)
	tag_encode(tag_make(1, .Fixed64), &buf)
	zeros: [8]u8
	append(&buf, ..zeros[:])

	slice := buf[:]
	t1, err := tag_decode(&slice)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, skip_field(t1, &slice), nil)
	testing.expect(t, len(slice) == 0)
}

@(test)
port__encoding__tests__test_skip_field_length_delimited :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := make([dynamic]u8)
	defer delete(buf)
	tag_encode(tag_make(1, .Length_Delimited), &buf)
	encode_varint(3, &buf) // length = 3
	append(&buf, 0xAA, 0xBB, 0xCC)

	slice := buf[:]
	t1, err := tag_decode(&slice)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, skip_field(t1, &slice), nil)
	testing.expect(t, len(slice) == 0)
}

@(test)
port__encoding__tests__test_skip_field_truncated_returns_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := make([dynamic]u8)
	defer delete(buf)
	tag_encode(tag_make(1, .Fixed32), &buf)
	append(&buf, 0x01, 0x02) // only 2 bytes, not 4

	slice := buf[:]
	t1, err := tag_decode(&slice)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, skip_field(t1, &slice), Decode_Error(Decode_Error_Unexpected_Eof{}))
}

@(test)
port__encoding__tests__test_skip_field_start_group_empty_buf :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag := tag_make(1, .Start_Group)
	buf: []u8 = {}
	testing.expect_value(t, skip_field(tag, &buf), Decode_Error(Decode_Error_Unexpected_Eof{}))
}

@(test)
port__encoding__tests__test_skip_field_start_group_with_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Build: StartGroup(1) already consumed, then varint field 2 = 42,
	// then EndGroup(1).
	data := make([dynamic]u8)
	defer delete(data)
	tag_encode(tag_make(2, .Varint), &data)
	encode_varint(42, &data)
	tag_encode(tag_make(1, .End_Group), &data)

	tag := tag_make(1, .Start_Group)
	buf := data[:]
	testing.expect_value(t, skip_field(tag, &buf), nil)
	testing.expect(t, len(buf) == 0)
}

@(test)
port__encoding__tests__test_skip_field_start_group_wrong_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	// EndGroup with mismatched field number.
	data := make([dynamic]u8)
	defer delete(data)
	tag_encode(tag_make(99, .End_Group), &data)

	tag := tag_make(1, .Start_Group)
	buf := data[:]
	testing.expect_value(t, skip_field(tag, &buf), Decode_Error(Decode_Error_Invalid_End_Group(99)))
}

@(test)
port__encoding__tests__test_skip_field_end_group_returns_invalid_wire_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	tag := tag_make(1, .End_Group)
	buf: []u8 = {}
	testing.expect_value(t, skip_field(tag, &buf), Decode_Error(Decode_Error_Invalid_Wire_Type(4)))
}

// ---- decode_varint_slice: direct slice decode --------------------------

@(test)
port__encoding__tests__test_decode_varint_slice_all_sizes :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Exercise the unrolled slice decoder for every varint length (1–10 bytes).
	test_values := []u64 {
		0, // 1 byte
		128, // 2 bytes
		1 << 14, // 3 bytes
		1 << 21, // 4 bytes
		1 << 28, // 5 bytes
		1 << 35, // 6 bytes
		1 << 42, // 7 bytes
		1 << 49, // 8 bytes
		1 << 56, // 9 bytes
		max(u64), // 10 bytes
	}
	for v in test_values {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_varint(v, &buf)
		decoded, advance, err := decode_varint_slice(buf[:])
		testing.expect_value(t, err, nil)
		testing.expectf(t, v == decoded, "decode_varint_slice failed for %d", v)
		testing.expectf(t, len(buf) == advance, "advance mismatch for %d", v)
	}
}

@(test)
port__encoding__tests__test_decode_varint_slice_overflow_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 10th byte with overflow bit: 9 continuation bytes + 0x02.
	buf := [10]u8{0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x02}
	_, _, err := decode_varint_slice(buf[:])
	testing.expect_value(t, err, Decode_Error(Decode_Error_Varint_Too_Long{}))
}

// ---- decode_varint_slow: byte-at-a-time fallback -----------------------

@(test)
port__encoding__tests__test_decode_varint_slow_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_values := []u64 {
		0,
		1,
		127,
		128,
		300,
		16384,
		// Power-of-7 transition boundaries (2^7, 2^14, 2^21, ...).
		1 << 7,
		(1 << 7) - 1,
		1 << 14,
		(1 << 14) - 1,
		1 << 21,
		1 << 28,
		1 << 35,
		1 << 42,
		1 << 49,
		1 << 56,
		1 << 63,
		max(u64),
	}
	for v in test_values {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_varint(v, &buf)
		cur := buf[:]
		decoded, err := decode_varint_slow(&cur)
		testing.expect_value(t, err, nil)
		testing.expectf(t, v == decoded, "slow path roundtrip failed for %d", v)
	}
}

@(test)
port__encoding__tests__test_decode_varint_slow_overflow_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := [10]u8{0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x02}
	cur := buf[:]
	_, err := decode_varint_slow(&cur)
	testing.expect_value(t, err, Decode_Error(Decode_Error_Varint_Too_Long{}))
}

@(test)
port__encoding__tests__test_decode_varint_empty_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: []u8 = {}
	_, err := decode_varint(&buf)
	testing.expect_value(t, err, Decode_Error(Decode_Error_Unexpected_Eof{}))
}

@(test)
port__encoding__tests__test_decode_varint_single_byte_fast_path :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Values 0–127 should hit the single-byte fast path.
	for v in u64(0) ..= 127 {
		buf := make([dynamic]u8)
		defer delete(buf)
		encode_varint(v, &buf)
		testing.expect_value(t, len(buf), 1)
		cur := buf[:]
		decoded, err := decode_varint(&cur)
		testing.expect_value(t, err, nil)
		testing.expect_value(t, v, decoded)
	}
}

@(test)
port__encoding__tests__test_count_varints :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Empty payload: no elements.
	testing.expect_value(t, count_varints({}), 0)
	// Single-byte values: count == byte count.
	testing.expect_value(t, count_varints({0x01, 0x02, 0x7F}), 3)
	// Build a packed payload of varints of mixed widths and confirm the
	// count matches the number encoded — never the byte length.
	values := []u64{0, 1, 127, 128, 300, 16_384, max(u64)}
	payload := make([dynamic]u8)
	defer delete(payload)
	for v in values {
		encode_varint(v, &payload)
	}
	testing.expect(t, len(payload) > len(values), "payload should be multi-byte")
	testing.expect_value(t, count_varints(payload[:]), len(values))
	// Never exceeds the byte-length upper bound.
	testing.expect(t, count_varints(payload[:]) <= len(payload))
	// A negative int32/int64 sign-extends to all-ones = a 10-byte varint,
	// i.e. one element in 10 bytes — the worst case the old `payload.len()`
	// bound over-reserved 10x.
	neg64 := make([dynamic]u8)
	defer delete(neg64)
	encode_varint(max(u64), &neg64)
	testing.expect_value(t, len(neg64), 10)
	testing.expect_value(t, count_varints(neg64[:]), 1)
	// Truncated final varint (no terminator) under-counts by one, not over.
	testing.expect_value(t, count_varints({0x80, 0x80}), 0)
	testing.expect_value(t, count_varints({0x05, 0x80}), 1)
}
