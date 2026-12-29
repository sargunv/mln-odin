#+test
#+private file
package mln_facade_tests_integration

// A map that loads one style after another draws each as a map that loaded only
// that style does: nothing of the style before stays.

import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"

// Loads into `map_` an empty style, then adds to it the style image `marker`
// of 16 px a side, all `rgba`, and a point at the center that shows it.
load_style :: proc(map_: ^Still_Map, rgba: [4]u8) {
	still_map_load_json(map_, `{"version": 8, "sources": {}, "layers": []}`)
	source := `{"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}`
	expect_ok(mln_engine.map_add_style_source_json(&map_.map_, "point", source))
	layer := `{"id": "marker", "type": "symbol", "source": "point", "layout": {"icon-image": "marker"}}`
	expect_ok(mln_engine.map_add_style_layer_json(&map_.map_, layer, nil))
	image := plain_style_image("marker", {16, 16}, rgba)
	expect_ok(mln_engine.map_set_style_image(&map_.map_, image))
}

// The still image of a fresh map that loaded the style of `rgba`'s marker. Free
// it with `mln_style.bitmap_image_destroy`.
@(require_results)
fresh :: proc(rgba: [4]u8) -> mln_style.Premultiplied_Image {
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	load_style(&map_, rgba)
	return still_map_render(&map_)
}

// Each style of a map that loads a red marker's, then a blue one's under
// the same ids, draws as a fresh map of that style: the second draws its own
// marker, not the first style's.
@(test)
recycle_map__each_style_of_a_recycled_map_draws_as_a_fresh_map_of_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	red, blue := [4]u8{255, 0, 0, 255}, [4]u8{0, 0, 255, 255}
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	load_style(&map_, red)
	first := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&first)
	fresh_red := fresh(red)
	defer mln_style.bitmap_image_destroy(&fresh_red)
	testing.expect(
		t,
		mln_style.bitmap_image_equal(&first, &fresh_red),
		"the first style draws otherwise than a fresh map of it",
	)
	load_style(&map_, blue)
	second := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&second)
	testing.expect(
		t,
		!mln_style.bitmap_image_equal(&second, &first),
		"the second style draws the first style's marker",
	)
	fresh_blue := fresh(blue)
	defer mln_style.bitmap_image_destroy(&fresh_blue)
	testing.expect(
		t,
		mln_style.bitmap_image_equal(&second, &fresh_blue),
		"the second style draws otherwise than a fresh map of it",
	)
}
