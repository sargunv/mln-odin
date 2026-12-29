package mln_third_party_mlt_core

import "mln:support"

// Split `size` bytes off the front of `input`.
// Borrowed: `value` and `rest` are views of `input`.
@(require_results)
take :: #force_inline proc(input: []u8, size: u32) -> (rest: []u8, value: []u8, err: Mlt_Error) {
	n := int(size)
	if n > len(input) {
		return nil, nil, Mlt_Error_Unable_To_Take(size)
	}
	return input[n:], input[:n], nil
}

// Parse a length-prefixed UTF-8 string from the input.
// Borrowed: `value` is a view of `input`.
@(require_results)
parse_string :: proc(input: []u8) -> (rest: []u8, value: string, err: Mlt_Error) {
	after_length, length := parse_varint(u32, input) or_return
	after_string, bytes := take(after_length, length) or_return
	if utf8_err, ok := support.utf8_validate(bytes); !ok {
		return nil, "", Mlt_Error_Utf8(utf8_err)
	}
	return after_string, string(bytes), nil
}

// Parse a single byte from the input.
@(require_results)
parse_u8 :: proc(input: []u8) -> (rest: []u8, value: u8, err: Mlt_Error) {
	if len(input) == 0 {
		return nil, 0, Mlt_Error_Unable_To_Take(1)
	}
	return input[1:], input[0], nil
}

// Decode an optional presence stream, combining it with the dense values.
// A non-optional column has every feature present.
// Otherwise decodes the bitvector and checks its set-bit count matches `len(values)`.
//
// Takes ownership of `values`: on success they move into the result, on error
// they are freed.
decode_presence :: proc(
	presence: Raw_Presence,
	values: [dynamic]$T,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	present: Present_Values(T),
	err: Mlt_Error,
) {
	values := values
	defer if err != nil {
		delete(values)
	}
	bits: Bit_Slice
	switch p in presence {
	case Raw_Presence_All_Present:
		return {values = values}, nil
	case Raw_Stream:
		bits = raw_stream_decode_bitvec(p, dec, allocator) or_return
	}
	set_count := bit_slice_count_ones(&bits, bits.len)
	if set_count != len(values) {
		bit_slice_destroy(&bits)
		return {}, Mlt_Error_Presence_Value_Count_Mismatch{set_count, len(values)}
	}
	return present_values_with_bits(bits, values), nil
}
