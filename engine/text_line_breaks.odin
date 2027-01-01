package mln_engine

import "core:slice"
import "core:strings"
import "core:unicode/utf8"

import mln_style "mln:style"
import "mln:support"
import unicode_linebreak "mln:third_party/unicode_linebreak"

// Where a label breaks into lines.
//
// The Unicode line breaking algorithm (UAX #14) says where a line may
// break. Of those places, the breaker picks the set whose lines come out
// closest to an even width.

// Zero width space, which suggests where a label may break, as in Japanese
// labels.
@(private = "file")
ZWSP :: rune('\u200B')

// What a glyph that a font face shaped stands for in line breaking: a
// letter, so a line breaks around a shaped run as around a word, and never
// inside it.
@(private = "file")
SHAPED_GLYPH_STAND_IN :: rune('A')

// A place where a line may start.
@(private)
Opportunity :: struct {
	// The index of the line's first character.
	index:     int,
	// Whether the line must start there, after a newline or another
	// line or paragraph separator.
	mandatory: bool,
}

// Whether a line must break after `c_`: UAX #14's classes BK, CR, LF and NL.
@(private, require_results)
is_mandatory_break :: proc(c_: rune) -> bool {
	switch c_ {
	case '\n', '\u000B', '\u000C', '\r', '\u0085', '\u2028', '\u2029':
		return true
	}
	return false
}

// The text of `text` as line breaking reads it. Returns memory from
// `allocator`; free it with `delete`.
@(private, require_results)
line_text :: proc(text: ^Tagged_String, allocator := context.allocator) -> string {
	b := strings.builder_make(0, tagged_string_len(text), allocator)
	if !tagged_string_has_font_sections(text) {
		for c_ in text.styled_text.text {
			strings.write_rune(&b, c_)
		}
		return strings.to_string(b)
	}
	for c_, i in text.styled_text.text[:] {
		written := c_
		if c_ == SHAPED_GLYPH {
			if _, shaped := tagged_string_section_of(text, i).(Section_Shaped); shaped {
				written = SHAPED_GLYPH_STAND_IN
			}
		}
		strings.write_rune(&b, written)
	}
	return strings.to_string(b)
}

// The cursor of `opportunities`.
@(private)
Opportunities_Iter :: struct {
	line:        string, // Borrowed: valid while the cursor is used.
	// How many characters `line` has.
	len:         int,
	// The section of each character, and the sections they are indices of.
	styles:      []Section_Index, // Borrowed: valid while the cursor is used.
	sections:    []Section, // Borrowed: valid while the cursor is used.
	// Whether a line may start at each character where it doesn't have to; nil
	// where it may at all.
	can_break:   []bool, // Borrowed: valid while the cursor is used.
	// UAX #14's breaks of `line`, and the next one, whose `ok` is false once
	// there is none.
	uax14:       unicode_linebreak.Linebreaks_Iter,
	peeked:      Opportunities_Iter_Peeked,
	// The character before the next, nil at the start.
	previous:    Maybe(rune),
	// The index of the next character, and its offset in `line`, in bytes.
	index:       int,
	byte_offset: int,
}

// What `unicode_linebreak.linebreaks_next` returned.
@(private)
Opportunities_Iter_Peeked :: struct {
	offset:      int,
	opportunity: unicode_linebreak.Break_Opportunity,
	ok:          bool,
}

// The places in `line`, whose characters are in the sections `styles` of
// `sections`, where a line may start, in order, other than its start and end:
// where UAX #14 allows a break, after an image, and before an opening
// parenthesis that follows a word, as in "Freiburg(Breisgau)". Of those where
// a line doesn't have to start, only the ones that `can_break` holds true for,
// or all with nil. Loop with `for opportunity in opportunities_next(&it)`.
@(private, require_results)
opportunities :: proc(
	line: string,
	styles: []Section_Index,
	sections: []Section,
	can_break: []bool = nil,
) -> Opportunities_Iter {
	it := Opportunities_Iter {
		line      = line,
		len       = len(styles),
		styles    = styles,
		sections  = sections,
		can_break = can_break,
		uax14     = unicode_linebreak.linebreaks(line),
	}
	it.peeked.offset, it.peeked.opportunity, it.peeked.ok = unicode_linebreak.linebreaks_next(&it.uax14)
	return it
}

