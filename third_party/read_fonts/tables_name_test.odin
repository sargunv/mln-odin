#+test
#+private file
package mln_third_party_read_fonts

// The name, OS/2, hdmx, gasp and VORG tables; testdata/info-tables-01/README.md
// describes the golden data. The OS/2 table is that of
// crates/core/engine/tests/fixtures/fraction.ttf, and the VORG table is built
// below.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

ENGINE_CRATE :: "crates/core/engine"

// Big-endian values appended to a byte buffer.
be_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

be_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

// Whether `chars` gives exactly the runes of `expected`.
chars_eq :: proc(chars: Char_Iter, expected: []rune) -> bool {
	chars := chars
	i := 0
	for c in char_iter_next(&chars) {
		if i >= len(expected) || expected[i] != c {
			return false
		}
		i += 1
	}
	return i == len(expected)
}

// ---- name ----

@(test)
port__tables__name__tests__mac_roman :: proc(t: ^testing.T) {
	testkit.begin(t)
	INPUT :: "Joachim Müller-Lancé"
	for c in INPUT {
		enc, ok := mac_roman_mapping_encode(Mac_Roman_Mapping{}, c)
		if !testing.expectf(t, ok, "encode(%q) is None", c) {
			continue
		}
		testing.expect_value(t, mac_roman_mapping_decode(Mac_Roman_Mapping{}, enc), c)
	}
}

@(test)
port__tables__name__tests__lone_surrogate_at_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	chars := Char_Iter {
		// DEVANAGARI LETTER SHORT A (U+0904), unpaired high surrogate (0xD800)
		data     = []u8{0x09, 0x04, 0xD8, 0x00},
		encoding = .Utf16_Be,
		pos      = 0,
	}
	testing.expect(t, chars_eq(chars, []rune{'ऄ', 0xFFFD}))
}

@(test)
port__tables__name__tests__high_surrogate_followed_by_non_low :: proc(t: ^testing.T) {
	testkit.begin(t)
	rep := rune(0xFFFD)
	// High surrogate (0xD800) followed by a BMP scalar 'A' (U+0041): the
	// high surrogate is unpaired and 'A' must still be decoded.
	chars := Char_Iter {
		data     = []u8{0xD8, 0x00, 0x00, 0x41},
		encoding = .Utf16_Be,
		pos      = 0,
	}
	testing.expect(t, chars_eq(chars, []rune{rep, 'A'}))

	// High surrogate (0xD800) followed by a valid pair (U+1F600): the first
	// unit is unpaired and the following pair must decode intact.
	chars = Char_Iter {
		data     = []u8{0xD8, 0x00, 0xD8, 0x3D, 0xDE, 0x00},
		encoding = .Utf16_Be,
		pos      = 0,
	}
	testing.expect(t, chars_eq(chars, []rune{rep, '😀'}))
}

// ---- OS/2 ----

@(test)
port__tables__os2__tests__read_sample :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, read_ok := testkit.read_crate_file(t, ENGINE_CRATE, "tests/fixtures/fraction.ttf", context.allocator)
	if !read_ok {
		return
	}
	defer delete(data)
	font, font_err := font_ref_make(data)
	if !testing.expect_value(t, font_err, nil) {
		return
	}
	table, err := table_provider_expect_table(&font, Os2)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, os2_version(&table), 4)
}

// ---- hdmx ----

make_hdmx :: proc() -> []u8 {
	b: [dynamic]u8
	be_u16(&b, 0) // version
	be_u16(&b, 3) // num_records
	be_u32(&b, 8) // size_device_record
	// 3 records [pixel_size, max_width, width0, width1, ..padding]
	append(&b, 8, 13, 10, 12, 13, 0, 0, 0)
	append(&b, 16, 21, 18, 20, 21, 0, 0, 0)
	append(&b, 32, 52, 38, 40, 52, 0, 0, 0)
	return b[:]
}

@(test)
port__tables__hdmx__tests__read_hdmx :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := make_hdmx()
	defer delete(buf, context.allocator)
	hdmx, err := hdmx_read(Font_Data{buf}, 3)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, hdmx_version(&hdmx), 0)
	testing.expect_value(t, hdmx_num_records(&hdmx), 3)
	// Note: this table has sizes for 3 glyphs making each device
	// record 5 bytes in actual length, but each entry in the array
	// should be aligned to 32-bits so the size is bumped to 8 bytes
	//
	// See the sizeDeviceRecord field at
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/hdmx>
	// "Size of a device record, 32-bit aligned."
	testing.expect_value(t, hdmx_size_device_record(&hdmx), 8)
	records: [dynamic]Device_Record
	defer delete(records)
	array := hdmx_records(&hdmx)
	it := computed_array_iter(&array)
	for rec, rec_err in computed_array_iter_next(&it) {
		if !testing.expect_value(t, rec_err, nil) {
			return
		}
		append(&records, rec)
	}
	testing.expect_value(t, len(records), 3)
	expected_records := [?]Device_Record {
		{pixel_size = 8, max_width = 13, widths = []u8{10, 12, 13}},
		{pixel_size = 16, max_width = 21, widths = []u8{18, 20, 21}},
		{pixel_size = 32, max_width = 52, widths = []u8{38, 40, 52}},
	}
	testing.expect_value(t, len(records), len(expected_records))
	for rec, i in records {
		if i < len(expected_records) {
			testing.expectf(t, device_record_equal(rec, expected_records[i]), "record %d: %v", i, rec)
		}
	}
}

