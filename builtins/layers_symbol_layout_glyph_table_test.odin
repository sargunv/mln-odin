#+test
#+private file
package mln_builtins

import "core:slice"
import "core:testing"
import "core:unicode/utf8"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

PBF :: mln_engine.Glyph_Font_Font_PBF
SYSTEM :: mln_engine.GLYPH_FONT_SYSTEM

// The faces' rule, read off them for each character.
scan :: proc(
	c_: rune,
	stack: []string,
	faces: ^mln_engine.Font_Faces,
	glyph_pbfs: bool,
	previous: mln_engine.Glyph_Font,
) -> mln_engine.Glyph_Font {
	if mln_style.is_variation_selector(c_) || (previous != PBF && mln_style.extends_previous(c_)) {
		return previous
	}
	covers :: proc(face: ^mln_engine.Font_Face, c_: rune) -> bool {
		for range in face.ranges {
			if range.start <= u32(c_) && u32(c_) <= range.end {
				return true
			}
		}
		return false
	}
	system := false
	if !glyph_pbfs {
		for face in faces {
			system ||= face.font == SYSTEM
		}
	}
	rest := SYSTEM if system else PBF
	// The font of the first face that covers the character: a named one, then a
	// fallback, else `rest`.
	font := proc(
		c_: rune,
		stack: []string,
		faces: ^mln_engine.Font_Faces,
		glyph_pbfs: bool,
		rest: mln_engine.Glyph_Font,
	) -> mln_engine.Glyph_Font {
		for name in stack {
			for &face in faces {
				if name != "" && face.name == name && covers(&face, c_) {
					return face.font
				}
			}
		}
		// PBFs draw the text they can, before a fallback face.
		for &face in faces {
			if face.name == "" && !(glyph_pbfs && mln_style.char_in_supported_script(c_)) && covers(&face, c_) {
				return face.font
			}
		}
		return rest
	}(
		c_,
		stack,
		faces,
		glyph_pbfs,
		rest,
	)
	if font == SYSTEM && mln_style.breaks_or_stands_upright(c_) {
		return PBF
	}
	return font
}

// Free it with `mln_engine.font_face_destroy`.
face :: proc(name: string, font: u16, ranges: []mln_style.Font_Face_Range) -> mln_engine.Font_Face {
	face := mln_engine.font_face_make(name, "font.ttf", slice.clone_to_dynamic(ranges))
	face.font = mln_engine.Glyph_Font(font)
	return face
}

// The list takes ownership of `faces`. Free it with `destroy_faces`.
faces_of :: proc(faces: ..mln_engine.Font_Face) -> mln_engine.Font_Faces {
	return slice.clone_to_dynamic(faces)
}

destroy_faces :: proc(faces: ^mln_engine.Font_Faces) {
	support.destroy_all(faces[:], mln_engine.font_face_destroy)
	delete(faces^)
}

