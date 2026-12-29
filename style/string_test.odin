#+test
#+private file
package mln_style

import "base:runtime"
import "core:math"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

@(test)
string__tests__doubles_print_as_javascript_prints_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		value:   f64,
		printed: string,
	}
	cases := []Case {
		{0.0, "0"},
		{-0.0, "0"},
		{1.5, "1.5"},
		{-10.0, "-10"},
		{255.0, "255"},
		{0.1, "0.1"},
		{32_768.01, "32768.01"},
		{-32_768.123_456_789, "-32768.123456789"},
		{math.PI, "3.141592653589793"},
		{12_340_000_000.0, "12340000000"},
		{1e20, "100000000000000000000"},
		{1e21, "1e+21"},
		{0.000_001, "0.000001"},
		{5.32e-5, "0.0000532"},
		{1e-7, "1e-7"},
		{123.456e-10, "1.23456e-8"},
		{5.32e-40, "5.32e-40"},
		{-1.5e300, "-1.5e+300"},
		{5e-324, "5e-324"},
		{math.nan_f64(), "NaN"},
		{math.inf_f64(-1), "-Infinity"},
	}
	for c in cases {
		printed := to_string_double(c.value)
		defer delete(printed)
		testing.expectf(t, printed == c.printed, "%e: got %q, want %q", c.value, printed, c.printed)
	}
}

@(test)
string__tests__float_prefix_is_the_longest_number_at_the_start :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, float_prefix(" -1.5e+3x"), "-1.5e+3")
	testing.expect_value(t, float_prefix("6.02e-23"), "6.02e-23")
	testing.expect_value(t, float_prefix(".5"), ".5")
	testing.expect_value(t, float_prefix("5."), "5.")
	testing.expect_value(t, float_prefix("5.e2"), "5.e2")
	testing.expect_value(t, float_prefix("1e"), "1")
	testing.expect_value(t, float_prefix("1e+"), "1")
	testing.expect_value(t, float_prefix("50%"), "50")
	testing.expect_value(t, float_prefix("INFINITY!"), "INFINITY")
	testing.expect_value(t, float_prefix("+infx"), "+inf")
	testing.expect_value(t, float_prefix("nan(1)"), "nan")
	// Hexadecimal is not parsed: "0x10" reads as 0.
	testing.expect_value(t, float_prefix("0x10"), "0")
	for none in ([]string{"", ".", "-", "+.", "e5", "x1", "in"}) {
		testing.expectf(t, float_prefix(none) == "", "%q", none)
	}
}

// Any Unicode whitespace goes off the start, and the shortest digits decide
// what the ends of the positional range print.
@(test)
port__string__whitespace_and_range_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, float_prefix("\u00a0\u2003\n7 "), "7")
	testing.expect_value(t, float_prefix("\u3000 "), "")
	testing.expect_value(t, float_prefix("- 1"), "")
	testing.expect_value(t, float_prefix("1.5\u00a0"), "1.5")
	largest := to_string_double(999_999_999_999_999_868_928.0)
	defer delete(largest)
	testing.expect_value(t, largest, "999999999999999900000")
	infinite := to_string_double(math.inf_f64(1))
	defer delete(infinite)
	testing.expect_value(t, infinite, "Infinity")
}

// The hashes and the texts below are the oracle's.

FNV_OFFSET :: u64(0xcbf29ce484222325)

fnv_byte :: proc(hash_: ^u64, b: u8) {
	hash_^ = (hash_^ ~ u64(b)) * 0x100000001b3
}

fnv_string :: proc(hash_: ^u64, s: string) {
	for i in 0 ..< len(s) {
		fnv_byte(hash_, s[i])
	}
	fnv_byte(hash_, 0xff)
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
port__string__random_doubles_and_prefixes_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := SEED
	hash_ := FNV_OFFSET
	divisors := [4]f64{1.0, 10.0, 100.0, 1000.0}
	scales := [4]f64{1e-7, 1e-6, 1e21, 1e22}
	for i in 0 ..< 200_000 {
		value: f64
		switch i % 4 {
		case 0:
			value = transmute(f64)rng_next(&state)
		case 1:
			value = f64(rng_below(&state, 2_000_000)) - 1e6
			value /= divisors[rng_below(&state, 4)]
		case 2:
			value = rng_unit(&state)
			value *= scales[rng_below(&state, 4)]
		case 3:
			value = f64(f32(rng_unit(&state)))
		}
		fnv_string(&hash_, to_string_double(value, context.temp_allocator))
		if i % 1024 == 0 {
			runtime.free_all(context.temp_allocator)
		}
	}
	testing.expect_value(t, hash_, 0xfa65eeca7e7cdd2b)

	parts := [24]string {
		"0",
		"7",
		"12",
		".",
		".",
		"e",
		"E",
		"+",
		"-",
		"inf",
		"INFINITY",
		"InFiNiT",
		"nan",
		"NaN",
		"n",
		"i",
		" ",
		"\t",
		"\u00a0",
		"\u3000",
		"x",
		"%",
		"\u0131",
		"\u017f",
	}
	hash_ = FNV_OFFSET
	found := 0
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for _ in 0 ..< 200_000 {
		strings.builder_reset(&b)
		count := rng_below(&state, 8)
		for _ in 0 ..< count {
			strings.write_string(&b, parts[rng_below(&state, len(parts))])
		}
		prefix := float_prefix(strings.to_string(b))
		found += int(prefix != "")
		fnv_string(&hash_, prefix)
	}
	testing.expect_value(t, found, 75109)
	testing.expect_value(t, hash_, 0x645af04f9c74cb91)
}
