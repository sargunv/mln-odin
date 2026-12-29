package mln_third_party_fastpfor

import "base:intrinsics"

// Bits of an element.
@(private)
FAST_PFOR_INT_WIDTH :: u8(32)

// Output words occupied by the exception bitmap.
@(private)
FAST_PFOR_INT_BITMAP_WORDS :: u32(1)

// Exception values grouped by bit-width bucket.
@(private)
Exception_Buffers :: [FAST_PFOR_INT_WIDTH + 1][dynamic]u32

// Per-bit-width frequency counts.
@(private)
Freqs :: [FAST_PFOR_INT_WIDTH + 1]u32

// Write positions into `Exception_Buffers`.
@(private)
Data_Pointers :: [FAST_PFOR_INT_WIDTH + 1]int

// Fresh, empty exception buffers, each made with `allocator` (no memory
// until they grow). Free each with `delete`.
@(private)
u32_exception_buffers_make :: proc(allocator := context.allocator) -> Exception_Buffers {
	buffers: Exception_Buffers
	for &buffer in buffers {
		buffer = make([dynamic]u32, allocator)
	}
	return buffers
}

// Number of significant bits, i.e. `WIDTH - leading_zeros` (0 for a zero value).
@(private)
u32_significant_bits :: proc(value: u32) -> u8 {
	return FAST_PFOR_INT_WIDTH - u8(intrinsics.count_leading_zeros(value))
}
