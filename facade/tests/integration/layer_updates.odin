#+test
#+private file
package mln_facade_tests_integration

// Layers that change after they drew: a property that comes to depend on the
// zoom, a new place in the style, and a new zoom on a tile the map keeps.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"

// A layer whose color comes to depend on the zoom draws the color of the
// zoom that the map moves to after.
@(test)
layer_updates__a_layer_updated_to_depend_on_the_zoom_follows_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		`{"version": 8, "sources": {},
            "layers": [{"id": "background", "type": "background", "paint": {"background-color": "red"}}]}`,
	)
	still_map_jump(&map_, {zoom = 0.0})
	testing.expect_value(t, still_map_render_center(&map_), [4]u8{255, 0, 0, 255})

	color := `["interpolate",["linear"],["zoom"],0,"red",14,"lime"]`
	expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, "background", "background-color", color))
	testing.expect_value(t, still_map_render_center(&map_), [4]u8{255, 0, 0, 255})

	still_map_jump(&map_, {zoom = 14.0})
	testing.expect_value(t, still_map_render_center(&map_), [4]u8{0, 255, 0, 255})
}

// A change with nothing to ease shows in one frame, and the map asks for
// none after it: a roof height where the style gave none shows at once,
// and the layer's opacity, which follows the zoom, stays as it was.
@(test)
layer_updates__a_paint_change_with_nothing_to_ease_asks_for_no_more_frames :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := display_make(still_options_default())
	defer display_destroy(&map_)
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "sources": {"buildings": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}}},
        "layers": [{"id": "buildings", "type": "fill-extrusion", "source": "buildings",
            "paint": {"fill-extrusion-opacity": ["interpolate", ["linear"], ["zoom"], 0, 0.5, 14, 1]}}]
    }`,
	)
	render_frame_statuses_destroy(display_settle(&map_))

	expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, "buildings", "fill-extrusion-roof-height", "5"))

	frames := display_settle(&map_)
	defer render_frame_statuses_destroy(frames)
	asking := 0
	for status in frames {
		asking += int(status.needs_repaint)
	}
	testing.expectf(t, asking == 0, "frames that asked for another: %d", asking)
}

// A still map over the streets fixtures, around them: their water as a
// fill and as a wide line, in `order`, on a background. Free it with
// `still_map_destroy`.
@(require_results)
streets_map :: proc(order: [2]string, worker_thread_count := 0) -> Still_Map {
	options := still_options_default()
	options.context_options.worker_thread_count = worker_thread_count
	options.context_options.asset_path = strings.concatenate({fixtures_root(), "/test/fixtures/api/assets"})
	map_ := still_map_make(options)
	water :: proc(id: string) -> string {
		paint := `{"fill-color":"blue"}` if id == "fill" else `{"line-color":"red","line-width":12}`
		return fmt.tprintf(
			`{{"id":"%s","type":"%s","source":"mapbox","source-layer":"water","paint":%s}}`,
			id,
			id,
			paint,
		)
	}
	style := strings.concatenate(
		{
			`{
        "version": 8,
        "sources": {"mapbox": {"type": "vector", "tiles": ["asset://streets/{z}-{x}-{y}.vector.pbf"]}},
        "layers": [{"id": "background", "type": "background", "paint": {"background-color": "white"}},
            `,
			water(order[0]),
			", ",
			water(order[1]),
			`]
    }`,
		},
		context.temp_allocator,
	)
	still_map_load_json(&map_, style)
	still_map_jump(&map_, {center = ll(37.8, -122.5), zoom = 10.0})
	return map_
}

// Reading assets and laying out their tiles share the same pool.
@(test)
layer_updates__one_worker_loads_and_draws_the_same_tiles_as_twelve :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	render :: proc(count: int) -> mln_style.Premultiplied_Image {
		map_ := streets_map({"fill", "line"}, count)
		defer still_map_destroy(&map_)
		return still_map_render(&map_)
	}
	single := render(1)
	defer mln_style.bitmap_image_destroy(&single)
	drawn := false
	for channel in single.data {
		drawn ||= channel != 255
	}
	testing.expect(t, drawn, "only the white background was drawn")
	twelve := render(12)
	defer mln_style.bitmap_image_destroy(&twelve)
	assert_same(&single, &twelve)
}

// How many tiles the map started to parse after the first `from` of its
// events.
@(require_results)
parses_since :: proc(map_: ^Still_Map, from: int) -> (count: int) {
	for &event in map_.events[from:] {
		if action, ok := event.(mln_engine.Map_Event_Tile_Action); ok && action.op == .Start_Parse {
			count += 1
		}
	}
	return count
}

// A moved layer draws in its new place without laying its tiles out again,
// as a style with the layers in that order draws them.
@(test)
layer_updates__a_moved_layer_draws_in_its_new_place_without_a_relayout :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := streets_map({"fill", "line"})
	defer still_map_destroy(&map_)
	before := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&before)
	testing.expect(t, parses_since(&map_, 0) > 0)

	from := len(map_.events)
	{
		edit, err := mln_engine.map_edit_loaded_style(&map_.map_)
		expect_ok(err)
		expect_ok(mln_style.style_move_layer(edit.style, "line", "fill"))
	}
	moved := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&moved)
	parses := parses_since(&map_, from)
	testing.expectf(t, parses == 0, "moving a layer laid its tiles out again: %d", parses)
	testing.expect(t, !mln_style.bitmap_image_equal(&before, &moved), "the moved layer draws where it did")
	in_place := streets_map({"line", "fill"})
	defer still_map_destroy(&in_place)
	expected := still_map_render(&in_place)
	defer mln_style.bitmap_image_destroy(&expected)
	testing.expect(
		t,
		mln_style.bitmap_image_equal(&expected, &moved),
		"the moved layer draws otherwise than a layer in its place",
	)
}

// A dashed line whose dash array steps at a zoom between two draws of the
// same tile shows the dashes of the zoom it draws at, as a map that starts
// at that zoom does.
@(test)
layer_updates__a_line_shows_the_dashes_of_its_zoom_on_a_kept_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	style := `{
      "version": 8,
      "sources": {"line": {"type": "geojson", "data": {"type": "LineString", "coordinates": [[-40, 0], [40, 0]]}}},
      "layers": [
        {"id": "background", "type": "background", "paint": {"background-color": "white"}},
        {"id": "line", "type": "line", "source": "line", "paint": {
          "line-width": 8,
          "line-dasharray": ["step", ["zoom"], ["literal", [1, 1]], 2.5, ["literal", [4, 1]]]
        }}
      ]
    }`
	render_at :: proc(map_: ^Still_Map, zoom: f64) -> mln_style.Premultiplied_Image {
		still_map_jump(map_, {center = ll(0.0, 0.0), zoom = zoom})
		return still_map_render(map_)
	}

	zoomed_map := still_map_still()
	defer still_map_destroy(&zoomed_map)
	still_map_load_json(&zoomed_map, style)
	image_destroy(render_at(&zoomed_map, 2.2))
	zoomed := render_at(&zoomed_map, 2.8)
	defer mln_style.bitmap_image_destroy(&zoomed)

	fresh_map := still_map_still()
	defer still_map_destroy(&fresh_map)
	still_map_load_json(&fresh_map, style)
	fresh := render_at(&fresh_map, 2.8)
	defer mln_style.bitmap_image_destroy(&fresh)

	testing.expect(
		t,
		slice.equal(zoomed.data[:], fresh.data[:]),
		"the zoomed map draws other dashes than a map that starts at its zoom",
	)
}

// The first data-driven paint on a line needs a new layout to index its
// features. The old geometry still draws while that layout is pending.
@(test)
layer_updates__the_first_frame_of_a_data_driven_fade_keeps_the_previous_line_color :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := still_map_continuous()
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "sources": {"roads": {"type": "geojson", "data": {
            "type": "Feature", "properties": {"color": "blue"},
            "geometry": {"type": "LineString", "coordinates": [[-10, 0], [10, 0]]}
        }}},
        "layers": [{"id": "road", "type": "line", "source": "roads", "paint": {
            "line-width": 8, "line-color": "red", "line-color-transition": {"duration": 1000}
        }}]
    }`,
	)
	center :: proc(map_: ^Still_Map) -> [4]u8 {
		image := still_map_image(map_)
		defer mln_style.bitmap_image_destroy(&image)
		return center_pixel(&image)
	}
	settled := still_map_settle(&map_)
	mln_engine.frame_result_destroy(&settled)
	testing.expect_value(t, center(&map_), [4]u8{255, 0, 0, 255})

	expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, "road", "line-color", `["get","color"]`))
	frame := still_map_frame(&map_)
	mln_engine.frame_result_destroy(&frame)
	testing.expect_value(t, center(&map_), [4]u8{255, 0, 0, 255})
	ended := still_map_settle_forced(&map_)
	mln_engine.frame_result_destroy(&ended)
	testing.expect_value(t, center(&map_), [4]u8{0, 0, 255, 255})
}
