#+test
#+private file
package mln_third_party_read_fonts

// The fonts come from the font-test-data crate: `example` is its
// `cff2::example`, and `NOTO_SERIF_DISPLAY_TRIMMED` is
// testdata/cff-01/noto-serif-display-trimmed.ttf. The `be_*` procs write
// big-endian values. The golden tests compare with testdata/cff-01
// (testdata/cff-01/README.md).

import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

Fixed :: font_types.Fixed

// font-test-data's `cff2::example`: the CFF2 example table of the CFF2
// specification.
// odinfmt: disable
@(rodata)
example := [?]u8 {
	0x02, 0x00, 0x05, 0x00, 0x07, 0xCF, 0x0C, 0x24, 0xC3, 0x11, 0x9B, 0x18, 0x00, 0x00, 0x00,
	0x00, 0x00, 0x26, 0x00, 0x01, 0x00, 0x00, 0x00, 0x0C, 0x00, 0x01, 0x00, 0x00, 0x00, 0x1C,
	0x00, 0x01, 0x00, 0x02, 0xC0, 0x00, 0xE0, 0x00, 0x00, 0x00, 0xC0, 0x00, 0xC0, 0x00, 0xE0,
	0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x02,
	0x01, 0x01, 0x03, 0x05, 0x20, 0x0A, 0x20, 0x0A, 0x00, 0x00, 0x00, 0x01, 0x01, 0x01, 0x05,
	0xF7, 0x06, 0xDA, 0x12, 0x77, 0x9F, 0xF8, 0x6C, 0x9D, 0xAE, 0x9A, 0xF4, 0x9A, 0x95, 0x9F,
	0xB3, 0x9F, 0x8B, 0x8B, 0x8B, 0x8B, 0x85, 0x9A, 0x8B, 0x8B, 0x97, 0x73, 0x8B, 0x8B, 0x8C,
	0x80, 0x8B, 0x8B, 0x8B, 0x8D, 0x8B, 0x8B, 0x8C, 0x8A, 0x8B, 0x8B, 0x97, 0x17, 0x06, 0xFB,
	0x8E, 0x95, 0x86, 0x9D, 0x8B, 0x8B, 0x8D, 0x17, 0x07, 0x77, 0x9F, 0xF8, 0x6D, 0x9D, 0xAD,
	0x9A, 0xF3, 0x9A, 0x95, 0x9F, 0xB3, 0x9F, 0x08, 0xFB, 0x8D, 0x95, 0x09, 0x1E, 0xA0, 0x37,
	0x5F, 0x0C, 0x09, 0x8B, 0x0C, 0x0B, 0xC2, 0x6E, 0x9E, 0x8C, 0x17, 0x0A, 0xDB, 0x57, 0xF7,
	0x02, 0x8C, 0x17, 0x0B, 0xB3, 0x9A, 0x77, 0x9F, 0x82, 0x8A, 0x8D, 0x17, 0x0C, 0x0C, 0xDB,
	0x95, 0x57, 0xF7, 0x02, 0x85, 0x8B, 0x8D, 0x17, 0x0C, 0x0D, 0xF7, 0x06, 0x13, 0x00, 0x00,
	0x00, 0x01, 0x01, 0x01, 0x1B, 0xBD, 0xBD, 0xEF, 0x8C, 0x10, 0x8B, 0x15, 0xF8, 0x88, 0x27,
	0xFB, 0x5C, 0x8C, 0x10, 0x06, 0xF8, 0x88, 0x07, 0xFC, 0x88, 0xEF, 0xF7, 0x5C, 0x8C, 0x10,
	0x06,
}
// odinfmt: enable

NOTO_SERIF_DISPLAY_TRIMMED :: "testdata/cff-01/noto-serif-display-trimmed.ttf"

// `font_test_data::NOTO_SERIF_DISPLAY_TRIMMED`. Free the bytes with
// `delete`.
read_noto :: proc(t: ^testing.T, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(NOTO_SERIF_DISPLAY_TRIMMED)
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// `BeBuffer`: big-endian values appended to a byte buffer.
be_u8 :: proc(b: ^[dynamic]u8, v: u8) {
	append(b, v)
}

be_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

be_u24 :: proc(b: ^[dynamic]u8, v: font_types.Uint24) {
	raw := v.be
	append(b, raw[0], raw[1], raw[2])
}

be_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

be_i32 :: proc(b: ^[dynamic]u8, v: i32) {
	be_u32(b, u32(v))
}

// The variation store of `example`.
example_ivs :: proc(t: ^testing.T, loc := #caller_location) -> (store: Item_Variation_Store, ok: bool) {
	err: Read_Error
	store, err = font_read_read(Item_Variation_Store, Font_Data{example[18:]})
	if !testing.expectf(t, err == nil, "reading the example store: %v", err, loc = loc) {
		return
	}
	return store, true
}

// ---- INDEXes ----

Index_Params :: union #no_nil {
	Index_Params_Format1,
	Index_Params_Format2,
}

Index_Params_Format1 :: struct {
	off_size: u8,
	count:    int,
}

Index_Params_Format2 :: struct {
	off_size: u8,
	count:    int,
}

@(test)
port__ps__cff__index__tests__index_format1_offsize1_count4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_index(t, Index_Params_Format1{off_size = 1, count = 4})
}

@(test)
port__ps__cff__index__tests__index_format1_offsize2_count64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_index(t, Index_Params_Format1{off_size = 2, count = 64})
}

@(test)
port__ps__cff__index__tests__index_format1_offsize3_count128 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_index(t, Index_Params_Format1{off_size = 3, count = 128})
}

@(test)
port__ps__cff__index__tests__index_format1_offsize4_count256 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_index(t, Index_Params_Format1{off_size = 4, count = 256})
}

@(test)
port__ps__cff__index__tests__index_format2_offsize1_count4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_index(t, Index_Params_Format2{off_size = 4, count = 256})
}

@(test)
port__ps__cff__index__tests__index_format2_offsize2_count64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_index(t, Index_Params_Format2{off_size = 2, count = 64})
}

@(test)
port__ps__cff__index__tests__index_format2_offsize3_count128 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_index(t, Index_Params_Format2{off_size = 3, count = 128})
}

@(test)
port__ps__cff__index__tests__index_format2_offsize4_count256 :: proc(t: ^testing.T) {
	testkit.begin(t)
	test_index(t, Index_Params_Format2{off_size = 4, count = 256})
}

test_index :: proc(t: ^testing.T, params: Index_Params, loc := #caller_location) {
	fmt_: u8
	off_size: u8
	count: int
	switch p in params {
	case Index_Params_Format1:
		fmt_, off_size, count = 1, p.off_size, p.count
	case Index_Params_Format2:
		fmt_, off_size, count = 2, p.off_size, p.count
	}
	buf := make_index(t, fmt_, off_size, count)
	defer delete(buf, context.allocator)
	index, err := cff_index_make(buf, fmt_ == 2)
	if !testing.expect_value(t, err, Error.None, loc = loc) {
		return
	}
	built_off_size: u8
	switch &ix in index {
	case Cff_Index_Empty:
		built_off_size = 0
	case V1_Index:
		built_off_size = v1_index_off_size(&ix)
	case V2_Index:
		built_off_size = v2_index_off_size(&ix)
	}
	testing.expect_value(t, built_off_size, off_size, loc = loc)
	testing.expect_value(t, cff_index_count(&index), u32(count), loc = loc)
	for i in 0 ..< count {
		object, ok := cff_index_get(&index, i)
		if !testing.expectf(t, ok, "object %d", i, loc = loc) {
			return
		}
		expected_len := (i + 1) * 10
		expected_bytes := make([]u8, expected_len, context.temp_allocator)
		slice.fill(expected_bytes, u8(i))
		testing.expectf(t, slice.equal(object, expected_bytes), "object %d: %v", i, object, loc = loc)
	}
}

make_index :: proc(t: ^testing.T, fmt_: u8, off_size: u8, count: int) -> []u8 {
	// We'll add `count` objects to the INDEX, each containing
	// `(i + 1) * 10` bytes of the value `i`.
	buf: [dynamic]u8
	switch fmt_ {
	case 1:
		be_u16(&buf, u16(count))
	case 2:
		be_u32(&buf, u32(count))
	case:
		testing.fail_now(t, "INDEX fmt should be 1 or 2")
	}
	if count == 0 {
		return buf[:]
	}
	be_u8(&buf, off_size)
	// Offsets start at 1.
	offset := 1
	for i in 0 ..< count + 1 {
		switch off_size {
		case 1:
			be_u8(&buf, u8(offset))
		case 2:
			be_u16(&buf, u16(offset))
		case 3:
			v, ok := font_types.uint24_make_checked(u32(offset))
			if !ok {
				testing.fail_now(t, "offset out of range for Uint24")
			}
			be_u24(&buf, v)
		case 4:
			be_u32(&buf, u32(offset))
		case:
			testing.fail_now(t, "off_size should be 1-4")
		}
		offset += (i + 1) * 10
	}
	// Now the data
	for i in 0 ..< count {
		for _ in 0 ..< (i + 1) * 10 {
			append(&buf, u8(i))
		}
	}
	return buf[:]
}

// ---- DICTs ----

// Collects every token of `data`, failing the test on an error.
collect_tokens :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> []Token {
	out := make([dynamic]Token, context.temp_allocator)
	it := tokens(data)
	for token, err in tokens_iter_next(&it) {
		if !testing.expect_value(t, err, Error.None, loc = loc) {
			break
		}
		append(&out, token)
	}
	return out[:]
}

// Collects every entry of `it`, failing the test on an error.
collect_entries :: proc(t: ^testing.T, it: ^Entries_Iter, loc := #caller_location) -> []Entry {
	out := make([dynamic]Entry, context.temp_allocator)
	for entry, err in entries_iter_next(it) {
		if !testing.expect_value(t, err, Error.None, loc = loc) {
			break
		}
		append(&out, entry)
	}
	return out[:]
}

// The entries of `it` that read without an error.
ok_entries :: proc(it: ^Entries_Iter) -> []Entry {
	out := make([dynamic]Entry, context.temp_allocator)
	for entry, err in entries_iter_next(it) {
		if err == .None {
			append(&out, entry)
		}
	}
	return out[:]
}

