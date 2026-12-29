#+test
package mln_third_party_read_fonts

// This file is not `#+private file`: model_font_test.odin uses `pfa_with_blend`
// and `ONE_AXIS`.
//
// The fonts are under testdata/type1-01/.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

@(private = "file")
Fixed :: font_types.Fixed

// ---- test data ----

// font_test_data::type1::NOTO_SERIF_REGULAR_SUBSET_PFA
@(private = "file")
NOTO_SERIF_REGULAR_SUBSET_PFA :: "type1-01/notoserif-regular.subset.pfa"
// font_test_data::type1::NOTO_SERIF_REGULAR_SUBSET_PFB
@(private = "file")
NOTO_SERIF_REGULAR_SUBSET_PFB :: "type1-01/notoserif-regular.subset.pfb"

// The bytes of `testdata/<rel>`, from `context.allocator`.
@(private = "file")
type1_test_read :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	bytes, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return bytes, true
}

@(private = "file")
type1_test_font :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (font: Type1_Font, ok: bool) {
	data := type1_test_read(t, rel, loc) or_return
	defer delete(data)
	err: Error
	font, err = type1_font_make(data)
	if !testing.expectf(t, err == .None, "Type1Font::new(%s): %v", rel, err, loc = loc) {
		return {}, false
	}
	return font, true
}

@(private = "file")
type1_test_bytes :: #force_inline proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(private = "file")
type1_test_maybe_eq :: proc(a, b: Maybe($T)) -> bool {
	av, a_ok := a.?
	bv, b_ok := b.?
	if a_ok != b_ok {
		return false
	}
	return !a_ok || av == bv
}

// ---- tests ----

@(test)
port__ps__type1__tests__pfb_tags :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Text segment tag
	{
		data := [6]u8{0x80, 0x01, 0x01, 0x02, 0x00, 0x00}
		tag, len_, ok := decode_pfb_tag(data[:], 0)
		testing.expect(t, ok)
		testing.expect_value(t, tag, PFB_TEXT_SEGMENT_TAG)
		testing.expect_value(t, len_, 513)
	}
	// Binary segment tag
	{
		data := [6]u8{0x80, 0x02, 0x01, 0x03, 0x00, 0x00}
		tag, len_, ok := decode_pfb_tag(data[:], 0)
		testing.expect(t, ok)
		testing.expect_value(t, tag, PFB_BINARY_SEGMENT_TAG)
		testing.expect_value(t, len_, 769)
	}
	// Invalid tag
	{
		data := [6]u8{}
		_, _, ok := decode_pfb_tag(data[:], 0)
		testing.expect(t, !ok)
	}
	// Not enough data
	{
		data := [5]u8{}
		_, _, ok := decode_pfb_tag(data[:], 0)
		testing.expect(t, !ok)
	}
}

@(test)
port__ps__type1__tests__pfb_segments :: proc(t: ^testing.T) {
	testkit.begin(t)
	segments: [4][dynamic]u8
	defer for &segment in segments {
		delete(segment)
	}
	for count, i in ([4]int{8, 10, 4, 255}) {
		for _ in 0 ..< count {
			append(&segments[i], u8(i + 1))
		}
	}
	// Write each segment to a buffer
	buf := make([dynamic]u8)
	defer delete(buf)
	for segment in segments {
		append(&buf, 0x80)
		append(&buf, 0x02)
		append(&buf, u8(len(segment)))
		append(&buf, 0, 0, 0)
		for b in segment {
			append(&buf, b)
		}
	}
	// Now parse and compare
	parsed_count := 0
	it := decode_pfb_binary_segments(buf[:])
	for expected in segments {
		parsed := decode_pfb_binary_segments_next(&it) or_break
		testing.expect(t, slice.equal(parsed, expected[:]))
		parsed_count += 1
	}
	testing.expect_value(t, parsed_count, len(segments))
}

@(test)
port__ps__type1__tests__hex_decode :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_hex_decode(
		t,
		"743F8413F3636CA85A9FFEFB50B4BB27",
		{116, 63, 132, 19, 243, 99, 108, 168, 90, 159, 254, 251, 80, 180, 187, 39},
	)
}

@(test)
port__ps__type1__tests__hex_decode_ignores_whitespace :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_hex_decode(
		t,
		"743F 8413F3636C\nA85A9FFEF\tB50B     4BB27",
		{116, 63, 132, 19, 243, 99, 108, 168, 90, 159, 254, 251, 80, 180, 187, 39},
	)
}

@(test)
port__ps__type1__tests__hex_decode_truncate :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_hex_decode(t, "743F.8413F3636CA85A9FFEFB50B4BB27", {116, 63})
}

@(test)
port__ps__type1__tests__hex_decode_odd_chars :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_hex_decode(t, "743", {116, 48})
}

@(private = "file")
check_hex_decode :: proc(t: ^testing.T, hex_: string, expected: []u8, loc := #caller_location) {
	decoded := make([dynamic]u8, context.temp_allocator)
	it := decode_hex(type1_test_bytes(hex_))
	for b in decode_hex_next(&it) {
		append(&decoded, b)
	}
	testing.expectf(t, slice.equal(decoded[:], expected), "%v != %v", decoded[:], expected, loc = loc)
}

@(test)
port__ps__type1__tests__decrypt_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	cipher := [16]u8{0x74, 0x3f, 0x84, 0x13, 0xf3, 0x63, 0x6c, 0xa8, 0x5a, 0x9f, 0xfe, 0xfb, 0x50, 0xb4, 0xbb, 0x27}
	plain := make([dynamic]u8, context.temp_allocator)
	it := decrypt(cipher[:], EEXEC_SEED)
	for b in decrypt_next(&it) {
		append(&plain, b)
	}
	// First 4 bytes are random garbage
	testing.expect_value(t, string(plain[4:]), "dup\n/Private")
}

@(test)
port__ps__type1__tests__find_eexec :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(t: ^testing.T, data: string, expected: Maybe(int), loc := #caller_location) {
		start, ok := find_eexec_data(transmute([]u8)data)
		actual: Maybe(int)
		if ok {
			actual = start
		}
		testing.expectf(t, type1_test_maybe_eq(actual, expected), "%v != %v", actual, expected, loc = loc)
	}
	// Just a space
	check(t, "dup\n/Private\ncurrentfile eexec *&&FW", 31)
	// Multiple spaces
	check(t, "dup\n/Private\ncurrentfile eexec     *&&FW", 35)
	// New lines
	check(t, "dup\n/Private\ncurrentfile eexec\n\n*&&FW", 32)
	// Only skip \r when it precedes \n
	check(t, "dup\n/Private\ncurrentfile eexec\r\n\r*&&FW", 32)
	// Skip eexec in comments and strings
	check(t, "% eexec in comment\n(eexec in string) currentfile eexec $$$$", 55)
	// No eexec
	check(t, "% eexec in comment\n(eexec in string) currentfile", nil)
}

@(test)
port__ps__type1__tests__read_pfb_raw_dicts :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := type1_test_read(t, NOTO_SERIF_REGULAR_SUBSET_PFB)
	if !ok {
		return
	}
	defer delete(data)
	dicts, dicts_ok := raw_dicts_make(data)
	if !testing.expect(t, dicts_ok) {
		return
	}
	defer raw_dicts_destroy(&dicts)
	check_noto_serif_base(t, dicts.base)
	check_noto_serif_private(t, dicts.private[:])
}

@(test)
port__ps__type1__tests__read_pfa_raw_dicts :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := type1_test_read(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer delete(data)
	dicts, dicts_ok := raw_dicts_make(data)
	if !testing.expect(t, dicts_ok) {
		return
	}
	defer raw_dicts_destroy(&dicts)
	check_noto_serif_base(t, dicts.base)
	check_noto_serif_private(t, dicts.private[:])
}

@(private = "file")
check_noto_serif_base :: proc(t: ^testing.T, base: []u8, loc := #caller_location) {
	EXPECTED_PREFIX :: `%!PS-AdobeFont-1.0: NotoSerif-Regular 2.007; ttfautohint (v1.8) -l 8 -r 50 -G 200 -x 14 -D latn -f none -a qsq -X ""
%%Title: NotoSerif-Regular
%Version: 2.007; ttfautohint (v1.8) -l 8 -r 50 -G 200 -x 14 -D latn -f none -a qsq -X ""
%%CreationDate: Tue Feb 10 16:07:25 2026
%%Creator: www-data
%Copyright: Copyright 2015-2021 Google LLC. All Rights Reserved.
% Generated by FontForge 20190801 (http://fontforge.sf.net/)
%%EndComments

10 dict begin
/FontType 1 def
/FontMatrix [0.001 0 0 0.001 0 0 ]readonly def
/FontName /NotoSerif-Regular def
/FontBBox {5 0 989 775 }readonly def
`
	// git will replace \r\n with \n in pfa files on windows so strip
	// \r out to ensure a robust comparison
	stripped := make([dynamic]u8, context.temp_allocator)
	for b in base {
		if b != '\r' {
			append(&stripped, b)
		}
	}
	testing.expect(t, strings.has_prefix(string(stripped[:]), EXPECTED_PREFIX), loc = loc)
}

@(private = "file")
check_noto_serif_private :: proc(t: ^testing.T, private_: []u8, loc := #caller_location) {
	EXPECTED_PREFIX :: `dup
/Private 8 dict dup begin
/RD{string currentfile exch readstring pop}executeonly def
/ND{noaccess def}executeonly def
/NP{noaccess put}executeonly def
/MinFeature{16 16}ND
/password 5839 def
/BlueValues [0 0 536 536 714 714 770 770 ]ND
/OtherSubrs`
	testing.expect(t, strings.has_prefix(string(private_), EXPECTED_PREFIX), loc = loc)
}

@(test)
port__ps__type1__tests__parse_ints :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_tokens(
		t,
		"% a comment\n20 -30 2#1011 10#-5 %another!\r 16#fC",
		{
			Type1_Token(i64(20)),
			Type1_Token(i64(-30)),
			Type1_Token(i64(11)),
			Type1_Token(i64(-5)),
			Type1_Token(i64(252)),
		},
	)
}

@(test)
port__ps__type1__tests__parse_num_to_int :: proc(t: ^testing.T) {
	testkit.begin(t)
	parser := Type1_Parser {
		data = type1_test_bytes("102 102.1 102.4 102.5 102.9 -102.1 -102.5 -102.9 8#146 16#66"),
	}
	for _ in 0 ..< 10 {
		value, ok := type1_parser_read_num_as_int(&parser)
		testing.expect(t, ok)
		testing.expect_value(t, abs(value), 102)
	}
	_, ok := type1_parser_next(&parser)
	testing.expect(t, !ok)
}

@(test)
port__ps__type1__tests__parse_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_tokens(
		t,
		"(string (nested) 1) % and a hex string:\n <DEAD BEEF>",
		{
			Type1_Token_Lit_String(type1_test_bytes("string (nested) 1")),
			Type1_Token_Hex_String(type1_test_bytes("DEAD BEEF")),
		},
	)
}

@(test)
port__ps__type1__tests__font_info_strings_use_utf8_then_latin1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parser := Type1_Parser {
		data = type1_test_bytes("(Caf\xc3\xa9) (Caf\xe9) /Caf\xe9"),
	}
	for _ in 0 ..< 3 {
		value, ok := type1_parser_read_string(&parser, context.temp_allocator)
		testing.expect(t, ok)
		testing.expect_value(t, value, "Café")
	}
}

@(private = "file")
Type1_Test_Code_Name :: struct {
	code: i64,
	name: string,
}

// Records each `(code, name)` an encoding reader reports, the names
// cloned with the temp allocator.
@(private = "file")
type1_test_push_code_name :: proc(code: i64, name: string, names: ^[dynamic]Type1_Test_Code_Name) {
	append(names, Type1_Test_Code_Name{code, strings.clone(name, context.temp_allocator)})
}