@(test)
layers__symbol__layout__glyph_table__tests__glyph_type_table_matches_the_faces_for_every_character :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	faces := faces_of(
		face("", 1, {{0x3000, 0x30FF}, {0x4E00, 0x9FFF}}),
		face("Noto Sans", 2, {{0x0600, 0x06FF}, {0x4E00, 0x4FFF}}),
		face("Open Sans", 3, {{0x0000, 0x007F}, {0x0500, 0x0650}}),
		face("Noto Sans", 4, {{0x0700, 0x07FF}, {0xFE00, 0xFE00}}),
		face("", 5, {{0x0640, 0x0800}, {0xF000, 0x1_0FFFF}}),
		face("", 6, {{0x0900, 0x0800}, {0x1_0000, 0x1_0FFF}}),
		face("", 1, {{0x3100, 0x31FF}}),
		face("Noto Sans", 8, {{0x1_F600, 0x1_F64F}, {0x2_0000, 0x2_A6DF}}),
		face("Open Sans", 9, {{0x1_F000, 0xFFFF_FFFF}}),
	)
	defer destroy_faces(&faces)
	check :: proc(t: ^testing.T, faces: ^mln_engine.Font_Faces) -> bool {
		stacks := [5][]string {
			{},
			{"Open Sans"},
			{"Noto Sans", "Open Sans"},
			{"Open Sans", "Noto Sans"},
			{"Missing", ""},
		}
		// The BMP, and around the bounds beyond it.
		characters := make([dynamic]rune, context.temp_allocator)
		add :: proc(characters: ^[dynamic]rune, code_point: u32) {
			// Surrogates are no characters.
			if code_point <= 0x10_FFFF && !(0xD800 <= code_point && code_point <= 0xDFFF) {
				append(characters, rune(code_point))
			}
		}
		for code_point in u32(0) ..= 0xFFFF {
			add(&characters, code_point)
		}
		for bound in ([]u32{0x1_0000, 0x1_0FFF, 0x1_F000, 0x1_F600, 0x1_F64F, 0x2_0000, 0x2_A6DF, 0x10_FFFF}) {
			for code_point in bound - 1 ..= bound + 1 {
				add(&characters, code_point)
			}
		}
		for stack in stacks {
			for glyph_pbfs in ([]bool{true, false}) {
				table := glyph_type_table_make(stack, faces, glyph_pbfs)
				defer glyph_type_table_destroy(&table)
				for c in characters {
					for previous in ([]mln_engine.Glyph_Font{PBF, mln_engine.Glyph_Font(7)}) {
						expected := scan(c, stack, faces, glyph_pbfs, previous)
						found := glyph_type_table_get(&table, c, previous)
						if found != expected {
							return testing.expectf(
								t,
								false,
								"%U in %v, PBFs %v: %v != %v",
								c,
								stack,
								glyph_pbfs,
								found,
								expected,
							)
						}
					}
				}
			}
		}
		return true
	}
	if !check(t, &faces) {
		return
	}
	system := slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0x0900, 0x097F}, {0x1780, 0x17FF}})
	append(&faces, mln_engine.font_face_system(system))
	check(t, &faces)
}

@(test)
layers__symbol__layout__glyph_table__tests__fallback_faces_draw_only_what_pbfs_cannot :: proc(t: ^testing.T) {
	testkit.begin(t)
	faces := faces_of(face("", 1, {{0x0000, 0xFFFF}}))
	defer destroy_faces(&faces)
	table := glyph_type_table_make({"Open Sans"}, &faces, true)
	defer glyph_type_table_destroy(&table)
	devanagari := mln_engine.Glyph_Font(1)
	testing.expect_value(t, glyph_type_table_get(&table, 'a', PBF), PBF)
	testing.expect_value(t, glyph_type_table_get(&table, '\u4E2D', PBF), PBF)
	testing.expect_value(t, glyph_type_table_get(&table, '\u0915', PBF), devanagari)
}

