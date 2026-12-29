package mln_third_party_i_float

import "base:intrinsics"

U64_BITS :: u32(64)
U64_HALF_BITS :: u32(32)
U64_HALF_MASK :: u64(0xFFFF_FFFF)
U64_LAST_BIT_INDEX :: u32(63)
U64_MAX :: max(u64)
U64_LAST_BIT :: u64(1) << U64_LAST_BIT_INDEX

u64_leading_zeros :: proc(self: u64) -> u32 {
	return u32(intrinsics.count_leading_zeros(self))
}

// The floor of the base-2 logarithm. `self` must be positive.
u64_ilog2 :: proc(self: u64) -> u32 {
	assert(self > 0, "argument of integer logarithm must be positive")
	return 63 - u64_leading_zeros(self)
}

// The floor of the square root.
u64_isqrt :: proc(self: u64) -> u64 {
	// The digit-by-digit (base 4) method.
	if self < 2 {
		return self
	}
	op := self
	res: u64
	one := u64(1) << (u64_ilog2(self) & ~u32(1))
	for one != 0 {
		if op >= res + one {
			op -= res + one
			res = (res >> 1) + one
		} else {
			res >>= 1
		}
		one >>= 2
	}
	return res
}
