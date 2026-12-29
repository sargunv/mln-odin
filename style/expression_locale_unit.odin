package mln_style

import "core:fmt"
import "core:strings"
import "mln:support"

// The units of `number-format`: those `Intl.NumberFormat` takes.

// The simple units ECMA-402 sanctions, in sorted order.
@(private, rodata)
simple_units := [45]string {
	"acre",
	"bit",
	"byte",
	"celsius",
	"centimeter",
	"day",
	"degree",
	"fahrenheit",
	"fluid-ounce",
	"foot",
	"gallon",
	"gigabit",
	"gigabyte",
	"gram",
	"hectare",
	"hour",
	"inch",
	"kilobit",
	"kilobyte",
	"kilogram",
	"kilometer",
	"liter",
	"megabit",
	"megabyte",
	"meter",
	"microsecond",
	"mile",
	"mile-scandinavian",
	"milliliter",
	"millimeter",
	"millisecond",
	"minute",
	"month",
	"nanosecond",
	"ounce",
	"percent",
	"petabyte",
	"pound",
	"second",
	"stone",
	"terabit",
	"terabyte",
	"week",
	"yard",
	"year",
}

// The entry of `simple_units` equal to `identifier`, a string of static
// memory, when there is one.
@(private = "file")
simple_unit :: proc(identifier: string) -> (unit: string, ok: bool) {
	units := &simple_units
	index := support.binary_search(units[:], identifier) or_return
	return units[index], true
}

// A unit `Intl.NumberFormat` takes: one of ECMA-402's sanctioned simple
// units, such as `meter`, or one per another, such as `kilometer-per-hour`.
// It displays as the identifier.
@(private)
Unit :: struct {
	// The unit, or the numerator of a compound unit. Static memory.
	unit: string,
	// The denominator of a compound unit. Static memory.
	per:  Maybe(string),
}

// The unit an identifier names. Identifiers are case-sensitive. Empty
// means none.
//
// Errors: when the identifier isn't a sanctioned simple unit or one per
// another. The error text lives in temp memory.
@(private)
unit_parse :: proc(identifier: string) -> (unit: Maybe(Unit), err: Maybe(string)) {
	if len(identifier) == 0 {
		return nil, nil
	}
	SEPARATOR :: "-per-"
	if at := strings.index(identifier, SEPARATOR); at < 0 {
		if name, ok := simple_unit(identifier); ok {
			return Unit{unit = name}, nil
		}
	} else {
		numerator, has_numerator := simple_unit(identifier[:at])
		denominator, has_denominator := simple_unit(identifier[at + len(SEPARATOR):])
		if has_numerator && has_denominator {
			return Unit{unit = numerator, per = denominator}, nil
		}
	}
	return nil, fmt.tprintf("%s is not a unit that number-format supports", identifier)
}

// Writes the unit's identifier.
@(private)
unit_format :: proc(b: ^strings.Builder, self: ^Unit) {
	strings.write_string(b, self.unit)
	if per, ok := self.per.?; ok {
		strings.write_string(b, "-per-")
		strings.write_string(b, per)
	}
}
