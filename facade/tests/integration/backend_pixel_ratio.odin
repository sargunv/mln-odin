#+test
#+private file
package mln_facade_tests_integration

// A map whose pixel ratio changes renders as a map made at the new ratio, and
// keeps its tiles.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

STYLE :: `{
  "version": 8,
  "center": [0, 20],
  "zoom": 0.5,
  "sources": {
    "streets": { "type": "vector", "tiles": ["http://tiles/{z}-{x}-{y}.pbf"], "maxzoom": 0 }
  },
  "glyphs": "http://glyphs/{fontstack}/{range}.pbf",
  "sprite": "http://sprites/sprite",
  "layers": [
    { "id": "background", "type": "background", "paint": { "background-color": "white" } },
    { "id": "water", "type": "fill", "source": "streets", "source-layer": "water",
      "paint": { "fill-color": "#9cf" } },
    { "id": "admin", "type": "line", "source": "streets", "source-layer": "admin",
      "paint": { "line-color": "#333", "line-width": 1.5, "line-dasharray": [3, 2] } },
    { "id": "vertices", "type": "circle", "source": "streets", "source-layer": "admin",
      "paint": { "circle-radius": 1.5, "circle-color": "#c00" } },
    { "id": "icons", "type": "symbol", "source": "streets", "source-layer": "admin",
      "layout": { "icon-image": "checks", "icon-allow-overlap": true } },
    { "id": "labels", "type": "symbol", "source": "streets", "source-layer": "admin",
      "layout": {
        "symbol-placement": "line", "symbol-spacing": 120,
        "icon-image": "checks", "text-field": "Text", "text-font": ["Helvetica"],
        "text-size": 11, "icon-allow-overlap": true, "text-allow-overlap": true
      },
      "paint": { "text-color": "black", "text-halo-color": "white", "text-halo-width": 1 }
    }
  ]
}`

SIZE :: mln_style.Size {
	width  = 256,
	height = 256,
}

// The sprite at `ratio`: an 8 logical pixel checkerboard of device pixels,
// which shows whether the renderer samples it at the device's pixels. Free it
// with `delete`.
@(require_results)
sprite_image :: proc(ratio: u32) -> [dynamic]u8 {
	side := 8 * ratio
	data := make([dynamic]u8, 0, int(side * side * 4))
	for y in 0 ..< side {
		for x in 0 ..< side {
			shade: u8 = 0 if (x + y) % 2 == 0 else 255
			append(&data, shade, shade / 2, 255 - shade, 255)
		}
	}
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {side, side},
		data = data,
	}
	defer mln_style.bitmap_image_destroy(&image)
	return mln_engine.encode_png(&image)
}

// Free it with `delete`.
@(require_results)
sprite_json :: proc(ratio: u32) -> [dynamic]u8 {
	side := 8 * ratio
	text := fmt.tprintf(
		`{{"checks": {{"x": 0, "y": 0, "width": %d, "height": %d, "pixelRatio": %d}}}}`,
		side,
		side,
		ratio,
	)
	return slice.clone_to_dynamic(transmute([]u8)text)
}

// Takes ownership of `data`.
@(require_results)
response :: proc(data: [dynamic]u8) -> mln_engine.Response {
	return mln_engine.response_ok(mln_wire.shared_bytes_create(data))
}

// A still map at `pixel_ratio` with the style, answering from the fixtures,
// and the requests it made. Free them with `still_map_destroy` and
// `support.arc_release`.
@(require_results)
ratio_map :: proc(pixel_ratio: f32) -> (map_: Still_Map, requests: ^Requests) {
	options := still_options_default()
	options.pixel_ratio = pixel_ratio
	map_ = still_map_make(options)
	requests = serve(&map_.context_, {
		call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			ratio: u32 = 2 if strings.contains(resource.url, "@2x") else 1
			#partial switch resource.kind {
			case .Tile:
				return file_response("test/fixtures/map/offline/0-0-0.vector.pbf")
			case .Glyphs:
				return file_response("test/fixtures/map/offline/glyph.pbf")
			case .Sprite_JSON:
				return response(sprite_json(ratio))
			case .Sprite_Image:
				return response(sprite_image(ratio))
			}
			return not_found()
		},
	})
	still_map_load_json(&map_, STYLE)
	return map_, requests
}

