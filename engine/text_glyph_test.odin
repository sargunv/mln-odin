#+test
#+private file
package mln_engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

@(test)
text__glyph__tests__glyph_id_order_is_the_union_hash :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Glyph_ID {
		code = 0xFFFF,
		font = Glyph_Font_Font_PBF,
	}
	b := Glyph_ID {
		code = 0,
		font = Glyph_Font(1),
	}
	testing.expect(t, glyph_id_cmp(a, b) == .Less)
	testing.expect_value(t, glyph_id_hash(b), 0x10000)
	testing.expect_value(t, testkit.maybe(glyph_id_from_char('\uFFFF')), Maybe(Glyph_ID)(Glyph_ID{code = 0xFFFF}))
	testing.expect_value(t, testkit.maybe(glyph_id_from_char('\U0001F600')), nil)
}

@(test)
text__glyph__tests__glyph_range_is_the_256_glyphs_around_a_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	r := glyph_range(Glyph_ID{code = 0x41})
	testing.expect_value(t, [2]u16{r.first, r.second}, [2]u16{0, 255})
	r = glyph_range(Glyph_ID{code = 0xFFFF})
	testing.expect_value(t, [2]u16{r.first, r.second}, [2]u16{65280, 65535})
}

// Layouts compare and hash glyph IDs by the million.
@(test)
text__glyph__tests__a_glyph_id_is_two_u16s :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, size_of(Glyph_Font), 2)
	testing.expect_value(t, size_of(Glyph_ID), 4)
}

// The offline download's estimate of a font stack's ranges counts those
// that local fonts don't draw entirely.
@(test)
text__glyph__tests__non_ideograph_ranges_are_the_ranges_local_fonts_dont_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	local: u32
	for i in 0 ..< GLYPH_RANGES_PER_FONT_STACK {
		if mln_style.glyph_range_is_entirely_locally_generated(u16(i * GLYPHS_PER_GLYPH_RANGE)) {
			local += 1
		}
	}
	testing.expect_value(t, GLYPH_RANGES_PER_FONT_STACK - local, NON_IDEOGRAPH_GLYPH_RANGES_PER_FONT_STACK)
}

@(test)
text__glyph__tests__aliases_share_only_equivalent_font_instances :: proc(t: ^testing.T) {
	testkit.begin(t)
	url :: "app://collection.ttc"
	// The font of the face that `make_` makes.
	font_of :: proc(make_: proc() -> Font_Face) -> Glyph_Font {
		face := make_()
		defer font_face_destroy(&face)
		return face.font
	}
	label :: proc() -> Font_Face {return font_face_make("Label", url, nil)}
	first := font_of(proc() -> Font_Face {return font_face_make("Heading", url, nil)})
	testing.expect_value(t, font_of(label), first)
	testing.expect(t, first != font_of(proc() -> Font_Face {return font_face_fallback(url, nil)}))
	testing.expect(t, first != font_of(proc() -> Font_Face {
			return font_face_make("Label", url, slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0, 127}}))
		}))
	testing.expect(t, first != font_of(proc() -> Font_Face {return font_face_with_palette(label(), {kind = .Light})}))
	other := font_face_with_data(label(), font_data_with_face_index(font_data_default(), 1))
	testing.expect(t, first != other.font)
	other = font_face_with_data(other, font_data_default())
	defer font_face_destroy(&other)
	testing.expect_value(t, other.font, first)
}

@(test)
text__glyph__tests__changing_axes_on_the_same_face_selects_different_cached_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_face := mln_style.Font_Face {
		name       = "Pin",
		url        = "pin.ttf",
		variations = make([dynamic]mln_style.Font_Variation, context.temp_allocator),
	}
	outline := font_face_from_font_face(&style_face)
	defer font_face_destroy(&outline)
	fill, ok := mln_style.font_variation_make({'F', 'I', 'L', 'L'}, 1.0)
	testing.expect(t, ok)
	append(&style_face.variations, fill)
	filled := font_face_from_font_face(&style_face)
	defer font_face_destroy(&filled)
	testing.expect(t, outline.font != filled.font)
}

@(test)
text__glyph__tests__face_types_are_stable_per_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	fs := "Noto Sans Regular"
	a := face_type("local://a.ttf", fs, []mln_style.Font_Face_Range{{0x1780, 0x17FF}})
	b := face_type("local://a.ttf", fs, []mln_style.Font_Face_Range{{0x1780, 0x17FF}})
	c_ := face_type("local://b.ttf", fs, []mln_style.Font_Face_Range{{0x1780, 0x17FF}})
	testing.expect_value(t, a, b)
	testing.expect(t, a != c_)
	testing.expect(t, a != Glyph_Font_Font_PBF)
}