@(test)
port__ps__type1__tests__latin1_glyph_and_encoding_names_match :: proc(t: ^testing.T) {
	testkit.begin(t)
	charstrings := charstrings_default()
	defer charstrings_destroy(&charstrings)
	charstrings_push(&charstrings, type1_test_bytes("Caf\xe9"), nil, -1)
	name, name_ok := charstrings_name(&charstrings, 0)
	testing.expect(t, name_ok)
	testing.expect_value(t, name, "Café")
	index, index_ok := charstrings_index_for_name(&charstrings, "Café")
	testing.expect(t, index_ok)
	testing.expect_value(t, index, 0)

	dense := Type1_Parser {
		data = type1_test_bytes("[/Caf\xe9]"),
	}
	dense_names := make([dynamic]Type1_Test_Code_Name, context.temp_allocator)
	testing.expect(t, type1_parser_read_dense_encoding(&dense, type1_test_push_code_name, &dense_names))
	testing.expect(t, slice.equal(dense_names[:], []Type1_Test_Code_Name{{0, "Café"}}))

	sparse := Type1_Parser {
		data = type1_test_bytes("65 /Caf\xe9 def"),
	}
	sparse_names := make([dynamic]Type1_Test_Code_Name, context.temp_allocator)
	testing.expect(t, type1_parser_read_sparse_encoding(&sparse, type1_test_push_code_name, &sparse_names))
	testing.expect(t, slice.equal(sparse_names[:], []Type1_Test_Code_Name{{65, "Café"}}))
}

@(test)
port__ps__type1__tests__parse_unterminated_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_tokens(t, "(string (nested) 1", {})
	check_tokens(t, "<DEAD BEEF", {})
}

@(test)
port__ps__type1__tests__parse_procs :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_tokens(
		t,
		"{a {nested 20 % comment\n} proc } % and a\n {simple proc}",
		{
			Type1_Token_Proc(type1_test_bytes("a {nested 20 % comment\n} proc ")),
			Type1_Token_Proc(type1_test_bytes("simple proc")),
		},
	)
}

@(test)
port__ps__type1__tests__parse_procs_with_string_containing_unbalanced_braces :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_tokens(
		t,
		"{a proc with (string {with braces}} {) }",
		{Type1_Token_Proc(type1_test_bytes("a proc with (string {with braces}} {) "))},
	)
}

@(test)
port__ps__type1__tests__parse_proc_with_single_int :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_tokens(
		t,
		"dup 3 {3} executeonly put",
		{
			Type1_Token_Raw(type1_test_bytes("dup")),
			Type1_Token(i64(3)),
			Type1_Token_Proc(type1_test_bytes("3")),
			Type1_Token_Raw(type1_test_bytes("executeonly")),
			Type1_Token_Raw(type1_test_bytes("put")),
		},
	)
}

@(test)
port__ps__type1__tests__parse_unterminated_procs :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_tokens(t, "{a {nested 20} proc", {})
}

@(test)
port__ps__type1__tests__parse_aggregate_tokens_without_whitespace :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_tokens(
		t,
		"{(string)}3(string1)(string2)",
		{
			Type1_Token_Proc(type1_test_bytes("(string)")),
			Type1_Token(i64(3)),
			Type1_Token_Lit_String(type1_test_bytes("string1")),
			Type1_Token_Lit_String(type1_test_bytes("string2")),
		},
	)
}

@(test)
port__ps__type1__tests__parse_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_tokens(
		t,
		"/FontMatrix\r %comment\n /CharStrings",
		{Type1_Token_Name(type1_test_bytes("FontMatrix")), Type1_Token_Name(type1_test_bytes("CharStrings"))},
	)
}

@(test)
port__ps__type1__tests__parse_binary_blobs :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_tokens(
		t,
		"/.notdef 4 RD abcd \n5 11\n \t-| a83jnshf7 3 ",
		{
			// simulates a charstring: name followed by data
			Type1_Token_Name(type1_test_bytes(".notdef")),
			Type1_Token_Binary(type1_test_bytes("abcd")),
			// simulates a subr: index followed by data
			Type1_Token(i64(5)),
			Type1_Token_Binary(type1_test_bytes("a83jnshf7 3")),
		},
	)
}

@(test)
port__ps__type1__tests__parse_base_dict_prefix :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := type1_test_read(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer delete(data)
	dicts, dicts_ok := raw_dicts_make(data)
	if !testing.expect(t, dicts_ok) {
		return
	}
	defer raw_dicts_destroy(&dicts)
	ts := parse_to_tokens(dicts.base)
	expected := []Type1_Token {
		Type1_Token(i64(10)),
		Type1_Token_Raw(type1_test_bytes("dict")),
		Type1_Token_Raw(type1_test_bytes("begin")),
		Type1_Token_Name(type1_test_bytes("FontType")),
		Type1_Token(i64(1)),
		Type1_Token_Raw(type1_test_bytes("def")),
		Type1_Token_Name(type1_test_bytes("FontMatrix")),
		Type1_Token_Raw(type1_test_bytes("[")),
		Type1_Token_Raw(type1_test_bytes("0.001")),
		Type1_Token(i64(0)),
		Type1_Token(i64(0)),
		Type1_Token_Raw(type1_test_bytes("0.001")),
		Type1_Token(i64(0)),
		Type1_Token(i64(0)),
		Type1_Token_Raw(type1_test_bytes("]")),
		Type1_Token_Raw(type1_test_bytes("readonly")),
		Type1_Token_Raw(type1_test_bytes("def")),
		Type1_Token_Name(type1_test_bytes("FontName")),
		Type1_Token_Name(type1_test_bytes("NotoSerif-Regular")),
	}
	if !testing.expect(t, len(ts) >= 19) {
		return
	}
	expect_tokens(t, ts[:19], expected)
}

@(private = "file")
check_tokens :: proc(t: ^testing.T, source: string, expected: []Type1_Token, loc := #caller_location) {
	ts := parse_to_tokens(transmute([]u8)source)
	expect_tokens(t, ts, expected, loc)
}

@(private = "file")
expect_tokens :: proc(t: ^testing.T, actual, expected: []Type1_Token, loc := #caller_location) {
	equal := len(actual) == len(expected)
	for i in 0 ..< min(len(actual), len(expected)) {
		equal &&= type1_token_equal(actual[i], expected[i])
	}
	testing.expectf(t, equal, "%v != %v", actual, expected, loc = loc)
}

// The tokens of `data`, in a slice from the temp allocator.
@(private = "file")
parse_to_tokens :: proc(data: []u8) -> []Type1_Token {
	tokens := make([dynamic]Type1_Token, context.temp_allocator)
	parser := Type1_Parser {
		data = data,
	}
	for token in type1_parser_next(&parser) {
		append(&tokens, token)
	}
	return tokens[:]
}

@(test)
port__ps__type1__tests__parse_fixed :: proc(t: ^testing.T) {
	testkit.begin(t)
	check :: proc(t: ^testing.T, bytes_: string, power_ten: i32, expected: f64, loc := #caller_location) {
		value, ok := decode_fixed(transmute([]u8)bytes_, power_ten)
		testing.expect(t, ok, loc = loc)
		testing.expect_value(t, value, font_types.fixed_from_f64(expected), loc = loc)
	}
	// Direct conversions (power_ten = 0)
	check(t, "42.5", 0, 42.5)
	check(t, "0.0015", 0, 0.001495361328125)
	check(t, "425.000e-1", 0, 42.5)
	check(t, "1.5e-3", 0, 0.001495361328125)
	// Scaled by 1000 (power_ten = 3)
	check(t, "1.5", 3, 1500.0)
	check(t, "0.001", 3, 1.0)
	check(t, "15000e-4", 3, 1500.0)
	check(t, "1.000e-3", 3, 1.0)
}

@(test)
port__ps__type1__tests__parse_fixed_double_sign :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Only a single sign is allowed; FreeType reads these as zero
	for source in ([?]string{"--100", "--1.5", "+-5", "-+5", "--32768", "--30000e1"}) {
		value, ok := decode_fixed(type1_test_bytes(source), 0)
		testing.expectf(t, ok && value == font_types.FIXED_ZERO, "%s: %v %v", source, value, ok)
	}
	value, ok := decode_fixed(type1_test_bytes("--32768"), 3)
	testing.expect(t, ok)
	testing.expect_value(t, value, font_types.FIXED_ZERO)
}

@(test)
port__ps__type1__tests__font_bbox_double_sign :: proc(t: ^testing.T) {
	testkit.begin(t)
	source, source_ok := type1_test_read(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !source_ok {
		return
	}
	defer delete(source)
	BBOX :: "{5 0 989 775 }"
	pos := strings.index(string(source), BBOX)
	if !testing.expect(t, pos >= 0) {
		return
	}
	data := slice.concatenate([][]u8{source[:pos], type1_test_bytes("{5 --32768 989 775 }"), source[pos + len(BBOX):]})
	defer delete(data)
	font, err := type1_font_make(data)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	defer type1_font_destroy(&font)
	testing.expect_value(t, font.bbox.y_min, font_types.FIXED_ZERO)
}

@(test)
port__ps__type1__tests__parse_font_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Standard matrix for 1000 upem
	{
		parser := Type1_Parser {
			data = type1_test_bytes("[0.001 0 0 0.001 0 0]"),
		}
		value, ok := type1_parser_read_font_matrix(&parser)
		testing.expect(t, ok)
		testing.expect_value(t, value.matrix_, font_types.matrix_identity(Fixed))
	}
	// Matrix with a stretch along the x axis and a small
	// offset
	{
		parser := Type1_Parser {
			data = type1_test_bytes("[0.002 0 0 0.001 1 2e1]"),
		}
		value, ok := type1_parser_read_font_matrix(&parser)
		testing.expect(t, ok)
		testing.expect_value(
			t,
			value.matrix_,
			font_types.matrix_from_elements(
				[6]Fixed {
					font_types.fixed_from_i32(2),
					font_types.FIXED_ZERO,
					font_types.FIXED_ZERO,
					font_types.FIXED_ONE,
					font_types.Fixed(1000),
					font_types.Fixed(20000),
				},
			),
		)
	}
	// Matrix with modified upem
	{
		parser := Type1_Parser {
			data = type1_test_bytes("[0.001 0 0 0.0005 0.0 0.0]"),
		}
		value, ok := type1_parser_read_font_matrix(&parser)
		testing.expect(t, ok)
		testing.expect_value(
			t,
			value,
			Scaled_Font_Matrix {
				matrix_ = font_types.matrix_from_elements(
					[6]Fixed {
						font_types.fixed_from_i32(2),
						font_types.FIXED_ZERO,
						font_types.FIXED_ZERO,
						font_types.FIXED_ONE,
						font_types.fixed_from_i32(0),
						font_types.fixed_from_i32(0),
					},
				),
				scale = 2000,
			},
		)
	}
}

@(test)
port__ps__type1__tests__parse_subrs :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := type1_test_read(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer delete(data)
	dicts, dicts_ok := raw_dicts_make(data)
	if !testing.expect(t, dicts_ok) {
		return
	}
	defer raw_dicts_destroy(&dicts)
	parser := Type1_Parser {
		data = dicts.private[:],
	}
	subrs: Subrs
	subrs_ok := false
	for token in type1_parser_next(&parser) {
		if name, is_name := token.(Type1_Token_Name); is_name && string(name) == "Subrs" {
			subrs, subrs_ok = type1_parser_read_subrs(&parser, 4)
			break
		}
	}
	if !testing.expect(t, subrs_ok) {
		return
	}
	defer subrs_destroy(&subrs)
	// The decrypted subroutines extracted from FreeType
	expected_subrs := [5][]u8 {
		{142, 139, 12, 16, 12, 17, 12, 17, 12, 33, 11},
		{139, 140, 12, 16, 11},
		{139, 141, 12, 16, 11},
		{11},
		{140, 142, 12, 16, 12, 17, 10, 11},
	}
	testing.expect_value(t, len(subrs.index), len(expected_subrs))
	testing.expect(t, subrs.is_dense)
	// These subrs are densely allocated but check binary search mode
	// as well
	for is_dense in ([2]bool{true, false}) {
		subrs.is_dense = is_dense
		for expected, idx in expected_subrs {
			subr, subr_ok := subrs_get(&subrs, u32(idx))
			testing.expect(t, subr_ok)
			testing.expect(t, slice.equal(subr, expected))
		}
	}
}

@(test)
port__ps__type1__tests__parse_empty_array_subrs :: proc(t: ^testing.T) {
	testkit.begin(t)
	parser := Type1_Parser {
		data = type1_test_bytes("[ ]"),
	}
	subrs, ok := type1_parser_read_subrs(&parser, 4)
	if !testing.expect(t, ok) {
		return
	}
	defer subrs_destroy(&subrs)
	testing.expect(t, len(subrs.data) == 0)
	testing.expect(t, len(subrs.index) == 0)
}

