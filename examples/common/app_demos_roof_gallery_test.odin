#+test
#+private file
package mln_examples_common

import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

@(test)
app__demos__roof_gallery__tests__the_gallery_shows_every_roof_shape_of_the_style_spec :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Sorted, each shape once.
	shapes := make([dynamic]string, context.temp_allocator)
	for specimen in specimens {
		append(&shapes, specimen.shape)
	}
	slice.sort(shapes[:])
	present := slice.unique(shapes[:])
	expected := [?]string {
		"flat",
		"skillion",
		"gabled",
		"hipped",
		"half_hipped",
		"pyramidal",
		"mansard",
		"gambrel",
		"saltbox",
		"round",
		"dome",
		"side_hipped",
		"side_half_hipped",
		"double_saltbox",
		"quadruple_saltbox",
		"cone",
		"onion",
	}
	slice.sort(expected[:])
	testing.expectf(t, slice.equal(present, expected[:]), "expected %v, got %v", expected, present)
	testing.expect_value(t, len(specimens), len(expected))
}

@(test)
app__demos__roof_gallery__tests__roof_gallery_controls_update_footprint_orientation_and_height_live :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	requests := app_select_demo(app, "roof-gallery", map_)
	defer host_requests_destroy(&requests)
	expect_style_loads(t, map_, find_demo_style(t, requests[:]))
	drop_requests(app_on_style_loaded(app, map_))

	// Switching footprint updates the layer filter in place.
	app_set_control(app, "footprint", "courtyard", map_)
	filter, _ := mln_style.style_layer_json(&map_.style.style, BUILDINGS_LAYER, context.temp_allocator)
	testing.expectf(t, strings.contains(filter, `"courtyard"`), "expected courtyard filter in %s", filter)

	// Dragging the bearing slider switches orientation to bearing and applies a numeric direction.
	app_set_control(app, "bearing", 135.0, map_)
	expect_json(t, layer_property(t, map_, BUILDINGS_LAYER, "fill-extrusion-roof-direction"), "135.0")
	orientation, _ := find_control(t, app_controls(t, app), "orientation").kind.(Control_Kind_Segmented)
	testing.expect_value(t, orientation.value, "bearing")

	// Dragging the bearing slider to 360° preserves 360° without wrapping to 0°.
	app_set_control(app, "bearing", 360.0, map_)
	expect_json(t, layer_property(t, map_, BUILDINGS_LAYER, "fill-extrusion-roof-direction"), "360.0")
	bearing, _ := find_control(t, app_controls(t, app), "bearing").kind.(Control_Kind_Slider)
	testing.expect_value(t, bearing.value, 360.0)

	// Returning to `across` restores the orientation property and per-feature side-hip bearing.
	app_set_control(app, "orientation", "across", map_)
	expect_json(t, layer_property(t, map_, BUILDINGS_LAYER, ROOF_ORIENTATION_PROP), `"across"`)
	direction := layer_property_text(t, map_, BUILDINGS_LAYER, "fill-extrusion-roof-direction").? or_else ""
	testing.expect(t, strings.contains(direction, "side_dir_across"))

	// Dragging roof height disables default pitch, and re-enabling default pitch omits roof height.
	testing.expect_value(t, layer_property_text(t, map_, BUILDINGS_LAYER, "fill-extrusion-roof-height"), nil)
	app_set_control(app, "roof_height", 6.5, map_)
	expect_json(t, layer_property(t, map_, BUILDINGS_LAYER, "fill-extrusion-roof-height"), "6.5")
	expect_json(t, layer_property(t, map_, BUILDINGS_LAYER, "fill-extrusion-height"), "13.5")
	app_set_control(app, "default_pitch", true, map_)
	testing.expect_value(t, layer_property_text(t, map_, BUILDINGS_LAYER, "fill-extrusion-roof-height"), nil)
}
