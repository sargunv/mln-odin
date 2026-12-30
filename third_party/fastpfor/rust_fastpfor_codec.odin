package mln_third_party_fastpfor

// The any-length `FastPFOR` codec: whole blocks of `FAST_PFOR_BLOCK_N` values
// in the sequential format, byte-identical to the C++ `FastPFor<8>` codec,
// then the remaining values as variable-byte data.
//
//     [ Blocks encoded data... ] [ Tail encoded data... ]
//
// There is no header above the two: the blocks' first word is their value
// count, 0 when the input has no whole block.
//
//     data: [600]u32 // 2 × 256 + 88 remainder
//     for &v, i in data do v = u32(i)
//     codec := fast_pfor_codec_default()
//     defer fast_pfor_codec_destroy(&codec)
//     encoded := make([dynamic]u32)
//     defer delete(encoded)
//     assert(fast_pfor_codec_encode(&codec, data[:], &encoded) == nil)
//     decoded := make([dynamic]u32)
//     defer delete(decoded)
//     assert(fast_pfor_codec_decode(&codec, encoded[:], &decoded, nil) == nil)
//
// Free with `fast_pfor_codec_destroy`.
Fast_PFor_Codec :: struct {
	block: Fast_PFor_Block, // Owned.
}

// Returns memory from `allocator`; free with `fast_pfor_codec_destroy`.
@(require_results)
fast_pfor_codec_default :: proc(allocator := context.allocator) -> Fast_PFor_Codec {
	return {block = fast_pfor_block_default(allocator)}
}

// Frees the codec's memory.
fast_pfor_codec_destroy :: proc(codec: ^Fast_PFor_Codec) {
	fast_pfor_block_destroy(&codec.block)
	codec^ = {}
}

// Compresses `input`, appending the words to `out`.
fast_pfor_codec_encode :: proc(codec: ^Fast_PFor_Codec, input: []u32, out: ^[dynamic]u32) -> Fast_PFor_Error {
	blocks, remainder := slice_to_blocks(input)
	fast_pfor_block_encode_blocks(&codec.block, blocks, out) or_return
	return variable_byte_encode(remainder, out)
}

// Decompresses `input`, appending the values to `out`.
//
// When `expected_len` is set:
// - Rejects it if it exceeds `max_decompressed_len(len(input))`
// - Pre-allocates output capacity for that many elements
// - Returns `Decoded_Count_Mismatch` if the actual decoded count differs
//
// The hint is not trusted: values from untrusted metadata are capped before use.
fast_pfor_codec_decode :: proc(
	codec: ^Fast_PFor_Codec,
	input: []u32,
	out: ^[dynamic]u32,
	expected_len: Maybe(u32),
) -> Fast_PFor_Error {
	return decode_any_len(
		false,
		FAST_PFOR_BLOCK_N,
		&codec.block.exception_buffers,
		codec.block.page_size,
		input,
		out,
		expected_len,
	)
}

// Decompresses `input`, appending the values to `out`, which are `u32` or `u64`:
// blocks of 128 values in the interleaved layout, byte-identical to the C++
// `SIMDFastPFor<4>` codec for `u32` (C++ has none for `u64`), then the remaining
// values as variable-byte data. A stream carries no mark of its layout: one that
// `fast_pfor_codec_encode` made gives wrong values or an error here.
//
// `expected_len` is as `fast_pfor_codec_decode` has it. The working memory comes
// from `allocator`.
fast_pfor_interleaved_decode :: proc(
	input: []u32,
	out: ^[dynamic]$T,
	expected_len: Maybe(u32),
	allocator := context.allocator,
) -> Fast_PFor_Error where T == u32 ||
	T == u64 {
	exception_buffers: [size_of(T) * 8 + 1][dynamic]T
	for &buffer in exception_buffers {
		buffer = make([dynamic]T, allocator)
	}
	defer for buffer in exception_buffers {
		delete(buffer)
	}
	return decode_any_len(true, GROUP, &exception_buffers, DEFAULT_PAGE_SIZE, input, out, expected_len)
}

// `fast_pfor_codec_decode` for blocks of `N` values of the layout that
// `INTERLEAVED` chooses.
@(private = "file")
decode_any_len :: proc(
	$INTERLEAVED: bool,
	$N: u32,
	exception_buffers: ^[$BUCKETS][dynamic]$T,
	page_size: u32,
	input: []u32,
	out: ^[dynamic]T,
	expected_len: Maybe(u32),
) -> Fast_PFor_Error {
	start_len := len(out)
	block_expected: Maybe(u32)
	if expected, ok := expected_len.?; ok {
		check_expected_count(int(expected), len(input)) or_return
		reserve(out, len(out) + int(expected))
		block_expected = greatest_multiple(expected, N)
	}

	if len(input) == 0 {
		// Nothing decompresses from no input, so any `expected_len` above 0 was rejected above.
		return nil
	}

	consumed := decode_blocks(INTERLEAVED, N, exception_buffers, page_size, input, block_expected, out) or_return
	when T == u32 {
		variable_byte_decode(input[consumed:], out, nil) or_return
	} else {
		variable_byte_decode_wide(input[consumed:], out) or_return
	}

	if expected, ok := expected_len.?; ok {
		return check_decoded_count(len(out) - start_len, int(expected))
	}
	return nil
}
