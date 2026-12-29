package mln_third_party_wuff

// Decompress a WOFF2 file using the built-in brotli decompressor
//
// Returns memory from `allocator`; free it with `delete`. Nothing is returned
// on error.
decompress_woff2 :: proc(raw_woff_data: []u8, allocator := context.allocator) -> (out: [dynamic]u8, err: Wuff_Err) {
	return decompress_woff2_with_custom_brotli(raw_woff_data, decompress_brotli, allocator)
}
