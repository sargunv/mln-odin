#+test
#+private file
package mln_third_party_opening_hours_syntax

import "core:testing"

import "mln:support/testkit"

variable_time_order :: proc(t: ^testing.T, x: Variable_Time, y: Variable_Time) {
	testing.expectf(t, variable_time_is_before(x, y), "variable times should be ordered: %v < %v", x, y)
}

@(test)
port__tests__rule_time__variable_time_order__case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	variable_time_order(t, Variable_Time{event = .Dusk, offset = 0}, Variable_Time{event = .Dusk, offset = 30})
}

@(test)
port__tests__rule_time__variable_time_order__case_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	variable_time_order(t, Variable_Time{event = .Dusk, offset = -30}, Variable_Time{event = .Dusk, offset = 30})
}

@(test)
port__tests__rule_time__variable_time_order__case_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	variable_time_order(t, Variable_Time{event = .Dusk, offset = -30}, Variable_Time{event = .Dusk, offset = 0})
}

@(test)
port__tests__rule_time__variable_time_order__case_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	variable_time_order(t, Variable_Time{event = .Dawn, offset = 0}, Variable_Time{event = .Dusk, offset = 0})
}

@(test)
port__tests__rule_time__variable_time_order__case_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	variable_time_order(t, Variable_Time{event = .Dawn, offset = -30}, Variable_Time{event = .Dusk, offset = 30})
}

variable_time_order_partial :: proc(t: ^testing.T, x: Variable_Time, y: Variable_Time) {
	testing.expectf(
		t,
		!variable_time_is_before(x, y) && !variable_time_is_before(y, x),
		"variable times should not be comparable: %v and %v",
		x,
		y,
	)
}

@(test)
port__tests__rule_time__variable_time_order_partial__case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	variable_time_order_partial(
		t,
		Variable_Time{event = .Dawn, offset = 30},
		Variable_Time{event = .Dusk, offset = -30},
	)
}

@(test)
port__tests__rule_time__variable_time_order_partial__case_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	variable_time_order_partial(
		t,
		Variable_Time{event = .Dawn, offset = 30},
		Variable_Time{event = .Dusk, offset = -30},
	)
}
