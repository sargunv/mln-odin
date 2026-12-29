#+test
#+private file
package mln_third_party_read_fonts

// The golden tests build the text that the oracle writes, through this package,
// and compare it with `testdata/kern-01/` (`golden_expect`), whose README.md
// describes it.

import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"

// Big-endian values appended to a byte buffer.
be_u8s :: proc(b: ^[dynamic]u8, values: ..u8) {
	append(b, ..values)
}

be_u16s :: proc(b: ^[dynamic]u8, values: ..u16) {
	for v in values {
		append(b, u8(v >> 8), u8(v))
	}
}

be_i16s :: proc(b: ^[dynamic]u8, values: ..i16) {
	for v in values {
		be_u16s(b, u16(v))
	}
}

be_u32s :: proc(b: ^[dynamic]u8, values: ..u32) {
	for v in values {
		append(b, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
	}
}

be_i32s :: proc(b: ^[dynamic]u8, values: ..i32) {
	for v in values {
		be_u32s(b, u32(v))
	}
}

// A kerning lookup's result as one value, for `testing.expect_value`.
kerning_maybe :: proc(value: i32, ok: bool) -> Maybe(i32) {
	if ok {
		return value
	}
	return nil
}

Kern_Subtable_Item :: struct {
	subtable: Kern_Subtable,
	err:      Read_Error,
}

// Every subtable that `kern_subtables` gives. Free with `delete`.
collect_kern_subtables :: proc(kern: ^Kern) -> []Kern_Subtable_Item {
	items: [dynamic]Kern_Subtable_Item
	it := kern_subtables(kern)
	for subtable, err in kern_subtables_next(&it) {
		append(&items, Kern_Subtable_Item{subtable, err})
	}
	return items[:]
}

// ---- kern ----

Pair_Value :: struct {
	left:  u32,
	right: u32,
	value: i32,
}

@(test)
port__tables__kern__tests__ot_format_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// from https://github.com/fonttools/fonttools/blob/729b3d2960efd3/Tests/ttLib/tables/_k_e_r_n_test.py#L9
	KERN_VER_0_FMT_0_DATA := [?]u8 {
		0x00,
		0x00, // "0000 "  #  0: version=0
		0x00,
		0x01, // "0001 "  #  2: nTables=1
		0x00,
		0x00, // "0000 "  #  4: version=0 (bogus field, unused)
		0x00,
		0x20, // "0020 "  #  6: length=32
		0x00, // "00 "  #  8: format=0
		0x01, // "01 "  #  9: coverage=1
		0x00,
		0x03, // "0003 "  # 10: nPairs=3
		0x00,
		0x0C, // "000C "  # 12: searchRange=12
		0x00,
		0x01, // "0001 "  # 14: entrySelector=1
		0x00,
		0x06, // "0006 "  # 16: rangeShift=6
		0x00,
		0x04,
		0x00,
		0x0C,
		0xFF,
		0xD8, // "0004 000C FFD8 "  # 18: l=4, r=12, v=-40
		0x00,
		0x04,
		0x00,
		0x1C,
		0x00,
		0x28, // "0004 001C 0028 "  # 24: l=4, r=28, v=40
		0x00,
		0x05,
		0x00,
		0x28,
		0xFF,
		0xCE, // "0005 0028 FFCE "  # 30: l=5, r=40, v=-50
	}
	kern, err := font_read_read(Kern, Font_Data{KERN_VER_0_FMT_0_DATA[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	ot_kern, is_ot := kern.(Ot_Kern)
	if !testing.expect(t, is_ot, "Should be an OpenType kerning table") {
		return
	}
	testing.expect_value(t, ot_kern_version(&ot_kern), 0)
	testing.expect_value(t, ot_kern_n_tables(&ot_kern), 1)
	subtables := collect_kern_subtables(&kern)
	defer delete(subtables, context.allocator)
	testing.expect_value(t, len(subtables), 1)
	if len(subtables) < 1 || !testing.expect_value(t, subtables[0].err, nil) {
		return
	}
	subtable := &subtables[0].subtable
	testing.expect(t, kern_subtable_is_horizontal(subtable))
	ot_subtable, is_ot_subtable := subtable.(Ot_Subtable)
	if !testing.expect(t, is_ot_subtable, "Should be an OpenType subtable") {
		return
	}
	testing.expect_value(t, ot_subtable_coverage(&ot_subtable), 1)
	testing.expect_value(t, ot_subtable_length(&ot_subtable), 32)
	check_format_0(t, subtable)
}

@(test)
port__tables__kern__tests__aat_format_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// As above, but modified for AAT
	KERN_VER_1_FMT_0_DATA := [?]u8 {
		0x00,
		0x01,
		0x00,
		0x00, // "0001 0000"  #  0: version=1.0
		0x00,
		0x00,
		0x00,
		0x01, // "0000 0001 "  #  4: nTables=1
		0x00,
		0x00,
		0x00,
		0x22, // "0000 0020 "  #  8: length=34
		0x00, // "00 "  #  12: coverage=0
		0x00, // "00 "  #  13: format=0
		0x00,
		0x00, // "0000" #  14: tupleIndex=0
		0x00,
		0x03, // "0003 "  # 16: nPairs=3
		0x00,
		0x0C, // "000C "  # 18: searchRange=12
		0x00,
		0x01, // "0001 "  # 20: entrySelector=1
		0x00,
		0x06, // "0006 "  # 22: rangeShift=6
		0x00,
		0x04,
		0x00,
		0x0C,
		0xFF,
		0xD8, // "0004 000C FFD8 "  # 24: l=4, r=12, v=-40
		0x00,
		0x04,
		0x00,
		0x1C,
		0x00,
		0x28, // "0004 001C 0028 "  # 30: l=4, r=28, v=40
		0x00,
		0x05,
		0x00,
		0x28,
		0xFF,
		0xCE, // "0005 0028 FFCE "  # 36: l=5, r=40, v=-50
	}
	kern, err := font_read_read(Kern, Font_Data{KERN_VER_1_FMT_0_DATA[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	aat_kern, is_aat := kern.(Aat_Kern)
	if !testing.expect(t, is_aat, "Should be an AAT kerning table") {
		return
	}
	testing.expect_value(t, aat_kern_version(&aat_kern), font_types.MAJOR_MINOR_VERSION_1_0)
	testing.expect_value(t, aat_kern_n_tables(&aat_kern), 1)
	subtables := collect_kern_subtables(&kern)
	defer delete(subtables, context.allocator)
	testing.expect_value(t, len(subtables), 1)
	if len(subtables) < 1 || !testing.expect_value(t, subtables[0].err, nil) {
		return
	}
	subtable := &subtables[0].subtable
	testing.expect(t, kern_subtable_is_horizontal(subtable))
	aat_subtable, is_aat_subtable := subtable.(Aat_Subtable)
	if !testing.expect(t, is_aat_subtable, "Should be an AAT subtable") {
		return
	}
	testing.expect_value(t, aat_subtable_coverage(&aat_subtable), 0)
	testing.expect_value(t, aat_subtable_length(&aat_subtable), 34)
	check_format_0(t, subtable)
}

// The search orders pairs by the left glyph's full 16 bits, then the
// right's: a right glyph past 0x7FFF must not carry into the left one.
@(test)
port__tables__kerx__pair_kerning_orders_pairs_by_both_full_glyph_ids :: proc(t: ^testing.T) {
	testkit.begin(t)
	Raw_Pair :: struct {
		left, right: u16,
		value:       i16,
	}
	RAW :: [?]Raw_Pair{{0, 5, -1}, {0, 0x9C40, -2}, {0, 0xFFFF, -3}, {1, 5, -4}, {1, 0x8000, -5}, {0x8000, 0, -6}}
	pairs: [len(RAW)]Subtable0_Pair
	for p, i in RAW {
		pairs[i] = Subtable0_Pair {
			left  = font_types.big_endian_from(font_types.Glyph_Id16(p.left)),
			right = font_types.big_endian_from(font_types.Glyph_Id16(p.right)),
			value = font_types.big_endian_from(p.value),
		}
	}
	for p in RAW {
		value, ok := pair_kerning(pairs[:], font_types.Glyph_Id(p.left), font_types.Glyph_Id(p.right))
		testing.expectf(
			t,
			ok && value == i32(p.value),
			"left = %d, right = %d: got (%d, %v), want %d",
			p.left,
			p.right,
			value,
			ok,
			p.value,
		)
	}
	_, ok := pair_kerning(pairs[:], font_types.Glyph_Id(0), font_types.Glyph_Id(0x8000))
	testing.expect(t, !ok)
	_, ok = pair_kerning(pairs[:], font_types.Glyph_Id(0x10000), font_types.Glyph_Id(5))
	testing.expect(t, !ok)
}

check_format_0 :: proc(t: ^testing.T, subtable: ^Kern_Subtable, loc := #caller_location) {
	kind, err := kern_subtable_kind(subtable)
	if !testing.expect_value(t, err, nil, loc = loc) {
		return
	}
	format0, is_format0 := kind.(Kern_Subtable0)
	if !testing.expect(t, is_format0, "Should be a format 0 subtable", loc = loc) {
		return
	}
	EXPECTED := [?]Pair_Value{{4, 12, -40}, {4, 28, 40}, {5, 40, -50}}
	pairs: [dynamic]Pair_Value
	defer delete(pairs)
	for pair in kern_subtable0_pairs(&format0) {
		append(
			&pairs,
			Pair_Value {
				u32(subtable0_pair_left(pair)),
				u32(subtable0_pair_right(pair)),
				i32(subtable0_pair_value(pair)),
			},
		)
	}
	testing.expect(t, slice.equal(pairs[:], EXPECTED[:]), loc = loc)
	for e in EXPECTED {
		got := kerning_maybe(
			kern_subtable0_kerning(&format0, font_types.Glyph_Id(e.left), font_types.Glyph_Id(e.right)),
		)
		testing.expectf(
			t,
			got == Maybe(i32)(e.value),
			"left = %d, right = %d: got %v, want %v",
			e.left,
			e.right,
			got,
			e.value,
			loc = loc,
		)
	}
}

@(test)
port__tables__kern__tests__format_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	kern, err := font_read_read(Kern, Font_Data{kern_format_2[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	subtables: [dynamic]Kern_Subtable
	defer delete(subtables)
	it := kern_subtables(&kern)
	for subtable, subtable_err in kern_subtables_next(&it) {
		if subtable_err == nil {
			append(&subtables, subtable)
		}
	}
	testing.expect_value(t, len(subtables), 3)
	if len(subtables) < 3 {
		return
	}
	// First subtable is format 0 so ignore it
	check_format_2(
		t,
		&subtables[1],
		{
			{68, 60, -100},
			{68, 61, -20},
			{68, 88, -20},
			{69, 67, -30},
			{69, 69, -30},
			{69, 70, -30},
			{69, 71, -30},
			{69, 73, -30},
			{69, 81, -30},
			{69, 83, -30},
			{72, 67, -20},
			{72, 69, -20},
			{72, 70, -20},
			{72, 71, -20},
			{72, 73, -20},
			{72, 81, -20},
			{72, 83, -20},
			{81, 60, -100},
			{81, 61, -20},
			{81, 88, -20},
			{82, 60, -100},
			{82, 61, -20},
			{82, 88, -20},
			{84, 67, -50},
			{84, 69, -50},
			{84, 70, -50},
			{84, 71, -50},
			{84, 73, -50},
			{84, 81, -50},
			{84, 83, -50},
			{88, 67, -20},
			{88, 69, -20},
			{88, 70, -20},
			{88, 71, -20},
			{88, 73, -20},
			{88, 81, -20},
			{88, 83, -20},
		},
	)
	check_format_2(
		t,
		&subtables[2],
		{
			{60, 67, -100},
			{60, 69, -100},
			{60, 70, -100},
			{60, 71, -100},
			{60, 73, -100},
			{60, 81, -100},
			{60, 83, -100},
		},
	)
}

check_format_2 :: proc(t: ^testing.T, subtable: ^Kern_Subtable, expected: []Pair_Value, loc := #caller_location) {
	kind, err := kern_subtable_kind(subtable)
	if !testing.expect_value(t, err, nil, loc = loc) {
		return
	}
	format2, is_format2 := kind.(Kern_Subtable2)
	if !testing.expect(t, is_format2, "Should be a format 2 subtable", loc = loc) {
		return
	}
	for e in expected {
		got := kerning_maybe(
			kern_subtable2_kerning(&format2, font_types.Glyph_Id(e.left), font_types.Glyph_Id(e.right)),
		)
		testing.expectf(
			t,
			got == Maybe(i32)(e.value),
			"left = %d, right = %d: got %v, want %v",
			e.left,
			e.right,
			got,
			e.value,
			loc = loc,
		)
	}
}

// Kern version 1, format 2 kern table taken from
// HarfRuzz test font
// <https://github.com/harfbuzz/harfruzz/blob/b3704a4b51ec045a1acf531a3c4600db4aa55446/tests/fonts/in-house/e39391c77a6321c2ac7a2d644de0396470cd4bfe.ttf>
@(rodata)
kern_format_2 := [?]u8 {
	0x0,
	0x1,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x3,
	0x0,
	0x0,
	0x0,
	0x16,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x1,
	0x0,
	0x6,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x24,
	0x0,
	0x3C,
	0xFF,
	0x7E,
	0x0,
	0x0,
	0x1,
	0x74,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x12,
	0x0,
	0x7C,
	0x0,
	0xB0,
	0x0,
	0x10,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xEC,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xEC,
	0xFF,
	0xEC,
	0xFF,
	0xBA,
	0xFF,
	0x9C,
	0xFF,
	0xD8,
	0xFF,
	0xE2,
	0xFF,
	0x7E,
	0x0,
	0x0,
	0xFF,
	0xEC,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xE2,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xCE,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x44,
	0x0,
	0x18,
	0x0,
	0x34,
	0x0,
	0x58,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x22,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x34,
	0x0,
	0x34,
	0x0,
	0x10,
	0x0,
	0x6A,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x46,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x46,
	0x0,
	0x37,
	0x0,
	0x60,
	0x0,
	0x10,
	0x0,
	0x0,
	0x0,
	0x8,
	0x0,
	0xE,
	0x0,
	0xC,
	0x0,
	0xA,
	0x0,
	0x6,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0x2,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x4,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x4,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0x2,
	0x0,
	0x2,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0x0,
	0x3,
	0x84,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x16,
	0x1,
	0x44,
	0x2,
	0x64,
	0x0,
	0x10,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xC4,
	0xFF,
	0xCE,
	0xFF,
	0xB0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0x9C,
	0xFF,
	0xC4,
	0xFF,
	0x7E,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xD8,
	0xFF,
	0xD8,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xE2,
	0xFF,
	0xD8,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0x7E,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0x60,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xD8,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xE2,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xD8,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xD8,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xD8,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0x6A,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0x7E,
	0xFF,
	0xE2,
	0xFF,
	0x9C,
	0xFF,
	0x56,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xCE,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xCE,
	0xFF,
	0xD8,
	0xFF,
	0xD8,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xCE,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0x9C,
	0xFF,
	0xB0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xEC,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xFF,
	0xEC,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x24,
	0x0,
	0x8E,
	0x1,
	0x18,
	0x0,
	0x10,
	0x0,
	0x10,
	0x1,
	0x2,
	0x0,
	0x10,
	0x0,
	0x94,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x1,
	0x2E,
	0x0,
	0x10,
	0x0,
	0xD6,
	0x0,
	0x10,
	0x0,
	0x10,
	0x1,
	0x2,
	0x0,
	0xAA,
	0x0,
	0x10,
	0x0,
	0xC0,
	0x0,
	0x10,
	0x0,
	0xEC,
	0x1,
	0x2E,
	0x0,
	0x26,
	0x0,
	0x68,
	0x0,
	0x52,
	0x0,
	0x3C,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x7E,
	0x0,
	0x10,
	0x1,
	0x2,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x7E,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x1,
	0x18,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x7E,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x7E,
	0x0,
	0x10,
	0x0,
	0x7E,
	0x0,
	0x7E,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x0,
	0x10,
	0x1,
	0x2,
	0x0,
	0x24,
	0x0,
	0x8E,
	0x0,
	0x6,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x8,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x4,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xC,
	0x0,
	0x14,
	0x0,
	0xE,
	0x0,
	0x10,
	0x0,
	0x12,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0x2,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0xA,
	0x0,
	0xA,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0xA,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x4,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x4,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x2,
	0x0,
	0x2,
	0x0,
	0x2,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x6,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x6,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x4,
	0x0,
	0x2,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x0,
	0x4,
}

@(test)
port__tables__kern__tests__format_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Build a simple NxM kerning array with 5 glyphs
	buf: [dynamic]u8
	defer delete(buf)
	be_u16s(&buf, 5) // glyphCount
	be_u8s(&buf, 4) // kernValueCount
	be_u8s(&buf, 3) // leftClassCount
	be_u8s(&buf, 2) // rightClassCount
	be_u8s(&buf, 0) // unused flags
	be_i16s(&buf, 0, -10, -20, 12) // kernValues
	be_u8s(&buf, 0, 2, 1, 1, 2) // leftClass
	be_u8s(&buf, 0, 1, 1, 0, 1) // rightClass
	be_u8s(&buf, 0, 1, 2, 3, 2, 1) // kernIndex
	format3, err := font_read_read(Subtable3, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	EXPECTED :: [25]Pair_Value {
		{0, 0, 0},
		{0, 1, -10},
		{0, 2, -10},
		{0, 3, 0},
		{0, 4, -10},
		{1, 0, -20},
		{1, 1, -10},
		{1, 2, -10},
		{1, 3, -20},
		{1, 4, -10},
		{2, 0, -20},
		{2, 1, 12},
		{2, 2, 12},
		{2, 3, -20},
		{2, 4, 12},
		{3, 0, -20},
		{3, 1, 12},
		{3, 2, 12},
		{3, 3, -20},
		{3, 4, 12},
		{4, 0, -20},
		{4, 1, -10},
		{4, 2, -10},
		{4, 3, -20},
		{4, 4, -10},
	}
	for e in EXPECTED {
		got := kerning_maybe(subtable3_kerning(&format3, font_types.Glyph_Id(e.left), font_types.Glyph_Id(e.right)))
		testing.expectf(
			t,
			got == Maybe(i32)(e.value),
			"left = %d, right = %d: got %v, want %v",
			e.left,
			e.right,
			got,
			e.value,
		)
	}
}

// ---- kerx ----

@(test)
port__tables__kerx__tests__parse_subtable0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	buf: [dynamic]u8
	defer delete(buf)
	// n_pairs, bsearch params
	be_u32s(&buf, 6, 0, 0, 0)
	// just some randomly generated pairs (left, right, kerning adjustment)
	pairs := [?]Pair_Value{{0, 1, -10}, {2, 4, 22}, {0, 3, -6}, {8, 2, 500}, {10, 1, 42}, {9, 12, -1000}}
	// pairs must be sorted by left and right packed into a u32
	slice.sort_by_key(pairs[:], proc(pair: Pair_Value) -> u32 {return (pair.left << 16) | pair.right})
	for pair in pairs {
		be_u16s(&buf, u16(pair.left))
		be_u16s(&buf, u16(pair.right))
		be_i16s(&buf, i16(pair.value))
	}
	subtable0, err := font_read_read(Kerx_Subtable0, Font_Data{buf[:]})
	if !testing.expect_value(t, err, nil) {
		return
	}
	for pair in pairs {
		got := kerning_maybe(
			kerx_subtable0_kerning(&subtable0, font_types.Glyph_Id(pair.left), font_types.Glyph_Id(pair.right)),
		)
		testing.expect_value(t, got, Maybe(i32)(pair.value))
	}
}

@(test)
port__tables__kerx__tests__parse_subtable1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := format_one_four_build_subtable(.One)
	defer delete(data, context.allocator)
	subtable1, err := font_read_read(Subtable1, Font_Data{data})
	if !testing.expect_value(t, err, nil) {
		return
	}
	values: [dynamic]i16
	defer delete(values)
	// The values array is unsized in the format so we need
	// to limit it for comparison
	for value, i in subtable1.values {
		if i >= len(ONE_EXPECTED) {
			break
		}
		append(&values, font_types.big_endian_get(value))
	}
	one_expected := ONE_EXPECTED
	testing.expect(t, slice.equal(values[:], one_expected[:]))
}

@(test)
port__tables__kerx__tests__parse_subtable2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := format_two_six_build_subtable(.Two)
	defer delete(data, context.allocator)
	subtable, err := font_read_read(Kerx_Subtable2, Font_Data{data})
	if !testing.expect_value(t, err, nil) {
		return
	}
	values: [dynamic]i32
	defer delete(values)
	for left in u32(0) ..< 4 {
		for right in u32(0) ..< 4 {
			kerning, ok := kerx_subtable2_kerning(&subtable, font_types.Glyph_Id(left), font_types.Glyph_Id(right))
			if !testing.expectf(t, ok, "expected kerning value for %d and %d", left, right) {
				return
			}
			append(&values, kerning)
		}
	}
	two_six_expected := TWO_SIX_EXPECTED
	testing.expect(t, slice.equal(values[:], two_six_expected[:]))
}

Index_Pair :: struct {
	left:  u16,
	right: u16,
}

@(test)
port__tables__kerx__tests__parse_subtable4_control_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := format_one_four_build_subtable(.Four_Control_Points)
	defer delete(data, context.allocator)
	subtable4, err := font_read_read(Subtable4, Font_Data{data})
	if !testing.expect_value(t, err, nil) {
		return
	}
	action, is_control_points := subtable4.actions.(Subtable4_Actions_Control_Points)
	if !testing.expect(t, is_control_points, "expected subtable 4 control points action") {
		return
	}
	values: [dynamic]Index_Pair
	defer delete(values)
	for i := 0; i + 2 <= len(action) && len(values) < len(FOUR_OUTLINE_ANKR_EXPECTED); i += 2 {
		append(&values, Index_Pair{font_types.big_endian_get(action[i]), font_types.big_endian_get(action[i + 1])})
	}
	four_expected := FOUR_OUTLINE_ANKR_EXPECTED
	testing.expect(t, slice.equal(values[:], four_expected[:]))
}

@(test)
port__tables__kerx__tests__parse_subtable4_anchor_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := format_one_four_build_subtable(.Four_Anchor_Points)
	defer delete(data, context.allocator)
	subtable4, err := font_read_read(Subtable4, Font_Data{data})
	if !testing.expect_value(t, err, nil) {
		return
	}
	action, is_anchor_points := subtable4.actions.(Subtable4_Actions_Anchor_Points)
	if !testing.expect(t, is_anchor_points, "expected subtable 4 anchor points action") {
		return
	}
	values: [dynamic]Index_Pair
	defer delete(values)
	for i := 0; i + 2 <= len(action) && len(values) < len(FOUR_OUTLINE_ANKR_EXPECTED); i += 2 {
		append(&values, Index_Pair{font_types.big_endian_get(action[i]), font_types.big_endian_get(action[i + 1])})
	}
	four_expected := FOUR_OUTLINE_ANKR_EXPECTED
	testing.expect(t, slice.equal(values[:], four_expected[:]))
}

@(test)
port__tables__kerx__tests__parse_subtable4_coords :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := format_one_four_build_subtable(.Four_Coords)
	defer delete(data, context.allocator)
	subtable4, err := font_read_read(Subtable4, Font_Data{data})
	if !testing.expect_value(t, err, nil) {
		return
	}
	action, is_coords := subtable4.actions.([]font_types.Big_Endian(i16))
	if !testing.expect(t, is_coords, "expected subtable 4 coords action") {
		return
	}
	values: [dynamic][4]i16
	defer delete(values)
	for i := 0; i + 4 <= len(action) && len(values) < len(FOUR_COORDS_EXPECTED); i += 4 {
		append(
			&values,
			[4]i16 {
				font_types.big_endian_get(action[i]),
				font_types.big_endian_get(action[i + 1]),
				font_types.big_endian_get(action[i + 2]),
				font_types.big_endian_get(action[i + 3]),
			},
		)
	}
	four_coords_expected := FOUR_COORDS_EXPECTED
	testing.expect(t, slice.equal(values[:], four_coords_expected[:]))
}

@(test)
port__tables__kerx__tests__parse_subtable6_short :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := format_two_six_build_subtable(.Six_Short)
	defer delete(data, context.allocator)
	subtable, err := font_read_read_with_args(Subtable6, Font_Data{data}, 0)
	if !testing.expect_value(t, err, nil) {
		return
	}
	_, is_short := subtable.(Subtable6_Short_Values)
	if !testing.expect(t, is_short, "expected short values in subtable 6") {
		return
	}
	check_subtable6(t, &subtable)
}

