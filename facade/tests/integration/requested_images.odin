#+test
#+private file
package mln_facade_tests_integration

// The images that a style's layers ask for: which stay in the style, and which
// names count as no image.

import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// An image `id` of `side` by `side` red pixels, at pixel ratio 1. Free it with
// `mln_style.style_image_destroy`, or give it to a style.
@(require_results)
red_image :: proc(id: string, side: u32) -> mln_style.Style_Image {
	return plain_style_image(id, {side, side}, {255, 0, 0, 255})
}

// Once the images the map was given for missing-image events take more than
// the cache limit, rendering removes those no layer uses anymore and keeps
// those still in use.
@(test)
requested_images__rendering_trims_unused_requested_images_past_the_cache_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		`{
      "version": 8,
      "sources": {
        "points": {"type": "geojson", "data": {"type": "Feature", "properties": {},
          "geometry": {"type": "Point", "coordinates": [0, 0]}}}
      },
      "layers": [
        {"id": "used", "type": "symbol", "source": "points", "layout": {"icon-image": "used-icon"}},
        {"id": "unused", "type": "symbol", "source": "points", "layout": {"icon-image": "unused-icon"}}
      ]
    }`,
	)
	image_destroy(still_map_render(&map_))
	// Together more than the limit of 819200 bytes.
	expect_ok(mln_engine.map_set_style_image(&map_.map_, red_image("used-icon", 330)))
	expect_ok(mln_engine.map_set_style_image(&map_.map_, red_image("unused-icon", 330)))
	image_destroy(still_map_render(&map_))
	images :: proc(map_: ^Still_Map) -> [2]bool {
		style := &map_.map_.style.style
		return {mln_style.style_image(style, "used-icon") != nil, mln_style.style_image(style, "unused-icon") != nil}
	}
	testing.expect_value(t, images(&map_), [2]bool{true, true})

	expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, "unused", "icon-image", `"used-icon"`))
	image_destroy(still_map_render(&map_))
	testing.expect_value(t, images(&map_), [2]bool{true, false})
}

// An image section with an empty name is no image: the map reports no
// missing image for it, nor for an empty `fill-pattern` or `icon-image`,
// only for the image of a name that the style lacks.
@(test)
requested_images__empty_image_name_is_no_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	requests := serve(&map_.context_, {
		call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			return mln_engine.response_no_content() if resource.kind == .Glyphs else not_found()
		},
	})
	defer support.arc_release(requests)
	still_map_load_json(
		&map_,
		`{
      "version": 8,
      "sources": {
        "polygon": {"type": "geojson", "data": {"type": "Feature", "properties": {"image": ""},
          "geometry": {"type": "Polygon", "coordinates": [[[-10, -10], [10, -10], [10, 10], [-10, 10], [-10, -10]]]}}}
      },
      "layers": [
        {"id": "fill", "type": "fill", "source": "polygon", "paint": {"fill-pattern": ["get", "image"]}},
        {"id": "symbol", "type": "symbol", "source": "polygon", "layout": {"icon-image": ["get", "image"]}},
        {"id": "absent", "type": "symbol", "source": "polygon", "layout": {"icon-image": "absent"}}
      ]
    }`,
	)
	// A `format` expression drops an empty image section, so only a layer
	// made in code can have one.
	text := mln_style.layer_style_create(
		&mln_style.symbol_style_layer_type,
		strings.clone("text"),
		strings.clone("polygon"),
	)
	sections := make([dynamic]mln_style.Formatted_Section)
	append(
		&sections,
		mln_style.Formatted_Section{text = strings.clone("a"), font_scale = nil, font_stack = nil, text_color = nil},
	)
	append(&sections, mln_style.Formatted_Section{image = mln_style.expression_image_make("")})
	text.layout.text_field = mln_style.Formatted {
		sections = sections,
	}
	registry := map_.map_.registry.style
	layer := mln_style.layer_from_style(&text.erased_layer_style, registry)
	expect_ok(mln_engine.map_add_style_layer(&map_.map_, layer, nil))
	image_destroy(still_map_render(&map_))

	missing := make([dynamic]string)
	defer delete(missing)
	for event in map_.events {
		if image, ok := event.(mln_engine.Map_Event_Style_Image_Missing); ok {
			append(&missing, image.id)
		}
	}
	testing.expectf(t, len(missing) == 1 && missing[0] == "absent", "%v", missing)
}
