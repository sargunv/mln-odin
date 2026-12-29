#+test
#+private file
package mln_third_party_read_fonts

// The `ext_*` procs below build the fonts of these tests as the oracle builds
// them. The golden test dumps the length and FNV-1a 64 of every font, so that
// the two agree.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// ---------------------------------------------------------------------------
// font_test_data::extended's stand-ins
// ---------------------------------------------------------------------------

ext_be16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

ext_be24 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 16), u8(v >> 8), u8(v))
}

ext_be32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

// A table of a font `ext_font` builds: its tag and bytes.
Ext_Table :: struct {
	tag:  [4]u8,
	data: []u8, // Borrowed: valid until the font is built.
}

ext_tag_less :: proc(a, b: [4]u8) -> bool {
	for i in 0 ..< 4 {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

// An sfnt of the given tables, sorted by tag, each padded to four bytes. Free
// it with `delete`.
ext_font :: proc(tables: []Ext_Table) -> []u8 {
	sorted := make([]Ext_Table, len(tables))
	defer delete(sorted)
	copy(sorted, tables)
	// A stable insertion sort.
	for i in 1 ..< len(sorted) {
		for j := i; j > 0 && ext_tag_less(sorted[j].tag, sorted[j - 1].tag); j -= 1 {
			sorted[j], sorted[j - 1] = sorted[j - 1], sorted[j]
		}
	}
	b: [dynamic]u8
	ext_be32(&b, 0x0001_0000)
	ext_be16(&b, u16(len(sorted)))
	ext_be16(&b, 0)
	ext_be16(&b, 0)
	ext_be16(&b, 0)
	offset := 12 + 16 * len(sorted)
	for table in sorted {
		append(&b, table.tag[0], table.tag[1], table.tag[2], table.tag[3])
		ext_be32(&b, 0)
		ext_be32(&b, u32(offset))
		ext_be32(&b, u32(len(table.data)))
		offset += (len(table.data) + 3) / 4 * 4
	}
	for table in sorted {
		append(&b, ..table.data)
		for len(b) % 4 != 0 {
			append(&b, 0)
		}
	}
	return b[:]
}

// MAXP (version 1.0, a 24-bit glyph count) when `extended`, else maxp version
// 0.5. Free it with `delete`.
ext_maxp :: proc(num_glyphs: u32, extended: bool) -> []u8 {
	b: [dynamic]u8
	if extended {
		ext_be32(&b, 0x0001_0000)
		ext_be24(&b, num_glyphs)
	} else {
		ext_be32(&b, 0x0000_5000)
		ext_be16(&b, u16(num_glyphs))
	}
	return b[:]
}

// HHEA or VHEA (a 32-bit long-metric count) when `extended`, else hhea or vhea;
// vertical headers are version 1.1. Free it with `delete`.
ext_metric_header :: proc(count: u32, extended, vertical: bool) -> []u8 {
	b: [dynamic]u8
	ext_be32(&b, 0x0001_1000 if vertical else 0x0001_0000)
	for v in ([10]i16{800, -200, 0, 1300, 0, 0, 1200, 1, 0, 0}) {
		ext_be16(&b, u16(v))
	}
	for _ in 0 ..< 4 {
		ext_be16(&b, 0)
	}
	ext_be16(&b, 0)
	if extended {
		ext_be32(&b, count)
	} else {
		ext_be16(&b, u16(count))
	}
	return b[:]
}

// `long` long metrics, the `i`th advancing `advance + i % 100` with side
// bearing `-(i % 300)`, then `bearings` bare side bearings, the `j`th `-(10 +
// j)`. Free it with `delete`.
ext_metric_data :: proc(long: u32, bearings: u32, advance: u16) -> []u8 {
	b: [dynamic]u8
	for i in 0 ..< long {
		ext_be16(&b, advance + u16(i % 100))
		ext_be16(&b, u16(-i16(i % 300)))
	}
	for j in 0 ..< bearings {
		ext_be16(&b, u16(-(10 + i16(j))))
	}
	return b[:]
}

// A head table with `index_to_loc_format` long (1) or short (0). Free it
// with `delete`.
ext_head :: proc(long_loca: bool) -> []u8 {
	h := make([dynamic]u8, 54)
	h[0], h[1], h[2], h[3] = 0x00, 0x01, 0x00, 0x00
	h[12], h[13], h[14], h[15] = 0x5F, 0x0F, 0x3C, 0xF5
	h[18], h[19] = u8(1000 >> 8), u8(1000 & 0xFF)
	h[51] = 1 if long_loca else 0
	return h[:]
}

// The glyph and location tables of `glyphs` (empty for an empty glyph),
// each glyph padded to four bytes. Free both with `delete`.
ext_glyf_loca :: proc(glyphs: [][]u8, long_loca: bool) -> (glyf, loca: []u8) {
	glyf_list: [dynamic]u8
	loca_list: [dynamic]u8
	for i in 0 ..= len(glyphs) {
		if long_loca {
			ext_be32(&loca_list, u32(len(glyf_list)))
		} else {
			ext_be16(&loca_list, u16(len(glyf_list) / 2))
		}
		if i < len(glyphs) {
			append(&glyf_list, ..glyphs[i])
			for len(glyf_list) % 4 != 0 {
				append(&glyf_list, 0)
			}
		}
	}
	return glyf_list[:], loca_list[:]
}

// A one-contour triangle with word coordinates. Free it with `delete`.
ext_triangle :: proc() -> []u8 {
	b: [dynamic]u8
	ext_be16(&b, 1)
	for v in ([4]u16{0, 0, 100, 100}) {
		ext_be16(&b, v)
	}
	ext_be16(&b, 2)
	ext_be16(&b, 0)
	append(&b, 0x01, 0x01, 0x01)
	for v in ([3]i16{0, 100, -50}) {
		ext_be16(&b, u16(v))
	}
	for v in ([3]i16{0, 0, 100}) {
		ext_be16(&b, u16(v))
	}
	return b[:]
}

// A composite of one component, `gid`, with word offsets and a 24-bit
// glyph id, without instructions. Free it with `delete`.
ext_composite :: proc(gid: u32) -> []u8 {
	b: [dynamic]u8
	ext_be16(&b, 0xFFFF)
	for v in ([4]u16{0, 0, 100, 100}) {
		ext_be16(&b, v)
	}
	// ARG_1_AND_2_ARE_WORDS | ARGS_ARE_XY_VALUES | GID_IS_24_BIT
	ext_be16(&b, 0x0001 | 0x0002 | 0x2000)
	ext_be24(&b, gid)
	ext_be16(&b, 0)
	ext_be16(&b, 0)
	return b[:]
}

// The tables a stand-in is built from, owning their bytes.
Ext_Owned_Table :: struct {
	tag:  [4]u8,
	data: []u8, // Owned, from the default allocator.
}

// Builds the font of `tables` and frees them. Free the font with `delete`.
ext_font_owned :: proc(tables: ^[dynamic]Ext_Owned_Table) -> []u8 {
	refs := make([]Ext_Table, len(tables))
	defer delete(refs)
	for table, i in tables {
		refs[i] = Ext_Table{table.tag, table.data[:]}
	}
	font := ext_font(refs)
	for table in tables {
		delete(table.data, context.allocator)
	}
	delete(tables^)
	tables^ = nil
	return font
}

// Metrics from the extended tables (`extended`: 70002 glyphs, 70000 long
// metrics) and/or the original ones (`legacy`: 3 glyphs, 2 long metrics), with
// an outline table of the given tag (and its location table) or none. Free it
// with `delete`.
ext_metrics_font :: proc(extended, legacy: bool, outline: Maybe([4]u8)) -> []u8 {
	tables: [dynamic]Ext_Owned_Table
	if extended {
		append(&tables, Ext_Owned_Table{{'M', 'A', 'X', 'P'}, ext_maxp(70002, true)})
		append(&tables, Ext_Owned_Table{{'H', 'H', 'E', 'A'}, ext_metric_header(70000, true, false)})
		append(&tables, Ext_Owned_Table{{'H', 'M', 'T', 'X'}, ext_metric_data(70000, 2, 1000)})
		append(&tables, Ext_Owned_Table{{'V', 'H', 'E', 'A'}, ext_metric_header(70000, true, true)})
		append(&tables, Ext_Owned_Table{{'V', 'M', 'T', 'X'}, ext_metric_data(70000, 2, 1200)})
	}
	if legacy {
		append(&tables, Ext_Owned_Table{{'m', 'a', 'x', 'p'}, ext_maxp(3, false)})
		append(&tables, Ext_Owned_Table{{'h', 'h', 'e', 'a'}, ext_metric_header(2, false, false)})
		append(&tables, Ext_Owned_Table{{'h', 'm', 't', 'x'}, ext_metric_data(2, 1, 500)})
		append(&tables, Ext_Owned_Table{{'v', 'h', 'e', 'a'}, ext_metric_header(2, false, true)})
		append(&tables, Ext_Owned_Table{{'v', 'm', 't', 'x'}, ext_metric_data(2, 1, 600)})
	}
	if tag, ok := outline.?; ok {
		triangle := ext_triangle()
		defer delete(triangle, context.allocator)
		glyf, loca := ext_glyf_loca({triangle}, true)
		loca_tag := [4]u8{'L', 'O', 'C', 'A'} if tag == {'G', 'L', 'Y', 'F'} else [4]u8{'l', 'o', 'c', 'a'}
		append(&tables, Ext_Owned_Table{{'h', 'e', 'a', 'd'}, ext_head(true)})
		append(&tables, Ext_Owned_Table{tag, glyf})
		append(&tables, Ext_Owned_Table{loca_tag, loca})
	}
	return ext_font_owned(&tables)
}

// GLYF/LOCA (`glyf_extended`: 65537 glyphs; glyph 1 is a composite of glyph
// 65536, a triangle) and/or glyf/loca (`legacy`: an empty glyph and a
// triangle), the location format `long_loca` in head, and one long metric in
// HHEA/HMTX (`extended_metrics`) or hhea/hmtx. Free it with `delete`.
ext_outlines_font :: proc(glyf_extended, legacy, extended_metrics, long_loca: bool) -> []u8 {
	tables: [dynamic]Ext_Owned_Table
	append(&tables, Ext_Owned_Table{{'h', 'e', 'a', 'd'}, ext_head(long_loca)})
	if glyf_extended {
		glyphs := make([][]u8, 65537)
		defer delete(glyphs)
		composite := ext_composite(65536)
		defer delete(composite, context.allocator)
		triangle := ext_triangle()
		defer delete(triangle, context.allocator)
		glyphs[1] = composite
		glyphs[65536] = triangle
		glyf, loca := ext_glyf_loca(glyphs, long_loca)
		append(&tables, Ext_Owned_Table{{'G', 'L', 'Y', 'F'}, glyf})
		append(&tables, Ext_Owned_Table{{'L', 'O', 'C', 'A'}, loca})
		append(&tables, Ext_Owned_Table{{'M', 'A', 'X', 'P'}, ext_maxp(65537, true)})
	}
	if legacy {
		triangle := ext_triangle()
		defer delete(triangle, context.allocator)
		glyf, loca := ext_glyf_loca({nil, triangle}, long_loca)
		append(&tables, Ext_Owned_Table{{'g', 'l', 'y', 'f'}, glyf})
		append(&tables, Ext_Owned_Table{{'l', 'o', 'c', 'a'}, loca})
		append(&tables, Ext_Owned_Table{{'m', 'a', 'x', 'p'}, ext_maxp(2, false)})
	}
	if extended_metrics {
		append(&tables, Ext_Owned_Table{{'H', 'H', 'E', 'A'}, ext_metric_header(1, true, false)})
		append(&tables, Ext_Owned_Table{{'H', 'M', 'T', 'X'}, ext_metric_data(1, 0, 1000)})
	} else {
		append(&tables, Ext_Owned_Table{{'h', 'h', 'e', 'a'}, ext_metric_header(1, false, false)})
		append(&tables, Ext_Owned_Table{{'h', 'm', 't', 'x'}, ext_metric_data(1, 0, 1000)})
	}
	return ext_font_owned(&tables)
}

expect_some :: proc(t: ^testing.T, value: $T, ok: bool, want: T, loc := #caller_location) {
	testing.expectf(t, ok, "expected Some(%v), got None", want, loc = loc)
	testing.expect_value(t, value, want, loc = loc)
}

expect_none :: proc(t: ^testing.T, value: $T, ok: bool, loc := #caller_location) {
	testing.expectf(t, !ok, "expected None, got Some(%v)", value, loc = loc)
}

// The font in `data`; fails the test when it does not read.
new_font :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (font: Font_Ref, ok: bool) {
	err: Read_Error
	font, err = font_ref_make(data)
	return font, testing.expectf(t, err == nil, "FontRef::new: %v", err, loc = loc)
}

@(test)
port__table_provider__tests__extended_metrics_are_selected_independently_of_outlines :: proc(t: ^testing.T) {
	testkit.begin(t)
	outlines := [3]Maybe([4]u8){nil, [4]u8{'g', 'l', 'y', 'f'}, [4]u8{'G', 'L', 'Y', 'F'}}
	for outline in outlines {
		for pair in ([3][2]bool{{true, false}, {true, true}, {false, true}}) {
			extended, legacy := pair[0], pair[1]
			data := ext_metrics_font(extended, legacy, outline)
			defer delete(data, context.allocator)
			font := new_font(t, data) or_continue
			expected_count: u32 = 70002 if extended else 3
			long_count: u32 = 70000 if extended else 2
			maxp, maxp_err := table_provider_selected_maxp(&font)
			testing.expect(t, maxp_err == nil)
			testing.expect_value(t, selected_maxp_num_glyphs(&maxp), expected_count)
			hhea, hhea_err := table_provider_selected_hhea(&font)
			testing.expect(t, hhea_err == nil)
			testing.expect_value(t, selected_hhea_number_of_h_metrics(&hhea), long_count)
			vhea, vhea_err := table_provider_selected_vhea(&font)
			testing.expect(t, vhea_err == nil)
			testing.expect_value(t, selected_vhea_number_of_long_ver_metrics(&vhea), long_count)
			horizontal, horizontal_err := table_provider_h_glyph_metric_records(&font)
			testing.expect(t, horizontal_err == nil)
			vertical, vertical_err := table_provider_v_glyph_metric_records(&font)
			testing.expect(t, vertical_err == nil)
			testing.expect_value(t, u32(len(horizontal.metrics)), long_count)
			testing.expect_value(t, u32(len(vertical.metrics)), long_count)
			testing.expect_value(t, len(horizontal.bearings), 2 if extended else 1)
			{
				v, ok := glyph_metric_records_advance(&horizontal, font_types.Glyph_Id(0))
				expect_some(t, v, ok, u16(1000 if extended else 500))
			}
			{
				v, ok := glyph_metric_records_advance(&vertical, font_types.Glyph_Id(0))
				expect_some(t, v, ok, u16(1200 if extended else 600))
			}
			if extended {
				for gid in ([3]u32{65535, 65536, 69999}) {
					advance, advance_ok := glyph_metric_records_advance(&horizontal, font_types.Glyph_Id(gid))
					expect_some(t, advance, advance_ok, 1000 + u16(gid % 100))
					bearing, bearing_ok := glyph_metric_records_side_bearing(&horizontal, font_types.Glyph_Id(gid))
					expect_some(t, bearing, bearing_ok, -i16(gid % 300))
				}
				for gid in ([2]u32{70000, 70001}) {
					h_advance, h_ok := glyph_metric_records_advance(&horizontal, font_types.Glyph_Id(gid))
					expect_some(t, h_advance, h_ok, 1099)
					v_advance, v_ok := glyph_metric_records_advance(&vertical, font_types.Glyph_Id(gid))
					expect_some(t, v_advance, v_ok, 1299)
					bearing, bearing_ok := glyph_metric_records_side_bearing(&horizontal, font_types.Glyph_Id(gid))
					expect_some(t, bearing, bearing_ok, -(10 + i16(gid - 70000)))
				}
				bearing, bearing_ok := glyph_metric_records_side_bearing(&horizontal, font_types.Glyph_Id(70002))
				expect_none(t, bearing, bearing_ok)
			}
		}
	}
}

@(test)
port__table_provider__tests__extended_glyph_count_does_not_require_extended_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	profile := ext_maxp(70002, true)
	defer delete(profile, context.allocator)
	header := ext_metric_header(2, false, false)
	defer delete(header, context.allocator)
	records := ext_metric_data(2, 1, 500)
	defer delete(records, context.allocator)
	data := ext_font(
		{{{'M', 'A', 'X', 'P'}, profile}, {{'h', 'h', 'e', 'a'}, header}, {{'h', 'm', 't', 'x'}, records}},
	)
	defer delete(data, context.allocator)
	font, font_ok := new_font(t, data)
	if !font_ok {
		return
	}
	maxp, maxp_err := table_provider_selected_maxp(&font)
	testing.expect(t, maxp_err == nil)
	testing.expect_value(t, selected_maxp_num_glyphs(&maxp), 70002)
	metrics, metrics_err := table_provider_h_glyph_metric_records(&font)
	testing.expect(t, metrics_err == nil)
	testing.expect_value(t, len(metrics.metrics), 2)
	advance, advance_ok := glyph_metric_records_advance(&metrics, font_types.Glyph_Id(2))
	expect_some(t, advance, advance_ok, 501)
	bearing, bearing_ok := glyph_metric_records_side_bearing(&metrics, font_types.Glyph_Id(2))
	expect_some(t, bearing, bearing_ok, -10)
}

@(test)
port__table_provider__tests__malformed_extended_tables_do_not_fall_back_to_legacy :: proc(t: ^testing.T) {
	testkit.begin(t)
	profile := ext_maxp(3, false)
	defer delete(profile, context.allocator)
	header := ext_metric_header(2, false, false)
	defer delete(header, context.allocator)
	records := ext_metric_data(2, 1, 500)
	defer delete(records, context.allocator)
	short := [2]u8{0, 0}
	data := ext_font(
		{
			{{'M', 'A', 'X', 'P'}, short[:]},
			{{'m', 'a', 'x', 'p'}, profile},
			{{'H', 'H', 'E', 'A'}, short[:]},
			{{'h', 'h', 'e', 'a'}, header},
			{{'h', 'm', 't', 'x'}, records},
		},
	)
	defer delete(data, context.allocator)
	font_ref, font_ref_ok := new_font(t, data)
	if !font_ref_ok {
		return
	}
	_, maxp_err := table_provider_selected_maxp(&font_ref)
	testing.expect(t, maxp_err != nil)
	_, hhea_err := table_provider_selected_hhea(&font_ref)
	testing.expect(t, hhea_err != nil)
	// Metrics selection is independent of the malformed uppercase header
	// when there is no HMTX table to use it.
	metrics, metrics_err := table_provider_h_glyph_metric_records(&font_ref)
	testing.expect(t, metrics_err == nil)
	advance, advance_ok := glyph_metric_records_advance(&metrics, font_types.Glyph_Id(0))
	expect_some(t, advance, advance_ok, 500)
	data2 := ext_font(
		{{{'H', 'M', 'T', 'X'}, records}, {{'h', 'h', 'e', 'a'}, header}, {{'h', 'm', 't', 'x'}, records}},
	)
	defer delete(data2, context.allocator)
	font_ref2, font_ref2_ok := new_font(t, data2)
	if !font_ref2_ok {
		return
	}
	_, metrics2_err := table_provider_h_glyph_metric_records(&font_ref2)
	testing.expect(t, metrics2_err != nil)
}

@(test)
port__table_provider__tests__extended_metrics_with_truncated_or_extreme_counts :: proc(t: ^testing.T) {
	testkit.begin(t)
	records := ext_metric_data(2, 1, 500)
	defer delete(records, context.allocator)
	for count in ([3]u32{0, 3, max(u32)}) {
		horizontal := ext_metric_header(count, true, false)
		defer delete(horizontal, context.allocator)
		vertical := ext_metric_header(count, true, true)
		defer delete(vertical, context.allocator)
		data := ext_font(
			{
				{{'H', 'H', 'E', 'A'}, horizontal},
				{{'H', 'M', 'T', 'X'}, records},
				{{'V', 'H', 'E', 'A'}, vertical},
				{{'V', 'M', 'T', 'X'}, records},
			},
		)
		defer delete(data, context.allocator)
		font := new_font(t, data) or_continue
		// Like the legacy readers, truncated long-metric arrays read as
		// empty rather than exposing a partial record array.
		h_metrics, h_err := table_provider_h_glyph_metric_records(&font)
		testing.expect(t, h_err == nil)
		v_metrics, v_err := table_provider_v_glyph_metric_records(&font)
		testing.expect(t, v_err == nil)
		all := [2]Glyph_Metric_Records{h_metrics, v_metrics}
		for &metrics in all {
			testing.expect(t, len(metrics.metrics) == 0)
			first, first_ok := glyph_metric_records_advance(&metrics, font_types.Glyph_Id(0))
			expect_none(t, first, first_ok)
			last, last_ok := glyph_metric_records_advance(&metrics, font_types.Glyph_Id(max(u32)))
			expect_none(t, last, last_ok)
			if count != 0 {
				testing.expect(t, len(metrics.bearings) == 0)
				bearing, bearing_ok := glyph_metric_records_side_bearing(&metrics, font_types.Glyph_Id(0))
				expect_none(t, bearing, bearing_ok)
			}
		}
	}
}

@(test)
port__table_provider__tests__extended_outline_tables_are_selected_as_a_pair :: proc(t: ^testing.T) {
	testkit.begin(t)
	for long_loca in ([2]bool{false, true}) {
		for legacy in ([2]bool{false, true}) {
			for extended_metrics in ([2]bool{false, true}) {
				data := ext_outlines_font(true, legacy, extended_metrics, long_loca)
				defer delete(data, context.allocator)
				font := new_font(t, data) or_continue
				glyf, loca, err := table_provider_selected_glyf_loca(&font, nil)
				if !testing.expect(t, err == nil) {
					continue
				}
				testing.expect_value(t, loca_len(&loca), 65537)
				found, found_ok := loca_get(&loca, font_types.Glyph_Id(1), &glyf)
				if !testing.expect(t, found_ok) {
					continue
				}
				glyph, glyph_ok := loca_glyph_into_glyph(found).?
				if !testing.expect(t, glyph_ok) {
					continue
				}
				composite, is_composite := glyph.(Composite_Glyph)
				if !testing.expect(t, is_composite, "expected composite") {
					continue
				}
				components := composite_glyph_components(&composite)
				component, component_ok := composite_glyph_components_next(&components)
				testing.expect(t, component_ok)
				testing.expect_value(t, component.glyph, font_types.Glyph_Id(65536))
				glyphs_and_flags := composite_glyph_component_glyphs_and_flags(&composite)
				first_glyph, _, first_ok := composite_glyph_component_glyphs_and_flags_next(&glyphs_and_flags)
				testing.expect(t, first_ok)
				testing.expect_value(t, first_glyph, font_types.Glyph_Id(65536))
				count, instructions := composite_glyph_count_and_instructions(&composite)
				testing.expect_value(t, count, 1)
				testing.expect(t, instructions == nil)
				target, target_ok := loca_get(&loca, font_types.Glyph_Id(65536), &glyf)
				testing.expect(t, target_ok && loca_glyph_glyph(&target) != nil)
				_, past_ok := loca_get(&loca, font_types.Glyph_Id(65537), &glyf)
				testing.expect(t, !past_ok)
			}
		}
	}
}

@(test)
port__table_provider__tests__extended_outline_pair_does_not_use_legacy_locations :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := ext_outlines_font(true, true, true, true)
	defer delete(data, context.allocator)
	source, source_ok := new_font(t, data)
	if !source_ok {
		return
	}
	tables: [dynamic]Ext_Table
	defer delete(tables)
	for record in table_directory_table_records(&source.table_directory) {
		if table_record_tag(record) == (font_types.Tag{'L', 'O', 'C', 'A'}) {
			continue
		}
		table_data, found := font_ref_table_data(&source, table_record_tag(record))
		testing.expect(t, found)
		append(&tables, Ext_Table{([4]u8)(table_record_tag(record)), table_data.bytes})
	}
	data2 := ext_font(tables[:])
	defer delete(data2, context.allocator)
	source2, source2_ok := new_font(t, data2)
	if !source2_ok {
		return
	}
	_, _, selected_err := table_provider_selected_glyf_loca(&source2, nil)
	missing, is_missing := selected_err.(Read_Error_Table_Is_Missing)
	testing.expect(t, is_missing && font_types.Tag(missing) == font_types.Tag{'L', 'O', 'C', 'A'})
	_, glyf_err := table_provider_glyf(&source2)
	testing.expect(t, glyf_err == nil)
	_, loca_err := table_provider_loca(&source2, nil)
	testing.expect(t, loca_err == nil)
	one_byte := [1]u8{0}
	append(&tables, Ext_Table{{'L', 'O', 'C', 'A'}, one_byte[:]})
	data3 := ext_font(tables[:])
	defer delete(data3, context.allocator)
	source3, source3_ok := new_font(t, data3)
	if !source3_ok {
		return
	}
	_, _, bad_err := table_provider_selected_glyf_loca(&source3, nil)
	testing.expect(t, bad_err != nil)
}