@(test)
port__tables__kerx__tests__parse_subtable6_long :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := format_two_six_build_subtable(.Six_Long)
	defer delete(data, context.allocator)
	subtable, err := font_read_read_with_args(Subtable6, Font_Data{data}, 0)
	if !testing.expect_value(t, err, nil) {
		return
	}
	_, is_long := subtable.(Subtable6_Long_Values)
	if !testing.expect(t, is_long, "expected long values in subtable 6") {
		return
	}
	check_subtable6(t, &subtable)
}

@(test)
port__tables__kerx__tests__parse_subtable6_long_vector :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := format_two_six_build_subtable(.Six_Long_Vector)
	defer delete(data, context.allocator)
	subtable, err := font_read_read_with_args(Subtable6, Font_Data{data}, 1)
	if !testing.expect_value(t, err, nil) {
		return
	}
	_, is_long := subtable.(Subtable6_Long_Values)
	if !testing.expect(t, is_long, "expected long values in subtable 6") {
		return
	}
	check_subtable6(t, &subtable)
}

check_subtable6 :: proc(t: ^testing.T, subtable: ^Subtable6, loc := #caller_location) {
	values: [dynamic]i32
	defer delete(values)
	for left in u32(0) ..< 4 {
		for right in u32(0) ..< 4 {
			kerning, ok := subtable6_kerning(subtable, font_types.Glyph_Id(left), font_types.Glyph_Id(right))
			if !testing.expectf(t, ok, "expected kerning value for %d and %d", left, right, loc = loc) {
				return
			}
			append(&values, kerning)
		}
	}
	two_six_expected := TWO_SIX_EXPECTED
	testing.expect(t, slice.equal(values[:], two_six_expected[:]), loc = loc)
}