expect_tokens :: proc(t: ^testing.T, actual: []Token, expected: []Token, loc := #caller_location) {
	if !testing.expect_value(t, len(actual), len(expected), loc = loc) {
		return
	}
	for token, i in actual {
		testing.expectf(t, token == expected[i], "token %d: %v, expected %v", i, token, expected[i], loc = loc)
	}
}

expect_entries :: proc(t: ^testing.T, actual: []Entry, expected: []Entry, loc := #caller_location) {
	if !testing.expect_value(t, len(actual), len(expected), loc = loc) {
		return
	}
	for entry, i in actual {
		testing.expectf(t, entry == expected[i], "entry %d: %v, expected %v", i, entry, expected[i], loc = loc)
	}
}

// An unknown operator is a token, not the end of the iteration.
//
// This is the whole point of reporting it that way: `entries` skips
// unknown operators and clears the stack, as FreeType does, and a caller
// working from the raw view has to be able to do the same. Refusing here
// would end the walk at the first buggy font.
@(test)
port__ps__cff__dict__tests__unknown_operators_are_tokens :: proc(t: ^testing.T) {
	testkit.begin(t)
	// a single byte operand encodes `b0 - 139`; 25 is not a one byte
	// operator and 12/77 is not a two byte one
	dict := [?]u8{139, 25, 139, 12, 77, 139, 17}
	toks := collect_tokens(t, dict[:])
	expect_tokens(
		t,
		toks,
		{
			token_from_number(i32(0)),
			Token_Invalid_Operator(25),
			token_from_number(i32(0)),
			Token_Invalid_Two_Byte_Operator(77),
			token_from_number(i32(0)),
			Operator.Charstrings_Offset,
		},
	)
}

@(test)
port__ps__cff__dict__tests__example_top_dict_tokens :: proc(t: ^testing.T) {
	testkit.begin(t)
	top_dict_data := example[5:12]
	toks := collect_tokens(t, top_dict_data)
	expected := []Token {
		token_from_number(i32(68)),
		Operator.Fd_Array_Offset,
		token_from_number(i32(56)),
		Operator.Charstrings_Offset,
		token_from_number(i32(16)),
		Operator.Variation_Store_Offset,
	}
	expect_tokens(t, toks, expected)
}

@(test)
port__ps__cff__dict__tests__example_top_dict_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	top_dict_data := example[0x5:0xB + 1]
	it := entries(top_dict_data, nil)
	got := collect_entries(t, &it)
	expected := []Entry{Entry_Fd_Array_Offset(68), Entry_Charstrings_Offset(56), Entry_Variation_Store_Offset(16)}
	expect_entries(t, got, expected)
}

@(test)
port__ps__cff__dict__tests__unhinted_private_entries_preserve_blends :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := example[0x4f:0xc0 + 1]
	store, store_ok := example_ivs(t)
	if !store_ok {
		return
	}
	for coord in ([?]f32{-0.75, 0.0, 0.25, 0.75}) {
		coords := [1]font_types.F2_Dot14{font_types.f2_dot14_from_f32(coord)}
		state, err := blend_state_make(store, coords[:], 0)
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		all_it := entries(data, state)
		expected := make([dynamic]Entry, context.temp_allocator)
		for entry in ok_entries(&all_it) {
			_, is_subrs := entry.(Entry_Subrs_Offset)
			_, is_vsindex := entry.(u16)
			_, is_default_width := entry.(Entry_Default_Width_X)
			_, is_nominal_width := entry.(Entry_Nominal_Width_X)
			if is_subrs || is_vsindex || is_default_width || is_nominal_width {
				append(&expected, entry)
			}
		}
		state2, err2 := blend_state_make(store, coords[:], 0)
		if !testing.expect_value(t, err2, Error.None) {
			return
		}
		actual_it := unhinted_private_entries(data, state2)
		actual := ok_entries(&actual_it)
		expect_entries(t, actual, expected[:])
	}
}

@(test)
port__ps__cff__dict__tests__unhinted_private_entries_preserve_stack_and_special_operators :: proc(t: ^testing.T) {
	testkit.begin(t)
	// odinfmt: disable
	data := [?]u8 {
		142, 143, 6,  // ignored BlueValues
		10, // ignored StdHW with a missing operand
		30, 10, 0, 31, 12, 9, // BlueScale with its special BCD handling
		28, 2, 88, 20, // default width 600
		30, 10, 0, 31, 139, 139, 30, 10, 0, 31, 139, 139, 12, 7, // FontMatrix
		140, 255, // unknown operator must clear its operand
		159, 21, // nominal width 20
		149, 19, // subrs offset 10
	}
	// odinfmt: enable
	it := unhinted_private_entries(data[:], nil)
	actual := collect_entries(t, &it)
	expect_entries(
		t,
		actual,
		{
			Entry_Default_Width_X(font_types.fixed_from_i32(600)),
			Entry_Nominal_Width_X(font_types.fixed_from_i32(20)),
			Entry_Subrs_Offset(10),
		},
	)
}

make_blues :: proc(values: []f64) -> Blues {
	fixed := make([]Fixed, len(values), context.temp_allocator)
	for v, i in values {
		fixed[i] = font_types.fixed_from_f64(v)
	}
	return blues_make(fixed)
}

make_stem_snaps :: proc(values: []f64) -> Stem_Snaps {
	fixed := make([]Fixed, len(values), context.temp_allocator)
	for v, i in values {
		fixed[i] = font_types.fixed_from_f64(v)
	}
	return stem_snaps_make(fixed)
}

@(test)
port__ps__cff__dict__tests__example_private_dict_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	private_dict_data := example[0x4f:0xc0 + 1]
	store, store_ok := example_ivs(t)
	if !store_ok {
		return
	}
	coords := [1]font_types.F2_Dot14{font_types.f2_dot14_from_f32(0.0)}
	blend_state, err := blend_state_make(store, coords[:], 0)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	it := entries(private_dict_data, blend_state)
	got := collect_entries(t, &it)
	expected := []Entry {
		Entry_Blue_Values(
			make_blues({-20.0, 0.0, 472.0, 490.0, 525.0, 540.0, 645.0, 660.0, 670.0, 690.0, 730.0, 750.0}),
		),
		Entry_Other_Blues(make_blues({-250.0, -240.0})),
		Entry_Family_Blues(
			make_blues({-20.0, 0.0, 473.0, 491.0, 525.0, 540.0, 644.0, 659.0, 669.0, 689.0, 729.0, 749.0}),
		),
		Entry_Family_Other_Blues(make_blues({-249.0, -239.0})),
		Entry_Blue_Scale(font_types.fixed_from_f64(0.037506103515625)),
		Entry_Blue_Fuzz(font_types.FIXED_ZERO),
		Entry_Std_Hw(font_types.fixed_from_f64(55.0)),
		Entry_Std_Vw(font_types.fixed_from_f64(80.0)),
		Entry_Stem_Snap_H(make_stem_snaps({40.0, 55.0})),
		Entry_Stem_Snap_V(make_stem_snaps({80.0, 90.0})),
		Entry_Subrs_Offset(114),
	}
	expect_entries(t, got, expected)
}

// The first Top DICT of a `CFF ` table, read as `Cff::read` and
// `Cff::top_dicts().get(0)` read it.
first_top_dict :: proc(t: ^testing.T, table: Font_Data, loc := #caller_location) -> (top: []u8, ok: bool) {
	header, header_err := font_read_read(Cff_Header, table)
	if !testing.expectf(t, header_err == nil, "header: %v", header_err, loc = loc) {
		return
	}
	data := Font_Data{cff_header_trailing_data(&header)}
	names, names_err := font_read_read(V1_Index, data)
	if !testing.expectf(t, names_err == nil, "names: %v", names_err, loc = loc) {
		return
	}
	size, size_ok := v1_index_size_in_bytes(&names)
	if !testing.expect(t, size_ok, "names size", loc = loc) {
		return
	}
	data, ok = font_data_split_off(data, size)
	if !testing.expect(t, ok, "names split", loc = loc) {
		return
	}
	top_dicts, top_dicts_err := font_read_read(V1_Index, data)
	if !testing.expectf(t, top_dicts_err == nil, "top dicts: %v", top_dicts_err, loc = loc) {
		return
	}
	top, ok = v1_index_get(&top_dicts, 0)
	testing.expect(t, ok, "top dict 0", loc = loc)
	return
}

@(test)
port__ps__cff__dict__tests__noto_serif_display_top_dict_entries :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes, read_ok := read_noto(t)
	if !read_ok {
		return
	}
	defer delete(bytes)
	file, file_err := file_make(bytes)
	if !testing.expect(t, file_err == nil) {
		return
	}
	font, is_font := file.(Font_Ref)
	if !testing.expect(t, is_font) {
		return
	}
	table, has_cff := font_ref_table_data(&font, font_types.Tag{'C', 'F', 'F', ' '})
	if !testing.expect(t, has_cff) {
		return
	}
	top_dict_data, top_ok := first_top_dict(t, table)
	if !top_ok {
		return
	}
	it := entries(top_dict_data, nil)
	got := collect_entries(t, &it)
	expected := []Entry {
		Entry_Version(Sid(391)),
		Entry_Notice(Sid(392)),
		Entry_Copyright(Sid(393)),
		Entry_Full_Name(Sid(394)),
		Entry_Family_Name(Sid(395)),
		[4]Fixed {
			font_types.fixed_from_f64(-693.0),
			font_types.fixed_from_f64(-470.0),
			font_types.fixed_from_f64(2797.0),
			font_types.fixed_from_f64(1048.0),
		},
		Entry_Charset(517),
		Range(int){549, 587},
		Entry_Charstrings_Offset(521),
	}
	expect_entries(t, got, expected)
}

// Fuzzer caught add with overflow when constructing private DICT
// range.
// See <https://bugs.chromium.org/p/oss-fuzz/issues/detail?id=71746>
// and <https://oss-fuzz.com/testcase?key=4591358306746368>
@(test)
port__ps__cff__dict__tests__private_dict_range_avoid_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A Private DICT that tries to construct a range from -1..(-1 + -1), which
	// overflows taken as unsigned.
	private_dict: [dynamic]u8
	defer delete(private_dict)
	be_u8(&private_dict, 29) // integer operator
	be_i32(&private_dict, -1) // integer value
	be_u8(&private_dict, 29) // integer operator
	be_i32(&private_dict, -1) // integer value
	be_u8(&private_dict, 18) // PrivateDICT operator
	// Just don't panic
	it := entries(private_dict[:], nil)
	for _, _ in entries_iter_next(&it) {
	}
}