@(test)
layers__symbol__layout__glyph_table__tests__the_devices_fonts_draw_what_pbfs_cannot_or_all_without_pbfs :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	faces := faces_of(
		mln_engine.font_face_system(slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0x0900, 0x097F}})),
	)
	defer destroy_faces(&faces)
	stack := []string{"Open Sans"}
	with_pbfs := glyph_type_table_make(stack, &faces, true)
	defer glyph_type_table_destroy(&with_pbfs)
	testing.expect_value(t, glyph_type_table_get(&with_pbfs, 'a', PBF), PBF)
	testing.expect_value(t, glyph_type_table_get(&with_pbfs, '\u0915', PBF), SYSTEM)
	// A script the device has no font for stays with the PBFs.
	testing.expect_value(t, glyph_type_table_get(&with_pbfs, '\u1780', PBF), PBF)
	without_pbfs := glyph_type_table_make(stack, &faces, false)
	defer glyph_type_table_destroy(&without_pbfs)
	testing.expect_value(t, glyph_type_table_get(&without_pbfs, 'a', PBF), SYSTEM)
	testing.expect_value(t, glyph_type_table_get(&without_pbfs, '\u0915', PBF), SYSTEM)
	testing.expect_value(t, glyph_type_table_get(&without_pbfs, '\u1780', PBF), SYSTEM)
	testing.expect_value(t, glyph_type_table_get(&without_pbfs, '\u0627', PBF), SYSTEM)
	// Line breaking and vertical writing place these on their own.
	testing.expect_value(t, glyph_type_table_get(&without_pbfs, ' ', SYSTEM), PBF)
	testing.expect_value(t, glyph_type_table_get(&without_pbfs, '\n', SYSTEM), PBF)
	testing.expect_value(t, glyph_type_table_get(&without_pbfs, '-', SYSTEM), PBF)
	testing.expect_value(t, glyph_type_table_get(&without_pbfs, '\u4E2D', SYSTEM), PBF)
	testing.expect_value(t, glyph_type_table_get(&without_pbfs, '\uAC00', SYSTEM), PBF)
	// A joiner stays with the shaped text before it.
	testing.expect_value(t, glyph_type_table_get(&with_pbfs, '\u200D', SYSTEM), SYSTEM)
	testing.expect_value(t, glyph_type_table_get(&with_pbfs, '\u200D', PBF), PBF)
}

@(test)
layers__symbol__layout__glyph_table__tests__variation_selectors_stay_with_their_base :: proc(t: ^testing.T) {
	testkit.begin(t)
	faces := faces_of(face("Noto Sans", 2, {{0x4E00, 0x9FFF}}))
	defer destroy_faces(&faces)
	table := glyph_type_table_make({"Noto Sans"}, &faces, true)
	defer glyph_type_table_destroy(&table)
	han := mln_engine.Glyph_Font(2)
	testing.expect_value(t, glyph_type_table_get(&table, '\uFE00', han), han)
	testing.expect_value(t, glyph_type_table_get(&table, '\uFE0F', han), han)
	testing.expect_value(t, glyph_type_table_get(&table, '\U000E0100', han), han)
}

@(test)
layers__symbol__layout__glyph_table__tests__glyph_type_table_is_empty_without_a_face_for_the_stack :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	faces := faces_of(face("Noto Sans", 2, {{0x0600, 0x06FF}}))
	defer destroy_faces(&faces)
	table := glyph_type_table_make({"Open Sans"}, &faces, true)
	defer glyph_type_table_destroy(&table)
	testing.expect_value(t, len(table.spans), 0)
	testing.expect_value(t, glyph_type_table_get(&table, '\u0620', PBF), PBF)
}

