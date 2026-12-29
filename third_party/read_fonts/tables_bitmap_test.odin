#+test
#+private file
package mln_third_party_read_fonts

// The oracle writes the fonts, testdata/bitmap-01/fonts/standin-*.ttf, and
// checks them against the asserts below.

import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// Big-endian values appended to a byte buffer.
bb_u8 :: proc(b: ^[dynamic]u8, v: u8) {
	append(b, v)
}

bb_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

bb_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

bb_zeros :: proc(b: ^[dynamic]u8, n: int) {
	for _ in 0 ..< n {
		append(b, 0)
	}
}

// The bytes of `testdata/bitmap-01/fonts/<name>` (free them with `delete`).
read_bitmap_font :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	rel := strings.concatenate({"testdata/bitmap-01/fonts/", name}, context.temp_allocator)
	path := testkit.package_file(rel)
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// ---- bitmap ----

bitmap_size_location_of :: proc(
	t: ^testing.T,
	data: []u8,
	glyph_id: font_types.Glyph_Id,
) -> (
	location: Bitmap_Location,
	err: Read_Error,
	ok: bool,
) {
	font_data := Font_Data{data}
	size, size_err := font_data_read_ref_at(font_data, Bitmap_Size, 0)
	if !testing.expect(t, size_err == nil) {
		return {}, nil, false
	}
	location, err = bitmap_size_location(size, font_data, glyph_id)
	return location, err, true
}

bitmap_size_with_subtable :: proc(subtable: []u8) -> []u8 {
	b: [dynamic]u8
	bb_u32(&b, u32(size_of(Bitmap_Size)))
	bb_u32(&b, u32(size_of(Index_Subtable_Record) + len(subtable)))
	bb_u32(&b, 1)
	bb_u32(&b, 0)
	bb_zeros(&b, size_of(Sbit_Line_Metrics))
	bb_zeros(&b, size_of(Sbit_Line_Metrics))
	bb_u16(&b, 0) // GlyphId16::new(0)
	bb_u16(&b, 0) // GlyphId16::new(0)
	bb_u8(&b, 0)
	bb_u8(&b, 0)
	bb_u8(&b, 1)
	bb_u8(&b, 0)
	bb_u16(&b, 0) // GlyphId16::new(0)
	bb_u16(&b, 0) // GlyphId16::new(0)
	bb_u32(&b, u32(size_of(Index_Subtable_Record)))
	append(&b, ..subtable)
	return b[:]
}

@(test)
port__tables__bitmap__tests__short_index_tables_size_is_ignored :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Some fonts (e.g. ProggyClean) set indexTablesSize to the size of
	// the index subtable array alone, excluding the subtables it points
	// to. Ensure we still resolve the subtables.
	subtable: [dynamic]u8
	defer delete(subtable)
	bb_u16(&subtable, 2) // index format
	bb_u16(&subtable, 5) // image format
	bb_u32(&subtable, 0) // image data offset
	bb_u32(&subtable, 4) // image size
	bb_zeros(&subtable, 8) // big metrics
	data: [dynamic]u8
	defer delete(data)
	bb_u32(&data, u32(size_of(Bitmap_Size)))
	// indexTablesSize covering only the record array
	bb_u32(&data, u32(size_of(Index_Subtable_Record)))
	bb_u32(&data, 1)
	bb_u32(&data, 0)
	bb_zeros(&data, size_of(Sbit_Line_Metrics))
	bb_zeros(&data, size_of(Sbit_Line_Metrics))
	bb_u16(&data, 0) // GlyphId16::new(0)
	bb_u16(&data, 1) // GlyphId16::new(1)
	bb_u8(&data, 0)
	bb_u8(&data, 0)
	bb_u8(&data, 1)
	bb_u8(&data, 0)
	bb_u16(&data, 0) // GlyphId16::new(0)
	bb_u16(&data, 1) // GlyphId16::new(1)
	bb_u32(&data, u32(size_of(Index_Subtable_Record)))
	append(&data, ..subtable[:])
	location, err, ok := bitmap_size_location_of(t, data[:], font_types.Glyph_Id(1))
	if !ok || !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, location.data_offset, 4)
	testing.expect_value(t, location.data_size, 4)
}

@(test)
port__tables__bitmap__tests__format_2_truncated_metrics_returns_error_instead_of_panicking :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable: [dynamic]u8
	defer delete(subtable)
	bb_u16(&subtable, 2)
	bb_u16(&subtable, 5)
	bb_u32(&subtable, 0)
	bb_u32(&subtable, 1)
	data := bitmap_size_with_subtable(subtable[:])
	defer delete(data, context.allocator)
	// Just don't panic!
	_, err, ok := bitmap_size_location_of(t, data, font_types.Glyph_Id(0))
	if !ok {
		return
	}
	_, is_out_of_bounds := err.(Read_Error_Out_Of_Bounds)
	testing.expect(t, is_out_of_bounds)
}

@(test)
port__tables__bitmap__tests__format_4_sbit_offsets_are_relative_to_image_data_offset :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable: [dynamic]u8
	defer delete(subtable)
	bb_u16(&subtable, 4) // index format
	bb_u16(&subtable, 17) // image format
	bb_u32(&subtable, 1000) // image data offset
	bb_u32(&subtable, 1) // num glyphs
	bb_u16(&subtable, 0) // GlyphId16::new(0)
	bb_u16(&subtable, 20) // sbit offset
	bb_u16(&subtable, 1) // GlyphId16::new(1)
	bb_u16(&subtable, 30) // sbit offset of the following glyph
	data := bitmap_size_with_subtable(subtable[:])
	defer delete(data, context.allocator)
	location, err, ok := bitmap_size_location_of(t, data, font_types.Glyph_Id(0))
	if !ok || !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, location.data_offset, 1020)
	testing.expect_value(t, location.data_size, 10)
}

