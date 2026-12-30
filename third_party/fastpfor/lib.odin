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
// (testdata/README.md). `fast_pfor_interleaved_decode` reads the interleaved
// layout (the C++ `SIMDFastPFor<4>` format) of blocks of 128 `u32` or `u64`
// values, which this package doesn't write.
package mln_third_party_fastpfor
