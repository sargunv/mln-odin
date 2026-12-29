#+test
#+private file
package mln_third_party_read_fonts

// The fonts are fixtures of mln-rs;
// testdata/glyf-bytecode-01/hint-reliant.txt holds the oracle's verdicts for
// the name cases.

import "core:bytes"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf16"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

ENGINE :: "crates/core/engine"
RENDER_TEST :: "tools/render-test"

// A TrueType font with `cvt `, `fpgm`, `prep`, `name` and `OS/2` tables that is
// not hint reliant.
TINOS_SUBSET :: "tests/fixtures/fraction.ttf"
// Another font with a `cvt ` table, in RENDER_TEST.
CVAR :: "testdata/assets/glyphs/Noto Sans Regular/myanmar.ttf"
// A font without TrueType outlines.
NOTO_SERIF_DISPLAY_TRIMMED :: "tests/fixtures/cjk-100.otf"

// The errors.

// The message names the program, the glyph, the offset and the opcode.
@(test)
port__tables__glyf__bytecode__error__tests__error_message_carries_its_context :: proc(t: ^testing.T) {
	testkit.begin(t)
	error := Hint_Error {
		program  = .Glyph,
		glyph_id = font_types.Glyph_Id(42),
		pc       = 17,
		opcode   = Opcode.SVTCA0,
		kind     = Hint_Error_Kind_Divide_By_Zero{},
	}
	b := strings.builder_make(context.temp_allocator)
	hint_error_format(&b, error)
	testing.expect_value(t, strings.to_string(b), "glyf[42]@17:SVTCA[y]: attempt to divide by 0")
}

// Without a glyph or an opcode there is nothing in their place.
@(test)
port__tables__glyf__bytecode__error__tests__error_message_omits_what_it_does_not_have :: proc(t: ^testing.T) {
	testkit.begin(t)
	error := Hint_Error {
		program  = .Control_Value,
		glyph_id = nil,
		pc       = 0,
		opcode   = nil,
		kind     = Hint_Error_Kind_Value_Stack_Underflow{},
	}
	b := strings.builder_make(context.temp_allocator)
	hint_error_format(&b, error)
	testing.expect_value(t, strings.to_string(b), "prep@0: value stack underflow")
}

// A truncated instruction reads as running out of bytecode.
@(test)
port__tables__glyf__bytecode__error__tests__decode_errors_become_unexpected_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		hint_error_kind_from_decode_error(.Invalid),
		Hint_Error_Kind(Hint_Error_Kind_Unexpected_End_Of_Bytecode{}),
	)
}

// The decoder.

Mixed_Case :: struct {
	opcode: Opcode,
	values: []i16,
}

@(test)
port__tables__glyf__bytecode__decode__tests__mixed_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	enc: Encoder
	defer encoder_destroy(&enc)
	npushb_values: [255]i16
	slice.fill(npushb_values[:], 55)
	npushw_values: [32]i16
	slice.fill(npushw_values[:], min(i16))
	pushb100_values := [?]i16{1, 2, 3, 255, 5}
	pushw010_values := [?]i16{-1, 4508, -3}
	pushw011_values := [?]i16{min(i16), min(i16) / 2, max(i16), max(i16) / 2}
	// intermix push and non-push ops of various sizes to test boundary
	// conditions
	cases := [?]Mixed_Case {
		{.PUSHB100, pushb100_values[:]},
		{.PUSHW010, pushw010_values[:]},
		{.IUP0, {}},
		{.NPUSHB, npushb_values[:]},
		{.MDRP00110, {}},
		{.NPUSHW, npushw_values[:]},
		{.LOOPCALL, {}},
		{.FLIPOFF, {}},
		{.PUSHW011, pushw011_values[:]},
		{.GETVARIATION, {}},
	}
	for c in cases {
		if len(c.values) != 0 {
			encoder_encode_push(&enc, c.values)
		} else {
			encoder_encode(&enc, c.opcode)
		}
	}
	all_ins := make([dynamic]Instruction, context.temp_allocator)
	it := decode_all(enc.bytes[:], 0)
	for ins, err in decode_all_next(&it) {
		if !testing.expect_value(t, err, Decode_Error.None) {
			return
		}
		append(&all_ins, ins)
	}
	for i in 0 ..< min(len(all_ins), len(cases)) {
		ins := all_ins[i]
		testing.expect_value(t, ins.opcode, cases[i].opcode)
		values := make([dynamic]i16, context.temp_allocator)
		vals := inline_operands_values(ins.inline_operands)
		for v in inline_operands_values_next(&vals) {
			append(&values, i16(v))
		}
		testing.expect(t, slice.equal(values[:], cases[i].values))
	}
}

@(test)
port__tables__glyf__bytecode__decode__tests__non_push_ops :: proc(t: ^testing.T) {
	testkit.begin(t)
	// test decoding of all single byte (non-push) opcodes
	non_push_ops := make([dynamic]u8, context.temp_allocator)
	for b in 0 ..= 255 {
		if !opcode_is_push(Opcode(u8(b))) {
			append(&non_push_ops, u8(b))
		}
	}
	decoded := make([dynamic]u8, context.temp_allocator)
	it := decode_all(non_push_ops[:], 0)
	for ins, err in decode_all_next(&it) {
		if !testing.expect_value(t, err, Decode_Error.None) {
			return
		}
		append(&decoded, u8(ins.opcode))
	}
	testing.expect(t, slice.equal(non_push_ops[:], decoded[:]))
}

