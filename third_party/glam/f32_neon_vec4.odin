package mln_third_party_glam

import "core:math"

// Computes the dot product of `v` and `rhs`: see `dot4` for its rounding.
@(require_results)
vec4_dot :: proc "contextless" (v, rhs: [4]f32) -> f32 {
	return dot4(v, rhs)
}

// Computes the length of `v`.
@(require_results)
vec4_length :: proc "contextless" (v: [4]f32) -> f32 {
	return math.sqrt(vec4_dot(v, v))
}

// Computes the squared length of `v`.
//
// This is faster than the length, as it takes no square root.
@(require_results)
vec4_length_squared :: proc "contextless" (v: [4]f32) -> f32 {
	return vec4_dot(v, v)
}

// Computes the reciprocal of the length of `v`.
//
// For valid results, `v` must _not_ be of length zero.
@(require_results)
vec4_length_recip :: proc "contextless" (v: [4]f32) -> f32 {
	return 1.0 / vec4_length(v)
}

// Returns `v` normalized to length 1.0.
//
// For valid results, `v` must be finite and _not_ of length zero, nor very
// close to zero.
@(require_results)
vec4_normalize :: proc "contextless" (v: [4]f32) -> [4]f32 {
	return v * vec4_length_recip(v)
}
