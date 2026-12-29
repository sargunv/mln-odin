#+test
package mln_third_party_read_fonts

// The fonts are under testdata/; testdata/model-color-01/README.md says where
// each comes from.
//
// `port__model__glyph__color__variable_font_locations_match_read_fonts` paints
// the glyphs of `COLRV0V1_VARIABLE` at 49 locations and compares every bit.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

@(private = "file")
COLRV0V1 :: "model-color-01/fonts/test_glyphs-glyf_colr_1.ttf"
@(private = "file")
COLRV0V1_VARIABLE :: "model-color-01/fonts/test_glyphs-glyf_colr_1_variable.ttf"
@(private = "file")
COLRV1_NO_CLIPLIST :: "model-color-01/fonts/test_glyphs-glyf_colr_1_no_cliplist.subset.ttf"
@(private = "file")
COLR_GRADIENT_RECT :: "model-color-01/fonts/linear_gradient_rect_colr_1.ttf"
@(private = "file")
NOTO_COLOR_EMOJI_FLAGS :: "model-charmap-01/fonts/noto_color_emoji_flags.ttf"
@(private = "file")
VAZIRMATN_VAR :: "model-font-01/fonts/vazirmatn_var_trimmed.ttf"

// ---------------------------------------------------------------------------
// test_glyph_defs.rs: characters for each kind of color glyph in the
// `COLRV0V1_VARIABLE` test font. The metrics tests read them too.
// ---------------------------------------------------------------------------

@(private)
GRADIENT_STOPS_REPEAT :: [4]rune{'\U000f0100', '\U000f0101', '\U000f0102', '\U000f0103'}
@(private)
SWEEP_VARSWEEP :: [72]rune {
	'\U000f0200',
	'\U000f0201',
	'\U000f0202',
	'\U000f0203',
	'\U000f0204',
	'\U000f0205',
	'\U000f0206',
	'\U000f0207',
	'\U000f0208',
	'\U000f0209',
	'\U000f020a',
	'\U000f020b',
	'\U000f020c',
	'\U000f020d',
	'\U000f020e',
	'\U000f020f',
	'\U000f0210',
	'\U000f0211',
	'\U000f0212',
	'\U000f0213',
	'\U000f0214',
	'\U000f0215',
	'\U000f0216',
	'\U000f0217',
	'\U000f0218',
	'\U000f0219',
	'\U000f021a',
	'\U000f021b',
	'\U000f021c',
	'\U000f021d',
	'\U000f021e',
	'\U000f021f',
	'\U000f0220',
	'\U000f0221',
	'\U000f0222',
	'\U000f0223',
	'\U000f0224',
	'\U000f0225',
	'\U000f0226',
	'\U000f0227',
	'\U000f0228',
	'\U000f0229',
	'\U000f022a',
	'\U000f022b',
	'\U000f022c',
	'\U000f022d',
	'\U000f022e',
	'\U000f022f',
	'\U000f0230',
	'\U000f0231',
	'\U000f0232',
	'\U000f0233',
	'\U000f0234',
	'\U000f0235',
	'\U000f0236',
	'\U000f0237',
	'\U000f0238',
	'\U000f0239',
	'\U000f023a',
	'\U000f023b',
	'\U000f023c',
	'\U000f023d',
	'\U000f023e',
	'\U000f023f',
	'\U000f0240',
	'\U000f0241',
	'\U000f0242',
	'\U000f0243',
	'\U000f0244',
	'\U000f0245',
	'\U000f0246',
	'\U000f0247',
}
@(private)
PAINT_SCALE :: [6]rune{'\U000f0300', '\U000f0301', '\U000f0302', '\U000f0303', '\U000f0304', '\U000f0305'}
@(private)
EXTEND_MODE :: [9]rune {
	'\U000f0500',
	'\U000f0501',
	'\U000f0502',
	'\U000f0503',
	'\U000f0504',
	'\U000f0505',
	'\U000f0506',
	'\U000f0507',
	'\U000f0508',
}
@(private)
PAINT_ROTATE :: [4]rune{'\U000f0600', '\U000f0601', '\U000f0602', '\U000f0603'}
@(private)
PAINT_SKEW :: [6]rune{'\U000f0700', '\U000f0701', '\U000f0702', '\U000f0703', '\U000f0704', '\U000f0705'}
@(private)
PAINT_TRANSFORM :: [4]rune{'\U000f0800', '\U000f0801', '\U000f0802', '\U000f0803'}
@(private)
PAINT_TRANSLATE :: [7]rune {
	'\U000f0900',
	'\U000f0901',
	'\U000f0902',
	'\U000f0903',
	'\U000f0904',
	'\U000f0905',
	'\U000f0906',
}
@(private)
COMPOSITE_MODE :: [28]rune {
	'\U000f0a00',
	'\U000f0a01',
	'\U000f0a02',
	'\U000f0a03',
	'\U000f0a04',
	'\U000f0a05',
	'\U000f0a06',
	'\U000f0a07',
	'\U000f0a08',
	'\U000f0a09',
	'\U000f0a0a',
	'\U000f0a0b',
	'\U000f0a0c',
	'\U000f0a0d',
	'\U000f0a0e',
	'\U000f0a0f',
	'\U000f0a10',
	'\U000f0a11',
	'\U000f0a12',
	'\U000f0a13',
	'\U000f0a14',
	'\U000f0a15',
	'\U000f0a16',
	'\U000f0a17',
	'\U000f0a18',
	'\U000f0a19',
	'\U000f0a1a',
	'\U000f0a1b',
}
@(private)
FOREGROUND_COLOR :: [8]rune {
	'\U000f0b00',
	'\U000f0b01',
	'\U000f0b02',
	'\U000f0b03',
	'\U000f0b04',
	'\U000f0b05',
	'\U000f0b06',
	'\U000f0b07',
}
@(private)
CLIPBOX :: [5]rune{'\U000f0c00', '\U000f0c01', '\U000f0c02', '\U000f0c03', '\U000f0c04'}
@(private)
GRADIENT_P2_SKEWED :: [1]rune{'\U000f0d00'}
@(private)
VARIABLE_ALPHA :: [1]rune{'\U000f1000'}
@(private)
NO_CYCLE_MULTI_COLRGLYPH :: [1]rune{'\U000f1200'}
@(private)
SWEEP_COINCIDENT :: [24]rune {
	'\U000f1300',
	'\U000f1301',
	'\U000f1302',
	'\U000f1303',
	'\U000f1304',
	'\U000f1305',
	'\U000f1306',
	'\U000f1307',
	'\U000f1308',
	'\U000f1309',
	'\U000f130a',
	'\U000f130b',
	'\U000f130c',
	'\U000f130d',
	'\U000f130e',
	'\U000f130f',
	'\U000f1310',
	'\U000f1311',
	'\U000f1312',
	'\U000f1313',
	'\U000f1314',
	'\U000f1315',
	'\U000f1316',
	'\U000f1317',
}
@(private)
COLORED_CIRCLES_V0 :: [1]rune{'\U000f0e00'}
@(private)
COLORED_CIRCLES_V1 :: [1]rune{'\U000f0e01'}
@(private)
PAINTCOLRGLYPH_CYCLE :: [3]rune{'\U000f1100', '\U000f1101', '\U000f1200'}
@(private)
PAINT_GLYPH_NESTED :: [16]rune {
	'\U000f1400',
	'\U000f1401',
	'\U000f1402',
	'\U000f1403',
	'\U000f1404',
	'\U000f1405',
	'\U000f1406',
	'\U000f1407',
	'\U000f1408',
	'\U000f1409',
	'\U000f140a',
	'\U000f140b',
	'\U000f140c',
	'\U000f140d',
	'\U000f140e',
	'\U000f140f',
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

// A font over bytes the test owns. Destroy with `test_font_destroy`; `font`
// must not move while anything borrows it.
@(private = "file")
Test_Font :: struct {
	data: []u8, // Owned.
	font: Font,
}

// The bytes of `testdata/<rel>`; free them with `delete`.
@(private = "file")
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

// A font over `data`. Takes ownership of `data`.
@(private = "file")
test_font_make :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (font: Test_Font, ok: bool) {
	font.data = data
	font.font, ok = font_make(source_from_blob(Blob(data)), 0)
	if !testing.expect(t, ok, "not a font", loc = loc) {
		delete(data)
		return {}, false
	}
	return font, true
}

@(private = "file")
test_font_read :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (font: Test_Font, ok: bool) {
	data := read_testdata(t, rel, loc) or_return
	return test_font_make(t, data, loc)
}

@(private = "file")
test_font_destroy :: proc(font: ^Test_Font) {
	font_destroy(&font.font)
	delete(font.data)
	font^ = {}
}

// The glyph that `font` maps `ch` to.
@(private = "file")
map_char :: proc(t: ^testing.T, font: ^Font, ch: rune, loc := #caller_location) -> font_types.Glyph_Id {
	glyph, ok := charmap_map_unicode(font_charmap(font), u32(ch))
	testing.expectf(t, ok, "no glyph for %x", u32(ch), loc = loc)
	return glyph
}

// The `COLR` tables of the font file `data`, which they borrow.
@(private = "file")
read_colr_tables :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (tables: Colr_Tables, ok: bool) {
	colr := read_colr(t, data, loc) or_return
	return colr_tables_make(colr), true
}

// The `COLR` table of the font in `data`.
@(private = "file")
read_colr :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (colr: Colr, ok: bool) {
	font, font_err := font_ref_make(data)
	testing.expect_value(t, font_err, nil, loc = loc) or_return
	err: Read_Error
	colr, err = table_provider_colr(&font)
	testing.expect_value(t, err, nil, loc = loc) or_return
	return colr, true
}

// A sink that ignores everything.
@(private = "file")
dummy_sink_make :: proc() -> Paint_Sink {
	return Paint_Sink{vtable = &dummy_sink_vtable}
}

@(private = "file", rodata)
dummy_sink_vtable := Paint_Sink_VTable {
	push_transform = proc(_: ^Paint_Sink, _: font_types.Matrix(f32)) {},
	pop_transform = proc(_: ^Paint_Sink) {},
	push_clip_glyph = proc(_: ^Paint_Sink, _: font_types.Glyph_Id) {},
	push_clip_box = proc(_: ^Paint_Sink, _: font_types.Bounding_Box(f32)) {},
	pop_clip = proc(_: ^Paint_Sink) {},
	fill = proc(_: ^Paint_Sink, _: Brush) {},
	push_layer = proc(_: ^Paint_Sink, _: Composite_Mode) {},
	pop_layer = proc(_: ^Paint_Sink) {},
}

// `BeBuffer`: big-endian values appended to a byte buffer.
@(private = "file")
be_u16 :: proc(b: ^[dynamic]u8, values: ..u16) {
	for v in values {
		append(b, u8(v >> 8), u8(v))
	}
}

@(private = "file")
be_u32 :: proc(b: ^[dynamic]u8, values: ..u32) {
	for v in values {
		append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
	}
}

// `font_test_data::colr::paint_glyph2_colr`: COLRv1 base glyph 42, a
// PaintGlyph2 for outline glyph 0x123456 filled with palette entry 7.
@(private = "file")
paint_glyph2_colr :: proc() -> []u8 {
	b: [dynamic]u8
	be_u16(&b, 1) // version
	be_u16(&b, 0) // numBaseGlyphRecords
	be_u32(&b, 0) // baseGlyphRecordsOffset
	be_u32(&b, 0) // layerRecordsOffset
	be_u16(&b, 0) // numLayerRecords
	be_u32(&b, 34) // baseGlyphListOffset
	be_u32(&b, 0) // layerListOffset
	be_u32(&b, 0) // clipListOffset
	be_u32(&b, 0) // varIndexMapOffset
	be_u32(&b, 0) // itemVariationStoreOffset
	be_u32(&b, 1) // numBaseGlyphPaintRecords
	be_u16(&b, 42) // glyphID
	be_u32(&b, 10) // paintOffset, relative to BaseGlyphList
	append(&b, 33, 0, 0, 7, 0x12, 0x34, 0x56) // PaintGlyph2: child at offset 7
	append(&b, 2, 0, 7, 0x40, 0) // PaintSolid: palette 7, alpha 1
	return b[:]
}

// ---------------------------------------------------------------------------
// tables/cpal.rs
// ---------------------------------------------------------------------------

@(test)
port__tables__cpal__tests__read_sample :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, COLR_GRADIENT_RECT)
	if !data_ok {
		return
	}
	defer delete(data)
	font, font_err := font_ref_make(data)
	if !testing.expect_value(t, font_err, nil) {
		return
	}
	table, err := table_provider_cpal(&font)
	if !testing.expect_value(t, err, nil) {
		return
	}
	testing.expect_value(t, cpal_version(&table), 0)
	testing.expect_value(t, cpal_num_palette_entries(&table), 2)
	testing.expect_value(t, cpal_num_palettes(&table), 2)
	testing.expect_value(t, cpal_num_color_records(&table), 4)

	color_records, records_err, has_records := cpal_color_records_array(&table)
	testing.expect_value(t, records_err, nil)
	testing.expect(t, has_records)
	expected := [?]Color_Record {
		{red = 0x00, green = 0x00, blue = 0xFF, alpha = 0xFF},
		{red = 0x00, green = 0xFF, blue = 0xFF, alpha = 0xFF},
		{red = 0xAA, green = 0x00, blue = 0xFF, alpha = 0xFF},
		{red = 0xAA, green = 0xFF, blue = 0xFF, alpha = 0xFF},
	}
	testing.expectf(t, slice.equal(color_records, expected[:]), "color records %v", color_records)
	// A version 0 table has no palette types.
	_, _, has_types := cpal_palette_types_array(&table)
	testing.expect(t, !has_types)
}

