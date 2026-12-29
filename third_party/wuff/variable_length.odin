package mln_third_party_wuff

// Copyright 2015 Google Inc. All Rights Reserved.
//
// Distributed under MIT license.
// See file LICENSE for detail or copy at https://opensource.org/licenses/MIT

// Helper functions for woff2 variable length types: 255UInt16 and UIntBase128

// Appends the next `n` bytes of `buf` to `out`. When fewer remain, `out` keeps
// `n` zero bytes appended and `buf` is not advanced.
@(private)
buf_try_read_bytes_into :: proc(buf: ^[]u8, n: int, out: ^[dynamic]u8) -> (err: Wuff_Err) {
	orig_len := len(out)
	resize(out, orig_len + n)
	return buf_try_copy_to_slice(buf, out[orig_len:])
}

// A 255UInt16. Based on section 6.1.1 of MicroType Express draft spec
@(private)
buf_try_get_variable_255_u16 :: proc(buf: ^[]u8) -> (value: u16, err: Wuff_Err) {
	WORD_CODE :: 253
	ONE_MORE_BYTE_CODE2 :: 254
	ONE_MORE_BYTE_CODE1 :: 255
	LOWEST_U_CODE :: 253

	code := buf_try_get_u8(buf) or_return
	switch code {
	case WORD_CODE:
		return buf_try_get_u16(buf)
	case ONE_MORE_BYTE_CODE1:
		return u16(buf_try_get_u8(buf) or_return) + LOWEST_U_CODE, nil
	case ONE_MORE_BYTE_CODE2:
		return u16(buf_try_get_u8(buf) or_return) + LOWEST_U_CODE * 2, nil
	}
	return u16(code), nil
}

@(private)
read_base128 :: proc(buf: ^[]u8) -> (value: u32, err: Wuff_Err) {
	result: u32 = 0
	for i in 0 ..< 5 {
		code := buf_try_get_u8(buf) or_return

		// Leading zeros are invalid.
		if i == 0 && code == 0x80 {
			return 0, .Generic_Error
		}
		// If any of the top seven bits are set then we're about to overflow.
		if (result & 0xfe000000) != 0 {
			return 0, .Generic_Error
		}

		result = (result << 7) | u32(code & 0x7f)
		if (code & 0x80) == 0 {
			return result, nil
		}
	}
	// Make sure not to exceed the size bound
	return 0, .Generic_Error
}
