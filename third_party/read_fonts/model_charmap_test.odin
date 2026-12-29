#+test
#+private file
package mln_third_party_read_fonts

// The fonts are under testdata/ (testdata/model-charmap-01/README.md says where
// each comes from), and the procs below build `cmap` tables.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

CMAP12_FONT1 :: "model-charmap-01/fonts/cmap12_font1.ttf"
CMAP14_FONT1 :: "model-charmap-01/fonts/cmap14_font1.ttf"
CMAP4_SYMBOL_PUA :: "model-charmap-01/fonts/cmap4_symbol_pua.ttf"
CMAP6 :: "model-charmap-01/fonts/cmap6.ttf"
NOTO_COLOR_EMOJI_FLAGS :: "model-charmap-01/fonts/noto_color_emoji_flags.ttf"
VORG :: "model-charmap-01/fonts/vorg.ttf"
TINOS_SUBSET :: "model-font-01/fonts/tinos_subset.ttf"
VAZIRMATN_VAR :: "model-font-01/fonts/vazirmatn_var_trimmed.ttf"
NOTO_SERIF_DISPLAY_TRIMMED :: "cff-01/noto-serif-display-trimmed.ttf"
NOTO_SANS_JP_CFF :: "cff-02/NotoSansJP-Regular.subset.otf"
NOTO_SERIF_REGULAR_SUBSET_PFB :: "type1-01/notoserif-regular.subset.pfb"

NOTDEF :: font_types.GLYPH_ID_NOTDEF

// ---- `cmap` tables ----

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

// Builds a minimal SFNT with optional cmap and DMAP tables, nil for none. A
// font takes ownership of the result, through `blob_from_dynamic`.
font_with_cmaps :: proc(cmap, dmap: []u8) -> [dynamic]u8 {
	Table :: struct {
		tag:  string,
		data: []u8,
	}
	MAXP := [?]u8{0, 0, 0x50, 0, 0xff, 0xff}
	// In tag order.
	all := [?]Table{{"DMAP", dmap}, {"cmap", cmap}, {"maxp", MAXP[:]}}
	count := 0
	for table in all {
		count += int(table.data != nil)
	}
	data := make([dynamic]u8, 12 + 16 * count)
	put_u32(data[:], 0, 0x00010000)
	data[5] = u8(count)
	i := 0
	for table in all {
		if table.data == nil {
			continue
		}
		record := 12 + i * 16
		copy(data[record:], table.tag)
		put_u32(data[:], record + 8, u32(len(data)))
		put_u32(data[:], record + 12, u32(len(table.data)))
		append(&data, ..table.data)
		resize(&data, (len(data) + 3) &~ 3)
		i += 1
	}
	return data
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

// ---- The tests' own helpers ----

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

// Takes ownership of `source`; free the font with `font_destroy`.
new_font :: proc(t: ^testing.T, source: Source, loc := #caller_location) -> (font: Font, ok: bool) {
	font, ok = font_make(source, 0)
	testing.expect(t, ok, "Font::new found no font", loc = loc)
	return
}

// A font that borrows `data`.
new_static_font :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> (font: Font, ok: bool) {
	return new_font(t, source_from_blob(Blob(data)), loc)
}

new_font_with_cmaps :: proc(t: ^testing.T, cmap, dmap: []u8, loc := #caller_location) -> (font: Font, ok: bool) {
	return new_font(t, source_from_blob(blob_from_dynamic(font_with_cmaps(cmap, dmap))), loc)
}

// The result of a lookup, with glyph 0 for unmapped.
or_notdef :: proc(glyph: font_types.Glyph_Id, ok: bool) -> font_types.Glyph_Id {
	return glyph if ok else NOTDEF
}

expect_glyph :: proc(t: ^testing.T, glyph: font_types.Glyph_Id, ok: bool, want: u32, loc := #caller_location) {
	testing.expectf(t, ok && u32(glyph) == want, "got (%d, %v), want Some(%d)", u32(glyph), ok, want, loc = loc)
}

// `assert_eq!(lookup, None)`.
expect_no_glyph :: proc(t: ^testing.T, glyph: font_types.Glyph_Id, ok: bool, loc := #caller_location) {
	testing.expectf(t, !ok, "got Some(%d), want None", u32(glyph), loc = loc)
}

expect_glyphs :: proc(t: ^testing.T, got, want: []font_types.Glyph_Id, loc := #caller_location) {
	testing.expectf(t, slice.equal(got, want), "got %v, want %v", got, want, loc = loc)
}

// A codepoint or code, and its glyph.
Pair :: struct {
	code:  u32,
	glyph: font_types.Glyph_Id,
}

// A codepoint, a selector and a glyph.
Variant :: struct {
	codepoint: u32,
	selector:  u32,
	glyph:     font_types.Glyph_Id,
}

// `charmap.unicodes().collect()`, in temp memory.
collect_unicodes :: proc(charmap: Charmap) -> []Pair {
	pairs := make([dynamic]Pair, context.temp_allocator)
	it := charmap_unicodes(charmap)
	for codepoint, glyph in charmap_unicodes_next(&it) {
		append(&pairs, Pair{codepoint, glyph})
	}
	return pairs[:]
}

// `charmap.codes(encoding).collect()`, in temp memory.
collect_codes :: proc(charmap: Charmap, encoding: Charmap_Encoding) -> []Pair {
	pairs := make([dynamic]Pair, context.temp_allocator)
	it := charmap_codes(charmap, encoding)
	for code, glyph in charmap_codes_next(&it) {
		append(&pairs, Pair{code, glyph})
	}
	return pairs[:]
}

// `charmap.unicode_variants().collect()`, in temp memory.
collect_variants :: proc(charmap: Charmap) -> []Variant {
	variants := make([dynamic]Variant, context.temp_allocator)
	it := charmap_unicode_variants(charmap)
	for codepoint, selector, glyph in charmap_unicode_variants_next(&it) {
		append(&variants, Variant{codepoint, selector, glyph})
	}
	return variants[:]
}

// `charmap.encodings().collect()`, in temp memory.
collect_encodings :: proc(charmap: Charmap) -> []Charmap_Encoding {
	encodings := make([dynamic]Charmap_Encoding, context.temp_allocator)
	it := charmap_encodings(charmap)
	for encoding in charmap_encodings_next(&it) {
		append(&encodings, encoding)
	}
	return encodings[:]
}

// `charmap.encodings().next().unwrap()`.
first_encoding :: proc(
	t: ^testing.T,
	charmap: Charmap,
	loc := #caller_location,
) -> (
	encoding: Charmap_Encoding,
	ok: bool,
) {
	it := charmap_encodings(charmap)
	encoding, ok = charmap_encodings_next(&it)
	testing.expect(t, ok, "the charmap has no encodings", loc = loc)
	return
}

// `pairs.sort()`: by code, then glyph.
sort_pairs :: proc(pairs: []Pair) {
	slice.sort_by(pairs, proc(a, b: Pair) -> bool {
		return a.code < b.code || (a.code == b.code && a.glyph < b.glyph)
	})
}

// `variants.sort_unstable()`: by codepoint, selector, then glyph.
sort_variants :: proc(variants: []Variant) {
	slice.sort_by(variants, proc(a, b: Variant) -> bool {
		if a.codepoint != b.codepoint {
			return a.codepoint < b.codepoint
		}
		if a.selector != b.selector {
			return a.selector < b.selector
		}
		return a.glyph < b.glyph
	})
}

// The captures of the table functions below.
Table_Env :: struct {
	font:       []u8, // Borrowed: valid while the font over the function lives.
	cmap:       []u8, // Borrowed likewise; nil for the font's own.
	// The times the function was asked for `cmap`.
	cmap_reads: ^int, // atomic; Borrowed likewise; nil when not counted.
}

// A source whose function reads the tables of `env.font`, each copied, with
// its `cmap` replaced by `env.cmap`.
table_source :: proc(env: Table_Env) -> Source {
	return source_from_arc(
		support.arc_closure_create(env, Table_Fn(proc(env: rawptr, tag: font_types.Tag) -> (blob: Blob, ok: bool) {
					e := (^Table_Env)(env)
					if tag == (font_types.Tag{'c', 'm', 'a', 'p'}) {
						if e.cmap_reads != nil {
							sync.atomic_add_explicit(e.cmap_reads, 1, .Relaxed)
						}
						if e.cmap != nil {
							return blob_from_dynamic(slice.clone_to_dynamic(e.cmap)), true
						}
					}
					font, font_err := font_ref_make(e.font)
					if font_err != nil {
						return {}, false
					}
					data := font_ref_table_data(&font, tag) or_return
					return blob_from_dynamic(slice.clone_to_dynamic(data.bytes)), true
				})),
	)
}

// The iterators borrow the font, not the charmap they came from, so
// they outlive it.
@(test)
port__model__charmap__tests__iterators_outlive_the_charmap :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_testdata(t, CMAP14_FONT1) or_else nil
	defer delete(data)
	font, ok := new_static_font(t, data)
	defer font_destroy(&font)
	if !ok {
		return
	}
	unicodes := charmap_unicodes(font_charmap(&font))
	variants := charmap_unicode_variants(font_charmap(&font))
	encodings := collect_encodings(font_charmap(&font))
	if !testing.expect(t, len(encodings) > 0) {
		return
	}
	codes := charmap_codes(font_charmap(&font), encodings[0])
	count := 0
	for _ in charmap_unicodes_next(&unicodes) {
		count += 1
	}
	testing.expect(t, count > 0)
	count = 0
	for _ in charmap_unicode_variants_next(&variants) {
		count += 1
	}
	testing.expect(t, count > 0)
	count = 0
	for _ in charmap_codes_next(&codes) {
		count += 1
	}
	testing.expect(t, count > 0)
}

