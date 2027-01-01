#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The label's text without its ends' whitespace, in temp memory.
trimmed :: proc(text: ^Tagged_String) -> string {
	line := line_trimmed(line_make(text))
	return utf8.runes_to_string(line.text, context.temp_allocator)
}

// The characters of `s`. The caller frees them.
u :: proc(s: string) -> [dynamic]rune {
	out := make([dynamic]rune)
	for c_ in s {
		append(&out, c_)
	}
	return out
}

// Appends the text `s` as a section with `options`, which it takes ownership
// of.
add_text :: proc(text: ^Tagged_String, s: string, options: Section_Options) {
	chars := u(s)
	defer delete(chars)
	tagged_string_add_text_section(text, chars[:], options)
}

@(test)
text__shaping__tests__lines_trim_their_whitespace :: proc(t: ^testing.T) {
	testkit.begin(t)
	options :: proc(scale := f32(1.0)) -> Section_Options {
		options := section_options_make(1.0, make(Font_Stack), Glyph_Font_Font_PBF, nil)
		options.scale = scale
		return options
	}
	basic := tagged_string_make(u(" \t\ntrim that and not this  \n\t"), options())
	defer tagged_string_destroy(&basic)
	testing.expect_value(t, trimmed(&basic), "trim that and not this")

	two_sections := tagged_string_default()
	defer tagged_string_destroy(&two_sections)
	add_text(&two_sections, " \t\ntrim that", options(1.5))
	add_text(&two_sections, " and not this  \n\t", options(0.5))
	testing.expect_value(t, trimmed(&two_sections), "trim that and not this")

	empty := tagged_string_make(u("\n\t\u000B \r  \t\n"), options())
	defer tagged_string_destroy(&empty)
	testing.expect_value(t, trimmed(&empty), "")

	no_trim := tagged_string_make(u("no trim!"), options())
	defer tagged_string_destroy(&no_trim)
	testing.expect_value(t, trimmed(&no_trim), "no trim!")
}

@(test)
text__shaping__tests__keeps_whitespace_of_font_sections :: proc(t: ^testing.T) {
	testkit.begin(t)
	face := face_type("shaping-trim-test", "font", {{0, 0xFFFF}})
	text := tagged_string_default()
	defer tagged_string_destroy(&text)
	add_text(&text, "  a", section_options_make(1.0, make(Font_Stack), Glyph_Font_Font_PBF, nil))
	add_text(&text, " b ", section_options_make(1.0, make(Font_Stack), face, nil))
	add_text(&text, "  ", section_options_make(1.0, make(Font_Stack), Glyph_Font_Font_PBF, nil))
	testing.expect_value(t, trimmed(&text), "a b ")
}

@(test)
text__shaping__tests__anchor_alignment_and_justification_agree :: proc(t: ^testing.T) {
	testkit.begin(t)
	anchors := [?]mln_style.Symbol_Anchor_Type {
		.Center,
		.Left,
		.Right,
		.Top,
		.Bottom,
		.Top_Left,
		.Top_Right,
		.Bottom_Left,
		.Bottom_Right,
	}
	for anchor in anchors {
		testing.expect_value(t, anchor_alignment(anchor).x, justify_factor(anchor_justification(anchor)))
	}
	testing.expect_value(t, anchor_alignment(.Bottom_Left), [2]f32{0.0, 1.0})
}

// A corpus test of label layout against an oracle.
//
// Pseudorandom cases go through the package's procs as they went through the
// oracle's, which made the same cases with the same generator;
// testdata/engine-text-03/corpus.txt holds a hash of what it returned for each.

