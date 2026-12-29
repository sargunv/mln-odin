#+test
#+private file
package mln_third_party_read_fonts

// The fonts are under testdata/model-bitmap-01/fonts/; the README.md beside
// that directory says where each comes from.

import "core:fmt"
import "core:hash"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

CBDT :: "model-bitmap-01/fonts/cbdt.ttf"
EMBEDDED_BITMAPS :: "model-bitmap-01/fonts/embedded_bitmaps.ttf"
NOTO_HANDWRITING_SBIX :: "model-bitmap-01/fonts/noto_handwriting-sbix.ttf"

// The bytes of `testdata/<rel>`; free them with `delete`.
read_testdata :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(strings.concatenate({"testdata/", rel}, context.temp_allocator))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// A blob that owns a copy of `data`.
blob_copy :: proc(data: []u8) -> Blob {
	return blob_from_dynamic(slice.clone_to_dynamic(data))
}

// The font of `testdata/<rel>`, which owns its bytes. Destroy it with
// `font_destroy`.
font_of :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (font: Font, ok: bool) {
	data := read_testdata(t, rel, loc) or_return
	defer delete(data)
	font, ok = font_make(source_from_blob(blob_copy(data)), 0)
	testing.expectf(t, ok, "%s: not a font", rel, loc = loc)
	return font, ok
}

@(test)
port__model__glyph__bitmap__tests__cbdt_strikes :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, CBDT)
	if !ok {
		return
	}
	defer font_destroy(&font)
	bitmaps := font_bitmap_strikes(&font)
	testing.expect_value(t, bitmap_strikes_source(&bitmaps), Maybe(Bitmap_Source)(.Cbdt))
	testing.expect_value(t, bitmap_strikes_len(&bitmaps), 3)
	ppems := make([dynamic]u16, context.temp_allocator)
	it := bitmap_strikes_iter(&bitmaps)
	for strike in bitmap_strikes_iter_next(&it) {
		strike := strike
		append(&ppems, bitmap_strike_ppem(&strike))
	}
	testing.expectf(t, slice.equal(ppems[:], []u16{16, 64, 128}), "%v", ppems[:])
}

@(test)
port__model__glyph__bitmap__tests__cbdt_glyph_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, CBDT)
	if !ok {
		return
	}
	defer font_destroy(&font)
	bitmaps := font_bitmap_strikes(&font)
	strike_0, strike_0_ok := bitmap_strikes_get(&bitmaps, 0)
	testing.expect(t, strike_0_ok)
	zero, zero_ok := bitmap_strike_get(&strike_0, font_types.Glyph_Id(0))
	testing.expect(t, zero_ok)
	testing.expect_value(t, zero.glyph, font_types.Glyph_Id(0))
	testing.expect_value(t, zero.source, Bitmap_Source.Cbdt)
	testing.expect_value(t, [2]u32{zero.width, zero.height}, [2]u32{11, 13})
	testing.expect_value(t, [2]i32{zero.x_bearing, zero.y_bearing}, [2]i32{0, 0})
	testing.expect_value(t, [2]i32{zero.inner_x_bearing, zero.inner_y_bearing}, [2]i32{1, 13})
	testing.expect_value(t, zero.h_advance, Maybe(u32)(12))
	testing.expect_value(t, zero.origin, Origin.Top_Left)
	testing.expect_value(
		t,
		bitmap_glyph_pixel_extents(&zero),
		Glyph_Extents(i32){x_bearing = 1, y_bearing = 13, width = 11, height = 13},
	)
	strike_1, strike_1_ok := bitmap_strikes_get(&bitmaps, 1)
	testing.expect(t, strike_1_ok)
	two, two_ok := bitmap_strike_get(&strike_1, font_types.Glyph_Id(2))
	testing.expect(t, two_ok)
	testing.expect_value(t, [2]u32{two.width, two.height}, [2]u32{39, 52})
	testing.expect_value(t, [2]i32{two.x_bearing, two.y_bearing}, [2]i32{0, 0})
	testing.expect_value(t, [2]i32{two.inner_x_bearing, two.inner_y_bearing}, [2]i32{6, 52})
	testing.expect_value(t, two.h_advance, Maybe(u32)(51))
	_, is_png := two.pixels.([]u8)
	testing.expect(t, is_png)
}

