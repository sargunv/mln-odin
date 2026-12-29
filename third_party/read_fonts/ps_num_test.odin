#+test
#+private file
package mln_third_party_read_fonts

// The charmaps that the search and the walk are tested with are those
// read-fonts builds from the glyph names, taken from
// testdata/ps-01/charmap.txt: this package doesn't build one. The golden tests
// compare with testdata/ps-01 (testdata/ps-01/README.md).

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

Fixed :: font_types.Fixed

// ---- numbers ----

@(test)
port__ps__num__tests__int_operands :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Test the boundary conditions of the ranged int operators
	empty := Font_Data{[]u8{}}
	min_byte := Font_Data{[]u8{0}}
	max_byte := Font_Data{[]u8{255}}
	// 32..=246 => -107..=107
	{
		cursor := font_data_cursor(empty)
		v, err := parse_int(&cursor, 32)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, v, -107)
	}
	{
		cursor := font_data_cursor(empty)
		v, err := parse_int(&cursor, 246)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, v, 107)
	}
	// 247..=250 => +108 to +1131
	{
		cursor := font_data_cursor(min_byte)
		v, err := parse_int(&cursor, 247)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, v, 108)
	}
	{
		cursor := font_data_cursor(max_byte)
		v, err := parse_int(&cursor, 250)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, v, 1131)
	}
	// 251..=254 => -1131 to -108
	{
		cursor := font_data_cursor(min_byte)
		v, err := parse_int(&cursor, 251)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, v, -108)
	}
	{
		cursor := font_data_cursor(max_byte)
		v, err := parse_int(&cursor, 254)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, v, -1131)
	}
}

// Parses `bytes_`, failing the test on an error.
parse_bcd :: proc(t: ^testing.T, bytes_: []u8, loc := #caller_location) -> Bcd_Components {
	cursor := font_data_cursor(Font_Data{bytes_})
	components, err := bcd_components_parse(&cursor)
	testing.expect_value(t, err, Error.None, loc = loc)
	return components
}

@(test)
port__ps__num__tests__binary_coded_decimal_operands :: proc(t: ^testing.T) {
	testkit.begin(t)
	// From <https://learn.microsoft.com/en-us/typography/opentype/spec/cff2#table-5-nibble-definitions>:
	//
	// "A real number is terminated by one (or two) 0xf nibbles so that it is always padded
	// to a full byte. Thus, the value -2.25 is encoded by the byte sequence (1e e2 a2 5f)
	// and the value 0.140541E-3 by the sequence (1e 0a 14 05 41 c3 ff)."
	//
	// The initial 1e byte in the examples above is the dictionary operator to trigger
	// parsing of BCD so it is dropped in the tests here.
	{
		c := parse_bcd(t, []u8{0xe2, 0xa2, 0x5f})
		testing.expect_value(t, bcd_components_value(&c, false), font_types.fixed_from_f64(-2.25))
	}
	{
		c := parse_bcd(t, []u8{0x0a, 0x14, 0x05, 0x41, 0xc3, 0xff})
		testing.expect_value(t, bcd_components_value(&c, false), font_types.fixed_from_f64(0.140541E-3))
	}
	// Check that we match FreeType for 375e-4.
	// Note: we used to parse 0.0375... but the new FT matching code
	// has less precision
	{
		c := parse_bcd(t, []u8{0x37, 0x5c, 0x4f})
		testing.expect_value(t, bcd_components_value(&c, false), font_types.fixed_from_f64(0.0370025634765625))
	}
}

@(test)
port__ps__num__tests__scaled_binary_coded_decimal_operands :: proc(t: ^testing.T) {
	testkit.begin(t)
	// For blue scale, we compute values with an internal factor of 1000 to match
	// FreeType, which gives us more precision for fractional bits
	{
		c := parse_bcd(t, []u8{0xA, 0x06, 0x25, 0xf})
		testing.expect_value(t, bcd_components_value(&c, true), font_types.fixed_from_f64(0.0625))
	}
	// Just an additional check to test increased precision. Compare to
	// the test above where this value generates 0.0370...
	{
		c := parse_bcd(t, []u8{0x37, 0x5c, 0x4f})
		testing.expect_value(t, bcd_components_value(&c, true), font_types.fixed_from_f64(0.037506103515625))
	}
}

@(test)
port__ps__num__tests__dynamically_scaled_binary_coded_decimal_operands :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 0.0625
	{
		c := parse_bcd(t, []u8{0xA, 0x06, 0x25, 0xf})
		value, scaling := bcd_components_dynamically_scaled_value(&c)
		testing.expect_value(t, value, font_types.fixed_from_f64(6250.0))
		testing.expect_value(t, scaling, -5)
	}
	// 0.0375
	{
		c := parse_bcd(t, []u8{0x37, 0x5c, 0x4f})
		value, scaling := bcd_components_dynamically_scaled_value(&c)
		testing.expect_value(t, value, font_types.fixed_from_f64(375.0))
		testing.expect_value(t, scaling, -4)
	}
	// .001953125
	{
		c := parse_bcd(t, []u8{0xa0, 0x1, 0x95, 0x31, 0x25, 0xff})
		value, scaling := bcd_components_dynamically_scaled_value(&c)
		testing.expect_value(t, value, font_types.Fixed(1280000000))
		testing.expect_value(t, scaling, -7)
	}
}

