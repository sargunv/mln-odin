#+test
#+private file
package mln_builtins

import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import "mln:support/testkit"

// The options of a section in Open Sans at its own size. Free it with
// `mln_engine.section_options_destroy`.
open_sans :: proc(font: mln_engine.Glyph_Font) -> mln_engine.Section_Options {
	font_stack := make(mln_engine.Font_Stack)
	append(&font_stack, strings.clone("Open Sans"))
	return mln_engine.section_options_make(1.0, font_stack, font, nil)
}

@(test)
layers__symbol__layout__shaping__tests__vertical_runs_keeps_system_shaped_upright_clusters_upright :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	text := mln_engine.tagged_string_default()
	defer mln_engine.tagged_string_destroy(&text)
	pbf := open_sans(mln_engine.Glyph_Font_Font_PBF)
	defer mln_engine.section_options_destroy(&pbf)
	system := open_sans(mln_engine.GLYPH_FONT_SYSTEM)
	defer mln_engine.section_options_destroy(&system)
	mln_engine.tagged_string_add_text_section(&text, {'東', '京'}, mln_engine.section_options_clone(&pbf))
	mln_engine.tagged_string_add_text_section(&text, {'か', '\u3099'}, mln_engine.section_options_clone(&system))
	mln_engine.tagged_string_add_text_section(&text, {'a'}, mln_engine.section_options_clone(&pbf))
	mln_engine.tagged_string_add_text_section(&text, {'क', '\u093F'}, mln_engine.section_options_clone(&system))
	mln_engine.tagged_string_add_text_section(&text, {'e', '\u0301'}, mln_engine.section_options_clone(&system))

	is_text :: proc(i: int, _: ^testing.T) -> bool {return true}
	expect_runs :: proc(
		t: ^testing.T,
		text: ^mln_engine.Tagged_String,
		upright: []bool,
		expected: []Vertical_Runs_Result,
		loc := #caller_location,
	) {
		runs := vertical_runs(text, upright)
		defer delete(runs, context.allocator)
		testing.expectf(t, slice.equal(runs, expected), "%v != %v", runs, expected, loc = loc)
	}

	line_upright := mln_engine.upright_characters(text.styled_text.text[:], false, is_text, t)
	defer delete(line_upright)
	expect_runs(
		t,
		&text,
		line_upright[:],
		{
			{{0, 2}, 0, .Horizontal},
			{{2, 4}, 1, .Upright},
			{{4, 5}, 2, .Horizontal},
			{{5, 7}, 3, .Horizontal},
			{{7, 9}, 4, .Horizontal},
		},
	)
	poi_upright := mln_engine.upright_characters(text.styled_text.text[:], true, is_text, t)
	defer delete(poi_upright)
	expect_runs(
		t,
		&text,
		poi_upright[:],
		{
			{{0, 2}, 0, .Horizontal},
			{{2, 4}, 1, .Upright},
			{{4, 5}, 2, .Horizontal},
			{{5, 7}, 3, .Horizontal},
			{{7, 9}, 4, .Upright},
		},
	)
}