@(test)
port__ps__type1__tests__parse_empty_subrs :: proc(t: ^testing.T) {
	testkit.begin(t)
	parser := Type1_Parser {
		data = type1_test_bytes(" 0 array\nND\n"),
	}
	subrs, ok := type1_parser_read_subrs(&parser, 4)
	if !testing.expect(t, ok) {
		return
	}
	defer subrs_destroy(&subrs)
	testing.expect(t, len(subrs.data) == 0)
	testing.expect(t, len(subrs.index) == 0)
}

@(test)
port__ps__type1__tests__parse_malformed_subrs :: proc(t: ^testing.T) {
	testkit.begin(t)
	parser := Type1_Parser {
		data = type1_test_bytes(" 20 \nND\n"),
	}
	subrs, ok := type1_parser_read_subrs(&parser, 4)
	defer subrs_destroy(&subrs)
	testing.expect(t, !ok)
}

@(test)
port__ps__type1__tests__parse_subrs_duplicate_def :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Two definitions of subrs.. we want to keep the first
	// one which has two entries at 5 and 42
	private_ := "/Subrs 2 array dup 5 2 RD nd NP dup 42 2 RD ab NP ND\n/Subrs 1 array dup 0 2 RD xy NP ND /CharStrings 0"
	font, ok := type1_font_from_dicts(nil, type1_test_bytes(private_))
	if !testing.expect(t, ok) {
		return
	}
	defer type1_font_destroy(&font)
	if !testing.expect_value(t, len(font.subfonts[0].subrs.index), 2) {
		return
	}
	testing.expect_value(t, font.subfonts[0].subrs.index[0].number, 5)
	testing.expect_value(t, font.subfonts[0].subrs.index[1].number, 42)
}

@(test)
port__ps__type1__tests__parse_charstrings :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := type1_test_read(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer delete(data)
	dicts, dicts_ok := raw_dicts_make(data)
	if !testing.expect(t, dicts_ok) {
		return
	}
	defer raw_dicts_destroy(&dicts)
	parser := Type1_Parser {
		data = dicts.private[:],
	}
	charstrings: Charstrings
	charstrings_ok := false
	for token in type1_parser_next(&parser) {
		if name, is_name := token.(Type1_Token_Name); is_name && string(name) == "CharStrings" {
			charstrings, charstrings_ok = type1_parser_read_charstrings(&parser, 4)
			break
		}
	}
	if !testing.expect(t, charstrings_ok) {
		return
	}
	defer charstrings_destroy(&charstrings)
	testing.expect_value(t, charstrings_num_glyphs(&charstrings), 9)
	testing.expect(t, charstrings.orig_notdef_index == nil)
	expected_names := [?]string{".notdef", "H", "f", "i", "x", "f_f.liga", "f_f_i.liga", "f_i.liga", "H.c2sc"}
	names := make([dynamic]string, context.temp_allocator)
	for idx in 0 ..< charstrings_num_glyphs(&charstrings) {
		name, name_ok := charstrings_name(&charstrings, idx)
		testing.expect(t, name_ok)
		append(&names, name)
	}
	testing.expect(t, slice.equal(names[:], expected_names[:]))
	// Prefix (up to 8 bytes), extracted from FreeType
	expected_charstrings_prefix := [9][]u8 {
		{139, 248, 236, 13, 14},
		{177, 249, 173, 13, 139, 4, 247, 183},
		{166, 248, 5, 13, 139, 4, 247, 201},
		{162, 247, 212, 13, 247, 30, 249, 16},
		{144, 248, 214, 13, 139, 4, 247, 130},
		{166, 249, 88, 13, 139, 4, 247, 181},
		{166, 250, 126, 13, 139, 4, 247, 181},
		{166, 249, 43, 13, 139, 4, 247, 181},
		{180, 249, 60, 13, 139, 4, 247, 141},
	}
	for expected, idx in expected_charstrings_prefix {
		charstring, charstring_ok := charstrings_get(&charstrings, u32(idx))
		testing.expect(t, charstring_ok)
		testing.expect(t, len(charstring) >= len(expected) && slice.equal(charstring[:len(expected)], expected))
	}
}

@(test)
port__ps__type1__tests__parse_charstrings_duplicate_def :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Two definitions of charstrings.. we want to keep the first
	// one which has three glyphs: .notdef, H and I
	private_ := "/CharStrings 2 /.notdef 2 RD nd ND /H 2 RD ab ND /I 2 RD cd ND def\n/CharStrings 1 /B 2 RD xy ND def"
	font, ok := type1_font_from_dicts(nil, type1_test_bytes(private_))
	if !testing.expect(t, ok) {
		return
	}
	defer type1_font_destroy(&font)
	testing.expect_value(t, type1_font_num_glyphs(&font), 3)
	for expected, idx in ([3]string{".notdef", "H", "I"}) {
		name, name_ok := charstrings_name(&font.charstrings, u32(idx))
		testing.expect(t, name_ok)
		testing.expect_value(t, name, expected)
	}
}

@(test)
port__ps__type1__tests__parse_charstrings_missing_notdef :: proc(t: ^testing.T) {
	testkit.begin(t)
	parser := Type1_Parser {
		data = type1_test_bytes("1 /H 2 RD ab ND /B 2 RD xy ND"),
	}
	charstrings, ok := type1_parser_read_charstrings(&parser, -1)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, charstrings_num_glyphs(&charstrings), 3)
	testing.expect(t, type1_test_maybe_eq(charstrings.orig_notdef_index, 2))
	expected_glyphs := [?]Type1_Test_Glyph {
		{".notdef", notdef_glyph[:]},
		{"B", type1_test_bytes("xy")},
		{"H", type1_test_bytes("ab")},
	}
	check_charstrings(t, &charstrings, expected_glyphs[:])
	font := type1_font_empty()
	defer type1_font_destroy(&font)
	charstrings_destroy(&font.charstrings)
	font.charstrings = charstrings
	testing.expect_value(t, type1_font_remapped_gid(&font, font_types.Glyph_Id(0)), font_types.Glyph_Id(2))
	testing.expect_value(t, type1_font_remapped_gid(&font, font_types.Glyph_Id(1)), font_types.Glyph_Id(1))
	testing.expect_value(t, type1_font_remapped_gid(&font, font_types.Glyph_Id(2)), font_types.Glyph_Id(0))
}

@(test)
port__ps__type1__tests__parse_charstrings_notdef_moved :: proc(t: ^testing.T) {
	testkit.begin(t)
	parser := Type1_Parser {
		data = type1_test_bytes("1 /H 2 RD ab ND /.notdef 2 RD nd ND /B 2 RD xy ND"),
	}
	charstrings, ok := type1_parser_read_charstrings(&parser, -1)
	if !testing.expect(t, ok) {
		return
	}
	testing.expect_value(t, charstrings_num_glyphs(&charstrings), 3)
	testing.expect(t, type1_test_maybe_eq(charstrings.orig_notdef_index, 1))
	expected_glyphs := [?]Type1_Test_Glyph {
		{".notdef", type1_test_bytes("nd")},
		{"H", type1_test_bytes("ab")},
		{"B", type1_test_bytes("xy")},
	}
	check_charstrings(t, &charstrings, expected_glyphs[:])
	font := type1_font_empty()
	defer type1_font_destroy(&font)
	charstrings_destroy(&font.charstrings)
	font.charstrings = charstrings
	testing.expect_value(t, type1_font_remapped_gid(&font, font_types.Glyph_Id(0)), font_types.Glyph_Id(1))
	testing.expect_value(t, type1_font_remapped_gid(&font, font_types.Glyph_Id(1)), font_types.Glyph_Id(0))
	testing.expect_value(t, type1_font_remapped_gid(&font, font_types.Glyph_Id(2)), font_types.Glyph_Id(2))
}

@(private = "file")
Type1_Test_Glyph :: struct {
	name: string,
	data: []u8,
}

@(private = "file")
check_charstrings :: proc(
	t: ^testing.T,
	charstrings: ^Charstrings,
	expected_glyphs: []Type1_Test_Glyph,
	loc := #caller_location,
) {
	for expected, idx in expected_glyphs {
		name, name_ok := charstrings_name(charstrings, u32(idx))
		data, data_ok := charstrings_get(charstrings, u32(idx))
		testing.expect(t, name_ok && data_ok, loc = loc)
		testing.expectf(
			t,
			name == expected.name && slice.equal(data, expected.data),
			"(%s, %v) != (%s, %v)",
			name,
			data,
			expected.name,
			expected.data,
			loc = loc,
		)
	}
}

@(test)
port__ps__type1__tests__parse_weight_vector :: proc(t: ^testing.T) {
	testkit.begin(t)
	parser := Type1_Parser {
		data = type1_test_bytes("[0 0.125, 1.25 -0.87]"),
	}
	weights, ok := type1_parser_read_weight_vector(&parser)
	if !testing.expect(t, ok) {
		return
	}
	defer delete(weights)
	floats := make([dynamic]f32, context.temp_allocator)
	for w in weights {
		append(&floats, font_types.fixed_to_f32(w))
	}
	testing.expect(t, slice.equal(floats[:], []f32{0.0, 0.125, 1.25, -0.8699951}))
}

@(test)
port__ps__type1__tests__parse_type1_font_pfb :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := type1_test_font(t, NOTO_SERIF_REGULAR_SUBSET_PFB)
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	check_type1_font(t, &font)
}

@(test)
port__ps__type1__tests__parse_type1_font_pfa :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := type1_test_font(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	check_type1_font(t, &font)
}

@(private = "file")
check_type1_font :: proc(t: ^testing.T, font: ^Type1_Font, loc := #caller_location) {
	expect_str :: proc(t: ^testing.T, actual: Maybe(string), expected: string, loc: runtime.Source_Code_Location) {
		testing.expectf(t, type1_test_maybe_eq(actual, expected), "%v != %v", actual, expected, loc = loc)
	}
	expect_str(t, font.name, "NotoSerif-Regular", loc)
	expect_str(
		t,
		font.version,
		"2.007; ttfautohint (v1.8) -l 8 -r 50 -G 200 -x 14 -D latn -f none -a qsq -X \"\"",
		loc,
	)
	expect_str(t, font.notice, "Copyright 2015-2021 Google LLC. All Rights Reserved.", loc)
	expect_str(t, font.full_name, "Noto Serif Regular", loc)
	expect_str(t, font.family_name, "Noto Serif", loc)
	expect_str(t, font.weight, "Book", loc)
	testing.expect_value(t, font.italic_angle, 0, loc = loc)
	testing.expect(t, !font.is_fixed_pitch, loc = loc)
	testing.expect_value(t, font.underline_position, -125, loc = loc)
	testing.expect_value(t, font.underline_thickness, 50, loc = loc)
	testing.expect_value(
		t,
		font.bbox,
		font_types.Bounding_Box(Fixed) {
			x_min = font_types.fixed_from_i32(5),
			y_min = font_types.FIXED_ZERO,
			x_max = font_types.fixed_from_i32(989),
			y_max = font_types.fixed_from_i32(775),
		},
		loc = loc,
	)
	testing.expect_value(t, type1_font_num_glyphs(font), 9, loc = loc)
	testing.expect_value(t, len(font.subfonts[0].subrs.index), 5, loc = loc)
	testing.expect_value(t, font.upem, 1000, loc = loc)
	testing.expect_value(t, type1_font_subfont(font, 0).matrix_, font_types.matrix_identity(Fixed), loc = loc)
	testing.expect_value(t, len(font.subfonts), 1, loc = loc)
	names := make([dynamic]string, context.temp_allocator)
	it := type1_font_glyph_names(font)
	for len(names) < 4 {
		_, name, ok := type1_font_glyph_names_next(&it)
		if !ok {
			break
		}
		append(&names, name)
	}
	testing.expect(t, slice.equal(names[:], []string{".notdef", "H", "f", "i"}), loc = loc)
}

@(test)
port__ps__type1__tests__parses_lowercase_is_fixed_pitch :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := type1_test_read(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer delete(data)
	dicts, dicts_ok := raw_dicts_make(data)
	if !testing.expect(t, dicts_ok) {
		return
	}
	defer raw_dicts_destroy(&dicts)
	base := slice.clone_to_dynamic(dicts.base)
	defer delete(base)
	append(&base, ..type1_test_bytes("\n/isFixedPitch true def\n"))
	font, font_ok := type1_font_from_dicts(base[:], dicts.private[:])
	if !testing.expect(t, font_ok) {
		return
	}
	defer type1_font_destroy(&font)
	testing.expect(t, font.is_fixed_pitch)
}

@(test)
port__ps__type1__tests__parse_encoding :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := type1_test_font(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	encoding, has := font.encoding.?
	predefined, is_predefined := encoding.(Predefined_Encoding)
	testing.expect(t, has && is_predefined && predefined == .Standard)
}

