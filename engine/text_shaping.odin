package mln_engine

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"

import mln_style "mln:style"
import "mln:support"

// Label shaping: breaking a label into lines, placing each line's glyphs
// and inline images, and aligning the lines on the label's anchor.
//
// Positions are in pixels at a font size of `ONE_EM`, with y down.

// How `shape_text` lays out a label.
Shaping_Options :: struct {
	// The width that lines break at where they can: 0 breaks at every
	// opportunity, and infinity keeps the text on one line but where a
	// line must break.
	max_width:                f32,
	// The distance between lines of `ONE_EM` glyphs.
	line_height:              f32,
	// The point of the text that sits on the anchor.
	anchor:                   mln_style.Symbol_Anchor_Type,
	// Which side lines align on; `.Auto` centers them.
	justify:                  mln_style.Text_Justify_Type,
	// The space after each glyph that advances the pen.
	spacing:                  f32,
	// How far the text's bounds move from the anchor.
	offset:                   [2]f32,
	writing_mode:             mln_style.Text_Writing_Mode_Type,
	// Whether the layer places labels vertically (`text-writing-mode`). In
	// vertical text, every glyph but whitespace and complex scripts then
	// stands upright; otherwise, as in a line label along a vertical line,
	// only the characters that stay upright in vertical writing do, with
	// runs of digits and short uppercase codes.
	allow_vertical_placement: bool,
	// The text size that line breaking measures inline images at.
	text_size:                f32,
	// The text size that inline images scale against, at the bucket's zoom.
	text_size_at_bucket_zoom: f32,
}

// Where `anchor` sits on a box: the fraction of the box's width left of the
// anchor, and of its height above it.
@(require_results)
anchor_alignment :: proc(anchor: mln_style.Symbol_Anchor_Type) -> [2]f32 {
	switch anchor {
	case .Top_Left:
		return {0.0, 0.0}
	case .Top:
		return {0.5, 0.0}
	case .Top_Right:
		return {1.0, 0.0}
	case .Left:
		return {0.0, 0.5}
	case .Center:
		return {0.5, 0.5}
	case .Right:
		return {1.0, 0.5}
	case .Bottom_Left:
		return {0.0, 1.0}
	case .Bottom:
		return {0.5, 1.0}
	case .Bottom_Right:
		return {1.0, 1.0}
	}
	return {}
}

// The justification that aligns lines on the side of the text that
// `anchor` is on.
@(require_results)
anchor_justification :: proc(anchor: mln_style.Symbol_Anchor_Type) -> mln_style.Text_Justify_Type {
	switch anchor {
	case .Right, .Top_Right, .Bottom_Right:
		return .Right
	case .Left, .Top_Left, .Bottom_Left:
		return .Left
	case .Center, .Top, .Bottom:
		return .Center
	}
	return {}
}

// The fraction of a line's width that `justify` moves it left by.
@(private, require_results)
justify_factor :: proc(justify: mln_style.Text_Justify_Type) -> f32 {
	switch justify {
	case .Left:
		return 0.0
	case .Right:
		return 1.0
	case .Center, .Auto:
		return 0.5
	}
	return 0.0
}

// An icon placed around its anchor. Free it with `positioned_icon_destroy`.
Positioned_Icon :: struct {
	image:             Image_Position, // Owned.
	bounds:            Glyph_Bounds,
	// How far the drawn image reaches past `bounds` on each side, for
	// collisions: the insets of the image's content box once the icon is
	// fitted to its text, whose content then fills `bounds`, and none
	// otherwise, when `bounds` holds the whole image.
	collision_padding: mln_style.Padding,
}

// Returns memory from `allocator`; free it with `positioned_icon_destroy`.
@(require_results)
positioned_icon_clone :: proc(self: ^Positioned_Icon, allocator := context.allocator) -> Positioned_Icon {
	return {
		image = image_position_clone(&self.image, allocator),
		bounds = self.bounds,
		collision_padding = self.collision_padding,
	}
}

// Frees the image's stretches, with their own allocator.
positioned_icon_destroy :: proc(self: ^Positioned_Icon) {
	image_position_destroy(&self.image)
	self^ = {}
}

// `image` offset by `offset`, with `anchor` on the anchor. Copies `image`:
// returns memory from `allocator`; free it with `positioned_icon_destroy`.
@(require_results)
positioned_icon_make :: proc(
	image: ^Image_Position,
	offset: [2]f32,
	anchor: mln_style.Symbol_Anchor_Type,
	allocator := context.allocator,
) -> Positioned_Icon {
	size := image_position_display_size(image)
	top_left := offset - size * anchor_alignment(anchor)
	return {
		image = image_position_clone(image, allocator),
		bounds = {left = top_left.x, top = top_left.y, right = top_left.x + size.x, bottom = top_left.y + size.y},
	}
}

// Fits the icon to `text` (`icon-text-fit`), drawn at `font_scale`:
// stretched to the text's size plus `padding` (top, right, bottom,
// left) in the dimensions `fit` names, and centered on the text in the
// others, then offset by `offset`. It ignores `icon-anchor`.
//
// The bounds are in units that `icon_size` scales, like `offset`, so
// that the icon drawn at `icon_size` fits the text and its padding in
// pixels.
positioned_icon_fit_to_text :: proc(
	self: ^Positioned_Icon,
	text: ^Shaping,
	fit: mln_style.Icon_Text_Fit_Type,
	padding: [4]f32,
	offset: [2]f32,
	font_scale: f32,
	icon_size: f32,
) {
	assert(fit != .None, "fit_to_text without a fit")
	assert(!shaping_is_empty(text), "fit_to_text to an empty text")
	size := image_position_display_size(&self.image)
	width, height := size[0], size[1]
	// An icon of no size isn't drawn.
	pixel_scale := 1.0 / icon_size if icon_size > 0.0 else 1.0
	top_padding, right_padding := padding[0] * pixel_scale, padding[1] * pixel_scale
	bottom_padding, left_padding := padding[2] * pixel_scale, padding[3] * pixel_scale
	text_bounds := text.bounds
	text_scale := font_scale * pixel_scale

	text_left, text_right := text_bounds.left * text_scale, text_bounds.right * text_scale
	if fit == .Width || fit == .Both {
		self.bounds.left = offset[0] + text_left - left_padding
		self.bounds.right = offset[0] + text_right + right_padding
	} else {
		self.bounds.left = offset[0] + (text_left + text_right - width) / 2.0
		self.bounds.right = self.bounds.left + width
	}

	text_top, text_bottom := text_bounds.top * text_scale, text_bounds.bottom * text_scale
	if fit == .Height || fit == .Both {
		self.bounds.top = offset[1] + text_top - top_padding
		self.bounds.bottom = offset[1] + text_bottom + bottom_padding
	} else {
		self.bounds.top = offset[1] + (text_top + text_bottom - height) / 2.0
		self.bounds.bottom = self.bounds.top + height
	}

	self.collision_padding = {}
	if content, ok := self.image.content.?; ok {
		pixel_ratio := self.image.pixel_ratio
		self.collision_padding = {
			top    = content.top / pixel_ratio,
			right  = width - content.right / pixel_ratio,
			bottom = height - content.bottom / pixel_ratio,
			left   = content.left / pixel_ratio,
		}
	}
}

