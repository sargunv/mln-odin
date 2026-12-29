#+test
#+private file
package mln_third_party_read_fonts

// The oracle writes the fonts, testdata/cmap-01/standin-*.ttf, and checks them
// against the asserts below (testdata/cmap-01/README.md). The procs below build
// the same subtables as the oracle's.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// ---- big-endian values appended to a byte buffer ----

be_u8 :: proc(b: ^[dynamic]u8, v: u8) {
	append(b, v)
}

be_u16 :: proc(b: ^[dynamic]u8, v: u16) {
	append(b, u8(v >> 8), u8(v))
}

be_i16 :: proc(b: ^[dynamic]u8, v: i16) {
	be_u16(b, u16(v))
}

be_u24 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 16), u8(v >> 8), u8(v))
}

be_u32 :: proc(b: ^[dynamic]u8, v: u32) {
	append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

// Overwrites the four bytes at `at` with `v`.
put_u32 :: proc(b: []u8, at: int, v: u32) {
	b[at] = u8(v >> 24)
	b[at + 1] = u8(v >> 16)
	b[at + 2] = u8(v >> 8)
	b[at + 3] = u8(v)
}

// Each `u16` of `words`, big-endian.
words_bytes :: proc(words: []u16) -> []u8 {
	b: [dynamic]u8
	for w in words {
		be_u16(&b, w)
	}
	return b[:]
}

// `format12`: a format 12 subtable of one group per (codepoint, glyph).
format12 :: proc(pairs: [][2]u32) -> []u8 {
	b: [dynamic]u8
	be_u16(&b, 12)
	be_u16(&b, 0)
	be_u32(&b, 16 + 12 * u32(len(pairs)))
	be_u32(&b, 0)
	be_u32(&b, u32(len(pairs)))
	for p in pairs {
		be_u32(&b, p[0])
		be_u32(&b, p[0])
		be_u32(&b, p[1])
	}
	return b[:]
}

// A format 14 (`wide` false) or 15 subtable of one selector record: the
// default UVS codepoints (each a range of one) and the non-default mappings.
// An empty list leaves its offset null. The default table follows the
// record, then the non-default one.
uvs_build :: proc(wide: bool, selector: u32, defaults: []u32, mappings: [][2]u32) -> [dynamic]u8 {
	b: [dynamic]u8
	be_u16(&b, 15 if wide else 14)
	be_u32(&b, 0)
	be_u32(&b, 1)
	be_u24(&b, selector)
	be_u32(&b, 0)
	be_u32(&b, 0)
	if len(defaults) != 0 {
		put_u32(b[:], 13, u32(len(b)))
		be_u32(&b, u32(len(defaults)))
		for cp in defaults {
			be_u24(&b, cp)
			be_u8(&b, 0)
		}
	}
	if len(mappings) != 0 {
		put_u32(b[:], 17, u32(len(b)))
		be_u32(&b, u32(len(mappings)))
		for m in mappings {
			be_u24(&b, m[0])
			if wide {
				be_u24(&b, m[1])
			} else {
				be_u16(&b, u16(m[1]))
			}
		}
	}
	put_u32(b[:], 2, u32(len(b)))
	return b
}

// `format14`.
format14 :: proc(selector: u32, defaults: []u32, mappings: [][2]u32) -> []u8 {
	return uvs_build(false, selector, defaults, mappings)[:]
}

// `format15`.
format15 :: proc(selector: u32, defaults: []u32, mappings: [][2]u32) -> [dynamic]u8 {
	return uvs_build(true, selector, defaults, mappings)
}

Table_Record :: struct {
	platform: u16,
	encoding: u16,
	data:     []u8,
}

// `table`: a cmap of the records, the subtables following the records in
// order.
cmap_table :: proc(records: []Table_Record) -> []u8 {
	b: [dynamic]u8
	be_u16(&b, 0)
	be_u16(&b, u16(len(records)))
	offset := 4 + 8 * u32(len(records))
	for r in records {
		be_u16(&b, r.platform)
		be_u16(&b, r.encoding)
		be_u32(&b, offset)
		offset += u32(len(r.data))
	}
	for r in records {
		append(&b, ..r.data)
	}
	return b[:]
}

// `repetitive_cmap4`: overlapping, repeated and backwards format 4 segments
// over 6..=64, deltas and range offsets 0.
repetitive_cmap4 :: proc() -> []u8 {
	SEGMENTS :: [7][2]u16{{6, 32}, {6, 32}, {10, 20}, {30, 64}, {40, 50}, {60, 33}, {64, 64}}
	segments := SEGMENTS
	b: [dynamic]u8
	be_u16(&b, 4)
	be_u16(&b, 16 + 8 * len(segments))
	be_u16(&b, 0)
	be_u16(&b, 2 * len(segments))
	be_u16(&b, 0)
	be_u16(&b, 0)
	be_u16(&b, 0)
	for s in segments {
		be_u16(&b, s[1])
	}
	be_u16(&b, 0)
	for s in segments {
		be_u16(&b, s[0])
	}
	for _ in 0 ..< 2 * len(segments) {
		be_u16(&b, 0)
	}
	return b[:]
}

// ---- The tests' own helpers ----

// A stand-in font of testdata/cmap-01 (free with `delete`).
read_standin :: proc(t: ^testing.T, name: string, loc := #caller_location) -> (data: []u8, ok: bool) {
	path := testkit.package_file(fmt.tprintf("testdata/cmap-01/%s", name))
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err), loc = loc)
		return nil, false
	}
	return data, true
}

// The cmap table of the font in `data`; fails the test when it does not read.
standin_cmap :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (cmap: Cmap, ok: bool) {
	font, err := font_ref_make(data)
	if !testing.expectf(t, err == nil, "FontRef::new: %v", err, loc = loc) {
		return {}, false
	}
	cmap, err = table_provider_expect_table(&font, Cmap)
	if !testing.expectf(t, err == nil, "cmap: %v", err, loc = loc) {
		return {}, false
	}
	return cmap, true
}

find_cmap4 :: proc(cmap: ^Cmap) -> (table: Cmap4, ok: bool) {
	for record in cmap_encoding_records(cmap) {
		subtable, err := encoding_record_subtable(record, cmap_offset_data(cmap))
		if err != nil {
			continue
		}
		if t, is := subtable.(Cmap4); is {
			return t, true
		}
	}
	return
}

find_cmap12 :: proc(cmap: ^Cmap) -> (table: Cmap12, ok: bool) {
	for record in cmap_encoding_records(cmap) {
		subtable, err := encoding_record_subtable(record, cmap_offset_data(cmap))
		if err != nil {
			continue
		}
		if t, is := subtable.(Cmap12); is {
			return t, true
		}
	}
	return
}

find_cmap14 :: proc(cmap: ^Cmap) -> (table: Cmap14, ok: bool) {
	for record in cmap_encoding_records(cmap) {
		subtable, err := encoding_record_subtable(record, cmap_offset_data(cmap))
		if err != nil {
			continue
		}
		if t, is := subtable.(Cmap14); is {
			return t, true
		}
	}
	return
}

// `assert_eq!(lookup, Some(GlyphId::new(want)))`.
expect_glyph :: proc(t: ^testing.T, glyph: font_types.Glyph_Id, ok: bool, want: u32, loc := #caller_location) {
	testing.expectf(t, ok && u32(glyph) == want, "got (%d, %v), want Some(%d)", u32(glyph), ok, want, loc = loc)
}

// `assert_eq!(lookup, None)`.
expect_no_glyph :: proc(t: ^testing.T, glyph: font_types.Glyph_Id, ok: bool, loc := #caller_location) {
	testing.expectf(t, !ok, "got Some(%d), want None", u32(glyph), loc = loc)
}

// `assert_eq!(lookup, Some(want))`.
expect_variant :: proc(t: ^testing.T, v: Map_Variant, ok: bool, want: Map_Variant, loc := #caller_location) {
	testing.expectf(t, ok && v == want, "got (%v, %v), want Some(%v)", v, ok, want, loc = loc)
}

// `assert_eq!(lookup, None)`.
expect_no_variant :: proc(t: ^testing.T, v: Map_Variant, ok: bool, loc := #caller_location) {
	testing.expectf(t, !ok, "got Some(%v), want None", v, loc = loc)
}

// `iter.collect::<Vec<_>>()` of (codepoint, glyph) pairs, as `u32`s.
collect_pairs :: proc(
	iter: $I,
	next: proc(_: ^I) -> (u32, font_types.Glyph_Id, bool),
	allocator := context.temp_allocator,
) -> [][2]u32 {
	iter := iter
	out := make([dynamic][2]u32, allocator)
	for {
		cp, gid, ok := next(&iter)
		if !ok {
			break
		}
		append(&out, [2]u32{cp, u32(gid)})
	}
	return out[:]
}

// `iter.count()` of (codepoint, glyph) pairs.
count_pairs :: proc(iter: $I, next: proc(_: ^I) -> (u32, font_types.Glyph_Id, bool)) -> int {
	iter := iter
	n := 0
	for {
		_, _, ok := next(&iter)
		if !ok {
			return n
		}
		n += 1
	}
}

Uvs_Triple :: struct {
	codepoint: u32,
	selector:  u32,
	variant:   Map_Variant,
}

// `iter.collect::<Vec<_>>()` of UVS triples.
collect_uvs :: proc(iter: Uvs_Subtable_Iter) -> []Uvs_Triple {
	iter := iter
	out := make([dynamic]Uvs_Triple, context.temp_allocator)
	for {
		cp, sel, v, ok := uvs_subtable_iter_next(&iter)
		if !ok {
			break
		}
		append(&out, Uvs_Triple{cp, sel, v})
	}
	return out[:]
}