@(test)
text__glyph__tests__style_faces_come_before_fallback_faces :: proc(t: ^testing.T) {
	testkit.begin(t)
	style_face := mln_style.Font_Face {
		name   = "Noto Sans Regular",
		url    = "local://a.ttf",
		ranges = slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0x1000, 0x109F}}, context.temp_allocator),
	}
	fallback := make(Font_Faces)
	defer font_faces_destroy(&fallback)
	append(&fallback, font_face_system(slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0x0900, 0x097F}})))

	no_faces: Font_Faces
	no_style_faces: mln_style.Font_Faces
	testing.expect(t, style_font_faces(nil, nil) == nil)
	testing.expect(t, style_font_faces(nil, &no_faces) == nil)
	empty := style_font_faces(&no_style_faces, nil)
	defer support.arc_release(empty)
	if testing.expect(t, empty != nil) {
		testing.expect_value(t, len(empty.font_faces), 0)
	}

	style_faces := slice.clone_to_dynamic([]mln_style.Font_Face{style_face}, context.temp_allocator)
	faces := style_font_faces(&style_faces, &fallback)
	defer support.arc_release(faces)
	if !testing.expect(t, faces != nil) {
		return
	}
	if !testing.expect_value(t, len(faces.font_faces), 2) {
		return
	}
	testing.expect_value(t, faces.font_faces[0].name, style_face.name)
	testing.expect_value(t, faces.font_faces[0].font, face_type(style_face.url, style_face.name, style_face.ranges[:]))
	testing.expect(t, font_face_equal(&faces.font_faces[1], &fallback[0]))
}

// A font stack of `names`, which it copies. The caller owns it.
font_stack_of :: proc(names: ..string) -> Font_Stack {
	borrowed := slice.clone_to_dynamic(names, context.temp_allocator)
	return font_stack_clone(&borrowed)
}

// The caller owns it.
runes :: proc(text: string) -> [dynamic]rune {
	characters := make([dynamic]rune)
	for c_ in text {
		append(&characters, c_)
	}
	return characters
}

// Checks that `read` fails on every part of `bytes_` that stops short, and that
// what it read by then is freed (the run fails on a leak).
expect_truncated_reads_fail :: proc(
	t: ^testing.T,
	bytes_: []u8,
	read: proc(r: ^mln_wire.Reader) -> bool,
	loc := #caller_location,
) {
	for end in 0 ..< len(bytes_) {
		r := mln_wire.Reader {
			bytes = bytes_[:end],
		}
		testing.expectf(t, !read(&r), "read %d of %d bytes", end, len(bytes_), loc = loc)
	}
}

@(test)
port__text__glyph__dependencies_cross_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	dependencies := glyph_dependencies_default()
	defer glyph_dependencies_destroy(&dependencies)
	fonts, arial := font_stack_of("Noto Sans", "Arial"), font_stack_of("Arial")
	defer font_stack_destroy(&fonts)
	defer font_stack_destroy(&arial)
	section := section_options_make(1.0, font_stack_clone(&fonts), Glyph_Font_Font_PBF, nil)
	defer section_options_destroy(&section)
	section.color_scale = 2
	glyph_dependencies_record_section_glyphs(&dependencies, &section, "ja", {{code = 'b'}, {code = 'a'}})
	glyph_dependencies_record_pbf_glyphs(&dependencies, &fonts, 0, {{code = 7, font = GLYPH_FONT_SYSTEM}})
	glyph_dependencies_record_pbf_glyphs(&dependencies, &arial, 0, nil)
	testing.expect_value(t, mln_style.sorted_map_len(&dependencies.glyphs), 3)
	texts := shape_requests_texts_default()
	mln_style.sorted_map_insert(&texts, runes("\u1780\u17d2"), {})
	mln_style.sorted_map_insert(&texts, runes("ab"), {})
	mln_style.sorted_map_insert(&texts, runes("ab"), {})
	stack := shape_requests_stack_default()
	mln_style.sorted_map_insert(&stack, Shape_Requests_Key{Glyph_Font(3), .Upright, strings.clone("zh-Hans")}, texts)
	mln_style.sorted_map_insert(&dependencies.shapes, font_stack_of("Noto Sans"), stack)

	clone := glyph_dependencies_clone(&dependencies)
	defer glyph_dependencies_destroy(&clone)
	testing.expect(t, glyph_dependencies_equal(&dependencies, &clone))

	w := mln_wire.writer_make()
	glyph_dependencies_write(&dependencies, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect_value(t, err, nil)
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	read, ok := glyph_dependencies_read(Glyph_Dependencies, &r)
	defer glyph_dependencies_destroy(&read)
	testing.expect(t, ok)
	testing.expect_value(t, len(r.bytes), 0)
	testing.expect(t, glyph_dependencies_equal(&dependencies, &read))
	request, found := mln_style.sorted_map_index(&read.glyphs, section.font_stack_hash)
	if testing.expect(t, found) {
		testing.expect_value(t, request.language, Maybe(string)("ja"))
		testing.expect(t, font_stack_equal(&request.fonts, &fonts))
		testing.expect_value(t, mln_style.sorted_map_values(&request.ids)[0], 2)
	}

	expect_truncated_reads_fail(t, bytes_[:], proc(r: ^mln_wire.Reader) -> bool {
		value, ok := glyph_dependencies_read(Glyph_Dependencies, r)
		glyph_dependencies_destroy(&value)
		return ok
	})
	mln_style.sorted_map_clear(&read.shapes)
	testing.expect(t, !glyph_dependencies_equal(&dependencies, &read))
}

