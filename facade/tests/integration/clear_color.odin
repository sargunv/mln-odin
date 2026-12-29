#+test
#+private file
package mln_facade_tests_integration

import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"

// Whether `channel` is within 1 of `expected`.
near :: proc(channel: u8, expected: i16) -> bool {
	return abs(i16(channel) - expected) <= 1
}

@(test)
clear_color__clear_color_paints_uncovered_pixels_blends_translucent_backgrounds_and_frames_the_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	options := still_options_default()
	options.size = {256, 256}
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)

	// Default clear color is transparent.
	still_map_load_json(&map_, `{"version": 8, "sources": {}, "layers": []}`)
	testing.expect_value(t, still_map_render_center(&map_), [4]u8{0, 0, 0, 0})

	// Custom clear color clears premultiplied.
	mln_engine.map_set_clear_color(&map_.map_, mln_style.color_rgba(0.2, 0.4, 0.8, 0.5))
	half := still_map_render_center(&map_)
	testing.expectf(t, near(half.r, 26) && near(half.g, 51) && near(half.b, 102) && near(half.a, 128), "%v", half)

	// A translucent background layer blends over a non-transparent clear color instead of replacing it.
	mln_engine.map_set_clear_color(&map_.map_, mln_style.color_rgba(1.0, 0.0, 0.0, 1.0))
	still_map_load_json(
		&map_,
		`{"version": 8, "sources": {}, "layers": [
            {"id": "bg", "type": "background", "paint": {"background-color": "rgb(0, 255, 0)", "background-opacity": 0.5}}
        ]}`,
	)
	blended := still_map_render_center(&map_)
	testing.expectf(
		t,
		near(blended.r, 128) && near(blended.g, 128) && blended.b == 0 && blended.a == 255,
		"%v",
		blended,
	)

	// On a globe with an opaque background layer, off-globe corners show clear_color while the sphere shows white.
	mln_engine.map_set_clear_color(&map_.map_, mln_style.color_rgba(0.0, 0.0, 1.0, 1.0))
	still_map_load_json(
		&map_,
		`{"version": 8, "projection": {"type": "globe"}, "sources": {}, "layers": [
            {"id": "bg", "type": "background", "paint": {"background-color": "rgb(255, 255, 255)"}}
        ]}`,
	)
	image := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, pixel(&image, 0, 0), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, center_pixel(&image), [4]u8{255, 255, 255, 255})
}
