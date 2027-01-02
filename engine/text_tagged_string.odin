package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"

import mln_style "mln:style"
import "mln:support"

// The index of a section of a `Tagged_String`. A label in the device's
// fonts takes a section for each word and each space.
Section_Index :: u16

// Text as characters, with the index of each character's section. `text`
// and `styles` are equally long.
//
// The zero value has no text. Free it with `styled_text_destroy`.
Styled_Text :: struct {
	text:   [dynamic]rune, // Owned.
	styles: [dynamic]Section_Index, // Owned.
}

// Returns memory from `allocator`; free it with `styled_text_destroy`.
@(require_results)
styled_text_clone :: proc(self: ^Styled_Text, allocator := context.allocator) -> Styled_Text {
	return {
		text = slice.clone_to_dynamic(self.text[:], allocator),
		styles = slice.clone_to_dynamic(self.styles[:], allocator),
	}
}

// Frees both arrays, with their own allocators.
styled_text_destroy :: proc(self: ^Styled_Text) {
	delete(self.text)
	delete(self.styles)
	self^ = {}
}

// The same characters in the same sections.
@(require_results)
styled_text_equal :: proc(a, b: ^Styled_Text) -> bool {
	return slice.equal(a.text[:], b.text[:]) && slice.equal(a.styles[:], b.styles[:])
}

// What the text of a shaped section holds for each of its glyphs: U+FFFC
// OBJECT REPLACEMENT CHARACTER.
@(private)
SHAPED_GLYPH :: rune('\uFFFC')

@(private)
Font_Stack_Hash :: u64

// A key for a font stack in the glyph maps: the hash of its font names by
// `support.Hasher`. Every thread and worker of one build computes the same key.
@(require_results)
font_stack_hash :: proc(font_stack: ^Font_Stack) -> Font_Stack_Hash {
	return glyph_stack_hash(font_stack, nil)
}

// The key of `font_stack`'s glyphs in `language`, nil for the map's:
// `font_stack_hash` of the stack without one. The ids of glyphs drawn
// individually are code points, which don't tell the forms of different
// languages apart.
@(require_results)
glyph_stack_hash :: proc(font_stack: ^Font_Stack, language: Maybe(string)) -> Font_Stack_Hash {
	hasher := support.hasher_make()
	support.hasher_write_u64(&hasher, u64(len(font_stack)))
	for font in font_stack {
		support.hasher_write_string(&hasher, font)
	}
	if text, ok := language.?; ok {
		support.hasher_write_string(&hasher, text)
	}
	return support.hasher_finish(&hasher)
}

// The style of a run of text in one font stack. Free it with
// `section_options_destroy`.
Section_Options :: struct {
	// The section's font size, relative to the label's `text-size`. Only this
	// package reads or sets it.
	scale:           f32,
	font_stack:      Font_Stack, // Owned.
	// Only this package reads or sets it.
	font_stack_hash: Font_Stack_Hash,
	font:            Glyph_Font,
	// Whether the section is the last of a section of the style's
	// `format` expression, rather than one of the runs it splits into.
	key_section:     bool,
	text_color:      Maybe(mln_style.Color),
	// The section's own colors for palette entries, by key.
	override_colors: []mln_style.Section_Color, // Owned, from `font_stack`'s allocator.
	// The palette entries whose coverage its color glyphs are drawn with.
	palette:         Palette_Indices,
	// Where the section sits in a horizontal line that's taller than it.
	vertical_align:  mln_style.Vertical_Align,
	// The scale, one of `COLOR_SCALE_BUCKETS`, that any color glyphs of the
	// section are drawn at.
	color_scale:     u8,
}

// The options of a key section of text, aligned to the bottom of its
// line. Takes ownership of `font_stack`.
@(require_results)
section_options_make :: proc(
	scale: f32,
	font_stack: Font_Stack,
	font: Glyph_Font,
	text_color: Maybe(mln_style.Color),
) -> Section_Options {
	font_stack := font_stack
	return {
		scale = scale,
		font_stack_hash = font_stack_hash(&font_stack),
		font_stack = font_stack,
		font = font,
		key_section = true,
		text_color = text_color,
		vertical_align = .Bottom,
		color_scale = DEFAULT_COLOR_SCALE,
	}
}

// Draws the section's color glyphs with the coverage of `palette`, which keys
// them, and gives it `colors`, which it copies.
section_options_set_palette :: proc(
	self: ^Section_Options,
	palette: Palette_Indices,
	colors: []mln_style.Section_Color,
) {
	if self.palette != palette {
		self.font_stack_hash = palette_indices_stack(palette, font_stack_hash(&self.font_stack))
	}
	self.palette = palette
	allocator := self.font_stack.allocator
	mln_style.section_colors_destroy(self.override_colors, allocator)
	self.override_colors = mln_style.section_colors_clone(colors, allocator)
}