expect_triples :: proc(t: ^testing.T, got: []Uvs_Triple, want: []Uvs_Triple, loc := #caller_location) {
	equal := len(got) == len(want)
	for i in 0 ..< min(len(got), len(want)) {
		equal = equal && got[i] == want[i]
	}
	testing.expectf(t, equal, "got %v, want %v", got, want, loc = loc)
}

expect_pairs :: proc(t: ^testing.T, got: [][2]u32, want: [][2]u32, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "got %v, want %v", got, want, loc = loc)
}

// A malformed subtable with overlapping ranges must map the same glyphs
// in a batch as one lookup at a time.
// <https://github.com/googlefonts/fontations/pull/2261#discussion_r4305236270>
overlapping_orders := [4][]u32{{65, 70}, {70, 65, 71, 74}, {65, 69, 70, 75, 76, 80, 81}, {80, 75, 70, 65, 66, 74}}

@(test)
port__tables__cmap__tests__cached_format12_agrees_with_lookup_on_overlapping_groups :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Groups (65..=75 from glyph 1) and (70..=80 from glyph 100).
	data: [dynamic]u8
	defer delete(data)
	append(&data, 0, 12, 0, 0)
	be_u32(&data, 16 + 2 * 12)
	be_u32(&data, 0)
	be_u32(&data, 2)
	for g in ([2][3]u32{{65, 75, 1}, {70, 80, 100}}) {
		be_u32(&data, g[0])
		be_u32(&data, g[1])
		be_u32(&data, g[2])
	}
	cmap, err := font_read_read(Cmap12, Font_Data{data[:]})
	testing.expect_value(t, err, nil)
	// The search reaches the first group for 65 and the second for 70.
	gid, ok := cmap12_map_codepoint(&cmap, 65)
	expect_glyph(t, gid, ok, 1)
	gid, ok = cmap12_map_codepoint(&cmap, 70)
	expect_glyph(t, gid, ok, 100)
	for order in overlapping_orders {
		cached: Maybe(Cmap12_Group)
		for codepoint in order {
			got, got_ok := cmap12_map_codepoint_cached(&cmap, codepoint, &cached)
			want, want_ok := cmap12_map_codepoint(&cmap, codepoint)
			testing.expectf(
				t,
				got == want && got_ok == want_ok,
				"%d in %v: got (%d, %v), want (%d, %v)",
				codepoint,
				order,
				u32(got),
				got_ok,
				u32(want),
				want_ok,
			)
		}
	}
}

@(test)
port__tables__cmap__tests__cached_format4_agrees_with_lookup_on_overlapping_segments :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Segments 65..=75 to glyphs from 1 and 70..=80 to glyphs from 100,
	// and the 0xFFFF segment every format 4 subtable ends with.
	Segment :: struct {
		start, end: u16,
		delta:      i16,
	}
	segments := [3]Segment{{65, 75, -64}, {70, 80, 30}, {0xFFFF, 0xFFFF, 1}}
	seg_count := u16(len(segments))
	data: [dynamic]u8
	defer delete(data)
	append(&data, 0, 4)
	be_u16(&data, 16 + 8 * seg_count)
	be_u16(&data, 0)
	be_u16(&data, 2 * seg_count)
	// Search range, entry selector and range shift, which lookups ignore.
	append(&data, 0, 4, 0, 1, 0, 2)
	for s in segments {
		be_u16(&data, s.end)
	}
	be_u16(&data, 0)
	for s in segments {
		be_u16(&data, s.start)
	}
	for s in segments {
		be_i16(&data, s.delta)
	}
	for _ in segments {
		be_u16(&data, 0)
	}
	cmap, err := font_read_read(Cmap4, Font_Data{data[:]})
	testing.expect_value(t, err, nil)
	gid, ok := cmap4_map_codepoint(&cmap, 65)
	expect_glyph(t, gid, ok, 1)
	gid, ok = cmap4_map_codepoint(&cmap, 70)
	expect_glyph(t, gid, ok, 100)
	for order in overlapping_orders {
		cached: Maybe(Cmap4_Segment)
		for codepoint in order {
			got, got_ok := cmap4_map_codepoint_cached(&cmap, codepoint, &cached)
			want, want_ok := cmap4_map_codepoint(&cmap, codepoint)
			testing.expectf(
				t,
				got == want && got_ok == want_ok,
				"%d in %v: got (%d, %v), want (%d, %v)",
				codepoint,
				order,
				u32(got),
				got_ok,
				u32(want),
				want_ok,
			)
		}
	}
}

// A search that passes a segment on its way right reaches the segment it
// finds only from one past the passed segment's end: with overlapping
// segments 35..=50 (delta 100) and 45..=60 (delta 200), 55 is found in the
// second after passing the first, so a cached 45..=60 must not answer 50,
// which the search finds in 35..=50.
@(test)
port__tables__cmap__cached_format4_reach_starts_past_the_segments_passed :: proc(t: ^testing.T) {
	testkit.begin(t)
	Segment :: struct {
		start, end: u16,
		delta:      i16,
	}
	segments := [5]Segment{{10, 20, 0}, {30, 40, 0}, {35, 50, 100}, {45, 60, 200}, {0xFFFF, 0xFFFF, 1}}
	seg_count := u16(len(segments))
	data: [dynamic]u8
	defer delete(data)
	append(&data, 0, 4)
	be_u16(&data, 16 + 8 * seg_count)
	be_u16(&data, 0)
	be_u16(&data, 2 * seg_count)
	append(&data, 0, 8, 0, 2, 0, 2)
	for s in segments {
		be_u16(&data, s.end)
	}
	be_u16(&data, 0)
	for s in segments {
		be_u16(&data, s.start)
	}
	for s in segments {
		be_i16(&data, s.delta)
	}
	for _ in segments {
		be_u16(&data, 0)
	}
	cmap, err := font_read_read(Cmap4, Font_Data{data[:]})
	testing.expect_value(t, err, nil)
	gid, ok := cmap4_map_codepoint(&cmap, 50)
	expect_glyph(t, gid, ok, 150)
	gid, ok = cmap4_map_codepoint(&cmap, 55)
	expect_glyph(t, gid, ok, 255)
	cached: Maybe(Cmap4_Segment)
	for codepoint in ([3]u32{55, 50, 51}) {
		got, got_ok := cmap4_map_codepoint_cached(&cmap, codepoint, &cached)
		want, want_ok := cmap4_map_codepoint(&cmap, codepoint)
		testing.expectf(
			t,
			got == want && got_ok == want_ok,
			"%d: got (%d, %v), want (%d, %v)",
			codepoint,
			u32(got),
			got_ok,
			u32(want),
			want_ok,
		)
	}
}

// The format 12 counterpart: groups 35..=50 (from glyph 100) and 45..=60
// (from glyph 200), where 55 is found in the second after passing the first.
@(test)
port__tables__cmap__cached_format12_reach_starts_past_the_groups_passed :: proc(t: ^testing.T) {
	testkit.begin(t)
	groups := [4][3]u32{{10, 20, 1}, {30, 40, 20}, {35, 50, 100}, {45, 60, 200}}
	data: [dynamic]u8
	defer delete(data)
	append(&data, 0, 12, 0, 0)
	be_u32(&data, 16 + u32(len(groups)) * 12)
	be_u32(&data, 0)
	be_u32(&data, u32(len(groups)))
	for g in groups {
		be_u32(&data, g[0])
		be_u32(&data, g[1])
		be_u32(&data, g[2])
	}
	cmap, err := font_read_read(Cmap12, Font_Data{data[:]})
	testing.expect_value(t, err, nil)
	gid, ok := cmap12_map_codepoint(&cmap, 50)
	expect_glyph(t, gid, ok, 115)
	gid, ok = cmap12_map_codepoint(&cmap, 55)
	expect_glyph(t, gid, ok, 210)
	cached: Maybe(Cmap12_Group)
	for codepoint in ([3]u32{55, 50, 51}) {
		got, got_ok := cmap12_map_codepoint_cached(&cmap, codepoint, &cached)
		want, want_ok := cmap12_map_codepoint(&cmap, codepoint)
		testing.expectf(
			t,
			got == want && got_ok == want_ok,
			"%d: got (%d, %v), want (%d, %v)",
			codepoint,
			u32(got),
			got_ok,
			u32(want),
			want_ok,
		)
	}
}

@(test)
port__tables__cmap__tests__cmap15_variants_and_iteration :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := format15(0xe0100, {65}, {{66, 65536}, {67, 70000}, {68, 0xffffff}})
	defer delete(data)
	table, err := font_read_read(Cmap15, Font_Data{data[:]})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, int(cmap15_length(&table)), len(data))
	subtable := uvs_subtable_from_cmap15(table)
	testing.expect_value(t, subtable.format, 15)
	expected := [4]Uvs_Triple {
		{65, 0xe0100, Map_Variant_Use_Default{}},
		{66, 0xe0100, font_types.Glyph_Id(65536)},
		{67, 0xe0100, font_types.Glyph_Id(70000)},
		{68, 0xe0100, font_types.Glyph_Id(0xffffff)},
	}
	expect_triples(t, collect_uvs(uvs_subtable_iter(&subtable)), expected[:])
	for e in expected {
		v, ok := uvs_subtable_map_variant(&subtable, e.codepoint, e.selector)
		expect_variant(t, v, ok, e.variant)
	}
	v, ok := uvs_subtable_map_variant(&subtable, 69, 0xe0100)
	expect_no_variant(t, v, ok)
	v, ok = uvs_subtable_map_variant(&subtable, 66, 0xe0101)
	expect_no_variant(t, v, ok)
	mappings, mappings_err, has_mappings := variation_selector15_non_default_uvs(
		cmap15_var_selector(&table)[0],
		cmap15_offset_data(&table),
	)
	testing.expect(t, has_mappings && mappings_err == nil)
	testing.expect_value(t, len(non_default_uvs24_uvs_mapping(&mappings)), 3)
	testing.expect_value(t, size_of(Uvs_Mapping24), 6)
	limits := Cmap_Iter_Limits {
		max_char    = 0,
		glyph_count = 1,
	}
	expect_triples(t, collect_uvs(uvs_subtable_iter_with_limits(&subtable, limits)), expected[:2])
	empty_data := format15(0xe0100, {}, {})
	defer delete(empty_data)
	empty_table, empty_err := font_read_read(Cmap15, Font_Data{empty_data[:]})
	testing.expect_value(t, empty_err, nil)
	empty := uvs_subtable_from_cmap15(empty_table)
	testing.expect_value(t, len(collect_uvs(uvs_subtable_iter(&empty))), 0)
	v, ok = uvs_subtable_map_variant(&empty, 65, 0xe0100)
	expect_no_variant(t, v, ok)
}

