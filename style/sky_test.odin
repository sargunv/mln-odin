#+test
#+private file
package mln_style

import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
sky__tests__a_sky_that_doesnt_convert_says_why :: proc(t: ^testing.T) {
	testkit.begin(t)
	// (sky, error)
	Case :: struct {
		json:    string,
		message: string,
	}
	cases := [?]Case {
		{"[]", "sky must be an object"},
		{`{"atmosphere-blend": "opaque"}`, "value must be a number"},
		{`{"sky-color": 5}`, "value must be a string"},
	}
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	for c in cases {
		json, json_err := serde_json.from_str(c.json)
		if json_err != nil {
			testing.fail_now(t, "JSON")
		}
		defer serde_json.value_destroy(&json)
		error: Convertible_Error
		defer convertible_error_destroy(&error)
		convertible := convertible_from_t(&json)
		sky, ok := convert_sky(&convertible, functions, &error)
		testing.expectf(t, !ok, "%s", c.json)
		sky_properties_destroy(&sky.properties)
		testing.expectf(t, c.message == error.message, "%s: %s", c.json, error.message)
	}
}

@(test)
sky__tests__a_sky_property_reads_its_transition :: proc(t: ^testing.T) {
	testkit.begin(t)
	json := serde_json.json_object(
		{"sky-color", "#123456"},
		{"sky-color-transition", serde_json.json_object({"duration", u64(1000)}, {"delay", u64(20)})},
	)
	defer serde_json.value_destroy(&json)
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	convertible := convertible_from_t(&json)
	sky, ok := convert_sky(&convertible, functions, &error)
	if !ok {
		testing.fail_now(t, "sky")
	}
	defer sky_properties_destroy(&sky.properties)
	options := &sky.properties.sky_color.options
	testing.expect_value(t, options.duration, Maybe(time.Duration)(1000 * time.Millisecond))
	testing.expect_value(t, options.delay, Maybe(time.Duration)(20 * time.Millisecond))
}

// A name that is no property of the sky is refused.
@(test)
port__sky__an_unknown_property_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	sky := Sky{}
	defer sky_properties_destroy(&sky.properties)
	json := parse_json(`"red"`)
	defer serde_json.value_destroy(&json)
	convertible := convertible_from_t(&json)
	testing.expect(t, sky_set_property(&sky, "sky-color", &convertible, functions) == nil)
	err, refused := sky_set_property(&sky, "sky-colour", &convertible, functions).?
	testing.expect(t, refused && err.message == "sky doesn't support this property")
	property := sky_property(&sky, "sky-color")
	defer style_property_destroy(&property)
	text, _ := property.value.(string)
	testing.expect_value(t, text, "rgba(255,0,0,1)")
}
