#+test
#+private file
package mln_tools_bench

import "core:fmt"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
support__random__tests__the_seed_fixes_the_sequence :: proc(t: ^testing.T) {
	testkit.begin(t)
	a: [4]u64
	{
		random := Random(7)
		for &value in a {
			value = random_next_u64(&random)
		}
	}
	random := Random(7)
	for value in a {
		testing.expect(t, value == random_next_u64(&random))
	}
	one := Random(1)
	value := random_range(&one, 2.0, 3.0)
	testing.expect(t, 2.0 <= value && value < 3.0)
}

@(test)
port__support__random__golden_sequences :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := strings.builder_make(context.temp_allocator)
	for seed in ([]u64{0, 1, 7, max(u64)}) {
		random := Random(seed)
		fmt.sbprintf(&out, "random %d", seed)
		for _ in 0 ..< 4 {
			next := random_next_u64(&random)
			ranged := random_range(&random, -3.5, 10.0)
			fmt.sbprintf(&out, " %016x %016x %d", next, transmute(u64)ranged, random_below(&random, 1000))
		}
		strings.write_byte(&out, '\n')
	}
	expect_golden(t, strings.to_string(out), "support-01/random.txt")
}