// serve some dummy versions of the tables used to compute hmtx. The only
// fields that matter are maxp::num_glyphs and hhea::number_of_h_metrics,
// everything else is zero'd out
Dummy_Provider :: struct {}

bug_105_maxp := [?]u8 {
	0,
	0,
	0x50,
	0, // version 0.5
	0,
	3, // num_glyphs = 3
}

bug_105_hhea := [?]u8 {
	0,
	1,
	0,
	0, // version 1.0
	0,
	0,
	0,
	0, // ascender/descender
	0,
	0,
	0,
	0, // line gap/advance width
	0,
	0,
	0,
	0, // min left/right side bearing
	0,
	0,
	0,
	0, // x_max, caret_slope_rise
	0,
	0,
	0,
	0, // caret_slope_run, caret_offset
	0,
	0,
	0,
	0, // reserved1/2
	0,
	0,
	0,
	0, // reserved 3/4
	0,
	0,
	0,
	1, // metric format, number_of_h_metrics
}

bug_105_hmtx := [?]u8 {
	0,
	4,
	0,
	6, // LongHorMetric: 4, 6
	0,
	30,
	0,
	111, // two lsb entries
}

// impl(TableProvider)
@(private = "package")
dummy_provider_data_for_tag :: proc(self: ^Dummy_Provider, tag: font_types.Tag) -> (data: Font_Data, ok: bool) {
	if tag == (font_types.Tag{'m', 'a', 'x', 'p'}) {
		return Font_Data{bug_105_maxp[:]}, true
	}
	if tag == (font_types.Tag{'h', 'h', 'e', 'a'}) {
		return Font_Data{bug_105_hhea[:]}, true
	}
	if tag == (font_types.Tag{'h', 'm', 't', 'x'}) {
		return Font_Data{bug_105_hmtx[:]}, true
	}
	return {}, false
}