@(test)
port__tables__bitmap__tests__format_5_truncated_metrics_returns_error_instead_of_panicking :: proc(t: ^testing.T) {
	testkit.begin(t)
	subtable: [dynamic]u8
	defer delete(subtable)
	bb_u16(&subtable, 5)
	bb_u16(&subtable, 5)
	bb_u32(&subtable, 0)
	bb_u32(&subtable, 1)
	bb_u32(&subtable, 0)
	data := bitmap_size_with_subtable(subtable[:])
	defer delete(data, context.allocator)
	// Just don't panic!
	_, err, ok := bitmap_size_location_of(t, data, font_types.Glyph_Id(0))
	if !ok {
		return
	}
	testing.expect(t, err != nil)
}

// ---- test helpers ----

// `ok` is false for a composite bitmap.
bitmap_content_extract_data :: proc(self: ^Bitmap_Content) -> (format: Bitmap_Data_Format, data: []u8, ok: bool) {
	switch &content in self^ {
	case Bitmap_Content_Data:
		return content.format, content.bytes, true
	case []Bdt_Component:
	}
	return {}, nil, false
}

// `ok` is false for a bitmap with big metrics.
bitmap_data_extract_small_metrics :: proc(self: ^Bitmap_Data) -> (metrics: ^Small_Glyph_Metrics, ok: bool) {
	switch &m in self.metrics {
	case Small_Glyph_Metrics:
		return &m, true
	case Big_Glyph_Metrics:
	}
	return nil, false
}

small_metrics :: proc(height, width: u8, bearing_x, bearing_y: i8, advance: u8) -> Small_Glyph_Metrics {
	return Small_Glyph_Metrics {
		height = height,
		width = width,
		bearing_x = font_types.big_endian_from(bearing_x),
		bearing_y = font_types.big_endian_from(bearing_y),
		advance = advance,
	}
}

// ---- cbdt ----

@(test)
port__tables__cbdt__tests__read_cblc_1_cbdt_17 :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes, read_ok := read_bitmap_font(t, "standin-embedded-bitmaps.ttf")
	if !read_ok {
		return
	}
	defer delete(bytes)
	font, font_err := font_ref_make(bytes)
	if !testing.expect(t, font_err == nil) {
		return
	}
	cblc, cblc_err := table_provider_expect_table(&font, Cblc)
	cbdt, cbdt_err := table_provider_expect_table(&font, Cbdt)
	if !testing.expect(t, cblc_err == nil && cbdt_err == nil) {
		return
	}
	sizes := cblc_bitmap_sizes(&cblc)
	if !testing.expect(t, len(sizes) > 0) {
		return
	}
	size := &sizes[0]
	// Metrics for size at index 0
	testing.expect(
		t,
		sbit_line_metrics_ascender(size.hori) == 101 &&
		sbit_line_metrics_descender(size.hori) == -27 &&
		size.hori.width_max == 136 &&
		sbit_line_metrics_ascender(size.vert) == 101 &&
		sbit_line_metrics_descender(size.vert) == -27 &&
		size.vert.width_max == 136 &&
		bitmap_size_start_glyph_index(size) == font_types.Glyph_Id16(4) &&
		bitmap_size_end_glyph_index(size) == font_types.Glyph_Id16(4) &&
		size.ppem_x == 109 &&
		size.ppem_y == 109 &&
		size.bit_depth == 32,
	)
	Expected :: struct {
		gid:     font_types.Glyph_Id,
		data:    []u8,
		metrics: Small_Glyph_Metrics,
	}
	expected := []Expected {
		{
			font_types.Glyph_Id(4),
			{0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a},
			small_metrics(128, 136, 0, 101, 136),
		},
	}
	for e in expected {
		location, location_err := bitmap_size_location(size, cblc_offset_data(&cblc), e.gid)
		if !testing.expect(t, location_err == nil) {
			continue
		}
		testing.expect_value(t, location.format, 17)
		bitmap_data, data_err := cbdt_data(&cbdt, &location)
		if !testing.expect(t, data_err == nil) {
			continue
		}
		img_fmt, img_data, is_data := bitmap_content_extract_data(&bitmap_data.content)
		if !testing.expect(t, is_data, "expected data content") {
			continue
		}
		testing.expect_value(t, img_fmt, Bitmap_Data_Format.Png)
		testing.expect(t, slice.equal(img_data, e.data))
		metrics, is_small := bitmap_data_extract_small_metrics(&bitmap_data)
		if !testing.expect(t, is_small, "expected small glyph metrics") {
			continue
		}
		testing.expect_value(t, metrics^, e.metrics)
	}
}

@(test)
port__tables__cbdt__tests__sparse_glyph_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes, read_ok := read_bitmap_font(t, "standin-cbdt.ttf")
	if !read_ok {
		return
	}
	defer delete(bytes)
	font, font_err := font_ref_make(bytes)
	if !testing.expect(t, font_err == nil) {
		return
	}
	cblc, cblc_err := table_provider_expect_table(&font, Cblc)
	cbdt, cbdt_err := table_provider_expect_table(&font, Cbdt)
	if !testing.expect(t, cblc_err == nil && cbdt_err == nil) {
		return
	}
	sizes := cblc_bitmap_sizes(&cblc)
	if !testing.expect(t, len(sizes) > 0) {
		return
	}
	size := &sizes[0]
	// this font has a sparse set with gid 1 missing
	for gid in u32(0) ..= 3 {
		location, location_err := bitmap_size_location(size, cblc_offset_data(&cblc), font_types.Glyph_Id(gid))
		if !testing.expect(t, location_err == nil) {
			continue
		}
		_, data_err := cbdt_data(&cbdt, &location)
		if gid == 1 {
			testing.expectf(t, data_err != nil, "expected bitmap for %d to be empty", gid)
		} else {
			testing.expectf(t, data_err == nil, "expected bitmap for %d to be present", gid)
		}
	}
}

// ---- ebdt ----