@(test)
port__ps__type1__tests__parse_known_encodings :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		blob:     string,
		encoding: Predefined_Encoding,
	}
	for c in ([3]Case{{"StandardEncoding", .Standard}, {"ExpertEncoding", .Expert}, {"ISOLatin1Encoding", .Iso_Latin1}}) {
		charstrings := charstrings_default()
		defer charstrings_destroy(&charstrings)
		parser := Type1_Parser {
			data = transmute([]u8)c.blob,
		}
		encoding, ok := type1_parser_read_encoding(&parser, &charstrings)
		defer raw_encoding_destroy(&encoding)
		testing.expect(t, ok)
		testing.expectf(t, raw_encoding_equal(encoding, c.encoding), "%v != %v", encoding, c.encoding)
	}
}

@(private = "file")
type1_test_set_name :: proc(idx: i64, name: string, names: ^[256]string) {
	names[idx] = strings.clone(name, context.temp_allocator)
}

@(test)
port__ps__type1__tests__parse_custom_dense_encoding :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_: [256]string
	for &entry in map_ {
		entry = ".notdef"
	}
	parser := Type1_Parser {
		data = type1_test_bytes("[/.notdef /A /b /.notdef /comma /at]"),
	}
	type1_parser_read_dense_encoding(&parser, type1_test_set_name, &map_)
	for entry, ch in map_ {
		expected := ".notdef"
		switch ch {
		case 1:
			expected = "A"
		case 2:
			expected = "b"
		case 4:
			expected = "comma"
		case 5:
			expected = "at"
		}
		testing.expect_value(t, entry, expected)
	}
}

@(test)
port__ps__type1__tests__parse_custom_sparse_encoding :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_: [256]string
	for &entry in map_ {
		entry = ".notdef"
	}
	parser := Type1_Parser {
		data = type1_test_bytes(CUSTOM_SPARSE_ENCODING),
	}
	type1_parser_read_sparse_encoding(&parser, type1_test_set_name, &map_)
	for entry, ch in map_ {
		expected := ".notdef"
		switch ch {
		case 66:
			expected = "B"
		case 97:
			expected = "a"
		case 64:
			expected = "at"
		case 44:
			expected = "comma"
		case 56:
			expected = "eight"
		}
		testing.expect_value(t, entry, expected)
	}
}

@(private = "file")
CUSTOM_SPARSE_ENCODING :: "\n        array\n        0 1 255 {1 index exch /.notdef put} for\n        dup 66 /B put\n        dup 97 /a put\n        dup 64 /at put\n        dup 44 /comma put\n        dup 56 /eight put\n        readonly def    \n    "

@(test)
port__ps__type1__tests__eval_charstrings :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := type1_test_font(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	expected_eval_prefix := [?]string {
		"M38,0 L329,0 L329,42 L316,42 C293,42 274,46 258,54 C242,63 234,83 234,114",
		"M27,0 L336,0 L336,42 L298,42 C275,42 256,46 240,54 C224,63 216,83 216,114",
		"M161,636 C176,636 190,641 201,650 C212,659 218,675 218,698 C218,721 212,738 201,746",
		"M5,0 L243,0 L243,42 L240,42 C218,42 202,44 192,50 C183,54 178,62 178,73",
		"M27,0 L316,0 L316,42 L298,42 C275,42 256,46 240,54 C224,63 216,83 216,114",
		"M27,0 L316,0 L316,42 L298,42 C275,42 256,46 240,54 C224,63 216,83 216,114",
		"M27,0 L316,0 L316,42 L298,42 C275,42 256,46 240,54 C224,63 216,83 216,114",
		"M41,0 L290,0 L290,42 L269,42 C254,42 240,45 229,52 C218,58 212,73 212,98",
	}
	// -1 to ignore the .notdef glyph
	testing.expect_value(t, int(type1_font_num_glyphs(&font)) - 1, len(expected_eval_prefix))
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	for expected_prefix, i in expected_eval_prefix {
		gid := u32(i + 1)
		if gid >= type1_font_num_glyphs(&font) {
			break
		}
		clear(&commands.commands)
		_, err := type1_font_evaluate_charstring(&font, font_types.Glyph_Id(gid), &commands.command_sink)
		testing.expect_value(t, err, Error.None)
		svg := capture_command_sink_to_svg(&commands, context.temp_allocator)
		testing.expectf(t, strings.has_prefix(svg, expected_prefix), "%s does not start with %s", svg, expected_prefix)
	}
}

@(test)
port__ps__type1__tests__eval_charstring_widths :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := type1_test_font(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	expected_widths := [?]f32{600.0, 793.0, 369.0, 320.0, 578.0, 708.0, 1002.0, 663.0, 680.0}
	commands := capture_command_sink_default()
	defer capture_command_sink_destroy(&commands)
	widths := make([dynamic]f32, context.temp_allocator)
	for gid in 0 ..< type1_font_num_glyphs(&font) {
		clear(&commands.commands)
		width, err := type1_font_evaluate_charstring(&font, font_types.Glyph_Id(gid), &commands.command_sink)
		w, has := width.?
		if !testing.expect(t, err == .None && has) {
			return
		}
		append(&widths, font_types.fixed_to_f32(w))
	}
	testing.expect(t, slice.equal(widths[:], expected_widths[:]))
}

@(test)
port__ps__type1__tests__csctx_seac_components :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := type1_test_font(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	// Standard encoding for 'x' and 'i'
	x_code :: 120
	i_code :: 105
	components, err := charstring_context_seac_components(&font.charstring_context, x_code, i_code)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	x_data, i_data := components[0], components[1]
	name_to_gid :: proc(font: ^Type1_Font, name: string) -> (gid: u32, ok: bool) {
		it := type1_font_glyph_names(font)
		for g, gname in type1_font_glyph_names_next(&it) {
			if name == gname {
				return u32(g), true
			}
		}
		return
	}
	x_gid, x_ok := name_to_gid(&font, "x")
	i_gid, i_ok := name_to_gid(&font, "i")
	if !testing.expect(t, x_ok && i_ok) {
		return
	}
	x_expected, _ := charstrings_get(&font.charstrings, x_gid)
	i_expected, _ := charstrings_get(&font.charstrings, i_gid)
	testing.expect(t, slice.equal(x_data, x_expected))
	testing.expect(t, slice.equal(i_data, i_expected))
}

@(test)
port__ps__type1__tests__csctx_subrs :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := type1_test_font(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	testing.expect(t, len(font.subfonts[0].subrs.index) != 0)
	for subr_idx in 0 ..< len(font.subfonts[0].subrs.index) {
		expected, expected_ok := subrs_get(&font.subfonts[0].subrs, u32(subr_idx))
		actual, err := charstring_context_subr(&font.charstring_context, i32(subr_idx))
		testing.expect(t, expected_ok)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, slice.equal(expected, actual))
	}
}

@(test)
port__ps__type1__tests__encoding_mapping :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := type1_test_font(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	encoding, has := type1_font_encoding(&font)
	if !testing.expect(t, has) {
		return
	}
	Expected :: struct {
		code: u8,
		gid:  u32,
		name: string,
	}
	expected := [?]Expected {
		// code, gid, name
		{0, 0, ".notdef"},
		{72, 1, "H"},
		{102, 2, "f"},
		{105, 3, "i"},
		{120, 4, "x"},
	}
	for e in expected {
		name, name_ok := type1_encoding_glyph_name(&encoding, e.code)
		testing.expect(t, name_ok)
		testing.expect_value(t, name, e.name)
		gid, gid_ok := type1_encoding_map(&encoding, e.code)
		testing.expect(t, gid_ok)
		testing.expect_value(t, u32(gid), e.gid)
	}
}

// ---- width_only_tests ----

@(private = "file", rodata)
width_only_tests_fonts := [2]string{NOTO_SERIF_REGULAR_SUBSET_PFA, NOTO_SERIF_REGULAR_SUBSET_PFB}

@(test)
port__ps__type1__width_only_tests__ordinary_type1_preserves_signed_advances :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 0 -600 hsbw endchar, with an unencrypted charstring.
	PRIVATE :: "/lenIV -1 def /CharStrings 1 dict dup begin /.notdef 5 RD \x8b\xfc\xec\x0d\x0e ND end"
	font, ok := type1_font_from_dicts(nil, type1_test_bytes(PRIVATE))
	if !testing.expect(t, ok) {
		return
	}
	defer type1_font_destroy(&font)
	width, width_err := type1_font_evaluate_width(&font, font_types.GLYPH_ID_NOTDEF)
	testing.expect_value(t, width_err, Error.None)
	testing.expect_value(t, width, Maybe(Fixed)(font_types.fixed_from_i32(-600)))
	for ppem in ([3]Maybe(f32){nil, 16.0, 72.0}) {
		advance, advance_err := type1_font_advance(&font, font_types.GLYPH_ID_NOTDEF, ppem)
		testing.expect_value(t, advance_err, Error.None)
		testing.expect(t, (advance.? or_else 0) < 0)
		sink := path_null_sink_make()
		drawn, draw_err := type1_font_draw(&font, font_types.GLYPH_ID_NOTDEF, ppem, &sink.path_sink)
		testing.expect_value(t, draw_err, Error.None)
		testing.expect_value(t, drawn, advance)
	}
}

@(test)
port__ps__type1__width_only_tests__the_quick_width_is_what_a_full_run_reports :: proc(t: ^testing.T) {
	testkit.begin(t)
	for data in width_only_tests_fonts {
		font := type1_test_font(t, data) or_continue
		defer type1_font_destroy(&font)
		testing.expect(t, type1_font_num_glyphs(&font) > 1)
		// `evaluate_charstring` answers in the charstring's own space and
		// `evaluate_width` in design units, so the matrix goes on the
		// full run before the two can be compared. It maps one onto the
		// other unchanged in these fonts, so what this pins is the width
		// rather than the mapping; the CFF side has a font where the two
		// spaces differ.
		transform := type1_subfont_transform(type1_font_subfont(&font, 0), nil, font.upem)
		for g in 0 ..< type1_font_num_glyphs(&font) {
			gid := font_types.Glyph_Id(g)
			null_sink := charstring_null_sink_make()
			width, err := type1_font_evaluate_charstring(&font, gid, &null_sink.command_sink)
			if !testing.expect_value(t, err, Error.None) {
				continue
			}
			full: Maybe(Fixed)
			if w, has := width.?; has {
				full = ps_transform_h_metric(&transform, w)
			}
			quick, quick_err := type1_font_evaluate_width(&font, gid)
			testing.expect_value(t, quick_err, Error.None)
			testing.expectf(t, type1_test_maybe_eq(full, quick), "glyph %d: %v != %v", g, full, quick)
		}
	}
}

@(test)
port__ps__type1__width_only_tests__the_quick_advance_is_what_drawing_reports :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Drawing scales the width by the font matrix, and by ppem where one
	// is given, so this is what catches an advance that skipped either.
	for data in width_only_tests_fonts {
		font := type1_test_font(t, data) or_continue
		defer type1_font_destroy(&font)
		for ppem in ([3]Maybe(f32){nil, 16.0, 72.0}) {
			for g in 0 ..< type1_font_num_glyphs(&font) {
				gid := font_types.Glyph_Id(g)
				null_sink := path_null_sink_make()
				drawn, err := type1_font_draw(&font, gid, ppem, &null_sink.path_sink)
				testing.expect_value(t, err, Error.None)
				quick, quick_err := type1_font_advance(&font, gid, ppem)
				testing.expect_value(t, quick_err, Error.None)
				testing.expectf(
					t,
					type1_test_maybe_eq(drawn, quick),
					"glyph %d at %v: %v != %v",
					g,
					ppem,
					drawn,
					quick,
				)
			}
		}
	}
}

@(test)
port__ps__type1__width_only_tests__every_glyph_states_a_width :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A Type 1 charstring must open with hsbw or sbw, so one that
	// reports nothing is malformed rather than merely silent.
	font, ok := type1_test_font(t, NOTO_SERIF_REGULAR_SUBSET_PFA)
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	for g in 0 ..< type1_font_num_glyphs(&font) {
		width, err := type1_font_evaluate_width(&font, font_types.Glyph_Id(g))
		testing.expect_value(t, err, Error.None)
		testing.expectf(t, width != nil, "glyph %d", g)
	}
}

// ---- extents_tests ----

