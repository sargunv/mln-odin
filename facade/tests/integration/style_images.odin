#+test
#+private file
package mln_facade_tests_integration

// The style's images as icons and a background's pattern: added, replaced and
// removed before and after the tiles that use them laid out, whether the map
// lays out its GeoJSON tiles as it renders or in the background.

import "core:fmt"
import "core:sync"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

RED :: [4]u8{255, 0, 0, 255}
GREEN :: [4]u8{0, 255, 0, 255}
BLUE :: [4]u8{0, 0, 255, 255}

// Takes ownership of `image`.
add_image :: proc(map_: ^Still_Map, image: mln_style.Style_Image) {
	expect_ok(mln_engine.map_set_style_image(&map_.map_, image))
}

@(require_results)
same_color :: proc(actual: [4]u8, expected: [4]u8) -> bool {
	for channel in 0 ..< 4 {
		if abs(int(actual[channel]) - int(expected[channel])) > 2 {
			return false
		}
	}
	return true
}

// How many tiles the map started to parse after the first `from` of its
// events.
@(require_results)
parses_since :: proc(map_: ^Still_Map, from: int) -> (count: int) {
	for event in map_.events[from:] {
		if action, ok := event.(mln_engine.Map_Event_Tile_Action); ok && action.op == .Start_Parse {
			count += 1
		}
	}
	return count
}

// How many glyph requests a map made.
Glyph_Requests :: struct {
	using arc: support.Arc,
	count:     u32, // atomic
}

