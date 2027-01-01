#+test
#+private file
package mln_engine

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

// The caller owns the stack.
font_stack :: proc() -> Font_Stack {
	stack := make(Font_Stack)
	append(&stack, strings.clone("font-stack"))
	return stack
}

pbf_section :: proc(scale: f32) -> Section_Options {
	return section_options_make(scale, font_stack(), Glyph_Font_Font_PBF, nil)
}

// Appends the text `s` as a section with `options`, which it takes ownership
// of.
add_text :: proc(text: ^Tagged_String, s: string, options: Section_Options) {
	chars := u(s)
	defer delete(chars)
	tagged_string_add_text_section(text, chars[:], options)
}

// The glyph of a character of the BMP.
glyph_id :: proc(c_: rune) -> Glyph_ID {
	glyph, ok := glyph_id_from_char(c_)
	assert(ok, "a character of the BMP")
	return glyph
}

// The glyphs of the font stack `stack`, which this adds if it is missing.
stack_glyphs :: proc(glyph_positions: ^Glyph_Positions, stack: Font_Stack_Hash) -> ^Glyph_Positions_Stack {
	return mln_style.entry_or_insert_with(
		mln_style.sorted_map_entry(&glyph_positions.glyphs, stack),
		proc() -> Glyph_Positions_Stack {return glyph_positions_stack_default()},
	)
}

// Glyphs that advance 12 for every character of `string_`, its vertical
// punctuation and its shaped sections' glyphs. The caller frees them.
stub_glyphs :: proc(string_: ^Tagged_String) -> Glyph_Positions {
	metrics := Glyph_Layout {
		left    = 1.0,
		top     = -8.0,
		advance = 12,
	}
	position := Glyph_Position {
		metrics = metrics,
	}
	glyph_positions := glyph_positions_default()
	for i in 0 ..< tagged_string_len(string_) {
		glyphs := make([dynamic]Glyph_ID)
		defer delete(glyphs)
		options: ^Section_Options
		switch &section in tagged_string_section_of(string_, i) {
		case Section_Image:
			continue
		case Section_Shaped:
			options = &section.options
			for glyph in section.shaped.glyphs {
				append(&glyphs, glyph.id)
			}
		case Section_Options:
			options = &section
			c_ := string_.styled_text.text[:][i]
			append(&glyphs, glyph_id(c_))
			if vertical, ok := mln_style.verticalize_punctuation(c_); ok && options.font == Glyph_Font_Font_PBF {
				append(&glyphs, glyph_id(vertical))
			}
		}
		for glyph in glyphs {
			mln_style.sorted_map_insert(stack_glyphs(&glyph_positions, options.font_stack_hash), glyph, position)
		}
	}
	return glyph_positions
}

options :: proc(
	writing_mode: mln_style.Text_Writing_Mode_Type,
	allow_vertical_placement: bool,
	max_width: f32,
) -> Shaping_Options {
	return {
		max_width = max_width,
		line_height = ONE_EM,
		anchor = .Top_Left,
		justify = .Left,
		spacing = 0.0,
		offset = {0.0, 0.0},
		writing_mode = writing_mode,
		allow_vertical_placement = allow_vertical_placement,
		text_size = ONE_EM,
		text_size_at_bucket_zoom = ONE_EM,
	}
}

// The caller frees the shaping.
shape :: proc(string_: ^Tagged_String, options: Shaping_Options, image_positions: ^Image_Positions) -> Shaping {
	options := options
	glyphs := stub_glyphs(string_)
	defer glyph_positions_destroy(&glyphs)
	return shape_text(string_, &options, &glyphs, image_positions)
}

shape_vertical :: proc(string_: ^Tagged_String) -> Shaping {
	image_positions: Image_Positions
	return shape(string_, options(.Vertical, false, 4096.0), &image_positions)
}

shape_horizontal :: proc(string_: ^Tagged_String) -> Shaping {
	image_positions: Image_Positions
	return shape(string_, options(.Horizontal, false, 4096.0), &image_positions)
}

