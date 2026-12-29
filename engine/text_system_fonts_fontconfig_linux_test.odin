#+build linux
#+build !linux:android
#+test
#+private file
package mln_engine

@(require) import "core:testing" // feature: system-fonts

@(require) import "mln:support/testkit" // feature: system-fonts

when FEATURE_SYSTEM_FONTS {
	@(test)
	text__system_fonts__fontconfig__tests__weights_take_fontconfigs_scale :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, fontconfig_weight(400), 80)
		testing.expect_value(t, fontconfig_weight(700), 200)
		testing.expect_value(t, fontconfig_weight(450), 90)
		testing.expect_value(t, fontconfig_weight(50), 0)
		testing.expect_value(t, fontconfig_weight(1000), 210)
	}

	@(test)
	text__system_fonts__fontconfig__tests__a_query_is_a_pattern :: proc(t: ^testing.T) {
		testkit.begin(t)
		query := Query {
			family    = "Noto Sans: CJK",
			probe     = 'a',
			languages = {"ja-JP"},
			weight    = 700,
			italic    = true,
		}
		testing.expect_value(
			t,
			fontconfig_pattern(&query, context.temp_allocator),
			"Noto Sans\\: CJK:lang=ja-jp:weight=200:slant=100",
		)
		query = {
			probe  = 'a',
			weight = 400,
		}
		testing.expect_value(t, fontconfig_pattern(&query, context.temp_allocator), "sans-serif:weight=80")
	}

	@(test)
	text__system_fonts__fontconfig__tests__languages_take_fontconfigs_names :: proc(t: ^testing.T) {
		testkit.begin(t)
		cases := [?][2]string {
			{"ja-JP", "ja-jp"},
			{"ja", "ja"},
			{"zh-Hans", "zh-cn"},
			{"zh-Hant", "zh-tw"},
			{"zh-Hant-HK", "zh-hk"},
			{"zh_TW", "zh-tw"},
			{"zh-SG", "zh-sg"},
			{"yue", "zh-hk"},
			{"cmn", "zh-cn"},
			{"sr-Latn-RS", "sr-rs"},
			{"en:x", "enx"},
		}
		for c in cases {
			testing.expect_value(t, fontconfig_language(c[0], context.temp_allocator), c[1])
		}
	}

	// Every candidate has the character, in a file that holds it, and a font of
	// the family asked for comes first.
	@(test)
	port__text__system_fonts__fontconfig__the_candidates_have_the_character :: proc(t: ^testing.T) {
		testkit.begin(t)
		finder, ok := fontconfig_make()
		if !testing.expect(t, ok, "fontconfig") {
			return
		}
		defer fontconfig_destroy(&finder)
		query := Query {
			probe  = '中',
			weight = 400,
		}
		candidates := fontconfig_candidates(&finder, &query)
		defer font_candidates_destroy(&candidates)
		for &candidate in candidates {
			file, is_file := candidate.source.(System_Fonts_Source_File)
			testing.expect(t, is_file && file.path != "" && candidate.family != "")
		}
		if len(candidates) == 0 {
			return
		}
		named := Query {
			family = candidates[len(candidates) - 1].family,
			probe  = '中',
			weight = 400,
		}
		found := fontconfig_candidates(&finder, &named)
		defer font_candidates_destroy(&found)
		if testing.expect(t, len(found) > 0) {
			testing.expect_value(t, found[0].family, named.family.?)
		}
	}

	// Without fontconfig the library starts, and finds no fonts.
	@(test)
	port__text__system_fonts__fontconfig__without_fontconfig_there_are_no_fonts :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.in_child_run() {
			hidden := testkit.hidden_libraries(t, {"libfontconfig.so.1", "libfontconfig.so"})
			run, ran := testkit.child_run(
				t,
				{"mln_engine.port__text__system_fonts__fontconfig__without_fontconfig_there_are_no_fonts"},
				{hidden},
			)
			if ran {
				testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
			}
			return
		}
		_, has_face := font_face()
		testing.expect(t, !has_face)
		chooser := system_fonts_create()
		defer font_chooser_release(chooser)
		stack: Font_Stack
		_, chosen := font_chooser_choose(chooser, &stack, {'a'})
		testing.expect(t, !chosen)
	}
}