@(test)
port__tables__ebdt__tests__read_eblc_3_ebdt_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes, read_ok := read_bitmap_font(t, "standin-embedded-bitmaps.ttf")
	if !read_ok {
		return
	}
	defer delete(bytes)
	font, font_err := font_ref_make(bytes)
	if !testing.expect(t, font_err == nil) {
		return
	}
	eblc, eblc_err := table_provider_expect_table(&font, Eblc)
	ebdt, ebdt_err := table_provider_expect_table(&font, Ebdt)
	if !testing.expect(t, eblc_err == nil && ebdt_err == nil) {
		return
	}
	sizes := eblc_bitmap_sizes(&eblc)
	if !testing.expect(t, len(sizes) > 0) {
		return
	}
	size := &sizes[0]
	// Metrics for size at index 0
	testing.expect(
		t,
		sbit_line_metrics_ascender(size.hori) == 6 &&
		sbit_line_metrics_descender(size.hori) == 2 &&
		size.hori.width_max == 4 &&
		sbit_line_metrics_max_before_bl(size.hori) == 6 &&
		sbit_line_metrics_min_after_bl(size.hori) == -2 &&
		sbit_line_metrics_ascender(size.vert) == 6 &&
		sbit_line_metrics_descender(size.vert) == 2 &&
		bitmap_size_start_glyph_index(size) == font_types.Glyph_Id16(1) &&
		bitmap_size_end_glyph_index(size) == font_types.Glyph_Id16(2) &&
		size.ppem_x == 7 &&
		size.ppem_y == 7 &&
		size.bit_depth == 1,
	)
	// Bit aligned formats in this strike:
	Expected :: struct {
		gid:     font_types.Glyph_Id,
		data:    []u8,
		metrics: Small_Glyph_Metrics,
	}
	expected := []Expected {
		{font_types.Glyph_Id(1), {0xee, 0xae, 0xea}, small_metrics(8, 3, 1, 6, 4)},
		{font_types.Glyph_Id(2), {0xf0, 0xf0, 0xf0, 0xf0}, small_metrics(8, 4, 0, 6, 4)},
	}
	for e in expected {
		location, location_err := bitmap_size_location(size, eblc_offset_data(&eblc), e.gid)
		if !testing.expect(t, location_err == nil) {
			continue
		}
		testing.expect_value(t, location.format, 2)
		bitmap_data, data_err := ebdt_data(&ebdt, &location)
		if !testing.expect(t, data_err == nil) {
			continue
		}
		img_fmt, img_data, is_data := bitmap_content_extract_data(&bitmap_data.content)
		if !testing.expect(t, is_data, "expected data content") {
			continue
		}
		testing.expect_value(t, img_fmt, Bitmap_Data_Format.Bit_Aligned)
		testing.expect(t, slice.equal(img_data, e.data))
		metrics, is_small := bitmap_data_extract_small_metrics(&bitmap_data)
		if !testing.expect(t, is_small, "expected small glyph metrics") {
			continue
		}
		testing.expect_value(t, metrics^, e.metrics)
	}
}

@(test)
port__tables__ebdt__tests__read_eblc_2_ebdt_5 :: proc(t: ^testing.T) {
	testkit.begin(t)
	bytes, read_ok := read_bitmap_font(t, "standin-embedded-bitmaps.ttf")
	if !read_ok {
		return
	}
	defer delete(bytes)
	font, font_err := font_ref_make(bytes)
	if !testing.expect(t, font_err == nil) {
		return
	}
	eblc, eblc_err := table_provider_expect_table(&font, Eblc)
	ebdt, ebdt_err := table_provider_expect_table(&font, Ebdt)
	if !testing.expect(t, eblc_err == nil && ebdt_err == nil) {
		return
	}
	sizes := eblc_bitmap_sizes(&eblc)
	if !testing.expect(t, len(sizes) > 1) {
		return
	}
	size := &sizes[1]
	// Metrics for size at index 1
	testing.expect(
		t,
		sbit_line_metrics_ascender(size.hori) == 12 &&
		sbit_line_metrics_descender(size.hori) == 5 &&
		size.hori.width_max == 9 &&
		sbit_line_metrics_max_before_bl(size.hori) == 12 &&
		sbit_line_metrics_min_after_bl(size.hori) == -5 &&
		sbit_line_metrics_ascender(size.vert) == 12 &&
		sbit_line_metrics_descender(size.vert) == 5 &&
		bitmap_size_start_glyph_index(size) == font_types.Glyph_Id16(3) &&
		bitmap_size_end_glyph_index(size) == font_types.Glyph_Id16(3) &&
		size.ppem_x == 15 &&
		size.ppem_y == 15 &&
		size.bit_depth == 1,
	)
	Expected :: struct {
		gid:  font_types.Glyph_Id,
		data: []u8,
	}
	expected := []Expected {
		{
			font_types.Glyph_Id(3),
			{
				0xaa,
				0xbb,
				0xcc,
				0xdd,
				0x00,
				0x11,
				0x22,
				0x33,
				0xff,
				0xee,
				0x12,
				0x34,
				0x42,
				0x42,
				0x42,
				0xaa,
				0x88,
				0x99,
				0x00,
				0x11,
			},
		},
	}
	for e in expected {
		location, location_err := bitmap_size_location(size, eblc_offset_data(&eblc), e.gid)
		if !testing.expect(t, location_err == nil) {
			continue
		}
		// Metrics are in EBLC, so the same for all glyphs
		want := Big_Glyph_Metrics {
			height         = 17,
			width          = 9,
			hori_bearing_x = font_types.big_endian_from(i8(0)),
			hori_bearing_y = font_types.big_endian_from(i8(12)),
			hori_advance   = 9,
			vert_bearing_x = font_types.big_endian_from(i8(-4)),
			vert_bearing_y = font_types.big_endian_from(i8(-9)),
			vert_advance   = 0,
		}
		got, has_metrics := location.metrics.?
		testing.expect(t, has_metrics && got == want)
		testing.expect_value(t, location.format, 5)
		bitmap_data, data_err := ebdt_data(&ebdt, &location)
		if !testing.expect(t, data_err == nil) {
			continue
		}
		img_fmt, img_data, is_data := bitmap_content_extract_data(&bitmap_data.content)
		if !testing.expect(t, is_data, "expected data content") {
			continue
		}
		testing.expect_value(t, img_fmt, Bitmap_Data_Format.Bit_Aligned)
		testing.expect(t, slice.equal(img_data, e.data))
	}
}