@(test)
port__ps__cff__dict__tests__read_font_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	dict_data := [?]u8{30, 10, 0, 31, 139, 30, 10, 0, 1, 103, 255, 30, 10, 0, 31, 139, 139, 12, 7}
	it := entries(dict_data[:], nil)
	entry, err, ok := entries_iter_next(&it)
	if !testing.expect(t, ok) || !testing.expect_value(t, err, Error.None) {
		return
	}
	m, is_matrix := entry.(Scaled_Font_Matrix)
	if !testing.expectf(t, is_matrix, "This was totally a font matrix: %v", entry) {
		return
	}
	// From ttx: <FontMatrix value="0.001 0 0.000167 0.001 0 0"/>
	// But scaled by 1000 because that's how FreeType does it
	testing.expect_value(
		t,
		font_types.matrix_elements(&m.matrix_),
		[6]Fixed {
			font_types.FIXED_ONE,
			font_types.FIXED_ZERO,
			font_types.fixed_from_f64(0.167007446289062),
			font_types.FIXED_ONE,
			font_types.FIXED_ZERO,
			font_types.FIXED_ZERO,
		},
	)
}

@(test)
port__ps__cff__dict__tests__parse_degenerate_font_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	dict_data := [?]u8{30, 0x0F, 30, 0x0F, 30, 0x0F, 30, 0x0F, 30, 0x0F, 30, 0x0F, 12, 7}
	// Don't return a degenerate matrix at all
	it := entries(dict_data[:], nil)
	_, _, ok := entries_iter_next(&it)
	testing.expect(t, !ok)
}

// ---- the operand stack ----

expect_ok :: proc(t: ^testing.T, err: Error, loc := #caller_location) -> bool {
	return testing.expect_value(t, err, Error.None, loc = loc)
}

expect_i32 :: proc(t: ^testing.T, value: i32, err: Error, expected: i32, loc := #caller_location) {
	if expect_ok(t, err, loc) {
		testing.expect_value(t, value, expected, loc = loc)
	}
}

expect_fixed :: proc(t: ^testing.T, value: Fixed, err: Error, expected: Fixed, loc := #caller_location) {
	if expect_ok(t, err, loc) {
		testing.expect_value(t, value, expected, loc = loc)
	}
}

collect_fixed_values :: proc(stack: ^Stack) -> []Fixed {
	out := make([dynamic]Fixed, context.temp_allocator)
	it := stack_fixed_values(stack)
	for {
		value := stack_fixed_values_iter_next(&it) or_break
		append(&out, value)
	}
	return out[:]
}

@(test)
port__ps__cff__stack__tests__push_pop :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack := Stack{}
	expect_ok(t, stack_push(&stack, i32(20)))
	expect_ok(t, stack_push(&stack, font_types.fixed_from_f64(42.42)))
	testing.expect(t, !stack_len_is_odd(&stack))
	testing.expect_value(t, stack.top, 2)
	v1, e1 := stack_pop_fixed(&stack)
	expect_fixed(t, v1, e1, font_types.fixed_from_f64(42.42))
	v2, e2 := stack_pop_i32(&stack)
	expect_i32(t, v2, e2, 20)
}

@(test)
port__ps__cff__stack__tests__push_fixed_pop_i32 :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack := Stack{}
	expect_ok(t, stack_push(&stack, font_types.fixed_from_f64(42.42)))
	_, err := stack_pop_i32(&stack)
	testing.expect(t, err != .None)
}

@(test)
port__ps__cff__stack__tests__push_i32_pop_fixed :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack := Stack{}
	expect_ok(t, stack_push(&stack, i32(123)))
	v, e := stack_pop_fixed(&stack)
	expect_fixed(t, v, e, font_types.fixed_from_f64(123.0))
}

@(test)
port__ps__cff__stack__tests__delta_prefix_sum :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack := Stack{}
	expect_ok(t, stack_push(&stack, font_types.fixed_from_f64(1.5)))
	expect_ok(t, stack_push(&stack, i32(42)))
	expect_ok(t, stack_push(&stack, font_types.fixed_from_f64(4.2)))
	stack_apply_delta_prefix_sum(&stack)
	testing.expect(t, stack_len_is_odd(&stack))
	values := collect_fixed_values(&stack)
	expected := []Fixed {
		font_types.fixed_from_f64(1.5),
		font_types.fixed_from_f64(43.5),
		font_types.fixed_from_f64(47.69999694824219),
	}
	testing.expectf(t, slice.equal(values, expected), "%v, expected %v", values, expected)
}

@(test)
port__ps__cff__stack__tests__blend :: proc(t: ^testing.T) {
	testkit.begin(t)
	ivs, ivs_ok := example_ivs(t)
	if !ivs_ok {
		return
	}
	// This coordinate will generate scalars [0.5, 0.5]
	coords := [1]font_types.F2_Dot14{font_types.f2_dot14_from_f32(-0.75)}
	blend_state, err := blend_state_make(ivs, coords[:], 0)
	if !expect_ok(t, err) {
		return
	}
	stack := Stack{}
	// Push our target values
	expect_ok(t, stack_push(&stack, i32(10)))
	expect_ok(t, stack_push(&stack, i32(20)))
	// Push deltas for 2 regions for the first value
	expect_ok(t, stack_push(&stack, i32(4)))
	expect_ok(t, stack_push(&stack, i32(-8)))
	// Push deltas for 2 regions for the second value
	expect_ok(t, stack_push(&stack, i32(-60)))
	expect_ok(t, stack_push(&stack, i32(2)))
	// Push target value count
	expect_ok(t, stack_push(&stack, i32(2)))
	expect_ok(t, stack_apply_blend(&stack, &blend_state))
	result := collect_fixed_values(&stack)
	// Expected values:
	// 0: 10 + (4 * 0.5) + (-8 * 0.5) = 8
	// 1: 20 + (-60 * 0.5) + (2 * 0.5) = -9
	expected := []Fixed{font_types.fixed_from_f64(8.0), font_types.fixed_from_f64(-9.0)}
	testing.expectf(t, slice.equal(result, expected), "%v, expected %v", result, expected)
}

@(test)
port__ps__cff__stack__tests__invalid_access_yields_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack := Stack{}
	v1, e1 := stack_pop_i32(&stack)
	expect_i32(t, v1, e1, 0)
	v2, e2 := stack_pop_fixed(&stack)
	expect_fixed(t, v2, e2, font_types.FIXED_ZERO)
	v3, e3 := stack_get_i32(&stack, 10)
	expect_i32(t, v3, e3, 0)
	v4, e4 := stack_get_fixed(&stack, 10)
	expect_fixed(t, v4, e4, font_types.FIXED_ZERO)
	// In this case, we get the first valid value followed by the
	// remainder of the requested array size padded with zeros
	expect_ok(t, stack_push(&stack, i32(5)))
	array, e5 := stack_fixed_array(&stack, 3, 0)
	if expect_ok(t, e5) {
		testing.expect_value(
			t,
			array,
			[3]Fixed{font_types.fixed_from_i32(5), font_types.FIXED_ZERO, font_types.FIXED_ZERO},
		)
	}
}

@(test)
port__ps__cff__stack__tests__exch :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack := Stack{}
	expect_ok(t, stack_push(&stack, i32(4)))
	expect_ok(t, stack_push(&stack, font_types.fixed_from_f64(2.5)))
	expect_ok(t, stack_exch(&stack))
	v1, e1 := stack_pop_i32(&stack)
	expect_i32(t, v1, e1, 4)
	v2, e2 := stack_pop_fixed(&stack)
	expect_fixed(t, v2, e2, font_types.fixed_from_f64(2.5))
	// Error when we don't have at least two elements
	stack_clear(&stack)
	expect_ok(t, stack_push(&stack, i32(1)))
	testing.expect(t, stack_exch(&stack) != .None)
}

@(test)
port__ps__cff__stack__tests__div :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack := Stack{}
	// Simple division
	expect_ok(t, stack_push(&stack, i32(200)))
	expect_ok(t, stack_push(&stack, i32(50)))
	expect_ok(t, stack_div(&stack, false))
	v1, e1 := stack_pop_fixed(&stack)
	expect_fixed(t, v1, e1, font_types.fixed_from_i32(4))
	expect_ok(t, stack_push(&stack, font_types.fixed_from_f64(151.0)))
	expect_ok(t, stack_push(&stack, i32(2)))
	expect_ok(t, stack_div(&stack, false))
	v2, e2 := stack_pop_fixed(&stack)
	expect_fixed(t, v2, e2, font_types.fixed_from_f64(75.5))
	// Handle large numbers (magnitude greater than 32k)
	expect_ok(t, stack_push(&stack, i32(40000)))
	expect_ok(t, stack_push(&stack, i32(20)))
	expect_ok(t, stack_div(&stack, true))
	v3, e3 := stack_pop_fixed(&stack)
	expect_fixed(t, v3, e3, font_types.fixed_from_i32(2000))
	expect_ok(t, stack_push(&stack, i32(-40000)))
	expect_ok(t, stack_push(&stack, i32(20)))
	expect_ok(t, stack_div(&stack, true))
	v4, e4 := stack_pop_fixed(&stack)
	expect_fixed(t, v4, e4, font_types.fixed_from_i32(-2000))
}

@(test)
port__ps__cff__stack__tests__set :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack := Stack{}
	expect_ok(t, stack_push(&stack, i32(0)))
	expect_ok(t, stack_push(&stack, i32(0)))
	expect_ok(t, stack_push(&stack, i32(0)))
	expect_ok(t, stack_set(&stack, 0, font_types.fixed_from_f64(-4.2)))
	expect_ok(t, stack_set(&stack, 2, i32(25)))
	array, err := stack_fixed_array(&stack, 3, 0)
	if expect_ok(t, err) {
		testing.expect_value(
			t,
			array,
			[3]Fixed{font_types.fixed_from_f64(-4.2), font_types.FIXED_ZERO, font_types.fixed_from_f64(25.0)},
		)
	}
}

