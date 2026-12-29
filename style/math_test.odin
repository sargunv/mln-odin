#+test
#+private file
package mln_style

import "core:math"
import "core:testing"
import "mln:support/testkit"

@(test)
math__tests__wrap_keeps_min_and_turns_max_into_min :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		value, min, max, wrapped: f64,
	}
	cases := []Case {
		{4.0, 0.0, 12.0, 4.0},
		{0.0, 0.0, 12.0, 0.0},
		{12.0, 0.0, 12.0, 0.0},
		{16.0, 0.0, 12.0, 4.0},
		{-3.0, 0.0, 12.0, 9.0},
		{180.0, -180.0, 180.0, -180.0},
		{-180.0, -180.0, 180.0, -180.0},
		{190.0, -180.0, 180.0, -170.0},
		{-190.0, -180.0, 180.0, 170.0},
		{-540.0, -180.0, 180.0, -180.0},
		{-1e-20, 0.0, 360.0, 0.0},
	}
	for c in cases {
		got := wrap(c.value, c.min, c.max)
		testing.expectf(
			t,
			got == c.wrapped,
			"wrap(%v, %v, %v): got %v, want %v",
			c.value,
			c.min,
			c.max,
			got,
			c.wrapped,
		)
	}
}

@(test)
math__tests__clamp_min_and_max_skip_nan :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, clamp_f64(math.nan_f64(), 0.0, 1.0), 1.0)
	testing.expect_value(t, clamp_f64(0.0, math.nan_f64(), math.nan_f64()), 0.0)
	testing.expect_value(t, clamp_f64(0.0, min(f64), max(f64)), 0.0)
	testing.expect_value(t, clamp_f64(2.0, 0.0, 1.0), 1.0)
	testing.expect_value(t, clamp_f64(-2.0, 0.0, 1.0), 0.0)
	testing.expect_value(t, transmute(u64)clamp_f64(-0.0, 0.0, 1.0), transmute(u64)f64(0.0))
	testing.expect_value(t, transmute(u64)fmin(-0.0, 0.0), transmute(u64)f64(-0.0))
	testing.expect_value(t, transmute(u64)fmax(0.0, -0.0), transmute(u64)f64(0.0))
	testing.expect_value(t, fmin(math.nan_f64(), -1.0), -1.0)
	testing.expect_value(t, fmax(math.nan_f64(), 1.0), 1.0)
}

// Golden tests: an oracle printed the hashes and the texts.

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

// In [0, 1).
rng_unit :: proc(state: ^u64) -> f64 {
	return f64(rng_next(state) >> 11) / 9_007_199_254_740_992.0
}

@(test)
port__math__random_and_odd_values_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := SEED
	hash_ := FNV_OFFSET
	scales := [4]f64{1.0, 720.0, 1e6, 1e300}
	for i in 0 ..< 100_000 {
		v := (rng_unit(&state) - 0.5) * scales[i % 4]
		fnv_f64(&hash_, deg2rad(v))
		fnv_f64(&hash_, f64(deg2radf(f32(v))))
		fnv_f64(&hash_, rad2deg(v))
		fnv_f64(&hash_, wrap(v, -180.0, 180.0))
		fnv_f64(&hash_, wrap(v, 0.0, rng_unit(&state) * 100.0))
	}
	inf := math.inf_f64(1)
	odd := [?]f64{math.nan_f64(), inf, -inf, max(f64), min(f64), math.copy_sign(f64(0), -1), 0.0, 1.0, -1.0, 360.0}
	for a in odd {
		for b in odd {
			fnv_f64(&hash_, fmax(a, b))
			fnv_f64(&hash_, fmin(a, b))
			fnv_f64(&hash_, f64(fmaxf(f32(a), f32(b))))
			fnv_f64(&hash_, f64(fminf(f32(a), f32(b))))
			for c in odd {
				fnv_f64(&hash_, clamp_f64(a, b, c))
				fnv_f64(&hash_, f64(clamp_f32(f32(a), f32(b), f32(c))))
				fnv_f64(&hash_, wrap(a, b, c))
			}
		}
	}
	testing.expect_value(t, hash_, 0xe2444f8c8a59ebb8)
}