// `expected.iter().take_while(|glyph| glyph != NOTDEF).count()`.
count_initial :: proc(glyphs: []font_types.Glyph_Id) -> int {
	for glyph, i in glyphs {
		if glyph == NOTDEF {
			return i
		}
	}
	return len(glyphs)
}

check_unicode_batch :: proc(t: ^testing.T, data: []u8, codepoints: []u32, loc := #caller_location) {
	font, ok := new_static_font(t, data, loc)
	defer font_destroy(&font)
	if !ok {
		return
	}
	charmap := font_charmap(&font)
	expected := make([]font_types.Glyph_Id, len(codepoints))
	defer delete(expected)
	for codepoint, i in codepoints {
		expected[i] = or_notdef(charmap_map_unicode(charmap, codepoint))
	}
	actual := make([]font_types.Glyph_Id, len(codepoints))
	defer delete(actual)
	slice.fill(actual, font_types.Glyph_Id(123))
	mapped := charmap_map_unicode_batched(charmap, codepoints, actual)
	expect_glyphs(t, actual, expected, loc)
	testing.expect_value(t, mapped, count_initial(expected), loc)
}

@(test)
port__model__charmap__tests__batched_unicode_matches_scalar_across_cmap_formats :: proc(t: ^testing.T) {
	testkit.begin(t)
	codepoints := [?]u32{0, 0x20, 0x41, 0x42, 0xe9, 0x400, 0xf000, 0xffff, 0x10000, 0x10ffff, 0x110000, 0x41, 0x20, 0}
	for rel in ([?]string{TINOS_SUBSET, CMAP12_FONT1, CMAP4_SYMBOL_PUA, CMAP6, NOTO_SERIF_DISPLAY_TRIMMED, NOTO_COLOR_EMOJI_FLAGS, NOTO_SERIF_REGULAR_SUBSET_PFB}) {
		data := read_testdata(t, rel) or_continue
		check_unicode_batch(t, data, codepoints[:])
		delete(data)
	}

	data := read_testdata(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	font, ok := new_static_font(t, data)
	defer font_destroy(&font)
	if !ok {
		return
	}
	chars := [3]u32{'A', 'B', 'C'}
	from_chars: [3]font_types.Glyph_Id
	mapped := charmap_map_unicode_batched(font_charmap(&font), chars[:], from_chars[:])
	for ch, i in chars {
		testing.expect_value(t, from_chars[i], or_notdef(charmap_map_unicode(font_charmap(&font), ch)))
	}
	testing.expect_value(t, mapped, count_initial(from_chars[:]))
}

@(test)
port__model__charmap__tests__batched_unicode_handles_large_ordered_and_reversed_inputs :: proc(t: ^testing.T) {
	testkit.begin(t)
	codepoints: [dynamic]u32
	defer delete(codepoints)
	for codepoint := u32(0); codepoint <= 0x11000; codepoint += 7 {
		append(&codepoints, codepoint)
	}
	reversed := slice.clone(codepoints[:])
	defer delete(reversed)
	slice.reverse(reversed)
	for rel in ([?]string{TINOS_SUBSET, CMAP12_FONT1}) {
		data := read_testdata(t, rel) or_continue
		check_unicode_batch(t, data, codepoints[:])
		check_unicode_batch(t, data, reversed)
		delete(data)
	}
}

// DMAP overrides cmap codepoint by codepoint and supplies mappings cmap
// lacks, so a batch has to agree with single lookups when it is present.
@(test)
port__model__charmap__tests__batched_unicode_honors_dmap :: proc(t: ^testing.T) {
	testkit.begin(t)
	cmap := format12({{65, 1}, {66, 2}, {67, 3}})
	dmap := format12({{66, 9}, {68, 10}})
	font, ok := new_font_with_cmaps(t, cmap_table({{3, 10, cmap}}), cmap_table({{3, 10, dmap}}))
	defer font_destroy(&font)
	if !ok {
		return
	}
	charmap := font_charmap(&font)
	codepoints := [?]u32{65, 66, 67, 68, 69, 66}
	actual: [6]font_types.Glyph_Id
	slice.fill(actual[:], font_types.Glyph_Id(123))
	mapped := charmap_map_unicode_batched(charmap, codepoints[:], actual[:])
	expected := [6]font_types.Glyph_Id{1, 9, 3, 10, 0, 9}
	testing.expect_value(t, actual, expected)
	testing.expect_value(t, mapped, 4)
	for codepoint, i in codepoints {
		testing.expect_value(t, or_notdef(charmap_map_unicode(charmap, codepoint)), expected[i])
	}
}

@(test)
port__model__charmap__tests__cmap15_selection_and_dmap_variants :: proc(t: ^testing.T) {
	testkit.begin(t)
	nominal := format12({{65, 1}})
	old := format14(0xfe0f, {}, {{65, 2}, {67, 3}})
	new_ := format15(0xfe0f, {65}, {{66, 70000}, {68, 0xffffff}})
	Case :: struct {
		dmap:     []u8, // nil for none
		expected: [][2]u32,
	}
	for records in ([2][3]Subtable{{{3, 10, nominal}, {0, 5, old}, {0, 5, new_}}, {{3, 10, nominal}, {0, 5, new_}, {0, 5, old}}}) {
		records := records
		base := cmap_table(records[:])
		delta := cmap_table({{0, 5, old}})
		for c in ([2]Case{{nil, {{65, 1}, {66, 70000}, {68, 0xffffff}}}, {delta, {{65, 2}, {66, 70000}, {67, 3}, {68, 0xffffff}}}}) {
			font, ok := new_font_with_cmaps(t, base, c.dmap)
			defer font_destroy(&font)
			if !ok {
				continue
			}
			charmap := font_charmap(&font)
			testing.expect(t, charmap_has_unicode_variants(charmap))
			mappings := collect_variants(charmap)
			sort_variants(mappings)
			expected := make([]Variant, len(c.expected), context.temp_allocator)
			for pair, i in c.expected {
				expected[i] = Variant{pair[0], 0xfe0f, font_types.Glyph_Id(pair[1])}
			}
			testing.expectf(t, slice.equal(mappings, expected), "got %v, want %v", mappings, expected)
			for m in mappings {
				glyph, found := charmap_map_unicode_variant(charmap, m.codepoint, m.selector)
				expect_glyph(t, glyph, found, u32(m.glyph))
			}
		}
	}
	delta := cmap_table({{0, 5, new_}})
	font, ok := new_font_with_cmaps(t, nil, delta)
	defer font_destroy(&font)
	if !ok {
		return
	}
	glyph, found := charmap_map_unicode_variant(font_charmap(&font), 66, 0xfe0f)
	expect_glyph(t, glyph, found, 70000)
}

@(test)
port__model__charmap__tests__dmap_unicode_lookups_and_iterators :: proc(t: ^testing.T) {
	testkit.begin(t)
	base := cmap_table(
		{{3, 10, format12({{65, 1}, {66, 2}, {68, 5}})}, {0, 5, format14(0xfe0f, {66}, {{65, 5}, {67, 6}})}},
	)
	delta := cmap_table(
		{{0, 4, format12({{65, 3}, {66, 0}, {67, 4}})}, {0, 5, format14(0xfe0f, {65}, {{66, 4}, {68, 7}})}},
	)
	{
		font, ok := new_font_with_cmaps(t, base, delta)
		defer font_destroy(&font)
		if !ok {
			return
		}
		charmap := font_charmap(&font)
		testing.expect(t, charmap_has_unicode(charmap))
		testing.expect(t, charmap_has_unicode_variants(charmap))
		mappings := collect_unicodes(charmap)
		sort_pairs(mappings)
		want_mappings := [?]Pair{{65, 3}, {66, 2}, {67, 4}, {68, 5}}
		testing.expectf(t, slice.equal(mappings, want_mappings[:]), "got %v, want %v", mappings, want_mappings)
		for m in mappings {
			glyph, found := charmap_map_unicode(charmap, m.code)
			expect_glyph(t, glyph, found, u32(m.glyph))
		}
		it := charmap_encodings(charmap)
		for encoding in charmap_encodings_next(&it) {
			tag, _, has_index := charmap_encoding_sfnt_index(encoding)
			testing.expect(t, has_index && tag == font_types.Tag{'c', 'm', 'a', 'p'})
			glyph, found := charmap_map_code(charmap, encoding, 65)
			expect_glyph(t, glyph, found, 3)
			codes := collect_codes(charmap, encoding)
			sort_pairs(codes)
			testing.expectf(t, slice.equal(codes, want_mappings[:]), "got %v, want %v", codes, want_mappings)
		}
		variants := collect_variants(charmap)
		sort_variants(variants)
		want_variants := [?]Variant{{65, 0xfe0f, 3}, {66, 0xfe0f, 4}, {67, 0xfe0f, 6}, {68, 0xfe0f, 7}}
		testing.expectf(t, slice.equal(variants, want_variants[:]), "got %v, want %v", variants, want_variants)
		for v in variants {
			glyph, found := charmap_map_unicode_variant(charmap, v.codepoint, v.selector)
			expect_glyph(t, glyph, found, u32(v.glyph))
		}
	}
	font, ok := new_font_with_cmaps(t, nil, delta)
	defer font_destroy(&font)
	if !ok {
		return
	}
	testing.expect(t, charmap_has_unicode(font_charmap(&font)))
	glyph, found := charmap_map_unicode(font_charmap(&font), 'A')
	expect_glyph(t, glyph, found, 3)
	glyph, found = charmap_map_unicode_variant(font_charmap(&font), 'A', 0xfe0f)
	expect_glyph(t, glyph, found, 3)
	encoding, has_encoding := first_encoding(t, font_charmap(&font))
	if !has_encoding {
		return
	}
	// The index is into DMAP, not cmap.
	tag, index, has_index := charmap_encoding_sfnt_index(encoding)
	testing.expect(t, has_index)
	testing.expect_value(t, tag, font_types.Tag{'D', 'M', 'A', 'P'})
	testing.expect_value(t, index, 0)
	glyph, found = charmap_map_code(font_charmap(&font), encoding, 65)
	expect_glyph(t, glyph, found, 3)
}

// The `CFF ` table of the SFNT font `data`, which it borrows.
standalone_cff :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> []u8 {
	sfnt, sfnt_err := font_ref_make(data)
	testing.expect_value(t, sfnt_err, nil, loc)
	cff, cff_err := table_provider_cff(&sfnt)
	testing.expect_value(t, cff_err, nil, loc)
	return cff_offset_data(&cff).bytes
}

@(test)
port__model__charmap__tests__standalone_cff_batch_matches_scalar_and_writes_after_a_miss :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_testdata(t, NOTO_SERIF_DISPLAY_TRIMMED) or_else nil
	defer delete(data)
	cff := standalone_cff(t, data)
	codepoints := [?]u32{'i', 0x10ffff, 'i'}
	check_unicode_batch(t, cff, codepoints[:])

	font, ok := new_static_font(t, cff)
	defer font_destroy(&font)
	if !ok {
		return
	}
	glyphs: [3]font_types.Glyph_Id
	slice.fill(glyphs[:], font_types.Glyph_Id(123))
	mapped := charmap_map_unicode_batched(font_charmap(&font), codepoints[:], glyphs[:])
	testing.expect_value(t, mapped, 0)
	testing.expect_value(t, glyphs, [3]font_types.Glyph_Id{NOTDEF, NOTDEF, NOTDEF})
}

