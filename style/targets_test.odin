#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

STYLE :: `{"version":8,"sources":{},"org.maplibre.mlnrs:targets":[{"id":"t","max-scale":0.5,"precision":"high"}],"layers":[{"id":"bg","type":"background","org.maplibre.mlnrs:destination-target":"t"}]}`

@(test)
targets__tests__targets_require_the_host_to_opt_in :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry_with_builtins()
	defer support.arc_release(registry)
	style, err := style_from_json(registry, STYLE)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	defer style_destroy(&style)
	json, targets_err := style_root_property_json(&style, targets.name, allocator = context.temp_allocator)
	if targets_err != nil {
		testing.fail_now(t, targets_err.message)
	}
	testing.expect(t, json == nil)
	bg, has_bg := style_layer_json(&style, "bg", allocator = context.temp_allocator)
	if !has_bg {
		testing.fail_now(t, "no layer bg")
	}
	testing.expect(t, !strings.contains(bg, destination.name))
	root_err := style_set_root_property_json(&style, targets.name, "[]")
	if root_err == nil {
		testing.fail_now(t, "expected an error")
	}
	testing.expect(t, strings.contains(root_err.message, "experimental"))
	layer_err := style_set_layer_property_json(&style, "bg", destination.name, `"t"`)
	if layer_err == nil {
		testing.fail_now(t, "expected an error")
	}
	testing.expect(t, strings.contains(layer_err.message, "experimental"))
}

@(test)
targets__tests__targets_round_trip_without_a_plugin :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry := style_registry_experimental_builtins()
	defer support.arc_release(registry)
	style, err := style_from_json(registry, STYLE)
	if err != nil {
		testing.fail_now(t, err.message)
	}
	defer style_destroy(&style)
	json, json_err := style_root_property_json(&style, targets.name, allocator = context.temp_allocator)
	if json_err != nil {
		testing.fail_now(t, json_err.message)
	}
	testing.expect_value(t, json, Maybe(string)(`[{"id":"t","max-scale":0.5,"precision":"high"}]`))
	declared := members_get(style.members, &targets)
	if declared == nil {
		testing.fail_now(t, "no targets")
	}
	expected := [1]Target{{id = "t", high_precision = true, max_scale = 0.5}}
	if testing.expect_value(t, len(declared^), len(expected)) {
		for &target, i in declared^ {
			testing.expect(t, target_equal(&target, &expected[i]))
		}
	}
	bg := style_layer(&style, "bg")
	if bg == nil {
		testing.fail_now(t, "no layer bg")
	}
	drawn_into := members_get(layer_members(bg), &destination)
	testing.expect(t, drawn_into != nil && drawn_into^ == "t")
	destination_err := style_set_layer_property_json(&style, "bg", destination.name, "1")
	if destination_err == nil {
		testing.fail_now(t, "expected an error")
	}
	assert_refused(t, destination_err.message, "expected a target's id")
}

// The error that setting the root property `name` to `json` makes, an
// invalid argument; its text lives in temp memory.
root_refusal :: proc(t: ^testing.T, name: string, json_: string, loc := #caller_location) -> string {
	style := style_make(style_registry_experimental_builtins())
	defer style_destroy(&style)
	error := style_set_root_property_json(&style, name, json_)
	if error == nil {
		testing.fail_now(t, "expected an error", loc)
	}
	testing.expectf(t, error.kind == .Invalid_Argument, "%s", error.message, loc = loc)
	return error.message
}

assert_refused :: proc(t: ^testing.T, message: string, says: string, loc := #caller_location) {
	testing.expectf(t, strings.contains(message, says), "%q doesn't say %q", message, says, loc = loc)
}

@(test)
targets__tests__the_targets_refuse_what_isnt_a_list_of_distinct_targets :: proc(t: ^testing.T) {
	testkit.begin(t)
	member := targets.name
	assert_refused(t, root_refusal(t, member, `{"id":"a"}`), "expected an array of targets")
	assert_refused(t, root_refusal(t, member, `["a"]`), "[0]: expected a target")
	assert_refused(t, root_refusal(t, member, `[{"precision":"high"}]`), "[0]: expected an id")
	assert_refused(t, root_refusal(t, member, `[{"id":1}]`), "[0]: expected a target's id")
	assert_refused(t, root_refusal(t, member, `[{"id":"a","size":2}]`), `[0]: no member "size"`)
	assert_refused(t, root_refusal(t, member, `[{"id":"a"},{"id":"a"}]`), `[1]: a second target "a"`)
	precision := root_refusal(t, member, `[{"id":"a","precision":"low"}]`)
	assert_refused(t, precision, `[0]: expected a precision of "standard" or "high"`)
	bad_scale_member := root_refusal(t, member, `[{"id":"a","scale":1}]`)
	assert_refused(t, bad_scale_member, `[0]: no member "scale"`)
	bad_scale_str := root_refusal(t, member, `[{"id":"a","max-scale":"device"}]`)
	assert_refused(t, bad_scale_str, `[0]: expected a max-scale number of at least 0.125`)
	bad_scale_low := root_refusal(t, member, `[{"id":"a","max-scale":0.1}]`)
	assert_refused(t, bad_scale_low, `[0]: expected a max-scale number of at least 0.125`)
	bad_scale_zero := root_refusal(t, member, `[{"id":"a","max-scale":0}]`)
	assert_refused(t, bad_scale_zero, `[0]: expected a max-scale number of at least 0.125`)
	bad_scale_neg := root_refusal(t, member, `[{"id":"a","max-scale":-1}]`)
	assert_refused(t, bad_scale_neg, `[0]: expected a max-scale number of at least 0.125`)
	bad_scale_inf := root_refusal(t, member, `[{"id":"a","max-scale":1e40}]`)
	assert_refused(t, bad_scale_inf, `[0]: expected a max-scale number of at least 0.125`)
}

// A target's optional members: null is unset, and the least cap counts.
@(test)
port__targets__optional_members_may_be_null :: proc(t: ^testing.T) {
	testkit.begin(t)
	json := parse_json(
		`[{"id": "a", "precision": null, "max-scale": null}, {"id": "b", "precision": "standard", "max-scale": 0.125}, {"id": "c", "precision": "high"}]`,
	)
	defer serde_json.value_destroy(&json)
	convertible := convertible_from_t(&json)
	parsed, err := targets.parse(&convertible, nil)
	defer targets.destroy_t(&parsed)
	if !testing.expect(t, err == nil && len(parsed) == 3) {
		return
	}
	expected := [?]Target{{id = "a"}, {id = "b", max_scale = 0.125}, {id = "c", high_precision = true}}
	for &target, i in parsed {
		for &other, j in expected {
			testing.expectf(t, target_equal(&target, &other) == (i == j), "%d, %d", i, j)
		}
	}
	capped := Target {
		id        = "a",
		max_scale = 1,
	}
	precise := Target {
		id             = "a",
		high_precision = true,
	}
	testing.expect(t, !target_equal(&parsed[0], &capped) && !target_equal(&parsed[0], &precise))
	// Each name belongs to its place alone.
	testing.expect(t, targets_member(.Root, destination.name) == nil)
	testing.expect(t, targets_member(.Layer, targets.name) == nil)
	testing.expect(t, targets_member(.Layer, destination.name) == &destination.erased_member)
}