// ---------------------------------------------------------------------------
// color.rs
// ---------------------------------------------------------------------------

@(test)
port__model__glyph__color__tests__has_colrv1_glyph :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	glyphs := font_color_glyphs(&font.font)
	testing.expect_value(t, testkit.maybe(color_glyphs_version(glyphs)), Maybe(Color_Version)(.V1))
	circles_v0 := map_char(t, &font.font, COLORED_CIRCLES_V0[0])
	_, v0_has_v1 := color_glyphs_get_with_version(glyphs, circles_v0, .V1)
	testing.expect(t, !v0_has_v1)
	_, v1_has_v1 := color_glyphs_get_with_version(glyphs, map_char(t, &font.font, COLORED_CIRCLES_V1[0]), .V1)
	testing.expect(t, v1_has_v1)
	glyph, found := color_glyphs_get(glyphs, circles_v0)
	testing.expect(t, found)
	testing.expect_value(t, color_glyph_version(&glyph), Color_Version.V0)
}

@(test)
port__model__glyph__color__tests__a_font_without_colr_has_no_color_glyphs :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, VAZIRMATN_VAR)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	glyphs := font_color_glyphs(&font.font)
	testing.expect(t, color_glyphs_is_empty(glyphs))
	testing.expect_value(t, testkit.maybe(color_glyphs_version(glyphs)), nil)
	_, found := color_glyphs_get(glyphs, font_types.Glyph_Id(1))
	testing.expect(t, !found)
}

@(test)
port__model__glyph__color__tests__paintcolrglyph_cycle_fails :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	glyph, found := color_glyphs_get_with_version(
		font_color_glyphs(&font.font),
		map_char(t, &font.font, PAINTCOLRGLYPH_CYCLE[0]),
		.V1,
	)
	if !testing.expect(t, found) {
		return
	}
	sink := dummy_sink_make()
	testing.expect_value(t, color_glyph_paint(&glyph, &sink), Error.Limit_Exceeded)
}

@(test)
port__model__glyph__color__tests__paint_glyph2_preserves_boundary_glyph_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	Fill :: struct {
		palette_index: u16,
		alpha:         f32,
	}
	Sink :: struct {
		paint_sink: Paint_Sink,
		t:          ^testing.T,
		glyphs:     [dynamic]font_types.Glyph_Id,
		fills:      [dynamic]Fill,
		clip_depth: int,
	}
	self :: proc(sink: ^Paint_Sink) -> ^Sink {
		return container_of(sink, Sink, "paint_sink")
	}
	unexpected :: proc(sink: ^Paint_Sink, what: string) {
		testing.expectf(self(sink).t, false, "unexpected %s", what)
	}
	@(static, rodata)
	vtable := Paint_Sink_VTable {
		push_transform = proc(sink: ^Paint_Sink, _: font_types.Matrix(f32)) {
			unexpected(sink, "transform")
		},
		pop_transform = proc(sink: ^Paint_Sink) {
			unexpected(sink, "transform")
		},
		push_clip_glyph = proc(sink: ^Paint_Sink, glyph: font_types.Glyph_Id) {
			append(&self(sink).glyphs, glyph)
			self(sink).clip_depth += 1
		},
		push_clip_box = proc(sink: ^Paint_Sink, _: font_types.Bounding_Box(f32)) {
			unexpected(sink, "clip box")
		},
		pop_clip = proc(sink: ^Paint_Sink) {
			testing.expect(self(sink).t, self(sink).clip_depth > 0)
			self(sink).clip_depth -= 1
		},
		fill = proc(sink: ^Paint_Sink, brush: Brush) {
			testing.expect_value(self(sink).t, self(sink).clip_depth, 1)
			solid, is_solid := brush.(Brush_Solid)
			if is_solid {
				append(&self(sink).fills, Fill{solid.palette_index, solid.alpha})
			} else {
				unexpected(sink, "brush")
			}
		},
		push_layer = proc(sink: ^Paint_Sink, _: Composite_Mode) {
			unexpected(sink, "layer")
		},
		pop_layer = proc(sink: ^Paint_Sink) {
			unexpected(sink, "layer")
		},
	}

	for gid in ([?]u32{65535, 65536, 0xffffff}) {
		colr := paint_glyph2_colr()
		defer delete(colr, context.allocator)
		paint_offset := 34 + 10
		colr[paint_offset + 4] = u8(gid >> 16)
		colr[paint_offset + 5] = u8(gid >> 8)
		colr[paint_offset + 6] = u8(gid)
		bytes: [dynamic]u8
		be_u32(&bytes, 0x00010000)
		be_u16(&bytes, 1, 16, 0, 0)
		append(&bytes, 'C', 'O', 'L', 'R')
		be_u32(&bytes, 0, 28, u32(len(colr)))
		append(&bytes, ..colr[:])
		font, ok := test_font_make(t, bytes[:])
		if !ok {
			return
		}
		defer test_font_destroy(&font)
		colors := font_color_glyphs(&font.font)
		glyph, found := color_glyphs_get_with_version(colors, font_types.Glyph_Id(42), .V1)
		testing.expect(t, found)
		_, next_found := color_glyphs_get_with_version(colors, font_types.Glyph_Id(43), .V1)
		testing.expect(t, !next_found)
		sink := Sink {
			paint_sink = {vtable = &vtable},
			t = t,
		}
		defer delete(sink.glyphs)
		defer delete(sink.fills)
		for _ in 0 ..< 2 {
			testing.expect_value(t, color_glyph_paint(&glyph, &sink.paint_sink), Error.None)
			testing.expect_value(t, sink.clip_depth, 0)
		}
		id := font_types.Glyph_Id(gid)
		testing.expectf(t, slice.equal(sink.glyphs[:], []font_types.Glyph_Id{id, id}), "%d: %v", gid, sink.glyphs)
		testing.expectf(t, slice.equal(sink.fills[:], []Fill{{7, 1.0}, {7, 1.0}}), "%d: %v", gid, sink.fills)
	}
}

