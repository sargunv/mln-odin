// Package buffa reads the protobuf wire format: varints, fixed-width integers,
// length-delimited fields and tags (encoding.odin), and the scalar types made
// of them (types.odin). It follows the buffa crate 0.9.2 (Apache-2.0).
//
// A buffer is a `^[]u8` cursor, which each decoder advances past what it
// consumed. The package has no messages, no encoders and no unknown fields: its
// callers read the fields they know and pass the others to `skip_field`.
package mln_third_party_buffa

// Protobuf wire types.
//
// Only wire types 0–5 are currently defined by the protobuf specification;
// values 6 and 7 are reserved for future use.
Wire_Type :: enum u8 {
	Varint           = 0,
	Fixed64          = 1,
	Length_Delimited = 2,
	Start_Group      = 3,
	End_Group        = 4,
	Fixed32          = 5,
}

// Converts a raw `u32` wire type value to a `Wire_Type`.
//
// Returns `Decode_Error_Invalid_Wire_Type` if `value` is not a recognised
// wire type (i.e. not in 0–5).
wire_type_from_u32 :: proc(value: u32) -> (wire_type: Wire_Type, err: Decode_Error) {
	if value > u32(max(Wire_Type)) {
		return {}, Decode_Error_Invalid_Wire_Type(value)
	}
	return Wire_Type(value), nil
}

// A parsed field tag (field number + wire type). `tag_decode` makes one.
Tag :: struct {
	field_number: u32,
	wire_type:    Wire_Type,
}

// Decode a tag from a buffer.
//
// Single-byte tags (field numbers 1–15, any wire type) are handled inline
// without a call.
tag_decode :: #force_inline proc(buf: ^[]u8) -> (tag: Tag, err: Decode_Error) {
	// Fast path: one-byte tag. Covers field numbers 1–15 with any
	// wire type (bits 0-2 = wire type, bits 3-6 = field number, bit 7
	// clear). For protos that keep frequently-used fields in the 1–15
	// range — which the style guides recommend — this is the only
	// branch the decode loop ever takes.
	chunk := buf^
	if len(chunk) != 0 && chunk[0] < 0x80 {
		b := chunk[0]
		buf^ = chunk[1:]
		return tag_from_raw_u32(u32(b))
	}

	return tag_decode_multi_byte(buf)
}

// A tag that takes several bytes (field number ≥ 16), or an empty buffer.
@(private = "file")
tag_decode_multi_byte :: #force_no_inline proc(buf: ^[]u8) -> (tag: Tag, err: Decode_Error) {
	value := decode_varint(buf) or_return
	// A tag value above u32::MAX implies a field number above 2^29 – 1
	// (the protobuf maximum), since the lower three bits carry the wire
	// type and the remaining bits carry the field number.
	if value > u64(max(u32)) {
		return {}, Decode_Error_Invalid_Field_Number{}
	}
	return tag_from_raw_u32(u32(value))
}

// Construct a tag from its raw u32 wire representation
// (`field_number << 3 | wire_type`).
//
// Validates the wire type and rejects field number 0. `tag_decode` guards
// against values above `u32::MAX` before casting down and calling this.
@(private = "file")
tag_from_raw_u32 :: proc(value: u32) -> (tag: Tag, err: Decode_Error) {
	wire_type := wire_type_from_u32(value & 0x07) or_return
	field_number := value >> 3
	if field_number == 0 {
		return {}, Decode_Error_Invalid_Field_Number{}
	}
	// `field_number` is a u32 right-shifted by 3, so it is bounded by
	// u32::MAX >> 3 = MAX_FIELD_NUMBER. No upper range check required.
	return {field_number = field_number, wire_type = wire_type}, nil
}

// Count the varints in a packed payload, i.e. the number of bytes whose
// continuation bit is clear (`b < 0x80`).
//
// Every varint ends in exactly one such terminator byte, so for a well-formed
// packed payload this is the exact element count, computed in a single pass.
// The result is always `<= len(payload)` — equal only when every value is
// single-byte — so it never over-counts the way the raw byte length does for
// multi-byte varints. A truncated final varint (no terminator) makes the
// result one short, which is harmless when sizing a buffer: it costs at most
// one extra reallocation, and decoding then errors on the malformed bytes
// anyway.
@(require_results)
count_varints :: proc(payload: []u8) -> int {
	count := 0
	for b in payload {
		if b < 0x80 {
			count += 1
		}
	}
	return count
}

