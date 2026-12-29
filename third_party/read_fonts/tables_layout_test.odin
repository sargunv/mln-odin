#+test
#+private file
package mln_third_party_read_fonts

// The OpenType spec's examples are built here from the spec's tables. The
// script and feature tests read mln-rs's fixtures, whose values the
// goldens of testdata/layout-01 (its README.md) list. They find the script and
// feature lists of GSUB and GPOS through the headers' 16-bit offsets.
//
// Conditions, feature variations and device tables are tested in
// tables_layout_condition_test.odin.

import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

ENGINE_CRATE :: "crates/core/engine"
RENDER_TEST_CRATE :: "tools/render-test"

tag :: proc(s: string) -> font_types.Tag {
	return font_types.Tag{s[0], s[1], s[2], s[3]}
}

// Big-endian values appended to a byte buffer.
be_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

be_tag :: proc(b: ^[dynamic]u8, t: string) {
	append(b, t[0], t[1], t[2], t[3])
}

// The data of a table of a font (by its 16-bit header offset at `pos`),
// for the tables of GSUB and GPOS.
header_offset_table :: proc(
	t: ^testing.T,
	font: ^Font_Ref,
	table: string,
	pos: int,
	$T: typeid,
	loc := #caller_location,
) -> (
	value: T,
	ok: bool,
) {
	data, found := font_ref_table_data(font, tag(table))
	if !testing.expectf(t, found, "%s missing", table, loc = loc) {
		return
	}
	off, off_err := font_data_read_at(data, u16, pos)
	if !testing.expect_value(t, off_err, nil, loc = loc) {
		return
	}
	err: Read_Error
	value, err = offset_resolve(font_types.Offset16(off), T, data)
	if !testing.expect_value(t, err, nil, loc = loc) {
		return
	}
	return value, true
}

// ---- lookup flags ----

// `contains` holds only when every flag bit of `other` is set; the mark
// attachment class bits of `other` do not count, so an empty set of flags
// is in every flag.
@(test)
port__tables__layout__lookup_flag__contains_requires_every_flag_bit :: proc(t: ^testing.T) {
	testkit.begin(t)
	rtl_marks := LOOKUP_FLAG_RIGHT_TO_LEFT | LOOKUP_FLAG_IGNORE_MARKS
	testing.expect(t, lookup_flag_contains(rtl_marks, rtl_marks))
	testing.expect(t, lookup_flag_contains(rtl_marks, LOOKUP_FLAG_IGNORE_MARKS))
	testing.expect(t, !lookup_flag_contains(LOOKUP_FLAG_RIGHT_TO_LEFT, rtl_marks))
	testing.expect(t, !lookup_flag_contains(LOOKUP_FLAG_IGNORE_LIGATURES, rtl_marks))
	testing.expect(t, lookup_flag_contains(LOOKUP_FLAG_RIGHT_TO_LEFT, Lookup_Flag(0)))
	testing.expect(t, lookup_flag_contains(Lookup_Flag(0), Lookup_Flag(0)))
	testing.expect(t, lookup_flag_contains(Lookup_Flag(0), Lookup_Flag(0x0300)))
	testing.expect(t, !lookup_flag_contains(Lookup_Flag(0x0300), Lookup_Flag(0x0308)))
	testing.expect_value(t, lookup_flag_sub(rtl_marks, LOOKUP_FLAG_IGNORE_MARKS), LOOKUP_FLAG_RIGHT_TO_LEFT)
	testing.expect_value(t, u16(lookup_flag_from_bits_truncate(0xFFFF)), 0xFF1F)
	flag := Lookup_Flag(0x1234)
	lookup_flag_set_mark_attachment_class(&flag, 0x1AB)
	testing.expect_value(t, u16(flag), 0xAB34)
	testing.expect_value(t, testkit.maybe(lookup_flag_mark_attachment_class(flag)), Maybe(u16)(0xAB))
	testing.expect_value(t, testkit.maybe(lookup_flag_mark_attachment_class(LOOKUP_FLAG_IGNORE_MARKS)), nil)
}

// ---- layout ----

@(test)
port__tables__layout__tests__coverage_24bit_glyphs_and_indices :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Format 3: three 24-bit glyph IDs, including both width boundaries.
	bytes := [?]u8{0, 3, 0, 0, 3, 0, 0xFF, 0xFF, 1, 0, 0, 0xFF, 0xFF, 0xFF}
	coverage, err := font_read_read(Coverage_Table, Font_Data{bytes[:]})
	testing.expect_value(t, err, nil)
	glyphs: [dynamic]u32
	defer delete(glyphs)
	it := coverage_table_iter(&coverage)
	for g in coverage_table_iter_next(&it) {
		append(&glyphs, u32(g))
	}
	testing.expect_value(t, len(glyphs), 3)
	if len(glyphs) == 3 {
		testing.expect_value(t, glyphs[0], 65535)
		testing.expect_value(t, glyphs[1], 65536)
		testing.expect_value(t, glyphs[2], 0xFFFFFF)
	}
	index, ok := coverage_table_get(&coverage, font_types.Glyph_Id(65536))
	testing.expect(t, ok && index == 1)
	_, ok = coverage_table_get(&coverage, font_types.Glyph_Id(0x1000000))
	testing.expect(t, !ok)

	// Format 4: a range with a coverage index above 65535.
	bytes2 := [?]u8{0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 2, 1, 0, 0}
	coverage, err = font_read_read(Coverage_Table, Font_Data{bytes2[:]})
	testing.expect_value(t, err, nil)
	index, ok = coverage_table_get(&coverage, font_types.Glyph_Id(65538))
	testing.expect(t, ok && index == 65538)
	_, ok = coverage_table_get(&coverage, font_types.Glyph_Id(65539))
	testing.expect(t, !ok)
	testing.expect_value(t, coverage_table_population(&coverage), 3)
}

@(test)
port__tables__layout__tests__class_widths_follow_the_format :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Format 3 uses 24-bit class values, not just 24-bit glyph IDs.
	bytes := [?]u8{0, 3, 1, 0, 0, 0, 0, 2, 1, 0, 0, 0xFF, 0xFF, 0xFF}
	class, err := font_read_read(Class_Def, Font_Data{bytes[:]})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, class_def_get(&class, font_types.Glyph_Id(65536)), 65536)
	testing.expect_value(t, class_def_get(&class, font_types.Glyph_Id(65537)), 0xFFFFFF)
	testing.expect_value(t, class_def_get(&class, font_types.Glyph_Id(65538)), 0)

	// Format 4's range records still store a 16-bit class value.
	bytes2 := [?]u8{0, 4, 0, 0, 1, 1, 0, 0, 1, 0, 2, 0xFF, 0xFF}
	class, err = font_read_read(Class_Def, Font_Data{bytes2[:]})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, class_def_get(&class, font_types.Glyph_Id(65538)), 65535)
	testing.expect_value(t, class_def_get(&class, font_types.Glyph_Id(65539)), 0)
	count := 0
	it := class_def_iter(&class)
	for _ in class_def_iter_next(&it) {
		count += 1
	}
	testing.expect_value(t, count, 3)
}

@(test)
port__tables__layout__tests__truncated_wide_arrays_do_not_match :: proc(t: ^testing.T) {
	testkit.begin(t)
	cov3 := [?]u8{0, 3, 0, 0, 1}
	cov4 := [?]u8{0, 4, 0, 0, 1}
	for bytes in ([?][]u8{cov3[:], cov4[:]}) {
		coverage, err := font_read_read(Coverage_Table, Font_Data{bytes})
		testing.expect_value(t, err, nil)
		_, ok := coverage_table_get(&coverage, font_types.Glyph_Id(0))
		testing.expect(t, !ok)
	}
	cd3 := [?]u8{0, 3, 1, 0, 0, 0, 0, 1}
	cd4 := [?]u8{0, 4, 0, 0, 1}
	for bytes in ([?][]u8{cd3[:], cd4[:]}) {
		class, err := font_read_read(Class_Def, Font_Data{bytes})
		testing.expect_value(t, err, nil)
		testing.expect_value(t, class_def_get(&class, font_types.Glyph_Id(65536)), 0)
	}
}

@(test)
port__tables__layout__tests__coverage_get_format1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// manually generated, corresponding to the glyphs (1, 7, 13, 27, 44);
	cov1_data := [?]u8{0, 1, 0, 5, 0, 1, 0, 7, 0, 13, 0, 27, 0, 44}

	coverage, err := font_read_read(Coverage_Format1, Font_Data{cov1_data[:]})
	testing.expect_value(t, err, nil)
	expect_index :: proc(
		t: ^testing.T,
		coverage: ^Coverage_Format1,
		g: u32,
		want: Maybe(u16),
		loc := #caller_location,
	) {
		index, ok := coverage_format1_get(coverage, font_types.Glyph_Id(g))
		got: Maybe(u16)
		if ok {
			got = index
		}
		testing.expect_value(t, got, want, loc = loc)
	}
	expect_index(t, &coverage, 1, 0)
	expect_index(t, &coverage, 2, nil)
	expect_index(t, &coverage, 7, 1)
	expect_index(t, &coverage, 27, 3)
	expect_index(t, &coverage, 45, nil)
}

