package mln_third_party_fastpfor

import "base:intrinsics"
import "core:slice"

// The most values that `compressed_words` words can decompress to.
//
// A decoder rejects a claimed count above it before it allocates, so
// malicious or corrupted data cannot trigger a large allocation.
max_decompressed_len :: proc(compressed_words: int) -> int {
	// `compressed_words` is a length, never negative.
	product, overflow := intrinsics.overflow_mul(compressed_words, 1024)
	return max(int) if overflow else product
}

// Split a flat `[]u32` into whole blocks and the sub-block remainder without
// copying.
//
// The first result is the largest aligned prefix; the second is the
// sub-block remainder (`0..FAST_PFOR_BLOCK_N - 1` values) that the caller
// must handle separately (e.g. as a variable-byte tail). Both alias
// `input`.
//
//     data: [600]u32 // 2 × 256 + 88 remainder
//     blocks, remainder := slice_to_blocks(data[:])
//     assert(len(blocks) == 2)
//     assert(len(remainder) == 88)
@(require_results)
slice_to_blocks :: proc(input: []u32) -> (blocks: [][FAST_PFOR_BLOCK_N]u32, remainder: []u32) {
	aligned := len(input) - len(input) % FAST_PFOR_BLOCK_N
	return slice.reinterpret([][FAST_PFOR_BLOCK_N]u32, input[:aligned]), input[aligned:]
}