// The URLs of the sprite's requests, in order. In temp memory.
@(require_results)
sprites :: proc(requests: ^Requests) -> []string {
	urls := make([dynamic]string, context.temp_allocator)
	for request in requests_all(requests) {
		if request.kind == .Sprite_JSON || request.kind == .Sprite_Image {
			append(&urls, request.url)
		}
	}
	return urls[:]
}

// Sets the scale factor of `map_` to `ratio`, at the same size.
set_ratio :: proc(map_: ^Still_Map, ratio: f64) {
	expect_ok(mln_engine.map_resize(&map_.map_, {size = SIZE, scale_factor = ratio}))
}

// The map at `pixel_ratio` from the start. Free the image with
// `mln_style.bitmap_image_destroy`.
@(require_results)
render_made_at :: proc(pixel_ratio: f32) -> mln_style.Premultiplied_Image {
	map_, requests := ratio_map(pixel_ratio)
	defer support.arc_release(requests)
	defer still_map_destroy(&map_)
	return still_map_render(&map_)
}

// Checks that `map_` renders as `expected`.
assert_renders :: proc(map_: ^Still_Map, expected: ^mln_style.Premultiplied_Image, loc := #caller_location) {
	image := still_map_render(map_, loc = loc)
	defer mln_style.bitmap_image_destroy(&image)
	assert_same(&image, expected, loc)
}

// A map whose target changes its scale factor renders as a map made at
// that ratio, keeps its tile, and loads the sprite at the new resolution.
@(test)
backend__pixel_ratio__a_map_whose_pixel_ratio_changes_renders_as_one_made_at_that_ratio :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	made_at_1 := render_made_at(1.0)
	defer mln_style.bitmap_image_destroy(&made_at_1)
	made_at_2 := render_made_at(2.0)
	defer mln_style.bitmap_image_destroy(&made_at_2)

	map_, requests := ratio_map(1.0)
	defer support.arc_release(requests)
	defer still_map_destroy(&map_)
	assert_renders(&map_, &made_at_1)
	testing.expect_value(t, requests_count(requests, .Tile), 1)
	first := sprites(requests)
	testing.expectf(
		t,
		slice.equal(first, []string{"http://sprites/sprite.json", "http://sprites/sprite.png"}),
		"%v",
		first,
	)

	set_ratio(&map_, 2.0)
	assert_renders(&map_, &made_at_2)
	// The map kept its tile, and loaded the sprite at the new resolution.
	testing.expect_value(t, requests_count(requests, .Tile), 1)
	both := sprites(requests)
	testing.expectf(
		t,
		len(both) >= 2 &&
		slice.equal(both[2:], []string{"http://sprites/sprite@2x.json", "http://sprites/sprite@2x.png"}),
		"%v",
		both,
	)

	set_ratio(&map_, 1.0)
	assert_renders(&map_, &made_at_1)
	testing.expect_value(t, requests_count(requests, .Tile), 1)
}

// Memory reduced between a ratio change and its frame keeps the shaders
// that the frame before drew with: the old shaders go after the draws made
// with them, which go with the next frame. A debug build's backend refuses
// to destroy a shader that live bindings or geometry were made for.
@(test)
backend__pixel_ratio__memory_reduced_between_a_ratio_change_and_its_frame_keeps_the_drawn_shaders :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	made_at_2 := render_made_at(2.0)
	defer mln_style.bitmap_image_destroy(&made_at_2)
	map_, requests := ratio_map(1.0)
	defer support.arc_release(requests)
	defer still_map_destroy(&map_)
	image_destroy(still_map_render(&map_))
	set_ratio(&map_, 2.0)
	mln_engine.map_reduce_memory_use(&map_.map_)
	assert_renders(&map_, &made_at_2)
	mln_engine.map_reduce_memory_use(&map_.map_)
}

// A ratio that picks the same sprite as the ratio before renders at the new
// ratio and loads nothing.
@(test)
backend__pixel_ratio__a_ratio_that_picks_the_same_sprite_loads_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_, requests := ratio_map(2.0)
	defer support.arc_release(requests)
	defer still_map_destroy(&map_)
	image_destroy(still_map_render(&map_))
	set_ratio(&map_, 3.0)
	image := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, image.size, {768, 768})
	testing.expect_value(t, requests_count(requests, .Tile), 1)
	testing.expect_value(t, len(sprites(requests)), 2)
	snapshot := mln_engine.map_snapshot(&map_.map_)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	testing.expect_value(t, snapshot.view.extent.scale_factor, 3.0)
}
