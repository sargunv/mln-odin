#+test
#+private file
package mln_style

import "core:testing"

import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
conversion__json_type__tests__names_each_json_type :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		v:    serde_json.Value,
		type: string,
	}
	cases := [?]Case {
		{nil, "null"},
		{serde_json.json_array(), "array"},
		{serde_json.json_object(), "object"},
		{serde_json.value_from_str("x"), "string"},
		{false, "boolean"},
		{u64(1), "number"},
		{f64(-1.5), "number"},
	}
	defer for &c in cases {
		serde_json.value_destroy(&c.v)
	}
	for &c in cases {
		convertible := convertible_from_t(&c.v)
		testing.expect_value(t, json_type(&convertible), c.type)
	}
}