@(test)
port__model__glyph__bitmap__tests__strike_selection_follows_harfbuzz :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, CBDT)
	if !ok {
		return
	}
	defer font_destroy(&font)
	bitmaps := font_bitmap_strikes(&font)
	expect_strike_for :: proc(
		t: ^testing.T,
		bitmaps: ^Bitmap_Strikes,
		ppem: Maybe(f32),
		expected: u16,
		loc := #caller_location,
	) {
		strike, ok := bitmap_strikes_select(bitmaps, ppem)
		testing.expectf(t, ok, "%v: no strike", ppem, loc = loc)
		testing.expectf(
			t,
			bitmap_strike_ppem(&strike) == expected,
			"%v: %d, not %d",
			ppem,
			bitmap_strike_ppem(&strike),
			expected,
			loc = loc,
		)
	}
	// The smallest strike at least as large as the size.
	expect_strike_for(t, &bitmaps, 12.0, 16)
	expect_strike_for(t, &bitmaps, 16.0, 16)
	expect_strike_for(t, &bitmaps, 17.0, 64)
	expect_strike_for(t, &bitmaps, 60.0, 64)
	// Past every strike, the largest.
	expect_strike_for(t, &bitmaps, 200.0, 128)
	// A fractional size takes the strike at least as large.
	expect_strike_for(t, &bitmaps, 16.5, 64)
	expect_strike_for(t, &bitmaps, 15.5, 16)
	// No size, or one HarfBuzz would read as zero, picks the largest.
	expect_strike_for(t, &bitmaps, nil, 128)
	for ppem in ([?]f32{0.0, math.copy_sign(f32(0.0), f32(-1.0)), -12.0, math.nan_f32()}) {
		expect_strike_for(t, &bitmaps, ppem, 128)
	}
	at_12, at_12_ok := bitmap_strikes_select_bitmap(&bitmaps, font_types.Glyph_Id(2), 12.0)
	testing.expect(t, at_12_ok)
	testing.expect_value(t, at_12.ppem_x, 16)
	at_0, at_0_ok := bitmap_strikes_select_bitmap(&bitmaps, font_types.Glyph_Id(2), 0.0)
	testing.expect(t, at_0_ok)
	testing.expect_value(t, at_0.ppem_x, 128)
}

@(test)
port__model__glyph__bitmap__tests__a_glyph_comes_from_the_best_strike_that_has_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, CBDT)
	if !ok {
		return
	}
	defer font_destroy(&font)
	bitmaps := font_bitmap_strikes(&font)
	gid := font_types.Glyph_Id(2)
	Case :: struct {
		ppem:     Maybe(f32),
		expected: u16,
	}
	for c in ([?]Case{{f32(12.0), 16}, {f32(17.0), 64}, {f32(60.0), 64}, {nil, 128}}) {
		bitmap, bitmap_ok := bitmap_strikes_select_bitmap(&bitmaps, gid, c.ppem)
		testing.expectf(t, bitmap_ok, "%v", c.ppem)
		testing.expectf(t, bitmap_glyph_ppem(&bitmap) == c.expected, "%v", c.ppem)
	}
	// The ranking alone, as a strike missing a glyph would apply it.
	testing.expect(t, closer_to(12.0, 16, 64))
	testing.expect(t, !closer_to(12.0, 64, 16))
	testing.expect(t, closer_to(200.0, 128, 64))
	testing.expect(t, closer_to(nil, 128, 16))
	testing.expect(t, !closer_to(nil, 16, 128))
}

@(test)
port__model__glyph__bitmap__tests__extents_scale_to_font_units_as_harfbuzz_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, CBDT)
	if !ok {
		return
	}
	defer font_destroy(&font)
	bitmaps := font_bitmap_strikes(&font)
	glyph, glyph_ok := bitmap_strikes_select_bitmap(&bitmaps, font_types.Glyph_Id(0), 16.0)
	testing.expect(t, glyph_ok)
	extents := bitmap_glyph_extents(&glyph)
	scale := f32(font_units_per_em(&font)) / 16.0
	testing.expect_value(t, extents.x_bearing, math.round(1.0 * scale))
	testing.expect_value(t, extents.y_bearing, math.round(13.0 * scale))
	testing.expect_value(t, extents.width, math.round(11.0 * scale))
	testing.expect_value(t, extents.height, math.round(13.0 * scale))
}