// The bounds of an icon fitted to its text, widened or heightened to
// keep its content's aspect ratio where the image's `textFitWidth` or
// `textFitHeight` asks for it. Other icons keep their bounds.
@(require_results)
positioned_icon_text_fit_bounds :: proc(self: ^Positioned_Icon) -> Glyph_Bounds {
	bounds := self.bounds
	content, ok := self.image.content.?
	if !ok || self.image.text_fit_width == nil && self.image.text_fit_height == nil {
		return bounds
	}
	// The style spec's default for both.
	fit_width := self.image.text_fit_width.? or_else .Stretch_Or_Shrink
	fit_height := self.image.text_fit_height.? or_else .Stretch_Or_Shrink
	width, height := glyph_bounds_width(&bounds), glyph_bounds_height(&bounds)
	content_aspect_ratio := (content.right - content.left) / (content.bottom - content.top)

	if fit_height == .Proportional {
		if fit_width == .Proportional || (fit_width == .Stretch_Only && width / height < content_aspect_ratio) {
			new_width := support.ceil(height * content_aspect_ratio)
			bounds.left *= new_width / width
			bounds.right = bounds.left + new_width
		}
	} else if fit_width == .Proportional &&
	   fit_height == .Stretch_Only &&
	   content_aspect_ratio != 0.0 &&
	   width / height > content_aspect_ratio {
		new_height := support.ceil(width / content_aspect_ratio)
		bounds.top *= new_height / height
		bounds.bottom = bounds.top + new_height
	}
	// Where neither is proportional, the icon already fits the content.
	return bounds
}

// A line of a label, or the whole label: its characters and their
// sections. A plain value over a label's arrays.
@(private)
Line :: struct {
	text:     []rune, // Borrowed: valid while the line's `Styled_Text` doesn't change.
	styles:   []Section_Index, // Borrowed: as `text`.
	sections: []Section, // Borrowed: valid while the label doesn't change.
}

// A character of a `Line`.
@(private = "file")
Line_Char :: struct {
	c:             rune,
	section_index: int,
	section:       ^Section, // Borrowed: valid while the label doesn't change.
	// The glyphs of the section's font stack.
	positions:     Stack_Glyphs, // Borrowed: valid while the label's glyphs don't change.
	// The glyph that draws it: its glyph PBF glyph, or its glyph of a
	// section that a font face shaped. nil for an image, a character
	// beyond the BMP, or past the glyphs of its shaping.
	glyph:         Maybe(Glyph_ID),
	// How a font face shaped the glyph, if one did.
	shaped:        Maybe(Shaped_Glyph),
	// The next shaped glyph of the section on this line, if any.
	next_shaped:   Maybe(Shaped_Glyph),
}

// The elements `range` of `list`, or none if it isn't within the list.
// Borrowed, as `list`.
@(private = "file", require_results)
slice_or_empty :: proc(list: []$T, range: support.Range(u32)) -> []T {
	if range.start > range.end || int(range.end) > len(list) {
		return nil
	}
	return list[range.start:range.end]
}

// Whether two shaped glyphs next to each other on the line, `left` and `right`,
// of the characters `logical` stay joined as one unit on a curved road: glyphs
// of one cluster, or cursively joined Arabic letters that run right to left.
@(private = "file", require_results)
clusters_join_in_visual_order :: proc(logical: []rune, direction: Shape_Direction, left, right: Shaped_Glyph) -> bool {
	if left.cluster == right.cluster {
		return true
	}
	l, r := int(left.cluster), int(right.cluster)
	if direction != .Right_To_Left || r >= l || l >= len(logical) {
		return false
	}
	// `right` precedes `left` in logical order: find the letters on both sides
	// of where they meet.
	previous := l - 1
	for previous >= r && is_joining_transparent(logical[previous]) {
		previous -= 1
	}
	next := l
	for next < len(logical) && is_joining_transparent(logical[next]) {
		next += 1
	}
	return previous >= r && next < len(logical) && joins_logical_pair(logical[previous], logical[next])
}

// `" \t\n\v\f\r"`, which lines don't start or end with.
@(private = "file", require_results)
is_trim_whitespace :: proc(c_: rune) -> bool {
	switch c_ {
	case ' ', '\t', '\n', '\u000B', '\u000C', '\r':
		return true
	}
	return false
}

@(private, require_results)
line_make :: proc(text: ^Styled_Text, sections: []Section) -> Line {
	return {text = text.text[:], styles = text.styles[:], sections = sections}
}

// The section of the character at `index`. Borrowed, as `sections`.
@(private = "file", require_results)
line_section :: proc(self: Line, index: int) -> ^Section {
	return &self.sections[self.styles[index]]
}

@(private = "file", require_results)
line_slice :: proc(self: Line, range: support.Range(int)) -> Line {
	return {
		text = self.text[range.start:range.end],
		styles = self.styles[range.start:range.end],
		sections = self.sections,
	}
}

// The line without leading and trailing whitespace, but for that of
// sections drawn from font files.
@(private, require_results)
line_trimmed :: proc(self: Line) -> Line {
	keep :: proc(line: Line, i: int) -> bool {
		return !is_trim_whitespace(line.text[i]) || section_is_font_text(line_section(line, i))
	}
	start := 0
	for start < len(self.text) && !keep(self, start) {
		start += 1
	}
	if start == len(self.text) {
		return line_slice(self, {0, 0})
	}
	end := len(self.text)
	for end > start && !keep(self, end - 1) {
		end -= 1
	}
	return line_slice(self, {start, end})
}

// The cursor of `line_chars`: `index` is that of the next character. A shaped
// section's glyphs are contiguous, from its first character, `section_start`,
// and the start of its `glyph_range`.
@(private = "file")
Line_Chars_Iter :: struct {
	line:          Line,
	glyphs:        ^Glyph_Positions, // Borrowed: valid while the cursor is used.
	index:         int,
	section_start: int,
	// The glyphs of the current section's font stack.
	positions:     Stack_Glyphs, // Borrowed: as `glyphs`.
}

