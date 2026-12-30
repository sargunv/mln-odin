#+test
#+private file
package mln_third_party_mlt_core

import "core:slice"
import "core:testing"

import "mln:support/testkit"

// Values packed at `width` bits each, least significant bit first, after the byte that says so.
// In temp memory.
pack :: proc(values: []u32, width: uint) -> []u8 {
	out := make([]u8, 1 + (len(values) * int(width) + 7) / 8, context.temp_allocator)
	out[0] = u8(width)
	for value, i in values {
		for bit in 0 ..< width {
			at := uint(i) * width + bit
			out[1 + at / 8] |= u8(value >> bit & 1) << (at % 8)
		}
	}
	return out
}

@(test)
port__codecs__bitpack__tests__packed_values_read_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_unpacked :: proc(t: ^testing.T, values: []u32, width: uint, loc := #caller_location) {
		packed := pack(values, width)
		narrow, narrow_err := bitpack_unpack(u32, packed, u32(len(values)))
		defer delete(narrow)
		testing.expectf(t, narrow_err == nil, "%s", error_text(narrow_err), loc = loc)
		testing.expectf(t, slice.equal(narrow[:], values), "%v", narrow, loc = loc)
		wide, wide_err := bitpack_unpack(u64, packed, u32(len(values)))
		defer delete(wide)
		testing.expectf(t, wide_err == nil, "%s", error_text(wide_err), loc = loc)
		testing.expect_value(t, len(wide), len(values), loc = loc)
		for value, i in wide {
			testing.expect_value(t, value, u64(values[i]), loc = loc)
		}
	}
	expect_unpacked(t, {}, 1)
	expect_unpacked(t, {0, 0, 0}, 1)
	expect_unpacked(t, {1, 0, 1, 1, 0, 0, 1, 0, 1}, 1)
	expect_unpacked(t, {0, 7, 3, 4, 5, 1}, 3)
	expect_unpacked(t, {255, 0, 128, 7}, 8)
	expect_unpacked(t, {0, 131_071, 65_536, 1}, 17)
	expect_unpacked(t, {max(u32), 0, 1}, 32)
}

@(test)
port__codecs__bitpack__tests__a_width_outside_the_codec_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	for width in ([]u8{0, 33}) {
		_, err := bitpack_unpack(u32, {width, 0}, 1)
		_, ok := err.(Mlt_Error_Parsing_Bit_Width)
		testing.expectf(t, ok, "%d: %s", width, error_text(err))
	}
}

@(test)
port__codecs__bitpack__tests__a_payload_without_a_width_byte_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := bitpack_unpack(u32, {}, 0)
	e, ok := err.(Mlt_Error_Invalid_Decoding_Stream_Size)
	testing.expectf(t, ok && e == {0, 1}, "%s", error_text(err))
}

@(test)
port__codecs__bitpack__tests__a_payload_of_the_wrong_length_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := bitpack_unpack(u32, {4, 0x21}, 4)
	e, ok := err.(Mlt_Error_Invalid_Decoding_Stream_Size)
	testing.expectf(t, ok && e == {1, 2}, "%s", error_text(err))
}
