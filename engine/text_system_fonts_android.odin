#+build linux:android
package mln_engine

// feature: system-fonts
@(require) import "core:slice"
// feature: system-fonts
@(require) import "core:strings"
// feature: system-fonts
@(require) import "core:sync"
// feature: system-fonts
@(require) import "core:sys/android"
// feature: system-fonts
@(require) import "core:unicode/utf16"

// feature: system-fonts
@(require) import mln_style "mln:style"
// feature: system-fonts
@(require) import "mln:support"
// feature: system-fonts
@(require) import "mln:sys/jni"

// The fonts for a character from Android's font API: the system's fonts of the
// family asked for, by the family names in their files (`ASystemFontIterator`),
// then the font that the platform would draw the text in (`AFontMatcher`). The
// matcher knows only the families that the system's font configuration names,
// such as `serif`, and falls back to `sans-serif` for any other. And the app's
// languages, from Java, through `system_fonts_android_init`.
//
// The matcher draws on the system font collection that an app process inherits;
// in a process that isn't an app, such as a test program run from `adb shell`, it
// has none and crashes. So it is used only once `system_fonts_android_init` ran,
// which every app that uses the library calls.

when FEATURE_SYSTEM_FONTS {
	// How many fonts of a family to try.
	@(private = "file")
	MAX_FAMILY_FONTS :: 8

	@(private = "file")
	app_languages: struct {
		once: sync.Once,
		// The app's languages, most preferred first, once
		// `system_fonts_android_init` ran: empty when it couldn't read them. Never
		// freed.
		tags: [dynamic]string,
	}

	// Reads the app's languages (`LocaleList.getDefault()`), which the system
	// fonts are looked up for: native code can read only the device's first
	// language. Call it before the fonts are found, with the `JNIEnv*` of the
	// calling thread; a later call changes nothing. Leaves no Java exception
	// pending.
	system_fonts_android_init :: proc(jni_env: rawptr) {
		sync.once_do(&app_languages.once, proc(jni_env: rawptr) {
				env := jni.Env(jni_env)
				read :: proc(env: jni.Env) -> (tags: string, err: jni.Error) {
					list := jni.call_static(
						env,
						"android/os/LocaleList",
						"getDefault",
						"()Landroid/os/LocaleList;",
					) or_return
					text := jni.call_object(env, list, "toLanguageTags", "()Ljava/lang/String;") or_return
					return jni.string_text(env, text, context.temp_allocator)
				}
				if jni.frame_begin(env) != nil {
					env->ExceptionClear()
					return
				}
				defer jni.end(env)
				tags, err := read(env)
				if err != nil {
					return
				}
				allocator := support.process_allocator()
				app_languages.tags = make([dynamic]string, allocator)
				for tag in strings.split_iterator(&tags, ",") {
					if tag != "" {
						append(&app_languages.tags, strings.clone(tag, allocator))
					}
				}
			}, jni_env)
	}

	// Whether `system_fonts_android_init` ran.
	@(private = "file", require_results)
	is_app :: proc() -> bool {
		return sync.atomic_load_explicit(&app_languages.once.done, .Acquire)
	}

	// The app's languages, once `system_fonts_android_init` read them; not ok when
	// there are none. Returns memory from `allocator`; free the strings and the
	// list with `delete`.
	@(private, require_results)
	system_fonts_android_languages :: proc(allocator := context.allocator) -> (languages: [dynamic]string, ok: bool) {
		if !is_app() || len(app_languages.tags) == 0 {
			return
		}
		languages = make([dynamic]string, 0, len(app_languages.tags), allocator)
		for tag in app_languages.tags {
			append(&languages, strings.clone(tag, allocator))
		}
		return languages, true
	}

	// A font of the system's.
	@(private)
	Matcher_Font :: struct {
		family: string, // Owned.
		weight: u16,
		italic: bool,
		source: System_Fonts_Source, // Owned.
	}

	// The platform's font matcher, and the system's fonts. It may be used from any
	// thread, one at a time, which `System.mutex` ensures. Crosses threads.
	@(private)
	Font_Matcher :: struct {
		// Listed the first time a font is looked up by family; nil until then.
		// Owned, with the fonts.
		fonts: [dynamic]Matcher_Font,
	}

	// The platform's font matcher; `ok` is false until `system_fonts_android_init`
	// ran.
	@(private, require_results)
	font_matcher_make :: proc() -> (matcher: Font_Matcher, ok: bool) {
		return {}, is_app()
	}

	@(private)
	font_matcher_destroy :: proc(self: ^Font_Matcher) {
		allocator := support.process_allocator()
		for &font in self.fonts {
			delete(font.family, allocator)
			system_fonts_source_destroy(&font.source)
		}
		delete(self.fonts)
		self^ = {}
	}

	// Lists the system's fonts, ahead of the first lookup by family.
	@(private)
	font_matcher_prepare :: proc(self: ^Font_Matcher) {
		_ = font_matcher_fonts(self)
	}

	// The fonts that may draw `query`'s character, with their family names: the
	// system's fonts of its family, the style and weight closest to those asked
	// for first, then the font that Android draws the character in. They may lack
	// it: the matcher returns a font even when none has it. Returns memory from
	// `allocator`; free it with `font_candidates_destroy`.
	@(private, require_results)
	font_matcher_candidates :: proc(
		self: ^Font_Matcher,
		query: ^Query,
		allocator := context.allocator,
	) -> (
		candidates: [dynamic]Font_Candidate,
	) {
		if family, ok := query.family.?; ok {
			candidates = system_fonts_of_family(font_matcher_fonts(self), family, query, allocator)
		} else {
			candidates = make([dynamic]Font_Candidate, allocator)
		}
		if candidate, ok := matched(query, allocator); ok {
			append(&candidates, candidate)
		}
		return candidates
	}

	// The system's fonts, listed the first time. Borrowed: valid while `self` is.
	@(private, require_results)
	font_matcher_fonts :: proc(self: ^Font_Matcher) -> []Matcher_Font {
		if self.fonts != nil {
			return self.fonts[:]
		}
		allocator := support.process_allocator()
		self.fonts = make([dynamic]Matcher_Font, 0, 64, allocator)
		iterator := android.ASystemFontIterator_open()
		if iterator == nil {
			return nil
		}
		defer android.ASystemFontIterator_close(iterator)
		for {
			font := android.ASystemFontIterator_next(iterator)
			if font == nil {
				break
			}
			defer android.AFont_close(font)
			source := font_source(font)
			if family, ok := source_family_name(&source); ok {
				append(
					&self.fonts,
					Matcher_Font {
						family = strings.clone(family, allocator),
						weight = android.AFont_getWeight(font),
						italic = android.AFont_isItalic(font),
						source = system_fonts_source_clone(&source, allocator),
					},
				)
			}
		}
		return self.fonts[:]
	}

	// The font file, face, and variation coordinates of `font`, in temp memory.
	@(private = "file", require_results)
	font_source :: proc(font: ^android.AFont) -> System_Fonts_Source {
		variations := make([dynamic]mln_style.Font_Variation, context.temp_allocator)
		for axis in 0 ..< u32(android.AFont_getAxisCount(font)) {
			tag := transmute([4]u8)u32be(android.AFont_getAxisTag(font, axis))
			if variation, ok := mln_style.font_variation_make(tag, android.AFont_getAxisValue(font, axis)); ok {
				append(&variations, variation)
			}
		}
		// The path belongs to the font.
		path := string(android.AFont_getFontFilePath(font))
		index := u32(android.AFont_getCollectionIndex(font))
		return system_fonts_source_with_variations(
			system_fonts_source_file(path, index, context.temp_allocator),
			variations,
		)
	}

	// The family name in the font's file, in temp memory.
	@(private = "file", require_results)
	source_family_name :: proc(source: ^System_Fonts_Source) -> (family: string, ok: bool) {
		tables := system_fonts_source_tables(source, {{'n', 'a', 'm', 'e'}}, context.temp_allocator) or_return
		return family_name(tables[:], context.temp_allocator)
	}

	// The font that Android draws `query`'s character in, with its family name.
	// Its memory is from `allocator`.
	@(private = "file", require_results)
	matched :: proc(query: ^Query, allocator := context.allocator) -> (candidate: Font_Candidate, ok: bool) {
		languages := strings.join(query.languages, ",", context.temp_allocator)
		family := query.family.? or_else "sans-serif"
		if strings.index_byte(languages, 0) >= 0 || strings.index_byte(family, 0) >= 0 {
			return
		}
		probe: [2]u16
		length := utf16.encode(probe[:], {query.probe})

		matcher := android.AFontMatcher_create()
		if matcher == nil {
			return
		}
		defer android.AFontMatcher_destroy(matcher)
		if languages != "" {
			android.AFontMatcher_setLocales(matcher, strings.clone_to_cstring(languages, context.temp_allocator))
		}
		android.AFontMatcher_setStyle(matcher, query.weight, query.italic)
		c_family := strings.clone_to_cstring(family, context.temp_allocator)
		font := android.AFontMatcher_match(matcher, c_family, &probe[0], u32(length), nil)
		if font == nil {
			return
		}
		defer android.AFont_close(font)
		source := font_source(font)
		name := source_family_name(&source) or_else ""
		return {strings.clone(name, allocator), system_fonts_source_clone(&source, allocator)}, true
	}

	// The fonts of `fonts` whose family is `family`, of `query`'s style if the
	// family has it, the weight closest to `query`'s first: up to
	// `MAX_FAMILY_FONTS`, each once. Returns memory from `allocator`; free it with
	// `font_candidates_destroy`.
	@(private, require_results)
	system_fonts_of_family :: proc(
		fonts: []Matcher_Font,
		family: string,
		query: ^Query,
		allocator := context.allocator,
	) -> [dynamic]Font_Candidate {
		pool := make([dynamic]^Matcher_Font, context.temp_allocator)
		has_style := false
		for &font in fonts {
			if support.eq_ignore_ascii_case(font.family, family) {
				append(&pool, &font)
				has_style ||= font.italic == query.italic
			}
		}
		context.user_index = int(query.weight)
		slice.stable_sort_by(pool[:], proc(a, b: ^Matcher_Font) -> bool {
			weight := context.user_index
			return abs(int(a.weight) - weight) < abs(int(b.weight) - weight)
		})
		candidates := make([dynamic]Font_Candidate, allocator)
		each: for font in pool {
			if len(candidates) == MAX_FAMILY_FONTS {
				break
			}
			if has_style && font.italic != query.italic {
				continue
			}
			for &known in candidates {
				if system_fonts_source_equal(&known.source, &font.source) {
					continue each
				}
			}
			append(
				&candidates,
				Font_Candidate {
					strings.clone(font.family, allocator),
					system_fonts_source_clone(&font.source, allocator),
				},
			)
		}
		return candidates
	}
}
