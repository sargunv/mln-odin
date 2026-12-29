#+build linux:android
package mln_engine

// feature: system-fonts
@(require) import "core:strings"
// feature: system-fonts
@(require) import "core:sys/android"
// feature: system-fonts
@(require) import "core:unicode/utf8"

// The device's language, from the system's properties.

when FEATURE_SYSTEM_FONTS {
	// The platform part of text_system_fonts_languages.odin: `get_locales` of
	// sys-locale 0.3.2 (its src/android.rs), the first locale that the properties
	// name. Returns memory from `allocator`; free the strings and the list with
	// `delete`.
	@(private, require_results)
	sys_locale_get_locales :: proc(allocator := context.allocator) -> [dynamic]string {
		locales := make([dynamic]string, allocator)
		if locale, ok := read_locale(); ok {
			append(&locales, strings.clone(locale, allocator))
		}
		return locales
	}

	// In temp memory.
	@(private = "file", require_results)
	read_locale :: proc() -> (locale: string, ok: bool) {
		if locale, ok = property("persist.sys.locale"); ok {
			return
		}
		if locale, ok = property("ro.product.locale"); ok {
			return
		}
		language := property("ro.product.locale.language") or_return
		region := property("ro.product.locale.region") or_return
		return strings.join({language, region}, "-", context.temp_allocator), true
	}

	// The property's value, in temp memory; not ok when it is empty or no text.
	@(private = "file", require_results)
	property :: proc(name: cstring) -> (value: string, ok: bool) {
		buffer: [android.PROP_VALUE_MAX]u8
		length := android.__system_property_get(name, raw_data(buffer[:]))
		if length <= 0 || !utf8.valid_string(string(buffer[:length])) {
			return
		}
		return strings.clone(string(buffer[:length]), context.temp_allocator), true
	}
}