// ---- sbix ----

@(test)
port__tables__sbix__tests__sbix_strikes_count_overflow_table :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Contains an invalid `num_strikes` values which would move the cursor outside the table.
	// See https://issues.chromium.org/issues/347835680 for the ClusterFuzz report.
	// Failure only reproduces on 32-bit, for example, run with:
	// cargo test --target=i686-unknown-linux-gnu "sbix_strikes_count_overflow_table"
	sbix: [dynamic]u8
	defer delete(sbix)
	bb_u16(&sbix, 1) // version
	bb_u16(&sbix, 0) // flags
	bb_u32(&sbix, max(u32)) // num_strikes

	table, err := sbix_read(Font_Data{sbix[:]}, 5)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect_value(t, sbix_num_strikes(&table), max(u32))
	// The multiplication must not overflow.
	testing.expect_value(t, len(sbix_strike_offsets(&table)), 0)
}

// ---- goldens ----

// The bitmap corpus, after the shared one: the files the oracle writes to
// `testdata/bitmap-01/fonts/` (source `.Testdata`, read from there) and
// macOS fonts with bitmap tables.
@(rodata)
bitmap_corpus := [?]Golden_Entry {
	{name = "ttf-parser-bitmap.otb", kind = .Font, source = .Testdata},
	{name = "synth-bitmaps.ttf", kind = .Edge, source = .Testdata},
	{name = "standin-embedded-bitmaps.ttf", kind = .Edge, source = .Testdata},
	{name = "standin-cbdt.ttf", kind = .Edge, source = .Testdata},
	{
		name = "system-apple-color-emoji.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Apple Color Emoji.ttc",
		sha256 = "12bc8221a908c5bcf05f0fce940d3c3f6e9d09d8d806ffe31a969b4ac9be8f9e",
	},
	{
		name = "system-courier-new.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Courier New.ttf",
		sha256 = "c886ca3172d8ce9189976992d145ec090500a4ff516ecb9d4df56b1a78336247",
	},
	{
		name = "system-ptsans.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/PTSans.ttc",
		sha256 = "9a5e0fbbc4ae9744af2dcdbd46d332731f219ba1356948299a107f89c505c79a",
	},
	{
		name = "system-euphemiacas.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/EuphemiaCAS.ttc",
		sha256 = "8bc32fae6e595497050d1303cada088f5c7f32fe2cbe491bcf07e0190715eedc",
	},
}

// Glyph ranges longer than this are written for a sample of glyphs.
SAMPLE_ABOVE :: 64

// Files of at most this size get the truncation digests.
CUT_FILE_LIMIT :: 64 * 1024

EBLC :: font_types.Tag{'E', 'B', 'L', 'C'}
EBDT :: font_types.Tag{'E', 'B', 'D', 'T'}
CBLC :: font_types.Tag{'C', 'B', 'L', 'C'}
CBDT :: font_types.Tag{'C', 'B', 'D', 'T'}
SBIX :: font_types.Tag{'s', 'b', 'i', 'x'}
MAXP :: font_types.Tag{'m', 'a', 'x', 'p'}

@(test)
port__tables__bitmap__bitmaps_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		expect_bitmap_dump(t, entry.name, data)
		delete(data)
	}
	for entry in bitmap_corpus {
		data: []u8
		ok: bool
		if entry.source == .Testdata {
			data, ok = read_bitmap_font(t, entry.name)
		} else {
			data, ok = golden_read(t, entry)
		}
		if !ok {
			continue
		}
		expect_bitmap_dump(t, entry.name, data)
		delete(data)
	}
}

expect_bitmap_dump :: proc(t: ^testing.T, name: string, data: []u8) {
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	dump_file(&d, data)
	rel := strings.concatenate({"bitmap-01/", name, ".bitmap.txt"}, context.temp_allocator)
	golden_expect(t, rel, strings.to_string(d.text))
}

// ---- text helpers ----

write_range :: proc(b: ^strings.Builder, r: Range(int)) {
	fmt.sbprintf(b, "%d..%d", r.start, r.end)
}

write_line_metrics :: proc(b: ^strings.Builder, m: Sbit_Line_Metrics) {
	fmt.sbprintf(
		b,
		"%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d",
		sbit_line_metrics_ascender(m),
		sbit_line_metrics_descender(m),
		m.width_max,
		sbit_line_metrics_caret_slope_numerator(m),
		m.caret_slope_denominator,
		sbit_line_metrics_caret_offset(m),
		sbit_line_metrics_min_origin_sb(m),
		sbit_line_metrics_min_advance_sb(m),
		sbit_line_metrics_max_before_bl(m),
		sbit_line_metrics_min_after_bl(m),
		sbit_line_metrics_pad1(m),
		sbit_line_metrics_pad2(m),
	)
}

write_big :: proc(b: ^strings.Builder, m: Big_Glyph_Metrics) {
	fmt.sbprintf(
		b,
		"%d,%d,%d,%d,%d,%d,%d,%d",
		m.height,
		m.width,
		big_glyph_metrics_hori_bearing_x(m),
		big_glyph_metrics_hori_bearing_y(m),
		m.hori_advance,
		big_glyph_metrics_vert_bearing_x(m),
		big_glyph_metrics_vert_bearing_y(m),
		m.vert_advance,
	)
}

write_small :: proc(b: ^strings.Builder, m: Small_Glyph_Metrics) {
	fmt.sbprintf(
		b,
		"%d,%d,%d,%d,%d",
		m.height,
		m.width,
		small_glyph_metrics_bearing_x(m),
		small_glyph_metrics_bearing_y(m),
		m.advance,
	)
}