// The line's characters, with what draws them. Loop with
// `for char, i in line_chars_next(&it)`.
@(private = "file", require_results)
line_chars :: proc(self: Line, glyphs: ^Glyph_Positions) -> Line_Chars_Iter {
	return {line = self, glyphs = glyphs}
}

@(private = "file")
line_chars_next :: proc(it: ^Line_Chars_Iter) -> (char: Line_Char, index: int, ok: bool) {
	i := it.index
	if i >= len(it.line.text) {
		return
	}
	it.index += 1
	if i == 0 || it.line.styles[i - 1] != it.line.styles[i] {
		it.section_start = i
		options := section_options(line_section(it.line, i))
		it.positions = glyph_positions_for_stack(it.glyphs, options.font_stack_hash) if options != nil else {}
	}
	char = Line_Char {
		c             = it.line.text[i],
		section_index = int(it.line.styles[i]),
		section       = line_section(it.line, i),
		positions     = it.positions,
	}
	switch &section in char.section {
	case Section_Shaped:
		offset := i - it.section_start
		glyphs := slice_or_empty(section.shaped.glyphs[:], section.glyph_range)
		if offset < len(glyphs) {
			char.glyph = glyphs[offset].id
			char.shaped = glyphs[offset]
		}
		if offset + 1 < len(glyphs) && i + 1 < len(it.line.text) && it.line.styles[i + 1] == it.line.styles[i] {
			char.next_shaped = glyphs[offset + 1]
		}
	case Section_Options:
		if id, in_bmp := glyph_id_from_char(char.c); in_bmp {
			char.glyph = id
		}
	case Section_Image:
	}
	return char, i, true
}

// The cursor of `glyph_advances`.
@(private)
Glyph_Advances_Iter :: struct {
	chars:           Line_Chars_Iter,
	spacing:         f32,
	images:          ^Image_Positions, // Borrowed: valid while the cursor is used.
	text_size:       f32,
	// The advance of the current cluster's glyphs so far.
	cluster_advance: f32,
}

// How far each character of `text` moves the pen: a shaped glyph by its
// shaping, a glyph PBF glyph or an image by its size, with `spacing` added
// once per cluster rather than inside a cluster. Loop with
// `for advance in glyph_advances_next(&it)`.
@(private, require_results)
glyph_advances :: proc(
	text: ^Tagged_String,
	spacing: f32,
	glyphs: ^Glyph_Positions,
	images: ^Image_Positions,
	text_size: f32,
) -> Glyph_Advances_Iter {
	return {
		chars = line_chars(line_make(&text.styled_text, text.sections[:]), glyphs),
		spacing = spacing,
		images = images,
		text_size = text_size,
	}
}

@(private)
glyph_advances_next :: proc(it: ^Glyph_Advances_Iter) -> (advance: f32, ok: bool) {
	char, _ := line_chars_next(&it.chars) or_return
	advance = 0.0
	switch &section in char.section {
	case Section_Shaped:
		shaped, is_shaped := char.shaped.?
		if !is_shaped {
			it.cluster_advance = 0.0
			break
		}
		it.cluster_advance += shaped.adjust.advance
		advance = shaped.adjust.advance * section.options.scale
		if next, has_next := char.next_shaped.?; has_next && next.cluster == shaped.cluster {
			break
		}
		// A cluster without an advance takes no spacing either.
		if it.cluster_advance > 0.01 {
			advance += it.spacing
		}
		it.cluster_advance = 0.0
	case Section_Options:
		it.cluster_advance = 0.0
		if glyph, has_glyph := char.glyph.?; has_glyph {
			if position, found := stack_glyphs_lookup(char.positions, glyph, section.color_scale); found {
				advance = f32(position.metrics.advance) * section.scale + it.spacing
			}
		}
	case Section_Image:
		it.cluster_advance = 0.0
		if image, found := &it.images[section.id]; found {
			advance = image_position_display_size(image)[0] * ONE_EM / it.text_size + it.spacing
		}
	}
	return advance, true
}

// The room a line's content takes across the line: its largest glyph or
// image.
@(private = "file")
Line_Content_Size :: struct {
	// The largest scale of a section on the line.
	max_scale:         f32,
	// The height of a horizontal line.
	horizontal_height: f32,
	// The width of a vertical line.
	vertical_width:    f32,
}

@(private = "file", require_results)
line_content_size_make :: proc(line: Line, images: ^Image_Positions, text_size: f32) -> Line_Content_Size {
	image_scale := ONE_EM / text_size
	max_scale, max_width, max_height := f32(0.0), f32(0.0), f32(0.0)
	for style, i in line.styles {
		if i > 0 && style == line.styles[i - 1] {
			continue
		}
		max_scale = support.max_num(max_scale, section_scale(&line.sections[style]))
		if section, ok := &line.sections[style].(Section_Image); ok {
			if image, found := &images[section.id]; found {
				size := image_position_display_size(image)
				max_width = support.max_num(max_width, size[0])
				max_height = support.max_num(max_height, size[1])
			}
		}
	}
	max_glyph_size := max_scale * ONE_EM
	return {
		max_scale = max_scale,
		horizontal_height = support.max_num(max_glyph_size, max_height * image_scale),
		vertical_width = support.max_num(max_glyph_size, max_width * image_scale),
	}
}

// How far below the line's top a section `size` tall starts. A vertical
// glyph ignores `vertical_align`.
@(private = "file", require_results)
line_content_size_baseline_offset :: proc(
	self: ^Line_Content_Size,
	size: f32,
	vertical: bool,
	vertical_align: mln_style.Vertical_Align,
) -> f32 {
	if vertical {
		return self.vertical_width - size
	}
	factor: f32
	switch vertical_align {
	case .Top:
		factor = 0.0
	case .Center:
		factor = 0.5
	case .Bottom:
		factor = 1.0
	}
	return (self.horizontal_height - size) * factor
}

@(private = "file")
MAX_UPRIGHT_LETTER_RUN :: int(3)

// Whether a run of characters that turn with a vertical line stands upright
// instead: a number, or a short code such as "JR" or "A1". Longer uppercase
// runs are words.
@(private = "file", require_results)
run_is_upright :: proc(run: []rune) -> bool {
	has_digit, is_number := false, true
	is_short_code := len(run) <= MAX_UPRIGHT_LETTER_RUN
	for c_ in run {
		is_digit := mln_style.is_digit(c_)
		has_digit ||= is_digit
		is_number &&= is_digit || mln_style.is_punctuation_or_symbol(c_)
		is_short_code &&= is_digit || mln_style.is_uppercase(c_)
	}
	return has_digit && is_number || is_short_code
}