// odinfmt: disable
pools := [?][]u32 {
	{0x61, 0x62, 0x63, 0x67, 0x7A, 0xE9, 0xDF},
	{0x41, 0x42, 0x4A, 0x52, 0x58},
	{0x30, 0x31, 0x32, 0x39},
	{0x20, 0x20, 0x20, 0x09, 0x0A, 0x0D, 0x0B, 0x85, 0x2028, 0x2029, 0xA0, 0x3000},
	{0x2D, 0x2013, 0x2E, 0x2C, 0x21, 0x3F, 0x27, 0x22, 0x2F, 0x3A, 0x25, 0x2B, 0x2026},
	{0x28, 0x29, 0x5B, 0x5D, 0x3C, 0x3E, 0xAB, 0xBB, 0x2264, 0xFF08, 0xFF09, 0x300C, 0x300D, 0x3001, 0x3002},
	{0x200B, 0x200B, 0x200C, 0x200D, 0x200E, 0x200F, 0x61C},
	{0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069},
	{0x627, 0x628, 0x62A, 0x644, 0x645, 0x644, 0x627, 0x625, 0x623, 0x622, 0x621, 0x629, 0x649, 0x64A, 0x648},
	{0x644, 0x644, 0x627, 0x625, 0x640, 0x64E, 0x651},
	{0x64B, 0x64C, 0x64D, 0x64E, 0x64F, 0x650, 0x651, 0x652, 0x670, 0x610, 0x301, 0xFE0F, 0x3099, 0xE0100},
	{0xFE80, 0xFE8D, 0xFE91, 0xFEFB, 0xFEFC, 0xFEF5, 0xFE76, 0xFE7D, 0xFB50, 0xFBE8, 0xFDF2, 0xFEFF},
	{0x660, 0x661, 0x662, 0x6F3, 0x6F9, 0x66A, 0x66B, 0x600, 0x6DD, 0x8E2, 0x110BD, 0x750},
	{0x5D0, 0x5D1, 0x5D2, 0x5DC, 0x5B7},
	{0x6771, 0x4EAC, 0x99C5, 0x56FD, 0x9053, 0x53F7},
	{0x304B, 0x30FC, 0x30A2, 0x3083, 0xAC00},
	{0x1F600, 0x10900, 0x1E900, 0x20000, 0x1F1E6, 0x1F1E7},
	{0x41C, 0x410, 0x430, 0x9E7, 0x9E8, 0xE01, 0xE32, 0x1781, 0x17D2, 0x915, 0x93F, 0x180E, 0xAD},
}
// odinfmt: enable

stacks := [?][]string{{"Open Sans"}, {"Open Sans", "Arial"}, {}}
scales := [?]f32{1.0, 1.0, 0.5, 1.5, 2.25, 0.8}
advances := [?]f32{0.0, 0.005, 5.0, 7.25, 12.5, -3.0, 24.0}
max_widths := [?]f32{0.0, 24.0, 60.0, 120.0, 240.0, 4096.0, math.INF_F32}
line_heights := [?]f32{24.0, 28.8, 36.0}
spacings := [?]f32{0.0, 0.0, 2.4, -1.0}
offsets := [?]f32{0.0, 0.0, 12.0, -7.3}
text_sizes := [?]f32{16.0, 24.0, 10.5}
icon_sizes := [?]f32{1.0, 2.0, 0.0, 0.7}
image_ids := [?]string{"a", "b", "c", "missing"}
vertical_aligns := [?]mln_style.Vertical_Align{.Bottom, .Center, .Top}
anchor_types := [?]mln_style.Symbol_Anchor_Type {
	.Center,
	.Left,
	.Right,
	.Top,
	.Bottom,
	.Top_Left,
	.Top_Right,
	.Bottom_Left,
	.Bottom_Right,
}
justifies := [?]mln_style.Text_Justify_Type{.Auto, .Center, .Left, .Right}
fits := [?]mln_style.Icon_Text_Fit_Type{.Both, .Width, .Height}
text_fits := [?]Maybe(mln_style.Text_Fit){nil, .Stretch_Or_Shrink, .Stretch_Only, .Proportional}
contents := [?]Maybe(mln_style.Image_Content) {
	nil,
	mln_style.Image_Content{left = 2.0, top = 3.0, right = 12.0, bottom = 9.0},
	mln_style.Image_Content{left = 1.0, top = 1.0, right = 5.0, bottom = 15.0},
	mln_style.Image_Content{left = 4.0, top = 2.0, right = 4.0, bottom = 10.0},
}

// SplitMix64.
Rng :: distinct u64

rng_next :: proc(rng: ^Rng) -> u64 {
	rng^ += 0x9E3779B97F4A7C15
	z := u64(rng^)
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	return z ~ (z >> 31)
}

below :: proc(rng: ^Rng, n: int) -> int {
	return int(rng_next(rng) % u64(n))
}

pick :: proc(rng: ^Rng, values: []$T) -> T {
	return values[below(rng, len(values))]
}

