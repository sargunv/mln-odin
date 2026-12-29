#+test
#+private file
package mln_third_party_read_fonts

// The fonts are built here. The oracle built the same bytes: each one's golden
// starts with their length and FNV-1a 64.

import "core:fmt"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// Big-endian writers, and the fonts they build.

fnv1a64 :: proc(bytes_: []u8) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for b in bytes_ {
		h ~= u64(b)
		h *= 0x100000001b3
	}
	return h
}

gb_16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

gb_24 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 16), u8(v >> 8), u8(v))
}

gb_32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

f2_bits :: proc(v: f32) -> u16 {
	return u16(i16(font_types.f2_dot14_from_f32(v)))
}

f2 :: font_types.f2_dot14_from_f32

fx :: font_types.fixed_from_i32

// Packed deltas: greedy runs of zeros, bytes and words, at most 64 each.
pack_deltas :: proc(b: ^[dynamic]u8, vals: []i32) {
	is_byte :: proc(x: i32) -> bool {
		return x >= -128 && x <= 127
	}
	i := 0
	for i < len(vals) {
		v := vals[i]
		n := 0
		if v == 0 {
			for i + n < len(vals) && vals[i + n] == 0 && n < 64 {
				n += 1
			}
			append(b, 0x80 | u8(n - 1))
		} else if is_byte(v) {
			for i + n < len(vals) && vals[i + n] != 0 && is_byte(vals[i + n]) && n < 64 {
				n += 1
			}
			append(b, u8(n - 1))
			for k in 0 ..< n {
				append(b, u8(i8(vals[i + k])))
			}
		} else {
			for i + n < len(vals) && vals[i + n] != 0 && !is_byte(vals[i + n]) && n < 64 {
				n += 1
			}
			append(b, 0x40 | u8(n - 1))
			for k in 0 ..< n {
				gb_16(b, u16(i16(vals[i + k])))
			}
		}
		i += n
	}
}

// Packed point numbers: the count, then one run of byte-sized increments
// (an empty list is "all points").
pack_points :: proc(b: ^[dynamic]u8, points: []u16) {
	append(b, u8(len(points)))
	if len(points) == 0 {
		return
	}
	append(b, u8(len(points) - 1))
	prev: u16
	for p in points {
		append(b, u8(p - prev))
		prev = p
	}
}

EMBEDDED_PEAK :: u16(0x8000)
INTERMEDIATE :: u16(0x4000)
PRIVATE_POINTS :: u16(0x2000)

// One tuple of a glyph's variation data.
Tuple_Spec :: struct {
	// The tuple index: flags and shared tuple index.
	index:  u16,
	peak:   []f32,
	start:  []f32,
	end:    []f32,
	// Private point numbers, when `index` says so.
	points: []u16,
	x:      []i32,
	y:      []i32,
}

// A glyph's variation data in gvar's layout (`extended`: GVAR's, with a
// 24-bit serialized data offset), with the glyph's shared point numbers when
// `has_shared_points`. `pad` zero bytes go between the tuple headers and the
// serialized data. Padded to an even length. Temp-allocated.
glyph_data :: proc(
	has_shared_points: bool,
	shared_points: []u16,
	tuples: []Tuple_Spec,
	extended: bool,
	pad: int,
) -> []u8 {
	serialized := make([dynamic]u8, context.temp_allocator)
	if has_shared_points {
		pack_points(&serialized, shared_points)
	}
	headers := make([dynamic]u8, context.temp_allocator)
	for t in tuples {
		data := make([dynamic]u8, context.temp_allocator)
		if t.index & PRIVATE_POINTS != 0 {
			pack_points(&data, t.points)
		}
		pack_deltas(&data, t.x)
		pack_deltas(&data, t.y)
		gb_16(&headers, u16(len(data)))
		gb_16(&headers, t.index)
		for v in t.peak {
			gb_16(&headers, f2_bits(v))
		}
		for v in t.start {
			gb_16(&headers, f2_bits(v))
		}
		for v in t.end {
			gb_16(&headers, f2_bits(v))
		}
		append(&serialized, ..data[:])
	}
	count := u16(len(tuples))
	if has_shared_points {
		count |= 0x8000
	}
	head_len := 5 if extended else 4
	offset := head_len + len(headers) + pad
	b := make([dynamic]u8, context.temp_allocator)
	gb_16(&b, count)
	if extended {
		gb_24(&b, u32(offset))
	} else {
		gb_16(&b, u16(offset))
	}
	append(&b, ..headers[:])
	resize(&b, len(b) + pad)
	append(&b, ..serialized[:])
	if len(b) % 2 != 0 {
		append(&b, 0)
	}
	return b[:]
}

// A gvar (or, `extended`, GVAR) table: one axis per entry of each shared
// tuple, and each glyph's variation data (empty for none). Temp-allocated.
gvar_table :: proc(axis_count: u16, shared: [][]f32, glyphs: [][]u8, extended, long: bool) -> []u8 {
	header_len := 21 if extended else 20
	offsets_len := (len(glyphs) + 1) * (4 if long else 2)
	shared_offset := header_len + offsets_len
	data_offset := shared_offset + len(shared) * int(axis_count) * 2
	b := make([dynamic]u8, context.temp_allocator)
	gb_16(&b, 1)
	gb_16(&b, 0)
	gb_16(&b, axis_count)
	gb_16(&b, u16(len(shared)))
	gb_32(&b, 0 if len(shared) == 0 else u32(shared_offset))
	if extended {
		gb_24(&b, u32(len(glyphs)))
	} else {
		gb_16(&b, u16(len(glyphs)))
	}
	gb_16(&b, 1 if long else 0)
	gb_32(&b, u32(data_offset))
	pos := 0
	for i in 0 ..= len(glyphs) {
		if long {
			gb_32(&b, u32(pos))
		} else {
			gb_16(&b, u16(pos / 2))
		}
		if i < len(glyphs) {
			pos += len(glyphs[i])
		}
	}
	for t in shared {
		for v in t {
			gb_16(&b, f2_bits(v))
		}
	}
	for g in glyphs {
		append(&b, ..g[:])
	}
	return b[:]
}

// A gvar table of `glyph_count` glyphs, one axis and one shared tuple at 1.0;
// only the last glyph has data, one dense tuple. `wide_data_offset` puts its
// serialized data past 0xFFFF (GVAR only). Temp-allocated.
extended_gvar :: proc(glyph_count: u32, extended, long_offsets, wide_data_offset: bool) -> []u8 {
	assert(extended || !wide_data_offset)
	t := Tuple_Spec {
		index = PRIVATE_POINTS,
		x     = {40, 40, 40, 40, 0, 100, 0, 0},
		y     = {0, 0, 0, 0, 0, 0, 40, -20},
	}
	pad := 0x10000 if wide_data_offset else 0
	last := glyph_data(false, nil, {t}, extended, pad)
	header_len := 21 if extended else 20
	offsets_len := (int(glyph_count) + 1) * (4 if long_offsets else 2)
	shared_offset := header_len + offsets_len
	data_offset := shared_offset + 2
	b := make([dynamic]u8, context.temp_allocator)
	gb_16(&b, 1)
	gb_16(&b, 0)
	gb_16(&b, 1)
	gb_16(&b, 1)
	gb_32(&b, u32(shared_offset))
	if extended {
		gb_24(&b, glyph_count)
	} else {
		gb_16(&b, u16(glyph_count))
	}
	gb_16(&b, 1 if long_offsets else 0)
	gb_32(&b, u32(data_offset))
	for i in 0 ..= glyph_count {
		pos := len(last) if i == glyph_count else 0
		if long_offsets {
			gb_32(&b, u32(pos))
		} else {
			gb_16(&b, u16(pos / 2))
		}
	}
	gb_16(&b, f2_bits(1.0))
	append(&b, ..last[:])
	return b[:]
}

Table_Entry :: struct {
	tag:  font_types.Tag,
	data: []u8,
}

// An sfnt of the given tables, sorted by tag, each padded to four bytes.
// Temp-allocated.
build_font :: proc(tables: []Table_Entry) -> []u8 {
	sorted := make([]Table_Entry, len(tables), context.temp_allocator)
	copy(sorted, tables)
	for i in 1 ..< len(sorted) {
		for j := i; j > 0 && tag_less(sorted[j].tag, sorted[j - 1].tag); j -= 1 {
			sorted[j], sorted[j - 1] = sorted[j - 1], sorted[j]
		}
	}
	b := make([dynamic]u8, context.temp_allocator)
	gb_32(&b, 0x00010000)
	gb_16(&b, u16(len(sorted)))
	gb_16(&b, 0)
	gb_16(&b, 0)
	gb_16(&b, 0)
	offset := 12 + 16 * len(sorted)
	for t in sorted {
		append(&b, t.tag[0], t.tag[1], t.tag[2], t.tag[3])
		gb_32(&b, 0)
		gb_32(&b, u32(offset))
		gb_32(&b, u32(len(t.data)))
		offset += (len(t.data) + 3) / 4 * 4
	}
	for t in sorted {
		append(&b, ..t.data)
		for len(b) % 4 != 0 {
			append(&b, 0)
		}
	}
	return b[:]
}

