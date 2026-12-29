package mln_third_party_glam

import "core:math"
import "core:math/linalg"
import "mln:support"

// Returns a vector with a length no more than `max_`.
@(require_results)
d_vec2_clamp_length_max :: proc "contextless" (v: [2]f64, max_: f64) -> [2]f64 {
	length_sq := linalg.length2(v)
	if length_sq > max_ * max_ {
		return max_ * (v / math.sqrt(length_sq))
	}
	return v
}

// Returns the sum of all elements of `v`.
@(require_results)
d_vec2_element_sum :: proc "contextless" (v: [2]f64) -> f64 {
	return v.x + v.y
}

// Creates a 2D vector containing `{cos(angle), sin(angle)}`. This can be used
// in conjunction with `d_vec2_rotate`, e.g.
// `d_vec2_rotate(d_vec2_from_angle(PI), {0, 1})` will create the vector `[-1,
// 0]` and rotate `{0, 1}` around it returning `{0, -1}`.
@(require_results)
d_vec2_from_angle :: proc "contextless" (angle: f64) -> [2]f64 {
	sin, cos := support.sin_cos(angle)
	return {cos, sin}
}

// Returns `true` if, and only if, all elements are finite. If any element is
// either `NaN`, positive or negative infinity, this will return `false`.
@(require_results)
d_vec2_is_finite :: proc "contextless" (v: [2]f64) -> bool {
	return f64_is_finite(v.x) && f64_is_finite(v.y)
}

// Computes the reciprocal of the length of `v`.
//
// For valid results, `v` must _not_ be of length zero.
@(require_results)
d_vec2_length_recip :: proc "contextless" (v: [2]f64) -> f64 {
	return 1.0 / linalg.length(v)
}

// A vector of the larger of each two elements, `rhs`'s if either is NaN or the
// two are zeros of either sign.
@(require_results)
d_vec2_max :: proc "contextless" (v, rhs: [2]f64) -> [2]f64 {
	return {v.x if v.x > rhs.x else rhs.x, v.y if v.y > rhs.y else rhs.y}
}

// Returns the larger element of `v`, or `v.y` if either is NaN.
@(require_results)
d_vec2_max_element :: proc "contextless" (v: [2]f64) -> f64 {
	return v.x if v.x > v.y else v.y
}

// Calculates the midpoint between `v` and `rhs`.
//
// The midpoint is the average of, or halfway point between, two vectors.
// `d_vec2_midpoint(a, b)` should yield the same result as
// `linalg.lerp(a, b, 0.5)` while being slightly cheaper to compute.
@(require_results)
d_vec2_midpoint :: proc "contextless" (v, rhs: [2]f64) -> [2]f64 {
	return (v + rhs) * 0.5
}

// A vector of the smaller of each two elements, `rhs`'s if either is NaN or the
// two are zeros of either sign.
@(require_results)
d_vec2_min :: proc "contextless" (v, rhs: [2]f64) -> [2]f64 {
	return {v.x if v.x < rhs.x else rhs.x, v.y if v.y < rhs.y else rhs.y}
}

// Returns `v` normalized to length 1.0.
//
// For valid results, `v` must be finite and _not_ of length zero, nor very
// close to zero.
//
// See also `d_vec2_try_normalize` and `d_vec2_normalize_or_zero`.
@(require_results)
d_vec2_normalize :: proc "contextless" (v: [2]f64) -> [2]f64 {
	return v * d_vec2_length_recip(v)
}

// Returns `v` normalized to length 1.0 if possible, else returns a fallback
// value.
//
// In particular, if the input is zero (or very close to zero), or non-finite,
// the result of this operation will be the fallback value.
//
// See also `d_vec2_try_normalize`.
@(require_results)
d_vec2_normalize_or :: proc "contextless" (v, fallback: [2]f64) -> [2]f64 {
	rcp := d_vec2_length_recip(v)
	if f64_is_finite(rcp) && rcp > 0.0 {
		return v * rcp
	}
	return fallback
}

// Returns `v` normalized to length 1.0 if possible, else returns zero.
//
// In particular, if the input is zero (or very close to zero), or non-finite,
// the result of this operation will be zero.
//
// See also `d_vec2_try_normalize`.
@(require_results)
d_vec2_normalize_or_zero :: proc "contextless" (v: [2]f64) -> [2]f64 {
	return d_vec2_normalize_or(v, {})
}

// Returns a vector that is equal to `v` rotated by 90 degrees.
@(require_results)
d_vec2_perp :: proc "contextless" (v: [2]f64) -> [2]f64 {
	return {-v.y, v.x}
}

// Returns `rhs` rotated by the angle of `v`. If `v` is normalized, then this is
// just rotation. This is what you usually want. Otherwise, it will be like a
// rotation with a multiplication by `v`'s length.
//
// This can be used in conjunction with `d_vec2_from_angle`, e.g.
// `d_vec2_rotate(d_vec2_from_angle(PI), {0, 1})` will create the vector
// `[-1, 0]` and rotate `{0, 1}` around it returning `{0, -1}`.
@(require_results)
d_vec2_rotate :: proc "contextless" (v, rhs: [2]f64) -> [2]f64 {
	return {v.x * rhs.x - v.y * rhs.y, v.y * rhs.x + v.x * rhs.y}
}

// Returns a vector containing the nearest integer to a number for each element
// of `v`. Round half-way cases away from 0.0.
@(require_results)
d_vec2_round :: proc "contextless" (v: [2]f64) -> [2]f64 {
	return {support.round(v.x), support.round(v.y)}
}

// Returns `v` normalized to length 1.0 if possible.
//
// `ok` is false if the input is zero (or very close to zero), or non-finite.
//
// See also `d_vec2_normalize_or_zero`.
@(require_results)
d_vec2_try_normalize :: proc "contextless" (v: [2]f64) -> (unit: [2]f64, ok: bool) {
	rcp := d_vec2_length_recip(v)
	if f64_is_finite(rcp) && rcp > 0.0 {
		return v * rcp, true
	}
	return
}