// Appends the builder's text as one line of `d`, and resets the builder.
flush_line :: proc(d: ^Golden_Dump, b: ^strings.Builder) {
	strings.write_string(&d.text, strings.to_string(b^))
	strings.write_byte(&d.text, '\n')
	strings.builder_reset(b)
}

// The sampled glyphs' lines, then the count of glyphs, of those whose line was
// ok, and the digest of every glyph's line.
Glyph_Lines :: struct {
	lo, hi: u64,
	all:    strings.Builder,
	count:  u64,
	ok:     u64,
}

glyph_lines_make :: proc(lo, hi: u64) -> Glyph_Lines {
	return Glyph_Lines{lo = lo, hi = hi, all = strings.builder_make()}
}

glyph_lines_add :: proc(d: ^Golden_Dump, g: ^Glyph_Lines, gid: u64, text: string, good: bool) {
	if g.hi - g.lo + 1 <= SAMPLE_ABOVE || gid - g.lo < 16 || gid % 257 == 0 || g.hi - gid < 4 {
		strings.write_string(&d.text, "  ")
		strings.write_string(&d.text, text)
		strings.write_byte(&d.text, '\n')
	}
	strings.write_string(&g.all, text)
	strings.write_byte(&g.all, '\n')
	g.count += 1
	if good {
		g.ok += 1
	}
}

glyph_lines_finish :: proc(d: ^Golden_Dump, g: ^Glyph_Lines) {
	fmt.sbprintf(
		&d.text,
		"  glyphs %d..=%d: count %d ok %d digest %016x\n",
		g.lo,
		g.hi,
		g.count,
		g.ok,
		hash.fnv64a(transmute([]u8)strings.to_string(g.all)),
	)
	strings.builder_destroy(&g.all)
}

// ---- dumps ----

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	file, file_err := file_make(data)
	if file_err != nil {
		strings.write_string(&b, "file: ")
		read_error_format(&b, file_err)
		flush_line(d, &b)
		return
	}
	it := file_fonts(&file)
	for i := 0;; i += 1 {
		font, err, ok := file_fonts_next(&it)
		if !ok {
			break
		}
		if err != nil {
			fmt.sbprintf(&b, "face %d: ", i)
			read_error_format(&b, err)
			flush_line(d, &b)
		} else {
			fmt.sbprintf(&b, "face %d", i)
			flush_line(d, &b)
			dump_face(d, &font, len(data) <= CUT_FILE_LIMIT)
		}
	}
}

// A table's data, or nil when the font has no such table.
table_or_nil :: proc(font: ^Font_Ref, tag: font_types.Tag) -> Maybe(Font_Data) {
	data, ok := font_ref_table_data(font, tag)
	if !ok {
		return nil
	}
	return data
}

dump_face :: proc(d: ^Golden_Dump, font: ^Font_Ref, cuts: bool) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	num_glyphs: u32
	if maxp, ok := font_ref_table_data(font, MAXP); !ok {
		strings.write_string(&b, "maxp: missing")
	} else if n, err := font_data_read_at(maxp, u16, 4); err != nil {
		strings.write_string(&b, "maxp: ")
		read_error_format(&b, err)
	} else {
		fmt.sbprintf(&b, "maxp: num_glyphs %d", n)
		num_glyphs = u32(n)
	}
	flush_line(d, &b)
	eblc := table_or_nil(font, EBLC)
	ebdt := table_or_nil(font, EBDT)
	cblc := table_or_nil(font, CBLC)
	cbdt := table_or_nil(font, CBDT)
	sbix := table_or_nil(font, SBIX)
	dump_bitmap_tables(d, false, eblc, ebdt)
	dump_bitmap_tables(d, true, cblc, cbdt)
	dump_sbix(d, sbix, num_glyphs)
	if !cuts {
		return
	}
	if data, ok := eblc.?; ok {
		for cut in cuts_of(data) {
			sub := golden_dump_make()
			dump_bitmap_tables(&sub, false, cut, ebdt)
			cut_line(d, "EBLC", len(cut.bytes), &sub)
		}
	}
	if data, ok := ebdt.?; ok {
		for cut in cuts_of(data) {
			sub := golden_dump_make()
			dump_bitmap_tables(&sub, false, eblc, cut)
			cut_line(d, "EBDT", len(cut.bytes), &sub)
		}
	}
	if data, ok := cblc.?; ok {
		for cut in cuts_of(data) {
			sub := golden_dump_make()
			dump_bitmap_tables(&sub, true, cut, cbdt)
			cut_line(d, "CBLC", len(cut.bytes), &sub)
		}
	}
	if data, ok := cbdt.?; ok {
		for cut in cuts_of(data) {
			sub := golden_dump_make()
			dump_bitmap_tables(&sub, true, cblc, cut)
			cut_line(d, "CBDT", len(cut.bytes), &sub)
		}
	}
	if data, ok := sbix.?; ok {
		for cut in cuts_of(data) {
			sub := golden_dump_make()
			dump_sbix(&sub, cut, num_glyphs)
			cut_line(d, "sbix", len(cut.bytes), &sub)
		}
	}
}

// `data` cut at every length from 0 to its own, in temp memory.
cuts_of :: proc(data: Font_Data) -> []Font_Data {
	cuts := make([]Font_Data, len(data.bytes) + 1, context.temp_allocator)
	for &cut, len_ in cuts {
		cut, _ = font_data_slice(data, Range(int){0, len_})
	}
	return cuts
}

// Writes the line for one length; destroys `sub`.
cut_line :: proc(d: ^Golden_Dump, label: string, len_: int, sub: ^Golden_Dump) {
	text := strings.to_string(sub.text)
	fmt.sbprintf(
		&d.text,
		"cut %s %d: lines %d digest %016x\n",
		label,
		len_,
		strings.count(text, "\n"),
		hash.fnv64a(transmute([]u8)text),
	)
	golden_dump_destroy(sub)
}

// The data table read, or why it can't be.
Data_Table :: union {
	Ebdt,
	Cbdt,
}