@(test)
port__tables__glyf__bytecode__decode__tests__real_bytecode :: proc(t: ^testing.T) {
	testkit.begin(t)
	// taken from NotoSerif-Regular, glyph Rturnedsmall, gid 1272
	bytecode := [?]u8 {
		181,
		5,
		1,
		9,
		3,
		1,
		76,
		75,
		176,
		45,
		80,
		88,
		64,
		35,
		0,
		3,
		0,
		9,
		7,
		3,
		9,
		105,
		6,
		4,
		2,
		1,
		1,
		2,
		97,
		5,
		1,
		2,
		2,
		109,
		77,
		11,
		8,
		2,
		7,
		7,
		0,
		95,
		10,
		1,
		0,
		0,
		107,
		0,
		78,
		27,
		64,
		41,
		0,
		7,
		8,
		0,
		8,
		7,
		114,
		0,
		3,
		0,
		9,
		8,
		3,
		9,
		105,
		6,
		4,
		2,
		1,
		1,
		2,
		97,
		5,
		1,
		2,
		2,
		109,
		77,
		11,
		1,
		8,
		8,
		0,
		95,
		10,
		1,
		0,
		0,
		107,
		0,
		78,
		89,
		64,
		31,
		37,
		36,
		1,
		0,
		40,
		38,
		36,
		44,
		37,
		44,
		34,
		32,
		27,
		25,
		24,
		23,
		22,
		20,
		17,
		16,
		12,
		10,
		9,
		8,
		0,
		35,
		1,
		35,
		12,
		13,
		22,
		43,
	}
	// comments below contain the ttx assembly
	expected := [?]string {
		// PUSHB[ ]	/* 6 values pushed */
		// 5 1 9 3 1 76
		"PUSHB[5] 5 1 9 3 1 76",
		// MPPEM[ ]	/* MeasurePixelPerEm */
		"MPPEM",
		// PUSHB[ ]	/* 1 value pushed */
		// 45
		"PUSHB[0] 45",
		// LT[ ]	/* LessThan */
		"LT",
		// IF[ ]	/* If */
		"IF",
		//   NPUSHB[ ]	/* 35 values pushed */
		//   0 3 0 9 7 3 9 105 6 4 2 1 1 2 97 5 1 2 2 109 77 11 8 2 7
		//   7 0 95 10 1 0 0 107 0 78
		"NPUSHB 0 3 0 9 7 3 9 105 6 4 2 1 1 2 97 5 1 2 2 109 77 11 8 2 7 7 0 95 10 1 0 0 107 0 78",
		// ELSE[ ]	/* Else */
		"ELSE",
		//   NPUSHB[ ]	/* 41 values pushed */
		//   0 7 8 0 8 7 114 0 3 0 9 8 3 9 105 6 4 2 1 1 2 97 5 1 2
		//   2 109 77 11 1 8 8 0 95 10 1 0 0 107 0 78
		"NPUSHB 0 7 8 0 8 7 114 0 3 0 9 8 3 9 105 6 4 2 1 1 2 97 5 1 2 2 109 77 11 1 8 8 0 95 10 1 0 0 107 0 78",
		// EIF[ ]	/* EndIf */
		"EIF",
		// NPUSHB[ ]	/* 31 values pushed */
		// 37 36 1 0 40 38 36 44 37 44 34 32 27 25 24 23 22 20 17 16 12 10 9 8 0
		// 35 1 35 12 13 22
		"NPUSHB 37 36 1 0 40 38 36 44 37 44 34 32 27 25 24 23 22 20 17 16 12 10 9 8 0 35 1 35 12 13 22",
		// CALL[ ]	/* CallFunction */
		"CALL",
	}
	decoded := make([dynamic]Instruction, context.temp_allocator)
	it := decode_all(bytecode[:], 0)
	for ins, err in decode_all_next(&it) {
		if !testing.expect_value(t, err, Decode_Error.None) {
			return
		}
		append(&decoded, ins)
	}
	decoded_asm := make([dynamic]string, context.temp_allocator)
	for ins in decoded {
		b := strings.builder_make(context.temp_allocator)
		instruction_format(&b, ins)
		append(&decoded_asm, strings.to_string(b))
	}
	testing.expect(t, slice.equal(decoded_asm[:], expected[:]))
}

// Simple encoder used for testing.
Encoder :: struct {
	bytes: [dynamic]u8,
}

encoder_destroy :: proc(self: ^Encoder) {
	delete(self.bytes)
	self^ = {}
}

encoder_encode :: proc(self: ^Encoder, opcode: Opcode) {
	assert(!opcode_is_push(opcode), "use the encode_push method instead")
	append(&self.bytes, u8(opcode))
}

encoder_encode_push :: proc(self: ^Encoder, values: []i16) {
	if len(values) == 0 {
		return
	}
	is_bytes := true
	for x in values {
		if !(x >= 0 && x <= i16(max(u8))) {
			is_bytes = false
			break
		}
	}
	if len(values) < 256 {
		if is_bytes {
			if len(values) <= 8 {
				opcode := Opcode(u8(Opcode.PUSHB000) + u8(len(values)) - 1)
				append(&self.bytes, u8(opcode))
			} else {
				append(&self.bytes, u8(Opcode.NPUSHB))
				append(&self.bytes, u8(len(values)))
			}
			for x in values {
				append(&self.bytes, u8(x))
			}
		} else {
			if len(values) <= 8 {
				opcode := Opcode(u8(Opcode.PUSHW000) + u8(len(values)) - 1)
				append(&self.bytes, u8(opcode))
			} else {
				append(&self.bytes, u8(Opcode.NPUSHW))
				append(&self.bytes, u8(len(values)))
			}
			for value in values {
				bits := u16(value)
				append(&self.bytes, u8(bits >> 8))
				append(&self.bytes, u8(bits & 0xFF))
			}
		}
	} else {
		panic("too many values to push in a single instruction")
	}
}