coverage_format2_index :: proc(coverage: ^Coverage_Format2, g: u32) -> Maybe(u16) {
	index, ok := coverage_format2_get(coverage, font_types.Glyph_Id(g))
	if ok {
		return index
	}
	return nil
}

@(test)
port__tables__layout__tests__coverage_get_format2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// manually generated, corresponding to glyphs (5..10) and (30..40).
	cov2_data := [?]u8{0, 2, 0, 2, 0, 5, 0, 9, 0, 0, 0, 30, 0, 39, 0, 5}
	coverage, err := font_read_read(Coverage_Format2, Font_Data{cov2_data[:]})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, coverage_format2_index(&coverage, 2), nil)
	testing.expect_value(t, coverage_format2_index(&coverage, 7), 2)
	testing.expect_value(t, coverage_format2_index(&coverage, 9), 4)
	testing.expect_value(t, coverage_format2_index(&coverage, 10), nil)
	testing.expect_value(t, coverage_format2_index(&coverage, 32), 7)
	testing.expect_value(t, coverage_format2_index(&coverage, 39), 14)
	testing.expect_value(t, coverage_format2_index(&coverage, 40), nil)
}

// <https://github.com/googlefonts/fontations/issues/1887>
@(test)
port__tables__layout__tests__coverage_get_format2_no_u16_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A single range covering glyphs 40000..=40010 with a high
	// start_coverage_index, as occurs in large CJK fonts, and which
	// was causing an overflow.
	cov2_data := [?]u8{0, 2, 0, 1, 0x9c, 0x40, 0x9c, 0x4a, 0x9c, 0x40}
	coverage, err := font_read_read(Coverage_Format2, Font_Data{cov2_data[:]})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, coverage_format2_index(&coverage, 40000), 40000)
	testing.expect_value(t, coverage_format2_index(&coverage, 40005), 40005)
	testing.expect_value(t, coverage_format2_index(&coverage, 40010), 40010)
	testing.expect_value(t, coverage_format2_index(&coverage, 40011), nil)
}

@(test)
port__tables__layout__tests__coverage_get_format2_rejects_overflowing_coverage_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The start_coverage_index plus offset to glyph 2 would overflow u16.
	cov2_data := [?]u8{0, 2, 0, 1, 0, 1, 0, 2, 0xff, 0xff}
	coverage, err := font_read_read(Coverage_Format2, Font_Data{cov2_data[:]})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, coverage_format2_index(&coverage, 1), max(u16))
	testing.expect_value(t, coverage_format2_index(&coverage, 2), nil)
}

// The OpenType spec's GDEF MarkAttachClassDef example: a format 2 table of four
// ranges.
markattachclassdef_table := [?]u8 {
	0x00,
	0x02,
	0x00,
	0x04,
	0x02,
	0x68,
	0x02,
	0x6A,
	0x00,
	0x01,
	0x02,
	0x70,
	0x02,
	0x72,
	0x00,
	0x01,
	0x02,
	0x8C,
	0x02,
	0x8F,
	0x00,
	0x02,
	0x02,
	0x95,
	0x02,
	0x95,
	0x00,
	0x02,
}

@(test)
port__tables__layout__tests__classdef_get_format2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	classdef, err := font_read_read(Class_Def, Font_Data{markattachclassdef_table[:]})
	testing.expect_value(t, err, nil)
	_, is_format2 := classdef.(Class_Def_Format2)
	testing.expect(t, is_format2)
	Pair :: struct {
		gid:   u16,
		class: u32,
	}
	gid_class_pairs := [?]Pair {
		{616, 1},
		{617, 1},
		{618, 1},
		{624, 1},
		{625, 1},
		{626, 1},
		{652, 2},
		{653, 2},
		{654, 2},
		{655, 2},
		{661, 2},
	}
	for pair in gid_class_pairs {
		g := font_types.Glyph_Id(font_types.Glyph_Id16(pair.gid))
		testing.expect_value(t, class_def_get(&classdef, g), pair.class)
	}
	it := class_def_iter(&classdef)
	for g, class in class_def_iter_next(&it) {
		testing.expect_value(t, class_def_get(&classdef, g), class)
	}
}

@(test)
port__tables__layout__tests__classdef_format1_short_read_no_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	// glyph_count is 5, but only one class value is present.
	bytes := [?]u8{0, 1, 0, 10, 0, 5, 0, 1}
	classdef, err := font_read_read(Class_Def_Format1, Font_Data{bytes[:]})
	testing.expect_value(t, err, nil)

	testing.expect_value(t, class_def_format1_get(&classdef, font_types.Glyph_Id(10)), 0)
	testing.expect_value(t, class_def_format1_get(&classdef, font_types.Glyph_Id(11)), 0)
}

@(test)
port__tables__layout__tests__bit_storage_tests :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, bit_storage(0), 0)
	testing.expect_value(t, bit_storage(1), 1)
	testing.expect_value(t, bit_storage(2), 2)
	testing.expect_value(t, bit_storage(4), 3)
	testing.expect_value(t, bit_storage(9), 4)
	testing.expect_value(t, bit_storage(0x123), 9)
	testing.expect_value(t, bit_storage(0x1234), 13)
	testing.expect_value(t, bit_storage(0xffff), 16)
	testing.expect_value(t, bit_storage(0xffff_ffff), 32)
}

@(test)
port__tables__layout__tests__default_coverage :: proc(t: ^testing.T) {
	testkit.begin(t)
	coverage := coverage_table_default()
	count := 0
	it := coverage_table_iter(&coverage)
	for _ in coverage_table_iter_next(&it) {
		count += 1
	}
	testing.expect_value(t, count, 0)
}

MATERIAL_SYMBOLS_SUBSET :: "model-varc-01/fonts/material_symbols_subset.ttf"
NAMES_ONLY :: "model-font-02/fonts/names_only.ttf"

// The bytes of `testdata/<rel>`; free them with `delete`.
font_test_data :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// Normalized coordinates for the font at one value on one axis, from the
// temporary allocator.
coords_at :: proc(t: ^testing.T, font: ^Font_Ref, tag: font_types.Tag, value: f32) -> []font_types.F2_Dot14 {
	fvar, fvar_err := table_provider_fvar(font)
	testing.expect_value(t, fvar_err, nil)
	coords := make([]font_types.F2_Dot14, int(fvar_axis_count(&fvar)), context.temp_allocator)
	avar, avar_err := table_provider_avar(font)
	user_coords := [1]Fvar_User_Coord{{tag, font_types.fixed_from_f64(f64(value))}}
	fvar_user_to_normalized(&fvar, &avar if avar_err == nil else nil, user_coords[:], coords)
	return coords
}

@(test)
port__tables__layout__tests__selected_feature_variations :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := font_test_data(t, MATERIAL_SYMBOLS_SUBSET)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_err := font_ref_make(data)
	testing.expect_value(t, font_err, nil)
	Case :: struct {
		// FILL value
		fill:     f32,
		// [GSUB feature variation index, GPOS feature variation index]
		expected: [2]Maybe(u32),
	}
	cases := [?]Case{{0.0, {nil, nil}}, {0.5, {nil, nil}}, {0.98, {nil, nil}}, {0.99, {0, nil}}, {1.0, {0, nil}}}
	for c in cases {
		coords := coords_at(t, &font, font_types.Tag{'F', 'I', 'L', 'L'}, c.fill)
		selected := selected_feature_variations_make(&font, coords)
		testing.expectf(t, selected.gsub == c.expected[0], "fill=%v", c.fill)
		testing.expectf(t, selected.gpos == c.expected[1], "fill=%v", c.fill)
	}
}

@(test)
port__tables__layout__tests__a_font_without_the_layout_tables_selects_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := font_test_data(t, NAMES_ONLY)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_err := font_ref_make(data)
	testing.expect_value(t, font_err, nil)
	testing.expect_value(t, selected_feature_variations_make(&font, {}), Selected_Feature_Variations{})
}

@(test)
port__tables__layout__tests__default_classdef :: proc(t: ^testing.T) {
	testkit.begin(t)
	classdef := class_def_default()
	testing.expect_value(t, class_def_population(&classdef), 0)
	count := 0
	it := class_def_iter(&classdef)
	for _ in class_def_iter_next(&it) {
		count += 1
	}
	testing.expect_value(t, count, 0)
}

