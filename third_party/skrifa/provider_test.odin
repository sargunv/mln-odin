#+test
#+private file
package mln_third_party_skrifa

// The fonts are under testdata/ here and in read_fonts
// (testdata/metadata-11/README.md says where each comes from); the procs below
// build others.
//
// The golden test reads the axes, glyph metrics and character maps of a corpus
// of fonts and compares them with `testdata/metadata-11/metadata.tsv`, which
// the oracle wrote, and which has a macOS font's rows as their SHA-256 only. The
// corpus, samples and text below mirror the oracle's exactly.

import "core:fmt"
import "core:log"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

READ_FONTS_TESTDATA :: "../read_fonts/testdata/"
OWN_FONTS :: "testdata/metadata-11/fonts/"

VAZIRMATN_VAR :: READ_FONTS_TESTDATA + "model-font-01/fonts/vazirmatn_var_trimmed.ttf"
NEGATIVE_VAR_ADVANCES :: READ_FONTS_TESTDATA + "model-metrics-01/fonts/negative_var_advances.ttf"
CMAP12_FONT1 :: READ_FONTS_TESTDATA + "model-charmap-01/fonts/cmap12_font1.ttf"
CMAP4_SYMBOL_PUA :: READ_FONTS_TESTDATA + "model-charmap-01/fonts/cmap4_symbol_pua.ttf"
TOFU :: OWN_FONTS + "tofu.ttf"
LAST_RESORT_HE :: OWN_FONTS + "LastResortHE-Regular.ttf"

// The bytes of a file beside this one; free them with `delete`.
read_testdata :: proc(t: ^testing.T, rel: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(rel)
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// The font in `data`, which it borrows. `data` that is no font fails the test.
font_of :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (font: read_fonts.Font_Ref, ok: bool) {
	err: read_fonts.Read_Error
	font, err = read_fonts.font_ref_make(data)
	testing.expectf(t, err == nil, "FontRef::new failed: %v", err, loc = loc)
	return font, err == nil
}

// Building fonts

push_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

push_u24 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 16), u8(v >> 8), u8(v))
}

push_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

put_u32 :: proc(b: []u8, at: int, v: u32) {
	b[at], b[at + 1], b[at + 2], b[at + 3] = u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v)
}

Test_Table :: struct {
	tag:  string,
	data: []u8,
}

// Builds an SFNT from raw tables without calculating checksums. Sorts `tables`.
// In temp memory.
sfnt :: proc(tables: []Test_Table) -> []u8 {
	slice.stable_sort_by(tables, proc(a, b: Test_Table) -> bool {return a.tag < b.tag})
	data := make([dynamic]u8, 12 + 16 * len(tables), context.temp_allocator)
	put_u32(data[:], 0, 0x00010000)
	data[4], data[5] = u8(len(tables) >> 8), u8(len(tables))
	for table, i in tables {
		record := 12 + i * 16
		offset := u32(len(data))
		copy(data[record:record + 4], table.tag)
		put_u32(data[:], record + 8, offset)
		put_u32(data[:], record + 12, u32(len(table.data)))
		append(&data, ..table.data)
		resize(&data, (len(data) + 3) &~ 3)
	}
	return data[:]
}

// Builds a minimal SFNT with optional cmap and DMAP tables, nil for none, in
// temp memory.
font_with_cmaps :: proc(cmap, dmap: []u8) -> []u8 {
	maxp := [?]u8{0, 0, 0x50, 0, 0xff, 0xff}
	tables := make([dynamic]Test_Table, context.temp_allocator)
	append(&tables, Test_Table{"maxp", maxp[:]})
	if cmap != nil {
		append(&tables, Test_Table{"cmap", cmap})
	}
	if dmap != nil {
		append(&tables, Test_Table{"DMAP", dmap})
	}
	return sfnt(tables[:])
}

Subtable :: struct {
	platform: u16,
	encoding: u16,
	data:     []u8,
}

// Builds a cmap-compatible table from encoding records and subtable bytes, in
// temp memory.
cmap_table :: proc(subtables: []Subtable) -> []u8 {
	data := make([dynamic]u8, context.temp_allocator)
	push_u16(&data, 0)
	push_u16(&data, u16(len(subtables)))
	offset := 4 + 8 * u32(len(subtables))
	for subtable in subtables {
		push_u16(&data, subtable.platform)
		push_u16(&data, subtable.encoding)
		push_u32(&data, offset)
		offset += u32(len(subtable.data))
	}
	for subtable in subtables {
		append(&data, ..subtable.data)
	}
	return data[:]
}

// Builds a format 12 subtable with one group per mapping, in temp memory.
format12 :: proc(mappings: [][2]u32) -> []u8 {
	data := make([dynamic]u8, context.temp_allocator)
	push_u16(&data, 12)
	push_u16(&data, 0)
	push_u32(&data, 16 + 12 * u32(len(mappings)))
	push_u32(&data, 0)
	push_u32(&data, u32(len(mappings)))
	for mapping in mappings {
		push_u32(&data, mapping[0])
		push_u32(&data, mapping[0])
		push_u32(&data, mapping[1])
	}
	return data[:]
}

// Builds a format 14 subtable, or a format 15 one (`wide`), with a single
// variation selector, in temp memory.
uvs_subtable :: proc(wide: bool, selector: u32, defaults: []u32, variants: [][2]u32) -> []u8 {
	data := make([dynamic]u8, context.temp_allocator)
	push_u16(&data, 15 if wide else 14)
	push_u32(&data, 0)
	push_u32(&data, 1)
	push_u24(&data, selector)
	push_u32(&data, 0)
	push_u32(&data, 0)
	if len(defaults) != 0 {
		put_u32(data[:], 13, 21)
		push_u32(&data, u32(len(defaults)))
		for codepoint in defaults {
			push_u24(&data, codepoint)
			append(&data, 0)
		}
	}
	if len(variants) != 0 {
		put_u32(data[:], 17, u32(len(data)))
		push_u32(&data, u32(len(variants)))
		for variant in variants {
			push_u24(&data, variant[0])
			if wide {
				push_u24(&data, variant[1])
			} else {
				push_u16(&data, u16(variant[1]))
			}
		}
	}
	put_u32(data[:], 2, u32(len(data)))
	return data[:]
}

format14 :: proc(selector: u32, defaults: []u32, variants: [][2]u32) -> []u8 {
	return uvs_subtable(false, selector, defaults, variants)
}

format15 :: proc(selector: u32, defaults: []u32, variants: [][2]u32) -> []u8 {
	return uvs_subtable(true, selector, defaults, variants)
}

// Builds a version 0.5 maximum profile with a 16- or 24-bit count, in temp
// memory.
maxp_table :: proc(count: u32, extended: bool) -> []u8 {
	data := make([dynamic]u8, context.temp_allocator)
	push_u32(&data, 0x00005000)
	if extended {
		push_u24(&data, count)
	} else {
		push_u16(&data, u16(count))
	}
	return data[:]
}