// The font whose tables `table_fn` provides from `testdata/<rel>`, the bytes
// of its `env`. Destroy it with `font_destroy`.
table_function_font :: proc(
	t: ^testing.T,
	rel: string,
	table_fn: Table_Fn,
	loc := #caller_location,
) -> (
	font: Font,
	ok: bool,
) {
	data := read_testdata(t, rel, loc) or_return
	// Takes ownership of `data`.
	source := support.arc_closure_create(data, table_fn, proc(env: ^[]u8) {
		delete(env^)
	})
	font, ok = font_make(source_from_arc(source), 0)
	testing.expectf(t, ok, "%s: not a font", rel, loc = loc)
	return font, ok
}

// A strike with no size has no glyphs, as in HarfBuzz, so the search
// moves on to the next strike.
@(test)
port__model__glyph__bitmap__tests__a_strike_with_no_size_has_no_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := table_function_font(
	t,
	CBDT,
	proc(env: rawptr, tag: font_types.Tag) -> (blob: Blob, ok: bool) {
		font, font_err := font_ref_make((^[]u8)(env)^)
		if font_err != nil {
			return {}, false
		}
		table := font_ref_table_data(&font, tag) or_return
		data := slice.clone_to_dynamic(table.bytes)
		if tag == {'C', 'B', 'L', 'C'} {
			// The first size record's horizontal ppem: an eight byte
			// header, then 44 bytes into the record.
			data[52] = 0
		}
		return blob_from_dynamic(data), true
	},
	)
	if !ok {
		return
	}
	defer font_destroy(&font)
	bitmaps := font_bitmap_strikes(&font)
	strike, strike_ok := bitmap_strikes_get(&bitmaps, 0)
	testing.expect(t, strike_ok)
	testing.expect_value(t, bitmap_strike_ppem_x(&strike), 0)
	_, found := bitmap_strike_get(&strike, font_types.Glyph_Id(0))
	testing.expect(t, !found)
	glyph, glyph_ok := bitmap_strikes_select_bitmap(&bitmaps, font_types.Glyph_Id(0), 1.0)
	testing.expect(t, glyph_ok)
	testing.expect(t, glyph.ppem_x > 0)
	extents := bitmap_glyph_extents(&glyph)
	testing.expect(t, !math.is_nan(extents.width) && !math.is_inf(extents.width) && extents.width > 0.0)
}

@(test)
port__model__glyph__bitmap__tests__sbix_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, NOTO_HANDWRITING_SBIX)
	if !ok {
		return
	}
	defer font_destroy(&font)
	bitmaps := font_bitmap_strikes(&font)
	testing.expect_value(t, bitmap_strikes_source(&bitmaps), Maybe(Bitmap_Source)(.Sbix))
	testing.expect_value(t, bitmap_strikes_len(&bitmaps), 1)
	strike, strike_ok := bitmap_strikes_get(&bitmaps, 0)
	testing.expect(t, strike_ok)
	testing.expect_value(t, bitmap_strike_ppem(&strike), 109)
	glyph, glyph_ok := bitmap_strike_get(&strike, font_types.Glyph_Id(7))
	testing.expect(t, glyph_ok)
	testing.expect_value(t, glyph.glyph, font_types.Glyph_Id(7))
	testing.expect_value(t, glyph.source, Bitmap_Source.Sbix)
	// The glyph has no outline, so nothing moves its origin.
	testing.expect_value(t, [2]i32{glyph.x_bearing, glyph.y_bearing}, [2]i32{0, 0})
	testing.expect_value(t, [2]i32{glyph.inner_x_bearing, glyph.inner_y_bearing}, [2]i32{4, -27})
	testing.expect_value(t, glyph.origin, Origin.Bottom_Left)
	_, is_png := glyph.pixels.([]u8)
	testing.expect(t, is_png)
	testing.expect(t, glyph.width > 0 && glyph.height > 0)
	// The bearing to the top of the image is the height above the offset.
	testing.expect_value(t, bitmap_glyph_pixel_extents(&glyph).y_bearing, i32(glyph.height) - 27)
	testing.expect_value(t, glyph.h_advance, Maybe(u32)(nil))
}