// Each glyph's orientation in a line label: `U` for upright, `-` for along
// the line. In temp memory.
orientations :: proc(shaping: ^Shaping) -> string {
	b := strings.builder_make(context.temp_allocator)
	for glyph in shaping.glyphs {
		strings.write_rune(&b, 'U' if glyph.vertical else '-')
	}
	return strings.to_string(b)
}

// Each glyph's character: U+FFFC OBJECT REPLACEMENT CHARACTER for an image. In
// temp memory.
codes :: proc(shaping: ^Shaping) -> string {
	b := strings.builder_make(context.temp_allocator)
	for glyph in shaping.glyphs {
		switch content in glyph.content {
		case Glyph_ID:
			strings.write_rune(&b, rune(content.code))
		case string:
			strings.write_rune(&b, '\uFFFC')
		}
	}
	return strings.to_string(b)
}

// Expects the orientations of the glyphs of the
// vertical shaping of `string_`.
expect_vertical :: proc(t: ^testing.T, string_: ^Tagged_String, expected: string, loc := #caller_location) {
	shaping := shape_vertical(string_)
	defer shaping_destroy(&shaping)
	testing.expect_value(t, orientations(&shaping), expected, loc)
}

// Whether `content` is the inline image `id`.
is_image :: proc(content: Positioned_Content, id: string) -> bool {
	image, ok := content.(string)
	return ok && image == id
}

// A style's image without stretches or a content box, `width` by `height`. The
// caller frees it.
style_image :: proc(id: string, width, height: u32) -> mln_style.Style_Image {
	image, err := mln_style.style_image_make(
		strings.clone(id),
		mln_style.bitmap_image_make(mln_style.Premultiplied, {width, height}),
		1.0,
		false,
		make(mln_style.Image_Stretches),
		make(mln_style.Image_Stretches),
		nil,
		nil,
		nil,
	)
	assert(err == nil, "a valid image")
	return image
}

@(test)
text__shaping_test__zero_width_spaces_break_lines_that_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		text:      string,
		// The maximum width in ems.
		max_width: f32,
		lines:     int,
	}
	cases := [?]Case {
		{"中中\u200B中中\u200B中中\u200B中中中中中中\u200B中中", 5.0, 3},
		{"中中\u200B中", 1.0, 2},
		{"中中\u200B", 2.0, 1},
		// At a width of 0, every zero width space breaks.
		{"中中\u200B中\u200B中", 0.0, 3},
		// No empty line before leading whitespace or after a newline.
		{" 中中", 0.0, 2},
		{"中\n 中", 0.0, 2},
		// No line starts at a zero width space.
		{"\u200B\u200B\u200B\u200B\u200B", 1.0, 1},
	}
	// Only 中 has a glyph, 21 wide.
	metrics := Glyph_Layout {
		left    = 2.0,
		top     = -8.0,
		advance = 21,
	}
	glyph_positions := glyph_positions_default()
	defer glyph_positions_destroy(&glyph_positions)
	stack := font_stack()
	defer font_stack_destroy(&stack)
	mln_style.sorted_map_insert(
		stack_glyphs(&glyph_positions, font_stack_hash(&stack)),
		glyph_id('中'),
		Glyph_Position{metrics = metrics},
	)
	for case_ in cases {
		string_ := tagged_string_make(u(case_.text), pbf_section(1.0))
		defer tagged_string_destroy(&string_)
		shaping_options := options(.Horizontal, false, case_.max_width * ONE_EM)
		shaping_options.text_size = 16.0
		shaping_options.text_size_at_bucket_zoom = 16.0
		image_positions: Image_Positions
		shaping := shape_text(&string_, &shaping_options, &glyph_positions, &image_positions)
		defer shaping_destroy(&shaping)
		testing.expectf(
			t,
			len(shaping.lines) == case_.lines,
			"%q at %v ems: %v != %v",
			case_.text,
			case_.max_width,
			len(shaping.lines),
			case_.lines,
		)
	}
}

