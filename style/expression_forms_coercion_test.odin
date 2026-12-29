#+test
#+private file
package mln_style

import "core:math"
import "core:testing"

import "mln:support/testkit"

// Strings `ToNumber` reads, with the values it gives.
@(test)
expression__forms__coercion__tests__strings_convert_as_to_number :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		s:        string,
		expected: f64,
	}
	cases := [?]Case {
		{"12", 12.0},
		{" \t\n\u00a0\ufeff\u3000-1.5e3\u2028 ", -1500.0},
		{"", 0.0},
		{"  ", 0.0},
		{"+.5", 0.5},
		{"5.", 5.0},
		{"1e400", math.inf_f64(1)},
		{"-1e-400", math.copy_sign_f64(0.0, -1.0)},
		{"Infinity", math.inf_f64(1)},
		{"-Infinity", math.inf_f64(-1)},
		{"0x1F", 31.0},
		{"0o17", 15.0},
		{"0B101", 5.0},
		{"0xFFFFFFFFFFFFFFFF", 18446744073709551616.0}, // 2^64
		{"\ufeff1", 1.0},
	}
	for c in cases {
		n := string_to_number(c.s)
		testing.expectf(t, n == c.expected && math.sign_bit(n) == math.sign_bit(c.expected), "%q: %v", c.s, n)
	}
	for nan in ([]string{"12px", "50 mph", "1e", ".", "+", "-0x10", "0x", "0xg", "0b2", "NaN", "1_000"}) {
		testing.expectf(t, math.is_nan(string_to_number(nan)), "%q", nan)
	}
}

// Strings `ToNumber` rejects but `str::parse` reads, which are
// accepted.
@(test)
expression__forms__coercion__tests__strings_beyond_to_number_are_accepted :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		s:        string,
		expected: f64,
	}
	cases := [?]Case{{"inf", math.inf_f64(1)}, {"-INFINITY", math.inf_f64(-1)}, {"\u00851", 1.0}}
	for c in cases {
		testing.expectf(t, string_to_number(c.s) == c.expected, "%q", c.s)
	}
}

// `to_number` of `v`, or nil where it fails.
number :: proc(v: Expression_Value) -> Maybe(f64) {
	v := v
	n, err := to_number(&v)
	if err != nil {
		return nil
	}
	return n
}

@(test)
expression__forms__coercion__tests__values_convert_as_to_number :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, number(Expression_Value_Null{}), Maybe(f64)(0.0))
	testing.expect_value(t, number(true), Maybe(f64)(1.0))
	testing.expect_value(t, number(false), Maybe(f64)(0.0))
	testing.expect_value(t, number("0x10"), Maybe(f64)(16.0))
	testing.expect_value(t, number("12px"), Maybe(f64)(nil))
	testing.expect_value(t, number("nan"), Maybe(f64)(nil))
	testing.expect_value(t, number(math.nan_f64()), Maybe(f64)(nil))
	array := make([dynamic]Expression_Value)
	defer delete(array)
	append(&array, Expression_Value(f64(1.0)))
	testing.expect_value(t, number(array), Maybe(f64)(nil))
}