@(test)
port__ps__num__tests__binary_coded_decimal_exponent_overflow_consumes_number :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 1E100100 followed by a byte that would otherwise decode as an
	// operand
	{
		bytes := Font_Data{[]u8{0x1b, 0x10, 0x01, 0x00, 0xff, 0x8b}}
		cursor := font_data_cursor(bytes)
		components, err := bcd_components_parse(&cursor)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, bcd_components_value(&components, false), BCD_OVERFLOW)
		pos, pos_err := cursor_position(&cursor)
		testing.expect(t, pos_err == nil)
		testing.expect_value(t, pos, 5)
	}
	// -1E100100
	{
		bytes := Font_Data{[]u8{0xe1, 0xb1, 0x00, 0x10, 0x0f}}
		cursor := font_data_cursor(bytes)
		components, err := bcd_components_parse(&cursor)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, bcd_components_value(&components, false), -BCD_OVERFLOW)
		testing.expect_value(t, cursor_remaining_bytes(&cursor), 0)
	}
	// 1E-100100
	{
		bytes := Font_Data{[]u8{0x1c, 0x10, 0x01, 0x00, 0xff}}
		cursor := font_data_cursor(bytes)
		components, err := bcd_components_parse(&cursor)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, bcd_components_value(&components, false), BCD_UNDERFLOW)
		testing.expect_value(t, cursor_remaining_bytes(&cursor), 0)
	}
	// 0E100100
	{
		bytes := Font_Data{[]u8{0x0b, 0x10, 0x01, 0x00, 0xff}}
		cursor := font_data_cursor(bytes)
		components, err := bcd_components_parse(&cursor)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, bcd_components_value(&components, false), font_types.FIXED_ZERO)
		testing.expect_value(t, cursor_remaining_bytes(&cursor), 0)
	}
}

// See <https://github.com/googlefonts/fontations/issues/1617>
@(test)
port__ps__num__tests__blue_scale_fraction_length_of_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 0.0037
	c := parse_bcd(t, []u8{0x37, 0xC3, 0xFF})
	testing.expect_value(t, bcd_components_value(&c, true), font_types.fixed_from_f64(0.0370025634765625))
}

// ---- strings ----

@(test)
port__ps__string__tests__standard_strings :: proc(t: ^testing.T) {
	testkit.begin(t)
	for std_string, i in standard_strings {
		sid := Sid(u16(i))
		s, _, ok := sid_resolve_standard(sid)
		testing.expect(t, ok)
		testing.expect_value(t, string(s), std_string)
	}
}

@(test)
port__ps__string__tests__not_a_standard_string :: proc(t: ^testing.T) {
	testkit.begin(t)
	sid := Sid(u16(len(standard_strings)))
	_, _, ok := sid_resolve_standard(sid)
	testing.expect(t, !ok)
	_, index, _ := sid_resolve_standard(sid)
	testing.expect_value(t, index, 0)
}

// ---- transforms ----

@(test)
port__ps__transform__tests__compute_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, i32(ps_transform_compute_scale(1000.0, 1000)), 64 << 16)
	testing.expect_value(t, i32(ps_transform_compute_scale(500.0, 1000)), 32 << 16)
	testing.expect_value(t, i32(ps_transform_compute_scale(2000.0, 1000)), 128 << 16)
	testing.expect_value(t, i32(ps_transform_compute_scale(16.0, 1000)), 67109)
}

@(test)
port__ps__transform__tests__h_metric_identity_integral :: proc(t: ^testing.T) {
	testkit.begin(t)
	identity := PS_TRANSFORM_IDENTITY
	for metric in ([4]Fixed{font_types.FIXED_ZERO, font_types.FIXED_ONE, font_types.FIXED_NEG_ONE, font_types.fixed_from_i32(42)}) {
		testing.expect_value(t, ps_transform_h_metric(&identity, metric), metric)
	}
}

@(test)
port__ps__transform__tests__h_metric_identity_fractional :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Like FT, metrics are rounded to font units before applying matrix
	// and scale
	identity := PS_TRANSFORM_IDENTITY
	for metric in ([3]Fixed{font_types.fixed_from_f64(42.5), font_types.fixed_from_f64(-20.1), font_types.fixed_from_f64(18.8)}) {
		testing.expect_value(t, ps_transform_h_metric(&identity, metric), font_types.fixed_round(metric))
	}
}

matrix_from_f64 :: proc(elements: [6]f64) -> Font_Matrix {
	fixed: [6]Fixed
	for e, i in elements {
		fixed[i] = font_types.fixed_from_f64(e)
	}
	return font_types.matrix_from_elements(fixed)
}

