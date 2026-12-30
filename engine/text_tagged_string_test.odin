#+test
#+private file
package mln_engine

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(test)
text__tagged_string__tests__images_take_private_use_characters_until_they_run_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	string_ := tagged_string_default()
	defer tagged_string_destroy(&string_)
	tagged_string_add_image_section(&string_, "image_name", .Bottom)
	testing.expect(t, slice.equal(string_.styled_text.text[:], []rune{'\uE000'}))
	image, ok := tagged_string_section_of(&string_, 0).(Section_Image)
	testing.expect(t, ok && image.id == "image_name")

	max_sections := tagged_string_default()
	defer tagged_string_destroy(&max_sections)
	for i in 0 ..< 6401 {
		tagged_string_add_image_section(&max_sections, fmt.tprintf("%d", i), .Bottom)
	}

	testing.expect_value(t, len(max_sections.sections[:]), 6400)
	testing.expect_value(t, max_sections.styled_text.text[:][0], '\uE000')
	testing.expect_value(t, max_sections.styled_text.text[:][6399], '\uF8FF')
}

@(test)
text__tagged_string__tests__a_label_holds_more_than_256_sections :: proc(t: ^testing.T) {
	testkit.begin(t)
	face := face_type("tagged-string-sections", "font", {{0, 0xFFFF}})
	text := tagged_string_default()
	defer tagged_string_destroy(&text)
	for i in 0 ..< 300 {
		font := Glyph_Font_Font_PBF if i % 2 == 0 else face
		tagged_string_add_text_section(&text, {'a'}, section_options_make(1.0, make(Font_Stack), font, nil))
	}
	testing.expect_value(t, text.styled_text.styles[299], 299)
	options := section_options(tagged_string_section_of(&text, 299))
	testing.expect(t, options != nil && options.font == face)
}

@(test)
text__tagged_string__tests__verticalizes_only_glyph_pbf_punctuation :: proc(t: ^testing.T) {
	testkit.begin(t)
	face := face_type("tagged-string-test", "font", {{0, 0xFFFF}})
	string_ := tagged_string_default()
	defer tagged_string_destroy(&string_)
	tagged_string_add_text_section(
		&string_,
		{'-'},
		section_options_make(1.0, make(Font_Stack), Glyph_Font_Font_PBF, nil),
	)
	tagged_string_add_text_section(&string_, {'-'}, section_options_make(1.0, make(Font_Stack), face, nil))
	tagged_string_verticalize_punctuation(&string_)
	testing.expect(t, slice.equal(string_.styled_text.text[:], []rune{'\uFE32', '-'}))
}

// The hash of the font stack of `fonts`.
hash_ :: proc(fonts: ..string) -> Font_Stack_Hash {
	stack := make(Font_Stack)
	defer font_stack_destroy(&stack)
	for font in fonts {
		append(&stack, strings.clone(font))
	}
	return font_stack_hash(&stack)
}

@(test)
text__tagged_string__tests__font_stack_hash_tells_stacks_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, hash_("Open Sans", "Arial"), hash_("Open Sans", "Arial"))
	testing.expect(t, hash_("Open Sans", "Arial") != hash_("Arial", "Open Sans"))
	testing.expect(t, hash_("a", "b") != hash_("ab"))
	testing.expect(t, hash_("a", "b") != hash_("a", "b", ""))
}

// The hashes are keys of the glyph maps that workers and the map exchange, so
// they never change; the oracle wrote the expected values.
@(test)
port__text__tagged_string__font_stack_hash_equals_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, hash_(), 0xbd60acb658c79e45)
	testing.expect_value(t, hash_(""), 0x82707e598a5d5779)
	testing.expect_value(t, hash_("Open Sans", "Arial"), 0xb7b2282abf5a5768)
	testing.expect_value(t, hash_("Noto Sans Regular"), 0x7713be8a19b1bcff)
	testing.expect_value(t, hash_("Noto Sans CJK 中文", "é", ""), 0xd203f9d02b053e40)
}

// A copy owns its text, options and image IDs, shares its shapings, and goes on
// with the images' characters where the original was.
@(test)
port__text__tagged_string__a_clone_owns_all_but_its_shapings :: proc(t: ^testing.T) {
	testkit.begin(t)
	shaped := support.arc_create(Shaped_Text{glyphs = make([dynamic]Shaped_Glyph)}, shaped_text_destroy)
	defer support.arc_release(shaped)
	append(&shaped.glyphs, Shaped_Glyph{id = {code = 5, font = Glyph_Font(7)}})
	string_ := tagged_string_default()
	stack := make(Font_Stack)
	append(&stack, strings.clone("Open Sans"))
	options := section_options_make(1.5, stack, Glyph_Font_Font_PBF, nil)
	testing.expect(t, options.key_section)
	testing.expect_value(t, options.vertical_align, mln_style.Vertical_Align.Bottom)
	testing.expect_value(t, options.font_stack_hash, hash_("Open Sans"))
	tagged_string_add_text_section(&string_, {'a', 'b'}, options)
	shaped_options := section_options_make(1.0, make(Font_Stack), Glyph_Font(7), nil)
	tagged_string_add_shaped_section(&string_, shaped, true, {0, 2}, shaped_options)
	tagged_string_add_image_section(&string_, "icon", .Center)
	first := make([dynamic]rune)
	append(&first, 'x')
	tagged_string_set_unshaped_text(&string_, first)
	// A second text replaces the first.
	second := make([dynamic]rune)
	append(&second, 'y', 'z')
	tagged_string_set_unshaped_text(&string_, second)

	clone := tagged_string_clone(&string_)
	defer tagged_string_destroy(&clone)
	testing.expect_value(t, support.arc_strong_count(&shaped.arc), 3)
	tagged_string_destroy(&string_)
	testing.expect_value(t, support.arc_strong_count(&shaped.arc), 2)

	testing.expect(t, slice.equal(clone.styled_text.text[:], []rune{'a', 'b', SHAPED_GLYPH, '\uE000'}))
	testing.expect(t, slice.equal(clone.styled_text.styles[:], []Section_Index{0, 0, 1, 2}))
	testing.expect(t, slice.equal(tagged_string_logical_text(&clone), []rune{'y', 'z'}))
	text := section_options(&clone.sections[0])
	testing.expect(
		t,
		text != nil && text.scale == 1.5 && len(text.font_stack) == 1 && text.font_stack[0] == "Open Sans",
	)
	section, ok := &clone.sections[1].(Section_Shaped)
	testing.expect(t, ok && section.shaped == shaped && section.direction == .Right_To_Left)
	testing.expect_value(t, section.glyph_range, support.Range(u32){0, 1})
	testing.expect_value(t, section.logical_range, support.Range(u32){0, 2})
	image, image_ok := &clone.sections[2].(Section_Image)
	testing.expect(t, image_ok && image.id == "icon" && image.vertical_align == .Center)
	testing.expect_value(t, section_scale(&clone.sections[2]), 1.0)

	tagged_string_add_image_section(&clone, "next", .Top)
	testing.expect_value(t, clone.styled_text.text[:][4], '\uE001')
}