@(test)
port__tables__cmap__tests__cmap15_malformed_arrays_and_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := format15(0xe0100, {65}, {{66, 70000}})
	defer delete(data)
	_, short_err := font_read_read(Cmap15, Font_Data{data[:9]})
	testing.expect(t, short_err != nil)
	// An incomplete non-default mapping must not hide a valid default UVS.
	pop(&data)
	table, err := font_read_read(Cmap15, Font_Data{data[:]})
	testing.expect_value(t, err, nil)
	subtable := uvs_subtable_from_cmap15(table)
	v, ok := uvs_subtable_map_variant(&subtable, 65, 0xe0100)
	expect_variant(t, v, ok, Map_Variant_Use_Default{})
	v, ok = uvs_subtable_map_variant(&subtable, 66, 0xe0100)
	expect_no_variant(t, v, ok)
	testing.expect_value(t, len(collect_uvs(uvs_subtable_iter(&subtable))), 1)
	put_u32(data[:], 17, max(u32))
	table, err = font_read_read(Cmap15, Font_Data{data[:]})
	testing.expect_value(t, err, nil)
	subtable = uvs_subtable_from_cmap15(table)
	v, ok = uvs_subtable_map_variant(&subtable, 66, 0xe0100)
	expect_no_variant(t, v, ok)
	testing.expect_value(t, len(collect_uvs(uvs_subtable_iter(&subtable))), 1)
	put_u32(data[:], 6, max(u32))
	table, err = font_read_read(Cmap15, Font_Data{data[:]})
	testing.expect_value(t, err, nil)
	subtable = uvs_subtable_from_cmap15(table)
	testing.expect_value(t, len(collect_uvs(uvs_subtable_iter(&subtable))), 0)
	v, ok = uvs_subtable_map_variant(&subtable, 65, 0xe0100)
	expect_no_variant(t, v, ok)
}

@(test)
port__tables__cmap__tests__prefer_cmap15_over_cmap14 :: proc(t: ^testing.T) {
	testkit.begin(t)
	old := format14(0xe0100, {}, {{65, 1}})
	defer delete(old, context.allocator)
	new := format15(0xe0100, {}, {{65, 70000}})
	defer delete(new)
	orders := [2][2]Table_Record{{{0, 5, old}, {0, 5, new[:]}}, {{0, 5, new[:]}, {0, 5, old}}}
	for &records in orders {
		data := cmap_table(records[:])
		defer delete(data, context.allocator)
		cmap, err := font_read_read(Cmap, Font_Data{data})
		testing.expect_value(t, err, nil)
		_, selected, found := cmap_uvs_subtable(&cmap)
		testing.expect(t, found)
		testing.expect_value(t, selected.format, 15)
		v, ok := uvs_subtable_map_variant(&selected, 65, 0xe0100)
		expect_variant(t, v, ok, font_types.Glyph_Id(70000))
	}
}

@(test)
port__tables__cmap__tests__map_codepoints :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		font_data, read_ok := read_standin(t, "standin-vazirmatn-var.ttf")
		if !read_ok {
			return
		}
		defer delete(font_data)
		cmap, ok := standin_cmap(t, font_data)
		if !ok {
			return
		}
		gid, found := cmap_map_codepoint(&cmap, 'A')
		expect_glyph(t, gid, found, 1)
		gid, found = cmap_map_codepoint(&cmap, 'À')
		expect_glyph(t, gid, found, 2)
		gid, found = cmap_map_codepoint(&cmap, '`')
		expect_glyph(t, gid, found, 3)
		gid, found = cmap_map_codepoint(&cmap, 'B')
		expect_no_glyph(t, gid, found)
	}
	{
		font_data, read_ok := read_standin(t, "standin-simple-glyf.ttf")
		if !read_ok {
			return
		}
		defer delete(font_data)
		cmap, ok := standin_cmap(t, font_data)
		if !ok {
			return
		}
		gid, found := cmap_map_codepoint(&cmap, ' ')
		expect_glyph(t, gid, found, 1)
		gid, found = cmap_map_codepoint(&cmap, 0xE)
		expect_glyph(t, gid, found, 2)
		gid, found = cmap_map_codepoint(&cmap, 'B')
		expect_no_glyph(t, gid, found)
	}
	{
		cmap0_data := cmap0_data()
		defer delete(cmap0_data, context.allocator)
		cmap, err := font_read_read(Cmap, Font_Data{cmap0_data})
		testing.expect_value(t, err, nil)
		gid, found := cmap_map_codepoint(&cmap, 0)
		expect_glyph(t, gid, found, 0)
		gid, found = cmap_map_codepoint(&cmap, ' ')
		expect_glyph(t, gid, found, 178)
		gid, found = cmap_map_codepoint(&cmap, 'r')
		expect_glyph(t, gid, found, 193)
		gid, found = cmap_map_codepoint(&cmap, 'X')
		expect_glyph(t, gid, found, 13)
		gid, found = cmap_map_codepoint(&cmap, 255)
		expect_glyph(t, gid, found, 3)
	}
	{
		cmap6_data: [dynamic]u8
		defer delete(cmap6_data)
		be_u16(&cmap6_data, 0) // version
		be_u16(&cmap6_data, 1) // numTables
		be_u16(&cmap6_data, 1) // platformID
		be_u16(&cmap6_data, 0) // encodingID
		be_u32(&cmap6_data, 12) // subtableOffset
		be_u16(&cmap6_data, 6) // format
		be_u16(&cmap6_data, 32) // length
		be_u16(&cmap6_data, 0) // language
		be_u16(&cmap6_data, 32) // firstCode
		be_u16(&cmap6_data, 5) // entryCount
		for g in ([5]u16{10, 15, 7, 20, 4}) { 	// glyphIDArray
			be_u16(&cmap6_data, g)
		}
		cmap, err := font_read_read(Cmap, Font_Data{cmap6_data[:]})
		testing.expect_value(t, err, nil)
		gid, found := cmap_map_codepoint(&cmap, 0)
		expect_no_glyph(t, gid, found)
		gid, found = cmap_map_codepoint(&cmap, 31)
		expect_no_glyph(t, gid, found)
		gid, found = cmap_map_codepoint(&cmap, 33)
		expect_glyph(t, gid, found, 15)
		gid, found = cmap_map_codepoint(&cmap, 35)
		expect_glyph(t, gid, found, 20)
		gid, found = cmap_map_codepoint(&cmap, 36)
		expect_glyph(t, gid, found, 4)
		gid, found = cmap_map_codepoint(&cmap, 50)
		expect_no_glyph(t, gid, found)
	}
}

@(test)
port__tables__cmap__tests__map_variants :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-cmap14-font1.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap, ok := standin_cmap(t, font_data)
	if !ok {
		return
	}
	cmap14, found := find_cmap14(&cmap)
	if !testing.expect(t, found) {
		return
	}
	selector := u32('\U000e0100')
	v, has := cmap14_map_variant(&cmap14, 'a', selector)
	expect_no_variant(t, v, has)
	v, has = cmap14_map_variant(&cmap14, 0x4e00, selector)
	expect_variant(t, v, has, Map_Variant_Use_Default{})
	v, has = cmap14_map_variant(&cmap14, 0x4e06, selector)
	expect_variant(t, v, has, Map_Variant_Use_Default{})
	v, has = cmap14_map_variant(&cmap14, 0x4e08, selector)
	expect_variant(t, v, has, font_types.Glyph_Id(25))
	v, has = cmap14_map_variant(&cmap14, 0x4e09, selector)
	expect_variant(t, v, has, font_types.Glyph_Id(26))
}

@(test)
port__tables__cmap__tests__cmap0_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := cmap0_data()
	defer delete(data, context.allocator)
	cmap, err := font_read_read(Cmap, Font_Data{data})
	testing.expect_value(t, err, nil)
	subtable, sub_err := cmap_subtable(&cmap, 0)
	testing.expect_value(t, sub_err, nil)
	cmap0, is0 := subtable.(Cmap0)
	if !testing.expect(t, is0, "expected format 0") {
		return
	}
	mappings := collect_pairs(cmap0_iter(&cmap0), cmap0_iter_next)
	if !testing.expect_value(t, len(mappings), 256) {
		return
	}
	testing.expect_value(t, mappings[0], [2]u32{0, u32(font_types.GLYPH_ID_NOTDEF)})
	testing.expect_value(t, mappings[32], [2]u32{32, 178})
	testing.expect_value(t, mappings[255], [2]u32{255, 3})
	for m, index in mappings {
		testing.expect_value(t, m[0], u32(index))
		gid, ok := cmap0_map_codepoint(&cmap0, m[0])
		expect_glyph(t, gid, ok, m[1])
	}
	expect_pairs(t, collect_pairs(cmap_subtable_iter(&subtable), cmap_subtable_iter_next), mappings)
	expect_pairs(
		t,
		collect_pairs(cmap_subtable_iter_with_limits(&subtable, CMAP_ITER_LIMITS_DEFAULT), cmap_subtable_iter_next),
		mappings,
	)
	// `iter.nth(255)`: skips 255 items and returns the next.
	iter := cmap0_iter(&cmap0)
	for _ in 0 ..< 255 {
		cmap0_iter_next(&iter)
	}
	cp, gid, ok := cmap0_iter_next(&iter)
	testing.expect(t, ok && cp == 255 && u32(gid) == 3)
	_, _, ok = cmap0_iter_next(&iter)
	testing.expect(t, !ok)
	_, _, ok = cmap0_iter_next(&iter)
	testing.expect(t, !ok)
}