// Up to `max_runs` runs of 1 to 5 characters of one pool each. The caller frees
// them.
random_text :: proc(rng: ^Rng, max_runs: int) -> [dynamic]rune {
	text := make([dynamic]rune)
	runs := below(rng, max_runs + 1)
	for _ in 0 ..< runs {
		pool := pick(rng, pools[:])
		count := 1 + below(rng, 5)
		for _ in 0 ..< count {
			append(&text, rune(pick(rng, pool)))
		}
	}
	return text
}

// FNV-1a over 32-bit words.
Hash :: distinct u64
HASH_START :: Hash(0xCBF29CE484222325)

hash_word :: proc(hash_: ^Hash, word: u32) {
	hash_^ = (hash_^ ~ Hash(word)) * 0x00000100000001B3
}

hash_float :: proc(hash_: ^Hash, value: f32) {
	hash_word(hash_, 0x7FC00000 if value != value else transmute(u32)value)
}

hash_text :: proc(hash_: ^Hash, text: []rune) {
	hash_word(hash_, u32(len(text)))
	for c_ in text {
		hash_word(hash_, u32(c_))
	}
}

hash_bounds :: proc(hash_: ^Hash, bounds: Glyph_Bounds) {
	hash_float(hash_, bounds.left)
	hash_float(hash_, bounds.top)
	hash_float(hash_, bounds.right)
	hash_float(hash_, bounds.bottom)
}

hash_shaping :: proc(hash_: ^Hash, shaping: ^Shaping, images: ^Image_Positions) {
	hash_word(hash_, u32(len(shaping.lines)))
	for line in shaping.lines {
		hash_float(hash_, line.line_offset)
		hash_word(hash_, line.len)
		for glyph in shaping_line_glyphs(shaping, line) {
			size: [2]u32
			switch content in glyph.content {
			case Glyph_ID:
				hash_word(hash_, u32(content.code))
				hash_word(hash_, u32(u16(content.font)))
				size = random_glyph_size(content)
			case string:
				hash_word(hash_, 0xFFFFFFFF)
				for i in 0 ..< len(content) {
					hash_word(hash_, u32(content[i]))
				}
				displayed := image_position_display_size(&images[content])
				size = {support.saturating_cast(u32, displayed.x), support.saturating_cast(u32, displayed.y)}
			}
			hash_float(hash_, glyph.x)
			hash_float(hash_, glyph.y)
			hash_word(hash_, u32(glyph.vertical))
			hash_float(hash_, glyph.scale)
			hash_word(hash_, u32(glyph.rect.x))
			hash_word(hash_, u32(glyph.rect.y))
			hash_word(hash_, u32(glyph.rect.w))
			hash_word(hash_, u32(glyph.rect.h))
			hash_word(hash_, size.x)
			hash_word(hash_, size.y)
			hash_float(hash_, glyph.metrics.left)
			hash_float(hash_, glyph.metrics.top)
			hash_word(hash_, glyph.metrics.advance)
			hash_word(hash_, u32(glyph.metrics.texture_scale == 2.0))
			hash_word(hash_, u32(glyph.section_index))
			hash_word(hash_, glyph.group)
		}
	}
	hash_bounds(hash_, shaping.bounds)
	hash_word(hash_, u32(shaping.verticalizable))
	hash_word(hash_, u32(shaping.images == .Inline))
}

text_case :: proc(case_: int) -> u64 {
	rng := Rng(case_)
	hash_ := HASH_START
	text := random_text(&rng, 8)
	defer delete(text)
	hash_text(&hash_, text[:])
	shaped := shape_arabic(text[:])
	hash_word(&hash_, u32(raw_data(shaped) == raw_data(text)))
	hash_text(&hash_, shaped)
	hash_word(&hash_, u32(starts_right_to_left(text[:])))
	runs := visual_runs(text[:])
	defer {
		support.destroy_all(runs[:], bi_di_run_destroy)
		delete(runs, context.allocator)
	}
	hash_word(&hash_, u32(len(runs)))
	for run in runs {
		hash_word(&hash_, u32(run.start))
		hash_word(&hash_, u32(run.rtl))
		hash_text(&hash_, run.text[:])
	}
	return u64(hash_)
}

FACE :: Glyph_Font(7)

random_section_options :: proc(rng: ^Rng, font: Glyph_Font) -> Section_Options {
	scale := pick(rng, scales[:])
	stack := make(Font_Stack)
	for name in pick(rng, stacks[:]) {
		append(&stack, strings.clone(name))
	}
	options := section_options_make(scale, stack, font, nil)
	options.vertical_align = pick(rng, vertical_aligns[:])
	return options
}