@(test)
port__model__glyph__color__tests__no_cliplist_paints :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, COLRV1_NO_CLIPLIST)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	glyph, found := color_glyphs_get_with_version(font_color_glyphs(&font.font), font_types.Glyph_Id(1), .V1)
	if !testing.expect(t, found) {
		return
	}
	testing.expect_value(t, testkit.maybe(color_glyph_clip_box(&glyph)), nil)
	sink := dummy_sink_make()
	testing.expect_value(t, color_glyph_paint(&glyph, &sink), Error.None)
}

@(test)
port__model__glyph__color__tests__colrv0_glyph_has_no_clip_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, COLRV0V1)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	glyph, found := color_glyphs_get_with_version(font_color_glyphs(&font.font), font_types.Glyph_Id(168), .V0)
	if !testing.expect(t, found) {
		return
	}
	testing.expect_value(t, testkit.maybe(color_glyph_clip_box(&glyph)), nil)
}

@(test)
port__model__glyph__color__tests__extents_are_the_clip_box_where_there_is_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	glyphs := font_color_glyphs(&font.font)
	checked := 0
	for ch in CLIPBOX {
		glyph, found := color_glyphs_get(glyphs, map_char(t, &font.font, ch))
		if !testing.expect(t, found) {
			continue
		}
		if clip_box, has_clip_box := color_glyph_clip_box(&glyph); has_clip_box {
			extents, err := color_glyph_extents(&glyph)
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, extents, glyph_extents_from_bounding_box(clip_box))
			checked += 1
		}
	}
	testing.expect(t, checked > 0)
}

@(test)
port__model__glyph__color__tests__extents_of_layered_outlines_are_their_union :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	gid := map_char(t, &font.font, COLORED_CIRCLES_V0[0])
	glyph, found := color_glyphs_get(font_color_glyphs(&font.font), gid)
	if !testing.expect(t, found) {
		return
	}
	testing.expect_value(t, color_glyph_version(&glyph), Color_Version.V0)
	// The same union, taken by hand from the layers' outlines.
	colr, colr_ok := read_colr(t, font.data)
	if !colr_ok {
		return
	}
	outlines := font_outline_glyphs(&font.font)
	pen := path_control_bounds_sink_make()
	layers, layers_ok := colr_v0_base_glyph(&colr, gid)
	testing.expect(t, layers_ok)
	for layer in layers.start ..< layers.end {
		layer_glyph, _, layer_ok := colr_v0_layer(&colr, layer)
		testing.expect(t, layer_ok)
		outline, outline_ok := outline_glyphs_get(&outlines, font_types.Glyph_Id(u16(layer_glyph)))
		testing.expect(t, outline_ok)
		options: Draw_Options
		_, err := outline_glyph_draw(&outline, &options, Draw_Memory_Scratch{}, &pen.path_sink)
		testing.expect_value(t, err, Error.None)
	}
	extents, err := color_glyph_extents(&glyph)
	testing.expect_value(t, err, Error.None)
	bounds, has_bounds := pen.bounds.?
	testing.expect(t, has_bounds)
	testing.expect_value(t, extents, glyph_extents_from_bounding_box(bounds))
}

@(test)
port__model__glyph__color__tests__extents_follow_a_translation :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	glyphs := font_color_glyphs(&font.font)
	// Each translate test glyph composites one fill over a copy of itself
	// moved by these offsets, so its box is the union of the two.
	offsets := [?][2]f32{{0, 0}, {0, 100}, {0, -100}, {100, 0}, {-100, 0}, {200, 200}, {-200, -200}}
	extents: [dynamic]Glyph_Extents(f32)
	defer delete(extents)
	for ch in PAINT_TRANSLATE {
		glyph, found := color_glyphs_get(glyphs, map_char(t, &font.font, ch))
		testing.expect(t, found)
		glyph_extents, err := color_glyph_extents(&glyph)
		testing.expect_value(t, err, Error.None)
		append(&extents, glyph_extents)
	}
	if !testing.expect_value(t, len(extents), len(offsets)) {
		return
	}
	base := extents[0]
	for actual, i in extents {
		dx, dy := offsets[i].x, offsets[i].y
		expected := Glyph_Extents(f32) {
			x_bearing = min(base.x_bearing, base.x_bearing + dx),
			y_bearing = max(base.y_bearing, base.y_bearing + dy),
			width     = base.width + abs(dx),
			height    = base.height + abs(dy),
		}
		testing.expect_value(t, actual, expected)
	}
}

@(test)
port__model__glyph__color__tests__version_0_glyphs_have_extents :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	glyphs := font_color_glyphs(&font.font)
	outlines := font_outline_glyphs(&font.font)
	gid := map_char(t, &font.font, COLORED_CIRCLES_V0[0])
	testing.expect(t, testkit.maybe(color_glyphs_extents(glyphs, gid, outlines)) != nil)
	// A glyph the table does not paint has no extents.
	testing.expect(t, testkit.maybe(color_glyphs_extents(glyphs, font_types.Glyph_Id(0), outlines)) == nil)
}

@(test)
port__model__glyph__color__tests__palettes :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, COLRV0V1)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	palettes := font_palettes(&font.font)
	testing.expect_value(t, palettes_len(palettes), 3)
	testing.expect(t, !palettes_is_empty(palettes))
	next: u32
	for expected in u32(0) ..< 3 {
		palette, has_palette := palettes_iter_next(palettes, &next)
		testing.expect(t, has_palette)
		testing.expect_value(t, palette_index(palette), expected)
	}
	_, has_more := palettes_iter_next(palettes, &next)
	testing.expect(t, !has_more)

	Case :: struct {
		first_color: Color,
		type:        Palette_Type,
	}
	cases := [?]Case {
		{{blue = 0, green = 0, red = 255, alpha = 255}, {}},
		{{blue = 74, green = 41, red = 42, alpha = 255}, {.Usable_With_Dark_Background}},
		{{blue = 24, green = 113, red = 252, alpha = 255}, {.Usable_With_Light_Background}},
	}
	for c, index in cases {
		palette, has_palette := palettes_get(palettes, u32(index))
		testing.expect(t, has_palette)
		if !testing.expect_value(t, len(palette_colors(palette)), 14) {
			continue
		}
		testing.expect_value(t, palette_colors(palette)[0], c.first_color)
		testing.expect_value(t, testkit.maybe(palette_palette_type(palette)), Maybe(Palette_Type)(c.type))
		testing.expect_value(t, palette_index(palette), u32(index))
	}

	_, has_fourth := palettes_get(palettes, 3)
	testing.expect(t, !has_fourth)
}

@(test)
port__model__glyph__color__tests__a_font_without_cpal_has_no_palettes :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, VAZIRMATN_VAR)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	palettes := font_palettes(&font.font)
	testing.expect(t, palettes_is_empty(palettes))
	_, found := palettes_get(palettes, 0)
	testing.expect(t, !found)
	_, has_label := palettes_color_label(palettes, 0)
	testing.expect(t, !has_label)
}

// The Ecuador and El Salvador flags in Noto Color Emoji have the most
// complex paint graphs, visiting about 6700 paints. Painting them checks
// that the traversal budget is large enough.
@(test)
port__model__glyph__color__tests__paint_flags_requiring_increased_node_budget :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, NOTO_COLOR_EMOJI_FLAGS)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	colr, colr_ok := read_colr(t, font.data)
	if !colr_ok {
		return
	}
	list, list_err, has_list := colr_base_glyph_list(&colr)
	testing.expect(t, has_list)
	testing.expect_value(t, list_err, nil)
	records := base_glyph_list_base_glyph_paint_records(&list)
	testing.expect(t, len(records) > 0)
	for record in records {
		gid := font_types.Glyph_Id(u16(base_glyph_paint_glyph_id(record)))
		glyph, found := color_glyphs_get_with_version(font_color_glyphs(&font.font), gid, .V1)
		if !testing.expectf(t, found, "no COLRv1 glyph for %d", gid) {
			continue
		}
		sink := dummy_sink_make()
		err := color_glyph_paint(&glyph, &sink)
		testing.expectf(t, err == .None, "failed to paint %d: %v", gid, err)
	}
}

// ---------------------------------------------------------------------------
// color/bounds.rs
// ---------------------------------------------------------------------------

@(private = "file")
boxed :: proc(x_min, y_min, x_max, y_max: f32) -> Bounds {
	return font_types.Bounding_Box(f32){x_min, y_min, x_max, y_max}
}

// Expects `a` to be the box with these corners.
@(private = "file")
expect_bounded :: proc(t: ^testing.T, a: Bounds, x_min, y_min, x_max, y_max: f32, loc := #caller_location) {
	b, bounded := a.(font_types.Bounding_Box(f32))
	expected := font_types.Bounding_Box(f32){x_min, y_min, x_max, y_max}
	testing.expectf(t, bounded && b == expected, "%v is not %v", a, expected, loc = loc)
}

@(test)
port__model__glyph__color__bounds__tests__union_and_intersection :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := boxed(0, 0, 10, 10)
	bounds_union(&a, boxed(5, -5, 20, 5))
	expect_bounded(t, a, 0, -5, 20, 10)
	bounds_intersect(&a, boxed(15, 0, 30, 30))
	expect_bounded(t, a, 15, 0, 20, 10)
	bounds_intersect(&a, boxed(100, 100, 200, 200))
	_, a_empty := a.(Bounds_Empty)
	testing.expect(t, a_empty)
	unbounded: Bounds = Bounds_Unbounded{}
	bounds_intersect(&unbounded, boxed(1, 2, 3, 4))
	_, bounded := unbounded.(font_types.Bounding_Box(f32))
	testing.expect(t, bounded)
	empty: Bounds = Bounds_Empty{}
	bounds_union(&empty, Bounds_Unbounded{})
	_, still_unbounded := empty.(Bounds_Unbounded)
	testing.expect(t, still_unbounded)
}