// A 512 by 512 still map with a white background, whose glyphs come from
// test/fixtures/resources/glyphs.pbf, and the count of its glyph requests. Free
// the map with `still_map_destroy` and release the count with
// `support.arc_release`.
@(require_results)
geojson_symbol_map :: proc() -> (map_: Still_Map, glyph_requests: ^Glyph_Requests) {
	options := still_options_default()
	options.size = {512, 512}
	map_ = still_map_make(options)
	glyph_requests = support.arc_create(Glyph_Requests{})
	answer := support.closure_create(
		support.arc_clone(glyph_requests),
		proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			if resource.kind == .Glyphs {
				sync.atomic_add_explicit(&(^^Glyph_Requests)(env)^.count, 1, .Seq_Cst)
				return file_response("test/fixtures/resources/glyphs.pbf")
			}
			return not_found()
		},
		proc(env: ^^Glyph_Requests) {
			support.arc_release(env^)
		},
	)
	requests := serve(&map_.context_, answer)
	defer support.arc_release(requests)
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "glyphs": "https://example.com/{fontstack}/{range}.pbf",
        "sources": {},
        "layers": [{"id": "background", "type": "background", "paint": {"background-color": "white"}}]
    }`,
	)
	return map_, glyph_requests
}

// How a GeoJSON source of a symbol builds its tiles, and whether the
// symbol has a label.
Symbol_Case :: struct {
	synchronous: bool,
	with_text:   bool,
}

SYMBOL_CASES :: [4]Symbol_Case {
	{synchronous = false, with_text = false},
	{synchronous = false, with_text = true},
	{synchronous = true, with_text = false},
	{synchronous = true, with_text = true},
}

// Adds a GeoJSON source with a point at `longitude` on the equator, and a
// symbol layer that draws the "marker" icon above it and, with text, a
// label below it.
add_geojson_symbol :: proc(map_: ^Still_Map, index: int, longitude: f64, case_: Symbol_Case) {
	source_id := fmt.tprintf("point-%d", index)
	source := fmt.tprintf(
		`{{"type": "geojson", "data": {{"type": "Point", "coordinates": [%s, 0]}}}}`,
		number(longitude),
	)
	expect_ok(mln_engine.map_add_style_source_json(&map_.map_, source_id, source))
	{
		edit, err := mln_engine.map_edit_loaded_style(&map_.map_)
		expect_ok(err)
		synchronous := mln_style.geo_json_source_type_set_synchronous(
			source_id,
			case_.synchronous,
			edit.style.allocator,
		)
		expect_ok(mln_style.style_apply(edit.style, synchronous))
	}
	text := "New place" if case_.with_text else ""
	layer := fmt.tprintf(
		`{{
            "id": "symbol-%d", "type": "symbol", "source": "%s",
            "layout": {{
                "icon-image": "marker", "icon-anchor": "bottom",
                "icon-allow-overlap": true, "icon-ignore-placement": true,
                "text-field": "%s", "text-font": ["Open Sans Regular"], "text-anchor": "top",
                "text-allow-overlap": true, "text-ignore-placement": true
            }}
        }}`,
		index,
		source_id,
		text,
	)
	expect_ok(mln_engine.map_add_style_layer_json(&map_.map_, layer, nil))
}

// GeoJSON symbols keep their icons, and their labels, across zooms that
// lay their tiles out again, which load their glyphs once.
@(test)
style_images__geojson_symbols_keep_their_icons_and_text_across_zooms :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	for case_ in SYMBOL_CASES {
		map_, glyph_requests := geojson_symbol_map()
		defer support.arc_release(glyph_requests)
		defer still_map_destroy(&map_)
		add_image(&map_, plain_style_image("marker", {40, 48}, RED))
		for i in 0 ..< 3 {
			add_geojson_symbol(&map_, i, (f64(i) - 1.0) * 0.01, case_)
		}

		for zoom in ([5]f64{14.0, 13.5, 13.0, 12.5, 14.0}) {
			still_map_jump(&map_, {center = ll(0.0, 0.0), zoom = zoom})
			image := still_map_render(&map_)
			defer mln_style.bitmap_image_destroy(&image)
			red_pixels := 0
			black_pixels := 0
			for i := 0; i + 4 <= len(image.data); i += 4 {
				r, g, b := image.data[i], image.data[i + 1], image.data[i + 2]
				red_pixels += int(r > 200 && g < 50 && b < 50)
				black_pixels += int(r < 100 && g < 100 && b < 100)
			}
			testing.expectf(t, red_pixels >= 5000, "%v at zoom %v: %d red pixels", case_, zoom, red_pixels)
			if case_.with_text {
				testing.expectf(t, black_pixels > 100, "%v at zoom %v: %d black pixels", case_, zoom, black_pixels)
				count := sync.atomic_load_explicit(&glyph_requests.count, .Seq_Cst)
				testing.expectf(t, count == 1, "%v at zoom %v: %d", case_, zoom, count)
			}
		}
	}
}

// An image that a symbol's tile laid out without shows once the style has
// it, though neither the camera nor the layers change.
@(test)
style_images__a_style_image_added_after_layout_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	for case_ in SYMBOL_CASES {
		map_, glyph_requests := geojson_symbol_map()
		defer support.arc_release(glyph_requests)
		defer still_map_destroy(&map_)
		add_geojson_symbol(&map_, 0, 0.0, case_)

		icon_size := mln_style.Size{32, 32}
		before := still_map_render(&map_)
		defer mln_style.bitmap_image_destroy(&before)
		x := before.size.width / 2
		y := before.size.height / 2 - icon_size.height / 2
		without := pixel(&before, x, y)
		testing.expectf(t, without.rgb == [3]u8{255, 255, 255}, "%v: %v", case_, without)

		add_image(&map_, plain_style_image("marker", icon_size, RED))
		after := still_map_render(&map_)
		defer mln_style.bitmap_image_destroy(&after)
		with := pixel(&after, x, y)
		testing.expectf(t, with == RED, "%v: %v", case_, with)
	}
}

// An image that no layer uses lays out no tile again, neither of those in
// view nor of those in the cache.
@(test)
style_images__an_unrelated_image_keeps_the_tiles_layout_and_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	options := still_options_default()
	options.size = {128, 128}
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	tile_options := mln_engine.Tile_Options {
		prefetch_zoom_delta = 0,
	}
	mln_engine.map_set_tile_options(&map_.map_, &tile_options)
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "sources": {"point": {"type": "geojson", "data": {"type": "Point", "coordinates": [-90, 40]}}},
        "layers": [{"id": "symbol", "type": "symbol", "source": "point", "layout": {"icon-image": "marker"}}]
    }`,
	)
	still_map_jump(&map_, {center = ll(40.0, -90.0), zoom = 3.0})
	from := len(map_.events)
	image_destroy(still_map_render(&map_))
	testing.expect(t, parses_since(&map_, from) > 0)

	// Move the first tiles into the cache, and finish laying out others.
	still_map_jump(&map_, {center = ll(40.0, 0.0), zoom = 3.0})
	image_destroy(still_map_render(&map_))
	from = len(map_.events)
	add_image(&map_, plain_style_image("unrelated", {16, 16}, RED))
	image_destroy(still_map_render(&map_))
	testing.expect_value(t, parses_since(&map_, from), 0)

	still_map_jump(&map_, {center = ll(40.0, -90.0), zoom = 3.0})
	image_destroy(still_map_render(&map_))
	testing.expect_value(t, parses_since(&map_, from), 0)
}

// The center pixel of a new still image of the 128 by 128 map.
@(require_results)
rendered_pixel :: proc(map_: ^Still_Map) -> [4]u8 {
	image := still_map_render(map_)
	defer mln_style.bitmap_image_destroy(&image)
	return pixel(&image, 64, 64)
}