// Checks each `(metric, transformed_metric)` pair through `transform`.
check_h_metrics :: proc(t: ^testing.T, transform: ^Ps_Transform, pairs: [][2]f64, loc := #caller_location) {
	for pair in pairs {
		metric, transformed_metric := pair[0], pair[1]
		testing.expect_value(
			t,
			font_types.fixed_to_f64(ps_transform_h_metric(transform, font_types.fixed_from_f64(metric))),
			transformed_metric,
			loc = loc,
		)
	}
}

@(test)
port__ps__transform__tests__h_metric_matrix_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := Ps_Transform {
		matrix_ = matrix_from_f64({2.0, 0.0, 0.0, 1.0, 0.0, 0.0}),
		scale   = nil,
	}
	// metric.round() * 2
	pairs := [?][2]f64{{42.5, 86.0}, {-20.1, -40.0}, {18.8, 38.0}}
	check_h_metrics(t, &transform, pairs[:])
}

@(test)
port__ps__transform__tests__h_metric_matrix_scale_offset :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := Ps_Transform {
		matrix_ = matrix_from_f64({2.0, 0.0, 0.0, 1.0, 10.0 / 65536.0, 0.0}),
		scale   = nil,
	}
	// metric.round() * 2 + 10
	pairs := [?][2]f64{{42.5, 96.0}, {-20.1, -30.0}, {18.8, 48.0}}
	check_h_metrics(t, &transform, pairs[:])
}

@(test)
port__ps__transform__tests__h_metric_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := Ps_Transform {
		matrix_ = PS_TRANSFORM_IDENTITY.matrix_,
		// Scale by 0.5
		scale   = font_types.fixed_from_i32(32),
	}
	// metric.round() / 2
	pairs := [?][2]f64{{42.5, 21.5}, {-20.1, -10.0}, {18.8, 9.5}}
	check_h_metrics(t, &transform, pairs[:])
}

@(test)
port__ps__transform__tests__h_metric_scale_matrix_scale_offset :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := Ps_Transform {
		matrix_ = matrix_from_f64({4.0, 0.0, 0.0, 1.0, 10.0 / 65536.0, 0.0}),
		// Scale by 0.5
		scale   = font_types.fixed_from_i32(32),
	}
	// (metric.round() * 4 + 10) / 2
	pairs := [?][2]f64{{42.5, 91.0}, {-20.1, -35.0}, {18.8, 43.0}}
	check_h_metrics(t, &transform, pairs[:])
}

// See <https://github.com/googlefonts/fontations/issues/1595>
@(test)
port__ps__transform__tests__degenerate_matrix_check_doesnt_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Values taken from font in the above issue
	matrix_ := font_types.matrix_from_elements(
		[6]Fixed {
			font_types.Fixed(639999672),
			font_types.FIXED_ZERO,
			font_types.FIXED_ZERO,
			font_types.Fixed(639999672),
			font_types.FIXED_ZERO,
			font_types.FIXED_ZERO,
		},
	)
	// Just don't panic with overflow
	is_degenerate(&matrix_)
	// Try again with all max values
	all_max := font_types.matrix_from_elements([6]Fixed{0 ..< 6 = font_types.FIXED_MAX})
	is_degenerate(&all_max)
	// And all min values
	all_min := font_types.matrix_from_elements([6]Fixed{0 ..< 6 = font_types.FIXED_MIN})
	is_degenerate(&all_min)
}

@(test)
port__ps__transform__tests__normalize_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	// This matrix has a y scale of 0.5 so we should produce a new matrix
	// with a y scale of 1.0 and a scale factor of 2
	matrix_ := Scaled_Font_Matrix {
		matrix_ = font_types.matrix_from_elements([6]Fixed{65536, 0, 0, 32768, 0, 0}),
		scale   = 1,
	}
	normalized := scaled_font_matrix_normalize(&matrix_)
	expected_normalized := [6]Fixed{131072, 0, 0, 65536, 0, 0}
	testing.expect_value(t, font_types.matrix_elements(&normalized.matrix_), expected_normalized)
	testing.expect_value(t, normalized.scale, 2)
}

@(test)
port__ps__transform__tests__combine_matrix :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := matrix_from_f64({0.5, 0.75, -1.0, 2.0, 0.0, 0.0})
	b := matrix_from_f64({1.5, -1.0, 0.25, -1.0, 1.0, 2.0})
	expected := matrix_from_f64({1.75, -0.875, 1.125, -1.8125, -1.5, 4.75})
	result := combine_scaled(&a, &b, 1)
	testing.expect_value(t, font_types.matrix_elements(&result), font_types.matrix_elements(&expected))
}

// ---- encodings ----

Name_Pair :: struct {
	code: u8,
	name: string,
}

