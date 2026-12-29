#+test
#+private file
package mln_style

import "core:math"
import "core:testing"
import "mln:support/testkit"

@(test)
unitbezier__tests__the_linear_curve_is_the_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := unit_bezier_make(0.0, 0.0, 1.0, 1.0)
	testkit.expect_abs_diff_eq(t, unit_bezier_solve(&b, 0.5, 1e-6), 0.5, epsilon = 1e-6)
}

@(test)
unitbezier__tests__the_ease_curve_rises_above_the_diagonal :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The style spec's default ease curve.
	b := unit_bezier_make(0.25, 0.1, 0.25, 1.0)
	testkit.expect_abs_diff_eq(t, unit_bezier_solve(&b, 0.0, 1e-6), 0.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, unit_bezier_solve(&b, 1.0, 1e-6), 1.0, epsilon = 1e-6)
	testing.expect(t, unit_bezier_solve(&b, 0.5, 1e-6) > 0.5) // ease is above the diagonal at 0.5
}

// Differential tests. The oracle that wrote the hashes is not in this tree.

FNV_OFFSET :: u64(0xcbf29ce484222325)

fnv_byte :: proc(hash_: ^u64, b: u8) {
	hash_^ = (hash_^ ~ u64(b)) * 0x100000001b3
}

fnv_u64 :: proc(hash_: ^u64, value: u64) {
	bytes_ := transmute([8]u8)u64le(value)
	for b in bytes_ {
		fnv_byte(hash_, b)
	}
}

// Hashes the bits, every NaN as one.
fnv_f64 :: proc(hash_: ^u64, value: f64) {
	fnv_u64(hash_, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
}

SEED :: u64(0x9e3779b97f4a7c15)

// The oracle's xorshift64.
rng_next :: proc(state: ^u64) -> u64 {
	state^ ~= state^ << 13
	state^ ~= state^ >> 7
	state^ ~= state^ << 17
	return state^
}

rng_below :: proc(state: ^u64, n: int) -> int {
	return int((rng_next(state) >> 32) % u64(n))
}

// In [0, 1).
rng_unit :: proc(state: ^u64) -> f64 {
	return f64(rng_next(state) >> 11) / 9_007_199_254_740_992.0
}

@(test)
port__unitbezier__random_curves_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := SEED
	hash_ := FNV_OFFSET
	epsilons := [3]f64{1e-3, 1e-6, 1e-9}
	for i in 0 ..< 100_000 {
		p1x := 0.0 if i % 5 == 0 else rng_unit(&state)
		p2x := 1.0 if i % 7 == 0 else rng_unit(&state)
		p1y := rng_unit(&state) * 2.0 - 0.5
		p2y := rng_unit(&state) * 2.0 - 0.5
		b := unit_bezier_make(p1x, p1y, p2x, p2y)
		x := rng_unit(&state) * 1.4 - 0.2
		epsilon := epsilons[rng_below(&state, 3)]
		fnv_f64(&hash_, unit_bezier_solve_curve_x(&b, x, epsilon))
		fnv_f64(&hash_, unit_bezier_solve(&b, x, epsilon))
		fnv_f64(&hash_, unit_bezier_sample_curve_derivative_x(&b, x))
	}
	testing.expect_value(t, hash_, 0xef01f3a85c50c769)
	// Curves that start flat, solved so near 0 that Newton's method stops.
	hash_ = FNV_OFFSET
	for _ in 0 ..< 20_000 {
		b := unit_bezier_make(0.0, 0.0, rng_unit(&state), 1.0)
		fnv_f64(&hash_, unit_bezier_solve_curve_x(&b, rng_unit(&state) * 1e-5, 1e-9))
	}
	testing.expect_value(t, hash_, 0x4810a28a0f9b4d65)
}
