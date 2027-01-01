#+test
#+private file
package mln_style

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"

// The expression of `json_`; one that fails to parse fails the test. Release it
// with `support.arc_release`.
parse :: proc(t: ^testing.T, json_: string) -> ^Shared_Expr {
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	expression, ok := create_expression_from_str(json_, functions)
	if !ok {
		testing.fail_now(t, fmt.tprintf("%s fails to parse", json_))
	}
	return expression
}

POINT :: `{"type": "Point", "coordinates": [24.9, 60.2]}`
POLYGON :: `{"type": "Polygon", "coordinates": [[[0, 0], [5, 0], [5, 5], [0, 0]]]}`

destroy_string :: proc(s: ^string) {
	delete(s^)
}

// The text of `dependencies_format`, in temp memory.
debug :: proc(d: Dependencies) -> string {
	b := strings.builder_make(context.temp_allocator)
	dependencies_format(&b, d)
	return strings.to_string(b)
}

// An expression depends on what its operators read, and on what its
// children depend on.
@(test)
expression__dependency__tests__dependencies_are_the_inputs_an_expression_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	feature := Dependencies{.Feature}
	cases := [?]struct {
		json:     string,
		expected: Dependencies,
	} {
		{`["+", 1, 2]`, {}},
		{`["number", ["get", "x"]]`, feature},
		{`["id"]`, feature},
		{`["zoom"]`, {.Zoom}},
		{`["case", ["==", ["get", "a"], 1], ["zoom"], 0]`, feature | {.Zoom}},
		{`["step", 0, 0, 1, ["number", ["id"]]]`, feature},
		{`["to-color", ["string", ["get", "color"]]]`, feature},
		{`["feature-state", "hover"]`, feature | {.Feature_State}},
		{`["global-state", "mode"]`, {.Global_State}},
		{`["elevation"]`, {.Elevation}},
		{`["heatmap-density"]`, {.Property_Input}},
		{`["line-progress"]`, {.Property_Input}},
		{`["image", "airport-11"]`, {.Image}},
		{`["image", ["get", "icon"]]`, {.Image} | feature},
		{`["semiliteral", [["get", "x"], ["zoom"]]]`, feature | {.Zoom}},
		{`["distance", ` + POINT + `]`, feature},
		{`["within", ` + POLYGON + `]`, feature},
		// A collator's locale resolves where the expression evaluates, so
		// it doesn't fold.
		{`["resolved-locale", ["collator", {"locale": "de"}]]`, feature},
		{
			`["resolved-locale", ["collator", {"case-sensitive": [">", 1, ["zoom"]], "locale": "en-us"}]]`,
			feature | {.Zoom},
		},
	}
	for c in cases {
		if has_left_out_operator(c.json) {
			continue
		}
		expression := parse(t, c.json)
		got := expression.expr.deps
		testing.expectf(t, got == c.expected, "%s: expected %s, got %s", c.json, debug(c.expected), debug(got))
		support.arc_release(expression)
	}
}

@(test)
expression__dependency__tests__global_state_refs_are_the_names_global_state_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	refs :: proc(t: ^testing.T, json_: string) -> []string {
		names := sorted_set_make(string, destroy_string)
		expression := parse(t, json_)
		collect_global_state_refs(&expression.expr, &names)
		support.arc_release(expression)
		return names.items[:]
	}
	equal :: proc(a, b: []string) -> bool {
		return slice.equal(a, b)
	}
	destroy :: proc(a: []string) {
		for s in a {
			delete(s)
		}
		delete(a, context.allocator)
	}

	got := refs(t, `["case", ["to-boolean", ["global-state", "b"]], ["to-number", ["global-state", "a"]], 0]`)
	testing.expectf(t, equal(got, []string{"a", "b"}), "%v", got)
	destroy(got)
	got = refs(t, `["to-number", ["get", "width"]]`)
	testing.expectf(t, equal(got, []string{}), "%v", got)
	destroy(got)
}

@(test)
expression__dependency__tests__unknown_refs_or_changes_count_as_intersecting :: proc(t: ^testing.T) {
	testkit.begin(t)
	set :: proc(keys: []string) -> Sorted_Set(string) {
		owned := make([dynamic]string, 0, len(keys), context.temp_allocator)
		for key in keys {
			append(&owned, strings.clone(key))
		}
		return sorted_set_from_slice(owned[:], destroy_string)
	}
	refs := set({"a", "b"})
	defer sorted_set_destroy(&refs)
	b_c := set({"b", "c"})
	defer sorted_set_destroy(&b_c)
	c_d := set({"c", "d"})
	defer sorted_set_destroy(&c_d)
	c := set({"c"})
	defer sorted_set_destroy(&c)
	testing.expect(t, global_state_refs_intersect(&refs, &b_c))
	testing.expect(t, !global_state_refs_intersect(&refs, &c_d))
	testing.expect(t, global_state_refs_intersect(nil, &c))
	testing.expect(t, global_state_refs_intersect(&refs, nil))
}

// The keys come back only when they and the geometry type are all the
// expression reads of a feature.
@(test)
expression__dependency__tests__feature_property_keys_are_all_a_groupable_expression_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]struct {
		json:     string,
		expected: Maybe([]string),
	} {
		{`["==", ["get", "b"], ["get", "a"]]`, []string{"a", "b"}},
		{`["all", ["==", ["get", "a"], 1], ["!=", ["get", "a"], 2]]`, []string{"a"}},
		{`["all", ["==", ["geometry-type"], "Point"], ["==", ["get", "a"], 1]]`, []string{"a"}},
		{`["==", ["zoom"], 1]`, []string{}},
		{`["==", ["id"], 1]`, nil},
		{`["==", ["feature-state", "hover"], true]`, nil},
		{`["==", ["get", ["to-string", ["get", "key"]]], 1]`, nil},
		{`["to-boolean", ["properties"]]`, nil},
		{`["within", ` + POLYGON + `]`, nil},
	}
	for c in cases {
		if has_left_out_operator(c.json) {
			continue
		}
		expression := parse(t, c.json)
		got_keys, got_some := feature_property_keys(&expression.expr)
		expected_keys, expected_some := c.expected.?
		same := got_some == expected_some && (!got_some || slice.equal(got_keys, expected_keys))
		testing.expectf(t, same, "%s: expected %v, got %v, %v", c.json, c.expected, got_keys, got_some)
		if got_some {
			for key in got_keys {
				delete(key)
			}
			delete(got_keys, context.allocator)
		}
		support.arc_release(expression)
	}
}