@(test)
port__ps__cff__stack__tests__drop :: proc(t: ^testing.T) {
	testkit.begin(t)
	stack := Stack{}
	for _ in 0 ..< 20 {
		expect_ok(t, stack_push(&stack, i32(0)))
	}
	testing.expect_value(t, stack.top, 20)
	stack_drop(&stack, 4)
	testing.expect_value(t, stack.top, 16)
	stack_drop(&stack, 10)
	testing.expect_value(t, stack.top, 6)
	// Only 6 left, but be lenient because processing fonts is often
	// best effort
	stack_drop(&stack, 7)
	testing.expect_value(t, stack.top, 0)
}

// ---- blending ----

@(test)
port__ps__cff__blend__test__example_blends :: proc(t: ^testing.T) {
	testkit.begin(t)
	// args are (coords, expected_scalars)
	example_test(t, {-1.0}, {0.0, 1.0})
	example_test(t, {-0.25}, {0.5, 0.0})
	example_test(t, {-0.5}, {1.0, 0.0})
	example_test(t, {-0.75}, {0.5, 0.5})
	example_test(t, {0.0}, {0.0, 0.0})
	example_test(t, {0.5}, {0.0, 0.0})
	example_test(t, {1.0}, {0.0, 0.0})
}

example_test :: proc(t: ^testing.T, coords: []f32, expected: []f64, loc := #caller_location) {
	scalars, ok := example_scalars_for_coords(t, coords, loc)
	if !ok {
		return
	}
	expected_fixed := make([]Fixed, len(expected), context.temp_allocator)
	for v, i in expected {
		expected_fixed[i] = font_types.fixed_from_f64(v)
	}
	testing.expectf(t, slice.equal(scalars, expected_fixed), "%v, expected %v", scalars, expected_fixed, loc = loc)
}

example_scalars_for_coords :: proc(
	t: ^testing.T,
	coords: []f32,
	loc := #caller_location,
) -> (
	scalars: []Fixed,
	ok: bool,
) {
	ivs := example_ivs(t, loc) or_return
	f2 := make([]font_types.F2_Dot14, len(coords), context.temp_allocator)
	for coord, i in coords {
		f2[i] = font_types.f2_dot14_from_f32(coord)
	}
	blender, err := blend_state_make(ivs, f2, 0)
	if !testing.expect_value(t, err, Error.None, loc = loc) {
		return
	}
	it, it_err := blend_state_scalars(&blender)
	if !testing.expect_value(t, it_err, Error.None, loc = loc) {
		return
	}
	out := make([dynamic]Fixed, context.temp_allocator)
	for scalar, scalar_err in blend_state_scalars_iter_next(&it) {
		if !testing.expect_value(t, scalar_err, Error.None, loc = loc) {
			return
		}
		append(&out, scalar)
	}
	return out[:], true
}

// ---- charsets ----

@(private = "package")
Test_Range :: struct {
	first:  u32,
	n_left: u32,
}

// impl(CharsetRange)
@(private = "package")
test_range_first :: proc(self: Test_Range) -> u32 {
	return self.first
}

// impl(CharsetRange)
@(private = "package")
test_range_n_left :: proc(self: Test_Range) -> u32 {
	return self.n_left
}

@(test)
port__ps__cff__charset__tests__iso_adobe_charset :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Offset of 0 signifies the ISOAdobe charset
	charset_offset := 0
	num_glyphs := u32(64)
	// This is an identity mapping
	expected :: proc(gid: font_types.Glyph_Id) -> (sid: u32, ok: bool) {
		return u32(gid), true
	}
	test_simple_mapping(t, charset_offset, num_glyphs, expected)
}

@(test)
port__ps__cff__charset__tests__expert_charset :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Offset 1 signifies the expert charset
	charset_offset := 1
	num_glyphs := u32(64)
	// This is an array based mapping
	expected :: proc(gid: font_types.Glyph_Id) -> (sid: u32, ok: bool) {
		ix := int(gid)
		if ix >= len(expert_charset) {
			return
		}
		return u32(expert_charset[ix]), true
	}
	test_simple_mapping(t, charset_offset, num_glyphs, expected)
}

@(test)
port__ps__cff__charset__tests__expert_subset_charset :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Offset 2 signifies the expert subset charset
	charset_offset := 2
	num_glyphs := u32(64)
	// This is an array based mapping
	expected :: proc(gid: font_types.Glyph_Id) -> (sid: u32, ok: bool) {
		ix := int(gid)
		if ix >= len(expert_subset_charset) {
			return
		}
		return u32(expert_subset_charset[ix]), true
	}
	test_simple_mapping(t, charset_offset, num_glyphs, expected)
}

// Common test setup for identity or array based charset mappings
test_simple_mapping :: proc(
	t: ^testing.T,
	charset_offset: int,
	num_glyphs: u32,
	expected: proc(gid: font_types.Glyph_Id) -> (sid: u32, ok: bool),
	loc := #caller_location,
) {
	charset, charset_ok := charset_make(Font_Data{[]u8{}}, charset_offset, num_glyphs)
	if !testing.expect(t, charset_ok, loc = loc) {
		return
	}
	for gid_raw in 0 ..< num_glyphs {
		gid := font_types.Glyph_Id(gid_raw)
		sid, sid_ok := expected(gid)
		if !testing.expect(t, sid_ok, loc = loc) {
			return
		}
		got, got_ok := charset_string_id(&charset, gid)
		if testing.expect(t, got_ok, loc = loc) {
			testing.expect_value(t, u32(u16(got)), sid, loc = loc)
		}
		back, back_ok := charset_glyph_id(&charset, Sid(u16(sid)))
		if testing.expect(t, back_ok, loc = loc) {
			testing.expect_value(t, back, gid, loc = loc)
		}
	}
	// Don't map glyphs beyond num_glyphs
	for gid in num_glyphs ..< u32(max(u16)) {
		_, ok := charset_string_id(&charset, font_types.Glyph_Id(gid))
		if !testing.expectf(t, !ok, "glyph %d", gid, loc = loc) {
			return
		}
	}
}

@(test)
port__ps__cff__charset__tests__custom_mapping_format0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [dynamic]u8
	defer delete(buf)
	num_glyphs := u32(6)
	// Add some padding so we can generate an offset greater than 2
	append(&buf, 0, 0, 0, 0)
	// format 0
	be_u8(&buf, 0)
	// glyph array: each sid is gid * 2
	for v in ([?]u16{2, 4, 6, 8, 10}) {
		be_u16(&buf, v)
	}
	charset, charset_ok := charset_make(Font_Data{buf[:]}, 4, num_glyphs)
	if !testing.expect(t, charset_ok) {
		return
	}
	// Test lookup code path
	for gid in 0 ..< num_glyphs {
		sid, ok := charset_string_id(&charset, font_types.Glyph_Id(gid))
		if testing.expect(t, ok) {
			testing.expect_value(t, u32(u16(sid)), gid * 2)
		}
	}
	// Test iterator code path
	it := charset_iter(&charset)
	for gid, sid in charset_iter_next(&it) {
		testing.expect_value(t, u32(u16(sid)), u32(gid) * 2)
	}
	testing.expect_value(t, charset_iter_count(&charset), num_glyphs)
	// Test out of bounds glyphs
	for gid in num_glyphs ..< u32(max(u16)) {
		_, ok := charset_string_id(&charset, font_types.Glyph_Id(gid))
		if !testing.expectf(t, !ok, "glyph %d", gid) {
			return
		}
	}
}

// Format 0 holds one string id per glyph after notdef, and the data
// after them is the rest of the CFF. A match out there is not a glyph,
// not even where the array position wraps back into the glyph count.
@(test)
port__ps__cff__charset__tests__format0_glyph_id_stops_at_the_glyph_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: [dynamic]u8
	defer delete(data)
	resize(&data, 4)
	// format 0: glyph 1 has sid 1000
	be_u8(&data, 0)
	be_u16(&data, 1000)
	// sid 2000 at array position 65536, which truncates to glyph 1
	resize(&data, 5 + 2 * 65536)
	be_u16(&data, 2000)
	charset, charset_ok := charset_make(Font_Data{data[:]}, 4, 2)
	if !testing.expect(t, charset_ok) {
		return
	}
	gid, ok := charset_glyph_id(&charset, 1000)
	testing.expect(t, ok && gid == 1)
	_, ok = charset_glyph_id(&charset, 2000)
	testing.expect(t, !ok)
}

charset_iter_count :: proc(charset: ^Charset) -> u32 {
	it := charset_iter(charset)
	n := u32(0)
	for _, _ in charset_iter_next(&it) {
		n += 1
	}
	return n
}

@(test)
port__ps__cff__charset__tests__custom_mapping_format1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [dynamic]u8
	defer delete(buf)
	num_glyphs := u32(7)
	// Add some padding so we can generate an offset greater than 2
	append(&buf, 0, 0, 0, 0)
	// format 1
	be_u8(&buf, 1)
	// Three disjoint range mappings
	be_u16(&buf, 8); be_u8(&buf, 2)
	be_u16(&buf, 1200); be_u8(&buf, 0)
	be_u16(&buf, 20); be_u8(&buf, 1)
	expected_sids := [?]u32{0, 8, 9, 10, 1200, 20, 21}
	test_range_mapping(t, buf[:], num_glyphs, expected_sids[:])
}

@(test)
port__ps__cff__charset__tests__custom_mapping_format2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [dynamic]u8
	defer delete(buf)
	// Add some padding so we can generate an offset greater than 2
	append(&buf, 0, 0, 0, 0)
	// format 2
	be_u8(&buf, 2)
	// Three disjoint range mappings
	be_u16(&buf, 8); be_u16(&buf, 2)
	be_u16(&buf, 1200); be_u16(&buf, 0)
	be_u16(&buf, 20); be_u16(&buf, 800)
	expected_sids := make([dynamic]u32, context.temp_allocator)
	append(&expected_sids, 0, 8, 9, 10, 1200)
	for i in u32(0) ..= 800 {
		append(&expected_sids, i + 20)
	}
	num_glyphs := u32(len(expected_sids))
	test_range_mapping(t, buf[:], num_glyphs, expected_sids[:])
}

