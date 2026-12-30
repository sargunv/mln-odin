#+test
#+private file
package mln_examples_common

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The JSON of the layer's property, which must be set, in temp memory.
read :: proc(t: ^testing.T, map_: ^mln_engine.Map, id, name: string, loc := #caller_location) -> string {
	value, ok := layer_property_text(t, map_, id, name, loc).?
	if !ok {
		testing.fail_now(t, fmt.tprintf("%s sets no %s", id, name), loc = loc)
	}
	return value
}

parse_f32 :: proc(t: ^testing.T, text: string, loc := #caller_location) -> f32 {
	value, ok := support.parse_f32(text)
	if !ok {
		testing.fail_now(t, fmt.tprintf("%s is no number", text), loc = loc)
	}
	return value
}

@(test)
app__demos__starfield__tests__controls_edit_the_selected_population_and_keep_the_other_stars :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	requests := app_select_demo(app, "starfield", map_)
	defer host_requests_destroy(&requests)
	expect_style_loads(t, map_, find_demo_style(t, requests[:]))
	drop_requests(app_on_style_loaded(app, map_))
	testing.expect(t, mln_style.style_image(&map_.style.style, PANORAMA) != nil)
	testing.expect(t, mln_style.style_image(&map_.style.style, MASK) != nil)
	testing.expect_value(
		t,
		layer_property_text(t, map_, "milky-way", "star-density-image"),
		Maybe(string)(serde_json.to_string(MASK, context.temp_allocator)),
	)
	initial := layer_property_text(t, map_, "stars", "star-density")
	app_set_control(app, "orbits", false, map_)
	app_set_control(app, "band", 0.0, map_)
	app_set_control(app, "frozen", true, map_)
	app_set_control(app, "backdrop", "clear", map_)
	app_set_control(app, "photo", 0.0, map_)
	app_set_control(app, "gradient", "linear", map_)
	app_set_control(app, "longitude", 73.0, map_)
	app_set_control(app, "roll", -45.0, map_)
	app_set_control(app, "distribution", "band", map_)
	testing.expect_value(t, layer_property_text(t, map_, "stars", "star-density"), initial)
	testing.expect_value(t, read(t, map_, "orbits", "visibility"), `"none"`)
	testing.expect_value(t, parse_f32(t, read(t, map_, "milky-way", "star-density")), 0.0)
	testing.expect_value(t, parse_f32(t, read(t, map_, "stars", "star-time")), 0.0)
	center, center_err := serde_json.read_document(
		read(t, map_, "space", "backdrop-center"),
		serde_json.read_vector2f64,
	)
	if center_err != nil {
		b := strings.builder_make(context.temp_allocator)
		serde_json.error_format(&b, center_err)
		testing.fail_now(t, strings.to_string(b))
	}
	testing.expect_value(t, center, [2]f64{73.0, -13.0})
	testing.expect_value(t, read(t, map_, "space", "backdrop-center"), read(t, map_, "milky-way", "star-center"))
	testing.expect_value(t, read(t, map_, "space", "backdrop-roll"), read(t, map_, "milky-way", "star-roll"))
	testing.expect_value(t, parse_f32(t, read(t, map_, "space", "backdrop-image-opacity")), 0.0)
	testing.expect_value(t, read(t, map_, "space", "backdrop-gradient"), `"linear"`)
	testing.expect_value(t, read(t, map_, "milky-way", "star-distribution"), `"band"`)
	testing.expect_value(t, read(t, map_, "milky-way", "star-density-image"), `""`)
	testing.expect_value(t, read(t, map_, "space", "backdrop-gradient-color"), `"rgba(0,0,0,0)"`)
	app_set_control(app, "gradient", "none", map_)
	testing.expect_value(t, read(t, map_, "space", "backdrop-color"), `"rgba(0,0,0,0)"`)
}