// Just kerning adjustment values
ONE_EXPECTED :: [8]i16{-40, -20, -10, 0, 10, 20, 40, 80}

// Mark/Current glyph indices. Either outline points or indices into the ankr
// table depending on format 4 action type.
FOUR_OUTLINE_ANKR_EXPECTED :: [4]Index_Pair{{0, 2}, {2, 4}, {4, 8}, {8, 16}}

// Mark/Current xy coordinates
FOUR_COORDS_EXPECTED :: [4][4]i16{{-10, 10, -20, 20}, {1, 2, 3, 4}, {-1, -2, -3, -4}, {10, -10, 20, -20}}

Format_One_Four :: enum {
	One,
	Four_Control_Points,
	Four_Anchor_Points,
	Four_Coords,
}

format_one_four_build_subtable :: proc(self: Format_One_Four) -> []u8 {
	flags_offset := EXTENDED_STATE_TABLE_HEADER_LEN + size_of(u32)
	// Low bits are offset. Set the action type for format 4.
	switch self {
	case .Four_Anchor_Points:
		flags_offset |= 1 << 30
	case .Four_Coords:
		flags_offset |= 2 << 30
	case .One, .Four_Control_Points:
	}
	buf: [dynamic]u8
	defer delete(buf)
	be_u32s(&buf, u32(flags_offset))
	// Now add some data depending on the format
	switch self {
	case .One:
		one_expected := ONE_EXPECTED
		be_i16s(&buf, ..one_expected[:])
	case .Four_Control_Points, .Four_Anchor_Points:
		for indices in FOUR_OUTLINE_ANKR_EXPECTED {
			be_u16s(&buf, indices.left, indices.right)
		}
	case .Four_Coords:
		for coords in FOUR_COORDS_EXPECTED {
			coords := coords
			be_i16s(&buf, ..coords[:])
		}
	}
	payload := buf[:]
	payload_len := u32(len(payload))
	header := [?]u32 {
		6, // number of classes
		payload_len + 16, // byte offset to class table
		payload_len + 52, // byte offset to state array
		payload_len + 88, // byte offset to entry array
	}
	class_table := [?]u16 {
		6, // format
		4, // unit size (4 bytes)
		5, // number of units
		16, // search range
		2, // entry selector
		0, // range shift
		50,
		4, // Input glyph 50 maps to class 4
		51,
		4, // Input glyph 51 maps to class 4
		80,
		5, // Input glyph 80 maps to class 5
		201,
		4, // Input glyph 201 maps to class 4
		202,
		4, // Input glyph 202 maps to class 4
		~u16(0),
		~u16(0),
	}
	state_array := [18]u16{0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 2, 1}
	entry_table := [9]u16{0, 0, 1, 2, 0, 2, 0, 0, 3}
	out: [dynamic]u8
	be_u32s(&out, ..header[:])
	append(&out, ..payload)
	be_u16s(&out, ..class_table[:])
	be_u16s(&out, ..state_array[:])
	be_u16s(&out, ..entry_table[:])
	return out[:]
}