// Instructions and their operands.

@(test)
port__tables__glyf__bytecode__instruction__tests__byte_operands :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]u8{5, 2, 85, 92, 26, 42, min(u8), max(u8)}
	mock := mock_inline_operands_from_bytes(values[:])
	defer mock_inline_operands_destroy(&mock)
	decoded := make([dynamic]i32, context.temp_allocator)
	it := inline_operands_values(mock_inline_operands_operands(&mock))
	for v in inline_operands_values_next(&it) {
		append(&decoded, v)
	}
	expected := make([dynamic]i32, context.temp_allocator)
	for x in values {
		append(&expected, i32(x))
	}
	testing.expect(t, slice.equal(expected[:], decoded[:]))
}

@(test)
port__tables__glyf__bytecode__instruction__tests__word_operands :: proc(t: ^testing.T) {
	testkit.begin(t)
	values := [?]i16{-5, 2, 2845, 92, -26, 42, min(i16), max(i16)}
	mock := mock_inline_operands_from_words(values[:])
	defer mock_inline_operands_destroy(&mock)
	decoded := make([dynamic]i32, context.temp_allocator)
	it := inline_operands_values(mock_inline_operands_operands(&mock))
	for v in inline_operands_values_next(&it) {
		append(&decoded, v)
	}
	expected := make([dynamic]i32, context.temp_allocator)
	for x in values {
		append(&expected, i32(x))
	}
	testing.expect(t, slice.equal(expected[:], decoded[:]))
}

// Hint reliant fonts.

CVT_TABLE :: font_types.Tag{'c', 'v', 't', ' '}

// The entries of the `cvt ` table.
read_cvt :: proc(font: ^Font_Ref) -> (cvt: []font_types.Big_Endian(i16), err: Read_Error) {
	data := table_provider_expect_data_for_tag(font, CVT_TABLE) or_return
	return font_data_read_array(data, font_types.Big_Endian(i16), Range(int){0, len(data.bytes)})
}

// The identity of a cvt is summed from its entries, which has to agree
// with the byte checksum FreeType takes.
@(test)
port__tables__glyf__hint_reliant__tests__cvt_identity_matches_the_byte_checksum :: proc(t: ^testing.T) {
	testkit.begin(t)
	Fixture :: struct {
		crate, rel: string,
	}
	for fixture in ([?]Fixture{{ENGINE, TINOS_SUBSET}, {RENDER_TEST, CVAR}}) {
		data, read_ok := testkit.read_crate_file(t, fixture.crate, fixture.rel)
		if !read_ok {
			return
		}
		defer delete(data)
		font, font_err := font_ref_make(data)
		if !testing.expect_value(t, font_err, nil) {
			return
		}
		cvt, cvt_err := read_cvt(&font)
		if !testing.expect_value(t, cvt_err, nil) {
			return
		}
		bytes_, found := font_ref_data_for_tag(&font, CVT_TABLE)
		if !testing.expect(t, found) {
			return
		}
		testing.expect_value(t, table_id_from_cvt(cvt), table_id_from_data(bytes_.bytes))
	}
	// An odd entry count pads the last word.
	cvt := [?]font_types.Big_Endian(i16) {
		font_types.big_endian_from(i16(0x0102)),
		font_types.big_endian_from(i16(0x0304)),
		font_types.big_endian_from(i16(0x0506)),
	}
	bytes_ := [?]u8{1, 2, 3, 4, 5, 6}
	testing.expect_value(t, table_id_from_cvt(cvt[:]), table_id_from_data(bytes_[:]))
}

// A font with its outlines in GLYF and LOCA qualifies.
@(test)
port__tables__glyf__hint_reliant__tests__uppercase_glyf_fonts_qualify :: proc(t: ^testing.T) {
	testkit.begin(t)
	tinos, ok := testkit.read_crate_file(t, ENGINE, TINOS_SUBSET)
	if !ok {
		return
	}
	defer delete(tinos)
	data := uppercase_glyf(tinos)
	defer delete(data)
	font, font_err := font_ref_make(data)
	if !testing.expect_value(t, font_err, nil) {
		return
	}
	_, glyf_err := table_provider_expect_table(&font, Glyf)
	testing.expect(t, glyf_err != nil)
	testing.expect(t, with_names(t, data, {{3, 0x409, 1, "MingLiU"}}))
}

// `data` with its `glyf` and `loca` tables renamed `GLYF` and `LOCA`.
uppercase_glyf :: proc(data: []u8) -> []u8 {
	count := int(u16(data[4]) << 8 | u16(data[5]))
	records := make([dynamic][16]u8, 0, count, context.temp_allocator)
	for i in 0 ..< count {
		record: [16]u8
		copy(record[:], data[12 + 16 * i:][:16])
		append(&records, record)
	}
	for &record in records {
		switch string(record[:4]) {
		case "glyf":
			copy(record[:4], "GLYF")
		case "loca":
			copy(record[:4], "LOCA")
		}
	}
	// The directory stays sorted by tag.
	slice.sort_by(records[:], proc(a, b: [16]u8) -> bool {
		a, b := a, b
		return bytes.compare(a[:], b[:]) < 0
	})
	font := slice.clone(data)
	for i in 0 ..< len(records) {
		copy(font[12 + 16 * i:][:16], records[i][:])
	}
	return font
}

// A name record: platform, language, name id and string.
Name_Record_Case :: struct {
	platform: u16,
	language: u16,
	id:       u16,
	value:    string,
}