@(test)
port__model__charmap__tests__cid_cff_has_no_glyph_name_unicode_mapping :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_testdata(t, NOTO_SANS_JP_CFF) or_else nil
	defer delete(data)
	cff := standalone_cff(t, data)
	font, ok := new_static_font(t, cff)
	defer font_destroy(&font)
	if !ok {
		return
	}
	charmap := font_charmap(&font)
	testing.expect(t, !charmap_has_unicode(charmap))
	glyph, found := charmap_map_unicode(charmap, 'A')
	expect_no_glyph(t, glyph, found)
	testing.expect_value(t, len(collect_encodings(charmap)), 0)
	glyph, found = charmap_map_code(charmap, charmap_encoding_standalone_cff_native(nil), 65)
	expect_no_glyph(t, glyph, found)
	glyphs: [2]font_types.Glyph_Id
	slice.fill(glyphs[:], font_types.Glyph_Id(123))
	codepoints := [?]u32{0x41, 0x42}
	testing.expect_value(t, charmap_map_unicode_batched(charmap, codepoints[:], glyphs[:]), 0)
	testing.expect_value(t, glyphs, [2]font_types.Glyph_Id{NOTDEF, NOTDEF})
}

@(test)
port__model__charmap__tests__maps_a_selected_unicode_subtable :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_testdata(t, VAZIRMATN_VAR) or_else nil
	defer delete(data)
	font, ok := new_static_font(t, data)
	defer font_destroy(&font)
	if !ok {
		return
	}
	testing.expect(t, charmap_has_unicode(font_charmap(&font)))
	testing.expect(t, !charmap_unicode_is_symbol(font_charmap(&font)))
	testing.expect(t, !charmap_unicode_is_mac_roman(font_charmap(&font)))
	glyph, found := charmap_map_unicode(font_charmap(&font), 'A')
	expect_glyph(t, glyph, found, 1)
	glyph, found = charmap_map_unicode(font_charmap(&font), 'B')
	expect_no_glyph(t, glyph, found)
	glyph, found = charmap_map_unicode(font_charmap(&font), 0xffff)
	expect_no_glyph(t, glyph, found)
	testing.expect(t, slice.contains(collect_unicodes(font_charmap(&font)), Pair{'A', 1}))
}