@(test)
port__tables__cmap__tests__cmap4_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	for case_ in ([2]struct {
			name:  string,
			count: int,
		}{{"standin-vazirmatn-var.ttf", 4}, {"standin-simple-glyf.ttf", 3}}) {
		font_data := read_standin(t, case_.name) or_continue
		defer delete(font_data)
		cmap := standin_cmap(t, font_data) or_continue
		cmap4, found := find_cmap4(&cmap)
		if !testing.expect(t, found) {
			continue
		}
		count := 0
		iter := cmap4_iter(&cmap4)
		for {
			codepoint, glyph_id, next_ok := cmap4_iter_next(&iter)
			if !next_ok {
				break
			}
			gid, mapped := cmap4_map_codepoint(&cmap4, codepoint)
			expect_glyph(t, gid, mapped, u32(glyph_id))
			count += 1
		}
		testing.expect_value(t, count, case_.count)
	}
}

@(test)
port__tables__cmap__tests__cmap4_iter_explicit_notdef :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-vazirmatn-var.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap, ok := standin_cmap(t, font_data)
	if !ok {
		return
	}
	cmap4, found := find_cmap4(&cmap)
	if !testing.expect(t, found) {
		return
	}
	notdef_count := 0
	for pair in collect_pairs(cmap4_iter(&cmap4), cmap4_iter_next) {
		notdef_count += 1 if pair[1] == u32(font_types.GLYPH_ID_NOTDEF) else 0
	}
	testing.expect(t, notdef_count > 0)
	gid, mapped := cmap4_map_codepoint(&cmap4, 0xFFFF)
	expect_glyph(t, gid, mapped, u32(font_types.GLYPH_ID_NOTDEF))
}

// Make sure we don't bail early when iterating ranges with holes.
// Encountered with Gentium Basic and Gentium Basic Book.
// See <https://github.com/googlefonts/fontations/issues/897>
@(test)
port__tables__cmap__tests__cmap4_iter_sparse_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	// odinfmt: disable
	cmap4_data := [?]u16{
		// format, length, lang
		4, 0, 0,
		// segCountX2
		4,
		// bin search data
		0, 0, 0,
		// end code
		262, 0xFFFF,
		// reserved pad
		0,
		// start code
		259, 0xFFFF,
		// id delta
		0, 1,
		// id range offset
		4, 0,
		// glyph ids
		236, 0, 0, 326,
	}
	// odinfmt: enable
	buf := words_bytes(cmap4_data[:])
	defer delete(buf, context.allocator)
	cmap4, err := font_read_read(Cmap4, Font_Data{buf})
	testing.expect_value(t, err, nil)
	mappings := collect_pairs(cmap4_iter(&cmap4), cmap4_iter_next)
	expect_pairs(t, mappings, {{259, 236}, {262, 326}, {65535, 0}})
}

// When two segments overlap, the iterator clamps the *iteration* range of
// the later segment to avoid emitting duplicate codepoints, but it must
// still use that segment's real start code when indexing the glyph id
// array. Otherwise codepoints in the clamped tail resolve to the wrong
// glyph. See the overlap handling in the format 12/13 iterator for the
// correct shape.
@(test)
port__tables__cmap__tests__cmap4_iter_overlapping_range_offset_segment :: proc(t: ^testing.T) {
	testkit.begin(t)
	// odinfmt: disable
	cmap4_data := [?]u16{
		// format, length, lang
		4, 0, 0,
		// segCountX2
		6,
		// bin search data (searchRange, entrySelector, rangeShift)
		0, 0, 0,
		// end code
		20, 25, 0xFFFF,
		// reserved pad
		0,
		// start code (segment 1 overlaps segment 0: 15 <= 20)
		10, 15, 0xFFFF,
		// id delta
		0, 0, 1,
		// id range offset (segment 1 maps via the glyph id array)
		0, 8, 0,
		// glyph id array
		100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112,
	}
	// odinfmt: enable
	buf := words_bytes(cmap4_data[:])
	defer delete(buf, context.allocator)
	cmap4, err := font_read_read(Cmap4, Font_Data{buf})
	testing.expect_value(t, err, nil)
	mappings := collect_pairs(cmap4_iter(&cmap4), cmap4_iter_next)

	// Codepoints 21..=25 live only in segment 1, so they are resolved
	// through its glyph id array using start code 15. With start code 15
	// the indices land on glyph ids 108..=112; using the clamped value 21
	// instead would (incorrectly) yield 102..=106.
	expect_pairs(
		t,
		mappings,
		{
			{10, 10},
			{11, 11},
			{12, 12},
			{13, 13},
			{14, 14},
			{15, 15},
			{16, 16},
			{17, 17},
			{18, 18},
			{19, 19},
			{20, 20},
			{21, 108},
			{22, 109},
			{23, 110},
			{24, 111},
			{25, 112},
			{65535, 0},
		},
	)
}

// An idRangeOffset that points before the glyph id array must leave the
// codepoint unmapped rather than fall back to the first entry of the
// array, as in HarfBuzz and FreeType.
@(test)
port__tables__cmap__tests__cmap4_range_offset_before_glyph_id_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	// odinfmt: disable
	cmap4_data := [?]u16{
		// format, length, lang
		4, 0, 0,
		// segCountX2
		4,
		// bin search data
		0, 0, 0,
		// end code
		0x41, 0xFFFF,
		// reserved pad
		0,
		// start code
		0x41, 0xFFFF,
		// id delta
		0, 1,
		// id range offset (2 / 2 + 0 - 2 is before the glyph id array)
		2, 0,
		// glyph ids
		5,
	}
	// odinfmt: enable
	buf := words_bytes(cmap4_data[:])
	defer delete(buf, context.allocator)
	cmap4, err := font_read_read(Cmap4, Font_Data{buf})
	testing.expect_value(t, err, nil)
	gid, ok := cmap4_map_codepoint(&cmap4, 0x41)
	expect_no_glyph(t, gid, ok)
	for pair in collect_pairs(cmap4_iter(&cmap4), cmap4_iter_next) {
		testing.expect(t, pair[0] != 0x41)
	}
}

cmap6_pairs := [5][2]u32{{0x1723, 1}, {0x1724, 2}, {0x1725, 3}, {0x1726, 4}, {0x1727, 5}}

// The format 6 subtable at index 0 of the `CMAP6` stand-in.
standin_cmap6 :: proc(t: ^testing.T, font_data: []u8, loc := #caller_location) -> (cmap6: Cmap6, ok: bool) {
	cmap := standin_cmap(t, font_data, loc) or_return
	subtable, err := cmap_subtable(&cmap, 0)
	if !testing.expect_value(t, err, nil, loc = loc) {
		return
	}
	cmap6, ok = subtable.(Cmap6)
	testing.expect(t, ok, "should be a format 6 subtable", loc = loc)
	return
}

@(test)
port__tables__cmap__tests__cmap6_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-cmap6.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap6, ok := standin_cmap6(t, font_data)
	if !ok {
		return
	}
	for pair in cmap6_pairs {
		gid, mapped := cmap6_map_codepoint(&cmap6, pair[0])
		expect_glyph(t, gid, mapped, pair[1])
	}
	// Check out of bounds codepoints
	gid, mapped := cmap6_map_codepoint(&cmap6, cmap6_pairs[0][0] - 1)
	expect_no_glyph(t, gid, mapped)
	gid, mapped = cmap6_map_codepoint(&cmap6, cmap6_pairs[len(cmap6_pairs) - 1][0] + 1)
	expect_no_glyph(t, gid, mapped)
}

@(test)
port__tables__cmap__tests__cmap6_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-cmap6.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap6, ok := standin_cmap6(t, font_data)
	if !ok {
		return
	}
	pairs := collect_pairs(cmap6_iter(&cmap6), cmap6_iter_next)
	expect_pairs(t, pairs, cmap6_pairs[:])
}

cmap10_pairs := [3][2]u32{{0x109423, 26}, {0x109424, 27}, {0x109425, 32}}

// The format 10 subtable at index 0 of the `CMAP10` stand-in.
standin_cmap10 :: proc(t: ^testing.T, font_data: []u8, loc := #caller_location) -> (cmap10: Cmap10, ok: bool) {
	cmap := standin_cmap(t, font_data, loc) or_return
	subtable, err := cmap_subtable(&cmap, 0)
	if !testing.expect_value(t, err, nil, loc = loc) {
		return
	}
	cmap10, ok = subtable.(Cmap10)
	testing.expect(t, ok, "should be a format 10 subtable", loc = loc)
	return
}

@(test)
port__tables__cmap__tests__cmap10_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-cmap10.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap10, ok := standin_cmap10(t, font_data)
	if !ok {
		return
	}
	for pair in cmap10_pairs {
		gid, mapped := cmap10_map_codepoint(&cmap10, pair[0])
		expect_glyph(t, gid, mapped, pair[1])
	}
	// Check out of bounds codepoints
	gid, mapped := cmap10_map_codepoint(&cmap10, cmap10_pairs[0][0] - 1)
	expect_no_glyph(t, gid, mapped)
	gid, mapped = cmap10_map_codepoint(&cmap10, cmap10_pairs[len(cmap10_pairs) - 1][0] + 1)
	expect_no_glyph(t, gid, mapped)
}

