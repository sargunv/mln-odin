#+test
#+private file
package mln_third_party_mlt_core

import "core:math/rand"
import "core:slice"
import "core:testing"

import "mln:support/testkit"
import fastpfor "mln:third_party/fastpfor"

PROPTEST_CASES :: 256

// The words `kind` codes `data` into, as bytes in the kind's word order. Free with `delete`.
encode :: proc(kind: Fast_PFor_Kind, data: []u32) -> []u8 {
	words := make([dynamic]u32)
	defer delete(words)
	out := make([dynamic]u8)
	switch kind {
	case .Block256_Be:
		codec := fastpfor.fast_pfor_codec_default()
		defer fastpfor.fast_pfor_codec_destroy(&codec)
		err := fastpfor.fast_pfor_codec_encode(&codec, data, &words)
		assert(err == nil)
		for w in words {
			append(&out, u8(w >> 24), u8(w >> 16), u8(w >> 8), u8(w))
		}
	case .Block128_Le:
		panic("nothing here encodes the blocks of v2")
	}
	return out[:]
}

// 3, 10, 17 and so on, 500 values, in temp memory.
five_hundred :: proc() -> []u32 {
	data := make([]u32, 500, context.temp_allocator)
	for &v, i in data {
		v = u32(i) * 7 + 3
	}
	return data
}

@(test)
port__codecs__fastpfor__tests__test_fastpfor_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	testkit.proptest(
		t,
		PROPTEST_CASES,
		proc(t: ^testing.T) {
			data := make([]u32, rand.int_max(100), context.temp_allocator)
			for &v in data {
				v = rand.uint32()
			}
			block128 := rand.int_max(2) == 1
			// FastPFor produces a non-empty output (VByte header) even for
			// empty input, but decode_fastpfor requires zero bytes when
			// num_values == 0, and the encoder writes none for no values.
			if len(data) == 0 {
				return
			}
			_ = block128
			kind := Fast_PFor_Kind.Block256_Be
			encoded := encode(kind, data)
			defer delete(encoded, context.allocator)
			d := decoder_default()
			defer decoder_destroy(&d)
			decoded, err := decode_fastpfor(encoded, u32(len(data)), kind, &d)
			defer delete(decoded)
			testing.expectf(t, err == nil, "%v", err)
			testing.expect(t, slice.equal(data, decoded[:]))
		},
	)
}

@(test)
port__codecs__fastpfor__tests__test_decode_fastpfor_empty__case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	kind := Fast_PFor_Kind.Block256_Be
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, err := decode_fastpfor({}, 0, kind, &d)
	defer delete(decoded)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, len(decoded), 0)
}

@(test)
port__codecs__fastpfor__tests__a_zero_value_stream_carrying_a_payload_is_rejected__case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	kind := Fast_PFor_Kind.Block256_Be
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := decode_fastpfor({0, 0, 0, 0}, 0, kind, &d)
	e, ok := err.(Mlt_Error_Invalid_Fast_Pfor_Byte_Length)
	testing.expectf(t, ok && e == 0, "%v", err)
}

@(test)
port__codecs__fastpfor__tests__a_payload_that_is_not_whole_words_is_rejected__case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	kind := Fast_PFor_Kind.Block256_Be
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := decode_fastpfor({0, 0, 0}, 1, kind, &d)
	e, ok := err.(Mlt_Error_Invalid_Fast_Pfor_Byte_Length)
	testing.expectf(t, ok && e == 3, "%v", err)
}

@(test)
port__codecs__fastpfor__tests__a_declared_count_the_codec_cannot_meet_is_rejected__case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	kind := Fast_PFor_Kind.Block256_Be
	data := five_hundred()
	encoded := encode(kind, data)
	defer delete(encoded, context.allocator)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, err := decode_fastpfor(encoded, 600, kind, &d)
	_, ok := err.(Mlt_Error_Fast_Pfor)
	testing.expectf(t, ok, "the codec must reject a short decode itself: %v", err)
}

@(test)
port__codecs__fastpfor__tests__decoding_past_the_memory_budget_is_rejected__case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	kind := Fast_PFor_Kind.Block256_Be
	data := five_hundred()
	encoded := encode(kind, data)
	defer delete(encoded, context.allocator)
	d := starved_dec()
	defer decoder_destroy(&d)
	_, err := decode_fastpfor(encoded, 500, kind, &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%v", err)
}

// 128 zeros packed at width 0 in the blocks of v2, for either element width.
V2_ZEROS := []u32le{128, 1, 2, 0, 0, 0}

@(test)
port__codecs__fastpfor__tests__v2_blocks_decode_as_little_endian_words :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, err := decode_fastpfor(slice.to_bytes(V2_ZEROS), 128, .Block128_Le, &d)
	defer delete(decoded)
	testing.expectf(t, err == nil, "%s", error_text(err))
	testing.expect_value(t, len(decoded), 128)
	testing.expect(t, slice.all_of(decoded[:], 0))
	_, order_err := decode_fastpfor(slice.to_bytes(V2_ZEROS), 128, .Block256_Be, &d)
	_, ok := order_err.(Mlt_Error_Fast_Pfor)
	testing.expectf(t, ok, "%s", error_text(order_err))
}

@(test)
port__codecs__fastpfor__tests__u64_lanes_are_word_pairs_low_word_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	words := []u32le{128, 5, 0, 0, 0xFFFF_FFFF, 0xFFFF_FFFF, 2, 1, 0, 0}
	d := decoder_default()
	defer decoder_destroy(&d)
	decoded, err := decode_fastpfor_u64(slice.to_bytes(words), 128, &d)
	defer delete(decoded)
	testing.expectf(t, err == nil, "%s", error_text(err))
	testing.expect_value(t, len(decoded), 128)
	for value, i in decoded {
		testing.expect_value(t, value, u64(i % 2))
	}
}

@(test)
port__codecs__fastpfor__tests__v2_payloads_that_miss_their_count_are_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := decoder_default()
	defer decoder_destroy(&d)
	_, short_err := decode_fastpfor(slice.to_bytes(V2_ZEROS), 129, .Block128_Le, &d)
	_, short_ok := short_err.(Mlt_Error_Fast_Pfor)
	testing.expectf(t, short_ok, "%s", error_text(short_err))
	_, empty_err := decode_fastpfor({0, 0, 0, 0}, 0, .Block128_Le, &d)
	empty, empty_ok := empty_err.(Mlt_Error_Invalid_Fast_Pfor_Byte_Length)
	testing.expectf(t, empty_ok && empty == 0, "%s", error_text(empty_err))
	_, bytes_err := decode_fastpfor({0, 0, 0}, 1, .Block128_Le, &d)
	bytes, bytes_ok := bytes_err.(Mlt_Error_Invalid_Fast_Pfor_Byte_Length)
	testing.expectf(t, bytes_ok && bytes == 3, "%s", error_text(bytes_err))
}

@(test)
port__codecs__fastpfor__tests__decoding_v2_past_the_memory_budget_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := starved_dec()
	defer decoder_destroy(&d)
	_, err := decode_fastpfor(slice.to_bytes(V2_ZEROS), 128, .Block128_Le, &d)
	_, ok := err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, ok, "%s", error_text(err))
	_, wide_err := decode_fastpfor_u64(slice.to_bytes(V2_ZEROS), 128, &d)
	_, wide_ok := wide_err.(Mlt_Error_Memory_Limit_Exceeded)
	testing.expectf(t, wide_ok, "%s", error_text(wide_err))
}
