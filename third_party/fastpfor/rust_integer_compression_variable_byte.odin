package mln_third_party_fastpfor

import "core:slice"

// Extract 7 bits from position i (with masking)
@(private = "file")
variable_byte_extract_7bits :: proc(val: u32, $I: u32) -> u8 {
	return u8((val >> (7 * I)) & ((1 << 7) - 1))
}

// Extract 7 bits from position i (without masking, for last byte)
@(private = "file")
variable_byte_extract_7bits_maskless :: proc(val: u32, $I: u32) -> u8 {
	return u8(val >> (7 * I))
}

// Compress `input_length` u32 values from `input[input_offset..]` into
// `output[output_offset..]` as packed variable-byte u8 values (stored in
// u32 words, padded to 4-byte alignment with `0xFF`).
//
// `output` must have room for five bytes per value plus three.
@(private)
variable_byte_compress_into_slice :: proc(
	input: []u32,
	input_length: u32,
	input_offset: ^u32,
	output: []u32,
	output_offset: ^u32,
) -> Fast_PFor_Error {
	if input_length == 0 {
		return nil
	}

	output_start := int(output_offset^)
	output_bytes := slice.reinterpret([]u8, output)[output_start * 4:]

	// Lemire format: last byte has high bit set (c >= 128 means end of value).
	byte_pos := 0
	for k in u64(input_offset^) ..< (u64(input_offset^) + u64(input_length)) {
		val := input[k]
		if val < (1 << 7) {
			output_bytes[byte_pos] = variable_byte_extract_7bits(val, 0) | (1 << 7)
			byte_pos += 1
		} else if val < (1 << 14) {
			output_bytes[byte_pos] = variable_byte_extract_7bits(val, 0)
			output_bytes[byte_pos + 1] = variable_byte_extract_7bits_maskless(val, 1) | (1 << 7)
			byte_pos += 2
		} else if val < (1 << 21) {
			output_bytes[byte_pos] = variable_byte_extract_7bits(val, 0)
			output_bytes[byte_pos + 1] = variable_byte_extract_7bits(val, 1)
			output_bytes[byte_pos + 2] = variable_byte_extract_7bits_maskless(val, 2) | (1 << 7)
			byte_pos += 3
		} else if val < (1 << 28) {
			output_bytes[byte_pos] = variable_byte_extract_7bits(val, 0)
			output_bytes[byte_pos + 1] = variable_byte_extract_7bits(val, 1)
			output_bytes[byte_pos + 2] = variable_byte_extract_7bits(val, 2)
			output_bytes[byte_pos + 3] = variable_byte_extract_7bits_maskless(val, 3) | (1 << 7)
			byte_pos += 4
		} else {
			output_bytes[byte_pos] = variable_byte_extract_7bits(val, 0)
			output_bytes[byte_pos + 1] = variable_byte_extract_7bits(val, 1)
			output_bytes[byte_pos + 2] = variable_byte_extract_7bits(val, 2)
			output_bytes[byte_pos + 3] = variable_byte_extract_7bits(val, 3)
			output_bytes[byte_pos + 4] = variable_byte_extract_7bits_maskless(val, 4) | (1 << 7)
			byte_pos += 5
		}
	}

	// Pad to 4-byte alignment with 0 (lemire uses 0, not 0xFF)
	for byte_pos % 4 != 0 {
		output_bytes[byte_pos] = 0
		byte_pos += 1
	}

	output_offset^ += u32(byte_pos / 4)
	input_offset^ += input_length

	return nil
}