@(test)
port__tables__hdmx__tests__find_by_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := make_hdmx()
	defer delete(buf, context.allocator)
	hdmx, err := hdmx_read(Font_Data{buf}, 3)
	if !testing.expect_value(t, err, nil) {
		return
	}
	for size in ([?]u8{8, 16, 32}) {
		record, ok := hdmx_record_for_size(&hdmx, size)
		testing.expectf(t, ok, "record_for_size(%d) is None", size)
		testing.expect_value(t, record.pixel_size, size)
	}
	for size in ([?]u8{7, 20, 72}) {
		_, ok := hdmx_record_for_size(&hdmx, size)
		testing.expect(t, !ok)
	}
}

// ---- gasp ----

@(test)
port__tables__gasp__tests__smoke_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [dynamic]u8
	defer delete(buf)
	be_u16(&buf, 1) // version
	be_u16(&buf, 2) // number of records
	be_u16(&buf, 404) // record 1 ppem
	be_u16(&buf, transmute(u16)Gasp_Range_Behavior{.Gasp_Gridfit, .Gasp_Dogray})
	be_u16(&buf, max(u16))
	be_u16(&buf, transmute(u16)Gasp_Range_Behavior{.Gasp_Symmetric_Gridfit, .Gasp_Symmetric_Smoothing})

	gasp, err := font_read_read(Gasp, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, gasp_version(&gasp), 1)
	ranges := gasp_gasp_ranges(&gasp)
	if !testing.expect_value(t, len(ranges), 2) {
		return
	}
	testing.expect_value(
		t,
		ranges[0],
		Gasp_Range {
			range_max_ppem = font_types.big_endian_from(u16(404)),
			range_gasp_behavior = {raw = gasp_range_behavior_to_raw({.Gasp_Gridfit} | {.Gasp_Dogray})},
		},
	)
	testing.expect_value(
		t,
		ranges[1],
		Gasp_Range {
			range_max_ppem = font_types.big_endian_from(max(u16)),
			range_gasp_behavior = {
				raw = gasp_range_behavior_to_raw({.Gasp_Symmetric_Gridfit} | {.Gasp_Symmetric_Smoothing}),
			},
		},
	)
}

// ---- VORG ----

// An sfnt of one VORG table, version 1.0, default 880, glyph 1 at 867 and glyph
// 3 at 824.
vorg_font :: proc() -> []u8 {
	table: [dynamic]u8
	defer delete(table)
	be_u16(&table, 1)
	be_u16(&table, 0)
	be_u16(&table, 880)
	be_u16(&table, 2)
	be_u16(&table, 1)
	be_u16(&table, 867)
	be_u16(&table, 3)
	be_u16(&table, 824)
	b: [dynamic]u8
	be_u32(&b, 0x4F54_544F) // 'OTTO'
	be_u16(&b, 1) // num_tables
	be_u16(&b, 16) // search_range
	be_u16(&b, 0) // entry_selector
	be_u16(&b, 0) // range_shift
	append(&b, 'V', 'O', 'R', 'G')
	be_u32(&b, compute_checksum(table[:]))
	be_u32(&b, 12 + 16) // offset
	be_u32(&b, u32(len(table)))
	append(&b, ..table[:])
	return b[:]
}

@(test)
port__tables__vorg__tests__vertical_origins :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := vorg_font()
	defer delete(data, context.allocator)
	font, font_err := font_ref_make(data)
	if !testing.expect_value(t, font_err, nil) {
		return
	}
	vorg, err := table_provider_expect_table(&font, Vorg)
	if !testing.expect_value(t, err, nil) {
		return
	}
	// Glyphs 1 and 3 have entries while 0 and 2 use the default value
	// of 880
	testing.expect_value(t, vorg_vertical_origin_y(&vorg, font_types.Glyph_Id(0)), 880)
	testing.expect_value(t, vorg_vertical_origin_y(&vorg, font_types.Glyph_Id(1)), 867)
	testing.expect_value(t, vorg_vertical_origin_y(&vorg, font_types.Glyph_Id(2)), 880)
	testing.expect_value(t, vorg_vertical_origin_y(&vorg, font_types.Glyph_Id(3)), 824)
}