// The caller frees the label. Some of its shaped sections have the characters
// that they were shaped from.
random_label :: proc(rng: ^Rng) -> Tagged_String {
	label := tagged_string_default()
	logical := make([dynamic]rune)
	sections := 1 if below(rng, 5) < 2 else 1 + below(rng, 5)
	for _ in 0 ..< sections {
		kind := below(rng, 9)
		switch kind {
		case 0 ..= 4:
			options := random_section_options(rng, FACE if kind == 4 else Glyph_Font_Font_PBF)
			text := random_text(rng, 4)
			defer delete(text)
			tagged_string_add_text_section(&label, text[:], options)
		case 5, 6:
			options := random_section_options(rng, FACE)
			range := support.Range(int){len(logical), len(logical)}
			if below(rng, 3) != 0 {
				text := random_text(rng, 4)
				append(&logical, ..text[:])
				delete(text)
				range.end = len(logical)
			}
			characters := range.end - range.start
			len_ := below(rng, 6) if characters == 0 else below(rng, 2 * characters + 1)
			shaped := support.arc_create(Shaped_Text{glyphs = make([dynamic]Shaped_Glyph)}, shaped_text_destroy)
			defer support.arc_release(shaped)
			right_to_left := below(rng, 2) == 1
			for i in 0 ..< len_ {
				// Clusters in the order of the text or against it, some of
				// them of several glyphs or characters, or out of order.
				cluster := i
				if characters != 0 {
					cluster = i * characters / len_
					if right_to_left {
						cluster = characters - 1 - cluster
					}
					if below(rng, 8) == 0 {
						cluster = below(rng, characters + 1)
					}
				}
				id := Glyph_ID {
					code = u16(100 + below(rng, 50)),
					font = FACE,
				}
				flags: Glyph_Flags
				if below(rng, 4) == 0 {
					flags = {.Unsafe_To_Break}
				}
				x, y := pick(rng, offsets[:]), pick(rng, offsets[:])
				adjust := Glyph_Adjust {
					x_offset = x,
					y_offset = y,
					advance  = pick(rng, advances[:]),
				}
				append(&shaped.glyphs, Shaped_Glyph{id = id, cluster = u16(cluster), flags = flags, adjust = adjust})
			}
			if kind == 5 {
				tagged_string_add_shaped_section(&label, shaped, right_to_left, range, options)
			} else {
				tagged_string_add_upright_section(&label, shaped, range, options)
			}
		case:
			id := pick(rng, image_ids[:])
			tagged_string_add_image_section(&label, id, pick(rng, vertical_aligns[:]))
		}
	}
	if below(rng, 4) == 0 {
		tagged_string_verticalize_punctuation(&label)
	}
	if len(logical) != 0 {
		tagged_string_set_unshaped_text(&label, logical)
	} else {
		delete(logical)
		if below(rng, 4) == 0 {
			tagged_string_set_unshaped_text(&label, random_text(rng, 3))
		}
	}
	return label
}

// The size of the glyph's bitmap, from its code alone.
random_glyph_size :: proc(glyph: Glyph_ID) -> [2]u32 {
	h := u32(glyph.code) * 2_654_435_761
	return {h & 31, (h >> 5) & 31}
}

// The glyph's place, from its code alone; false where the map lacks it.
random_glyph_position :: proc(glyph: Glyph_ID) -> (position: Maybe(Glyph_Position), ok: bool) {
	h := u32(glyph.code) * 2_654_435_761
	switch h >> 28 {
	case 0:
		return nil, false
	case 1:
		return nil, true
	}
	return Glyph_Position {
			rect = {x = u16(h & 0xFF), y = u16((h >> 8) & 0xFF), w = 10, h = 18},
			metrics = {
				left = f32((h >> 10) & 15) - 4.0,
				top = -f32((h >> 14) & 15),
				advance = (h >> 19) & 31,
				texture_scale = 2.0 if h & 1 == 1 else 1.0,
			},
		},
		true
}

