#+test
#+private file
package mln_third_party_opening_hours_syntax

import "core:testing"

import "mln:support/testkit"

@(test)
port__naive__date__tests__test_date_from_isoywd :: proc(t: ^testing.T) {
	testkit.begin(t)
	from_isoywd :: proc(
		t: ^testing.T,
		year: i32,
		week: u32,
		weekday: Weekday,
		expected: [3]i64,
		loc := #caller_location,
	) {
		date, ok := naive_date_from_isoywd_opt(year, week, weekday)
		testing.expect_value(t, ok, expected != {}, loc = loc)
		testing.expect_value(t, [3]i64{date.year, i64(date.month), i64(date.day)}, expected, loc = loc)
	}
	from_isoywd(t, 2004, 0, .Sun, {})
	from_isoywd(t, 2004, 1, .Mon, {2003, 12, 29})
	from_isoywd(t, 2004, 1, .Sun, {2004, 1, 4})
	from_isoywd(t, 2004, 53, .Sun, {2005, 1, 2})
	from_isoywd(t, 2004, 54, .Mon, {})
	from_isoywd(t, 2011, 52, .Sun, {2012, 1, 1})
	from_isoywd(t, 2011, 53, .Mon, {})
	from_isoywd(t, 2018, 1, .Mon, {2018, 1, 1})
	from_isoywd(t, 2018, 52, .Sun, {2018, 12, 30})
	from_isoywd(t, 2018, 53, .Mon, {})
	// No date is in these years.
	from_isoywd(t, min(i32), 1, .Mon, {})
	from_isoywd(t, max(i32), 1, .Mon, {})
}
