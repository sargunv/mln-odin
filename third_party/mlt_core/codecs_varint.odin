package mln_third_party_mlt_core

// Parse a single varint (variable-length integer) from the input, returning
// the remaining bytes and the decoded value.
//
// Validates canonical encoding: a multibyte varint must not have a trailing
// zero byte (which would mean it could have been encoded in fewer bytes).
parse_varint :: #force_inline proc($T: typeid, input: []u8) -> (rest: []u8, value: T, err: Mlt_Error) {
	v, consumed, ok := var_int_decode_var(T, input)
	if !ok {
		for b in input {
			if b & 0x80 == 0 {
				return nil, {}, Mlt_Error_Var_Int_Overflow(size_of(T) * 8)
			}
		}
		return nil, {}, Mlt_Error_Buffer_Underflow{u32(min(len(input) + 1, int(max(u32)))), len(input)}
	}
	// A varint is canonical if its last byte is non-zero (for multibyte
	// encodings). Value 0 must be encoded as a single 0x00 byte. For multibyte
	// VarInts, the last byte (without a continuation bit) must be non-zero.
	// With more bytes than needed, a decoded tile would not encode to the same
	// bytes.
	if consumed > 1 && input[consumed - 1] == 0 {
		return nil, {}, Mlt_Error_Non_Canonical_Var_Int{}
	}
	return input[consumed:], v, nil
}

// Parse `size` varints of wire type `T` into a `[dynamic]T`, charging `dec` for
// the output allocation.
//
// Returns memory from `allocator`; free with `delete`.
parse_varint_list :: proc(
	$T: typeid,
	input: []u8,
	size: u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	rest: []u8,
	values: [dynamic]T,
	err: Mlt_Error,
) {
	CONTINUATION_BITS :: u64(0x8080_8080_8080_8080)
	input := input
	remaining := int(size)
	out := decoder_alloc(T, dec, remaining, allocator) or_return
	defer if err != nil {
		delete(out)
	}
	for remaining > 0 {
		if remaining >= 8 && len(input) >= 8 {
			chunk := input[:8]
			word :=
				u64(chunk[0]) |
				u64(chunk[1]) << 8 |
				u64(chunk[2]) << 16 |
				u64(chunk[3]) << 24 |
				u64(chunk[4]) << 32 |
				u64(chunk[5]) << 40 |
				u64(chunk[6]) << 48 |
				u64(chunk[7]) << 56
			if word & CONTINUATION_BITS == 0 {
				for b in chunk {
					append(&out, T(b))
				}
				input = input[8:]
				remaining -= 8
				continue
			}
		}
		val: T
		input, val = parse_varint(T, input) or_return
		append(&out, val)
		remaining -= 1
	}
	return input, out, nil
}

// Parse varints of wire type `T` until `input` is exhausted, charging `dec`
// for the output allocation.
//
// Used for v2 interleaved-RLE streams, whose `(run, value)` pair count is not
// stored on the wire - the data is scanned to the stream's `byte_length`.
// Every varint occupies at least one byte, so `len(input)` bounds the
// element count for the budget pre-charge.
//
// Returns memory from `allocator`; free with `delete`.
parse_varint_list_all :: proc(
	$T: typeid,
	input: []u8,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	values: [dynamic]T,
	err: Mlt_Error,
) {
	input := input
	alloc_size := len(input)
	out := decoder_alloc(T, dec, alloc_size, allocator) or_return
	defer if err != nil {
		delete(out)
	}
	for len(input) != 0 {
		val: T
		input, val = parse_varint(T, input) or_return
		append(&out, val)
	}
	// Infallible: every varint consumes at least one byte, so len(out) <= alloc_size.
	decoder_adjust_alloc(dec, out[:], alloc_size) or_return
	return out, nil
}