@(test)
port__model__charmap__tests__selectable_mappings_are_fixed_size_and_keep_record_identity :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, size_of(Charmap_Encoding), 12)
	testing.expect_value(t, u32(Encoding_Kind.Unicode), 'u' << 24 | 'n' << 16 | 'i' << 8 | 'c')
	testing.expect_value(t, u32(Encoding_Kind.Apple_Roman), 'a' << 24 | 'r' << 16 | 'm' << 8 | 'n')

	data := read_testdata(t, VORG) or_else nil
	defer delete(data)
	font, ok := new_static_font(t, data)
	defer font_destroy(&font)
	direct, direct_err := font_ref_make(data)
	testing.expect_value(t, direct_err, nil)
	cmap, cmap_err := table_provider_cmap(&direct)
	testing.expect_value(t, cmap_err, nil)
	if !ok {
		return
	}
	encodings := collect_encodings(font_charmap(&font))
	for encoding in encodings {
		tag, index, has_index := charmap_encoding_sfnt_index(encoding)
		testing.expect(t, has_index)
		testing.expect_value(t, tag, font_types.Tag{'c', 'm', 'a', 'p'})
		records := cmap_encoding_records(&cmap)
		if !testing.expect(t, int(index) < len(records)) {
			continue
		}
		record := records[index]
		platform_id, encoding_id, has_ids := charmap_encoding_sfnt_ids(encoding)
		testing.expect(t, has_ids)
		testing.expect_value(t, platform_id, u16(encoding_record_platform_id(record)))
		testing.expect_value(t, encoding_id, encoding_record_encoding_id(record))
		subtable, subtable_err := encoding_record_subtable(record, cmap_offset_data(&cmap))
		testing.expect_value(t, subtable_err, nil)
		glyph, found := charmap_map_code(font_charmap(&font), encoding, 'A')
		want, want_found := cmap_subtable_map_codepoint(&subtable, 'A')
		testing.expect(t, glyph == want && found == want_found)
		codes := charmap_codes(font_charmap(&font), encoding)
		for _ in 0 ..< 3 {
			code, code_glyph := charmap_codes_next(&codes) or_break
			glyph, found = charmap_map_code(font_charmap(&font), encoding, code)
			expect_glyph(t, glyph, found, u32(code_glyph))
		}
	}
	unicode := 0
	for encoding in encodings {
		unicode += int(encoding.kind == .Unicode)
	}
	testing.expect(t, unicode > 1)
	for i in 1 ..< len(encodings) {
		testing.expect(t, encodings[i - 1] != encodings[i])
	}
}

