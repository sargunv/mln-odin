package mln_third_party_wuff

import "base:intrinsics"

// Why a file did not decode, without any detail. `.None` is success.
Wuff_Err :: enum u8 {
	None,
	Generic_Error,
}

// Whether `a + b` overflows a `u32`.
@(private)
u32_will_overflow :: proc "contextless" (a, b: u32) -> bool {
	_, overflow := intrinsics.overflow_add(a, b)
	return overflow
}