// Builds a metric header with a 16- or 32-bit long-metric count, in temp
// memory.
metric_header :: proc(count: u32, extended: bool, vertical: bool) -> []u8 {
	data := make([dynamic]u8, context.temp_allocator)
	push_u32(&data, 0x00011000 if vertical else 0x00010000)
	for value in ([15]i16{800, -200, 50, 2000, -100, -100, 2000, 1, 0, 0, 0, 0, 0, 0, 0}) {
		push_u16(&data, u16(value))
	}
	if extended {
		push_u32(&data, count)
	} else {
		push_u16(&data, u16(count))
	}
	return data[:]
}

// Builds long metric records followed by trailing side bearings, in temp
// memory.
metric_data :: proc(count: u32, trailing: u32, advance: u16) -> []u8 {
	data := make([dynamic]u8, context.temp_allocator)
	for i in 0 ..< count {
		push_u16(&data, advance + u16(i % 100))
		push_u16(&data, u16(-i16(i % 300)))
	}
	for i in 0 ..< trailing {
		push_u16(&data, u16(-(10 + i16(i))))
	}
	return data[:]
}

// Builds independent legacy/extended metrics, optionally with an outline tag
// ("" for none). Extended metrics cover 70,002 glyphs; legacy metrics cover
// three. In temp memory.
metrics_font :: proc(extended: bool, legacy: bool, outline_tag: string) -> []u8 {
	tables := make([dynamic]Test_Table, context.temp_allocator)
	head := make([]u8, 54, context.temp_allocator)
	put_u32(head, 0, 0x00010000)
	units_per_em := u16(1000)
	head[18], head[19] = u8(units_per_em >> 8), u8(units_per_em)
	append(&tables, Test_Table{"head", head})
	if extended {
		append(
			&tables,
			Test_Table{"MAXP", maxp_table(70002, true)},
			Test_Table{"HHEA", metric_header(70000, true, false)},
			Test_Table{"HMTX", metric_data(70000, 2, 1000)},
			Test_Table{"VHEA", metric_header(70000, true, true)},
			Test_Table{"VMTX", metric_data(70000, 2, 1200)},
		)
	}
	if legacy {
		append(
			&tables,
			Test_Table{"maxp", maxp_table(3, false)},
			Test_Table{"hhea", metric_header(2, false, false)},
			Test_Table{"hmtx", metric_data(2, 1, 500)},
			Test_Table{"vhea", metric_header(2, false, true)},
			Test_Table{"vmtx", metric_data(2, 1, 600)},
		)
	}
	if outline_tag != "" {
		append(&tables, Test_Table{outline_tag, nil})
	}
	return sfnt(tables[:])
}

// The character map

// Expects the glyph of `ch` to be `want`, 0 for none: the character map never
// answers `.notdef`.
expect_map :: proc(t: ^testing.T, charmap: ^Charmap, ch: u32, want: u32, loc := #caller_location) {
	glyph, ok := charmap_map(charmap, ch)
	testing.expectf(
		t,
		ok == (want != 0) && (!ok || glyph == font_types.Glyph_Id(want)),
		"U+%04X: got (%d, %v), want %d",
		ch,
		u32(glyph),
		ok,
		want,
		loc = loc,
	)
}

Mapping :: struct {
	ch:  u32,
	gid: u32,
}

@(test)
port__charmap__tests__dmap_overrides_and_falls_back_to_cmap :: proc(t: ^testing.T) {
	testkit.begin(t)
	base := cmap_table({{3, 10, format12({{65, 1}, {66, 2}, {68, 5}})}})
	delta := cmap_table({{0, 4, format12({{65, 3}, {66, 0}, {67, 4}})}})
	data := font_with_cmaps(base, delta)
	font, ok := font_of(t, data)
	if !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	for m in ([?]Mapping{{'A', 3}, {'B', 2}, {'C', 4}, {'D', 5}}) {
		expect_map(t, &charmap, m.ch, m.gid)
	}
	expect_map(t, &charmap, 'E', 0)
}

@(test)
port__charmap__tests__dmap_only_and_malformed_dmap :: proc(t: ^testing.T) {
	testkit.begin(t)
	delta := cmap_table({{3, 10, format12({{65, 70000}})}})
	{
		data := font_with_cmaps(nil, delta)
		font, ok := font_of(t, data)
		if !ok {
			return
		}
		dmap, err := read_fonts.table_provider_dmap(&font)
		testing.expect_value(t, err, nil)
		as_cmap := read_fonts.dmap_as_cmap(&dmap)
		glyph, mapped := read_fonts.cmap_map_codepoint(&as_cmap, 'A')
		testing.expect(t, mapped)
		testing.expect_value(t, glyph, font_types.Glyph_Id(70000))
		charmap := font_ref_charmap(&font)
		expect_map(t, &charmap, 'A', 70000)
	}
	malformed := [?]u8{0, 0}
	data := font_with_cmaps(delta, malformed[:])
	font, ok := font_of(t, data)
	if !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	expect_map(t, &charmap, 'A', 70000)
}

@(test)
port__charmap__tests__dmap_variants_override_and_fall_back_to_cmap :: proc(t: ^testing.T) {
	testkit.begin(t)
	base := cmap_table({{3, 10, format12({{65, 1}, {66, 2}})}, {0, 5, format14(0xfe0f, {66}, {{65, 5}, {67, 6}})}})
	delta := cmap_table({{3, 10, format12({{65, 3}})}, {0, 5, format14(0xfe0f, {65}, {{66, 4}, {68, 7}})}})
	data := font_with_cmaps(base, delta)
	font, ok := font_of(t, data)
	if !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	expect_map(t, &charmap, 'A', 3)
}

@(test)
port__charmap__tests__choose_format_12_over_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, CMAP12_FONT1)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	table, has_table := charmap.cmap.codepoint_subtable.?
	testing.expect(t, has_table)
	_, is_format12 := table.subtable.(read_fonts.Cmap12)
	testing.expect(t, is_format12)
}

// A codepoint, a variation selector and a glyph.
Variant :: struct {
	ch:       u32,
	selector: u32,
	gid:      u32,
}