// Which characters of a label stand upright when it's laid out vertically.
// With `allow_vertical_placement` (`text-writing-mode`), every character
// but whitespace and complex scripts does. Otherwise, as along a vertical
// line, those that stay upright in vertical writing do, with numbers, short
// uppercase codes such as "JR" or "A1", and punctuation between upright
// characters. A variation selector stands as the character it follows, so
// that both shape together. `is_text` tells a character of text from an
// inline image's, which delimits runs and doesn't stand upright.
//
// Returns memory from `allocator`; free it with `delete`.
@(require_results)
upright_characters :: proc(
	text: []rune,
	allow_vertical_placement: bool,
	is_text: proc(i: int, data: ^$D) -> bool,
	data: ^D,
	allocator := context.allocator,
) -> [dynamic]bool {
	return upright_characters_rawptr(
		text,
		allow_vertical_placement,
		(proc(i: int, data: rawptr) -> bool)(is_text),
		data,
		allocator,
	)
}

@(private = "file", require_results)
upright_characters_rawptr :: proc(
	text: []rune,
	allow_vertical_placement: bool,
	is_text: proc(i: int, data: rawptr) -> bool,
	data: rawptr,
	allocator := context.allocator,
) -> [dynamic]bool {
	upright: [dynamic]bool
	if allow_vertical_placement {
		upright = make([dynamic]bool, 0, len(text), allocator)
		for c_, i in text {
			append(
				&upright,
				is_text(i, data) &&
				!mln_style.is_whitespace(c_) &&
				!mln_style.is_char_in_complex_shaping_script(c_) &&
				(mln_style.char_in_supported_script(c_) || mln_style.has_upright_vertical_orientation(c_)),
			)
		}
	} else {
		upright = upright_runs(text, is_text, nil, data, allocator)
	}
	for i in 1 ..< len(text) {
		if mln_style.is_variation_selector(text[i]) || mln_style.extends_previous(text[i]) {
			upright[i] = upright[i - 1]
		}
	}
	return upright
}

// The characters of `text` that stand upright along a vertical line, as
// `upright_characters` decides without `allow_vertical_placement`:
// characters that `is_text` decides on, and those that already stand
// (`fixed`, nil for none), which delimit runs. Keeps words and combining marks
// together. Returns memory from `allocator`; free it with `delete`.
@(private = "file", require_results)
upright_runs :: proc(
	text: []rune,
	is_text: proc(i: int, data: rawptr) -> bool,
	fixed: proc(i: int, data: rawptr) -> bool,
	data: rawptr,
	allocator := context.allocator,
) -> [dynamic]bool {
	upright := make([dynamic]bool, 0, len(text), allocator)
	for c_, i in text {
		append(
			&upright,
			(fixed != nil && fixed(i, data)) || (is_text(i, data) && mln_style.has_upright_vertical_orientation(c_)),
		)
	}

	in_run :: proc(
		text: []rune,
		is_text: proc(i: int, data: rawptr) -> bool,
		data: rawptr,
		upright: []bool,
		i: int,
	) -> bool {
		return is_text(i, data) && !upright[i] && !mln_style.is_whitespace(text[i])
	}
	start := 0
	for start < len(text) {
		if !in_run(text, is_text, data, upright[:], start) {
			start += 1
			continue
		}
		end := start + 1
		for end < len(text) && in_run(text, is_text, data, upright[:], end) {
			end += 1
		}
		if run_is_upright(text[start:end]) {
			for i in start ..< end {
				c_ := text[i]
				upright[i] =
					(mln_style.is_uppercase(c_) || mln_style.is_digit(c_)) &&
					!mln_style.is_char_in_complex_shaping_script(c_)
			}
		}
		start = end
	}

	for c_, i in text {
		if !upright[i] && is_text(i, data) && (i == 0 || upright[i - 1]) && (i + 1 >= len(upright) || upright[i + 1]) {
			_, upright[i] = mln_style.verticalize_punctuation(c_)
		}
	}
	return upright
}

// Which characters of `line` stand upright along a vertical line: glyphs
// that a font shaped top to bottom, and the characters drawn from glyph
// PBFs that `upright_characters` picks. Images and the other sections
// drawn from font files delimit runs. Returns memory from `allocator`; free it
// with `delete`.
@(private = "file", require_results)
upright_line_characters :: proc(line: Line, allocator := context.allocator) -> [dynamic]bool {
	line := line
	is_text :: proc(i: int, line: rawptr) -> bool {return section_is_pbf_text(line_section((^Line)(line)^, i))}
	is_upright :: proc(i: int, line: rawptr) -> bool {return section_is_upright(line_section((^Line)(line)^, i))}
	return upright_runs(line.text, is_text, is_upright, &line, allocator)
}

// Moves a line's glyphs left by `justify` of its width.
@(private = "file")
justify_line :: proc(glyphs: []Positioned_Glyph, justify: f32) {
	if justify == 0.0 || len(glyphs) == 0 {
		return
	}
	last := &glyphs[len(glyphs) - 1]
	indent := (last.x + f32(last.metrics.advance) * last.scale) * justify
	for &glyph in glyphs {
		glyph.x -= indent
	}
}

// Places the glyphs of a label's lines. Borrows what it points at: valid during
// `shape_lines`.
@(private = "file")
Line_Shaper :: struct {
	options:           ^Shaping_Options, // Borrowed: valid during `shape_lines`.
	glyphs:            ^Glyph_Positions, // Borrowed: valid during `shape_lines`.
	images:            ^Image_Positions, // Borrowed: valid during `shape_lines`.
	// The text that the shaped sections' `logical_range`s are of.
	unshaped:          []rune, // Borrowed: valid during `shape_lines`.
	// The index in the caller's `Tagged_String` of each of the lines' sections;
	// empty when no section was split.
	original_sections: []int, // Borrowed: valid during `shape_lines`.
}

// A line's glyphs, placed.
@(private = "file")
Shaped_Line :: struct {
	glyphs:         [dynamic]Positioned_Glyph, // Owned.
	// Where the pen ends up.
	end_x:          f32,
	// How far an inline image reaches below a line of the line's largest
	// scale.
	image_overflow: f32,
}