@(test)
port__text__glyph__positions_cross_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	positions := glyph_positions_default()
	defer glyph_positions_destroy(&positions)
	stack := glyph_positions_stack_default()
	position := Glyph_Position {
		rect = {1, 2, 3, 4},
		metrics = {left = -7.5, top = 8, advance = 9, texture_scale = {4, 2}, paint = 0x2_5555},
	}
	mln_style.sorted_map_insert(&stack, Glyph_ID{code = 'b'}, position)
	mln_style.sorted_map_insert(&stack, Glyph_ID{code = 'a'}, nil)
	mln_style.sorted_map_insert(&positions.glyphs, max(Font_Stack_Hash), stack)

	w := mln_wire.writer_make()
	glyph_positions_write(&positions, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect_value(t, err, nil)
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	read, ok := glyph_positions_read(Glyph_Positions, &r)
	defer glyph_positions_destroy(&read)
	testing.expect(t, ok)
	if entries, found := mln_style.sorted_map_index(&read.glyphs, max(Font_Stack_Hash)); testing.expect(t, found) {
		testing.expect_value(t, mln_style.sorted_map_len(entries), 2)
		a, has_a := mln_style.sorted_map_index(entries, Glyph_ID{code = 'a'})
		testing.expect(t, has_a && a^ == nil)
		b, has_b := mln_style.sorted_map_index(entries, Glyph_ID{code = 'b'})
		testing.expect(t, has_b && b^ == position)
	}

	expect_truncated_reads_fail(t, bytes_[:], proc(r: ^mln_wire.Reader) -> bool {
		value, ok := glyph_positions_read(Glyph_Positions, r)
		glyph_positions_destroy(&value)
		return ok
	})
}

@(test)
port__text__glyph__shape_results_cross_the_wire :: proc(t: ^testing.T) {
	testkit.begin(t)
	results := shape_results_default()
	defer mln_style.sorted_map_destroy(&results)
	shaped := shaped_text_default()
	append(
		&shaped.glyphs,
		Shaped_Glyph {
			id = {code = 7, font = Glyph_Font(3)},
			cluster = 1,
			flags = {.Unsafe_To_Break},
			adjust = {x_offset = 1, y_offset = 2, advance = 3},
		},
	)
	texts := shape_results_texts_default()
	mln_style.sorted_map_insert(&texts, runes("ab"), support.arc_create(shaped, shaped_text_destroy))
	stack := shape_results_stack_default()
	key := Shape_Requests_Key{Glyph_Font(3), .Horizontal, strings.clone("ja")}
	mln_style.sorted_map_insert(&stack, key, texts)
	mln_style.sorted_map_insert(&results, font_stack_of("Noto Sans"), stack)

	w := mln_wire.writer_make()
	shape_results_write(&results, &w)
	bytes_, err := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expect_value(t, err, nil)
	r := mln_wire.Reader {
		bytes = bytes_[:],
	}
	read, ok := shape_results_read(Shape_Results, &r)
	defer mln_style.sorted_map_destroy(&read)
	if testing.expect(t, ok) && testing.expect_value(t, mln_style.sorted_map_len(&read), 1) {
		read_texts, found := mln_style.sorted_map_index(&mln_style.sorted_map_values(&read)[0], key)
		if testing.expect(t, found) {
			read_shaped := mln_style.sorted_map_values(read_texts)[0]
			original :=
				mln_style.sorted_map_values(&mln_style.sorted_map_values(&mln_style.sorted_map_values(&results)[0])[0])[0]
			testing.expect(t, shaped_text_equal(read_shaped, original))
		}
	}

	expect_truncated_reads_fail(t, bytes_[:], proc(r: ^mln_wire.Reader) -> bool {
		value, ok := shape_results_read(Shape_Results, r)
		mln_style.sorted_map_destroy(&value)
		return ok
	})
}

@(test)
port__text__glyph__fonts_cross_the_wire_by_their_tag :: proc(t: ^testing.T) {
	testkit.begin(t)
	w := mln_wire.writer_make()
	for font in ([]Glyph_Font{Glyph_Font_Font_PBF, Glyph_Font(300)}) {
		font := font
		glyph_font_write(&font, &w)
	}
	bytes_, _ := mln_wire.writer_finish(w)
	defer delete(bytes_)
	testing.expectf(t, slice.equal(bytes_[:], []u8{0, 1, 0xac, 0x02}), "%v", bytes_)
	r := mln_wire.Reader {
		bytes = bytes_[1:],
	}
	font, ok := glyph_font_read(Glyph_Font, &r)
	testing.expect(t, ok && font == Glyph_Font(300))
	for malformed in ([][]u8{{}, {1}, {1, 0}, {2, 1}}) {
		malformed_r := mln_wire.Reader {
			bytes = malformed,
		}
		_, read := glyph_font_read(Glyph_Font, &malformed_r)
		testing.expectf(t, !read, "%v", malformed)
	}
}

