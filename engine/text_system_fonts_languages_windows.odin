package mln_engine

// feature: system-fonts
@(require) import "core:strings"
// feature: system-fonts
@(require) import win32 "core:sys/windows"

// The languages that the user chose to see Windows in.

when FEATURE_SYSTEM_FONTS {
	foreign import kernel32 "system:Kernel32.lib"

	@(private = "file")
	MUI_LANGUAGE_NAME :: 0x8

	@(private = "file", default_calling_convention = "system")
	foreign kernel32 {
		// <winnls.h>, which core:sys/windows lacks.
		GetUserPreferredUILanguages :: proc(flags: win32.ULONG, count: ^win32.ULONG, languages: [^]u16, length: ^win32.ULONG) -> win32.BOOL ---
	}

	// The platform part of text_system_fonts_languages.odin: `get_locales` of
	// sys-locale 0.3.2 (its src/windows.rs). None when the system doesn't say.
	// Returns memory from `allocator`; free the strings and the list with `delete`.
	@(private, require_results)
	sys_locale_get_locales :: proc(allocator := context.allocator) -> [dynamic]string {
		locales := make([dynamic]string, allocator)
		count, length: win32.ULONG
		if !GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &count, nil, &length) {
			return locales
		}
		// Each name ends in a zero, and the list in another.
		buf := make([]u16, length, context.temp_allocator)
		if !GetUserPreferredUILanguages(MUI_LANGUAGE_NAME, &count, raw_data(buf), &length) {
			return locales
		}
		names, _ := win32.utf16_to_utf8(buf[:length], context.temp_allocator)
		for name in strings.split(names, "\x00", context.temp_allocator) {
			if name != "" {
				append(&locales, strings.clone(name, allocator))
			}
		}
		return locales
	}
}
