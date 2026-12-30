#+test
#+private file
package mln_examples_common

import "core:testing"
import mln_engine "mln:engine"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// A style with the layers that the demo changes.
LIBERTY_LIKE_STYLE :: `{
	"version": 8,
	"sources": {
		"vec": { "type": "geojson", "data": { "type": "FeatureCollection", "features": [] } },
		"terrain": { "type": "raster-dem", "tiles": ["https://example.com/{z}/{x}/{y}.png"] }
	},
	"light": { "intensity": 0.3 },
	"sky": { "sky-color": "#88c6fc", "horizon-color": "#ffffff", "fog-color": "#ffffff" },
	"layers": [
		{ "id": "bg", "type": "background", "paint": { "background-color": "#f4f2ec" } },
		{ "id": "terrain-hillshade", "type": "hillshade", "source": "terrain" },
		{
			"id": "building-3d",
			"type": "fill-extrusion",
			"source": "vec",
			"paint": { "fill-extrusion-color": "#d8d3cb", "fill-extrusion-opacity": 0.8, "fill-extrusion-vertical-gradient": true }
		},
		{ "id": "place-labels", "type": "symbol", "source": "vec" }
	]
}`

light :: proc(t: ^testing.T, map_: ^mln_engine.Map, loc := #caller_location) -> serde_json.Value {
	return root_property(t, map_, "light", loc)
}

number_of :: proc(value: serde_json.Value, key: string) -> f64 {
	return serde_json.value_as_f64(serde_json.value_index(value, key)) or_else -1
}

paint_number :: proc(t: ^testing.T, map_: ^mln_engine.Map, layer, property: string, loc := #caller_location) -> f64 {
	return serde_json.value_as_f64(layer_property(t, map_, layer, property, loc)) or_else -1
}

@(test)
app__demos__sunlight__tests__daylight_keyframes_parse_into_light_and_sky_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	map_ := &fixture.map_
	expect_style_loads(t, map_, LIBERTY_LIKE_STYLE)
	demo := sunlight_make()
	defer sunlight_destroy(&demo)
	for hour in ([?]f64{5.5, 6.5, 9.5, 12.5, 16.75, 19.25, 20.0}) {
		demo.time_hours = hour
		sample := sunlight_daylight(&demo)
		light_err := mln_engine.map_set_style_root_property(
			map_,
			"light",
			sunlight_light_json(&demo, &sample, 0, context.temp_allocator),
		)
		testing.expectf(t, light_err == nil, "light JSON at %vh should parse", hour)
		sky_err := mln_engine.map_set_style_root_property(
			map_,
			"sky",
			sunlight_sky_json(&sample, 0, context.temp_allocator),
		)
		testing.expectf(t, sky_err == nil, "sky JSON at %vh should parse", hour)
	}
}

@(test)
app__demos__sunlight__tests__light_sliders_keep_manual_intensities_during_animation_until_a_preset_is_selected :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	expect_style_loads(t, map_, LIBERTY_LIKE_STYLE)
	drop_requests(app_select_demo(app, "sunlight", map_))
	drop_requests(app_on_style_loaded(app, map_))
	Setting :: struct {
		id, property: string,
		value:        f64,
	}
	settings := [?]Setting {
		{"directional_intensity", "intensity", 0.25},
		{"ambient_intensity", "ambient-intensity", 0.75},
		{"ground_mix", GROUND_LIGHTING_MIX, 0.5},
	}
	for setting in settings {
		app_set_control(app, setting.id, setting.value, map_)
	}
	testing.expect_value(
		t,
		serde_json.value_as_str(serde_json.value_index(light(t, map_), "anchor")) or_else "",
		PLANET_LIGHT_ANCHOR,
	)
	app_set_control(app, "viewport_light", true, map_)
	position := serde_json.value_index(light(t, map_), "position")
	app_set_control(app, "animate", true, map_)
	drop_requests(app_tick(app, 1000.0, map_))
	animated := light(t, map_)
	testing.expect(t, !serde_json.value_equal(serde_json.value_index(animated, "position"), position))
	expect_json(t, serde_json.value_index(animated, "anchor"), `"viewport"`)
	controls := app_controls(t, app)
	for setting in settings {
		slider, is_slider := find_control(t, controls, setting.id).kind.(Control_Kind_Slider)
		testing.expectf(t, is_slider, "%s must be a slider", setting.id)
		testing.expect_value(t, slider.value, setting.value)
		testing.expect_value(t, number_of(animated, setting.property), setting.value)
	}

	app_set_control(app, "preset", "noon", map_)
	noon := light(t, map_)
	sample := sample_day(12.5)
	testing.expect(t, abs(number_of(noon, "intensity") - sample.sun_intensity) < 1e-5)
	testing.expect(t, abs(number_of(noon, "ambient-intensity") - sample.ambient_intensity) < 1e-5)
	testing.expect_value(t, number_of(noon, GROUND_LIGHTING_MIX), 0.5)
}