// A test implementation of `ExtensionLookup`: an extension subtable whose
// 32-bit offset at byte 4 leads to the subtable, as GSUB's and GPOS's do.
@(private = "package")
Test_Extension :: struct {
	data: Font_Data,
}

// impl(FontRead)
@(private = "package")
test_extension_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: Test_Extension,
	err: Read_Error,
) where T ==
	Test_Extension {
	if len(data.bytes) < 8 {
		return {}, Read_Error_Out_Of_Bounds{}
	}
	return Test_Extension{data = data}, nil
}

// impl(ExtensionLookup)
@(private = "package")
test_extension_extension :: proc(self: ^Test_Extension) -> (value: Font_Data, err: Read_Error) {
	off := font_data_read_at(self.data, u32, 4) or_return
	return offset_resolve(font_types.Offset32(off), Font_Data, self.data)
}

// The u16 a subtable starts with (0 when it is shorter).
first_u16 :: proc(data: Font_Data) -> u16 {
	value, _ := font_data_read_at(data, u16, 0)
	return value
}

@(test)
port__tables__layout__subtables_follow_extensions :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A lookup of two subtables (at 10 and 26), each an extension whose
	// target lies 8 bytes past it.
	bytes: [dynamic]u8
	defer delete(bytes)
	be_u16(&bytes, 7)
	be_u16(&bytes, 0)
	be_u16(&bytes, 2)
	be_u16(&bytes, 10)
	be_u16(&bytes, 26)
	for target in ([?]u16{0xAAAA, 0xBBBB}) {
		be_u16(&bytes, 1)
		be_u16(&bytes, 1)
		be_u16(&bytes, 0)
		be_u16(&bytes, 8)
		be_u16(&bytes, target)
		if target == 0xAAAA {
			be_u16(&bytes, 0) // pads the first target to 8 bytes
			be_u16(&bytes, 0)
			be_u16(&bytes, 0)
		}
	}
	lookup, err := font_read_read(Layout_Lookup, Font_Data{bytes[:]})
	testing.expect_value(t, err, nil)
	offsets := layout_lookup_subtable_offsets(&lookup)
	data := layout_lookup_offset_data(&lookup)

	plain := subtables_make(Font_Data, Test_Extension, offsets, data)
	testing.expect_value(t, subtables_len(&plain), 2)
	testing.expect(t, !subtables_is_empty(&plain))
	first, first_err := subtables_get(&plain, 0)
	testing.expect_value(t, first_err, nil)
	testing.expect_value(t, first_u16(first), 1)

	ext := subtables_make_extension(Font_Data, Test_Extension, offsets, data)
	testing.expect_value(t, subtables_len(&ext), 2)
	targets: [dynamic]u16
	defer delete(targets)
	it := subtables_iter(&ext)
	for target, target_err in subtables_iter_next(&it) {
		testing.expect_value(t, target_err, nil)
		append(&targets, first_u16(target))
	}
	testing.expect_value(t, len(targets), 2)
	if len(targets) == 2 {
		testing.expect_value(t, targets[0], 0xAAAA)
		testing.expect_value(t, targets[1], 0xBBBB)
	}
	second, second_err := subtables_get(&ext, 1)
	testing.expect_value(t, second_err, nil)
	testing.expect_value(t, first_u16(second), 0xBBBB)
	_, past_err := subtables_get(&ext, 2)
	testing.expect_value(t, past_err, Read_Error(Read_Error_Invalid_Collection_Index(2)))
}

// ---- the spec's examples ----

@(test)
port__tables__layout__spec_tests__example_1_scripts :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#example-1-scriptlist-table-and-scriptrecords
	// (the script tables are minimal)
	scripts: [dynamic]u8
	defer delete(scripts)
	be_u16(&scripts, 3)
	be_tag(&scripts, "hani")
	be_u16(&scripts, 20)
	be_tag(&scripts, "kana")
	be_u16(&scripts, 24)
	be_tag(&scripts, "latn")
	be_u16(&scripts, 28)
	for _ in 0 ..< 6 {
		be_u16(&scripts, 0)
	}

	table, err := font_read_read(Script_List, Font_Data{scripts[:]})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, script_list_script_count(&table), 3)
	records := script_list_script_records(&table)
	testing.expect_value(t, script_record_script_tag(records[0]), tag("hani"))
	testing.expect_value(t, script_record_script_tag(records[1]), tag("kana"))
	testing.expect_value(t, script_record_script_tag(records[2]), tag("latn"))
}

@(test)
port__tables__layout__spec_tests__example_2_scripts_and_langs :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#example-2-script-table-langsysrecord-and-langsys-table
	bytes: [dynamic]u8
	defer delete(bytes)
	be_u16(&bytes, 10) // defaultLangSys
	be_u16(&bytes, 1) // langSysCount
	be_tag(&bytes, "URD ")
	be_u16(&bytes, 22)
	// default LangSys
	for v in ([?]u16{0, 0xFFFF, 3, 0, 1, 2}) {
		be_u16(&bytes, v)
	}
	// Urdu LangSys
	for v in ([?]u16{0, 3, 3, 0, 1, 2}) {
		be_u16(&bytes, v)
	}

	table, err := font_read_read(Script, Font_Data{bytes[:]})
	testing.expect_value(t, err, nil)
	def_sys, def_err, def_some := script_default_lang_sys(&table)
	testing.expect(t, def_some)
	testing.expect_value(t, def_err, nil)
	testing.expect_value(t, lang_sys_required_feature_index(&def_sys), 0xffff)
	testing.expect_value(t, lang_sys_feature_index_count(&def_sys), 3)
	testing.expect_value(t, script_lang_sys_count(&table), 1)

	urdu_record := script_lang_sys_records(&table)[0]
	testing.expect_value(t, lang_sys_record_lang_sys_tag(urdu_record), tag("URD "))
	urdu_sys, urdu_err := lang_sys_record_lang_sys(urdu_record, script_offset_data(&table))
	testing.expect_value(t, urdu_err, nil)
	testing.expect_value(t, lang_sys_required_feature_index(&urdu_sys), 3)
	testing.expect_value(t, lang_sys_feature_index_count(&urdu_sys), 3)
}

@(test)
port__tables__layout__spec_tests__example_3_featurelist_and_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	// https://docs.microsoft.com/en-us/typography/opentype/spec/chapter2#example-3-featurelist-table-and-feature-table
	bytes: [dynamic]u8
	defer delete(bytes)
	be_u16(&bytes, 3)
	be_tag(&bytes, "liga")
	be_u16(&bytes, 20)
	be_tag(&bytes, "liga")
	be_u16(&bytes, 26)
	be_tag(&bytes, "smcp")
	be_u16(&bytes, 32)
	for v in ([?]u16{0, 1, 0, 0, 1, 1, 0, 2, 2, 3}) {
		be_u16(&bytes, v)
	}

	table, err := font_read_read(Feature_List, Font_Data{bytes[:]})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, feature_list_feature_count(&table), 3)
	turkish_liga_record := feature_list_feature_records(&table)[0]
	feature, feature_err := feature_record_feature(turkish_liga_record, feature_list_offset_data(&table))
	testing.expect_value(t, feature_err, nil)
	testing.expect(t, font_types.nullable_is_null(layout_feature_feature_params_offset(&feature)))
	testing.expect_value(t, len(layout_feature_lookup_list_indices(&feature)), 1)
}

// ---- scripts ----

// The GSUB script list of `noto-sans-devanagari.ttf`: DFLT, dev2 with MAR and
// NEP, latn with MOL and ROM.
devanagari_gsub :: proc(t: ^testing.T, data: ^[]u8) -> (font: Font_Ref, ok: bool) {
	bytes := testkit.read_crate_file(
		t,
		RENDER_TEST_CRATE,
		"testdata/assets/glyphs/Noto Sans Regular/devanagari.ttf",
	) or_return
	data^ = bytes
	err: Read_Error
	font, err = font_ref_make(bytes)
	if !testing.expect_value(t, err, nil) {
		return
	}
	return font, true
}

@(test)
port__tables__layout__script__tests__script_index_for_tag :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes, read_ok := testkit.read_crate_file(t, ENGINE_CRATE, "tests/fixtures/fraction.ttf")
	if !read_ok {
		return
	}
	defer delete(bytes)
	font, err := font_ref_make(bytes)
	testing.expect_value(t, err, nil)
	gsub_scripts, ok := header_offset_table(t, &font, "GSUB", 4, Script_List)
	if !ok {
		return
	}
	ordered_scripts := [?]string{"DFLT", "cyrl", "grek", "latn"}
	for name, index in ordered_scripts {
		found_index, found := script_list_index_for_tag(&gsub_scripts, tag(name))
		testing.expect(t, found && found_index == u16(index))
	}
}

