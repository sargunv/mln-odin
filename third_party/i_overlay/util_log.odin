package mln_third_party_i_overlay

import "base:intrinsics"

// `2^ceil(bits / 2)` for the number of bits that `self` takes: roughly its
// square root, rounded up to a power of two; 1 for 0. The scan collections size
// their capacity by it.
@(private)
int_log2_sqrt :: proc(self: int) -> int {
	bits := 64 - uint(intrinsics.count_leading_zeros(u64(self)))
	return 1 << ((bits + 1) >> 1)
}
