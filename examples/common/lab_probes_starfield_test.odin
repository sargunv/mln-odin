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

// An error of an engine call ends the test.
expect_success :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc = loc)
	}
}

// Sets a control and drops the effects.
set_control :: proc(lab: ^Lab, id: string, value: Control_Value, map_: ^mln_engine.Map) {
	effects := lab_set_control(lab, id, value, map_)
	lab_effects_destroy(&effects)
}

// The JSON of the layer's property, nil when it isn't set, in temp memory.
layer_property_json :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	id, name: string,
	loc := #caller_location,
) -> Maybe(string) {
	style := map_.style
	value, err := mln_style.style_layer_property_json(&style.style, id, name, context.temp_allocator)
	expect_success(t, err, loc)
	return value
}

// As `layer_property_json`, of a property that must be set.
read :: proc(t: ^testing.T, map_: ^mln_engine.Map, id, name: string, loc := #caller_location) -> string {
	value, ok := layer_property_json(t, map_, id, name, loc).?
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
lab__probes__starfield__tests__controls_edit_the_selected_population_and_keep_the_other_stars :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The style names a source to request, which can outlive the test.
	context.allocator = support.process_allocator()
	context_options: mln_engine.Context_Options
	context_, context_err := mln_engine.context_with_registry(&context_options, registry())
	defer mln_engine.context_destroy(&context_)
	expect_success(t, context_err)
	map_, map_err := mln_engine.context_create_map(&context_, mln_engine.MAP_OPTIONS_DEFAULT)
	defer mln_engine.map_destroy(&map_)
	expect_success(t, map_err)
	lab := lab_make()
	defer lab_destroy(&lab)
	{
		effects := lab_select_probe(&lab, "starfield", &map_)
		defer lab_effects_destroy(&effects)
		for effect in effects {
			if load, ok := effect.(Lab_Effect_Load_Style_Json); ok {
				if err := mln_engine.map_set_style_json(&map_, load.json); err != nil {
					b := strings.builder_make(context.temp_allocator)
					mln_style.style_load_error_format(&b, err)
					testing.fail_now(t, strings.to_string(b))
				}
			}
		}
	}
	{
		effects := lab_on_style_loaded(&lab, &map_)
		lab_effects_destroy(&effects)
	}
	testing.expect(t, mln_style.style_image(&map_.style.style, PANORAMA) != nil)
	testing.expect(t, mln_style.style_image(&map_.style.style, MASK) != nil)
	testing.expect_value(
		t,
		layer_property_json(t, &map_, "milky-way", "star-density-image"),
		Maybe(string)(serde_json.to_string(MASK, context.temp_allocator)),
	)
	initial := layer_property_json(t, &map_, "stars", "star-density")
	set_control(&lab, "band", 0.0, &map_)
	set_control(&lab, "frozen", true, &map_)
	set_control(&lab, "backdrop", "clear", &map_)
	set_control(&lab, "photo", 0.0, &map_)
	set_control(&lab, "gradient", "linear", &map_)
	set_control(&lab, "longitude", 73.0, &map_)
	set_control(&lab, "roll", -45.0, &map_)
	set_control(&lab, "distribution", "band", &map_)
	testing.expect_value(t, layer_property_json(t, &map_, "stars", "star-density"), initial)
	testing.expect_value(t, parse_f32(t, read(t, &map_, "milky-way", "star-density")), 0.0)
	testing.expect_value(t, parse_f32(t, read(t, &map_, "stars", "star-time")), 0.0)
	center, center_err := serde_json.read_document(
		read(t, &map_, "space", "backdrop-center"),
		serde_json.read_vector2f64,
	)
	if center_err != nil {
		b := strings.builder_make(context.temp_allocator)
		serde_json.error_format(&b, center_err)
		testing.fail_now(t, strings.to_string(b))
	}
	testing.expect_value(t, center, [2]f64{73.0, -13.0})
	testing.expect_value(t, read(t, &map_, "space", "backdrop-center"), read(t, &map_, "milky-way", "star-center"))
	testing.expect_value(t, read(t, &map_, "space", "backdrop-roll"), read(t, &map_, "milky-way", "star-roll"))
	testing.expect_value(t, parse_f32(t, read(t, &map_, "space", "backdrop-image-opacity")), 0.0)
	testing.expect_value(t, read(t, &map_, "space", "backdrop-gradient"), `"linear"`)
	testing.expect_value(t, read(t, &map_, "milky-way", "star-distribution"), `"band"`)
	testing.expect_value(t, read(t, &map_, "milky-way", "star-density-image"), `""`)
	testing.expect_value(t, read(t, &map_, "space", "backdrop-gradient-color"), `"rgba(0,0,0,0)"`)
	set_control(&lab, "gradient", "none", &map_)
	testing.expect_value(t, read(t, &map_, "space", "backdrop-color"), `"rgba(0,0,0,0)"`)
}