tag_less :: proc(a, b: font_types.Tag) -> bool {
	for i in 0 ..< 4 {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

// A simple glyph: on-curve points with word coordinates. Temp-allocated.
simple_glyph :: proc(ends: []u16, points: [][2]i16) -> []u8 {
	b := make([dynamic]u8, context.temp_allocator)
	gb_16(&b, u16(len(ends)))
	for _ in 0 ..< 4 {
		gb_16(&b, 0)
	}
	for e in ends {
		gb_16(&b, e)
	}
	gb_16(&b, 0)
	for _ in points {
		append(&b, 0x01)
	}
	prev: i16
	for p in points {
		gb_16(&b, u16(p[0] - prev))
		prev = p[0]
	}
	prev = 0
	for p in points {
		gb_16(&b, u16(p[1] - prev))
		prev = p[1]
	}
	return b[:]
}

// A composite glyph of (glyph id, extra flags) components, with byte
// offsets of zero. Temp-allocated.
composite_glyph :: proc(components: [][2]u16) -> []u8 {
	b := make([dynamic]u8, context.temp_allocator)
	gb_16(&b, 0xFFFF)
	for _ in 0 ..< 4 {
		gb_16(&b, 0)
	}
	for c, i in components {
		flags := c[1] | 0x0002
		if i + 1 < len(components) {
			flags |= 0x0020
		}
		gb_16(&b, flags)
		gb_16(&b, c[0])
		append(&b, 0, 0)
	}
	return b[:]
}

// A font of `glyphs` (empty for an empty glyph) with head, loca (short),
// glyf and maxp, plus `extra` tables. Temp-allocated.
glyph_font :: proc(glyphs: [][]u8, extra: []Table_Entry) -> []u8 {
	glyf := make([dynamic]u8, context.temp_allocator)
	loca := make([dynamic]u8, context.temp_allocator)
	for g in glyphs {
		gb_16(&loca, u16(len(glyf) / 2))
		append(&glyf, ..g[:])
		if len(glyf) % 2 != 0 {
			append(&glyf, 0)
		}
	}
	gb_16(&loca, u16(len(glyf) / 2))
	head := make([]u8, 54, context.temp_allocator)
	maxp := make([dynamic]u8, context.temp_allocator)
	gb_32(&maxp, 0x00005000)
	gb_16(&maxp, u16(len(glyphs)))
	tables := make([dynamic]Table_Entry, context.temp_allocator)
	append(
		&tables,
		Table_Entry{GLYF_TAG, glyf[:]},
		Table_Entry{HEAD_TAG, head},
		Table_Entry{LOCA_TAG, loca[:]},
		Table_Entry{MAXP_TAG, maxp[:]},
	)
	append(&tables, ..extra)
	return build_font(tables[:])
}

USE_MY_METRICS :: u16(0x0200)

// A font with one axis and shared tuples at -1 and 1. Glyph 0 is empty; 1 ("A")
// a simple glyph of 14 points with two dense tuples (dense: the glyph's shared
// point numbers are "all points"); 2 ("Agrave") a composite of A
// (USE_MY_METRICS) and grave with two sparse tuples; 3 ("grave") a simple glyph
// of 4 points with two dense tuples; 4 a simple glyph of two contours with an
// embedded-peak, intermediate tuple of private points and a tuple of the
// glyph's shared points; 5 a composite of 3 and 4 with a dense tuple; 6 an
// empty glyph whose data moves its phantom points, in a tuple with neither
// private nor shared point numbers. Temp-allocated.
vazirmatn_var :: proc() -> []u8 {
	a := simple_glyph(
		{9, 13},
		{
			{10, 0},
			{110, 0},
			{160, 180},
			{340, 180},
			{390, 0},
			{490, 0},
			{300, 700},
			{200, 700},
			{120, 350},
			{60, 175},
			{190, 280},
			{310, 280},
			{260, 550},
			{240, 550},
		},
	)
	agrave := composite_glyph({{1, USE_MY_METRICS}, {3, 0}})
	grave := simple_glyph({3}, {{100, 600}, {200, 600}, {250, 750}, {150, 750}})
	ring := simple_glyph({3, 5}, {{0, 0}, {100, 0}, {100, 100}, {0, 100}, {20, 20}, {60, 60}})
	pair := composite_glyph({{3, 0}, {4, 0}})
	glyphs := [][]u8{{}, a, agrave, grave, ring, pair, {}}

	a_data := glyph_data(
		true,
		{},
		{
			{
				index = 0,
				x = {-90, -134, 4, -6, -81, 18, -25, -33, -109, -121, -111, -111, -22, -22, 0, -113, 0, 0},
				y = {83, 0, 0, 0, 0, 0, 83, 0, 0, 0, -50, 54, 54, -50, 0, 0, -21, 0},
			},
			{
				index = 1,
				x = {20, 147, -33, -53, 59, -90, 37, -6, 109, 90, -79, -79, -8, -8, 0, 59, 0, 0},
				y = {-177, 0, 0, 0, 0, 0, -177, 0, 0, 0, 4, -109, -109, 4, 0, 0, 9, 0},
			},
		},
		false,
		0,
	)
	agrave_data := glyph_data(
		false,
		nil,
		{
			{index = PRIVATE_POINTS, points = {1, 3}, x = {-51, -113}, y = {8, 0}},
			{index = PRIVATE_POINTS | 1, points = {1, 3}, x = {-54, 59}, y = {-1, 0}},
		},
		false,
		0,
	)
	grave_data := glyph_data(
		true,
		{},
		{
			{index = 0, x = {-10, -12, -8, -6, 0, -96, 0, 0}, y = {0, 0, 0, 0, 0, 0, 0, 0}},
			{index = 1, x = {5, 7, 9, 3, 0, 63, 0, 0}, y = {0, -20, -20, 0, 0, 0, 0, 0}},
		},
		false,
		0,
	)
	ring_data := glyph_data(
		true,
		{0, 3},
		{
			{
				index = EMBEDDED_PEAK | INTERMEDIATE | PRIVATE_POINTS,
				peak = {0.5},
				start = {0.0},
				end = {1.0},
				points = {1, 2, 7},
				x = {10, -20, 30},
				y = {5, 5, 0},
			},
			{index = 1, x = {4, -4}, y = {0, 8}},
		},
		false,
		0,
	)
	pair_data := glyph_data(true, {}, {{index = 1, x = {3, 4, 0, 7, 0, 0}, y = {1, 2, 0, 0, 0, 0}}}, false, 0)
	empty_data := glyph_data(false, nil, {{index = 1, x = {0, 12, 0, 0}, y = {0, 0, 5, 0}}}, false, 0)
	gvar := gvar_table(
		1,
		{{-1.0}, {1.0}},
		{{}, a_data, agrave_data, grave_data, ring_data, pair_data, empty_data},
		false,
		false,
	)
	return glyph_font(glyphs, {{GVAR_TAG, gvar}})
}

// A font whose glyph 0 is empty, 1 ("first") and 2 ("second") simple glyphs,
// and 3 ("neither"), 4 ("firstonly") and 5 ("both") composites of first and
// second with USE_MY_METRICS on no component, the first, and both.
// Temp-allocated.
use_my_metrics :: proc() -> []u8 {
	square := simple_glyph({3}, {{0, 0}, {0, 10}, {10, 10}, {10, 0}})
	tri := simple_glyph({2}, {{0, 0}, {5, 10}, {10, 0}})
	glyphs := [][]u8 {
		{},
		square,
		tri,
		composite_glyph({{1, 0}, {2, 0}}),
		composite_glyph({{1, USE_MY_METRICS}, {2, 0}}),
		composite_glyph({{1, USE_MY_METRICS}, {2, USE_MY_METRICS}}),
	}
	return glyph_font(glyphs, {})
}

// The `post` glyph names of `use_my_metrics`'s glyphs.
USE_MY_METRICS_NAMES :: [?]string{".notdef", "first", "second", "neither", "firstonly", "both"}

// The gvar table of the test `embedded_peak_with_null_shared_tuples_offset`.
embedded_peak_gvar :: proc() -> []u8 {
	glyph_data := []u8{0x00, 0x01, 0x00, 0x0A, 0x00, 0x04, 0xA0, 0x00, 0x40, 0x00, 0x00, 0x00, 0x0A, 0x80}
	b := make([dynamic]u8, context.temp_allocator)
	gb_16(&b, 1)
	gb_16(&b, 0)
	gb_16(&b, 1)
	gb_16(&b, 0)
	gb_32(&b, 0)
	gb_16(&b, 1)
	gb_16(&b, 1)
	gb_32(&b, 28)
	gb_32(&b, 0)
	gb_32(&b, u32(len(glyph_data)))
	append(&b, ..glyph_data)
	return b[:]
}

// The gvar table of the test `avoid_data_range_overflow`.
overflow_gvar :: proc() -> []u8 {
	b := make([dynamic]u8, context.temp_allocator)
	gb_16(&b, 1)
	gb_16(&b, 0)
	gb_16(&b, 0)
	gb_16(&b, 0)
	gb_32(&b, 0)
	gb_16(&b, 1)
	gb_16(&b, 1)
	gb_32(&b, max(u32) - 10)
	gb_32(&b, 0)
	gb_32(&b, 11)
	return b[:]
}

Stand_In :: struct {
	name:  string,
	bytes: []u8,
}

// The stand-in fonts, in the order the golden test visits them.
// Temp-allocated.
stand_ins :: proc() -> []Stand_In {
	extended := extended_gvar(65537, true, true, false)
	legacy := extended_gvar(3, false, false, false)
	overflowing := make([]u8, len(extended), context.temp_allocator)
	copy(overflowing, extended)
	overflowing[17], overflowing[18], overflowing[19], overflowing[20] = 0xff, 0xff, 0xff, 0xff
	out := make([dynamic]Stand_In, context.temp_allocator)
	append(
		&out,
		Stand_In{"synth-gvar-vazirmatn", vazirmatn_var()},
		Stand_In{"synth-gvar-use-my-metrics", use_my_metrics()},
		Stand_In {
			"synth-gvar-extended-short",
			build_font({{GVAR_EXTENDED_TAG, extended_gvar(65537, true, false, false)}}),
		},
		Stand_In{"synth-gvar-extended-long", build_font({{GVAR_EXTENDED_TAG, extended}})},
		Stand_In {
			"synth-gvar-extended-short-wide",
			build_font({{GVAR_EXTENDED_TAG, extended_gvar(65537, true, false, true)}}),
		},
		Stand_In {
			"synth-gvar-extended-long-wide",
			build_font({{GVAR_EXTENDED_TAG, extended_gvar(65537, true, true, true)}}),
		},
		Stand_In{"synth-gvar-legacy", build_font({{GVAR_TAG, legacy}})},
		Stand_In{"synth-gvar-both", build_font({{GVAR_EXTENDED_TAG, extended}, {GVAR_TAG, legacy}})},
		Stand_In{"synth-gvar-extended-cut-20", build_font({{GVAR_EXTENDED_TAG, extended[:20]}, {GVAR_TAG, legacy}})},
		Stand_In{"synth-gvar-extended-cut-21", build_font({{GVAR_EXTENDED_TAG, extended[:21]}, {GVAR_TAG, legacy}})},
		Stand_In{"synth-gvar-extended-overflow", build_font({{GVAR_EXTENDED_TAG, overflowing}})},
		Stand_In{"synth-gvar-embedded-peak", build_font({{GVAR_TAG, embedded_peak_gvar()}})},
		Stand_In{"synth-gvar-data-overflow", build_font({{GVAR_TAG, overflow_gvar()}})},
	)
	return out[:]
}

// The tables of a built font.

// The `gvar` table.
stand_in_gvar :: proc(font: ^Font_Ref) -> (Gvar, Read_Error) {
	return table_provider_expect_table(font, Gvar)
}

// The `glyf` table.
stand_in_glyf :: proc(font: ^Font_Ref) -> (Glyf, Read_Error) {
	return table_provider_expect_table(font, Glyf)
}

// The `loca` table, in the format from `head`.
stand_in_loca :: proc(font: ^Font_Ref) -> (loca: Loca, err: Read_Error) {
	head := table_provider_expect_table(font, Head) or_return
	is_long := head_index_to_loc_format(&head) == 1
	data := table_provider_expect_data_for_tag(font, LOCA_TAG) or_return
	return loca_read(data, is_long)
}

// The glyph count of `maxp`.
stand_in_num_glyphs :: proc(font: ^Font_Ref) -> (count: u16, err: Read_Error) {
	maxp := table_provider_expect_table(font, Maxp) or_return
	return maxp_num_glyphs(&maxp), nil
}

// GVAR, or the original gvar table if the font has none.
stand_in_selected_gvar :: proc(font: ^Font_Ref) -> (Selected_Gvar, Read_Error) {
	extended, extended_err := table_provider_expect_table(font, Gvar_Extended)
	if extended_err == nil {
		return extended, nil
	}
	if !is_missing_table(extended_err, GVAR_EXTENDED_TAG) {
		return {}, extended_err
	}
	return table_provider_expect_table(font, Gvar)
}

Stand_In_Font :: struct {
	font: Font_Ref,
	gvar: Gvar,
	glyf: Glyf,
	loca: Loca,
}

// The VAZIRMATN_VAR stand-in, with its gvar, glyf and loca tables.
vazirmatn_font :: proc(t: ^testing.T, loc := #caller_location) -> (f: Stand_In_Font, ok: bool) {
	bytes := vazirmatn_var()
	err: Read_Error
	f.font, err = font_ref_make(bytes)
	if !testing.expect(t, err == nil, loc = loc) {
		return
	}
	f.gvar, err = stand_in_gvar(&f.font)
	if !testing.expect(t, err == nil, loc = loc) {
		return
	}
	f.glyf, err = stand_in_glyf(&f.font)
	if !testing.expect(t, err == nil, loc = loc) {
		return
	}
	f.loca, err = stand_in_loca(&f.font)
	if !testing.expect(t, err == nil, loc = loc) {
		return
	}
	return f, true
}

// The tuples of `data`, collected. Temp-allocated.
collect_tuples :: proc(data: ^Glyph_Variation_Data) -> []Tuple_Variation(Glyph_Delta) {
	out := make([dynamic]Tuple_Variation(Glyph_Delta), context.temp_allocator)
	it := tuple_variation_data_tuples(data)
	for tuple in tuple_variation_iter_next(&it) {
		append(&out, tuple)
	}
	return out[:]
}

// The deltas of `tuple`, collected. Temp-allocated.
collect_deltas :: proc(tuple: ^Tuple_Variation(Glyph_Delta)) -> []Glyph_Delta {
	out := make([dynamic]Glyph_Delta, context.temp_allocator)
	it := tuple_variation_deltas(tuple)
	for delta in tuple_delta_iter_next(&it) {
		append(&out, delta)
	}
	return out[:]
}

slices_equal :: proc(a, b: []$T) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

all_zero :: proc(deltas: []font_types.Point($D)) -> bool {
	for d in deltas {
		if d != {} {
			return false
		}
	}
	return true
}

// The gvar table.

@(test)
port__tables__gvar__tests__extended_gvar_glyph_counts_and_data_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	for long_offsets in ([2]bool{false, true}) {
		for wide_data_offset in ([2]bool{false, true}) {
			bytes := extended_gvar(65537, true, long_offsets, wide_data_offset)
			raw, raw_err := font_read_read(Gvar_Extended, Font_Data{bytes})
			if !testing.expect(t, raw_err == nil) {
				return
			}
			selected := Selected_Gvar(raw)
			testing.expect_value(t, font_types.uint24_to_u32(gvar_extended_glyph_count(&raw)), 65537)
			testing.expect_value(t, selected_gvar_glyph_count(&selected), 65537)
			testing.expect_value(t, .Long_Offsets in gvar_extended_flags(&raw), long_offsets)
			offsets := gvar_extended_glyph_variation_data_offsets(&raw)
			testing.expect_value(t, offsets.len, 65538)
			_, none_err, none_some := gvar_extended_glyph_variation_data(&raw, font_types.Glyph_Id(0))
			testing.expect(t, none_err == nil && !none_some)
			tables := [2]Selected_Gvar{Selected_Gvar(raw), selected}
			for &table in tables {
				scalars := [1]font_types.Fixed{font_types.FIXED_ZERO}
				testing.expect_value(t, selected_gvar_compute_scalars(&table, {f2(0.5)}, scalars[:]), 1)
				testing.expect_value(t, scalars[0], font_types.fixed_from_f64(0.5))
				data, data_err, data_some := selected_gvar_glyph_variation_data(&table, font_types.Glyph_Id(65536))
				if !testing.expect(t, data_err == nil && data_some) {
					return
				}
				tuples := collect_tuples(&data)
				if !testing.expect_value(t, len(tuples), 1) {
					return
				}
				testing.expect(t, tuple_variation_has_deltas_for_all_points(&tuples[0]))
				dense: [8]font_types.Point(font_types.Fixed)
				testing.expect(
					t,
					tuple_variation_accumulate_dense_deltas(&tuples[0], dense[:], font_types.FIXED_ONE) == nil,
				)
				testing.expect_value(t, dense[0].x, fx(40))
				deltas := make([dynamic][2]i32, context.temp_allocator)
				for d in collect_deltas(&tuples[0]) {
					append(&deltas, [2]i32{d.x_delta, d.y_delta})
				}
				testing.expect(
					t,
					slices_equal(
						deltas[:],
						[][2]i32{{40, 0}, {40, 0}, {40, 0}, {40, 0}, {0, 0}, {100, 0}, {0, 40}, {0, -20}},
					),
				)
				for g in ([2]u32{65537, max(u32)}) {
					_, err, _ := selected_gvar_glyph_variation_data(&table, font_types.Glyph_Id(g))
					testing.expect(t, err != nil)
				}
			}
		}
	}
}

@(test)
port__tables__gvar__tests__extended_gvar_selection_and_malformed_headers :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	extended := extended_gvar(65537, true, true, false)
	legacy := extended_gvar(3, false, false, false)
	for with_legacy in ([2]bool{false, true}) {
		tables := make([dynamic]Table_Entry, context.temp_allocator)
		append(&tables, Table_Entry{GVAR_EXTENDED_TAG, extended})
		if with_legacy {
			append(&tables, Table_Entry{GVAR_TAG, legacy})
		}
		bytes := build_font(tables[:])
		font, font_err := font_ref_make(bytes)
		if !testing.expect(t, font_err == nil) {
			return
		}
		selected, err := stand_in_selected_gvar(&font)
		if !testing.expect(t, err == nil) {
			return
		}
		testing.expect_value(t, selected_gvar_glyph_count(&selected), 65537)
	}
	{
		bytes := build_font({{GVAR_TAG, legacy}})
		font, _ := font_ref_make(bytes)
		selected, err := stand_in_selected_gvar(&font)
		if testing.expect(t, err == nil) {
			testing.expect_value(t, selected_gvar_glyph_count(&selected), 3)
		}
	}
	{
		bytes := build_font({{GVAR_EXTENDED_TAG, extended[:20]}, {GVAR_TAG, legacy}})
		font, _ := font_ref_make(bytes)
		_, err := stand_in_selected_gvar(&font)
		testing.expect(t, err != nil)
	}
	{
		bytes := build_font({{GVAR_EXTENDED_TAG, extended[:21]}, {GVAR_TAG, legacy}})
		source, _ := font_ref_make(bytes)
		selected, err := stand_in_selected_gvar(&source)
		if testing.expect(t, err == nil) {
			testing.expect_value(t, selected_gvar_glyph_count(&selected), 65537)
			_, data_err, _ := selected_gvar_glyph_variation_data(&selected, font_types.Glyph_Id(65536))
			testing.expect(t, data_err != nil)
		}
	}
	overflowing_offsets := make([]u8, len(extended), context.temp_allocator)
	copy(overflowing_offsets, extended)
	overflowing_offsets[17], overflowing_offsets[18], overflowing_offsets[19], overflowing_offsets[20] =
		0xff, 0xff, 0xff, 0xff
	table, table_err := font_read_read(Gvar_Extended, Font_Data{overflowing_offsets})
	if testing.expect(t, table_err == nil) {
		_, data_err, _ := gvar_extended_glyph_variation_data(&table, font_types.Glyph_Id(65536))
		testing.expect(t, data_err != nil)
	}
}