@(test)
port__tables__layout__script__tests__simple_script_tag_from_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	unicode_tags := [?]string{"Cyrl", "Grek", "Hebr", "Latn"}
	for unicode_tag in unicode_tags {
		// These should all return a single tag that is simply
		// the lowercase version of the Unicode tag
		bytes := tag(unicode_tag)
		bytes[0] += 'a' - 'A'
		expected_tag := bytes
		result := script_tags_from_unicode(tag(unicode_tag))
		got := script_tags_as_slice(&result)
		testing.expect_value(t, len(got), 1)
		if len(got) == 1 {
			testing.expect_value(t, got[0], expected_tag)
		}
	}
}

expect_script_tags :: proc(t: ^testing.T, unicode_tag: string, ot_tags: []string, loc := #caller_location) {
	result := script_tags_from_unicode(tag(unicode_tag))
	got := script_tags_as_slice(&result)
	testing.expectf(t, len(got) == len(ot_tags), "%s: %d tags", unicode_tag, len(got), loc = loc)
	for ot_tag, i in ot_tags {
		if i < len(got) {
			testing.expect_value(t, got[i], tag(ot_tag), loc = loc)
		}
	}
}

@(test)
port__tables__layout__script__tests__exception_script_tag_from_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	// (Unicode, OpenType)
	expect_script_tags(t, "Kana", {"kana"})
	// Hiragana maps to kana
	expect_script_tags(t, "Hira", {"kana"})
	// Unicode extends last char but OpenType pads with spaces
	// for tags < 4 bytes
	expect_script_tags(t, "Nkoo", {"nko "})
	expect_script_tags(t, "Yiii", {"yi  "})
	expect_script_tags(t, "Vaii", {"vai "})
}

@(test)
port__tables__layout__script__tests__multi_script_tags_from_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	// (Unicode, OpenType)
	expect_script_tags(t, "Beng", {"bng3", "bng2", "beng"})
	expect_script_tags(t, "Orya", {"ory3", "ory2", "orya"})
	expect_script_tags(t, "Mlym", {"mlm3", "mlm2", "mlym"})
	// There's no version 3 tag for Myanmar
	expect_script_tags(t, "Mymr", {"mym2", "mymr"})
}

@(test)
port__tables__layout__script__tests__select_scripts_from_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes: []u8
	font, ok := devanagari_gsub(t, &bytes)
	defer delete(bytes)
	if !ok {
		return
	}
	gsub_scripts: Script_List
	gsub_scripts, ok = header_offset_table(t, &font, "GSUB", 4, Script_List)
	if !ok {
		return
	}
	// We know Devanagari is available
	deva_tags := script_tags_from_unicode(tag("Deva"))
	deva, deva_ok := script_list_select(&gsub_scripts, script_tags_as_slice(&deva_tags))
	testing.expect(t, deva_ok)
	testing.expect_value(t, deva, Selected_Script{tag = tag("dev2"), index = 1, is_fallback = false})
	// But this font doesn't contain any Bengali so we'll
	// select a fallback
	beng_tags := script_tags_from_unicode(tag("Beng"))
	beng, beng_ok := script_list_select(&gsub_scripts, script_tags_as_slice(&beng_tags))
	testing.expect(t, beng_ok)
	testing.expect_value(t, beng, Selected_Script{tag = tag("DFLT"), index = 0, is_fallback = true})
}

@(test)
port__tables__layout__script__tests__script_list_get :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The font's latn script is at index 2.
	LATN := font_types.Tag{'l', 'a', 't', 'n'}
	bytes: []u8
	font, ok := devanagari_gsub(t, &bytes)
	defer delete(bytes)
	if !ok {
		return
	}
	script_list: Script_List
	script_list, ok = header_offset_table(t, &font, "GSUB", 4, Script_List)
	if !ok {
		return
	}
	latn_script_index, found := script_list_index_for_tag(&script_list, LATN)
	testing.expect(t, found)
	testing.expect_value(t, latn_script_index, 2)
	script, err := script_list_get(&script_list, latn_script_index)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, script.tag, LATN)
}

@(test)
port__tables__layout__script__tests__script_lang_sys_helpers :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The first language system of the font's latn script (index 2) is MOL.
	MOL := font_types.Tag{'M', 'O', 'L', ' '}
	bytes: []u8
	font, ok := devanagari_gsub(t, &bytes)
	defer delete(bytes)
	if !ok {
		return
	}
	script_list: Script_List
	script_list, ok = header_offset_table(t, &font, "GSUB", 4, Script_List)
	if !ok {
		return
	}
	script, err := script_list_get(&script_list, 2)
	testing.expect_value(t, err, nil)
	lang_sys_index, found := script_lang_sys_index_for_tag(&script.element, MOL)
	testing.expect(t, found)
	testing.expect_value(t, lang_sys_index, 0)
	lang_sys, lang_sys_err := script_lang_sys(&script.element, lang_sys_index)
	testing.expect_value(t, lang_sys_err, nil)
	testing.expect_value(t, lang_sys.tag, MOL)
}

@(test)
port__tables__layout__script__tests__feature_index_for_tag :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The features aalt and abvs of the default language system of the font's
	// latn script are 0 and 1.
	bytes: []u8
	font, ok := devanagari_gsub(t, &bytes)
	defer delete(bytes)
	if !ok {
		return
	}
	script_list: Script_List
	script_list, ok = header_offset_table(t, &font, "GSUB", 4, Script_List)
	if !ok {
		return
	}
	feature_list: Feature_List
	feature_list, ok = header_offset_table(t, &font, "GSUB", 6, Feature_List)
	if !ok {
		return
	}
	script, err := script_list_get(&script_list, 2)
	testing.expect_value(t, err, nil)
	lang_sys, lang_sys_err, present := script_default_lang_sys(&script.element)
	testing.expect(t, present)
	testing.expect_value(t, lang_sys_err, nil)
	index, found := lang_sys_feature_index_for_tag(&lang_sys, &feature_list, tag("aalt"))
	testing.expect(t, found && index == 0)
	index, found = lang_sys_feature_index_for_tag(&lang_sys, &feature_list, tag("abvs"))
	testing.expect(t, found && index == 1)
	for name in ([?]string{"locl", "rlig", "liga"}) {
		_, found = lang_sys_feature_index_for_tag(&lang_sys, &feature_list, tag(name))
		testing.expectf(t, !found, "%s", name)
	}
}

// ---- features ----

@(test)
port__tables__layout__feature__tests__feature_list_get :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The GPOS features of khmer.ttf are abvm and dist.
	bytes, read_ok := testkit.read_crate_file(t, ENGINE_CRATE, "tests/fixtures/khmer.ttf")
	if !read_ok {
		return
	}
	defer delete(bytes)
	font, err := font_ref_make(bytes)
	testing.expect_value(t, err, nil)
	feature_list, ok := header_offset_table(t, &font, "GPOS", 6, Feature_List)
	if !ok {
		return
	}
	first, first_err := feature_list_get(&feature_list, 0)
	testing.expect_value(t, first_err, nil)
	testing.expect_value(t, first.tag, tag("abvm"))
	second, second_err := feature_list_get(&feature_list, 1)
	testing.expect_value(t, second_err, nil)
	testing.expect_value(t, second.tag, tag("dist"))
	_, past_err := feature_list_get(&feature_list, 2)
	testing.expect(t, past_err != nil)
}

// ---- headers ----

original :: proc(offset: u16) -> font_types.Nullable(font_types.Offset16) {
	return font_types.Nullable(font_types.Offset16){font_types.Offset16(offset)}
}

extended :: proc(offset: u32) -> Maybe(font_types.Nullable(font_types.Offset32)) {
	return font_types.Nullable(font_types.Offset32){font_types.Offset32(offset)}
}

@(test)
port__tables__layout__header__tests__header_offset_prefers_nonzero_extended_offset :: proc(t: ^testing.T) {
	testkit.begin(t)
	value, err := header_offset_select(original(10), extended(70000), true)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, value, Header_Offset(Header_Offset_Extended(70000)))
}

@(test)
port__tables__layout__header__tests__header_offset_falls_back_to_original_offset :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A zero extended offset defers to the original one.
	value, err := header_offset_select(original(10), extended(0), true)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, value, Header_Offset(Header_Offset_Original(10)))
	// A header version without the extended field ignores it.
	value, err = header_offset_select(original(10), extended(70000), false)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, value, Header_Offset(Header_Offset_Original(10)))
	value, err = header_offset_select(original(0), extended(0), true)
	testing.expect_value(t, err, nil)
	testing.expect(t, header_offset_is_null(value))
}

