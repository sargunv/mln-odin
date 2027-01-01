package mln_engine

import "core:slice"
import "core:strings"
import "core:unicode/utf8"

import mln_style "mln:style"
import "mln:support"
import unicode_bidi "mln:third_party/unicode_bidi"

// Lines and runs of text in visual order.
//
// The `unicode_bidi` package resolves levels and visual runs (UAX #9), and
// this module writes them: runs in visual order, RTL runs reversed by
// character with each character replaced by its `Bidi_Mirroring_Glyph`
// (rule L4, which unicode-bidi leaves to the renderer;
// `text_bidi_mirroring_generated.odin`, from the same Unicode version as
// unicode-bidi's tables), and BiDi controls removed.
//
// The line splitters take line break points as offsets into the text, in
// characters. Each must end a nonempty line within the text (`0 < point <=
// len(text)`); the end of each paragraph is a line break point whether or not
// the caller passes it.

// Whether the first character in `text` with a strong direction runs right
// to left.
@(require_results)
starts_right_to_left :: proc(text: []rune) -> bool {
	for c_ in text {
		#partial switch unicode_bidi.bidi_class(c_) {
		case .L:
			return false
		case .R, .AL:
			return true
		}
	}
	return false
}

// The character's `Bidi_Mirroring_Glyph`, or the character itself if it has
// none.
@(private, require_results)
mirror :: proc(c_: rune) -> rune {
	if u32(c_) > u32(max(u16)) {
		return c_
	}
	i, found := support.binary_search_by_key(
		bidi_mirroring_glyph[:],
		u16(c_),
		proc(entry: Bidi_Mirroring_Glyph_Entry) -> u16 {return entry.char},
	)
	if !found {
		return c_
	}
	return support.rune_from_u32(u32(bidi_mirroring_glyph[i].glyph)) or_else c_
}

// Whether `c_` is a BiDi control that visual-order text leaves out.
@(private = "file", require_results)
is_bidi_control :: proc(c_: rune) -> bool {
	switch c_ {
	// ZWNJ, ZWJ, LRM and RLM
	case '\u200C' ..= '\u200F':
		return true
	// LRE, RLE, PDF, LRO and RLO
	case '\u202A' ..= '\u202E':
		return true
	// LRI, RLI, FSI and PDI
	case '\u2066' ..= '\u2069':
		return true
	}
	return false
}

// Appends the run `src` to `out` in visual order without BiDi controls: an
// RTL run reversed, each character mirrored, and an LTR run as it is.
@(private)
write_run :: proc(src: []rune, rtl: bool, out: ^[dynamic]rune) {
	if rtl {
		#reverse for c_ in src {
			if !is_bidi_control(c_) {
				append(out, mirror(c_))
			}
		}
	} else {
		for c_ in src {
			if !is_bidi_control(c_) {
				append(out, c_)
			}
		}
	}
}

// What `scan_ltr` finds in a text.
@(private)
Ltr_Scan :: struct {
	// Whether the bidi analysis leaves all of the text at level 0, left to right
	// in logical order: no character in it runs right to left, is an Arabic
	// number, or opens an embedding, override or isolate. The rest holds only
	// for such a text.
	pure_ltr:      bool,
	// Whether it has BiDi controls, and paragraph separators.
	has_controls:  bool,
	has_separator: bool,
}

@(private, require_results)
scan_ltr :: proc(text: []rune) -> (scan: Ltr_Scan) {
	for c_ in text {
		if c_ <= '\u007F' {
			switch c_ {
			case '\n', '\r', '\u001C' ..= '\u001E':
				scan.has_separator = true
			}
			continue
		}
		scan.has_controls ||= is_bidi_control(c_)
		#partial switch unicode_bidi.bidi_class(c_) {
		case .R, .AL, .AN, .LRE, .RLE, .LRO, .RLO, .LRI, .RLI, .FSI:
			return scan
		case .B:
			scan.has_separator = true
		}
	}
	scan.pure_ltr = true
	return scan
}