@(test)
port__charmap__tests__dmap_and_cmap15_agree_across_public_charmaps_at_boundaries :: proc(t: ^testing.T) {
	testkit.begin(t)
	selector := u32(0xe0100)
	base := cmap_table(
		{
			{3, 10, format12({{0x20000, 1}, {0x20001, 2}, {0x20002, 2}, {0x10ffff, 4}})},
			{0, 5, format15(selector, {}, {{0x20000, 3}, {0x20001, 4}, {0x20002, 65536}, {0x10ffff, 65535}})},
		},
	)
	delta := cmap_table(
		{
			{3, 10, format12({{0x20000, 3}, {0x20001, 4}, {0x20002, 0}, {0x10ffff, 5}})},
			{0, 5, format15(selector, {0x20000}, {{0x20001, 0xffffff}})},
		},
	)
	bytes_ := font_with_cmaps(base, delta)
	font, ok := font_of(t, bytes_)
	if !ok {
		return
	}
	nominal := [4]Mapping{{0x20000, 3}, {0x20001, 4}, {0x20002, 2}, {0x10ffff, 5}}
	variants := [4]Variant {
		{0x20000, selector, 3},
		{0x20001, selector, 0xffffff},
		{0x20002, selector, 65536},
		{0x10ffff, selector, 65535},
	}
	charmap := font_ref_charmap(&font)
	for m in nominal {
		expect_map(t, &charmap, m.ch, m.gid)
	}
	expect_map(t, &charmap, 0x20003, 0)

	source := read_fonts.source_from_blob(read_fonts.blob_from_dynamic(slice.clone_to_dynamic(bytes_)))
	cached, cached_ok := read_fonts.font_make(source, 0)
	if !testing.expect(t, cached_ok) {
		return
	}
	defer read_fonts.font_destroy(&cached)
	default_instance := read_fonts.font_default_instance(&cached)
	defer read_fonts.font_destroy(&default_instance)
	builder := read_fonts.font_instance_builder(&cached)
	built := read_fonts.instance_builder_build(builder)
	defer read_fonts.font_destroy(&built)
	for instance in ([3]^read_fonts.Font{&cached, &default_instance, &built}) {
		model := read_fonts.font_charmap(instance)
		mappings := make([dynamic]Mapping, context.temp_allocator)
		unicodes := read_fonts.charmap_unicodes(model)
		for ch, glyph in read_fonts.charmap_unicodes_next(&unicodes) {
			append(&mappings, Mapping{ch, u32(glyph)})
		}
		slice.sort_by(mappings[:], proc(a, b: Mapping) -> bool {return a.ch < b.ch})
		testing.expectf(t, slice.equal(mappings[:], nominal[:]), "got %v, want %v", mappings, nominal)
		resolved := make([dynamic]Variant, context.temp_allocator)
		unicode_variants := read_fonts.charmap_unicode_variants(model)
		for ch, vs, glyph in read_fonts.charmap_unicode_variants_next(&unicode_variants) {
			append(&resolved, Variant{ch, vs, u32(glyph)})
		}
		slice.sort_by(resolved[:], proc(a, b: Variant) -> bool {return a.ch < b.ch})
		testing.expectf(t, slice.equal(resolved[:], variants[:]), "got %v, want %v", resolved, variants)
		for m in nominal {
			glyph, mapped := read_fonts.charmap_map_unicode(model, m.ch)
			testing.expect(t, mapped)
			testing.expect_value(t, glyph, font_types.Glyph_Id(m.gid))
		}
		for v in variants {
			glyph, mapped := read_fonts.charmap_map_unicode_variant(model, v.ch, v.selector)
			testing.expect(t, mapped)
			testing.expect_value(t, glyph, font_types.Glyph_Id(v.gid))
		}
	}
}

@(test)
port__charmap__tests__choose_format_13_over_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, TOFU)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	table, has_table := charmap.cmap.codepoint_subtable.?
	testing.expect(t, has_table)
	_, is_format13 := table.subtable.(read_fonts.Cmap13)
	testing.expect(t, is_format13)
}

@(test)
port__charmap__tests__choose_format_13_over_4_with_unicode_encoding_6 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, LAST_RESORT_HE)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	table, has_table := charmap.cmap.codepoint_subtable.?
	testing.expect(t, has_table)
	_, is_format13 := table.subtable.(read_fonts.Cmap13)
	testing.expect(t, is_format13)
	for ch in ([?]rune{'A', 'あ', '😀'}) {
		_, mapped := charmap_map(&charmap, u32(ch))
		testing.expectf(t, mapped, "no mapping for %r", ch)
	}
}

@(test)
port__charmap__tests__choose_format_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VAZIRMATN_VAR)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	table, has_table := charmap.cmap.codepoint_subtable.?
	testing.expect(t, has_table)
	_, is_format4 := table.subtable.(read_fonts.Cmap4)
	testing.expect(t, is_format4)
}

@(test)
port__charmap__tests__choose_symbol :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, CMAP4_SYMBOL_PUA)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	table, has_table := charmap.cmap.codepoint_subtable.?
	testing.expect(t, has_table)
	testing.expect(t, table.is_symbol)
	_, is_format4 := table.subtable.(read_fonts.Cmap4)
	testing.expect(t, is_format4)
}

@(test)
port__charmap__tests__map_format_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VAZIRMATN_VAR)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	expect_map(t, &charmap, 'A', 1)
	expect_map(t, &charmap, 'À', 2)
	expect_map(t, &charmap, '`', 3)
	expect_map(t, &charmap, 'B', 0)
}

@(test)
port__charmap__tests__map_format_12 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, CMAP12_FONT1)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	expect_map(t, &charmap, ' ', 0)
	expect_map(t, &charmap, 0x101723, 1)
	expect_map(t, &charmap, 0x101725, 3)
	expect_map(t, &charmap, 0x102523, 6)
	expect_map(t, &charmap, 0x102526, 9)
	expect_map(t, &charmap, 0x102527, 10)
}

@(test)
port__charmap__tests__map_format_13 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, TOFU)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	// This font maps U+0002..U+007E to gid 1
	for ch in u32(2) ..< 0x7F {
		expect_map(t, &charmap, ch, 1)
	}
}

@(test)
port__charmap__tests__map_symbol_pua :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, CMAP4_SYMBOL_PUA)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	charmap := font_ref_charmap(&font)
	table, has_table := charmap.cmap.codepoint_subtable.?
	testing.expect(t, has_table)
	testing.expect(t, table.is_symbol)
	expect_map(t, &charmap, 0xF001, 1)
	expect_map(t, &charmap, 0xF002, 2)
	expect_map(t, &charmap, 0xF003, 3)
	expect_map(t, &charmap, 0xF0FE, 4)
	// The following don't exist in the cmap table and are remapped into the U+F000..F0FF range
	// due to the selection of a symbol mapping subtable.
	expect_map(t, &charmap, 0x1, 1)
	expect_map(t, &charmap, 0x2, 2)
	expect_map(t, &charmap, 0x3, 3)
	expect_map(t, &charmap, 0xFE, 4)
}

// Glyph metrics

// The advance width of `gid`, nil for none.
advance_width :: proc(metrics: ^Glyph_Metrics, gid: u32) -> Maybe(f32) {
	if advance, ok := glyph_metrics_advance_width(metrics, font_types.Glyph_Id(gid)); ok {
		return advance
	}
	return nil
}

@(test)
port__metrics__tests__extended_glyph_metrics_with_any_outline_tag :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	for outline in ([3]string{"", "glyf", "GLYF"}) {
		for legacy in ([2]bool{false, true}) {
			data := metrics_font(true, legacy, outline)
			font, ok := font_of(t, data)
			if !ok {
				return
			}
			metrics := font_ref_glyph_metrics(&font, Size(nil), {})
			testing.expect_value(t, metrics.glyph_count, 70002)
			for gid in ([4]u32{0, 65535, 65536, 69999}) {
				testing.expect_value(t, advance_width(&metrics, gid), f32(1000 + gid % 100))
			}
			testing.expect_value(t, advance_width(&metrics, 70001), f32(1099.0))
			testing.expect_value(t, advance_width(&metrics, 70002), nil)
		}
	}
}