// Returns whether a font with Tinos's tables and a `name` table
// containing `records` is hint reliant.
//
// Each record is a platform, language, name id and string.
hint_reliant_with_names :: proc(t: ^testing.T, records: []Name_Record_Case) -> bool {
	data, ok := testkit.read_crate_file(t, ENGINE, TINOS_SUBSET)
	if !ok {
		return false
	}
	defer delete(data)
	return with_names(t, data, records)
}

// The `name` table holding `records`: Macintosh strings as bytes with encoding
// 0, others as UTF-16BE with encoding 1. Returns temp memory.
name_table :: proc(records: []Name_Record_Case) -> []u8 {
	strings_ := make([dynamic][]u8, 0, len(records), context.temp_allocator)
	for record in records {
		switch record.platform {
		case 1:
			append(&strings_, transmute([]u8)record.value)
		case:
			units := make([]u16, 2 * len(record.value) + 2, context.temp_allocator)
			n := utf16.encode_string(units, record.value)
			bytes_ := make([dynamic]u8, 0, 2 * n, context.temp_allocator)
			for unit in units[:n] {
				append(&bytes_, u8(unit >> 8), u8(unit))
			}
			append(&strings_, bytes_[:])
		}
	}
	count := u16(len(records))
	name := make([dynamic]u8, context.temp_allocator)
	append(&name, 0, 0)
	push_u16(&name, count)
	push_u16(&name, 6 + 12 * count)
	offset: u16 = 0
	for record, i in records {
		string_ := strings_[i]
		encoding: u16 = 0 if record.platform == 1 else 1
		for field in ([?]u16{record.platform, encoding, record.language, record.id, u16(len(string_)), offset}) {
			push_u16(&name, field)
		}
		offset += u16(len(string_))
	}
	for string_ in strings_ {
		append(&name, ..string_)
	}
	return name[:]
}

push_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

push_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

// Whether `data`, with a name table holding `records`, is hint reliant.
with_names :: proc(t: ^testing.T, data: []u8, records: []Name_Record_Case) -> bool {
	name := name_table(records)
	font, err := font_ref_make(data)
	if !testing.expect_value(t, err, nil) {
		return false
	}
	provider := With_Name{font, name}
	return is_hint_reliant(&provider)
}

// A font's tables with a replacement `name` table.
With_Name :: struct {
	font: Font_Ref,
	name: []u8, // Borrowed: valid until the test's temp memory is freed.
}

// impl(TableProvider)
@(private = "package")
with_name_data_for_tag :: proc(self: ^With_Name, tag: font_types.Tag) -> (data: Font_Data, ok: bool) {
	if tag == NAME_TAG {
		return Font_Data{bytes = self.name}, true
	}
	return font_ref_data_for_tag(&self.font, tag)
}

// FreeType's family name: the whole string, its non-ASCII characters
// read as `?`, from the record and name id FreeType picks.
@(test)
port__tables__glyf__hint_reliant__tests__family_names_are_read_as_freetype_reads_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	FAMILY :: 1
	TYPOGRAPHIC :: 16
	testing.expect(t, !hint_reliant_with_names(t, {{3, 0x409, FAMILY, "Arial"}}))
	testing.expect(t, hint_reliant_with_names(t, {{3, 0x409, FAMILY, "MingLiU"}}))
	// Longer than any name on the list.
	testing.expect(t, hint_reliant_with_names(t, {{3, 0x409, FAMILY, "ABCDEF+DFKaiShu-SB-Estd-BF"}}))
	// The list's "HuaTianKaiTi?" ends in a character FreeType could not
	// read as ASCII.
	testing.expect(t, hint_reliant_with_names(t, {{3, 0x409, FAMILY, "HuaTianKaiTi体"}}))
	testing.expect(t, !hint_reliant_with_names(t, {{3, 0x409, FAMILY, "HuaTianKaiTi"}}))
	// The typographic family wins over the family.
	testing.expect(t, !hint_reliant_with_names(t, {{3, 0x409, FAMILY, "MingLiU"}, {3, 0x409, TYPOGRAPHIC, "Arial"}}))
	// A Macintosh English record wins over a non-English Windows one,
	testing.expect(t, !hint_reliant_with_names(t, {{3, 0x404, FAMILY, "MingLiU"}, {1, 0, FAMILY, "Arial"}}))
	// and loses to an English one.
	testing.expect(t, hint_reliant_with_names(t, {{3, 0x409, FAMILY, "MingLiU"}, {1, 0, FAMILY, "Arial"}}))
}

// FreeType checks only fonts with TrueType outlines.
@(test)
port__tables__glyf__hint_reliant__tests__only_truetype_fonts_are_hint_reliant :: proc(t: ^testing.T) {
	testkit.begin(t)
	FAMILY :: 1
	mingliu := [?]Name_Record_Case{{3, 0x409, FAMILY, "MingLiU"}}
	tinos, tinos_ok := testkit.read_crate_file(t, ENGINE, TINOS_SUBSET)
	if !tinos_ok {
		return
	}
	defer delete(tinos)
	testing.expect(t, with_names(t, tinos, mingliu[:]))
	noto, noto_ok := testkit.read_crate_file(t, ENGINE, NOTO_SERIF_DISPLAY_TRIMMED)
	if !noto_ok {
		return
	}
	defer delete(noto)
	testing.expect(t, !with_names(t, noto, mingliu[:]))
}

@(test)
port__tables__glyf__hint_reliant__tests__ensure_max_name_len :: proc(t: ^testing.T) {
	testkit.begin(t)
	max_len := 0
	for name in hint_reliant_names {
		max_len = max(max_len, len(name))
	}
	testing.expect_value(t, max_len, MAX_HINT_RELIANT_NAME_LEN)
}

