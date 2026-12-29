#+test
#+private file
package mln_support

import "core:math"
import "core:testing"
import "mln:support/testkit"

@(test)
port__range__follows_rusts_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := Range(int){2, 5}
	testing.expect_value(t, range_len(r), 3)
	testing.expect(t, !range_is_empty(r))
	testing.expect_value(t, range_len(Range(u32){5, 2}), 0)
	testing.expect(t, range_is_empty(Range(u32){5, 2}))
	testing.expect(t, range_is_empty(Range(int){3, 3}))
	testing.expect(t, range_is_empty(Range(f64){math.nan_f64(), 1}))
	testing.expect_value(t, range_len(Range(f64){0.5, 2}), 1.5)
	testing.expect(t, Range(int){1, 2} == Range(int){1, 2})
}

@(test)
port__range__inclusive_follows_rusts_range_inclusive :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := Range_Inclusive(u8){2, 5}
	testing.expect(t, range_inclusive_contains(r, 2))
	testing.expect(t, range_inclusive_contains(r, 5))
	testing.expect(t, !range_inclusive_contains(r, 6))
	testing.expect(t, !range_inclusive_contains(r, 1))
	testing.expect(t, range_inclusive_contains(Range_Inclusive(u8){0, 255}, 255))
	testing.expect(t, !range_inclusive_contains(Range_Inclusive(f64){0, math.nan_f64()}, 0))
}
