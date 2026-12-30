#+test
#+private file
package mln_engine

import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The characters of `s`. The caller frees them.
u :: proc(s: string) -> [dynamic]rune {
	out := make([dynamic]rune)
	for c_ in s {
		append(&out, c_)
	}
	return out
}

// Expects the indices of the opportunities of `text` to equal `expected`.
indices :: proc(t: ^testing.T, text: string, expected: []int, loc := #caller_location) {
	font_stack := make(Font_Stack)
	append(&font_stack, strings.clone("font"))
	string_ := tagged_string_make(u(text), section_options_make(1.0, font_stack, Glyph_Font_Font_PBF, nil))
	defer tagged_string_destroy(&string_)
	line := line_text(&string_)
	defer delete(line)
	found := make([dynamic]int)
	defer delete(found)
	it := opportunities(line, string_.styled_text.styles[:], string_.sections[:])
	for opportunity in opportunities_next(&it) {
		append(&found, opportunity.index)
	}
	testing.expectf(t, slice.equal(found[:], expected), "%q: %v != %v", text, found, expected, loc = loc)
}

// Expects `text` to have exactly the opportunities `expected`.
expect_opportunities :: proc(t: ^testing.T, text: ^Tagged_String, expected: []Opportunity, loc := #caller_location) {
	line := line_text(text)
	defer delete(line)
	found := make([dynamic]Opportunity)
	defer delete(found)
	it := opportunities(line, text.styled_text.styles[:], text.sections[:])
	for opportunity in opportunities_next(&it) {
		append(&found, opportunity)
	}
	testing.expectf(t, slice.equal(found[:], expected), "%v != %v", found, expected, loc = loc)
}

@(test)
text__line_breaks__tests__breaks_after_spaces_and_hyphens :: proc(t: ^testing.T) {
	testkit.begin(t)
	indices(t, "Rue de la Paix", {4, 7, 10})
	indices(t, "Saint-Denis", {6})
	indices(t, "A  B", {3})
}

@(test)
text__line_breaks__tests__breaks_between_ideographs :: proc(t: ^testing.T) {
	testkit.begin(t)
	indices(t, "東京駅", {1, 2})
	// Not before a closing bracket or after an opening one.
	indices(t, "東（京）駅", {1, 4})
}

@(test)
text__line_breaks__tests__keeps_parentheses_and_punctuation_with_their_words :: proc(t: ^testing.T) {
	testkit.begin(t)
	indices(t, "Paris (Centre)", {6})
	indices(t, "Freiburg(Breisgau) Hbf", {8, 19})
	// Not before a parenthesis that ends the text.
	indices(t, "Freiburg(", {})
	indices(t, "St. Mary's, Ely", {4, 12})
}

@(test)
text__line_breaks__tests__breaks_after_zero_width_spaces_and_newlines :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Not before one.
	indices(t, "中\u200B中\u200B", {2})
	text := tagged_string_make(u("a\nb"), section_options_make(1.0, make(Font_Stack), Glyph_Font_Font_PBF, nil))
	defer tagged_string_destroy(&text)
	expect_opportunities(t, &text, {{index = 2, mandatory = true}})
}

@(test)
text__line_breaks__tests__breaks_after_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := tagged_string_default()
	defer tagged_string_destroy(&text)
	tagged_string_add_image_section(&text, "icon", .Bottom)
	tagged_string_add_text_section(
		&text,
		{'a', 'b'},
		section_options_make(1.0, make(Font_Stack), Glyph_Font_Font_PBF, nil),
	)
	expect_opportunities(t, &text, {{index = 1, mandatory = false}})
}

// The indices where the lines of a label of a character of `text` between two
// images 12 wide start, without a limit to their width.
breaks_between_images :: proc(t: ^testing.T, text: rune, expected: []int, loc := #caller_location) {
	images := one_image(14)
	defer image_positions_destroy(&images)
	glyphs := glyph_positions_default()
	defer glyph_positions_destroy(&glyphs)
	string_ := tagged_string_default()
	defer tagged_string_destroy(&string_)
	tagged_string_add_image_section(&string_, "a", .Bottom)
	options := section_options_make(1.0, make(Font_Stack), Glyph_Font_Font_PBF, nil)
	tagged_string_add_text_section(&string_, {text}, options)
	tagged_string_add_image_section(&string_, "a", .Bottom)
	breaks := determine_line_breaks(&string_, 0.0, math.INF_F32, &glyphs, &images, 24.0)
	defer mln_style.sorted_set_destroy(&breaks)
	found := mln_style.sorted_set_iter(&breaks)
	testing.expectf(t, slice.equal(found, expected), "U+%04X: %v != %v", u32(text), found, expected, loc = loc)
}

