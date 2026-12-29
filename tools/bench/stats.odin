package mln_tools_bench

// The statistics of a comparison.

import "core:math"
import "core:slice"

import "mln:support"

// `support.total_cmp` as a sort's comparison.
@(private)
f64_total_cmp :: proc(a, b: f64) -> slice.Ordering {
	return support.total_cmp(a, b)
}

// The median of `values`, which must not be empty.
@(private, require_results)
median :: proc(values: []f64) -> f64 {
	ensure(len(values) > 0, "the median of nothing")
	sorted := slice.clone(values, context.temp_allocator)
	slice.sort_by_cmp(sorted, f64_total_cmp)
	middle := len(sorted) / 2
	return support.midpoint(sorted[middle - 1], sorted[middle]) if len(sorted) % 2 == 0 else sorted[middle]
}

// The largest value of `values` less the smallest, or 0 for none.
@(private, require_results)
range :: proc(values: []f64) -> f64 {
	if len(values) == 0 {
		return 0.0
	}
	max_, min_ := math.NEG_INF_F64, math.INF_F64
	for value in values {
		max_ = support.max_num(max_, value)
		min_ = support.min_num(min_, value)
	}
	return max_ - min_
}

// The two-sided p-value of the Mann-Whitney U test that `a` and `b` come
// from the same distribution. Exact, by counting the orderings of the
// samples, while both have at most 20 values; through the normal
// approximation with a continuity correction beyond. Ties count half.
@(private, require_results)
mann_whitney :: proc(a, b: []f64) -> f64 {
	n, m := len(a), len(b)
	ensure(n > 0 && m > 0, "Mann-Whitney U of an empty sample")
	// U counts the pairs in which `a`'s value is the larger, twice so that
	// a tie counts one.
	twice_u := 0
	for x in a {
		for y in b {
			twice_u += 2 if x > y else int(x == y)
		}
	}
	u := f64(twice_u) / 2.0
	mean := f64(n * m) / 2.0
	if n <= 20 && m <= 20 {
		// How many orderings of the n + m values give each U.
		counts := u_distribution(n, m)
		total := 0.0
		for count in counts {
			total += count
		}
		distance := abs(u - mean)
		extreme := 0.0
		for count, value in counts {
			if abs(f64(value) - mean) >= distance - 1e-9 {
				extreme += count
			}
		}
		return support.min_num(extreme / total, 1.0)
	}
	sd := math.sqrt(f64(n * m * (n + m + 1)) / 12.0)
	z := support.max_num(abs(u - mean) - 0.5, 0.0) / sd
	return support.min_num(2.0 * normal_tail(z), 1.0)
}

// `counts[u]`: how many of the orderings of `n` values of one sample and `m` of
// another give U = u.
@(private = "file", require_results)
u_distribution :: proc(n, m: int) -> []f64 {
	// f[i][j][u], built up over i and j: the last value is either the first
	// sample's, which then beats all j of the second, or the second's.
	max_ := n * m
	// Rows of j, m + 1 of them, one after another.
	columns := max_ + 1
	previous := make([]f64, (m + 1) * columns, context.temp_allocator)
	for j in 0 ..= m {
		previous[j * columns] = 1.0
	}
	for _ in 0 ..< n {
		current := make([]f64, (m + 1) * columns, context.temp_allocator)
		current[0] = 1.0
		for j in 1 ..= m {
			for u in 0 ..= max_ {
				first := previous[j * columns + u - j] if u >= j else 0.0
				current[j * columns + u] = first + current[(j - 1) * columns + u]
			}
		}
		previous = current
	}
	return slice.clone(previous[m * columns:])
}

// P(Z > z) of the standard normal distribution.
@(private = "file", require_results)
normal_tail :: proc(z: f64) -> f64 {
	return 0.5 * erfc(z / math.SQRT_TWO)
}

// The complementary error function, to about 1e-7 (Numerical Recipes'
// `erfcc`).
@(private = "file", require_results)
erfc :: proc(x: f64) -> f64 {
	t := 1.0 / (1.0 + 0.5 * abs(x))
	// The polynomial, from its innermost coefficient out.
	p := -0.822_152_23 + t * 0.170_872_77
	p = 1.488_515_87 + t * p
	p = -1.135_203_98 + t * p
	p = 0.278_868_07 + t * p
	p = -0.186_288_06 + t * p
	p = 0.096_784_18 + t * p
	p = 0.374_091_96 + t * p
	p = 1.000_023_68 + t * p
	y := t * math.exp(-x * x - 1.265_512_23 + t * p)
	return y if x >= 0.0 else 2.0 - y
}

// Holm's adjustment of `p_values` for testing them together: each adjusted
// value, in the order given.
@(private, require_results)
holm :: proc(p_values: []f64) -> []f64 {
	p_values := p_values
	order := make([]int, len(p_values), context.temp_allocator)
	for &index, i in order {
		index = i
	}
	slice.sort_by_cmp_with_data(order, proc(a, b: int, data: rawptr) -> slice.Ordering {
			p_values := (^[]f64)(data)^
			return support.total_cmp(p_values[a], p_values[b])
		}, &p_values)
	adjusted := make([]f64, len(p_values))
	running := 0.0
	for index, rank in order {
		value := support.min_num(p_values[index] * f64(len(p_values) - rank), 1.0)
		running = support.max_num(running, value)
		adjusted[index] = running
	}
	return adjusted
}