// Common code for testing range based mappings
test_range_mapping :: proc(t: ^testing.T, data: []u8, num_glyphs: u32, expected_sids: []u32, loc := #caller_location) {
	charset, charset_ok := charset_make(Font_Data{data}, 4, num_glyphs)
	if !testing.expect(t, charset_ok, loc = loc) {
		return
	}
	// Test lookup code path
	for sid, gid in expected_sids {
		got, ok := charset_string_id(&charset, font_types.Glyph_Id(u32(gid)))
		if testing.expect(t, ok, loc = loc) {
			testing.expect_value(t, u32(u16(got)), sid, loc = loc)
		}
	}
	// Test iterator code path
	{
		it := charset_iter(&charset)
		i := 0
		eq := true
		for gid, sid in charset_iter_next(&it) {
			if i >= len(expected_sids) || gid != font_types.Glyph_Id(u32(i)) || sid != Sid(u16(expected_sids[i])) {
				eq = false
				break
			}
			i += 1
		}
		testing.expect(t, eq && i == len(expected_sids), loc = loc)
	}
	testing.expect_value(t, charset_iter_count(&charset), num_glyphs, loc = loc)
	// Test out of bounds glyphs
	for gid in num_glyphs ..< u32(max(u16)) {
		_, ok := charset_string_id(&charset, font_types.Glyph_Id(gid))
		if !testing.expectf(t, !ok, "glyph %d", gid, loc = loc) {
			return
		}
	}
	// Test reverse mapping
	for sid, gid in expected_sids {
		back, ok := charset_glyph_id(&charset, Sid(u16(sid)))
		if testing.expect(t, ok, loc = loc) {
			testing.expect_value(t, back, font_types.Glyph_Id(u32(gid)), loc = loc)
		}
	}
}

// A range may cover more string ids than the font has glyphs, and data
// after the last range the glyphs need is not part of the charset. No
// string id maps to a glyph past the end of the font.
@(test)
port__ps__cff__charset__tests__glyph_ids_stop_at_the_glyph_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [dynamic]u8
	defer delete(buf)
	append(&buf, 0, 0, 0, 0)
	// format 1: sids 8..=10 cover glyphs 1 to 3, then a range past them
	be_u8(&buf, 1)
	be_u16(&buf, 8); be_u8(&buf, 5)
	be_u16(&buf, 300); be_u8(&buf, 4)
	charset, charset_ok := charset_make(Font_Data{buf[:]}, 4, 4)
	if !testing.expect(t, charset_ok) {
		return
	}
	g1, ok1 := charset_glyph_id(&charset, Sid(10))
	testing.expect(t, ok1 && g1 == font_types.Glyph_Id(3))
	_, ok2 := charset_glyph_id(&charset, Sid(11))
	testing.expect(t, !ok2)
	_, ok3 := charset_glyph_id(&charset, Sid(300))
	testing.expect(t, !ok3)
}

@(test)
port__ps__cff__charset__tests__string_id_from_ranges_overflow_does_not_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Don't panic on overflow!
	ranges := [?]Test_Range{{first = 42, n_left = max(u32)}}
	_, ok := string_id_from_ranges(ranges[:], font_types.Glyph_Id(1))
	testing.expect(t, !ok)
}

@(test)
port__ps__cff__charset__tests__glyph_id_from_ranges_overflow_does_not_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Don't panic on overflow!
	ranges := [?]Test_Range{{first = 2, n_left = 0}, {first = 2, n_left = max(u32) - 2}}
	_, ok := glyph_id_from_ranges(ranges[:], Sid(1))
	testing.expect(t, !ok)
}

@(test)
port__ps__cff__charset__tests__next_range_overflow_does_not_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Don't panic on overflow!
	ranges := [?]Test_Range{{first = 7, n_left = max(u32)}}
	iter := ranges[:]
	_, _, ok := next_range(&iter)
	testing.expect(t, !ok)
}

// ---- goldens (testdata/cff-01/README.md) ----

// Most items an iterator is walked for; every walk here ends well before.
WALK_LIMIT :: 100_000

// Most objects (and offsets past them) an INDEX dump lists.
INDEX_LIMIT :: 512

// The coordinate sets (F2Dot14 bits) private DICTs of a CFF2 table are
// blended at, each repeated for every axis.
@(rodata)
coord_bits := [?]i16{0, -16384, 16384, 8192, -8192, -12288, 4096, -5000, 12345}

nl :: proc(d: ^Golden_Dump) {
	strings.write_byte(&d.text, '\n')
}

w :: proc(d: ^Golden_Dump, format: string, args: ..any) {
	fmt.sbprintf(&d.text, format, ..args)
}

write_hex :: proc(b: ^strings.Builder, bytes_: []u8) {
	for byte in bytes_ {
		fmt.sbprintf(b, "%02x", byte)
	}
}

fixed_bits :: proc(x: Fixed) -> u32 {
	return u32(i32(x))
}

write_fixed_list :: proc(b: ^strings.Builder, values: []Fixed) {
	for v, i in values {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		fmt.sbprintf(b, "%08x", fixed_bits(v))
	}
}

write_blues :: proc(b: ^strings.Builder, blues_value: Blues) {
	blues := blues_value
	strings.write_byte(b, '[')
	for v, i in blues_values(&blues) {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		fmt.sbprintf(b, "%08x:%08x", fixed_bits(v.bottom), fixed_bits(v.top))
	}
	strings.write_byte(b, ']')
}

write_snaps :: proc(b: ^strings.Builder, snaps_value: Stem_Snaps) {
	snaps := snaps_value
	strings.write_byte(b, '[')
	write_fixed_list(b, stem_snaps_values(&snaps))
	strings.write_byte(b, ']')
}

// The error's name, as the oracle writes it.
error_name :: proc(err: Error) -> string {
	switch err {
	case .None:
		return "None"
	case .Malformed:
		return "Malformed"
	case .Missing_Resource:
		return "MissingResource"
	case .Invalid_Operation:
		return "InvalidOperation"
	case .Limit_Exceeded:
		return "LimitExceeded"
	case .Insufficient_Memory:
		return "InsufficientMemory"
	}
	return ""
}

// The bits of `x` as an unsigned number, as the oracle writes an offset.
write_usize :: proc(b: ^strings.Builder, v: int) {
	fmt.sbprintf(b, "%d", u64(v))
}

write_opt_usize :: proc(b: ^strings.Builder, v: int, ok: bool) {
	if ok {
		write_usize(b, v)
	} else {
		strings.write_byte(b, '-')
	}
}

// The components, as the oracle writes them.
write_bcd_debug :: proc(b: ^strings.Builder, c_: Bcd_Components) {
	strings.write_string(b, "BcdComponents { error: ")
	if error, ok := c_.error.?; ok {
		strings.write_string(b, "Some(")
		font_types.fixed_debug_format(b, error)
		strings.write_string(b, ")")
	} else {
		strings.write_string(b, "None")
	}
	fmt.sbprintf(
		b,
		", number: %d, sign: %d, exponent: %d, exponent_add: %d, integer_len: %d, fraction_len: %d }}",
		c_.number,
		c_.sign,
		c_.exponent,
		c_.exponent_add,
		c_.integer_len,
		c_.fraction_len,
	)
}

write_token :: proc(b: ^strings.Builder, token: Token) {
	switch v in token {
	case Operator:
		fmt.sbprintf(b, "Operator(%s)", operator_debug_names[v])
	case Token_Invalid_Operator:
		fmt.sbprintf(b, "InvalidOperator(%d)", u8(v))
	case Token_Invalid_Two_Byte_Operator:
		fmt.sbprintf(b, "InvalidTwoByteOperator(%d)", u8(v))
	case Token_Operand:
		// `Number`'s derived `Debug`: `I32(n)` or `Fixed(<Fixed's Debug>)`.
		strings.write_string(b, "Operand(")
		switch n in v.number {
		case i32:
			fmt.sbprintf(b, "I32(%d)", n)
		case Fixed:
			strings.write_string(b, "Fixed(")
			font_types.fixed_debug_format(b, n)
			strings.write_string(b, ")")
		}
		strings.write_string(b, ")")
		if bcd, ok := v.components.?; ok {
			strings.write_string(b, " bcd ")
			write_bcd_debug(b, bcd)
		}
	}
}

