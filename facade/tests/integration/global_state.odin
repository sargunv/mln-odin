#+test
#+private file
package mln_facade_tests_integration

// The style's global state, as the layers that read it draw it.

import "core:fmt"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// Free it with `still_map_destroy`.
@(require_results)
continuous_map :: proc() -> Still_Map {
	options := still_options_default()
	options.mode = .Continuous
	return still_map_make(options)
}

// Draws a frame, and returns the RGB of the pixel at its center.
frame_center :: proc(map_: ^Still_Map) -> [3]u8 {
	frame_result_destroy(still_map_frame(map_))
	return still_map_image_center(map_).rgb
}

// A change to the global state transitions the paint properties that read
// it: the frame that takes the change in starts the transition at its own
// time, so it still shows the old state, and the new one shows once the
// transition ends.
@(test)
global_state__a_global_state_change_transitions_a_paint_property :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := continuous_map()
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		`{
      "version": 8,
      "transition": {"duration": 100, "delay": 0},
      "state": {"color": {"default": "#ff0000"}},
      "sources": {},
      "layers": [{"id": "background", "type": "background", "paint": {"background-color": ["global-state", "color"]}}]
    }`,
	)

	initial := frame_center(&map_)
	testing.expectf(t, initial[0] > 240, "%v", initial)
	testing.expectf(t, initial[2] < 10, "%v", initial)

	expect_ok(mln_engine.map_set_global_state_property(&map_.map_, "color", `"#0000ff"`))
	changed := frame_center(&map_)
	testing.expectf(t, changed[0] > 200, "%v", changed)
	testing.expectf(t, changed[2] < 55, "%v", changed)

	frame_result_destroy(still_map_settle_forced(&map_))
	finished := frame_center(&map_)
	testing.expectf(t, finished[0] < 10, "%v", finished)
	testing.expectf(t, finished[2] > 240, "%v", finished)
}

// A layer added with a change to the global state that it reads never
// showed the old state, so it shows the new one at once.
@(test)
global_state__a_layer_added_with_a_global_state_change_shows_the_new_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := continuous_map()
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		`{
      "version": 8,
      "transition": {"duration": 100, "delay": 0},
      "state": {"color": {"default": "#0000ff"}},
      "sources": {},
      "layers": [{"id": "base", "type": "background", "paint": {"background-color": "#ff0000"}}]
    }`,
	)

	initial := frame_center(&map_)
	testing.expectf(t, initial[0] > 240, "%v", initial)
	testing.expectf(t, initial[1] < 10, "%v", initial)

	expect_ok(mln_engine.map_set_global_state_property(&map_.map_, "color", `"#00ff00"`))
	layer := `{"id": "added", "type": "background", "paint": {"background-color": ["global-state", "color"]}}`
	expect_ok(mln_engine.map_add_style_layer_json(&map_.map_, layer, nil))

	added := frame_center(&map_)
	testing.expectf(t, added[0] < 10, "%v", added)
	testing.expectf(t, added[1] > 240, "%v", added)
	testing.expectf(t, added[2] < 10, "%v", added)
}