// Places the glyphs of `line`, which isn't empty, on a line at `y`. Returns
// memory from `allocator`.
@(private = "file", require_results)
line_shaper_shape_line :: proc(
	self: ^Line_Shaper,
	line: Line,
	y: f32,
	content_size: ^Line_Content_Size,
	allocator := context.allocator,
) -> Shaped_Line {
	options := self.options
	spacing := options.spacing
	vertical_text := options.writing_mode == .Vertical
	upright: Maybe([dynamic]bool)
	if vertical_text && !options.allow_vertical_placement {
		upright = upright_line_characters(line)
	}
	defer delete(upright.? or_else nil)

	glyphs := make([dynamic]Positioned_Glyph, 0, len(line.text), allocator)
	x, image_overflow, cluster_advance: f32
	group: u32
	// The character and the shaped glyph before the current one, and their
	// sections, where the current one may join them.
	Previous_Pbf :: struct {
		section_index: int,
		c:             rune,
	}
	Previous_Shaped :: struct {
		section_index: int,
		glyph:         Shaped_Glyph,
	}
	previous_pbf: Maybe(Previous_Pbf)
	previous_shaped: Maybe(Previous_Shaped)
	it := line_chars(line, self.glyphs)
	for char, i in line_chars_next(&it) {
		content: Positioned_Content
		vertical: bool
		rect: Rect_U16
		metrics: Glyph_Layout
		scale, baseline_offset, advance, vertical_advance: f32
		offset: [2]f32
		add_spacing_after, same_group: bool
		line_upright, has_upright := upright.?
		switch &section in char.section {
		case Section_Options:
			cluster_advance = 0.0
			previous_shaped = nil
			before, has_before := previous_pbf.?
			previous_pbf = nil
			glyph := char.glyph.? or_continue
			if has_upright {
				vertical = line_upright[i]
			} else {
				// Horizontal text, or vertical text where the layer
				// allows vertical placement.
				vertical =
					vertical_text &&
					glyph.font == Glyph_Font_Font_PBF &&
					!mln_style.is_whitespace(char.c) &&
					!mln_style.is_char_in_complex_shaping_script(char.c)
			}
			// Punctuation that stands upright among upright characters
			// takes its vertical form.
			if has_upright && vertical && !mln_style.has_upright_vertical_orientation(char.c) {
				if form, has_form := mln_style.verticalize_punctuation(char.c); has_form {
					if code, in_bmp := pbf_code(form); in_bmp {
						glyph = {
							code = code,
							font = section.font,
						}
					}
				}
			}

			position := stack_glyphs_lookup(char.positions, glyph, section.color_scale) or_continue
			content = glyph
			rect = position.rect
			metrics = position.metrics
			scale = section.scale
			advance = f32(metrics.advance)
			// A glyph without an advance, such as a combining mark,
			// aligns to the glyph before it, without its spacing.
			if advance < 0.01 {
				offset.x -= spacing
			}
			baseline_offset = line_content_size_baseline_offset(
				content_size,
				scale * ONE_EM,
				vertical,
				section.vertical_align,
			)
			vertical_advance = ONE_EM
			add_spacing_after = vertical || advance > 0.01
			same_group =
				!vertical &&
				char.c >= '\u0300' &&
				has_before &&
				before.section_index == char.section_index &&
				(mln_style.is_mark(char.c) || joins_visual_pair(before.c, char.c))
			previous_pbf = Previous_Pbf{char.section_index, char.c}
		case Section_Shaped:
			previous_pbf = nil
			shaped, is_shaped := char.shaped.?
			if !is_shaped {
				cluster_advance = 0.0
				previous_shaped = nil
				continue
			}
			shaped_upright := section.direction == .Top_To_Bottom
			vertical = line_upright[i] if has_upright else vertical_text && shaped_upright
			next, has_next := char.next_shaped.?
			stays_in_cluster := has_next && next.cluster == shaped.cluster
			if before, has_before := previous_shaped.?;
			   !vertical && has_before && before.section_index == char.section_index {
				logical := slice_or_empty(self.unshaped, section.logical_range)
				same_group = clusters_join_in_visual_order(logical, section.direction, before.glyph, shaped)
			}
			previous_shaped = Previous_Shaped{char.section_index, shaped}

			position, found := stack_glyphs_lookup(char.positions, shaped.id, section.options.color_scale)
			if !found {
				// The pen moves past a glyph that isn't drawn.
				if advance = shaped.adjust.advance; advance > 0.01 && (!vertical || shaped_upright) {
					x += advance * section.options.scale
					cluster_advance += advance
				}
				if !stays_in_cluster {
					if cluster_advance > 0.01 {
						x += spacing
					}
					cluster_advance = 0.0
				}
				continue
			}
			content = shaped.id
			rect = position.rect
			metrics = position.metrics
			scale = section.options.scale
			offset = [2]f32{shaped.adjust.x_offset, shaped.adjust.y_offset} * scale
			advance = shaped.adjust.advance
			baseline_offset = line_content_size_baseline_offset(
				content_size,
				scale * ONE_EM,
				vertical,
				section.options.vertical_align,
			)
			// A glyph shaped top to bottom advances by its shaping.
			vertical_advance = advance if shaped_upright else ONE_EM
			cluster_advance += vertical_advance if vertical else advance
			if !stays_in_cluster {
				add_spacing_after = cluster_advance > 0.01
				cluster_advance = 0.0
			}
		case Section_Image:
			cluster_advance = 0.0
			previous_pbf = nil
			previous_shaped = nil
			image := (&self.images[section.id]) or_continue
			vertical = vertical_text && options.allow_vertical_placement
			size := image_position_display_size(image)
			width, height := size[0], size[1]
			// An image narrower than its padding has no size.
			pixel_width, pixel_height := support.saturating_cast(u32, width), support.saturating_cast(u32, height)
			metrics = {
				left          = f32(IMAGE_POSITION_PADDING),
				top           = -f32(GLYPH_BORDER_SIZE),
				advance       = pixel_height if vertical else pixel_width,
				texture_scale = {1.0, 1.0},
			}
			content = strings.clone(section.id, allocator)
			rect = image.padded_rect
			scale = ONE_EM / options.text_size_at_bucket_zoom
			baseline_offset = line_content_size_baseline_offset(
				content_size,
				height * scale,
				vertical,
				section.vertical_align,
			)
			advance = f32(metrics.advance)
			vertical_advance = advance
			add_spacing_after = advance > 0.01
			// An image taller than an em at the line's largest scale
			// pushes the line down.
			image_overflow = support.max_num(
				image_overflow,
				(width if vertical else height) * scale - ONE_EM * content_size.max_scale,
			)
		}

		if len(glyphs) != 0 && !same_group {
			group += 1
		}
		section_index := char.section_index
		if section_index < len(self.original_sections) {
			section_index = self.original_sections[section_index]
		}
		position := ([2]f32{} if vertical else offset) + [2]f32{x, y + baseline_offset}
		append(
			&glyphs,
			Positioned_Glyph {
				content = content,
				x = position.x,
				y = position.y,
				vertical = vertical,
				scale = scale,
				rect = rect,
				metrics = metrics,
				section_index = section_index,
				group = group,
			},
		)
		if vertical {
			if vertical_advance > 0.01 {
				x += vertical_advance * scale
			}
		} else if advance > 0.01 {
			x += advance * scale
		}
		if add_spacing_after {
			x += spacing
		}
	}
	return {glyphs = glyphs, end_x = x, image_overflow = image_overflow}
}

