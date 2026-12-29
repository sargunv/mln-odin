package mln_engine

// The user's languages. CoreText takes them whole; fontconfig and DirectWrite take
// one, which the scripts that they write choose
// (text_system_fonts_languages_icu.odin).

when FEATURE_SYSTEM_FONTS {
	// The user's preferred languages, most preferred first, as BCP 47 tags.
	// Returns memory from `allocator`; free the strings and the list with
	// `delete`.
	@(private, require_results)
	preferred :: proc(allocator := context.allocator) -> [dynamic]string {
		return sys_locale_get_locales(allocator)
	}
}
