/*
Package mln_third_party_unicode_bidi implements the [Unicode Bidirectional Algorithm][tr9] for
display of mixed right-to-left and left-to-right text, as the unicode-bidi crate 0.3.18 (MIT or
Apache-2.0 license) does.

## Example

	// Resolve embedding levels within the text. Pass `nil` to detect the
	// paragraph level automatically.
	info := bidi_info_make("אבגabc", nil)
	defer bidi_info_destroy(&info)

	// This paragraph has embedding level 1 because its first strong character is RTL.
	para := &info.paragraphs[0]
	assert(level_is_rtl(para.level))

	// Re-ordering is done after wrapping each paragraph into a sequence of
	// lines. For this example, a single line spans the entire paragraph.
	levels, runs, ok := bidi_info_visual_runs(&info, para, para.range)
	defer delete(levels)
	defer delete(runs)
	// runs: {6, 9} ("abc"), then {0, 6} ("אבג", displayed reversed).

The text is UTF-8, and indices into it are byte offsets. Reordering stops at the visual runs:
mirroring and combining characters are the caller's.

[tr9]: <http://www.unicode.org/reports/tr9/>
*/
package mln_third_party_unicode_bidi

import "base:runtime"
import "core:slice"
import "core:unicode/utf8"
import "mln:support"

// A run of text at one level: a range of byte offsets into the text.
Level_Run :: support.Range(int)

// The length in bytes of the character at `index`; false when `index` is out
// of range or inside a character.
@(private)
char_len_at :: proc(text: string, index: int) -> (size: int, ok: bool) {
	if index == len(text) || !support.is_char_boundary(text, index) {
		return
	}
	_, size = utf8.decode_rune_in_string(text[index:])
	return size, true
}

// Bidi information about a single paragraph
Paragraph_Info :: struct {
	// The paragraphs boundaries within the text, as byte indices.
	//
	// TODO: Shrink this to only include the starting index?
	range: support.Range(int),
	// The paragraph embedding level.
	//
	// <http://www.unicode.org/reports/tr9/#BD4>
	level: Level,
}

// Gets the length of the paragraph in the source text.
@(private)
paragraph_info_len :: proc(self: ^Paragraph_Info) -> int {
	return self.range.end - self.range.start
}

// Initial bidi information of the text.
//
// Contains the text paragraphs and `Bidi_Class` of its characters.
@(private)
Initial_Info :: struct {
	// The text
	text:             string, // Borrowed: valid until the caller frees or changes the text.
	// The `Bidi_Class` of the character at each byte in the text.
	// If a character is multiple bytes, its class will appear multiple times in the array.
	original_classes: [dynamic]Bidi_Class, // Owned.
	// The boundaries and level of each paragraph within the text.
	paragraphs:       [dynamic]Paragraph_Info, // Owned.
	allocator:        runtime.Allocator,
}

// Find the paragraphs and bidi classes in a string of text.
//
// <http://www.unicode.org/reports/tr9/#The_Paragraph_Level>
//
// Also sets the class for each First Strong Isolate initiator (FSI) to LRI or RLI if a strong
// character is found before the matching PDI.  If no strong character is found, the class will
// remain FSI, and it's up to later stages to treat these as LRI when needed.
//
// Borrows `text`; returns memory from `allocator`; free with
// `initial_info_destroy`.
@(private)
initial_info_make :: proc(
	text: string,
	default_para_level: Maybe(Level),
	allocator := context.allocator,
) -> Initial_Info {
	ext := initial_info_ext_make(text, default_para_level, allocator)
	delete(ext.flags)
	return ext.base
}

// Frees what `self` owns.
@(private)
initial_info_destroy :: proc(self: ^Initial_Info) {
	delete(self.original_classes)
	delete(self.paragraphs)
	self^ = {}
}

// `Initial_Info` with what tells whether a paragraph can skip steps.
@(private = "file")
Initial_Info_Ext :: struct {
	base:  Initial_Info, // Owned.
	// Parallel to base.paragraphs, records whether each paragraph is "pure LTR" that
	// requires no further bidi processing (i.e. there are no RTL characters or bidi
	// control codes present), and whether any bidi isolation controls are present.
	flags: [dynamic]Paragraph_Info_Flags, // Owned.
}

@(private = "file")
Paragraph_Info_Flags :: struct {
	is_pure_ltr:          bool,
	has_isolate_controls: bool,
}