@(test)
port__ps__encoding__tests__standard_encoding_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	pairs := [?]Name_Pair {
		{0, ".notdef"},
		{32, "space"},
		{33, "exclam"},
		{34, "quotedbl"},
		{35, "numbersign"},
		{42, "asterisk"},
		{43, "plus"},
		{44, "comma"},
		{45, "hyphen"},
		{46, "period"},
		{47, "slash"},
		{48, "zero"},
		{49, "one"},
		{57, "nine"},
		{58, "colon"},
		{61, "equal"},
		{62, "greater"},
		{65, "A"},
		{77, "M"},
		{90, "Z"},
		{95, "underscore"},
		{96, "quoteleft"},
		{97, "a"},
		{109, "m"},
		{122, "z"},
		{164, "fraction"},
		{165, "yen"},
		{166, "florin"},
		{174, "fi"},
		{175, "fl"},
		{188, "ellipsis"},
		{207, "caron"},
		{208, "emdash"},
		{225, "AE"},
		{255, ".notdef"},
	}
	check_names(t, pairs[:], .Standard)
}

@(test)
port__ps__encoding__tests__expert_encoding_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	pairs := [?]Name_Pair {
		{0, ".notdef"},
		{32, "space"},
		{44, "comma"},
		{45, "hyphen"},
		{46, "period"},
		{47, "fraction"},
		{48, "zerooldstyle"},
		{57, "nineoldstyle"},
		{58, "colon"},
		{59, "semicolon"},
		{60, "commasuperior"},
		{61, "threequartersemdash"},
		{62, "periodsuperior"},
		{63, "questionsmall"},
		{65, "asuperior"},
		{84, "tsuperior"},
		{86, "ff"},
		{87, "fi"},
		{88, "fl"},
		{89, "ffi"},
		{90, "ffl"},
		{91, "parenleftinferior"},
		{96, "Gravesmall"},
		{97, "Asmall"},
		{109, "Msmall"},
		{122, "Zsmall"},
		{123, "colonmonetary"},
		{124, "onefitted"},
		{125, "rupiah"},
		{126, "Tildesmall"},
		{188, "onequarter"},
		{200, "zerosuperior"},
		{201, "onesuperior"},
		{219, "nineinferior"},
		{220, "centinferior"},
		{221, "dollarinferior"},
		{222, "periodinferior"},
		{223, "commainferior"},
		{224, "Agravesmall"},
		{225, "Aacutesmall"},
		{226, "Acircumflexsmall"},
		{227, "Atildesmall"},
		{255, "Ydieresissmall"},
	}
	check_names(t, pairs[:], .Expert)
}

@(test)
port__ps__encoding__tests__iso_latin1_encoding_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	pairs := [?]Name_Pair {
		{0, ".notdef"},
		{32, "space"},
		{42, "asterisk"},
		{43, "plus"},
		{44, "comma"},
		{46, "period"},
		{48, "zero"},
		{49, "one"},
		{57, "nine"},
		{58, "colon"},
		{62, "greater"},
		{63, "question"},
		{64, "at"},
		{65, "A"},
		{77, "M"},
		{90, "Z"},
		{95, "underscore"},
		{97, "a"},
		{109, "m"},
		{122, "z"},
		{123, "braceleft"},
		{124, "bar"},
		{125, "braceright"},
		{126, "asciitilde"},
		{160, "nonbreakingspace"},
		{166, "brokenbar"},
		{173, "softhyphen"},
		{187, "guillemotright"},
		{205, "Iacute"},
		{226, "acircumflex"},
		{238, "icircumflex"},
		{239, "idieresis"},
		{240, "eth"},
		{249, "ugrave"},
		{255, "ydieresis"},
	}
	check_names(t, pairs[:], .Iso_Latin1)
}

@(test)
port__ps__encoding__tests__iso_latin1_upper_range_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Glyph names for codes 0xA1..=0xFF per the PostScript language
	// ISOLatin1Encoding vector, which agrees with the AGL names for
	// U+00A1..=U+00FF over this range (0xAD is the special cased
	// soft hyphen).
	// odinfmt: disable
	EXPECTED :: [95]string {
		"exclamdown", "cent", "sterling", "currency", "yen",
		"brokenbar", "section", "dieresis", "copyright", "ordfeminine",
		"guillemotleft", "logicalnot", "softhyphen", "registered", "macron",
		"degree", "plusminus", "twosuperior", "threesuperior", "acute",
		"mu", "paragraph", "periodcentered", "cedilla", "onesuperior",
		"ordmasculine", "guillemotright", "onequarter", "onehalf", "threequarters",
		"questiondown", "Agrave", "Aacute", "Acircumflex", "Atilde",
		"Adieresis", "Aring", "AE", "Ccedilla", "Egrave",
		"Eacute", "Ecircumflex", "Edieresis", "Igrave", "Iacute",
		"Icircumflex", "Idieresis", "Eth", "Ntilde", "Ograve",
		"Oacute", "Ocircumflex", "Otilde", "Odieresis", "multiply",
		"Oslash", "Ugrave", "Uacute", "Ucircumflex", "Udieresis",
		"Yacute", "Thorn", "germandbls", "agrave", "aacute",
		"acircumflex", "atilde", "adieresis", "aring", "ae",
		"ccedilla", "egrave", "eacute", "ecircumflex", "edieresis",
		"igrave", "iacute", "icircumflex", "idieresis", "eth",
		"ntilde", "ograve", "oacute", "ocircumflex", "otilde",
		"odieresis", "divide", "oslash", "ugrave", "uacute",
		"ucircumflex", "udieresis", "yacute", "thorn", "ydieresis",
	}
	// odinfmt: enable
	expected := EXPECTED
	for code in 0xA1 ..= 0xFF {
		want := expected[code - 0xA1]
		name := predefined_encoding_name(.Iso_Latin1, u8(code))
		testing.expectf(t, name == want, "expected %s, got %s for %d", want, name, code)
	}
}

