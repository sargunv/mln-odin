package mln_third_party_glam

import "core:math/linalg"
import "mln:support"

// Returns `true` if, and only if, all elements are finite. If any element is
// either `NaN`, positive or negative infinity, this will return `false`.
@(require_results)
d_vec3_is_finite :: proc "contextless" (v: [3]f64) -> bool {
	return f64_is_finite(v.x) && f64_is_finite(v.y) && f64_is_finite(v.z)
}

// Returns `true` if any elements are `NaN`.
@(require_results)
d_vec3_is_nan :: proc "contextless" (v: [3]f64) -> bool {
	return f64_is_nan(v.x) || f64_is_nan(v.y) || f64_is_nan(v.z)
}

// Computes the reciprocal of the length of `v`.
//
// For valid results, `v` must _not_ be of length zero.
@(require_results)
d_vec3_length_recip :: proc "contextless" (v: [3]f64) -> f64 {
	return 1.0 / linalg.length(v)
}

// A vector of the larger of each two elements, `rhs`'s if either is NaN or the
// two are zeros of either sign.
@(require_results)
d_vec3_max :: proc "contextless" (v, rhs: [3]f64) -> [3]f64 {
	return {v.x if v.x > rhs.x else rhs.x, v.y if v.y > rhs.y else rhs.y, v.z if v.z > rhs.z else rhs.z}
}

// A vector of the smaller of each two elements, `rhs`'s if either is NaN or the
// two are zeros of either sign.
@(require_results)
d_vec3_min :: proc "contextless" (v, rhs: [3]f64) -> [3]f64 {
	return {v.x if v.x < rhs.x else rhs.x, v.y if v.y < rhs.y else rhs.y, v.z if v.z < rhs.z else rhs.z}
}

// Returns `v` normalized to length 1.0.
//
// For valid results, `v` must be finite and _not_ of length zero, nor very
// close to zero.
//
// See also `d_vec3_try_normalize`.
@(require_results)
d_vec3_normalize :: proc "contextless" (v: [3]f64) -> [3]f64 {
	return v * d_vec3_length_recip(v)
}

// Returns a vector containing the nearest integer to a number for each element
// of `v`. Round half-way cases away from 0.0.
@(require_results)
d_vec3_round :: proc "contextless" (v: [3]f64) -> [3]f64 {
	return {support.round(v.x), support.round(v.y), support.round(v.z)}
}

// Returns `v` normalized to length 1.0 if possible.
//
// `ok` is false if the input is zero (or very close to zero), or non-finite.
@(require_results)
d_vec3_try_normalize :: proc "contextless" (v: [3]f64) -> (unit: [3]f64, ok: bool) {
	rcp := d_vec3_length_recip(v)
	if f64_is_finite(rcp) && rcp > 0.0 {
		return v * rcp, true
	}
	return
}
