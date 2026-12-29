#+build !darwin
package mln_third_party_brotli_decompressor

import "base:runtime"

@(private)
decompress_stream_platform :: proc(
	input: []u8,
	output: []u8,
	allocator: runtime.Allocator,
) -> (
	result: Brotli_Result,
	total_out: int,
) {
	return brotli_decompress_stream_portable(input, output, allocator)
}