@(test)
port__tables__layout__header__tests__header_offset_requires_extended_field_in_extended_header :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := header_offset_select(original(10), nil, true)
	testing.expect_value(t, err, Read_Error(Read_Error_Out_Of_Bounds{}))
	value, err2 := header_offset_select(original(10), nil, false)
	testing.expect_value(t, err2, nil)
	testing.expect_value(t, value, Header_Offset(Header_Offset_Original(10)))
}

@(test)
port__tables__layout__header__header_offset_resolves_unless_null :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes := [?]u8{0, 0, 0, 0, 0xAB, 0xCD}
	data := Font_Data{bytes[:]}
	target, err, ok := header_offset_resolve(Header_Offset(Header_Offset_Extended(4)), Font_Data, data)
	testing.expect(t, ok)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(target.bytes), 2)
	testing.expect_value(t, header_offset_offset(Header_Offset(Header_Offset_Original(4))), 4)
	_, _, ok = header_offset_resolve(Header_Offset(Header_Offset_Original(0)), Font_Data, data)
	testing.expect(t, !ok)
}

// ---- golden: testdata/layout-01 ----
//
// Writes the text that the oracle writes, line by line.

// The most glyphs an iteration or a `get` sweep visits; more is noted as
// `truncated`.
MAX_ITEMS :: 0x20000

// Unicode scripts whose OpenType tags every script list is asked to select.
SELECT_SCRIPTS :: [?]string {
	"Latn",
	"Cyrl",
	"Grek",
	"Hebr",
	"Deva",
	"Beng",
	"Khmr",
	"Mymr",
	"Hani",
	"Arab",
	"Zmth",
	"Hira",
}

// Glyphs probed beyond a table's own: the 16- and 24-bit limits.
EDGE_PROBES :: [?]u32{0xFFFF, 0x1_0000, 0x1_0001, 0xFF_FFFF, 0x100_0000, max(u32)}

FLAG_CASES :: [?]u16{0, 1, 2, 4, 8, 0x10, 0x1F, 0xE0, 0xFF, 0x100, 0x0F00, 0xFF00, 0xFFFF, 0x8017}

// Every script tag of ISO 15924 that `script_tags_from_unicode` treats
// specially, and a few it does not.
UNICODE_SCRIPTS :: [?]string {
	"Beng",
	"Deva",
	"Gujr",
	"Guru",
	"Knda",
	"Mlym",
	"Mymr",
	"Orya",
	"Taml",
	"Telu",
	"Zmth",
	"Hira",
	"Kana",
	"Laoo",
	"Yiii",
	"Nkoo",
	"Vaii",
	"Latn",
	"Cyrl",
	"Grek",
	"Hebr",
	"Zyyy",
	"latn",
	"Aaaa",
	"Zzzz",
	"1234",
}

// ---- text of values ----

error_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	return strings.to_string(b)
}

tag_text :: proc(t: font_types.Tag) -> string {
	b := strings.builder_make(context.temp_allocator)
	font_types.tag_format(&b, t)
	return strings.to_string(b)
}

opt :: proc(v: $T, ok: bool) -> string {
	if ok {
		return fmt.tprintf("Some(%v)", v)
	}
	return "None"
}

hex32_or_error :: proc(v: u32, err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	return fmt.tprintf("0x%08x", v)
}

Index_Pair :: struct {
	glyph: u32,
	index: u32,
	some:  bool,
}

// Runs of `(glyph, index)` pairs: consecutive glyphs whose indices are
// consecutive (`a-b@i`, or `a@i` alone), and glyphs without an index `a@-`.
index_runs :: proc(pairs: []Index_Pair) -> string {
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(pairs) {
		p0 := pairs[i]
		j := i + 1
		for j < len(pairs) {
			p := pairs[j]
			pp := pairs[j - 1]
			next_glyph := pp.glyph != max(u32) && pp.glyph + 1 == p.glyph
			next_value: bool
			if pp.some && p.some {
				next_value = pp.index != max(u32) && pp.index + 1 == p.index
			} else {
				next_value = !pp.some && !p.some
			}
			if !(next_glyph && next_value) {
				break
			}
			j += 1
		}
		g1 := pairs[j - 1].glyph
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		v := fmt.tprintf("%d", p0.index) if p0.some else "-"
		if g1 == p0.glyph {
			fmt.sbprintf(&b, "%d@%s", p0.glyph, v)
		} else {
			fmt.sbprintf(&b, "%d-%d@%s", p0.glyph, g1, v)
		}
		i = j
	}
	return strings.to_string(b)
}

Class_Pair :: struct {
	glyph: u32,
	class: u32,
}

// Runs of `(glyph, class)` pairs: consecutive glyphs of one class (`a-b=c`,
// or `a=c` alone).
class_runs :: proc(pairs: []Class_Pair) -> string {
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(pairs) {
		p0 := pairs[i]
		j := i + 1
		for j < len(pairs) &&
		    pairs[j - 1].glyph != max(u32) &&
		    pairs[j - 1].glyph + 1 == pairs[j].glyph &&
		    pairs[j].class == p0.class {
			j += 1
		}
		g1 := pairs[j - 1].glyph
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		if g1 == p0.glyph {
			fmt.sbprintf(&b, "%d=%d", p0.glyph, p0.class)
		} else {
			fmt.sbprintf(&b, "%d-%d=%d", p0.glyph, g1, p0.class)
		}
		i = j
	}
	return strings.to_string(b)
}

// ---- Coverage and ClassDef ----

dump_coverage :: proc(d: ^Golden_Dump, label: string, cov: Coverage_Table, err: Read_Error) {
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	cov := cov
	range := coverage_table_min_byte_range(&cov)
	golden_line(
		d,
		"%s format %d population %d cost %d min %d..%d min_bytes %d",
		label,
		coverage_table_coverage_format(&cov),
		coverage_table_population(&cov),
		coverage_table_cost(&cov),
		range.start,
		range.end,
		len(coverage_table_min_table_bytes(&cov)),
	)
	pairs := make([dynamic]Index_Pair)
	defer delete(pairs)
	truncated := false
	max_glyph: u32 = 0
	it := coverage_table_iter(&cov)
	for g in coverage_table_iter_next(&it) {
		if len(pairs) == MAX_ITEMS {
			truncated = true
			break
		}
		g32 := u32(g)
		max_glyph = max(max_glyph, g32)
		index, ok := coverage_table_get(&cov, g)
		append(&pairs, Index_Pair{g32, index, ok})
	}
	golden_line(d, "%s iter %d [%s]%s", label, len(pairs), index_runs(pairs[:]), " truncated" if truncated else "")
	end := min(int(max_glyph) + 2, MAX_ITEMS)
	clear(&pairs)
	for g in 0 ..< u32(end) {
		index, ok := coverage_table_get(&cov, font_types.Glyph_Id(g))
		append(&pairs, Index_Pair{g, index, ok})
	}
	golden_line(d, "%s get 0..%d [%s]", label, end, index_runs(pairs[:]))
	probes := strings.builder_make(context.temp_allocator)
	for g, i in EDGE_PROBES {
		if i > 0 {
			strings.write_byte(&probes, ' ')
		}
		index, ok := coverage_table_get(&cov, font_types.Glyph_Id(g))
		fmt.sbprintf(&probes, "%d:%s", g, opt(index, ok))
	}
	golden_line(d, "%s probes %s", label, strings.to_string(probes))
}

dump_class_def :: proc(d: ^Golden_Dump, label: string, cd: Class_Def, err: Read_Error) {
	if err != nil {
		golden_line(d, "%s error %s", label, error_text(err))
		return
	}
	cd := cd
	range := class_def_min_byte_range(&cd)
	golden_line(
		d,
		"%s format %d population %d cost %d min %d..%d min_bytes %d",
		label,
		class_def_class_format(&cd),
		class_def_population(&cd),
		class_def_cost(&cd),
		range.start,
		range.end,
		len(class_def_min_table_bytes(&cd)),
	)
	pairs := make([dynamic]Class_Pair)
	defer delete(pairs)
	truncated := false
	max_glyph: u32 = 0
	it := class_def_iter(&cd)
	for g, c in class_def_iter_next(&it) {
		if len(pairs) == MAX_ITEMS {
			truncated = true
			break
		}
		g32 := u32(g)
		max_glyph = max(max_glyph, g32)
		append(&pairs, Class_Pair{g32, c})
	}
	golden_line(d, "%s iter %d [%s]%s", label, len(pairs), class_runs(pairs[:]), " truncated" if truncated else "")
	end := min(int(max_glyph) + 2, MAX_ITEMS)
	clear(&pairs)
	for g in 0 ..< u32(end) {
		append(&pairs, Class_Pair{g, class_def_get(&cd, font_types.Glyph_Id(g))})
	}
	golden_line(d, "%s get 0..%d [%s]", label, end, class_runs(pairs[:]))
	probes := strings.builder_make(context.temp_allocator)
	for g, i in EDGE_PROBES {
		if i > 0 {
			strings.write_byte(&probes, ' ')
		}
		fmt.sbprintf(&probes, "%d:%d", g, class_def_get(&cd, font_types.Glyph_Id(g)))
	}
	golden_line(d, "%s probes %s", label, strings.to_string(probes))
}