@(test)
port__tables__glyf__hint_reliant__tests__skip_pdf_tags :: proc(t: ^testing.T) {
	testkit.begin(t)
	matches :: proc(name: string) -> bool {
		return matches_hint_reliant_name_list(transmute([]u8)name)
	}
	// A tag is skipped, so a listed name inside it does not count.
	testing.expect(t, !matches("DLCABC+Arial"))
	testing.expect(t, matches("ABCDEF+MingLiU"))
	// Not a tag: lowercase, digits, a misplaced plus.
	testing.expect(t, matches("DLCabc+Arial"))
	testing.expect(t, matches("DLC12A+Arial"))
	testing.expect(t, matches("DLCABCD+Arial"))
	// A name shorter than eight is never tagged.
	testing.expect(t, matches("DLCAB+X"))
	// The name after a tag can be longer than any on the list.
	testing.expect(t, matches("ABCDEF+DFKaiShu-SB-Estd-BF"))
}

@(test)
port__tables__glyf__hint_reliant__tests__all_hint_reliant_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	for name in hint_reliant_names {
		testing.expect(t, matches_hint_reliant_name_list(transmute([]u8)name))
	}
}

@(test)
port__tables__glyf__hint_reliant__tests__non_hint_reliant_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	for not_tricky in ([?]string{"Roboto", "Arial", "Helvetica", "Blah", ""}) {
		testing.expect(t, !matches_hint_reliant_name_list(transmute([]u8)not_tricky))
	}
}

// Golden tests.

// Fonts larger than this many bytes, and macOS system fonts, have their
// program lines folded into digests.
HASHED_ABOVE :: 65536

// FNV-1a 64 of `bytes_`.
fnv :: proc(bytes_: []u8) -> u64 {
	h := u64(0xcbf2_9ce4_8422_2325)
	for b in bytes_ {
		h ~= u64(b)
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

write_hex :: proc(b: ^strings.Builder, bytes_: []u8) {
	for x in bytes_ {
		fmt.sbprintf(b, "%02x", x)
	}
}

// Lines written to the dump, or, when `hashed`, folded into one digest
// line per block of 256 lines. Each line is built in `line` first.
Lines :: struct {
	d:      ^Golden_Dump,
	hashed: bool,
	block:  Golden_Dump,
	count:  u32,
	line:   strings.Builder,
}

lines_make :: proc(d: ^Golden_Dump, hashed: bool) -> Lines {
	return Lines{d = d, hashed = hashed, block = golden_dump_make(), line = strings.builder_make()}
}

lines_destroy :: proc(l: ^Lines) {
	golden_dump_destroy(&l.block)
	strings.builder_destroy(&l.line)
}

// Ends the line built in `l.line`.
lines_end :: proc(l: ^Lines) {
	text := strings.to_string(l.line)
	if !l.hashed {
		golden_line(l.d, "%s", text)
	} else {
		golden_line(&l.block, "%s", text)
		l.count += 1
		if l.count == 256 {
			lines_flush(l)
		}
	}
	strings.builder_reset(&l.line)
}

lines_flush :: proc(l: ^Lines) {
	if l.count == 0 {
		return
	}
	golden_line(l.d, "block %d fnv=%016x", l.count, fnv(transmute([]u8)strings.to_string(l.block.text)))
	strings.builder_reset(&l.block.text)
	l.count = 0
}

// One decoded instruction: its offset, opcode byte, Display text and
// operand count.
write_instruction :: proc(b: ^strings.Builder, ins: Instruction) {
	fmt.sbprintf(b, "%d %02x ", ins.pc, u8(ins.opcode))
	instruction_format(b, ins)
	fmt.sbprintf(
		b,
		" n=%d empty=%v",
		inline_operands_len(ins.inline_operands),
		inline_operands_is_empty(ins.inline_operands),
	)
}

// The text of a decode error: its Display and the `Hint_Error_Kind` it
// converts to.
write_decode_error :: proc(b: ^strings.Builder, err: Decode_Error) {
	strings.write_string(b, "error ")
	decode_error_format(b, err)
	strings.write_string(b, " kind=")
	hint_error_kind_format(b, hint_error_kind_from_decode_error(err))
}

// Every instruction of `bytecode` from 0 (`decode_all`), until the end or
// the first error, then a summary line.
dump_program :: proc(l: ^Lines, bytecode: []u8) {
	count := 0
	failed := false
	it := decode_all(bytecode, 0)
	for ins, err in decode_all_next(&it) {
		if err == .None {
			write_instruction(&l.line, ins)
			lines_end(l)
			count += 1
		} else {
			write_decode_error(&l.line, err)
			lines_end(l)
			failed = true
			break
		}
	}
	fmt.sbprintf(&l.line, "end count=%d failed=%v", count, failed)
	lines_end(l)
}

dump_bytecode_file :: proc(d: ^Golden_Dump, data: []u8, hashed: bool) {
	golden_line(d, "file %d", len(data))
	fonts := font_ref_fonts(data)
	for i := 0;; i += 1 {
		font, err, more := font_ref_fonts_next(&fonts)
		if !more {
			break
		}
		if err != nil {
			fmt.sbprintf(&d.text, "font %d error ", i)
			read_error_format(&d.text, err)
			strings.write_byte(&d.text, '\n')
			continue
		}
		golden_line(d, "font %d", i)
		golden_line(d, "hint_reliant %v", is_hint_reliant(&font))
		Program_Table :: struct {
			label: string,
			tag:   font_types.Tag,
		}
		for table in ([?]Program_Table{{"fpgm", {'f', 'p', 'g', 'm'}}, {"prep", {'p', 'r', 'e', 'p'}}}) {
			data, found := font_ref_table_data(&font, table.tag)
			if !found {
				golden_line(d, "%s missing", table.label)
				continue
			}
			golden_line(d, "%s len=%d", table.label, len(data.bytes))
			lines := lines_make(d, hashed)
			defer lines_destroy(&lines)
			dump_program(&lines, data.bytes)
			lines_flush(&lines)
		}
		dump_glyph_programs(d, &font, hashed)
	}
}

// Each glyph program the `loca`/`glyf` pair leads to.
dump_glyph_programs :: proc(d: ^Golden_Dump, font: ^Font_Ref, hashed: bool) {
	head, has_head := font_ref_table_data(font, font_types.Tag{'h', 'e', 'a', 'd'})
	if !has_head {
		golden_line(d, "head missing")
		return
	}
	format, format_err := font_data_read_at(head, i16, 50)
	if format_err != nil {
		strings.write_string(&d.text, "head error ")
		read_error_format(&d.text, format_err)
		strings.write_byte(&d.text, '\n')
		return
	}
	is_long := format == 1
	loca_data, has_loca := font_ref_table_data(font, LOCA_TAG)
	glyf_data, has_glyf := font_ref_table_data(font, GLYF_TAG)
	if !has_loca || !has_glyf {
		golden_line(d, "glyf missing")
		return
	}
	loca, loca_err := loca_read(loca_data, is_long)
	if loca_err != nil {
		strings.write_string(&d.text, "loca error ")
		read_error_format(&d.text, loca_err)
		strings.write_byte(&d.text, '\n')
		return
	}
	glyf, glyf_err := font_read_read(Glyf, glyf_data)
	if glyf_err != nil {
		strings.write_string(&d.text, "glyf error ")
		read_error_format(&d.text, glyf_err)
		strings.write_byte(&d.text, '\n')
		return
	}
	instructed, errors: u32
	lines := lines_make(d, hashed)
	defer lines_destroy(&lines)
	for gid in 0 ..< u32(loca_len(&loca)) {
		glyph, err := loca_get_glyf(&loca, font_types.Glyph_Id(gid), &glyf)
		if err != nil {
			fmt.sbprintf(&lines.line, "g %d error ", gid)
			read_error_format(&lines.line, err)
			lines_end(&lines)
			errors += 1
			continue
		}
		g := glyph.? or_continue
		kind: string
		bytecode: []u8
		switch &v in g {
		case Simple_Glyph:
			kind, bytecode = "simple", simple_glyph_instructions(&v)
		case Composite_Glyph:
			kind, bytecode = "composite", composite_glyph_instructions(&v)
		}
		if len(bytecode) == 0 {
			continue
		}
		instructed += 1
		fmt.sbprintf(&lines.line, "g %d %s len=%d", gid, kind, len(bytecode))
		lines_end(&lines)
		dump_program(&lines, bytecode)
	}
	lines_flush(&lines)
	golden_line(d, "glyphs %d instructed=%d errors=%d", loca_len(&loca), instructed, errors)
}

@(test)
port__tables__glyf__bytecode__programs_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		defer delete(data)
		hashed := entry.source == .System || len(data) > HASHED_ABOVE
		d := golden_dump_make()
		defer golden_dump_destroy(&d)
		dump_bytecode_file(&d, data, hashed)
		rel := fmt.tprintf("glyf-bytecode-01/%s.bytecode.txt", entry.name)
		golden_expect(t, rel, strings.to_string(d.text))
		free_all(context.temp_allocator)
	}
}