// A box with no width or height covers nothing, as in HarfBuzz.
@(test)
port__model__glyph__color__bounds__tests__a_box_without_area_is_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	line := font_types.Bounding_Box(f32) {
		x_min = 5,
		y_min = 0,
		x_max = 5,
		y_max = 10,
	}
	_, line_empty := bounds_of(line).(Bounds_Empty)
	testing.expect(t, line_empty)
	// Boxes that only touch share no area.
	a := boxed(0, 0, 5, 10)
	bounds_intersect(&a, boxed(5, 0, 10, 10))
	_, a_empty := a.(Bounds_Empty)
	testing.expect(t, a_empty)
	// A fill inside a clip without area adds nothing.
	font, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	sink := bounds_sink_make(font_outline_glyphs(&font.font))
	paint_sink_push_clip_box(&sink.paint_sink, line)
	paint_sink_fill(&sink.paint_sink, Brush_Solid{palette_index = 0, alpha = 1.0})
	paint_sink_pop_clip(&sink.paint_sink)
	testing.expect_value(t, bounds_sink_bounds(&sink), font_types.Bounding_Box(f32){})
}

@(test)
port__model__glyph__color__bounds__tests__a_transformed_box_is_the_box_around_its_corners :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Rotate a quarter turn: x becomes y.
	rotate := font_types.Matrix(f32) {
		xx = 0.0,
		yx = 1.0,
		xy = -1.0,
		yy = 0.0,
		dx = 0.0,
		dy = 0.0,
	}
	bounds := transform_bounds(&rotate, {x_min = 1.0, y_min = 2.0, x_max = 3.0, y_max = 4.0})
	testing.expect_value(t, bounds, font_types.Bounding_Box(f32){x_min = -4.0, y_min = 1.0, x_max = -2.0, y_max = 3.0})
}

// ---------------------------------------------------------------------------
// color/decycler.rs
// ---------------------------------------------------------------------------

// The depth that a `Decycler` allows.
@(private = "file")
MAX_DEPTH :: MAX_RECURSION_DEPTH

@(private = "file")
Tree_Node :: struct {
	child_ids: []int,
}

@(private = "file")
Tree :: struct {
	nodes: []Tree_Node,
}

@(private = "file")
tree_traverse :: proc(self: ^Tree, decycler: ^Decycler) -> Decycler_Error {
	return tree_traverse_impl(self, decycler, 0)
}

@(private = "file")
tree_traverse_impl :: proc(self: ^Tree, decycler: ^Decycler, node_id: int) -> Decycler_Error {
	cycle_guard := decycler_enter(decycler, node_id) or_return
	node := &self.nodes[node_id]
	for child_id in node.child_ids {
		tree_traverse_impl(self, cycle_guard.decycler, child_id) or_return
	}
	return .None
}

// Nodes 0 to `last`, each the only child of the one before. Temp memory.
@(private = "file")
chain :: proc(last: int) -> Tree {
	nodes := make([]Tree_Node, last + 1, context.temp_allocator)
	for ix in 0 ..< last {
		nodes[ix].child_ids = slice.clone([]int{ix + 1}, context.temp_allocator)
	}
	return Tree{nodes}
}

@(test)
port__model__glyph__color__decycler__tests__graph_with_cycles :: proc(t: ^testing.T) {
	testkit.begin(t)
	tree := Tree {
		nodes = {{child_ids = {1, 2}}, {child_ids = {2, 3}}, {child_ids = {}}, {child_ids = {0, 1}}},
	}
	decycler: Decycler
	testing.expect_value(t, tree_traverse(&tree, &decycler), Decycler_Error.Cycle_Detected)
}

@(test)
port__model__glyph__color__decycler__tests__exceeds_max_depth :: proc(t: ^testing.T) {
	testkit.begin(t)
	tree := chain(MAX_DEPTH)
	decycler: Decycler
	testing.expect_value(t, tree_traverse(&tree, &decycler), Decycler_Error.Depth_Limit_Exceeded)
}

@(test)
port__model__glyph__color__decycler__tests__well_formed_tree :: proc(t: ^testing.T) {
	testkit.begin(t)
	tree := chain(MAX_DEPTH - 1)
	decycler: Decycler
	testing.expect_value(t, tree_traverse(&tree, &decycler), Decycler_Error.None)
}

// The depth is back where it was after a success, a cycle found below, and a
// refused node.
@(test)
port__model__glyph__color__decycler__guards_leave_the_depth_as_it_was :: proc(t: ^testing.T) {
	testkit.begin(t)
	decycler: Decycler
	deep := chain(MAX_DEPTH - 1)
	testing.expect_value(t, tree_traverse(&deep, &decycler), Decycler_Error.None)
	testing.expect_value(t, decycler.depth, 0)
	too_deep := chain(MAX_DEPTH)
	testing.expect_value(t, tree_traverse(&too_deep, &decycler), Decycler_Error.Depth_Limit_Exceeded)
	testing.expect_value(t, decycler.depth, 0)
	loop := Tree {
		nodes = {{child_ids = {0}}},
	}
	testing.expect_value(t, tree_traverse(&loop, &decycler), Decycler_Error.Cycle_Detected)
	testing.expect_value(t, decycler.depth, 0)
}

// ---------------------------------------------------------------------------
// color/instance.rs
// ---------------------------------------------------------------------------

// OSS Fuzz caught add with overflow when computing delta indices.
// See <https://oss-fuzz.com/testcase-detail/5180237819478016>
// and <https://g-issues.oss-fuzz.com/issues/439498857>
@(test)
port__model__glyph__color__instance__tests__var_delta_index_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := read_testdata(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer delete(data)
	coords := [1]font_types.F2_Dot14{font_types.f2_dot14_from_f32(0.5)}
	tables, tables_ok := read_colr_tables(t, data)
	if !tables_ok {
		return
	}
	instance := Colr_Instance {
		tables = &tables,
		coords = coords[:],
	}
	// Just don't panic with overflow
	_ = colr_instance_var_deltas(&instance, 4, 0xFFFFFFFE)
}

// Without a `VarIndexMap`, a variation index is a delta-set index with
// the outer index in the high word and the inner index in the low word.
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/colr#colr-table-and-opentype-font-variations>
//
// Deltas from the scalars a varied font caches match deltas that compute
// every region.
@(test)
port__model__glyph__color__instance__tests__cached_scalars_give_the_same_deltas :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	for value in ([?]f32{-1.0, -0.3, 0.6, 1.0}) {
		varied := every_axis_at(&font.font, value)
		defer font_destroy(&varied)
		tables := font_colr_tables(&varied)
		if !testing.expect(t, tables != nil) {
			return
		}
		scalars := font_colr_scalars(&varied)
		testing.expect(t, len(scalars) > 0)
		cached := Colr_Instance {
			tables  = tables,
			coords  = font_normalized_coords(&varied),
			scalars = scalars,
		}
		computed := Colr_Instance {
			tables = tables,
			coords = font_normalized_coords(&varied),
		}
		for base in 0 ..< u32(512) {
			testing.expectf(
				t,
				colr_instance_var_deltas(&cached, 4, base) == colr_instance_var_deltas(&computed, 4, base),
				"%v %d",
				value,
				base,
			)
		}
	}
	testing.expect_value(t, len(font_colr_scalars(&font.font)), 0)
}

@(test)
port__model__glyph__color__instance__tests__var_deltas_implicit_mapping_uses_outer_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [dynamic]u8
	defer delete(buf)
	// COLR v1 header with only an item variation store
	be_u16(&buf, 1) // version
	be_u16(&buf, 0) // numBaseGlyphRecords
	be_u32(&buf, 0) // baseGlyphRecordsOffset
	be_u32(&buf, 0) // layerRecordsOffset
	be_u16(&buf, 0) // numLayerRecords
	be_u32(&buf, 0) // baseGlyphListOffset
	be_u32(&buf, 0) // layerListOffset
	be_u32(&buf, 0) // clipListOffset
	be_u32(&buf, 0) // varIndexMapOffset (NULL)
	be_u32(&buf, 34) // itemVariationStoreOffset
	// ItemVariationStore
	be_u16(&buf, 1) // format
	be_u32(&buf, 16) // variationRegionListOffset
	be_u16(&buf, 2) // itemVariationDataCount
	be_u32(&buf, 26, 36) // itemVariationDataOffsets
	// VariationRegionList: one axis, one region
	be_u16(&buf, 1, 1)
	be_u16(&buf, u16(font_types.F2_DOT14_ZERO), u16(font_types.F2_DOT14_ONE), u16(font_types.F2_DOT14_ONE))
	// ItemVariationData 0: a single item with a delta of 100
	be_u16(&buf, 1, 1, 1, 0)
	be_u16(&buf, 100)
	// ItemVariationData 1: a single item with a delta of 200
	be_u16(&buf, 1, 1, 1, 0)
	be_u16(&buf, 200)
	colr, err := font_read_read(Colr, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	tables := colr_tables_make(colr)
	coords := [1]font_types.F2_Dot14{font_types.F2_DOT14_ONE}
	instance := Colr_Instance {
		tables = &tables,
		coords = coords[:],
	}
	_, has_index_map := tables.index_map.?
	testing.expect(t, !has_index_map)
	testing.expect_value(
		t,
		colr_instance_var_deltas(&instance, 1, 0x0000_0000),
		[1]font_types.F48_Dot16{font_types.f48_dot16_from_i32(100)},
	)
	testing.expect_value(
		t,
		colr_instance_var_deltas(&instance, 1, 0x0001_0000),
		[1]font_types.F48_Dot16{font_types.f48_dot16_from_i32(200)},
	)
}

