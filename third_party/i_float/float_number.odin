package mln_third_party_i_float

import "core:math"

import "mln:support"

// Inclusive maximum absolute input coordinate for floating-point geometry,
// `2^500`. This does not limit adapter scales or the scalar's representable
// range.
F64_MAX_COORDINATE :: f64(0h5F30_0000_0000_0000)
// One greater than the largest exponent of a finite power of two.
F64_MAX_EXP :: i32(1024)

f64_is_finite :: proc(self: f64) -> bool {
	return support.is_finite(self)
}

// Whether this value is within the inclusive geometry input coordinate
// limits defined by `F64_MAX_COORDINATE`. NaN and infinity are rejected.
// This check does not apply to adapter scales or intermediate results.
f64_is_in_safe_range :: proc(self: f64) -> bool {
	return abs(self) <= F64_MAX_COORDINATE
}

// Truncates; saturates past the range of `i32`, and NaN is 0.
f64_to_i32 :: proc(self: f64) -> i32 {
	return support.saturating_cast(i32, self)
}

// Rounds half away from zero; saturates past the range of `i32`, and NaN is 0.
f64_to_round_i32 :: proc(self: f64) -> i32 {
	return support.saturating_cast(i32, math.round(self))
}

// Rounds half away from zero; saturates past the range of `i64`, and NaN is 0.
f64_to_round_i64 :: proc(self: f64) -> i64 {
	return support.saturating_cast(i64, math.round(self))
}