// Clones and faces share the bytes, and the last one frees them.
@(test)
port__text__glyph__font_data_shares_its_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	shared := mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{1, 2, 3}))
	defer support.arc_release(shared)
	a := font_data_from_shared_bytes(support.arc_clone(shared))
	b := font_data_from_shared_bytes(support.arc_clone(shared))
	testing.expect_value(t, support.arc_strong_count(shared), 3)
	testing.expect(t, slice.equal(font_data_as_bytes(&a), []u8{1, 2, 3}))
	testing.expect(t, font_data_equal(&a, &b))
	b = font_data_with_face_index(b, 1)
	testing.expect(t, !font_data_equal(&a, &b))
	testing.expect_value(t, b.face_index, 1)
	own := font_data_from_dynamic(slice.clone_to_dynamic([]u8{1, 2, 3}))
	testing.expect(t, !font_data_equal(&a, &own))
	font_data_destroy(&own)
	font_data_destroy(&b)

	face := font_face_device("file:///font.ttf#0", 700, true, a)
	testing.expect_value(t, face.options.weight, 700)
	testing.expect(t, face.options.italic)
	upright := font_face_device("file:///font.ttf#0", 700, false, font_data_default())
	defer font_face_destroy(&upright)
	testing.expect(t, face.font != upright.font)
	copy_ := font_face_clone(&face)
	testing.expect(t, font_face_equal(&face, &copy_))
	font_face_destroy(&face)
	testing.expect_value(t, support.arc_strong_count(shared), 2)
	testing.expect(t, !font_face_equal(&face, &copy_))
	font_face_destroy(&copy_)
	testing.expect_value(t, support.arc_strong_count(shared), 1)
}

// The orders of the maps, which the workers' messages follow.
@(test)
port__text__glyph__keys_order_as_in_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	face :: Glyph_Font
	ranges := [?]Glyph_Range {
		{first = 0, second = 1, font = face(9)},
		{first = 0, second = 2, font = Glyph_Font_Font_PBF},
		{first = 0, second = 2, font = face(1)},
		{first = 1, second = 0, font = Glyph_Font_Font_PBF},
	}
	keys := [?]Shape_Requests_Key {
		{Glyph_Font_Font_PBF, .Horizontal, nil},
		{Glyph_Font_Font_PBF, .Horizontal, "ja"},
		{Glyph_Font_Font_PBF, .Horizontal, "zh"},
		{Glyph_Font_Font_PBF, .Upright, nil},
		{face(1), .Horizontal, nil},
		{GLYPH_FONT_SYSTEM, .Horizontal, nil},
	}
	ids := [?]Glyph_ID{{code = 9, font = Glyph_Font_Font_PBF}, {code = 0, font = face(1)}, {code = 1, font = face(1)}}
	stacks := [?]Font_Stack{font_stack_of(), font_stack_of("a"), font_stack_of("a", "b"), font_stack_of("b")}
	defer for &stack in stacks {
		font_stack_destroy(&stack)
	}
	texts := [?][dynamic]rune{runes(""), runes("a"), runes("ab"), runes("b"), runes("\U00010000")}
	defer for text in texts {
		delete(text)
	}
	expect_sorted :: proc(t: ^testing.T, items: []$T, cmp: proc(a, b: T) -> slice.Ordering, loc := #caller_location) {
		for a, i in items {
			for b, j in items {
				testing.expectf(t, cmp(a, b) == slice.cmp(i, j), "%v and %v", a, b, loc = loc)
			}
		}
	}
	expect_sorted(t, ranges[:], glyph_range_cmp)
	expect_sorted(t, keys[:], shape_requests_key_cmp)
	expect_sorted(t, ids[:], glyph_id_cmp)
	expect_sorted(t, stacks[:], font_stack_cmp)
	expect_sorted(t, texts[:], dynamic_rune_cmp)
	joined := font_stack_to_string(&stacks[2])
	defer delete(joined)
	testing.expect_value(t, joined, "a,b")
	testing.expect_value(t, testkit.maybe(glyph_id_char(Glyph_ID{code = 'a'})), Maybe(rune)('a'))
	testing.expect_value(t, testkit.maybe(glyph_id_char(Glyph_ID{code = 0xD800})), nil)
}

// A face of `name` with a font file at weight 700. The caller owns it.
face_named :: proc(name: string, bytes_: ^mln_wire.Shared_Bytes) -> Font_Face {
	ranges := slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0x41, 0x5A}, {0x61, 0x7A}})
	face := font_face_with_data(
		font_face_make(name, "local://a.ttf", ranges),
		font_data_from_shared_bytes(support.arc_clone(bytes_)),
	)
	face.options.weight = 700
	return face
}

// The equality by which `same_font_faces` tells the lists of a style that loads
// again.
@(test)
port__text__glyph__faces_compare_by_every_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes_ := mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{1, 2, 3}))
	defer support.arc_release(bytes_)
	face := face_named("Noto Sans", bytes_)
	defer font_face_destroy(&face)
	// Makes the `which`th difference; false past the last.
	change :: proc(face: ^Font_Face, which: int) -> bool {
		switch which {
		case 0:
			face.font = Glyph_Font(u16(face.font) + 1)
		case 1:
			delete(face.name)
			face.name = strings.clone("Noto Serif")
		case 2:
			delete(face.url)
			face.url = strings.clone("local://b.ttf")
		case 3:
			face.ranges[1].end -= 1
		case 4:
			pop(&face.ranges)
		case 5:
			font_data_destroy(&face.data.?)
			face.data = nil
		case 6:
			(&face.data.?).face_index = 1
		case 7:
			face.options.weight = 400
		case 8:
			face.options.italic = true
		case 9:
			append(&face.options.variations, mln_style.Font_Variation{tag = {'F', 'I', 'L', 'L'}, value = 1})
		case 10:
			face.options.palette = {
				kind = .Dark,
			}
		case 11:
			append(&face.options.palette_overrides, mln_style.Palette_Override{index = 1})
		case:
			return false
		}
		return true
	}
	for i := 0;; i += 1 {
		other := font_face_clone(&face)
		defer font_face_destroy(&other)
		testing.expectf(t, font_face_equal(&face, &other), "the clone before change %d", i)
		if !change(&other, i) {
			break
		}
		testing.expectf(t, !font_face_equal(&face, &other), "change %d", i)
	}

	shared_of :: proc(faces: ..Font_Face) -> ^Shared_Font_Faces {
		return shared_font_faces_create(slice.clone_to_dynamic(faces))
	}
	one, again := shared_of(face_named("a", bytes_)), shared_of(face_named("a", bytes_))
	defer support.arc_release(one)
	defer support.arc_release(again)
	other, longer := shared_of(face_named("b", bytes_)), shared_of(face_named("a", bytes_), face_named("b", bytes_))
	defer support.arc_release(other)
	defer support.arc_release(longer)
	testing.expect(t, same_font_faces(nil, nil))
	testing.expect(t, same_font_faces(one, one) && same_font_faces(one, again))
	testing.expect(t, !same_font_faces(one, nil) && !same_font_faces(nil, one))
	testing.expect(t, !same_font_faces(one, other) && !same_font_faces(one, longer) && !same_font_faces(longer, one))
}