@(test)
port__model__glyph__bitmap__tests__sbix_bearings_come_from_the_outline_the_image_stands_in_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, NOTO_HANDWRITING_SBIX)
	if !ok {
		return
	}
	defer font_destroy(&font)
	// Glyph 0 is the only glyph with contours: its `hmtx` bearing is 51
	// and its stated box reaches down to -250.
	x_bearing, y_bearing := sbix_bearings(&font, font_types.Glyph_Id(0))
	testing.expect_value(t, [2]i32{x_bearing, y_bearing}, [2]i32{51, -250})
	// Glyph 7 has an image but no contours, so its origin stays put.
	x_bearing, y_bearing = sbix_bearings(&font, font_types.Glyph_Id(7))
	testing.expect_value(t, [2]i32{x_bearing, y_bearing}, [2]i32{0, 0})
}

@(test)
port__model__glyph__bitmap__tests__ebdt_masks :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, EMBEDDED_BITMAPS)
	if !ok {
		return
	}
	defer font_destroy(&font)
	bitmaps := font_bitmap_strikes_with(&font, glyph_source_order_make({.Ebdt}))
	testing.expect_value(t, bitmap_strikes_source(&bitmaps), Maybe(Bitmap_Source)(.Ebdt))
	strike, strike_ok := bitmap_strikes_get(&bitmaps, 0)
	testing.expect(t, strike_ok)
	testing.expect_value(t, [2]u16{bitmap_strike_ppem_x(&strike), bitmap_strike_ppem_y(&strike)}, [2]u16{7, 7})
	glyph, glyph_ok := bitmap_strike_get(&strike, font_types.Glyph_Id(1))
	testing.expect(t, glyph_ok)
	testing.expect_value(t, glyph.glyph, font_types.Glyph_Id(1))
	testing.expect_value(t, glyph.source, Bitmap_Source.Ebdt)
	testing.expect_value(t, [2]u32{glyph.width, glyph.height}, [2]u32{3, 8})
	mask, is_mask := glyph.pixels.(Mask)
	if !testing.expect(t, is_mask, "expected a mask") {
		return
	}
	testing.expect_value(t, mask.bits_per_pixel, 1)
	testing.expect(t, mask.packed)
	// The data is 0xee, 0xae, 0xea: three columns of eight rows.
	testing.expectf(t, slice.equal(mask.data, []u8{0xee, 0xae, 0xea}), "%x", mask.data)
}

@(test)
port__model__glyph__bitmap__tests__default_order_prefers_cbdt_over_ebdt :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := font_of(t, EMBEDDED_BITMAPS)
	if !ok {
		return
	}
	defer font_destroy(&font)
	bitmaps := font_bitmap_strikes(&font)
	testing.expect_value(t, bitmap_strikes_source(&bitmaps), Maybe(Bitmap_Source)(.Cbdt))
	outlines := font_bitmap_strikes_with(&font, GLYPH_SOURCE_ORDER_OUTLINES)
	testing.expect_value(t, bitmap_strikes_source(&outlines), Maybe(Bitmap_Source)(nil))
}

// A font with only EBDT bitmaps still has bitmaps, though the extents
// order leaves EBDT out.
@(test)
port__model__glyph__bitmap__tests__a_font_with_only_ebdt_has_bitmaps :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := table_function_font(
		t,
		EMBEDDED_BITMAPS,
		proc(env: rawptr, tag: font_types.Tag) -> (blob: Blob, ok: bool) {
			if tag == {'C', 'B', 'D', 'T'} || tag == {'C', 'B', 'L', 'C'} {
				return {}, false
			}
			font, font_err := font_ref_make((^[]u8)(env)^)
			if font_err != nil {
				return {}, false
			}
			table := font_ref_table_data(&font, tag) or_return
			return blob_copy(table.bytes), true
		},
	)
	if !ok {
		return
	}
	defer font_destroy(&font)
	bitmaps := font_bitmap_strikes(&font)
	testing.expect_value(t, bitmap_strikes_source(&bitmaps), Maybe(Bitmap_Source)(.Ebdt))
	testing.expect(t, !bitmap_strikes_is_empty(&bitmaps))
	testing.expect(t, !glyph_source_order_contains(GLYPH_SOURCE_ORDER_DEFAULT, .Ebdt))
}

// Expects `mask_make` to accept `data`, and to keep `length` bytes of it.
expect_mask :: proc(
	t: ^testing.T,
	data: []u8,
	width, height: u32,
	bits_per_pixel: u8,
	packed: bool,
	length: int,
	loc := #caller_location,
) {
	mask, ok := mask_make(data, width, height, bits_per_pixel, packed)
	testing.expect(t, ok, loc = loc)
	testing.expect_value(t, len(mask.data), length, loc = loc)
}

