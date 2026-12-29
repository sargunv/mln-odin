package mln_third_party_glam

// Returns the larger element of `v`.
@(require_results)
i64_vec2_max_element :: proc "contextless" (v: [2]i64) -> i64 {
	return max(v.x, v.y)
}

// Returns a vector containing the absolute value of each element of `v`. Wraps:
// `min(i64)` stays `min(i64)`.
@(require_results)
i64_vec2_abs :: proc "contextless" (v: [2]i64) -> [2]i64 {
	return {abs(v.x), abs(v.y)}
}
