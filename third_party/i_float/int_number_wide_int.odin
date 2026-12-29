package mln_third_party_i_float

import "base:intrinsics"


// The absolute value as an unsigned integer; exact for `min(i64)`.
i64_unsigned_abs :: proc(self: i64) -> u64 {
	return u64(0) - u64(self) if self < 0 else u64(self)
}

// -1, 0 or 1 by the sign of `self`.
i64_signum :: proc(self: i64) -> i64 {
	return -1 if self < 0 else 1 if self > 0 else 0
}

// The floor of the base-2 logarithm. `self` must be positive.
i64_ilog2 :: proc(self: i64) -> u32 {
	assert(self > 0, "argument of integer logarithm must be positive")
	return 63 - u32(intrinsics.count_leading_zeros(u64(self)))
}

// The floor of the square root. `self` must not be negative.
i64_isqrt :: proc(self: i64) -> i64 {
	assert(self >= 0, "argument of integer square root cannot be negative")
	return i64(u64_isqrt(u64(self)))
}