// The caller frees the positions.
random_glyph_positions :: proc(label: ^Tagged_String) -> Glyph_Positions {
	positions := glyph_positions_default()
	for i in 0 ..< tagged_string_len(label) {
		section := tagged_string_section_of(label, i)
		options := section_options(section)
		if options == nil {
			continue
		}
		glyphs := make([dynamic]Glyph_ID, context.temp_allocator)
		if shaped, ok := &section.(Section_Shaped); ok {
			for glyph in shaped.shaped.glyphs {
				append(&glyphs, glyph.id)
			}
		} else {
			c_ := label.styled_text.text[:][i]
			if glyph, in_bmp := glyph_id_from_char(c_); in_bmp {
				append(&glyphs, glyph)
			}
			if form, has_form := mln_style.verticalize_punctuation(c_); has_form {
				if glyph, in_bmp := glyph_id_from_char(form); in_bmp {
					append(&glyphs, glyph)
				}
			}
		}
		stack := mln_style.entry_or_insert_with(
			mln_style.sorted_map_entry(&positions.glyphs, font_stack_hash(&options.font_stack)),
			proc() -> Glyph_Positions_Stack {return glyph_positions_stack_default()},
		)
		for glyph in glyphs {
			if position, ok := random_glyph_position(glyph); ok {
				mln_style.sorted_map_insert(stack, glyph, position)
			}
		}
	}
	return positions
}

// The place at `rect` of an image `width` by `height`. The caller frees it.
image_at :: proc(
	rect: Rect_U16,
	width, height: u32,
	pixel_ratio: f32,
	content: Maybe(mln_style.Image_Content),
	fit_width, fit_height: Maybe(mln_style.Text_Fit),
) -> Image_Position {
	image, err := mln_style.style_image_make(
		strings.clone("image"),
		mln_style.bitmap_image_make(mln_style.Premultiplied, {width, height}),
		pixel_ratio,
		false,
		make(mln_style.Image_Stretches),
		make(mln_style.Image_Stretches),
		content,
		fit_width,
		fit_height,
	)
	assert(err == nil, "a valid image")
	defer mln_style.style_image_destroy(&image)
	return image_position_make(rect, &image)
}

label_case :: proc(case_: int) -> u64 {
	rng := Rng(1_000_000 + case_)
	hash_ := HASH_START
	label := random_label(&rng)
	defer tagged_string_destroy(&label)
	hash_text(&hash_, label.styled_text.text[:])
	for style in label.styled_text.styles {
		hash_word(&hash_, u32(style))
	}
	hash_text(&hash_, tagged_string_logical_text(&label))
	hash_word(&hash_, u32(tagged_string_allows_vertical_writing_mode(&label)))
	hash_word(&hash_, u32(tagged_string_has_font_sections(&label)))
	hash_word(&hash_, u32(tagged_string_is_shaped(&label)))

	glyphs := random_glyph_positions(&label)
	defer glyph_positions_destroy(&glyphs)
	images := make(Image_Positions)
	defer image_positions_destroy(&images)
	images[strings.clone("a")] = image_at({x = 3, y = 4, w = 14, h = 26}, 1, 1, 1.0, nil, nil, nil)
	images[strings.clone("b")] = image_at({x = 0, y = 0, w = 34, h = 12}, 1, 1, 2.0, nil, nil, nil)
	images[strings.clone("c")] = image_at({x = 0, y = 0, w = 1, h = 1}, 1, 1, 1.0, nil, nil, nil)
	options: Shaping_Options
	options.max_width = pick(&rng, max_widths[:])
	options.line_height = pick(&rng, line_heights[:])
	options.anchor = pick(&rng, anchor_types[:])
	options.justify = pick(&rng, justifies[:])
	options.spacing = pick(&rng, spacings[:])
	options.offset[0] = pick(&rng, offsets[:])
	options.offset[1] = pick(&rng, offsets[:])
	options.writing_mode = .Vertical if below(&rng, 2) == 1 else .Horizontal
	options.allow_vertical_placement = below(&rng, 2) == 1
	options.text_size = pick(&rng, text_sizes[:])
	options.text_size_at_bucket_zoom = pick(&rng, text_sizes[:])
	is_text :: proc(i: int, label: ^Tagged_String) -> bool {
		return section_options(tagged_string_section_of(label, i)) != nil
	}
	uprights := upright_characters(label.styled_text.text[:], options.allow_vertical_placement, is_text, &label)
	defer delete(uprights)
	for upright in uprights {
		hash_word(&hash_, u32(upright))
	}
	shaping := shape_text(&label, &options, &glyphs, &images)
	defer shaping_destroy(&shaping)
	hash_shaping(&hash_, &shaping, &images)

	pixel_ratio := f32(2.0) if below(&rng, 2) == 1 else 1.0
	content := pick(&rng, contents[:])
	fit_width := pick(&rng, text_fits[:])
	fit_height := pick(&rng, text_fits[:])
	image := image_at({x = 5, y = 6, w = 22, h = 18}, 20, 16, pixel_ratio, content, fit_width, fit_height)
	defer image_position_destroy(&image)
	offset: [2]f32
	for &value in offset {
		value = pick(&rng, offsets[:])
	}
	icon := positioned_icon_make(&image, offset, options.anchor)
	defer positioned_icon_destroy(&icon)
	fit := pick(&rng, fits[:])
	padding: [4]f32
	for &value in padding {
		value = pick(&rng, offsets[:])
	}
	font_scale := pick(&rng, scales[:])
	icon_size := pick(&rng, icon_sizes[:])
	hash_bounds(&hash_, icon.bounds)
	hash_bounds(&hash_, positioned_icon_text_fit_bounds(&icon))
	if !shaping_is_empty(&shaping) {
		positioned_icon_fit_to_text(&icon, &shaping, fit, padding, offset, font_scale, icon_size)
		hash_bounds(&hash_, icon.bounds)
		hash_bounds(&hash_, positioned_icon_text_fit_bounds(&icon))
	}
	hash_float(&hash_, icon.collision_padding.top)
	hash_float(&hash_, icon.collision_padding.right)
	hash_float(&hash_, icon.collision_padding.bottom)
	hash_float(&hash_, icon.collision_padding.left)
	return u64(hash_)
}

