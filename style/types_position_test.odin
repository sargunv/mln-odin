#+test
#+private file
package mln_style

import "core:math"
import "core:testing"
import "mln:support/testkit"

// The cartesian form of radial, azimuthal and polar coordinates, with
// the azimuth measured from north and angles a turn apart alike.
@(test)
types__position__tests__cartesian_from_spherical :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		spherical: [3]f32,
		cartesian: [3]f32,
	} {
		{{2.0, 10.0, 270.0}, {0.347_296_4, -1.969_615_5, 0.0}},
		{{1.0, 80.0, 270.0}, {0.984_807_7, -0.173_648_2, 0.0}},
		{{1.15, 210.0, 30.0}, {0.287_5, -0.497_964_6, 0.995_929_2}},
		{{2.0, 30.0, 10.0}, {-0.173_648_2, 0.300_767_3, 1.969_615_5}},
		{{2.0, 30.0, 370.0}, {-0.173_648_2, 0.300_767_3, 1.969_615_5}},
	}
	for &c in cases {
		position := position_make(c.spherical)
		testing.expect_value(t, position_spherical(position), c.spherical)
		cartesian := position_cartesian(position)
		testkit.expect_abs_diff_eq(t, cartesian[:], c.cartesian[:], epsilon = 1e-5)
	}
}

// Differential tests. The oracle that wrote the hashes and the texts is not in
// this tree; it takes the sine and the cosine of an angle together, since each
// alone can round differently.

FNV_OFFSET :: u64(0xcbf29ce484222325)

fnv_u64 :: proc(hash_: ^u64, value: u64) {
	bytes_ := transmute([8]u8)u64le(value)
	for b in bytes_ {
		hash_^ = (hash_^ ~ u64(b)) * 0x100000001b3
	}
}

SEED :: u64(0x9e3779b97f4a7c15)

// The oracle's xorshift64.
rng_next :: proc(state: ^u64) -> u64 {
	state^ ~= state^ << 13
	state^ ~= state^ >> 7
	state^ ~= state^ << 17
	return state^
}

// Hashes the bits, every NaN as one.
fnv_f64 :: proc(hash_: ^u64, value: f64) {
	fnv_u64(hash_, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
}

// In [0, 1).
rng_unit :: proc(state: ^u64) -> f64 {
	return f64(rng_next(state) >> 11) / 9_007_199_254_740_992.0
}

@(test)
port__types__position__random_positions_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := SEED
	hash_ := FNV_OFFSET
	scales := [3]f64{1.0, 10.0, 1e3}
	last: Position
	for i in 0 ..< 100_000 {
		scale := scales[i % 3]
		radial := f32(rng_unit(&state) * 3.0)
		azimuthal := f32((rng_unit(&state) * 720.0 - 360.0) * scale)
		polar := f32((rng_unit(&state) * 720.0 - 360.0) * scale)
		position := position_make({radial, azimuthal, polar})
		blend := position_interpolate(last, position, rng_unit(&state) * 1.5 - 0.25)
		for v in ([4][3]f32{position_spherical(position), position_cartesian(position), position_spherical(blend), position_cartesian(blend)}) {
			for c in v {
				fnv_f64(&hash_, f64(c))
			}
		}
		last = position
	}
	testing.expectf(t, testkit.golden_hash(hash_, 0xc80031c37876c7c0), "0x%x", hash_)
}
