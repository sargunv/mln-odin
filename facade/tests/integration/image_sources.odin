#+test
#+private file
package mln_facade_tests_integration

// Image sources: where they draw, and those without an image yet.

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

add_raster_layer :: proc(map_: ^Still_Map, id: string, source: string) {
	layer := fmt.tprintf(`{{"id": "%s", "type": "raster", "source": "%s"}}`, id, source)
	expect_ok(mln_engine.map_add_style_layer_json(&map_.map_, layer, nil))
}

// `value` as `serde_json` writes an `f64`, `10.0` with its fraction: the source
// reads floats, not integers. In temp memory.
@(require_results)
json_number :: proc(value: f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_debug_f64(&b, value)
	return strings.to_string(b)
}

// A raster layer draws over an image source at the edges of what it can
// show: corners that are all one point, corners wholly beyond the latitudes
// Web Mercator shows, whose tile cover is empty, and the globe zoomed out
// below zoom 0.
@(test)
image_sources__an_image_source_draws_at_the_edges_of_what_it_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	Case :: struct {
		corners: [4]mln_style.Lat_Lng,
		globe:   bool,
	}
	one_point := [4]mln_style.Lat_Lng{ll(0.0, 0.0), ll(0.0, 0.0), ll(0.0, 0.0), ll(0.0, 0.0)}
	beyond_mercator := [4]mln_style.Lat_Lng{ll(88.0, -10.0), ll(88.0, 10.0), ll(86.0, 10.0), ll(86.0, -10.0)}
	near_the_pole := [4]mln_style.Lat_Lng{ll(60.0, -10.0), ll(60.0, 10.0), ll(50.0, 10.0), ll(50.0, -10.0)}
	for case_ in ([3]Case{{one_point, false}, {beyond_mercator, false}, {near_the_pole, true}}) {
		corners, globe := case_.corners, case_.globe
		map_ := still_map_still()
		defer still_map_destroy(&map_)
		still_map_load_json(&map_, EMPTY_STYLE)
		if globe {
			projection := `{"type": "vertical-perspective"}`
			expect_ok(mln_engine.map_set_style_root_property(&map_.map_, "projection", projection))
		}
		coordinates: [4]string
		for corner, i in corners {
			longitude := json_number(corner.lon)
			latitude := json_number(corner.lat)
			coordinates[i] = fmt.tprintf("[%s, %s]", longitude, latitude)
		}
		source := fmt.tprintf(
			`{{"type": "image", "coordinates": [%s]}}`,
			strings.join(coordinates[:], ", ", context.temp_allocator),
		)
		expect_ok(mln_engine.map_add_style_source_json(&map_.map_, "image", source))
		empty := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4})
		expect_ok(mln_builtins.map_set_image_source(&map_.map_, "image", empty))
		add_raster_layer(&map_, "raster", "image")
		if globe {
			// The camera takes the style's projection at the map's next
			// update: on the globe, a zoom below 0 stays.
			image_destroy(still_map_render(&map_))
			still_map_jump(&map_, {center = ll(80.0, 0.0), zoom = -1.5})
			snapshot := mln_engine.map_snapshot(&map_.map_)
			defer mln_engine.map_snapshot_destroy(&snapshot)
			camera := mln_engine.camera_options_from_camera(snapshot.view.camera)
			zoom, ok := camera.zoom.?
			testing.expect(t, ok)
			testkit.expect_abs_diff_eq(t, -1.5, zoom, epsilon = 1e-9)
		}
		image := still_map_render(&map_)
		defer mln_style.bitmap_image_destroy(&image)
		testing.expectf(t, image.size.width == 256, "%v: %d", corners, image.size.width)
	}
}

// Whether the event names an error.
@(require_results)
reports_error :: proc(event: mln_engine.Map_Event) -> bool {
	#partial switch e in event {
	case mln_engine.Map_Event_Render_Error, mln_engine.Map_Event_Glyphs_Error, mln_engine.Map_Event_Sprite_Error:
		return true
	case mln_engine.Map_Event_Tile_Action:
		return e.op == .Error
	}
	return false
}

// An image source without a url starts empty: it requests nothing and draws
// nothing until it gets an image or a url.
@(test)
image_sources__an_image_source_without_a_url_draws_once_it_has_an_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	requests := serve(&map_.context_, {
		call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			return file_response("test/fixtures/image/no_profile.png")
		},
	})
	defer support.arc_release(requests)
	still_map_load_json(
		&map_,
		`{
      "version": 8,
      "sources": {
        "image": {"type": "image", "coordinates": [[-180, 80], [180, 80], [180, -80], [-180, -80]]}
      },
      "layers": [{"id": "image", "type": "raster", "source": "image"}]
    }`,
	)
	testing.expect(t, mln_style.style_source(&map_.map_.style.style, "image") != nil)

	testing.expect_value(t, still_map_render_center(&map_), [4]u8{0, 0, 0, 0})
	testing.expect_value(t, requests_len(requests), 0)

	red := mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1})
	copy(red.data[:], []u8{255, 0, 0, 255})
	expect_ok(mln_builtins.map_set_image_source(&map_.map_, "image", red))
	testing.expect_value(t, still_map_render_center(&map_), [4]u8{255, 0, 0, 255})

	{
		edit, err := mln_engine.map_edit_loaded_style(&map_.map_)
		expect_ok(err)
		url := mln_style.image_source_type_set_url("image", "fixture://image.png", edit.style.allocator)
		expect_ok(mln_style.style_apply(edit.style, url))
	}
	// A still image waits for the image it draws.
	image_destroy(still_map_render(&map_))
	testing.expectf(t, requests_len(requests) == 1, "%v", requests_all(requests))
	urls := requests_urls(requests, .Image)
	testing.expectf(t, len(urls) == 1 && urls[0] == "fixture://image.png", "%v", urls)
	for event in map_.events {
		testing.expectf(t, !reports_error(event), "%v", event)
	}
}

// The test above passes as well with a check that never finds one.
@(test)
port__image_sources__an_event_with_an_error_is_told_from_one_without :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, reports_error(mln_engine.Map_Event_Render_Error{}))
	testing.expect(t, reports_error(mln_engine.Map_Event_Glyphs_Error{}))
	testing.expect(t, reports_error(mln_engine.Map_Event_Sprite_Error{}))
	testing.expect(t, reports_error(mln_engine.Map_Event_Tile_Action{op = .Error}))
	testing.expect(t, !reports_error(mln_engine.Map_Event_Tile_Action{op = .Cancelled}))
	testing.expect(t, !reports_error(mln_engine.Map_Event_Idle{}))
}
