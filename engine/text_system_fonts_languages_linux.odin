#+build !linux:android
package mln_engine

// feature: system-fonts
@(require) import "core:slice"
// feature: system-fonts
@(require) import "core:strings"

// feature: system-fonts
@(require) import "mln:sys/platform"

// The user's languages from the environment.

when FEATURE_SYSTEM_FONTS {
	// The platform part of text_system_fonts_languages.odin: `get_locales` of
	// sys-locale 0.3.2 (its src/unix.rs), the locales of `LANGUAGE`, a list, then
	// of `LC_ALL`, `LC_MESSAGES` and `LANG`, each once. Returns memory from
	// `allocator`; free the strings and the list with `delete`.
	@(private, require_results)
	sys_locale_get_locales :: proc(allocator := context.allocator) -> [dynamic]string {
		return environment_languages(proc(name: string) -> string {
				return platform.environment_lookup(name, context.temp_allocator) or_else ""
			}, allocator)
	}

	// The languages that the environment `variable` reads names. Returns memory
	// from `allocator`; free the strings and the list with `delete`.
	@(private, require_results)
	environment_languages :: proc(
		variable: proc(name: string) -> string,
		allocator := context.allocator,
	) -> [dynamic]string {
		locales := make([dynamic]string, allocator)
		add :: proc(locales: ^[dynamic]string, name: string) {
			// A POSIX name without its encoding and modifier, as a BCP 47 tag.
			end := strings.index_any(name, ".@")
			tag, _ := strings.replace_all(name[:end] if end >= 0 else name, "_", "-", context.temp_allocator)
			if !slice.contains(locales[:], tag) {
				append(locales, strings.clone(tag, locales.allocator))
			}
		}
		if list := variable("LANGUAGE"); list != "" {
			for name in strings.split(list, ":", context.temp_allocator) {
				add(&locales, name)
			}
		}
		for name in ([?]string{"LC_ALL", "LC_MESSAGES", "LANG"}) {
			if value := variable(name); value != "" {
				add(&locales, value)
			}
		}
		return locales
	}
}