// ---- goldens (testdata/info-tables-01) ----

// Truncated copies of a table are read at every length up to this one.
CUT_LIMIT :: 110

TAGS :: [6]font_types.Tag {
	{'O', 'S', '/', '2'},
	{'n', 'a', 'm', 'e'},
	{'p', 'o', 's', 't'},
	{'h', 'd', 'm', 'x'},
	{'g', 'a', 's', 'p'},
	{'V', 'O', 'R', 'G'},
}

// The synthesized tables of `tables/`: name, tag and the glyph count hdmx
// and VORG are read with, in the oracle's order.
Synth :: struct {
	name:       string,
	tag:        font_types.Tag,
	num_glyphs: u32,
}

SYNTH :: [?]Synth {
	{"os2-v0", OS2_TAG, 0},
	{"os2-v1", OS2_TAG, 0},
	{"os2-v2", OS2_TAG, 0},
	{"os2-v4-short", OS2_TAG, 0},
	{"os2-v5", OS2_TAG, 0},
	{"os2-v5-long", OS2_TAG, 0},
	{"os2-v6", OS2_TAG, 0},
	{"name-edges", NAME_TAG, 0},
	{"name-lang-tags", NAME_TAG, 0},
	{"name-storage-oob", NAME_TAG, 0},
	{"name-short-records", NAME_TAG, 0},
	{"post-v1", POST_TAG, 0},
	{"post-v2", POST_TAG, 0},
	{"post-v2-short", POST_TAG, 0},
	{"post-v2-5", POST_TAG, 0},
	{"post-v3", POST_TAG, 0},
	{"hdmx-sorted", HDMX_TAG, 3},
	{"hdmx-unsorted", HDMX_TAG, 2},
	{"hdmx-zero-size", HDMX_TAG, 3},
	{"hdmx-short-records", HDMX_TAG, 6},
	{"hdmx-truncated", HDMX_TAG, 2},
	{"gasp-smoke", GASP_TAG, 0},
	{"gasp-unknown-bits", GASP_TAG, 0},
	{"gasp-truncated", GASP_TAG, 0},
	{"vorg-sample", VORG_TAG, 4},
	{"vorg-duplicates", VORG_TAG, 12},
	{"vorg-truncated", VORG_TAG, 4},
}

// ---- text helpers (the oracle's) ----

opt :: proc(value: $T, ok: bool) -> string {
	return fmt.tprint(value) if ok else "None"
}

// The slice's length as the oracle prints it, `None` for a nil or empty slice.
opt_slice_len :: proc(v: []$T) -> string {
	if len(v) == 0 {
		return "None"
	}
	return fmt.tprint(len(v))
}

range_text :: proc(r: Range(int)) -> string {
	return fmt.tprintf("%d..%d", r.start, r.end)
}

// Printable ASCII but `\` as itself, everything else as `\u{<hex>}`.
escape :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in s {
		if ' ' <= c && c <= '~' && c != '\\' {
			strings.write_rune(&b, c)
		} else {
			fmt.sbprintf(&b, "\\u{{%x}}", u32(c))
		}
	}
	return strings.to_string(b)
}

hex_bytes :: proc(bytes_: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for x, i in bytes_ {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, "%02x", x)
	}
	return strings.to_string(b)
}

tag_hex :: proc(tag: font_types.Tag) -> string {
	return fmt.tprintf("%08x", u32(tag[0]) << 24 | u32(tag[1]) << 16 | u32(tag[2]) << 8 | u32(tag[3]))
}

tag_text :: proc(tag: font_types.Tag) -> string {
	b := strings.builder_make(context.temp_allocator)
	font_types.tag_format(&b, tag)
	return strings.to_string(b)
}

error_text :: proc(e: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "error ")
	read_error_format(&b, e)
	return strings.to_string(b)
}

ranges_text :: proc(list: []Range(int)) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r, i in list {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, range_text(r))
	}
	return strings.to_string(b)
}

// ---- the corpus dump ----

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	fonts := font_ref_fonts(data)
	i := 0
	for {
		font, err := font_ref_fonts_next(&fonts) or_break
		defer i += 1
		if err != nil {
			golden_line(d, "face %d %s", i, error_text(err))
			continue
		}
		golden_line(d, "face %d", i)
		num_glyphs: u16
		has_num_glyphs := false
		if maxp, has_maxp := font_ref_table_data(&font, font_types.Tag{'m', 'a', 'x', 'p'}); has_maxp {
			n_err: Read_Error
			num_glyphs, n_err = font_data_read_at(maxp, u16, 4)
			has_num_glyphs = n_err == nil
		}
		golden_line(d, "maxp num_glyphs %s", opt(num_glyphs, has_num_glyphs))
		for tag in TAGS {
			if table, has := font_ref_table_data(&font, tag); has {
				dump_table(d, tag, table, u32(num_glyphs))
			} else {
				golden_line(d, "%s missing", tag_text(tag))
			}
		}
	}
}