// The cursor of `paragraph_ends`: `index` is that of the next character to look
// at, and `done` once the text's end has been given.
@(private = "file")
Paragraph_Ends_Iter :: struct {
	text:  []rune, // Borrowed: valid while the cursor is used.
	index: int,
	done:  bool,
}

// The ends of the paragraphs of `text`: after each paragraph separator,
// and at the end of the text, which may also end the last separator's
// paragraph. Loop with `for end in paragraph_ends_next(&it)`.
@(private = "file", require_results)
paragraph_ends :: proc(text: []rune) -> Paragraph_Ends_Iter {
	return {text = text}
}

@(private = "file")
paragraph_ends_next :: proc(it: ^Paragraph_Ends_Iter) -> (end: int, ok: bool) {
	for it.index < len(it.text) {
		c_ := it.text[it.index]
		it.index += 1
		if unicode_bidi.bidi_class(c_) == .B {
			return it.index, true
		}
	}
	if it.done {
		return 0, false
	}
	it.done = true
	return len(it.text), true
}

// The cursor of `lines`: `index` is that of the next of `ends`, and `start`
// where its line starts.
@(private = "file")
Lines_Iter :: struct {
	ends:  []int, // Borrowed: valid while the line breaks `lines` got don't change.
	len:   int,
	index: int,
	start: int,
}

// The lines of text `len_` characters long that end at `line_breaks` and at
// `paragraph_ends_`, so that no line crosses a paragraph boundary. Loop with
// `for line in lines_next(&it)`.
//
// Adds `paragraph_ends_` to `line_breaks`, which the caller keeps and the
// cursor borrows.
@(private = "file", require_results)
lines :: proc(len_: int, line_breaks: ^mln_style.Sorted_Set(int), paragraph_ends_: []int) -> Lines_Iter {
	for point in mln_style.sorted_set_iter(line_breaks) {
		assert(0 < point && point <= len_, "line breaks outside the text")
	}
	for end in paragraph_ends_ {
		mln_style.sorted_set_insert(line_breaks, end)
	}
	return {ends = mln_style.sorted_set_iter(line_breaks), len = len_}
}

@(private = "file")
lines_next :: proc(it: ^Lines_Iter) -> (line: support.Range(int), ok: bool) {
	for it.index < len(it.ends) {
		end := it.ends[it.index]
		it.index += 1
		// A build without asserts drops points outside the text rather than
		// panic. The end of an empty text is one.
		if 0 < end && end <= it.len {
			line = {it.start, end}
			it.start = end
			return line, true
		}
	}
	return {}, false
}

// `lines` of text that is `pure_ltr`, which needs no analysis to find its
// paragraphs.
@(private = "file", require_results)
pure_ltr_lines :: proc(text: []rune, scan: Ltr_Scan, line_breaks: ^mln_style.Sorted_Set(int)) -> Lines_Iter {
	if !scan.has_separator {
		return lines(len(text), line_breaks, {len(text)})
	}
	ends := make([dynamic]int)
	defer delete(ends)
	it := paragraph_ends(text)
	for end in paragraph_ends_next(&it) {
		append(&ends, end)
	}
	return lines(len(text), line_breaks, ends[:])
}

// Lines of a label in visual order.
@(private)
Visual_Lines :: struct {
	// The characters of the lines, and where each line is in them.
	text:   []rune,
	ranges: [dynamic]support.Range(int),
	// The section of each character; none where all are of the first.
	styles: []Section_Index,
}

// All of `text` as it is, a line for each of `lines_`, in temp memory.
@(private = "file", require_results)
visual_lines_borrowing :: proc(text: []rune, styles: []Section_Index, lines_: Lines_Iter) -> Visual_Lines {
	lines_ := lines_
	ranges := make([dynamic]support.Range(int), 0, len(lines_.ends), context.temp_allocator)
	for line in lines_next(&lines_) {
		append(&ranges, line)
	}
	return {text = text, ranges = ranges, styles = styles}
}

// A run of text in one direction, in logical order. Free it with
// `bi_di_run_destroy`.
Bi_Di_Run :: struct {
	text:  [dynamic]rune, // Owned.
	// The index of the run's first character in the text it is from.
	start: int,
	rtl:   bool,
}

