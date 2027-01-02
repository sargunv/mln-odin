package mln_style

import "core:slice"
import "core:strings"
import "mln:support"

@(private)
K_FORMATTED_SECTION_FONT_SCALE :: "font-scale"
@(private)
K_FORMATTED_SECTION_TEXT_FONT :: "text-font"
// The colors of a layer or of a text section for the font's palette entries, by
// index.
TEXT_OVERRIDE_COLORS :: "org.maplibre.mlnrs:text-override-colors"
K_FORMATTED_SECTION_TEXT_COLOR :: "text-color"
@(private)
K_FORMATTED_SECTION_VERTICAL_ALIGN :: "vertical-align"

// A list of font names.
@(private)
Formatted_Font_Stack :: [dynamic]string

// A section's color for the font's palette entry `key`, a decimal index.
// derive(Wire)
Section_Color :: struct {
	key:   string, // Owned.
	color: Color,
}

// A copy. Returns memory from `allocator`; free it with
// `section_colors_destroy`.
@(require_results)
section_colors_clone :: proc(colors: []Section_Color, allocator := context.allocator) -> []Section_Color {
	if len(colors) == 0 {
		return nil
	}
	clone := make([]Section_Color, len(colors), allocator)
	for color, i in colors {
		clone[i] = {
			key   = strings.clone(color.key, allocator),
			color = color.color,
		}
	}
	return clone
}

// Frees the colors, which came from `allocator`.
section_colors_destroy :: proc(colors: []Section_Color, allocator := context.allocator) {
	for color in colors {
		delete(color.key, allocator)
	}
	delete(colors, allocator)
}

// One section of formatted text: its text or image, and the options that
// override the layer's for it.
//
// A section is built from one allocator, which `formatted_section_clone` and
// `formatted_section_destroy` take.
// derive(Wire)
Formatted_Section :: struct {
	text:            string, // Owned.
	image:           Maybe(Expression_Image), // Owned.
	font_scale:      Maybe(f64),
	font_stack:      Maybe(Formatted_Font_Stack), // Owned.
	text_color:      Maybe(Color),
	// By key. Empty: none.
	override_colors: []Section_Color, // Owned.
	// Where the text or image sits in its line. nil is
	// `Vertical_Align.Bottom`.
	vertical_align:  Maybe(Vertical_Align),
}

// Returns memory from `allocator`; free it with `formatted_section_destroy`.
@(require_results)
formatted_section_clone :: proc(s: ^Formatted_Section, allocator := context.allocator) -> Formatted_Section {
	clone := Formatted_Section {
		text            = strings.clone(s.text, allocator),
		font_scale      = s.font_scale,
		text_color      = s.text_color,
		override_colors = section_colors_clone(s.override_colors, allocator),
		vertical_align  = s.vertical_align,
	}
	if image, ok := &s.image.?; ok {
		clone.image = expression_image_clone(image, allocator)
	}
	if font_stack, ok := s.font_stack.?; ok {
		names := make(Formatted_Font_Stack, 0, len(font_stack), allocator)
		for name in font_stack {
			append(&names, strings.clone(name, allocator))
		}
		clone.font_stack = names
	}
	return clone
}

// Frees its text, image, font stack and colors, which came from `allocator`.
formatted_section_destroy :: proc(s: ^Formatted_Section, allocator := context.allocator) {
	delete(s.text, allocator)
	if image, ok := &s.image.?; ok {
		expression_image_destroy(image, allocator)
	}
	if font_stack, ok := s.font_stack.?; ok {
		for name in font_stack {
			delete(name, allocator)
		}
		delete(font_stack)
	}
	section_colors_destroy(s.override_colors, allocator)
	s^ = {}
}

@(require_results)
formatted_section_equal :: proc(a, b: ^Formatted_Section) -> bool {
	if a.text != b.text {
		return false
	}
	a_image, a_has_image := &a.image.?
	b_image, b_has_image := &b.image.?
	if a_has_image != b_has_image || (a_has_image && !expression_image_equal(a_image, b_image)) {
		return false
	}
	if a.font_scale != b.font_scale {
		return false
	}
	a_stack, a_has_stack := a.font_stack.?
	b_stack, b_has_stack := b.font_stack.?
	if a_has_stack != b_has_stack || !slice.equal(a_stack[:], b_stack[:]) {
		return false
	}
	return(
		a.text_color == b.text_color &&
		slice.equal(a.override_colors, b.override_colors) &&
		a.vertical_align == b.vertical_align \
	)
}

// Formatted text: its sections, in order. Free it with `formatted_destroy`,
// passing the allocator it was built from.
// derive(Wire)
Formatted :: struct {
	sections: [dynamic]Formatted_Section, // Owned.
}

// Returns memory from `allocator`; free it with `formatted_destroy`.
@(require_results)
formatted_clone :: proc(f: ^Formatted, allocator := context.allocator) -> Formatted {
	sections := make([dynamic]Formatted_Section, 0, len(f.sections), allocator)
	for &section in f.sections {
		append(&sections, formatted_section_clone(&section, allocator))
	}
	return {sections = sections}
}

// Frees its sections, which came from `allocator`.
formatted_destroy :: proc(f: ^Formatted, allocator := context.allocator) {
	support.destroy_list(&f.sections, formatted_section_destroy, allocator)
	f^ = {}
}

@(require_results)
formatted_equal :: proc(a, b: ^Formatted) -> bool {
	if len(a.sections) != len(b.sections) {
		return false
	}
	for &section, i in a.sections {
		formatted_section_equal(&section, &b.sections[i]) or_return
	}
	return true
}

// The sections' text, concatenated.
formatted_format :: proc(b: ^strings.Builder, f: ^Formatted) {
	for section in f.sections {
		strings.write_string(b, section.text)
	}
}

// One text section of `plain_u8_string`, without options. Returns memory
// from `allocator`; free it with `formatted_destroy`.
@(require_results)
formatted_from_plain :: proc(plain_u8_string: string, allocator := context.allocator) -> Formatted {
	sections := make([dynamic]Formatted_Section, 0, 1, allocator)
	append(&sections, Formatted_Section{text = strings.clone(plain_u8_string, allocator)})
	return {sections = sections}
}

// Whether no section has text or a non-empty image.
@(require_results)
formatted_is_empty :: proc(f: ^Formatted) -> bool {
	for &section in f.sections {
		if section.text != "" {
			return false
		}
		if image, ok := &section.image.?; ok && !expression_image_is_empty(image) {
			return false
		}
	}
	return true
}

// Converts a plain string. A `text-field` array is a `["format", ...]`
// expression, which the property value conversion parses before this.
// Not ok, with `error`'s message set, for anything but a string. Returns
// memory from `allocator`; free it with `formatted_destroy`.
convert_formatted :: proc(
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	formatted: Formatted,
	ok: bool,
) {
	if result, is_string := convertible_to_string(value, context.temp_allocator); is_string {
		return formatted_from_plain(result, allocator), true
	}
	convertible_error_set(error, "value must be a string")
	return
}
