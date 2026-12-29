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
	if num_values == 0 {
		// FIXME: eventually there should not be a header anywhere at all
		if len(data) == 0 {
			return make([dynamic]u32, allocator), nil
		}
		return nil, Mlt_Error_Invalid_Fast_Pfor_Byte_Length(0)
	}

	if len(data) % 4 != 0 {
		return nil, Mlt_Error_Invalid_Fast_Pfor_Byte_Length(len(data))
	}
	num_words := len(data) / 4
	decoder_consume_items(u32, dec, num_words) or_return

	// Both branches are per stream, so neither word order nor codec is re-decided per word.
	out := make([dynamic]u32, allocator)
	defer if err != nil {
		delete(out)
	}
	switch kind {
	case .Block256_Be:
		input := make([]u32, num_words, allocator)
		defer delete(input, allocator)
		for &word, i in input {
			b := data[4 * i:4 * i + 4]
			word = u32(b[0]) << 24 | u32(b[1]) << 16 | u32(b[2]) << 8 | u32(b[3])
		}
		codec := fastpfor.fast_pfor_codec_default(allocator)
		defer fastpfor.fast_pfor_codec_destroy(&codec)
		if codec_err := fastpfor.fast_pfor_codec_decode(&codec, input, &out, num_values); codec_err != nil {
			return nil, mlt_error_from_fast_pfor_error(codec_err)
		}
	}

	// The codec rejects a short decode, so what is left over is block padding.
	excess := len(out) - int(num_values)
	if excess < 0 || excess > int(max(u32)) {
		return nil, Mlt_Error_Fast_Pfor_Decode{num_values, len(out)}
	}
	decoder_adjust(dec, u32(excess))
	resize(&out, int(num_values))

	return out, nil
}