@(test)
app__demos__sunlight__tests__sunlight_uses_neutral_buildings_and_restores_the_catalog_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	expect_style_loads(t, map_, LIBERTY_LIKE_STYLE)
	original_light := light(t, map_)
	original_color := layer_property(t, map_, BUILDING_3D_LAYER, "fill-extrusion-color")
	requests := app_select_demo(app, "sunlight", map_)
	defer host_requests_destroy(&requests)
	drop_requests(app_on_style_loaded(app, map_))
	testing.expect(t, loads_catalog_style(requests[:], "liberty-3d"))
	testing.expect_value(t, number_of(light(t, map_), GROUND_LIGHTING_MIX), 1.0)
	expect_json(t, layer_property(t, map_, TERRAIN_HILLSHADE, "visibility"), `"none"`)
	expect_json(t, layer_property(t, map_, BUILDING_3D_LAYER, "fill-extrusion-color"), `"rgba(222,222,222,1)"`)
	testing.expect_value(t, paint_number(t, map_, BUILDING_3D_LAYER, "fill-extrusion-opacity"), 1.0)
	occlusion := [?]string {
		"fill-extrusion-ambient-occlusion-wall-intensity",
		"fill-extrusion-ambient-occlusion-ground-intensity",
	}
	for property in occlusion {
		strength := paint_number(t, map_, BUILDING_3D_LAYER, property)
		testing.expect(t, strength > 0.0 && strength <= 0.2, property)
	}
	app_set_control(app, "ambient_occlusion", false, map_)
	for property in occlusion {
		testing.expect_value(t, paint_number(t, map_, BUILDING_3D_LAYER, property), 0.0)
	}
	testing.expect_value(t, paint_number(t, map_, "place-labels", SYMBOL_LIGHTING_MIX), 0.0)
	app_set_control(app, "shade_labels", true, map_)
	app_set_control(app, "ground_mix", 0.5, map_)
	testing.expect_value(t, paint_number(t, map_, "place-labels", SYMBOL_LIGHTING_MIX), 0.5)

	app_set_control(app, "animate", true, map_)
	testing.expect(t, app_needs_tick(app))
	drop_requests(app_select_demo(app, nil, map_))
	testing.expect(t, !app_needs_tick(app))
	testing.expect_value(t, layer_property_text(t, map_, TERRAIN_HILLSHADE, "visibility"), nil)
	sky := root_property(t, map_, "sky")
	expect_json(t, serde_json.value_index(sky, "sky-color"), `"rgba(136,198,252,1)"`)
	testing.expect(t, serde_json.value_equal(light(t, map_), original_light))
	color := layer_property(t, map_, BUILDING_3D_LAYER, "fill-extrusion-color")
	testing.expect(t, serde_json.value_equal(color, original_color))
	expect_json(t, layer_property(t, map_, BUILDING_3D_LAYER, "fill-extrusion-vertical-gradient"), "true")
	opacity := paint_number(t, map_, BUILDING_3D_LAYER, "fill-extrusion-opacity")
	testing.expect(t, abs(opacity - 0.8) < 1e-4)
}