// The full dump of `data` read as the table `tag`, then the summary of each
// truncated copy.
dump_table :: proc(d: ^Golden_Dump, tag: font_types.Tag, data: Font_Data, num_glyphs: u32) {
	golden_line(d, "%s len %d", tag_text(tag), len(data.bytes))
	if tag == OS2_TAG {
		dump_os2(d, data)
	} else if tag == NAME_TAG {
		dump_name(d, data)
	} else if tag == POST_TAG {
		dump_post(d, data)
	} else if tag == HDMX_TAG {
		dump_hdmx(d, data, num_glyphs)
	} else if tag == GASP_TAG {
		dump_gasp(d, data)
	} else if tag == VORG_TAG {
		dump_vorg(d, data, num_glyphs)
	}
	bytes := data.bytes
	cuts := make([dynamic]int, context.temp_allocator)
	for n in 0 ..= min(CUT_LIMIT, len(bytes)) {
		append(&cuts, n)
	}
	if len(bytes) > 0 {
		append(&cuts, len(bytes) - 1)
	}
	slice.sort(cuts[:])
	for n in slice.unique(cuts[:]) {
		cut := Font_Data{bytes[:n]}
		s: string
		if tag == OS2_TAG {
			s = os2_summary(cut)
		} else if tag == NAME_TAG {
			s = name_summary(cut)
		} else if tag == POST_TAG {
			s = post_summary(cut)
		} else if tag == HDMX_TAG {
			s = hdmx_summary(cut, num_glyphs)
		} else if tag == GASP_TAG {
			s = gasp_summary(cut)
		} else if tag == VORG_TAG {
			s = vorg_summary(cut)
		}
		golden_line(d, "%s @%d %s", tag_text(tag), n, s)
	}
}

// ---- OS/2 ----

dump_os2 :: proc(d: ^Golden_Dump, data: Font_Data) {
	t, err := font_read_read(Os2, data)
	if err != nil {
		golden_line(d, "os2 %s", error_text(err))
		return
	}
	golden_line(
		d,
		"os2 version %d x_avg_char_width %d us_weight_class %d us_width_class %d fs_type %d",
		os2_version(&t),
		os2_x_avg_char_width(&t),
		os2_us_weight_class(&t),
		os2_us_width_class(&t),
		os2_fs_type(&t),
	)
	golden_line(
		d,
		"os2 subscript %d %d %d %d superscript %d %d %d %d strikeout %d %d s_family_class %d",
		os2_y_subscript_x_size(&t),
		os2_y_subscript_y_size(&t),
		os2_y_subscript_x_offset(&t),
		os2_y_subscript_y_offset(&t),
		os2_y_superscript_x_size(&t),
		os2_y_superscript_y_size(&t),
		os2_y_superscript_x_offset(&t),
		os2_y_superscript_y_offset(&t),
		os2_y_strikeout_size(&t),
		os2_y_strikeout_position(&t),
		os2_s_family_class(&t),
	)
	golden_line(d, "os2 panose [%s]", hex_bytes(os2_panose_10(&t)))
	golden_line(
		d,
		"os2 unicode_range %08x %08x %08x %08x",
		os2_ul_unicode_range_1(&t),
		os2_ul_unicode_range_2(&t),
		os2_ul_unicode_range_3(&t),
		os2_ul_unicode_range_4(&t),
	)
	sel := os2_fs_selection(&t)
	sel_debug := strings.builder_make(context.temp_allocator)
	selection_flags_debug_format(&sel_debug, sel)
	golden_line(
		d,
		"os2 ach_vend_id %s fs_selection %04x %s first_char %d last_char %d",
		tag_hex(os2_ach_vend_id(&t)),
		transmute(u16)sel,
		strings.to_string(sel_debug),
		os2_us_first_char_index(&t),
		os2_us_last_char_index(&t),
	)
	golden_line(
		d,
		"os2 typo %d %d %d win %d %d",
		os2_s_typo_ascender(&t),
		os2_s_typo_descender(&t),
		os2_s_typo_line_gap(&t),
		os2_us_win_ascent(&t),
		os2_us_win_descent(&t),
	)
	golden_line(
		d,
		"os2 code_page %s %s sx_height %s s_cap_height %s default_char %s break_char %s max_context %s optical %s %s",
		opt(os2_ul_code_page_range_1(&t)),
		opt(os2_ul_code_page_range_2(&t)),
		opt(os2_sx_height(&t)),
		opt(os2_s_cap_height(&t)),
		opt(os2_us_default_char(&t)),
		opt(os2_us_break_char(&t)),
		opt(os2_us_max_context(&t)),
		opt(os2_us_lower_optical_point_size(&t)),
		opt(os2_us_upper_optical_point_size(&t)),
	)
	golden_line(
		d,
		"os2 ranges %s",
		ranges_text(
			[]Range(int) {
				os2_version_byte_range(&t),
				os2_x_avg_char_width_byte_range(&t),
				os2_us_weight_class_byte_range(&t),
				os2_us_width_class_byte_range(&t),
				os2_fs_type_byte_range(&t),
				os2_y_subscript_x_size_byte_range(&t),
				os2_y_subscript_y_size_byte_range(&t),
				os2_y_subscript_x_offset_byte_range(&t),
				os2_y_subscript_y_offset_byte_range(&t),
				os2_y_superscript_x_size_byte_range(&t),
				os2_y_superscript_y_size_byte_range(&t),
				os2_y_superscript_x_offset_byte_range(&t),
				os2_y_superscript_y_offset_byte_range(&t),
				os2_y_strikeout_size_byte_range(&t),
				os2_y_strikeout_position_byte_range(&t),
				os2_s_family_class_byte_range(&t),
				os2_panose_10_byte_range(&t),
				os2_ul_unicode_range_1_byte_range(&t),
				os2_ul_unicode_range_2_byte_range(&t),
				os2_ul_unicode_range_3_byte_range(&t),
				os2_ul_unicode_range_4_byte_range(&t),
				os2_ach_vend_id_byte_range(&t),
				os2_fs_selection_byte_range(&t),
				os2_us_first_char_index_byte_range(&t),
				os2_us_last_char_index_byte_range(&t),
				os2_s_typo_ascender_byte_range(&t),
				os2_s_typo_descender_byte_range(&t),
				os2_s_typo_line_gap_byte_range(&t),
				os2_us_win_ascent_byte_range(&t),
				os2_us_win_descent_byte_range(&t),
				os2_ul_code_page_range_1_byte_range(&t),
				os2_ul_code_page_range_2_byte_range(&t),
				os2_sx_height_byte_range(&t),
				os2_s_cap_height_byte_range(&t),
				os2_us_default_char_byte_range(&t),
				os2_us_break_char_byte_range(&t),
				os2_us_max_context_byte_range(&t),
				os2_us_lower_optical_point_size_byte_range(&t),
				os2_us_upper_optical_point_size_byte_range(&t),
			},
		),
	)
	golden_line(
		d,
		"os2 min_byte_range %s min_table_bytes %d",
		range_text(os2_min_byte_range(&t)),
		len(os2_min_table_bytes(&t)),
	)
}

