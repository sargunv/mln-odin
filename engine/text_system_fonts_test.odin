#+test
#+private file
package mln_engine

@(require) import "core:fmt" // feature: system-fonts
@(require) import "core:slice" // feature: system-fonts
@(require) import "core:strings" // feature: system-fonts
@(require) import "core:testing" // feature: system-fonts
@(require) import "core:unicode/utf8" // feature: system-fonts

@(require) import "mln:support" // feature: system-fonts
@(require) import "mln:support/testkit" // feature: system-fonts
@(require) import font_types "mln:third_party/font_types" // feature: system-fonts
@(require) import read_fonts "mln:third_party/read_fonts" // feature: system-fonts
@(require) import skrifa "mln:third_party/skrifa" // feature: system-fonts

// Which fonts it finds depends on the machine, so the tests check the
// fonts it finds, and pass with none; they print them.

when FEATURE_SYSTEM_FONTS {
	// Text of the script of `probe` that its font's shaping rules change: a
	// conjunct, a split or reordered vowel, or a stack. `ok` is false without a
	// sample.
	shaped_sample :: proc(probe: rune) -> (sample: string, ok: bool) {
		switch probe {
		case '\u0915':
			return "क्ष", true
		case '\u0995':
			return "ক্ষ", true
		case '\u0A15':
			return "ਕ੍ਰ", true
		case '\u0A95':
			return "ક્ષ", true
		case '\u0B15':
			return "କ୍ଷ", true
		case '\u0B95':
			return "கொ", true
		case '\u0C15':
			return "క్క", true
		case '\u0C95':
			return "ಕ್ಕ", true
		case '\u0D15':
			return "ക്ക", true
		case '\u0D9A':
			return "කො", true
		case '\u0E01':
			return "น้ำ", true
		case '\u0E81':
			return "ນ້ຳ", true
		case '\u0F40':
			return "སྒྲ", true
		case '\u1000':
			return "ကြ", true
		case '\u1780':
			return "ក្ក", true
		}
		return "", false
	}

	// For each script the system has fonts for, the font a label gets for
	// it shapes it: its rules substitute, reorder or position the glyphs of
	// a sample, which would otherwise come out one after another as the
	// font maps them.
	@(test)
	text__system_fonts__tests__the_fonts_of_the_shaped_scripts_shape_them :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		chooser := system_fonts_create()
		defer font_chooser_release(chooser)
		for script in scripts {
			sample, has_sample := shaped_sample(script.probe)
			if !testing.expectf(t, has_sample, "no sample for %v", script.probe) do return
			font_stack: Font_Stack
			face, chosen := font_chooser_choose(chooser, &font_stack, []rune{script.probe})
			if !chosen do continue
			defer font_face_destroy(&face)
			data, has_data := &face.data.?
			if !testing.expect(t, has_data, "a device face holds its file") do return
			font, font_err := read_fonts.font_ref_from_index(font_data_as_bytes(data), data.face_index)
			if !testing.expectf(t, font_err == nil, "%v", font_err) do return
			charmap := skrifa.font_ref_charmap(&font)
			text := utf8.string_to_runes(sample, context.temp_allocator)
			nominal := make([dynamic]u16, context.temp_allocator)
			for c_ in text {
				glyph, _ := skrifa.charmap_map(&charmap, u32(c_))
				append(&nominal, u16(glyph))
			}
			shaper := shaper_with_options(face.font, font_data_clone(data), &face.options)
			defer support.arc_release(shaper)
			shaped := shaped_text_default()
			defer shaped_text_destroy(&shaped)
			shaper_shape(shaper, text, .Left_To_Right, nil, &shaped)
			glyphs := make([dynamic]u16, context.temp_allocator)
			for id in shaped.glyphs {
				append(&glyphs, id.code)
			}
			moved := false
			for adjust in shaped.adjusts {
				moved ||= adjust.x_offset != 0.0 || adjust.y_offset != 0.0
			}
			fmt.printfln(
				"%s (%s): %s %v -> %v%s",
				face.url,
				script.language,
				sample,
				nominal[:],
				glyphs[:],
				" moved" if moved else "",
			)
			when ODIN_OS == .Linux {
				// GNU Unifont has a bitmap for each code point and rules for few scripts.
				// A machine may have no other font for one.
				if strings.contains(face.url, "/unifont") {
					continue
				}
			}
			testing.expectf(t, !slice.equal(glyphs[:], nominal[:]) || moved, "%s doesn't shape %s", face.url, sample)
		}
	}

	@(test)
	text__system_fonts__tests__a_font_has_the_character_it_is_for :: proc(t: ^testing.T) {
		testkit.begin(t)
		chooser := system_fonts_create()
		defer font_chooser_release(chooser)
		for c_ in ([]rune{'a', 'ب', '\u0915', '中'}) {
			font_stack := make(Font_Stack)
			append(&font_stack, strings.clone("Open Sans Bold"))
			defer font_stack_destroy(&font_stack)
			face, chosen := font_chooser_choose(chooser, &font_stack, []rune{c_})
			if !chosen do continue
			defer font_face_destroy(&face)
			data, has_data := &face.data.?
			if !testing.expect(t, has_data, "a device face holds its file") do return
			font, font_err := read_fonts.font_ref_from_index(font_data_as_bytes(data), data.face_index)
			if !testing.expectf(t, font_err == nil, "%v", font_err) do return
			fmt.printfln("%v: %s at %d", c_, face.url, face.options.weight)
			charmap := skrifa.font_ref_charmap(&font)
			_, mapped := skrifa.charmap_map(&charmap, u32(c_))
			testing.expectf(t, mapped, "%v in %s", c_, face.url)
			testing.expect_value(t, face.options.weight, 700)
		}
	}
}
