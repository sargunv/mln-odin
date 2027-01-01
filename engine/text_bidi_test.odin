#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import unicode_bidi "mln:third_party/unicode_bidi"

// The characters of `s`. The caller frees them.
u :: proc(s: string) -> [dynamic]rune {
	out := make([dynamic]rune)
	for c_ in s {
		append(&out, c_)
	}
	return out
}

// The lines of `text` between `breaks`, in temp memory.
lines_of :: proc(text: []rune, breaks: []int) -> [dynamic][]rune {
	set := mln_style.sorted_set_from_slice(breaks, nil, allocator = context.temp_allocator)
	lines := reorder_lines(text, &set)
	out := make([dynamic][]rune, context.temp_allocator)
	for range in lines.ranges {
		append(&out, lines.text[range.start:range.end])
	}
	return out
}

// `lines_of` with styles. The caller frees the lines and the list.
styled_lines_of :: proc(input: ^Styled_Text, breaks: []int, bidi_text: []rune, block_styles: []bool) -> []Styled_Text {
	set := mln_style.sorted_set_from_slice(breaks, nil, allocator = context.temp_allocator)
	lines := reorder_styled_lines(input.text[:], input.styles[:], &set, bidi_text, block_styles)
	out := make([]Styled_Text, len(lines.ranges))
	for range, i in lines.ranges {
		out[i] = {
			text   = slice.clone_to_dynamic(lines.text[range.start:range.end]),
			styles = slice.clone_to_dynamic(lines.styles[range.start:range.end]),
		}
	}
	return out
}

// Takes ownership of `text` and copies `styles`. The caller frees the result
// with `styled_text_destroy`.
styled :: proc(text: [dynamic]rune, styles: []Section_Index) -> Styled_Text {
	return {text = text, styles = slice.clone_to_dynamic(styles)}
}

// Expects `lines` to equal `expected` and frees both.
expect_styled_lines :: proc(t: ^testing.T, lines: []Styled_Text, expected: []Styled_Text, loc := #caller_location) {
	lines := lines
	defer {
		support.destroy_all(lines[:], styled_text_destroy)
		delete(lines, context.allocator)
		support.destroy_all(expected[:], styled_text_destroy)
	}
	equal := len(lines) == len(expected)
	if equal {
		for &line, i in lines {
			equal &&= styled_text_equal(&line, &expected[i])
		}
	}
	testing.expectf(t, equal, "%v != %v", lines, expected, loc = loc)
}

LIBRARY :: "مكتبة الإسكندرية\u200E\u200E Maktabat al-Iskandarīyah"

@(test)
text__bidi__tests__lines_come_out_in_visual_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		text:   string,
		breaks: []int,
		lines:  []string,
	}
	cases := [5]Case {
		{"سلام۳۹", {}, {"۳۹ﻡﻼﺳ"}},
		{LIBRARY, {}, {" Maktabat al-Iskandarīyahﺔﻳﺭﺪﻨﻜﺳﻹﺍ ﺔﺒﺘﻜﻣ"}},
		{LIBRARY, {18, 30}, {" ﺔﻳﺭﺪﻨﻜﺳﻹﺍ ﺔﺒﺘﻜﻣ", "Maktabat al-", "Iskandarīyah"}},
		// Line breaks count characters, whatever their length in UTF-8.
		{"é😀ab\nש😀", {2}, {"é😀", "ab\n", "😀ש"}},
		// Left-to-right text stays in logical order, without its controls,
		// and CR and LF each end a paragraph.
		{"a\u200Db\u200E\u202C\u2069c\r\nd", {2}, {"a", "bc\r", "\n", "d"}},
	}
	for case_ in cases {
		text := u(case_.text)
		defer delete(text)
		lines := lines_of(shape_arabic(text[:]), case_.breaks)
		equal := len(lines) == len(case_.lines)
		if equal {
			for line, i in lines {
				expected := u(case_.lines[i])
				defer delete(expected)
				equal &&= slice.equal(line, expected[:])
			}
		}
		testing.expectf(t, equal, "%q at %v: %v != %v", case_.text, case_.breaks, lines, case_.lines)
	}
}