// The table at the 16-bit offset at `pos` of `data`.
table_at :: proc(data: Font_Data, pos: int, $T: typeid) -> (value: T, err: Read_Error) {
	off := font_data_read_at(data, u16, pos) or_return
	return offset_resolve(font_types.Offset16(off), T, data)
}

// ---- the font dump ----

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	golden_line(d, "file %d", len(data))
	it := font_ref_fonts(data)
	i := 0
	for {
		font, err := font_ref_fonts_next(&it) or_break
		defer i += 1
		if err != nil {
			golden_line(d, "font %d error %s", i, error_text(err))
			continue
		}
		golden_line(d, "font %d", i)
		dump_gdef(d, &font)
		dump_layout(d, &font, "GSUB", 7, false)
		dump_layout(d, &font, "GPOS", 9, true)
	}
}

dump_gdef :: proc(d: ^Golden_Dump, font: ^Font_Ref) {
	data, found := font_ref_table_data(font, tag("GDEF"))
	if !found {
		golden_line(d, "GDEF missing")
		return
	}
	version, version_err := font_data_read_at(data, u32, 0)
	golden_line(d, "GDEF len %d version %s", len(data.bytes), hex32_or_error(version, version_err))
	cd, cd_err := table_at(data, 4, Class_Def)
	dump_class_def(d, "glyph_class_def", cd, cd_err)
	cd, cd_err = table_at(data, 10, Class_Def)
	dump_class_def(d, "mark_attach_class_def", cd, cd_err)
	if !(version_err == nil && version >= 0x0001_0002) {
		return
	}
	// MarkGlyphSets: format, count, then 32-bit offsets to coverages.
	sets, sets_err := table_at(data, 12, Font_Data)
	if sets_err != nil {
		golden_line(d, "mark_glyph_sets error %s", error_text(sets_err))
		return
	}
	count, count_err := font_data_read_at(sets, u16, 2)
	if count_err != nil {
		golden_line(d, "mark_glyph_sets error %s", error_text(count_err))
		return
	}
	golden_line(d, "mark_glyph_sets count %d", count)
	for i in 0 ..< int(count) {
		cov: Coverage_Table
		cov_err: Read_Error
		off: u32
		off, cov_err = font_data_read_at(sets, u32, 4 + i * 4)
		if cov_err == nil {
			cov, cov_err = offset_resolve(font_types.Offset32(off), Coverage_Table, sets)
		}
		dump_coverage(d, fmt.tprintf("mark_glyph_set %d", i), cov, cov_err)
	}
}

dump_layout :: proc(d: ^Golden_Dump, font: ^Font_Ref, table: string, ext_type: u16, is_gpos: bool) {
	data, found := font_ref_table_data(font, tag(table))
	if !found {
		golden_line(d, "%s missing", table)
		return
	}
	version, version_err := font_data_read_at(data, u32, 0)
	golden_line(d, "%s len %d version %s", table, len(data.bytes), hex32_or_error(version, version_err))
	feature_list, feature_list_err := table_at(data, 6, Feature_List)
	script_list, script_list_err := table_at(data, 4, Script_List)
	if script_list_err == nil {
		dump_script_list(d, &script_list, &feature_list if feature_list_err == nil else nil)
	} else {
		golden_line(d, "script_list error %s", error_text(script_list_err))
	}
	if feature_list_err == nil {
		dump_feature_list(d, &feature_list)
	} else {
		golden_line(d, "feature_list error %s", error_text(feature_list_err))
	}
	lookup_list, lookup_list_err := table_at(data, 8, Lookup_List)
	if lookup_list_err == nil {
		dump_lookup_list(d, &lookup_list, ext_type, is_gpos)
	} else {
		golden_line(d, "lookup_list error %s", error_text(lookup_list_err))
	}
}

selected_text :: proc(s: Selected_Script, ok: bool) -> string {
	if !ok {
		return "None"
	}
	return fmt.tprintf("%s %d %v", tag_text(s.tag), s.index, s.is_fallback)
}

dump_script_list :: proc(d: ^Golden_Dump, sl: ^Script_List, fl: ^Feature_List) {
	range := script_list_min_byte_range(sl)
	records := script_list_script_records(sl)
	golden_line(
		d,
		"scripts count %d records %d min %d..%d",
		script_list_script_count(sl),
		len(records),
		range.start,
		range.end,
	)
	for rec, i in records {
		rec_tag := script_record_script_tag(rec)
		index, found := script_list_index_for_tag(sl, rec_tag)
		golden_line(
			d,
			"script %d %s offset %d index_for_tag %s",
			i,
			tag_text(rec_tag),
			u32(script_record_script_offset(rec)),
			opt(index, found),
		)
		te, err := script_list_get(sl, u16(i))
		if err == nil {
			golden_line(d, " get %s", tag_text(te.tag))
			dump_script(d, &te.element, fl)
		} else {
			golden_line(d, " get error %s", error_text(err))
		}
	}
	past, past_err := script_list_get(sl, u16(len(records)))
	golden_line(
		d,
		"script get %d %s",
		len(records),
		tag_text(past.tag) if past_err == nil else fmt.tprintf("error %s", error_text(past_err)),
	)
	zzzz, zzzz_found := script_list_index_for_tag(sl, tag("zzzz"))
	golden_line(d, "script index_for_tag zzzz %s", opt(zzzz, zzzz_found))
	for unicode in SELECT_SCRIPTS {
		tags := script_tags_from_unicode(tag(unicode))
		selected, ok := script_list_select(sl, script_tags_as_slice(&tags))
		debug := strings.builder_make(context.temp_allocator)
		script_tags_debug_format(&debug, tags)
		golden_line(d, "select %s %s -> %s", unicode, strings.to_string(debug), selected_text(selected, ok))
	}
	selected, ok := script_list_select(sl, nil)
	golden_line(d, "select [] -> %s", selected_text(selected, ok))
}

dump_script :: proc(d: ^Golden_Dump, script: ^Script, fl: ^Feature_List) {
	records := script_lang_sys_records(script)
	golden_line(
		d,
		" default_lang_sys_offset %d lang_sys_count %d records %d",
		u32(script_default_lang_sys_offset(script).offset),
		script_lang_sys_count(script),
		len(records),
	)
	ls, ls_err, ok := script_default_lang_sys(script)
	if !ok {
		golden_line(d, " default None")
	} else if ls_err != nil {
		golden_line(d, " default error %s", error_text(ls_err))
	} else {
		dump_lang_sys(d, " default", &ls, fl)
	}
	for rec, j in records {
		rec_tag := lang_sys_record_lang_sys_tag(rec)
		index, found := script_lang_sys_index_for_tag(script, rec_tag)
		golden_line(
			d,
			" lang_sys %d %s offset %d index_for_tag %s",
			j,
			tag_text(rec_tag),
			u32(lang_sys_record_lang_sys_offset(rec)),
			opt(index, found),
		)
		te, err := script_lang_sys(script, u16(j))
		if err == nil {
			dump_lang_sys(d, fmt.tprintf("  %s", tag_text(te.tag)), &te.element, fl)
		} else {
			golden_line(d, "  error %s", error_text(err))
		}
	}
	past, past_err := script_lang_sys(script, u16(len(records)))
	golden_line(
		d,
		" lang_sys get %d %s",
		len(records),
		tag_text(past.tag) if past_err == nil else fmt.tprintf("error %s", error_text(past_err)),
	)
}

dump_lang_sys :: proc(d: ^Golden_Dump, label: string, ls: ^Lang_Sys, fl: ^Feature_List) {
	indices := strings.builder_make(context.temp_allocator)
	for ix, i in lang_sys_feature_indices(ls) {
		if i > 0 {
			strings.write_byte(&indices, ' ')
		}
		fmt.sbprintf(&indices, "%d", font_types.big_endian_get(ix))
	}
	golden_line(
		d,
		"%s required %d count %d indices [%s]",
		label,
		lang_sys_required_feature_index(ls),
		lang_sys_feature_index_count(ls),
		strings.to_string(indices),
	)
	if fl == nil {
		return
	}
	tags := make([dynamic]font_types.Tag, context.temp_allocator)
	for rec in feature_list_feature_records(fl) {
		feature_tag := feature_record_feature_tag(rec)
		seen := false
		for t in tags {
			if t == feature_tag {
				seen = true
				break
			}
		}
		if !seen {
			append(&tags, feature_tag)
		}
	}
	append(&tags, tag("zzzz"))
	found := strings.builder_make(context.temp_allocator)
	for t, i in tags {
		if i > 0 {
			strings.write_byte(&found, ' ')
		}
		index, ok := lang_sys_feature_index_for_tag(ls, fl, t)
		fmt.sbprintf(&found, "%s:%s", tag_text(t), opt(index, ok))
	}
	golden_line(d, "%s feature_index_for_tag %s", label, strings.to_string(found))
}