@(test)
port__model__glyph__bitmap__tests__unpacked_mask_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 4 by 2, 1 bit per pixel, each row a byte: 1010 then 0101.
	expect_mask(t, {0xA0, 0x50}, 4, 2, 1, false, 2)
	// 3 by 2, 4 bits per pixel, rows padded to two bytes.
	expect_mask(t, {0xF8, 0x40, 0x05, 0xA0}, 3, 2, 4, false, 4)
	// 4 by 1, 2 bits per pixel.
	expect_mask(t, {0xE4}, 4, 1, 2, false, 1)
}

@(test)
port__model__glyph__bitmap__tests__packed_mask_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 3 by 3, 1 bit per pixel, nine bits run together.
	expect_mask(t, {0xAB, 0x00}, 3, 3, 1, true, 2)
	// 5 by 2, 2 bits per pixel.
	expect_mask(t, {0xE4, 0xC6, 0xC0}, 5, 2, 2, true, 3)
	// 3 by 2, 4 bits per pixel.
	expect_mask(t, {0xF0, 0x84, 0xA5}, 3, 2, 4, true, 3)
	// A byte per pixel copies through.
	expect_mask(t, {100, 200, 50, 0, 128, 255}, 3, 2, 8, true, 6)
}

@(test)
port__model__glyph__bitmap__tests__short_or_odd_masks_are_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, short_packed := mask_make({0xFF}, 3, 3, 1, true)
	testing.expect(t, !short_packed)
	_, short_padded := mask_make({1, 2, 3}, 4, 2, 8, false)
	testing.expect(t, !short_padded)
	zeros: [16]u8
	_, odd := mask_make(zeros[:], 2, 2, 3, false)
	testing.expect(t, !odd)
	expect_mask(t, {}, 0, 5, 8, false, 0)
}

@(test)
port__model__glyph__bitmap__tests__bgra_rows_and_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	data: [16]u8
	for &byte_, i in data {
		byte_ = u8(i)
	}
	bgra, ok := bgra_make(data[:], 2, 2)
	testing.expect(t, ok)
	testing.expect(t, slice.equal(bgra.data, data[:]))
	_, short := bgra_make(data[:], 3, 2)
	testing.expect(t, !short)
}

// Both conversions between `Bitmap_Source` and `Glyph_Source`, for every
// source.
@(test)
port__model__glyph__bitmap__sources_convert_to_glyph_sources_and_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	for source in Bitmap_Source {
		back, err := bitmap_source_try_from_glyph_source(glyph_source_from_bitmap_source(source))
		testing.expect_value(t, err, Maybe(Glyph_Source)(nil))
		testing.expect_value(t, back, source)
	}
	for source in ([?]Glyph_Source{.Colr, .Varc, .Glyf, .Cff2, .Cff, .Type1}) {
		_, err := bitmap_source_try_from_glyph_source(source)
		testing.expect_value(t, err, Maybe(Glyph_Source)(source))
	}
}

// ---------------------------------------------------------------------------
// The golden test (testdata/model-bitmap-01/README.md)
// ---------------------------------------------------------------------------

// The files dumped after the shared corpus: the fonts of testdata/bitmap-01,
// macOS fonts with bitmap tables, then the fonts of testdata/model-bitmap-01.
// A `.Testdata` file is at `testdata/<path>/<name>`.
@(rodata)
bitmap_glyph_corpus := [?]Golden_Entry {
	{name = "ttf-parser-bitmap.otb", kind = .Font, source = .Testdata, path = "bitmap-01/fonts/"},
	{name = "synth-bitmaps.ttf", kind = .Edge, source = .Testdata, path = "bitmap-01/fonts/"},
	{name = "standin-embedded-bitmaps.ttf", kind = .Edge, source = .Testdata, path = "bitmap-01/fonts/"},
	{name = "standin-cbdt.ttf", kind = .Edge, source = .Testdata, path = "bitmap-01/fonts/"},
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
	{name = "cbdt.ttf", kind = .Font, source = .Testdata, path = "model-bitmap-01/fonts/"},
	{name = "embedded_bitmaps.ttf", kind = .Font, source = .Testdata, path = "model-bitmap-01/fonts/"},
	{name = "noto_handwriting-sbix.ttf", kind = .Font, source = .Testdata, path = "model-bitmap-01/fonts/"},
	{name = "synth-model-bitmaps.ttf", kind = .Edge, source = .Testdata, path = "model-bitmap-01/fonts/"},
	{name = "synth-model-bitmaps-empty.ttf", kind = .Edge, source = .Testdata, path = "model-bitmap-01/fonts/"},
	{
		name = "synth-model-bitmaps-unreadable-sbix.ttf",
		kind = .Edge,
		source = .Testdata,
		path = "model-bitmap-01/fonts/",
	},
}