// A color ramp shows the global state as it is after changes to state that
// it doesn't read, for each layer type with a ramp: as the layer joins in
// the same update as such a change, while the ramp reads no state, and as
// the ramp reads the state again in the same update as another.
@(test)
global_state__a_color_ramp_shows_the_current_state_after_an_unrelated_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	for layer_type in ([]string{"line", "heatmap", "color-relief"}) {
		ramp_property := "line-gradient" if layer_type == "line" else fmt.aprintf("%s-color", layer_type)
		defer if layer_type != "line" do delete(ramp_property)
		// Returns memory from `context.allocator`; free it with `delete`.
		ramp :: proc(layer_type, color: string) -> string {
			input: string
			switch layer_type {
			case "line":
				input = `["line-progress"], 0, `
			case "heatmap":
				input = `["heatmap-density"], 0, `
			case:
				input = `["elevation"], -20000, `
			}
			end := ", 20000, " if layer_type == "color-relief" else ", 1, "
			return fmt.aprintf(`["interpolate", ["linear"], %s%s%s%s]`, input, color, end, color)
		}
		state_ramp := ramp(layer_type, `["global-state", "color"]`)
		defer delete(state_ramp)
		lime_ramp := ramp(layer_type, `"lime"`)
		defer delete(lime_ramp)

		map_ := still_map_still()
		defer still_map_destroy(&map_)
		// Opaque black decodes to an elevation of -10000 m.
		dem_image := mln_style.bitmap_image_make(mln_style.Premultiplied, {256, 256})
		defer mln_style.bitmap_image_destroy(&dem_image)
		for i := 3; i < len(dem_image.data); i += 4 {
			dem_image.data[i] = 255
		}
		dem := mln_wire.shared_bytes_create(mln_engine.encode_png(&dem_image))
		requests := serve(&map_.context_, serving(dem))
		defer support.arc_release(requests)
		still_map_load_json(
			&map_,
			`{
            "version": 8,
            "state": {"color": {"default": "red"}, "unrelated": {"default": 0}},
            "sources": {
                "line": {
                    "type": "geojson",
                    "lineMetrics": true,
                    "data": {"type": "LineString", "coordinates": [[-20, 0], [20, 0]]}
                },
                "heatmap": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}},
                "color-relief": {"type": "raster-dem", "tiles": ["https://example.com/{z}/{x}/{y}.png"]}
            },
            "layers": [{"id": "background", "type": "background", "paint": {"background-color": "white"}}]
        }`,
		)
		still_map_jump(&map_, {center = ll(0.0, 0.0), zoom = 2.0})
		image_destroy(still_map_render(&map_))

		expect_center :: proc(t: ^testing.T, map_: ^Still_Map, expected: [3]u8, loc := #caller_location) {
			drawn := still_map_render_center(map_)
			for channel in 0 ..< 3 {
				testkit.expect_abs_diff_eq(t, f64(drawn[channel]), f64(expected[channel]), epsilon = 2.0, loc = loc)
			}
		}

		extra_paint: string
		switch layer_type {
		case "line":
			extra_paint = `, "line-width": 16`
		case "heatmap":
			extra_paint = `, "heatmap-radius": 64`
		}
		layer := fmt.aprintf(
			`{{"id": "ramp", "type": "%s", "source": "%s", "paint": {{"%s": %s%s}}}}`,
			layer_type,
			layer_type,
			ramp_property,
			state_ramp,
			extra_paint,
		)
		defer delete(layer)

		expect_ok(mln_engine.map_set_global_state_property(&map_.map_, "unrelated", "1"))
		expect_ok(mln_engine.map_add_style_layer_json(&map_.map_, layer, nil))
		expect_center(t, &map_, {255, 0, 0})

		expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, "ramp", ramp_property, lime_ramp))
		expect_center(t, &map_, {0, 255, 0})
		expect_ok(mln_engine.map_set_global_state_property(&map_.map_, "color", `"blue"`))
		expect_center(t, &map_, {0, 255, 0})

		expect_ok(mln_engine.map_set_global_state_property(&map_.map_, "unrelated", "2"))
		expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, "ramp", ramp_property, state_ramp))
		expect_center(t, &map_, {0, 0, 255})
	}
}

// Clearing a map's renderer data drops the renderer's layers, sources and
// images, and keeps the light, sky and global state it drew with, so the
// next still image is the same.
@(test)
global_state__clearing_the_data_keeps_the_light_sky_and_global_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		`{"version": 8, "sources": {},
        "state": {"color": {"default": "rgba(0,0,255,1)"}},
        "light": {"intensity": 0.2},
        "sky": {"sky-color": "rgba(0,255,0,1)"},
        "layers": [{"id": "background", "type": "background",
            "paint": {"background-color": ["to-color", ["global-state", "color"]]}}]}`,
	)
	expect_ok(mln_engine.map_set_global_state_property(&map_.map_, "color", `"rgba(255,0,0,1)"`))
	before := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&before)
	testing.expect_value(t, center_pixel(&before), [4]u8{255, 0, 0, 255})

	mln_engine.map_clear_data(&map_.map_)
	after := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&after)
	testing.expect(t, mln_style.bitmap_image_equal(&before, &after), "the image changed once the data was cleared")
}