@(test)
port__metrics__tests__glyph_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VAZIRMATN_VAR)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	glyph_metrics := font_ref_glyph_metrics(&font, Size(nil), {})
	// advance_width in glyph order
	expected := [4]f32{908.0, 1336.0, 1336.0, 633.0}
	for want, i in expected {
		testing.expect_value(t, advance_width(&glyph_metrics, u32(i)), want)
	}
}

// Asserts that the results generated with Size(nil) and
// Size(upem) are equal.
//
// See <https://github.com/googlefonts/fontations/issues/590#issuecomment-1711595882>
@(test)
port__metrics__tests__glyph_metrics_unscaled_matches_upem_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VAZIRMATN_VAR)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	head, err := read_fonts.table_provider_head(&font)
	testing.expect_value(t, err, nil)
	upem := f32(read_fonts.head_units_per_em(&head))
	unscaled_metrics := font_ref_glyph_metrics(&font, Size(nil), {})
	upem_metrics := font_ref_glyph_metrics(&font, Size(upem), {})
	for gid in 0 ..< unscaled_metrics.glyph_count {
		testing.expect_value(t, advance_width(&unscaled_metrics, gid), advance_width(&upem_metrics, gid))
	}
}

@(test)
port__metrics__tests__glyph_metrics_var :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VAZIRMATN_VAR)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	coords := [1]Normalized_Coord{font_types.f2_dot14_from_f32(-0.8)}
	glyph_metrics := font_ref_glyph_metrics(&font, Size(nil), Location_Ref(coords[:]))
	// advance_width in glyph order
	expected := [4]f32{908.0, 1246.0, 1246.0, 556.0}
	for want, i in expected {
		testing.expect_value(t, advance_width(&glyph_metrics, u32(i)), want)
	}
}

// The factor from font units to pixels at `size`.
size_linear_scale :: proc(size: Size, units_per_em: u16) -> f32 {
	if ppem, ok := size.?; ok && units_per_em != 0 {
		return ppem / f32(units_per_em)
	}
	return 1.0
}

@(test)
port__metrics__tests__negative_varied_advances_are_clamped_before_scaling :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, NEGATIVE_VAR_ADVANCES)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	Case :: struct {
		coord:    f32,
		expected: [2]f32,
	}
	cases := [3]Case {
		{0.0, {500.0, 500.0}},
		// The delta is rounded before it is added to the base width.
		{0.5, {200.0, 551.0}},
		{1.0, {0.0, 601.0}},
	}
	for c in cases {
		coords := [1]Normalized_Coord{font_types.f2_dot14_from_f32(c.coord)}
		for size in ([5]Size{Size(nil), Size(-2000.0), Size(0.0), Size(500.0), Size(2000.0)}) {
			scale := size_linear_scale(size, 1000)
			metrics := font_ref_glyph_metrics(&font, size, Location_Ref(coords[:]))
			gvar_metrics := metrics
			gvar_metrics.hvar = nil
			for gid, i in ([2]u32{1, 2}) {
				testing.expect_value(t, advance_width(&metrics, gid), c.expected[i] * scale)
				testing.expect_value(t, advance_width(&gvar_metrics, gid), c.expected[i] * scale)
			}
			testing.expect_value(t, advance_width(&metrics, 3), nil)
		}
	}
}

@(test)
port__metrics__tests__glyph_metrics_missing_hvar :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VAZIRMATN_VAR)
	defer delete(data)
	font, ok := font_of(t, data)
	if !data_ok || !ok {
		return
	}
	maxp, err := read_fonts.table_provider_maxp(&font)
	testing.expect_value(t, err, nil)
	glyph_count := read_fonts.maxp_num_glyphs(&maxp)
	// Test a few different locations in variation space
	for coord in ([5]f32{-1.0, -0.8, 0.0, 0.75, 1.0}) {
		coords := [1]Normalized_Coord{font_types.f2_dot14_from_f32(coord)}
		location := Location_Ref(coords[:])
		glyph_metrics := font_ref_glyph_metrics(&font, Size(nil), location)
		glyph_metrics_no_hvar := glyph_metrics
		// Setting hvar to nil forces use of gvar for metric deltas
		glyph_metrics_no_hvar.hvar = nil
		for gid in 0 ..< u32(glyph_count) {
			testing.expect_value(t, advance_width(&glyph_metrics, gid), advance_width(&glyph_metrics_no_hvar, gid))
		}
	}
}

// Ensure our fixed point scaling code matches FreeType for advances.
//
// <https://github.com/googlefonts/fontations/issues/590>
@(test)
port__metrics__tests__match_freetype_glyph_metric_scaling :: proc(t: ^testing.T) {
	testkit.begin(t)
	// fontations:
	// gid: 36 advance: 15.33600044250488281250 gid: 68 advance: 13.46399974822998046875 gid: 47 advance: 12.57600021362304687500 gid: 79 advance: 6.19199991226196289062
	// ft:
	// gid: 36 advance: 15.33595275878906250000 gid: 68 advance: 13.46395874023437500000 gid: 47 advance: 12.57595825195312500000 gid: 79 advance: 6.19198608398437500000
	// with font.setSize(24);
	//
	// Raw advances for gids 36, 68, 47, and 79 in NotoSans-Regular
	font_unit_advances := [4]i32{639, 561, 524, 258}
	scaled_advances := [4]f32 {
		15.33595275878906250000,
		13.46395874023437500000,
		12.57595825195312500000,
		6.19198608398437500000,
	}
	fixed_scale := Fixed_Scale_Factor(size_fixed_linear_scale(Size(24.0), 1000))
	for font_unit_advance, i in font_unit_advances {
		scaled_advance := fixed_scale_factor_apply(fixed_scale, font_unit_advance)
		testing.expect_value(t, scaled_advance, scaled_advances[i])
	}
}

// Variation axes

// Expects the location of a `wght` setting to be the one coordinate `want`.
expect_wght_location :: proc(t: ^testing.T, axes: ^Axis_Collection, wght: f32, want: f32, loc := #caller_location) {
	location := axis_collection_location(axes, {variation_setting_from_string("wght", wght)})
	defer location_destroy(&location)
	expected := [1]Normalized_Coord{font_types.f2_dot14_from_f32(want)}
	coords := location.coords[:]
	testing.expectf(t, slice.equal(coords, expected[:]), "wght=%v: got %v, want %v", wght, coords, expected, loc = loc)
}

@(test)
port__variation__tests__location :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, data_ok := read_testdata(t, VAZIRMATN_VAR)
	defer delete(data)
	font, font_err := read_fonts.font_ref_from_index(data, 0)
	testing.expect_value(t, font_err, nil)
	if !data_ok || font_err != nil {
		return
	}
	axes := font_ref_axes(&font)
	fvar, fvar_err := read_fonts.table_provider_fvar(&font)
	testing.expect_value(t, fvar_err, nil)
	records, records_err := read_fonts.fvar_axes(&fvar)
	testing.expect_value(t, records_err, nil)
	if !testing.expect_value(t, len(records), 1) {
		return
	}
	testing.expect_value(t, read_fonts.variation_axis_record_axis_tag(records[0]), font_types.Tag{'w', 'g', 'h', 't'})
	default_value := f32(font_types.fixed_to_f64(read_fonts.variation_axis_record_default_value(records[0])))
	max_value := f32(font_types.fixed_to_f64(read_fonts.variation_axis_record_max_value(records[0])))
	expect_wght_location(t, &axes, -1000.0, -1.0)
	expect_wght_location(t, &axes, 100.0, -1.0)
	expect_wght_location(t, &axes, 200.0, -0.5)
	expect_wght_location(t, &axes, 400.0, 0.0)
	// avar table maps 0.8 to 0.83875
	expect_wght_location(t, &axes, default_value + (max_value - default_value) * 0.8, 0.83875)
	expect_wght_location(t, &axes, 900.0, 1.0)
	expect_wght_location(t, &axes, 1251.5, 1.0)
}