// Edges.

// Decodes `bytecode` from `pc` with a `Decoder`, until the end or the
// first error.
dump_decode :: proc(d: ^Golden_Dump, bytecode: []u8, pc: int) {
	b := &d.text
	strings.write_string(b, "input ")
	write_hex(b, bytecode)
	fmt.sbprintf(b, " pc=%d\n", pc)
	decoder := Decoder {
		bytecode = bytecode,
		pc       = pc,
	}
	for ins, err in decoder_decode(&decoder) {
		strings.write_string(b, "  ")
		if err == .None {
			write_instruction(b, ins)
			strings.write_byte(b, '\n')
		} else {
			write_decode_error(b, err)
			strings.write_byte(b, '\n')
			break
		}
	}
	fmt.sbprintf(b, "  end pc=%d\n", decoder.pc)
}

// The kinds of the golden, in its order. An offset of -1 is the largest one
// there.
edge_kinds :: proc() -> []Hint_Error_Kind {
	usize_max := -1
	kinds := make([dynamic]Hint_Error_Kind, context.temp_allocator)
	append(
		&kinds,
		Hint_Error_Kind_Unexpected_End_Of_Bytecode{},
		Hint_Error_Kind_Unhandled_Opcode(.SVTCA0),
		Hint_Error_Kind_Unhandled_Opcode(.INS28),
		Hint_Error_Kind_Unhandled_Opcode(.MIRP11111),
		Hint_Error_Kind_Definition_In_Glyph_Program{},
		Hint_Error_Kind_Nested_Definition{},
		Hint_Error_Kind_Definition_Too_Large{},
		Hint_Error_Kind_Too_Many_Definitions{},
		Hint_Error_Kind_Invalid_Definition(0),
		Hint_Error_Kind_Invalid_Definition(usize_max),
		Hint_Error_Kind_Value_Stack_Overflow{},
		Hint_Error_Kind_Value_Stack_Underflow{},
		Hint_Error_Kind_Call_Stack_Overflow{},
		Hint_Error_Kind_Call_Stack_Underflow{},
		Hint_Error_Kind_Invalid_Stack_Value(0),
		Hint_Error_Kind_Invalid_Stack_Value(-1),
		Hint_Error_Kind_Invalid_Stack_Value(min(i32)),
		Hint_Error_Kind_Invalid_Stack_Value(max(i32)),
		Hint_Error_Kind_Invalid_Point_Index(7),
		Hint_Error_Kind_Invalid_Point_Index(usize_max),
		Hint_Error_Kind_Invalid_Point_Range{3, 2},
		Hint_Error_Kind_Invalid_Point_Range{0, usize_max},
		Hint_Error_Kind_Invalid_Contour_Index(12),
		Hint_Error_Kind_Invalid_Cvt_Index(65535),
		Hint_Error_Kind_Invalid_Storage_Index(1),
		Hint_Error_Kind_Divide_By_Zero{},
		Hint_Error_Kind_Invalid_Zone_Index(2),
		Hint_Error_Kind_Invalid_Zone_Index(-7),
		Hint_Error_Kind_Negative_Loop_Counter{},
		Hint_Error_Kind_Invalid_Jump{},
		Hint_Error_Kind_Exceeded_Execution_Budget{},
	)
	return kinds[:]
}