@(private = "file", rodata)
extents_tests_fonts := [2]string{NOTO_SERIF_REGULAR_SUBSET_PFA, NOTO_SERIF_REGULAR_SUBSET_PFB}

// Collects the same box from the other side, through a pen.
@(private = "file")
Bounds_Pen :: struct {
	path_sink: Path_Sink,
	bounds:    Maybe([4]f32),
}

@(private = "file")
bounds_pen_default :: proc() -> Bounds_Pen {
	return {path_sink = {vtable = &bounds_pen_vtable}}
}

@(private = "file")
bounds_pen_add :: proc(self: ^Bounds_Pen, x, y: f32) {
	if b, has := self.bounds.?; has {
		self.bounds = [4]f32{min(b[0], x), min(b[1], y), max(b[2], x), max(b[3], y)}
	} else {
		self.bounds = [4]f32{x, y, x, y}
	}
}

@(private = "file", rodata)
bounds_pen_vtable := Path_Sink_VTable {
	move_to = proc(sink: ^Path_Sink, x, y: f32) {
		bounds_pen_add(container_of(sink, Bounds_Pen, "path_sink"), x, y)
	},
	line_to = proc(sink: ^Path_Sink, x, y: f32) {
		bounds_pen_add(container_of(sink, Bounds_Pen, "path_sink"), x, y)
	},
	quad_to = proc(sink: ^Path_Sink, cx, cy, x, y: f32) {
		self := container_of(sink, Bounds_Pen, "path_sink")
		bounds_pen_add(self, cx, cy)
		bounds_pen_add(self, x, y)
	},
	curve_to = proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
		self := container_of(sink, Bounds_Pen, "path_sink")
		bounds_pen_add(self, cx0, cy0)
		bounds_pen_add(self, cx1, cy1)
		bounds_pen_add(self, x, y)
	},
	close = proc(sink: ^Path_Sink) {},
}

@(private = "file")
corners :: proc(b: Maybe(font_types.Bounding_Box(f32))) -> Maybe([4]f32) {
	v, has := b.?
	if !has {
		return nil
	}
	return [4]f32{v.x_min, v.y_min, v.x_max, v.y_max}
}

@(test)
port__ps__type1__extents_tests__the_extents_are_the_box_drawing_stays_within :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The same pipeline either way, so the two agree exactly. A
	// difference would mean the box was measured somewhere the drawing
	// was not, which is what transforming a finished box would do.
	for data in extents_tests_fonts {
		font := type1_test_font(t, data) or_continue
		defer type1_font_destroy(&font)
		for ppem in ([3]Maybe(f32){nil, 16.0, 72.0}) {
			drew := 0
			for g in 0 ..< type1_font_num_glyphs(&font) {
				gid := font_types.Glyph_Id(g)
				pen := bounds_pen_default()
				_, err := type1_font_draw(&font, gid, ppem, &pen.path_sink)
				testing.expect_value(t, err, Error.None)
				measured, measured_err := type1_font_extents(&font, gid, ppem)
				testing.expect_value(t, measured_err, Error.None)
				testing.expectf(
					t,
					type1_test_maybe_eq(corners(measured), pen.bounds),
					"glyph %d at %v: %v != %v",
					g,
					ppem,
					measured,
					pen.bounds,
				)
				if pen.bounds != nil {
					drew += 1
				}
			}
			testing.expect(t, drew > 1, "almost nothing drew, so this proves little")
		}
	}
}

@(test)
port__ps__type1__extents_tests__the_exact_box_and_the_sized_one_agree_at_no_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Both apply the matrix; only the size and the number type differ.
	font, ok := type1_test_font(t, extents_tests_fonts[0])
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	checked := 0
	for g in 0 ..< type1_font_num_glyphs(&font) {
		gid := font_types.Glyph_Id(g)
		exact, exact_err := type1_font_evaluate_extents(&font, gid)
		sized, sized_err := type1_font_extents(&font, gid, nil)
		testing.expect_value(t, exact_err, Error.None)
		testing.expect_value(t, sized_err, Error.None)
		exact_corners: Maybe([4]f32)
		if b, has := exact.?; has {
			exact_corners = [4]f32 {
				font_types.fixed_to_f32(b.x_min),
				font_types.fixed_to_f32(b.y_min),
				font_types.fixed_to_f32(b.x_max),
				font_types.fixed_to_f32(b.y_max),
			}
			checked += 1
		}
		testing.expectf(t, type1_test_maybe_eq(exact_corners, corners(sized)), "glyph %d", g)
	}
	testing.expect(t, checked > 1, "almost nothing drew, so this proves little")
}

@(test)
port__ps__type1__extents_tests__a_size_scales_the_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `evaluate_extents` measures before the matrix and any size;
	// `extents` measures after both. This font's matrix maps its
	// charstring space onto design units unchanged, so what separates
	// the two here is the size. A matrix that does more than that is
	// covered where one exists, on the CFF side.
	font, ok := type1_test_font(t, extents_tests_fonts[0])
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	checked := 0
	for g in 0 ..< type1_font_num_glyphs(&font) {
		gid := font_types.Glyph_Id(g)
		unscaled_box, err := type1_font_extents(&font, gid, nil)
		testing.expect_value(t, err, Error.None)
		unscaled := corners(unscaled_box).? or_continue
		scaled_box, scaled_err := type1_font_extents(&font, gid, 16.0)
		testing.expect_value(t, scaled_err, Error.None)
		scaled, scaled_has := corners(scaled_box).?
		if !testing.expect(t, scaled_has) {
			continue
		}
		factor := 16.0 / f32(font.upem)
		for i in 0 ..< 4 {
			a, b := scaled[i], unscaled[i]
			testing.expectf(t, abs(a - b * factor) < 0.05, "glyph %d: %v against %v", g, a, b * factor)
		}
		checked += 1
	}
	testing.expect(t, checked > 1, "almost nothing drew, so this proves little")
}

@(test)
port__ps__type1__extents_tests__a_glyph_that_draws_nothing_has_no_extents :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A box of no size at the origin would say something different from
	// drawing nothing at all.
	font, ok := type1_test_font(t, extents_tests_fonts[0])
	if !ok {
		return
	}
	defer type1_font_destroy(&font)
	empty: Maybe(font_types.Glyph_Id)
	for g in 0 ..< type1_font_num_glyphs(&font) {
		gid := font_types.Glyph_Id(g)
		extents, err := type1_font_extents(&font, gid, nil)
		testing.expect_value(t, err, Error.None)
		if extents == nil {
			empty = gid
			break
		}
	}
	gid, has := empty.?
	if !testing.expect(t, has, "this font has no empty glyph to check") {
		return
	}
	extents, err := type1_font_evaluate_extents(&font, gid)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, extents == nil)
}

// ---- multiple_master_tests ----

// Encodes `value` as a Type 1 charstring number.
@(private = "file")
num :: proc(bytes_: ^[dynamic]u8, value: i32) {
	switch value {
	case -107 ..= 107:
		append(bytes_, u8(value + 139))
	case 108 ..= 1131:
		v := value - 108
		append(bytes_, u8(v / 256 + 247), u8(v % 256))
	case -1131 ..= -108:
		v := -value - 108
		append(bytes_, u8(v / 256 + 251), u8(v % 256))
	case:
		append(bytes_, 255)
		append(bytes_, u8(u32(value) >> 24), u8(u32(value) >> 16), u8(u32(value) >> 8), u8(u32(value)))
	}
}

// Builds a charstring from numbers and operators, where an operator is
// given as its bytes. Returns memory from `allocator`.
@(private = "file")
charstring :: proc(parts: [][]i32, allocator := context.allocator) -> []u8 {
	bytes := make([dynamic]u8, allocator)
	for part in parts {
		if len(part) == 1 && part[0] < 0 {
			append(&bytes, u8(-part[0]))
		} else if len(part) == 2 && part[0] == 12 && part[1] < 0 {
			append(&bytes, 12, u8(-part[1]))
		} else {
			for v in part {
				num(&bytes, v)
			}
		}
	}
	return bytes[:]
}

@(private = "file", rodata)
hsbw := [1]i32{-13}
@(private = "file", rodata)
rmoveto := [1]i32{-21}
@(private = "file", rodata)
rlineto := [1]i32{-5}
@(private = "file", rodata)
closepath := [1]i32{-9}
@(private = "file", rodata)
endchar := [1]i32{-14}
@(private = "file", rodata)
callothersubr := [2]i32{12, -16}
@(private = "file", rodata)
pop_subr := [2]i32{12, -17}

// Reads the font that `pfa_with_blend` makes. Free with
// `type1_font_destroy`.
@(private = "file")
font_with_blend :: proc(blend: string) -> (font: Type1_Font, ok: bool) {
	data := pfa_with_blend(blend)
	defer delete(data)
	err: Error
	font, err = type1_font_make(data[:])
	return font, err == .None
}

// Returns a PFA font with `blend` in place of the blend entries of its
// font dictionary.
//
// Glyph 1 moves to x = 100 + 200 * w1, where w1 is the weight of the
// second master, then draws a triangle. Returns memory from `allocator`.
@(private)
pfa_with_blend :: proc(blend: string, allocator := context.allocator) -> [dynamic]u8 {
	base := strings.concatenate(
		{
			"%!PS-AdobeFont-1.0: Test\n/FontName /Test def /FontMatrix [0.001 0 0 0.001 0 0] readonly def ",
			blend,
			"\ncurrentfile eexec\n",
		},
		context.temp_allocator,
	)
	notdef_values := [2]i32{0, 500}
	notdef := charstring({notdef_values[:], hsbw[:], endchar[:]}, context.temp_allocator)
	width := [2]i32{0, 500}
	blend_values := [6]i32{100, 50, 200, 0, 4, 15}
	line_0 := [2]i32{300, 0}
	line_1 := [2]i32{0, 300}
	glyph := charstring(
		{
			width[:],
			hsbw[:],
			blend_values[:],
			callothersubr[:],
			pop_subr[:],
			pop_subr[:],
			rmoveto[:],
			line_0[:],
			rlineto[:],
			line_1[:],
			rlineto[:],
			closepath[:],
			endchar[:],
		},
		context.temp_allocator,
	)
	private_ := make([dynamic]u8, context.temp_allocator)
	append(&private_, "/lenIV -1 def /CharStrings 2 dict dup begin\n")
	Entry :: struct {
		name:  string,
		bytes: []u8,
	}
	for entry in ([2]Entry{{"/.notdef", notdef}, {"/a", glyph}}) {
		append(&private_, fmt.tprintf("%s %d RD ", entry.name, len(entry.bytes)))
		append(&private_, ..entry.bytes)
		append(&private_, " ND\n")
	}
	append(&private_, "end")
	// Encrypted as eexec data, after four bytes of padding, and written
	// as hex.
	seed := EEXEC_SEED
	pfa := make([dynamic]u8, allocator)
	append(&pfa, base)
	padding := [4]u8{}
	for plain in ([2][]u8{padding[:], private_[:]}) {
		for p in plain {
			cipher := u8(u32(p) ~ (seed >> 8))
			seed = ((u32(cipher) + seed) * 52845 + 22719) & 0xFFFF
			hex := fmt.tprintf("%02x", cipher)
			append(&pfa, hex)
		}
	}
	return pfa
}

@(private)
ONE_AXIS :: "/BlendAxisTypes [/Weight] def /BlendDesignPositions [[0] [1]] def /BlendDesignMap [[[100 0] [900 1]]] def /WeightVector [0.75 0.25] def"

@(private = "file")
bbox :: proc(font: ^Type1_Font) -> [4]f32 {
	b := font.bbox
	return [4]f32 {
		font_types.fixed_to_f32(b.x_min),
		font_types.fixed_to_f32(b.y_min),
		font_types.fixed_to_f32(b.x_max),
		font_types.fixed_to_f32(b.y_max),
	}
}

// Every box is rounded to whole units, halves away from zero.
@(test)
port__ps__type1__multiple_master_tests__boxes_are_rounded :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_with_blend("/FontBBox {-10.4 -20.5 1000.5 900.25} readonly def")
	if !testing.expect(t, ok) {
		return
	}
	defer type1_font_destroy(&font)
	testing.expect_value(t, bbox(&font), [4]f32{-10.0, -21.0, 1001.0, 900.0})
}

// A bound that rounds past the largest fixed value saturates instead of
// overflowing.
@(test)
port__ps__type1__multiple_master_tests__box_rounding_saturates :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_with_blend("/FontBBox [-32768 0 32767.5 900] def")
	if !testing.expect(t, ok) {
		return
	}
	defer type1_font_destroy(&font)
	testing.expect_value(t, font.bbox.x_max, font_types.FIXED_MAX)
	testing.expect_value(t, font.bbox.x_min, font_types.fixed_from_i32(-32768))
}

