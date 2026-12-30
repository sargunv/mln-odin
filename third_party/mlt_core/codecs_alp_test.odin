#+test
#+private file
package mln_third_party_mlt_core

import "core:testing"

import "mln:support/testkit"

@(test)
port__codecs__alp__tests__decoding_multiplies_by_the_reciprocal :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := alp_decode(f64, {3, -25}, {e = 1, f = 0})
	defer delete(values)
	testing.expect_value(t, len(values), 2)
	// Dividing by ten would give 0.3.
	testing.expect_value(t, transmute(u64)values[0], transmute(u64)f64(0.300_000_000_000_000_04))
	testing.expect_value(t, values[1], -2.5)
}

@(test)
port__codecs__alp__tests__f32_values_are_scaled_as_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := alp_decode(f32, {123, 7}, {e = 16, f = 14})
	defer delete(values)
	testing.expect_value(t, len(values), 2)
	testing.expect_value(t, values[0], f32(1.23))
	testing.expect_value(t, values[1], f32(0.07))
}