write_entry :: proc(b: ^strings.Builder, entry: Entry) {
	switch v in entry {
	case Entry_Version:
		fmt.sbprintf(b, "Version %d", u16(Sid(v)))
	case Entry_Notice:
		fmt.sbprintf(b, "Notice %d", u16(Sid(v)))
	case Entry_Full_Name:
		fmt.sbprintf(b, "FullName %d", u16(Sid(v)))
	case Entry_Family_Name:
		fmt.sbprintf(b, "FamilyName %d", u16(Sid(v)))
	case Entry_Weight:
		fmt.sbprintf(b, "Weight %d", u16(Sid(v)))
	case [4]Fixed:
		bbox := v
		strings.write_string(b, "FontBbox ")
		write_fixed_list(b, bbox[:])
	case Entry_Charstrings_Offset:
		strings.write_string(b, "CharstringsOffset ")
		write_usize(b, int(v))
	case Range(int):
		strings.write_string(b, "PrivateDictRange ")
		write_usize(b, v.start)
		strings.write_string(b, "..")
		write_usize(b, v.end)
	case Entry_Variation_Store_Offset:
		strings.write_string(b, "VariationStoreOffset ")
		write_usize(b, int(v))
	case Entry_Copyright:
		fmt.sbprintf(b, "Copyright %d", u16(Sid(v)))
	case Entry_Is_Fixed_Pitch:
		fmt.sbprintf(b, "IsFixedPitch %v", bool(v))
	case Entry_Italic_Angle:
		fmt.sbprintf(b, "ItalicAngle %08x", fixed_bits(Fixed(v)))
	case Entry_Underline_Position:
		fmt.sbprintf(b, "UnderlinePosition %08x", fixed_bits(Fixed(v)))
	case Entry_Underline_Thickness:
		fmt.sbprintf(b, "UnderlineThickness %08x", fixed_bits(Fixed(v)))
	case Entry_Paint_Type:
		fmt.sbprintf(b, "PaintType %d", i32(v))
	case Entry_Charstring_Type:
		fmt.sbprintf(b, "CharstringType %d", i32(v))
	case Scaled_Font_Matrix:
		m := v
		strings.write_string(b, "FontMatrix ")
		elements := font_types.matrix_elements(&m.matrix_)
		write_fixed_list(b, elements[:])
		fmt.sbprintf(b, " scale=%d", m.scale)
	case Entry_Stroke_Width:
		fmt.sbprintf(b, "StrokeWidth %08x", fixed_bits(Fixed(v)))
	case Entry_Fd_Array_Offset:
		strings.write_string(b, "FdArrayOffset ")
		write_usize(b, int(v))
	case Entry_Fd_Select_Offset:
		strings.write_string(b, "FdSelectOffset ")
		write_usize(b, int(v))
	case Entry_Blue_Values:
		strings.write_string(b, "BlueValues ")
		write_blues(b, Blues(v))
	case Entry_Other_Blues:
		strings.write_string(b, "OtherBlues ")
		write_blues(b, Blues(v))
	case Entry_Family_Blues:
		strings.write_string(b, "FamilyBlues ")
		write_blues(b, Blues(v))
	case Entry_Family_Other_Blues:
		strings.write_string(b, "FamilyOtherBlues ")
		write_blues(b, Blues(v))
	case Entry_Subrs_Offset:
		strings.write_string(b, "SubrsOffset ")
		write_usize(b, int(v))
	case u16:
		fmt.sbprintf(b, "VariationStoreIndex %d", v)
	case Entry_Blue_Scale:
		fmt.sbprintf(b, "BlueScale %08x", fixed_bits(Fixed(v)))
	case Entry_Blue_Shift:
		fmt.sbprintf(b, "BlueShift %08x", fixed_bits(Fixed(v)))
	case Entry_Blue_Fuzz:
		fmt.sbprintf(b, "BlueFuzz %08x", fixed_bits(Fixed(v)))
	case Entry_Language_Group:
		fmt.sbprintf(b, "LanguageGroup %d", i32(v))
	case Entry_Expansion_Factor:
		fmt.sbprintf(b, "ExpansionFactor %08x", fixed_bits(Fixed(v)))
	case Entry_Encoding:
		strings.write_string(b, "Encoding ")
		write_usize(b, int(v))
	case Entry_Charset:
		strings.write_string(b, "Charset ")
		write_usize(b, int(v))
	case Entry_Unique_Id:
		fmt.sbprintf(b, "UniqueId %d", i32(v))
	case Entry_Xuid:
		strings.write_string(b, "Xuid")
	case Entry_Synthetic_Base:
		fmt.sbprintf(b, "SyntheticBase %d", i32(v))
	case Entry_Post_Script:
		fmt.sbprintf(b, "PostScript %d", u16(Sid(v)))
	case Entry_Base_Font_Name:
		fmt.sbprintf(b, "BaseFontName %d", u16(Sid(v)))
	case Entry_Base_Font_Blend:
		strings.write_string(b, "BaseFontBlend")
	case Entry_Ros:
		fmt.sbprintf(b, "Ros %d %d %08x", u16(v.registry), u16(v.ordering), fixed_bits(v.supplement))
	case Entry_Cid_Font_Version:
		fmt.sbprintf(b, "CidFontVersion %08x", fixed_bits(Fixed(v)))
	case Entry_Cid_Font_Revision:
		fmt.sbprintf(b, "CidFontRevision %08x", fixed_bits(Fixed(v)))
	case Entry_Cid_Font_Type:
		fmt.sbprintf(b, "CidFontType %d", i32(v))
	case u32:
		fmt.sbprintf(b, "CidCount %d", v)
	case Entry_Uid_Base:
		fmt.sbprintf(b, "UidBase %d", i32(v))
	case Entry_Font_Name:
		fmt.sbprintf(b, "FontName %d", u16(Sid(v)))
	case Entry_Std_Hw:
		fmt.sbprintf(b, "StdHw %08x", fixed_bits(Fixed(v)))
	case Entry_Std_Vw:
		fmt.sbprintf(b, "StdVw %08x", fixed_bits(Fixed(v)))
	case Entry_Default_Width_X:
		fmt.sbprintf(b, "DefaultWidthX %08x", fixed_bits(Fixed(v)))
	case Entry_Nominal_Width_X:
		fmt.sbprintf(b, "NominalWidthX %08x", fixed_bits(Fixed(v)))
	case Entry_Stem_Snap_H:
		strings.write_string(b, "StemSnapH ")
		write_snaps(b, Stem_Snaps(v))
	case Entry_Stem_Snap_V:
		strings.write_string(b, "StemSnapV ")
		write_snaps(b, Stem_Snaps(v))
	case Entry_Force_Bold:
		fmt.sbprintf(b, "ForceBold %v", bool(v))
	case Entry_Initial_Random_Seed:
		fmt.sbprintf(b, "InitialRandomSeed %d", i32(v))
	}
}

// The tokens of `data`, one `token` line each.
dump_tokens :: proc(d: ^Golden_Dump, data: []u8) {
	it := tokens(data)
	for _ in 0 ..< WALK_LIMIT {
		token, err, ok := tokens_iter_next(&it)
		if !ok {
			break
		}
		if err == .None {
			w(d, "  token ")
			write_token(&d.text, token)
			nl(d)
		} else {
			w(d, "  token err %s\n", error_name(err))
		}
	}
}

// The entries of `data`, one `entry` line each, read with `blend`.
dump_entries :: proc(d: ^Golden_Dump, data: []u8, blend: Maybe(Blend_State)) {
	it := entries(data, blend)
	for _ in 0 ..< WALK_LIMIT {
		entry, err, ok := entries_iter_next(&it)
		if !ok {
			break
		}
		if err == .None {
			w(d, "  entry ")
			write_entry(&d.text, entry)
			nl(d)
		} else {
			w(d, "  entry err %s\n", error_name(err))
		}
	}
}

// A DICT: its bytes, its tokens and its entries (without a blend state).
dump_dict :: proc(d: ^Golden_Dump, label: string, data: []u8) {
	w(d, "dict %s ", label)
	write_hex(&d.text, data)
	nl(d)
	dump_tokens(d, data)
	dump_entries(d, data, nil)
}

// The INDEX at the start of `data`: what the generated reader reads, then
// the common `Index` over the same bytes.
dump_index :: proc(d: ^Golden_Dump, label: string, data: []u8, is_cff2: bool) {
	read_err: Read_Error
	count: u32
	off_size: u8
	offsets_len, data_len, size, min_end: int
	size_ok: bool
	if is_cff2 {
		ix: V2_Index
		ix, read_err = font_read_read(V2_Index, Font_Data{data})
		if read_err == nil {
			count = v2_index_count(&ix)
			off_size = v2_index_off_size(&ix)
			offsets_len = len(v2_index_offsets(&ix))
			data_len = len(v2_index_data(&ix))
			size, size_ok = v2_index_size_in_bytes(&ix)
			min_end = v2_index_min_byte_range(&ix).end
		}
	} else {
		ix: V1_Index
		ix, read_err = font_read_read(V1_Index, Font_Data{data})
		if read_err == nil {
			count = u32(v1_index_count(&ix))
			off_size = v1_index_off_size(&ix)
			offsets_len = len(v1_index_offsets(&ix))
			data_len = len(v1_index_data(&ix))
			size, size_ok = v1_index_size_in_bytes(&ix)
			min_end = v1_index_min_byte_range(&ix).end
		}
	}
	if read_err == nil {
		w(d, "index %s count=%d off_size=%d offsets=%d data=%d size=", label, count, off_size, offsets_len, data_len)
		write_opt_usize(&d.text, size, size_ok)
		w(d, " min=%d\n", min_end)
	} else {
		w(d, "index %s read-err ", label)
		read_error_format(&d.text, read_err)
		nl(d)
	}
	dump_common_index(d, data, is_cff2)
}

// `Index::new` over `data` and what it reads.
dump_common_index :: proc(d: ^Golden_Dump, data: []u8, is_cff2: bool) {
	index, err := cff_index_make(data, is_cff2)
	if err != .None {
		w(d, "  common err %s\n", error_name(err))
		return
	}
	kind: string
	switch _ in index {
	case Cff_Index_Empty:
		kind = "Empty"
	case V1_Index:
		kind = "Format1"
	case V2_Index:
		kind = "Format2"
	}
	w(d, "  common %s count=%d subr_bias=%d size=", kind, cff_index_count(&index), cff_index_subr_bias(&index))
	size, size_ok := cff_index_size_in_bytes(&index)
	write_opt_usize(&d.text, size, size_ok)
	w(d, " off_size=%d\n", cff_index_off_size(&index))
	count := min(int(cff_index_count(&index)), INDEX_LIMIT)
	w(d, "  offsets")
	for i in 0 ..= count + 1 {
		offset, ok := cff_index_get_offset(&index, i)
		strings.write_byte(&d.text, ' ')
		write_opt_usize(&d.text, offset, ok)
	}
	nl(d)
	for i in 0 ..= count {
		object, ok := cff_index_get(&index, i)
		if ok {
			w(d, "  object %d ", i)
			write_hex(&d.text, object)
			nl(d)
		} else {
			w(d, "  object %d -\n", i)
		}
	}
}

// A charset: what each glyph maps to, what each string id maps back to,
// and the iteration.
dump_charset :: proc(d: ^Golden_Dump, charset_value: Charset, has_charset: bool) {
	charset := charset_value
	if !has_charset {
		w(d, "  charset none\n")
		return
	}
	kind: string
	switch &k in charset.kind {
	case Charset_Kind_Iso_Adobe:
		kind = "IsoAdobe"
	case Charset_Kind_Expert:
		kind = "Expert"
	case Charset_Kind_Expert_Subset:
		kind = "ExpertSubset"
	case Custom_Charset:
		switch _ in k {
		case Charset_Format0:
			kind = "Custom0"
		case Charset_Format1:
			kind = "Custom1"
		case Charset_Format2:
			kind = "Custom2"
		}
	}
	num_glyphs := charset.num_glyphs
	w(d, "  charset %s num_glyphs=%d\n", kind, num_glyphs)
	w(d, "  sids")
	sids := make([dynamic]u16, context.temp_allocator)
	for sid in 0 ..= u16(10) {
		append(&sids, sid)
	}
	append(&sids, 228, 229, 378, 379, 1200, 65535)
	end := num_glyphs + 2 if num_glyphs <= max(u32) - 2 else max(u32)
	for gid in 0 ..< min(end, 4096) {
		sid, ok := charset_string_id(&charset, font_types.Glyph_Id(gid))
		if ok {
			w(d, " %d", u16(sid))
			append(&sids, u16(sid))
			append(&sids, u16(sid) + 1)
		} else {
			w(d, " -")
		}
	}
	nl(d)
	slice.sort(sids[:])
	unique := slice.unique(sids[:])
	w(d, "  gids")
	for sid in unique {
		gid, ok := charset_glyph_id(&charset, Sid(sid))
		if ok {
			w(d, " %d:%d", sid, u32(gid))
		} else {
			w(d, " %d:-", sid)
		}
	}
	nl(d)
	w(d, "  iter")
	it := charset_iter(&charset)
	for _ in 0 ..< 4096 {
		gid, sid, ok := charset_iter_next(&it)
		if !ok {
			break
		}
		w(d, " %d:%d", u32(gid), u16(sid))
	}
	nl(d)
}