TWO_SIX_EXPECTED :: [16]i32{0, 10, 20, 0, 8, 4, -2, 8, 30, -10, -20, 30, 8, 4, -2, 8}

Format_Two_Six :: enum {
	Two,
	Six_Short,
	Six_Long,
	Six_Long_Vector,
}

format_two_six_is_long :: proc(self: Format_Two_Six) -> bool {
	return self == .Six_Long || self == .Six_Long_Vector
}

format_two_six_is_six :: proc(self: Format_Two_Six) -> bool {
	return self != .Two
}

format_two_six_has_kerning_vector :: proc(self: Format_Two_Six) -> bool {
	return self == .Six_Long_Vector
}

// Common helper for building format 2/6 subtables
format_two_six_build_subtable :: proc(self: Format_Two_Six) -> []u8 {
	buf: [dynamic]u8
	row_count := u32(3)
	column_count := u32(3)
	is_long := format_two_six_is_long(self)
	has_kerning_vector := format_two_six_has_kerning_vector(self)
	if format_two_six_is_six(self) {
		// flags, rowCount, columnCount
		be_u32s(&buf, 1 if is_long else 0)
		be_u16s(&buf, u16(row_count))
		be_u16s(&buf, u16(column_count))
	} else {
		// rowWidth, in bytes
		be_u32s(&buf, column_count * 2)
	}
	// Map 4 glyphs
	// 0 => row 0, column 0
	// 1 => row 2, column 1
	// 2 => row 1, column 2
	// 3 => row 2, column 0
	// values in the row table are pre-multiplied by column count;
	// format 2 stores both tables as byte offsets, so its values are
	// also multiplied by the size of a kerning value
	value_size := u32(1) if format_two_six_is_six(self) else 2
	row_width := column_count * value_size
	row_table := build_lookup({0 * row_width, 2 * row_width, 1 * row_width, 2 * row_width}, is_long)
	defer delete(row_table, context.allocator)
	column_table := build_lookup({0, value_size, 2 * value_size, 0}, is_long)
	defer delete(column_table, context.allocator)
	// 3x3 kerning matrix
	kerning_array := [?]i32{0, 10, 20, 30, -10, -20, 8, 4, -2}
	offset := KERX_SUBTABLE_HEADER_LEN + size_of(u32) * (5 if format_two_six_is_six(self) else 4)
	if has_kerning_vector {
		// optional offset for kerning vector
		offset += 4
	}
	// row table offset
	be_u32s(&buf, u32(offset))
	offset += len(row_table)
	// column table offset
	be_u32s(&buf, u32(offset))
	offset += len(column_table)
	// kerning array offset
	be_u32s(&buf, u32(offset))
	if has_kerning_vector {
		// 9 32-bit offsets
		offset += 9 * 4
		// kerning vector offset
		be_u32s(&buf, u32(offset))
		append(&buf, ..row_table[:])
		append(&buf, ..column_table[:])
		// With a kerning vector, the kerning array becomes an offset array
		offsets: [9]u32
		for &o, idx in offsets {
			o = u32(idx) * 2
		}
		be_u32s(&buf, ..offsets[:])
		// And the value array is always 16-bit
		for value in kerning_array {
			be_i16s(&buf, i16(value))
		}
	} else {
		append(&buf, ..row_table[:])
		append(&buf, ..column_table[:])
		if is_long {
			be_i32s(&buf, ..kerning_array[:])
		} else {
			for value in kerning_array {
				be_i16s(&buf, i16(value))
			}
		}
	}
	return buf[:]
}