@(test)
port__model__charmap__tests__selected_subtables_are_cached_across_font_instances :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_testdata(t, VAZIRMATN_VAR) or_else nil
	defer delete(data)
	cmap_reads: int // atomic
	font, ok := new_font(t, table_source({font = data, cmap_reads = &cmap_reads}))
	defer font_destroy(&font)
	if !ok {
		return
	}
	charmap := font_charmap(&font)
	testing.expect_value(t, sync.atomic_load_explicit(&cmap_reads, .Relaxed), 0)
	glyph, found := charmap_map_unicode(charmap, 'A')
	expect_glyph(t, glyph, found, 1)
	first_reads := sync.atomic_load_explicit(&cmap_reads, .Relaxed)
	testing.expect(t, first_reads > 0)
	glyph, found = charmap_map_unicode(font_charmap(&font), 'A')
	expect_glyph(t, glyph, found, 1)
	default_instance := font_default_instance(&font)
	defer font_destroy(&default_instance)
	glyph, found = charmap_map_unicode(font_charmap(&default_instance), 'A')
	expect_glyph(t, glyph, found, 1)
	wght := [1]Variation{{tag = font_types.Tag{'w', 'g', 'h', 't'}, value = 500}}
	varied := instance_builder_build(instance_builder_variations(font_instance_builder(&font), wght[:]))
	defer font_destroy(&varied)
	testing.expect(t, len(font_normalized_coords(&varied)) != 0)
	glyph, found = charmap_map_unicode(font_charmap(&varied), 'A')
	expect_glyph(t, glyph, found, 1)
	testing.expect_value(t, sync.atomic_load_explicit(&cmap_reads, .Relaxed), first_reads)
}

@(test)
port__model__charmap__tests__resolves_default_and_non_default_variants :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_testdata(t, CMAP14_FONT1) or_else nil
	defer delete(data)
	font, ok := new_static_font(t, data)
	defer font_destroy(&font)
	if !ok {
		return
	}
	testing.expect(t, charmap_has_unicode_variants(font_charmap(&font)))
	SELECTOR :: u32(0xe0100)
	glyph, found := charmap_map_unicode_variant(font_charmap(&font), 0x4e00, SELECTOR)
	nominal, nominal_found := charmap_map_unicode(font_charmap(&font), 0x4e00)
	testing.expect(t, glyph == nominal && found == nominal_found)
	glyph, found = charmap_map_unicode_variant(font_charmap(&font), 0x4e08, SELECTOR)
	expect_glyph(t, glyph, found, 25)
	glyph, found = charmap_map_unicode_variant(font_charmap(&font), 'a', SELECTOR)
	expect_no_glyph(t, glyph, found)
	variants := collect_variants(font_charmap(&font))
	testing.expect(t, nominal_found)
	testing.expect(t, slice.contains(variants, Variant{0x4e00, SELECTOR, nominal}))
	testing.expect(t, slice.contains(variants, Variant{0x4e08, SELECTOR, 25}))
}

@(test)
port__model__charmap__tests__symbol_encoding_falls_back_to_the_private_use_page :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := read_testdata(t, CMAP4_SYMBOL_PUA) or_else nil
	defer delete(data)
	direct, direct_err := font_ref_make(data)
	testing.expect_value(t, direct_err, nil)
	cmap, cmap_err := table_provider_cmap(&direct)
	testing.expect_value(t, cmap_err, nil)
	_, _, subtable, has_subtable := cmap_best_subtable(&cmap)
	testing.expect(t, has_subtable)
	codepoint: u32
	glyph: font_types.Glyph_Id
	has_mapping := false
	for candidate in u32(0xf000) ..= 0xf0ff {
		if glyph, has_mapping = cmap_subtable_map_codepoint(&subtable, candidate); has_mapping {
			codepoint = candidate
			break
		}
	}
	if !testing.expect(t, has_mapping) {
		return
	}
	character := codepoint - 0xf000
	direct_glyph, direct_found := cmap_subtable_map_codepoint(&subtable, character)
	expect_no_glyph(t, direct_glyph, direct_found)
	font, ok := new_static_font(t, data)
	defer font_destroy(&font)
	if !ok {
		return
	}
	testing.expect(t, charmap_has_unicode(font_charmap(&font)))
	testing.expect(t, charmap_unicode_is_symbol(font_charmap(&font)))
	testing.expect(t, !charmap_unicode_is_mac_roman(font_charmap(&font)))
	mapped, found := charmap_map_unicode(font_charmap(&font), character)
	expect_glyph(t, mapped, found, u32(glyph))
	unicodes := collect_unicodes(font_charmap(&font))
	testing.expect(t, slice.contains(unicodes, Pair{codepoint, glyph}))
	testing.expect(t, !slice.contains(unicodes, Pair{character, glyph}))
	encoding, has_encoding := first_encoding(t, font_charmap(&font))
	if !has_encoding {
		return
	}
	mapped, found = charmap_map_code(font_charmap(&font), encoding, codepoint)
	expect_glyph(t, mapped, found, u32(glyph))
	testing.expect(t, slice.contains(collect_codes(font_charmap(&font), encoding), Pair{codepoint, glyph}))
}