// https://github.com/googlefonts/fontations/issues/105
@(test)
port__table_provider__tests__bug_105 :: proc(t: ^testing.T) {
	testkit.begin(t)
	provider: Dummy_Provider
	hhea, hhea_err := table_provider_hhea(&provider)
	testing.expect(t, hhea_err == nil)
	number_of_h_metrics := hhea_number_of_h_metrics(&hhea)
	maxp, maxp_err := table_provider_maxp(&provider)
	testing.expect(t, maxp_err == nil)
	num_glyphs := maxp_num_glyphs(&maxp)
	hmtx, hmtx_err := table_provider_hmtx(&provider)
	testing.expect(t, hmtx_err == nil)

	testing.expect_value(t, number_of_h_metrics, 1)
	testing.expect_value(t, num_glyphs, 3)
	testing.expect_value(t, len(hmtx_h_metrics(&hmtx)), 1)
	testing.expect_value(t, len(hmtx_left_side_bearings(&hmtx)), 2)
}

// ---------------------------------------------------------------------------
// The golden test
// ---------------------------------------------------------------------------

// Fonts that other oracles wrote under `testdata/`, dumped after the
// corpus (the oracle's `other_fonts`).
other_fonts := [?]string {
	"metrics-tables-01/synth-metrics-a.ttf",
	"metrics-tables-01/synth-metrics-b.ttf",
	"glyf-outline-01/standin-glyf-components.ttf",
	"glyf-outline-01/standin-vazirmatn-var.ttf",
	"glyf-outline-01/standin-cousine-hint-subset.ttf",
	"glyf-outline-01/standin-outlines-extended.ttf",
	"glyf-outline-01/standin-outlines-extended-metrics.ttf",
	"axis-tables-01/synth-axes-a.ttf",
	"axis-tables-01/synth-axes-b.ttf",
	"axis-tables-01/synth-axes-c.ttf",
	"axis-tables-01/standin-cff2-vvar.ttf",
	"axis-tables-01/standin-cvar.ttf",
	"bitmap-01/fonts/standin-cbdt.ttf",
	"bitmap-01/fonts/standin-embedded-bitmaps.ttf",
	"bitmap-01/fonts/synth-bitmaps.ttf",
	"cff-02/NotoSansJP-Regular.subset.otf",
	"cff-02/NotoSansJP-VF.subset.otf",
	"cmap-01/synth-cmap-dmap.ttf",
	"cmap-01/standin-vorg.ttf",
	"colr-01/colr_1.ttf",
	"varc-01/synth-varc-cjk.ttf",
	"aat-02/standin-morx-one.ttf",
}

