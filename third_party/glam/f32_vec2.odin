package mln_third_party_glam

import "core:c/libc"
import "core:math"
import "core:math/linalg"
import "mln:support"

// A vector of the smaller of each two elements, `rhs`'s if either is NaN or the
// two are zeros of either sign.
@(require_results)
vec2_min :: proc "contextless" (v, rhs: [2]f32) -> [2]f32 {
	return {v.x if v.x < rhs.x else rhs.x, v.y if v.y < rhs.y else rhs.y}
}

// A vector of the larger of each two elements, `rhs`'s if either is NaN or the
// two are zeros of either sign.
@(require_results)
vec2_max :: proc "contextless" (v, rhs: [2]f32) -> [2]f32 {
	return {v.x if v.x > rhs.x else rhs.x, v.y if v.y > rhs.y else rhs.y}
}

// Returns `true` if, and only if, all elements are finite. If any element is
// either `NaN`, positive or negative infinity, this will return `false`.
@(require_results)
vec2_is_finite :: proc "contextless" (v: [2]f32) -> bool {
	return f32_is_finite(v.x) && f32_is_finite(v.y)
}

// Computes the reciprocal of the length of `v`.
//
// For valid results, `v` must _not_ be of length zero.
@(require_results)
vec2_length_recip :: proc "contextless" (v: [2]f32) -> f32 {
	return 1.0 / linalg.length(v)
}

// Returns `v` normalized to length 1.0 if possible, else returns a fallback
// value.
//
// In particular, if the input is zero (or very close to zero), or non-finite,
// the result of this operation will be the fallback value.
@(require_results)
vec2_normalize_or :: proc "contextless" (v, fallback: [2]f32) -> [2]f32 {
	rcp := vec2_length_recip(v)
	if f32_is_finite(rcp) && rcp > 0.0 {
		return v * rcp
	}
	return fallback
}

// Returns `v` normalized to length 1.0 if possible, else returns zero.
//
// In particular, if the input is zero (or very close to zero), or non-finite,
// the result of this operation will be zero.
@(require_results)
vec2_normalize_or_zero :: proc "contextless" (v: [2]f32) -> [2]f32 {
	return vec2_normalize_or(v, {})
}

// Returns a vector containing the nearest integer to a number for each element
// of `v`. Round half-way cases away from 0.0.
@(require_results)
vec2_round :: proc "contextless" (v: [2]f32) -> [2]f32 {
	return {math.round(v.x), math.round(v.y)}
}

// Returns a vector containing the smallest integer greater than or equal to a
// number for each element of `v`.
@(require_results)
vec2_ceil :: proc "contextless" (v: [2]f32) -> [2]f32 {
	return {math.ceil(v.x), math.ceil(v.y)}
}

// Creates a 2D vector containing `{cos(angle), sin(angle)}`. This can be used
// in conjunction with `vec2_rotate`, e.g. `vec2_rotate(vec2_from_angle(PI), {0,
// 1})` will create the vector `[-1, 0]` and rotate `{0, 1}` around it returning
// `{0, -1}`.
@(require_results)
vec2_from_angle :: proc "contextless" (angle: f32) -> [2]f32 {
	sin, cos := support.sin_cos(angle)
	return {cos, sin}
}

// Returns the angle (in radians) of `v` in the range `[-π, +π]`.
//
// The input does not need to be a unit vector however it must be non-zero.
@(require_results)
vec2_to_angle :: proc "contextless" (v: [2]f32) -> f32 {
	return libc.atan2f(v.y, v.x)
}

// Returns a vector that is equal to `v` rotated by 90 degrees.
@(require_results)
vec2_perp :: proc "contextless" (v: [2]f32) -> [2]f32 {
	return {-v.y, v.x}
}

// Returns `rhs` rotated by the angle of `v`. If `v` is normalized, then this is
// just rotation. This is what you usually want. Otherwise, it will be like a
// rotation with a multiplication by `v`'s length.
//
// This can be used in conjunction with `vec2_from_angle`, e.g.
// `vec2_rotate(vec2_from_angle(PI), {0, 1})` will create the vector `[-1, 0]`
// and rotate `{0, 1}` around it returning `{0, -1}`.
@(require_results)
vec2_rotate :: proc "contextless" (v, rhs: [2]f32) -> [2]f32 {
	return {v.x * rhs.x - v.y * rhs.y, v.y * rhs.x + v.x * rhs.y}
}
