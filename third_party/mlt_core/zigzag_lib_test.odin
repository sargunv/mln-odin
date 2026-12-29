#+test
#+private file
package mln_third_party_mlt_core

import "core:testing"

import "mln:support/testkit"

@(test)
port__zigzag__tests__known_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := zig_zag_encode(i32(0))
	testing.expect_value(t, result, 0)

	result = zig_zag_encode(i32(-1))
	testing.expect_value(t, result, 1)

	result = zig_zag_encode(i32(2147483647))
	testing.expect_value(t, result, 4294967294)

	result = zig_zag_encode(i32(-2147483648))
	testing.expect_value(t, result, 4294967295)
}

@(test)
port__zigzag__tests__all_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Iterated as i32, so the loop ends after `max(i16)` instead of wrapping.
	for wide in i32(min(i16)) ..= i32(max(i16)) {
		i := i16(wide)
		zig := zig_zag_encode(i)
		zag := zig_zag_decode(i16, zig)
		testing.expect_value(t, i, zag)
	}
}
