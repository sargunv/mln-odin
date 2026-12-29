#+test
#+private file
package mln_engine

import "core:math"
import "core:testing"
import "mln:support/testkit"

@(require_results)
length_f32 :: proc(a, b: f32) -> f32 {
	return math.sqrt(a * a + b * b)
}

@(test)
geo__math__tests__point_helpers_turn_measure_and_normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, perp({1.0, 2.0}), [2]f64{-2.0, 1.0})
	testing.expect_value(t, dist_sqr_i16({0, 0}, {3, 4}), 25.0)
	testing.expect_value(t, unit({0.0, 0.0}), [2]f64{0.0, 0.0})
	testing.expect_value(t, unit({0.0, 2.0}), [2]f64{0.0, 1.0})
	testing.expect_value(t, rotate_i16({10, 0}, f32(math.PI / 2)), [2]i16{0, 10})
	testing.expect_value(t, length_f32(3.0, 4.0), 5.0)
}