dump_fd_select :: proc(d: ^Golden_Dump, data: []u8) {
	fd_select, err := font_read_read(Fd_Select, Font_Data{data})
	if err != nil {
		w(d, "  fdselect read-err ")
		read_error_format(&d.text, err)
		nl(d)
		return
	}
	min_end := fd_select_min_byte_range(&fd_select).end
	switch &f in fd_select {
	case Fd_Select_Format0:
		w(d, "  fdselect format=%d min=%d fds=", fd_select_format0_format(&f), min_end)
		write_hex(&d.text, fd_select_format0_fds(&f))
		nl(d)
	case Fd_Select_Format3:
		w(
			d,
			"  fdselect format=%d min=%d n_ranges=%d sentinel=%d ranges",
			fd_select_format3_format(&f),
			min_end,
			fd_select_format3_n_ranges(&f),
			fd_select_format3_sentinel(&f),
		)
		for r in fd_select_format3_ranges(&f) {
			w(d, " %d:%d", fd_select_range3_first(r), r.fd)
		}
		nl(d)
	case Fd_Select_Format4:
		w(
			d,
			"  fdselect format=%d min=%d n_ranges=%d sentinel=%d ranges",
			fd_select_format4_format(&f),
			min_end,
			fd_select_format4_n_ranges(&f),
			fd_select_format4_sentinel(&f),
		)
		for r in fd_select_format4_ranges(&f) {
			w(d, " %d:%d", fd_select_range4_first(r), fd_select_range4_fd(r))
		}
		nl(d)
	}
}

// The value of the first entry of `data` of the variant `T`.
find_entry :: proc(data: []u8, $T: typeid) -> (value: T, found: bool) {
	it := entries(data, nil)
	for _ in 0 ..< WALK_LIMIT {
		entry, err, ok := entries_iter_next(&it)
		if !ok {
			break
		}
		if err != .None {
			continue
		}
		if v, is := entry.(T); is {
			return v, true
		}
	}
	return
}

// The table from `offset` on; `ok` is false if the offset is negative or past
// the end.
table_from :: proc(table: []u8, offset: int) -> (rest: []u8, ok: bool) {
	if u64(offset) > u64(len(table)) {
		return
	}
	return table[offset:], true
}

// The table's bytes from `start` to `end`; `ok` is false if they are out of
// bounds.
table_range :: proc(table: []u8, start, end: int) -> (part: []u8, ok: bool) {
	if u64(start) > u64(end) || u64(end) > u64(len(table)) {
		return
	}
	return table[start:end], true
}

// The unsigned sum; `ok` is false if it overflows.
usize_checked_add :: proc(a, b: int) -> (sum: int, ok: bool) {
	s := u64(a) + u64(b)
	if s < u64(a) {
		return
	}
	return int(s), true
}

axis_count_of :: proc(store: ^Item_Variation_Store) -> int {
	list, err := item_variation_store_variation_region_list(store)
	if err != nil {
		return 0
	}
	return int(variation_region_list_axis_count(&list))
}

// A Private DICT: its entries (blended at each coordinate set when the
// table has a variation store) and its local subroutines.
dump_private :: proc(
	d: ^Golden_Dump,
	label: string,
	table: []u8,
	dict_data: []u8,
	is_cff2: bool,
	store: Maybe(Item_Variation_Store),
) {
	range, has_range := find_entry(dict_data, Range(int))
	if !has_range {
		return
	}
	private, in_bounds := table_range(table, range.start, range.end)
	if !in_bounds {
		w(d, "private %s out of bounds ", label)
		write_usize(&d.text, range.start)
		w(d, "..")
		write_usize(&d.text, range.end)
		nl(d)
		return
	}
	dump_dict(d, fmt.tprintf("%s-private", label), private)
	if store_value, has_store := store.?; has_store {
		vstore := store_value
		axis_count := axis_count_of(&vstore)
		for bits in coord_bits {
			coords := make([]font_types.F2_Dot14, axis_count, context.temp_allocator)
			slice.fill(coords, font_types.F2_Dot14(bits))
			w(d, "  blend coords=%d axes=%d\n", bits, axis_count)
			state, err := blend_state_make(vstore, coords, 0)
			if err == .None {
				dump_entries(d, private, state)
			} else {
				w(d, "  blend err %s\n", error_name(err))
			}
		}
	}
	if subrs, has_subrs := find_entry(private, Entry_Subrs_Offset); has_subrs {
		data: []u8
		ok: bool
		if o, add_ok := usize_checked_add(range.start, int(subrs)); add_ok {
			data, ok = table_from(table, o)
		}
		if ok {
			dump_index(d, fmt.tprintf("%s-subrs", label), data, is_cff2)
		} else {
			w(d, "index %s-subrs out of bounds\n", label)
		}
	}
}

// What a Top DICT points at: charstrings, charset, Private DICT, Font
// DICTs and FDSelect.
dump_top :: proc(
	d: ^Golden_Dump,
	label: string,
	table: []u8,
	top: []u8,
	is_cff2: bool,
	store: Maybe(Item_Variation_Store),
) {
	dump_dict(d, fmt.tprintf("%s-top", label), top)
	num_glyphs: u32
	has_num_glyphs := false
	if offset, found := find_entry(top, Entry_Charstrings_Offset); found {
		if data, ok := table_from(table, int(offset)); ok {
			dump_index(d, fmt.tprintf("%s-charstrings", label), data, is_cff2)
			if index, err := cff_index_make(data, is_cff2); err == .None {
				num_glyphs = cff_index_count(&index)
				has_num_glyphs = true
			}
		} else {
			w(d, "index %s-charstrings out of bounds\n", label)
		}
	}
	if !is_cff2 {
		charset_offset, has_charset_offset := find_entry(top, Entry_Charset)
		if has_charset_offset && has_num_glyphs {
			w(d, "charset %s offset=", label)
			write_usize(&d.text, int(charset_offset))
			nl(d)
			charset, ok := charset_make(Font_Data{table}, int(charset_offset), num_glyphs)
			dump_charset(d, charset, ok)
		}
	}
	dump_private(d, label, table, top, is_cff2, store)
	if offset, found := find_entry(top, Entry_Fd_Array_Offset); found {
		if data, ok := table_from(table, int(offset)); ok {
			dump_index(d, fmt.tprintf("%s-fdarray", label), data, is_cff2)
			if fds, err := cff_index_make(data, is_cff2); err == .None {
				for i in 0 ..< min(int(cff_index_count(&fds)), INDEX_LIMIT) {
					if fd, fd_ok := cff_index_get(&fds, i); fd_ok {
						fd_label := fmt.tprintf("%s-fd%d", label, i)
						dump_dict(d, fd_label, fd)
						dump_private(d, fd_label, table, fd, is_cff2, store)
					}
				}
			}
		} else {
			w(d, "index %s-fdarray out of bounds\n", label)
		}
	}
	if offset, found := find_entry(top, Entry_Fd_Select_Offset); found {
		w(d, "fdselect %s offset=", label)
		write_usize(&d.text, int(offset))
		nl(d)
		if data, ok := table_from(table, int(offset)); ok {
			dump_fd_select(d, data)
		} else {
			w(d, "  fdselect out of bounds\n")
		}
	}
}

// A `CFF ` table, read as `Cff::read` reads it.
walk_cff :: proc(d: ^Golden_Dump, label: string, table: []u8) {
	header, header_err := font_read_read(Cff_Header, Font_Data{table})
	if header_err != nil {
		w(d, "header %s read-err ", label)
		read_error_format(&d.text, header_err)
		nl(d)
		return
	}
	w(
		d,
		"header %s major=%d minor=%d hdr_size=%d off_size=%d padding=",
		label,
		cff_header_major(&header),
		cff_header_minor(&header),
		cff_header_hdr_size(&header),
		cff_header_off_size(&header),
	)
	write_hex(&d.text, cff_header__padding(&header))
	w(d, " trailing=%d min=%d\n", len(cff_header_trailing_data(&header)), cff_header_min_byte_range(&header).end)
	data := Font_Data{cff_header_trailing_data(&header)}
	top_dicts: V1_Index
	for name in ([?]string{"names", "top_dicts", "strings", "global_subrs"}) {
		dump_index(d, fmt.tprintf("%s-%s", label, name), data.bytes, false)
		index, err := font_read_read(V1_Index, data)
		if err != nil {
			return
		}
		if name == "top_dicts" {
			top_dicts = index
		}
		if name == "global_subrs" {
			break
		}
		size, size_ok := v1_index_size_in_bytes(&index)
		if !size_ok {
			w(d, "index %s-%s no size\n", label, name)
			return
		}
		next, split_ok := font_data_split_off(data, size)
		if !split_ok {
			w(d, "index %s-%s split out of bounds\n", label, name)
			return
		}
		data = next
	}
	for i in 0 ..< min(int(v1_index_count(&top_dicts)), INDEX_LIMIT) {
		if top, ok := v1_index_get(&top_dicts, i); ok {
			dump_top(d, fmt.tprintf("%s-cff%d", label, i), table, top, false, nil)
		}
	}
}