// Frees the text, with its own allocator.
bi_di_run_destroy :: proc(self: ^Bi_Di_Run) {
	delete(self.text)
	self^ = {}
}

// The bidi analysis of text given as characters. unicode-bidi reads text
// as UTF-8 or UTF-16 and indexes it by code unit, so the text goes through
// UTF-8, and this maps between its byte offsets and the characters'
// indices. Free it with `analysis_destroy`.
@(private = "file")
Analysis :: struct {
	info:    unicode_bidi.Bidi_Info, // Owned.
	// The byte offset of each character and of the end of the text; empty
	// when the text is ASCII, where the two are the same.
	offsets: [dynamic]int, // Owned.
}

// Writes `text` to `utf8_`, an empty builder, which the analysis borrows until
// it is destroyed. Returns memory from `allocator`; free it with
// `analysis_destroy`.
@(private = "file", require_results)
analysis_make :: proc(text: []rune, utf8_: ^strings.Builder, allocator := context.allocator) -> Analysis {
	size := 0
	for c_ in text {
		_, width := utf8.encode_rune(c_)
		size += width
	}
	reserve(&utf8_.buf, size)
	for c_ in text {
		strings.write_rune(utf8_, c_)
	}
	offsets := make([dynamic]int, allocator)
	if size != len(text) {
		reserve(&offsets, len(text) + 1)
		append(&offsets, 0)
		offset := 0
		for c_ in text {
			_, width := utf8.encode_rune(c_)
			offset += width
			append(&offsets, offset)
		}
	}
	return {info = unicode_bidi.bidi_info_make(strings.to_string(utf8_^), nil, allocator), offsets = offsets}
}

// Frees the analysis, but not the text it borrows.
@(private = "file")
analysis_destroy :: proc(self: ^Analysis) {
	unicode_bidi.bidi_info_destroy(&self.info)
	delete(self.offsets)
	self^ = {}
}

// The byte offset of the character at `index`, or of the text's end.
@(private = "file", require_results)
analysis_byte :: proc(self: ^Analysis, index: int) -> int {
	return index if len(self.offsets) == 0 else self.offsets[index]
}

// The index of the character that starts at byte `offset`, or of the
// text's end.
@(private = "file", require_results)
analysis_char :: proc(self: ^Analysis, offset: int) -> int {
	if len(self.offsets) == 0 {
		return offset
	}
	// The offsets ascend without repeating, so the place of `offset` is that of
	// the first not below it.
	index, _ := support.binary_search(self.offsets[:], offset)
	return index
}

@(private = "file", require_results)
analysis_chars :: proc(self: ^Analysis, bytes_: support.Range(int)) -> support.Range(int) {
	return {analysis_char(self, bytes_.start), analysis_char(self, bytes_.end)}
}

// The lines of the text that end at `line_breaks` and at the ends of its
// paragraphs. Loop with `for line in lines_next(&it)`.
//
// Adds the ends of the paragraphs to `line_breaks`, which the caller keeps and
// the cursor borrows, as `lines` does.
@(private = "file", require_results)
analysis_lines :: proc(self: ^Analysis, line_breaks: ^mln_style.Sorted_Set(int)) -> Lines_Iter {
	ends := make([dynamic]int, 0, len(self.info.paragraphs))
	defer delete(ends)
	for paragraph_ in self.info.paragraphs {
		paragraph := analysis_chars(self, paragraph_.range)
		append(&ends, paragraph.end)
	}
	return lines(analysis_char(self, len(self.info.text)), line_breaks, ends[:])
}

// A visual run, whether it runs right to left and its logical range.
@(private = "file")
Analysis_Line_Runs_Result :: struct {
	right_to_left: bool,
	range:         support.Range(int),
}

