#+test
#+private file
// Tests of the style images of `org.maplibre.mlnrs.plugin.location-puck` on a
// map: images that load late or are replaced, frame updates of dynamic images,
// and hits of a puck aligned to the viewport and to the map.
package mln_plugins_location_puck_tests_images

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_location_puck "mln:plugins/location_puck"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import render_test "mln:tools/render_test"

SIDE :: u32(128)

// The text of the error with which the Metal backend's device fails on a
// machine that has none.
NO_METAL_DEVICE :: "No Metal device"

// Whether this machine has a Metal device: the tests render nothing without
// one, and only that skips them. A device that fails otherwise, or a
// `render_test.harness_device` that fails (as when `MLN_RENDER_BACKEND` doesn't
// name Metal), fails the test in `make_map_`.
has_metal_device :: proc() -> bool {
	device, err := mln_engine.target_device_with_backend(.Metal, mln_engine.DEVICE_OPTIONS_DEFAULT)
	if err != nil {
		return err.message != NO_METAL_DEVICE
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// Whether `err` is nil. Fails the test with `what` and the error's text
// otherwise.
expect_ok :: proc(t: ^testing.T, err: mln_style.Error, what: string, loc := #caller_location) -> bool {
	if err == nil {
		return true
	}
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	return testing.expectf(t, false, "%s: %s", what, strings.to_string(b), loc = loc)
}

// `ok` is false once a step failed, which fails the test. Free the map with
// `mln_engine.map_destroy`.
make_map_ :: proc(t: ^testing.T, style: string, loc := #caller_location) -> (map_: mln_engine.Map, ok: bool) {
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	if err := mln_builtins.register_builtins(&builder); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.register_error_format(&b, err)
		testing.expectf(t, false, "register_builtins: %s", strings.to_string(b), loc = loc)
		return
	}
	plugin_err := mln_engine.registry_builder_add_layer_plugin(
		&builder,
		mln_location_puck.Location_Puck_Plugin{},
		&mln_location_puck.location_puck_plugin_type,
	)
	if plugin_err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_plugin.error_format(&b, plugin_err)
		testing.expectf(t, false, "add_layer_plugin: %s", strings.to_string(b), loc = loc)
		return
	}
	registry := mln_engine.registry_builder_build(builder)
	builder = {}

	context_options: mln_engine.Context_Options
	ctx, ctx_err := mln_engine.context_with_registry(&context_options, registry)
	expect_ok(t, ctx_err, "context_with_registry", loc) or_return
	defer mln_engine.context_destroy(&ctx)
	size := mln_style.Size{SIDE, SIDE}
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.map_mode = .Continuous
	options.size = size
	options.scale_factor = 1.0
	made, made_err := mln_engine.context_create_map(&ctx, options)
	expect_ok(t, made_err, "context_create_map", loc) or_return
	// Zeroed once the caller has the map.
	defer mln_engine.map_destroy(&made)
	device, device_err := render_test.harness_device()
	expect_ok(t, device_err, "harness_device", loc) or_return
	target_err := mln_engine.map_set_target(&made, mln_engine.Map_Target_Offscreen{size = size, device = device})
	expect_ok(t, target_err, "map_set_target", loc) or_return
	if err := mln_engine.map_set_style_json(&made, style); err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_style.style_load_error_format(&b, err)
		testing.expectf(t, false, "map_set_style_json: %s", strings.to_string(b), loc = loc)
		return
	}
	map_, ok = made, true
	made = {}
	return
}

// `ok` is false once a step failed, which fails the test. Free the image with
// `mln_style.bitmap_image_destroy`.
render_pixels :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	loc := #caller_location,
) -> (
	image: mln_style.Premultiplied_Image,
	ok: bool,
) {
	expect_ok(t, mln_engine.map_request_repaint(map_), "map_request_repaint", loc) or_return
	frame, frame_err := mln_engine.map_render(map_, .Force)
	expect_ok(t, frame_err, "map_render", loc) or_return
	defer mln_engine.frame_result_destroy(&frame)
	testing.expect_value(t, frame.disposition, mln_engine.Frame_Disposition.Rendered, loc) or_return
	pixels, pixels_err := mln_engine.map_read_pixels(map_)
	expect_ok(t, pixels_err, "map_read_pixels", loc) or_return
	return pixels, true
}

