#+build darwin
#+test
#+private file
package mln_engine

@(require) import "core:fmt" // feature: system-fonts
@(require) import "core:math" // feature: system-fonts
@(require) import "core:strings" // feature: system-fonts
@(require) import CT "core:sys/darwin/CoreText" // feature: system-fonts
@(require) import "core:testing" // feature: system-fonts

@(require) import "mln:support" // feature: system-fonts
@(require) import "mln:support/testkit" // feature: system-fonts
@(require) import font_types "mln:third_party/font_types" // feature: system-fonts
@(require) import read_fonts "mln:third_party/read_fonts" // feature: system-fonts
@(require) import skrifa "mln:third_party/skrifa" // feature: system-fonts

when FEATURE_SYSTEM_FONTS {
	query :: proc(probe: rune, languages: []string) -> Query {
		return {probe = probe, languages = languages, weight = 400}
	}

	// The first font found; `ok` is false for none. Free it with
	// `system_fonts_source_destroy`.
	first_found :: proc(
		t: ^testing.T,
		probe: rune,
		languages: []string,
		loc := #caller_location,
	) -> (
		source: System_Fonts_Source,
		ok: bool,
	) {
		core_text := core_text_default()
		defer core_text_destroy(&core_text)
		query_ := query(probe, languages)
		found := core_text_candidates(&core_text, &query_)
		defer core_text_candidates_results_destroy(&found)
		testing.expectf(t, len(found) != 0, "no font for %04X", int(probe), loc = loc) or_return
		return system_fonts_source_clone(&found[0].source), true
	}

	@(test)
	text__system_fonts__apple__tests__every_script_has_a_font_that_draws_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		for script in scripts {
			core_text := core_text_default()
			defer core_text_destroy(&core_text)
			query_ := query(script.probe, []string{script.language})
			found := core_text_candidates(&core_text, &query_)
			defer core_text_candidates_results_destroy(&found)
			fmt.printfln("%04X: %v", int(script.probe), found[:min(len(found), 1)])
			if !testing.expectf(t, len(found) != 0, "no font for %04X", int(script.probe)) do return
			testing.expect(t, has_char(&found[0].source, script.probe))
			for &candidate in found {
				font, ok := &candidate.source.(Font)
				testing.expectf(
					t,
					ok && has_outlines(font.font),
					"a font without outlines for %04X",
					int(script.probe),
				)
			}
		}
	}

	// The first font for an ideograph draws it, and it is a font for the
	// language asked for: Chinese gets a Chinese font, not the Japanese
	// one, though Apple's Chinese fonts keep their outlines in `hvgl`.
	@(test)
	text__system_fonts__apple__tests__ideographs_take_a_font_for_the_users_language :: proc(t: ^testing.T) {
		testkit.begin(t)
		first_font :: proc(t: ^testing.T, language: string) -> (source: System_Fonts_Source, ok: bool) {
			source = first_found(t, '\u4E2D', {language}) or_return
			files := files_default()
			defer files_destroy(&files)
			data, has_data := files_data(&files, &source)
			drawn := false
			if testing.expect(t, has_data, "the font's bytes") {
				if file, is_font := font_file_make(data); is_font {
					drawn = font_file_has_char(&file, '\u4E2D')
					font_file_destroy(&file)
				}
			}
			testing.expectf(t, drawn, "%s: %v", language, source)
			fmt.printfln("%s: %v", language, source)
			return source, true
		}
		japanese, found := first_font(t, "ja-JP")
		if !found do return
		defer system_fonts_source_destroy(&japanese)
		for language in ([]string{"zh-Hans", "zh-Hant", "zh-HK"}) {
			chinese, chinese_found := first_font(t, language)
			if !chinese_found do return
			defer system_fonts_source_destroy(&chinese)
			testing.expectf(t, !system_fonts_source_equal(&chinese, &japanese), "%s", language)
		}
	}

	// CoreText takes the user's languages whole: the first that writes
	// ideographs chooses their font, after any that don't.
	@(test)
	text__system_fonts__apple__tests__ideographs_take_the_font_of_the_first_language_that_writes_them :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		expect_same_font :: proc(t: ^testing.T, a, b: []string, loc := #caller_location) {
			first, first_ok := first_found(t, '\u4E2D', a, loc)
			if !first_ok do return
			defer system_fonts_source_destroy(&first)
			second, second_ok := first_found(t, '\u4E2D', b, loc)
			if !second_ok do return
			defer system_fonts_source_destroy(&second)
			testing.expectf(t, system_fonts_source_equal(&first, &second), "%v != %v", first, second, loc = loc)
		}
		expect_same_font(t, {"en-US", "zh-Hant"}, {"zh-Hant"})
		expect_same_font(t, {"fr", "ko-KR", "ja"}, {"ko-KR"})
	}

	// A font whose outlines CoreText draws draws its glyphs at the
	// weight asked for, with the advances of its own metrics, and its
	// bytes leave those outlines out.
	@(test)
	text__system_fonts__apple__tests__core_text_draws_the_outlines_the_map_does_not_read :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		source, found := first_found(t, '\u4E2D', {"zh-Hans"})
		if !found do return
		defer system_fonts_source_destroy(&source)
		font, ok := &source.(Font)
		if !testing.expect(t, ok, "a CoreText font") do return
		testing.expectf(t, font_has_core_text_outlines(font), "%v", source)
		files := files_default()
		defer files_destroy(&files)
		data, has_data := files_data(&files, &source)
		if !testing.expect(t, has_data, "the font's bytes") do return
		defer font_data_destroy(&data)
		parsed, parsed_err := read_fonts.font_ref_from_index(font_data_as_bytes(&data), 0)
		if !testing.expect(t, parsed_err == nil, "a font") do return
		_, has_hvgl := read_fonts.font_ref_table_data(&parsed, {'h', 'v', 'g', 'l'})
		testing.expect(t, !has_hvgl)

		ink :: proc(t: ^testing.T, data: ^Font_Data, parsed: ^read_fonts.Font_Ref, weight: f32) -> (sum: u32) {
			shaper := shaper_at_weight(GLYPH_FONT_SYSTEM, font_data_clone(data), weight)
			defer support.arc_release(shaper)
			id, has_glyph := shaper_glyph_of(shaper, '\u4E2D')
			if !testing.expect(t, has_glyph, "a glyph for the ideograph") do return 0
			glyph := shaper_rasterize_glyph(shaper, id)
			defer glyph_destroy(&glyph)
			axes := skrifa.font_ref_axes(parsed)
			location := skrifa.axis_collection_location(&axes, {skrifa.variation_setting_from_string("wght", weight)})
			defer skrifa.location_destroy(&location)
			size := skrifa.Size(f32(SDF_FONT_SIZE))
			metrics := skrifa.font_ref_glyph_metrics(parsed, size, skrifa.location_ref_from_location(&location))
			advance, has_advance := skrifa.glyph_metrics_advance_width(&metrics, font_types.Glyph_Id(id.code))
			testing.expectf(
				t,
				has_advance && f32(glyph.metrics.advance) == math.round(advance),
				"at %v: %d != %v",
				weight,
				glyph.metrics.advance,
				advance,
			)
			for coverage in glyph.bitmap.data {
				sum += u32(coverage)
			}
			return sum
		}
		regular, semibold := ink(t, &data, &parsed, 400.0), ink(t, &data, &parsed, 600.0)
		testing.expectf(t, 0 < regular && regular < semibold, "%d %d", regular, semibold)
	}

	@(test)
	text__system_fonts__apple__tests__a_font_asked_for_by_name_comes_first :: proc(t: ^testing.T) {
		testkit.begin(t)
		core_text := core_text_default()
		defer core_text_destroy(&core_text)
		query_ := query('a', {})
		query_.name = "Helvetica Bold"
		query_.family = "Helvetica"
		found := core_text_candidates(&core_text, &query_)
		defer core_text_candidates_results_destroy(&found)
		if !testing.expect(t, len(found) != 0) do return
		fmt.printfln("%v", found[0])
		testing.expect_value(t, found[0].family, "Helvetica")
	}

	@(test)
	text__system_fonts__apple__tests__fallback_uses_the_styled_system_ui_font_first :: proc(t: ^testing.T) {
		testkit.begin(t)
		core_text := core_text_default()
		defer core_text_destroy(&core_text)
		// The name, in temp memory, and the traits of the first font found;
		// `ok` is false for none.
		first :: proc(
			t: ^testing.T,
			core_text: ^Core_Text,
			query: Query,
			loc := #caller_location,
		) -> (
			name: string,
			traits: CT.FontSymbolicTraits,
			ok: bool,
		) {
			query := query
			found := core_text_candidates(core_text, &query)
			defer core_text_candidates_results_destroy(&found)
			fmt.printfln(
				"(%v, %v, %v, %v) -> %v",
				query.name,
				query.family,
				query.weight,
				query.italic,
				found[:min(len(found), 1)],
			)
			testing.expect(t, len(found) != 0, "a candidate", loc = loc) or_return
			testing.expect(t, has_char(&found[0].source, query.probe), loc = loc)
			font, is_core_text := &found[0].source.(Font)
			testing.expect(t, is_core_text, "a CoreText font", loc = loc) or_return
			return strings.clone(font.name, context.temp_allocator), CT.FontGetSymbolicTraits(font.font), true
		}
		regular := query('a', {})
		italic := query('a', {})
		italic.italic = true
		bold_italic := query('a', {})
		bold_italic.weight = 700
		bold_italic.italic = true
		unknown_italic := query('a', {})
		unknown_italic.name = "No Such Font Italic"
		unknown_italic.family = "No Such Font"
		unknown_italic.italic = true
		helvetica_italic := query('a', {})
		helvetica_italic.name = "Helvetica Italic"
		helvetica_italic.family = "Helvetica"
		helvetica_italic.italic = true
		cjk_bold_italic := query('\u4E2D', []string{"ja-JP"})
		cjk_bold_italic.weight = 700
		cjk_bold_italic.italic = true

		regular_name, regular_traits, regular_ok := first(t, &core_text, regular)
		italic_name, italic_traits, italic_ok := first(t, &core_text, italic)
		bold_italic_name, bold_italic_traits, bold_italic_ok := first(t, &core_text, bold_italic)
		unknown_italic_name, unknown_italic_traits, unknown_italic_ok := first(t, &core_text, unknown_italic)
		_, helvetica_italic_traits, helvetica_italic_ok := first(t, &core_text, helvetica_italic)
		cjk_bold_italic_name, cjk_bold_italic_traits, cjk_bold_italic_ok := first(t, &core_text, cjk_bold_italic)
		if !regular_ok || !italic_ok || !bold_italic_ok do return
		if !unknown_italic_ok || !helvetica_italic_ok || !cjk_bold_italic_ok do return

		testing.expectf(t, .Italic not_in regular_traits, "%s", regular_name)
		testing.expectf(t, .Italic in italic_traits, "%s", italic_name)
		testing.expect(t, italic_name != regular_name)
		testing.expectf(t, bold_italic_traits >= {.Bold, .Italic}, "%s", bold_italic_name)
		testing.expect_value(t, unknown_italic_name, italic_name)
		testing.expect(t, .Italic in unknown_italic_traits)
		testing.expect(t, .Italic in helvetica_italic_traits)
		// A CJK cascade font that has Bold but no Italic keeps Bold rather than
		// falling back to Regular.
		testing.expectf(t, .Bold in cjk_bold_italic_traits, "%s", cjk_bold_italic_name)
	}

	@(test)
	text__system_fonts__apple__tests__a_font_file_from_tables_reads_back :: proc(t: ^testing.T) {
		testkit.begin(t)
		source, found := first_found(t, '\u4E2D', {"ja-JP"})
		if !found do return
		defer system_fonts_source_destroy(&source)
		font, ok := &source.(Font)
		if !testing.expect(t, ok, "a CoreText font") do return
		file := font_file(font)
		defer delete(file)
		parsed, parsed_err := read_fonts.font_ref_make(file[:])
		if !testing.expect(t, parsed_err == nil, "a font") do return
		charmap := skrifa.font_ref_charmap(&parsed)
		_, mapped := skrifa.charmap_map(&charmap, u32('\u4E2D'))
		testing.expect(t, mapped)
	}

	// The families Safari draws the generic names in, which CoreText is asked for
	// without the name; `system-ui` stays.
	@(test)
	port__text__system_fonts__apple__a_generic_name_is_safaris_family :: proc(t: ^testing.T) {
		testkit.begin(t)
		MACOS :: ODIN_PLATFORM_SUBTARGET == .Default
		serif := "Times" when MACOS else "Times New Roman"
		testing.expect_value(t, testkit.maybe(family("serif")), serif)
		testing.expect_value(t, testkit.maybe(family("sans-serif")), "Helvetica")
		testing.expect_value(t, testkit.maybe(family("monospace")), "Courier")
		testing.expect_value(t, testkit.maybe(family("cursive")), "Apple Chancery" when MACOS else "Snell Roundhand")
		testing.expect_value(t, testkit.maybe(family("fantasy")), "Papyrus")
		testing.expect_value(t, testkit.maybe(family("system-ui")), nil)
		testing.expect_value(t, testkit.maybe(family("Serif")), nil)
		testing.expect(t, is_generic("system-ui") && is_generic("fantasy") && !is_generic("Serif"))
		asked := Query {
			name   = "serif Bold",
			family = "serif",
			probe  = 'a',
			weight = 700,
			italic = true,
		}
		resolved_ := resolved(&asked)
		testing.expect_value(t, resolved_.name, nil)
		testing.expect_value(t, resolved_.family, serif)
		testing.expect(t, resolved_.probe == 'a' && resolved_.weight == 700 && resolved_.italic)
		asked.family = "system-ui"
		testing.expect_value(t, resolved(&asked).name, "serif Bold")
	}

	// The fonts of Helvetica, which every macOS has, by the weight and style that
	// a name asks for: bold from 600 on.
	@(test)
	port__text__system_fonts__apple__a_name_gets_the_weight_and_style_it_asks_for :: proc(t: ^testing.T) {
		testkit.begin(t)
		core_text := core_text_default()
		defer core_text_destroy(&core_text)
		expect_first :: proc(t: ^testing.T, core_text: ^Core_Text, name, font: string, loc := #caller_location) {
			parsed := font_name_parse(name)
			found, weight := named_fonts(core_text, name, &parsed)
			defer core_text_candidates_results_destroy(&found)
			testing.expect_value(t, weight, parsed.weight, loc)
			if !testing.expect(t, len(found) != 0, loc = loc) do return
			url := system_fonts_source_url(&found[0].source, context.temp_allocator)
			testing.expect_value(t, url, strings.concatenate({"font://", font}, context.temp_allocator), loc)
		}
		expect_first(t, &core_text, "Helvetica", "Helvetica")
		expect_first(t, &core_text, "Helvetica Medium", "Helvetica")
		expect_first(t, &core_text, "Helvetica Semibold", "Helvetica-Bold")
		expect_first(t, &core_text, "Helvetica Italic", "Helvetica-Oblique")
		expect_first(t, &core_text, "Helvetica Heavy Oblique", "Helvetica-BoldOblique")
		expect_first(t, &core_text, "sans-serif Bold", "Helvetica-Bold")
		// Of a family without a bold italic, the italic.
		expect_first(t, &core_text, "Futura Bold Italic", "Futura-MediumItalic")
		// A font of its full name stays, at a weight that no trait asks for.
		expect_first(t, &core_text, "Avenir Next Heavy", "AvenirNext-Heavy")
	}

	// The cascade list of a family without a bold font is another at each weight:
	// a matcher that keeps its lists keeps both.
	@(test)
	port__text__system_fonts__apple__a_cascade_list_is_kept_for_each_style :: proc(t: ^testing.T) {
		testkit.begin(t)
		core_text := core_text_default()
		defer core_text_destroy(&core_text)
		first_url :: proc(t: ^testing.T, core_text: ^Core_Text, weight: u16) -> string {
			query_ := query('\u4E2D', {"ja-JP"})
			query_.family = "Papyrus"
			query_.weight = weight
			found := core_text_candidates(core_text, &query_)
			defer core_text_candidates_results_destroy(&found)
			if !testing.expect(t, len(found) != 0) do return ""
			return system_fonts_source_url(&found[0].source, context.temp_allocator)
		}
		regular, bold := first_url(t, &core_text, 400), first_url(t, &core_text, 700)
		testing.expectf(t, regular != bold, "%s", regular)
		testing.expect_value(t, first_url(t, &core_text, 400), regular)
	}
}