// The visual runs of `line`, a nonempty line of the text within one
// paragraph: whether each runs right to left, and its logical range, in
// visual order. Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
analysis_line_runs :: proc(
	self: ^Analysis,
	line: support.Range(int),
	allocator := context.allocator,
) -> []Analysis_Line_Runs_Result {
	bytes_ := support.Range(int){analysis_byte(self, line.start), analysis_byte(self, line.end)}
	paragraphs := self.info.paragraphs[:]
	// The first paragraph that ends after the line's start.
	index, _ := support.binary_search_by(
		paragraphs,
		bytes_.start,
		proc(paragraph: unicode_bidi.Paragraph_Info, start: int) -> slice.Ordering {
			return .Less if paragraph.range.end <= start else .Greater
		},
	)
	levels, runs, ok := unicode_bidi.bidi_info_visual_runs(&self.info, &paragraphs[index], bytes_)
	defer delete(levels)
	defer delete(runs)
	if !ok {
		// A line all of whose text is nested past the deepest level, 126, which
		// text from outside can reach, has no runs: it is one run, left to
		// right as the level is even.
		out := make([]Analysis_Line_Runs_Result, 1, allocator)
		out[0] = {false, line}
		return out
	}
	out := make([]Analysis_Line_Runs_Result, len(runs), allocator)
	for run, i in runs {
		out[i] = {unicode_bidi.level_is_rtl(levels[run.start]), analysis_chars(self, run)}
	}
	return out
}

// Splits `text`, in logical order, into lines at `line_breaks`, to which it adds
// the ends of the paragraphs, each in visual order.
//
// The lines are in temp memory, or borrow `text` where they leave it as it is.
@(private, require_results)
reorder_lines :: proc(text: []rune, line_breaks: ^mln_style.Sorted_Set(int)) -> Visual_Lines {
	context.allocator = context.temp_allocator
	scan := scan_ltr(text)
	if scan.pure_ltr && !scan.has_controls {
		return visual_lines_borrowing(text, nil, pure_ltr_lines(text, scan, line_breaks))
	}
	out := make([dynamic]rune, 0, len(text))
	ranges: [dynamic]support.Range(int)
	if scan.pure_ltr {
		it := pure_ltr_lines(text, scan, line_breaks)
		for line in lines_next(&it) {
			start := len(out)
			write_run(text[line.start:line.end], false, &out)
			append(&ranges, support.Range(int){start, len(out)})
		}
		return {text = out[:], ranges = ranges}
	}
	utf8_: strings.Builder
	analysis := analysis_make(text, &utf8_)
	it := analysis_lines(&analysis, line_breaks)
	for line in lines_next(&it) {
		start := len(out)
		for run in analysis_line_runs(&analysis, line) {
			write_run(text[run.range.start:run.range.end], run.right_to_left, &out)
		}
		append(&ranges, support.Range(int){start, len(out)})
	}
	return {text = out[:], ranges = ranges}
}