// Returns memory from `allocator`; free it with `section_options_destroy`.
@(require_results)
section_options_clone :: proc(self: ^Section_Options, allocator := context.allocator) -> Section_Options {
	out := self^
	out.font_stack = font_stack_clone(&self.font_stack, allocator)
	out.override_colors = mln_style.section_colors_clone(self.override_colors, allocator)
	return out
}

// Frees the font stack and the colors, with the font stack's allocator.
section_options_destroy :: proc(self: ^Section_Options) {
	mln_style.section_colors_destroy(self.override_colors, self.font_stack.allocator)
	font_stack_destroy(&self.font_stack)
	self^ = {}
}

// A section of a `Tagged_String`.
Section :: union #no_nil {
	// Characters, drawn from glyph PBFs or, until a font face shapes them, from
	// a font file.
	Section_Options, // Owned.
	Section_Shaped,
	Section_Image,
}

// Glyphs that a font face shaped, in visual order. The section's text
// holds U+FFFC OBJECT REPLACEMENT CHARACTER for each of `glyph_range`. Bidi reorders a
// section shaped right to left as one block, and the glyphs of one
// shaped top to bottom stand upright in a vertical line.
Section_Shaped :: struct {
	options:       Section_Options, // Owned.
	shaped:        ^Shaped_Text, // Strong.
	direction:     Shape_Direction,
	// The part of `shaped.glyphs` that the section covers.
	glyph_range:   support.Range(u32),
	// The part of `tagged_string_logical_text` that `shaped` is from, which the
	// glyphs' clusters count from the start of. Empty without logical text.
	logical_range: support.Range(u32),
}

// An inline image.
Section_Image :: struct {
	id:             string, // Owned.
	vertical_align: mln_style.Vertical_Align,
}

// A shaped section shares its `shaped`. Returns memory from `allocator`; free
// it with `section_destroy`.
@(require_results)
section_clone :: proc(self: ^Section, allocator := context.allocator) -> Section {
	switch &section in self {
	case Section_Options:
		return section_options_clone(&section, allocator)
	case Section_Shaped:
		return Section_Shaped {
			options = section_options_clone(&section.options, allocator),
			shaped = support.arc_clone(section.shaped),
			direction = section.direction,
			glyph_range = section.glyph_range,
			logical_range = section.logical_range,
		}
	case Section_Image:
		return Section_Image{id = strings.clone(section.id, allocator), vertical_align = section.vertical_align}
	}
	return {}
}

// Frees what the section owns, an image's ID with `allocator`, which made it,
// releases a shaped section's glyphs.
section_destroy :: proc(self: ^Section, allocator := context.allocator) {
	switch &section in self {
	case Section_Options:
		section_options_destroy(&section)
	case Section_Shaped:
		section_options_destroy(&section.options)
		support.arc_release(section.shaped)
	case Section_Image:
		delete(section.id, allocator)
	}
	self^ = {}
}

// The style of a section of text; nil for an image. Borrowed: valid while
// `self` lives and doesn't change.
@(require_results)
section_options :: proc(self: ^Section) -> ^Section_Options {
	switch &section in self {
	case Section_Options:
		return &section
	case Section_Shaped:
		return &section.options
	case Section_Image:
	}
	return nil
}

// The section's font size, relative to the label's `text-size`: 1 for
// an image.
@(private, require_results)
section_scale :: proc(self: ^Section) -> f32 {
	options := section_options(self)
	return options.scale if options != nil else 1.0
}

// Whether the section is text drawn from glyph PBFs.
@(private, require_results)
section_is_pbf_text :: proc(self: ^Section) -> bool {
	options := section_options(self)
	return options != nil && options.font == Glyph_Font_Font_PBF
}

// Whether the section is text drawn from a font file.
@(private, require_results)
section_is_font_text :: proc(self: ^Section) -> bool {
	options := section_options(self)
	return options != nil && options.font != Glyph_Font_Font_PBF
}

// Whether the section's glyphs were shaped top to bottom.
@(private, require_results)
section_is_upright :: proc(self: ^Section) -> bool {
	shaped, ok := &self.(Section_Shaped)
	return ok && shaped.direction == .Top_To_Bottom
}

// The characters that stand for inline images: the Private Use Area of the
// Basic Multilingual Plane, which leaves room for 6400 images in a label.
@(private = "file")
PUA_BEGIN :: rune('\uE000')
@(private = "file")
PUA_END :: rune('\uF8FF')