@(test)
port__tables__gvar__tests__extended_gvar_rejects_truncated_glyph_headers_and_data_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	tuples, tuples_err := shared_tuples_read(Font_Data{nil}, 0, 0)
	if !testing.expect(t, tuples_err == nil) {
		return
	}
	for bytes in ([2][]u8{{0, 1, 0, 0}, {0, 1, 0xff, 0xff, 0xff}}) {
		_, err := glyph_variation_data_make_extended(Font_Data{bytes}, 0, tuples)
		testing.expect(t, err != nil)
	}
}

// A cached shared tuple scalar has to give the same deltas as computing
// one.
//
// Unlike a variation store's regions, shared tuples are named by index
// and a slice can carry gaps, so an entry marked `NOT_COMPUTED` has to
// be recomputed rather than believed.
@(test)
port__tables__gvar__tests__a_cached_scalar_changes_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	coords := []font_types.F2_Dot14{f2(-0.75)}

	buf: [32]font_types.Fixed
	written := gvar_compute_scalars(&f.gvar, coords, buf[:])
	// Past the shared tuples every entry is marked, so a slice longer
	// than the table is still safe to hand back.
	for s in buf[written:] {
		testing.expect_value(t, s, NOT_COMPUTED)
	}

	// A gap in the middle has to be recomputed, not read as a scalar.
	gapped := buf
	if written > 0 {
		gapped[0] = NOT_COMPUTED
	}

	num_glyphs, num_err := stand_in_num_glyphs(&f.font)
	if !testing.expect(t, num_err == nil) {
		return
	}
	for g in 0 ..< u32(num_glyphs) {
		plain, plain_ok := gvar_phantom_point_deltas(&f.gvar, &f.glyf, &f.loca, coords, font_types.Glyph_Id(g))
		cases := [5]struct {
			name:    string,
			scalars: []font_types.Fixed,
		} {
			{"full", buf[:written]},
			{"padded", buf[:]},
			{"gapped", gapped[:]},
			{"partial", buf[:written / 2]},
			{"empty", {}},
		}
		for c in cases {
			got, got_ok := gvar_phantom_point_deltas_with_scalars(
				&f.gvar,
				&f.glyf,
				&f.loca,
				coords,
				c.scalars,
				font_types.Glyph_Id(g),
			)
			testing.expectf(t, got_ok == plain_ok && got == plain, "%s cache disagreed at %d", c.name, g)
		}
	}
}

// Shared tuples in the 'gvar' table of the Skia font, as printed
// in Apple's TrueType specification.
// https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6gvar.html
@(rodata)
skia_gvar_shared_tuples_data := [?]u8 {
	0x40,
	0x00,
	0x00,
	0x00,
	0xC0,
	0x00,
	0x00,
	0x00,
	0x00,
	0x00,
	0x40,
	0x00,
	0x00,
	0x00,
	0xC0,
	0x00,
	0xC0,
	0x00,
	0xC0,
	0x00,
	0x40,
	0x00,
	0xC0,
	0x00,
	0x40,
	0x00,
	0x40,
	0x00,
	0xC0,
	0x00,
	0x40,
	0x00,
}

@(rodata)
skia_gvar_i_data := [?]u8 {
	0x00,
	0x08,
	0x00,
	0x24,
	0x00,
	0x33,
	0x20,
	0x00,
	0x00,
	0x15,
	0x20,
	0x01,
	0x00,
	0x1B,
	0x20,
	0x02,
	0x00,
	0x24,
	0x20,
	0x03,
	0x00,
	0x15,
	0x20,
	0x04,
	0x00,
	0x26,
	0x20,
	0x07,
	0x00,
	0x0D,
	0x20,
	0x06,
	0x00,
	0x1A,
	0x20,
	0x05,
	0x00,
	0x40,
	0x01,
	0x01,
	0x01,
	0x81,
	0x80,
	0x43,
	0xFF,
	0x7E,
	0xFF,
	0x7E,
	0xFF,
	0x7E,
	0xFF,
	0x7E,
	0x00,
	0x81,
	0x45,
	0x01,
	0x01,
	0x01,
	0x03,
	0x01,
	0x04,
	0x01,
	0x04,
	0x01,
	0x04,
	0x01,
	0x02,
	0x80,
	0x40,
	0x00,
	0x82,
	0x81,
	0x81,
	0x04,
	0x3A,
	0x5A,
	0x3E,
	0x43,
	0x20,
	0x81,
	0x04,
	0x0E,
	0x40,
	0x15,
	0x45,
	0x7C,
	0x83,
	0x00,
	0x0D,
	0x9E,
	0xF3,
	0xF2,
	0xF0,
	0xF0,
	0xF0,
	0xF0,
	0xF3,
	0x9E,
	0xA0,
	0xA1,
	0xA1,
	0xA1,
	0x9F,
	0x80,
	0x00,
	0x91,
	0x81,
	0x91,
	0x00,
	0x0D,
	0x0A,
	0x0A,
	0x09,
	0x0A,
	0x0A,
	0x0A,
	0x0A,
	0x0A,
	0x0A,
	0x0A,
	0x0A,
	0x0A,
	0x0A,
	0x0B,
	0x80,
	0x00,
	0x15,
	0x81,
	0x81,
	0x00,
	0xC4,
	0x89,
	0x00,
	0xC4,
	0x83,
	0x00,
	0x0D,
	0x80,
	0x99,
	0x98,
	0x96,
	0x96,
	0x96,
	0x96,
	0x99,
	0x80,
	0x82,
	0x83,
	0x83,
	0x83,
	0x81,
	0x80,
	0x40,
	0xFF,
	0x18,
	0x81,
	0x81,
	0x04,
	0xE6,
	0xF9,
	0x10,
	0x21,
	0x02,
	0x81,
	0x04,
	0xE8,
	0xE5,
	0xEB,
	0x4D,
	0xDA,
	0x83,
	0x00,
	0x0D,
	0xCE,
	0xD3,
	0xD4,
	0xD3,
	0xD3,
	0xD3,
	0xD5,
	0xD2,
	0xCE,
	0xCC,
	0xCD,
	0xCD,
	0xCD,
	0xCD,
	0x80,
	0x00,
	0xA1,
	0x81,
	0x91,
	0x00,
	0x0D,
	0x07,
	0x03,
	0x04,
	0x02,
	0x02,
	0x02,
	0x03,
	0x03,
	0x07,
	0x07,
	0x08,
	0x08,
	0x08,
	0x07,
	0x80,
	0x00,
	0x09,
	0x81,
	0x81,
	0x00,
	0x28,
	0x40,
	0x00,
	0xA4,
	0x02,
	0x24,
	0x24,
	0x66,
	0x81,
	0x04,
	0x08,
	0xFA,
	0xFA,
	0xFA,
	0x28,
	0x83,
	0x00,
	0x82,
	0x02,
	0xFF,
	0xFF,
	0xFF,
	0x83,
	0x02,
	0x01,
	0x01,
	0x01,
	0x84,
	0x91,
	0x00,
	0x80,
	0x06,
	0x07,
	0x08,
	0x08,
	0x08,
	0x08,
	0x0A,
	0x07,
	0x80,
	0x03,
	0xFE,
	0xFF,
	0xFF,
	0xFF,
	0x81,
	0x00,
	0x08,
	0x81,
	0x82,
	0x02,
	0xEE,
	0xEE,
	0xEE,
	0x8B,
	0x6D,
	0x00,
}