check_names :: proc(t: ^testing.T, pairs: []Name_Pair, encoding: Predefined_Encoding, loc := #caller_location) {
	for pair in pairs {
		code, expected_name := pair.code, pair.name
		name := predefined_encoding_name(encoding, code)
		testing.expectf(t, name == expected_name, "expected %s, got %s for %d", expected_name, name, code, loc = loc)
	}
}

// ---- charmaps ----

// The charmap read-fonts builds for `names`, read from
// testdata/ps-01/charmap.txt. Free it with `unicode_charmap_destroy`.
charmap_for_names :: proc(t: ^testing.T, names: string, loc := #caller_location) -> (cmap: Unicode_Charmap, ok: bool) {
	text := read_golden_text(t, "ps-01/charmap.txt", loc) or_return
	defer delete(text)
	want := strings.concatenate({"charmap ", names}, context.temp_allocator)
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if line != want {
			continue
		}
		mapping_line, _ := strings.split_lines_iterator(&rest)
		return charmap_from_mapping_line(mapping_line), true
	}
	testing.expectf(t, false, "no charmap for %q in ps-01/charmap.txt", names, loc = loc)
	return
}

// Steps through `cmap` as FreeType does, stopping at glyph zero.
walk :: proc(cmap: ^Unicode_Charmap) -> [][2]u32 {
	entries := make([dynamic][2]u32, context.temp_allocator)
	code := u32(0)
	for next, glyph in unicode_charmap_next_char(cmap, code) {
		if glyph == font_types.GLYPH_ID_NOTDEF {
			break
		}
		append(&entries, [2]u32{next, u32(glyph)})
		code = next
	}
	return entries[:]
}

Walk_Case :: struct {
	names:  string,
	mapped: [][2]u32,
	walked: [][2]u32,
}

// The glyphs FreeType's psnames module finds and steps through for these
// glyph names, where several glyphs share a character.
@(test)
port__ps__charmap__tests__search_and_walk_match_freetype :: proc(t: ^testing.T) {
	testkit.begin(t)
	V :: VARIANT_BIT
	cases := [9]Walk_Case {
		// The search lands on the second glyph and the walk on the first.
		{".notdef A A", {{0x41, 2}}, {{0x41, 1}}},
		{".notdef D D D D D", {{0x44, 3}}, {{0x44, 1}}},
		{".notdef C.alt C.swash C.alt", {{0x43, 1}}, {{0x43, 1}}},
		{".notdef A.alt A.sc A", {{0x41, 3}, {0x41 | V, 1}}, {{0x41, 3}}},
		{".notdef A.alt A.alt A.alt A.alt B", {{0x41, 1}, {0x41 | V, 3}, {0x42, 5}}, {{0x41, 1}, {0x42, 5}}},
		// Glyph zero ends the walk.
		{"space A B", {{0x41, 1}, {0x42, 2}}, {}},
		{
			".notdef uniD800 u110000 uni0000 A",
			{{0x41, 4}, {0xD800, 1}, {0x110000, 2}, {0, 0}},
			{{0x41, 4}, {0xD800, 1}, {0x110000, 2}},
		},
		{
			".notdef hyphen x a1 spade",
			{{0x2D, 1}, {0xAD, 1}, {0x2701, 3}, {0x2660, 4}},
			{{0x2D, 1}, {0x78, 2}, {0xAD, 1}, {0x2660, 4}, {0x2701, 3}},
		},
		// Searching for B and G steps below the current entry, which FreeType's
		// search takes as the entry below on 32 bit targets and as past the end
		// on 64 bit ones; the results are those of 64 bit targets. Its walk
		// wraps on both.
		{
			".notdef A uni0041 B uni0042 C uni0043 G uni0047 H",
			{{0x41, 2}, {0x42, 3}, {0x43, 5}, {0x44, 0}, {0x47, 7}, {0x48, 9}},
			{{0x41, 1}, {0x42, 4}, {0x43, 5}, {0x47, 7}, {0x48, 9}},
		},
	}
	for c in cases {
		cmap := charmap_for_names(t, c.names) or_continue
		for pair in c.mapped {
			ch, glyph := pair[0], pair[1]
			got, found := unicode_charmap_map(&cmap, ch)
			got_u32 := u32(got) if found else 0
			testing.expectf(t, got_u32 == glyph, "%s: %x: got %d, want %d", c.names, ch, got_u32, glyph)
		}
		walked := walk(&cmap)
		testing.expectf(t, slice_equal(walked, c.walked), "%s: walked %v, want %v", c.names, walked, c.walked)
		unicode_charmap_destroy(&cmap)
	}
}