// The /Blend dictionary holds a box for each master, and master 0's
// replaces the font's own.
@(test)
port__ps__type1__multiple_master_tests__box_is_master_zeros :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		font, ok := font_with_blend(
			ONE_AXIS +
			" /FontBBox {-157 -257 1194 872} readonly def /Blend 3 dict dup begin /FontBBox {{-55 -112} {-261 -262} {424.4 1156} {811 970}} def end def",
		)
		if !testing.expect(t, ok) {
			return
		}
		defer type1_font_destroy(&font)
		testing.expect_value(t, bbox(&font), [4]f32{-55.0, -261.0, 424.0, 811.0})
	}
	bracketed, ok := font_with_blend(
		ONE_AXIS + " /Blend 3 dict dup begin /FontBBox [[-55 -112] [-261 -262] [424 1156] [811 970]] def end def",
	)
	if !testing.expect(t, ok) {
		return
	}
	defer type1_font_destroy(&bracketed)
	testing.expect_value(t, bbox(&bracketed), [4]f32{-55.0, -261.0, 424.0, 811.0})
}

// The /Blend dictionary's font info holds a value for each master, and
// the font keeps its own.
@(test)
port__ps__type1__multiple_master_tests__font_info_keeps_its_own_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_with_blend(
		ONE_AXIS +
		" /ItalicAngle -12 def /isFixedPitch true def /UnderlinePosition -100 def /UnderlineThickness 50 def /Blend 3 dict dup begin /FontInfo 4 dict dup begin /ItalicAngle [-12 0] def /isFixedPitch [false false] def /UnderlinePosition [-80 -120] def /UnderlineThickness [40 60] def end def end def",
	)
	if !testing.expect(t, ok) {
		return
	}
	defer type1_font_destroy(&font)
	testing.expect_value(t, font.italic_angle, -12)
	testing.expect(t, font.is_fixed_pitch)
	testing.expect_value(t, font.underline_position, -100)
	testing.expect_value(t, font.underline_thickness, 50)
}

// The x of the move that starts glyph 1 of `instance`.
@(private = "file")
first_move :: proc(t: ^testing.T, instance: ^Type1_Instance, loc := #caller_location) -> (x: f32, ok: bool) {
	path := make([dynamic]Path_Element, context.temp_allocator)
	sink := dynamic_path_sink_make(&path)
	_, err := type1_instance_draw(instance, font_types.Glyph_Id(1), nil, &sink.path_sink)
	if !testing.expect_value(t, err, Error.None, loc = loc) || !testing.expect(t, len(path) > 0, loc = loc) {
		return
	}
	move, is_move := path[0].(Path_Element_Move_To)
	if !testing.expect(t, is_move, "expected a move", loc = loc) {
		return
	}
	return move.x, true
}

@(test)
port__ps__type1__multiple_master_tests__reads_the_design_space :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_with_blend(ONE_AXIS)
	if !testing.expect(t, ok) {
		return
	}
	defer type1_font_destroy(&font)
	mm := type1_font_multiple_master(&font)
	if !testing.expect(t, mm != nil) {
		return
	}
	testing.expect_value(t, mm.num_masters, 2)
	axes := mm.axes[:]
	if !testing.expect(t, len(axes) == 1, "expected one axis") {
		return
	}
	axis := &axes[0]
	testing.expect(t, type1_test_maybe_eq(axis.name, "Weight"))
	testing.expect_value(t, master_axis_min_design(axis), 100)
	testing.expect_value(t, master_axis_max_design(axis), 900)
	blend := [1]Fixed{font_types.FIXED_ZERO}
	multiple_master_default_blend(mm, blend[:])
	testing.expect_value(t, blend, [1]Fixed{font_types.fixed_from_f64(0.25)})
	testing.expect_value(t, master_axis_blend_to_design(axis, blend[0]), 300)
}

@(test)
port__ps__type1__multiple_master_tests__draws_with_a_blend_of_the_masters :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_with_blend(ONE_AXIS)
	if !testing.expect(t, ok) {
		return
	}
	defer type1_font_destroy(&font)
	mm := type1_font_multiple_master(&font)
	if !testing.expect(t, mm != nil) {
		return
	}
	// The font's own weights.
	default_instance := type1_font_default_instance(&font)
	if x, x_ok := first_move(t, &default_instance); x_ok {
		testing.expect_value(t, x, 150.0)
	}
	blend := [1]Fixed{font_types.FIXED_ZERO}
	weights := [2]Fixed{font_types.FIXED_ZERO, font_types.FIXED_ZERO}
	Case :: struct {
		design: f64,
		x:      f32,
	}
	for c in ([3]Case{{100.0, 100.0}, {500.0, 200.0}, {900.0, 300.0}}) {
		design := [1]Fixed{font_types.fixed_from_f64(c.design)}
		multiple_master_design_to_blend(mm, design[:], blend[:])
		multiple_master_blend_to_weights(mm, blend[:], weights[:])
		instance := type1_font_instance(&font, weights[:])
		if x, x_ok := first_move(t, &instance); x_ok {
			testing.expectf(t, x == c.x, "%v: %v != %v", c.design, x, c.x)
		}
	}
}

// Blends that FreeType sets aside leave an ordinary font, whose glyphs
// fail where they blend.
@(test)
port__ps__type1__multiple_master_tests__inconsistent_blends_are_set_aside :: proc(t: ^testing.T) {
	testkit.begin(t)
	for blend in ([3]string {
			// Three masters cannot sit at the corners of one axis.
			"/BlendDesignPositions [[0] [1] [0.5]] def /BlendDesignMap [[[100 0] [900 1]]] def /WeightVector [0.5 0.25 0.25] def",
			// No design map.
			"/BlendDesignPositions [[0] [1]] def /WeightVector [0.75 0.25] def",
			// Only weights, as in a font made from one instance.
			"/WeightVector [0.75 0.25] def",
		}) {
		font, ok := font_with_blend(blend)
		if !testing.expect(t, ok) {
			continue
		}
		defer type1_font_destroy(&font)
		testing.expectf(t, type1_font_multiple_master(&font) == nil, "%s", blend)
		path := make([dynamic]Path_Element, context.temp_allocator)
		sink := dynamic_path_sink_make(&path)
		_, err := type1_font_draw(&font, font_types.Glyph_Id(1), nil, &sink.path_sink)
		testing.expect(t, err != .None)
	}
}

// Counts that disagree make FreeType refuse the font.
@(test)
port__ps__type1__multiple_master_tests__conflicting_counts_refuse_the_font :: proc(t: ^testing.T) {
	testkit.begin(t)
	for blend in ([4]string{"/BlendDesignPositions [[0] [1]] def /WeightVector [0.5 0.25 0.25] def", "/BlendAxisTypes [/Weight /Width] def /BlendDesignPositions [[0] [1]] def", "/BlendDesignMap [[[100 0] [900 1]]] def /BlendDesignMap [[[100 0] [900 1]]] def", "/BlendAxisTypes [/A /B /C /D /E] def"}) {
		font, ok := font_with_blend(blend)
		defer type1_font_destroy(&font)
		testing.expectf(t, !ok, "%s", blend)
	}
}

// The design space of a font with two axes, each mapping 50 to 1450,
// whose default is the last master. Free with `multiple_master_destroy`.
@(private = "file")
two_axes :: proc() -> Multiple_Master {
	axis :: proc(name: string) -> Master_Axis {
		design_points := make([dynamic]i32)
		append(&design_points, 50, 1450)
		blend_points := make([dynamic]Fixed)
		append(&blend_points, font_types.FIXED_ZERO, font_types.FIXED_ONE)
		return Master_Axis {
			name = strings.clone(name),
			design_points = design_points,
			blend_points = blend_points,
			allocator = context.allocator,
		}
	}
	axes := make([dynamic]Master_Axis)
	append(&axes, axis("Weight"), axis("Width"))
	default_weights := make([dynamic]Fixed)
	append(&default_weights, font_types.FIXED_ZERO, font_types.FIXED_ZERO, font_types.FIXED_ZERO, font_types.FIXED_ONE)
	return Multiple_Master{axes = axes, num_masters = 4, default_weights = default_weights}
}

// The blends and weights FreeType computes for these design coordinates in a
// font with this design space.
@(test)
port__ps__type1__multiple_master_tests__design_coordinates_convert_as_in_freetype :: proc(t: ^testing.T) {
	testkit.begin(t)
	mm := two_axes()
	defer multiple_master_destroy(&mm)
	Case :: struct {
		design:  []f64,
		blend:   [2]i32,
		weights: [4]i32,
	}
	d0 := [2]f64{471.5, 819.4}
	d1 := [2]f64{470.49, 820.51}
	d2 := [2]f64{1000.0, 333.0}
	d3 := [2]f64{-100.0, 2000.0}
	// The missing axis takes (1450 - 50) / 2 = 700.
	d4 := [1]f64{300.0}
	cases := [5]Case {
		{d0[:], {19754, 35998}, {20635, 8903, 25147, 10851}},
		{d1[:], {19661, 36092}, {20611, 8833, 25264, 10828}},
		{d2[:], {44471, 13248}, {16807, 35481, 4258, 8990}},
		{d3[:], {0, 65536}, {0, 0, 65536, 0}},
		{d4[:], {11703, 30427}, {28839, 6270, 24994, 5433}},
	}
	for c in cases {
		design := make([dynamic]Fixed, context.temp_allocator)
		for v in c.design {
			append(&design, font_types.Fixed(support.saturating_cast(i32, v * 65536.0)))
		}
		actual_blend := [2]Fixed{}
		multiple_master_design_to_blend(&mm, design[:], actual_blend[:])
		blend_bits := [2]i32{i32(actual_blend[0]), i32(actual_blend[1])}
		testing.expectf(t, blend_bits == c.blend, "%v: %v != %v", design[:], blend_bits, c.blend)
		actual_weights := [4]Fixed{}
		multiple_master_blend_to_weights(&mm, actual_blend[:], actual_weights[:])
		weight_bits: [4]i32
		for w, i in actual_weights {
			weight_bits[i] = i32(w)
		}
		testing.expectf(t, weight_bits == c.weights, "%v: %v != %v", design[:], weight_bits, c.weights)
	}
	default := [2]Fixed{}
	multiple_master_default_blend(&mm, default[:])
	testing.expect_value(t, default, [2]Fixed{font_types.FIXED_ONE, font_types.FIXED_ONE})
	all := true
	for &axis in mm.axes[:] {
		all &&= master_axis_blend_to_design(&axis, font_types.FIXED_ONE) == 1450
	}
	testing.expect(t, all)
}

// An axis without a name over `design_points` and `blend_points`, from
// `context.allocator`. Free with `master_axis_destroy`.
@(private = "file")
unnamed_axis :: proc(design_points: []i32, blend_points: []Fixed) -> Master_Axis {
	return Master_Axis {
		name = nil,
		design_points = slice.clone_to_dynamic(design_points),
		blend_points = slice.clone_to_dynamic(blend_points),
		allocator = context.allocator,
	}
}

// Between two points that are not the first, FreeType's interpolation
// leaves out the blend at the lower point.
@(test)
port__ps__type1__multiple_master_tests__three_point_maps_interpolate_as_in_freetype :: proc(t: ^testing.T) {
	testkit.begin(t)
	axis := unnamed_axis({0, 500, 1000}, {font_types.FIXED_ZERO, font_types.fixed_from_f64(0.6), font_types.FIXED_ONE})
	defer master_axis_destroy(&axis)
	testing.expect_value(t, master_axis_design_to_blend(&axis, 250), font_types.fixed_from_f64(0.3))
	testing.expect_value(t, master_axis_design_to_blend(&axis, 500), font_types.fixed_from_f64(0.6))
	// The specification gives 0.8.
	testing.expect_value(t, master_axis_design_to_blend(&axis, 750), font_types.fixed_from_f64(0.2))
	testing.expect_value(t, master_axis_design_to_blend(&axis, 2000), font_types.FIXED_ONE)
}