// An image added after layout, which a `coalesce` skipped as missing, draws
// in place of the fallback.
@(test)
style_images__a_coalesced_image_added_after_layout_replaces_the_fallback :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	options := still_options_default()
	options.size = {128, 128}
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "sources": {"point": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}},
        "layers": [
            {"id": "background", "type": "background", "paint": {"background-color": "white"}},
            {"id": "symbol", "type": "symbol", "source": "point", "layout": {
                "icon-image": ["coalesce", ["image", "late"], ["image", "fallback"]],
                "icon-allow-overlap": true, "icon-ignore-placement": true
            }}
        ]
    }`,
	)
	add_image(&map_, plain_style_image("fallback", {32, 32}, BLUE))
	testing.expect_value(t, rendered_pixel(&map_), BLUE)

	add_image(&map_, plain_style_image("late", {32, 32}, RED))
	testing.expect_value(t, rendered_pixel(&map_), RED)
}

ICON_STYLE :: `{
  "version": 8,
  "sources": {"point": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}},
  "layers": [
    {"id": "background", "type": "background", "paint": {"background-color": "white"}},
    {"id": "icon", "type": "symbol", "source": "point",
     "layout": {"icon-image": "icon", "icon-size": 4, "icon-allow-overlap": true, "icon-ignore-placement": true}}
  ]
}`

// A change to an image, while its tile is still laid out for an earlier
// change, shows the image's last pixels: a replacement at a new size
// replaced again, whose old layout has no room for the new pixels, and a
// removal followed by an add, whose old layout still holds the texture of
// the removed image when the new layout reserves its own.
@(test)
style_images__an_image_changed_again_before_its_relayout_shows_its_last_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	Look :: struct {
		size:  mln_style.Size,
		color: [4]u8,
	}
	// The first change, a replacement or else a removal, and the last.
	Case :: struct {
		first: Maybe(Look),
		last:  Look,
	}
	cases := [2]Case{{Look{{20, 20}, BLUE}, {{20, 20}, GREEN}}, {nil, {{10, 10}, BLUE}}}
	for case_ in cases {
		options := still_options_default()
		options.mode = .Continuous
		map_ := still_map_make(options)
		defer still_map_destroy(&map_)
		still_map_load_json(&map_, ICON_STYLE)
		add_image(&map_, plain_style_image("icon", {10, 10}, RED))
		frame_result_destroy(still_map_settle(&map_))

		if first, ok := case_.first.?; ok {
			add_image(&map_, plain_style_image("icon", first.size, first.color))
		} else {
			expect_ok(mln_engine.map_remove_style_image(&map_.map_, "icon"))
		}
		frame_result_destroy(still_map_frame(&map_))
		add_image(&map_, plain_style_image("icon", case_.last.size, case_.last.color))
		frame_result_destroy(still_map_frame(&map_))

		frame_result_destroy(still_map_settle_forced(&map_))
		shown := still_map_image_center(&map_)
		testing.expectf(t, same_color(shown, case_.last.color), "%v: %v", case_.first, shown)
	}
}

// A background draws its pattern while `background-pattern` names an image,
// shows the image's new pixels once the style replaces it at the same size,
// and draws its color again once the property is unset.
@(test)
style_images__a_background_pattern_follows_its_property_and_its_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	// The underlay keeps the tested background out of the clear color.
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "sources": {},
        "layers": [
            {"id": "underlay", "type": "background", "paint": {"background-color": "white"}},
            {"id": "background", "type": "background", "paint": {"background-color": "red"}}
        ]
    }`,
	)
	add_image(&map_, plain_style_image("pattern", {8, 8}, BLUE))

	testing.expect_value(t, still_map_render_center(&map_), RED)
	expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, "background", "background-pattern", `"pattern"`))
	testing.expect_value(t, still_map_render_center(&map_), BLUE)
	add_image(&map_, plain_style_image("pattern", {8, 8}, GREEN))
	testing.expect_value(t, still_map_render_center(&map_), GREEN)
	expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, "background", "background-pattern", "null"))
	testing.expect_value(t, still_map_render_center(&map_), RED)
}

// The tests above pass as well with a check that always holds.
@(test)
port__style_images__colors_are_the_same_within_two_a_channel :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, same_color({2, 253, 0, 255}, {0, 255, 0, 255}))
	testing.expect(t, !same_color({3, 255, 0, 255}, {0, 255, 0, 255}))
	testing.expect(t, !same_color({0, 255, 0, 252}, {0, 255, 0, 255}))
}