@(test)
port__tables__gvar__tests__test_shared_tuples :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	MINUS_ONE :: font_types.F2_Dot14(-0x4000)
	testing.expect_value(t, MINUS_ONE, f2(-1.0))

	ONE :: font_types.F2_DOT14_ONE
	ZERO :: font_types.F2_Dot14(0)
	EXPECTED := [?][2]font_types.F2_Dot14 {
		{ONE, ZERO},
		{MINUS_ONE, ZERO},
		{ZERO, ONE},
		{ZERO, MINUS_ONE},
		{MINUS_ONE, MINUS_ONE},
		{ONE, MINUS_ONE},
		{ONE, ONE},
		{MINUS_ONE, ONE},
	}

	N_AXES :: u16(2)

	tuples, err := shared_tuples_read(Font_Data{skia_gvar_shared_tuples_data[:]}, u16(len(EXPECTED)), N_AXES)
	if !testing.expect(t, err == nil) {
		return
	}
	array := shared_tuples_tuples(&tuples)
	tuple_vec := make([dynamic][2]font_types.F2_Dot14, context.temp_allocator)
	it := computed_array_iter(&array)
	for tup, tup_err in computed_array_iter_next(&it) {
		tup := tup
		if !testing.expect(t, tup_err == nil) {
			return
		}
		values := tup.values
		testing.expect_value(t, len(values), int(N_AXES))
		append(
			&tuple_vec,
			[2]font_types.F2_Dot14{font_types.big_endian_get(values[0]), font_types.big_endian_get(values[1])},
		)
	}
	testing.expect(t, slices_equal(tuple_vec[:], EXPECTED[:]))
}

@(test)
port__tables__gvar__tests__embedded_peak_with_null_shared_tuples_offset :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	// One glyph with a private point list and an embedded peak at 1.0.
	// There are no shared tuples, so their offset is null.
	glyph_data := []u8 {
		0x00,
		0x01, // one tuple
		0x00,
		0x0A, // serialized data starts after the tuple header
		0x00,
		0x04, // four bytes of serialized data
		0xA0,
		0x00, // embedded peak and private point numbers
		0x40,
		0x00, // peak at 1.0
		0x00, // all points
		0x00,
		0x0A, // one x delta of 10
		0x80, // one zero y delta
	}
	buf := make([dynamic]u8, context.temp_allocator)
	gb_16(&buf, 1)
	gb_16(&buf, 0) // version
	gb_16(&buf, 1) // axis count
	gb_16(&buf, 0)
	gb_32(&buf, 0) // no shared tuples, null offset
	gb_16(&buf, 1)
	gb_16(&buf, 1) // one glyph, long offsets
	gb_32(&buf, 28) // glyph data starts after the offset array
	gb_32(&buf, 0)
	gb_32(&buf, u32(len(glyph_data)))
	append(&buf, ..glyph_data)
	bytes := buf[:]

	gvar, gvar_err := font_read_read(Gvar, Font_Data{bytes})
	if !testing.expect(t, gvar_err == nil) {
		return
	}
	shared, shared_err := gvar_shared_tuples(&gvar)
	if testing.expect(t, shared_err == nil) {
		tuples := shared_tuples_tuples(&shared)
		count := 0
		it := computed_array_iter(&tuples)
		for _, _ in computed_array_iter_next(&it) {
			count += 1
		}
		testing.expect_value(t, count, 0)
	}
	data, data_err, data_some := gvar_glyph_variation_data(&gvar, font_types.Glyph_Id(0))
	if !testing.expect(t, data_err == nil && data_some) {
		return
	}
	active := tuple_variation_data_active_tuples_at(&data, {font_types.F2_DOT14_ONE})
	tuple, scalar, active_ok := active_tuple_variation_iter_next(&active)
	if !testing.expect(t, active_ok) {
		return
	}
	testing.expect_value(t, scalar, font_types.FIXED_ONE)
	testing.expect(t, slices_equal(collect_deltas(&tuple), []Glyph_Delta{{position = 0, x_delta = 10, y_delta = 0}}))

	// A nonzero shared tuple count still requires a valid offset.
	bytes[6], bytes[7] = 0, 1
	gvar, gvar_err = font_read_read(Gvar, Font_Data{bytes})
	if !testing.expect(t, gvar_err == nil) {
		return
	}
	_, shared_err = gvar_shared_tuples(&gvar)
	_, is_null := shared_err.(Read_Error_Null_Offset)
	testing.expect(t, is_null)
}

// https://developer.apple.com/fonts/TrueType-Reference-Manual/RM06/Chap6gvar.html
@(test)
port__tables__gvar__tests__smoke_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	header, header_err := font_read_read(Glyph_Variation_Data_Header, Font_Data{skia_gvar_i_data[:]})
	if !testing.expect(t, header_err == nil) {
		return
	}
	testing.expect_value(t, glyph_variation_data_header_serialized_data_offset(&header), 36)
	testing.expect_value(t, tuple_variation_count_count(glyph_variation_data_header_tuple_variation_count(&header)), 8)
	shared_tuples, shared_err := shared_tuples_read(Font_Data{skia_gvar_shared_tuples_data[:]}, 8, 2)
	if !testing.expect(t, shared_err == nil) {
		return
	}

	vardata, vardata_err := glyph_variation_data_make(Font_Data{skia_gvar_i_data[:]}, 2, shared_tuples)
	if !testing.expect(t, vardata_err == nil) {
		return
	}
	testing.expect_value(t, tuple_variation_data_tuple_count(&vardata), 8)
	it := tuple_variation_data_tuples(&vardata)
	first, first_ok := tuple_variation_iter_next(&it)
	if !testing.expect(t, first_ok) {
		return
	}
	deltas := collect_deltas(&first)
	testing.expect_value(t, len(deltas), 18)
	EXPECTED := [?][2]i32 {
		{257, 0},
		{-127, 0},
		{-128, 58},
		{-130, 90},
		{-130, 62},
		{-130, 67},
		{-130, 32},
		{-127, 0},
		{257, 0},
		{259, 14},
		{260, 64},
		{260, 21},
		{260, 69},
		{258, 124},
		{0, 0},
		{130, 0},
		{0, 0},
		{0, 0},
	}
	for i in 0 ..< min(len(deltas), len(EXPECTED)) {
		expected := Glyph_Delta {
			position = u16(i),
			x_delta  = EXPECTED[i][0],
			y_delta  = EXPECTED[i][1],
		}
		testing.expect_value(t, deltas[i], expected)
	}
}

// The x or y deltas of each of `deltas`. Temp-allocated.
delta_xs :: proc(deltas: []Glyph_Delta) -> []i32 {
	out := make([]i32, len(deltas), context.temp_allocator)
	for d, i in deltas {
		out[i] = d.x_delta
	}
	return out
}

delta_ys :: proc(deltas: []Glyph_Delta) -> []i32 {
	out := make([]i32, len(deltas), context.temp_allocator)
	for d, i in deltas {
		out[i] = d.y_delta
	}
	return out
}

peak_values :: proc(tuple: ^Tuple_Variation(Glyph_Delta)) -> []font_types.F2_Dot14 {
	peak := tuple_variation_peak(tuple)
	values := peak.values
	out := make([]font_types.F2_Dot14, len(values), context.temp_allocator)
	for v, i in values {
		out[i] = font_types.big_endian_get(v)
	}
	return out
}

@(test)
port__tables__gvar__tests__vazirmatn_var_a :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	a_glyph_var, err, has_data := gvar_glyph_variation_data(&f.gvar, font_types.Glyph_Id(1))
	if !testing.expect(t, err == nil && has_data) {
		return
	}
	testing.expect_value(t, a_glyph_var.axis_count, 1)
	tuples := tuple_variation_data_tuples(&a_glyph_var)
	tup1, ok1 := tuple_variation_iter_next(&tuples)
	if !testing.expect(t, ok1) {
		return
	}
	testing.expect(t, slices_equal(peak_values(&tup1), []font_types.F2_Dot14{f2(-1.0)}))
	testing.expect_value(t, len(collect_deltas(&tup1)), 18)
	x_vals := []i32{-90, -134, 4, -6, -81, 18, -25, -33, -109, -121, -111, -111, -22, -22, 0, -113, 0, 0}
	y_vals := []i32{83, 0, 0, 0, 0, 0, 83, 0, 0, 0, -50, 54, 54, -50, 0, 0, -21, 0}
	testing.expect(t, slices_equal(delta_xs(collect_deltas(&tup1)), x_vals))
	testing.expect(t, slices_equal(delta_ys(collect_deltas(&tup1)), y_vals))
	tup2, ok2 := tuple_variation_iter_next(&tuples)
	if !testing.expect(t, ok2) {
		return
	}
	testing.expect(t, slices_equal(peak_values(&tup2), []font_types.F2_Dot14{f2(1.0)}))
	x_vals2 := []i32{20, 147, -33, -53, 59, -90, 37, -6, 109, 90, -79, -79, -8, -8, 0, 59, 0, 0}
	y_vals2 := []i32{-177, 0, 0, 0, 0, 0, -177, 0, 0, 0, 4, -109, -109, 4, 0, 0, 9, 0}

	testing.expect(t, slices_equal(delta_xs(collect_deltas(&tup2)), x_vals2))
	testing.expect(t, slices_equal(delta_ys(collect_deltas(&tup2)), y_vals2))
	_, more := tuple_variation_iter_next(&tuples)
	testing.expect(t, !more)
}

@(test)
port__tables__gvar__tests__vazirmatn_var_agrave :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	agrave_glyph_var, err, has_data := gvar_glyph_variation_data(&f.gvar, font_types.Glyph_Id(2))
	if !testing.expect(t, err == nil && has_data) {
		return
	}
	tuples := tuple_variation_data_tuples(&agrave_glyph_var)
	tup1, ok1 := tuple_variation_iter_next(&tuples)
	if !testing.expect(t, ok1) {
		return
	}
	testing.expect(
		t,
		slices_equal(
			collect_deltas(&tup1),
			[]Glyph_Delta{{position = 1, x_delta = -51, y_delta = 8}, {position = 3, x_delta = -113, y_delta = 0}},
		),
	)
	tup2, ok2 := tuple_variation_iter_next(&tuples)
	if !testing.expect(t, ok2) {
		return
	}
	testing.expect(
		t,
		slices_equal(
			collect_deltas(&tup2),
			[]Glyph_Delta{{position = 1, x_delta = -54, y_delta = -1}, {position = 3, x_delta = 59, y_delta = 0}},
		),
	)
}

@(test)
port__tables__gvar__tests__vazirmatn_var_grave :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	grave_glyph_var, err, has_data := gvar_glyph_variation_data(&f.gvar, font_types.Glyph_Id(3))
	if !testing.expect(t, err == nil && has_data) {
		return
	}
	tuples := tuple_variation_data_tuples(&grave_glyph_var)
	tup1, ok1 := tuple_variation_iter_next(&tuples)
	tup2, ok2 := tuple_variation_iter_next(&tuples)
	if !testing.expect(t, ok1 && ok2) {
		return
	}
	_, more := tuple_variation_iter_next(&tuples)
	testing.expect(t, !more)
	testing.expect_value(t, len(collect_deltas(&tup1)), 8)
	testing.expect(t, slices_equal(delta_ys(collect_deltas(&tup2)), []i32{0, -20, -20, 0, 0, 0, 0, 0}))
}

Phantom_Case :: struct {
	coords: []f32,
	deltas: [4][2]f32,
}

@(test)
port__tables__gvar__tests__phantom_point_deltas :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	a_cases := [?]Phantom_Case {
		// (coords, deltas)
		{{0.0}, {{0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}}},
		{{1.0}, {{0.0, 0.0}, {59.0, 0.0}, {0.0, 9.0}, {0.0, 0.0}}},
		{{-1.0}, {{0.0, 0.0}, {-113.0, 0.0}, {0.0, -21.0}, {0.0, 0.0}}},
		{{0.5}, {{0.0, 0.0}, {29.5, 0.0}, {0.0, 4.5}, {0.0, 0.0}}},
		{{-0.5}, {{0.0, 0.0}, {-56.5, 0.0}, {0.0, -10.5}, {0.0, 0.0}}},
	}
	for c in a_cases {
		// This is simple glyph "A"
		testing.expect_value(t, compute_phantom_deltas(t, &f, c.coords, font_types.Glyph_Id(1)), c.deltas)
		// This is composite glyph "Agrave" with USE_MY_METRICS set on "A" so
		// the deltas are the same
		testing.expect_value(t, compute_phantom_deltas(t, &f, c.coords, font_types.Glyph_Id(2)), c.deltas)
	}
	grave_cases := [?]Phantom_Case {
		// (coords, deltas)
		{{0.0}, {{0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}}},
		{{1.0}, {{0.0, 0.0}, {63.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}}},
		{{-1.0}, {{0.0, 0.0}, {-96.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}}},
		{{0.5}, {{0.0, 0.0}, {31.5, 0.0}, {0.0, 0.0}, {0.0, 0.0}}},
		{{-0.5}, {{0.0, 0.0}, {-48.0, 0.0}, {0.0, 0.0}, {0.0, 0.0}}},
	}
	// This is simple glyph "grave"
	for c in grave_cases {
		testing.expect_value(t, compute_phantom_deltas(t, &f, c.coords, font_types.Glyph_Id(3)), c.deltas)
	}
}