parse_input_line :: proc(line: string) -> (bytes_: []u8, pc: int, ok: bool) {
	// `input <hex> pc=<n>`, the hex empty for an empty input.
	if !strings.has_prefix(line, "input ") {
		return
	}
	body := line[len("input "):]
	separator := strings.last_index(body, " pc=")
	if separator < 0 {
		return
	}
	err: hex.Error
	bytes_, err = hex.decode(transmute([]u8)body[:separator], context.temp_allocator)
	if err != nil {
		return
	}
	pc, ok = strconv.parse_int(body[separator + len(" pc="):], 10)
	return
}

@(test)
port__tables__glyf__bytecode__edges_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/glyf-bytecode-01/edges.txt")
	golden, err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, err == nil, "could not read %s", path) {
		return
	}
	defer delete(golden)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	for b in 0 ..= 255 {
		op := Opcode(u8(b))
		fmt.sbprintf(&d.text, "opcode %02x %s ", b, opcode_name(op))
		opcode_format(&d.text, op)
		fmt.sbprintf(&d.text, " push=%v\n", opcode_is_push(op))
	}
	rest := string(golden)
	inputs := 0
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, "input ") {
			continue
		}
		bytes_, pc, ok := parse_input_line(line)
		if !testing.expectf(t, ok, "bad input line %q", line) {
			return
		}
		dump_decode(&d, bytes_, pc)
		inputs += 1
	}
	testing.expect(t, inputs > 0)
	strings.write_string(&d.text, "decode_error ")
	decode_error_format(&d.text, .Invalid)
	strings.write_byte(&d.text, '\n')
	kinds := edge_kinds()
	for kind in kinds {
		strings.write_string(&d.text, "kind ")
		hint_error_kind_format(&d.text, kind)
		strings.write_byte(&d.text, '\n')
	}
	programs := [?]Program{.Font, .Control_Value, .Glyph}
	glyphs := [?]Maybe(font_types.Glyph_Id) {
		nil,
		font_types.Glyph_Id(0),
		font_types.Glyph_Id(42),
		font_types.Glyph_Id(max(u32)),
	}
	opcodes := [?]Maybe(Opcode){nil, Opcode.SVTCA0, Opcode.NPUSHB, Opcode.INSAF}
	pcs := [?]int{0, 17, -1} // -1: the largest offset
	n := 0
	for program in programs {
		for glyph_id in glyphs {
			for opcode in opcodes {
				for pc in pcs {
					kind := kinds[n % len(kinds)]
					n += 1
					error := Hint_Error {
						program  = program,
						glyph_id = glyph_id,
						pc       = pc,
						opcode   = opcode,
						kind     = kind,
					}
					model := error_from_hint_error(error)
					strings.write_string(&d.text, "hint_error ")
					hint_error_format(&d.text, error)
					strings.write_string(&d.text, " model=")
					error_format(&d.text, model)
					strings.write_byte(&d.text, '\n')
				}
			}
		}
	}
	golden_expect(t, "glyf-bytecode-01/edges.txt", strings.to_string(d.text))
}

// Hint-reliant fonts.

// A synthesized font's description, as a `case` line of hint-reliant.txt
// gives it.
Reliant_Case :: struct {
	// `"glyf"`, `"GLYF"` or `"none"`.
	glyf:     string,
	// `"none"`: no OS/2 table; else `"0"` or `"1"`, its WWS bit.
	wws:      string,
	// false: no `name` table.
	has_name: bool,
	names:    [dynamic]Name_Record_Case,
	// Bytes cut from the end of the `name` table.
	truncate: int,
	// `cvt `, `fpgm` and `prep` as (checksum, length); a zero length
	// leaves the table out.
	ids:      [3][2]u32,
}

// Parses a `case` line's fields before its `font=` (temp memory).
parse_case :: proc(line: string) -> (c_: Reliant_Case, ok: bool) {
	fields := strings.fields(line, context.temp_allocator)
	if len(fields) < 9 || fields[0] != "case" {
		return
	}
	c_.names = make([dynamic]Name_Record_Case, context.temp_allocator)
	for field in fields[1:8] {
		key, _, value := strings.partition(field, "=")
		switch key {
		case "glyf":
			c_.glyf = value
		case "wws":
			c_.wws = value
		case "names":
			if value == "none" {
				continue
			}
			c_.has_name = true
			parts := strings.split(value, ",", context.temp_allocator)
			for part in parts[1:] {
				items := strings.split(part, ":", context.temp_allocator)
				if len(items) != 4 {
					return
				}
				platform, p_ok := strconv.parse_uint(items[0], 10)
				language, l_ok := strconv.parse_uint(items[1], 16)
				id, i_ok := strconv.parse_uint(items[2], 10)
				text, h_err := hex.decode(transmute([]u8)items[3], context.temp_allocator)
				if !p_ok || !l_ok || !i_ok || h_err != nil {
					return
				}
				append(&c_.names, Name_Record_Case{u16(platform), u16(language), u16(id), string(text)})
			}
		case "truncate":
			c_.truncate = strconv.parse_int(value, 10) or_return
		case "cvt", "fpgm", "prep":
			index := 0 if key == "cvt" else 1 if key == "fpgm" else 2
			checksum, _, len_ := strings.partition(value, "/")
			c_.ids[index][0] = u32(strconv.parse_uint(checksum, 16) or_return)
			c_.ids[index][1] = u32(strconv.parse_uint(len_, 16) or_return)
		case:
			return
		}
	}
	return c_, true
}