// Glyph ranges longer than this are written for a sample of glyphs.
SAMPLE_ABOVE :: 64

// At most this many bytes of a bitmap's data go into its digest.
DIGEST_BYTES :: 1024

// The sizes strikes are selected for.
make_ppems :: proc() -> [17]Maybe(f32) {
	return {
		nil,
		f32(8.0),
		f32(12.0),
		f32(15.5),
		f32(16.0),
		f32(16.5),
		f32(24.0),
		f32(48.0),
		f32(96.0),
		f32(160.0),
		f32(1000.0),
		transmute(f32)u32(0x00800000), // f32::MIN_POSITIVE
		f32(0.0),
		transmute(f32)u32(0x80000000), // -0.0
		f32(-12.0),
		transmute(f32)u32(0x7fc00000), // f32::NAN
		math.INF_F32,
	}
}

@(test)
port__model__glyph__bitmap__bitmap_glyphs_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		expect_dump(t, entry.name, data)
		delete(data)
	}
	for entry in bitmap_glyph_corpus {
		data: []u8
		ok: bool
		if entry.source == .Testdata {
			data, ok = read_testdata(t, strings.concatenate({entry.path, entry.name}, context.temp_allocator))
		} else {
			data, ok = golden_read(t, entry)
		}
		if !ok {
			continue
		}
		expect_dump(t, entry.name, data)
		delete(data)
	}
}

expect_dump :: proc(t: ^testing.T, name: string, data: []u8) {
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	dump_file(&d, data)
	rel := strings.concatenate({"model-bitmap-01/", name, ".bitmap-glyphs.txt"}, context.temp_allocator)
	golden_expect(t, rel, strings.to_string(d.text))
}

// The length of a bitmap's data and the digest of its first bytes.
write_data :: proc(b: ^strings.Builder, data: []u8) {
	fmt.sbprintf(b, "%d %016x", len(data), hash.fnv64a(data[:min(len(data), DIGEST_BYTES)]))
}

source_text :: proc(source: Maybe(Bitmap_Source)) -> string {
	names := [Bitmap_Source]string {
		.Sbix = "Sbix",
		.Cbdt = "Cbdt",
		.Ebdt = "Ebdt",
	}
	if s, ok := source.?; ok {
		return names[s]
	}
	return "none"
}

dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	faces := 1
	if file, err := file_make(data); err == nil {
		count := 0
		it := file_fonts(&file)
		for _ in file_fonts_next(&it) {
			count += 1
		}
		faces = max(count, 1)
	}
	for i in 0 ..< faces {
		font, ok := font_make(source_from_blob(blob_copy(data)), u32(i))
		if !ok {
			golden_line(d, "face %d: none", i)
			continue
		}
		golden_line(d, "face %d: num_glyphs %d units_per_em %d", i, font_num_glyphs(&font), font_units_per_em(&font))
		dump_face(d, &font)
		font_destroy(&font)
	}
}

dump_face :: proc(d: ^Golden_Dump, font: ^Font) {
	order_line :: proc(d: ^Golden_Dump, label: string, strikes: Bitmap_Strikes) {
		strikes := strikes
		golden_line(
			d,
			"order %s: source %s len %d empty %v",
			label,
			source_text(bitmap_strikes_source(&strikes)),
			bitmap_strikes_len(&strikes),
			bitmap_strikes_is_empty(&strikes),
		)
	}
	order_line(d, "-", font_bitmap_strikes(font))
	Order :: struct {
		label: string,
		order: Glyph_Source_Order,
	}
	orders := [?]Order {
		{"BITMAPS", GLYPH_SOURCE_ORDER_BITMAPS},
		{"DEFAULT", GLYPH_SOURCE_ORDER_DEFAULT},
		{"ALL", GLYPH_SOURCE_ORDER_ALL},
		{"OUTLINES", GLYPH_SOURCE_ORDER_OUTLINES},
		{"EMPTY", GLYPH_SOURCE_ORDER_EMPTY},
		{"Cbdt,Sbix", glyph_source_order_make({.Cbdt, .Sbix})},
		{"Glyf,Ebdt,Colr,Cbdt", glyph_source_order_make({.Glyf, .Ebdt, .Colr, .Cbdt})},
	}
	for o in orders {
		order_line(d, o.label, font_bitmap_strikes_with(font, o.order))
	}
	for source in ([?]Glyph_Source{.Sbix, .Cbdt, .Ebdt}) {
		strikes := font_bitmap_strikes_with(font, glyph_source_order_make({source}))
		if bitmap_strikes_source(&strikes) != nil {
			dump_strikes(d, &strikes, font_num_glyphs(font))
		}
	}
}

