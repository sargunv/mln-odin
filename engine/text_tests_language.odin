#+test
#+private file
package mln_engine

@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:testing" // feature: font-face-shaper

@(require) import "mln:support" // feature: font-face-shaper
@(require) import "mln:support/testkit" // feature: font-face-shaper

// Text in a language whose letters a font draws in forms of its own. The
// fixture is Noto Sans, whose `locl` feature draws Serbian Cyrillic's "б",
// subset to "б" by fontTools (`fonttools subset NotoSans-Regular.ttf
// --text=б --layout-features='*' --name-IDs='*'`), which keeps the glyph
// that feature substitutes.

when FEATURE_FONT_FACE_SHAPER {
	SERBIAN_FORMS :: #load("../upstream/crates/core/engine/tests/fixtures/serbian-forms.ttf")

	@(test)
	text__tests__language__text_takes_the_forms_the_font_draws_for_its_language :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		shaper := shaper_create(Glyph_Font(1), font_data_from_dynamic(slice.clone_to_dynamic(SERBIAN_FORMS)))
		defer support.arc_release(shaper)
		default, ok := shaper_glyph_of(shaper, 'б')
		if !testing.expect(t, ok, "the fixture maps it") {
			return
		}
		Case :: struct {
			language:   Maybe(string),
			is_default: bool,
		}
		cases := [?]Case {
			{nil, true},
			// A language whose forms are the font's defaults.
			{"ru", true},
			{"sr", false},
			{"sr-Cyrl-RS", false},
			// Not a language the font knows.
			{"not a tag", true},
		}
		for case_ in cases {
			shaped := shaped_text_default()
			defer shaped_text_destroy(&shaped)
			shaper_shape(shaper, {'б'}, .Left_To_Right, case_.language, &shaped)
			if !testing.expectf(
				t,
				len(shaped.glyphs) == 1,
				"%v: %d glyphs, not one",
				case_.language,
				len(shaped.glyphs),
			) {
				continue
			}
			testing.expectf(
				t,
				(shaped.glyphs[0].id == default) == case_.is_default,
				"%v: %v, default %v",
				case_.language,
				shaped.glyphs[0].id,
				default,
			)
		}
	}
}