// A label's text, a character at a time, with each character's section, so
// that operations that rearrange characters, such as bidi, keep their
// formatting.
//
// Make one with `tagged_string_default` or `tagged_string_make`, which set its
// allocator; free it with `tagged_string_destroy`. The fields are private: use
// the procs.
Tagged_String :: struct {
	styled_text:      Styled_Text, // Owned.
	sections:         [dynamic]Section, // Owned.
	// The character of the last image section, if any.
	image_section_id: Maybe(rune),
	// The text that font faces shaped this text from, once they have.
	unshaped_text:    Maybe([dynamic]rune), // Owned.
	// What the text, the sections and the images' IDs are from.
	allocator:        runtime.Allocator,
}

// No text and no sections. Returns memory from `allocator`; free it with
// `tagged_string_destroy`.
@(require_results)
tagged_string_default :: proc(allocator := context.allocator) -> Tagged_String {
	return {
		styled_text = {text = make([dynamic]rune, allocator), styles = make([dynamic]Section_Index, allocator)},
		sections = make([dynamic]Section, allocator),
		allocator = allocator,
	}
}

// `text` in one section. Takes ownership of `text` and `options`. Returns
// memory from `allocator`; free it with `tagged_string_destroy`.
@(require_results)
tagged_string_make :: proc(
	text: [dynamic]rune,
	options: Section_Options,
	allocator := context.allocator,
) -> Tagged_String {
	sections := make([dynamic]Section, 0, 1, allocator)
	append(&sections, options)
	return {
		styled_text = {text = text, styles = make([dynamic]Section_Index, len(text), allocator)},
		sections = sections,
		allocator = allocator,
	}
}

// Returns memory from `allocator`; free it with `tagged_string_destroy`.
@(require_results)
tagged_string_clone :: proc(self: ^Tagged_String, allocator := context.allocator) -> Tagged_String {
	sections := make([dynamic]Section, 0, len(self.sections), allocator)
	for &section in self.sections {
		append(&sections, section_clone(&section, allocator))
	}
	unshaped_text: Maybe([dynamic]rune)
	if text, ok := self.unshaped_text.?; ok {
		unshaped_text = slice.clone_to_dynamic(text[:], allocator)
	}
	return {
		styled_text = styled_text_clone(&self.styled_text, allocator),
		sections = sections,
		image_section_id = self.image_section_id,
		unshaped_text = unshaped_text,
		allocator = allocator,
	}
}

// Frees the text and the sections.
tagged_string_destroy :: proc(self: ^Tagged_String) {
	styled_text_destroy(&self.styled_text)
	support.destroy_list(&self.sections, section_destroy, self.allocator)
	if text, ok := self.unshaped_text.?; ok {
		delete(text)
	}
	self^ = {}
}

@(require_results)
tagged_string_len :: proc(self: ^Tagged_String) -> int {
	return len(self.styled_text.text)
}

@(require_results)
tagged_string_is_empty :: proc(self: ^Tagged_String) -> bool {
	return len(self.styled_text.text) == 0
}

// The section of the character at `index`, which must be in range. Borrowed:
// valid until `self` changes or is destroyed.
@(private, require_results)
tagged_string_section_of :: proc(self: ^Tagged_String, index: int) -> ^Section {
	return &self.sections[self.styled_text.styles[index]]
}

// Appends `text` as a section with `options`. Copies `text` and takes
// ownership of `options`.
tagged_string_add_text_section :: proc(self: ^Tagged_String, text: []rune, options: Section_Options) {
	append(&self.styled_text.text, ..text)
	tagged_string_push_section(self, options)
}

// Appends a section of glyphs that a font face shaped, in visual order,
// from `logical_range` of `tagged_string_logical_text` (an empty range without
// logical text), which runs right to left if `rtl`. Borrows `shaped` and takes
// a reference of its own; takes ownership of `options`.
tagged_string_add_shaped_section :: proc(
	self: ^Tagged_String,
	shaped: ^Shaped_Text,
	rtl: bool,
	logical_range: support.Range(int),
	options: Section_Options,
) {
	tagged_string_push_shaped_section(self, shaped, shape_direction_horizontal(rtl), logical_range, options)
}

// Appends a section of glyphs that a font face shaped top to bottom from
// `logical_range` of `tagged_string_logical_text`, which stand upright in a
// vertical line. Borrows `shaped` and takes a reference of its own; takes
// ownership of `options`.
tagged_string_add_upright_section :: proc(
	self: ^Tagged_String,
	shaped: ^Shaped_Text,
	logical_range: support.Range(int),
	options: Section_Options,
) {
	tagged_string_push_shaped_section(self, shaped, .Top_To_Bottom, logical_range, options)
}

