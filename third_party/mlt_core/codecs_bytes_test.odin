#+test
#+private file
package mln_third_party_mlt_core

import "core:math/rand"
import "core:slice"
import "core:testing"

import "mln:support/testkit"

PROPTEST_CASES :: 256

// Up to 99 random values, in temp memory.
draw_vec :: proc($T: typeid) -> []T {
	out := make([]T, rand.int_max(100), context.temp_allocator)
	for &v in out {
		when T == bool {
			v = rand.int_max(2) == 1
		} else {
			v = T(rand.uint64())
		}
	}
	return out
}

@(test)
port__codecs__bytes__tests__encode_bools_to_bytes_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		bools := draw_vec(bool)
		bytes := make([dynamic]u8)
		defer delete(bytes)
		data := encode_bools_to_bytes(bools, &bytes)
		packed := Bit_Slice {
			bytes = data,
			len   = len(bools),
		}
		for want, i in bools {
			bit, ok := bit_slice_get(&packed, i)
			testing.expect(t, ok && bit == want)
		}
	})
}

@(test)
port__codecs__bytes__tests__test_u32_bytes_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		data := draw_vec(u32)
		encoded := make([dynamic]u8, 0, len(data) * 4)
		defer delete(encoded)
		for val in data {
			append(&encoded, u8(val), u8(val >> 8), u8(val >> 16), u8(val >> 24))
		}
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded, err := decode_bytes_to_words(u32, encoded[:], u32(len(data)), &d)
		defer delete(decoded)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect(t, slice.equal(data, decoded[:]))
	})
}

@(test)
port__codecs__bytes__tests__test_u64_bytes_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(t, PROPTEST_CASES, proc(t: ^testing.T) {
		data := draw_vec(u64)
		encoded := make([dynamic]u8, 0, len(data) * 8)
		defer delete(encoded)
		for val in data {
			for shift in uint(0) ..< 8 {
				append(&encoded, u8(val >> (shift * 8)))
			}
		}
		d := decoder_default()
		defer decoder_destroy(&d)
		decoded, err := decode_bytes_to_words(u64, encoded[:], u32(len(data)), &d)
		defer delete(decoded)
		testing.expectf(t, err == nil, "%v", err)
		testing.expect(t, slice.equal(data, decoded[:]))
	})
}

@(test)
port__codecs__bytes__tests__decodes_u32_words_little_endian :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := []u8{0x04, 0x03, 0x02, 0x01, 0xDD, 0xCC, 0xBB, 0xAA}
	d := decoder_default()
	defer decoder_destroy(&d)
	u32s, err := decode_bytes_to_words(u32, bytes, 2, &d)
	defer delete(u32s)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, slice.equal(u32s[:], []u32{0x0102_0304, 0xAABB_CCDD}))
}

@(test)
port__codecs__bytes__tests__decodes_u64_words_little_endian :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := []u8{1, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0}
	d := decoder_default()
	defer decoder_destroy(&d)
	u64s, err := decode_bytes_to_words(u64, bytes, 2, &d)
	defer delete(u64s)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, slice.equal(u64s[:], []u64{1, 2}))
}

@(test)
port__codecs__bytes__tests__zero_words_decode_from_no_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	u32s, err := decode_bytes_to_words(u32, {}, 0, &d)
	defer delete(u32s)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(u32s), 0)
}

@(test)
port__codecs__bytes__tests__too_few_bytes_for_the_word_count_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := []u8{0x01, 0x02, 0x03, 0x04}
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := decode_bytes_to_words(u32, bytes, 2, &d)
	e, ok := err.(Mlt_Error_Invalid_Decoding_Stream_Size)
	testing.expectf(t, ok && e.actual == 4 && e.expected == 8, "%v", err)
}

@(test)
port__codecs__bytes__tests__trailing_bytes_after_the_word_count_are_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := []u8{0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C}
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := decode_bytes_to_words(u32, bytes, 2, &d)
	e, ok := err.(Mlt_Error_Invalid_Decoding_Stream_Size)
	testing.expectf(t, ok && e.actual == 12 && e.expected == 8, "%v", err)
}

@(test)
port__codecs__bytes__tests__a_maximal_word_count_fails_the_size_check_before_allocating :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := decode_bytes_to_words(u32, {0, 0, 0, 0}, max(u32), &d)
	e, ok := err.(Mlt_Error_Invalid_Decoding_Stream_Size)
	testing.expectf(t, ok && e.actual == 4 && e.expected == 17_179_869_180, "%v", err)
}

@(test)
port__codecs__bytes__tests__decoding_past_the_memory_budget_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes: [8]u8
	d := starved_dec()
	defer decoder_destroy(&d)
	_, err := decode_bytes_to_words(u32, bytes[:], 2, &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%v", err)
}

@(test)
port__codecs__bytes__tests__v1_fastpfor_decoding_into_u64_words_is_unsupported :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := physical_word_decode_fastpfor(u64, {}, 0, .Block256_Be, &d)
	e, ok := err.(Mlt_Error_Unsupported_Physical_Encoding)
	testing.expectf(t, ok && string(e) == "v1 FastPFOR of u64", "%v", err)
}

@(test)
port__codecs__bytes__tests__trailing_bytes_on_zero_words_are_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := []u8{0x01}
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := decode_bytes_to_words(u32, bytes, 0, &d)
	e, ok := err.(Mlt_Error_Invalid_Decoding_Stream_Size)
	testing.expectf(t, ok && e.actual == 1 && e.expected == 0, "%v", err)
}
