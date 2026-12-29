package mln_engine

// The user's languages. CoreText and Android take them whole; fontconfig and
// DirectWrite take one, which the scripts that they write choose
// (text_system_fonts_languages_icu.odin).

when FEATURE_SYSTEM_FONTS {
	// The user's preferred languages, most preferred first, as BCP 47 tags.
	// Returns memory from `allocator`; free the strings and the list with
	// `delete`.
	@(private, require_results)
	preferred :: proc(allocator := context.allocator) -> [dynamic]string {
		// Android's native code can read only the first of the device's
		// languages; Java has the app's.
		when ODIN_PLATFORM_SUBTARGET == .Android {
			if languages, ok := system_fonts_android_languages(allocator); ok {
				return languages
			}
		}
		return sys_locale_get_locales(allocator)
	}
}