slice_equal :: proc(a, b: [][2]u32) -> bool {
	if len(a) != len(b) {
		return false
	}
	for x, i in a {
		if x != b[i] {
			return false
		}
	}
	return true
}

// ---- goldens (testdata/ps-01/README.md) ----

// The golden `testdata/<rel>`, or `ok = false` (failing the test) when it
// can't be read. Free it with `delete`.
read_golden_text :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (text: string, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return "", false
	}
	return string(data), true
}

// Rebuilds the golden `testdata/<rel>` from its input lines and compares the
// text with it.
golden_check :: proc(t: ^testing.T, rel: string, loc := #caller_location) {
	text, ok := read_golden_text(t, rel, loc)
	if !ok {
		return
	}
	defer delete(text)
	golden_check_inputs(t, rel, text, loc)
}

// The same for the input lines of `text`.
golden_check_inputs :: proc(t: ^testing.T, rel: string, text: string, loc := #caller_location) {
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "  ") {
			continue
		}
		golden_line(&d, "%s", line)
		run_input(t, &d, line)
	}
	golden_expect(t, rel, strings.to_string(d.text), loc)
}

// Writes the results of one input line.
run_input :: proc(t: ^testing.T, d: ^Golden_Dump, line: string) {
	fields := strings.split(line, " ", context.temp_allocator)
	args := fields[1:]
	switch fields[0] {
	case "font", "charmap":
	case "case":
		dump_tokens(d, parse_hex_bytes(args))
	case "dict":
		dump_tokens(d, parse_hex_bytes(args[1:]))
	case "matrix":
		cursor := font_data_cursor(Font_Data{parse_hex_bytes(args)})
		m, ok := scaled_font_matrix_parse(&cursor)
		if ok {
			strings.write_string(&d.text, "  scaled ")
			write_scaled(&d.text, &m)
			strings.write_byte(&d.text, '\n')
		} else {
			golden_line(d, "  none")
		}
	case "combine":
		a := parse_scaled(args[0:7])
		b := parse_scaled(args[7:14])
		result := scaled_font_matrix_combine(&a, &b)
		strings.write_string(&d.text, "  result ")
		write_scaled(&d.text, &result)
		strings.write_byte(&d.text, '\n')
	case "normalize":
		a := parse_scaled(args[0:7])
		result := scaled_font_matrix_normalize(&a)
		strings.write_string(&d.text, "  result ")
		write_scaled(&d.text, &result)
		strings.write_byte(&d.text, '\n')
	case "scale":
		ppem := transmute(f32)parse_hex_u32(args[0])
		upem := i32(parse_dec(args[1]))
		golden_line(d, "  result %08x", fixed_bits(ps_transform_compute_scale(ppem, upem)))
	case "hmetric":
		transform := Ps_Transform {
			matrix_ = parse_matrix(args[0:6]),
		}
		if args[6] != "none" {
			transform.scale = parse_fixed(args[6])
		}
		metric := parse_fixed(args[7])
		golden_line(d, "  result %08x", fixed_bits(ps_transform_h_metric(&transform, metric)))
	case "blues":
		values := parse_fixed_list(args)
		blues := blues_make(values)
		strings.write_string(&d.text, "  values ")
		write_blues(&d.text, &blues)
		strings.write_byte(&d.text, '\n')
	case "snaps":
		values := parse_fixed_list(args)
		snaps := stem_snaps_make(values)
		strings.write_string(&d.text, "  values [")
		for v, i in stem_snaps_values(&snaps) {
			if i > 0 {
				strings.write_byte(&d.text, ' ')
			}
			fmt.sbprintf(&d.text, "%08x", fixed_bits(v))
		}
		strings.write_string(&d.text, "]\n")
	case "params":
		p := HINTING_PARAMS_DEFAULT
		b := &d.text
		strings.write_string(b, "  blues=")
		write_blues(b, &p.blues)
		strings.write_string(b, " family_blues=")
		write_blues(b, &p.family_blues)
		strings.write_string(b, " other_blues=")
		write_blues(b, &p.other_blues)
		strings.write_string(b, " family_other_blues=")
		write_blues(b, &p.family_other_blues)
		fmt.sbprintf(
			b,
			" blue_scale=%08x blue_shift=%08x blue_fuzz=%08x language_group=%d\n",
			fixed_bits(p.blue_scale),
			fixed_bits(p.blue_shift),
			fixed_bits(p.blue_fuzz),
			p.language_group,
		)
	case "encoding":
		encoding: Predefined_Encoding
		switch args[0] {
		case "Standard":
			encoding = .Standard
		case "Expert":
			encoding = .Expert
		case "IsoLatin1":
			encoding = .Iso_Latin1
		case:
			testing.expectf(t, false, "unknown encoding %s", args[0])
		}
		code := u8(parse_dec(args[1]))
		name := predefined_encoding_name(encoding, code)
		if sid, ok := predefined_encoding_sid(encoding, code); ok {
			golden_line(d, "  name=%s sid=%d", name, u16(sid))
		} else {
			golden_line(d, "  name=%s sid=none", name)
		}
	case "sid":
		standard, index, ok := sid_resolve_standard(Sid(u16(parse_dec(args[0]))))
		if ok {
			golden_line(d, "  standard %s", string(standard))
		} else {
			golden_line(d, "  index %d", index)
		}
	case "sid_from_i32":
		golden_line(d, "  %d", u16(Sid(u16(i32(parse_dec(args[0]))))))
	case "mapping":
		cmap := charmap_from_mapping_line(line)
		defer unicode_charmap_destroy(&cmap)
		queries := make([dynamic]u32, context.temp_allocator)
		append(&queries, 0)
		for entry in cmap.mapping[:] {
			base := entry.codepoint & ~VARIANT_BIT
			append(&queries, base - 1, base, base + 1, entry.codepoint)
		}
		append(&queries, 0x10FFFF, max(u32))
		for ch in queries {
			if glyph, ok := unicode_charmap_map(&cmap, ch); ok {
				golden_line(d, "  map %x %d", ch, u32(glyph))
			} else {
				golden_line(d, "  map %x none", ch)
			}
		}
	case:
		testing.expectf(t, false, "unknown golden input line %q", line)
	}
}