// Which characters of a line label stand upright on a vertical line. The
// render suite's vertical line labels pin the cases of Han text with Latin
// letters and ASCII digits.
@(test)
text__shaping_test__line_labels_stand_upright_the_characters_of_vertical_writing :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		text:         string,
		orientations: string,
	}
	cases := [?]Case {
		// Digits of any length, and short codes of uppercase letters and
		// digits, in any script with case, stand with the Han around them.
		{"国道1234号", "UUUUUUU"},
		{"国道A号", "UUUU"},
		{"JR山手線", "UUUUU"},
		{"国道\u041C1号", "UUUUU"},
		{"国道১২号", "UUUUU"},
		// Lowercase letters, scripts without case, and characters with a
		// combining mark turn with the line.
		{"国道α号", "UU-U"},
		{"国道ب号", "UU-U"},
		{"国道e\u0301号", "UU--U"},
		{"国道1\u0301号", "UU--U"},
		{"国道١٢号", "UU--U"},
		{"銀座Ginza通り", "UU-----UU"},
		{"国道3.5km", "UU-----"},
	}
	for case_ in cases {
		string_ := tagged_string_make(u(case_.text), pbf_section(1.0))
		defer tagged_string_destroy(&string_)
		shaping := shape_vertical(&string_)
		defer shaping_destroy(&shaping)
		found := orientations(&shaping)
		testing.expectf(t, found == case_.orientations, "%q: %s != %s", case_.text, found, case_.orientations)
	}
}

@(test)
text__shaping_test__writing_mode_and_vertical_placement_decide_the_orientation_of_every_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	string_ := tagged_string_make(u("two 身什戰"), pbf_section(1.0))
	defer tagged_string_destroy(&string_)
	image_positions: Image_Positions
	horizontal := shape(&string_, options(.Horizontal, false, 4096.0), &image_positions)
	defer shaping_destroy(&horizontal)
	testing.expect_value(t, orientations(&horizontal), "-------")
	// A point label placed vertically stands every character but whitespace.
	placed := shape(&string_, options(.Vertical, true, 4096.0), &image_positions)
	defer shaping_destroy(&placed)
	testing.expect_value(t, orientations(&placed), "UUU-UUU")
}

@(test)
text__shaping_test__a_missing_glyph_leaves_the_orientations_of_the_others :: proc(t: ^testing.T) {
	testkit.begin(t)
	string_ := tagged_string_make(u("what 国21号"), pbf_section(1.0))
	defer tagged_string_destroy(&string_)
	glyph_positions := stub_glyphs(&string_)
	defer glyph_positions_destroy(&glyph_positions)
	for &glyphs in mln_style.sorted_map_values(&glyph_positions.glyphs) {
		mln_style.sorted_map_remove(&glyphs, glyph_id('w'))
	}
	shaping_options := options(.Vertical, false, 4096.0)
	image_positions: Image_Positions
	shaping := shape_text(&string_, &shaping_options, &glyph_positions, &image_positions)
	defer shaping_destroy(&shaping)
	testing.expect_value(t, codes(&shaping), "hat 国21号")
	testing.expect_value(t, orientations(&shaping), "----UUUU")
}

