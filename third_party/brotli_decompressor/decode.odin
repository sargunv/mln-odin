// Package brotli_decompressor decodes a whole Brotli stream in one call,
// `brotli_decompress_stream`, with the results of the brotli-decompressor crate
// 6.3.1 (BSD-3-Clause OR MIT). It is what WOFF2 fonts need: the output buffer
// has exactly the size that the font's table directory declares.
//
// The decoder itself is macOS's, libcompression. On other targets every stream
// fails.
package mln_third_party_brotli_decompressor

import "core:c"

// What one `brotli_decompress_stream` call did.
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
brotli_decompress_stream :: proc(input: []u8, output: []u8) -> (result: Brotli_Result, total_out: int) {
	return decompress_stream_platform(input, output)
}