@(test)
port__tables__cmap__tests__cmap10_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-cmap10.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap10, ok := standin_cmap10(t, font_data)
	if !ok {
		return
	}
	pairs := collect_pairs(cmap10_iter(&cmap10), cmap10_iter_next)
	expect_pairs(t, pairs, cmap10_pairs[:])
}

@(test)
port__tables__cmap__tests__cmap12_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-cmap12-font1.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap, ok := standin_cmap(t, font_data)
	if !ok {
		return
	}
	cmap12, found := find_cmap12(&cmap)
	if !testing.expect(t, found) {
		return
	}
	count := 0
	for pair in collect_pairs(cmap12_iter(&cmap12), cmap12_iter_next) {
		gid, mapped := cmap12_map_codepoint(&cmap12, pair[0])
		expect_glyph(t, gid, mapped, pair[1])
		count += 1
	}
	testing.expect_value(t, count, 10)
}

// A format 12 (or 13) subtable as `be_buffer!` writes it in the tests:
// format, reserved, length and language 0, the group count and the groups.
groups_subtable :: proc(format: u16, groups: [][3]u32) -> []u8 {
	b: [dynamic]u8
	be_u16(&b, format)
	be_u16(&b, 0) // reserved, set to 0
	be_u32(&b, 0) // length, ignored
	be_u32(&b, 0) // language, ignored
	be_u32(&b, u32(len(groups))) // numGroups
	// groups: [startCode, endCode, startGlyphID]
	for g in groups {
		be_u32(&b, g[0])
		be_u32(&b, g[1])
		be_u32(&b, g[2])
	}
	return b[:]
}

// oss-fuzz: detected integer addition overflow in Cmap12::group()
// ref: https://oss-fuzz.com/testcase-detail/5141969742397440
// and https://bugs.chromium.org/p/oss-fuzz/issues/detail?id=69547
@(test)
port__tables__cmap__tests__cmap12_iter_avoid_overflow :: proc(t: ^testing.T) {
	testkit.begin(t)
	// reconstructed cmap from <https://oss-fuzz.com/testcase-detail/5141969742397440>
	data := groups_subtable(12, {{0xFFFFFFFA, 0xFFFFFFFC, 0}, {0xFFFFFFFB, 0xFFFFFFFF, 0}})
	defer delete(data, context.allocator)
	cmap12, err := font_read_read(Cmap12, Font_Data{data})
	testing.expect_value(t, err, nil)
	_ = count_pairs(cmap12_iter(&cmap12), cmap12_iter_next)
}

// oss-fuzz: timeout in Cmap12Iter
// ref: https://oss-fuzz.com/testcase-detail/4628971063934976
// and https://bugs.chromium.org/p/oss-fuzz/issues/detail?id=69540
@(test)
port__tables__cmap__tests__cmap12_iter_avoid_timeout :: proc(t: ^testing.T) {
	testkit.begin(t)
	// ranges: [SequentialMapGroup { start_char_code: 170, end_char_code: 1330926671, start_glyph_id: 328960 }]
	data := groups_subtable(12, {{170, 1330926671, 328960}})
	defer delete(data, context.allocator)
	cmap12, err := font_read_read(Cmap12, Font_Data{data})
	testing.expect_value(t, err, nil)
	count := count_pairs(cmap12_iter_with_limits(&cmap12, CMAP_ITER_LIMITS_DEFAULT), cmap12_iter_next)
	testing.expect(t, count <= 0x10FFFF + 1)
}

// oss-fuzz: timeout in outlines, caused by cmap 12 iter
// ref: <https://issues.oss-fuzz.com/issues/394638728>
@(test)
port__tables__cmap__tests__cmap12_iter_avoid_timeout2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := groups_subtable(12, {{199, 16777271, 2}, {262, 262, 3}, {268, 268, 4}})
	defer delete(data, context.allocator)
	cmap12, err := font_read_read(Cmap12, Font_Data{data})
	testing.expect_value(t, err, nil)
	// In the test case, maxp.numGlyphs = 8
	MAX_GLYPHS :: u32(8)
	limits := CMAP_ITER_LIMITS_DEFAULT
	limits.glyph_count = MAX_GLYPHS
	testing.expect_value(t, count_pairs(cmap12_iter_with_limits(&cmap12, limits), cmap12_iter_next), int(MAX_GLYPHS))
}

@(test)
port__tables__cmap__tests__cmap12_iter_glyph_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-cmap12-font1.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	font, err := font_ref_make(font_data)
	testing.expect_value(t, err, nil)
	cmap, cmap_err := table_provider_expect_table(&font, Cmap)
	testing.expect_value(t, cmap_err, nil)
	cmap12, found := find_cmap12(&cmap)
	if !testing.expect(t, found) {
		return
	}
	limits := cmap_iter_limits_default_for_font(&font)
	// Ensure we obey the glyph count limit.
	// This font has 11 glyphs
	for glyph_count in u32(0) ..= 11 {
		limits.glyph_count = glyph_count
		testing.expect_value(
			t,
			count_pairs(cmap12_iter_with_limits(&cmap12, limits), cmap12_iter_next),
			// We always return one less than glyph count limit because
			// notdef is not mapped
			max(int(glyph_count) - 1, 0),
		)
	}
}

@(test)
port__tables__cmap__tests__cmap12_and_13_iter_include_the_maximum_character :: proc(t: ^testing.T) {
	testkit.begin(t)
	for max_char in ([4]u32{0, 1, 0x10FFFF, max(u32)}) {
		bytes := format12({{max_char, 1}})
		defer delete(bytes, context.allocator)
		limits := Cmap_Iter_Limits {
			max_char    = max_char,
			glyph_count = 2,
		}
		table12, err := font_read_read(Cmap12, Font_Data{bytes})
		testing.expect_value(t, err, nil)
		gid, ok := cmap12_map_codepoint(&table12, max_char)
		expect_glyph(t, gid, ok, 1)
		expect_pairs(t, collect_pairs(cmap12_iter_with_limits(&table12, limits), cmap12_iter_next), {{max_char, 1}})
		bytes[0], bytes[1] = 0, 13
		table13, err13 := font_read_read(Cmap13, Font_Data{bytes})
		testing.expect_value(t, err13, nil)
		gid, ok = cmap13_map_codepoint(&table13, max_char)
		expect_glyph(t, gid, ok, 1)
		expect_pairs(t, collect_pairs(cmap13_iter_with_limits(&table13, limits), cmap13_iter_next), {{max_char, 1}})
	}
}

@(test)
port__tables__cmap__tests__cmap12_iter_range_clamping :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := groups_subtable(12, {{0, 16777215, 0}, {255, 0xFFFFFFFF, 0}})
	defer delete(data, context.allocator)
	cmap12, err := font_read_read(Cmap12, Font_Data{data})
	testing.expect_value(t, err, nil)
	ranges := make([dynamic][2]u32, context.temp_allocator)
	for group in cmap12_groups(&cmap12) {
		append(&ranges, [2]u32{sequential_map_group_start_char_code(group), sequential_map_group_end_char_code(group)})
	}
	// These groups overlap and extend to the whole u32 range
	expect_pairs(t, ranges[:], {{0, 16777215}, {255, max(u32)}})
	// But we produce at most char::MAX + 1 results
	limits := CMAP_ITER_LIMITS_DEFAULT
	limits.glyph_count = max(u32)
	testing.expect(t, count_pairs(cmap12_iter_with_limits(&cmap12, limits), cmap12_iter_next) <= 0x10FFFF + 1)
}

// Ensure range bounds stay monotonic across groups even when a middle
// group's end is saturated by glyph limits. Without this, a later group
// can reset iteration backwards.
@(test)
port__tables__cmap__tests__cmap12_iter_saturated_group_does_not_reset_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := groups_subtable(12, {{10, 20, 0}, {15, 40, 100}, {18, 22, 0}})
	defer delete(data, context.allocator)
	cmap12, err := font_read_read(Cmap12, Font_Data{data})
	testing.expect_value(t, err, nil)
	limits := CMAP_ITER_LIMITS_DEFAULT
	limits.glyph_count = 50
	codepoints := make([dynamic]u32, context.temp_allocator)
	for pair in collect_pairs(cmap12_iter_with_limits(&cmap12, limits), cmap12_iter_next) {
		append(&codepoints, pair[0])
	}
	want := make([dynamic]u32, context.temp_allocator)
	for cp in u32(10) ..= 22 {
		append(&want, cp)
	}
	testing.expectf(t, slice.equal(codepoints[:], want[:]), "got %v, want %v", codepoints, want)
}

@(test)
port__tables__cmap__tests__cmap12_iter_explicit_notdef :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := groups_subtable(12, {{0, 1, 0}})
	defer delete(data, context.allocator)
	cmap12, err := font_read_read(Cmap12, Font_Data{data})
	testing.expect_value(t, err, nil)
	for pair, i in collect_pairs(cmap12_iter(&cmap12), cmap12_iter_next) {
		testing.expect_value(t, int(pair[0]), i)
		testing.expect_value(t, int(pair[1]), i)
	}
	iter := cmap12_iter(&cmap12)
	_, gid, ok := cmap12_iter_next(&iter)
	testing.expect(t, ok)
	testing.expect_value(t, gid, font_types.GLYPH_ID_NOTDEF)
}

cmap13_data :: proc() -> []u8 {
	return groups_subtable(13, {{0, 8, 20}, {42, 46, 30}})
}