// `initial_info_make`, with the flags of each paragraph.
@(private = "file")
initial_info_ext_make :: proc(
	text: string,
	default_para_level: Maybe(Level),
	allocator := context.allocator,
) -> Initial_Info_Ext {
	original_classes := make([dynamic]Bidi_Class, 0, len(text), allocator)
	paragraphs := make([dynamic]Paragraph_Info, allocator)
	flags := make([dynamic]Paragraph_Info_Flags, allocator)

	// The stack contains the starting code unit index for each nested isolate we're inside.
	isolate_stack := make([dynamic]int, context.temp_allocator)

	para_start := 0
	para_level := default_para_level
	para_flags := Paragraph_Info_Flags {
		is_pure_ltr = true,
	}

	for i := 0; i < len(text); {
		c, size := utf8.decode_rune_in_string(text[i:])
		class := bidi_class(c)

		for _ in 0 ..< size {
			append(&original_classes, class)
		}

		switch class {
		case .B:
			// P1. Split the text into separate paragraphs. The paragraph separator is kept
			// with the previous paragraph.
			para_end := i + size
			// P3. If no character is found in p2, set the paragraph level to zero.
			append(&paragraphs, Paragraph_Info{range = {para_start, para_end}, level = para_level.? or_else LTR_LEVEL})
			append(&flags, para_flags)
			// Reset state for the start of the next paragraph.
			para_start = para_end
			// TODO: Support defaulting to direction of previous paragraph
			//
			// <http://www.unicode.org/reports/tr9/#HL1>
			para_level = default_para_level
			para_flags = {
				is_pure_ltr = true,
			}
			clear(&isolate_stack)

		case .L, .R, .AL:
			if class != .L {
				para_flags.is_pure_ltr = false
			}
			if len(isolate_stack) > 0 {
				start := isolate_stack[len(isolate_stack) - 1]
				if original_classes[start] == .FSI {
					// X5c. If the first strong character between FSI and its matching
					// PDI is R or AL, treat it as RLI. Otherwise, treat it as LRI.
					slice.fill(original_classes[start:][:utf8.rune_size(FSI)], Bidi_Class.LRI if class == .L else .RLI)
				}
			} else if para_level == nil {
				// P2. Find the first character of type L, AL, or R, while skipping
				// any characters between an isolate initiator and its matching
				// PDI.
				para_level = LTR_LEVEL if class == .L else RTL_LEVEL
			}

		case .AN, .LRE, .RLE, .LRO, .RLO:
			para_flags.is_pure_ltr = false

		case .RLI, .LRI, .FSI:
			para_flags = {
				has_isolate_controls = true,
			}
			append(&isolate_stack, i)

		case .PDI:
			pop_safe(&isolate_stack)

		case .BN, .CS, .EN, .ES, .ET, .NSM, .ON, .PDF, .S, .WS:
		}
		i += size
	}

	if para_start < len(text) {
		append(&paragraphs, Paragraph_Info{range = {para_start, len(text)}, level = para_level.? or_else LTR_LEVEL})
		append(&flags, para_flags)
	}

	return {
		base = {text = text, original_classes = original_classes, paragraphs = paragraphs, allocator = allocator},
		flags = flags,
	}
}

// Bidi information of the text.
//
// The `original_classes` and `levels` arrays are indexed by byte offsets into the text.  If a
// character is multiple bytes wide, then its class and level will appear multiple times in these
// arrays.
Bidi_Info :: struct {
	// The text
	text:             string, // Borrowed: valid until the caller frees or changes the text.
	// The `Bidi_Class` of the character at each byte in the text.
	original_classes: [dynamic]Bidi_Class, // Owned.
	// The directional embedding level of each byte in the text.
	levels:           [dynamic]Level, // Owned.
	// The boundaries and paragraph embedding level of each paragraph within the text.
	//
	// TODO: Use SmallVec or similar to avoid overhead when there are only one or two paragraphs?
	// Or just don't include the first paragraph, which always starts at 0?
	paragraphs:       [dynamic]Paragraph_Info, // Owned.
	allocator:        runtime.Allocator,
}

// Split the text into paragraphs and determine the bidi embedding levels for each paragraph.
//
// TODO: In early steps, check for special cases that allow later steps to be skipped. like
// text that is entirely LTR.  See the `nsBidi` class from Gecko for comparison.
//
// TODO: Support auto-RTL base direction
//
// `default_para_level` nil detects each paragraph's level from its text. Borrows
// `text`; returns memory from `allocator`; free with `bidi_info_destroy`.
bidi_info_make :: proc(text: string, default_para_level: Maybe(Level), allocator := context.allocator) -> Bidi_Info {
	ext := initial_info_ext_make(text, default_para_level, allocator)
	base := ext.base
	defer delete(ext.flags)

	levels := make([dynamic]Level, 0, len(text), allocator)
	processing_classes := slice.clone(base.original_classes[:], allocator)
	defer delete(processing_classes, allocator)

	for &para, i in base.paragraphs {
		compute_bidi_info_for_para(
			&para,
			ext.flags[i],
			text[para.range.start:para.range.end],
			base.original_classes[para.range.start:para.range.end],
			processing_classes,
			&levels,
		)
	}

	return {
		text = text,
		original_classes = base.original_classes,
		paragraphs = base.paragraphs,
		levels = levels,
		allocator = allocator,
	}
}