data_table_data :: proc(table: ^Data_Table, location: ^Bitmap_Location) -> (data: Bitmap_Data, err: Read_Error) {
	switch &t in table {
	case Ebdt:
		return ebdt_data(&t, location)
	case Cbdt:
		return cbdt_data(&t, location)
	}
	return {}, Read_Error_Table_Is_Missing(font_types.Tag{'n', 'o', 'n', 'e'})
}

Location_Table :: struct {
	major, minor: u16,
	num_sizes:    u32,
	sizes:        []Bitmap_Size,
	offset_data:  Font_Data,
	min_range:    Range(int),
	min_bytes:    int,
	ranges:       [4]Range(int),
}

// The location table (EBLC or CBLC) and its data table (EBDT or CBDT).
dump_bitmap_tables :: proc(d: ^Golden_Dump, is_color: bool, lc: Maybe(Font_Data), dt: Maybe(Font_Data)) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	lc_name := "CBLC" if is_color else "EBLC"
	dt_name := "CBDT" if is_color else "EBDT"
	table: Data_Table
	if dt_data, ok := dt.?; !ok {
		fmt.sbprintf(&b, "%s: missing", dt_name)
		flush_line(d, &b)
	} else if is_color {
		if t, err := font_read_read(Cbdt, dt_data); err != nil {
			fmt.sbprintf(&b, "%s: ", dt_name)
			read_error_format(&b, err)
			flush_line(d, &b)
		} else {
			fmt.sbprintf(
				&b,
				"%s: version %d.%d min_byte_range ",
				dt_name,
				cbdt_major_version(&t),
				cbdt_minor_version(&t),
			)
			write_range(&b, cbdt_min_byte_range(&t))
			fmt.sbprintf(&b, " min_table_bytes %d major_version_byte_range ", len(cbdt_min_table_bytes(&t)))
			write_range(&b, cbdt_major_version_byte_range(&t))
			strings.write_string(&b, " minor_version_byte_range ")
			write_range(&b, cbdt_minor_version_byte_range(&t))
			flush_line(d, &b)
			table = t
		}
	} else {
		if t, err := font_read_read(Ebdt, dt_data); err != nil {
			fmt.sbprintf(&b, "%s: ", dt_name)
			read_error_format(&b, err)
			flush_line(d, &b)
		} else {
			fmt.sbprintf(
				&b,
				"%s: version %d.%d min_byte_range ",
				dt_name,
				ebdt_major_version(&t),
				ebdt_minor_version(&t),
			)
			write_range(&b, ebdt_min_byte_range(&t))
			fmt.sbprintf(&b, " min_table_bytes %d major_version_byte_range ", len(ebdt_min_table_bytes(&t)))
			write_range(&b, ebdt_major_version_byte_range(&t))
			strings.write_string(&b, " minor_version_byte_range ")
			write_range(&b, ebdt_minor_version_byte_range(&t))
			flush_line(d, &b)
			table = t
		}
	}
	_, have_dt := dt.?
	lc_data, has_lc := lc.?
	if !has_lc {
		fmt.sbprintf(&b, "%s: missing", lc_name)
		flush_line(d, &b)
		return
	}
	read: Location_Table
	err: Read_Error
	if is_color {
		t: Cblc
		t, err = font_read_read(Cblc, lc_data)
		if err == nil {
			read = Location_Table {
				major       = cblc_major_version(&t),
				minor       = cblc_minor_version(&t),
				num_sizes   = cblc_num_sizes(&t),
				sizes       = cblc_bitmap_sizes(&t),
				offset_data = cblc_offset_data(&t),
				min_range   = cblc_min_byte_range(&t),
				min_bytes   = len(cblc_min_table_bytes(&t)),
				ranges      = {
					cblc_major_version_byte_range(&t),
					cblc_minor_version_byte_range(&t),
					cblc_num_sizes_byte_range(&t),
					cblc_bitmap_sizes_byte_range(&t),
				},
			}
		}
	} else {
		t: Eblc
		t, err = font_read_read(Eblc, lc_data)
		if err == nil {
			read = Location_Table {
				major       = eblc_major_version(&t),
				minor       = eblc_minor_version(&t),
				num_sizes   = eblc_num_sizes(&t),
				sizes       = eblc_bitmap_sizes(&t),
				offset_data = eblc_offset_data(&t),
				min_range   = eblc_min_byte_range(&t),
				min_bytes   = len(eblc_min_table_bytes(&t)),
				ranges      = {
					eblc_major_version_byte_range(&t),
					eblc_minor_version_byte_range(&t),
					eblc_num_sizes_byte_range(&t),
					eblc_bitmap_sizes_byte_range(&t),
				},
			}
		}
	}
	if err != nil {
		fmt.sbprintf(&b, "%s: ", lc_name)
		read_error_format(&b, err)
		flush_line(d, &b)
		return
	}
	fmt.sbprintf(
		&b,
		"%s: version %d.%d num_sizes %d bitmap_sizes %d min_byte_range ",
		lc_name,
		read.major,
		read.minor,
		read.num_sizes,
		len(read.sizes),
	)
	write_range(&b, read.min_range)
	fmt.sbprintf(&b, " min_table_bytes %d byte_ranges ", read.min_bytes)
	for r, i in read.ranges {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		write_range(&b, r)
	}
	flush_line(d, &b)
	for &size, k in read.sizes {
		dump_size(d, k, &size, read.offset_data, have_dt, &table)
	}
}