// The caller owns the image.
solid_bitmap :: proc(size: mln_style.Size, rgba: [4]u8) -> mln_style.Premultiplied_Image {
	rgba := rgba
	data := make([dynamic]u8, 0, int(size.width * size.height * 4))
	for _ in 0 ..< size.width * size.height {
		append(&data, ..rgba[:])
	}
	return mln_style.Bitmap_Image(mln_style.Premultiplied){size = size, data = data}
}

// An image with the pixel ratio 1 and no stretches, content or text fit; `ok`
// is false when it can't be made, which fails the test. Takes ownership of
// `source`; the caller owns the image.
style_image :: proc(
	t: ^testing.T,
	id: string,
	source: mln_style.Style_Image_Source,
	loc := #caller_location,
) -> (
	image: mln_style.Style_Image,
	ok: bool,
) {
	made, err := mln_style.style_image_make(
		strings.clone(id),
		source,
		1.0,
		false,
		make(mln_style.Image_Stretches),
		make(mln_style.Image_Stretches),
		nil,
		nil,
		nil,
	)
	expect_ok(t, err, "style_image_make", loc) or_return
	return made, true
}

// The caller owns the image; `ok` as `style_image`'s.
solid_image :: proc(
	t: ^testing.T,
	id: string,
	size: mln_style.Size,
	rgba: [4]u8,
	loc := #caller_location,
) -> (
	image: mln_style.Style_Image,
	ok: bool,
) {
	return style_image(t, id, solid_bitmap(size, rgba), loc)
}

// Gives the style an image of one color. Whether it succeeded; the test has
// failed otherwise.
set_solid_image :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	id: string,
	size: mln_style.Size,
	rgba: [4]u8,
	loc := #caller_location,
) -> bool {
	image := solid_image(t, id, size, rgba, loc) or_return
	return expect_ok(t, mln_engine.map_set_style_image(map_, image), "map_set_style_image", loc)
}

pixel_at :: proc(img: ^mln_style.Premultiplied_Image, x, y: u32) -> [4]u8 {
	idx := int((y * img.size.width + x) * 4)
	return {img.data[idx], img.data[idx + 1], img.data[idx + 2], img.data[idx + 3]}
}

// `ok` is false for a query that failed, which fails the test.
hits_puck :: proc(t: ^testing.T, map_: ^mln_engine.Map, x, y: f64, loc := #caller_location) -> (hits: bool, ok: bool) {
	geometry := mln_engine.Rendered_Query_Geometry(mln_engine.Screen_Coordinate{x, y})
	options: mln_engine.Rendered_Query_Options
	features, err := mln_engine.map_query_rendered_features(map_, &geometry, &options)
	expect_ok(t, err, "map_query_rendered_features", loc) or_return
	for &feature in features {
		hits ||= feature.layer == "puck"
		mln_engine.tile_feature_destroy(&feature)
	}
	delete(features)
	return hits, true
}

// Whether a query at `x`, `y` finds the puck or not, as `expected`; the test
// has failed with `message` otherwise.
expect_hits_puck :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	x, y: f64,
	expected: bool,
	message := "",
	loc := #caller_location,
) -> bool {
	hits := hits_puck(t, map_, x, y, loc) or_return
	return testing.expectf(t, hits == expected, "hits_puck(%v, %v) is %v; %s", x, y, hits, message, loc = loc)
}