// Places the glyphs of `lines`, whose sections are `sections`, and aligns them
// on the anchor. `original_sections` and `unshaped` are as `Line_Shaper` says.
// Returns memory
// from `allocator`; free it with `shaping_destroy`.
@(private = "file", require_results)
shape_lines :: proc(
	lines: []Styled_Text,
	sections: []Section,
	original_sections: []int,
	unshaped: []rune,
	options: ^Shaping_Options,
	glyphs: ^Glyph_Positions,
	images: ^Image_Positions,
	allocator := context.allocator,
) -> Shaping {
	shaper := Line_Shaper {
		options           = options,
		glyphs            = glyphs,
		images            = images,
		unshaped          = unshaped,
		original_sections = original_sections,
	}
	justify := justify_factor(options.justify)
	positioned_lines := make([dynamic]Positioned_Line, 0, len(lines), allocator)
	y := SHAPING_Y_OFFSET
	max_line_length, max_line_height: f32

	for &styled in lines {
		// Whitespace at a line's ends would throw off its justification.
		line := line_trimmed(line_make(&styled, sections))
		if len(line.text) == 0 {
			append(&positioned_lines, Positioned_Line{glyphs = make([dynamic]Positioned_Glyph, allocator)})
			y += options.line_height
			continue
		}

		content_size := line_content_size_make(line, images, options.text_size_at_bucket_zoom)
		max_scale := content_size.max_scale
		shaped := line_shaper_shape_line(&shaper, line, y, &content_size, allocator)
		if len(shaped.glyphs) != 0 {
			// Not counting the spacing after the last glyph.
			max_line_length = support.max_num(max_line_length, shaped.end_x - options.spacing)
			justify_line(shaped.glyphs[:], justify)
		}

		line_height := options.line_height * max_scale + shaped.image_overflow
		y += line_height
		max_line_height = support.max_num(max_line_height, line_height)
		line_offset := support.max_num(shaped.image_overflow, (max_scale - 1.0) * ONE_EM)
		append(&positioned_lines, Positioned_Line{glyphs = shaped.glyphs, line_offset = line_offset})
	}

	alignment := anchor_alignment(options.anchor)
	height := y - SHAPING_Y_OFFSET
	shift_y: f32
	if max_line_height == options.line_height {
		shift_y = (0.5 - alignment.y * f32(len(lines))) * options.line_height
	} else {
		shift_y = -height * alignment.y - SHAPING_Y_OFFSET
	}
	shift := [2]f32{(justify - alignment.x) * max_line_length, shift_y}
	verticalizable: bool
	text_images: Text_Images
	for &line in positioned_lines {
		for &glyph in line.glyphs {
			glyph.x += shift.x
			glyph.y += shift.y
			verticalizable ||= glyph.vertical
			if paint := glyph.metrics.paint; glyph_paint_is_color(paint) {
				text_images = max(text_images, .Fixed_Color if glyph_paint_has_fixed_color(paint) else .Foreground)
			} else if _, is_image := glyph.content.(string); is_image {
				text_images = max(text_images, .Inline)
			}
		}
	}

	left := options.offset.x - alignment.x * max_line_length
	top := options.offset.y - alignment.y * height
	return {
		lines = positioned_lines,
		bounds = {left = left, top = top, right = left + max_line_length, bottom = top + height},
		verticalizable = verticalizable,
		images = text_images,
	}
}

// The lines of text that holds shaped sections, broken at `line_breaks`
// and the ends of paragraphs, in visual order. The bidi analysis covers the
// whole text, and sees each shaped section as characters of the section's
// direction, which it moves as a block without reversing them again.
//
// Takes ownership of `line_breaks`. Returns memory from `allocator`: free each
// line with `styled_text_destroy` and the list with `delete`.
@(private = "file", require_results)
reorder_shaped_lines :: proc(
	text: ^Styled_Text,
	sections: []Section,
	line_breaks: mln_style.Sorted_Set(int),
	allocator := context.allocator,
) -> []Styled_Text {
	bidi_text := make([dynamic]rune, 0, len(text.text))
	defer delete(bidi_text)
	for c_, i in text.text {
		section := &sections[text.styles[i]]
		if !section_is_font_text(section) {
			append(&bidi_text, c_)
		} else if shaped, ok := &section.(Section_Shaped); ok && shaped.direction == .Right_To_Left {
			append(&bidi_text, '\u05D0')
		} else {
			append(&bidi_text, 'a')
		}
	}
	block_styles := make([dynamic]bool, 0, len(sections))
	defer delete(block_styles)
	for &section in sections {
		append(&block_styles, section_is_font_text(&section))
	}
	return reorder_styled_lines_with_blocks(text, line_breaks, bidi_text[:], block_styles[:], allocator)
}

// The sections of broken lines, once wrapping has split a shaped section: the
// label's, then the parts. In temp memory. What the sections hold is borrowed
// from the label's, so they must not be destroyed.
@(private = "file")
Split_Sections :: struct {
	sections: [dynamic]Section,
	// The index in the `Tagged_String` of each section, or of the one it is a
	// part of.
	original: [dynamic]int,
}

// Adds the part `glyph_range` of `shaped` to `split`, a part of the shaped
// section `section` of `sections`, and returns its index.
@(private = "file", require_results)
split_sections_push :: proc(
	split: ^Split_Sections,
	sections: []Section,
	section: Section_Index,
	shaped: ^Shaped_Text,
	glyph_range: support.Range(u32),
) -> Section_Index {
	if len(split.sections) == 0 {
		split.sections = slice.clone_to_dynamic(sections, context.temp_allocator)
		split.original = make([dynamic]int, 0, len(sections) + 1, context.temp_allocator)
		for _, i in sections {
			append(&split.original, i)
		}
	}
	part := sections[section].(Section_Shaped) or_else {}
	part.shaped = shaped
	part.glyph_range = glyph_range
	index := Section_Index(len(split.sections)) // keeps the low 16 bits
	append(&split.sections, part)
	append(&split.original, int(section))
	return index
}

