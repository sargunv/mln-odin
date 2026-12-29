// Package fastpfor has [FastPFOR](https://github.com/fast-pack/FastPFor)
// integer compression ([Decoding billions of integers per second through
// vectorization, 2012](https://arxiv.org/abs/1209.2137)), as the fastpfor crate
// 0.10.1 (MIT OR Apache-2.0) implements it.
//
//	codec := fast_pfor_codec_default()
//	defer fast_pfor_codec_destroy(&codec)
//	words := make([dynamic]u32)
//	defer delete(words)
//	fast_pfor_codec_encode(&codec, values, &words) or_return
//	decoded := make([dynamic]u32)
//	defer delete(decoded)
//	fast_pfor_codec_decode(&codec, words[:], &decoded, u32(len(values))) or_return
//
// `Fast_PFor_Codec` takes any number of values: it is a `Fast_PFor_Block` of
// 256-value blocks in the sequential layout (the C++ `FastPFor<8>` format),
// followed by a variable-byte tail. Its words equal the crate's
// (testdata/README.md). The interleaved layout, `u64` values and blocks of 128
// values are not supported.
package mln_third_party_fastpfor
