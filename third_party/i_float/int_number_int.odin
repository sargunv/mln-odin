package mln_third_party_i_float

import "base:intrinsics"

I32_BITS :: u32(32)
I32_MAX :: max(i32)
I32_MIN :: min(i32)

// The floor of the base-2 logarithm. `self` must be positive.
i32_ilog2 :: proc(self: i32) -> u32 {
	assert(self > 0, "argument of integer logarithm must be positive")
	return 31 - u32(intrinsics.count_leading_zeros(u32(self)))
}