dump_feature_list :: proc(d: ^Golden_Dump, fl: ^Feature_List) {
	range := feature_list_min_byte_range(fl)
	records := feature_list_feature_records(fl)
	golden_line(
		d,
		"features count %d records %d min %d..%d",
		feature_list_feature_count(fl),
		len(records),
		range.start,
		range.end,
	)
	for rec, i in records {
		golden_line(
			d,
			"feature %d %s offset %d",
			i,
			tag_text(feature_record_feature_tag(rec)),
			u32(feature_record_feature_offset(rec)),
		)
		f, err := feature_record_feature(rec, feature_list_offset_data(fl))
		if err == nil {
			indices := strings.builder_make(context.temp_allocator)
			for ix, k in layout_feature_lookup_list_indices(&f) {
				if k > 0 {
					strings.write_byte(&indices, ' ')
				}
				fmt.sbprintf(&indices, "%d", font_types.big_endian_get(ix))
			}
			golden_line(
				d,
				" params_offset %d lookup_index_count %d indices [%s]",
				u32(layout_feature_feature_params_offset(&f).offset),
				layout_feature_lookup_index_count(&f),
				strings.to_string(indices),
			)
		} else {
			golden_line(d, " error %s", error_text(err))
		}
		te, te_err := feature_list_get(fl, u16(i))
		if te_err == nil {
			golden_line(d, " get %s %d", tag_text(te.tag), len(layout_feature_lookup_list_indices(&te.element)))
		} else {
			golden_line(d, " get error %s", error_text(te_err))
		}
	}
	past, past_err := feature_list_get(fl, u16(len(records)))
	golden_line(
		d,
		"feature get %d %s",
		len(records),
		tag_text(past.tag) if past_err == nil else fmt.tprintf("error %s", error_text(past_err)),
	)
}

flag_text :: proc(flag: Lookup_Flag) -> string {
	return fmt.tprintf(
		"0x%04x rtl %v ib %v il %v im %v mfs %v mac %s",
		u16(flag),
		lookup_flag_contains(flag, LOOKUP_FLAG_RIGHT_TO_LEFT),
		lookup_flag_contains(flag, LOOKUP_FLAG_IGNORE_BASE_GLYPHS),
		lookup_flag_contains(flag, LOOKUP_FLAG_IGNORE_LIGATURES),
		lookup_flag_contains(flag, LOOKUP_FLAG_IGNORE_MARKS),
		lookup_flag_contains(flag, LOOKUP_FLAG_USE_MARK_FILTERING_SET),
		opt(lookup_flag_mark_attachment_class(flag)),
	)
}

dump_lookup :: proc(d: ^Golden_Dump, label: string, lk: ^Layout_Lookup) {
	range := layout_lookup_min_byte_range(lk)
	golden_line(
		d,
		"%s type %d flag %s filtering %s subtables %d offsets %d min %d..%d",
		label,
		layout_lookup_lookup_type(lk),
		flag_text(layout_lookup_lookup_flag(lk)),
		opt(layout_lookup_mark_filtering_set(lk)),
		layout_lookup_sub_table_count(lk),
		len(layout_lookup_subtable_offsets(lk)),
		range.start,
		range.end,
	)
}

dump_lookup_list :: proc(d: ^Golden_Dump, ll: ^Lookup_List, ext_type: u16, is_gpos: bool) {
	golden_line(d, "lookups count %d offsets %d", lookup_list_lookup_count(ll), len(lookup_list_lookup_offsets(ll)))
	lookups := lookup_list_lookups(ll, Layout_Lookup)
	it := array_of_offsets_iter(&lookups)
	i := 0
	for {
		lk, err := array_of_offsets_iter_next(&it) or_break
		defer i += 1
		if err != nil {
			golden_line(d, "lookup %d error %s", i, error_text(err))
			continue
		}
		dump_lookup(d, fmt.tprintf("lookup %d", i), &lk)
		subtables := layout_lookup_subtables(&lk, Font_Data)
		sub_it := array_of_offsets_iter(&subtables)
		k := 0
		for st, st_err in array_of_offsets_iter_next(&sub_it) {
			defer k += 1
			offset := font_types.big_endian_get(layout_lookup_subtable_offsets(&lk)[k])
			by_offset, by_offset_err := layout_lookup_get_subtable(&lk, Font_Data, offset)
			if st_err == nil {
				golden_line(
					d,
					" subtable %d offset %d len %d get_subtable %s",
					k,
					u32(offset),
					len(st.bytes),
					fmt.tprintf("%d", len(by_offset.bytes)) if by_offset_err == nil else fmt.tprintf("error %s", error_text(by_offset_err)),
				)
				dump_subtable(d, layout_lookup_lookup_type(&lk), st, ext_type, is_gpos)
			} else {
				golden_line(d, " subtable %d error %s", k, error_text(st_err))
			}
		}
	}
}

dump_subtable :: proc(d: ^Golden_Dump, lookup_type: u16, data: Font_Data, ext_type: u16, is_gpos: bool) {
	kind := lookup_type
	data := data
	if lookup_type == ext_type {
		format, format_err := font_data_read_at(data, u16, 0)
		ext_kind, kind_err := font_data_read_at(data, u16, 2)
		off, off_err := font_data_read_at(data, u32, 4)
		ext_err := format_err
		if ext_err == nil {
			ext_err = kind_err
		}
		if ext_err == nil {
			ext_err = off_err
		}
		if ext_err != nil {
			golden_line(d, "  extension error %s", error_text(ext_err))
			return
		}
		golden_line(d, "  extension format %d type %d offset %d", format, ext_kind, off)
		target, target_err := offset_resolve(font_types.Offset32(off), Font_Data, data)
		if target_err != nil {
			golden_line(d, "  extension error %s", error_text(target_err))
			return
		}
		kind = ext_kind
		data = target
	}
	format, format_err := font_data_read_at(data, u16, 0)
	if format_err != nil {
		golden_line(d, "  format error %s", error_text(format_err))
		return
	}
	golden_line(d, "  format %d", format)
	cov, cov_err := table_at(data, 2, Coverage_Table)
	dump_coverage(d, "  coverage", cov, cov_err)
	context_kind, chain_kind: u16 = 5, 6
	if is_gpos {
		context_kind, chain_kind = 7, 8
	}
	if is_gpos && 4 <= kind && kind <= 6 {
		cov, cov_err = table_at(data, 4, Coverage_Table)
		dump_coverage(d, "  coverage2", cov, cov_err)
	}
	if format == 2 {
		if is_gpos && kind == 2 {
			cd, cd_err := table_at(data, 8, Class_Def)
			dump_class_def(d, "  class_def1", cd, cd_err)
			cd, cd_err = table_at(data, 10, Class_Def)
			dump_class_def(d, "  class_def2", cd, cd_err)
		} else if kind == context_kind {
			cd, cd_err := table_at(data, 4, Class_Def)
			dump_class_def(d, "  class_def", cd, cd_err)
		} else if kind == chain_kind {
			cd, cd_err := table_at(data, 4, Class_Def)
			dump_class_def(d, "  backtrack_class_def", cd, cd_err)
			cd, cd_err = table_at(data, 6, Class_Def)
			dump_class_def(d, "  input_class_def", cd, cd_err)
			cd, cd_err = table_at(data, 8, Class_Def)
			dump_class_def(d, "  lookahead_class_def", cd, cd_err)
		}
	}
}

@(test)
port__tables__layout__layout_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("layout-01/%s.layout.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
}

// ---- synthesized tables ----

hex_text :: proc(bytes_: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for byte_ in bytes_ {
		fmt.sbprintf(&b, "%02x", byte_)
	}
	return strings.to_string(b)
}

res_len :: proc(data: Font_Data, err: Read_Error) -> string {
	if err != nil {
		return fmt.tprintf("error %s", error_text(err))
	}
	return fmt.tprintf("%d", len(data.bytes))
}

