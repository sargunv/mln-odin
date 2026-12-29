#+test
#+private file
package mln_support

import "core:math"
import "core:testing"
import "core:time"
import "mln:support/testkit"

// The expected values, those past 292 years clamped to `max(time.Duration)`,
// and the hash of 200,000 random ones are the oracle's (testdata/README.md).
@(test)
port__duration__try_from_secs_f64_rounds_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		seconds:     f64,
		nanoseconds: time.Duration,
	}
	cases := [?]Case {
		{0.0, 0},
		{-0.0, 0},
		{5e-324, 0},
		{4e-10, 0},
		{5e-10, 1},
		{6e-10, 1},
		{1.5e-9, 1},
		{2.5e-9, 3},
		{0.999999999, 999999999},
		{0.9999999996, 1000000000},
		{1.0, 1000000000},
		{1.9999999996, 2000000000},
		{0.0009765625, 976562},
		{0.0029296875, 2929688},
		{1.0009765625, 1000976562},
		{1.0029296875, 1002929688},
		{2.7, 2700000000},
		{0.3, 300000000},
		{f64(1.0) / f64(60.0), 16666667},
		{16777216.123456789, 16777216123456787},
		{9223372036.0, 9223372036000000000},
		{9223372036.85, 9223372036850000381},
		{9223372037.0, max(time.Duration)},
		{1.8e19, max(time.Duration)},
	}
	for c in cases {
		duration, ok := duration_try_from_secs_f64(c.seconds)
		testing.expectf(t, ok && duration == c.nanoseconds, "%v: %d %v", c.seconds, i64(duration), ok)
	}
	for seconds in ([]f64{18446744073709551615.0, -1e-300, -1.0, math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}) {
		duration, ok := duration_try_from_secs_f64(seconds)
		testing.expectf(t, !ok && duration == 0, "%v: %d %v", seconds, i64(duration), ok)
	}

	h := hasher_make()
	random := Lcg{1}
	for _ in 0 ..< 200_000 {
		exponent := 1023 - 34 + lcg_below(&random, 69)
		mantissa := lcg_below(&random, 1 << 31) << 21
		mantissa |= lcg_below(&random, 1 << 21)
		// Every fourth has few bits, which reach the ties.
		if lcg_below(&random, 4) == 0 {
			mantissa = mantissa >> 36 << 36
		}
		duration, ok := duration_try_from_secs_f64(transmute(f64)(exponent << 52 | mantissa))
		testing.expect(t, ok)
		hasher_write_u64(&h, u64(duration))
	}
	testing.expect_value(t, hasher_finish(&h), 0xc6a5d09d4df0578)
}

Lcg :: struct {
	state: u64,
}

lcg_below :: proc(self: ^Lcg, n: u64) -> u64 {
	self.state = self.state * 6364136223846793005 + 1442695040888963407
	return (self.state >> 33) % n
}