// Decompress `input_length` u32 words of variable-byte data from
// `input[input_offset..]` into `output[output_offset..]`.
@(private)
variable_byte_decompress_from_u32_slice :: proc(
	input: []u32,
	input_length: u32,
	input_offset: ^u32,
	output: []u32,
	output_offset: ^u32,
) -> Fast_PFor_Error {
	if input_length == 0 {
		return nil
	}

	byte_length := int(input_length) * 4
	input_start := int(input_offset^)

	input_bytes := slice.reinterpret([]u8, input)[input_start * 4:input_start * 4 + byte_length]

	byte_pos := 0
	tmp_outpos := int(output_offset^)

	// Lemire format: high bit set (c >= 128) means last byte of value.
	// Fast path: process while we have at least 10 bytes remaining
	for byte_pos + 10 <= byte_length {
		v: u32 = 0
		bytes_read := 0

		for i in 0 ..< 5 {
			c := input_bytes[byte_pos + i]

			if i < 4 {
				v |= u32(c & 0x7F) << uint(i * 7)
				if c >= 128 {
					bytes_read = i + 1
					break
				}
			} else {
				// A u32 takes at most five bytes, so the fifth must end the value.
				if c < 128 {
					return Fast_PFor_Error_Not_Enough_Data{}
				}
				// For byte 4, use only 4 bits (total: 7*4 + 4 = 32 bits)
				v |= u32(c & 0x0F) << 28
				bytes_read = 5
			}
		}

		byte_pos += bytes_read
		if tmp_outpos >= len(output) {
			return Fast_PFor_Error_Output_Buffer_Too_Small{}
		}
		output[tmp_outpos] = v
		tmp_outpos += 1
	}

	// Slow path: process remaining bytes (lemire: c >= 128 = last byte)
	for byte_pos < byte_length {
		v: u32 = 0
		decoded := false
		for i in 0 ..< 5 {
			if byte_pos >= byte_length {
				break
			}
			c := input_bytes[byte_pos]
			byte_pos += 1
			if i < 4 {
				v |= u32(c & 0x7F) << uint(i * 7)
				if c >= 128 {
					decoded = true
					break
				}
			} else {
				// A u32 takes at most five bytes, so the fifth must end the value.
				if c < 128 {
					return Fast_PFor_Error_Not_Enough_Data{}
				}
				// 5th byte: only 4 bits contribute (7*4 bits already used)
				v |= u32(c & 0x0F) << 28
				decoded = true
			}
		}
		if decoded {
			if tmp_outpos >= len(output) {
				return Fast_PFor_Error_Output_Buffer_Too_Small{}
			}
			output[tmp_outpos] = v
			tmp_outpos += 1
		}
	}

	output_offset^ = u32(tmp_outpos)
	input_offset^ += input_length

	return nil
}

// Compress an arbitrary-length slice of values, appending the words to `out`.
variable_byte_encode :: proc(input: []u32, out: ^[dynamic]u32) -> Fast_PFor_Error {
	capacity := len(input) * 2 + 4
	start := len(out)
	resize(out, start + capacity)
	in_off: u32 = 0
	out_off: u32 = 0
	variable_byte_compress_into_slice(input, u32(len(input)), &in_off, out[start:], &out_off) or_return
	written := int(out_off)
	resize(out, start + written) // truncate
	return nil
}

// Decompress a previously compressed slice of `u32` values, appending them
// to `out`.
//
// When `expected_len` is set:
// - Rejects it if it exceeds `max_decompressed_len(len(input))`
// - Pre-allocates output capacity for that many elements
// - Returns `Decoded_Count_Mismatch` if the actual decoded count differs
//
// The hint is not trusted: values from untrusted metadata are capped before use.
variable_byte_decode :: proc(input: []u32, out: ^[dynamic]u32, expected_len: Maybe(u32)) -> Fast_PFor_Error {
	capacity: int
	if expected, ok := expected_len.?; ok {
		check_expected_count(int(expected), len(input)) or_return
		capacity = int(expected)
	} else {
		capacity = len(input) * 4
	}
	start := len(out)
	reserve(out, len(out) + capacity)
	resize(out, start + capacity)
	in_off: u32 = 0
	out_off: u32 = 0
	variable_byte_decompress_from_u32_slice(input, u32(len(input)), &in_off, out[start:], &out_off) or_return
	written := int(out_off)
	resize(out, start + written) // truncate
	if n, ok := expected_len.?; ok {
		check_decoded_count(written, int(n)) or_return
	}
	return nil
}

// Decompress a slice of `u64` values, of up to ten bytes each, appending them
// to `out`. A last value whose end is missing is dropped, as padding is.
@(private)
variable_byte_decode_wide :: proc(input: []u32, out: ^[dynamic]u64) -> Fast_PFor_Error {
	value: u64
	shift: uint
	for c in slice.reinterpret([]u8, input) {
		if shift >= 64 {
			return Fast_PFor_Error_Not_Enough_Data{}
		}
		value |= u64(c & 0x7F) << shift
		if c >= 0x80 {
			append(out, value)
			value, shift = 0, 0
		} else {
			shift += 7
		}
	}
	return nil
}