dump_selected :: proc(d: ^Golden_Dump, list: ^Selected_Lookup_List) {
	lookups := selected_lookup_list_lookups(list, Font_Data)
	width: int
	switch _ in lookups {
	case Array_Of_Offsets(Font_Data, font_types.Offset16, struct {}):
		width = 16
	case Array_Of_Offsets(Font_Data, font_types.Offset24, struct {}):
		width = 24
	case Array_Of_Offsets(Font_Data, font_types.Offset32, struct {}):
		width = 32
	}
	golden_line(
		d,
		" selected count %d width %d len %d empty %v data %d",
		selected_lookup_list_lookup_count(list),
		width,
		layout_offset_array_len(&lookups),
		layout_offset_array_is_empty(&lookups),
		len(selected_lookup_list_offset_data(list).bytes),
	)
	items := strings.builder_make(context.temp_allocator)
	it := layout_offset_array_iter(&lookups)
	first := true
	for s, err in layout_offset_array_iter_next(&it) {
		if !first {
			strings.write_string(&items, ", ")
		}
		first = false
		strings.write_string(&items, res_len(s, err))
	}
	golden_line(d, " iter [%s]", strings.to_string(items))
	nullable := strings.builder_make(context.temp_allocator)
	nit := layout_offset_array_iter_as_nullable(&lookups)
	first = true
	for {
		s, err, ok := layout_offset_array_iter_as_nullable_next(&nit) or_break
		if !first {
			strings.write_string(&nullable, ", ")
		}
		first = false
		strings.write_string(&nullable, res_len(s, err) if ok else "None")
	}
	golden_line(d, " iter_as_nullable [%s]", strings.to_string(nullable))
	for i in 0 ..= layout_offset_array_len(&lookups) {
		s, err := layout_offset_array_get(&lookups, i)
		golden_line(d, " get %d %s", i, res_len(s, err))
	}
}

Synth_Case :: struct {
	kind:  string,
	name:  string,
	bytes: []u8,
}

// The order the oracle writes its case kinds in.
SYNTH_KINDS :: [?]string {
	"coverage",
	"classdef",
	"lookup",
	"lookup_list",
	"lookup_list2",
	"script_list",
	"script",
	"feature_list",
}

// How many cases of each kind the oracle writes.
synth_case_count :: proc(kind: string) -> int {
	switch kind {
	case "coverage":
		return 28
	case "classdef":
		return 20
	case "lookup":
		return 6
	case "lookup_list", "lookup_list2", "feature_list":
		return 3
	case "script_list":
		return 5
	case "script":
		return 4
	}
	return 0
}

synth_case :: proc(d: ^Golden_Dump, c_: Synth_Case) {
	golden_line(d, "case %s %s %s", c_.kind, c_.name, hex_text(c_.bytes))
	data := Font_Data{c_.bytes}
	switch c_.kind {
	case "coverage":
		cov, err := font_read_read(Coverage_Table, data)
		dump_coverage(d, " coverage", cov, err)
	case "classdef":
		cd, err := font_read_read(Class_Def, data)
		dump_class_def(d, " class_def", cd, err)
	case "lookup":
		lk, err := font_read_read(Layout_Lookup, data)
		if err != nil {
			golden_line(d, " lookup error %s", error_text(err))
			return
		}
		dump_lookup(d, " lookup", &lk)
		subtables := layout_lookup_subtables(&lk, Font_Data)
		it := array_of_offsets_iter(&subtables)
		k := 0
		for st, st_err in array_of_offsets_iter_next(&it) {
			golden_line(d, " subtable %d %s", k, res_len(st, st_err))
			k += 1
		}
		n := array_of_offsets_len(&subtables)
		past, past_err := array_of_offsets_get(&subtables, n)
		golden_line(d, " subtables get %d %s", n, res_len(past, past_err))
	case "lookup_list":
		ll, err := font_read_read(Lookup_List, data)
		if err != nil {
			golden_line(d, " lookup_list error %s", error_text(err))
			return
		}
		range := lookup_list_min_byte_range(&ll)
		golden_line(
			d,
			" lookup_list count %d min %d..%d min_bytes %d",
			lookup_list_lookup_count(&ll),
			range.start,
			range.end,
			len(lookup_list_min_table_bytes(&ll)),
		)
		selected: Selected_Lookup_List = ll
		dump_selected(d, &selected)
	case "lookup_list2":
		ll, err := font_read_read(Lookup_List2, data)
		if err != nil {
			golden_line(d, " lookup_list2 error %s", error_text(err))
			return
		}
		range := lookup_list2_min_byte_range(&ll)
		golden_line(
			d,
			" lookup_list2 count %d min %d..%d min_bytes %d",
			lookup_list2_lookup_count(&ll),
			range.start,
			range.end,
			len(lookup_list2_min_table_bytes(&ll)),
		)
		selected: Selected_Lookup_List = ll
		dump_selected(d, &selected)
	case "script_list":
		sl, err := font_read_read(Script_List, data)
		if err != nil {
			golden_line(d, " script_list error %s", error_text(err))
			return
		}
		dump_script_list(d, &sl, nil)
	case "script":
		s, err := font_read_read(Script, data)
		if err != nil {
			golden_line(d, " script error %s", error_text(err))
			return
		}
		dump_script(d, &s, nil)
	case "feature_list":
		fl, err := font_read_read(Feature_List, data)
		if err != nil {
			golden_line(d, " feature_list error %s", error_text(err))
			return
		}
		dump_feature_list(d, &fl)
	}
}

@(test)
port__tables__layout__synthesized_tables_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The cases' bytes are the hex of the golden's case lines.
	path := testkit.package_file("testdata/layout-01/synth.txt")
	golden, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %s", path, os.error_string(read_err)) {
		return
	}
	defer delete(golden)
	cases := make([dynamic]Synth_Case)
	defer {
		for c in cases {
			delete(c.bytes)
		}
		delete(cases)
	}
	rest := string(golden)
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, "case ") {
			continue
		}
		fields := strings.split(line, " ", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 4, "bad case line: %s", line) {
			return
		}
		bytes, hex_err := hex.decode(transmute([]u8)fields[3])
		if !testing.expectf(t, hex_err == nil, "bad case hex: %s", line) {
			return
		}
		append(&cases, Synth_Case{kind = fields[1], name = fields[2], bytes = bytes})
	}

	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	for kind in SYNTH_KINDS {
		n := 0
		for c in cases {
			if c.kind == kind {
				synth_case(&d, c)
				n += 1
			}
		}
		testing.expectf(t, n == synth_case_count(kind), "%s: %d cases", kind, n)
		switch kind {
		case "coverage":
			dump_coverage(&d, "default coverage", coverage_table_default(), nil)
		case "classdef":
			dump_class_def(&d, "default class_def", class_def_default(), nil)
		case "lookup":
			lk := layout_lookup_default()
			dump_lookup(&d, "default lookup", &lk)
		}
	}
	for raw in FLAG_CASES {
		flag := lookup_flag_from_bits_truncate(raw)
		set := flag
		sets := strings.builder_make(context.temp_allocator)
		for v, i in ([?]u16{0, 1, 0xFF, 0x1FF}) {
			lookup_flag_set_mark_attachment_class(&set, v)
			if i > 0 {
				strings.write_byte(&sets, ' ')
			}
			fmt.sbprintf(&sets, "0x%04x", u16(set))
		}
		or := flag | LOOKUP_FLAG_IGNORE_MARKS
		or_assign := flag
		or_assign |= LOOKUP_FLAG_RIGHT_TO_LEFT
		sub := lookup_flag_sub(flag, lookup_flag_from_bits_truncate(0x0F0F))
		default_flag: Lookup_Flag
		golden_line(
			&d,
			"flag 0x%04x -> %s set [%s] or 0x%04x or_assign 0x%04x sub 0x%04x default %v",
			raw,
			flag_text(flag),
			strings.to_string(sets),
			u16(or),
			u16(or_assign),
			u16(sub),
			default_flag == Lookup_Flag(0),
		)
	}
	for unicode in UNICODE_SCRIPTS {
		tags := script_tags_from_unicode(tag(unicode))
		debug := strings.builder_make(context.temp_allocator)
		script_tags_debug_format(&debug, tags)
		golden_line(
			&d,
			"script_tags %s %s len %d",
			unicode,
			strings.to_string(debug),
			len(script_tags_as_slice(&tags)),
		)
	}
	debug := strings.builder_make(context.temp_allocator)
	script_tags_debug_format(&debug, SCRIPT_TAGS_DEFAULT)
	golden_line(
		&d,
		"script_tags default %s eq %v",
		strings.to_string(debug),
		SCRIPT_TAGS_DEFAULT == script_tags_from_unicode(tag("Latn")),
	)
	golden_expect(t, "layout-01/synth.txt", strings.to_string(d.text))
}
