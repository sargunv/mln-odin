#+test
#+private file
package mln_tools_bench

import "core:fmt"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
stats__tests__medians_and_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	testing.expect_value(t, median({3.0, 1.0, 2.0}), 2.0)
	testing.expect_value(t, median({4.0, 1.0, 2.0, 3.0}), 2.5)
	testing.expect_value(t, range({4.0, 1.0, 2.0}), 3.0)
	testing.expect_value(t, range({}), 0.0)
}

@(test)
stats__tests__mann_whitney_of_separated_samples_is_exact :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	// Every ordering is equally likely: 2 of the C(8, 4) = 70 are as
	// extreme as complete separation.
	p := mann_whitney({1.0, 2.0, 3.0, 4.0}, {5.0, 6.0, 7.0, 8.0})
	testkit.expect_abs_diff_eq(t, p, f64(2.0) / f64(70.0), epsilon = 1e-12)
	p = mann_whitney({1.0, 3.0, 5.0, 7.0}, {2.0, 4.0, 6.0, 8.0})
	testing.expectf(t, p > 0.5, "%v", p)
}

@(test)
stats__tests__mann_whitney_approximates_large_samples :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	a, b, c_: [30]f64
	for i in 0 ..< 30 {
		a[i] = f64(i)
		b[i] = f64(100 + i)
		c_[i] = f64(i) + 0.5
	}
	testing.expect(t, mann_whitney(a[:], b[:]) < 1e-6)
	testing.expect(t, mann_whitney(a[:], c_[:]) > 0.5)
}

@(test)
stats__tests__holm_scales_by_rank :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	adjusted := holm({0.01, 0.04, 0.03})
	testkit.expect_abs_diff_eq(t, adjusted[0], 0.03, epsilon = 1e-12)
	testkit.expect_abs_diff_eq(t, adjusted[2], 0.06, epsilon = 1e-12)
	testkit.expect_abs_diff_eq(t, adjusted[1], 0.06, epsilon = 1e-12)
}

// The tests' samples, drawn as the oracle draws them.
sample :: proc(random: ^Random, ties: bool, most: int) -> []f64 {
	values := make([]f64, 1 + random_below(random, most), context.temp_allocator)
	for &value in values {
		value = f64(random_below(random, 7)) / 4.0 if ties else random_range(random, -1.0, 1.0)
	}
	return values
}

@(test)
port__stats__golden_samples :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = context.temp_allocator
	out := strings.builder_make(context.temp_allocator)
	random := Random(11)
	for i in 0 ..< 240 {
		most := 40 if i % 5 == 0 else 9
		a := sample(&random, i % 2 == 0, most)
		b := sample(&random, i % 2 == 0, most)
		p := make([]f64, random_below(&random, 7), context.temp_allocator)
		for &value in p {
			value = random_range(&random, 0.0, 0.4)
		}
		fmt.sbprintf(
			&out,
			"stats %d %d %016x %016x %016x",
			len(a),
			len(b),
			transmute(u64)median(a),
			transmute(u64)range(a),
			transmute(u64)mann_whitney(a, b),
		)
		for value in holm(p) {
			fmt.sbprintf(&out, " %016x", transmute(u64)value)
		}
		strings.write_byte(&out, '\n')
	}
	expect_golden(t, strings.to_string(out), "harness-01/stats.txt")
}
