#+test
#+private file
package mln_facade_tests_integration

// The fallback font faces of a map's options, which shape text that the style
// has no glyphs for, and the language they shape it in.

import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

// A font of Khmer, with the glyphs of "ខ្មែរ".
KHMER_FONT :: #load("../../../upstream/crates/core/engine/tests/fixtures/khmer.ttf")

// A style without glyph PBFs that draws "ខ្មែរ".
KHMER_LABEL :: `{
    "version": 8,
    "sources": {"point": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}},
    "layers": [{"id": "label", "type": "symbol", "source": "point",
                "layout": {"text-field": "ខ្មែរ", "text-font": ["Any Font"], "text-size": 48}}]
}`

// A font with "б" and the form it draws for Serbian.
SERBIAN_FORMS :: #load("../../../upstream/crates/core/engine/tests/fixtures/serbian-forms.ttf")

// Whether any pixel of `data` is nearly opaque.
@(require_results)
draws_text :: proc(data: []u8) -> bool {
	for i := 3; i < len(data); i += 4 {
		if data[i] > 200 {
			return true
		}
	}
	return false
}

// A map whose one fallback font face is a Khmer font loads it and draws a
// Khmer label with it, in a style without glyph PBFs, on a map that draws
// nothing from the system's fonts.
@(test)
font_faces__a_maps_fallback_font_face_shapes_its_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	options := still_options_default()
	options.map_ = mln_engine.MAP_OPTIONS_DEFAULT
	options.map_.fallback_font_faces = strings.clone(`[{"url": "fonts/khmer.ttf", "unicode-range": ["U+1780-17FF"]}]`)
	options.map_.system_fonts = false
	options.map_.local_ideographs = false
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	requests := serve(&map_.context_, {
		call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			if resource.url == "fonts/khmer.ttf" {
				return mln_engine.response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(KHMER_FONT)))
			}
			return not_found()
		},
	})
	defer support.arc_release(requests)
	still_map_load_json(&map_, KHMER_LABEL)
	image := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	loaded := false
	for request in requests_all(requests) {
		if request.url == "fonts/khmer.ttf" {
			loaded = true
			break
		}
	}
	testing.expect(t, loaded, "the map loads its fallback font face")
	testing.expect(t, draws_text(image.data[:]), "the label draws")
}

// A map draws text with an in-memory font, without requesting its URL.
@(test)
font_faces__a_fallback_font_face_in_memory_shapes_a_maps_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	options := still_options_default()
	options.map_ = mln_engine.MAP_OPTIONS_DEFAULT
	options.map_.system_fonts = false
	options.map_.local_ideographs = false
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	requests := serve(&map_.context_, {
		call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {return not_found()},
	})
	defer support.arc_release(requests)
	khmer := mln_engine.font_face_with_data(
		mln_engine.font_face_fallback("khmer", slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0x1780, 0x17FF}})),
		mln_engine.font_data_from_dynamic(slice.clone_to_dynamic(KHMER_FONT)),
	)
	faces := make(mln_engine.Font_Faces)
	append(&faces, khmer)
	mln_engine.map_set_fallback_font_face_list(&map_.map_, faces)
	still_map_load_json(&map_, KHMER_LABEL)
	image := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, len(requests_all(requests)), 0)
	testing.expect(t, draws_text(image.data[:]), "the label draws")
}

// A map draws its text in the forms its fonts have for the map's text
// language.
@(test)
font_faces__a_map_draws_its_text_languages_forms :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	// Free it with `mln_style.bitmap_image_destroy`.
	render :: proc(text_language: Maybe(string)) -> mln_style.Premultiplied_Image {
		options := still_options_default()
		options.map_ = mln_engine.MAP_OPTIONS_DEFAULT
		options.map_.fallback_font_faces = strings.clone(`[{"url": "fonts/serbian.ttf"}]`)
		options.map_.system_fonts = false
		options.map_.local_ideographs = false
		if language, ok := text_language.?; ok {
			options.map_.text_language = strings.clone(language)
		}
		map_ := still_map_make(options)
		defer still_map_destroy(&map_)
		requests := serve(&map_.context_, {
			call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
				if resource.url == "fonts/serbian.ttf" {
					return mln_engine.response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(SERBIAN_FORMS)))
				}
				return not_found()
			},
		})
		defer support.arc_release(requests)
		still_map_load_json(
			&map_,
			`{
            "version": 8,
            "sources": {"point": {"type": "geojson", "data": {"type": "Point", "coordinates": [0, 0]}}},
            "layers": [{"id": "label", "type": "symbol", "source": "point",
                        "layout": {"text-field": "б", "text-font": ["Any Font"], "text-size": 48}}]
        }`,
		)
		return still_map_render(&map_)
	}
	default := render(nil)
	defer mln_style.bitmap_image_destroy(&default)
	russian := render("ru")
	defer mln_style.bitmap_image_destroy(&russian)
	serbian := render("sr")
	defer mln_style.bitmap_image_destroy(&serbian)
	testing.expect(t, draws_text(default.data[:]), "the label draws")
	testing.expect(t, slice.equal(russian.data[:], default.data[:]), "Russian draws the font's default form")
	testing.expect(t, !slice.equal(serbian.data[:], default.data[:]), "Serbian draws its own form")
}

// The tests above pass as well with a check that always holds.
@(test)
port__font_faces__text_draws_where_a_pixels_alpha_is_past_200 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !draws_text({255, 255, 255, 200, 255, 255, 255, 0}))
	testing.expect(t, draws_text({0, 0, 0, 0, 0, 0, 0, 201}))
}
