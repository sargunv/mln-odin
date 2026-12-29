#+test
#+private file
package mln_style

import "core:strings"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The light `json` converts to, or the conversion's error (in temp memory).
// Free the light with `light_properties_destroy(&light.properties)`.
convert :: proc(json_: string) -> (light: Light, err: Maybe(string)) {
	error: Convertible_Error
	defer convertible_error_destroy(&error)
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	convertible := convertible_from_t(&value)
	ok: bool
	if light, ok = convert_light(&convertible, functions, &error); !ok {
		return light, strings.clone(error.message, context.temp_allocator)
	}
	return light, nil
}

@(test)
light__tests__a_light_reads_its_properties_and_transitions :: proc(t: ^testing.T) {
	testkit.begin(t)
	light, err := convert(
		`{"color": {"stops": [[14, "blue"], [16, "red"]]}, "intensity": 0.3, "position": [3, 90, 90],
                "intensity-transition": {"duration": 1000}}`,
	)
	if err != nil {
		testing.fail_now(t, err.?)
	}
	defer light_properties_destroy(&light.properties)
	properties := &light.properties
	testing.expect(t, style_value_is_undefined(&properties.anchor.value))
	intensity := property_value_as_constant(&properties.intensity.value)
	testing.expect(t, intensity != nil && intensity^ == 0.3)
	testing.expect_value(t, properties.intensity.options.duration, Maybe(time.Duration)(1000 * time.Millisecond))
	testing.expect_value(t, properties.intensity.options.delay, nil)
	color_expression := property_value_as_expression(&properties.color.value)
	if color_expression == nil {
		testing.fail_now(t, "color is no expression")
	}
	testing.expect(t, !color_expression.inner.base.is_zoom_constant)
	position := property_value_as_constant(&properties.position.value)
	testing.expect(t, position != nil && position^ == position_make({3.0, 90.0, 90.0}))

	light2, err2 := convert("{}")
	if err2 != nil {
		testing.fail_now(t, err2.?)
	}
	defer light_properties_destroy(&light2.properties)
	blue: serde_json.Value = "blue"
	functions := functions_with_builtins()
	defer support.arc_release(functions)
	blue_convertible := convertible_from_t(&blue)
	testing.expect(t, light_set_property(&light2, "color", &blue_convertible, functions) == nil)
	color := property_value_as_constant(&light2.properties.color.value)
	testing.expect(t, color != nil && color^ == COLOR_BLUE)
	error := light_set_property(&light2, "colour", &blue_convertible, functions)
	message: Maybe(string)
	if e, has_error := error.?; has_error {
		message = e.message
	}
	testing.expect_value(t, message, Maybe(string)("light doesn't support this property"))
}

@(test)
light__tests__an_invalid_light_is_refused_with_a_reason :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		json:  string,
		error: string,
	}
	cases := [?]Case {
		{"[]", "light must be an object"},
		{`{"intensity": false}`, "value must be a number"},
		{`{"intensity": {"stops": [[15, "red"], [17, "blue"]]}}`, "Expected number but found string instead."},
		{`{"color": 5}`, "value must be a string"},
		{`{"position": [0, 5]}`, "value must be an array of 3 numbers"},
		{`{"anchor": "something"}`, "value must be a valid enumeration value"},
	}
	for c in cases {
		light, err := convert(c.json)
		light_properties_destroy(&light.properties)
		testing.expectf(t, err == Maybe(string)(c.error), "%s: %v", c.json, err)
	}
}
