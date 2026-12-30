#+test
#+private file
package mln_engine

@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:testing" // feature: font-face-shaper
@(require) import "core:unicode/utf8" // feature: font-face-shaper

@(require) import "mln:support" // feature: font-face-shaper
@(require) import "mln:support/testkit" // feature: font-face-shaper

// Digits around U+2044 FRACTION SLASH. The fixture is Noto Sans, whose
// `frac`, `numr` and `dnom` features draw fractions, subset to "1", "2" and
// U+2044 by fontTools (`fonttools subset NotoSans-Regular.ttf --text=12⁄
// --layout-features='*' --name-IDs='*'`), which keeps the glyphs those
// features substitute.

when FEATURE_FONT_FACE_SHAPER {
	FRACTION :: #load("../upstream/crates/core/engine/tests/fixtures/fraction.ttf")

	@(test)
	text__tests__fractions__digits_around_a_fraction_slash_shape_as_a_fraction :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		shaper := shaper_create(Glyph_Font(1), font_data_from_dynamic(slice.clone_to_dynamic(FRACTION)))
		defer support.arc_release(shaper)
		nominal :: proc(t: ^testing.T, shaper: ^Shaper, c_: rune) -> Glyph_ID {
			glyph, ok := shaper_glyph_of(shaper, c_)
			testing.expect(t, ok, "the fixture maps it")
			return glyph
		}
		// The caller frees the shaping.
		shape :: proc(shaper: ^Shaper, text: string) -> Shaped_Text {
			text_ := utf8.string_to_runes(text, context.temp_allocator)
			shaped := shaped_text_default()
			shaper_shape(shaper, text_, .Left_To_Right, nil, &shaped)
			return shaped
		}

		// Without the slash, the digits keep their own glyphs.
		digits := shape(shaper, "12")
		defer shaped_text_destroy(&digits)
		one, two := nominal(t, shaper, '1'), nominal(t, shaper, '2')
		testing.expectf(
			t,
			len(digits.glyphs) == 2 && digits.glyphs[0].id == one && digits.glyphs[1].id == two,
			"%v",
			digits.glyphs,
		)

		// Around it, they take the font's smaller numerator and denominator.
		fraction := shape(shaper, "1\u20442")
		defer shaped_text_destroy(&fraction)
		if !testing.expectf(t, len(fraction.glyphs) == 3, "expected three glyphs, got %v", fraction.glyphs) {
			return
		}
		numerator, denominator := fraction.glyphs[0], fraction.glyphs[2]
		testing.expect(t, numerator.id != nominal(t, shaper, '1'))
		testing.expect(t, denominator.id != nominal(t, shaper, '2'))
		digit := shape(shaper, "1")
		defer shaped_text_destroy(&digit)
		digit_advance := digit.glyphs[0].adjust.advance
		testing.expect(t, numerator.adjust.advance < digit_advance && denominator.adjust.advance < digit_advance)
	}
}