@(test)
port__tables__cmap__tests__cmap13_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := cmap13_data()
	defer delete(data, context.allocator)
	cmap13, err := font_read_read(Cmap13, Font_Data{data})
	testing.expect_value(t, err, nil)
	for ch in u32(0) ..= 8 {
		gid, ok := cmap13_map_codepoint(&cmap13, ch)
		expect_glyph(t, gid, ok, 20)
	}
	for ch in u32(9) ..< 42 {
		gid, ok := cmap13_map_codepoint(&cmap13, ch)
		expect_no_glyph(t, gid, ok)
	}
	for ch in u32(42) ..= 46 {
		gid, ok := cmap13_map_codepoint(&cmap13, ch)
		expect_glyph(t, gid, ok, 30)
	}
	for ch in u32(47) ..< 1024 {
		gid, ok := cmap13_map_codepoint(&cmap13, ch)
		expect_no_glyph(t, gid, ok)
	}
}

@(test)
port__tables__cmap__tests__cmap13_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := cmap13_data()
	defer delete(data, context.allocator)
	cmap13, err := font_read_read(Cmap13, Font_Data{data})
	testing.expect_value(t, err, nil)
	for pair in collect_pairs(cmap13_iter(&cmap13), cmap13_iter_next) {
		gid, ok := cmap13_map_codepoint(&cmap13, pair[0])
		expect_glyph(t, gid, ok, pair[1])
	}
}

@(test)
port__tables__cmap__tests__cmap14_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-cmap14-font1.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap, ok := standin_cmap(t, font_data)
	if !ok {
		return
	}
	cmap14, found := find_cmap14(&cmap)
	if !testing.expect(t, found) {
		return
	}
	count := 0
	for triple in collect_uvs(cmap14_iter(&cmap14)) {
		v, has := cmap14_map_variant(&cmap14, triple.codepoint, triple.selector)
		expect_variant(t, v, has, triple.variant)
		count += 1
	}
	testing.expect_value(t, count, 7)
}

// A default UVS range: (start_unicode_value, additional_count).
Default_Uvs_Range :: struct {
	start:            u32,
	additional_count: u8,
}

// A non-default UVS mapping: (unicode_value, glyph_id).
Non_Default_Uvs_Mapping :: struct {
	codepoint: u32,
	glyph_id:  u16,
}

// A selector record of `build_cmap14`; `nil` lists leave the offset null.
Cmap14_Record :: struct {
	selector:             u32,
	default_ranges:       Maybe([]Default_Uvs_Range),
	non_default_mappings: Maybe([]Non_Default_Uvs_Mapping),
}

// Build a minimal synthetic format-14 subtable.
//
// Each record is (selector, default_ranges, non_default_mappings), where
// default_ranges is a slice of (start, additional_count) and
// non_default_mappings is a slice of (codepoint, glyph_id).
build_cmap14 :: proc(records: []Cmap14_Record) -> []u8 {
	data: [dynamic]u8
	// format
	be_u16(&data, 14)
	// length (patched after writing all data)
	length_at := len(data)
	be_u32(&data, 0)
	// num_var_selector_records
	be_u32(&data, u32(len(records)))
	default_offset_at := make([]int, len(records), context.temp_allocator)
	non_default_offset_at := make([]int, len(records), context.temp_allocator)
	for record, i in records {
		// var_selector (24-bit packed value)
		be_u24(&data, record.selector)
		// default_uvs_offset
		default_offset_at[i] = len(data)
		be_u32(&data, 0)
		// non_default_uvs_offset
		non_default_offset_at[i] = len(data)
		be_u32(&data, 0)
	}
	for record, i in records {
		if ranges, has := record.default_ranges.?; has {
			put_u32(data[:], default_offset_at[i], u32(len(data)))
			// DefaultUvs: num_unicode_value_ranges + UnicodeRange[]
			be_u32(&data, u32(len(ranges)))
			for r in ranges {
				be_u24(&data, r.start)
				be_u8(&data, r.additional_count)
			}
		}
	}
	for record, i in records {
		if mappings, has := record.non_default_mappings.?; has {
			put_u32(data[:], non_default_offset_at[i], u32(len(data)))
			// NonDefaultUvs: num_uvs_mappings + UvsMapping[]
			be_u32(&data, u32(len(mappings)))
			for m in mappings {
				be_u24(&data, m.codepoint)
				be_u16(&data, m.glyph_id)
			}
		}
	}
	put_u32(data[:], length_at, u32(len(data)))
	return data[:]
}

@(test)
port__tables__cmap__tests__cmap14_iter_only_handles_monotone_selectors :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := build_cmap14(
	{
		{0xE100, []Default_Uvs_Range{{0x4E00, 0}}, []Non_Default_Uvs_Mapping{{0x4E01, 7}}},
		// This one is ignored, same as previous
		{0xE100, nil, []Non_Default_Uvs_Mapping{{0x4E02, 8}}},
		{0xE200, nil, []Non_Default_Uvs_Mapping{{0x4E03, 9}}},
		// This one is ignored too, less than previous
		{0xE100, nil, []Non_Default_Uvs_Mapping{{0x4E03, 10}}},
	},
	)
	defer delete(data, context.allocator)
	cmap14, err := font_read_read(Cmap14, Font_Data{data})
	testing.expect_value(t, err, nil)
	expect_triples(
		t,
		collect_uvs(cmap14_iter(&cmap14)),
		{
			{0x4E00, 0xE100, Map_Variant_Use_Default{}},
			{0x4E01, 0xE100, font_types.Glyph_Id(7)},
			{0x4E03, 0xE200, font_types.Glyph_Id(9)},
		},
	)
}

@(test)
port__tables__cmap__tests__cmap14_iter_limits_default_uvs_to_max_char :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := build_cmap14({{0xE100, []Default_Uvs_Range{{0x41, 2}, {0x50, 0}}, nil}})
	defer delete(data, context.allocator)
	cmap14, err := font_read_read(Cmap14, Font_Data{data})
	testing.expect_value(t, err, nil)
	limits := Cmap_Iter_Limits {
		max_char    = 1,
		glyph_count = max(u32),
	}
	expect_triples(
		t,
		collect_uvs(cmap14_iter_with_limits(&cmap14, limits)),
		{{0x41, 0xE100, Map_Variant_Use_Default{}}, {0x42, 0xE100, Map_Variant_Use_Default{}}},
	)
}

@(test)
port__tables__cmap__tests__cmap14_iter_limits_non_default_uvs_to_glyph_count :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := build_cmap14({{0xE100, nil, []Non_Default_Uvs_Mapping{{0x4E00, 10}, {0x4E01, 11}, {0x4E02, 12}}}})
	defer delete(data, context.allocator)
	cmap14, err := font_read_read(Cmap14, Font_Data{data})
	testing.expect_value(t, err, nil)
	limits := Cmap_Iter_Limits {
		max_char    = max(u32),
		glyph_count = 2,
	}
	expect_triples(
		t,
		collect_uvs(cmap14_iter_with_limits(&cmap14, limits)),
		{{0x4E00, 0xE100, font_types.Glyph_Id(10)}, {0x4E01, 0xE100, font_types.Glyph_Id(11)}},
	)
}

// <https://github.com/googlefonts/fontations/issues/1100>
//
// Note that this doesn't demonstrate the timeout, merely that we've eliminated the underlying
// enthusiasm for non-ascending ranges that enabled it
@(test)
port__tables__cmap__tests__cmap4_bad_data :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf := repetitive_cmap4()
	defer delete(buf, context.allocator)
	cmap4, err := font_read_read(Cmap4, Font_Data{buf})
	testing.expect_value(t, err, nil)

	// we should have unique, ascending codepoints, not duplicates and overlaps
	want := make([dynamic]u32, context.temp_allocator)
	for cp in u32(6) ..= 64 {
		append(&want, cp)
	}
	got := make([dynamic]u32, context.temp_allocator)
	for pair in collect_pairs(cmap4_iter(&cmap4), cmap4_iter_next) {
		append(&got, pair[0])
	}
	testing.expectf(t, slice.equal(want[:], got[:]), "got %v, want %v", got, want)
}

cmap0_data :: proc() -> []u8 {
	// odinfmt: disable
	GLYPH_ID_ARRAY :: [256]u8{
		0, 249, 32, 2, 198, 23, 1, 4, 26, 36,
		171, 168, 69, 151, 208, 238, 226, 153, 161, 138,
		160, 130, 169, 223, 162, 207, 146, 227, 111, 248,
		163, 79, 178, 27, 50, 234, 213, 57, 45, 63,
		103, 186, 30, 105, 131, 118, 35, 140, 51, 211,
		75, 172, 56, 71, 137, 99, 22, 76, 61, 125,
		39, 8, 177, 117, 108, 97, 202, 92, 49, 134,
		93, 43, 80, 66, 84, 54, 180, 113, 11, 176,
		229, 48, 47, 17, 124, 40, 119, 21, 13, 133,
		181, 224, 33, 128, 44, 46, 38, 24, 65, 152,
		197, 225, 102, 251, 157, 126, 182, 242, 28, 184,
		90, 170, 201, 144, 193, 189, 250, 142, 77, 221,
		81, 164, 154, 60, 37, 200, 12, 53, 219, 89,
		31, 209, 188, 179, 253, 220, 127, 18, 19, 64,
		20, 141, 98, 173, 55, 194, 70, 107, 228, 104,
		10, 9, 15, 217, 255, 222, 196, 236, 67, 165,
		5, 143, 149, 100, 91, 95, 135, 235, 145, 204,
		72, 114, 246, 82, 245, 233, 106, 158, 185, 212,
		86, 243, 16, 195, 123, 190, 120, 187, 132, 139,
		192, 239, 110, 183, 240, 214, 166, 41, 59, 231,
		42, 94, 244, 83, 121, 25, 215, 96, 73, 87,
		174, 136, 62, 206, 156, 175, 230, 150, 116, 147,
		68, 122, 78, 112, 6, 167, 232, 254, 52, 34,
		191, 85, 241, 14, 216, 155, 29, 101, 115, 210,
		252, 218, 129, 247, 203, 159, 109, 74, 7, 58,
		237, 199, 88, 205, 148, 3,
	}
	// odinfmt: enable
	glyph_id_array := GLYPH_ID_ARRAY
	b: [dynamic]u8
	be_u16(&b, 0) // version
	be_u16(&b, 1) // numTables
	be_u16(&b, 1) // platformID
	be_u16(&b, 0) // encodingID
	be_u32(&b, 12) // subtableOffset
	be_u16(&b, 0) // format
	be_u16(&b, 274) // length
	be_u16(&b, 0) // language
	append(&b, ..glyph_id_array[:]) // glyphIDArray
	return b[:]
}