// The edge-case fonts the oracle writes to `testdata/provider-01/`.
synth_fonts := [?]string {
	"synth-provider-malformed.ttf",
	"synth-provider-orphans.ttf",
	"synth-provider-extended.ttf",
	"synth-provider-glyf-no-loca.ttf",
	"synth-provider-loca-no-glyf.ttf",
}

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

fnv1a64 :: proc(bytes_: []u8) -> u64 {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for b in bytes_ {
		h ~= u64(b)
		h *= 0x0000_0100_0000_01b3
	}
	return h
}

bytes_text :: proc(b: []u8) -> string {
	return fmt.tprintf("len %d fnv %016x", len(b), fnv1a64(b))
}

err_line :: proc(d: ^Golden_Dump, label: string, err: Read_Error) {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	golden_line(d, "%s err %s", label, strings.to_string(b))
}

// A table whose summary is its offset data.
table_line :: proc(d: ^Golden_Dump, label: string, value: $T, err: Read_Error) {
	if err != nil {
		err_line(d, label, err)
		return
	}
	golden_line(d, "%s ok %s", label, bytes_text(value.data.data))
}

opt_text :: proc(value: $T, ok: bool) -> string {
	return fmt.tprintf("%v", value) if ok else "-"
}

loca_text :: proc(l: ^Loca) -> string {
	kind := "Long"
	if _, short := l.([]font_types.Big_Endian(u16)); short {
		kind = "Short"
	}
	return fmt.tprintf("%s len %d", kind, loca_len(l))
}