// ---------------------------------------------------------------------------
// color/traversal.rs
// ---------------------------------------------------------------------------

@(test)
port__model__glyph__color__traversal__tests__clipbox_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	model, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&model)
	font, font_err := font_ref_make(model.data)
	testing.expect_value(t, font_err, nil)
	test_glyph_id := map_char(t, &model.font, CLIPBOX[0])
	head, head_err := table_provider_head(&font)
	testing.expect_value(t, head_err, nil)
	upem := head_units_per_em(&head)

	base_bounding_box := font_types.Bounding_Box(f32) {
		x_min = 0.0,
		x_max = f32(upem) / 2.0,
		y_min = f32(upem) / 2.0,
		y_max = f32(upem),
	}
	// Fractional value needed to match variation scaling of clipbox.
	CLIPBOX_SHIFT :: f32(200.0122)

	Axis_Test :: struct {
		axis:     string,
		shift:    f32,
		expected: font_types.Bounding_Box(f32),
	}
	test_data_expectations := [?]Axis_Test {
		{"", 0.0, base_bounding_box},
		{"CLXI", CLIPBOX_SHIFT, base_bounding_box},
		{"CLXA", -CLIPBOX_SHIFT, base_bounding_box},
		{"CLYI", CLIPBOX_SHIFT, base_bounding_box},
		{"CLYA", -CLIPBOX_SHIFT, base_bounding_box},
	}
	test_data_expectations[1].expected.x_min += CLIPBOX_SHIFT
	test_data_expectations[2].expected.x_max += -CLIPBOX_SHIFT
	test_data_expectations[3].expected.y_min += CLIPBOX_SHIFT
	test_data_expectations[4].expected.y_max += -CLIPBOX_SHIFT

	tables, tables_ok := read_colr_tables(t, model.data)
	if !tables_ok {
		return
	}
	for axis_test in test_data_expectations {
		variations := [1]Variation{variation_from_string(axis_test.axis, axis_test.shift)}
		instance := instance_builder_build(
			instance_builder_variations(font_instance_builder(&model.font), variations[:]),
		)
		defer font_destroy(&instance)
		color_instance := Colr_Instance {
			tables = &tables,
			coords = font_normalized_coords(&instance),
		}
		clip_box, has_clip_box := get_clipbox_font_units(&color_instance, test_glyph_id)
		testing.expect(t, has_clip_box)
		testing.expectf(
			t,
			clip_box == axis_test.expected,
			"Clip boxes do not match. Actual: %v, expected: %v",
			clip_box,
			axis_test.expected,
		)
	}
}

// Counts what it is asked to do. Destroy with `stack_tracking_sink_destroy`.
@(private = "file")
Stack_Tracking_Sink :: struct {
	paint_sink:       Paint_Sink,
	transform_pushes: int,
	transform_pops:   int,
	clip_pushes:      int,
	clip_pops:        int,
	layer_pushes:     int,
	layer_pops:       int,
	clip_glyphs:      [dynamic]font_types.Glyph_Id,
	filled_glyphs:    [dynamic]font_types.Glyph_Id,
	fills:            int,
}

@(private = "file")
stack_tracking_sink_make :: proc() -> Stack_Tracking_Sink {
	return Stack_Tracking_Sink{paint_sink = {vtable = &stack_tracking_sink_vtable}}
}

@(private = "file")
stack_tracking_sink_destroy :: proc(self: ^Stack_Tracking_Sink) {
	delete(self.clip_glyphs)
	delete(self.filled_glyphs)
	self^ = {}
}

@(private = "file")
as_stack_tracking_sink :: proc(sink: ^Paint_Sink) -> ^Stack_Tracking_Sink {
	return container_of(sink, Stack_Tracking_Sink, "paint_sink")
}

@(private = "file", rodata)
stack_tracking_sink_vtable := Paint_Sink_VTable {
	push_transform = proc(sink: ^Paint_Sink, _: font_types.Matrix(f32)) {
		as_stack_tracking_sink(sink).transform_pushes += 1
	},
	pop_transform = proc(sink: ^Paint_Sink) {
		as_stack_tracking_sink(sink).transform_pops += 1
	},
	push_clip_glyph = proc(sink: ^Paint_Sink, glyph: font_types.Glyph_Id) {
		as_stack_tracking_sink(sink).clip_pushes += 1
		append(&as_stack_tracking_sink(sink).clip_glyphs, glyph)
	},
	push_clip_box = proc(sink: ^Paint_Sink, _: font_types.Bounding_Box(f32)) {
		as_stack_tracking_sink(sink).clip_pushes += 1
	},
	pop_clip = proc(sink: ^Paint_Sink) {
		as_stack_tracking_sink(sink).clip_pops += 1
	},
	fill = proc(sink: ^Paint_Sink, _: Brush) {
		as_stack_tracking_sink(sink).fills += 1
	},
	fill_glyph = proc(sink: ^Paint_Sink, glyph: font_types.Glyph_Id, _: Maybe(font_types.Matrix(f32)), _: Brush) {
		append(&as_stack_tracking_sink(sink).filled_glyphs, glyph)
		as_stack_tracking_sink(sink).fills += 1
	},
	push_layer = proc(sink: ^Paint_Sink, _: Composite_Mode) {
		as_stack_tracking_sink(sink).layer_pushes += 1
	},
	pop_layer = proc(sink: ^Paint_Sink) {
		as_stack_tracking_sink(sink).layer_pops += 1
	},
}

@(test)
port__model__glyph__color__traversal__tests__transform_error_unwinds_transform_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	model, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&model)
	tables, tables_ok := read_colr_tables(t, model.data)
	if !tables_ok {
		return
	}
	instance := Colr_Instance {
		tables = &tables,
	}
	glyph := map_char(t, &model.font, CLIPBOX[0])
	inner_paint, _, paint_ok := colr_v1_base_glyph(&instance.tables.colr, glyph)
	testing.expect(t, paint_ok)
	sink := stack_tracking_sink_make()
	defer stack_tracking_sink_destroy(&sink)
	state := traversal_state_make(instance, &sink.paint_sink)
	decycler: Paint_Decycler
	// Exhaust the node budget so the traversal fails inside the transform.
	state.nodes_left = 1
	paint: Resolved_Paint = Resolved_Paint_Translate {
		dx    = 0.0,
		dy    = 0.0,
		paint = inner_paint,
	}
	result := traverse_with_callbacks(&paint, &state, &decycler, 0)
	testing.expect_value(t, result, Error.Limit_Exceeded)
	testing.expect_value(t, sink.transform_pushes, sink.transform_pops)
	testing.expect(t, sink.transform_pushes != 0)
}

@(test)
port__model__glyph__color__traversal__tests__composite_error_unwinds_layer_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	model, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&model)
	tables, tables_ok := read_colr_tables(t, model.data)
	if !tables_ok {
		return
	}
	instance := Colr_Instance {
		tables = &tables,
	}
	glyph := map_char(t, &model.font, CLIPBOX[0])
	inner_paint, _, paint_ok := colr_v1_base_glyph(&instance.tables.colr, glyph)
	testing.expect(t, paint_ok)
	sink := stack_tracking_sink_make()
	defer stack_tracking_sink_destroy(&sink)
	state := traversal_state_make(instance, &sink.paint_sink)
	decycler: Paint_Decycler
	state.nodes_left = 0
	paint: Resolved_Paint = Resolved_Paint_Composite {
		source_paint   = inner_paint,
		mode           = .Src_Over,
		backdrop_paint = inner_paint,
	}
	result := traverse_with_callbacks(&paint, &state, &decycler, 0)
	testing.expect_value(t, result, Error.Limit_Exceeded)
	testing.expect_value(t, sink.layer_pushes, sink.layer_pops)
	testing.expect(t, sink.layer_pushes != 0)
}

@(test)
port__model__glyph__color__traversal__tests__clipbox_error_unwinds_clip_stack :: proc(t: ^testing.T) {
	testkit.begin(t)
	model, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&model)
	tables, tables_ok := read_colr_tables(t, model.data)
	if !tables_ok {
		return
	}
	instance := Colr_Instance {
		tables = &tables,
	}
	glyph := map_char(t, &model.font, CLIPBOX[0])
	sink := stack_tracking_sink_make()
	defer stack_tracking_sink_destroy(&sink)
	state := traversal_state_make(instance, &sink.paint_sink)
	decycler: Paint_Decycler
	state.nodes_left = 0
	paint: Resolved_Paint = Resolved_Paint_Colr_Glyph {
		glyph = font_types.Glyph_Id16(u16(glyph)),
	}
	result := traverse_with_callbacks(&paint, &state, &decycler, 0)
	testing.expect_value(t, result, Error.Limit_Exceeded)
	testing.expect_value(t, sink.clip_pushes, sink.clip_pops)
	testing.expect(t, sink.clip_pushes != 0)
}

@(test)
port__model__glyph__color__traversal__tests__no_panic_on_empty_colorline :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, err := font_ref_make(empty_colorline[:])
	if !testing.expect_value(t, err, nil) {
		return
	}
	_, cmap_err := table_provider_cmap(&font)
	testing.expect_value(t, cmap_err, nil)
	_, colr_err := table_provider_colr(&font)
	testing.expect_value(t, colr_err, nil)

	model, ok := test_font_make(t, slice.clone(empty_colorline[:]))
	if !ok {
		return
	}
	defer test_font_destroy(&model)
	color_glyph, found := color_glyphs_get_with_version(font_color_glyphs(&model.font), font_types.Glyph_Id(8447), .V1)
	if !testing.expect(t, found) {
		return
	}
	sink := dummy_sink_make()
	_ = color_glyph_paint(&color_glyph, &sink)
}