os2_summary :: proc(data: Font_Data) -> string {
	t, err := font_read_read(Os2, data)
	if err != nil {
		return error_text(err)
	}
	return fmt.tprintf(
		"version %d fs_selection %04x code_page_1 %s sx_height %s max_context %s optical %s %s min %s",
		os2_version(&t),
		transmute(u16)os2_fs_selection(&t),
		opt(os2_ul_code_page_range_1(&t)),
		opt(os2_sx_height(&t)),
		opt(os2_us_max_context(&t)),
		opt(os2_us_lower_optical_point_size(&t)),
		opt(os2_us_upper_optical_point_size(&t)),
		range_text(os2_min_byte_range(&t)),
	)
}

// ---- name ----

name_string_text :: proc(s: Name_String, err: Read_Error) -> string {
	if err != nil {
		return error_text(err)
	}
	count := 0
	chars := name_string_chars(s)
	for _ in char_iter_next(&chars) {
		count += 1
	}
	debug := strings.builder_make(context.temp_allocator)
	name_string_debug_format(&debug, s)
	return fmt.tprintf("chars %d text %s", count, escape(strings.to_string(debug)))
}

dump_name :: proc(d: ^Golden_Dump, data: Font_Data) {
	t, err := font_read_read(Name, data)
	if err != nil {
		golden_line(d, "name %s", error_text(err))
		return
	}
	string_data := name_string_data(&t)
	golden_line(
		d,
		"name version %d count %d storage_offset %d lang_tag_count %s lang_tag_records %s string_data %d",
		name_version(&t),
		name_count(&t),
		name_storage_offset(&t),
		opt(name_lang_tag_count(&t)),
		opt_slice_len(name_lang_tag_record(&t)),
		len(string_data.bytes),
	)
	golden_line(
		d,
		"name ranges %s",
		ranges_text(
			[]Range(int) {
				name_version_byte_range(&t),
				name_count_byte_range(&t),
				name_storage_offset_byte_range(&t),
				name_name_record_byte_range(&t),
				name_lang_tag_count_byte_range(&t),
				name_lang_tag_record_byte_range(&t),
			},
		),
	)
	golden_line(
		d,
		"name min_byte_range %s min_table_bytes %d",
		range_text(name_min_byte_range(&t)),
		len(name_min_table_bytes(&t)),
	)
	for record, i in name_name_record(&t) {
		golden_line(
			d,
			"name record %d platform %d encoding %d language %d name_id %d length %d offset %d unicode %v",
			i,
			name_record_platform_id(record),
			name_record_encoding_id(record),
			name_record_language_id(record),
			u16(name_record_name_id(record)),
			name_record_length(record),
			u32(name_record_string_offset(record)),
			name_record_is_unicode(record),
		)
		golden_line(d, "name   %s", name_string_text(name_record_string(record, string_data)))
	}
	for record, i in name_lang_tag_record(&t) {
		golden_line(
			d,
			"name lang_tag %d length %d offset %d",
			i,
			lang_tag_record_length(record),
			u32(lang_tag_record_lang_tag_offset(record)),
		)
		golden_line(d, "name   %s", name_string_text(lang_tag_record_lang_tag(record, string_data)))
	}
}