// Borrows `shaped` and takes a reference of its own; takes ownership of
// `options`.
@(private = "file")
tagged_string_push_shaped_section :: proc(
	self: ^Tagged_String,
	shaped: ^Shaped_Text,
	direction: Shape_Direction,
	logical_range: support.Range(int),
	options: Section_Options,
) {
	for _ in shaped.glyphs {
		append(&self.styled_text.text, SHAPED_GLYPH)
	}
	tagged_string_push_section(
		self,
		Section_Shaped {
			options = options,
			shaped = support.arc_clone(shaped),
			direction = direction,
			glyph_range = {0, u32(min(len(shaped.glyphs), int(max(u32))))},
			logical_range = {u32(min(logical_range.start, int(max(u32)))), u32(min(logical_range.end, int(max(u32))))},
		},
	)
}

// Appends an inline image. A label holds at most 6400; it logs a
// warning and drops any more. Copies `image_id`.
tagged_string_add_image_section :: proc(
	self: ^Tagged_String,
	image_id: string,
	vertical_align: mln_style.Vertical_Align,
) {
	next, ok := tagged_string_next_image_char(self)
	if !ok {
		support.log_event(.Warn, LOG_TARGET_STYLE, "Exceeded maximum number of images in a label.")
		return
	}
	append(&self.styled_text.text, next)
	tagged_string_push_section(
		self,
		Section_Image{id = strings.clone(image_id, self.allocator), vertical_align = vertical_align},
	)
}

// Adds `section` as the section of the characters that have none yet. Takes
// ownership of `section`, whose image ID is from `self.allocator`.
@(private = "file")
tagged_string_push_section :: proc(self: ^Tagged_String, section: Section) {
	index := Section_Index(len(self.sections)) // keeps the low 16 bits
	append(&self.sections, section)
	styled := &self.styled_text
	first := len(styled.styles)
	resize(&styled.styles, len(styled.text))
	slice.fill(styled.styles[first:], index)
}

// Replaces punctuation drawn from glyph PBFs with its vertical forms,
// where its neighbors allow.
tagged_string_verticalize_punctuation :: proc(self: ^Tagged_String) {
	vertical := mln_style.verticalize_punctuation_str(self.styled_text.text[:])
	defer delete(vertical, context.allocator)
	for &c_, i in self.styled_text.text {
		if section_is_pbf_text(&self.sections[self.styled_text.styles[i]]) {
			c_ = vertical[i]
		}
	}
}

// Whether a character of the text stays upright in vertical writing
// mode. An inline image's character never does.
@(require_results)
tagged_string_allows_vertical_writing_mode :: proc(self: ^Tagged_String) -> bool {
	return slice.any_of_proc(tagged_string_logical_text(self), mln_style.has_upright_vertical_orientation)
}

// Whether font faces shaped the text: `tagged_string_set_unshaped_text`.
@(require_results)
tagged_string_is_shaped :: proc(self: ^Tagged_String) -> bool {
	return self.unshaped_text != nil
}

// Marks the text as shaped by font faces from `text`, which the shaped
// sections no longer hold. Takes ownership of `text`.
tagged_string_set_unshaped_text :: proc(self: ^Tagged_String, text: [dynamic]rune) {
	if previous, ok := self.unshaped_text.?; ok {
		delete(previous)
	}
	self.unshaped_text = text
}

// What the text says, as characters: the text before font faces
// shaped it, if they did. Labels with equal text compare equal. Borrowed:
// valid until `self` changes or is destroyed.
@(require_results)
tagged_string_logical_text :: proc(self: ^Tagged_String) -> []rune {
	if text, ok := self.unshaped_text.?; ok {
		return text[:]
	}
	return self.styled_text.text[:]
}

// Whether a section draws from a font file, which shapes it, rather
// than glyph PBFs.
@(require_results)
tagged_string_has_font_sections :: proc(self: ^Tagged_String) -> bool {
	for &section in self.sections {
		if section_is_font_text(&section) {
			return true
		}
	}
	return false
}

// The character of the next image section; `ok` is false once they have run out.
@(private = "file", require_results)
tagged_string_next_image_char :: proc(self: ^Tagged_String) -> (char: rune, ok: bool) {
	next := PUA_BEGIN
	if last, found := self.image_section_id.?; found {
		next = last + 1
		if next > PUA_END {
			return
		}
	}
	self.image_section_id = next
	return next, true
}
