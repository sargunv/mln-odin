#+test
#+private file
package mln_engine

@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:testing" // feature: font-face-shaper
@(require) import "core:unicode/utf8" // feature: font-face-shaper

@(require) import "mln:support" // feature: font-face-shaper
@(require) import "mln:support/testkit" // feature: font-face-shaper

// The faces of a font collection. The fixture holds the Khmer fixture
// (text_tests_woff.odin) and Noto Sans CJK JP subset to the glyph of "中" at
// weight 400 (`fonttools subset NotoSansCJK-VF.ttc --font-number=0 --text=中
// --layout-features='*' --name-IDs='*'`, `fonttools varLib.instancer
// wght=400`), collected by `fonttools ttLib -o collection.ttc`.

when FEATURE_FONT_FACE_SHAPER {
	COLLECTION :: #load("../upstream/crates/core/engine/tests/fixtures/collection.ttc")

	// The number of glyphs of `text` that face `index` of the fixture draws
	// with ink, or nil when it has no such face.
	inked_glyphs :: proc(index: u32, text: string) -> Maybe(int) {
		data := font_data_with_face_index(font_data_from_dynamic(slice.clone_to_dynamic(COLLECTION)), index)
		shaper := shaper_create(Glyph_Font(1), data)
		defer support.arc_release(shaper)
		if !shaper_valid(shaper) {
			return nil
		}
		text_ := utf8.string_to_runes(text, context.temp_allocator)
		shaped := shaped_text_default()
		defer shaped_text_destroy(&shaped)
		shaper_shape(shaper, text_, .Left_To_Right, nil, &shaped)
		count := 0
		for placed in shaped.glyphs {
			if placed.id.code == 0 {
				continue
			}
			glyph := shaper_rasterize_glyph(shaper, placed.id)
			defer glyph_destroy(&glyph)
			if slice.any_of_proc(glyph_bitmap_data(&glyph.bitmap), proc(a: u8) -> bool {return a > 0}) {
				count += 1
			}
		}
		return count
	}

	@(test)
	text__tests__collection__each_face_of_a_collection_draws_its_own_glyphs :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		testing.expect_value(t, inked_glyphs(0, "中"), Maybe(int)(0))
		khmer, ok := inked_glyphs(0, "ខ").?
		testing.expect(t, ok && khmer > 0)
		testing.expect_value(t, inked_glyphs(1, "中"), Maybe(int)(1))
		testing.expect_value(t, inked_glyphs(1, "ខ"), Maybe(int)(0))
		testing.expect_value(t, inked_glyphs(2, "中"), nil)
	}

	@(test)
	text__tests__collection__a_single_font_has_only_face_zero :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		face_valid :: proc(index: u32) -> bool {
			khmer: []u8 = #load("../upstream/crates/core/engine/tests/fixtures/khmer.ttf")
			data := font_data_with_face_index(font_data_from_dynamic(slice.clone_to_dynamic(khmer)), index)
			shaper := shaper_create(Glyph_Font(1), data)
			defer support.arc_release(shaper)
			return shaper_valid(shaper)
		}
		testing.expect(t, face_valid(0))
		testing.expect(t, !face_valid(1))
	}
}