// Like `reorder_lines`, with each character's style, except that LTR runs
// keep their BiDi controls, and an RTL run's first character takes the
// style of the chunk after it unless either style is a block. The bidi analysis
// reads `bidi_text`, which is as long as the text, and a right-to-left run keeps
// the order of the text in the styles that `block_styles` marks, which a shaper
// already laid out in visual order.
//
// The lines are in temp memory, or borrow `text` and `styles` where they leave
// them as they are.
@(private, require_results)
reorder_styled_lines :: proc(
	text: []rune,
	styles: []Section_Index,
	line_breaks: ^mln_style.Sorted_Set(int),
	bidi_text: []rune,
	block_styles: []bool,
) -> Visual_Lines {
	context.allocator = context.temp_allocator
	assert(len(bidi_text) == len(text), "the bidi text is as long as the text")
	if scan := scan_ltr(bidi_text); scan.pure_ltr {
		return visual_lines_borrowing(text, styles, pure_ltr_lines(bidi_text, scan, line_breaks))
	}

	Out :: struct {
		text:   [dynamic]rune,
		styles: [dynamic]Section_Index,
	}
	is_block :: proc(block_styles: []bool, style: Section_Index) -> bool {
		return int(style) < len(block_styles) && block_styles[style]
	}
	// Appends the logical range `start..<end` of `text`, all in `style`, to
	// `out` in visual order.
	add_chunk :: proc(out: ^Out, text: []rune, block_styles: []bool, start: int, end: int, style: Section_Index) {
		// A block's text is already in visual order.
		if is_block(block_styles, style) {
			append(&out.text, ..text[start:end])
		} else {
			write_run(text[start:end], true, &out.text)
		}
		for len(out.styles) < len(out.text) {
			append(&out.styles, style)
		}
	}

	out := Out {
		text   = make([dynamic]rune, 0, len(text)),
		styles = make([dynamic]Section_Index, 0, len(text)),
	}
	ranges: [dynamic]support.Range(int)
	utf8_: strings.Builder
	analysis := analysis_make(bidi_text, &utf8_)
	it := analysis_lines(&analysis, line_breaks)
	for line in lines_next(&it) {
		line_start := len(out.text)
		for run in analysis_line_runs(&analysis, line) {
			logical_start, logical_end := run.range.start, run.range.end
			if run.right_to_left {
				// Within this reversed section, iterate logically
				// backwards. Each time we see a change in style, render
				// a reversed chunk of everything since the last change.
				style_run_start := logical_end
				current_style_index := styles[style_run_start - 1]
				#reverse for style, offset in styles[logical_start:logical_end] {
					i := logical_start + offset
					if current_style_index != style || i == logical_start {
						// The run's first character joins the chunk
						// after it even when its style differs, except
						// next to a block, which
						// holds only its own text.
						split_first :=
							i == logical_start &&
							current_style_index != style &&
							(is_block(block_styles, current_style_index) || is_block(block_styles, style))
						style_run_end := i if i == logical_start && !split_first else i + 1
						add_chunk(&out, text, block_styles, style_run_end, style_run_start, current_style_index)
						current_style_index = style
						style_run_start = style_run_end
						if split_first {
							add_chunk(&out, text, block_styles, i, i + 1, current_style_index)
							style_run_start = i
						}
					}
				}
			} else {
				append(&out.text, ..text[logical_start:logical_end])
				append(&out.styles, ..styles[logical_start:logical_end])
			}
		}
		append(&ranges, support.Range(int){line_start, len(out.text)})
	}
	return {text = out.text[:], ranges = ranges, styles = out.styles[:]}
}

// Splits text in logical order into runs of one direction each, and
// returns the runs in visual order: each paragraph's runs in visual order,
// the paragraphs in logical order. Each run keeps its logical order, so a
// shaper such as HarfBuzz can lay it out in its direction. Text with no runs
// is one LTR run.
//
// Returns memory from `allocator`: free each run with `bi_di_run_destroy` and
// the list with `delete`.
@(require_results)
visual_runs :: proc(text: []rune, allocator := context.allocator) -> []Bi_Di_Run {
	runs := make([dynamic]Bi_Di_Run, allocator)
	if len(text) == 0 {
		return runs[:]
	}
	if scan := scan_ltr(text); scan.pure_ltr {
		start := 0
		it := paragraph_ends(text)
		for end in paragraph_ends_next(&it) {
			if start < end {
				append(&runs, Bi_Di_Run{text = slice.clone_to_dynamic(text[start:end], allocator), start = start})
			}
			start = end
		}
		return runs[:]
	}

	utf8_ := strings.builder_make()
	defer strings.builder_destroy(&utf8_)
	analysis := analysis_make(text, &utf8_)
	defer analysis_destroy(&analysis)
	for paragraph_ in analysis.info.paragraphs {
		paragraph := analysis_chars(&analysis, paragraph_.range)
		line_runs := analysis_line_runs(&analysis, paragraph)
		defer delete(line_runs, context.allocator)
		for run in line_runs {
			range := run.range
			if range.start >= range.end {
				continue
			}
			append(
				&runs,
				Bi_Di_Run {
					text = slice.clone_to_dynamic(text[range.start:range.end], allocator),
					start = range.start,
					rtl = run.right_to_left,
				},
			)
		}
	}

	if len(runs) == 0 {
		append(&runs, Bi_Di_Run{text = slice.clone_to_dynamic(text, allocator)})
	}
	return runs[:]
}