@(test)
text__shaping_test__sections_of_another_kind_end_an_upright_run :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Sections of glyph PBFs at other scales are one run: four letters turn.
	scaled := tagged_string_default()
	defer tagged_string_destroy(&scaled)
	add_text(&scaled, "AB", pbf_section(1.0))
	add_text(&scaled, "CD", pbf_section(0.5))
	expect_vertical(t, &scaled, "----")

	// An image splits them into two runs of two, which stand.
	with_image := tagged_string_default()
	defer tagged_string_destroy(&with_image)
	add_text(&with_image, "AB", pbf_section(1.0))
	tagged_string_add_image_section(&with_image, "image", .Bottom)
	add_text(&with_image, "CD", pbf_section(1.0))
	image := style_image("image", 12, 24)
	defer mln_style.style_image_destroy(&image)
	image_positions := make(Image_Positions)
	defer image_positions_destroy(&image_positions)
	image_positions[strings.clone("image")] = image_position_make(Rect_U16{x = 0, y = 0, w = 14, h = 26}, &image)
	shaping := shape(&with_image, options(.Vertical, false, 4096.0), &image_positions)
	defer shaping_destroy(&shaping)
	testing.expect_value(t, orientations(&shaping), "UU-UU")
	if testing.expect(
		t,
		len(shaping.lines) > 0 && len(shaping_line_glyphs(&shaping, shaping.lines[0])) > 2,
		"the image has no glyph",
	) {
		testing.expect(t, is_image(shaping_line_glyphs(&shaping, shaping.lines[0])[2].content, "image"))
	}
	testing.expect_value(t, shaping.images, Text_Images.Inline)

	// So does a section of a font face, whose glyphs turn.
	face := face_type("shaping-test-native", "font-stack", {{0, 0xffff}})
	with_face := tagged_string_default()
	defer tagged_string_destroy(&with_face)
	add_text(&with_face, "AB", pbf_section(1.0))
	add_text(&with_face, "C", section_options_make(1.0, font_stack(), face, nil))
	add_text(&with_face, "D", pbf_section(1.0))
	expect_vertical(t, &with_face, "UU-U")
}

@(test)
text__shaping_test__an_inline_image_stands_upright_where_the_layer_places_text_vertically :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := tagged_string_default()
	defer tagged_string_destroy(&text)
	tagged_string_add_image_section(&text, "tall-image", .Bottom)
	tall_image := style_image("tall-image", 12, 24)
	defer mln_style.style_image_destroy(&tall_image)
	image_positions := make(Image_Positions)
	defer image_positions_destroy(&image_positions)
	image_positions[strings.clone("tall-image")] = image_position_make(
		Rect_U16{x = 0, y = 0, w = 14, h = 26},
		&tall_image,
	)

	allow_vertical_placement := true
	shaping := shape(&text, options(.Vertical, allow_vertical_placement, 4096.0), &image_positions)
	defer shaping_destroy(&shaping)

	if !testing.expect(
		t,
		len(shaping.lines) > 0 && len(shaping_line_glyphs(&shaping, shaping.lines[0])) > 0,
		"the image has no glyph",
	) {
		return
	}
	image := &shaping_line_glyphs(&shaping, shaping.lines[0])[0]
	testing.expect(t, is_image(image.content, "tall-image"))
	testing.expect(t, image.vertical)
	testing.expectf(
		t,
		image.metrics.advance == 24,
		"an upright image advances by its height: %v != 24",
		image.metrics.advance,
	)
}

// A label with a section of glyphs that a font face shaped, standing in as
// "XY", between sections drawn from glyph PBFs. Copies `adjusts`; the caller
// frees the label.
label_with_shaped_section :: proc(before: string, rtl: bool, after: string, adjusts: []Glyph_Adjust) -> Tagged_String {
	shaped_type := face_type("shaping-test-shaped", "font-stack", {{0, 0xffff}})
	text := tagged_string_default()
	if before != "" {
		add_text(&text, before, pbf_section(1.0))
	}
	shaped := support.arc_create(Shaped_Text{glyphs = make([dynamic]Shaped_Glyph)}, shaped_text_destroy)
	defer support.arc_release(shaped)
	for c_, i in ([2]rune{'X', 'Y'}) {
		adjust := adjusts[i] if i < len(adjusts) else Glyph_Adjust{advance = 12.0}
		id := Glyph_ID {
			code = u16(c_),
			font = shaped_type,
		}
		append(&shaped.glyphs, Shaped_Glyph{id = id, cluster = u16(i), adjust = adjust})
	}
	tagged_string_add_shaped_section(&text, shaped, rtl, {}, section_options_make(1.0, font_stack(), shaped_type, nil))
	if after != "" {
		add_text(&text, after, pbf_section(1.0))
	}
	return text
}

