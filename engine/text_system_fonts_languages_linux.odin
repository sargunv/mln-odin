#+build !linux:android
package mln_engine

// feature: system-fonts
@(require) import "core:slice"
// feature: system-fonts
@(require) import "core:strings"
// feature: system-fonts
@(require) import "core:sys/posix"

// feature: system-fonts
@(require) import "mln:support"
// feature: system-fonts
@(require) import "mln:sys/icu"

// The user's languages from the environment, and the scripts they write, from
// ICU's data.

when FEATURE_SYSTEM_FONTS {
	// The platform part of text_system_fonts_languages.odin: `get_locales` of
	// sys-locale 0.3.2 (its src/unix.rs), the locales of `LANGUAGE`, a list, then
	// of `LC_ALL`, `LC_MESSAGES` and `LANG`, each once. Returns memory from
	// `allocator`; free the strings and the list with `delete`.
	@(private, require_results)
	sys_locale_get_locales :: proc(allocator := context.allocator) -> [dynamic]string {
		return environment_languages(proc(name: cstring) -> string {
				return string(posix.getenv(name))
			}, allocator)
	}

	// The languages that the environment `variable` reads names. Returns memory
	// from `allocator`; free the strings and the list with `delete`.
	@(private, require_results)
	environment_languages :: proc(
		variable: proc(name: cstring) -> string,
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
		for name in ([?]cstring{"LC_ALL", "LC_MESSAGES", "LANG"}) {
			if value := variable(name); value != "" {
				add(&locales, value)
			}
		}
		return locales
	}

	// `tag` with the script and region that its language most likely has, by
	// CLDR's likely subtags as the system's ICU has them: `zh-TW` is `zh-Hant-TW`,
	// `yue` is `yue-Hant-HK` and `ja` is `ja-Jpan-JP`. A language the data doesn't
	// know, and any without ICU, keeps the subtags its tag has. Not ok for a
	// malformed tag. Returns memory from `allocator`.
	@(private, require_results)
	maximized :: proc(tag: string, allocator := context.allocator) -> (likely: string, ok: bool) {
		api, _ := icu.load()
		if api == nil {
			return strings.clone(tag, allocator), tag != ""
		}
		id := icu.locale_from_tag(api, tag, context.temp_allocator) or_return
		id = icu.locale_part(api.uloc_getBaseName, id, context.temp_allocator)
		// Canonical first, so that an alias, such as `cmn` for Mandarin, takes its
		// language's subtags.
		if canonical, known := icu.locale_canonical(api, id, context.temp_allocator); known {
			id = icu.locale_part(api.uloc_addLikelySubtags, canonical, context.temp_allocator)
		}
		return icu.locale_to_tag(api, id, allocator)
	}

	// The subtags of a BCP 47 tag that tell how it is written: its language, and
	// its script and region where it names them, as the tag spells them, else "".
	// It borrows the tag.
	@(private)
	Subtags :: struct {
		language: string,
		script:   string,
		region:   string,
	}

	@(private, require_results)
	subtags_of :: proc(tag: string) -> (subtags: Subtags) {
		all :: proc(text: string, first, last: byte) -> bool {
			for at in 0 ..< len(text) {
				if letter := text[at] | 0x20; letter < first || letter > last {
					return false
				}
			}
			return true
		}
		rest := strings.split_multi(tag, {"-", "_"}, context.temp_allocator)
		if len(rest) == 0 {
			return
		}
		subtags.language, rest = rest[0], rest[1:]
		if len(rest) > 0 && len(rest[0]) == 4 && all(rest[0], 'a', 'z') {
			subtags.script, rest = rest[0], rest[1:]
		}
		if len(rest) > 0 &&
		   (len(rest[0]) == 2 && all(rest[0], 'a', 'z') || len(rest[0]) == 3 && all(rest[0], '0', '9')) {
			subtags.region = rest[0]
		}
		return
	}

	// The scripts that write CJK ideographs, each in its own forms: Han in
	// general, Chinese in its simplified or traditional characters (with
	// Bopomofo), and Japanese and Korean, which mix it with their own.
	@(private = "file", rodata)
	ideographic_scripts := [?]string{"Hani", "Hanb", "Hans", "Hant", "Jpan", "Kore"}

	// A language that writes CJK ideographs, and the script it most likely writes
	// them in (`Hant`, `Jpan`), which is static.
	@(private)
	Ideographic :: struct {
		tag:    string,
		script: string,
	}

	// The tags of `languages`, which they borrow, that write CJK ideographs, in
	// order. Chinese, Japanese and Korean share many code points but draw them
	// differently, and the script tells which forms a reader expects. The list is
	// from `allocator`.
	@(private, require_results)
	ideographic :: proc(languages: []string, allocator := context.allocator) -> [dynamic]Ideographic {
		written := make([dynamic]Ideographic, allocator)
		for tag in languages {
			likely := maximized(tag, context.temp_allocator) or_continue
			script := subtags_of(likely).script
			for ideographic_script in ideographic_scripts {
				if support.eq_ignore_ascii_case(ideographic_script, script) {
					append(&written, Ideographic{tag, ideographic_script})
				}
			}
		}
		return written
	}

	// The one of `languages` that a matcher that takes one language looks a font
	// up for: the first that writes CJK ideographs, which chooses their forms,
	// else the first; "" for none. It borrows `languages`.
	@(private, require_results)
	for_lookup :: proc(languages: []string) -> string {
		if written := ideographic(languages, context.temp_allocator); len(written) > 0 {
			return written[0].tag
		}
		return languages[0] if len(languages) > 0 else ""
	}
}