// Builds a simple lookup table mapping the specified slice from
// index -> value.
// If `is_long` is true, builds a 32-bit lookup table, otherwise
// builds a 16-bit table.
build_lookup :: proc(values: []u32, is_long: bool) -> []u8 {
	buf: [dynamic]u8
	// format
	be_u16s(&buf, 0)
	for value in values {
		if is_long {
			be_u32s(&buf, value)
		} else {
			be_u16s(&buf, u16(value))
		}
	}
	return buf[:]
}

// ---- golden tests ----

// The macOS fonts with `kern` or `kerx` tables, dumped after the shared corpus;
// used only when their SHA-256 matches.
@(rodata)
kern_fonts := [?]Golden_Entry {
	{
		name = "system-arial-narrow.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Arial Narrow.ttf",
		sha256 = "9e1d881c4e43b51868f5e235ea5a12c838e23cc8df6277df1a3c94e158999826",
	},
	{
		name = "system-geezapro.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/GeezaPro.ttc",
		sha256 = "42e4302bb33db1869a17f1af1e7e9bd6d1b594c0292c683b51d4db0ea5d1206a",
	},
	{
		name = "system-apple-chancery.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Apple Chancery.ttf",
		sha256 = "313160216cea40faec3c7c1cafff8c7585c038679a50d8a3d326d767e6732995",
	},
	{
		name = "system-skia.ttf",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Skia.ttf",
		sha256 = "2b7486d3a830ce4b1e352717074383c686a5fe42c8721207b68fb3fdfe92b0db",
	},
	{
		name = "system-hoefler-text.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Hoefler Text.ttc",
		sha256 = "5060530623e8d6e7fa4f163a37a36ab479871678a04b74941980737b0f12545a",
	},
	{
		name = "system-arialhb.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/ArialHB.ttc",
		sha256 = "c95d9875c025f2534ea0aeb443af1e1dbdb5a0edc4e6ce17882b5f12ced064e8",
	},
	{
		name = "system-malayalam-mn.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Malayalam MN.ttc",
		sha256 = "196b291da0bfd2b48604c8e4854d1574bdd52368f9dfa23b43da718cf3d2dd00",
	},
	{
		name = "system-kannada-mn.ttc",
		kind = .Font,
		source = .System,
		path = "/System/Library/Fonts/Supplemental/Kannada MN.ttc",
		sha256 = "fdc0e5cc98498bb91350a331ca5d44a7027c760f44477706cad47bcc433735b9",
	},
}

