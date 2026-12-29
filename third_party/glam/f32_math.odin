package mln_third_party_glam

import "core:math"

@(private, require_results)
f32_is_finite :: proc "contextless" (x: f32) -> bool {
	return abs(x) < math.INF_F32
}
