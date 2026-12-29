#+test
#+private file
package mln_style

import "core:testing"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// A ramp reads the global state it's evaluated with, and without the
// state its expression needs it's the default color.
@(test)
property__color_ramp__tests__evaluates_with_global_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	json := serde_json.json_array("to-color", serde_json.json_array("global-state", "hotColor"))
	defer serde_json.value_destroy(&json)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	ctx := parsing_context_with_expected(functions, Type_Color{})
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&json)
	expression, parsed := parsing_context_parse_expression(&ctx, &convertible, nil)
	if !testing.expect(t, parsed, "the ramp's expression parses") {
		return
	}
	ramp := color_ramp_property_value_make(expression)
	defer color_ramp_property_value_destroy(&ramp)
	testing.expect(t, .Global_State in color_ramp_property_value_dependencies(&ramp))
	keys := []string{"hotColor"}
	values := []Feature_Value{"red"}
	state := sorted_map_from_slices(keys, values, nil, nil)
	defer sorted_map_destroy(&state)
	testing.expect_value(t, color_ramp_property_value_evaluate_ramp(&ramp, 0.5, &state), COLOR_RED)
	testing.expect_value(t, color_ramp_property_value_evaluate_ramp(&ramp, 0.5, nil), Color{})
}

// What a ramp converts to, and the errors of a value that isn't one; each
// frees what it parsed (color_ramp.rs tests only `evaluate_ramp`).
@(test)
port__property__color_ramp__converts_a_ramp_expression :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	info := Property_Info {
		name  = "heatmap-color",
		scope = .Paint,
	}
	Case :: struct {
		json, error: string,
	}
	cases := [?]Case {
		{`null`, ""},
		{`["interpolate", ["linear"], ["heatmap-density"], 0, "red", 1, ["global-state", "hotColor"]]`, ""},
		{`"red"`, "color ramp must be an expression"},
		{`["get", "x"]`, "data expressions not supported"},
		{`["step", ["zoom"], "red", 10, "blue"]`, "zoom expressions not supported"},
	}
	for c in cases {
		value := parse_json(c.json)
		defer serde_json.value_destroy(&value)
		convertible := convertible_from_t(&value)
		ramp, err := color_ramp_property_value_convert(Color_Ramp_Property_Value, &convertible, &info, functions)
		defer color_ramp_property_value_destroy(&ramp)
		if failure, failed := err.?; failed {
			testing.expectf(t, c.error != "" && failure.message == c.error, "%s: %s", c.json, failure.message)
			continue
		}
		testing.expectf(t, c.error == "", "%s converts", c.json)
		copied := color_ramp_property_value_clone(&ramp)
		defer color_ramp_property_value_destroy(&copied)
		testing.expect(t, color_ramp_property_value_equal(&copied, &ramp))
		testing.expect_value(t, color_ramp_property_value_is_undefined(&ramp), c.json == "null")
		if refs := color_ramp_property_value_global_state_refs(&ramp); c.json != "null" {
			testing.expect(t, refs != nil && sorted_set_contains(refs, "hotColor"))
		}
	}
}