// The image "a", of `width` with its padding and as high. The caller frees it.
one_image :: proc(width: u16) -> Image_Positions {
	image, err := mln_style.style_image_make(
		strings.clone("a"),
		mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1}),
		1.0,
		false,
		make(mln_style.Image_Stretches),
		make(mln_style.Image_Stretches),
		nil,
		nil,
		nil,
	)
	assert(err == nil, "a valid image")
	defer mln_style.style_image_destroy(&image)
	images := make(Image_Positions)
	images[strings.clone("a")] = image_position_make({w = width, h = width}, &image)
	return images
}

// Text that fits on one line still breaks after each character of UAX #14's
// classes BK, CR, LF and NL.
@(test)
port__text__line_breaks__a_line_breaks_after_each_line_separator :: proc(t: ^testing.T) {
	testkit.begin(t)
	for separator in ([?]rune{'\n', '\u000B', '\u000C', '\r', '\u0085', '\u2028', '\u2029'}) {
		breaks_between_images(t, separator, {2, 3})
	}
	breaks_between_images(t, ' ', {3})
	breaks_between_images(t, 'a', {3})
}

// Four images whose spacing leaves each 8 below zero wide, at a width of 10
// below zero, take a line each: only a break without anything but whitespace
// before it is left out.
@(test)
port__text__line_breaks__lines_of_widths_below_zero_break :: proc(t: ^testing.T) {
	testkit.begin(t)
	images := one_image(14)
	defer image_positions_destroy(&images)
	glyphs := glyph_positions_default()
	defer glyph_positions_destroy(&glyphs)
	string_ := tagged_string_default()
	defer tagged_string_destroy(&string_)
	for _ in 0 ..< 4 {
		tagged_string_add_image_section(&string_, "a", .Bottom)
	}
	breaks := determine_line_breaks(&string_, -20.0, -10.0, &glyphs, &images, 24.0)
	defer mln_style.sorted_set_destroy(&breaks)
	found := mln_style.sorted_set_iter(&breaks)
	testing.expectf(t, slice.equal(found, []int{1, 2, 3, 4}), "%v", found)
}

// What moves the pen: a shaped glyph's advance at its section's scale, with the
// spacing where its cluster advances past 0.01, and an image's width at the text's
// size, multiplied by an em before the division (`f32`s differ in the last bit
// otherwise).
@(test)
port__text__line_breaks__glyphs_without_an_advance_take_no_spacing :: proc(t: ^testing.T) {
	testkit.begin(t)
	images := one_image(5)
	defer image_positions_destroy(&images)
	glyphs := glyph_positions_default()
	defer glyph_positions_destroy(&glyphs)
	shaped := support.arc_create(Shaped_Text{glyphs = make([dynamic]Shaped_Glyph)}, shaped_text_destroy)
	defer support.arc_release(shaped)
	face := Glyph_Font(7)
	for advance, i in ([?]f32{8.0, 0.01, 0.005, 0.25}) {
		glyph := Shaped_Glyph {
			id = {code = 100, font = face},
			cluster = u16(i),
			adjust = {advance = advance},
		}
		append(&shaped.glyphs, glyph)
	}
	string_ := tagged_string_default()
	defer tagged_string_destroy(&string_)
	options := section_options_make(0.5, make(Font_Stack), face, nil)
	tagged_string_add_shaped_section(&string_, shaped, false, {}, options)
	tagged_string_add_image_section(&string_, "a", .Bottom)

	expected := [?]f32{5.0, 0.005, 0.0025, 1.125, 7.857142925262451}
	it := glyph_advances(&string_, 1.0, &glyphs, &images, 10.5)
	i := 0
	for advance in glyph_advances_next(&it) {
		testing.expect_value(t, advance, expected[i])
		i += 1
	}
	testing.expect_value(t, i, len(expected))
}