// Decode a varint from a buffer.
//
// 1. Single-byte fast path for values < 128 (common for tags, small lengths).
// 2. Unrolled slice decode when the buffer holds the whole varint.
// 3. Byte-at-a-time fallback otherwise: a buffer of at most 10 bytes whose
//    last byte has its continuation bit set, i.e. a truncated varint, which
//    consumes what it reads before it fails.
decode_varint :: #force_inline proc(buf: ^[]u8) -> (value: u64, err: Decode_Error) {
	// Fast path: single-byte varint (values 0–127). This covers field tags
	// for field numbers 1–15 and many small integer values.
	chunk := buf^
	if len(chunk) != 0 && chunk[0] < 0x80 {
		buf^ = chunk[1:]
		return u64(chunk[0]), nil
	}
	return decode_varint_multi_byte(buf)
}

// A varint that takes several bytes, or an empty buffer.
@(private = "file")
decode_varint_multi_byte :: #force_no_inline proc(buf: ^[]u8) -> (value: u64, err: Decode_Error) {
	chunk := buf^
	n := len(chunk)
	if n == 0 {
		return 0, Decode_Error_Unexpected_Eof{}
	}
	// The buffer either contains the full varint (n > 10, or its last byte
	// has its continuation bit clear) or it ends inside one. In the first
	// case we can decode directly from the slice.
	if n > 10 || chunk[n - 1] < 0x80 {
		advance: int
		value, advance = decode_varint_slice(chunk) or_return
		buf^ = chunk[advance:]
		return value, nil
	}
	return decode_varint_slow(buf)
}

// Decode a varint from a contiguous byte slice, returning the value and the
// number of bytes consumed.
//
// The caller must ensure that `bytes_` is non-empty and that either
// `len(bytes_) > 10` or the last byte in `bytes_` has its continuation bit
// clear (< 0x80). Under these conditions every index up to the terminating byte
// is in bounds. Returns `Decode_Error_Unexpected_Eof` when a caller breaks this
// contract.
@(private)
decode_varint_slice :: proc(bytes_: []u8) -> (value: u64, advance: int, err: Decode_Error) {
	if len(bytes_) == 0 || !(len(bytes_) > 10 || bytes_[len(bytes_) - 1] < 0x80) {
		return 0, 0, Decode_Error_Unexpected_Eof{}
	}

	// Unrolled varint decoding split into three 32-bit accumulators to reduce
	// 64-bit arithmetic on 32-bit targets and improve pipelining everywhere.

	b: u8 = bytes_[0]
	part0: u32 = u32(b)
	if b < 0x80 {
		return u64(part0), 1, nil
	}
	part0 -= 0x80

	b = bytes_[1]
	part0 += u32(b) << 7
	if b < 0x80 {
		return u64(part0), 2, nil
	}
	part0 -= 0x80 << 7

	b = bytes_[2]
	part0 += u32(b) << 14
	if b < 0x80 {
		return u64(part0), 3, nil
	}
	part0 -= 0x80 << 14

	b = bytes_[3]
	part0 += u32(b) << 21
	if b < 0x80 {
		return u64(part0), 4, nil
	}
	part0 -= 0x80 << 21

	value = u64(part0)

	b = bytes_[4]
	part1: u32 = u32(b)
	if b < 0x80 {
		return value + (u64(part1) << 28), 5, nil
	}
	part1 -= 0x80

	b = bytes_[5]
	part1 += u32(b) << 7
	if b < 0x80 {
		return value + (u64(part1) << 28), 6, nil
	}
	part1 -= 0x80 << 7

	b = bytes_[6]
	part1 += u32(b) << 14
	if b < 0x80 {
		return value + (u64(part1) << 28), 7, nil
	}
	part1 -= 0x80 << 14

	b = bytes_[7]
	part1 += u32(b) << 21
	if b < 0x80 {
		return value + (u64(part1) << 28), 8, nil
	}
	part1 -= 0x80 << 21

	value += u64(part1) << 28

	b = bytes_[8]
	part2: u32 = u32(b)
	if b < 0x80 {
		return value + (u64(part2) << 56), 9, nil
	}
	part2 -= 0x80

	b = bytes_[9]
	part2 += u32(b) << 7

	// 10th byte: only bit 0 maps to bit 63 of the result. A byte >= 0x02
	// means either overflow bits are set or the continuation bit implies an
	// 11th byte — both are malformed.
	if b >= 0x02 {
		return 0, 0, Decode_Error_Varint_Too_Long{}
	}

	return value + (u64(part2) << 56), 10, nil
}