// The golden test

// Where a corpus font's bytes come from.
Golden_Source :: enum u8 {
	// A file of mln-rs: `dir` is relative to its root, and `path` to
	// `dir`.
	Repo,
	// A file of read_fonts' testdata.
	Read_Fonts,
	// A file of `testdata/metadata-11/fonts`.
	Own,
	// A macOS font at `path`, used only when its SHA-256 (lowercase hex) is
	// `sha256`.
	System,
	// The first `len_` bytes of the corpus entry `of`.
	Truncated,
	// The corpus entry `of` with the `len_` bytes from `start` set to
	// `byte_`.
	Filled,
	// The corpus entry `of` with the first `from` set to `to`: with a table
	// tag, the table hidden under another name.
	Renamed,
	// A font with a `maxp` and a `cmap` of `records`, each with a format 12
	// subtable of its own that maps U+0041 to `glyph` and U+F042 to
	// `glyph + 10`.
	Records,
}

Golden_Record :: struct {
	platform: u16,
	encoding: u16,
	glyph:    u32,
}

Golden_Entry :: struct {
	// The name golden rows use for this font.
	name:    string,
	source:  Golden_Source,
	dir:     string,
	path:    string,
	sha256:  string,
	of:      string,
	start:   int,
	len:     int,
	byte:    u8,
	from:    string,
	to:      string,
	records: []Golden_Record,
}

ENGINE :: "crates/core/engine"
RENDER_TEST :: "tools/render-test"