// Runs `run` on every case of `kind` in the corpus and expects the oracle's
// hash.
expect_corpus :: proc(t: ^testing.T, kind: string, cases: int, run: proc(case_: int) -> u64) {
	path := testkit.package_file("testdata/engine-text-03/corpus.txt")
	text, err := os.read_entire_file(path, context.allocator)
	defer delete(text)
	if !testing.expectf(t, err == nil, "%s: %v", path, err) {
		return
	}
	case_, failures := 0, 0
	rest := string(text)
	for line in support.lines_next(&rest) {
		expected := support.strip_prefix(line, fmt.tprintf("%s %d ", kind, case_)) or_continue
		found := fmt.tprintf("%016x", run(case_))
		if found != expected {
			failures += 1
			testing.expectf(t, failures > 10, "%s %d: %s != %s", kind, case_, found, expected)
		}
		case_ += 1
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, case_, cases)
	testing.expect_value(t, failures, 0)
}

@(test)
port__text__shaping__arabic_and_bidi_runs_equal_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_corpus(t, "text", 2000, text_case)
}

@(test)
port__text__shaping__labels_lay_out_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_corpus(t, "label", 4000, label_case)
}

// A line whose characters all sit at bidi level 126, which text with 125 nested
// embeddings reaches, has no visual runs: it is one left-to-right run.
@(test)
port__text__shaping__a_line_at_the_deepest_bidi_level_reads_left_to_right :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := make([dynamic]rune)
	defer delete(text)
	for i in 0 ..< 125 {
		append(&text, '\u202B' if i % 2 == 0 else '\u202A')
	}
	append(&text, '1', '2', 'a')
	line_breaks := mln_style.sorted_set_from_slice([]int{125, 127}, nil)
	defer mln_style.sorted_set_destroy(&line_breaks)
	lines := reorder_lines(text[:], &line_breaks)
	if testing.expect_value(t, len(lines.ranges), 3) {
		line :: proc(lines: Visual_Lines, i: int) -> []rune {
			return lines.text[lines.ranges[i].start:lines.ranges[i].end]
		}
		testing.expect_value(t, len(line(lines, 0)), 0)
		testing.expect(t, slice.equal(line(lines, 1), []rune{'1', '2'}))
		testing.expect(t, slice.equal(line(lines, 2), []rune{'a'}))
	}
}

// Every character that lines don't start or end with, form feeds too.
@(test)
port__text__shaping__lines_trim_each_kind_of_whitespace :: proc(t: ^testing.T) {
	testkit.begin(t)
	text := tagged_string_make(
		u(" \t\n\u000B\u000C\ra\u000Cb\u00A0\r\u000C\u000B\n\t "),
		section_options_make(1.0, make(Font_Stack), Glyph_Font_Font_PBF, nil),
	)
	defer tagged_string_destroy(&text)
	testing.expect_value(t, trimmed(&text), "a\u000Cb\u00A0")
}