// Design coordinates round to whole numbers, a half away from zero.
@(test)
port__ps__type1__multiple_master_tests__design_coordinates_round_away_from_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	axes := make([dynamic]Master_Axis)
	append(&axes, unnamed_axis({-10, 10}, {font_types.FIXED_ZERO, font_types.FIXED_ONE}))
	default_weights := make([dynamic]Fixed)
	append(&default_weights, font_types.FIXED_ONE, font_types.FIXED_ZERO)
	mm := Multiple_Master {
		axes            = axes,
		num_masters     = 2,
		default_weights = default_weights,
	}
	defer multiple_master_destroy(&mm)
	blend := [1]Fixed{font_types.FIXED_ZERO}
	Case :: struct {
		design:  f64,
		rounded: i32,
	}
	for c in ([4]Case{{0.5, 1}, {-0.5, -1}, {0.49, 0}, {-1.5, -2}}) {
		design := [1]Fixed{font_types.fixed_from_f64(c.design)}
		multiple_master_design_to_blend(&mm, design[:], blend[:])
		expected := master_axis_design_to_blend(&mm.axes[0], c.rounded)
		testing.expectf(t, blend[0] == expected, "%v: %v != %v", c.design, blend[0], expected)
	}
}

// A map can span every design coordinate without overflowing.
@(test)
port__ps__type1__multiple_master_tests__widest_design_maps_convert :: proc(t: ^testing.T) {
	testkit.begin(t)
	axis := unnamed_axis({min(i32), max(i32)}, {font_types.FIXED_ZERO, font_types.FIXED_ONE})
	testing.expect_value(t, master_axis_design_to_blend(&axis, 0), font_types.fixed_from_f64(0.5))
	testing.expect_value(t, master_axis_blend_to_design(&axis, font_types.fixed_from_f64(0.5)), 0)
	testing.expect_value(t, master_axis_blend_to_design(&axis, font_types.FIXED_ONE), max(i32))
	testing.expect_value(t, master_axis_blend_to_design(&axis, font_types.FIXED_ZERO), min(i32))
	axes := make([dynamic]Master_Axis)
	append(&axes, axis)
	default_weights := make([dynamic]Fixed)
	append(&default_weights, font_types.fixed_from_f64(0.5), font_types.fixed_from_f64(0.5))
	mm := Multiple_Master {
		axes            = axes,
		num_masters     = 2,
		default_weights = default_weights,
	}
	defer multiple_master_destroy(&mm)
	// A missing coordinate is half the range, which is beyond the map.
	blend := [1]Fixed{font_types.FIXED_ZERO}
	multiple_master_design_to_blend(&mm, nil, blend[:])
	testing.expect_value(t, blend[0], font_types.FIXED_ONE)
	font, ok := font_with_blend(
		"/BlendAxisTypes [/Weight] def /BlendDesignPositions [[0] [1]] def              /BlendDesignMap [[[-2147483648 0] [2147483647 1]]] def              /WeightVector [0.5 0.5] def",
	)
	if !testing.expect(t, ok) {
		return
	}
	defer type1_font_destroy(&font)
	testing.expect(t, type1_font_multiple_master(&font) != nil)
}

// ---- golden test ----

// Every font of testdata/type1-01/fonts.txt, read and drawn, against
// `<font>.type1.txt`, which the oracle wrote for it.
@(test)
port__ps__type1__fonts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	index, ok := type1_test_read(t, "type1-01/fonts.txt")
	if !ok {
		return
	}
	defer delete(index)
	checked := 0
	rest := string(index)
	for name in strings.split_lines_iterator(&rest) {
		data := type1_test_read(t, strings.concatenate({"type1-01/", name}, context.temp_allocator)) or_continue
		d := golden_dump_make()
		type1_dump_font(&d, data)
		file := name[strings.last_index_byte(name, '/') + 1:]
		golden_expect(t, fmt.tprintf("type1-01/%s.type1.txt", file), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
		checked += 1
	}
	testing.expect(t, checked > 2)
}

@(private = "file")
type1_hex :: proc(bytes_: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for x in bytes_ {
		fmt.sbprintf(&b, "%02x", x)
	}
	return strings.to_string(b)
}

@(private = "file")
type1_fixed :: proc(x: Fixed) -> string {
	return fmt.tprintf("%08x", u32(i32(x)))
}

@(private = "file")
type1_fixeds :: proc(xs: []Fixed) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for x, i in xs {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, type1_fixed(x))
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

@(private = "file")
type1_opt_str :: proc(s: Maybe(string)) -> string {
	v, has := s.?
	return type1_hex(transmute([]u8)v) if has else "-"
}