name_summary :: proc(data: Font_Data) -> string {
	t, err := font_read_read(Name, data)
	if err != nil {
		return error_text(err)
	}
	return fmt.tprintf(
		"count %d records %d lang_tag_count %s lang_tag_records %s string_data %d min %s",
		name_count(&t),
		len(name_name_record(&t)),
		opt(name_lang_tag_count(&t)),
		opt_slice_len(name_lang_tag_record(&t)),
		len(name_string_data(&t).bytes),
		range_text(name_min_byte_range(&t)),
	)
}

// ---- post ----

dump_post :: proc(d: ^Golden_Dump, data: Font_Data) {
	t, err := font_read_read(Post, data)
	if err != nil {
		golden_line(d, "post %s", error_text(err))
		return
	}
	major, minor := font_types.version16_dot16_to_major_minor(post_version(&t))
	golden_line(
		d,
		"post version %08x italic_angle %d underline_position %d underline_thickness %d is_fixed_pitch %d",
		u32(major) * 65536 + u32(minor),
		i32(post_italic_angle(&t)),
		i16(post_underline_position(&t)),
		i16(post_underline_thickness(&t)),
		post_is_fixed_pitch(&t),
	)
	golden_line(
		d,
		"post mem %d %d %d %d num_glyphs %s glyph_name_index %s",
		post_min_mem_type42(&t),
		post_max_mem_type42(&t),
		post_min_mem_type1(&t),
		post_max_mem_type1(&t),
		opt(post_num_glyphs(&t)),
		opt_slice_len(post_glyph_name_index(&t)),
	)
	golden_line(
		d,
		"post ranges %s",
		ranges_text(
			[]Range(int) {
				post_version_byte_range(&t),
				post_italic_angle_byte_range(&t),
				post_underline_position_byte_range(&t),
				post_underline_thickness_byte_range(&t),
				post_is_fixed_pitch_byte_range(&t),
				post_min_mem_type42_byte_range(&t),
				post_max_mem_type42_byte_range(&t),
				post_min_mem_type1_byte_range(&t),
				post_max_mem_type1_byte_range(&t),
				post_num_glyphs_byte_range(&t),
				post_glyph_name_index_byte_range(&t),
				post_string_data_byte_range(&t),
			},
		),
	)
	golden_line(
		d,
		"post min_byte_range %s min_table_bytes %d",
		range_text(post_min_byte_range(&t)),
		len(post_min_table_bytes(&t)),
	)
}

post_summary :: proc(data: Font_Data) -> string {
	t, err := font_read_read(Post, data)
	if err != nil {
		return error_text(err)
	}
	return fmt.tprintf(
		"num_glyphs %s glyph_name_index %s string_data %s min %s",
		opt(post_num_glyphs(&t)),
		opt_slice_len(post_glyph_name_index(&t)),
		range_text(post_string_data_byte_range(&t)),
		range_text(post_min_byte_range(&t)),
	)
}

// ---- hdmx ----

