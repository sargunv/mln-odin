#+test
#+private file
package mln_third_party_i_float

// Also compares exp2 and log2 with the oracle's (testdata/libm/README.md).

import "base:runtime"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

@(test)
port__libm_math_exp2__i0_wrap_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := -3.0 / 256.0
	testing.expect_value(t, exp2(x), transmute(f64)u64(0x3fefbdba3692d514))
}

@(test)
port__libm_math_exp2__exp2_matches_libm :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_unary(t, "exp2.tsv", "exp2", exp2)
}

@(test)
port__libm_math_log2__log2_matches_libm :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_unary(t, "log2.tsv", "log2", log2)
}

MAX_REPORTED_FAILURES :: 20

// Runs every data line `<x>\t<f(x)>` of `testdata/libm/<file>` through `f`
// and compares the result's bits with libm's. Two NaNs match whatever their
// sign and payload (testdata/libm/README.md says why).
replay_unary :: proc(t: ^testing.T, file, name: string, f: proc(x: f64) -> f64) {
	path := testkit.package_file(strings.concatenate({"testdata/libm/", file}, context.temp_allocator))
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
		tab := strings.index_byte(current, '\t')
		if !testing.expectf(t, tab >= 0, "%s:%d: expected 2 tab-separated fields", file, line) {
			failures += 1
			break
		}
		x_bits, x_ok := parse_bits(current[:tab])
		want, want_ok := parse_bits(current[tab + 1:])
		if !testing.expectf(t, x_ok && want_ok, "%s:%d: malformed line %q", file, line, current) {
			failures += 1
			break
		}
		rows += 1
		got := transmute(u64)f(transmute(f64)x_bits)
		if !bits_match(want, got) {
			failures += 1
			if failures <= MAX_REPORTED_FAILURES {
				testing.expectf(
					t,
					false,
					"%s:%d: %s(%016x): libm gives %016x, this package %016x",
					file,
					line,
					name,
					x_bits,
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

parse_bits :: proc(s: string) -> (bits_: u64, ok: bool) {
	if len(s) != 16 {
		return
	}
	return strconv.parse_u64_of_base(s, 16)
}

bits_match :: proc(want, got: u64) -> bool {
	if want == got {
		return true
	}
	a := transmute(f64)want
	b := transmute(f64)got
	return a != a && b != b
}