// The corpus, in the order the golden visits it.
@(rodata)
golden_corpus := [?]Golden_Entry {
	{name = "cjk-100.otf", source = .Repo, dir = ENGINE, path = "tests/fixtures/cjk-100.otf"},
	{name = "cjk-400.otf", source = .Repo, dir = ENGINE, path = "tests/fixtures/cjk-400.otf"},
	{name = "cjk-vf.otf", source = .Repo, dir = ENGINE, path = "tests/fixtures/cjk-vf.otf"},
	{name = "collection.ttc", source = .Repo, dir = ENGINE, path = "tests/fixtures/collection.ttc"},
	{name = "fraction.ttf", source = .Repo, dir = ENGINE, path = "tests/fixtures/fraction.ttf"},
	{name = "khmer.ttf", source = .Repo, dir = ENGINE, path = "tests/fixtures/khmer.ttf"},
	{name = "mac-roman.ttf", source = .Repo, dir = ENGINE, path = "tests/fixtures/mac-roman.ttf"},
	{name = "serbian-forms.ttf", source = .Repo, dir = ENGINE, path = "tests/fixtures/serbian-forms.ttf"},
	{name = "unpositioned-marks.ttf", source = .Repo, dir = ENGINE, path = "tests/fixtures/unpositioned-marks.ttf"},
	{
		name = "noto-sans-devanagari.ttf",
		source = .Repo,
		dir = RENDER_TEST,
		path = "testdata/assets/glyphs/Noto Sans Regular/devanagari.ttf",
	},
	{
		name = "noto-sans-khmer.ttf",
		source = .Repo,
		dir = RENDER_TEST,
		path = "testdata/assets/glyphs/Noto Sans Regular/khmer.ttf",
	},
	{
		name = "noto-sans-myanmar.ttf",
		source = .Repo,
		dir = RENDER_TEST,
		path = "testdata/assets/glyphs/Noto Sans Regular/myanmar.ttf",
	},
	{name = "vazirmatn-var.ttf", source = .Read_Fonts, path = "model-font-01/fonts/vazirmatn_var_trimmed.ttf"},
	{
		name = "negative-var-advances.ttf",
		source = .Read_Fonts,
		path = "model-metrics-01/fonts/negative_var_advances.ttf",
	},
	{name = "amstelvar-avar2.ttf", source = .Read_Fonts, path = "model-font-02/fonts/Amstelvar-avar2.A.ttf"},
	{name = "cantarell-vf.ttf", source = .Read_Fonts, path = "cff-02/cantarell_vf_trimmed.ttf"},
	{name = "cmap12-font1.ttf", source = .Read_Fonts, path = "model-charmap-01/fonts/cmap12_font1.ttf"},
	{name = "cmap14-font1.ttf", source = .Read_Fonts, path = "model-charmap-01/fonts/cmap14_font1.ttf"},
	{name = "cmap4-symbol-pua.ttf", source = .Read_Fonts, path = "model-charmap-01/fonts/cmap4_symbol_pua.ttf"},
	{name = "cmap6.ttf", source = .Read_Fonts, path = "model-charmap-01/fonts/cmap6.ttf"},
	{
		name = "synth-charmap-dmap-only.ttf",
		source = .Read_Fonts,
		path = "model-charmap-01/fonts/synth-charmap-dmap-only.ttf",
	},
	{name = "synth-charmap-kinds.ttf", source = .Read_Fonts, path = "model-charmap-01/fonts/synth-charmap-kinds.ttf"},
	{
		name = "synth-charmap-mac-roman-dmap.ttf",
		source = .Read_Fonts,
		path = "model-charmap-01/fonts/synth-charmap-mac-roman-dmap.ttf",
	},
	{
		name = "synth-charmap-mac-roman.ttf",
		source = .Read_Fonts,
		path = "model-charmap-01/fonts/synth-charmap-mac-roman.ttf",
	},
	{name = "synth-charmap-none.ttf", source = .Read_Fonts, path = "model-charmap-01/fonts/synth-charmap-none.ttf"},
	{
		name = "synth-charmap-symbol-cmap.ttf",
		source = .Read_Fonts,
		path = "model-charmap-01/fonts/synth-charmap-symbol-cmap.ttf",
	},
	{
		name = "synth-charmap-symbol-dmap.ttf",
		source = .Read_Fonts,
		path = "model-charmap-01/fonts/synth-charmap-symbol-dmap.ttf",
	},
	{
		name = "synth-charmap-symbol.ttf",
		source = .Read_Fonts,
		path = "model-charmap-01/fonts/synth-charmap-symbol.ttf",
	},
	{
		name = "synth-charmap-uvs-dmap.ttf",
		source = .Read_Fonts,
		path = "model-charmap-01/fonts/synth-charmap-uvs-dmap.ttf",
	},
	{
		name = "synth-charmap-uvs-only.ttf",
		source = .Read_Fonts,
		path = "model-charmap-01/fonts/synth-charmap-uvs-only.ttf",
	},
	{name = "synth-provider-extended.ttf", source = .Read_Fonts, path = "provider-01/synth-provider-extended.ttf"},
	{name = "synth-provider-malformed.ttf", source = .Read_Fonts, path = "provider-01/synth-provider-malformed.ttf"},
	{name = "synth-unsorted.ttf", source = .Read_Fonts, path = "fonts/synth-unsorted.ttf"},
	{name = "tofu.ttf", source = .Own, path = "tofu.ttf"},
	// Without HVAR, advances vary by gvar's phantom points.
	{name = "no-hvar-vazirmatn-var.ttf", source = .Renamed, of = "vazirmatn-var.ttf", from = "HVAR", to = "HVA_"},
	{
		name = "no-hvar-negative-var-advances.ttf",
		source = .Renamed,
		of = "negative-var-advances.ttf",
		from = "HVAR",
		to = "HVA_",
	},
	// Of glyph 1, the left phantom point moves too: +40 and -100 for 0 and -601.
	{
		name = "left-phantom-negative-var-advances.ttf",
		source = .Renamed,
		of = "no-hvar-negative-var-advances.ttf",
		from = "\x84\x40\xfd\xa7",
		to = "\x83\x01\x28\x9c",
	},
	// Without glyf, they don't.
	{
		name = "no-glyf-vazirmatn-var.ttf",
		source = .Renamed,
		of = "no-hvar-vazirmatn-var.ttf",
		from = "glyf",
		to = "gly_",
	},
	{name = "no-avar-vazirmatn-var.ttf", source = .Renamed, of = "vazirmatn-var.ttf", from = "avar", to = "ava_"},
	{name = "no-fvar-cjk-vf.otf", source = .Renamed, of = "cjk-vf.otf", from = "fvar", to = "fva_"},
	{name = "no-hhea-khmer.ttf", source = .Renamed, of = "khmer.ttf", from = "hhea", to = "hhe_"},
	{name = "no-head-khmer.ttf", source = .Renamed, of = "khmer.ttf", from = "head", to = "hea_"},
	{name = "no-maxp-khmer.ttf", source = .Renamed, of = "khmer.ttf", from = "maxp", to = "max_"},
	// One subtable per encoding record, to tell which record is selected.
	{name = "records-iso.ttf", source = .Records, records = {{2, 1, 5}}},
	{name = "records-macintosh-custom-unknown.ttf", source = .Records, records = {{1, 0, 5}, {4, 0, 6}, {9, 1, 7}}},
	{name = "records-bmp-ties.ttf", source = .Records, records = {{2, 1, 1}, {0, 3, 2}, {3, 1, 3}}},
	{name = "records-bmp-ties-iso-last.ttf", source = .Records, records = {{0, 3, 1}, {3, 1, 2}, {2, 1, 3}}},
	{name = "records-full-4-over-bmp.ttf", source = .Records, records = {{0, 4, 1}, {3, 1, 2}}},
	{name = "records-full-6-over-bmp.ttf", source = .Records, records = {{0, 6, 1}, {0, 3, 2}}},
	{name = "records-full-ties.ttf", source = .Records, records = {{3, 10, 1}, {0, 4, 2}, {0, 6, 3}, {0, 3, 4}}},
	{name = "records-symbol-over-full.ttf", source = .Records, records = {{3, 0, 1}, {3, 10, 2}}},
	{name = "records-symbol-ties.ttf", source = .Records, records = {{3, 0, 1}, {3, 0, 2}}},
	{name = "records-variation-encoding.ttf", source = .Records, records = {{0, 5, 1}}},
	{name = "records-windows-other.ttf", source = .Records, records = {{3, 2, 1}, {3, 3, 2}}},
	{name = "trunc-10.ttf", source = .Truncated, of = "khmer.ttf", len = 10},
	// Cut inside HVAR, gvar, hmtx, cmap and VORG (before fvar).
	{name = "trunc-hvar-vazirmatn-var.ttf", source = .Truncated, of = "vazirmatn-var.ttf", len = 760},
	{name = "trunc-gvar-vazirmatn-var.ttf", source = .Truncated, of = "no-hvar-vazirmatn-var.ttf", len = 1100},
	{name = "trunc-hmtx-khmer.ttf", source = .Truncated, of = "khmer.ttf", len = 1450},
	{name = "trunc-cmap-khmer.ttf", source = .Truncated, of = "khmer.ttf", len = 1650},
	{name = "trunc-cjk-vf.otf", source = .Truncated, of = "cjk-vf.otf", len = 5280},
	// HVAR starts at 700, gvar at 1008, avar at 852, fvar at 900.
	{
		name = "fill-hvar-vazirmatn-var.ttf",
		source = .Filled,
		of = "vazirmatn-var.ttf",
		start = 720,
		len = 20,
		byte = 0xff,
	},
	{
		name = "fill-gvar-vazirmatn-var.ttf",
		source = .Filled,
		of = "no-hvar-vazirmatn-var.ttf",
		start = 1060,
		len = 40,
		byte = 0xff,
	},
	{
		name = "fill-avar-vazirmatn-var.ttf",
		source = .Filled,
		of = "vazirmatn-var.ttf",
		start = 864,
		len = 16,
		byte = 0xff,
	},
	{
		name = "fill-fvar-vazirmatn-var.ttf",
		source = .Filled,
		of = "vazirmatn-var.ttf",
		start = 904,
		len = 8,
		byte = 0xff,
	},
	// The axis's tag as four spaces, the tag of a setting whose tag is invalid.
	{
		name = "fill-tag-vazirmatn-var.ttf",
		source = .Filled,
		of = "vazirmatn-var.ttf",
		start = 916,
		len = 4,
		byte = ' ',
	},
	// cmap starts at 1608, its format 4 subtable's arrays at 1642.
	{name = "fill-cmap-khmer.ttf", source = .Filled, of = "khmer.ttf", start = 1644, len = 20, byte = 0xff},
	{
		name = "system-lastresort.otf",
		source = .System,
		path = "/System/Library/Fonts/LastResort.otf",
		sha256 = "c6fd31c2d68597249258d931c88b28060b545599d4817559245db33ebea82bcb",
	},
	{
		name = "system-geneva.ttf",
		source = .System,
		path = "/System/Library/Fonts/Geneva.ttf",
		sha256 = "dee335fb5951cd4793e2cc6640061460d5531df578e6e987d444ffa7be4b4496",
	},
	{
		name = "system-nisc18030.ttf",
		source = .System,
		path = "/System/Library/Fonts/Supplemental/NISC18030.ttf",
		sha256 = "16873a59395e34beeaa8e79d20a2ba437711352c59aa438bb1fe491aec6c4401",
	},
	{
		name = "system-raanana.ttc",
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Raanana.ttc",
		sha256 = "471b7adcea8cd54842b1fa4da8b6afc49d0ec98dfc0c6d7a22d30fb6a2ba7e13",
	},
	{
		name = "system-helvetica.ttc",
		source = .System,
		path = "/System/Library/Fonts/Helvetica.ttc",
		sha256 = "658718d77497145281cb0ec45ff2fe7c6e18062b2a38f837d0d792d9be3a9ba3",
	},
	{
		name = "system-stixgeneral.otf",
		source = .System,
		path = "/System/Library/Fonts/Supplemental/STIXGeneral.otf",
		sha256 = "5add3f3f2bd7fd897d2fa5ccbe468607c52111dc44cdfaaf2d851a574f5357a7",
	},
	{
		name = "system-newyork.ttf",
		source = .System,
		path = "/System/Library/Fonts/NewYork.ttf",
		sha256 = "2f2a5b0e743cd2d954dd407a7281dc0e974d93144c0cdbbc82fee43c32caa926",
	},
}

