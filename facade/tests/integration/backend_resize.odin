#+test
#+private file
package mln_facade_tests_integration

// A map whose size changes renders as a map made at the new size.

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"

// A heatmap over a grid of points that reaches every edge of the map: a
// heatmap drawn at the wrong size shows as a cropped or shifted grid. In temp
// memory.
@(require_results)
heatmap_style :: proc() -> string {
	features := make([dynamic]string, context.temp_allocator)
	for x in -8 ..= 8 {
		for y in -4 ..= 4 {
			append(
				&features,
				fmt.tprintf(
					`{{ "type": "Feature", "properties": {{}}, "geometry": {{ "type": "Point", "coordinates": [%d, %d] }} }}`,
					x * 20,
					y * 15,
				),
			)
		}
	}
	return strings.concatenate(
		{
			`{
  "version": 8,
  "center": [0, 0],
  "zoom": 0,
  "sources": {
    "points": { "type": "geojson", "data": { "type": "FeatureCollection", "features": [`,
			strings.join(features[:], ",", context.temp_allocator),
			`] } }
  },
  "layers": [
    { "id": "background", "type": "background", "paint": { "background-color": "white" } },
    { "id": "heatmap", "type": "heatmap", "source": "points",
      "paint": { "heatmap-radius": 12, "heatmap-intensity": 2 } }
  ]
}`,
		},
		context.temp_allocator,
	)
}

// A still map of the heatmap, made at `size`. Free it with `still_map_destroy`.
@(require_results)
heatmap_map :: proc(size: mln_style.Size) -> Still_Map {
	options := still_options_default()
	options.size = size
	map_ := still_map_make(options)
	still_map_load_json(&map_, heatmap_style())
	return map_
}

// What a new heatmap map of `size` renders. Free it with
// `mln_style.bitmap_image_destroy`.
@(require_results)
render_at :: proc(size: mln_style.Size) -> mln_style.Premultiplied_Image {
	map_ := heatmap_map(size)
	defer still_map_destroy(&map_)
	return still_map_render(&map_)
}

// A heatmap whose target resizes to each size in turn, and back to the
// first, renders as a map made at that size does.
@(test)
backend__resize__a_heatmap_whose_map_is_resized_renders_as_one_made_at_that_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	sizes := [3]mln_style.Size{{256, 256}, {512, 384}, {160, 200}}
	made_at: [3]mln_style.Premultiplied_Image
	defer for &image in made_at {
		mln_style.bitmap_image_destroy(&image)
	}
	for size, i in sizes {
		made_at[i] = render_at(size)
	}

	map_ := heatmap_map(sizes[0])
	defer still_map_destroy(&map_)
	for i in ([4]int{0, 1, 2, 0}) {
		expect_ok(mln_engine.map_resize(&map_.map_, {size = sizes[i], scale_factor = 1.0}))
		image := still_map_render(&map_)
		defer mln_style.bitmap_image_destroy(&image)
		assert_same(&image, &made_at[i])
	}
}

// A heatmap's target is half the map's size, which leaves a map one pixel
// across a target that is still a texel across.
@(test)
backend__resize__a_heatmap_renders_in_a_map_one_pixel_across :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	for size in ([2]mln_style.Size{{256, 1}, {1, 256}}) {
		image := render_at(size)
		defer mln_style.bitmap_image_destroy(&image)
		// The row or column crosses the points through the map's center.
		heat := 0
		for i := 0; i + 4 <= len(image.data); i += 4 {
			white := true
			for channel in image.data[i:i + 4] {
				white &&= channel == 255
			}
			heat += int(!white)
		}
		testing.expectf(t, heat > 0, "%v", size)
	}
}