// Byte-at-a-time varint decode for a buffer that ends inside the varint.
//
// Consumes the bytes it reads, also when it fails.
@(private)
decode_varint_slow :: proc(buf: ^[]u8) -> (value: u64, err: Decode_Error) {
	shift: u32 = 0
	limit := min(10, len(buf^))
	for _ in 0 ..< limit {
		byte_ := buf[0]
		buf^ = buf[1:]
		if shift < 63 {
			value |= u64(byte_ & 0x7F) << shift
			if byte_ < 0x80 {
				return value, nil
			}
			shift += 7
		} else {
			// 10th byte: only bit 0 maps to bit 63 of the result. A byte
			// > 0x01 means either data overflow (bits 1-6 set) or an 11th
			// byte (continuation bit 0x80 set). This is equivalent to the
			// `b >= 0x02` check in `decode_varint_slice`.
			if byte_ > 0x01 {
				return 0, Decode_Error_Varint_Too_Long{}
			}
			value |= u64(byte_) << 63
			return value, nil
		}
	}
	return 0, Decode_Error_Unexpected_Eof{}
}

// Skip one field value from `buf` according to the wire type in `tag`.
//
// Advances past unknown or unrecognised fields during decoding. After this
// call `buf` is positioned immediately after the skipped field, ready for
// the next tag.
//
// Returns an error if the buffer is too short, or if the wire type is a
// stray `End_Group`.
skip_field :: proc(tag: Tag, buf: ^[]u8) -> Decode_Error {
	return skip_field_depth(tag, buf, RECURSION_LIMIT)
}

// Verify a decoded tag carries the expected wire type.
//
// Returns `Decode_Error_Wire_Type_Mismatch` when `tag`'s wire type is not
// `expected`.
check_wire_type :: proc(tag: Tag, expected: Wire_Type) -> Decode_Error {
	if tag.wire_type != expected {
		return wire_type_mismatch(tag, expected)
	}
	return nil
}

// Construct a `Decode_Error_Wire_Type_Mismatch` for `tag`.
//
// Also called directly by repeated-field readers that accept two wire types
// (packed + unpacked) and report the packed `Length_Delimited` form as
// expected.
wire_type_mismatch :: proc(tag: Tag, expected: Wire_Type) -> Decode_Error {
	return Decode_Error_Wire_Type_Mismatch {
		field_number = tag.field_number,
		expected = u8(expected),
		actual = u8(tag.wire_type),
	}
}

// Skip a field's payload, with an explicit recursion depth budget for groups.
//
// `depth` is the remaining nesting budget. For group fields this proc calls
// itself recursively, decrementing `depth` by one each level.
//
// Returns an error if the buffer is too short, if the wire type is
// `End_Group` (malformed stream), or if group nesting exceeds `depth`.
skip_field_depth :: proc(tag: Tag, buf: ^[]u8, depth: u32) -> Decode_Error {
	switch tag.wire_type {
	case .Varint:
		_ = decode_varint(buf) or_return
	case .Fixed64:
		if len(buf^) < 8 {
			return Decode_Error_Unexpected_Eof{}
		}
		buf^ = buf[8:]
	case .Length_Delimited:
		length := decode_varint(buf) or_return
		// Compared as u64: the length may not fit in an int.
		if u64(len(buf^)) < length {
			return Decode_Error_Unexpected_Eof{}
		}
		buf^ = buf[int(length):]
	case .Fixed32:
		if len(buf^) < 4 {
			return Decode_Error_Unexpected_Eof{}
		}
		buf^ = buf[4:]
	case .Start_Group:
		if depth == 0 {
			return Decode_Error_Recursion_Limit_Exceeded{}
		}
		nested_depth := depth - 1
		// Skip nested fields until the matching EndGroup tag.
		for {
			nested_tag := tag_decode(buf) or_return
			if nested_tag.wire_type == .End_Group {
				if nested_tag.field_number != tag.field_number {
					return Decode_Error_Invalid_End_Group(nested_tag.field_number)
				}
				break
			}
			skip_field_depth(nested_tag, buf, nested_depth) or_return
		}
	case .End_Group:
		// EndGroup is consumed by the StartGroup handler above; seeing one
		// here means the stream is malformed.
		return Decode_Error_Invalid_Wire_Type(tag.wire_type)
	}
	return nil
}