Golden_Setting :: struct {
	tag:   string,
	value: f32,
}

Golden_Settings :: struct {
	label:    string,
	settings: []Golden_Setting,
}

NAN :: 0h7fc00000
INFINITY :: 0h7f800000
NEG_INFINITY :: 0hff800000

// The variation settings locations are computed from, with their labels.
@(rodata)
location_settings := [?]Golden_Settings {
	{"none", {}},
	{"wght=1", {{"wght", 1.0}}},
	{"wght=100", {{"wght", 100.0}}},
	{"wght=250", {{"wght", 250.0}}},
	{"wght=400", {{"wght", 400.0}}},
	{"wght=550.5", {{"wght", 550.5}}},
	{"wght=600", {{"wght", 600.0}}},
	{"wght=700", {{"wght", 700.0}}},
	{"wght=900", {{"wght", 900.0}}},
	{"wght=1000.25", {{"wght", 1000.25}}},
	{"wght=-1000", {{"wght", -1000.0}}},
	{"wght=nan", {{"wght", NAN}}},
	{"wght=inf", {{"wght", INFINITY}}},
	{"wght=-inf", {{"wght", NEG_INFINITY}}},
	// The last setting of an axis counts.
	{"wght=700,wght=300", {{"wght", 700.0}, {"wght", 300.0}}},
	{
		"wdth=75,wght=600,opsz=20,slnt=-5,ital=1,GRAD=0.5",
		{{"wdth", 75.0}, {"wght", 600.0}, {"opsz", 20.0}, {"slnt", -5.0}, {"ital", 1.0}, {"GRAD", 0.5}},
	},
	// Tags are case sensitive, and one that doesn't parse is four spaces.
	{"WGHT=700", {{"WGHT", 700.0}}},
	{"=700", {{"", 700.0}}},
	{"weight=700", {{"weight", 700.0}}},
}

// The settings `location_to_slice` is called with, into slices of 0, 1 and
// 9 coordinates.
SLICE_SETTINGS :: 15

// The settings glyph metrics are computed at.
METRICS_SETTINGS :: [4]int{0, 2, 7, 15}

Golden_Coords :: struct {
	label:  string,
	coords: []Normalized_Coord,
}

// Normalized coordinates glyph metrics are computed at, whatever the font's
// axis count.
@(rodata)
metrics_coords := [?]Golden_Coords {
	{"[8192]", {8192}},
	{"[-16384 16384 8192]", {-16384, 16384, 8192}},
	{"[0 0 0 0]", {0, 0, 0, 0}},
}

// Font sizes, nil for unscaled.
SIZES :: [6]Maybe(f32){24.0, 9.5, nil, 0.0, -16.0, 1000.5}

// Characters whose glyphs are written out.
CHARS :: [24]u32 {
	0,
	0x20,
	0x41,
	0x61,
	0x7E,
	0xC0,
	0xFE,
	0xFF,
	0x100,
	0x628,
	0x915,
	0x1780,
	0x4E2D,
	0x4E08,
	0xF001,
	0xF041,
	0xF0FE,
	0xFFFF,
	0x10000,
	0x1F600,
	0x20000,
	0x101723,
	0x10FFFF,
	0xFFFFFFFF,
}

// The bytes of a corpus entry (free them with `delete`), or `ok = false`
// for a system font that is missing or whose hash differs from the recorded
// one. A checked-in file that can't be read fails the test.
golden_read :: proc(t: ^testing.T, entry: Golden_Entry) -> (data: []u8, ok: bool) {
	switch entry.source {
	case .Repo:
		return testkit.read_crate_file(t, entry.dir, entry.path)
	case .Read_Fonts:
		return read_testdata(t, strings.concatenate({READ_FONTS_TESTDATA, entry.path}, context.temp_allocator))
	case .Own:
		return read_testdata(t, strings.concatenate({OWN_FONTS, entry.path}, context.temp_allocator))
	case .System:
		err: os.Error
		data, err = os.read_entire_file(entry.path, context.allocator)
		if err != nil {
			log.infof("skipping %s: %s", entry.path, os.error_string(err))
			return nil, false
		}
		actual := testkit.sha256_hex(data)
		if actual != entry.sha256 {
			log.infof("skipping %s: SHA-256 %s, recorded %s", entry.path, actual, entry.sha256)
			delete(data)
			return nil, false
		}
		return data, true
	case .Truncated, .Filled, .Renamed:
		for base in golden_corpus {
			if base.name != entry.of {
				continue
			}
			data = golden_read(t, base) or_return
			#partial switch entry.source {
			case .Truncated:
				truncated := slice.clone(data[:entry.len])
				delete(data)
				return truncated, true
			case .Filled:
				slice.fill(data[entry.start:entry.start + entry.len], entry.byte)
			case .Renamed:
				at := strings.index(string(data), entry.from)
				copy(data[at:at + 4], entry.to)
			}
			return data, true
		}
		testing.expectf(t, false, "no corpus entry %s", entry.of)
	case .Records:
		subtables := make([dynamic]Subtable, context.temp_allocator)
		for r in entry.records {
			append(&subtables, Subtable{r.platform, r.encoding, format12({{0x41, r.glyph}, {0xF042, r.glyph + 10}})})
		}
		return slice.clone(font_with_cmaps(cmap_table(subtables[:]), nil)), true
	}
	return nil, false
}

// An FNV-1a 64 hash.
Fnv :: distinct u64

FNV_EMPTY :: Fnv(0xcbf29ce484222325)

fnv_write_u32 :: proc(self: ^Fnv, value: u32) {
	for i in uint(0) ..< 4 {
		self^ = (self^ ~ Fnv(u8(value >> (8 * i)))) * 0x100000001b3
	}
}

// Every codepoint of the first three planes, every 257th of the rest, and
// two past the last.
golden_next_codepoint :: proc(ch: u32) -> (next: u32, ok: bool) {
	switch ch {
	case 0 ..= 0x2FFFF:
		return ch + 1, true
	case 0x30000 ..= 0x10FEFE:
		return ch + 257, true
	case 0x10FEFF ..= 0x10FFFF:
		return 0x110000, true
	case 0x110000:
		return 0x110041, true
	}
	return 0, false
}

// The coordinates' bits, or the count and hash of more than 64.
golden_coords :: proc(b: ^strings.Builder, coords: []Normalized_Coord) {
	if len(coords) > 64 {
		hash := FNV_EMPTY
		for coord in coords {
			fnv_write_u32(&hash, u32(u16(coord)))
		}
		fmt.sbprintf(b, "%d coords %016x", len(coords), u64(hash))
		return
	}
	for coord, i in coords {
		if i != 0 {
			strings.write_byte(b, ' ')
		}
		strings.write_int(b, int(coord))
	}
}