// Minimized test case from <https://issues.oss-fuzz.com/issues/375768991>.
@(private = "file", rodata)
empty_colorline := [?]u8 {
	0,
	1,
	0,
	0,
	0,
	3,
	32,
	32,
	32,
	32,
	32,
	32,
	0,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	255,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	67,
	79,
	76,
	82,
	32,
	32,
	32,
	32,
	0,
	0,
	0,
	229,
	0,
	0,
	0,
	178,
	99,
	109,
	97,
	112,
	32,
	32,
	32,
	32,
	0,
	0,
	0,
	10,
	0,
	0,
	1,
	32,
	32,
	32,
	32,
	255,
	32,
	32,
	32,
	0,
	4,
	32,
	255,
	32,
	32,
	0,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	255,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	255,
	32,
	0,
	0,
	32,
	32,
	0,
	0,
	0,
	57,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	255,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	0,
	0,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	255,
	255,
	255,
	255,
	255,
	255,
	255,
	255,
	255,
	255,
	255,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	0,
	0,
	0,
	4,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	0,
	0,
	0,
	1,
	32,
	32,
	32,
	32,
	32,
	32,
	255,
	0,
	0,
	0,
	40,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	255,
	255,
	32,
	32,
	32,
	4,
	0,
	0,
	32,
	32,
	32,
	32,
	32,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	0,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	0,
	0,
	32,
	32,
	32,
	255,
	255,
	255,
	255,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	255,
	255,
	255,
	255,
	255,
	255,
	255,
	255,
	255,
	255,
	255,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	255,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
	32,
}

@(test)
port__model__glyph__color__traversal__tests__visited_nodes_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := read_testdata(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer delete(data)
	tables, tables_ok := read_colr_tables(t, data)
	if !tables_ok {
		return
	}
	// The number of nodes glyph 120 visits, of at most `limit`.
	traverse_with_limit :: proc(t: ^testing.T, tables: ^Colr_Tables, limit: u32) -> (count: u32, err: Error) {
		gid := font_types.Glyph_Id(120)
		sink := dummy_sink_make()
		instance := Colr_Instance {
			tables = tables,
		}
		state := traversal_state_make(instance, &sink)
		decycler: Paint_Decycler
		state.nodes_left = limit
		base_paint, _, found := colr_v1_base_glyph(&state.instance.tables.colr, gid)
		testing.expect(t, found)
		paint, paint_err := traversal_state_resolve_paint(&state, &base_paint)
		testing.expect_value(t, paint_err, Error.None)
		traverse_with_callbacks(&paint, &state, &decycler, 0) or_return
		return limit - state.nodes_left, .None
	}
	// Compute the actual number of nodes used by the glyph
	node_count, err := traverse_with_limit(t, &tables, MAX_NODES)
	testing.expect_value(t, err, Error.None)
	// Now run with a reduced limit and verify that we get an error
	_, err = traverse_with_limit(t, &tables, node_count - 1)
	testing.expect_value(t, err, Error.Limit_Exceeded)
}

@(test)
port__model__glyph__color__traversal__tests__a_minimal_colr_reads_without_variation_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A version 0 table with no records.
	bytes := [14]u8{}
	colr, err := font_read_read(Colr, Font_Data{bytes[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	tables := colr_tables_make(colr)
	_, has_index_map := tables.index_map.?
	testing.expect(t, !has_index_map)
	_, has_var_store := tables.var_store.?
	testing.expect(t, !has_var_store)
}

// ---------------------------------------------------------------------------
// Goldens: the text of testdata/model-color-01/, which the oracle wrote, built
// through this package.
// ---------------------------------------------------------------------------

// The normalized values every axis is set to, one location each.
@(private = "file")
GOLDEN_COORDS :: [4]f32{-1.0, -0.3, 0.6, 1.0}

// How many mutants `mutants.txt` holds.
@(private = "file")
GOLDEN_MUTANTS :: u64(96)

// A sink's operations are written in full up to this many, else only
// counted and hashed.
@(private = "file")
GOLDEN_MAX_OPS :: 200

// One past the last color glyph of `synth-paints.ttf`.
@(private = "file")
GOLDEN_SYNTH_GLYPHS :: u32(400)

// `font` with every axis at the normalized coordinate `value`. Destroy the
// result with `font_destroy`.
@(private = "file")
every_axis_at :: proc(font: ^Font, value: f32) -> Font {
	coords := make([]Normalized_Coord, int(axes_len(font_axes(font))), context.temp_allocator)
	slice.fill(coords, font_types.f2_dot14_from_f32(value))
	return instance_builder_build(instance_builder_normalized_coords(font_instance_builder(font), coords))
}

@(private = "file")
fnv1a64 :: proc(text: string) -> u64 {
	h := u64(0xcbf29ce484222325)
	for i in 0 ..< len(text) {
		h ~= u64(text[i])
		h *= 0x100000001b3
	}
	return h
}

// An `f32`'s bits after a space, or ` nan` for every NaN.
@(private = "file")
write_floats :: proc(b: ^strings.Builder, values: ..f32) {
	for value in values {
		strings.write_byte(b, ' ')
		if value != value {
			strings.write_string(b, "nan")
		} else {
			golden_f32(b, value)
		}
	}
}

@(private = "file")
write_matrix :: proc(b: ^strings.Builder, m: font_types.Matrix(f32)) {
	write_floats(b, m.xx, m.yx, m.xy, m.yy, m.dx, m.dy)
}

@(private = "file")
write_corners :: proc(b: ^strings.Builder, box: font_types.Bounding_Box(f32)) {
	write_floats(b, box.x_min, box.y_min, box.x_max, box.y_max)
}

@(private = "file")
write_stops :: proc(b: ^strings.Builder, stops: []Color_Stop, extend: Extend) {
	fmt.sbprintf(b, " extend %d stops %d", u8(extend), len(stops))
	for stop in stops {
		strings.write_string(b, " (")
		if stop.offset != stop.offset {
			strings.write_string(b, "nan")
		} else {
			golden_f32(b, stop.offset)
		}
		fmt.sbprintf(b, " %d", stop.palette_index)
		write_floats(b, stop.alpha)
		strings.write_byte(b, ')')
	}
}

@(private = "file")
write_brush :: proc(b: ^strings.Builder, brush: Brush) {
	switch v in brush {
	case Brush_Solid:
		fmt.sbprintf(b, "solid %d", v.palette_index)
		write_floats(b, v.alpha)
	case Brush_Linear_Gradient:
		strings.write_string(b, "linear")
		write_floats(b, v.p0.x, v.p0.y, v.p1.x, v.p1.y)
		write_stops(b, v.color_stops, v.extend)
	case Brush_Radial_Gradient:
		strings.write_string(b, "radial")
		write_floats(b, v.c0.x, v.c0.y, v.r0, v.c1.x, v.c1.y, v.r1)
		write_stops(b, v.color_stops, v.extend)
	case Brush_Sweep_Gradient:
		strings.write_string(b, "sweep")
		write_floats(b, v.c0.x, v.c0.y, v.start_angle, v.end_angle)
		write_stops(b, v.color_stops, v.extend)
	}
}

// A sink that writes what it is asked to do, one line each. Which vtable it
// has decides what it overrides. Destroy with `strings.builder_destroy` on
// `text`.
@(private = "file")
Golden_Sink :: struct {
	paint_sink: Paint_Sink,
	text:       strings.Builder,
	count:      int,
}

// The sink's text, with the indentation of a new operation written.
@(private = "file")
golden_op :: proc(sink: ^Paint_Sink) -> ^strings.Builder {
	self := container_of(sink, Golden_Sink, "paint_sink")
	self.count += 1
	strings.write_string(&self.text, "   ")
	return &self.text
}

@(private = "file")
golden_push_transform :: proc(sink: ^Paint_Sink, transform: font_types.Matrix(f32)) {
	b := golden_op(sink)
	strings.write_string(b, "push_transform")
	write_matrix(b, transform)
	strings.write_byte(b, '\n')
}

@(private = "file")
golden_pop_transform :: proc(sink: ^Paint_Sink) {
	strings.write_string(golden_op(sink), "pop_transform\n")
}

@(private = "file")
golden_push_clip_glyph :: proc(sink: ^Paint_Sink, glyph: font_types.Glyph_Id) {
	fmt.sbprintf(golden_op(sink), "push_clip_glyph %d\n", u32(glyph))
}

@(private = "file")
golden_push_clip_box :: proc(sink: ^Paint_Sink, clip_box: font_types.Bounding_Box(f32)) {
	b := golden_op(sink)
	strings.write_string(b, "push_clip_box")
	write_corners(b, clip_box)
	strings.write_byte(b, '\n')
}

@(private = "file")
golden_pop_clip :: proc(sink: ^Paint_Sink) {
	strings.write_string(golden_op(sink), "pop_clip\n")
}

@(private = "file")
golden_fill :: proc(sink: ^Paint_Sink, brush: Brush) {
	b := golden_op(sink)
	strings.write_string(b, "fill ")
	write_brush(b, brush)
	strings.write_byte(b, '\n')
}

@(private = "file")
golden_push_layer :: proc(sink: ^Paint_Sink, composite_mode: Composite_Mode) {
	fmt.sbprintf(golden_op(sink), "push_layer %d\n", u8(composite_mode))
}

// Overrides `fill_glyph` and `pop_layer`.
@(private = "file", rodata)
overriding_vtable := Paint_Sink_VTable {
	push_transform = golden_push_transform,
	pop_transform = golden_pop_transform,
	push_clip_glyph = golden_push_clip_glyph,
	push_clip_box = golden_push_clip_box,
	pop_clip = golden_pop_clip,
	fill = golden_fill,
	push_layer = golden_push_layer,
	fill_glyph = proc(
		sink: ^Paint_Sink,
		glyph: font_types.Glyph_Id,
		brush_transform: Maybe(font_types.Matrix(f32)),
		brush: Brush,
	) {
		b := golden_op(sink)
		fmt.sbprintf(b, "fill_glyph %d", u32(glyph))
		if transform, ok := brush_transform.?; ok {
			write_matrix(b, transform)
		} else {
			strings.write_string(b, " -")
		}
		strings.write_byte(b, ' ')
		write_brush(b, brush)
		strings.write_byte(b, '\n')
	},
	pop_layer = proc(sink: ^Paint_Sink) {
		strings.write_string(golden_op(sink), "pop_layer\n")
	},
}

// Keeps the default `fill_glyph`, and overrides `pop_layer_with_mode`.
@(private = "file", rodata)
defaults_vtable := Paint_Sink_VTable {
	push_transform = golden_push_transform,
	pop_transform = golden_pop_transform,
	push_clip_glyph = golden_push_clip_glyph,
	push_clip_box = golden_push_clip_box,
	pop_clip = golden_pop_clip,
	fill = golden_fill,
	push_layer = golden_push_layer,
	pop_layer_with_mode = proc(sink: ^Paint_Sink, composite_mode: Composite_Mode) {
		fmt.sbprintf(golden_op(sink), "pop_layer_with_mode %d\n", u8(composite_mode))
	},
}

// Keeps every default but `paint_cached`, whose answer depends
// on the glyph.
@(private = "file", rodata)
caching_vtable := Paint_Sink_VTable {
	push_transform = golden_push_transform,
	pop_transform = golden_pop_transform,
	push_clip_glyph = golden_push_clip_glyph,
	push_clip_box = golden_push_clip_box,
	pop_clip = golden_pop_clip,
	fill = golden_fill,
	push_layer = golden_push_layer,
	paint_cached = proc(sink: ^Paint_Sink, glyph: font_types.Glyph_Id) -> (painted: Paint_Cached, err: Error) {
		gid := u32(glyph)
		fmt.sbprintf(golden_op(sink), "paint_cached_color_glyph %d\n", gid)
		switch gid % 4 {
		case 0:
			return .Ok, .None
		case 1:
			return .Ok, .Invalid_Operation
		}
		return .Unimplemented, .None
	},
}

@(private = "file")
version_text :: proc(version: Color_Version) -> string {
	return "v0" if version == .V0 else "v1"
}

// Every glyph below `count` that has a color glyph, at `font`'s location.
@(private = "file")
dump_font :: proc(d: ^Golden_Dump, font: ^Font, count: u32, brief: bool) {
	glyphs := font_color_glyphs(font)
	empty := color_glyphs_is_empty(glyphs)
	if version, has_version := color_glyphs_version(glyphs); has_version {
		golden_line(d, "version %d empty %t", u8(version), empty)
	} else {
		golden_line(d, "version none empty %t", empty)
	}
	found := 0
	for id in 0 ..< count {
		gid := font_types.Glyph_Id(id)
		default := color_glyphs_get(glyphs, gid) or_continue
		found += 1
		golden_line(d, "glyph %d %s", u32(default.glyph), version_text(color_glyph_version(&default)))
		for version in Color_Version {
			glyph := color_glyphs_get_with_version(glyphs, gid, version) or_continue
			golden_line(d, " %s", version_text(version))
			dump_glyph(d, &glyph, brief)
		}
	}
	golden_line(d, "found %d", found)
}

@(private = "file")
dump_glyph :: proc(d: ^Golden_Dump, glyph: ^Color_Glyph, brief: bool) {
	strings.write_string(&d.text, "  clip_box")
	if clip_box, has_clip_box := color_glyph_clip_box(glyph); has_clip_box {
		write_corners(&d.text, clip_box)
	} else {
		strings.write_string(&d.text, " none")
	}
	strings.write_string(&d.text, "\n  extents")
	if extents, err := color_glyph_extents(glyph); err == .None {
		write_floats(&d.text, extents.x_bearing, extents.y_bearing, extents.width, extents.height)
	} else {
		strings.write_string(&d.text, " error: ")
		error_format(&d.text, err)
	}
	strings.write_byte(&d.text, '\n')
	dump_paint(d, "paint", glyph, &overriding_vtable, brief)
	dump_paint(d, "defaults", glyph, &defaults_vtable, true)
	dump_paint(d, "caching", glyph, &caching_vtable, true)
	// A paint leaves its stacks and stops there.
	free_all(context.temp_allocator)
}

@(private = "file")
dump_paint :: proc(d: ^Golden_Dump, name: string, glyph: ^Color_Glyph, vtable: ^Paint_Sink_VTable, brief: bool) {
	sink := Golden_Sink {
		paint_sink = {vtable = vtable},
		text = strings.builder_make(),
	}
	defer strings.builder_destroy(&sink.text)
	err := color_glyph_paint(glyph, &sink.paint_sink)
	ops := strings.to_string(sink.text)
	fmt.sbprintf(&d.text, "  %s %d %016x ", name, sink.count, fnv1a64(ops))
	if err == .None {
		strings.write_string(&d.text, "ok")
	} else {
		strings.write_string(&d.text, "error: ")
		error_format(&d.text, err)
	}
	strings.write_byte(&d.text, '\n')
	if !brief && sink.count <= GOLDEN_MAX_OPS {
		strings.write_string(&d.text, ops)
	}
}

// The whole font at `rel` at its default location, against the golden
// `testdata/model-color-01/<name>.color.txt`.
@(private = "file")
expect_font_golden :: proc(t: ^testing.T, rel, name: string, brief: bool) {
	font, ok := test_font_read(t, rel)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	dump_font(&d, &font.font, font_num_glyphs(&font.font) + 2, brief)
	golden := strings.concatenate({"model-color-01/", name, ".color.txt"}, context.temp_allocator)
	golden_expect(t, golden, strings.to_string(d.text))
}

@(test)
port__model__glyph__color__static_font_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_font_golden(t, COLRV0V1, "test_glyphs-glyf_colr_1.ttf", false)
}

@(test)
port__model__glyph__color__variable_font_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_font_golden(t, COLRV0V1_VARIABLE, "test_glyphs-glyf_colr_1_variable.ttf", false)
}

