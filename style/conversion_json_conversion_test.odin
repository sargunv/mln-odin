#+test
#+private file
package mln_style

import "core:testing"

import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
conversion__json_conversion__tests__reads_each_json_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	v := serde_json.json_object(
		{"a", serde_json.json_array(u64(1), i64(-2), f64(3.5), "s", true, nil)},
		{"b", serde_json.json_object({"c", u64(1)})},
	)
	defer serde_json.value_destroy(&v)
	c := convertible_from_t(&v)
	testing.expect(t, convertible_is_object(&c))
	testing.expect(t, !convertible_is_array(&c))
	_, missing := convertible_object_member(&c, "missing")
	testing.expect(t, !missing)
	a, a_ok := convertible_object_member(&c, "a")
	if !testing.expect(t, a_ok) {
		return
	}
	testing.expect(t, convertible_is_array(&a))
	testing.expect_value(t, convertible_array_length(&a), 6)

	m0 := convertible_array_member(&a, 0)
	expect_value_is(t, &m0, Feature_Value(u64(1)))
	m1 := convertible_array_member(&a, 1)
	expect_value_is(t, &m1, Feature_Value(i64(-2)))
	m2 := convertible_array_member(&a, 2)
	expect_value_is(t, &m2, Feature_Value(f64(3.5)))
	n2, n2_ok := convertible_to_number(&m2)
	testing.expect(t, n2_ok && n2 == 3.5)
	m3 := convertible_array_member(&a, 3)
	s3, s3_ok := convertible_to_string(&m3, context.temp_allocator)
	testing.expect(t, s3_ok && s3 == "s")
	_, n3_ok := convertible_to_number(&m3)
	testing.expect(t, !n3_ok)
	m4 := convertible_array_member(&a, 4)
	b4, b4_ok := convertible_to_bool(&m4)
	testing.expect(t, b4_ok && b4 == true)
	m5 := convertible_array_member(&a, 5)
	testing.expect(t, convertible_is_undefined(&m5))
	expect_value_is(t, &m5, Feature_Value(Feature_Value_Null{}))
	_, a_value := convertible_to_value(&a, context.temp_allocator)
	testing.expect(t, !a_value)
}

@(test)
conversion__json_conversion__tests__each_member_short_circuits :: proc(t: ^testing.T) {
	testkit.begin(t)
	v := serde_json.json_object({"a", u64(1)}, {"b", u64(2)}, {"c", u64(3)})
	defer serde_json.value_destroy(&v)
	c := convertible_from_t(&v)
	seen := 0
	result: Maybe(Convertible_Error)
	members := convertible_members(&c)
	for name in convertible_members_next(&members) {
		seen += 1
		if name == "b" {
			result = convertible_error_make("stop", context.temp_allocator)
			break
		}
	}
	error, stopped := result.?
	defer convertible_error_destroy(&error)
	testing.expect(
		t,
		stopped && convertible_error_equal(error, convertible_error_make("stop", context.temp_allocator)),
	)
	testing.expect_value(t, seen, 2)
}

// The accessors are total: they take any value.
@(test)
conversion__json_conversion__tests__accessors_outside_their_preconditions :: proc(t: ^testing.T) {
	testkit.begin(t)
	number: serde_json.Value = u64(1)
	c := convertible_from_t(&number)
	testing.expect_value(t, convertible_array_length(&c), 0)
	m0 := convertible_array_member(&c, 0)
	testing.expect(t, convertible_is_undefined(&m0))
	_, member := convertible_object_member(&c, "a")
	testing.expect(t, !member)
	members := convertible_members(&c)
	_, _, more := convertible_members_next(&members)
	testing.expect(t, !more)
	array := serde_json.json_array(u64(1))
	defer serde_json.value_destroy(&array)
	array_c := convertible_from_t(&array)
	m1 := convertible_array_member(&array_c, 1)
	testing.expect(t, convertible_is_undefined(&m1))
}

// Checks that `c_` has the value `want`.
expect_value_is :: proc(t: ^testing.T, c_: ^Convertible, want: Feature_Value, loc := #caller_location) {
	expected := want
	value, ok := convertible_to_value(c_, context.temp_allocator)
	testing.expect(t, ok && feature_value_equal(&value, &expected), loc = loc)
}