@(test)
port__model__charmap__tests__symbol_encoding_retries_when_direct_mapping_is_notdef :: proc(t: ^testing.T) {
	testkit.begin(t)
	cmap: [dynamic]u8
	defer delete(cmap)
	append(&cmap, 0, 0, 0, 1, 0, 3, 0, 0, 0, 0, 0, 12)
	// Format 12: U+0041 maps to .notdef, while U+F041 maps to glyph 3.
	append(&cmap, 0, 12, 0, 0)
	push_u32(&cmap, 40)
	push_u32(&cmap, 0)
	push_u32(&cmap, 2)
	for mapping in ([2][2]u32{{0x41, 0}, {0xf041, 3}}) {
		push_u32(&cmap, mapping[0])
		push_u32(&cmap, mapping[0])
		push_u32(&cmap, mapping[1])
	}
	data := read_testdata(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	font, ok := new_font(t, table_source({font = data, cmap = cmap[:]}))
	defer font_destroy(&font)
	if !ok {
		return
	}
	charmap := font_charmap(&font)
	glyph, found := charmap_map_unicode(charmap, 'A')
	expect_glyph(t, glyph, found, 3)
	batched: [3]font_types.Glyph_Id
	chars := [3]u32{'A', 'B', 'A'}
	mapped := charmap_map_unicode_batched(charmap, chars[:], batched[:])
	testing.expect_value(t, batched, [3]font_types.Glyph_Id{3, NOTDEF, 3})
	testing.expect_value(t, mapped, 1)
	unicodes := collect_unicodes(charmap)
	testing.expect(t, slice.contains(unicodes, Pair{0xf041, 3}))
	for pair in unicodes {
		testing.expect(t, pair.code != 0x41)
	}
	encoding, has_encoding := first_encoding(t, charmap)
	if !has_encoding {
		return
	}
	glyph, found = charmap_map_code(charmap, encoding, 0x41)
	expect_no_glyph(t, glyph, found)
	for pair in collect_codes(charmap, encoding) {
		testing.expect(t, pair.code != 0x41)
	}
}

// Creates a `cmap` of one format 0 subtable, in temp memory, for a font with
// Tinos's tables.
//
// The subtable has the given `platform` and `encoding` IDs and maps
// each code to the glyph at that position in `glyphs`.
format0_cmap :: proc(platform: u8, encoding: u8, glyphs: [256]u8) -> []u8 {
	glyphs := glyphs
	cmap := make([dynamic]u8, context.temp_allocator)
	append(&cmap, 0, 0, 0, 1, 0, platform, 0, encoding, 0, 0, 0, 12)
	append(&cmap, 0, 0, 1, 6, 0, 0)
	append(&cmap, ..glyphs[:])
	return cmap[:]
}

@(test)
port__model__charmap__tests__mac_roman_encoding_translates_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	glyphs: [256]u8
	glyphs[0x8e] = 3 // U+00E9, encoded as Mac Roman 0x8E.
	glyphs[0] = 5
	data := read_testdata(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	font, ok := new_font(t, table_source({font = data, cmap = format0_cmap(1, 0, glyphs)}))
	defer font_destroy(&font)
	if !ok {
		return
	}
	testing.expect(t, charmap_has_unicode(font_charmap(&font)))
	testing.expect(t, !charmap_unicode_is_symbol(font_charmap(&font)))
	testing.expect(t, charmap_unicode_is_mac_roman(font_charmap(&font)))
	glyph, found := charmap_map_unicode(font_charmap(&font), 'é')
	expect_glyph(t, glyph, found, 3)
	glyph, found = charmap_map_unicode(font_charmap(&font), 'A')
	expect_no_glyph(t, glyph, found)
	// Mac Roman cannot encode U+0100, so it maps to nothing rather than
	// to what code 0 maps to.
	glyph, found = charmap_map_unicode(font_charmap(&font), 0x100)
	expect_no_glyph(t, glyph, found)
	batch := [1]font_types.Glyph_Id{9}
	codepoints := [1]u32{0x100}
	charmap_map_unicode_batched(font_charmap(&font), codepoints[:], batch[:])
	testing.expect_value(t, batch, [1]font_types.Glyph_Id{NOTDEF})
	testing.expect(t, slice.contains(collect_unicodes(font_charmap(&font)), Pair{'é', 3}))
	encoding, has_encoding := first_encoding(t, font_charmap(&font))
	if !has_encoding {
		return
	}
	glyph, found = charmap_map_code(font_charmap(&font), encoding, 0x8e)
	expect_glyph(t, glyph, found, 3)
	testing.expect(t, slice.contains(collect_codes(font_charmap(&font), encoding), Pair{0x8e, 3}))
}

@(test)
port__model__charmap__tests__format0_mappings_are_listed_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	glyphs: [256]u8
	glyphs[0x41] = 3
	glyphs[0x42] = 4
	data := read_testdata(t, TINOS_SUBSET) or_else nil
	defer delete(data)
	font, ok := new_font(t, table_source({font = data, cmap = format0_cmap(3, 1, glyphs)}))
	defer font_destroy(&font)
	if !ok {
		return
	}
	testing.expect(t, !charmap_unicode_is_mac_roman(font_charmap(&font)))
	mappings := collect_unicodes(font_charmap(&font))
	sorted := slice.clone(mappings, context.temp_allocator)
	sort_pairs(sorted)
	unique := slice.unique(sorted)
	testing.expect_value(t, len(mappings), len(unique))
	testing.expect(t, slice.contains(mappings, Pair{0x41, 3}))
	testing.expect(t, slice.contains(mappings, Pair{0x42, 4}))
}

// ---- The golden test (testdata/model-charmap-01/README.md) ----
//
// Writes the oracle's dump. A list of mappings is written as run-length items,
// one per line under its tag, and ends with `count <n>`. A list equal to one
// written before it in the same face is written as `<tag> = <name>` instead,
// `<name>` being the tag, or `e<i>.<tag>` for the list of encoding `i`. Lists
// are built in temp memory, which is freed after each face.