@(test)
port__model__glyph__color__font_without_clip_boxes_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_font_golden(t, COLRV1_NO_CLIPLIST, "test_glyphs-glyf_colr_1_no_cliplist.subset.ttf", false)
}

@(test)
port__model__glyph__color__emoji_flags_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_font_golden(t, NOTO_COLOR_EMOJI_FLAGS, "noto_color_emoji_flags.ttf", true)
}

// The glyphs of a set traversal_tests.rs paints. Temp memory.
@(private = "file")
traversal_set :: proc(name: string) -> []rune {
	runes :: proc(set: [$N]rune) -> []rune {
		set := set
		return slice.clone(set[:], context.temp_allocator)
	}
	switch name {
	case "GRADIENT_STOPS_REPEAT":
		return runes(GRADIENT_STOPS_REPEAT)
	case "SWEEP_VARSWEEP":
		return runes(SWEEP_VARSWEEP)
	case "PAINT_SCALE":
		return runes(PAINT_SCALE)
	case "EXTEND_MODE":
		return runes(EXTEND_MODE)
	case "PAINT_ROTATE":
		return runes(PAINT_ROTATE)
	case "PAINT_SKEW":
		return runes(PAINT_SKEW)
	case "PAINT_TRANSFORM":
		return runes(PAINT_TRANSFORM)
	case "PAINT_TRANSLATE":
		return runes(PAINT_TRANSLATE)
	case "COMPOSITE_MODE":
		return runes(COMPOSITE_MODE)
	case "FOREGROUND_COLOR":
		return runes(FOREGROUND_COLOR)
	case "CLIPBOX":
		return runes(CLIPBOX)
	case "GRADIENT_P2_SKEWED":
		return runes(GRADIENT_P2_SKEWED)
	case "VARIABLE_ALPHA":
		return runes(VARIABLE_ALPHA)
	case "NO_CYCLE_MULTI_COLRGLYPH":
		return runes(NO_CYCLE_MULTI_COLRGLYPH)
	case "SWEEP_COINCIDENT":
		return runes(SWEEP_COINCIDENT)
	case "PAINT_GLYPH_NESTED":
		return runes(PAINT_GLYPH_NESTED)
	case "COLORED_CIRCLES_V0":
		return runes(COLORED_CIRCLES_V0)
	}
	return nil
}

@(private = "file")
Traversal_Setting :: struct {
	axis:  string,
	value: f32,
}

@(private = "file")
Traversal_Case :: struct {
	set:      string,
	settings: []Traversal_Setting,
}