// What a face and a list of faces cover.
@(test)
port__text__glyph__faces_cover_their_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	faces := make(Font_Faces)
	defer font_faces_destroy(&faces)
	append(&faces, font_face_system(slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0x41, 0x43}})))
	append(&faces, font_face_system(slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0x61, 0x61}, {0x63, 0x64}})))
	first, all := font_face_font_coverage(&faces[0]), font_faces_font_coverage(&faces)
	for c_ in "@ABCDabcde" {
		in_first := strings.contains_rune("ABC", c_)
		testing.expectf(t, mln_style.font_coverage_covers(&first, c_) == in_first, "%v", c_)
		testing.expectf(
			t,
			mln_style.font_coverage_covers(&all, c_) == (in_first || strings.contains_rune("acd", c_)),
			"%v",
			c_,
		)
	}
}

// A device's face has one glyph type per url, weight and style, and a style's
// one per file, font and ranges.
@(test)
port__text__glyph__face_types_differ_by_each_part_of_their_key :: proc(t: ^testing.T) {
	testkit.begin(t)
	device :: proc(url: string, weight: u16, italic: bool) -> Glyph_Font {
		face := font_face_device(url, weight, italic, font_data_default())
		defer font_face_destroy(&face)
		return face.font
	}
	url :: "file:///port-face-types.ttf#0"
	types := [?]Glyph_Font {
		device(url, 400, false),
		device(url, 400, true),
		device(url, 700, false),
		device("file:///port-face-types.ttf#1", 400, false),
		face_type("local://port-face-types.ttf", "a", {{1, 2}}),
		face_type("local://port-face-types.ttf", "", {{1, 2}}),
		face_type("local://port-face-types.ttf", "a", {{1, 3}}),
		face_type("local://port-face-types.ttf", "a", {{1, 2}, {4, 5}}),
	}
	for a, i in types {
		testing.expect(t, a != Glyph_Font_Font_PBF && a != GLYPH_FONT_SYSTEM)
		for b in types[:i] {
			testing.expect(t, a != b)
		}
	}
	testing.expect_value(t, device(url, 400, true), types[1])
	// Only whether it has a name counts, not which.
	testing.expect_value(t, face_type("local://port-face-types.ttf", "b", {{1, 3}}), types[6])
}

// A font file's variations go with it to its clones, and tell it from the file
// without them.
@(test)
port__text__glyph__font_data_keeps_its_variations :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := font_data_with_face_index(font_data_from_dynamic(slice.clone_to_dynamic([]u8{1})), 2)
	defer font_data_destroy(&data)
	b := strings.builder_make(context.temp_allocator)
	font_data_debug_format(&b, &data)
	testing.expect_value(t, strings.to_string(b), "FontData { face_index: 2, .. }")
	when FEATURE_FONT_FACE_SHAPER {
		heavy, ok := mln_style.font_variation_make({'w', 'g', 'h', 't'}, 900)
		testing.expect(t, ok)
		plain := font_data_clone(&data)
		defer font_data_destroy(&plain)
		data = font_data_with_variations(data, slice.clone_to_dynamic([]mln_style.Font_Variation{heavy}))
		clone := font_data_clone(&data)
		defer font_data_destroy(&clone)
		testing.expect(t, slice.equal(clone.variations[:], []mln_style.Font_Variation{heavy}))
		testing.expect(t, font_data_equal(&clone, &data))
		testing.expect(t, !font_data_equal(&plain, &data))
	}
}

