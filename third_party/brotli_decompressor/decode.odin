// Package brotli_decompressor decodes a whole Brotli stream (RFC 7932) in one
// call, with the results of the brotli-decompressor crate 6.4.2 (BSD-3-Clause
// OR MIT). WOFF2 fonts and shader packs need it, and both declare the size of
// what they hold, so the caller brings an output buffer of that size.
//
// `brotli_decompress_stream` uses the system's decoder where there is one,
// macOS's libcompression, and elsewhere `brotli_decompress_stream_portable`,
// the decoder of this package.
package mln_third_party_brotli_decompressor

import "core:c"

// What one decode did.
Brotli_Result :: enum c.int {
	// The stream ended, and all of its output fit.
	Result_Success    = 1,
	// The input ended before the stream did.
	Needs_More_Input  = 2,
	// The output filled before the stream ended.
	Needs_More_Output = 3,
	// The stream is corrupt.
	Result_Failure    = 0,
}

// Decodes the Brotli stream at the start of `input` into `output`, and returns
// what happened and `total_out`, the number of bytes it wrote to the start of
// `output`.
//
// It never writes past `len(output)`, so the output's length bounds what a
// stream can make: one that would expand further returns `.Needs_More_Output`
// with `output` full. Bytes of `input` after the end of the stream (WOFF2's
// padding) are left unread and don't change the result.
//
// `allocator` serves the decoder's own buffers, which are freed on return.
brotli_decompress_stream :: proc(
	input: []u8,
	output: []u8,
	allocator := context.allocator,
) -> (
	result: Brotli_Result,
	total_out: int,
) {
	return decompress_stream_platform(input, output, allocator)
}
