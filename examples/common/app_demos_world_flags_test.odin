#+test
#+private file
package mln_examples_common

import "core:fmt"
import "core:testing"
import mln_engine "mln:engine"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The value of the flags' property `name`, which must be set, in temp memory.
flags_property :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	name: string,
	loc := #caller_location,
) -> serde_json.Value {
	text, ok := layer_property_text(t, map_, FLAGS_LAYER, name, loc).?
	if !ok {
		testing.fail_now(t, fmt.tprintf("the flags set no %s", name), loc = loc)
	}
	return parse_json(t, text, loc)
}

expect_near :: proc(t: ^testing.T, value: serde_json.Value, expected: f64, loc := #caller_location) {
	number, ok := serde_json.value_as_f64(value)
	testing.expectf(t, ok && abs(number - expected) < 1e-4, "%v, not %v", value, expected, loc = loc)
}

@(test)
app__demos__world_flags__tests__world_flags_controls_update_style_properties_in_place :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	opened := app_select_demo(app, "world-flags", map_)
	defer host_requests_destroy(&opened)
	expect_style_loads(t, map_, find_demo_style(t, opened[:]))
	// Sets a control, whose edit asks the host for nothing: the style stays.
	set :: proc(
		t: ^testing.T,
		app: ^App,
		map_: ^mln_engine.Map,
		id: string,
		value: Control_Value,
		loc := #caller_location,
	) {
		requests := app_edit(app, {panel = Panel_Demo(app.visit), id = id, value = value}, map_)
		defer host_requests_destroy(&requests)
		testing.expect_value(t, len(requests), 0, loc = loc)
	}

	initial_offset := flags_property(t, map_, "text-radial-offset")
	expect_json(t, serde_json.value_index_array(flags_property(t, map_, "icon-image"), 1), `"flags-rect:"`)

	set(t, app, map_, "style", "circle")
	expect_json(t, serde_json.value_index_array(flags_property(t, map_, "icon-image"), 1), `"flags-circle:"`)
	circle_offset := flags_property(t, map_, "text-radial-offset")
	testing.expect(
		t,
		!serde_json.value_equal(circle_offset, initial_offset),
		"circular flags are taller, so their labels are further away",
	)

	set(t, app, map_, "scale", 3.0)
	scaled_size := flags_property(t, map_, "icon-size")
	expect_json(t, serde_json.value_index_array(scaled_size, 0), `"interpolate"`)
	expect_near(t, serde_json.value_index_array(scaled_size, 8), 9.0)
	testing.expect(t, !serde_json.value_equal(flags_property(t, map_, "text-radial-offset"), circle_offset))

	set(t, app, map_, "zoom-scale", false)
	expect_near(t, flags_property(t, map_, "icon-size"), 3.0)
	expect_near(
		t,
		flags_property(t, map_, "text-radial-offset"),
		3.0 * (f64(LOGICAL_SIZE_PX) * 0.5 / LABEL_TEXT_SIZE) + 0.55,
	)
}