@(test)
late_added_and_replaced_style_image_updates_render_and_hit_testing :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	style := `{
        "version": 8,
        "center": [0, 0],
        "zoom": 14,
        "sources": {},
        "layers": [
            {"id": "bg", "type": "background", "paint": {"background-color": "#000000"}},
            {
                "id": "puck",
                "type": "org.maplibre.mlnrs.plugin.location-puck",
                "paint": {
                    "puck-position": [0, 0],
                    "puck-image": "avatar"
                }
            }
        ]
    }`
	map_, made := make_map_(t, style)
	defer mln_engine.map_destroy(&map_)
	if !made do return

	// Missing image draws nothing and does not hit-test.
	missing, missing_ok := render_pixels(t, &map_)
	defer mln_style.bitmap_image_destroy(&missing)
	if !missing_ok do return
	if !testing.expect_value(t, pixel_at(&missing, SIDE / 2, SIDE / 2), [4]u8{0, 0, 0, 255}) do return
	if !expect_hits_puck(t, &map_, f64(SIDE) / 2.0, f64(SIDE) / 2.0, false) do return

	// Adding the image renders it and enables hit-testing.
	if !set_solid_image(t, &map_, "avatar", {24, 24}, {255, 0, 0, 255}) do return
	red, red_ok := render_pixels(t, &map_)
	defer mln_style.bitmap_image_destroy(&red)
	if !red_ok do return
	center := pixel_at(&red, SIDE / 2, SIDE / 2)
	if !testing.expectf(
		t,
		center[0] > 200 && center[1] < 20 && center[2] < 20,
		"expected red puck pixel, got %v",
		center,
	) {
		return
	}
	if !expect_hits_puck(t, &map_, f64(SIDE) / 2.0, f64(SIDE) / 2.0, true) do return
	if !expect_hits_puck(t, &map_, f64(SIDE) / 2.0 + 20.0, f64(SIDE) / 2.0, false) do return

	// Replacing the image updates the rendered texture.
	if !set_solid_image(t, &map_, "avatar", {24, 24}, {0, 255, 0, 255}) do return
	green, green_ok := render_pixels(t, &map_)
	defer mln_style.bitmap_image_destroy(&green)
	if !green_ok do return
	center = pixel_at(&green, SIDE / 2, SIDE / 2)
	testing.expectf(
		t,
		center[1] > 200 && center[0] < 20 && center[2] < 20,
		"expected green puck pixel, got %v",
		center,
	)
}

@(test)
dynamic_style_image_frame_updates_render_without_style_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	style := `{
        "version": 8,
        "center": [0, 0],
        "zoom": 14,
        "sources": {},
        "layers": [
            {"id": "bg", "type": "background", "paint": {"background-color": "#000000"}},
            {
                "id": "puck",
                "type": "org.maplibre.mlnrs.plugin.location-puck",
                "paint": {
                    "puck-position": [0, 0],
                    "puck-image": "live-puck"
                }
            }
        ]
    }`
	map_, made := make_map_(t, style)
	defer mln_engine.map_destroy(&map_)
	if !made do return
	img_size := mln_style.Size{24, 24}
	dynamic_, dynamic_ok := style_image(t, "live-puck", img_size)
	if !dynamic_ok do return
	if !expect_ok(t, mln_engine.map_set_style_image(&map_, dynamic_), "map_set_style_image") do return

	update_err := mln_engine.map_update_style_image(&map_, "live-puck", solid_bitmap(img_size, {0, 0, 255, 255}))
	if !expect_ok(t, update_err, "map_update_style_image") do return
	blue, blue_ok := render_pixels(t, &map_)
	defer mln_style.bitmap_image_destroy(&blue)
	if !blue_ok do return
	px := pixel_at(&blue, SIDE / 2, SIDE / 2)
	if !testing.expectf(t, px[2] > 200 && px[0] < 20 && px[1] < 20, "expected blue dynamic frame, got %v", px) {
		return
	}

	update_err = mln_engine.map_update_style_image(&map_, "live-puck", solid_bitmap(img_size, {255, 255, 0, 255}))
	if !expect_ok(t, update_err, "map_update_style_image") do return
	yellow, yellow_ok := render_pixels(t, &map_)
	defer mln_style.bitmap_image_destroy(&yellow)
	if !yellow_ok do return
	px = pixel_at(&yellow, SIDE / 2, SIDE / 2)
	testing.expectf(t, px[0] > 200 && px[1] > 200 && px[2] < 20, "expected yellow dynamic frame, got %v", px)
}