// The name that the oracle prints for `err`.
@(private = "file")
type1_error :: proc(e: Error) -> string {
	switch e {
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
	return "?"
}

@(private = "file")
type1_f32 :: proc(x: f32) -> string {
	return fmt.tprintf("0x%08x", transmute(u32)x)
}

@(private = "file")
type1_opt_fixed :: proc(w: Maybe(Fixed)) -> string {
	v, has := w.?
	return type1_fixed(v) if has else "-"
}

@(private = "file")
type1_opt_f32 :: proc(w: Maybe(f32)) -> string {
	v, has := w.?
	return type1_f32(v) if has else "-"
}

@(private = "file")
type1_bbox_fixed :: proc(b: font_types.Bounding_Box(Fixed)) -> string {
	return fmt.tprintf(
		"%s %s %s %s",
		type1_fixed(b.x_min),
		type1_fixed(b.y_min),
		type1_fixed(b.x_max),
		type1_fixed(b.y_max),
	)
}

@(private = "file")
type1_bbox_f32 :: proc(b: font_types.Bounding_Box(f32)) -> string {
	return fmt.tprintf("%s %s %s %s", type1_f32(b.x_min), type1_f32(b.y_min), type1_f32(b.x_max), type1_f32(b.y_max))
}

// Writes every call it receives as an indented line.
@(private = "file")
Type1_Rec :: struct {
	command_sink: Command_Sink,
	d:            ^Golden_Dump,
}

@(private = "file", rodata)
type1_rec_vtable := Command_Sink_VTable {
	move_to = proc(sink: ^Command_Sink, x, y: Fixed) {
		self := container_of(sink, Type1_Rec, "command_sink")
		golden_line(self.d, "   m %s %s", type1_fixed(x), type1_fixed(y))
	},
	line_to = proc(sink: ^Command_Sink, x, y: Fixed) {
		self := container_of(sink, Type1_Rec, "command_sink")
		golden_line(self.d, "   l %s %s", type1_fixed(x), type1_fixed(y))
	},
	curve_to = proc(sink: ^Command_Sink, cx0, cy0, cx1, cy1, x, y: Fixed) {
		self := container_of(sink, Type1_Rec, "command_sink")
		golden_line(
			self.d,
			"   c %s %s %s %s %s %s",
			type1_fixed(cx0),
			type1_fixed(cy0),
			type1_fixed(cx1),
			type1_fixed(cy1),
			type1_fixed(x),
			type1_fixed(y),
		)
	},
	close = proc(sink: ^Command_Sink) {
		golden_line(container_of(sink, Type1_Rec, "command_sink").d, "   z")
	},
	hstem = proc(sink: ^Command_Sink, y, dy: Fixed) {
		self := container_of(sink, Type1_Rec, "command_sink")
		golden_line(self.d, "   hstem %s %s", type1_fixed(y), type1_fixed(dy))
	},
	vstem = proc(sink: ^Command_Sink, x, dx: Fixed) {
		self := container_of(sink, Type1_Rec, "command_sink")
		golden_line(self.d, "   vstem %s %s", type1_fixed(x), type1_fixed(dx))
	},
	hint_mask = proc(sink: ^Command_Sink, mask: []u8) {
		golden_line(container_of(sink, Type1_Rec, "command_sink").d, "   hintmask %s", type1_hex(mask))
	},
	counter_mask = proc(sink: ^Command_Sink, mask: []u8) {
		golden_line(container_of(sink, Type1_Rec, "command_sink").d, "   cntrmask %s", type1_hex(mask))
	},
	clear_hints = proc(sink: ^Command_Sink) {
		golden_line(container_of(sink, Type1_Rec, "command_sink").d, "   clear")
	},
	finish = proc(sink: ^Command_Sink) {
		golden_line(container_of(sink, Type1_Rec, "command_sink").d, "   finish")
	},
}

@(private = "file")
type1_path_lines :: proc(d: ^Golden_Dump, elements: []Path_Element) {
	for el in elements {
		switch e in el {
		case Path_Element_Move_To:
			golden_line(d, "   pm %s %s", type1_f32(e.x), type1_f32(e.y))
		case Path_Element_Line_To:
			golden_line(d, "   pl %s %s", type1_f32(e.x), type1_f32(e.y))
		case Path_Element_Quad_To:
			golden_line(d, "   pq %s %s %s %s", type1_f32(e.cx0), type1_f32(e.cy0), type1_f32(e.x), type1_f32(e.y))
		case Path_Element_Curve_To:
			golden_line(
				d,
				"   pc %s %s %s %s %s %s",
				type1_f32(e.cx0),
				type1_f32(e.cy0),
				type1_f32(e.cx1),
				type1_f32(e.cy1),
				type1_f32(e.x),
				type1_f32(e.y),
			)
		case Path_Element_Close:
			golden_line(d, "   pz")
		}
	}
}

@(private = "file", rodata)
type1_ppems := [4]Maybe(f32){nil, 16.0, 72.0, 9.5}

// The weights every font's extra instances are drawn with, from the temp
// allocator.
@(private = "file")
type1_weight_sets :: proc() -> [6][]Fixed {
	return {
		type1_fixeds_of(),
		type1_fixeds_of(0x10000, 0),
		type1_fixeds_of(0, 0x10000),
		type1_fixeds_of(0x4000, 0xC000),
		type1_fixeds_of(0x4000, 0x4000, 0x4000, 0x4000),
		type1_fixeds_of(-0x8000, 0x18000),
	}
}

@(private = "file")
type1_fixeds_of :: proc(bits_: ..i32) -> []Fixed {
	out := make([]Fixed, len(bits_), context.temp_allocator)
	for b, i in bits_ {
		out[i] = font_types.Fixed(b)
	}
	return out
}

@(private = "file")
type1_dump_font :: proc(d: ^Golden_Dump, data: []u8) {
	{
		font, err := type1_font_make(data)
		if err == .None {
			golden_line(d, "new ok")
			type1_dump_parsed(d, &font)
			type1_font_destroy(&font)
		} else {
			golden_line(d, "new err %s", type1_error(err))
		}
	}
	// Cuts.
	n := len(data)
	step := max(n / 97, 1)
	cuts := make([dynamic]int, context.temp_allocator)
	for cut := 0; cut < n; cut += step {
		append(&cuts, cut)
	}
	for k in 1 ..= 8 {
		if n >= k {
			append(&cuts, n - k)
		}
	}
	for cut in cuts {
		font, err := type1_font_make(data[:cut])
		if err == .None {
			golden_line(d, "cut %d ok %d %s", cut, type1_font_num_glyphs(&font), type1_opt_str(font.name))
			type1_font_destroy(&font)
		} else {
			golden_line(d, "cut %d err %s", cut, type1_error(err))
		}
	}
}

@(private = "file")
type1_dump_parsed :: proc(d: ^Golden_Dump, font: ^Type1_Font) {
	golden_line(d, "name %s", type1_opt_str(font.name))
	golden_line(d, "full_name %s", type1_opt_str(font.full_name))
	golden_line(d, "family_name %s", type1_opt_str(font.family_name))
	golden_line(d, "weight %s", type1_opt_str(font.weight))
	golden_line(d, "version %s", type1_opt_str(font.version))
	golden_line(d, "notice %s", type1_opt_str(font.notice))
	golden_line(d, "italic_angle %d", font.italic_angle)
	golden_line(d, "is_fixed_pitch %v", font.is_fixed_pitch)
	golden_line(d, "underline_position %d", font.underline_position)
	golden_line(d, "underline_thickness %d", font.underline_thickness)
	golden_line(d, "bbox %s", type1_bbox_fixed(font.bbox))
	golden_line(d, "num_glyphs %d", type1_font_num_glyphs(font))
	golden_line(d, "upem %d", font.upem)
	{
		m := type1_font_subfont(font, 0).matrix_
		elements := font_types.matrix_elements(&m)
		golden_line(d, "matrix %s", type1_fixeds(elements[:]))
	}
	for ppem in type1_ppems {
		tr := type1_subfont_transform(type1_font_subfont(font, 0), ppem, font.upem)
		elements := font_types.matrix_elements(&tr.matrix_)
		golden_line(d, "transform %s %s %s", type1_opt_f32(ppem), type1_fixeds(elements[:]), type1_opt_fixed(tr.scale))
	}
	golden_line(
		d,
		"context weight_vector %s build_char_len %d",
		type1_fixeds(charstring_context_weight_vector(&font.charstring_context)),
		charstring_context_build_char_len(&font.charstring_context),
	)
	golden_line(d, "unicode_charmap %d", len(font.unicode_charmap.mapping))
	n := type1_font_num_glyphs(font)
	for gid in 0 ..< n + 2 {
		g := font_types.Glyph_Id(gid)
		name, has := type1_font_glyph_name(font, g)
		opt_name: Maybe(string)
		if has {
			opt_name = name
		}
		golden_line(d, "glyph %d %s remapped %d", gid, type1_opt_str(opt_name), u32(type1_font_remapped_gid(font, g)))
	}
	{
		it := type1_font_glyph_names(font)
		for gid, name in type1_font_glyph_names_next(&it) {
			golden_line(d, "glyph_names %d %s", u32(gid), type1_hex(transmute([]u8)name))
		}
	}
	if enc, has := type1_font_encoding(font); has {
		if p, ok := type1_encoding_predefined(&enc).?; ok {
			names := [Predefined_Encoding]string {
				.Standard   = "Standard",
				.Expert     = "Expert",
				.Iso_Latin1 = "IsoLatin1",
			}
			golden_line(d, "encoding predefined %s", names[p])
		} else {
			golden_line(d, "encoding custom")
		}
		for c in 0 ..= 255 {
			code := u8(c)
			name, name_ok := type1_encoding_glyph_name(&enc, code)
			opt_name: Maybe(string)
			if name_ok {
				opt_name = name
			}
			g, g_ok := type1_encoding_map(&enc, code)
			gid_text := fmt.tprintf("%d", u32(g)) if g_ok else "-"
			golden_line(d, "code %d %s %s", c, type1_opt_str(opt_name), gid_text)
		}
	} else {
		golden_line(d, "encoding -")
	}
	type1_dump_multiple_master(d, font)
	// The charstring context.
	indices := make([dynamic]i32, context.temp_allocator)
	for i in i32(-2) ..= 40 {
		append(&indices, i)
	}
	append(&indices, min(i32), max(i32), 1000)
	for index in indices {
		s, err := charstring_context_subr(&font.charstring_context, index)
		if err == .None {
			golden_line(d, "subr %d %s", index, type1_hex(s))
		} else {
			golden_line(d, "subr %d err %s", index, type1_error(err))
		}
	}
	{
		s, err := charstring_context_global_subr(&font.charstring_context, 0)
		if err == .None {
			golden_line(d, "global_subr 0 %s", type1_hex(s))
		} else {
			golden_line(d, "global_subr 0 err %s", type1_error(err))
		}
	}
	for pair in ([8][2]i32{{120, 105}, {65, 194}, {72, 102}, {67, 65}, {0, 0}, {-1, 65}, {65, 256}, {32, 105}}) {
		components, err := charstring_context_seac_components(&font.charstring_context, pair[0], pair[1])
		if err == .None {
			golden_line(d, "seac %d %d %s %s", pair[0], pair[1], type1_hex(components[0]), type1_hex(components[1]))
		} else {
			golden_line(d, "seac %d %d err %s", pair[0], pair[1], type1_error(err))
		}
	}
	// Every glyph, and one past the end.
	for gid in 0 ..< n + 1 {
		type1_dump_glyph(d, font, font_types.Glyph_Id(gid))
	}
	// Other weights.
	for weights, k in type1_weight_sets() {
		instance := type1_font_instance(font, weights)
		for gid in 0 ..< min(n, 12) {
			type1_dump_instance_glyph(d, &instance, k, font_types.Glyph_Id(gid))
		}
	}
}

@(private = "file")
type1_dump_multiple_master :: proc(d: ^Golden_Dump, font: ^Type1_Font) {
	mm := type1_font_multiple_master(font)
	if mm == nil {
		golden_line(d, "mm -")
		return
	}
	axes := mm.axes[:]
	golden_line(d, "mm masters %d axes %d default %s", mm.num_masters, len(axes), type1_fixeds(mm.default_weights[:]))
	for &axis, i in axes {
		map_ := strings.builder_make(context.temp_allocator)
		{
			it := master_axis_design_map(&axis)
			first := true
			for dsn, b in master_axis_design_map_next(&it) {
				if !first {
					strings.write_byte(&map_, ' ')
				}
				first = false
				fmt.sbprintf(&map_, "%d:%s", dsn, type1_fixed(b))
			}
		}
		min_design := master_axis_min_design(&axis)
		max_design := master_axis_max_design(&axis)
		golden_line(
			d,
			"axis %d name %s min %d max %d map [%s]",
			i,
			type1_opt_str(axis.name),
			min_design,
			max_design,
			strings.to_string(map_),
		)
		designs := make([dynamic]i32, context.temp_allocator)
		append(
			&designs,
			min(i32),
			max(i32),
			0,
			min_design - 1,
			min_design,
			i32((i64(min_design) + i64(max_design)) / 2),
			max_design,
			max_design + 1,
		)
		{
			it := master_axis_design_map(&axis)
			for dsn, _ in master_axis_design_map_next(&it) {
				append(&designs, dsn - 1, dsn, dsn + 1)
			}
		}
		for dsn in designs {
			golden_line(d, "  d2b %d %s", dsn, type1_fixed(master_axis_design_to_blend(&axis, dsn)))
		}
		blends := make([dynamic]Fixed, context.temp_allocator)
		for bits in ([10]i32{-0x10000, -1, 0, 1, 0x4000, 0x8000, 0xC000, 0xFFFF, 0x10000, 0x18000}) {
			append(&blends, font_types.Fixed(bits))
		}
		{
			it := master_axis_design_map(&axis)
			for _, b in master_axis_design_map_next(&it) {
				append(&blends, b)
			}
		}
		for b in blends {
			golden_line(d, "  b2d %s %d", type1_fixed(b), master_axis_blend_to_design(&axis, b))
		}
	}
	num_axes := len(axes)
	blend := make([]Fixed, num_axes, context.temp_allocator)
	multiple_master_default_blend(mm, blend)
	golden_line(d, "default_blend %s", type1_fixeds(blend))
	weight_inputs := [?][]Fixed {
		type1_fixeds_of(),
		type1_fixeds_of(0x10000),
		type1_fixeds_of(0x4000, 0xC000, 0x2000, 0x6000),
		type1_fixeds_of(0x7FFFFFFF, 0x7FFFFFFF, 0x7FFFFFFF, 0x7FFFFFFF),
	}
	for w in weight_inputs {
		out := make([]Fixed, num_axes + 1, context.temp_allocator)
		multiple_master_weights_to_blend(mm, w, out)
		golden_line(d, "weights_to_blend %s %s", type1_fixeds(w), type1_fixeds(out))
	}
	blend_inputs := [?][]Fixed {
		type1_fixeds_of(),
		type1_fixeds_of(0x8000),
		type1_fixeds_of(0x4000, 0xC000),
		type1_fixeds_of(0, 0x10000, 0x3000),
		type1_fixeds_of(-0x1000, 0x11000),
		type1_fixeds_of(0x1234, 0xFEDC, 0x8000, 0x8000),
	}
	for b in blend_inputs {
		out := make([]Fixed, mm.num_masters + 1, context.temp_allocator)
		multiple_master_blend_to_weights(mm, b, out)
		golden_line(d, "blend_to_weights %s %s", type1_fixeds(b), type1_fixeds(out))
	}
	design_inputs := [?][]Fixed {
		type1_fixeds_of(),
		type1_fixeds_of(300 << 16),
		type1_fixeds_of(0x8000, -0x8000),
		type1_fixeds_of(0x1D78000, 0x3348000, 0x12345678),
		type1_fixeds_of(min(i32), max(i32)),
		type1_fixeds_of(500 << 16, 700 << 16, 900 << 16, 100 << 16),
	}
	for dsn in design_inputs {
		out := make([]Fixed, num_axes, context.temp_allocator)
		multiple_master_design_to_blend(mm, dsn, out)
		golden_line(d, "design_to_blend %s %s", type1_fixeds(dsn), type1_fixeds(out))
	}
}

@(private = "file")
type1_width_line :: proc(d: ^Golden_Dump, label: string, w: Maybe(Fixed), err: Error) {
	if err == .None {
		golden_line(d, "  %s %s", label, type1_opt_fixed(w))
	} else {
		golden_line(d, "  %s err %s", label, type1_error(err))
	}
}

@(private = "file")
type1_f32_result :: proc(w: Maybe(f32), err: Error) -> string {
	if err == .None {
		return type1_opt_f32(w)
	}
	return fmt.tprintf("err %s", type1_error(err))
}

@(private = "file")
type1_eext_line :: proc(d: ^Golden_Dump, b: Maybe(font_types.Bounding_Box(Fixed)), err: Error) {
	if err != .None {
		golden_line(d, "  eext err %s", type1_error(err))
	} else if v, has := b.?; has {
		golden_line(d, "  eext %s", type1_bbox_fixed(v))
	} else {
		golden_line(d, "  eext -")
	}
}

@(private = "file")
type1_dump_glyph :: proc(d: ^Golden_Dump, font: ^Type1_Font, gid: font_types.Glyph_Id) {
	golden_line(d, "g %d", u32(gid))
	golden_line(d, "  raw")
	{
		rec := Type1_Rec {
			command_sink = {vtable = &type1_rec_vtable},
			d = d,
		}
		w, err := type1_font_evaluate_charstring(font, gid, &rec.command_sink)
		type1_width_line(d, "=", w, err)
	}
	{
		w, err := type1_font_evaluate_width(font, gid)
		type1_width_line(d, "width", w, err)
	}
	for ppem in type1_ppems {
		a, err := type1_font_advance(font, gid, ppem)
		golden_line(d, "  advance %s %s", type1_opt_f32(ppem), type1_f32_result(a, err))
	}
	{
		b, err := type1_font_evaluate_extents(font, gid)
		type1_eext_line(d, b, err)
	}
	for ppem in type1_ppems {
		b, err := type1_font_extents(font, gid, ppem)
		if err != .None {
			golden_line(d, "  ext %s err %s", type1_opt_f32(ppem), type1_error(err))
		} else if v, has := b.?; has {
			golden_line(d, "  ext %s %s", type1_opt_f32(ppem), type1_bbox_f32(v))
		} else {
			golden_line(d, "  ext %s -", type1_opt_f32(ppem))
		}
	}
	for ppem in ([2]Maybe(f32){nil, 16.0}) {
		golden_line(d, "  draw %s", type1_opt_f32(ppem))
		elements := make([dynamic]Path_Element, context.temp_allocator)
		sink := dynamic_path_sink_make(&elements)
		a, err := type1_font_draw(font, gid, ppem, &sink.path_sink)
		type1_path_lines(d, elements[:])
		golden_line(d, "  = %s", type1_f32_result(a, err))
	}
}

@(private = "file")
type1_dump_instance_glyph :: proc(d: ^Golden_Dump, instance: ^Type1_Instance, k: int, gid: font_types.Glyph_Id) {
	golden_line(d, "inst %d g %d weights %s", k, u32(gid), type1_fixeds(instance.weights))
	golden_line(d, "  raw")
	{
		rec := Type1_Rec {
			command_sink = {vtable = &type1_rec_vtable},
			d = d,
		}
		w, err := type1_instance_evaluate_charstring(instance, gid, &rec.command_sink)
		type1_width_line(d, "=", w, err)
	}
	{
		w, err := type1_instance_evaluate_width(instance, gid)
		type1_width_line(d, "width", w, err)
	}
	{
		a, err := type1_instance_advance(instance, gid, 16.0)
		golden_line(d, "  advance %s", type1_f32_result(a, err))
	}
	{
		b, err := type1_instance_evaluate_extents(instance, gid)
		type1_eext_line(d, b, err)
	}
	{
		b, err := type1_instance_extents(instance, gid, 16.0)
		if err != .None {
			golden_line(d, "  ext err %s", type1_error(err))
		} else if v, has := b.?; has {
			golden_line(d, "  ext %s", type1_bbox_f32(v))
		} else {
			golden_line(d, "  ext -")
		}
	}
	golden_line(d, "  draw")
	elements := make([dynamic]Path_Element, context.temp_allocator)
	sink := dynamic_path_sink_make(&elements)
	a, err := type1_instance_draw(instance, gid, nil, &sink.path_sink)
	type1_path_lines(d, elements[:])
	golden_line(d, "  = %s", type1_f32_result(a, err))
}