// The section of the glyphs of `section`, a shaped section of `sections`, whose
// clusters are within `clusters`, and how many there are: the section itself
// when it has no others, or a part in `split`, which shares its glyphs unless
// bidi set others between them. `ok` is false without any.
@(private = "file", require_results)
slice_shaped_section :: proc(
	section: Section_Index,
	clusters: support.Range_Inclusive(int),
	sections: []Section,
	split: ^Split_Sections,
) -> (
	target: Section_Index,
	count: int,
	ok: bool,
) {
	shaped := (&sections[section].(Section_Shaped)) or_return
	contains :: proc(clusters: support.Range_Inclusive(int), glyph: ^Shaped_Glyph) -> bool {
		cluster := int(glyph.cluster)
		return clusters.start <= cluster && cluster <= clusters.end
	}
	glyphs := slice_or_empty(shaped.shaped.glyphs[:], shaped.glyph_range)
	first, last: int
	for &glyph, i in glyphs {
		if contains(clusters, &glyph) {
			if count == 0 {
				first = i
			}
			last = i
			count += 1
		}
	}
	switch count {
	case 0:
		return
	case len(glyphs):
		return section, count, true
	case last - first + 1:
		start := shaped.glyph_range.start
		part := support.Range(u32){start + u32(first), start + u32(last) + 1}
		return split_sections_push(split, sections, section, shaped.shaped, part), count, true
	}
	subset := make([dynamic]Shaped_Glyph, 0, count, context.temp_allocator)
	for &glyph in glyphs[first:last + 1] {
		if contains(clusters, &glyph) {
			append(&subset, glyph)
		}
	}
	part := new_clone(Shaped_Text{glyphs = subset}, context.temp_allocator)
	return split_sections_push(split, sections, section, part, {0, u32(count)}), count, true
}

// Moves the lines of a paragraph, `paragraph`, to `lines_`, each in visual
// order. The lines are in temp memory.
@(private = "file")
flush_paragraph :: proc(paragraph, lines_: ^[dynamic]Styled_Text, sections: []Section) {
	if len(paragraph) == 0 {
		return
	}
	is_ascii :: proc(c_: rune) -> bool {
		return c_ <= '\u007F'
	}
	has_rtl_shaped := false
	find_rtl: for line in paragraph {
		for style in line.styles {
			if shaped, ok := &sections[style].(Section_Shaped); ok && shaped.direction == .Right_To_Left {
				has_rtl_shaped = true
				break find_rtl
			}
		}
	}
	simple := true
	for line in paragraph {
		if len(line.text) == 0 {
			continue
		}
		first := line.styles[0]
		for style in line.styles {
			simple &&= style == first
		}
		simple &&=
			section_is_font_text(&sections[first]) || !has_rtl_shaped && slice.all_of_proc(line.text[:], is_ascii)
		if !simple {
			break
		}
	}
	if simple {
		append(lines_, ..paragraph[:])
		clear(paragraph)
		return
	}
	// Reorder the whole paragraph in one bidi pass, so that lines after the
	// first keep the paragraph's embedding level and isolates.
	combined: Styled_Text
	breaks := mln_style.sorted_set_make(int, nil)
	for line in paragraph {
		append(&combined.text, ..line.text[:])
		append(&combined.styles, ..line.styles[:])
		if len(combined.text) != 0 {
			mln_style.sorted_set_insert(&breaks, len(combined.text))
		}
	}
	clear(paragraph)
	if len(combined.text) == 0 {
		append(lines_, combined)
	} else {
		append(lines_, ..reorder_shaped_lines(&combined, sections, breaks))
	}
}

