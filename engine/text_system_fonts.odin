package mln_engine

// feature: system-fonts
@(require) import "base:runtime"
// feature: system-fonts
@(require) import "core:sync"
// feature: system-fonts
@(require) import "core:unicode/utf8"

// feature: system-fonts
@(require) import mln_style "mln:style"
// feature: system-fonts
@(require) import "mln:support"

// The system's fonts, for the text that a style's own fonts leave to them:
// - `font_face`: the system's fonts as a map's fallback face
//   (`font_face_system`), which the map shapes text with: in a style with
//   glyph PBFs, any text outside the scripts PBFs can draw unshaped
//   (`mln_style.char_in_supported_script`); in a style without, all the text
//   the style's font faces don't draw.
// - `System_Fonts`: the `Font_Chooser` that chooses the font of each
//   character of a label, for that shaping, and for the glyph of any other
//   character, one at a time: a glyph a style's PBFs lack, or a CJK
//   character. It is the first font that the label's font stack names that
//   the system has and that has the character, else the font the system
//   picks for it, at the weight and style that the stack's names imply. The
//   chosen font is a `font_face_device` that holds its file, which the map
//   loads as it loads a style's font faces.
//
// It asks the platform's font matcher, for the user's preferred languages:
// CoreText on Apple's platforms. Without one, it finds no fonts. The other
// platforms' matchers (fontconfig, `AFontMatcher`, OpenHarmony's native drawing
// library and DirectWrite) aren't used.
//
// The matcher loads once per process, on a thread of its own (`prefetch`),
// and each font the first time a map needs it, off the render thread. A
// font's file is memory-mapped when it is first chosen, and a CoreText font's
// tables are copied into a file then, but for outlines in Apple's `hvgl`
// format, which CoreText draws.

