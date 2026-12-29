#+test
#+private file
package mln_facade_tests_integration

// The work a hillshade does across a continuous map's frames.

import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// A DEM tile of 256 pixels a side, in the Terrarium encoding, that rises
// to the east: a strong reference.
@(require_results)
eastward_slope_png :: proc() -> mln_engine.Data {
	dem := mln_style.bitmap_image_make(mln_style.Premultiplied, {256, 256})
	defer mln_style.bitmap_image_destroy(&dem)
	for index in 0 ..< len(dem.data) / 4 {
		copy(dem.data[4 * index:], []u8{128, u8(index % 256), 0, 255})
	}
	return mln_wire.shared_bytes_create(mln_engine.encode_png(&dem))
}

// A hillshade of `eastward_slope_png`'s tiles.
EASTWARD_SLOPE_STYLE :: `{
    "version": 8,
    "zoom": 2,
    "sources": {"dem": {"type": "raster-dem", "encoding": "terrarium", "tiles": ["dem/{z}/{x}/{y}.png"], "maxzoom": 2}},
    "layers": [{"id": "hillshade", "type": "hillshade", "source": "dem", "paint": {"hillshade-exaggeration": 1}}]
}`

// A continuous 64 by 64 map of `EASTWARD_SLOPE_STYLE`. Free it with
// `display_destroy`.
@(require_results)
eastward_slope_map :: proc() -> Display {
	options := still_options_default()
	options.size = {64, 64}
	map_ := display_make(options)
	requests := serve(&map_.context_, serving(eastward_slope_png()))
	defer support.arc_release(requests)
	still_map_load_json(&map_, EASTWARD_SLOPE_STYLE)
	return map_
}

// A hillshade prepares each DEM tile's slopes once: the frames after the
// one that prepared them draw the same image without the prepare draws.
@(test)
hillshade__a_hillshade_prepares_its_slopes_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := eastward_slope_map()
	defer display_destroy(&map_)
	loading := display_settle(&map_)
	defer render_frame_statuses_destroy(loading)
	first := still_map_image(&map_)
	defer mln_style.bitmap_image_destroy(&first)
	// How many draws a new frame draws, and whether its image is `first`.
	draws :: proc(map_: ^Display, first: ^mln_style.Premultiplied_Image) -> (count: i32, rendered, same: bool) {
		result, drawn := display_frame(map_, .Force)
		defer display_frame_destroy(result, drawn)
		status: mln_engine.Render_Frame_Status
		status, rendered = drawn.?
		if rendered {
			count = status.rendering_stats.rendering_stats.num_draw_calls
		}
		image := still_map_image(map_)
		defer mln_style.bitmap_image_destroy(&image)
		return count, rendered, mln_style.bitmap_image_equal(&image, first)
	}
	second, second_rendered, second_same := draws(&map_, &first)
	if !testing.expect(t, second_rendered, "a frame") do return
	testing.expect(t, second_same, "a second frame draws otherwise")
	third, third_rendered, third_same := draws(&map_, &first)
	if !testing.expect(t, third_rendered, "a frame") do return
	testing.expect(t, third_same, "a third frame draws otherwise")
	prepared: i32
	for status, i in loading {
		count := status.rendering_stats.rendering_stats.num_draw_calls
		prepared = count if i == 0 else max(prepared, count)
	}
	testing.expectf(t, second < prepared, "%d draws, then %d", prepared, second)
	testing.expect_value(t, third, second)
}
