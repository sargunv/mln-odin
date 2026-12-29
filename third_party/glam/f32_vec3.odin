package mln_third_party_glam

import "core:math/linalg"

// Creates a vector from the first 3 values in `slice_`. `ok` is false when
// there are fewer.
@(require_results)
vec3_from_slice :: proc "contextless" (slice_: []f32) -> (v: [3]f32, ok: bool) {
	if len(slice_) < 3 {
		return
	}
	return {slice_[0], slice_[1], slice_[2]}, true
}

// Returns `true` if, and only if, all elements are finite. If any element is
// either `NaN`, positive or negative infinity, this will return `false`.
@(require_results)
vec3_is_finite :: proc "contextless" (v: [3]f32) -> bool {
	return f32_is_finite(v.x) && f32_is_finite(v.y) && f32_is_finite(v.z)
}

// Computes the reciprocal of the length of `v`.
//
// For valid results, `v` must _not_ be of length zero.
@(require_results)
vec3_length_recip :: proc "contextless" (v: [3]f32) -> f32 {
	return 1.0 / linalg.length(v)
}

// Returns `v` normalized to length 1.0 if possible.
//
// `ok` is false if the input is zero (or very close to zero), or non-finite.
@(require_results)
vec3_try_normalize :: proc "contextless" (v: [3]f32) -> (unit: [3]f32, ok: bool) {
	rcp := vec3_length_recip(v)
	if f32_is_finite(rcp) && rcp > 0.0 {
		return v * rcp, true
	}
	return
}