// A `CFF2` table, read as `Cff2::read` and `CffFontRef` read it.
walk_cff2 :: proc(d: ^Golden_Dump, label: string, table: []u8) {
	header, header_err := font_read_read(Cff2_Header, Font_Data{table})
	if header_err != nil {
		w(d, "header %s read-err ", label)
		read_error_format(&d.text, header_err)
		nl(d)
		return
	}
	w(
		d,
		"header %s major=%d minor=%d header_size=%d top_dict_length=%d padding=",
		label,
		cff2_header_major_version(&header),
		cff2_header_minor_version(&header),
		cff2_header_header_size(&header),
		cff2_header_top_dict_length(&header),
	)
	write_hex(&d.text, cff2_header__padding(&header))
	w(
		d,
		" top_dict=%d trailing=%d min=%d\n",
		len(cff2_header_top_dict_data(&header)),
		len(cff2_header_trailing_data(&header)),
		cff2_header_min_byte_range(&header).end,
	)
	dump_index(d, fmt.tprintf("%s-global_subrs", label), cff2_header_trailing_data(&header), true)
	top := cff2_header_top_dict_data(&header)
	store: Maybe(Item_Variation_Store)
	if offset, found := find_entry(top, Entry_Variation_Store_Offset); found {
		if store_offset, add_ok := usize_checked_add(int(offset), 2); add_ok {
			rest, _ := table_from(table, store_offset)
			if s, err := font_read_read(Item_Variation_Store, Font_Data{rest}); err == nil {
				store = s
			}
		}
		w(d, "vstore %s offset=", label)
		write_usize(&d.text, int(offset))
		w(d, " %s\n", "ok" if store != nil else "err")
	}
	if store_value, has_store := store.?; has_store {
		s := store_value
		count := int(item_variation_store_item_variation_data_count(&s))
		for ix in 0 ..= count {
			for bits in coord_bits {
				axis_count := axis_count_of(&s)
				coords := make([]font_types.F2_Dot14, axis_count, context.temp_allocator)
				slice.fill(coords, font_types.F2_Dot14(bits))
				dump_scalars(d, fmt.tprintf("scalars %s index=%d coords=%d", label, ix, bits), s, coords, u16(ix))
			}
		}
	}
	dump_top(d, fmt.tprintf("%s-cff2", label), table, top, true, store)
}

// `BlendState::new` at `store_index` and its scalars.
dump_scalars :: proc(
	d: ^Golden_Dump,
	head: string,
	store: Item_Variation_Store,
	coords: []font_types.F2_Dot14,
	store_index: u16,
) {
	w(d, "%s\n", head)
	state, err := blend_state_make(store, coords, store_index)
	if err != .None {
		w(d, "  err %s\n", error_name(err))
		return
	}
	region_count, _ := blend_state_region_count(&state)
	w(d, "  regions=%d", region_count)
	it, it_err := blend_state_scalars(&state)
	if it_err == .None {
		for scalar, scalar_err in blend_state_scalars_iter_next(&it) {
			if scalar_err == .None {
				w(d, " %08x", fixed_bits(scalar))
			} else {
				w(d, " err:%s", error_name(scalar_err))
			}
		}
	} else {
		w(d, " scalars-err:%s", error_name(it_err))
	}
	nl(d)
}

// The walk of every `CFF ` and `CFF2` table of the font file `data`;
// `any` is false when it has none.
dump_font :: proc(d: ^Golden_Dump, name: string, data: []u8) -> (has_any: bool) {
	file, file_err := file_make(data)
	if file_err != nil {
		return false
	}
	fonts := make([dynamic]Font_Ref, context.temp_allocator)
	it := file_fonts(&file)
	for font, err in file_fonts_next(&it) {
		if err == nil {
			append(&fonts, font)
		}
	}
	for &font, member in fonts {
		if table, ok := font_ref_table_data(&font, font_types.Tag{'C', 'F', 'F', ' '}); ok {
			has_any = true
			w(d, "font %s member %d CFF len=%d\n", name, member, len(table.bytes))
			walk_cff(d, fmt.tprintf("m%d", member), table.bytes)
		}
		if table, ok := font_ref_table_data(&font, font_types.Tag{'C', 'F', 'F', '2'}); ok {
			has_any = true
			w(d, "font %s member %d CFF2 len=%d\n", name, member, len(table.bytes))
			walk_cff2(d, fmt.tprintf("m%d", member), table.bytes)
		}
	}
	return
}

parse_hex :: proc(s: string) -> []u8 {
	out := make([]u8, len(s) / 2, context.temp_allocator)
	for i in 0 ..< len(out) {
		v, _ := strconv.parse_u64_of_base(s[2 * i:2 * i + 2], 16)
		out[i] = u8(v)
	}
	return out
}

parse_dec :: proc(s: string) -> i64 {
	v, _ := strconv.parse_i64_of_base(s, 10)
	return v
}

// The coordinates of a `blend` or `scalars` input: `-` for none, else
// F2Dot14 bits separated by commas.
parse_coords :: proc(s: string) -> []i16 {
	if s == "-" {
		return nil
	}
	parts := strings.split(s, ",", context.temp_allocator)
	out := make([]i16, len(parts), context.temp_allocator)
	for p, i in parts {
		out[i] = i16(parse_dec(p))
	}
	return out
}

write_coords :: proc(b: ^strings.Builder, coords: []i16) {
	if len(coords) == 0 {
		strings.write_byte(b, '-')
		return
	}
	for c, i in coords {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		fmt.sbprintf(b, "%d", c)
	}
}

f2_coords :: proc(coords: []i16) -> []font_types.F2_Dot14 {
	out := make([]font_types.F2_Dot14, len(coords), context.temp_allocator)
	for c, i in coords {
		out[i] = font_types.F2_Dot14(c)
	}
	return out
}

// Runs the `cases.txt` input line `line` (its first field `kind`),
// writing it and its results; false when the line is not an input.
run_case :: proc(t: ^testing.T, d: ^Golden_Dump, store: Item_Variation_Store, line: string) -> bool {
	fields := strings.split(line, " ", context.temp_allocator)
	// The walks of `header1` and `table2` cases write lines labelled `case`,
	// which are results.
	if len(fields) < 2 || strings.has_prefix(fields[1], "case") {
		return false
	}
	switch fields[0] {
	case "dict":
		data := parse_hex(fields[1])
		w(d, "dict ")
		write_hex(&d.text, data)
		nl(d)
		dump_tokens(d, data)
		dump_entries(d, data, nil)
	case "blend":
		store_index := u16(parse_dec(fields[1]))
		coords := parse_coords(fields[2])
		data := parse_hex(fields[3])
		w(d, "blend %d ", store_index)
		write_coords(&d.text, coords)
		strings.write_byte(&d.text, ' ')
		write_hex(&d.text, data)
		nl(d)
		state, err := blend_state_make(store, f2_coords(coords), store_index)
		if err == .None {
			dump_entries(d, data, state)
		} else {
			w(d, "  err %s\n", error_name(err))
		}
	case "scalars":
		store_index := u16(parse_dec(fields[1]))
		coords := parse_coords(fields[2])
		b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&b, "scalars %d ", store_index)
		write_coords(&b, coords)
		dump_scalars(d, strings.to_string(b), store, f2_coords(coords), store_index)
	case "index":
		is_cff2 := fields[1] == "2"
		data := parse_hex(fields[2])
		w(d, "index %d ", 2 if is_cff2 else 1)
		write_hex(&d.text, data)
		nl(d)
		dump_index(d, "case", data, is_cff2)
	case "charset":
		offset := int(parse_dec(fields[1]))
		num_glyphs := u32(parse_dec(fields[2]))
		data := parse_hex(fields[3])
		w(d, "charset %d %d ", offset, num_glyphs)
		write_hex(&d.text, data)
		nl(d)
		charset, ok := charset_make(Font_Data{data}, offset, num_glyphs)
		dump_charset(d, charset, ok)
	case "fdselect":
		data := parse_hex(fields[1])
		w(d, "fdselect ")
		write_hex(&d.text, data)
		nl(d)
		dump_fd_select(d, data)
	case "header1":
		data := parse_hex(fields[1])
		w(d, "header1 ")
		write_hex(&d.text, data)
		nl(d)
		walk_cff(d, "case", data)
	case "table2":
		data := parse_hex(fields[1])
		w(d, "table2 ")
		write_hex(&d.text, data)
		nl(d)
		walk_cff2(d, "case", data)
	case:
		return false
	}
	return true
}

read_golden_text :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (text: string, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return "", false
	}
	return string(bytes), true
}

// The synthesized DICTs, blends, scalars, INDEXes, charsets, FDSelects and
// tables of testdata/cff-01/cases.txt.
@(test)
port__ps__cff__cases_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	text, ok := read_golden_text(t, "cff-01/cases.txt")
	if !ok {
		return
	}
	defer delete(text)
	store, store_ok := example_ivs(t)
	if !store_ok {
		return
	}
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	rest := text
	inputs := 0
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, " ") {
			continue
		}
		if run_case(t, &d, store, line) {
			inputs += 1
		}
		free_all(context.temp_allocator)
	}
	testing.expect(t, inputs > 0)
	golden_expect(t, "cff-01/cases.txt", strings.to_string(d.text))
}

// The walks of the corpus fonts with a `CFF ` or `CFF2` table, listed in
// testdata/cff-01/fonts.txt; the other corpus fonts have neither.
@(test)
port__ps__cff__font_tables_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	index, ok := read_golden_text(t, "cff-01/fonts.txt")
	if !ok {
		return
	}
	defer delete(index)
	listed := make(map[string]bool, context.temp_allocator)
	rest := index
	for name in strings.split_lines_iterator(&rest) {
		listed[name] = true
	}
	checked := 0
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		defer delete(data)
		d := golden_dump_make()
		defer golden_dump_destroy(&d)
		has_cff := dump_font(&d, entry.name, data)
		if entry.name in listed {
			testing.expectf(t, has_cff, "%s: no CFF or CFF2 table", entry.name)
			golden_expect(t, fmt.tprintf("cff-01/%s.cff.txt", entry.name), strings.to_string(d.text))
			checked += 1
		} else {
			testing.expectf(t, !has_cff, "%s has a CFF or CFF2 table but no golden", entry.name)
		}
	}
	if checked < len(listed) {
		log.infof("checked %d of the %d fonts of fonts.txt; the others are not on this machine", checked, len(listed))
	}
	testing.expect(t, checked > 0)
}

// The walk of font-test-data's `NOTO_SERIF_DISPLAY_TRIMMED`.
@(test)
port__ps__cff__noto_serif_display_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := read_noto(t)
	if !ok {
		return
	}
	defer delete(data)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	testing.expect(t, dump_font(&d, "noto-serif-display-trimmed.ttf", data))
	golden_expect(t, "cff-01/noto-serif-display-trimmed.ttf.cff.txt", strings.to_string(d.text))
}