compute_phantom_deltas :: proc(
	t: ^testing.T,
	f: ^Stand_In_Font,
	coords: []f32,
	glyph_id: font_types.Glyph_Id,
	loc := #caller_location,
) -> (
	out: [4][2]f32,
) {
	f2_coords := make([]font_types.F2_Dot14, len(coords), context.temp_allocator)
	for c, i in coords {
		f2_coords[i] = f2(c)
	}
	deltas, ok := gvar_phantom_point_deltas(&f.gvar, &f.glyf, &f.loca, f2_coords, glyph_id)
	if !testing.expect(t, ok, loc = loc) {
		return
	}
	for d, i in deltas {
		out[i] = {font_types.fixed_to_f32(d.x), font_types.fixed_to_f32(d.y)}
	}
	return out
}

// fuzzer: add with overflow when computing glyph data range
// ref: <https://g-issues.oss-fuzz.com/issues/385918147>
@(test)
port__tables__gvar__tests__avoid_data_range_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	// Construct a gvar table with data offsets that overflow
	// a u32
	buf := make([dynamic]u8, context.temp_allocator)
	// major/minor version
	gb_16(&buf, 1)
	gb_16(&buf, 0)
	// axis count
	gb_16(&buf, 0)
	// shared tuple count and offset
	gb_16(&buf, 0)
	gb_32(&buf, 0)
	// glyph count = 1
	gb_16(&buf, 1)
	// flags, bit 1 = 32 bit offsets
	gb_16(&buf, 1)
	// variation data offset
	gb_32(&buf, max(u32) - 10)
	// two 32-bit entries that overflow when added to the above offset
	gb_32(&buf, 0)
	gb_32(&buf, 11)
	gvar, err := font_read_read(Gvar, Font_Data{buf[:]})
	if !testing.expect(t, err == nil) {
		return
	}
	// don't panic with overflow!
	_, _ = gvar_data_range_for_gid(&gvar, font_types.Glyph_Id(0))
}

// Test that we select the correct component to derive metrics from,
// considering ambiguity. Only covers the shallow case.
@(test)
port__tables__gvar__tests__follow_use_my_metrics :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	// Load the font and required tables
	bytes := use_my_metrics()
	font, font_err := font_ref_make(bytes)
	if !testing.expect(t, font_err == nil) {
		return
	}
	glyf, glyf_err := stand_in_glyf(&font)
	loca, loca_err := stand_in_loca(&font)
	if !testing.expect(t, glyf_err == nil && loca_err == nil) {
		return
	}

	// Grab names for test quality-of-life and legibility
	gids := make(map[string]font_types.Glyph_Id, context.temp_allocator)
	for name, i in USE_MY_METRICS_NAMES {
		gids[name] = font_types.Glyph_Id(u32(i))
	}

	// Test various cases
	source, _, err := find_glyph_and_point_count(&glyf, &loca, gids["neither"], 5)
	testing.expect(t, err == nil)
	testing.expectf(
		t,
		source == gids["neither"],
		"a composite without any USE_MY_METRICS components should use its own metrics",
	)

	source, _, err = find_glyph_and_point_count(&glyf, &loca, gids["firstonly"], 5)
	testing.expect(t, err == nil)
	testing.expectf(
		t,
		source == gids["first"],
		"a composite with a single USE_MY_METRICS component should use that component's metrics",
	)

	source, _, err = find_glyph_and_point_count(&glyf, &loca, gids["both"], 5)
	testing.expect(t, err == nil)
	testing.expectf(
		t,
		source == gids["second"],
		"a composite with multiple USE_MY_METRICS components should use the last flagged component's metrics",
	)
}

// Deltas.

make_points :: proc(tuples: [][2]i32) -> []font_types.Point(i32) {
	out := make([]font_types.Point(i32), len(tuples), context.temp_allocator)
	for p, i in tuples {
		out[i] = {p[0], p[1]}
	}
	return out
}

fixed_point :: proc(p: font_types.Point(i32)) -> font_types.Point(font_types.Fixed) {
	return {fx(p.x), fx(p.y)}
}

// Seeds the working buffer the way `gvar_simple_deltas` does: every
// point converted to 16.16 with its explicit delta already applied, and
// `HAS_DELTA` set for the points that carry one.
make_working_points_and_flags :: proc(
	points: []font_types.Point(i32),
	deltas: []font_types.Point(i32),
) -> (
	[]font_types.Point(font_types.Fixed),
	[]Point_Flags,
) {
	n := min(len(points), len(deltas))
	working_points := make([]font_types.Point(font_types.Fixed), n, context.temp_allocator)
	for i in 0 ..< n {
		working_points[i] = font_types.point_add(fixed_point(points[i]), fixed_point(deltas[i]))
	}
	flags := make([]Point_Flags, len(deltas), context.temp_allocator)
	for delta, i in deltas {
		if delta.x != 0 || delta.y != 0 {
			flags[i] |= {.Has_Delta}
		}
	}
	return working_points, flags
}

// Runs interpolation and returns the resulting x coordinates as integers; `ok`
// is false if it fails.
interpolated_x :: proc(
	points: []font_types.Point(i32),
	deltas: []font_types.Point(i32),
	contours: []u16,
) -> (
	xs: []i32,
	ok: bool,
) {
	working, flags := make_working_points_and_flags(points, deltas)
	interpolate_deltas(points, flags, contours, working) or_return
	xs = make([]i32, len(working), context.temp_allocator)
	for p, i in working {
		xs[i] = font_types.fixed_to_i32(p.x)
	}
	return xs, true
}

@(test)
port__tables__gvar__deltas__tests__shift :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	points := make_points({{245, 630}, {260, 700}, {305, 680}})
	// Single delta triggers a full contour shift.
	deltas := make_points({{20, -10}, {0, 0}, {0, 0}})
	working_points, flags := make_working_points_and_flags(points, deltas)
	testing.expect(t, interpolate_deltas(points, flags, {2}, working_points))
	expected := []font_types.Point(font_types.Fixed) {
		fixed_point({265, 620}),
		fixed_point({280, 690}),
		fixed_point({325, 670}),
	}
	testing.expect(t, slices_equal(working_points, expected))
}

// A single reference that moves along one axis only still shifts the
// whole contour along it: the shift is skipped only when the reference did
// not move at all.
@(test)
port__tables__gvar__deltas__shift_along_one_axis_moves_the_contour :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	points := make_points({{245, 630}, {260, 700}, {305, 680}})
	deltas := make_points({{0, -10}, {0, 0}, {0, 0}})
	working_points, flags := make_working_points_and_flags(points, deltas)
	testing.expect(t, interpolate_deltas(points, flags, {2}, working_points))
	expected := []font_types.Point(font_types.Fixed) {
		fixed_point({245, 620}),
		fixed_point({260, 690}),
		fixed_point({305, 670}),
	}
	testing.expect(t, slices_equal(working_points, expected))
	deltas = make_points({{0, 0}, {0, 0}, {7, 0}})
	working_points, flags = make_working_points_and_flags(points, deltas)
	testing.expect(t, interpolate_deltas(points, flags, {2}, working_points))
	expected = []font_types.Point(font_types.Fixed) {
		fixed_point({252, 630}),
		fixed_point({267, 700}),
		fixed_point({312, 680}),
	}
	testing.expect(t, slices_equal(working_points, expected))
}

@(test)
port__tables__gvar__deltas__tests__interpolate :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	// Test taken from the spec:
	// https://learn.microsoft.com/en-us/typography/opentype/spec/gvar#inferred-deltas-for-un-referenced-point-numbers
	// with a minor adjustment to account for the precision of our fixed point math.
	points := make_points({{245, 630}, {260, 700}, {305, 680}})
	deltas := make_points({{28, -62}, {0, 0}, {-42, -57}})
	working_points, flags := make_working_points_and_flags(points, deltas)
	testing.expect(t, interpolate_deltas(points, flags, {2}, working_points))
	testing.expect_value(
		t,
		working_points[1],
		font_types.Point(font_types.Fixed) {
			font_types.fixed_from_f64(260.0 + 10.4999237060547),
			font_types.fixed_from_f64(700.0 - 57.0),
		},
	)
}

// Points below the first reference take its delta, points above the second
// take that one, and points between them are interpolated. Coordinates are
// chosen so the interpolation scale is exactly 2 and the 16.16 arithmetic
// is exact.
@(test)
port__tables__gvar__deltas__tests__interpolate_clamps_outside_the_reference_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	//                       below    ref1    between   ref2     above
	points := make_points({{0, 0}, {10, 0}, {15, 0}, {20, 0}, {30, 0}})
	deltas := make_points({{0, 0}, {4, 0}, {0, 0}, {14, 0}, {0, 0}})
	xs, ok := interpolated_x(points, deltas, {4})
	testing.expect(t, ok)
	// 0 + d1, 10 + 4, 14 + (15-10)*2, 20 + 14, 30 + d2
	testing.expect(t, slices_equal(xs, []i32{4, 14, 24, 34, 44}))
}

// A contour whose points carry no deltas at all is left exactly as it was.
@(test)
port__tables__gvar__deltas__tests__contour_without_deltas_is_untouched :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	points := make_points({{0, 0}, {10, 0}, {20, 0}})
	deltas := make_points({{0, 0}, {0, 0}, {0, 0}})
	xs, ok := interpolated_x(points, deltas, {2})
	testing.expect(t, ok)
	testing.expect(t, slices_equal(xs, []i32{0, 10, 20}))
}

// Every point having an explicit delta leaves nothing to interpolate.
@(test)
port__tables__gvar__deltas__tests__fully_referenced_contour_is_untouched :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	points := make_points({{0, 0}, {10, 0}, {20, 0}})
	deltas := make_points({{1, 0}, {2, 0}, {3, 0}})
	xs, ok := interpolated_x(points, deltas, {2})
	testing.expect(t, ok)
	testing.expect(t, slices_equal(xs, []i32{1, 12, 23}))
}

// Deltas in one contour must not leak into another.
@(test)
port__tables__gvar__deltas__tests__contours_are_independent :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	points := make_points({{0, 0}, {10, 0}, {20, 0}, {100, 0}, {110, 0}, {120, 0}})
	// Only the first contour has a delta, so it shifts as a whole while the
	// second stays put.
	deltas := make_points({{5, 0}, {0, 0}, {0, 0}, {0, 0}, {0, 0}, {0, 0}})
	xs, ok := interpolated_x(points, deltas, {2, 5})
	testing.expect(t, ok)
	testing.expect(t, slices_equal(xs, []i32{5, 15, 25, 100, 110, 120}))
}

// The points before the first referenced point wrap around and use the
// last referenced point as their other reference.
@(test)
port__tables__gvar__deltas__tests__points_before_first_reference_wrap_around :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	points := make_points({{0, 0}, {10, 0}, {20, 0}, {30, 0}})
	// References at 1 and 2; points 0 and 3 fall outside them and take the
	// delta of the nearer reference.
	deltas := make_points({{0, 0}, {6, 0}, {6, 0}, {0, 0}})
	xs, ok := interpolated_x(points, deltas, {3})
	testing.expect(t, ok)
	testing.expect(t, slices_equal(xs, []i32{6, 16, 26, 36}))
}

// When both references share a coordinate but move differently the
// inferred delta is zero, so that coordinate is left alone.
@(test)
port__tables__gvar__deltas__tests__equal_reference_coords_with_different_deltas_infer_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	points := make_points({{10, 0}, {10, 5}, {10, 10}})
	deltas := make_points({{2, 0}, {0, 0}, {6, 0}})
	working, flags := make_working_points_and_flags(points, deltas)
	testing.expect(t, interpolate_deltas(points, flags, {2}, working))
	// x: both references sit at 10 but move differently, so point 1 keeps
	// its x. y: interpolated normally, and with no y deltas it stays at 5.
	testing.expect_value(t, working[1], fixed_point({10, 5}))
}

