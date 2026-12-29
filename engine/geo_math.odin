package mln_engine

import "core:math/linalg"
import "mln:support"

// `a` turned a quarter turn from the x axis to the y axis.
@(require_results)
perp :: proc(a: [2]f64) -> [2]f64 {
	return {-a.y, a.x}
}

// The squared distance between `a` and `b`, computed exactly in `i64`, then
// converted.
@(private, require_results)
dist_sqr_i16 :: proc(a, b: [2]i16) -> f32 {
	return f32(linalg.length2(([2]i64)(b) - ([2]i64)(a)))
}

// The squared distance between `a` and `b`, in float.
@(private, require_results)
dist_sqr_i16_f32 :: proc(a: [2]i16, b: [2]f32) -> f32 {
	return linalg.length2(b - ([2]f32)(a))
}

// `a` scaled to length 1; a zero vector stays zero.
@(require_results)
unit :: proc(a: [2]f64) -> [2]f64 {
	magnitude := linalg.length(a)
	if magnitude == 0.0 {
		return a
	}
	s := 1.0 / magnitude
	return a * s
}

// Rotates `a` by `angle` radians, computed in float and truncated back.
@(private, require_results)
rotate_i16 :: proc(a: [2]i16, angle: f32) -> [2]i16 {
	sin_, cos_ := support.sin_cos(angle)
	x := cos_ * f32(a.x) - sin_ * f32(a.y)
	y := sin_ * f32(a.x) + cos_ * f32(a.y)
	return {support.saturating_cast(i16, x), support.saturating_cast(i16, y)}
}