golden_size :: proc(b: ^strings.Builder, size: Maybe(f32)) {
	if ppem, ok := size.?; ok {
		fmt.sbprintf(b, "0x%08x", transmute(u32)ppem)
	} else {
		strings.write_string(b, "unscaled")
	}
}

golden_settings :: proc(settings: []Golden_Setting) -> []Variation_Setting {
	result := make([]Variation_Setting, len(settings), context.temp_allocator)
	for setting, i in settings {
		result[i] = variation_setting_from_string(setting.tag, setting.value)
	}
	return result
}

// The advances of `font` at one location, at every size: a hash over the
// glyphs of the font (every `count / 2000`th of a large one) and three past
// its end, then up to 12 glyphs' advances.
golden_metrics :: proc(
	out: ^strings.Builder,
	prefix: string,
	font: ^read_fonts.Font_Ref,
	label: string,
	coords: []Normalized_Coord,
) {
	for ppem in SIZES {
		size := Size(nil)
		if value, ok := ppem.?; ok {
			size = Size(value)
		}
		metrics := font_ref_glyph_metrics(font, size, Location_Ref(coords))
		count := metrics.glyph_count
		hash := FNV_EMPTY
		step := max(count / 2000, 1)
		for glyph := u32(0); glyph < count + 3; {
			if advance, ok := advance_width(&metrics, glyph).?; ok {
				fnv_write_u32(&hash, 1)
				fnv_write_u32(&hash, transmute(u32)advance)
			} else {
				fnv_write_u32(&hash, 0)
			}
			glyph = min(glyph + step, count) if glyph < count else glyph + 1
		}
		fmt.sbprintf(out, "%s\tadvances\t%s\t", prefix, label)
		golden_size(out, ppem)
		fmt.sbprintf(out, "\t%d\t%016x\t", count, u64(hash))
		for i in 0 ..< min(count, 12) {
			glyph := u32(u64(i) * u64(count) / u64(min(count, 12)))
			advance, ok := advance_width(&metrics, glyph).?
			fmt.sbprintf(out, "%d:0x%08x ", glyph, transmute(u32)advance if ok else max(u32))
		}
		strings.write_string(out, "|\n")
	}
}

// Appends the rows of one face.
golden_face :: proc(out: ^strings.Builder, prefix: string, font: ^read_fonts.Font_Ref) {
	charmap := font_ref_charmap(font)
	hash := FNV_EMPTY
	mapped := 0
	for ch, more := u32(0), true; more; ch, more = golden_next_codepoint(ch) {
		glyph, ok := charmap_map(&charmap, ch)
		mapped += int(ok)
		fnv_write_u32(&hash, u32(glyph) if ok else 0)
	}
	fmt.sbprintf(out, "%s\tcharmap\t%d\t%016x\t", prefix, mapped, u64(hash))
	for ch in CHARS {
		if glyph, ok := charmap_map(&charmap, ch); ok {
			fmt.sbprintf(out, "%x:%d ", ch, u32(glyph))
		} else {
			fmt.sbprintf(out, "%x:none ", ch)
		}
	}
	strings.write_string(out, "|\n")

	axes := font_ref_axes(font)
	fmt.sbprintf(out, "%s\taxes\t%d\n", prefix, axis_collection_len(&axes))
	for c in location_settings {
		location := axis_collection_location(&axes, golden_settings(c.settings))
		defer location_destroy(&location)
		fmt.sbprintf(out, "%s\tlocation\t%s\t", prefix, c.label)
		golden_coords(out, location.coords[:])
		strings.write_byte(out, '\n')
	}
	for len_ in ([3]int{0, 1, 9}) {
		c := location_settings[SLICE_SETTINGS]
		location := make([]Normalized_Coord, len_, context.temp_allocator)
		slice.fill(location, Normalized_Coord(123))
		axis_collection_location_to_slice(&axes, golden_settings(c.settings), location)
		fmt.sbprintf(out, "%s\tslice\t%d\t%s\t", prefix, len_, c.label)
		golden_coords(out, location)
		strings.write_byte(out, '\n')
	}

	for index in METRICS_SETTINGS {
		c := location_settings[index]
		location := axis_collection_location(&axes, golden_settings(c.settings))
		defer location_destroy(&location)
		golden_metrics(out, prefix, font, c.label, location.coords[:])
	}
	for c in metrics_coords {
		golden_metrics(out, prefix, font, c.label, c.coords)
	}
}

// Compares the rows of the font `name` in `golden`, the lines that begin with
// `<name>\t`, with `actual`, failing the test at the first that differs. A macOS
// font has one line, `<name>\tsha256:<hex>`: the digest of its rows.
golden_expect_font :: proc(t: ^testing.T, golden: string, name: string, actual: string) {
	prefix := strings.concatenate({name, "\t"}, context.temp_allocator)
	digest_prefix := strings.concatenate({prefix, "sha256:"}, context.temp_allocator)
	want_rest, got_rest := golden, actual
	for {
		want, want_ok := strings.split_lines_iterator(&want_rest)
		for want_ok && !strings.has_prefix(want, prefix) {
			want, want_ok = strings.split_lines_iterator(&want_rest)
		}
		if want_ok && strings.has_prefix(want, digest_prefix) {
			file := strings.concatenate({"skrifa/", name, ".metadata.tsv"}, context.temp_allocator)
			testkit.expect_sha256(t, file, want[len(digest_prefix):], actual)
			return
		}
		got, got_ok := strings.split_lines_iterator(&got_rest)
		if !want_ok && !got_ok {
			return
		}
		if want_ok != got_ok || want != got {
			testing.expectf(
				t,
				false,
				"metadata.tsv:\n  want: %s\n  got:  %s",
				want if want_ok else "<end>",
				got if got_ok else "<end>",
			)
			return
		}
	}
}

// What the oracle reads from the corpus, as `testdata/metadata-11/metadata.tsv`
// records it.
@(test)
port__provider__golden__metadata_matches_skrifa :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden, golden_ok := read_testdata(t, "testdata/metadata-11/metadata.tsv")
	defer delete(golden)
	if !golden_ok {
		return
	}
	for entry in golden_corpus {
		defer free_all(context.temp_allocator)
		data, ok := golden_read(t, entry)
		if !ok {
			continue
		}
		defer delete(data)
		actual := strings.builder_make()
		defer strings.builder_destroy(&actual)
		face_count := u32(1)
		if file, err := read_fonts.file_make(data); err == nil {
			if collection, is_collection := &file.(read_fonts.Collection); is_collection {
				face_count = read_fonts.collection_len(collection)
			}
		}
		for face in 0 ..< face_count {
			prefix := fmt.tprintf("%s\t%d", entry.name, face)
			if font, err := read_fonts.font_ref_from_index(data, face); err == nil {
				golden_face(&actual, prefix, &font)
			} else {
				fmt.sbprintf(&actual, "%s\tno font\n", prefix)
			}
		}
		golden_expect_font(t, string(golden), entry.name, strings.to_string(actual))
	}
}
