#+build !darwin
package mln_engine

// The stub for platforms without CoreText.

// feature: system-fonts
@(require) import "base:runtime"

// feature: system-fonts
@(require) import "mln:support"
// feature: system-fonts
@(require) import read_fonts "mln:third_party/read_fonts"

// No platform but Apple's has a font matcher: `finder_make` returns nil there,
// so nothing makes a `Font` or asks a `Core_Text` for one.

when FEATURE_SYSTEM_FONTS {
	// A font that no platform but Apple's has.
	@(private)
	Font :: struct {
		name:      string, // Owned.
		allocator: runtime.Allocator,
	}

	@(private, require_results)
	font_clone :: proc(self: ^Font, allocator := context.allocator) -> Font {
		return {}
	}

	@(private)
	font_destroy :: proc(self: ^Font) {}

	@(private, require_results)
	font_equal :: proc(a, b: ^Font) -> bool {
		return a.name == b.name
	}

	@(private, require_results)
	font_tables :: proc(self: ^Font, tags: [][4]u8, allocator := context.allocator) -> [dynamic]Sfnt_Table {
		return {}
	}

	@(private, require_results)
	font_file :: proc(self: ^Font, allocator := context.allocator) -> [dynamic]u8 {
		return {}
	}

	@(private, require_results)
	font_has_core_text_outlines :: proc(self: ^Font) -> bool {
		return false
	}

	// Outlines that no platform but Apple's has.
	@(private)
	Outlines :: struct {}

	@(private, require_results)
	outlines_make :: proc(font: ^Font, weight: Maybe(f32)) -> Outlines {
		return {}
	}

	@(private, require_results)
	outlines_clone :: proc(self: ^Outlines) -> Outlines {
		return {}
	}

	@(private)
	outlines_destroy :: proc(self: ^Outlines) {}

	@(private, require_results)
	outlines_has_glyph :: proc(self: ^Outlines, glyph: u16) -> bool {
		return false
	}

	@(private)
	outlines_draw :: proc(self: ^Outlines, glyph: u16, sink: ^read_fonts.Path_Sink) -> bool {
		return false
	}

	// A font matcher that finds nothing.
	@(private)
	Core_Text :: struct {}

	@(private, require_results)
	core_text_default :: proc(allocator := context.allocator) -> Core_Text {
		return {}
	}

	@(private)
	core_text_destroy :: proc(self: ^Core_Text) {}

	// A font that may draw a character, and its family name.
	@(private)
	Core_Text_Candidates_Result :: struct {
		family: string, // Owned.
		source: System_Fonts_Source, // Owned.
	}

	@(private, require_results)
	core_text_candidates :: proc(
		self: ^Core_Text,
		query: ^Query,
		allocator := context.allocator,
	) -> [dynamic]Core_Text_Candidates_Result {
		return make([dynamic]Core_Text_Candidates_Result, allocator)
	}

	// No languages: only Apple's platforms are asked for the user's.
	@(private, require_results)
	sys_locale_get_locales :: proc(allocator := context.allocator) -> [dynamic]string {
		return make([dynamic]string, allocator)
	}
}
