package mln_third_party_wuff

import "base:runtime"
import brotli_decompressor "mln:third_party/brotli_decompressor"

// The built-in `Decompress_Proc` of `decompress_woff2`: decompresses the Brotli
// stream at the start of `compressed_data`, which must end cleanly having made
// exactly `expected_size` bytes. Returns memory from `allocator`; nothing on
// failure.
@(private)
decompress_brotli :: proc(
	compressed_data: []u8,
	expected_size: int,
	allocator: runtime.Allocator,
) -> (
	output: [dynamic]u8,
	ok: bool,
) {
	// Allocate the output buffer once, up front, at exactly the (trusted)
	// expected size and decompress directly into it. `brotli_decompress_stream`
	// never writes past the end of the slice, so `expected_size` is a HARD
	// upper bound on the output: a stream that would expand further stops with
	// an error rather than driving an unbounded allocation. This mirrors the
	// reference C++ decoder, which decompresses into a fixed-size buffer and
	// rejects the result unless the decoded size matches exactly.
	output = make([dynamic]u8, expected_size, allocator)

	result, output_offset := brotli_decompressor.brotli_decompress_stream(compressed_data, output[:], allocator)

	// Require a clean end-of-stream producing exactly `expected_size` bytes. Any trailing WOFF2
	// padding bytes (up to 3, counted in `totalCompressedSize`) are harmless: the decoder reports
	// success at end-of-stream and simply leaves them unconsumed in the input.
	if result != .Result_Success || output_offset != expected_size {
		delete(output)
		return nil, false
	}

	return output, true
}
