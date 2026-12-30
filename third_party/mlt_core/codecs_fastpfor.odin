package mln_third_party_mlt_core

import fastpfor "mln:third_party/fastpfor"

// Decode `FastPFOR`-compressed data using the composite codec protocol.
//
// The Java MLT encoder uses `Composition(FastPFOR(), VariableByte())`, matching
// the C++ `CompositeCodec<FastPFor<8>, VariableByte>`. The wire format is:
//
// 1. First u32 = number of compressed u32 words from the primary codec (`FastPFor`)
// 2. Next N u32 words = primary codec (`FastPFor`) compressed data
// 3. Remaining u32 words = secondary codec (`VByte`) compressed data
//
// `Fast_PFor_Kind` fixes both the block size and the order the words are stored in.
//
// Returns memory from `allocator`; free with `delete`.
decode_fastpfor :: proc(
	data: []u8,
	num_values: u32,
	kind: Fast_PFor_Kind,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	result: [dynamic]u32,
	err: Mlt_Error,
) {
	words := fastpfor_words(u32, data, num_values, kind, dec, allocator) or_return
	defer delete(words, allocator)
	out := make([dynamic]u32, allocator)
	if num_values == 0 {
		return out, nil
	}
	codec_err: fastpfor.Fast_PFor_Error
	switch kind {
	case .Block256_Be:
		codec := fastpfor.fast_pfor_codec_default(allocator)
		defer fastpfor.fast_pfor_codec_destroy(&codec)
		codec_err = fastpfor.fast_pfor_codec_decode(&codec, words, &out, num_values)
	case .Block128_Le:
		codec_err = fastpfor.fast_pfor_interleaved_decode(words, &out, num_values, allocator)
	}
	if codec_err != nil {
		delete(out)
		return nil, mlt_error_from_fast_pfor_error(codec_err)
	}
	return out, nil
}

// Decode a v2 `FastPFOR` stream of 64-bit values, which has the one form of `.Block128_Le`:
// 128-value blocks of two `u64` lanes, in little-endian words.
//
// Returns memory from `allocator`; free with `delete`.
decode_fastpfor_u64 :: proc(
	data: []u8,
	num_values: u32,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	result: [dynamic]u64,
	err: Mlt_Error,
) {
	words := fastpfor_words(u64, data, num_values, .Block128_Le, dec, allocator) or_return
	defer delete(words, allocator)
	out := make([dynamic]u64, allocator)
	if num_values == 0 {
		return out, nil
	}
	if codec_err := fastpfor.fast_pfor_interleaved_decode(words, &out, num_values, allocator); codec_err != nil {
		delete(out)
		return nil, mlt_error_from_fast_pfor_error(codec_err)
	}
	return out, nil
}

// The words of a stream of `num_values` values of `T`, in the order `kind` stores them.
// Charges `dec` for them and for the decoded values. No values have no words.
//
// Returns memory from `allocator`; free with `delete(words, allocator)`.
@(private = "file")
fastpfor_words :: proc(
	$T: typeid,
	data: []u8,
	num_values: u32,
	kind: Fast_PFor_Kind,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	words: []u32,
	err: Mlt_Error,
) {
	if num_values == 0 {
		// FIXME: eventually there should not be a header anywhere at all
		if len(data) == 0 {
			return nil, nil
		}
		return nil, Mlt_Error_Invalid_Fast_Pfor_Byte_Length(0)
	}
	if len(data) % 4 != 0 {
		return nil, Mlt_Error_Invalid_Fast_Pfor_Byte_Length(len(data))
	}
	decoder_consume_items(u32, dec, len(data) / 4) or_return
	decoder_consume_items(T, dec, int(num_values)) or_return
	words = make([]u32, len(data) / 4, allocator)
	for &word, i in words {
		b := data[4 * i:4 * i + 4]
		switch kind {
		case .Block256_Be:
			word = u32(b[0]) << 24 | u32(b[1]) << 16 | u32(b[2]) << 8 | u32(b[3])
		case .Block128_Le:
			word = u32(b[0]) | u32(b[1]) << 8 | u32(b[2]) << 16 | u32(b[3]) << 24
		}
	}
	return words, nil
}