@(test)
port__tables__kern__corpus_matches_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in golden_corpus {
		golden_kern_check_entry(t, entry)
	}
}

@(test)
port__tables__kern__kern_fonts_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	for entry in kern_fonts {
		golden_kern_check_entry(t, entry)
	}
}

@(test)
port__tables__kern__synth_cases_match_read_fonts :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/kern-01/synth-cases.bin")
	bin, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %s", path, os.error_string(read_err)) {
		return
	}
	defer delete(bin)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	rest := bin
	for len(rest) > 0 {
		name_len := int(rest[0])
		name := string(rest[1:1 + name_len])
		rest = rest[1 + name_len:]
		kind_len := int(rest[0])
		kind := string(rest[1:1 + kind_len])
		rest = rest[1 + kind_len:]
		data_len, _ := endian.get_u32(rest[:4], .Big)
		data := rest[4:4 + int(data_len)]
		rest = rest[4 + int(data_len):]
		golden_line(&d, "case %s %s %d", name, kind, len(data))
		switch kind {
		case "kern":
			golden_kern_dump_kern(&d, data)
		case:
			golden_kern_dump_kerx(&d, data)
		}
	}
	golden_expect(t, "kern-01/synth-cases.kern.txt", strings.to_string(d.text))
}

golden_kern_check_entry :: proc(t: ^testing.T, entry: Golden_Entry) {
	data, ok := golden_read(t, entry)
	if !ok {
		return
	}
	defer delete(data)
	d := golden_dump_make()
	defer golden_dump_destroy(&d)
	golden_kern_dump_file(&d, data)
	golden_expect(t, fmt.tprintf("kern-01/%s.kern.txt", entry.name), strings.to_string(d.text))
}

// At most this many subtables of a table are dumped.
MAX_SUBTABLES :: 64
// At most this many classes of a state are dumped.
MAX_CLASSES :: 64
// The states dumped of each state table.
STATES :: 2
// At most this many values of an array are listed.
MAX_VALUES :: 16
// Glyphs probed for class lookups of extended state tables.
CLASS_PROBES :: [?]u32{0, 1, 2, 3, 50, 51, 80, 201, 202, 0xFFFF, 0x10000}

// The glyph ids whose pairs are kerned: 0..512 and ids past 16 bits.
golden_kern_probes :: proc() -> (probes: [515]u32) {
	for i in 0 ..< 512 {
		probes[i] = u32(i)
	}
	probes[512] = 0xFFFF
	probes[513] = 0x10000
	probes[514] = max(u32)
	return
}

// `error <Display>`, in temp memory.
golden_kern_err_text :: proc(e: Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "error ")
	read_error_format(&b, e)
	return strings.to_string(b)
}

golden_kern_hex :: proc(b: ^strings.Builder, bytes_: []u8) {
	if len(bytes_) == 0 {
		strings.write_string(b, "-")
		return
	}
	for x in bytes_ {
		fmt.sbprintf(b, "%02x", x)
	}
}

// ` v v v` for the first `MAX_VALUES` values, in temp memory.
golden_kern_first_values :: proc(values: []$E) -> string {
	b := strings.builder_make(context.temp_allocator)
	for v, i in values {
		if i >= MAX_VALUES {
			break
		}
		fmt.sbprintf(&b, " %d", font_types.big_endian_get(v))
	}
	return strings.to_string(b)
}

// Format 0 pairs, a line per run of equal left glyphs: `right=value`, and
// the `kerning` result after a `/` when it differs from the pair's value.
golden_kern_dump_pairs :: proc(
	d: ^Golden_Dump,
	pairs: []Subtable0_Pair,
	subtable: ^$S,
	kerning: proc(self: ^S, left, right: font_types.Glyph_Id) -> (i32, bool),
) {
	line := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(pairs) {
		left := u16(subtable0_pair_left(pairs[i]))
		strings.builder_reset(&line)
		for i < len(pairs) && u16(subtable0_pair_left(pairs[i])) == left {
			pair := pairs[i]
			right := u16(subtable0_pair_right(pair))
			value := i32(subtable0_pair_value(pair))
			fmt.sbprintf(&line, " %d=%d", right, value)
			k, ok := kerning(subtable, font_types.Glyph_Id(left), font_types.Glyph_Id(right))
			if !ok || k != value {
				if ok {
					fmt.sbprintf(&line, "/%d", k)
				} else {
					strings.write_string(&line, "/none")
				}
			}
			i += 1
		}
		golden_line(d, "    pairs %d:%s", left, strings.to_string(line))
	}
}

// The kerning of every pair of `golden_kern_probes()`: a line per left
// glyph listing its non-zero values, then the counts of non-zero, zero and
// missing values.
golden_kern_dump_grid :: proc(
	d: ^Golden_Dump,
	subtable: ^$S,
	kerning: proc(self: ^S, left, right: font_types.Glyph_Id) -> (i32, bool),
) {
	probes := golden_kern_probes()
	some, zero, none: u32
	line := strings.builder_make(context.temp_allocator)
	for left in probes {
		strings.builder_reset(&line)
		for right in probes {
			v, ok := kerning(subtable, font_types.Glyph_Id(left), font_types.Glyph_Id(right))
			if !ok {
				none += 1
			} else if v == 0 {
				zero += 1
			} else {
				some += 1
				fmt.sbprintf(&line, " %d=%d", right, v)
			}
		}
		if strings.builder_len(line) > 0 {
			golden_line(d, "    %d:%s", left, strings.to_string(line))
		}
	}
	golden_line(d, "  grid some=%d zero=%d none=%d", some, zero, none)
}