// Breaks text whose shaped sections know their characters by those, the
// boundaries of HarfRust's clusters and where it says that a break would change
// the shaping, and puts the glyphs of each line's part of a shaped section on
// the line in visual order. The lines are in temp memory; `split` holds their
// sections, or none when they are the text's.
@(private = "file", require_results)
break_shaped_lines :: proc(
	text: ^Tagged_String,
	options: ^Shaping_Options,
	glyphs: ^Glyph_Positions,
	images: ^Image_Positions,
) -> (
	lines_: []Styled_Text,
	split: Split_Sections,
) {
	context.allocator = context.temp_allocator
	styled := &text.styled_text
	sections := text.sections[:]
	unshaped := tagged_string_logical_text(text)

	capacity := max(len(unshaped), len(styled.text))
	// The logical characters, with the section of each, how far it moves the pen
	// and whether a line may start at it.
	logical_chars := make([dynamic]rune, 0, capacity)
	advances := make([dynamic]f32, 0, capacity)
	can_break := make([dynamic]bool, 0, capacity)
	styles := make([dynamic]Section_Index, 0, capacity)
	// The index of each character among those of its shaped section.
	offsets := make([dynamic]int, 0, capacity)
	add :: proc(list: ^[dynamic]$T, value: T, count: int) {
		for _ in 0 ..< count {
			append(list, value)
		}
	}

	start := 0
	for start < len(styled.text) {
		style := styled.styles[start]
		end := start + 1
		for end < len(styled.text) && styled.styles[end] == style {
			end += 1
		}
		run := styled.text[start:end]
		start = end
		switch &section in sections[style] {
		case Section_Options:
			positions := glyph_positions_for_stack(glyphs, section.font_stack_hash)
			for c_ in run {
				advance: f32
				if id, in_bmp := glyph_id_from_char(c_); in_bmp {
					if glyph, found := stack_glyphs_lookup(positions, id, section.color_scale); found {
						advance = f32(glyph.metrics.advance) * section.scale + options.spacing
					}
				}
				append(&advances, advance)
			}
			append(&logical_chars, ..run)
			add(&can_break, true, len(run))
			add(&styles, style, len(run))
			add(&offsets, 0, len(run))
		case Section_Image:
			advance: f32
			if image, found := &images[section.id]; found {
				advance = image_position_display_size(image)[0] * ONE_EM / options.text_size + options.spacing
			}
			append(&logical_chars, ..run)
			add(&advances, advance, len(run))
			add(&can_break, true, len(run))
			add(&styles, style, len(run))
			add(&offsets, 0, len(run))
		case Section_Shaped:
			shaped_glyphs := slice_or_empty(section.shaped.glyphs[:], section.glyph_range)
			logical := slice_or_empty(unshaped, section.logical_range)
			base := len(advances)
			append(&logical_chars, ..logical)
			add(&advances, 0.0, len(logical))
			add(&can_break, false, len(logical))
			add(&styles, style, len(logical))
			first := 0
			for first < len(shaped_glyphs) {
				cluster := shaped_glyphs[first].cluster
				advance: f32
				unsafe_to_break := false
				for first < len(shaped_glyphs) && shaped_glyphs[first].cluster == cluster {
					advance += shaped_glyphs[first].adjust.advance
					unsafe_to_break ||= .Unsafe_To_Break in shaped_glyphs[first].flags
					first += 1
				}
				if int(cluster) >= len(logical) {
					continue
				}
				index := base + int(cluster)
				can_break[index] = !unsafe_to_break
				advances[index] += advance * section.options.scale + (options.spacing if advance > 0.01 else 0.0)
			}
			for c_, offset in logical {
				if offset == 0 || is_mandatory_break(c_) || c_ == '\u200B' {
					can_break[base + offset] = true
				}
				append(&offsets, offset)
			}
		}
	}
	if len(logical_chars) == 0 {
		return
	}

	make_line :: proc(chars: rawptr) -> string {
		b := strings.builder_make()
		for c_ in (^[dynamic]rune)(chars)^ {
			strings.write_rune(&b, c_)
		}
		return strings.to_string(b)
	}
	line_breaks := determine_breaks(
		logical_chars[:],
		advances[:],
		styles[:],
		sections,
		can_break[:],
		make_line,
		&logical_chars,
		options.max_width,
	)

	active_sections :: proc(sections: []Section, split: ^Split_Sections) -> []Section {
		return split.sections[:] if len(split.sections) != 0 else sections
	}
	out := make([dynamic]Styled_Text, 0, mln_style.sorted_set_len(&line_breaks))
	paragraph: [dynamic]Styled_Text
	line_start := 0
	for line_end in mln_style.sorted_set_iter(&line_breaks) {
		if line_end <= line_start || line_end > len(logical_chars) {
			continue
		}
		index, end := line_start, line_end
		line_start = line_end
		for index < end && is_trim_whitespace(logical_chars[index]) {
			index += 1
		}
		if index == end {
			flush_paragraph(&paragraph, &out, active_sections(sections, &split))
			append(&out, Styled_Text{})
			continue
		}
		for is_trim_whitespace(logical_chars[end - 1]) {
			end -= 1
		}

		line := Styled_Text {
			text   = make([dynamic]rune, 0, end - index),
			styles = make([dynamic]Section_Index, 0, end - index),
		}
		for index < end {
			style := styles[index]
			if !section_is_font_text(&sections[style]) {
				append(&line.text, logical_chars[index])
				append(&line.styles, style)
				index += 1
				continue
			}
			clusters := support.Range_Inclusive(int){offsets[index], offsets[index]}
			index += 1
			for index < end && styles[index] == style {
				clusters.end = offsets[index]
				index += 1
			}
			if target, count, ok := slice_shaped_section(style, clusters, sections, &split); ok {
				add(&line.text, SHAPED_GLYPH, count)
				add(&line.styles, target, count)
			}
		}
		append(&paragraph, line)
		if is_mandatory_break(logical_chars[line_end - 1]) {
			flush_paragraph(&paragraph, &out, active_sections(sections, &split))
		}
	}
	flush_paragraph(&paragraph, &out, active_sections(sections, &split))
	return out[:], split
}

// `text` broken into lines, each in visual order, in temp memory. `split` holds
// their sections, or none when they are the text's.
@(private = "file", require_results)
break_lines :: proc(
	text: ^Tagged_String,
	options: ^Shaping_Options,
	glyphs: ^Glyph_Positions,
	images: ^Image_Positions,
) -> (
	lines_: []Styled_Text,
	split: Split_Sections,
) {
	context.allocator = context.temp_allocator
	styled := &text.styled_text
	if len(styled.text) == 0 {
		return
	}
	sections := text.sections[:]
	only_font_text := len(sections) == 1 && section_is_font_text(&sections[0])
	one_line :: proc(text: ^Styled_Text) -> []Styled_Text {
		lines_ := make([]Styled_Text, 1)
		lines_[0] = styled_text_clone(text)
		return lines_
	}
	has_logical_shaped := false
	for &section in sections {
		if shaped, ok := &section.(Section_Shaped); ok && shaped.logical_range.start < shaped.logical_range.end {
			has_logical_shaped = true
			break
		}
	}
	if has_logical_shaped {
		stays_one_line :=
			!slice.any_of_proc(tagged_string_logical_text(text), is_mandatory_break) &&
			!slice.any_of_proc(styled.text[:], is_mandatory_break)
		if stays_one_line && !math.is_inf(options.max_width) {
			total_width: f32
			it := glyph_advances(text, options.spacing, glyphs, images, options.text_size)
			for advance in glyph_advances_next(&it) {
				total_width += advance
			}
			stays_one_line =
				total_width > 0.0 && support.max_num(support.ceil(total_width / options.max_width), 1.0) == 1.0
		}
		if !stays_one_line {
			return break_shaped_lines(text, options, glyphs, images)
		}
		if only_font_text {
			return one_line(styled), {}
		}
		end := mln_style.sorted_set_from_slice([]int{len(styled.text)}, nil)
		return reorder_shaped_lines(styled, sections, end), {}
	}
	// A shaped section that doesn't know its characters stays on one line.
	if only_font_text {
		return one_line(styled), {}
	}
	line_breaks := determine_line_breaks(text, options.spacing, options.max_width, glyphs, images, options.text_size)
	if len(sections) == 1 {
		line_texts := reorder_lines(styled.text[:], line_breaks)
		out := make([]Styled_Text, len(line_texts))
		for line_text_, i in line_texts {
			out[i] = {
				text   = line_text_,
				styles = make([dynamic]Section_Index, len(line_text_)),
			}
		}
		return out, {}
	}
	if tagged_string_has_font_sections(text) {
		return reorder_shaped_lines(styled, sections, line_breaks), {}
	}
	return reorder_styled_lines(styled, line_breaks), {}
}

// Shapes `text` with `options`, from the glyphs and images it draws. Returns
// memory from `allocator`; free it with `shaping_destroy`.
@(require_results)
shape_text :: proc(
	text: ^Tagged_String,
	options: ^Shaping_Options,
	glyphs: ^Glyph_Positions,
	images: ^Image_Positions,
	allocator := context.allocator,
) -> Shaping {
	assert(options.text_size != 0.0, "shape_text at a text size of 0")
	// The broken lines, and what breaking them takes.
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
	lines_, split := break_lines(text, options, glyphs, images)
	sections := split.sections[:] if len(split.sections) != 0 else text.sections[:]
	unshaped := tagged_string_logical_text(text)
	return shape_lines(lines_, sections, split.original[:], unshaped, options, glyphs, images, allocator)
}