@(test)
layers__symbol__layout__glyph_table__tests__combining_marks_promote_their_pbf_word_to_system_shaping :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	faces := faces_of(
		mln_engine.font_face_system(slice.clone_to_dynamic([]mln_style.Font_Face_Range{{0, u32(utf8.MAX_RUNE)}})),
	)
	defer destroy_faces(&faces)
	table := glyph_type_table_make({"Open Sans"}, &faces, true)
	defer glyph_type_table_destroy(&table)
	// In temp memory.
	assign :: proc(table: ^Glyph_Type_Table, s: string) -> []mln_engine.Glyph_Font {
		chars := utf8.string_to_runes(s, context.temp_allocator)
		return glyph_type_table_assign(table, chars, false)
	}
	expect_all :: proc(
		t: ^testing.T,
		types: []mln_engine.Glyph_Font,
		font: mln_engine.Glyph_Font,
		loc := #caller_location,
	) {
		testing.expectf(t, slice.count(types, font) == len(types), "%v are not all %v", types, font, loc = loc)
	}
	expect_types :: proc(
		t: ^testing.T,
		types: []mln_engine.Glyph_Font,
		expected: []mln_engine.Glyph_Font,
		loc := #caller_location,
	) {
		testing.expectf(t, slice.equal(types, expected), "%v != %v", types, expected, loc = loc)
	}

	// Precomposed Hangul and upright CJK stay on PBFs.
	expect_all(t, assign(&table, "東京한"), PBF)

	// Thai, Lao, conjoining Hangul Jamo, and supplementary characters go to system shaping.
	expect_all(t, assign(&table, "ถนนจักรวรรดิ"), SYSTEM)
	expect_all(t, assign(&table, "ວຽງຈັນ"), SYSTEM)
	expect_all(t, assign(&table, "\u1112\u1161\u11AB"), SYSTEM)
	expect_types(t, assign(&table, "\U00020000"), {SYSTEM})

	// Multiple separately marked clusters or joiners in one word stay in one shaped run.
	expect_all(t, assign(&table, "عَرَبي"), SYSTEM)
	expect_all(t, assign(&table, "ب\u200Dب\u0650"), SYSTEM)

	// A Thai cluster's mark does not promote adjacent Latin text to system shaping.
	expect_types(t, assign(&table, "สถานีBTS"), {SYSTEM, SYSTEM, SYSTEM, SYSTEM, SYSTEM, PBF, PBF, PBF})

	// Stacked combining marks on a Latin base promote only their word, stopping at mandatory line breaks.
	expect_types(
		t,
		assign(&table, "Hi Cafe\u0308\u0301s\u2028bar"),
		{
			PBF,
			PBF,
			PBF, // "Hi "
			SYSTEM,
			SYSTEM,
			SYSTEM,
			SYSTEM,
			SYSTEM,
			SYSTEM,
			SYSTEM, // "Cafe\u0308\u0301s"
			PBF,
			PBF,
			PBF,
			PBF, // "\u2028bar"
		},
	)

	// A mandatory separator, Unicode space, or punctuation (e.g. em dash) is not absorbed into the shaped run.
	expect_types(t, assign(&table, "\u2028\u0301"), {PBF, SYSTEM})
	for text in ([]string{"Foo\u2009Cafe\u0301", "Foo\u2014Cafe\u0301"}) {
		expect_types(t, assign(&table, text), {PBF, PBF, PBF, PBF, SYSTEM, SYSTEM, SYSTEM, SYSTEM, SYSTEM})
	}

	// A combining mark on a CJK character attaches only to its base character.
	expect_types(t, assign(&table, "東京か\u3099a"), {PBF, PBF, SYSTEM, SYSTEM, PBF})

	// An explicit unnamed fallback face also promotes the word when it covers the base.
	fallback := mln_engine.Glyph_Font(1)
	fallback_faces := faces_of(face("", 1, {{0x0000, 0xFFFF}}))
	defer destroy_faces(&fallback_faces)
	fallback_table := glyph_type_table_make({"Open Sans"}, &fallback_faces, true)
	defer glyph_type_table_destroy(&fallback_table)
	expect_all(t, assign(&fallback_table, "Cafe\u0301"), fallback)
}

@(test)
layers__symbol__layout__glyph_table__tests__combining_mark_outside_primary_unicode_range_falls_back_with_its_base :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	primary, fallback := mln_engine.Glyph_Font(1), mln_engine.Glyph_Font(2)
	faces := faces_of(
		face("Limited", 1, {{0x0048, 0x0049}}), // 'H' and 'I' only
		face("Full", 2, {{0x0000, 0xFFFF}}),
	)
	defer destroy_faces(&faces)
	table := glyph_type_table_make({"Limited", "Full"}, &faces, false)
	defer glyph_type_table_destroy(&table)
	// 'H' stays on Limited, while 'I' and its combining acute move together to Full.
	found := glyph_type_table_assign(&table, {'H', 'I', '\u0301', 'H'}, false)
	expected := [4]mln_engine.Glyph_Font{primary, fallback, fallback, primary}
	testing.expectf(t, slice.equal(found, expected[:]), "%v", found)
}
