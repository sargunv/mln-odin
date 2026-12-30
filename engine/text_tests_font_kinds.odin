#+test
#+private file
package mln_engine

@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:testing" // feature: font-face-shaper
@(require) import "core:unicode/utf8" // feature: font-face-shaper

@(require) import "mln:support" // feature: font-face-shaper
@(require) import "mln:support/testkit" // feature: font-face-shaper

// Fonts without a Unicode `cmap` subtable. The fixtures are Noto Sans and
// Source Code Pro subset to "Hag" (`fonttools subset --text=Hag
// --name-IDs='*'`): Noto Sans with its `cmap` holding the same mappings in
// one Mac Roman (1, 0) subtable instead, and Source Code Pro's `CFF ` table
// on its own, a bare CFF font, which has no `cmap`.

when FEATURE_FONT_FACE_SHAPER {
	MAC_ROMAN :: #load("../upstream/crates/core/engine/tests/fixtures/mac-roman.ttf")
	BARE_CFF :: #load("../upstream/crates/core/engine/tests/fixtures/bare.cff")

	// The number of glyphs of `text` that `font` maps and draws with ink, or
	// nil when it isn't a font the shaper reads.
	inked_glyphs :: proc(font: []u8, text: string) -> Maybe(int) {
		shaper := shaper_create(Glyph_Font(1), font_data_from_dynamic(slice.clone_to_dynamic(font)))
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
	text__tests__font_kinds__a_mac_roman_character_map_maps_text :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		testing.expect_value(t, inked_glyphs(MAC_ROMAN, "Hag"), Maybe(int)(3))
	}

	// A font that maps no characters isn't valid, so that the map draws its
	// text with another font rather than with `.notdef` glyphs.
	@(test)
	text__tests__font_kinds__a_font_without_a_character_map_is_not_valid :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		testing.expect_value(t, inked_glyphs(BARE_CFF, "Hag"), nil)
	}
}
