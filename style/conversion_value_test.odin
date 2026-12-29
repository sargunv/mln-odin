#+test
#+private file
package mln_style

import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// A value reads as the JSON it stringifies to.
@(test)
conversion__value__tests__reads_as_its_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	json := serde_json.json_object(
		{"a", serde_json.json_array(u64(1), i64(-2), f64(3.5), "s", true, nil)},
		{"b", serde_json.json_object({"c", u64(1)})},
	)
	defer serde_json.value_destroy(&json)
	value := feature_value_from_object(
		sorted_map_from_slices(
			[]string{strings.clone("a"), strings.clone("b")},
			[]Feature_Value {
				slice.clone_to_dynamic(
					[]Feature_Value{u64(1), i64(-2), f64(3.5), strings.clone("s"), true, Feature_Value_Null{}},
				),
				feature_value_from_object(
					sorted_map_from_slices(
						[]string{strings.clone("c")},
						[]Feature_Value{u64(1)},
						destroy_string,
						destroy_feature_value,
					),
				),
			},
			destroy_string,
			destroy_feature_value,
		),
	)
	defer feature_value_destroy(&value)
	j, v := convertible_from_t(&json), convertible_from_t(&value)
	testing.expect_value(t, convertible_is_object(&j), convertible_is_object(&v))
	_, missing := convertible_object_member(&v, "missing")
	testing.expect(t, !missing)
	ja, ja_ok := convertible_object_member(&j, "a")
	va, va_ok := convertible_object_member(&v, "a")
	if !testing.expect(t, ja_ok && va_ok) {
		return
	}
	testing.expect_value(t, convertible_array_length(&ja), convertible_array_length(&va))
	for i in 0 ..< convertible_array_length(&ja) {
		jm, vm := convertible_array_member(&ja, i), convertible_array_member(&va, i)
		testing.expect_value(t, convertible_is_undefined(&jm), convertible_is_undefined(&vm))
		jv, jv_ok := convertible_to_value(&jm, context.temp_allocator)
		vv, vv_ok := convertible_to_value(&vm, context.temp_allocator)
		testing.expect(t, jv_ok == vv_ok && (!jv_ok || feature_value_equal(&jv, &vv)))
		jn, jn_ok := convertible_to_number(&jm)
		vn, vn_ok := convertible_to_number(&vm)
		testing.expect(t, jn_ok == vn_ok && jn == vn)
		jd, jd_ok := convertible_to_double(&jm)
		vd, vd_ok := convertible_to_double(&vm)
		testing.expect(t, jd_ok == vd_ok && jd == vd)
		js, js_ok := convertible_to_string(&jm, context.temp_allocator)
		vs, vs_ok := convertible_to_string(&vm, context.temp_allocator)
		testing.expect(t, js_ok == vs_ok && js == vs)
		jb, jb_ok := convertible_to_bool(&jm)
		vb, vb_ok := convertible_to_bool(&vm)
		testing.expect(t, jb_ok == vb_ok && jb == vb)
	}
	names := make([dynamic]string, context.temp_allocator)
	members := convertible_members(&v)
	for name in convertible_members_next(&members) {
		append(&names, strings.clone(name, context.temp_allocator))
	}
	testing.expect(t, slice.equal(names[:], []string{"a", "b"}))
	j_owned := convertible_clone_value(&j, context.temp_allocator)
	testing.expect(t, feature_value_equal(&j_owned, &value))
	v_owned := convertible_clone_value(&v, context.temp_allocator)
	testing.expect(t, feature_value_equal(&v_owned, &value))
}

@(test)
conversion__value__tests__json_round_trips_through_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	json := serde_json.json_object(
		{"a", serde_json.json_array(u64(1), i64(-2), f64(3.5), "s", true, nil)},
		{"b", serde_json.json_object({"c", serde_json.json_object({"d", serde_json.json_array()})})},
	)
	defer serde_json.value_destroy(&json)
	value := json_to_value(&json)
	defer feature_value_destroy(&value)
	round_trip := value_to_json(&value)
	defer serde_json.value_destroy(&round_trip)
	testing.expect(t, serde_json.value_equal(round_trip, json))
}

@(test)
conversion__value__tests__keeps_non_finite_numbers :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan := Feature_Value(math.nan_f64())
	nan_c := convertible_from_t(&nan)
	n, n_ok := convertible_to_number(&nan_c)
	testing.expect(t, n_ok && math.is_nan(n))
	inf := Feature_Value(math.inf_f64(1))
	inf_c := convertible_from_t(&inf)
	d, d_ok := convertible_to_double(&inf_c)
	testing.expect(t, d_ok && d == math.inf_f64(1))
}

// What frees a `Value_Object`'s keys and values.
destroy_string :: proc(s: ^string) {
	delete(s^)
}

destroy_feature_value :: proc(v: ^Feature_Value) {
	feature_value_destroy(v)
}
