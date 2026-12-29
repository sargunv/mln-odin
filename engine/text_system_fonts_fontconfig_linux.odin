#+build !linux:android
package mln_engine

// feature: system-fonts
@(require) import "base:runtime"
// feature: system-fonts
@(require) import "core:c"
// feature: system-fonts
@(require) import "core:fmt"
// feature: system-fonts
@(require) import "core:slice"
// feature: system-fonts
@(require) import "core:strings"

// feature: system-fonts
@(require) import "mln:support"
// feature: system-fonts
@(require) import "mln:sys/fontconfig"

// The fonts for a character from fontconfig, the font matcher of Linux, which
// loads as the program runs: a system without it finds no system fonts.
//
// fontconfig sorts the system's fonts against the family asked for (or
// `sans-serif`), the language, the weight and style, and the character, applying
// the user's and the system's font configuration. The character outranks the
// family and the language, so the fonts that have it come first, and of those,
// the family asked for, then the families that the configuration prefers for the
// language.

when FEATURE_SYSTEM_FONTS {
	// How many of the sorted fonts that have the character to try.
	@(private = "file")
	MAX_CANDIDATES :: 8

	// fontconfig, with its configuration and the system's fonts loaded. It may be
	// used from any thread, one at a time, which `System.mutex` ensures. Crosses
	// threads.
	@(private)
	Fontconfig :: struct {
		api:    ^fontconfig.Api,
		config: ^fontconfig.Config, // Owned.
	}

	// Loads fontconfig; `ok` is false, after logging it, where the system lacks it.
	@(private, require_results)
	fontconfig_make :: proc() -> (finder: Fontconfig, ok: bool) {
		api, problem := fontconfig.load()
		config: ^fontconfig.Config
		if api != nil {
			config = api.InitLoadConfigAndFonts()
			problem = "FcInitLoadConfigAndFonts failed"
		}
		if config == nil {
			support.log_event(
				.Warn,
				LOG_TARGET_GLYPH,
				"Without fontconfig, no text draws in the system's fonts",
				{"error", problem},
			)
			return
		}
		return {api, config}, true
	}

	@(private)
	fontconfig_destroy :: proc(self: ^Fontconfig) {
		self.api.ConfigDestroy(self.config)
		self^ = {}
	}

	// The fonts that may draw `query`'s character, best first. Returns memory from
	// `allocator`; free it with `font_candidates_destroy`.
	@(private, require_results)
	fontconfig_candidates :: proc(
		self: ^Fontconfig,
		query: ^Query,
		allocator := context.allocator,
	) -> [dynamic]Font_Candidate {
		api := self.api
		candidates := make([dynamic]Font_Candidate, allocator)
		name := fontconfig_pattern(query, context.temp_allocator)
		if strings.index_byte(name, 0) >= 0 {
			return candidates
		}
		set := fontconfig_sort(self, strings.clone_to_cstring(name, context.temp_allocator), query.probe)
		if set == nil {
			return candidates
		}
		defer api.FontSetDestroy(set)
		for font in set.fonts[:max(set.nfont, 0)] {
			charset: ^fontconfig.Char_Set
			if api.PatternGetCharSet(font, "charset", 0, &charset) != .Match ||
			   !api.CharSetHasChar(charset, query.probe) {
				continue
			}
			file: cstring
			if api.PatternGetString(font, "file", 0, &file) != .Match {
				continue
			}
			index: c.int
			api.PatternGetInteger(font, "index", 0, &index)
			// The high 16 bits number a variable font's named instance; the map picks
			// the font's weight itself.
			source := system_fonts_source_file(string(file), u32(index) & 0xFFFF, allocator)
			family: cstring
			if api.PatternGetString(font, "family", 0, &family) != .Match {
				family = ""
			}
			if fontconfig_known(candidates[:], &source) {
				system_fonts_source_destroy(&source)
				continue
			}
			append(&candidates, Font_Candidate{strings.clone(string(family), allocator), source})
			if len(candidates) == MAX_CANDIDATES {
				break
			}
		}
		return candidates
	}

	@(private = "file", require_results)
	fontconfig_known :: proc(candidates: []Font_Candidate, source: ^System_Fonts_Source) -> bool {
		for &candidate in candidates {
			if system_fonts_source_equal(&candidate.source, source) {
				return true
			}
		}
		return false
	}

	// The system's fonts, best first for the pattern `name` and `probe`. Its
	// patterns, and what is read from them, live as long as the set, which
	// `FontSetDestroy` frees; nil for none.
	@(private = "file", require_results)
	fontconfig_sort :: proc(self: ^Fontconfig, name: cstring, probe: rune) -> ^fontconfig.Font_Set {
		api := self.api
		pattern := api.NameParse(name)
		if pattern == nil {
			return nil
		}
		defer api.PatternDestroy(pattern)
		if charset := api.CharSetCreate(); charset != nil {
			api.CharSetAddChar(charset, probe)
			api.PatternAddCharSet(pattern, "charset", charset)
			api.CharSetDestroy(charset)
		}
		api.ConfigSubstitute(self.config, pattern, .Pattern)
		api.DefaultSubstitute(pattern)
		result: fontconfig.Result
		return api.FontSort(self.config, pattern, false, nil, &result)
	}

	// The fontconfig pattern of `query`, in fontconfig's name syntax. Returns
	// memory from `allocator`.
	@(private, require_results)
	fontconfig_pattern :: proc(query: ^Query, allocator := context.allocator) -> string {
		name := strings.builder_make(allocator)
		if family, ok := query.family.?; ok {
			// The characters that separate a name's parts, escaped.
			for at in 0 ..< len(family) {
				switch family[at] {
				case '\\', '-', ':', ',', '=':
					strings.write_byte(&name, '\\')
				}
				strings.write_byte(&name, family[at])
			}
		} else {
			strings.write_string(&name, "sans-serif")
		}
		if tag := for_lookup(query.languages); tag != "" {
			if language := fontconfig_language(tag, context.temp_allocator); language != "" {
				strings.write_string(&name, ":lang=")
				strings.write_string(&name, language)
			}
		}
		fmt.sbprintf(&name, ":weight=%d", fontconfig_weight(query.weight))
		if query.italic {
			strings.write_string(&name, ":slant=100")
		}
		return strings.to_string(name)
	}

	// An OpenType weight, and fontconfig's.
	@(private = "file", rodata)
	weight_scale := [?][2]u16 {
		{100, 0},
		{200, 40},
		{300, 50},
		{350, 55},
		{380, 75},
		{400, 80},
		{500, 100},
		{600, 180},
		{700, 200},
		{800, 205},
		{900, 210},
	}

	// An OpenType weight on fontconfig's scale, as `FcWeightFromOpenType` converts
	// it: between the weights both name, in proportion.
	@(private, require_results)
	fontconfig_weight :: proc(weight: u16) -> u16 {
		opentype := clamp(weight, 100, 900)
		upper := 0
		for weight_scale[upper][0] < opentype {
			upper += 1
		}
		high := weight_scale[upper]
		if upper == 0 || high[0] == opentype {
			return high[1]
		}
		low := weight_scale[upper - 1]
		return low[1] + (high[1] - low[1]) * (opentype - low[0]) / (high[0] - low[0])
	}

	// A BCP 47 tag as fontconfig names its language: lowercase, with a region and
	// nothing fontconfig's names can't hold. Chinese, in any of its languages, is
	// one of fontconfig's Chinese orthographies, which a region names: `zh-Hant` is
	// `zh-tw`, `yue` is `zh-hk`. Returns memory from `allocator`.
	@(private, require_results)
	fontconfig_language :: proc(tag: string, allocator := context.allocator) -> string {
		if likely, ok := maximized(tag, context.temp_allocator); ok {
			if chinese := chinese_orthography(likely); chinese != "" {
				return strings.clone(chinese, allocator)
			}
		}
		subtags := subtags_of(tag)
		language := strings.builder_make(allocator)
		for part, i in ([?]string{subtags.language, subtags.region}) {
			if i > 0 && part != "" {
				strings.write_byte(&language, '-')
			}
			for at in 0 ..< len(part) {
				switch letter := part[at]; letter {
				case 'A' ..= 'Z':
					strings.write_byte(&language, letter + 0x20)
				case 'a' ..= 'z', '0' ..= '9':
					strings.write_byte(&language, letter)
				}
			}
		}
		return strings.to_string(language)
	}

	// The Chinese orthography of fontconfig's that a tag with its likely subtags
	// writes: traditional characters as Hong Kong, Macau or else Taiwan writes
	// them, or simplified as Singapore or else China does. "" for a tag in another
	// script. Static memory.
	@(private = "file", require_results)
	chinese_orthography :: proc(likely: string) -> string {
		subtags := subtags_of(likely)
		if support.eq_ignore_ascii_case(subtags.script, "Hant") {
			switch {
			case support.eq_ignore_ascii_case(subtags.region, "HK"):
				return "zh-hk"
			case support.eq_ignore_ascii_case(subtags.region, "MO"):
				return "zh-mo"
			}
			return "zh-tw"
		}
		if support.eq_ignore_ascii_case(subtags.script, "Hans") {
			return "zh-sg" if support.eq_ignore_ascii_case(subtags.region, "SG") else "zh-cn"
		}
		return ""
	}
}