// Fonts under `testdata/`, dumped after the corpus.
other_fonts := [?]string {
	CMAP14_FONT1,
	CMAP12_FONT1,
	CMAP4_SYMBOL_PUA,
	CMAP6,
	NOTO_COLOR_EMOJI_FLAGS,
	VORG,
	TINOS_SUBSET,
	VAZIRMATN_VAR,
	NOTO_SERIF_DISPLAY_TRIMMED,
	NOTO_SANS_JP_CFF,
	NOTO_SERIF_REGULAR_SUBSET_PFB,
	"type1-01/notoserif-regular.subset.pfa",
	"type1-01/fonts/synth-expert.pfa",
	"type1-01/fonts/synth-isolatin1.pfb",
	"type1-01/fonts/synth-dense-binary.pfa",
	"cmap-01/standin-cmap10.ttf",
	"cmap-01/synth-cmap-formats.ttf",
	"cmap-01/synth-cmap-overlap.ttf",
	"cmap-01/synth-cmap-uvs.ttf",
	"cmap-01/synth-cmap-dmap.ttf",
	"cmap-01/synth-cmap-short.ttf",
	// The fonts the oracle synthesizes.
	"model-charmap-01/fonts/synth-charmap-symbol.ttf",
	"model-charmap-01/fonts/synth-charmap-symbol-dmap.ttf",
	"model-charmap-01/fonts/synth-charmap-symbol-cmap.ttf",
	"model-charmap-01/fonts/synth-charmap-mac-roman.ttf",
	"model-charmap-01/fonts/synth-charmap-mac-roman-dmap.ttf",
	"model-charmap-01/fonts/synth-charmap-kinds.ttf",
	"model-charmap-01/fonts/synth-charmap-uvs-dmap.ttf",
	"model-charmap-01/fonts/synth-charmap-dmap-only.ttf",
	"model-charmap-01/fonts/synth-charmap-uvs-only.ttf",
	"model-charmap-01/fonts/synth-charmap-none.ttf",
	"model-charmap-01/fonts/synth-charmap-dmap-ids.ttf",
	"model-charmap-01/fonts/synth-charmap-past-glyphs.ttf",
}

// Run-length items of (codepoint, glyph) pairs: `<first cp> <count>
// <first glyph> <mode>`, where a run goes up by one codepoint and one glyph
// (`+`) or by one codepoint and the same glyph (`=`); `.` is a run of one.
Pair_Runs :: struct {
	items:   strings.Builder,
	has_run: bool,
	start:   u64,
	count:   u64,
	first:   u64,
	last:    u64,
	mode:    u8,
	n:       int,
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

pair_runs_push :: proc(r: ^Pair_Runs, code: u32, glyph: font_types.Glyph_Id) {
	r.n += 1
	cp, gid := u64(code), u64(glyph)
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
			return
		}
	}
	pair_runs_flush(r)
	r.has_run, r.start, r.count, r.first, r.last, r.mode = true, cp, 1, gid, gid, '.'
}

// The items, one per line, ending with the count.
pair_runs_finish :: proc(r: ^Pair_Runs) -> string {
	pair_runs_flush(r)
	fmt.sbprintf(&r.items, "count %d\n", r.n)
	return strings.to_string(r.items)
}

pair_runs_of :: proc(pairs: []Pair) -> string {
	runs := pair_runs_make()
	for pair in pairs {
		pair_runs_push(&runs, pair.code, pair.glyph)
	}
	return pair_runs_finish(&runs)
}

// A list written for one face, by name.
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

// Codes past every mapping.
PROBES :: [5]u32{0x110000, 0x7FFF_FFFF, 0xFFFF_FFF0, 0xFFFF_FFFE, 0xFFFF_FFFF}

// `batch <name>`: the count `charmap_map_unicode_batched` returns, and the
// FNV-1a 64 of the glyph ids it writes, as big-endian `u32`s.
dump_batch :: proc(d: ^Golden_Dump, charmap: Charmap, name: string, codepoints: []u32) {
	glyphs := make([]font_types.Glyph_Id, len(codepoints), context.temp_allocator)
	slice.fill(glyphs, font_types.Glyph_Id(0xABCDEF))
	mapped := charmap_map_unicode_batched(charmap, codepoints, glyphs)
	h := u64(0xcbf29ce484222325)
	for glyph in glyphs {
		for shift := uint(24);; shift -= 8 {
			h ~= u64(u8(u32(glyph) >> shift))
			h *= 0x100000001b3
			if shift == 0 {
				break
			}
		}
	}
	golden_line(d, "batch %s %d %d %016x", name, len(codepoints), mapped, h)
}

// `charmap_map_unicode_variant` for each selector yielded and its neighbours,
// over 0, U+10FFFF and the codepoints next to those yielded: `mv <selector>`
// and items `<first cp>:<count>:<glyph or None>` for runs of consecutive
// codepoints of one result.
dump_variants :: proc(d: ^Golden_Dump, charmap: Charmap) {
	variants := collect_variants(charmap)
	selectors := make([dynamic]u32, context.temp_allocator)
	append(&selectors, 0)
	cps := make([dynamic]u32, context.temp_allocator)
	append(&cps, 0, 0x10FFFF)
	for v in variants {
		golden_line(d, "uvs %d %d %d", v.selector, v.codepoint, u32(v.glyph))
		for s in ([3]u32{v.selector - 1, v.selector, v.selector + 1}) {
			if !slice.contains(selectors[:], s) {
				append(&selectors, s)
			}
		}
		append(&cps, v.codepoint - 1, v.codepoint, v.codepoint + 1)
	}
	slice.sort(cps[:])
	unique := slice.unique(cps[:])
	Run :: struct {
		glyph: Maybe(font_types.Glyph_Id),
		start: u64,
		count: u64,
	}
	flush :: proc(line: ^strings.Builder, run: Maybe(Run)) {
		r, has_run := run.?
		if !has_run {
			return
		}
		if glyph, found := r.glyph.?; found {
			fmt.sbprintf(line, " %d:%d:%d", r.start, r.count, u32(glyph))
		} else {
			fmt.sbprintf(line, " %d:%d:None", r.start, r.count)
		}
	}
	for selector in selectors {
		line := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&line, "mv %d", selector)
		run: Maybe(Run)
		for cp in unique {
			result: Maybe(font_types.Glyph_Id)
			if glyph, found := charmap_map_unicode_variant(charmap, cp, selector); found {
				result = glyph
			}
			if r, has_run := &run.?; has_run && r.glyph == result && u64(cp) == r.start + r.count {
				r.count += 1
				continue
			}
			flush(&line, run)
			run = Run{result, u64(cp), 1}
		}
		flush(&line, run)
		golden_line(d, "%s", strings.to_string(line))
	}
}