// The clone and the equality of a shaped label.
@(test)
port__text__glyph__shapings_clone_and_compare_by_every_field :: proc(t: ^testing.T) {
	testkit.begin(t)
	shaping := shaping_default()
	defer shaping_destroy(&shaping)
	append(&shaping.lines, Positioned_Line{})
	testing.expect(t, shaping_is_empty(&shaping))
	positioned := Positioned_Glyph {
		content = Glyph_ID{code = 'a'},
		x = 1,
		y = 2,
		scale = 3,
		rect = {1, 2, 3, 4},
		metrics = {advance = 5},
		section_index = 1,
	}
	append(&shaping.lines, Positioned_Line{len = 2})
	append(&shaping.glyphs, positioned)
	positioned.content = strings.clone("shield")
	append(&shaping.glyphs, positioned)
	shaping.bounds = {1, 2, 5, 10}
	shaping.verticalizable, shaping.images = true, .Foreground
	testing.expect(t, !shaping_is_empty(&shaping))
	testing.expect_value(t, glyph_bounds_width(&shaping.bounds), 4)
	testing.expect_value(t, glyph_bounds_height(&shaping.bounds), 8)

	// Makes the `which`th difference; false past the last.
	change :: proc(shaping: ^Shaping, which: int) -> bool {
		switch which {
		case 0:
			pop(&shaping.lines)
		case 1:
			shaping.bounds.bottom += 1
		case 2:
			shaping.verticalizable = false
		case 3:
			shaping.images = .Fixed_Color
		case 4:
			shaping.lines[0].line_offset = 1
		case 5:
			shaping.glyphs[0].content = Glyph_ID {
				code = 'b',
			}
		case 6:
			positioned_content_destroy(&shaping.glyphs[1].content)
			shaping.glyphs[1].content = strings.clone("shield2")
		case 7:
			shaping.glyphs[0].x += 1
		case 8:
			shaping.glyphs[0].y += 1
		case 9:
			shaping.glyphs[0].vertical = true
		case 10:
			shaping.glyphs[0].scale += 1
		case 11:
			shaping.glyphs[0].rect.h += 1
		case 12:
			shaping.glyphs[0].metrics.left = 1
		case 13:
			shaping.glyphs[0].section_index = 0
		case:
			return false
		}
		return true
	}
	for i := 0;; i += 1 {
		other := shaping_clone(&shaping)
		defer shaping_destroy(&other)
		testing.expectf(t, shaping_equal(&shaping, &other), "the clone before change %d", i)
		if !change(&other, i) {
			break
		}
		testing.expectf(t, !shaping_equal(&shaping, &other), "change %d", i)
	}
}

// Tests of text_atlas.odin.

// A position at `rect` with one stretch and a content box. The caller owns it.
position_at :: proc(rect: Rect_U16) -> Image_Position {
	return {
		padded_rect = rect,
		pixel_ratio = 2,
		sdf = true,
		stretch_x = slice.clone_to_dynamic([]mln_style.Image_Stretch{{1, 2}}),
		content = mln_style.Image_Content{1, 2, 3, 4},
		text_fit_height = .Proportional,
	}
}

@(test)
port__text__atlas__corners_leave_out_the_padding :: proc(t: ^testing.T) {
	testkit.begin(t)
	position := position_at({10, 20, 34, 18})
	defer image_position_destroy(&position)
	testing.expect_value(t, image_position_tlbr(&position), [4]u16{11, 21, 43, 37})
	testing.expect_value(t, image_position_display_size(&position), [2]f32{16, 8})
}

@(test)
port__text__atlas__positions_cross_the_wire_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	write :: proc(ids: []string) -> []u8 {
		positions := make(Image_Positions)
		defer image_positions_destroy(&positions)
		for id in ids {
			positions[strings.clone(id)] = position_at({u16(len(id)), 0, 4, 4})
		}
		w := mln_wire.writer_make()
		image_positions_write(&positions, &w)
		bytes_, _ := mln_wire.writer_finish(w)
		return bytes_[:]
	}
	bytes_ := write({"b", "aa", "ccc"})
	defer delete(bytes_, context.allocator)
	other := write({"ccc", "b", "aa"})
	defer delete(other, context.allocator)
	testing.expect(t, slice.equal(bytes_, other))

	r := mln_wire.Reader {
		bytes = bytes_,
	}
	read, ok := image_positions_read(Image_Positions, &r)
	defer image_positions_destroy(&read)
	testing.expect(t, ok)
	testing.expect_value(t, len(read), 3)
	expected := position_at({3, 0, 4, 4})
	defer image_position_destroy(&expected)
	if position, found := &read["ccc"]; testing.expect(t, found) {
		testing.expect(t, image_position_equal(position, &expected))
		copy_ := image_position_clone(position)
		defer image_position_destroy(&copy_)
		testing.expect(t, image_position_equal(position, &copy_))
	}

	// A message that stops short fails, and what it held is freed.
	for end in 0 ..< len(bytes_) {
		short := mln_wire.Reader {
			bytes = bytes_[:end],
		}
		value, read_ok := image_positions_read(Image_Positions, &short)
		image_positions_destroy(&value)
		testing.expectf(t, !read_ok, "read %d of %d bytes", end, len(bytes_))
	}
	// A repeated id keeps the last position.
	twice := make([dynamic]u8, context.temp_allocator)
	append(&twice, 2)
	first := write({"b"})
	defer delete(first, context.allocator)
	append(&twice, ..first[1:])
	append(&twice, ..first[1:])
	twice_r := mln_wire.Reader {
		bytes = twice[:],
	}
	repeated, repeated_ok := image_positions_read(Image_Positions, &twice_r)
	defer image_positions_destroy(&repeated)
	testing.expect(t, repeated_ok)
	testing.expect_value(t, len(repeated), 1)
}