// Writes the tokens of `data` as `ps::cff::dict::tokens` reads them: an
// operand through `parse_int` or `bcd_components_parse`, else an operator
// (with its escaped byte).
dump_tokens :: proc(d: ^Golden_Dump, data: []u8) {
	cursor := font_data_cursor(Font_Data{data})
	for cursor_remaining_bytes(&cursor) != 0 {
		b0, read_err := cursor_read(&cursor, u8)
		if read_err != nil {
			write_error_line(d, error_from_read_error(read_err))
			continue
		}
		if b0 == 12 {
			b1, b1_err := cursor_read(&cursor, u8)
			if b1_err != nil {
				write_error_line(d, error_from_read_error(b1_err))
				continue
			}
			golden_line(d, "  op 12 %d", b1)
			continue
		}
		switch b0 {
		case 28, 29, 32 ..= 254:
			v, err := parse_int(&cursor, b0)
			if err != .None {
				write_error_line(d, err)
				continue
			}
			golden_line(d, "  int I32(%d)", v)
		case 30:
			c, err := bcd_components_parse(&cursor)
			if err != .None {
				write_error_line(d, err)
				continue
			}
			strings.write_string(&d.text, "  bcd ")
			write_bcd_debug(&d.text, &c)
			fmt.sbprintf(
				&d.text,
				" value=%08x scaled=%08x\n",
				fixed_bits(bcd_components_value(&c, false)),
				fixed_bits(bcd_components_value(&c, true)),
			)
		case:
			golden_line(d, "  op %d", b0)
		}
	}
}

// Writes the error's name, as the oracle does.
write_error_line :: proc(d: ^Golden_Dump, err: Error) {
	name: string
	switch err {
	case .None:
		name = "None"
	case .Malformed:
		name = "Malformed"
	case .Missing_Resource:
		name = "MissingResource"
	case .Invalid_Operation:
		name = "InvalidOperation"
	case .Limit_Exceeded:
		name = "LimitExceeded"
	case .Insufficient_Memory:
		name = "InsufficientMemory"
	}
	golden_line(d, "  err %s", name)
}