// Every code `charmap_map_code` maps among the 16-bit codes, the codes next to
// those listed above them, and the probes.
map_code_runs :: proc(charmap: Charmap, encoding: Charmap_Encoding, codes: []Pair) -> string {
	above := make([dynamic]u32, context.temp_allocator)
	for pair in codes {
		if pair.code > 0xFFFF {
			append(&above, pair.code - 1, pair.code, pair.code + 1)
		}
	}
	slice.sort(above[:])
	runs := pair_runs_make()
	push :: proc(runs: ^Pair_Runs, charmap: Charmap, encoding: Charmap_Encoding, code: u32) {
		if glyph, found := charmap_map_code(charmap, encoding, code); found {
			pair_runs_push(runs, code, glyph)
		}
	}
	for code in u32(0) ..= 0xFFFF {
		push(&runs, charmap, encoding, code)
	}
	for code in slice.unique(above[:]) {
		if code > 0xFFFF {
			push(&runs, charmap, encoding, code)
		}
	}
	for code in PROBES {
		push(&runs, charmap, encoding, code)
	}
	return pair_runs_finish(&runs)
}

dump_face :: proc(d: ^Golden_Dump, font: ^Font) {
	charmap := font_charmap(font)
	golden_line(
		d,
		"glyphs %d unicode %v symbol %v mac_roman %v variants %v",
		font_num_glyphs(font),
		charmap_has_unicode(charmap),
		charmap_unicode_is_symbol(charmap),
		charmap_unicode_is_mac_roman(charmap),
		charmap_has_unicode_variants(charmap),
	)
	seen := make([dynamic]Seen_List, context.temp_allocator)
	runs := pair_runs_make()
	for cp in u32(0) ..= 0x10FFFF {
		if glyph, found := charmap_map_unicode(charmap, cp); found {
			pair_runs_push(&runs, cp, glyph)
		}
	}
	for cp in PROBES {
		if glyph, found := charmap_map_unicode(charmap, cp); found {
			pair_runs_push(&runs, cp, glyph)
		}
	}
	emit(d, &seen, "", "map", "map", pair_runs_finish(&runs))
	listed := collect_unicodes(charmap)
	emit(d, &seen, "", "unicodes", "unicodes", pair_runs_of(listed))
	codepoints := make([dynamic]u32, context.temp_allocator)
	for cp := u32(0); cp <= 0x11000; cp += 7 {
		append(&codepoints, cp)
	}
	dump_batch(d, charmap, "up", codepoints[:])
	slice.reverse(codepoints[:])
	dump_batch(d, charmap, "down", codepoints[:])
	clear(&codepoints)
	for pair in listed {
		append(&codepoints, pair.code)
	}
	dump_batch(d, charmap, "listed", codepoints[:])
	dump_variants(d, charmap)
	for encoding, i in collect_encodings(charmap) {
		line := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&line, "encoding %d kind %08x", i, u32(encoding.kind))
		if tag, index, ok := charmap_encoding_sfnt_index(encoding); ok {
			tag := tag
			fmt.sbprintf(&line, " table %s %d", string(tag[:]), index)
		} else {
			strings.write_string(&line, " table None")
		}
		if platform_id, encoding_id, ok := charmap_encoding_sfnt_ids(encoding); ok {
			fmt.sbprintf(&line, " ids %d %d", platform_id, encoding_id)
		} else {
			strings.write_string(&line, " ids None")
		}
		golden_line(d, "%s", strings.to_string(line))
		codes := collect_codes(charmap, encoding)
		emit(d, &seen, "  ", "codes", fmt.tprintf("e%d.codes", i), pair_runs_of(codes))
		emit(d, &seen, "  ", "map", fmt.tprintf("e%d.map", i), map_code_runs(charmap, encoding, codes))
	}
}

dump_charmap_file :: proc(d: ^Golden_Dump, data: []u8) {
	format, has_format := format_make(data)
	faces := format_num_fonts(format) if has_format else 0
	golden_line(d, "faces %d", faces)
	for face in 0 ..= faces {
		if font, ok := font_make(source_from_blob(Blob(data)), face); ok {
			golden_line(d, "face %d", face)
			dump_face(d, &font)
			font_destroy(&font)
		} else {
			golden_line(d, "face %d none", face)
		}
		free_all(context.temp_allocator)
		// A Type 1 file holds one font, whatever the index.
		if _, ok := format.(Format_Type1); ok && has_format {
			break
		}
	}
}

// Dumps the file and compares it with its golden, `<name>.charmap.txt`.
check_charmap_file :: proc(t: ^testing.T, name: string, data: []u8) {
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	dump_charmap_file(&d, data)
	golden_expect(t, fmt.tprintf("model-charmap-01/%s.charmap.txt", name), strings.to_string(d.text))
	free_all(context.temp_allocator)
}

@(test)
port__model__charmap__corpus_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		data := golden_read(t, entry) or_continue
		check_charmap_file(t, entry.name, data)
		delete(data)
	}
	for rel in other_fonts {
		data := read_testdata(t, rel) or_continue
		check_charmap_file(t, rel[strings.last_index_byte(rel, '/') + 1:], data)
		delete(data)
	}
	data, ok := testkit.read_crate_file(t, "crates/core/engine", "tests/fixtures/bare.cff", context.allocator)
	if ok {
		check_charmap_file(t, "bare.cff", data)
		delete(data)
	}
}

// Fonts whose mutants (`golden_expect_mutants`) are dumped.
@(rodata)
mutant_fonts := [?]string {
	"model-charmap-01/fonts/cmap14_font1.ttf",
	"model-charmap-01/fonts/cmap12_font1.ttf",
	"model-charmap-01/fonts/cmap4_symbol_pua.ttf",
	"model-charmap-01/fonts/synth-charmap-mac-roman-dmap.ttf",
	"model-charmap-01/fonts/synth-charmap-symbol-dmap.ttf",
	"model-charmap-01/fonts/synth-charmap-uvs-dmap.ttf",
	"cmap-01/synth-cmap-overlap.ttf",
	"type1-01/fonts/synth-isolatin1.pfb",
}

// Fonts with a few bytes overwritten, or cut short, read the same way.
@(test)
port__model__charmap__mutants_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden_expect_mutants(t, "model-charmap-01", mutant_fonts[:], 8, proc(t: ^testing.T, d: ^Golden_Dump, data: []u8) {
		dump_charmap_file(d, data)
	})
}