@(test)
port__tables__cmap__tests__best_subtable_full :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-vorg.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap, ok := standin_cmap(t, font_data)
	if !ok {
		return
	}
	index, record, _, found := cmap_best_subtable(&cmap)
	testing.expect(t, found)
	testing.expect_value(t, index, 3)
	testing.expect_value(t, encoding_record_platform_id(record), Platform_Id.Windows)
	testing.expect_value(t, encoding_record_encoding_id(record), WINDOWS_UNICODE_FULL_ENCODING)
}

@(test)
port__tables__cmap__tests__best_subtable_bmp :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-cmap12-font1.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap, ok := standin_cmap(t, font_data)
	if !ok {
		return
	}
	index, record, _, found := cmap_best_subtable(&cmap)
	testing.expect(t, found)
	testing.expect_value(t, index, 0)
	testing.expect_value(t, encoding_record_platform_id(record), Platform_Id.Windows)
	testing.expect_value(t, encoding_record_encoding_id(record), WINDOWS_UNICODE_BMP_ENCODING)
}

@(test)
port__tables__cmap__tests__best_subtable_symbol :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-cmap4-symbol-pua.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap, ok := standin_cmap(t, font_data)
	if !ok {
		return
	}
	index, record, _, found := cmap_best_subtable(&cmap)
	testing.expect(t, found)
	testing.expect(t, encoding_record_is_symbol(record))
	testing.expect_value(t, index, 0)
	testing.expect_value(t, encoding_record_platform_id(record), Platform_Id.Windows)
	testing.expect_value(t, encoding_record_encoding_id(record), WINDOWS_SYMBOL_ENCODING)
}

@(test)
port__tables__cmap__tests__uvs_subtable :: proc(t: ^testing.T) {
	testkit.begin(t)
	font_data, read_ok := read_standin(t, "standin-cmap14-font1.ttf")
	if !read_ok {
		return
	}
	defer delete(font_data)
	cmap, ok := standin_cmap(t, font_data)
	if !ok {
		return
	}
	index, _, found := cmap_uvs_subtable(&cmap)
	testing.expect(t, found)
	testing.expect_value(t, index, 0)
}

// ---- The golden test (testdata/cmap-01/README.md) ----
//
// Mirrors the oracle's dump. A list of mappings is
// written as run-length items, one per line under its tag, and ends with
// `count <n>`. A list equal to one written before it in the same cmap is
// written as `<tag> = <name>` instead, `<name>` being `r<record>.<tag>` (or
// `cmap_map`). Lists are built in the temporary allocator.

// Each iterator is cut off after this many items.
ITER_CAP :: 1 << 21

// `SMALL_LIMITS`.
SMALL_LIMITS :: Cmap_Iter_Limits {
	max_char    = 0x7F,
	glyph_count = 50,
}

// Run-length items of (codepoint, glyph) pairs: `<first cp> <count>
// <first glyph> <mode>`, where a run goes up by one codepoint and one glyph
// (`+`) or by one codepoint and the same glyph (`=`); `.` is a run of one.
// It stops after `ITER_CAP` pairs with the item `capped`.
Pair_Runs :: struct {
	items:   strings.Builder,
	has_run: bool,
	start:   u64,
	count:   u64,
	first:   u64,
	last:    u64,
	mode:    u8,
	n:       int,
	capped:  bool,
}

pair_runs_make :: proc() -> Pair_Runs {
	return Pair_Runs{items = strings.builder_make(context.temp_allocator)}
}

pair_runs_flush :: proc(r: ^Pair_Runs) {
	if r.has_run {
		fmt.sbprintf(&r.items, "%d %d %d %c\n", r.start, r.count, r.first, rune(r.mode))
		r.has_run = false
	}
}

// Adds a pair; false once the list is capped and takes no more.
pair_runs_push :: proc(r: ^Pair_Runs, cp: u32, gid: u32) -> bool {
	if r.n == ITER_CAP {
		pair_runs_flush(r)
		strings.write_string(&r.items, "capped\n")
		r.capped = true
		return false
	}
	r.n += 1
	cp, gid := u64(cp), u64(gid)
	if r.has_run && cp == r.start + r.count {
		next: u8
		if gid == r.last + 1 {
			next = '+'
		} else if gid == r.last {
			next = '='
		}
		if next != 0 && (r.mode == '.' || r.mode == next) {
			r.count += 1
			r.last = gid
			r.mode = next
			return true
		}
	}
	pair_runs_flush(r)
	r.has_run, r.start, r.count, r.first, r.last, r.mode = true, cp, 1, gid, gid, '.'
	return true
}

// The items, one per line, ending with the count.
pair_runs_finish :: proc(r: ^Pair_Runs) -> string {
	if !r.capped {
		pair_runs_flush(r)
		fmt.sbprintf(&r.items, "count %d\n", r.n)
	}
	return strings.to_string(r.items)
}

// The run-length items of an iterator's pairs.
iter_runs :: proc(iter: $I, next: proc(_: ^I) -> (u32, font_types.Glyph_Id, bool)) -> string {
	iter := iter
	runs := pair_runs_make()
	for {
		cp, gid, ok := next(&iter)
		if !ok || !pair_runs_push(&runs, cp, u32(gid)) {
			break
		}
	}
	return pair_runs_finish(&runs)
}

// Run-length items of UVS triples: `<selector> <first cp> <count>
// <D|V<first glyph>> <mode>`; a default run (`D`) is always `.`.
uvs_runs :: proc(iter: Uvs_Subtable_Iter) -> string {
	iter := iter
	items := strings.builder_make(context.temp_allocator)
	has_run, is_default: bool
	sel: u32
	start, count, first, last: u64
	mode: u8
	n := 0
	flush :: proc(
		items: ^strings.Builder,
		has_run: ^bool,
		sel: u32,
		start, count, first: u64,
		is_default: bool,
		mode: u8,
	) {
		if !has_run^ {
			return
		}
		if is_default {
			fmt.sbprintf(items, "%d %d %d D %c\n", sel, start, count, rune(mode))
		} else {
			fmt.sbprintf(items, "%d %d %d V%d %c\n", sel, start, count, first, rune(mode))
		}
		has_run^ = false
	}
	for {
		codepoint, s, v, ok := uvs_subtable_iter_next(&iter)
		if !ok {
			break
		}
		if n == ITER_CAP {
			flush(&items, &has_run, sel, start, count, first, is_default, mode)
			strings.write_string(&items, "capped\n")
			return strings.to_string(items)
		}
		n += 1
		g, is_variant := v.(font_types.Glyph_Id)
		gid := u64(g)
		cp := u64(codepoint)
		if has_run && sel == s && cp == start + count && is_default == !is_variant {
			if is_default {
				count += 1
				continue
			}
			next: u8
			if gid == last + 1 {
				next = '+'
			} else if gid == last {
				next = '='
			}
			if next != 0 && (mode == '.' || mode == next) {
				count += 1
				last = gid
				mode = next
				continue
			}
		}
		flush(&items, &has_run, sel, start, count, first, is_default, mode)
		has_run, sel, start, count, is_default, first, last, mode = true, s, cp, 1, !is_variant, gid, gid, '.'
	}
	flush(&items, &has_run, sel, start, count, first, is_default, mode)
	fmt.sbprintf(&items, "count %d\n", n)
	return strings.to_string(items)
}

// A list written in one cmap, by name.
Seen_List :: struct {
	name:  string,
	items: string,
}

// Writes `items` under `tag` (after `indent`), or a reference to an equal
// list written before, and remembers it as `name`.
emit :: proc(d: ^Golden_Dump, seen: ^[dynamic]Seen_List, indent, tag, name, items: string) {
	defer append(seen, Seen_List{name, items})
	for s in seen {
		if s.items == items {
			golden_line(d, "%s%s = %s", indent, tag, s.name)
			return
		}
	}
	rest := items
	for line in strings.split_lines_iterator(&rest) {
		golden_line(d, "%s%s %s", indent, tag, line)
	}
}

variant_text :: proc(v: Map_Variant, ok: bool) -> string {
	if !ok {
		return "None"
	}
	switch g in v {
	case Map_Variant_Use_Default:
		return "D"
	case font_types.Glyph_Id:
		return fmt.tprintf("V%d", u32(g))
	}
	return ""
}

// The last codepoint a subtable of this format is scanned to (past it a
// lookup can't succeed); other formats map nothing.
domain_end :: proc(format: u16) -> (end: u32, ok: bool) {
	switch format {
	case 0:
		return 0x1FF, true
	case 4:
		return 0x10000, true
	case 6:
		return 0x1FFFF, true
	case 10, 12, 13:
		return 0x10FFFF, true
	}
	return 0, false
}

// The probes beyond each scanned domain.
DOMAIN_PROBES :: [5]u32{0x110000, 0x7FFF_FFFF, 0xFFFF_FFF0, 0xFFFF_FFFE, 0xFFFF_FFFF}

