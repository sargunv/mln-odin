#+build !darwin
package mln_third_party_brotli_decompressor

// Off Apple there is no system Brotli decoder: every stream fails, so WOFF2
// fonts don't load there.
@(private)
decompress_stream_platform :: proc(input: []u8, output: []u8) -> (result: Brotli_Result, total_out: int) {
	return .Result_Failure, 0
}