@(test)
text__bidi__tests__styled_lines_keep_each_character_s_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The line breaks split and interleave sections that are contiguous
	// in the input.
	library := u(LIBRARY)
	defer delete(library)
	// odinfmt: disable
	input := styled(
		slice.clone_to_dynamic(shape_arabic(library[:])),
		{
			0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 4, 5, 5, 5, 5, 6, 6, 6, 6, 6,
			6, 6, 6, 6, 6, 7, 7, 7,
		},
	)
	// odinfmt: enable
	defer styled_text_destroy(&input)
	expected := [?]Styled_Text {
		styled(u("ﺔﺒﺘﻜﻣ"), {0, 0, 0, 0, 0}),
		styled(u(" \u200E\u200Eﺔﻳﺭﺪﻨﻜﺳﻹﺍ "), {2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1}),
		styled(u("Maktabat al-"), {2, 3, 3, 3, 3, 3, 4, 5, 5, 5, 5, 6}),
		styled(u("Iskandarīyah"), {6, 6, 6, 6, 6, 6, 6, 6, 6, 7, 7, 7}),
	}
	expect_styled_lines(t, styled_lines_of(&input, {5, 18, 30}, input.text[:], nil), expected[:])

	// Left-to-right lines keep their controls.
	ltr_input := styled(u("a\u200Db\u202Cc\nd"), {0, 0, 1, 1, 1, 1, 2})
	defer styled_text_destroy(&ltr_input)
	ltr_expected := [?]Styled_Text {
		styled(u("a\u200D"), {0, 0}),
		styled(u("b\u202Cc\n"), {1, 1, 1, 1}),
		styled(u("d"), {2}),
	}
	expect_styled_lines(t, styled_lines_of(&ltr_input, {2}, ltr_input.text[:], nil), ltr_expected[:])
}

@(test)
text__bidi__tests__visual_runs_come_left_to_right_each_in_logical_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	Run :: struct {
		text:          string,
		right_to_left: bool,
	}
	Case :: struct {
		text: string,
		runs: []Run,
	}
	cases := [?]Case {
		{"Erbil هەولێر", {{"Erbil ", false}, {"هەولێر", true}}},
		{"هەولێر Erbil", {{"Erbil", false}, {"هەولێر ", true}}},
		{"a😀 שלום x", {{"a😀 ", false}, {"שלום", true}, {" x", false}}},
		{"a\u200E\u2069b\r\nc", {{"a\u200E\u2069b\r", false}, {"\n", false}, {"c", false}}},
	}
	for case_ in cases {
		text := u(case_.text)
		defer delete(text)
		runs := visual_runs(text[:])
		defer {
			support.destroy_all(runs[:], bi_di_run_destroy)
			delete(runs, context.allocator)
		}
		equal := len(runs) == len(case_.runs)
		if equal {
			for run, i in runs {
				expected := u(case_.runs[i].text)
				defer delete(expected)
				equal &&= slice.equal(run.text[:], expected[:]) && run.rtl == case_.runs[i].right_to_left
			}
		}
		testing.expectf(t, equal, "%q: %v != %v", case_.text, runs, case_.runs)
	}
}

@(test)
text__bidi__tests__blocks_keep_their_order_in_right_to_left_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	// "XY" stands for glyphs that a shaper already laid out right to
	// left. Bidi sees them as Hebrew letters, and moves them without
	// reversing them.
	input := styled(u("XY Erbil"), {0, 0, 1, 1, 1, 1, 1, 1})
	defer styled_text_destroy(&input)
	bidi_text := u("אא Erbil")
	defer delete(bidi_text)
	lines := styled_lines_of(&input, {}, bidi_text[:], {true, false})
	expected := [?]Styled_Text{styled(u("Erbil XY"), {1, 1, 1, 1, 1, 1, 0, 0})}
	expect_styled_lines(t, lines, expected[:])
}