when FEATURE_SYSTEM_FONTS {
	// Done once `prefetch` asked for the thread.
	@(private = "file")
	prefetch_started: sync.Once

	// Starts loading the platform's font matcher on a thread of its own, unless
	// that has started, so that the first map that needs it waits less.
	prefetch :: proc() {
		sync.once_do(
			&prefetch_started,
			proc() {
				allocator := support.process_allocator()
				work := support.job_from_proc(proc() {
						_ = system()
					})
				// Without a thread, the first `font_face` or lookup loads it.
				thread, _ := builder_spawn(builder("system fonts"), work, allocator)
				join_handle_destroy(&thread)
			},
		)
	}

	// The system's fonts as a map's fallback face
	// (`map_set_fallback_font_face_list`); `ok` is false without a font matcher. Returns
	// memory from `allocator`; free it with `font_face_destroy`.
	@(require_results)
	font_face :: proc(allocator := context.allocator) -> (face: Font_Face, ok: bool) {
		if system().fonts == nil {
			return
		}
		ranges := make([dynamic]mln_style.Font_Face_Range, 0, 1, allocator)
		append(&ranges, mln_style.Font_Face_Range{0, u32(utf8.MAX_RUNE)})
		return font_face_system(ranges, allocator), true
	}

	// What to look a font up for. It borrows what it points at: valid for the
	// lookup.
	@(private)
	Query :: struct {
		// The font's full name, as a `text-font` names it: "Open Sans Bold".
		// CoreText looks up fonts by it.
		name:      Maybe(string),
		// The family to prefer, "Open Sans", or nil for the system's sans
		// serif.
		family:    Maybe(string),
		// A character the font has to have.
		probe:     rune,
		// The languages of the text, most preferred first, of which the first
		// that writes CJK ideographs chooses between the fonts of Chinese,
		// Japanese and Korean. A matcher that takes a list, as CoreText's
		// does, gets them all and makes that choice itself. Empty to leave the
		// choice to the platform.
		languages: []string,
		// The OpenType weight to prefer.
		weight:    u16,
		italic:    bool,
	}

	// The process's fonts, and the user's languages. Crosses threads.
	@(private)
	System :: struct {
		mutex:     sync.Mutex,
		// The platform's font matcher and the fonts found with it, if it has
		// one. One lock, so that a lookup and what it finds stay together.
		// Whether it is nil never changes, so `fonts != nil` needs no lock.
		fonts:     Maybe(Fonts), // guarded by mutex. Owned.
		// The user's preferred languages, most preferred first.
		preferred: [dynamic]string, // Owned, with its strings.
		allocator: runtime.Allocator,
	}

	// What `system` hands out.
	@(private = "file")
	loaded: struct {
		once:   sync.Once, // makes `system`, from `support.process_allocator()`
		system: System,
	}

	// The system's fonts, loaded the first time. Borrowed: valid for the process.
	@(private, require_results)
	system :: proc() -> ^System {
		sync.once_do(&loaded.once, proc() {
			allocator := support.process_allocator()
			loaded.system = {
				allocator = allocator,
			}
			if finder, ok := finder_make(allocator); ok {
				loaded.system.fonts = fonts_make(finder, allocator)
			}
			loaded.system.preferred = preferred(allocator)
		})
		return &loaded.system
	}

	// The platform's way to find fonts, which only Apple's platforms have.
	@(private)
	Finder :: Core_Text

	// Whether `finder_make` has a font matcher on this system.
	HAS_FONT_MATCHER :: ODIN_OS == .Darwin

	// The platform's font matcher; `ok` is false where it has none. Made in
	// `allocator`; the process's `System` keeps it for good.
	@(private, require_results)
	finder_make :: proc(allocator := context.allocator) -> (finder: Finder, ok: bool) {
		when HAS_FONT_MATCHER {
			return core_text_default(allocator), true
		} else {
			return
		}
	}

	// The fonts that belong to `query.family`, if the system has it, with
	// their family names and the effective weight to draw at. Returns memory
	// from `allocator`; free it with `core_text_candidates_results_destroy`.
	@(private, require_results)
	finder_named :: proc(
		self: ^Finder,
		query: ^Query,
		allocator := context.allocator,
	) -> (
		candidates: [dynamic]Core_Text_Candidates_Result,
		weight: u16,
	) {
		query_ := resolved(query)
		candidates, weight = finder_picked(self, &query_, allocator)
		// A generic name that the platform's matcher knows names
		// whichever family the matcher picks for it.
		if family, ok := query_.family.?; ok && !is_generic(family) {
			kept := 0
			for &candidate in candidates {
				if support.eq_ignore_ascii_case(candidate.family, family) {
					candidates[kept] = candidate
					kept += 1
				} else {
					core_text_candidates_result_destroy(&candidate, allocator)
				}
			}
			resize(&candidates, kept)
		}
		return candidates, weight
	}

	// The fonts that may draw `query`'s character, best first, with their
	// family names and the effective weight to draw at. Some may lack it.
	// Returns memory from `allocator`; free it with
	// `core_text_candidates_results_destroy`.
	@(private, require_results)
	finder_picked :: proc(
		self: ^Finder,
		query: ^Query,
		allocator := context.allocator,
	) -> (
		candidates: [dynamic]Core_Text_Candidates_Result,
		weight: u16,
	) {
		query_ := resolved(query)
		return core_text_candidates(self, &query_, allocator), query.weight
	}

	// Frees the family name, which is from `allocator`, and the source.
	@(private = "file")
	core_text_candidates_result_destroy :: proc(
		candidate: ^Core_Text_Candidates_Result,
		allocator: runtime.Allocator,
	) {
		delete(candidate.family, allocator)
		system_fonts_source_destroy(&candidate.source)
		candidate^ = {}
	}

	// Frees each family name, made in the list's allocator, and each source,
	// then the list.
	@(private)
	core_text_candidates_results_destroy :: proc(candidates: ^[dynamic]Core_Text_Candidates_Result) {
		support.destroy_all(candidates[:], core_text_candidates_result_destroy, candidates.allocator)
		delete(candidates^)
		candidates^ = {}
	}
}
