#+build linux:android
#+test
#+private file
package mln_engine

// feature: system-fonts
@(require) import "core:path/slashpath"
// feature: system-fonts
@(require) import "core:sys/android"
// feature: system-fonts
@(require) import "core:testing"

// feature: system-fonts
@(require) import mln_style "mln:style"
// feature: system-fonts
@(require) import "mln:support"
// feature: system-fonts
@(require) import "mln:support/testkit"
// feature: system-fonts
@(require) import "mln:sys/jni"

when FEATURE_SYSTEM_FONTS {
	// A test program is no app, whose system font collection the matcher needs.
	@(test)
	text__system_fonts__android__tests__outside_an_app_the_matcher_is_left_out :: proc(t: ^testing.T) {
		testkit.begin(t)
		_, ok := finder_make()
		testing.expect(t, !ok)
	}

	@(test)
	text__system_fonts__android__tests__system_fonts_carry_their_variation_axes :: proc(t: ^testing.T) {
		testkit.begin(t)
		matcher: Font_Matcher
		defer font_matcher_destroy(&matcher)
		fonts := font_matcher_fonts(&matcher)
		testing.expect(t, len(fonts) != 0)

		// The Khmer font of `weight`, or nil.
		khmer :: proc(fonts: []Matcher_Font, weight: u16) -> ^Matcher_Font {
			for &font in fonts {
				source := (&font.source.(System_Fonts_Source_File)) or_continue
				if slashpath.base(source.path, false) == "NotoSansKhmer-VF.ttf" && font.weight == weight {
					return &font
				}
			}
			return nil
		}
		regular, bold := khmer(fonts, 400), khmer(fonts, 700)
		if regular == nil || bold == nil {
			return
		}
		testing.expect(t, !system_fonts_source_equal(&regular.source, &bold.source))
		files := files_default()
		defer files_destroy(&files)
		ink :: proc(t: ^testing.T, files: ^Files, font: ^Matcher_Font) -> (sum: u64) {
			data, has_data := files_data(files, &font.source)
			if !testing.expect(t, has_data, "the font's bytes") do return
			shaper := shaper_at_weight(GLYPH_FONT_SYSTEM, data, f32(font.weight))
			defer support.arc_release(shaper)
			id, has_glyph := shaper_glyph_of(shaper, '\u1780')
			if !testing.expect(t, has_glyph, "a glyph") do return
			glyph := shaper_rasterize_glyph(shaper, id)
			defer glyph_destroy(&glyph)
			coverage, has_coverage := &glyph.bitmap.(mln_style.Alpha_Image)
			if !testing.expect(t, has_coverage, "a glyph without colors") do return
			for alpha in coverage.data {
				sum += u64(alpha)
			}
			return sum
		}
		regular_ink, bold_ink := ink(t, &files, regular), ink(t, &files, bold)
		testing.expectf(
			t,
			bold_ink > regular_ink,
			"bold (%d) should be heavier than regular (%d)",
			bold_ink,
			regular_ink,
		)
	}

	@(test)
	text__system_fonts__font_list__tests__a_family_lists_its_fonts_of_the_style_asked_for_the_closest_weight_first :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		font :: proc(family: string, weight: u16, italic: bool, path: string) -> Matcher_Font {
			return {family, weight, italic, system_fonts_source_file(path, 0, context.temp_allocator)}
		}
		fonts := [?]Matcher_Font {
			font("Noto Serif", 400, false, "regular"),
			font("Noto Serif", 700, true, "bold italic"),
			font("Roboto", 700, false, "roboto"),
			font("Noto Serif", 700, false, "bold"),
		}
		expect_paths :: proc(
			t: ^testing.T,
			fonts: []Matcher_Font,
			query: Query,
			paths: []string,
			loc := #caller_location,
		) {
			query := query
			found := system_fonts_of_family(fonts, "noto serif", &query)
			defer font_candidates_destroy(&found)
			if testing.expect_value(t, len(found), len(paths), loc = loc) {
				for path, i in paths {
					testing.expect_value(t, found[i].source.(System_Fonts_Source_File).path, path, loc = loc)
				}
			}
		}
		query := Query {
			family = "noto serif",
			probe  = 'a',
			weight = 700,
		}
		expect_paths(t, fonts[:], query, {"bold", "regular"})
		// Of a family without the style, any.
		query.italic = true
		query.weight = 400
		expect_paths(t, fonts[:1], query, {"regular"})
	}

	// Gives the process the system font collection, as an app's process inherits
	// it, from the font configuration that the shell's user may read.
	load_font_collection :: proc(env: jni.Env) -> jni.Error {
		config := jni.call_static(
			env,
			"android/graphics/fonts/SystemFonts",
			"getSystemFontConfigInternal",
			"(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/util/Map;JI)" +
			"Landroid/text/FontConfig;",
			{l = jni.new_string(env, "/system/etc/fonts.xml") or_return},
			{l = jni.new_string(env, "/system/fonts/") or_return},
			{l = nil},
			{l = nil},
			{l = nil},
			{j = 0},
			{i = 0},
		) or_return
		fallback := jni.call_static(
			env,
			"android/graphics/fonts/SystemFonts",
			"buildSystemFallback",
			"(Landroid/text/FontConfig;)Ljava/util/Map;",
			{l = config},
		) or_return
		typefaces := jni.call_static(
			env,
			"android/graphics/fonts/SystemFonts",
			"buildSystemTypefaces",
			"(Landroid/text/FontConfig;Ljava/util/Map;)Ljava/util/Map;",
			{l = config},
			{l = fallback},
		) or_return
		typeface := jni.find_class(env, "android/graphics/Typeface") or_return
		set := env->GetStaticMethodID(typeface, "setSystemFontMap", "(Ljava/util/Map;)V")
		if set == nil {
			return .Exception
		}
		map_ := android.jvalue {
			l = typefaces,
		}
		env->CallStaticVoidMethodA(typeface, set, &map_)
		return .Exception if env->ExceptionCheck() != android.JNI_FALSE else nil
	}

	// The matcher in a process that has the system font collection, as an app's
	// does, which `Typeface` hands to native code.
	@(test)
	port__text__system_fonts__android__in_an_app_the_matcher_finds_fonts_and_languages :: proc(t: ^testing.T) {
		testkit.begin(t)
		// The methods of `load_font_collection` are of that level.
		is_new := android.android_get_device_api_level() >= 31
		if !testkit.require_service(t, is_new, "the system font collection") {
			return
		}
		if !testkit.in_child_run_of(
			t,
			"mln_engine.port__text__system_fonts__android__in_an_app_the_matcher_finds_fonts_and_languages",
		) {
			return
		}
		context.allocator = support.process_allocator()
		env, attach_err := jni.begin()
		if !testing.expect_value(t, attach_err, nil) do return
		defer jni.end(env)
		collection_err := load_font_collection(env)
		message := jni.error_text(env, collection_err)
		if !testing.expect(t, collection_err == nil, message) do return
		system_fonts_android_init(env)
		testing.expect(t, env->ExceptionCheck() == android.JNI_FALSE)

		languages, has_languages := system_fonts_android_languages()
		testing.expect(t, has_languages && len(languages) > 0)
		for language in languages {
			delete(language)
		}
		delete(languages)

		finder, ok := finder_make()
		if !testing.expect(t, ok, "a font matcher") do return
		defer font_matcher_destroy(&finder)
		cases := [?]struct {
			family:    Maybe(string),
			probe:     rune,
			languages: []string,
		}{{nil, 'a', nil}, {"serif", 'a', nil}, {nil, 'ب', nil}, {nil, 'क', nil}, {nil, '中', {"ja"}}}
		first: [len(cases)]string
		for c, i in cases {
			query := Query {
				family    = c.family,
				probe     = c.probe,
				languages = c.languages,
				weight    = 400,
			}
			found, _ := finder_picked(&finder, &query, context.temp_allocator)
			if testing.expectf(t, len(found) != 0, "%v", c) {
				testing.expectf(t, has_char(&found[0].source, c.probe), "%v: %v", c, found[0])
				first[i] = found[0].family
			}
		}
		testing.expect(t, first[0] != first[1])

		// A family of a font's file, which the font configuration doesn't name.
		query := Query {
			family = first[3],
			probe  = 'क',
			weight = 400,
		}
		found, _ := finder_named(&finder, &query, context.temp_allocator)
		if testing.expectf(t, len(found) != 0, "%s", first[3]) {
			testing.expect(t, has_char(&found[0].source, 'क'))
		}
	}
}
