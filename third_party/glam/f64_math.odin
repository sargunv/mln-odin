package mln_third_party_glam

import "core:c/libc"
import "core:math"
import "mln:support"

// The arc cosine of `f` clamped to [-1, 1]; NaN stays NaN.
@(private, require_results)
f64_math_acos_approx :: proc "contextless" (f: f64) -> f64 {
	return libc.acos(support.clamp_nan(f, -1.0, 1.0))
}

@(private, require_results)
f64_is_finite :: proc "contextless" (x: f64) -> bool {
	return abs(x) < math.INF_F64
}

@(private, require_results)
f64_is_nan :: proc "contextless" (x: f64) -> bool {
	return x != x
}