@(private)
opportunities_next :: proc(it: ^Opportunities_Iter) -> (opportunity: Opportunity, ok: bool) {
	for it.byte_offset < len(it.line) {
		c_, width := utf8.decode_rune_in_string(it.line[it.byte_offset:])
		index, byte_offset := it.index, it.byte_offset
		it.index += 1
		it.byte_offset += width
		before, has_before := it.previous.?
		it.previous = c_
		if !has_before {
			continue
		}
		uax14_break, breaks, mandatory := it.peeked, false, false
		if uax14_break.ok && uax14_break.offset == byte_offset {
			it.peeked.offset, it.peeked.opportunity, it.peeked.ok = unicode_linebreak.linebreaks_next(&it.uax14)
			breaks = true
			mandatory = uax14_break.opportunity == .Mandatory
		} else if _, after_image := it.sections[it.styles[index - 1]].(Section_Image); after_image {
			breaks = true
		} else {
			breaks = c_ == '(' && index + 1 < it.len && support.is_alphanumeric(before)
		}
		if breaks && (mandatory || it.can_break == nil || it.can_break[index]) {
			return {index = index, mandatory = mandatory}, true
		}
	}
	return {}, false
}

// How bad a break is besides the width of its line: very negative where a
// line must break, and positive for a break that the text doesn't suggest
// when it suggests others with zero width spaces.
@(private = "file", require_results)
penalty :: proc(opportunity: Opportunity, before: rune, suggests_breaks: bool) -> f32 {
	if opportunity.mandatory {
		return -10000.0
	}
	if suggests_breaks && before != ZWSP && !mln_style.is_whitespace(before) {
		return 150.0
	}
	return 0.0
}

// How far a line `line_width` wide is from `target_width`, plus the
// `penalty` of the break that ends it. The last line may fall short of the
// target more cheaply than it may exceed it.
@(private = "file", require_results)
badness :: proc(line_width: f32, target_width: f32, penalty: f32, is_last_break: bool) -> f32 {
	raggedness := support.powi(line_width - target_width, 2)
	if is_last_break {
		return raggedness / 2.0 if line_width < target_width else raggedness * 2.0
	}
	return raggedness + penalty * abs(penalty)
}

// A break, with the best breaks before it.
@(private = "file")
Break :: struct {
	// The index of the character that starts the next line.
	index:   int,
	// How wide the text before the break is.
	x:       f32,
	// The best break before this one, an index into the breaks so far.
	prior:   Maybe(int),
	// The badness of the lines up to this break, with the best breaks.
	badness: f32,
}

// The break at `index` and `x`, after the best of the `prior` breaks.
// A line may exceed the maximum width: a label without a break wider than
// it has to, and holding lines strictly to it gives lopsided lines where
// the target width is close to it.
@(private = "file", require_results)
evaluate_break :: proc(index: int, x: f32, target_width: f32, prior: []Break, penalty: f32, is_last: bool) -> Break {
	best := Break {
		index   = index,
		x       = x,
		badness = badness(x, target_width, penalty, is_last),
	}
	for prior_break, k in prior {
		total := badness(x - prior_break.x, target_width, penalty, is_last) + prior_break.badness
		if total <= best.badness {
			best.prior = k
			best.badness = total
		}
	}
	return best
}

// The indices of the characters that start lines when `text`, in logical
// order, breaks into lines of about equal width, each at most `max_width`
// wide where it can be. A `max_width` of 0 breaks at every opportunity but
// those that the text's zero width spaces discourage, and an infinite one
// keeps the text on one line but where a line must break.
//
// Breaking works in logical order because bidi reorders the text by line.
//
// Returns memory from `allocator`; free it with `mln_style.sorted_set_destroy`.
@(private, require_results)
determine_line_breaks :: proc(
	text: ^Tagged_String,
	spacing: f32,
	max_width: f32,
	glyphs: ^Glyph_Positions,
	image_positions: ^Image_Positions,
	layout_text_size: f32,
	allocator := context.allocator,
) -> mln_style.Sorted_Set(int) {
	if tagged_string_is_empty(text) {
		return mln_style.sorted_set_make(int, nil, allocator = allocator)
	}
	advances := make([dynamic]f32, 0, tagged_string_len(text))
	defer delete(advances)
	advances_it := glyph_advances(text, spacing, glyphs, image_positions, layout_text_size)
	for advance in glyph_advances_next(&advances_it) {
		append(&advances, advance)
	}
	// Read only once the text is known to need it.
	make_line :: proc(text: rawptr) -> string {
		return line_text((^Tagged_String)(text))
	}
	return determine_breaks(
		text.styled_text.text[:],
		advances[:],
		text.styled_text.styles[:],
		text.sections[:],
		nil,
		make_line,
		text,
		max_width,
		allocator,
	)
}

