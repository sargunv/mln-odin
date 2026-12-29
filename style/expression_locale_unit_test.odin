#+test
#+private file
package mln_style

import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

@(test)
expression__locale__unit__tests__simple_units_are_sorted :: proc(t: ^testing.T) {
	testkit.begin(t)
	units := &simple_units
	testing.expect(t, slice.is_sorted(units[:]))
}

@(test)
expression__locale__unit__tests__units_are_sanctioned_simple_units_or_one_per_another :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		unit, err := unit_parse("")
		testing.expect_value(t, err, nil)
		testing.expect_value(t, unit, nil)
	}
	{
		unit, err := unit_parse("meter")
		testing.expect_value(t, err, nil)
		testing.expect_value(t, unit, Maybe(Unit)(Unit{unit = "meter", per = nil}))
	}
	{
		unit, err := unit_parse("mile-scandinavian")
		testing.expect_value(t, err, nil)
		testing.expect_value(t, unit, Maybe(Unit)(Unit{unit = "mile-scandinavian", per = nil}))
	}
	{
		unit, err := unit_parse("kilometer-per-hour")
		testing.expect_value(t, err, nil)
		testing.expect_value(t, unit, Maybe(Unit)(Unit{unit = "kilometer", per = "hour"}))
	}
	for identifier in ([]string{"Meter", "square-meter", "meter-per", "per-meter", "kilometer-per-hour-per-second"}) {
		_, err := unit_parse(identifier)
		testing.expectf(t, err != nil, "%s", identifier)
	}
}

@(test)
expression__locale__unit__tests__units_display_as_their_identifiers :: proc(t: ^testing.T) {
	testkit.begin(t)
	for identifier in ([]string{"percent", "liter-per-kilometer", "mile-scandinavian-per-hour"}) {
		parsed, err := unit_parse(identifier)
		if !testing.expect_value(t, err, nil) {
			return
		}
		unit, ok := parsed.?
		if !testing.expect(t, ok) {
			return
		}
		b := strings.builder_make(context.temp_allocator)
		unit_format(&b, &unit)
		testing.expect_value(t, strings.to_string(b), identifier)
	}
}