// `map_variant` for each selector of the records and its neighbours, over
// 0, U+10FFFF and the codepoints next to those the iterator yields (its
// first 65536): `mv <selector>` and items `<first cp>:<count>:<result>`
// for runs of consecutive codepoints of one result.
dump_map_variant :: proc(d: ^Golden_Dump, uvs: ^Uvs_Subtable) {
	selectors := make([dynamic]u32, context.temp_allocator)
	for rec in uvs.selectors {
		s := font_types.uint24_to_u32(variation_selector_var_selector(rec))
		for q in ([3]u32{s - 1, s, s + 1}) {
			if !slice.contains(selectors[:], q) {
				append(&selectors, q)
			}
		}
	}
	cps := make([dynamic]u32, context.temp_allocator)
	append(&cps, 0, 0x10FFFF)
	iter := uvs_subtable_iter(uvs)
	for _ in 0 ..< 1 << 16 {
		cp, _, _, ok := uvs_subtable_iter_next(&iter)
		if !ok {
			break
		}
		append(&cps, cp - 1, cp, cp + 1)
	}
	slice.sort(cps[:])
	unique := slice.unique(cps[:])
	for sel in selectors {
		line := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&line, "  mv %d", sel)
		has_run := false
		run_text: string
		run_start, run_count: u64
		for cp in unique {
			v, ok := uvs_subtable_map_variant(uvs, cp, sel)
			text := variant_text(v, ok)
			if has_run && run_text == text && u64(cp) == run_start + run_count {
				run_count += 1
				continue
			}
			if has_run {
				fmt.sbprintf(&line, " %d:%d:%s", run_start, run_count, run_text)
			}
			has_run, run_text, run_start, run_count = true, text, u64(cp), 1
		}
		if has_run {
			fmt.sbprintf(&line, " %d:%d:%s", run_start, run_count, run_text)
		}
		golden_line(d, "%s", strings.to_string(line))
	}
}

dump_subtable :: proc(d: ^Golden_Dump, seen: ^[dynamic]Seen_List, record: int, subtable: ^Cmap_Subtable) {
	range := cmap_subtable_min_byte_range(subtable)
	golden_line(
		d,
		"  subtable format %d language %d min %d..%d min_bytes %d data %d",
		cmap_subtable_format(subtable),
		cmap_subtable_language(subtable),
		range.start,
		range.end,
		len(cmap_subtable_min_table_bytes(subtable)),
		len(cmap_subtable_offset_data(subtable).bytes),
	)
	name :: proc(record: int, tag: string) -> string {
		return fmt.tprintf("r%d.%s", record, tag)
	}
	{
		runs := pair_runs_make()
		if end, ok := domain_end(cmap_subtable_format(subtable)); ok {
			for cp in u32(0) ..= end {
				if gid, mapped := cmap_subtable_map_codepoint(subtable, cp); mapped {
					pair_runs_push(&runs, cp, u32(gid))
				}
			}
			for cp in DOMAIN_PROBES {
				if gid, mapped := cmap_subtable_map_codepoint(subtable, cp); mapped {
					pair_runs_push(&runs, cp, u32(gid))
				}
			}
		}
		emit(d, seen, "  ", "map", name(record, "map"), pair_runs_finish(&runs))
	}
	emit(d, seen, "  ", "iter", name(record, "iter"), iter_runs(cmap_subtable_iter(subtable), cmap_subtable_iter_next))
	emit(
		d,
		seen,
		"  ",
		"iter_default",
		name(record, "iter_default"),
		iter_runs(cmap_subtable_iter_with_limits(subtable, CMAP_ITER_LIMITS_DEFAULT), cmap_subtable_iter_next),
	)
	emit(
		d,
		seen,
		"  ",
		"iter_small",
		name(record, "iter_small"),
		iter_runs(cmap_subtable_iter_with_limits(subtable, SMALL_LIMITS), cmap_subtable_iter_next),
	)
	uvs: Uvs_Subtable
	has_uvs := false
	switch table in subtable {
	case Cmap14:
		uvs, has_uvs = uvs_subtable_from_cmap14(table), true
	case Cmap15:
		uvs, has_uvs = uvs_subtable_from_cmap15(table), true
	case Cmap0, Cmap2, Cmap4, Cmap6, Cmap8, Cmap10, Cmap12, Cmap13:
	}
	if has_uvs {
		golden_line(d, "  uvs format %d selectors %d", uvs.format, len(uvs.selectors))
		emit(d, seen, "  ", "uvs_iter", name(record, "uvs_iter"), uvs_runs(uvs_subtable_iter(&uvs)))
		emit(
			d,
			seen,
			"  ",
			"uvs_iter_default",
			name(record, "uvs_iter_default"),
			uvs_runs(uvs_subtable_iter_with_limits(&uvs, CMAP_ITER_LIMITS_DEFAULT)),
		)
		emit(
			d,
			seen,
			"  ",
			"uvs_iter_small",
			name(record, "uvs_iter_small"),
			uvs_runs(uvs_subtable_iter_with_limits(&uvs, SMALL_LIMITS)),
		)
		dump_map_variant(d, &uvs)
	}
}

error_text :: proc(err: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	read_error_format(&b, err)
	return strings.to_string(b)
}

dump_cmap :: proc(d: ^Golden_Dump, cmap: ^Cmap) {
	records := cmap_encoding_records(cmap)
	range := cmap_min_byte_range(cmap)
	golden_line(
		d,
		"cmap version %d num_tables %d records %d min %d..%d",
		cmap_version(cmap),
		cmap_num_tables(cmap),
		len(records),
		range.start,
		range.end,
	)
	if index, record, subtable, ok := cmap_best_subtable(cmap); ok {
		golden_line(
			d,
			"best %d platform %d encoding %d format %d",
			index,
			u16(encoding_record_platform_id(record)),
			encoding_record_encoding_id(record),
			cmap_subtable_format(&subtable),
		)
	} else {
		golden_line(d, "best None")
	}
	if index, subtable, ok := cmap_uvs_subtable(cmap); ok {
		golden_line(d, "uvs %d format %d", index, subtable.format)
	} else {
		golden_line(d, "uvs None")
	}
	seen := make([dynamic]Seen_List, context.temp_allocator)
	for record, i in records {
		golden_line(
			d,
			"record %d platform %d raw %d encoding %d offset %d symbol %v mac_roman %v",
			i,
			u16(encoding_record_platform_id(record)),
			font_types.big_endian_get(record.platform_id),
			encoding_record_encoding_id(record),
			u32(encoding_record_subtable_offset(record)),
			encoding_record_is_symbol(record),
			encoding_record_is_mac_roman(record),
		)
		if subtable, err := encoding_record_subtable(record, cmap_offset_data(cmap)); err == nil {
			dump_subtable(d, &seen, i, &subtable)
		} else {
			golden_line(d, "  subtable error %s", error_text(err))
		}
		if subtable, err := cmap_subtable(cmap, u16(i)); err == nil {
			golden_line(d, "  by_index format %d", cmap_subtable_format(&subtable))
		} else {
			golden_line(d, "  by_index error %s", error_text(err))
		}
	}
	if subtable, err := cmap_subtable(cmap, u16(len(records))); err == nil {
		golden_line(d, "past format %d", cmap_subtable_format(&subtable))
	} else {
		golden_line(d, "past error %s", error_text(err))
	}
	runs := pair_runs_make()
	for cp in u32(0) ..= 0x10FFFF {
		if gid, ok := cmap_map_codepoint(cmap, cp); ok {
			pair_runs_push(&runs, cp, u32(gid))
		}
	}
	for cp in ([2]u32{0x110000, 0xFFFF_FFFF}) {
		if gid, ok := cmap_map_codepoint(cmap, cp); ok {
			pair_runs_push(&runs, cp, u32(gid))
		}
	}
	emit(d, &seen, "", "cmap_map", "cmap_map", pair_runs_finish(&runs))
}

dump_cmap_file :: proc(d: ^Golden_Dump, data: []u8) {
	it := font_ref_fonts(data)
	for i := 0;; i += 1 {
		font, err, ok := font_ref_fonts_next(&it)
		if !ok {
			break
		}
		if err != nil {
			golden_line(d, "font %d error %s", i, error_text(err))
			continue
		}
		golden_line(d, "font %d", i)
		if cmap, cmap_err := table_provider_expect_table(&font, Cmap); cmap_err == nil {
			dump_cmap(d, &cmap)
		} else {
			golden_line(d, "cmap error %s", error_text(cmap_err))
		}
		if dmap, dmap_err := table_provider_expect_table(&font, Dmap); dmap_err == nil {
			golden_line(d, "dmap version %d num_tables %d", dmap_version(&dmap), dmap_num_tables(&dmap))
			cmap := dmap_as_cmap(&dmap)
			dump_cmap(d, &cmap)
		} else {
			golden_line(d, "dmap error %s", error_text(dmap_err))
		}
	}
}

// The fonts the oracle writes to testdata/cmap-01/, in dump order.
cmap_fonts := [?]string {
	"standin-vazirmatn-var.ttf",
	"standin-simple-glyf.ttf",
	"standin-cmap14-font1.ttf",
	"standin-cmap6.ttf",
	"standin-cmap10.ttf",
	"standin-cmap12-font1.ttf",
	"standin-vorg.ttf",
	"standin-cmap4-symbol-pua.ttf",
	"synth-cmap-formats.ttf",
	"synth-cmap-overlap.ttf",
	"synth-cmap-uvs.ttf",
	"synth-cmap-dmap.ttf",
	"synth-cmap-short.ttf",
}

@(test)
port__tables__cmap__subtables_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		d := golden_dump_make()
		dump_cmap_file(&d, data)
		golden_expect(t, fmt.tprintf("cmap-01/%s.cmap.txt", entry.name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
	for name in cmap_fonts {
		data := read_standin(t, name) or_continue
		d := golden_dump_make()
		dump_cmap_file(&d, data)
		golden_expect(t, fmt.tprintf("cmap-01/%s.cmap.txt", name), strings.to_string(d.text))
		golden_dump_destroy(&d)
		delete(data)
		free_all(context.temp_allocator)
	}
}
