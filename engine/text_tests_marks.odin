#+test
#+private file
package mln_engine

@(require) import "core:slice" // feature: font-face-shaper
@(require) import "core:testing" // feature: font-face-shaper
@(require) import "core:unicode/utf8" // feature: font-face-shaper

@(require) import "mln:support" // feature: font-face-shaper
@(require) import "mln:support/testkit" // feature: font-face-shaper

// Marks in a font without mark positioning of its own. The fixture is Noto
// Mono, which has no GPOS table, subset to "u", "ü", U+0301 COMBINING ACUTE
// ACCENT and U+0308 COMBINING DIAERESIS by fontTools (`fonttools subset
// NotoMono-Regular.ttf --text=uǘ̈ --layout-features='*'
// --name-IDs='*'`).

when FEATURE_FONT_FACE_SHAPER {
	UNPOSITIONED_MARKS :: #load("../upstream/crates/core/engine/tests/fixtures/unpositioned-marks.ttf")

	// The rows each glyph of `text` inks where the shaper puts it, as
	// `{bottom, top}` in pixels at 24 px, up from a common line. In temp memory.
	inked_rows :: proc(text: string) -> [][2]f32 {
		shaper := shaper_create(Glyph_Font(1), font_data_from_dynamic(slice.clone_to_dynamic(UNPOSITIONED_MARKS)))
		defer support.arc_release(shaper)
		text_ := utf8.string_to_runes(text, context.temp_allocator)
		shaped := shaped_text_default()
		defer shaped_text_destroy(&shaped)
		shaper_shape(shaper, text_, .Left_To_Right, nil, &shaped)
		border := f32(GLYPH_BORDER_SIZE)
		rows := make([dynamic][2]f32, 0, len(shaped.glyphs), context.temp_allocator)
		for placed in shaped.glyphs {
			glyph := shaper_atlas_glyph(shaper, placed.id, DEFAULT_COLOR_SCALE)
			defer glyph_destroy(&glyph)
			// The bitmap has a border on each side, and y offsets grow down.
			top := glyph.metrics.top - border - placed.adjust.y_offset
			append(&rows, [2]f32{top - (f32(glyph.metrics.height) - 2.0 * border), top})
		}
		return rows[:]
	}

	@(test)
	text__tests__marks__a_mark_stacks_above_its_base_and_the_marks_before_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		// "u" and U+0308 compose to "ü", which the acute accent goes above.
		rows := inked_rows("u\u0308\u0301")
		if !testing.expectf(t, len(rows) == 2, "expected a base and a mark, got %v", rows) {
			return
		}
		base, acute := rows[0], rows[1]
		testing.expectf(t, acute[0] >= base[1], "the acute accent at %v overlaps \"ü\" at %v", acute, base)
	}
}