// A contour end point that goes backwards is skipped rather than panicking
// or corrupting the points around it.
@(test)
port__tables__gvar__deltas__tests__out_of_order_contour_end_is_skipped :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	points := make_points({{0, 0}, {10, 0}, {20, 0}, {30, 0}})
	deltas := make_points({{5, 0}, {0, 0}, {0, 0}, {0, 0}})
	// The second contour ends before the first one did.
	xs, ok := interpolated_x(points, deltas, {3, 1})
	testing.expect(t, ok)
	testing.expect(t, slices_equal(xs, []i32{5, 15, 25, 35}))
}

// A contour end point past the end of the point array is reported rather
// than read out of bounds.
@(test)
port__tables__gvar__deltas__tests__contour_end_past_last_point_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	points := make_points({{0, 0}, {10, 0}})
	deltas := make_points({{5, 0}, {0, 0}})
	_, ok := interpolated_x(points, deltas, {9})
	testing.expect(t, !ok)
}

// End to end, against a real variable font.

// Vazirmatn has a single `wght` axis. Glyph 1 is a simple glyph with
// variation data, glyph 2 is a composite with variation data, and glyph 0
// is empty and has none.
VAR_GID :: 1
COMPOSITE_GID :: 2
NO_VAR_GID :: 0

// A simple glyph loaded with its point buffer sized to include the
// phantom points, as `gvar_simple_deltas` requires.
Test_Glyph :: struct {
	gvar:     Gvar,
	points:   []font_types.Point(i32),
	flags:    []Point_Flags,
	contours: []u16,
}

test_glyph_make :: proc(t: ^testing.T, f: ^Stand_In_Font, glyph_id: u32) -> (g: Test_Glyph, ok: bool) {
	found, found_ok := loca_get(&f.loca, font_types.Glyph_Id(glyph_id), &f.glyf)
	if !found_ok {
		testing.fail_now(t, "expected a simple glyph")
	}
	glyph, has_glyph := loca_glyph_into_glyph(found).?
	if !has_glyph {
		testing.fail_now(t, "expected a simple glyph")
	}
	simple, is_simple := glyph.(Simple_Glyph)
	if !is_simple {
		testing.fail_now(t, "expected a simple glyph")
	}
	n := simple_glyph_num_points(&simple)
	total := n + PHANTOM_POINT_COUNT
	points := make([]font_types.Point(i32), total, context.temp_allocator)
	flags := make([]Point_Flags, total, context.temp_allocator)
	if !testing.expect(t, simple_glyph_read_points_fast(&simple, points[:n], flags[:n]) == nil) {
		return
	}
	ends := simple_glyph_end_pts_of_contours(&simple)
	contours := make([]u16, len(ends), context.temp_allocator)
	for c, i in ends {
		contours[i] = font_types.big_endian_get(c)
	}
	return Test_Glyph{gvar = f.gvar, points = points, flags = flags, contours = contours}, true
}

test_glyph_deltas :: proc(
	t: ^testing.T,
	self: ^Test_Glyph,
	glyph_id: u32,
	coords: []font_types.F2_Dot14,
	loc := #caller_location,
) -> (
	varied: bool,
	deltas: []font_types.Point(font_types.Fixed),
) {
	total := len(self.points)
	deltas = make([]font_types.Point(font_types.Fixed), total, context.temp_allocator)
	iup := make([]font_types.Point(font_types.Fixed), total, context.temp_allocator)
	buffers := Delta_Buffers(font_types.Fixed) {
		deltas = deltas,
		iup    = iup,
	}
	ok: bool
	varied, ok = gvar_simple_deltas(
		&self.gvar,
		font_types.Glyph_Id(glyph_id),
		coords,
		self.points,
		self.flags,
		self.contours,
		&buffers,
	)
	testing.expect(t, ok, loc = loc)
	return varied, deltas
}

@(test)
port__tables__gvar__deltas__tests__simple_deltas_at_default_location_are_zero :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	glyph, glyph_ok := test_glyph_make(t, &f, VAR_GID)
	if !glyph_ok {
		return
	}
	// The glyph has variation data, but no tuple is active at the default
	// location, so every delta is zero.
	varied, deltas := test_glyph_deltas(t, &glyph, VAR_GID, {f2(0.0)})
	testing.expect(t, varied)
	testing.expect(t, all_zero(deltas))
}

@(test)
port__tables__gvar__deltas__tests__simple_deltas_at_extreme_move_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	glyph, glyph_ok := test_glyph_make(t, &f, VAR_GID)
	if !glyph_ok {
		return
	}
	varied, deltas := test_glyph_deltas(t, &glyph, VAR_GID, {f2(1.0)})
	testing.expect(t, varied)
	outline_deltas := deltas[:len(deltas) - PHANTOM_POINT_COUNT]
	testing.expect(t, !all_zero(outline_deltas), "expected at least one non-zero outline delta")
}

// Deltas scale with position along the axis: half way along moves points,
// and by less than the extreme does.
@(test)
port__tables__gvar__deltas__tests__simple_deltas_scale_along_the_axis :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	glyph, glyph_ok := test_glyph_make(t, &f, VAR_GID)
	if !glyph_ok {
		return
	}
	_, half := test_glyph_deltas(t, &glyph, VAR_GID, {f2(0.5)})
	_, full := test_glyph_deltas(t, &glyph, VAR_GID, {f2(1.0)})
	magnitude :: proc(ds: []font_types.Point(font_types.Fixed)) -> f64 {
		sum: f64
		for d in ds {
			sum += abs(font_types.fixed_to_f64(d.x)) + abs(font_types.fixed_to_f64(d.y))
		}
		return sum
	}
	half_sum, full_sum := magnitude(half), magnitude(full)
	testing.expect(t, half_sum > 0.0)
	testing.expectf(t, half_sum < full_sum, "half %v should be less than full %v", half_sum, full_sum)
}

// Repeated calls must not accumulate: each starts from a zeroed buffer.
@(test)
port__tables__gvar__deltas__tests__deltas_do_not_accumulate_across_calls :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	glyph, glyph_ok := test_glyph_make(t, &f, VAR_GID)
	if !glyph_ok {
		return
	}
	_, once := test_glyph_deltas(t, &glyph, VAR_GID, {f2(1.0)})
	_, twice := test_glyph_deltas(t, &glyph, VAR_GID, {f2(1.0)})
	testing.expect(t, slices_equal(once, twice))
}

// A glyph with no variation data reports `false` and leaves the buffer
// zeroed rather than untouched, so a reused buffer cannot leak deltas from
// a previously processed glyph.
@(test)
port__tables__gvar__deltas__tests__simple_deltas_without_variation_data_zeroes_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	glyph, glyph_ok := test_glyph_make(t, &f, VAR_GID)
	if !glyph_ok {
		return
	}
	varied, deltas := test_glyph_deltas(t, &glyph, NO_VAR_GID, {f2(1.0)})
	testing.expect(t, !varied)
	testing.expect(t, all_zero(deltas))
}

@(test)
port__tables__gvar__deltas__tests__simple_deltas_rejects_short_iup_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	points: [8]font_types.Point(i32)
	flags: [8]Point_Flags
	deltas: [8]font_types.Point(font_types.Fixed)
	iup: [4]font_types.Point(font_types.Fixed)
	buffers := Delta_Buffers(font_types.Fixed) {
		deltas = deltas[:],
		iup    = iup[:],
	}
	_, simple_ok := gvar_simple_deltas(&f.gvar, font_types.Glyph_Id(VAR_GID), {}, points[:], flags[:], {7}, &buffers)
	testing.expect(t, !simple_ok)
}

@(test)
port__tables__gvar__deltas__tests__simple_deltas_rejects_missing_phantom_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	// Fewer points than there are phantom points.
	points: [3]font_types.Point(i32)
	flags: [3]Point_Flags
	deltas: [3]font_types.Point(font_types.Fixed)
	iup: [3]font_types.Point(font_types.Fixed)
	buffers := Delta_Buffers(font_types.Fixed) {
		deltas = deltas[:],
		iup    = iup[:],
	}
	_, simple_ok := gvar_simple_deltas(&f.gvar, font_types.Glyph_Id(VAR_GID), {}, points[:], flags[:], {2}, &buffers)
	testing.expect(t, !simple_ok)
}

@(test)
port__tables__gvar__deltas__tests__composite_deltas_without_variation_data_zeroes_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	coords := []font_types.F2_Dot14{f2(0.5)}
	deltas: [8]font_types.Point(font_types.Fixed)
	for &d in deltas {
		d = {fx(7), fx(9)}
	}
	varied, composite_ok := gvar_composite_deltas(&f.gvar, font_types.Glyph_Id(NO_VAR_GID), coords, deltas[:])
	testing.expect(t, composite_ok)
	testing.expect(t, !varied)
	testing.expect(t, all_zero(deltas[:]))
}

@(test)
port__tables__gvar__deltas__tests__composite_deltas_with_variation_data_reports_true :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	coords := []font_types.F2_Dot14{f2(1.0)}
	deltas: [8]font_types.Point(font_types.Fixed)
	varied, composite_ok := gvar_composite_deltas(&f.gvar, font_types.Glyph_Id(COMPOSITE_GID), coords, deltas[:])
	testing.expect(t, composite_ok)
	testing.expect(t, varied)
}

// Deltas whose position falls past the end of the buffer are ignored
// rather than treated as an error, since a composite may legitimately have
// fewer components than the variation data describes.
@(test)
port__tables__gvar__deltas__tests__composite_deltas_tolerates_short_buffer :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	coords := []font_types.F2_Dot14{f2(1.0)}
	deltas: [1]font_types.Point(font_types.Fixed)
	_, composite_ok := gvar_composite_deltas(&f.gvar, font_types.Glyph_Id(COMPOSITE_GID), coords, deltas[:])
	testing.expect(t, composite_ok)
}

// Going through `Gvar` is the same as looking the data up and calling
// `Glyph_Variation_Data` directly.
@(test)
port__tables__gvar__deltas__tests__both_layers_agree :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	coords := []font_types.F2_Dot14{f2(0.5)}
	num_glyphs, num_err := stand_in_num_glyphs(&f.font)
	if !testing.expect(t, num_err == nil) {
		return
	}
	for g in 0 ..< u32(num_glyphs) {
		glyph_id := font_types.Glyph_Id(g)
		found := loca_get(&f.loca, glyph_id, &f.glyf) or_continue
		glyph := loca_glyph_into_glyph(found).? or_continue
		simple := glyph.(Simple_Glyph) or_continue
		count := simple_glyph_num_points(&simple) + PHANTOM_POINT_COUNT
		points := make([]font_types.Point(i32), count, context.temp_allocator)
		ends := simple_glyph_end_pts_of_contours(&simple)
		contours := make([]u16, len(ends), context.temp_allocator)
		for e, i in ends {
			contours[i] = font_types.big_endian_get(e)
		}

		through_gvar := make([]font_types.Point(font_types.Fixed), count, context.temp_allocator)
		iup := make([]font_types.Point(font_types.Fixed), count, context.temp_allocator)
		flags := make([]Point_Flags, count, context.temp_allocator)
		buffers := Delta_Buffers(font_types.Fixed) {
			deltas = through_gvar,
			iup    = iup,
		}
		had_data, simple_ok := gvar_simple_deltas(&f.gvar, glyph_id, coords, points, flags, contours, &buffers)
		if !testing.expect(t, simple_ok) {
			return
		}

		var_data, var_err, var_some := gvar_glyph_variation_data(&f.gvar, glyph_id)
		if !testing.expect(t, var_err == nil) {
			return
		}
		testing.expectf(t, had_data == var_some, "gid %d", g)
		if !var_some {
			continue
		}

		direct := make([]font_types.Point(font_types.Fixed), count, context.temp_allocator)
		iup2 := make([]font_types.Point(font_types.Fixed), count, context.temp_allocator)
		flags2 := make([]Point_Flags, count, context.temp_allocator)
		buffers2 := Delta_Buffers(font_types.Fixed) {
			deltas = direct,
			iup    = iup2,
		}
		testing.expect(t, glyph_variation_data_simple_deltas(&var_data, coords, points, flags2, contours, &buffers2))
		testing.expectf(t, slices_equal(through_gvar, direct), "gid %d", g)
	}
}