golden_kern_dump_legacy_state :: proc(d: ^Golden_Dump, table: ^State_Table(No_Payload)) {
	first, classes := table.class_first_glyph, table.class_array
	golden_line(d, "  format1 n_classes=%d class_first_glyph=%d class_array=%d", table.n_classes, first, len(classes))
	b := strings.builder_make(context.temp_allocator)
	golden_kern_hex(&b, classes)
	golden_line(d, "    classes %s", strings.to_string(b))
	n_classes := min(table.n_classes, MAX_CLASSES)
	for state in 0 ..< STATES {
		strings.builder_reset(&b)
		for class in 0 ..< n_classes {
			entry, err := state_table_entry(table, i32(state), u8(class))
			if err == nil {
				fmt.sbprintf(&b, " %d/%d", entry.new_state, entry.flags)
			} else {
				strings.write_string(&b, " !")
				read_error_format(&b, err)
			}
		}
		golden_line(d, "    state %d:%s", state, strings.to_string(b))
	}
}

golden_kern_dump_stx :: proc(d: ^Golden_Dump, table: ^Extended_State_Table(font_types.Big_Endian(u16))) {
	golden_line(
		d,
		"    stx n_classes=%d class_table format=%d",
		table.n_classes,
		aat_lookup_format(&table.class_table.lookup),
	)
	b := strings.builder_make(context.temp_allocator)
	for gid in CLASS_PROBES {
		class, err := extended_state_table_class(table, font_types.Glyph_Id(gid))
		if err == nil {
			fmt.sbprintf(&b, " %d:%d", gid, class)
		} else {
			fmt.sbprintf(&b, " %d:!", gid)
			read_error_format(&b, err)
		}
	}
	golden_line(d, "    classes%s", strings.to_string(b))
	n_classes := min(table.n_classes, MAX_CLASSES)
	for state in 0 ..< STATES {
		strings.builder_reset(&b)
		for class in 0 ..< n_classes {
			entry, err := extended_state_table_entry(table, i32(state), u16(class))
			if err == nil {
				fmt.sbprintf(&b, " %d/%d/%d", entry.new_state, entry.flags, font_types.big_endian_get(entry.payload))
			} else {
				strings.write_string(&b, " !")
				read_error_format(&b, err)
			}
		}
		golden_line(d, "    state %d:%s", state, strings.to_string(b))
	}
}

// ---- kern ----

golden_kern_dump_kern :: proc(d: ^Golden_Dump, bytes_: []u8) {
	kern, err := font_read_read(Kern, Font_Data{bytes_})
	if err != nil {
		golden_line(d, "kern %s", golden_kern_err_text(err))
		return
	}
	switch &table in kern {
	case Ot_Kern:
		golden_line(
			d,
			"kern ot version=%d n_tables=%d subtable_data=%d",
			ot_kern_version(&table),
			ot_kern_n_tables(&table),
			len(ot_kern_subtable_data(&table)),
		)
	case Aat_Kern:
		version := aat_kern_version(&table)
		golden_line(
			d,
			"kern aat version=%d.%d n_tables=%d subtable_data=%d",
			version.major,
			version.minor,
			aat_kern_n_tables(&table),
			len(aat_kern_subtable_data(&table)),
		)
	}
	it := kern_subtables(&kern)
	for i in 0 ..< MAX_SUBTABLES {
		subtable, subtable_err := kern_subtables_next(&it) or_break
		if subtable_err != nil {
			golden_line(d, "subtable %d %s", i, golden_kern_err_text(subtable_err))
			continue
		}
		switch &s in subtable {
		case Ot_Subtable:
			golden_line(
				d,
				"subtable %d ot version=%d length=%d coverage=0x%04x data=%d",
				i,
				ot_subtable_version(&s),
				ot_subtable_length(&s),
				ot_subtable_coverage(&s),
				len(ot_subtable_data(&s)),
			)
		case Aat_Subtable:
			golden_line(
				d,
				"subtable %d aat length=%d coverage=0x%04x tuple_index=%d data=%d",
				i,
				aat_subtable_length(&s),
				aat_subtable_coverage(&s),
				aat_subtable_tuple_index(&s),
				len(aat_subtable_data(&s)),
			)
		}
		golden_line(
			d,
			"  vertical=%v horizontal=%v cross_stream=%v variable=%v state_machine=%v",
			kern_subtable_is_vertical(&subtable),
			kern_subtable_is_horizontal(&subtable),
			kern_subtable_is_cross_stream(&subtable),
			kern_subtable_is_variable(&subtable),
			kern_subtable_is_state_machine(&subtable),
		)
		kind, kind_err := kern_subtable_kind(&subtable)
		if kind_err != nil {
			golden_line(d, "  kind %s", golden_kern_err_text(kind_err))
			continue
		}
		switch &f in kind {
		case Kern_Subtable0:
			golden_line(
				d,
				"  format0 n_pairs=%d search_range=%d entry_selector=%d range_shift=%d pairs=%d",
				kern_subtable0_n_pairs(&f),
				kern_subtable0_search_range(&f),
				kern_subtable0_entry_selector(&f),
				kern_subtable0_range_shift(&f),
				len(kern_subtable0_pairs(&f)),
			)
			golden_kern_dump_pairs(d, kern_subtable0_pairs(&f), &f, kern_subtable0_kerning)
			golden_kern_dump_grid(d, &f, kern_subtable0_kerning)
		case State_Table(No_Payload):
			golden_kern_dump_legacy_state(d, &f)
		case Kern_Subtable2:
			golden_line(
				d,
				"  format2 header_len=%d array_offset=%d data=%d",
				f.header_len,
				f.array_offset,
				len(f.data.bytes),
			)
			golden_kern_dump_class_table(d, "left", &f.left_offset_table)
			golden_kern_dump_class_table(d, "right", &f.right_offset_table)
			golden_kern_dump_grid(d, &f, kern_subtable2_kerning)
		case Subtable3:
			golden_line(
				d,
				"  format3 glyph_count=%d kern_value_count=%d left_class_count=%d right_class_count=%d flags=%d kern_value=%d left_class=%d right_class=%d kern_index=%d",
				subtable3_glyph_count(&f),
				subtable3_kern_value_count(&f),
				subtable3_left_class_count(&f),
				subtable3_right_class_count(&f),
				subtable3_flags(&f),
				len(subtable3_kern_value(&f)),
				len(subtable3_left_class(&f)),
				len(subtable3_right_class(&f)),
				len(subtable3_kern_index(&f)),
			)
			golden_kern_dump_grid(d, &f, subtable3_kerning)
		}
	}
}

golden_kern_dump_class_table :: proc(d: ^Golden_Dump, side: string, table: ^Subtable2_Class_Table) {
	golden_line(
		d,
		"    %s first_glyph=%d n_glyphs=%d offsets=%d",
		side,
		u16(subtable2_class_table_first_glyph(table)),
		subtable2_class_table_n_glyphs(table),
		len(subtable2_class_table_offsets(table)),
	)
}

