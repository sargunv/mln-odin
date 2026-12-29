#+test
#+private file
package mln_third_party_i_float

// Also compares scalbn with the oracle's (testdata/libm/README.md).

import "base:runtime"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

ZERO :: f64(0h0000_0000_0000_0000)
NEG_ZERO :: f64(0h8000_0000_0000_0000)
MAX :: f64(0h7FEF_FFFF_FFFF_FFFF)
MIN :: f64(0hFFEF_FFFF_FFFF_FFFF)
INFINITY :: f64(0h7FF0_0000_0000_0000)
NEG_INFINITY :: f64(0hFFF0_0000_0000_0000)
NAN :: f64(0h7FF8_0000_0000_0000)

// The two values must have the same bits.
expect_biteq :: proc(t: ^testing.T, got, expected: f64, loc := #caller_location) {
	testing.expectf(
		t,
		transmute(u64)got == transmute(u64)expected,
		"%v (%016x) is not bitwise equal to %v (%016x)",
		got,
		transmute(u64)got,
		expected,
		transmute(u64)expected,
		loc = loc,
	)
}

is_nan :: proc(x: f64) -> bool {
	return x != x
}

// Tests against N3220
spec_test :: proc(t: ^testing.T, f: proc(x: f64, n: i32) -> f64) {
	// `scalbn(±0, n)` returns `±0`.
	expect_biteq(t, f(NEG_ZERO, 10), NEG_ZERO)
	expect_biteq(t, f(NEG_ZERO, 0), NEG_ZERO)
	expect_biteq(t, f(NEG_ZERO, -10), NEG_ZERO)
	expect_biteq(t, f(ZERO, 10), ZERO)
	expect_biteq(t, f(ZERO, 0), ZERO)
	expect_biteq(t, f(ZERO, -10), ZERO)

	// `scalbn(x, 0)` returns `x`.
	expect_biteq(t, f(MIN, 0), MIN)
	expect_biteq(t, f(MAX, 0), MAX)
	expect_biteq(t, f(INFINITY, 0), INFINITY)
	expect_biteq(t, f(NEG_INFINITY, 0), NEG_INFINITY)
	expect_biteq(t, f(ZERO, 0), ZERO)
	expect_biteq(t, f(NEG_ZERO, 0), NEG_ZERO)

	// `scalbn(±∞, n)` returns `±∞`.
	expect_biteq(t, f(INFINITY, 10), INFINITY)
	expect_biteq(t, f(INFINITY, -10), INFINITY)
	expect_biteq(t, f(NEG_INFINITY, 10), NEG_INFINITY)
	expect_biteq(t, f(NEG_INFINITY, -10), NEG_INFINITY)

	// NaN should remain NaNs.
	testing.expect(t, is_nan(f(NAN, 10)))
	testing.expect(t, is_nan(f(NAN, 0)))
	testing.expect(t, is_nan(f(NAN, -10)))
	testing.expect(t, is_nan(f(-NAN, 10)))
	testing.expect(t, is_nan(f(-NAN, 0)))
	testing.expect(t, is_nan(f(-NAN, -10)))
}

@(test)
port__libm_math_scalbn__tests__spec_test_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	spec_test(t, scalbn)
}

@(test)
port__libm_math_scalbn__scalbn_matches_libm :: proc(t: ^testing.T) {
	testkit.begin(t)
	file :: "scalbn.tsv"
	path := testkit.package_file("testdata/libm/" + file)
	data, err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, err == nil, "reading %s: %v", path, err) {
		return
	}
	defer delete(data)
	text := string(data)
	line := 0
	rows := 0
	failures := 0
	for len(text) > 0 {
		end := strings.index_byte(text, '\n')
		current := text
		if end < 0 {
			text = ""
		} else {
			current = text[:end]
			text = text[end + 1:]
		}
		line += 1
		if len(current) == 0 || current[0] == '#' {
			continue
		}
		// `<x> <n>\t<scalbn(x, n)>`
		space := strings.index_byte(current, ' ')
		tab := strings.index_byte(current, '\t')
		if !testing.expectf(t, space == 16 && tab > space, "%s:%d: malformed line %q", file, line, current) {
			failures += 1
			break
		}
		x_bits, x_ok := strconv.parse_u64_of_base(current[:space], 16)
		n, n_ok := strconv.parse_i64_of_base(current[space + 1:tab], 10)
		want, want_ok := strconv.parse_u64_of_base(current[tab + 1:], 16)
		if !testing.expectf(
			t,
			x_ok && n_ok && want_ok && len(current) - tab - 1 == 16 && n >= i64(min(i32)) && n <= i64(max(i32)),
			"%s:%d: malformed line %q",
			file,
			line,
			current,
		) {
			failures += 1
			break
		}
		rows += 1
		got := transmute(u64)scalbn(transmute(f64)x_bits, i32(n))
		a := transmute(f64)want
		b := transmute(f64)got
		// Two NaNs match whatever their sign and payload.
		if want != got && !(a != a && b != b) {
			failures += 1
			if failures <= 20 {
				testing.expectf(
					t,
					false,
					"%s:%d: scalbn(%016x, %d): libm gives %016x, this package %016x",
					file,
					line,
					x_bits,
					n,
					want,
					got,
				)
			}
		}
		runtime.free_all(context.temp_allocator)
	}
	testing.expectf(t, failures == 0, "%s: %d of %d rows differ from libm", file, failures, rows)
	testing.expectf(t, rows > 0, "%s: no rows", file)
}