// Writes the components, as the oracle does.
write_bcd_debug :: proc(b: ^strings.Builder, c_: ^Bcd_Components) {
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

write_scaled :: proc(b: ^strings.Builder, m: ^Scaled_Font_Matrix) {
	for e in font_types.matrix_elements(&m.matrix_) {
		fmt.sbprintf(b, "%08x ", fixed_bits(e))
	}
	fmt.sbprintf(b, "%d", m.scale)
}

write_blues :: proc(b: ^strings.Builder, blues: ^Blues) {
	strings.write_byte(b, '[')
	for v, i in blues_values(blues) {
		if i > 0 {
			strings.write_byte(b, ' ')
		}
		fmt.sbprintf(b, "%08x:%08x", fixed_bits(v.bottom), fixed_bits(v.top))
	}
	strings.write_byte(b, ']')
}

fixed_bits :: proc(x: Fixed) -> u32 {
	return u32(i32(x))
}

parse_hex_u32 :: proc(s: string) -> u32 {
	v, _ := strconv.parse_u64_of_base(s, 16)
	return u32(v)
}

parse_dec :: proc(s: string) -> i64 {
	v, _ := strconv.parse_i64_of_base(s, 10)
	return v
}

parse_fixed :: proc(s: string) -> Fixed {
	return font_types.Fixed(i32(parse_hex_u32(s)))
}

// The bytes of hex fields; an empty field (the trailing space of an empty
// list) is none.
parse_hex_bytes :: proc(fields: []string) -> []u8 {
	out := make([dynamic]u8, 0, len(fields), context.temp_allocator)
	for f in fields {
		if f != "" {
			append(&out, u8(parse_hex_u32(f)))
		}
	}
	return out[:]
}

parse_fixed_list :: proc(fields: []string) -> []Fixed {
	out := make([]Fixed, len(fields), context.temp_allocator)
	for f, i in fields {
		out[i] = parse_fixed(f)
	}
	return out
}

parse_matrix :: proc(fields: []string) -> Font_Matrix {
	elements: [6]Fixed
	for i in 0 ..< 6 {
		elements[i] = parse_fixed(fields[i])
	}
	return font_types.matrix_from_elements(elements)
}

parse_scaled :: proc(fields: []string) -> Scaled_Font_Matrix {
	return Scaled_Font_Matrix{matrix_ = parse_matrix(fields[0:6]), scale = i32(parse_dec(fields[6]))}
}

// A charmap holding the entries of a `mapping <ch>:<glyph> ...` line.
// Free it with `unicode_charmap_destroy`.
charmap_from_mapping_line :: proc(line: string) -> Unicode_Charmap {
	cmap := Unicode_Charmap {
		mapping = make([dynamic]Unicode_Charmap_Mapping),
	}
	fields := strings.split(line, " ", context.temp_allocator)
	for field in fields[1:] {
		colon := strings.index_byte(field, ':')
		ch := parse_hex_u32(field[:colon])
		glyph := u32(parse_dec(field[colon + 1:]))
		append(&cmap.mapping, Unicode_Charmap_Mapping{ch, font_types.Glyph_Id(glyph)})
	}
	return cmap
}

@(test)
port__ps__num__numbers_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_check(t, "ps-01/numbers.txt")
}

@(test)
port__ps__transform__matrices_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_check(t, "ps-01/matrices.txt")
}

@(test)
port__ps__transform__transforms_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_check(t, "ps-01/transforms.txt")
}

@(test)
port__ps__hinting__hinting_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_check(t, "ps-01/hinting.txt")
}

@(test)
port__ps__encoding__encodings_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_check(t, "ps-01/encodings.txt")
}

@(test)
port__ps__charmap__charmap_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_check(t, "ps-01/charmap.txt")
}

// The input lines of the golden of a macOS font, which are read from the font, as
// its golden is a digest: the font of its file has a `CFF ` table and is not
// CID-keyed. In temp memory.
system_font_inputs :: proc(t: ^testing.T, name: string, data: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_dict :: proc(b: ^strings.Builder, label: string, dict: []u8) {
		write_hex :: proc(b: ^strings.Builder, data: []u8) {
			for byte in data {
				fmt.sbprintf(b, " %02x", byte)
			}
			strings.write_byte(b, '\n')
		}
		fmt.sbprintf(b, "dict %s", label)
		write_hex(b, dict)
		// Each FontMatrix operator with its operands.
		start := 0
		it := tokens(dict)
		for token in tokens_iter_next(&it) {
			operator := token.(Operator) or_continue
			end := len(dict) - cursor_remaining_bytes(&it.cursor)
			if operator == .Font_Matrix {
				strings.write_string(b, "matrix")
				write_hex(b, dict[start:end])
			}
			start = end
		}
	}
	font, font_err := font_ref_make(data)
	testing.expectf(t, font_err == nil, "%s: %v", name, font_err)
	table, has_table := font_ref_table_data(&font, CFF_TAG)
	testing.expectf(t, has_table, "%s: no CFF table", name)
	cff, cff_err := font_read_read(Cff, table)
	testing.expectf(t, cff_err == nil, "%s: %v", name, cff_err)
	top, has_top := v1_index_get(&cff.top_dicts, 0)
	testing.expectf(t, has_top, "%s: no Top DICT", name)
	fmt.sbprintf(&b, "font %s member 0 CFF\n", name)
	write_dict(&b, "m0-cff0-top", top)
	it := entries(top, nil)
	for entry in entries_iter_next(&it) {
		if range, is_private := entry.(Range(int)); is_private && range.end <= len(table.bytes) {
			write_dict(&b, "m0-cff0-private", table.bytes[range.start:range.end])
		}
	}
	return strings.to_string(b)
}

// The DICTs of the corpus fonts with a `CFF ` or `CFF2` table, listed in
// testdata/ps-01/fonts.txt.
@(test)
port__ps__num__font_dicts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	index, ok := read_golden_text(t, "ps-01/fonts.txt")
	if !ok {
		return
	}
	defer delete(index)
	rest := index
	count := 0
	for name in strings.split_lines_iterator(&rest) {
		count += 1
		rel := fmt.tprintf("ps-01/%s.ps.txt", name)
		if !strings.has_prefix(name, GOLDEN_SYSTEM_PREFIX) {
			golden_check(t, rel)
			continue
		}
		for entry in golden_corpus {
			if entry.name == name {
				data := golden_read(t, entry) or_break
				defer delete(data)
				golden_check_inputs(t, rel, system_font_inputs(t, name, data))
			}
		}
	}
	testing.expect(t, count > 0)
}