dump_size :: proc(
	d: ^Golden_Dump,
	k: int,
	size: ^Bitmap_Size,
	offset_data: Font_Data,
	have_dt: bool,
	table: ^Data_Table,
) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	fmt.sbprintf(
		&b,
		"size %d: list_offset %d list_size %d subtables %d color_ref %d hori ",
		k,
		bitmap_size_index_subtable_list_offset(size),
		bitmap_size_index_subtable_list_size(size),
		bitmap_size_number_of_index_subtables(size),
		bitmap_size_color_ref(size),
	)
	write_line_metrics(&b, size.hori)
	strings.write_string(&b, " vert ")
	write_line_metrics(&b, size.vert)
	fmt.sbprintf(
		&b,
		" glyphs %d..=%d ppem %dx%d bit_depth %d flags %d(",
		u32(bitmap_size_start_glyph_index(size)),
		u32(bitmap_size_end_glyph_index(size)),
		size.ppem_x,
		size.ppem_y,
		size.bit_depth,
		transmute(u8)bitmap_size_flags(size),
	)
	bitmap_flags_debug_format(&b, bitmap_size_flags(size))
	strings.write_byte(&b, ')')
	flush_line(d, &b)
	if list, err := bitmap_size_index_subtable_list(size, offset_data); err != nil {
		strings.write_string(&b, "  list: ")
		read_error_format(&b, err)
		flush_line(d, &b)
	} else {
		records := index_subtable_list_index_subtable_records(&list)
		fmt.sbprintf(&b, "  list: records %d records_byte_range ", len(records))
		write_range(&b, index_subtable_list_index_subtable_records_byte_range(&list))
		strings.write_string(&b, " min_byte_range ")
		write_range(&b, index_subtable_list_min_byte_range(&list))
		fmt.sbprintf(
			&b,
			" min_table_bytes %d offset_data %d",
			len(index_subtable_list_min_table_bytes(&list)),
			len(index_subtable_list_offset_data(&list).bytes),
		)
		flush_line(d, &b)
		for record, j in records {
			fmt.sbprintf(
				&b,
				"  record %d: glyphs %d..=%d offset %d: ",
				j,
				u32(index_subtable_record_first_glyph_index(record)),
				u32(index_subtable_record_last_glyph_index(record)),
				u32(index_subtable_record_index_subtable_offset(record)),
			)
			if subtable, st_err := index_subtable_record_index_subtable(
				record,
				index_subtable_list_offset_data(&list),
			); st_err != nil {
				read_error_format(&b, st_err)
			} else {
				write_subtable(&b, &subtable)
			}
			flush_line(d, &b)
		}
	}
	start := u64(u32(bitmap_size_start_glyph_index(size)))
	lo := start - 1 if start > 0 else 0
	hi := u64(u32(bitmap_size_end_glyph_index(size))) + 1
	lines := glyph_lines_make(lo, hi)
	for gid := lo; gid <= hi; gid += 1 {
		fmt.sbprintf(&b, "glyph %d: ", gid)
		good: bool
		if loc, err := bitmap_size_location(size, offset_data, font_types.Glyph_Id(u32(gid))); err != nil {
			strings.write_string(&b, "location ")
			read_error_format(&b, err)
		} else {
			fmt.sbprintf(
				&b,
				"format %d offset %d size %d bit_depth %d empty %v metrics ",
				loc.format,
				loc.data_offset,
				loc.data_size,
				loc.bit_depth,
				bitmap_location_is_empty(&loc),
			)
			if m, has := loc.metrics.?; has {
				write_big(&b, m)
			} else {
				strings.write_string(&b, "none")
			}
			if !have_dt {
				strings.write_string(&b, "; data: no table")
				good = true
			} else if data, data_err := data_table_data(table, &loc); data_err != nil {
				strings.write_string(&b, "; data: ")
				read_error_format(&b, data_err)
			} else {
				strings.write_string(&b, "; data: ")
				write_bitmap_data(&b, &data)
				good = true
			}
		}
		glyph_lines_add(d, &lines, gid, strings.to_string(b), good)
		strings.builder_reset(&b)
	}
	glyph_lines_finish(d, &lines)
}

write_bitmap_data :: proc(b: ^strings.Builder, data: ^Bitmap_Data) {
	switch m in data.metrics {
	case Small_Glyph_Metrics:
		strings.write_string(b, "small ")
		write_small(b, m)
	case Big_Glyph_Metrics:
		strings.write_string(b, "big ")
		write_big(b, m)
	}
	switch content in data.content {
	case Bitmap_Content_Data:
		fmt.sbprintf(
			b,
			" data %s %d %016x",
			bitmap_data_format_debug_names[content.format],
			len(content.bytes),
			hash.fnv64a(content.bytes),
		)
	case []Bdt_Component:
		fmt.sbprintf(b, " composite %d", len(content))
		for c in content {
			fmt.sbprintf(
				b,
				" %d:%d:%d",
				u32(bdt_component_glyph_id(c)),
				bdt_component_x_offset(c),
				bdt_component_y_offset(c),
			)
		}
	}
}