// The `Gvar` wrapper zeroes the deltas for a glyph with no variation
// data, so a reused buffer never leaks the previous glyph's values.
@(test)
port__tables__gvar__deltas__tests__a_glyph_without_data_still_zeroes :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	// Past the end of the table, so there is certainly nothing there.
	missing := font_types.Glyph_Id(0xFFFF)
	deltas := make([]font_types.Point(font_types.Fixed), 8, context.temp_allocator)
	for &d in deltas {
		d = {fx(7), fx(9)}
	}
	varied, composite_ok := gvar_composite_deltas(&f.gvar, missing, {}, deltas)
	testing.expect(t, composite_ok && !varied)
	testing.expect(t, all_zero(deltas))

	points := make([]font_types.Point(i32), 8, context.temp_allocator)
	deltas2 := make([]font_types.Point(font_types.Fixed), 8, context.temp_allocator)
	for &d in deltas2 {
		d = {fx(7), fx(9)}
	}
	iup := make([]font_types.Point(font_types.Fixed), 8, context.temp_allocator)
	flags := make([]Point_Flags, 8, context.temp_allocator)
	buffers := Delta_Buffers(font_types.Fixed) {
		deltas = deltas2,
		iup    = iup,
	}
	varied2, simple_ok := gvar_simple_deltas(&f.gvar, missing, {}, points, flags, {7}, &buffers)
	testing.expect(t, simple_ok && !varied2)
	testing.expect(t, all_zero(deltas2))
}

// Every buffer that is indexed by point is checked against the point
// count, by both entry points, before anything is written.
@(test)
port__tables__gvar__deltas__tests__short_buffers_are_rejected_by_both :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	glyph_id := font_types.Glyph_Id(2)
	var_data, var_err, var_some := gvar_glyph_variation_data(&f.gvar, glyph_id)
	if !testing.expect(t, var_err == nil && var_some) {
		return
	}
	COUNT :: 8

	// Each case leaves one buffer one element short of `points`.
	for short in ([4]string{"flags", "deltas", "iup", "points"}) {
		points := make([]font_types.Point(i32), 3 if short == "points" else COUNT, context.temp_allocator)
		flags := make([]Point_Flags, COUNT - 1 if short == "flags" else COUNT, context.temp_allocator)
		deltas := make(
			[]font_types.Point(font_types.Fixed),
			COUNT - 1 if short == "deltas" else COUNT,
			context.temp_allocator,
		)
		iup := make(
			[]font_types.Point(font_types.Fixed),
			COUNT - 1 if short == "iup" else COUNT,
			context.temp_allocator,
		)
		buffers := Delta_Buffers(font_types.Fixed) {
			deltas = deltas,
			iup    = iup,
		}
		_, gvar_ok := gvar_simple_deltas(&f.gvar, glyph_id, {}, points, flags, {7}, &buffers)
		testing.expectf(t, !gvar_ok, "Gvar accepted a short %s", short)
		testing.expectf(
			t,
			!glyph_variation_data_simple_deltas(&var_data, {}, points, flags, {7}, &buffers),
			"GlyphVariationData accepted a short %s",
			short,
		)
	}

	// The same sizes, none of them short, are accepted.
	points := make([]font_types.Point(i32), COUNT, context.temp_allocator)
	flags := make([]Point_Flags, COUNT, context.temp_allocator)
	deltas := make([]font_types.Point(font_types.Fixed), COUNT, context.temp_allocator)
	iup := make([]font_types.Point(font_types.Fixed), COUNT, context.temp_allocator)
	buffers := Delta_Buffers(font_types.Fixed) {
		deltas = deltas,
		iup    = iup,
	}
	_, gvar_ok := gvar_simple_deltas(&f.gvar, glyph_id, {}, points, flags, {7}, &buffers)
	testing.expect(t, gvar_ok)
}

// The accumulators of tuple variations.

// Dense accumulator should match iterator
@(test)
port__tables__variations__tests__accumulate_dense :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	gvar_data, err, has_data := gvar_glyph_variation_data(&f.gvar, font_types.Glyph_Id(1))
	if !testing.expect(t, err == nil && has_data) {
		return
	}
	count := 0
	for &tuple in collect_tuples(&gvar_data) {
		if !tuple_variation_has_deltas_for_all_points(&tuple) {
			continue
		}
		iter_deltas := make([dynamic][2]i32, context.temp_allocator)
		for delta in collect_deltas(&tuple) {
			append(&iter_deltas, [2]i32{delta.x_delta, delta.y_delta})
		}
		delta_buf := make([]font_types.Point(font_types.Fixed), len(iter_deltas), context.temp_allocator)
		for &d in delta_buf {
			d = {font_types.FIXED_ZERO, font_types.FIXED_ZERO}
		}
		if !testing.expect(
			t,
			tuple_variation_accumulate_dense_deltas(&tuple, delta_buf, font_types.FIXED_ONE) == nil,
		) {
			return
		}
		accum_deltas := make([][2]i32, len(delta_buf), context.temp_allocator)
		for delta, i in delta_buf {
			accum_deltas[i] = {font_types.fixed_to_i32(delta.x), font_types.fixed_to_i32(delta.y)}
		}
		testing.expect(t, slices_equal(iter_deltas[:], accum_deltas))
		count += len(iter_deltas)
	}
	testing.expect(t, count != 0)
}

// Sparse accumulator should match iterator
@(test)
port__tables__variations__tests__accumulate_sparse :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer free_all(context.temp_allocator)
	f, ok := vazirmatn_font(t)
	if !ok {
		return
	}
	gvar_data, err, has_data := gvar_glyph_variation_data(&f.gvar, font_types.Glyph_Id(2))
	if !testing.expect(t, err == nil && has_data) {
		return
	}
	count := 0
	for &tuple in collect_tuples(&gvar_data) {
		if tuple_variation_has_deltas_for_all_points(&tuple) {
			continue
		}
		iter_deltas := collect_deltas(&tuple)
		if !testing.expect(t, len(iter_deltas) > 0) {
			return
		}
		max_modified_point := 0
		for delta in iter_deltas {
			max_modified_point = max(max_modified_point, int(delta.position))
		}
		delta_buf := make([]font_types.Point(font_types.Fixed), max_modified_point + 1, context.temp_allocator)
		for &d in delta_buf {
			d = {font_types.FIXED_ZERO, font_types.FIXED_ZERO}
		}
		flags := make([]Point_Flags, len(delta_buf), context.temp_allocator)
		if !testing.expect(
			t,
			tuple_variation_accumulate_sparse_deltas(&tuple, delta_buf, flags, font_types.FIXED_ONE) == nil,
		) {
			return
		}
		accum_deltas := make([dynamic]Glyph_Delta, context.temp_allocator)
		for delta, i in delta_buf {
			if .Has_Delta in flags[i] {
				append(
					&accum_deltas,
					glyph_delta_make(
						Glyph_Delta,
						u16(i),
						font_types.fixed_to_i32(delta.x),
						font_types.fixed_to_i32(delta.y),
					),
				)
			}
		}
		testing.expect(t, slices_equal(iter_deltas, accum_deltas[:]))
		count += len(iter_deltas)
	}
	testing.expect(t, count != 0)
}

// Golden tests.
//
// The text is the golden's, line by line.

// The variable macOS fonts with a gvar table (variations-01's list), used
// only when their SHA-256 matches.
@(rodata)
extra_fonts := [?]Golden_Entry {
	{
		name = "system-sfarmenian.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/SFArmenian.ttf",
		sha256 = "0be96891f71de37d0bf3d0504c613ad852d0c04d9638dc7ba90f86a670d73904",
	},
	{
		name = "system-notosansnagmundari.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/NotoSansNagMundari-Regular.ttf",
		sha256 = "94789e3ed944ce32f1757e23df8ae3bd4d4d3c46539e8f986b02a5f8fe5954fc",
	},
	{
		name = "system-skia.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Skia.ttf",
		sha256 = "2b7486d3a830ce4b1e352717074383c686a5fe42c8721207b68fb3fdfe92b0db",
	},
}

// Glyphs dumped from the start of each table; the last glyph and the one
// past it are dumped too when the table has more.
MAX_GLYPHS :: u32(40)

err_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	return strings.to_string(b)
}

coord_sets :: proc(axis_count: int) -> [][]font_types.F2_Dot14 {
	values := [5]f32{-1.0, -0.5, 0.0, 0.3, 1.0}
	sets := make([dynamic][]font_types.F2_Dot14, context.temp_allocator)
	for v in values {
		set := make([]font_types.F2_Dot14, axis_count, context.temp_allocator)
		for &c in set {
			c = f2(v)
		}
		append(&sets, set)
	}
	if axis_count > 1 {
		for axis in 0 ..< axis_count {
			for v in ([4]f32{-1.0, -0.5, 0.3, 1.0}) {
				set := make([]font_types.F2_Dot14, axis_count, context.temp_allocator)
				set[axis] = f2(v)
				append(&sets, set)
			}
		}
	}
	return sets[:]
}

fixed_points :: proc(points: []font_types.Point(font_types.Fixed)) -> string {
	b := strings.builder_make(context.temp_allocator)
	for p, i in points {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, "%d,%d", i32(p.x), i32(p.y))
	}
	return strings.to_string(b)
}

f32_points :: proc(points: []font_types.Point(f32)) -> string {
	b := strings.builder_make(context.temp_allocator)
	for p, i in points {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, "0x%08x,0x%08x", transmute(u32)p.x, transmute(u32)p.y)
	}
	return strings.to_string(b)
}

opt_bool :: proc(v, ok: bool) -> string {
	if !ok {
		return "none"
	}
	return "true" if v else "false"
}

opt_phantom :: proc(v: [4]font_types.Point(font_types.Fixed), ok: bool) -> string {
	if !ok {
		return "none"
	}
	v := v
	return fixed_points(v[:])
}

// What the dumps need of a glyph: its points (with four zeroed phantom
// points) and contour ends, or its component count.
Shape_Simple :: struct {
	pi:       []font_types.Point(i32),
	pf:       []font_types.Point(f32),
	contours: []u16,
}

Shape_Composite :: struct {
	count: int,
}

Shape :: union {
	Shape_Simple,
	Shape_Composite,
}

shape :: proc(glyf: ^Glyf, loca: ^Loca, glyph_id: u32) -> (s: Shape, err_message: string, ok: bool) {
	found, found_ok := loca_get(loca, font_types.Glyph_Id(glyph_id), glyf)
	if !found_ok {
		return nil, "none", false
	}
	glyph, has_glyph := loca_glyph_into_glyph(found).?
	if !has_glyph {
		return Shape_Simple {
				pi = make([]font_types.Point(i32), 4, context.temp_allocator),
				pf = make([]font_types.Point(f32), 4, context.temp_allocator),
			},
			"",
			true
	}
	switch &g in glyph {
	case Simple_Glyph:
		n := simple_glyph_num_points(&g)
		pi := make([]font_types.Point(i32), n + 4, context.temp_allocator)
		pf := make([]font_types.Point(f32), n + 4, context.temp_allocator)
		flags := make([]Point_Flags, n, context.temp_allocator)
		if err := simple_glyph_read_points_fast(&g, pi[:n], flags); err != nil {
			return nil, err_text(err), false
		}
		if err := simple_glyph_read_points_fast(&g, pf[:n], flags); err != nil {
			return nil, err_text(err), false
		}
		ends := simple_glyph_end_pts_of_contours(&g)
		contours := make([]u16, len(ends), context.temp_allocator)
		for e, i in ends {
			contours[i] = font_types.big_endian_get(e)
		}
		return Shape_Simple{pi = pi, pf = pf, contours = contours}, "", true
	case Composite_Glyph:
		count := 0
		it := composite_glyph_component_glyphs_and_flags(&g)
		for _, _ in composite_glyph_component_glyphs_and_flags_next(&it) {
			count += 1
		}
		return Shape_Composite{count = count}, "", true
	}
	return
}

// Lines of one glyph, written as they are or folded into one hashed line.
Glyph_Lines :: struct {
	lines: [dynamic]string,
}

glyph_lines_line :: proc(g: ^Glyph_Lines, format: string, args: ..any) {
	append(&g.lines, fmt.tprintf(format, ..args))
}

glyph_lines_flush :: proc(g: ^Glyph_Lines, d: ^Golden_Dump, glyph_id: u32, hashed: bool) {
	if hashed {
		b := strings.builder_make(context.temp_allocator)
		for l in g.lines {
			strings.write_string(&b, l)
			strings.write_byte(&b, '\n')
		}
		golden_line(
			d,
			"glyph %d lines %d fnv=%016x",
			glyph_id,
			len(g.lines),
			fnv1a64(transmute([]u8)strings.to_string(b)),
		)
	} else {
		for l in g.lines {
			golden_line(d, "%s", l)
		}
	}
}