// The glyphs and locations traversal_tests.rs paints, in its order.
@(private = "file", rodata)
traversal_cases := [?]Traversal_Case {
	{"CLIPBOX", {}},
	{"CLIPBOX", {{"CLIO", 200.0}}},
	{"COMPOSITE_MODE", {}},
	{"EXTEND_MODE", {}},
	{"EXTEND_MODE", {{"COL1", -0.25}, {"COL3", 0.25}}},
	{"EXTEND_MODE", {{"COL1", 0.5}, {"COL3", -0.5}}},
	{"EXTEND_MODE", {{"COL3", 0.5}}},
	{"EXTEND_MODE", {{"COL3", 1.0}}},
	{"EXTEND_MODE", {{"COL1", -1.5}}},
	{"EXTEND_MODE", {{"GRR0", -200.0}, {"GRR1", -300.0}}},
	{"EXTEND_MODE", {{"GRX0", -1000.0}, {"GRX1", -1000.0}, {"GRR0", -1000.0}, {"GRR1", -900.0}}},
	{"EXTEND_MODE", {{"GRX0", 1000.0}, {"GRX1", -1000.0}, {"GRR0", -1000.0}, {"GRR1", 200.0}}},
	{"EXTEND_MODE", {{"GRR0", -50.0}, {"COL3", -2.0}, {"COL2", -2.0}, {"COL1", -0.9}}},
	{"EXTEND_MODE", {{"GRR0", -50.0}, {"COL3", -2.0}, {"COL2", -2.0}, {"COL1", -1.1}}},
	{"EXTEND_MODE", {{"COL3", 1.0}, {"COL2", 1.5}, {"COL1", 2.0}}},
	{"EXTEND_MODE", {{"COL2", -0.3}}},
	{"EXTEND_MODE", {{"GRR0", 430.0}, {"GRR1", 40.0}}},
	{"FOREGROUND_COLOR", {}},
	{"GRADIENT_P2_SKEWED", {}},
	{"GRADIENT_STOPS_REPEAT", {}},
	{"PAINT_ROTATE", {}},
	{"PAINT_ROTATE", {{"ROTA", 40.0}}},
	{"PAINT_ROTATE", {{"ROTX", -250.0}, {"ROTY", -250.0}}},
	{"PAINT_SCALE", {}},
	{"PAINT_SCALE", {{"SCOX", 200.0}, {"SCOY", 200.0}}},
	{"PAINT_SCALE", {{"SCSX", 0.25}, {"SCOY", 0.25}}},
	{"PAINT_SCALE", {{"SCSX", -1.0}, {"SCOY", -1.0}}},
	{"PAINT_SKEW", {}},
	{"PAINT_SKEW", {{"SKXA", 20.0}}},
	{"PAINT_SKEW", {{"SKYA", 20.0}}},
	{"PAINT_SKEW", {{"SKCX", 200.0}, {"SKCY", 200.0}}},
	{"PAINT_TRANSFORM", {}},
	{"PAINT_TRANSLATE", {}},
	{"PAINT_TRANSLATE", {{"TLDX", 100.0}, {"TLDY", 100.0}}},
	{"SWEEP_VARSWEEP", {}},
	{"SWEEP_VARSWEEP", {{"SWPS", 0.0}}},
	{"SWEEP_VARSWEEP", {{"SWPS", 90.0}}},
	{"SWEEP_VARSWEEP", {{"SWPE", -90.0}}},
	{"SWEEP_VARSWEEP", {{"SWPE", -45.0}}},
	{"SWEEP_VARSWEEP", {{"SWPS", -45.0}, {"SWPE", 45.0}}},
	{"SWEEP_VARSWEEP", {{"SWC1", -0.25}, {"SWC2", 0.083333333}, {"SWC3", 0.083333333}, {"SWC4", 0.25}}},
	{
		"SWEEP_VARSWEEP",
		{{"SWPS", 45.0}, {"SWPE", -45.0}, {"SWC1", -0.25}, {"SWC2", -0.416687}, {"SWC3", -0.583313}, {"SWC4", -0.75}},
	},
	{"VARIABLE_ALPHA", {}},
	{"VARIABLE_ALPHA", {{"APH1", -0.7}}},
	{"VARIABLE_ALPHA", {{"APH2", -0.7}, {"APH3", -0.2}}},
	{"NO_CYCLE_MULTI_COLRGLYPH", {}},
	{"SWEEP_COINCIDENT", {}},
	{"PAINT_GLYPH_NESTED", {}},
	{"COLORED_CIRCLES_V0", {}},
}

@(test)
port__model__glyph__color__variable_font_locations_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	for traversal in traversal_cases {
		version: Color_Version = .V0 if traversal.set == "COLORED_CIRCLES_V0" else .V1
		variations := make([]Variation, len(traversal.settings))
		defer delete(variations)
		strings.write_string(&d.text, "set ")
		strings.write_string(&d.text, traversal.set)
		for setting, i in traversal.settings {
			variations[i] = variation_from_string(setting.axis, setting.value)
			fmt.sbprintf(&d.text, " %s=", setting.axis)
			golden_f32(&d.text, setting.value)
		}
		strings.write_byte(&d.text, '\n')
		at := instance_builder_build(instance_builder_variations(font_instance_builder(&font.font), variations))
		defer font_destroy(&at)
		chars := slice.clone(traversal_set(traversal.set))
		defer delete(chars)
		for ch in chars {
			gid := map_char(t, &at, ch)
			glyph, found := color_glyphs_get_with_version(font_color_glyphs(&at), gid, version)
			if !testing.expectf(t, found, "no color glyph for %x", u32(ch)) {
				return
			}
			golden_line(&d, "glyph %d %s", u32(gid), version_text(version))
			dump_glyph(&d, &glyph, false)
		}
	}
	for value in GOLDEN_COORDS {
		strings.write_string(&d.text, "every axis at ")
		golden_f32(&d.text, value)
		strings.write_byte(&d.text, '\n')
		at := every_axis_at(&font.font, value)
		defer font_destroy(&at)
		dump_font(&d, &at, font_num_glyphs(&font.font), true)
	}
	golden_expect(t, "model-color-01/test_glyphs-glyf_colr_1_variable.ttf.locations.txt", strings.to_string(d.text))
}

// Each color glyph of `synth-paints.ttf` checks one case, listed in
// testdata/model-color-01/fonts/synth-paints.cases.txt.
@(test)
port__model__glyph__color__synthesized_paints_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	font, ok := test_font_read(t, "model-color-01/fonts/synth-paints.ttf")
	if !ok {
		return
	}
	defer test_font_destroy(&font)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	golden_line(&d, "default location")
	dump_font(&d, &font.font, GOLDEN_SYNTH_GLYPHS, false)
	for value in GOLDEN_COORDS {
		strings.write_string(&d.text, "every axis at ")
		golden_f32(&d.text, value)
		strings.write_byte(&d.text, '\n')
		at := every_axis_at(&font.font, value)
		defer font_destroy(&at)
		dump_font(&d, &at, GOLDEN_SYNTH_GLYPHS, false)
	}
	golden_expect(t, "model-color-01/synth-paints.ttf.color.txt", strings.to_string(d.text))
}

// The offset and length of an SFNT table.
@(private = "file")
table_range :: proc(data: []u8, tag: string) -> (start, length: int, ok: bool) {
	u32_at :: proc(data: []u8, at: int) -> int {
		return int(data[at]) << 24 | int(data[at + 1]) << 16 | int(data[at + 2]) << 8 | int(data[at + 3])
	}
	count := int(data[4]) << 8 | int(data[5])
	for i in 0 ..< count {
		record := 12 + 16 * i
		if string(data[record:record + 4]) == tag {
			return u32_at(data, record + 8), u32_at(data, record + 12), true
		}
	}
	return 0, 0, false
}

// Overwrites one to eight bytes of `data[start:start + length]`, chosen by
// `seed`.
@(private = "file")
mutate :: proc(data: []u8, start, length: int, seed: u64) {
	next :: proc(state: ^u64) -> int {
		state^ = state^ * 6364136223846793005 + 1442695040888963407
		return int(state^ >> 32)
	}
	state := seed
	count := 1 + next(&state) % 8
	for _ in 0 ..< count {
		at := start + next(&state) % length
		data[at] = u8(next(&state) & 0xff)
	}
}

// The variable font with a few bytes of its `COLR` table overwritten.
@(test)
port__model__glyph__color__mutants_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	variable, ok := read_testdata(t, COLRV0V1_VARIABLE)
	if !ok {
		return
	}
	defer delete(variable)
	start, length, has_colr := table_range(variable, "COLR")
	if !testing.expect(t, has_colr) {
		return
	}
	// Most of the table is its variation store, which comes last: every
	// other mutant leaves it alone.
	store := 0
	for byte_ in variable[start + 30:start + 34] {
		store = store << 8 | int(byte_)
	}
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	for seed in 0 ..< GOLDEN_MUTANTS {
		data := slice.clone(variable)
		mutate(data, start, store if seed % 2 == 0 else length, seed)
		font, font_ok := test_font_make(t, data)
		if !font_ok {
			return
		}
		defer test_font_destroy(&font)
		at := every_axis_at(&font.font, 0.6)
		defer font_destroy(&at)
		hashes: [2]u64
		for location, i in ([2]^Font{&font.font, &at}) {
			mutant := golden_dump_make()
			defer golden_dump_destroy(&mutant)
			dump_font(&mutant, location, font_num_glyphs(&font.font), true)
			hashes[i] = fnv1a64(strings.to_string(mutant.text))
		}
		golden_line(&d, "seed %d %016x %016x", seed, hashes[0], hashes[1])
	}
	golden_expect(t, "model-color-01/mutants.txt", strings.to_string(d.text))
}

// The fonts mln-rs ships and tests with have no `COLR` table.
@(test)
port__model__glyph__color__corpus_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	for entry in golden_corpus {
		// A macOS font may be missing or another version.
		if entry.source == .System {
			continue
		}
		data, ok := golden_read(t, entry)
		if !ok {
			return
		}
		defer delete(data)
		golden_line(&d, "font %s", entry.name)
		for index in 0 ..< u32(8) {
			font := font_make(source_from_blob(Blob(data)), index) or_continue
			defer font_destroy(&font)
			golden_line(&d, "index %d", index)
			dump_font(&d, &font, font_num_glyphs(&font) + 2, true)
		}
	}
	golden_expect(t, "model-color-01/corpus.txt", strings.to_string(d.text))
}
