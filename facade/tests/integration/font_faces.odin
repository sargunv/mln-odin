#+test
#+private file
package mln_facade_tests_integration

// The fallback font faces of a map's options, which shape text that the style
// has no glyphs for, and the language they shape it in.

import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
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

// F takes its foreground color from the layer.
COLR_MVG :: #load("../../../upstream/crates/core/engine/tests/fixtures/colr-mvg.ttf")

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

// The requests for a font that a provider holds back. Crosses threads.
Held_Requests :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	requests:  [dynamic]mln_rs.Resource_Request, // guarded by mutex. Owned, as are the requests.
	wake:      ^mln_engine.Event_Queue_Waker, // Strong.
}

@(test)
font_faces__a_feature_state_change_while_the_font_loads_reaches_the_first_label :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	options := still_options_default()
	options.mode = .Continuous
	options.map_ = mln_engine.MAP_OPTIONS_DEFAULT
	options.map_.system_fonts = false
	options.map_.local_ideographs = false
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	held := support.arc_create(
		Held_Requests{requests = make([dynamic]mln_rs.Resource_Request), wake = still_map_waker(&map_)},
		proc(self: ^Held_Requests) {
			support.destroy_list(&self.requests, mln_engine.resource_request_destroy)
			support.arc_release(self.wake)
			self.wake = nil
		},
	)
	defer support.arc_release(held)
	provider := support.closure_create(support.arc_clone(held), proc(env: rawptr, request: mln_rs.Resource_Request) {
		held := (^^Held_Requests)(env)^
		if request.resource.url != "fonts/colr.ttf" {
			_ = mln_engine.resource_request_respond(request, not_found())
			return
		}
		if sync.guard(&held.mutex) {
			append(&held.requests, request)
		}
		held.wake.closure.call(held.wake.closure.env)
	}, proc(env: ^^Held_Requests) {
		support.arc_release(env^)
	})
	mln_engine.context_set_resource_provider(&map_.context_, mln_engine.resource_provider_from_closure(provider))
	still_map_load_json(
		&map_,
		`{
            "version": 8,
            "font-faces": {"Colr": "fonts/colr.ttf"},
            "sources": {"pts": {"type": "geojson", "data": {
                "type": "Feature", "id": 1, "properties": {},
                "geometry": {"type": "Point", "coordinates": [0, 0]}
            }}},
            "layers": [{
                "id": "label", "type": "symbol", "source": "pts",
                "layout": {"text-field": "F", "text-font": ["Colr"], "text-size": 64},
                "paint": {"text-color": ["case", ["boolean", ["feature-state", "hover"], false], "lime", "red"]}
            }]
        }`,
	)

	// The first layout finds that it needs the font and asks for its file, so
	// that the tile waits and shows nothing.
	is_empty :: proc(held: ^Held_Requests) -> bool {
		sync.guard(&held.mutex)
		return len(held.requests) == 0
	}
	for {
		frame_result_destroy(still_map_frame_with(&map_, .Force))
		if !is_empty(held) {
			break
		}
		still_map_wait_wake(&map_)
	}

	selector := mln_engine.feature_state_selector_feature("pts", u64(1))
	defer mln_engine.feature_state_selector_destroy(&selector)
	_, err := mln_engine.map_set_feature_state(&map_.map_, &selector, feature_state_of({"hover"}))
	expect_ok(err)
	frame_result_destroy(still_map_frame_with(&map_, .Force))

	pending: [dynamic]mln_rs.Resource_Request
	if sync.guard(&held.mutex) {
		pending = held.requests
		held.requests = make([dynamic]mln_rs.Resource_Request)
	}
	for request in pending {
		file := mln_wire.shared_bytes_create(slice.clone_to_dynamic(COLR_MVG))
		_ = mln_engine.resource_request_respond(request, mln_engine.response_ok(file))
	}
	delete(pending)
	frame_result_destroy(still_map_settle_forced(&map_))

	for &event in map_.events {
		_, failed := event.(mln_engine.Map_Event_Loading_Failed)
		testing.expect(t, !failed, "the style loads")
	}
	testing.expect_value(t, still_map_image_center(&map_), [4]u8{0, 255, 0, 255})
}

@(test)
font_faces__individual_fallback_glyphs_use_each_labels_language :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	builder := mln_engine.registry_builder_make()
	expect_ok(mln_builtins.register_builtins(&builder))
	mln_engine.registry_builder_enable_experimental_style(&builder)
	options := still_options_default()
	options.registry = mln_engine.registry_builder_build(builder)
	options.map_ = mln_engine.MAP_OPTIONS_DEFAULT
	options.map_.system_fonts = false
	options.map_.local_ideographs = false
	options.map_.text_language = strings.clone("sr")
	map_ := still_map_make(options)
	defer still_map_destroy(&map_)
	requests := serve(&map_.context_, {
		call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			return mln_engine.response_no_content()
		},
	})
	defer support.arc_release(requests)
	serbian := mln_engine.font_face_with_data(
		mln_engine.font_face_fallback("serbian", slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0x400, 0x4FF}})),
		mln_engine.font_data_from_dynamic(slice.clone_to_dynamic(SERBIAN_FORMS)),
	)
	faces := make(mln_engine.Font_Faces)
	append(&faces, serbian)
	mln_engine.map_set_fallback_font_face_list(&map_.map_, faces)
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "glyphs": "local://{fontstack}/{range}.pbf",
        "sources": {"points": {"type": "geojson", "data": {"type": "FeatureCollection", "features": [
            {"type": "Feature", "properties": {"lang": "ru"}, "geometry": {"type": "Point", "coordinates": [-45, 0]}},
            {"type": "Feature", "properties": {"lang": ""}, "geometry": {"type": "Point", "coordinates": [45, 0]}}
        ]}}},
        "layers": [{"id": "label", "type": "symbol", "source": "points", "layout": {
            "text-field": "б", "text-font": ["Any Font"], "text-size": 96,
            "org.maplibre.mlnrs:text-language": ["get", "lang"]
        }}]
    }`,
	)
	image := still_map_render(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, requests_count(requests, .Glyphs), 1)
	WIDTH :: 256 * 4
	HALF :: WIDTH / 2
	left, right, differ: bool
	for y := 0; y + WIDTH <= len(image.data); y += WIDTH {
		row := image.data[y:][:WIDTH]
		left ||= draws_text(row[:HALF])
		right ||= draws_text(row[HALF:])
		differ ||= !slice.equal(row[:HALF], row[HALF:])
	}
	testing.expect(t, left, "the Russian label draws")
	testing.expect(t, right, "the label in the map's language draws")
	testing.expect(t, differ, "each label draws its language's form")
}

// The tests above pass as well with a check that always holds.
@(test)
port__font_faces__text_draws_where_a_pixels_alpha_is_past_200 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !draws_text({255, 255, 255, 200, 255, 255, 255, 0}))
	testing.expect(t, draws_text({0, 0, 0, 0, 0, 0, 0, 201}))
}