// Where a glyph's bitmap comes from: one strike, or the strikes with the size
// to select one for.
Get_Bitmap :: union {
	^Bitmap_Strike,
	Get_Bitmap_Select,
}

Get_Bitmap_Select :: struct {
	strikes: ^Bitmap_Strikes, // Borrowed: valid until the call returns.
	ppem:    Maybe(f32),
}

get_bitmap :: proc(get: Get_Bitmap, glyph: u32) -> (bitmap: Bitmap_Glyph, ok: bool) {
	switch g in get {
	case ^Bitmap_Strike:
		return bitmap_strike_get(g, font_types.Glyph_Id(glyph))
	case Get_Bitmap_Select:
		return bitmap_strikes_select_bitmap(g.strikes, font_types.Glyph_Id(glyph), g.ppem)
	}
	return {}, false
}

dump_strikes :: proc(d: ^Golden_Dump, strikes: ^Bitmap_Strikes, num_glyphs: u32) {
	b := &d.text
	source := source_text(bitmap_strikes_source(strikes))
	count := bitmap_strikes_len(strikes)
	golden_line(d, "%s: len %d empty %v", source, count, bitmap_strikes_is_empty(strikes))
	for index in 0 ..= count {
		fmt.sbprintf(b, "%s strike %d: ", source, index)
		if strike, ok := bitmap_strikes_get(strikes, index); ok {
			write_strike(b, &strike)
			strings.write_byte(b, '\n')
			dump_glyphs(d, num_glyphs, &strike)
		} else {
			strings.write_string(b, "none\n")
		}
	}
	fmt.sbprintf(b, "%s iter:", source)
	it := bitmap_strikes_iter(strikes)
	for strike in bitmap_strikes_iter_next(&it) {
		strike := strike
		fmt.sbprintf(b, " %d", bitmap_strike_ppem(&strike))
	}
	strings.write_byte(b, '\n')
	for ppem in make_ppems() {
		label := "none"
		if p, ok := ppem.?; ok {
			text := strings.builder_make(context.temp_allocator)
			golden_f32(&text, p)
			label = strings.to_string(text)
		}
		fmt.sbprintf(b, "%s select %s: ", source, label)
		if strike, ok := bitmap_strikes_select(strikes, ppem); ok {
			// The glyphs tell strikes of one size apart.
			write_strike(b, &strike)
			strings.write_string(b, " glyphs ")
			write_digest(b, num_glyphs, &strike)
			strings.write_byte(b, '\n')
		} else {
			strings.write_string(b, "none\n")
		}
		fmt.sbprintf(b, "%s select_bitmap %s: ", source, label)
		write_digest(b, num_glyphs, Get_Bitmap_Select{strikes, ppem})
		strings.write_byte(b, '\n')
	}
}

write_strike :: proc(b: ^strings.Builder, strike: ^Bitmap_Strike) {
	fmt.sbprintf(
		b,
		"ppem %dx%d %d source %s",
		bitmap_strike_ppem_x(strike),
		bitmap_strike_ppem_y(strike),
		bitmap_strike_ppem(strike),
		source_text(bitmap_strike_source(strike)),
	)
}

// Whether `glyph` of `0..=num_glyphs` gets its own line.
sampled :: proc(glyph, num_glyphs: u32) -> bool {
	return num_glyphs < SAMPLE_ABOVE || glyph < 16 || glyph % 257 == 0 || num_glyphs - glyph < 4
}