Outline :: struct {
	glyf: Glyf,
	loca: Loca,
}

// The three tables' procs, by the type of their first argument.
tbl_axis_count :: proc {
	gvar_axis_count,
	gvar_extended_axis_count,
	selected_gvar_axis_count,
}
tbl_shared_tuple_count :: proc {
	gvar_shared_tuple_count,
	gvar_extended_shared_tuple_count,
	selected_gvar_shared_tuple_count,
}
tbl_flags :: proc {
	gvar_flags,
	gvar_extended_flags,
	selected_gvar_flags,
}
tbl_data_array_offset :: proc {
	gvar_glyph_variation_data_array_offset,
	gvar_extended_glyph_variation_data_array_offset,
	selected_gvar_glyph_variation_data_array_offset,
}
tbl_as_bytes :: proc {
	gvar_as_bytes,
	gvar_extended_as_bytes,
	selected_gvar_as_bytes,
}
tbl_shared_tuples :: proc {
	gvar_shared_tuples,
	gvar_extended_shared_tuples,
	selected_gvar_shared_tuples,
}
tbl_for_range :: proc {
	gvar_glyph_variation_data_for_range,
	gvar_extended_glyph_variation_data_for_range,
	selected_gvar_glyph_variation_data_for_range,
}
tbl_compute_scalars :: proc {
	gvar_compute_scalars,
	gvar_extended_compute_scalars,
	selected_gvar_compute_scalars,
}
tbl_data_for_gid :: proc {
	gvar_data_for_gid,
	gvar_extended_data_for_gid,
	selected_gvar_data_for_gid,
}
tbl_glyph_variation_data :: proc {
	gvar_glyph_variation_data,
	gvar_extended_glyph_variation_data,
	selected_gvar_glyph_variation_data,
}
tbl_phantom :: proc {
	gvar_phantom_point_deltas,
	gvar_extended_phantom_point_deltas,
	selected_gvar_phantom_point_deltas,
}
tbl_phantom_with_scalars :: proc {
	gvar_phantom_point_deltas_with_scalars,
	gvar_extended_phantom_point_deltas_with_scalars,
	selected_gvar_phantom_point_deltas_with_scalars,
}
tbl_simple :: proc {
	gvar_simple_deltas,
	gvar_extended_simple_deltas,
	selected_gvar_simple_deltas,
}
tbl_simple_with_scalars :: proc {
	gvar_simple_deltas_with_scalars,
	gvar_extended_simple_deltas_with_scalars,
	selected_gvar_simple_deltas_with_scalars,
}
tbl_composite :: proc {
	gvar_composite_deltas,
	gvar_extended_composite_deltas,
	selected_gvar_composite_deltas,
}
tbl_composite_with_scalars :: proc {
	gvar_composite_deltas_with_scalars,
	gvar_extended_composite_deltas_with_scalars,
	selected_gvar_composite_deltas_with_scalars,
}

Scalar_Set :: struct {
	scalars: []font_types.Fixed,
	written: int,
}

dump_table :: proc(d: ^Golden_Dump, table: ^$T, glyph_count: u32, outline: ^Outline, hashed: bool) {
	axis_count := int(tbl_axis_count(table))
	shared_count := int(tbl_shared_tuple_count(table))
	golden_line(
		d,
		"axis_count %d shared %d glyphs %d flags %d data_offset %d bytes %d",
		axis_count,
		shared_count,
		glyph_count,
		transmute(u16)tbl_flags(table),
		tbl_data_array_offset(table),
		len(tbl_as_bytes(table)),
	)
	if shared, err := tbl_shared_tuples(table); err == nil {
		b := strings.builder_make(context.temp_allocator)
		tuples := shared_tuples_tuples(&shared)
		it := computed_array_iter(&tuples)
		first := true
		for tup, tup_err in computed_array_iter_next(&it) {
			if !first {
				strings.write_byte(&b, ' ')
			}
			first = false
			if tup_err == nil {
				tup := tup
				strings.write_byte(&b, '[')
				for v, i in tup.values {
					if i > 0 {
						strings.write_byte(&b, ',')
					}
					fmt.sbprintf(&b, "%d", i16(font_types.big_endian_get(v)))
				}
				strings.write_byte(&b, ']')
			} else {
				strings.write_string(&b, err_text(tup_err))
			}
		}
		golden_line(d, "shared_tuples %s", strings.to_string(b))
	} else {
		golden_line(d, "shared_tuples: %s", err_text(err))
	}
	if data, err := tbl_for_range(table, Range(int){0, 4}); err == nil {
		golden_line(d, "for_range 0..4 len %d", len(data.bytes))
	} else {
		golden_line(d, "for_range 0..4: %s", err_text(err))
	}
	sets := coord_sets(axis_count)
	scalar_sets := make([]Scalar_Set, len(sets), context.temp_allocator)
	for coords, k in sets {
		scalars := make([]font_types.Fixed, shared_count + 2, context.temp_allocator)
		for &s in scalars {
			s = font_types.Fixed(7)
		}
		written := tbl_compute_scalars(table, coords, scalars)
		b := strings.builder_make(context.temp_allocator)
		for s, i in scalars {
			if i > 0 {
				strings.write_byte(&b, ' ')
			}
			fmt.sbprintf(&b, "%d", i32(s))
		}
		golden_line(d, "scalars %d written %d: %s", k, written, strings.to_string(b))
		scalar_sets[k] = {scalars, written}
	}
	gids := make([dynamic]u32, context.temp_allocator)
	for g in 0 ..< min(glyph_count, MAX_GLYPHS) {
		append(&gids, g)
	}
	if glyph_count > MAX_GLYPHS {
		append(&gids, glyph_count - 1, glyph_count)
	}
	for g in gids {
		lines := Glyph_Lines {
			lines = make([dynamic]string, context.temp_allocator),
		}
		data_text: string
		if data, err, ok := tbl_data_for_gid(table, font_types.Glyph_Id(g)); err != nil {
			data_text = err_text(err)
		} else if !ok {
			data_text = "none"
		} else {
			data_text = fmt.tprintf("len %d", len(data.bytes))
		}
		var_text: string
		if v, err, found := tbl_glyph_variation_data(table, font_types.Glyph_Id(g)); err != nil {
			var_text = err_text(err)
		} else if !found {
			var_text = "none"
		} else {
			v := v
			var_text = fmt.tprintf("tuples %d", len(collect_tuples(&v)))
		}
		glyph_lines_line(&lines, "glyph %d data %s var %s", g, data_text, var_text)
		s: Shape
		s_err: string
		s_ok: bool
		if outline != nil {
			s, s_err, s_ok = shape(&outline.glyf, &outline.loca, g)
		}
		for coords, k in sets {
			scalars, written := scalar_sets[k].scalars, scalar_sets[k].written
			if outline != nil {
				plain, plain_ok := tbl_phantom(table, &outline.glyf, &outline.loca, coords, font_types.Glyph_Id(g))
				cached, cached_ok := tbl_phantom_with_scalars(
					table,
					&outline.glyf,
					&outline.loca,
					coords,
					scalars[:written],
					font_types.Glyph_Id(g),
				)
				glyph_lines_line(
					&lines,
					"%d phantom %s cached %s",
					k,
					opt_phantom(plain, plain_ok),
					opt_phantom(cached, cached_ok),
				)
			}
			if outline == nil {
				continue
			}
			if !s_ok {
				if k == 0 {
					glyph_lines_line(&lines, "outline: %s", s_err)
				}
				continue
			}
			switch shape in s {
			case Shape_Simple:
				n := len(shape.pi)
				{
					flags := make([]Point_Flags, n, context.temp_allocator)
					deltas := make([]font_types.Point(font_types.Fixed), n, context.temp_allocator)
					iup := make([]font_types.Point(font_types.Fixed), n, context.temp_allocator)
					buffers := Delta_Buffers(font_types.Fixed) {
						deltas = deltas,
						iup    = iup,
					}
					varied, ok := tbl_simple(
						table,
						font_types.Glyph_Id(g),
						coords,
						shape.pi,
						flags,
						shape.contours,
						&buffers,
					)
					glyph_lines_line(&lines, "%d simple fixed %s %s", k, opt_bool(varied, ok), fixed_points(deltas))
				}
				{
					flags := make([]Point_Flags, n, context.temp_allocator)
					deltas := make([]font_types.Point(f32), n, context.temp_allocator)
					iup := make([]font_types.Point(f32), n, context.temp_allocator)
					buffers := Delta_Buffers(f32) {
						deltas = deltas,
						iup    = iup,
					}
					varied, ok := tbl_simple_with_scalars(
						table,
						font_types.Glyph_Id(g),
						coords,
						scalars,
						shape.pf,
						flags,
						shape.contours,
						&buffers,
					)
					glyph_lines_line(&lines, "%d simple f32 %s %s", k, opt_bool(varied, ok), f32_points(deltas))
				}
			case Shape_Composite:
				{
					deltas := make([]font_types.Point(font_types.Fixed), shape.count + 4, context.temp_allocator)
					varied, ok := tbl_composite(table, font_types.Glyph_Id(g), coords, deltas)
					glyph_lines_line(&lines, "%d composite fixed %s %s", k, opt_bool(varied, ok), fixed_points(deltas))
				}
				{
					deltas := make([]font_types.Point(f32), shape.count + 4, context.temp_allocator)
					varied, ok := tbl_composite_with_scalars(table, font_types.Glyph_Id(g), coords, scalars, deltas)
					glyph_lines_line(&lines, "%d composite f32 %s %s", k, opt_bool(varied, ok), f32_points(deltas))
				}
			}
		}
		glyph_lines_flush(&lines, d, g, hashed)
	}
}

dump_font_bytes :: proc(d: ^Golden_Dump, bytes_: []u8, hashed: bool) {
	font, font_err := font_ref_from_index(bytes_, 0)
	if font_err != nil {
		golden_line(d, "font: %s", err_text(font_err))
		return
	}
	outline_value: Outline
	outline: ^Outline
	glyf, glyf_err := stand_in_glyf(&font)
	loca, loca_err := stand_in_loca(&font)
	if glyf_err != nil {
		golden_line(d, "outline: %s", err_text(glyf_err))
	} else if loca_err != nil {
		golden_line(d, "outline: %s", err_text(loca_err))
	} else {
		outline_value = Outline{glyf, loca}
		outline = &outline_value
	}
	if table, err := stand_in_selected_gvar(&font); err == nil {
		_, is_extended := table.(Gvar_Extended)
		golden_line(d, "table selected %s", "GVAR" if is_extended else "gvar")
		table := table
		dump_table(d, &table, selected_gvar_glyph_count(&table), outline, hashed)
	} else {
		golden_line(d, "table selected: %s", err_text(err))
	}
	if table, err := stand_in_gvar(&font); err == nil {
		golden_line(d, "table gvar")
		table := table
		dump_table(d, &table, u32(gvar_glyph_count(&table)), outline, hashed)
	} else {
		golden_line(d, "table gvar: %s", err_text(err))
	}
	if table, err := table_provider_expect_table(&font, Gvar_Extended); err == nil {
		golden_line(d, "table GVAR")
		table := table
		dump_table(d, &table, font_types.uint24_to_u32(gvar_extended_glyph_count(&table)), outline, hashed)
	} else {
		golden_line(d, "table GVAR: %s", err_text(err))
	}
}

@(test)
port__tables__gvar__goldens_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for s in stand_ins() {
		d := golden_dump_make()
		golden_line(&d, "bytes %d fnv=%016x", len(s.bytes), fnv1a64(s.bytes))
		dump_font_bytes(&d, s.bytes, false)
		golden_expect(t, fmt.tprintf("gvar-01/%s.gvar.txt", s.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
	}
	free_all(context.temp_allocator)
	entries := make([dynamic]Golden_Entry, context.allocator)
	defer delete(entries)
	append(&entries, ..golden_corpus[:])
	append(&entries, ..extra_fonts[:])
	for entry in entries {
		data := golden_read(t, entry) or_continue
		defer delete(data)
		d := golden_dump_make()
		dump_font_bytes(&d, data, entry.source == .System)
		golden_expect(t, fmt.tprintf("gvar-01/%s.gvar.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		free_all(context.temp_allocator)
	}
}