dump_hdmx :: proc(d: ^Golden_Dump, data: Font_Data, num_glyphs: u32) {
	t, err := hdmx_read(data, num_glyphs)
	if err != nil {
		golden_line(d, "hdmx %s", error_text(err))
		return
	}
	records := hdmx_records(&t)
	golden_line(
		d,
		"hdmx num_glyphs %d version %d num_records %d size_device_record %d records %d",
		num_glyphs,
		hdmx_version(&t),
		hdmx_num_records(&t),
		hdmx_size_device_record(&t),
		records.len,
	)
	golden_line(
		d,
		"hdmx ranges %s",
		ranges_text(
			[]Range(int) {
				hdmx_version_byte_range(&t),
				hdmx_num_records_byte_range(&t),
				hdmx_size_device_record_byte_range(&t),
				hdmx_records_byte_range(&t),
			},
		),
	)
	golden_line(
		d,
		"hdmx min_byte_range %s min_table_bytes %d",
		range_text(hdmx_min_byte_range(&t)),
		len(hdmx_min_table_bytes(&t)),
	)
	all := make([dynamic]Device_Record, context.temp_allocator)
	it := computed_array_iter(&records)
	i := 0
	for r, r_err in computed_array_iter_next(&it) {
		defer i += 1
		if r_err != nil {
			golden_line(d, "hdmx record %d %s", i, error_text(r_err))
			continue
		}
		append(&all, r)
		widths := r.widths
		sum: u64
		for w in widths {
			sum += u64(w)
		}
		golden_line(
			d,
			"hdmx record %d pixel_size %d max_width %d widths %d sum %d head [%s]",
			i,
			r.pixel_size,
			r.max_width,
			len(widths),
			sum,
			hex_bytes(widths[:min(len(widths), 16)]),
		)
	}
	misses := 0
	for size in 0 ..= 255 {
		r, ok := hdmx_record_for_size(&t, u8(size))
		if ok {
			golden_line(
				d,
				"hdmx record_for_size %d pixel_size %d max_width %d widths %d",
				size,
				r.pixel_size,
				r.max_width,
				len(r.widths),
			)
		} else {
			misses += 1
		}
	}
	golden_line(d, "hdmx record_for_size misses %d", misses)
	for j := 0; j + 1 < len(all); j += 1 {
		golden_line(
			d,
			"hdmx cmp %d %v eq %v",
			all[j].pixel_size,
			device_record_cmp(all[j], all[j + 1]),
			device_record_equal(all[j], all[j + 1]),
		)
	}
}

hdmx_summary :: proc(data: Font_Data, num_glyphs: u32) -> string {
	t, err := hdmx_read(data, num_glyphs)
	if err != nil {
		return error_text(err)
	}
	records := hdmx_records(&t)
	ok_count := 0
	it := computed_array_iter(&records)
	for _, r_err in computed_array_iter_next(&it) {
		if r_err == nil {
			ok_count += 1
		}
	}
	return fmt.tprintf(
		"num_records %d size %d records %d ok %d min %s",
		hdmx_num_records(&t),
		hdmx_size_device_record(&t),
		records.len,
		ok_count,
		range_text(hdmx_min_byte_range(&t)),
	)
}

// ---- gasp ----

dump_gasp :: proc(d: ^Golden_Dump, data: Font_Data) {
	t, err := font_read_read(Gasp, data)
	if err != nil {
		golden_line(d, "gasp %s", error_text(err))
		return
	}
	list := gasp_gasp_ranges(&t)
	golden_line(d, "gasp version %d num_ranges %d gasp_ranges %d", gasp_version(&t), gasp_num_ranges(&t), len(list))
	golden_line(
		d,
		"gasp ranges %s",
		ranges_text(
			[]Range(int){gasp_version_byte_range(&t), gasp_num_ranges_byte_range(&t), gasp_gasp_ranges_byte_range(&t)},
		),
	)
	golden_line(
		d,
		"gasp min_byte_range %s min_table_bytes %d",
		range_text(gasp_min_byte_range(&t)),
		len(gasp_min_table_bytes(&t)),
	)
	for r, i in list {
		b := gasp_range_range_gasp_behavior(r)
		raw := r.range_gasp_behavior.raw
		debug := strings.builder_make(context.temp_allocator)
		gasp_range_behavior_debug_format(&debug, b)
		golden_line(
			d,
			"gasp range %d max_ppem %d behavior %04x %s raw [%s] gridfit %v all %v",
			i,
			gasp_range_range_max_ppem(r),
			transmute(u16)b,
			strings.to_string(debug),
			hex_bytes(raw[:]),
			Gasp_Range_Behavior{.Gasp_Gridfit} <= b,
			b == GASP_RANGE_BEHAVIOR_ALL,
		)
	}
	for j := 0; j + 1 < len(list); j += 1 {
		golden_line(d, "gasp cmp %v eq %v", gasp_range_cmp(list[j], list[j + 1]), list[j] == list[j + 1])
	}
}

gasp_summary :: proc(data: Font_Data) -> string {
	t, err := font_read_read(Gasp, data)
	if err != nil {
		return error_text(err)
	}
	return fmt.tprintf(
		"num_ranges %d gasp_ranges %d min %s",
		gasp_num_ranges(&t),
		len(gasp_gasp_ranges(&t)),
		range_text(gasp_min_byte_range(&t)),
	)
}

// ---- VORG ----