// `image_position_make` takes the rest of the position from the image, and
// `image_position_equal` compares all of it.
@(test)
port__text__atlas__positions_take_after_their_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.Style_Image {
		pixel_ratio     = 3,
		sdf             = true,
		stretch_x       = slice.clone_to_dynamic([]mln_style.Image_Stretch{{1, 2}, {3, 4}}, context.temp_allocator),
		stretch_y       = slice.clone_to_dynamic([]mln_style.Image_Stretch{{5, 6}}, context.temp_allocator),
		content         = mln_style.Image_Content{1, 2, 3, 4},
		text_fit_width  = .Stretch_Only,
		text_fit_height = .Proportional,
	}
	position := image_position_make({1, 2, 3, 4}, &image)
	defer image_position_destroy(&position)
	testing.expect_value(t, position.padded_rect, Rect_U16{1, 2, 3, 4})
	testing.expect_value(t, position.pixel_ratio, 3)
	testing.expect(t, position.sdf)
	testing.expect(t, slice.equal(position.stretch_x[:], image.stretch_x[:]))
	testing.expect(t, slice.equal(position.stretch_y[:], image.stretch_y[:]))
	testing.expect_value(t, position.content, image.content)
	testing.expect_value(t, position.text_fit_width, image.text_fit_width)
	testing.expect_value(t, position.text_fit_height, image.text_fit_height)

	// Makes the `which`th difference; false past the last.
	change :: proc(position: ^Image_Position, which: int) -> bool {
		switch which {
		case 0:
			position.padded_rect.w += 1
		case 1:
			position.pixel_ratio = 1
		case 2:
			position.sdf = false
		case 3:
			position.stretch_x[1].end += 1
		case 4:
			pop(&position.stretch_y)
		case 5:
			position.content = nil
		case 6:
			position.text_fit_width = nil
		case 7:
			position.text_fit_height = .Stretch_Only
		case:
			return false
		}
		return true
	}
	for i := 0;; i += 1 {
		other := image_position_clone(&position)
		defer image_position_destroy(&other)
		testing.expectf(t, image_position_equal(&position, &other), "the clone before change %d", i)
		if !change(&other, i) {
			break
		}
		testing.expectf(t, !image_position_equal(&position, &other), "change %d", i)
	}

	// The sums wrap.
	edge := position_at({max(u16), max(u16), 0, 2})
	defer image_position_destroy(&edge)
	testing.expect_value(t, image_position_tlbr(&edge), [4]u16{0, 0, max(u16) - 1, 0})
	testing.expect_value(t, image_position_display_size(&edge), [2]f32{-1, 0})
}

// Tests of text_local_fonts.odin.

// Draws every glyph but '!', without its batch method.
One_By_One :: struct {
	using arc:              support.Arc,
	local_glyph_rasterizer: Local_Glyph_Rasterizer,
	dropped:                ^bool, // Borrowed: valid for the test.
}

@(rodata)
one_by_one_vtable := Local_Glyph_Rasterizer_VTable {
	rasterize_glyph = one_by_one_rasterize_glyph,
}

one_by_one_create :: proc(dropped: ^bool) -> ^Local_Glyph_Rasterizer {
	self := support.arc_create(One_By_One{dropped = dropped}, proc(self: ^One_By_One) {
		self.dropped^ = true
	})
	self.local_glyph_rasterizer = {
		owner  = &self.arc,
		vtable = &one_by_one_vtable,
	}
	return &self.local_glyph_rasterizer
}

one_by_one_rasterize_glyph :: proc(
	self: ^Local_Glyph_Rasterizer,
	font_stack: ^Font_Stack,
	glyph_id: Glyph_ID,
	language: Maybe(string),
	allocator: runtime.Allocator,
) -> Maybe(Glyph) {
	if glyph_id == (Glyph_ID{code = '!'}) {
		return nil
	}
	return Glyph{id = glyph_id, bitmap = mln_style.bitmap_image_make(mln_style.Exclusive, {1, 1}, allocator)}
}

@(test)
port__text__local_fonts__a_batch_defaults_to_one_glyph_at_a_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	dropped: bool
	local := Local_Glyphs {
		rasterizer = one_by_one_create(&dropped),
	}
	clone := local_glyphs_clone(&local)
	local_glyphs_destroy(&local)
	testing.expect(t, !dropped)

	b := strings.builder_make(context.temp_allocator)
	local_glyphs_debug_format(&b, &clone)
	testing.expect_value(
		t,
		strings.to_string(b),
		"LocalGlyphs { ideographs: false, chooser: false, rasterizer: true }",
	)

	stack: Font_Stack
	ids := [?]Glyph_ID{{code = 'b'}, {code = '!'}, {code = 'a'}}
	glyphs := local_glyph_rasterizer_rasterize_glyphs(clone.rasterizer, &stack, ids[:], nil)
	defer delete(glyphs, context.allocator)
	if testing.expect_value(t, len(glyphs), 3) {
		for &glyph, i in glyphs {
			drawn, ok := &glyph.?
			testing.expect_value(t, ok, i != 1)
			if ok {
				testing.expect_value(t, drawn.id, ids[i])
				glyph_destroy(drawn)
			}
		}
	}

	local_glyphs_destroy(&clone)
	testing.expect(t, dropped)
}

