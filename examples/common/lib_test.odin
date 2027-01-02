#+test
#+private file
package mln_examples_common

import "core:testing"
import mln_engine "mln:engine"
import mln_camera_scale "mln:plugins/camera_scale"
import mln_clip "mln:plugins/clip"
import mln_debug_overlays "mln:plugins/debug_overlays"
import mln_gltf "mln:plugins/gltf"
import mln_image_process "mln:plugins/image_process"
import mln_location_puck "mln:plugins/location_puck"
import mln_opening_hours "mln:plugins/opening_hours"
import mln_particles "mln:plugins/particles"
import mln_projections "mln:plugins/projections"
import mln_regex "mln:plugins/regex"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

has_layer_type :: proc(style: ^mln_style.Style_Registry, name: string) -> bool {
	layer_type := mln_style.style_registry_layer_type(style, name)
	defer mln_style.erased_style_layer_type_release(layer_type)
	return layer_type != nil
}

@(test)
tests__the_arctic_style_draws_in_epsg_3413 :: proc(t: ^testing.T) {
	testkit.begin(t)
	catalog, err := serde_json.from_str(#load("../../upstream/examples/styles.json", string))
	defer serde_json.value_destroy(&catalog)
	if err != nil {
		testing.fail_now(t, serde_json.error_text(err))
	}
	styles, has_styles := serde_json.value_index(catalog, "styles").(serde_json.Array)
	if !has_styles {
		testing.fail_now(t, "styles is no array")
	}
	arctic: serde_json.Value
	found := false
	for style in styles {
		if key, ok := serde_json.value_index(style, "key").(string); ok && key == "arctic" {
			arctic = style
			found = true
			break
		}
	}
	if !found {
		testing.fail_now(t, "no style arctic")
	}
	projection := serde_json.value_index(serde_json.value_index(arctic, "json"), "projection")
	type, _ := serde_json.value_index(projection, "type").(string)
	testing.expect_value(t, type, mln_projections.EPSG_3413_NAME)
}

@(test)
tests__registry_registers_all_app_plugins :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry_, handles := registry_with_handles()
	defer plugin_handles_destroy(&handles)
	defer support.arc_release(registry_)
	style := registry_.style
	testing.expect(t, has_layer_type(style, mln_debug_overlays.COLLISION_BOXES_LAYER_TYPE))
	testing.expect(t, has_layer_type(style, mln_debug_overlays.TILE_BOUNDARIES_LAYER_TYPE))
	testing.expect(t, has_layer_type(style, mln_location_puck.LAYER_TYPE))
	testing.expect(t, has_layer_type(style, mln_gltf.LAYER_TYPE))
	testing.expect(t, has_layer_type(style, mln_image_process.LAYER_TYPE))
	testing.expect(t, has_layer_type(style, mln_particles.LAYER_TYPE))
	testing.expect(t, has_layer_type(style, mln_clip.LAYER_TYPE))
	for name in ([?]string{FORECAST_SPRITE_TYPE, "svg"}) {
		testing.expectf(t, mln_engine.registry_sprite_type(registry_, name) != nil, "no sprite type %s", name)
	}
	functions := style.parser.functions
	testing.expect(t, mln_style.functions_get(functions, mln_camera_scale.CAMERA_SCALE_EXPRESSION) != nil)
	testing.expect(t, mln_style.functions_get(functions, mln_debug_overlays.TILE_DEBUG_COLOR_EXPRESSION) != nil)
	testing.expect(t, mln_style.functions_get(functions, mln_regex.REGEX_MATCH_EXPRESSION) != nil)
	testing.expect(t, mln_style.functions_get(functions, mln_regex.REGEX_REPLACE_EXPRESSION) != nil)
	testing.expect(t, mln_style.functions_get(functions, mln_opening_hours.IS_OPEN_NOW_EXPRESSION) != nil)
	testing.expect_value(
		t,
		mln_opening_hours.opening_hours_clock_unix_seconds(handles.opening_hours_clock),
		DEFAULT_OPENING_HOURS_UNIX_SECONDS,
	)
	testing.expect(t, mln_style.style_registry_projection(style, mln_projections.EPSG_3413_NAME) != nil)
	testing.expect(t, mln_style.style_registry_projection(style, mln_projections.EPSG_4326_NAME) != nil)
	testing.expect(t, mln_style.style_registry_projection(style, mln_projections.PLANAR_NAME) != nil)
}

@(test)
port__lib__registry_takes_the_experimental_style_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry_ := registry()
	defer support.arc_release(registry_)
	style, err := mln_style.style_from_json(
		registry_.style,
		`{"version":8,"sources":{"s":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},"layers":[` +
		`{"id":"roofs","type":"fill-extrusion","source":"s","layout":` +
		`{"org.maplibre.mlnrs:fill-extrusion-roof-orientation":"across"}}]}`,
	)
	defer mln_style.style_destroy(&style)
	testing.expect(t, err == nil)
	orientation, property_err := mln_style.style_layer_property_json(
		&style,
		"roofs",
		"org.maplibre.mlnrs:fill-extrusion-roof-orientation",
		context.temp_allocator,
	)
	testing.expect(t, property_err == nil)
	testing.expect_value(t, orientation, `"across"`)
}