@(test)
pitch_alignment_controls_billboard_vs_foreshortened_hit_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	// The text is in temp memory.
	make_style :: proc(alignment: string) -> string {
		return fmt.tprintf(
			`{{
                "version": 8,
                "center": [0, 0],
                "zoom": 14,
                "pitch": 60,
                "sources": {{}},
                "layers": [
                    {{"id": "bg", "type": "background", "paint": {{"background-color": "#000000"}}}},
                    {{
                        "id": "puck",
                        "type": "org.maplibre.mlnrs.plugin.location-puck",
                        "paint": {{
                            "puck-position": [0, 0],
                            "puck-image": "tall",
                            "puck-image-pitch-alignment": "%s"
                        }}
                    }}
                ]
            }}`,
			alignment,
		)
	}
	cx := f64(SIDE) / 2.0
	cy := f64(SIDE) / 2.0

	// 20x40 logical sprite: upright half-height is 20px; at 60 deg pitch, map-aligned
	// half-height foreshortens to ~10px.
	viewport_map, viewport_made := make_map_(t, make_style("viewport"))
	defer mln_engine.map_destroy(&viewport_map)
	if !viewport_made do return
	if !set_solid_image(t, &viewport_map, "tall", {20, 40}, {255, 255, 255, 255}) do return
	viewport_img, viewport_ok := render_pixels(t, &viewport_map)
	mln_style.bitmap_image_destroy(&viewport_img)
	if !viewport_ok do return
	if !expect_hits_puck(t, &viewport_map, cx, cy - 16.0, true, "billboarded puck must hit 16px above center") {
		return
	}
	if !expect_hits_puck(
		t,
		&viewport_map,
		cx,
		cy - 24.0,
		false,
		"billboarded puck must miss outside 20px half-height",
	) {
		return
	}

	ground_map, ground_made := make_map_(t, make_style("map"))
	defer mln_engine.map_destroy(&ground_map)
	if !ground_made do return
	if !set_solid_image(t, &ground_map, "tall", {20, 40}, {255, 255, 255, 255}) do return
	ground_img, ground_ok := render_pixels(t, &ground_map)
	mln_style.bitmap_image_destroy(&ground_img)
	if !ground_ok do return
	if !expect_hits_puck(t, &ground_map, cx, cy, true, "map-aligned puck must hit at center") do return
	expect_hits_puck(
		t,
		&ground_map,
		cx,
		cy - 16.0,
		false,
		"foreshortened map-aligned puck must miss 16px above center",
	)
}

@(test)
globe_map_aligned_image_hit_testing_matches_rendered_northern_edge :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	style := `{
        "version": 8,
        "center": [0, 60],
        "zoom": 1,
        "projection": {"type": "globe"},
        "sources": {},
        "layers": [
            {"id": "bg", "type": "background", "paint": {"background-color": "#000000"}},
            {
                "id": "puck",
                "type": "org.maplibre.mlnrs.plugin.location-puck",
                "paint": {
                    "puck-position": [0, 60],
                    "puck-image": "big",
                    "puck-image-pitch-alignment": "map"
                }
            }
        ]
    }`
	map_, made := make_map_(t, style)
	defer mln_engine.map_destroy(&map_)
	if !made do return
	if !set_solid_image(t, &map_, "big", {128, 128}, {255, 0, 0, 255}) do return
	img, img_ok := render_pixels(t, &map_)
	defer mln_style.bitmap_image_destroy(&img)
	if !img_ok do return
	cx := SIDE / 2

	// Find the northernmost rendered pixel of the map-aligned image along the center column.
	top_y: Maybe(u32)
	for y in 0 ..< SIDE / 2 {
		if pixel_at(&img, cx, y)[0] > 200 {
			top_y = y
			break
		}
	}
	top, has_top := top_y.?
	if !testing.expect(t, has_top, "map-aligned globe image should render above center") do return
	// Query slightly inside the rendered northern edge; a Mercator outline falls ~18px short.
	if !expect_hits_puck(
		t,
		&map_,
		f64(cx),
		f64(top + 2),
		true,
		fmt.tprintf("hit-testing must match rendered northern edge at y=%d", top),
	) {
		return
	}
	if !expect_hits_puck(
		t,
		&map_,
		f64(cx),
		f64(intrinsics.saturating_sub(top, 4)),
		false,
		fmt.tprintf("hit-testing must miss outside rendered northern edge at y=%d", top),
	) {
		return
	}

	// Near the globe limb, the eastern edge is occluded behind the horizon;
	// the visible anchor must still hit instead of being cut off by a chord.
	limb_style := `{
        "version": 8,
        "center": [0, 0],
        "zoom": 0,
        "projection": {"type": "globe"},
        "sources": {},
        "layers": [
            {"id": "bg", "type": "background", "paint": {"background-color": "#000000"}},
            {
                "id": "puck",
                "type": "org.maplibre.mlnrs.plugin.location-puck",
                "paint": {
                    "puck-position": [65, 0],
                    "puck-image": "big",
                    "puck-image-pitch-alignment": "map"
                }
            }
        ]
    }`
	limb_map, limb_made := make_map_(t, limb_style)
	defer mln_engine.map_destroy(&limb_map)
	if !limb_made do return
	if !set_solid_image(t, &limb_map, "big", {128, 128}, {255, 0, 0, 255}) do return
	limb_img, limb_img_ok := render_pixels(t, &limb_map)
	defer mln_style.bitmap_image_destroy(&limb_img)
	if !limb_img_ok do return
	cy := SIDE / 2
	right_x: Maybe(u32)
	for x := SIDE - 1; x >= SIDE / 2; x -= 1 {
		if pixel_at(&limb_img, x, cy)[0] > 200 {
			right_x = x
			break
		}
	}
	right, has_right := right_x.?
	if !testing.expect(t, has_right, "limb map-aligned globe image should render east of center") do return
	expect_hits_puck(
		t,
		&limb_map,
		f64(intrinsics.saturating_sub(right, 2)),
		f64(cy),
		true,
		fmt.tprintf("hit-testing must cover visible limb pixels near x=%d", right),
	)
}