write_subtable :: proc(b: ^strings.Builder, subtable: ^Index_Subtable) {
	fmt.sbprintf(
		b,
		"format %d image_format %d image_data_offset %d offset_data %d min_byte_range ",
		index_subtable_index_format(subtable),
		index_subtable_image_format(subtable),
		index_subtable_image_data_offset(subtable),
		len(index_subtable_offset_data(subtable).bytes),
	)
	write_range(b, index_subtable_min_byte_range(subtable))
	fmt.sbprintf(b, " min_table_bytes %d", len(index_subtable_min_table_bytes(subtable)))
	switch &st in subtable^ {
	case Index_Subtable1:
		offsets := index_subtable1_sbit_offsets(&st)
		fmt.sbprintf(
			b,
			"; 1: %d %d %d sbit_offsets ",
			index_subtable1_index_format(&st),
			index_subtable1_image_format(&st),
			index_subtable1_image_data_offset(&st),
		)
		write_range(b, index_subtable1_sbit_offsets_byte_range(&st))
		fmt.sbprintf(b, " %d %016x", len(offsets), hash.fnv64a(slice.reinterpret([]u8, offsets)))
	case Index_Subtable2:
		fmt.sbprintf(
			b,
			"; 2: %d %d %d image_size %d big_metrics ",
			index_subtable2_index_format(&st),
			index_subtable2_image_format(&st),
			index_subtable2_image_data_offset(&st),
			index_subtable2_image_size(&st),
		)
		write_big(b, index_subtable2_big_metrics(&st)^)
		strings.write_byte(b, ' ')
		write_range(b, index_subtable2_big_metrics_byte_range(&st))
	case Index_Subtable3:
		offsets := index_subtable3_sbit_offsets(&st)
		fmt.sbprintf(
			b,
			"; 3: %d %d %d sbit_offsets ",
			index_subtable3_index_format(&st),
			index_subtable3_image_format(&st),
			index_subtable3_image_data_offset(&st),
		)
		write_range(b, index_subtable3_sbit_offsets_byte_range(&st))
		fmt.sbprintf(b, " %d %016x", len(offsets), hash.fnv64a(slice.reinterpret([]u8, offsets)))
	case Index_Subtable4:
		pairs := index_subtable4_glyph_array(&st)
		fmt.sbprintf(
			b,
			"; 4: %d %d %d num_glyphs %d glyph_array ",
			index_subtable4_index_format(&st),
			index_subtable4_image_format(&st),
			index_subtable4_image_data_offset(&st),
			index_subtable4_num_glyphs(&st),
		)
		write_range(b, index_subtable4_glyph_array_byte_range(&st))
		fmt.sbprintf(b, " %d %016x", len(pairs), hash.fnv64a(slice.reinterpret([]u8, pairs)))
	case Index_Subtable5:
		gids := index_subtable5_glyph_array(&st)
		fmt.sbprintf(
			b,
			"; 5: %d %d %d image_size %d big_metrics ",
			index_subtable5_index_format(&st),
			index_subtable5_image_format(&st),
			index_subtable5_image_data_offset(&st),
			index_subtable5_image_size(&st),
		)
		write_big(b, index_subtable5_big_metrics(&st)^)
		fmt.sbprintf(b, " num_glyphs %d glyph_array ", index_subtable5_num_glyphs(&st))
		write_range(b, index_subtable5_glyph_array_byte_range(&st))
		fmt.sbprintf(b, " %d %016x", len(gids), hash.fnv64a(slice.reinterpret([]u8, gids)))
	}
}

dump_sbix :: proc(d: ^Golden_Dump, data: Maybe(Font_Data), num_glyphs: u32) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	sbix_data, ok := data.?
	if !ok {
		strings.write_string(&b, "sbix: missing")
		flush_line(d, &b)
		return
	}
	sbix, err := sbix_read(sbix_data, num_glyphs)
	if err != nil {
		strings.write_string(&b, "sbix: ")
		read_error_format(&b, err)
		flush_line(d, &b)
		return
	}
	strikes := sbix_strikes(&sbix)
	fmt.sbprintf(&b, "sbix: version %d flags %d(", sbix_version(&sbix), transmute(u16)sbix_flags(&sbix))
	header_flags_debug_format(&b, sbix_flags(&sbix))
	fmt.sbprintf(
		&b,
		") num_strikes %d strike_offsets %d strikes %d min_byte_range ",
		sbix_num_strikes(&sbix),
		len(sbix_strike_offsets(&sbix)),
		array_of_offsets_len(&strikes),
	)
	write_range(&b, sbix_min_byte_range(&sbix))
	fmt.sbprintf(&b, " min_table_bytes %d byte_ranges ", len(sbix_min_table_bytes(&sbix)))
	write_range(&b, sbix_version_byte_range(&sbix))
	strings.write_byte(&b, ' ')
	write_range(&b, sbix_flags_byte_range(&sbix))
	strings.write_byte(&b, ' ')
	write_range(&b, sbix_num_strikes_byte_range(&sbix))
	strings.write_byte(&b, ' ')
	write_range(&b, sbix_strike_offsets_byte_range(&sbix))
	flush_line(d, &b)
	for k in 0 ..< array_of_offsets_len(&strikes) {
		fmt.sbprintf(&b, "strike %d: offset %d: ", k, u32(font_types.big_endian_get(sbix_strike_offsets(&sbix)[k])))
		strike, strike_err := array_of_offsets_get(&strikes, k)
		if strike_err != nil {
			read_error_format(&b, strike_err)
			flush_line(d, &b)
			continue
		}
		fmt.sbprintf(&b, "ppem %d ppi %d glyph_data_offsets ", sbix_strike_ppem(&strike), sbix_strike_ppi(&strike))
		write_range(&b, sbix_strike_glyph_data_offsets_byte_range(&strike))
		fmt.sbprintf(&b, " %d min_byte_range ", len(sbix_strike_glyph_data_offsets(&strike)))
		write_range(&b, sbix_strike_min_byte_range(&strike))
		fmt.sbprintf(&b, " min_table_bytes %d", len(sbix_strike_min_table_bytes(&strike)))
		flush_line(d, &b)
		lines := glyph_lines_make(0, u64(num_glyphs) + 1)
		for gid in u64(0) ..= u64(num_glyphs) + 1 {
			fmt.sbprintf(&b, "glyph %d: ", gid)
			good: bool
			glyph, some, glyph_err := sbix_strike_glyph_data(&strike, font_types.Glyph_Id(u32(gid)))
			switch {
			case glyph_err != nil:
				read_error_format(&b, glyph_err)
			case !some:
				strings.write_string(&b, "none")
				good = true
			case:
				bytes := glyph_data_data(&glyph)
				fmt.sbprintf(
					&b,
					"origin %d,%d type ",
					glyph_data_origin_offset_x(&glyph),
					glyph_data_origin_offset_y(&glyph),
				)
				font_types.tag_format(&b, glyph_data_graphic_type(&glyph))
				fmt.sbprintf(&b, " data %d %016x data_byte_range ", len(bytes), hash.fnv64a(bytes))
				write_range(&b, glyph_data_data_byte_range(&glyph))
				strings.write_string(&b, " min_byte_range ")
				write_range(&b, glyph_data_min_byte_range(&glyph))
				fmt.sbprintf(&b, " min_table_bytes %d", len(glyph_data_min_table_bytes(&glyph)))
				good = true
			}
			glyph_lines_add(d, &lines, gid, strings.to_string(b), good)
			strings.builder_reset(&b)
		}
		glyph_lines_finish(d, &lines)
	}
}