// Frees what `self` owns.
bidi_info_destroy :: proc(self: ^Bidi_Info) {
	delete(self.original_classes)
	delete(self.levels)
	delete(self.paragraphs)
	self^ = {}
}

// Produce the levels for this paragraph as needed for reordering, one level per *byte*
// in the paragraph. The result includes bytes that are not included
// in the `line`, but will not adjust them.
//
// This runs [Rule L1].
//
// [Rule L1]: https://www.unicode.org/reports/tr9/#L1
//
// Returns memory from `allocator`. `ok` is false, and nothing is returned,
// when `line` does not lie in the text on character boundaries.
@(private)
bidi_info_reordered_levels :: proc(
	self: ^Bidi_Info,
	para: ^Paragraph_Info,
	line: support.Range(int),
	allocator := context.allocator,
) -> (
	levels: [dynamic]Level,
	ok: bool,
) {
	if line.start > line.end ||
	   line.end > len(self.levels) ||
	   line.end > len(self.original_classes) ||
	   !support.is_char_boundary(self.text, line.start) ||
	   !support.is_char_boundary(self.text, line.end) {
		return nil, false
	}

	levels = slice.clone_to_dynamic(self.levels[:], allocator)
	reorder_levels(
		self.original_classes[line.start:line.end],
		levels[line.start:line.end],
		self.text[line.start:line.end],
		para.level,
	)
	return levels, true
}

// Find the level runs within a line and return them in visual order.
//
// `line` is a range of bytes indices within `levels`.
//
// The first return value is the levels used by the reordering algorithm,
// i.e. the result of [Rule L1]. The second return value is the level runs,
// the result of [Rule L2], showing the visual order that each level run (a run of text with the
// same level) should be displayed. Within each run, the display order can be checked
// against the levels.
//
// This does not handle [Rule L3] (combining characters) or [Rule L4] (mirroring),
// as that should be handled by the engine using this API.
//
// <http://www.unicode.org/reports/tr9/#Reordering_Resolved_Levels>
//
// [Rule L1]: https://www.unicode.org/reports/tr9/#L1
// [Rule L2]: https://www.unicode.org/reports/tr9/#L2
// [Rule L3]: https://www.unicode.org/reports/tr9/#L3
// [Rule L4]: https://www.unicode.org/reports/tr9/#L4
//
// Returns memory from `allocator`; free both with `delete`. `ok` is false,
// and nothing is returned, when `line` does not lie in the text on character
// boundaries, starts at the text's end, or holds only levels of 126.
bidi_info_visual_runs :: proc(
	self: ^Bidi_Info,
	para: ^Paragraph_Info,
	line: support.Range(int),
	allocator := context.allocator,
) -> (
	levels: [dynamic]Level,
	runs: [dynamic]Level_Run,
	ok: bool,
) {
	if line.start == len(self.levels) {
		return
	}
	line_levels := bidi_info_reordered_levels(self, para, line, allocator) or_return

	// Find consecutive level runs.
	level_runs := make([dynamic]Level_Run, allocator)
	defer if !ok {
		delete(line_levels)
		delete(level_runs)
	}
	start := line.start
	run_level := line_levels[start]
	min_level := run_level
	max_level := run_level

	for i in start + 1 ..< line.end {
		new_level := line_levels[i]
		if new_level != run_level {
			// End of the previous run, start of a new one.
			append(&level_runs, Level_Run{start, i})
			start = i
			run_level = new_level
			min_level = min(run_level, min_level)
			max_level = max(run_level, max_level)
		}
	}
	append(&level_runs, Level_Run{start, line.end})

	// Re-order the odd runs.
	// <http://www.unicode.org/reports/tr9/#L2>

	// Stop at the lowest *odd* level.
	lowest, err := level_lowest_ge_rtl(min_level)
	if err != .None {
		return
	}
	// This loop goes through contiguous chunks of level runs that have a level
	// ≥ max_level and reverses their contents, reducing max_level by 1 each time.
	for max_level >= lowest {
		// Look for the start of a sequence of consecutive runs of max_level or higher.
		seq_start := 0
		for seq_start < len(level_runs) {
			if line_levels[level_runs[seq_start].start] < max_level {
				seq_start += 1
				continue
			}

			// Found the start of a sequence. Now find the end.
			seq_end := seq_start + 1
			for seq_end < len(level_runs) && line_levels[level_runs[seq_end].start] >= max_level {
				seq_end += 1
			}
			// Reverse the runs within this sequence.
			slice.reverse(level_runs[seq_start:seq_end])

			seq_start = seq_end
		}
		// `lowest` is at least 1, so this can't pass below 0.
		level_lower(&max_level, 1)
	}
	return line_levels, level_runs, true
}