dump_vorg :: proc(d: ^Golden_Dump, data: Font_Data, num_glyphs: u32) {
	t, err := font_read_read(Vorg, data)
	if err != nil {
		golden_line(d, "vorg %s", error_text(err))
		return
	}
	metrics := vorg_vert_origin_y_metrics(&t)
	v := vorg_version(&t)
	golden_line(
		d,
		"vorg version %d.%d default %d num %d metrics %d",
		v.major,
		v.minor,
		vorg_default_vert_origin_y(&t),
		vorg_num_vert_origin_y_metrics(&t),
		len(metrics),
	)
	golden_line(
		d,
		"vorg ranges %s",
		ranges_text(
			[]Range(int) {
				vorg_version_byte_range(&t),
				vorg_default_vert_origin_y_byte_range(&t),
				vorg_num_vert_origin_y_metrics_byte_range(&t),
				vorg_vert_origin_y_metrics_byte_range(&t),
			},
		),
	)
	golden_line(
		d,
		"vorg min_byte_range %s min_table_bytes %d",
		range_text(vorg_min_byte_range(&t)),
		len(vorg_min_table_bytes(&t)),
	)
	gids := make([dynamic]u32, context.temp_allocator)
	for gid in 0 ..= min(num_glyphs, 300) {
		append(&gids, gid)
	}
	append(&gids, 0xFFFF)
	for m, i in metrics {
		gid := u32(vert_origin_y_metrics_glyph_index(m))
		golden_line(d, "vorg metric %d gid %d y %d", i, gid, vert_origin_y_metrics_vert_origin_y(m))
		append(&gids, gid - 1 if gid > 0 else 0)
		append(&gids, gid)
		append(&gids, gid + 1)
	}
	for j := 0; j + 1 < len(metrics); j += 1 {
		golden_line(
			d,
			"vorg cmp %v eq %v",
			vert_origin_y_metrics_cmp(metrics[j], metrics[j + 1]),
			metrics[j] == metrics[j + 1],
		)
	}
	slice.sort(gids[:])
	for gid in slice.unique(gids[:]) {
		golden_line(d, "vorg origin %d %d", gid, vorg_vertical_origin_y(&t, font_types.Glyph_Id(gid)))
	}
}

vorg_summary :: proc(data: Font_Data) -> string {
	t, err := font_read_read(Vorg, data)
	if err != nil {
		return error_text(err)
	}
	return fmt.tprintf(
		"default %d num %d metrics %d min %s",
		vorg_default_vert_origin_y(&t),
		vorg_num_vert_origin_y_metrics(&t),
		len(vorg_vert_origin_y_metrics(&t)),
		range_text(vorg_min_byte_range(&t)),
	)
}

// ---- Mac Roman and encodings ----

mac_roman :: proc(d: ^Golden_Dump) {
	names := [Encoding]string {
		.Utf16_Be  = "Utf16Be",
		.Mac_Roman = "MacRoman",
		.Unknown   = "Unknown",
	}
	for p in 0 ..= u16(4) {
		for e in 0 ..= u16(11) {
			golden_line(d, "encoding %d %d %s", p, e, names[encoding_make(p, e)])
		}
	}
	for b in 0 ..= 255 {
		c := mac_roman_mapping_decode(Mac_Roman_Mapping{}, u8(b))
		back, ok := mac_roman_mapping_encode(Mac_Roman_Mapping{}, c)
		back_text := fmt.tprintf("%02x", back) if ok else "None"
		golden_line(d, "decode %02x U+%04X encode %s", b, u32(c), back_text)
	}
	none := 0
	for v in 0 ..= u32(0x10FFFF) {
		if 0xD800 <= v && v <= 0xDFFF {
			continue // not a `char`
		}
		x, ok := mac_roman_mapping_encode(Mac_Roman_Mapping{}, rune(v))
		if ok {
			if v >= 0x80 {
				golden_line(d, "encode U+%04X %02x", v, x)
			}
		} else {
			none += 1
		}
	}
	golden_line(d, "encode none %d", none)
}

@(test)
port__tables__info_tables_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_file(&d, data)
		golden_expect(t, fmt.tprintf("info-tables-01/%s.info.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
}

@(test)
port__tables__synthesized_tables_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	for synth in SYNTH {
		path := testkit.package_file(fmt.tprintf("testdata/info-tables-01/tables/%s.bin", synth.name))
		bytes, err := os.read_entire_file(path, context.allocator)
		if !testing.expectf(t, err == nil, "could not read %s: %s", path, os.error_string(err)) {
			return
		}
		golden_line(&d, "== %s", synth.name)
		dump_table(&d, synth.tag, Font_Data{bytes}, synth.num_glyphs)
		delete(bytes)
	}
	golden_expect(t, "info-tables-01/tables.info.txt", strings.to_string(d.text))
}

@(test)
port__tables__name__mac_roman_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	mac_roman(&d)
	golden_expect(t, "info-tables-01/mac-roman.txt", strings.to_string(d.text))
}