@(test)
text__glyph__tests__device_face_palette_keeps_weight_and_italic_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The font of the device's face with `palette`.
	font_of :: proc(weight: u16, italic: bool, palette: mln_style.Font_Palette) -> Glyph_Font {
		face := font_face_device("font://variable", weight, italic, font_data_default())
		face = font_face_with_palette(face, palette)
		defer font_face_destroy(&face)
		return face.font
	}
	light := mln_style.Font_Palette {
		kind = .Light,
	}
	regular := font_of(400, false, light)
	testing.expect(t, regular != font_of(700, false, light))
	testing.expect(t, regular != font_of(400, true, light))
	device_face := font_face_device("font://variable", 400, false, font_data_default())
	defer font_face_destroy(&device_face)
	testing.expect(t, regular != device_face.font)
	testing.expect_value(t, font_of(400, false, {}), device_face.font)
}

@(test)
text__glyph__tests__color_scale_buckets_and_bitmask_iteration :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, color_scale_bucket(12.0), 1)
	testing.expect_value(t, color_scale_bucket(24.0), 1)
	testing.expect_value(t, color_scale_bucket(25.0), 2)
	testing.expect_value(t, color_scale_bucket(48.0), 2)
	testing.expect_value(t, color_scale_bucket(49.0), 4)
	testing.expect_value(t, color_scale_bucket(96.0), 4)
	testing.expect_value(t, color_scale_bucket(97.0), 8)
	testing.expect_value(t, color_scale_bucket(400.0), 8)

	// The scales of `mask`, in temp memory.
	scales_of :: proc(mask: u8) -> []u8 {
		scales := make([dynamic]u8, context.temp_allocator)
		it := color_scales(mask)
		for scale in color_scales_next(&it) {
			append(&scales, scale)
		}
		return scales[:]
	}
	testing.expect(t, slice.equal(scales_of(0), []u8{DEFAULT_COLOR_SCALE}))
	testing.expect(t, slice.equal(scales_of(1 | 4 | 8), []u8{1, 4, 8}))
}

@(test)
text__glyph__tests__bitmap_padding_matches_each_paint_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	outline := Glyph_Metrics {
		paint         = GLYPH_PAINT_OUTLINE,
		texture_scale = 4.0 / 3.0,
	}
	testing.expect_value(t, glyph_metrics_bitmap_padding(&outline), [2]f32{5.25, 5.25})
	sdf: Glyph_Metrics
	testing.expect_value(t, glyph_metrics_bitmap_padding(&sdf), [2]f32{3.0, 3.0})
	color := Glyph_Metrics {
		paint         = GLYPH_PAINT_FIXED,
		texture_scale = 2.0,
	}
	testing.expect_value(t, glyph_metrics_bitmap_padding(&color), [2]f32{0.0, 0.0})
}

@(test)
text__glyph__tests__flatten_bitmap_composites_multi_plane_strips_and_rejects_malformed_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A glyph of one pixel a plane, its bitmap in temp memory.
	planes_glyph :: proc(paint: Glyph_Paint, height: u32, first, second: [4]u8) -> Glyph {
		pixels := make([dynamic]u8, int(height) * 4, context.temp_allocator)
		if height == 2 + GLYPH_PLANE_GAP {
			first, second := first, second
			copy(pixels[:4], first[:])
			copy(pixels[4 * (1 + GLYPH_PLANE_GAP):], second[:])
		}
		return {bitmap = mln_style.Premultiplied_Image{size = {1, height}, data = pixels}, metrics = {paint = paint}}
	}
	blue_and_mask := Glyph_Paint(GLYPH_PLANE_FIXED | GLYPH_PLANE_MASK << 2)
	half_and_half := Glyph_Paint(GLYPH_PLANE_GRADIENT | GLYPH_PLANE_MASK << 2)
	glyphs := [?]Glyph {
		// The text's color at half its strength, over blue.
		planes_glyph(blue_and_mask, 4, {0, 0, 255, 255}, {0, 0, 0, 128}),
		// A gradient, half of it blue and half of it the text's color.
		planes_glyph(half_and_half, 4, {0, 0, 127, 127}, {0, 0, 0, 128}),
	}
	for &glyph in glyphs {
		flat, ok := glyph_flatten_bitmap(&glyph)
		if !testing.expect(t, ok) {
			continue
		}
		image, is_color := flat.(mln_style.Premultiplied_Image)
		testing.expect(t, is_color && image.size == {1, 1})
		pixel := image.data[:4]
		testing.expectf(t, pixel[0] == 0 && pixel[1] == 0 && pixel[3] == 255, "%v", pixel)
		// Half of the linear light is about 187 in sRGB.
		testing.expectf(t, pixel[2] >= 185 && pixel[2] <= 190, "%v", pixel)
	}

	// A height that isn't that of whole planes with their gaps.
	malformed := planes_glyph(blue_and_mask, 3, {}, {})
	_, ok := glyph_flatten_bitmap(&malformed)
	testing.expect(t, !ok)
	// Coverage whose paint claims a color.
	mismatched := Glyph {
		bitmap = mln_style.bitmap_image_make(mln_style.Exclusive, {2, 2}, context.temp_allocator),
		metrics = {paint = GLYPH_PAINT_FIXED},
	}
	_, ok = glyph_flatten_bitmap(&mismatched)
	testing.expect(t, !ok)
}