@(test)
text__shaping_test__a_right_to_left_shaped_section_takes_its_place_in_the_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		before:        string,
		right_to_left: bool,
		after:         string,
		// The glyphs from left to right.
		glyphs:        string,
	}
	cases := [?]Case {
		// A label that starts right to left reads from the right.
		{"", true, " Erbil", "Erbil XY"},
		{"", true, " 12", "12 XY"},
		{"Erbil ", true, "", "Erbil XY"},
		{"a ", false, " b", "a XY b"},
	}
	for case_ in cases {
		label := label_with_shaped_section(case_.before, case_.right_to_left, case_.after, {})
		defer tagged_string_destroy(&label)
		shaping := shape_horizontal(&label)
		defer shaping_destroy(&shaping)
		found := codes(&shaping)
		testing.expectf(t, found == case_.glyphs, "%q %q: %q != %q", case_.before, case_.after, found, case_.glyphs)
	}
}

@(test)
text__shaping_test__a_shaped_section_keeps_its_advances_when_it_moves :: proc(t: ^testing.T) {
	testkit.begin(t)
	adjusts := [?]Glyph_Adjust {
		{x_offset = 0.0, y_offset = 0.0, advance = 5.0},
		{x_offset = 0.0, y_offset = 0.0, advance = 7.0},
	}
	label := label_with_shaped_section("", true, " 12", adjusts[:])
	defer tagged_string_destroy(&label)
	shaping := shape_horizontal(&label)
	defer shaping_destroy(&shaping)
	if !testing.expect(
		t,
		len(shaping.lines) > 0 && len(shaping_line_glyphs(&shaping, shaping.lines[0])) > 4,
		"too few glyphs",
	) {
		return
	}
	glyphs := shaping_line_glyphs(&shaping, shaping.lines[0])[:]
	testing.expect_value(t, codes(&shaping), "12 XY")
	testing.expect_value(t, glyphs[4].x - glyphs[3].x, 5.0)
}

@(test)
text__shaping_test__shaped_glyphs_take_up_their_advances_on_a_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	adjusts := [?]Glyph_Adjust {
		{x_offset = 0.0, y_offset = 0.0, advance = 100.0},
		{x_offset = 0.0, y_offset = 0.0, advance = 100.0},
	}
	text := label_with_shaped_section("", false, " ab", adjusts[:])
	defer tagged_string_destroy(&text)
	image_positions: Image_Positions
	shaping := shape(&text, options(.Horizontal, false, 150.0), &image_positions)
	defer shaping_destroy(&shaping)
	testing.expect_value(t, len(shaping.lines), 2)
}

@(test)
text__shaping_test__wrapped_shaped_section_preserves_original_section_index_and_crlf_breaks_once :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	shaped_type := face_type("shaping-test-split", "font-stack", {{0, 0xffff}})
	logical := u("A\r\nB C")
	shaped := support.arc_create(Shaped_Text{glyphs = make([dynamic]Shaped_Glyph)}, shaped_text_destroy)
	defer support.arc_release(shaped)
	for c_, i in logical {
		id := Glyph_ID {
			code = u16(c_),
			font = shaped_type,
		}
		advance := f32(0.0) if c_ == '\r' || c_ == '\n' else 20.0
		append(&shaped.glyphs, Shaped_Glyph{id = id, cluster = u16(i), adjust = {advance = advance}})
	}

	text := tagged_string_default()
	defer tagged_string_destroy(&text)
	// Prefix section 0 so the shaped section is at index 1.
	add_text(&text, "", pbf_section(1.0))
	tagged_string_add_shaped_section(
		&text,
		shaped,
		false,
		{0, len(logical)},
		section_options_make(1.0, font_stack(), shaped_type, nil),
	)
	tagged_string_set_unshaped_text(&text, logical)

	image_positions: Image_Positions
	shaping := shape(&text, options(.Horizontal, false, 25.0), &image_positions)
	defer shaping_destroy(&shaping)
	// CRLF breaks once ("A" then "B" then "C") with no extra blank line.
	expected := [3]rune{'A', 'B', 'C'}
	if !testing.expect_value(t, len(shaping.lines), len(expected)) {
		return
	}
	for line, i in shaping.lines {
		glyphs := shaping_line_glyphs(&shaping, line)
		if !testing.expect_value(t, len(glyphs), 1) {
			continue
		}
		// Every glyph of the split lines keeps its original section index.
		testing.expect_value(t, glyphs[0].section_index, 1)
		id, ok := glyphs[0].content.(Glyph_ID)
		testing.expect(t, ok && rune(id.code) == expected[i])
	}
}