GIDS :: [8]u32{0, 1, 2, 65535, 65536, 70000, 70001, 70002}

records_line :: proc(d: ^Golden_Dump, label: string, r: Glyph_Metric_Records, err: Read_Error) {
	if err != nil {
		err_line(d, label, err)
		return
	}
	r := r
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "long %d side %d", len(r.metrics), len(r.bearings))
	for gid in GIDS {
		g := font_types.Glyph_Id(gid)
		advance, advance_ok := glyph_metric_records_advance(&r, g)
		bearing, bearing_ok := glyph_metric_records_side_bearing(&r, g)
		fmt.sbprintf(&b, " %d:%s/%s", gid, opt_text(advance, advance_ok), opt_text(bearing, bearing_ok))
	}
	golden_line(d, "%s ok %s", label, strings.to_string(b))
}

IS_LONG_CASES :: [3]Maybe(bool){nil, false, true}
IS_LONG_LABELS :: [3]string{"None", "false", "true"}

// Every accessor of `p`, in the oracle's order.
dump_provider :: proc(d: ^Golden_Dump, p: ^$P) {
	{
		v, e := table_provider_head(p)
		table_line(d, "head", v, e)
	}
	{
		v, e := table_provider_name(p)
		table_line(d, "name", v, e)
	}
	{
		v, e := table_provider_hhea(p)
		table_line(d, "hhea", v, e)
	}
	{
		v, e := table_provider_vhea(p)
		table_line(d, "vhea", v, e)
	}
	{
		v, e := table_provider_hhea_extended(p)
		table_line(d, "hhea_extended", v, e)
	}
	if s, e := table_provider_selected_hhea(p); e != nil {
		err_line(d, "selected_hhea", e)
	} else {
		_, extended := s.(Hhea_Extended)
		golden_line(
			d,
			"selected_hhea ok %s number_of_h_metrics %d",
			"Extended" if extended else "Original",
			selected_hhea_number_of_h_metrics(&s),
		)
	}
	{
		v, e := table_provider_vhea_extended(p)
		table_line(d, "vhea_extended", v, e)
	}
	if s, e := table_provider_selected_vhea(p); e != nil {
		err_line(d, "selected_vhea", e)
	} else {
		_, extended := s.(Vhea_Extended)
		golden_line(
			d,
			"selected_vhea ok %s number_of_long_ver_metrics %d",
			"Extended" if extended else "Original",
			selected_vhea_number_of_long_ver_metrics(&s),
		)
	}
	if v, e := table_provider_hmtx(p); e != nil {
		err_line(d, "hmtx", e)
	} else {
		golden_line(
			d,
			"hmtx ok h_metrics %d left_side_bearings %d %s",
			len(hmtx_h_metrics(&v)),
			len(hmtx_left_side_bearings(&v)),
			bytes_text(v.data.data),
		)
	}
	if v, e := table_provider_hmtx_extended(p); e != nil {
		err_line(d, "hmtx_extended", e)
	} else {
		golden_line(
			d,
			"hmtx_extended ok h_metrics %d left_side_bearings %d %s",
			len(hmtx_extended_h_metrics(&v)),
			len(hmtx_extended_left_side_bearings(&v)),
			bytes_text(v.data.data),
		)
	}
	{
		v, e := table_provider_h_glyph_metric_records(p)
		records_line(d, "h_glyph_metric_records", v, e)
	}
	{
		v, e := table_provider_hdmx(p)
		table_line(d, "hdmx", v, e)
	}
	if v, e := table_provider_vmtx(p); e != nil {
		err_line(d, "vmtx", e)
	} else {
		golden_line(
			d,
			"vmtx ok v_metrics %d top_side_bearings %d %s",
			len(vmtx_v_metrics(&v)),
			len(vmtx_top_side_bearings(&v)),
			bytes_text(v.data.data),
		)
	}
	if v, e := table_provider_vmtx_extended(p); e != nil {
		err_line(d, "vmtx_extended", e)
	} else {
		golden_line(
			d,
			"vmtx_extended ok v_metrics %d top_side_bearings %d %s",
			len(vmtx_extended_v_metrics(&v)),
			len(vmtx_extended_top_side_bearings(&v)),
			bytes_text(v.data.data),
		)
	}
	{
		v, e := table_provider_v_glyph_metric_records(p)
		records_line(d, "v_glyph_metric_records", v, e)
	}
	{
		v, e := table_provider_vorg(p)
		table_line(d, "vorg", v, e)
	}
	{
		v, e := table_provider_fvar(p)
		table_line(d, "fvar", v, e)
	}
	{
		v, e := table_provider_avar(p)
		table_line(d, "avar", v, e)
	}
	{
		v, e := table_provider_hvar(p)
		table_line(d, "hvar", v, e)
	}
	{
		v, e := table_provider_vvar(p)
		table_line(d, "vvar", v, e)
	}
	{
		v, e := table_provider_mvar(p)
		table_line(d, "mvar", v, e)
	}
	if v, e := table_provider_maxp(p); e != nil {
		err_line(d, "maxp", e)
	} else {
		golden_line(d, "maxp ok num_glyphs %d", maxp_num_glyphs(&v))
	}
	if v, e := table_provider_maxp_extended(p); e != nil {
		err_line(d, "maxp_extended", e)
	} else {
		golden_line(d, "maxp_extended ok num_glyphs %d", font_types.uint24_to_u32(maxp_extended_num_glyphs(&v)))
	}
	if s, e := table_provider_selected_maxp(p); e != nil {
		err_line(d, "selected_maxp", e)
	} else {
		_, extended := s.(Maxp_Extended)
		golden_line(
			d,
			"selected_maxp ok %s num_glyphs %d",
			"Extended" if extended else "Original",
			selected_maxp_num_glyphs(&s),
		)
	}
	{
		v, e := table_provider_os2(p)
		table_line(d, "os2", v, e)
	}
	{
		v, e := table_provider_post(p)
		table_line(d, "post", v, e)
	}
	{
		v, e := table_provider_gasp(p)
		table_line(d, "gasp", v, e)
	}
	cases := IS_LONG_CASES
	labels := IS_LONG_LABELS
	for is_long, i in cases {
		label := fmt.tprintf("loca %s", labels[i])
		if l, e := table_provider_loca(p, is_long); e != nil {
			err_line(d, label, e)
		} else {
			golden_line(d, "%s ok %s", label, loca_text(&l))
		}
	}
	{
		v, e := table_provider_glyf(p)
		table_line(d, "glyf", v, e)
	}
	{
		v, e := table_provider_glyf_extended(p)
		table_line(d, "glyf_extended", v, e)
	}
	for is_long, i in cases {
		label := fmt.tprintf("loca_extended %s", labels[i])
		if l, e := table_provider_loca_extended(p, is_long); e != nil {
			err_line(d, label, e)
		} else {
			golden_line(d, "%s ok %s", label, loca_text(&l))
		}
	}
	for is_long, i in cases {
		label := fmt.tprintf("selected_glyf_loca %s", labels[i])
		if g, l, e := table_provider_selected_glyf_loca(p, is_long); e != nil {
			err_line(d, label, e)
		} else {
			glyph := "-"
			if found, ok := loca_get(&l, font_types.Glyph_Id(1), &g); ok {
				if outline, has_outline := loca_glyph_into_glyph(found).?; has_outline {
					switch _ in outline {
					case Simple_Glyph:
						glyph = "simple"
					case Composite_Glyph:
						glyph = "composite"
					}
				}
			}
			golden_line(d, "%s ok glyf %s loca %s glyph1 %s", label, bytes_text(g.data.data), loca_text(&l), glyph)
		}
	}
	{
		v, e := table_provider_gvar(p)
		table_line(d, "gvar", v, e)
	}
	{
		v, e := table_provider_gvar_extended(p)
		table_line(d, "gvar_extended", v, e)
	}
	if s, e := table_provider_selected_gvar(p); e != nil {
		err_line(d, "selected_gvar", e)
	} else {
		_, extended := s.(Gvar_Extended)
		golden_line(
			d,
			"selected_gvar ok %s glyph_count %d %s",
			"Extended" if extended else "Original",
			selected_gvar_glyph_count(&s),
			bytes_text(selected_gvar_offset_data(&s).bytes),
		)
	}
	if v, e := table_provider_cvt(p); e != nil {
		err_line(d, "cvt", e)
	} else {
		b := strings.builder_make(context.temp_allocator)
		for x, i in v[:min(len(v), 4)] {
			if i > 0 {
				strings.write_byte(&b, ' ')
			}
			fmt.sbprintf(&b, "%d", font_types.big_endian_get(x))
		}
		golden_line(d, "cvt ok count %d first [%s]", len(v), strings.to_string(b))
	}
	if v, e := table_provider_fpgm(p); e != nil {
		err_line(d, "fpgm", e)
	} else {
		golden_line(d, "fpgm ok %s", bytes_text(v))
	}
	if v, e := table_provider_prep(p); e != nil {
		err_line(d, "prep", e)
	} else {
		golden_line(d, "prep ok %s", bytes_text(v))
	}
	{
		v, e := table_provider_cvar(p)
		table_line(d, "cvar", v, e)
	}
	if v, e := table_provider_cff(p); e != nil {
		err_line(d, "cff", e)
	} else {
		golden_line(d, "cff ok %s", bytes_text(cff_offset_data(&v).bytes))
	}
	if v, e := table_provider_cff2(p); e != nil {
		err_line(d, "cff2", e)
	} else {
		golden_line(d, "cff2 ok %s", bytes_text(cff2_offset_data(&v).bytes))
	}
	{
		v, e := table_provider_cmap(p)
		table_line(d, "cmap", v, e)
	}
	{
		v, e := table_provider_dmap(p)
		table_line(d, "dmap", v, e)
	}
	{
		v, e := table_provider_gdef(p)
		table_line(d, "gdef", v, e)
	}
	{
		v, e := table_provider_gpos(p)
		table_line(d, "gpos", v, e)
	}
	{
		v, e := table_provider_gsub(p)
		table_line(d, "gsub", v, e)
	}
	{
		v, e := table_provider_feat(p)
		table_line(d, "feat", v, e)
	}
	{
		v, e := table_provider_ltag(p)
		table_line(d, "ltag", v, e)
	}
	{
		v, e := table_provider_ankr(p)
		table_line(d, "ankr", v, e)
	}
	{
		v, e := table_provider_trak(p)
		table_line(d, "trak", v, e)
	}
	{
		v, e := table_provider_morx(p)
		table_line(d, "morx", v, e)
	}
	{
		v, e := table_provider_mort(p)
		table_line(d, "mort", v, e)
	}
	{
		v, e := table_provider_kerx(p)
		table_line(d, "kerx", v, e)
	}
	if k, e := table_provider_kern(p); e != nil {
		err_line(d, "kern", e)
	} else {
		switch v in k {
		case Ot_Kern:
			golden_line(d, "kern ok Ot %s", bytes_text(v.data.data))
		case Aat_Kern:
			golden_line(d, "kern ok Aat %s", bytes_text(v.data.data))
		}
	}
	{
		v, e := table_provider_colr(p)
		table_line(d, "colr", v, e)
	}
	{
		v, e := table_provider_cblc(p)
		table_line(d, "cblc", v, e)
	}
	{
		v, e := table_provider_cbdt(p)
		table_line(d, "cbdt", v, e)
	}
	{
		v, e := table_provider_eblc(p)
		table_line(d, "eblc", v, e)
	}
	{
		v, e := table_provider_ebdt(p)
		table_line(d, "ebdt", v, e)
	}
	{
		v, e := table_provider_sbix(p)
		table_line(d, "sbix", v, e)
	}
	{
		v, e := table_provider_varc(p)
		table_line(d, "varc", v, e)
	}
}