// The lines of the glyphs that have a bitmap, sampled, then the count of
// all those glyphs and the digest of their lines. The range has one glyph
// past the font's last.
dump_glyphs :: proc(d: ^Golden_Dump, num_glyphs: u32, get: Get_Bitmap) {
	all := strings.builder_make()
	defer strings.builder_destroy(&all)
	count := 0
	for glyph in 0 ..= num_glyphs {
		bitmap := get_bitmap(get, glyph) or_continue
		start := len(all.buf)
		write_glyph(&all, glyph, &bitmap)
		strings.write_byte(&all, '\n')
		if sampled(glyph, num_glyphs) {
			strings.write_string(&d.text, "  ")
			strings.write_bytes(&d.text, all.buf[start:])
		}
		count += 1
	}
	golden_line(d, "  glyphs %d digest %016x", count, hash.fnv64a(all.buf[:]))
}

// The count of the glyphs that have a bitmap, and the digest of the strike
// size and pixel data of each.
write_digest :: proc(b: ^strings.Builder, num_glyphs: u32, get: Get_Bitmap) {
	all := strings.builder_make()
	defer strings.builder_destroy(&all)
	count := 0
	for glyph in 0 ..= num_glyphs {
		bitmap := get_bitmap(get, glyph) or_continue
		fmt.sbprintf(&all, "%d %dx%d ", glyph, bitmap.ppem_x, bitmap.ppem_y)
		write_pixels(&all, bitmap.pixels)
		strings.write_byte(&all, '\n')
		count += 1
	}
	fmt.sbprintf(b, "%d digest %016x", count, hash.fnv64a(all.buf[:]))
}

write_glyph :: proc(b: ^strings.Builder, requested: u32, bitmap: ^Bitmap_Glyph) {
	extents := bitmap_glyph_extents(bitmap)
	fmt.sbprintf(
		b,
		"glyph %d: glyph %d source %s size %dx%d bearing %d,%d inner %d,%d advance ",
		requested,
		u32(bitmap.glyph),
		source_text(bitmap.source),
		bitmap.width,
		bitmap.height,
		bitmap.x_bearing,
		bitmap.y_bearing,
		bitmap.inner_x_bearing,
		bitmap.inner_y_bearing,
	)
	if advance, ok := bitmap.h_advance.?; ok {
		fmt.sbprintf(b, "%d", advance)
	} else {
		strings.write_string(b, "none")
	}
	fmt.sbprintf(
		b,
		" ppem %dx%d %d origin %s extents ",
		bitmap.ppem_x,
		bitmap.ppem_y,
		bitmap_glyph_ppem(bitmap),
		"TopLeft" if bitmap.origin == .Top_Left else "BottomLeft",
	)
	golden_f32(b, extents.x_bearing)
	strings.write_byte(b, ' ')
	golden_f32(b, extents.y_bearing)
	strings.write_byte(b, ' ')
	golden_f32(b, extents.width)
	strings.write_byte(b, ' ')
	golden_f32(b, extents.height)
	strings.write_string(b, " pixels ")
	write_pixels(b, bitmap.pixels)
}

write_pixels :: proc(b: ^strings.Builder, pixels: Pixels) {
	pixels := pixels
	switch &p in pixels {
	case []u8:
		strings.write_string(b, "Png ")
		write_data(b, p)
	case Bgra:
		fmt.sbprintf(b, "Bgra %dx%d ", p.width, p.height)
		write_data(b, p.data)
	case Mask:
		fmt.sbprintf(b, "Mask %dx%d bits %d packed %v ", p.width, p.height, p.bits_per_pixel, p.packed)
		write_data(b, p.data)
	}
}

// Fonts whose mutants (`golden_expect_mutants`) are dumped.
@(rodata)
mutant_fonts := [?]string {
	"model-bitmap-01/fonts/synth-model-bitmaps.ttf",
	"model-bitmap-01/fonts/synth-model-bitmaps-unreadable-sbix.ttf",
	"model-bitmap-01/fonts/embedded_bitmaps.ttf",
	"model-bitmap-01/fonts/cbdt.ttf",
	"model-bitmap-01/fonts/noto_handwriting-sbix.ttf",
	"bitmap-01/fonts/synth-bitmaps.ttf",
}

// Fonts with a few bytes overwritten, or cut short, read the same way.
@(test)
port__model__glyph__bitmap__mutants_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_expect_mutants(t, "model-bitmap-01", mutant_fonts[:], 24, proc(t: ^testing.T, d: ^Golden_Dump, data: []u8) {
		dump_file(d, data)
	})
}