// The tests above read pixels of images that look alike along both axes, so
// they pass too with a `pixel_at` that swaps them.
@(test)
port__images__pixel_at_reads_the_column_x_of_the_row_y :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := make([dynamic]u8, 0, 3 * 2 * 4)
	for value in 0 ..< u8(3 * 2 * 4) {
		append(&data, value)
	}
	image := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {3, 2},
		data = data,
	}
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, pixel_at(&image, 0, 0), [4]u8{0, 1, 2, 3})
	testing.expect_value(t, pixel_at(&image, 1, 0), [4]u8{4, 5, 6, 7})
	testing.expect_value(t, pixel_at(&image, 0, 1), [4]u8{12, 13, 14, 15})
	testing.expect_value(t, pixel_at(&image, 2, 1), [4]u8{20, 21, 22, 23})
}

// The maps of the tests above have no other layer that a query finds, so they
// pass too with a `hits_puck` that takes any feature, or only the first or
// last.
@(test)
port__images__hits_puck_finds_the_puck_among_other_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The maps render on this thread, whose engine caches own memory.
	defer support.run_thread_destructors()
	if !testkit.require_metal(t, has_metal_device()) do return
	style := `{
        "version": 8,
        "center": [0, 0],
        "zoom": 14,
        "sources": {},
        "layers": [
            {
                "id": "under",
                "type": "org.maplibre.mlnrs.plugin.location-puck",
                "paint": {"puck-position": [0, 0], "puck-image": "wide"}
            },
            {
                "id": "puck",
                "type": "org.maplibre.mlnrs.plugin.location-puck",
                "paint": {"puck-position": [0, 0], "puck-image": "avatar"}
            },
            {
                "id": "over",
                "type": "org.maplibre.mlnrs.plugin.location-puck",
                "paint": {"puck-position": [0, 0], "puck-image": "wide"}
            }
        ]
    }`
	map_, made := make_map_(t, style)
	defer mln_engine.map_destroy(&map_)
	if !made do return
	if !set_solid_image(t, &map_, "avatar", {24, 24}, {255, 0, 0, 255}) do return
	if !set_solid_image(t, &map_, "wide", {64, 64}, {0, 255, 0, 255}) do return
	image, image_ok := render_pixels(t, &map_)
	mln_style.bitmap_image_destroy(&image)
	if !image_ok do return

	// "over", "puck" and "under" are at the center; the other two alone are
	// 20 pixels east of it.
	geometry := mln_engine.Rendered_Query_Geometry(
		mln_engine.Screen_Coordinate{f64(SIDE) / 2.0 + 20.0, f64(SIDE) / 2.0},
	)
	options: mln_engine.Rendered_Query_Options
	features, err := mln_engine.map_query_rendered_features(&map_, &geometry, &options)
	if !expect_ok(t, err, "map_query_rendered_features") do return
	testing.expect_value(t, len(features), 2)
	support.destroy_list(&features, mln_engine.tile_feature_destroy)
	if !expect_hits_puck(t, &map_, f64(SIDE) / 2.0, f64(SIDE) / 2.0, true) do return
	expect_hits_puck(t, &map_, f64(SIDE) / 2.0 + 20.0, f64(SIDE) / 2.0, false)
}