dump_provider_file :: proc(d: ^Golden_Dump, data: []u8) {
	golden_line(d, "file %s", bytes_text(data))
	it := font_ref_fonts(data)
	for i := 0;; i += 1 {
		font, err, ok := font_ref_fonts_next(&it)
		if !ok {
			break
		}
		if err != nil {
			b := strings.builder_make(context.temp_allocator)
			read_error_format(&b, err)
			golden_line(d, "font %d error %s", i, strings.to_string(b))
			continue
		}
		golden_line(d, "font %d", i)
		dump_provider(d, &font)
	}
}

// Dumps `data` and compares the text with `testdata/provider-01/<name>.provider.txt`.
expect_dump :: proc(t: ^testing.T, name: string, data: []u8) {
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	dump_provider_file(&d, data)
	golden_expect(t, fmt.tprintf("provider-01/%s.provider.txt", name), strings.to_string(d.text))
}

@(test)
port__table_provider__accessors_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		expect_dump(t, entry.name, data)
		delete(data)
	}
	for rel in other_fonts {
		data := read_testdata(t, rel) or_continue
		name := rel[strings.last_index_byte(rel, '/') + 1:]
		expect_dump(t, name, data)
		delete(data)
	}
	for name in synth_fonts {
		data := read_testdata(t, fmt.tprintf("provider-01/%s", name)) or_continue
		expect_dump(t, name, data)
		delete(data)
	}
	// The stand-ins, in the oracle's `stand_ins` order.
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	outlines := [3]Maybe([4]u8){nil, [4]u8{'g', 'l', 'y', 'f'}, [4]u8{'G', 'L', 'Y', 'F'}}
	outline_names := [3]string{"none", "glyf", "GLYF"}
	for outline, i in outlines {
		for pair in ([3][2]bool{{true, false}, {true, true}, {false, true}}) {
			golden_line(&d, "standin metrics_font(%v, %v, %s)", pair[0], pair[1], outline_names[i])
			data := ext_metrics_font(pair[0], pair[1], outline)
			dump_provider_file(&d, data)
			delete(data, context.allocator)
		}
	}
	for glyf_extended in ([2]bool{false, true}) {
		for long_loca in ([2]bool{false, true}) {
			for legacy in ([2]bool{false, true}) {
				for extended_metrics in ([2]bool{false, true}) {
					golden_line(
						&d,
						"standin outlines_font(%v, %v, %v, %v)",
						glyf_extended,
						legacy,
						extended_metrics,
						long_loca,
					)
					data := ext_outlines_font(glyf_extended, legacy, extended_metrics, long_loca)
					dump_provider_file(&d, data)
					delete(data, context.allocator)
				}
			}
		}
	}
	golden_expect(t, "provider-01/standins.provider.txt", strings.to_string(d.text))
}