// The text of a case's line before its verdict.
write_case :: proc(b: ^strings.Builder, c_: Reliant_Case) {
	fmt.sbprintf(b, "case glyf=%s wws=%s names=", c_.glyf, c_.wws)
	if !c_.has_name {
		strings.write_string(b, "none")
	} else {
		fmt.sbprintf(b, "%d", len(c_.names))
		for r in c_.names {
			fmt.sbprintf(b, ",%d:%x:%d:", r.platform, r.language, r.id)
			write_hex(b, transmute([]u8)r.value)
		}
	}
	fmt.sbprintf(b, " truncate=%d", c_.truncate)
	labels := [?]string{"cvt", "fpgm", "prep"}
	for label, i in labels {
		fmt.sbprintf(b, " %s=%08x/%x", label, c_.ids[i][0], c_.ids[i][1])
	}
}

// `len` bytes whose table checksum is `checksum`: the checksum as the
// first big-endian word (as much of it as fits), zeros after.
table_with_checksum :: proc(checksum, len_: u32) -> []u8 {
	data := make([]u8, int(len_), context.temp_allocator)
	word := [4]u8{u8(checksum >> 24), u8(checksum >> 16), u8(checksum >> 8), u8(checksum)}
	copy(data, word[:])
	return data
}

Sfnt_Table :: struct {
	tag:  [4]u8,
	data: []u8,
}

// An sfnt with `tables`, its directory sorted by tag, each table at a
// four-byte aligned offset, with its checksum (temp memory).
sfnt :: proc(tables: []Sfnt_Table) -> []u8 {
	slice.sort_by(tables, proc(a, b: Sfnt_Table) -> bool {
		a, b := a, b
		return bytes.compare(a.tag[:], b.tag[:]) < 0
	})
	font := make([dynamic]u8, context.temp_allocator)
	push_u32(&font, 0x0001_0000)
	push_u16(&font, u16(len(tables)))
	append(&font, 0, 0, 0, 0, 0, 0)
	offset := u32(12 + 16 * len(tables))
	for table in tables {
		tag := table.tag
		append(&font, ..tag[:])
		push_u32(&font, compute_checksum(table.data))
		push_u32(&font, offset)
		push_u32(&font, u32(len(table.data)))
		offset += (u32(len(table.data)) + 3) & ~u32(3)
	}
	for table in tables {
		append(&font, ..table.data)
		for len(font) % 4 != 0 {
			append(&font, 0)
		}
	}
	return font[:]
}

build_case :: proc(c_: Reliant_Case) -> []u8 {
	tables := make([dynamic]Sfnt_Table, context.temp_allocator)
	switch c_.glyf {
	case "glyf":
		append(&tables, Sfnt_Table{{'g', 'l', 'y', 'f'}, make([]u8, 2, context.temp_allocator)})
	case "GLYF":
		append(&tables, Sfnt_Table{{'G', 'L', 'Y', 'F'}, make([]u8, 2, context.temp_allocator)})
	}
	if c_.wws != "none" {
		os2 := make([]u8, 78, context.temp_allocator)
		if c_.wws == "1" {
			os2[62] = 0x01
		}
		append(&tables, Sfnt_Table{{'O', 'S', '/', '2'}, os2})
	}
	if c_.has_name {
		name := name_table(c_.names[:])
		name = name[:max(len(name) - c_.truncate, 0)]
		append(&tables, Sfnt_Table{{'n', 'a', 'm', 'e'}, name})
	}
	tags := [?][4]u8{{'c', 'v', 't', ' '}, {'f', 'p', 'g', 'm'}, {'p', 'r', 'e', 'p'}}
	for tag, i in tags {
		if c_.ids[i][1] > 0 {
			append(&tables, Sfnt_Table{tag, table_with_checksum(c_.ids[i][0], c_.ids[i][1])})
		}
	}
	return sfnt(tables[:])
}

@(test)
port__tables__glyf__hint_reliant__fonts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/glyf-bytecode-01/hint-reliant.txt")
	golden, err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, err == nil, "could not read %s", path) {
		return
	}
	defer delete(golden)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	rest := string(golden)
	cases := 0
	for line in strings.split_lines_iterator(&rest) {
		c, ok := parse_case(line)
		if !testing.expectf(t, ok, "bad case line %q", line) {
			return
		}
		font_data := build_case(c)
		write_case(&d.text, c)
		fmt.sbprintf(&d.text, " font=%016x ", fnv(font_data))
		font, font_err := font_ref_make(font_data)
		if font_err != nil {
			strings.write_string(&d.text, "error ")
			read_error_format(&d.text, font_err)
		} else {
			fmt.sbprintf(&d.text, "%v", is_hint_reliant(&font))
		}
		strings.write_byte(&d.text, '\n')
		cases += 1
		free_all(context.temp_allocator)
	}
	testing.expect(t, cases > 0)
	golden_expect(t, "glyf-bytecode-01/hint-reliant.txt", strings.to_string(d.text))
}
