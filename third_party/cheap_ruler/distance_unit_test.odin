#+test
#+private file
package mln_third_party_cheap_ruler

import "core:math"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

@(test)
port__distance_unit__test__test_distance_unit_conversions :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, value_1000(.Kilometers), 1000)
	testing.expect_value(t, value_1000(.Miles), 621)
	testing.expect_value(t, value_1000(.Nautical_Miles), 540)
	testing.expect_value(t, value_1000(.Meters), 1000000)
	testing.expect_value(t, value_1000(.Yards), 1093613)
	testing.expect_value(t, value_1000(.Feet), 3280840)
	testing.expect_value(t, value_1000(.Inches), 39370079)
}

value_1000 :: proc(unit: Distance_Unit) -> i32 {
	return support.saturating_cast(i32, math.round(distance_unit_conversion_factor_kilometers(unit) * 1000.0))
}
