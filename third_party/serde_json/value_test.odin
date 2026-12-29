#+test
#+private file
package mln_third_party_serde_json

import "core:testing"

import "mln:support/testkit"

// How numbers are held, and what `value_as_u64`, `value_as_i64` and
// `value_as_f64` make of them.
@(test)
port__value__numbers_convert_as_serde_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	value, err := from_str(
		`[1, -2, 3.5, -0, 18446744073709551615, -9223372036854775808, 1e-320, 9223372036854775807, 18446744073709551616]`,
	)
	defer value_destroy(&value)
	testing.expect(t, err == nil)
	a := value.(Array)

	testing.expect(t, value_is_u64(a[0]) && value_is_i64(a[0]) && !value_is_f64(a[0]))
	u, u_ok := value_as_u64(a[0])
	testing.expect(t, u_ok && u == 1)

	_, neg_u := value_as_u64(a[1])
	testing.expect(t, !neg_u)
	i, i_ok := value_as_i64(a[1])
	testing.expect(t, i_ok && i == -2)

	f, f_ok := value_as_f64(a[2])
	testing.expect(t, f_ok && f == 3.5)
	_, float_i := value_as_i64(a[2])
	testing.expect(t, !float_i)

	// `-0` is read as the float -0.0.
	z, z_ok := a[3].(f64)
	testing.expect(t, z_ok && z == 0 && transmute(u64)z == 1 << 63)

	big, big_ok := value_as_u64(a[4])
	testing.expect(t, big_ok && big == max(u64))
	_, big_i := value_as_i64(a[4])
	testing.expect(t, !big_i)
	big_f, _ := value_as_f64(a[4])
	testing.expect_value(t, big_f, 18446744073709551615.0)

	low, low_ok := value_as_i64(a[5])
	testing.expect(t, low_ok && low == min(i64))
	sub, _ := value_as_f64(a[6])
	testing.expect_value(t, transmute(u64)sub, 0x7e8)
	top, top_ok := value_as_i64(a[7])
	testing.expect(t, top_ok && top == max(i64))
	testing.expect(t, value_is_f64(a[8]))

	testing.expect(t, value_is_number(a[0]) && !value_is_number("1"))
	_, not_number := value_as_f64(nil)
	testing.expect(t, !not_number)
}

// NaN and infinities are null, f32 widens, a non-negative i64 is unsigned.
@(test)
port__value__conversions_follow_from :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, value_from_f64(0h7FF8000000000000) == nil)
	testing.expect(t, value_from_f64(0hFFF0000000000000) == nil)
	testing.expect(t, value_equal(value_from_f64(1.5), f64(1.5)))
	testing.expect(t, value_equal(value_from_f32(0.1), f64(f32(0.1))))
	testing.expect(t, value_from_i64(5).(u64) == 5)
	testing.expect(t, value_from_i64(-5).(i64) == -5)
	s := value_from_str("x")
	defer value_destroy(&s)
	testing.expect(t, value_equal(s, "x"))
}

// Numbers of the same kind are equal, objects in any order.
@(test)
port__value__equality_is_serde_jsons :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := json_object({"x", u64(1)}, {"y", json_array(true, nil, "s")})
	defer value_destroy(&a)
	b := json_object({"y", json_array(true, nil, "s")}, {"x", u64(1)})
	defer value_destroy(&b)
	testing.expect(t, value_equal(a, b))
	c := json_object({"x", u64(1)}, {"y", json_array(true, nil)})
	defer value_destroy(&c)
	testing.expect(t, !value_equal(a, c))

	testing.expect(t, value_equal(u64(1), i64(1)))
	testing.expect(t, !value_equal(u64(1), f64(1)))
	testing.expect(t, !value_equal(i64(-1), f64(-1)))
	testing.expect(t, value_equal(nil, nil))
	testing.expect(t, !value_equal(nil, false))
	testing.expect(t, !value_equal("a", "b"))
}

// `json!` keeps a key named twice at its first position with its last value,
// and copies the strings it is given.
@(test)
port__value__json_builders :: proc(t: ^testing.T) {
	testkit.begin(t)
	v := json_object({"a", u64(1)}, {"b", "x"}, {"a", json_array("y", i64(-2), f64(0.5))})
	defer value_destroy(&v)
	testing.expect_value(t, to_string(v, context.temp_allocator), `{"a":["y",-2,0.5],"b":"x"}`)
	empty := json_object()
	defer value_destroy(&empty)
	testing.expect_value(t, to_string(empty, context.temp_allocator), `{}`)
	none := json_array()
	defer value_destroy(&none)
	testing.expect_value(t, to_string(none, context.temp_allocator), `[]`)
}

@(test)
port__value__access_and_clone :: proc(t: ^testing.T) {
	testkit.begin(t)
	v, err := from_str(`{"a": {"b": [10, "s"]}, "c": null}`)
	defer value_destroy(&v)
	testing.expect(t, err == nil)

	b := value_index(value_index(v, "a"), "b")
	testing.expect(t, value_equal(value_index_array(b, 0), u64(10)))
	testing.expect(t, value_index_array(b, 5) == nil)
	testing.expect(t, value_index(v, "missing") == nil)
	testing.expect(t, value_index(u64(1), "a") == nil)
	_, has_c := value_get(v, "c")
	testing.expect(t, has_c)
	s, s_ok := value_as_str(value_index_array(b, 1))
	testing.expect(t, s_ok && s == "s")
	_, element_ok := value_get_index(b, -1)
	testing.expect(t, !element_ok)

	copy := value_clone(v)
	defer value_destroy(&copy)
	testing.expect(t, value_equal(v, copy))

	a := value_member(&v, "a")
	taken := value_take(a)
	defer value_destroy(&taken)
	testing.expect(t, value_index(v, "a") == nil)
	testing.expect(t, value_is_object(taken))
	testing.expect(t, !value_equal(v, copy))
	testing.expect(t, value_member(&v, "zzz") == nil)
	n: Value = u64(1)
	testing.expect(t, value_member(&n, "a") == nil)

	value_destroy(&v)
	value_destroy(&v)
	testing.expect(t, v == nil)
}

@(test)
port__value__unexpected_names_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		value: Value,
		want:  string,
	} {
		{nil, "invalid type: null, expected a string"},
		{true, "invalid type: boolean `true`, expected a string"},
		{u64(7), "invalid type: integer `7`, expected a string"},
		{i64(-7), "invalid type: integer `-7`, expected a string"},
		{f64(1), "invalid type: floating point `1.0`, expected a string"},
		{f64(1e20), "invalid type: floating point `1e+20`, expected a string"},
		{"a\"\n", "invalid type: string \"a\\\"\\n\", expected a string"},
		{Array{}, "invalid type: sequence, expected a string"},
		{Object{}, "invalid type: map, expected a string"},
	}
	for c in cases {
		testing.expect_value(t, error_text(error_invalid_type(value_unexpected(c.value), "a string")), c.want)
	}
}