// ---- kerx ----

golden_kern_dump_kerx :: proc(d: ^Golden_Dump, bytes_: []u8) {
	kerx, err := font_read_read(Kerx, Font_Data{bytes_})
	if err != nil {
		golden_line(d, "kerx %s", golden_kern_err_text(err))
		return
	}
	range := kerx_subtables_byte_range(&kerx)
	golden_line(
		d,
		"kerx version=%d n_tables=%d subtables=%d..%d",
		kerx_version(&kerx),
		kerx_n_tables(&kerx),
		range.start,
		range.end,
	)
	subtables := kerx_subtables(&kerx)
	it := var_len_array_iter(&subtables)
	for i in 0 ..< MAX_SUBTABLES {
		subtable, subtable_err := var_len_array_iter_next(&it) or_break
		if subtable_err != nil {
			golden_line(d, "subtable %d %s", i, golden_kern_err_text(subtable_err))
			continue
		}
		golden_line(
			d,
			"subtable %d length=%d coverage=0x%08x tuple_count=%d data=%d",
			i,
			kerx_subtable_length(&subtable),
			kerx_subtable_coverage(&subtable),
			kerx_subtable_tuple_count(&subtable),
			len(kerx_subtable_data(&subtable)),
		)
		golden_line(
			d,
			"  vertical=%v horizontal=%v cross_stream=%v variable=%v process_direction=%v",
			kerx_subtable_is_vertical(&subtable),
			kerx_subtable_is_horizontal(&subtable),
			kerx_subtable_is_cross_stream(&subtable),
			kerx_subtable_is_variable(&subtable),
			kerx_subtable_process_direction(&subtable),
		)
		kind, kind_err := kerx_subtable_kind(&subtable)
		if kind_err != nil {
			golden_line(d, "  kind %s", golden_kern_err_text(kind_err))
			continue
		}
		switch &f in kind {
		case Kerx_Subtable0:
			golden_line(
				d,
				"  format0 n_pairs=%d search_range=%d entry_selector=%d range_shift=%d pairs=%d",
				kerx_subtable0_n_pairs(&f),
				kerx_subtable0_search_range(&f),
				kerx_subtable0_entry_selector(&f),
				kerx_subtable0_range_shift(&f),
				len(kerx_subtable0_pairs(&f)),
			)
			golden_kern_dump_pairs(d, kerx_subtable0_pairs(&f), &f, kerx_subtable0_kerning)
			golden_kern_dump_grid(d, &f, kerx_subtable0_kerning)
		case Subtable1:
			golden_line(d, "  format1 values=%d%s", len(f.values), golden_kern_first_values(f.values))
			golden_kern_dump_stx(d, &f.state_table)
		case Kerx_Subtable2:
			golden_line(
				d,
				"  format2 left format=%d right format=%d array=%d%s data=%d",
				aat_lookup_format(&f.left_offset_table.lookup),
				aat_lookup_format(&f.right_offset_table.lookup),
				len(f.array),
				golden_kern_first_values(f.array),
				len(f.data.bytes),
			)
			golden_kern_dump_grid(d, &f, kerx_subtable2_kerning)
		case Subtable4:
			kind_name: string
			len_: int
			values: string
			switch a in f.actions {
			case Subtable4_Actions_Control_Points:
				kind_name, len_, values =
					"control_points", len(a), golden_kern_first_values(([]font_types.Big_Endian(u16))(a))
			case Subtable4_Actions_Anchor_Points:
				kind_name, len_, values =
					"anchor_points", len(a), golden_kern_first_values(([]font_types.Big_Endian(u16))(a))
			case []font_types.Big_Endian(i16):
				kind_name, len_, values = "control_point_coords", len(a), golden_kern_first_values(a)
			}
			golden_line(d, "  format4 flags=0x%08x %s len=%d%s", f.flags, kind_name, len_, values)
			golden_kern_dump_stx(d, &f.state_table)
		case Subtable6:
			switch v in f {
			case Subtable6_Short_Values:
				rows, columns := v.rows, v.columns
				golden_line(
					d,
					"  format6 short rows format=%d columns format=%d array=%d%s vector=%s",
					aat_lookup_format(&rows.lookup),
					aat_lookup_format(&columns.lookup),
					len(v.kerning_array),
					golden_kern_first_values(v.kerning_array),
					golden_kern_vector_text(v.kerning_vector),
				)
			case Subtable6_Long_Values:
				rows, columns := v.rows, v.columns
				golden_line(
					d,
					"  format6 long rows format=%d columns format=%d array=%d%s vector=%s",
					aat_lookup_format(&rows.lookup),
					aat_lookup_format(&columns.lookup),
					len(v.kerning_array),
					golden_kern_first_values(v.kerning_array),
					golden_kern_vector_text(v.kerning_vector),
				)
			}
			golden_kern_dump_grid(d, &f, subtable6_kerning)
		}
	}
}

// `none`, or the vector's length and first values, in temp memory.
golden_kern_vector_text :: proc(vector: Maybe([]font_types.Big_Endian(i16))) -> string {
	v, ok := vector.?
	if !ok {
		return "none"
	}
	return fmt.tprintf("%d%s", len(v), golden_kern_first_values(v))
}

// ---- files ----

KERN_TAGS :: [2]string{"kern", "kerx"}

golden_kern_dump_file :: proc(d: ^Golden_Dump, data: []u8) {
	Seen :: struct {
		font:   int,
		start:  int,
		length: int,
	}
	seen: [dynamic]Seen
	defer delete(seen)
	it := font_ref_fonts(data)
	i := -1
	for {
		font, font_err := font_ref_fonts_next(&it) or_break
		i += 1
		if font_err != nil {
			golden_line(d, "font %d %s", i, golden_kern_err_text(font_err))
			continue
		}
		golden_line(d, "font %d", i)
		for tag_text in KERN_TAGS {
			tag := font_types.Tag{tag_text[0], tag_text[1], tag_text[2], tag_text[3]}
			table, table_ok := font_ref_table_data(&font, tag)
			if !table_ok {
				golden_line(d, "%s missing", tag_text)
				continue
			}
			bytes := table.bytes
			start := int(uintptr(raw_data(bytes)) - uintptr(raw_data(data)))
			found := -1
			for s in seen {
				if s.start == start && s.length == len(bytes) {
					found = s.font
					break
				}
			}
			if found >= 0 {
				golden_line(d, "%s same as font %d", tag_text, found)
				continue
			}
			append(&seen, Seen{i, start, len(bytes)})
			golden_line(d, "%s length=%d", tag_text, len(bytes))
			switch tag_text {
			case "kern":
				golden_kern_dump_kern(d, bytes)
			case:
				golden_kern_dump_kerx(d, bytes)
			}
		}
	}
}