// Appends the levels of one paragraph to `levels`. `text` and
// `original_classes` are the paragraph's, `processing_classes` the whole
// text's.
@(private = "file")
compute_bidi_info_for_para :: proc(
	para: ^Paragraph_Info,
	flags: Paragraph_Info_Flags,
	text: string,
	original_classes: []Bidi_Class,
	processing_classes: []Bidi_Class,
	levels: ^[dynamic]Level,
) {
	resize(levels, para.range.end)
	para_levels := levels[para.range.start:]
	slice.fill(para_levels, para.level)
	if para.level == LTR_LEVEL && flags.is_pure_ltr {
		return
	}

	para_processing_classes := processing_classes[para.range.start:para.range.end]

	// `compute` and `resolve_levels` fail only on slices of different lengths,
	// which the slicing above rules out, or on a level past the maximum, which
	// the explicit stage's levels never reach.
	level_runs, _ := compute(text, para.level, original_classes, para_levels, para_processing_classes)
	sequences := isolating_run_sequences(
		para.level,
		original_classes,
		para_levels,
		level_runs[:],
		flags.has_isolate_controls,
		context.temp_allocator,
	)
	for &sequence in sequences {
		resolve_weak(text, &sequence, para_processing_classes)
		resolve_neutral(text, &sequence, para_levels, original_classes, para_processing_classes)
	}

	_, _ = resolve_levels(para_processing_classes, para_levels)

	assign_levels_to_removed_chars(para.level, original_classes, para_levels)
}

// Runs [Rule L1] on the levels of a line.
//
// [Rule L1]: https://www.unicode.org/reports/tr9/#L1
@(private = "file")
reorder_levels :: proc(line_classes: []Bidi_Class, line_levels: []Level, line_text: string, para_level: Level) {
	// Reset some whitespace chars to paragraph level.
	// <http://www.unicode.org/reports/tr9/#L1>
	reset_from: Maybe(int) = 0
	prev_level := para_level
	it := Utf8_Index_Len_Iter {
		text = line_text,
	}
	for i, size in utf8_index_len_iter_next(&it) {
		switch line_classes[i] {
		// Segment separator, Paragraph separator
		case .B, .S:
			slice.fill(line_levels[reset_from.? or_else i:i + size], para_level)
			reset_from = nil
		// Whitespace, isolate formatting
		case .WS, .FSI, .LRI, .RLI, .PDI:
			if reset_from == nil {
				reset_from = i
			}
		// <https://www.unicode.org/reports/tr9/#Retaining_Explicit_Formatting_Characters>
		// same as above + set the level
		case .RLE, .LRE, .RLO, .LRO, .PDF, .BN:
			if reset_from == nil {
				reset_from = i
			}
			// also set the level to previous
			slice.fill(line_levels[i:i + size], prev_level)
		case .AL, .AN, .CS, .EN, .ES, .ET, .L, .NSM, .ON, .R:
			reset_from = nil
		}
		prev_level = line_levels[i]
	}
	if from, ok := reset_from.?; ok {
		slice.fill(line_levels[from:], para_level)
	}
}

// Assign levels to characters removed by rule X9.
//
// The levels assigned to these characters are not specified by the algorithm.  This function
// assigns each one the level of the previous character, to avoid breaking level runs.
@(private = "file")
assign_levels_to_removed_chars :: proc(para_level: Level, classes: []Bidi_Class, levels: []Level) {
	for &level, i in levels {
		if removed_by_x9(classes[i]) {
			level = levels[i - 1] if i > 0 else para_level
		}
	}
}

// The index and the length in bytes of each character of a text.
@(private)
Utf8_Index_Len_Iter :: struct {
	text:   string, // Borrowed: valid until the iteration ends.
	offset: int, // Of the next character.
}

// The next character's (index, length); false at the text's end.
@(private)
utf8_index_len_iter_next :: proc(self: ^Utf8_Index_Len_Iter) -> (pos: int, size: int, ok: bool) {
	if self.offset >= len(self.text) {
		return
	}
	_, size = utf8.decode_rune_in_string(self.text[self.offset:])
	pos = self.offset
	self.offset += size
	return pos, size, true
}