@(test)
text__shaping_test__fit_to_text_divides_the_text_and_padding_by_the_icon_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_image_ := style_image("test", 20, 20)
	defer mln_style.style_image_destroy(&style_image_)
	image := image_position_make(Rect_U16{x = 0, y = 0, w = 22, h = 22}, &style_image_)
	defer image_position_destroy(&image)
	glyphs := slice.clone_to_dynamic(
		[]Positioned_Glyph {
			{
				content = Glyph_ID{code = 32},
				x = 0.0,
				y = 0.0,
				vertical = false,
				scale = 1.0,
				rect = Rect_U16{},
				metrics = Glyph_Layout{},
				section_index = 0,
			},
		},
	)
	text := Shaping {
		glyphs = glyphs,
		lines = slice.clone_to_dynamic([]Positioned_Line{{len = 1}}),
		bounds = Glyph_Bounds{left = -60.0, top = -10.0, right = 20.0, bottom = 30.0},
	}
	defer shaping_destroy(&text)
	fit :: proc(
		image: ^Image_Position,
		text: ^Shaping,
		fit: mln_style.Icon_Text_Fit_Type,
		icon_size: f32,
	) -> Glyph_Bounds {
		icon := positioned_icon_make(image, {0.0, 0.0}, .Center)
		defer positioned_icon_destroy(&icon)
		positioned_icon_fit_to_text(&icon, text, fit, {5.0, 10.0, 5.0, 10.0}, {4.0, 6.0}, 0.5, icon_size)
		return icon.bounds
	}

	// The text at half size, -30..10 by -5..15, and its padding, halved,
	// then offset in the units that the icon size scales.
	testing.expect_value(
		t,
		fit(&image, &text, .Both, 2.0),
		Glyph_Bounds{left = -16.0, top = 1.0, right = 14.0, bottom = 16.0},
	)
	// On the axis it doesn't fit, the image keeps its own size, centred on
	// the fitted text.
	testing.expect_value(
		t,
		fit(&image, &text, .Width, 2.0),
		Glyph_Bounds{left = -16.0, top = -1.5, right = 14.0, bottom = 18.5},
	)
	testing.expect_value(
		t,
		fit(&image, &text, .Height, 2.0),
		Glyph_Bounds{left = -11.0, top = 1.0, right = 9.0, bottom = 16.0},
	)
	// An icon of no size keeps the text's size.
	testing.expect_value(t, fit(&image, &text, .Both, 0.0), fit(&image, &text, .Both, 1.0))
}

@(test)
text__shaping_test__shape_text_into_matches_shape_text_across_reused_output :: proc(t: ^testing.T) {
	testkit.begin(t)
	shaping_options := options(.Horizontal, false, 4.0 * ONE_EM)
	images: Image_Positions
	reused := shaping_default()
	defer shaping_destroy(&reused)
	for text in ([?]string{"Alpha Beta Gamma Delta", "Hi", "", "One Two Three"}) {
		string_ := tagged_string_default()
		defer tagged_string_destroy(&string_)
		add_text(&string_, text, pbf_section(1.0))
		glyphs := stub_glyphs(&string_)
		defer glyph_positions_destroy(&glyphs)
		shape_text_into(&string_, &shaping_options, &glyphs, &images, &reused)
		shaping := shape_text(&string_, &shaping_options, &glyphs, &images)
		defer shaping_destroy(&shaping)
		testing.expectf(t, shaping_equal(&reused, &shaping), "%q", text)
	}
}