@(test)
text__bidi__tests__block_at_the_start_of_a_run_takes_only_its_own_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The run "-XY" reads right to left, and its first character, "-",
	// is not part of the block.
	input := styled(u("-XY"), {0, 1, 1})
	defer styled_text_destroy(&input)
	bidi_text := u("-אא")
	defer delete(bidi_text)
	lines := styled_lines_of(&input, {}, bidi_text[:], {false, true})
	expected := [?]Styled_Text{styled(u("XY-"), {1, 1, 0})}
	expect_styled_lines(t, lines, expected[:])
}

@(test)
text__bidi__tests__ascii_fast_path_matches_unicode_bidi_classes :: proc(t: ^testing.T) {
	testkit.begin(t)
	for c_ in rune(0) ..= 127 {
		expected := Ltr_Scan {
			pure_ltr      = true,
			has_separator = unicode_bidi.bidi_class(c_) == .B,
		}
		testing.expectf(t, scan_ltr({c_}) == expected, "U+%04X", u32(c_))
	}
}

@(test)
text__bidi__tests__starts_right_to_left_at_the_first_strong_character :: proc(t: ^testing.T) {
	testkit.begin(t)
	starts :: proc(s: string) -> bool {
		text := u(s)
		defer delete(text)
		return starts_right_to_left(text[:])
	}
	testing.expect(t, !starts("1 abc שלום"))
	testing.expect(t, starts("1 שלום abc"))
	testing.expect(t, starts("(سلام)"))
	// A supplementary letter (Adlam).
	testing.expect(t, starts("\U0001E900"))
	testing.expect(t, !starts("123 !?"))
}

@(test)
text__bidi__tests__runs_are_written_without_controls_and_rtl_runs_reversed_and_mirrored :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		run:           string,
		right_to_left: bool,
		written:       string,
	}
	cases := [?]Case {
		{"א<ב(ג", true, "ג)ב>א"},
		{"א\U0001E900ב", true, "ב\U0001E900א"},
		{"«≤a»", true, "«a≥»"},
		{"a\u200Db\u202Ac\u2069(\u200F", false, "abc("},
	}
	for case_ in cases {
		run := u(case_.run)
		defer delete(run)
		expected := u(case_.written)
		defer delete(expected)
		out := make([dynamic]rune)
		defer delete(out)
		write_run(run[:], case_.right_to_left, &out)
		testing.expectf(t, slice.equal(out[:], expected[:]), "%q: %v != %v", case_.run, out, expected)
	}
}

@(test)
text__bidi__tests__mirroring_table_is_sorted_and_symmetric :: proc(t: ^testing.T) {
	testkit.begin(t)
	sorted := true
	for i in 0 ..< len(bidi_mirroring_glyph) - 1 {
		sorted &&= bidi_mirroring_glyph[i].char < bidi_mirroring_glyph[i + 1].char
	}
	testing.expect(t, sorted)
	for entry in bidi_mirroring_glyph {
		from, to := rune(entry.char), rune(entry.glyph)
		testing.expectf(t, mirror(to) == from, "U+%04X", u32(from))
	}
}

// The mirroring table holds BMP characters: one beyond it whose low 16 bits are
// those of a bracket (U+10028, U+0028) stays as it is.
@(test)
port__text__bidi__characters_beyond_the_bmp_are_not_mirrored :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := make([dynamic]rune)
	defer delete(out)
	write_run([]rune{'\U00010028', '('}, true, &out)
	testing.expectf(t, slice.equal(out[:], []rune{')', '\U00010028'}), "%v", out)
}

// Text without characters has no lines and no runs.
@(test)
port__text__bidi__empty_text_has_no_lines :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := lines_of(nil, {})
	testing.expect_value(t, len(lines), 0)
	runs := visual_runs(nil)
	defer delete(runs, context.allocator)
	testing.expect_value(t, len(runs), 0)
}