// Breaks `chars`, in logical order and in the sections `styles` of `sections`,
// each of which moves the pen by its one of `advances`, into lines up to
// `max_width`, as `determine_line_breaks` does. A line that doesn't have to
// start at a character starts there only if `can_break` holds true for it, or
// anywhere with nil. `make_line(data)` makes the characters as line breaking
// reads them, in `context.allocator`, which `determine_breaks` frees.
//
// Returns memory from `allocator`; free it with `mln_style.sorted_set_destroy`.
@(private, require_results)
determine_breaks :: proc(
	chars: []rune,
	advances: []f32,
	styles: []Section_Index,
	sections: []Section,
	can_break: []bool,
	make_line: proc(data: rawptr) -> string,
	data: rawptr,
	max_width: f32,
	allocator := context.allocator,
) -> mln_style.Sorted_Set(int) {
	if len(chars) == 0 {
		return mln_style.sorted_set_make(int, nil, allocator = allocator)
	}
	total_width := f32(0.0)
	for advance in advances {
		total_width += advance
	}
	// The count stays a float: a `max_width` of 0 makes it infinite, and the
	// target width 0. `max_num` maps the NaN of 0 / 0 to 1.
	line_count := support.max_num(support.ceil(total_width / max_width), 1.0)
	// Text that fits on one line, without a line that must break, stays on
	// one: any break leaves a line shorter than the target, the whole text.
	if line_count == 1.0 && total_width > 0.0 && !slice.any_of_proc(chars, is_mandatory_break) {
		return mln_style.sorted_set_from_slice([]int{len(chars)}, nil, allocator = allocator)
	}
	target_width := total_width / line_count

	suggests_breaks := slice.contains(chars, ZWSP)
	// A line's width leaves out its whitespace.
	Measure :: struct {
		chars:    []rune,
		advances: []f32,
		x:        f32,
		measured: int,
	}
	measure := Measure {
		chars    = chars,
		advances = advances,
	}
	measure_to :: proc(measure: ^Measure, end: int) -> f32 {
		for i in measure.measured ..< end {
			if !mln_style.is_whitespace(measure.chars[i]) {
				measure.x += measure.advances[i]
			}
		}
		measure.measured = end
		return measure.x
	}

	breaks := make([dynamic]Break)
	defer delete(breaks)
	// Where the line after the last mandatory break starts.
	paragraph_x := f32(0.0)
	line := make_line(data)
	defer delete(line)
	it := opportunities(line, styles, sections, can_break)
	for opportunity in opportunities_next(&it) {
		x := measure_to(&measure, opportunity.index)
		// A break after only whitespace leaves an empty line, which a target
		// width of 0 would score as well as no break.
		if x == paragraph_x && !opportunity.mandatory {
			continue
		}
		if opportunity.mandatory {
			paragraph_x = x
		}
		break_penalty := penalty(opportunity, chars[opportunity.index - 1], suggests_breaks)
		append(&breaks, evaluate_break(opportunity.index, x, target_width, breaks[:], break_penalty, false))
	}
	last := evaluate_break(len(chars), measure_to(&measure, len(chars)), target_width, breaks[:], 0.0, true)

	line_breaks := mln_style.sorted_set_from_slice([]int{last.index}, nil, allocator = allocator)
	prior := last.prior
	for {
		k := prior.? or_break
		mln_style.sorted_set_insert(&line_breaks, breaks[k].index)
		prior = breaks[k].prior
	}
	return line_breaks
}
