#+test
#+private file
package mln_tools_unicode_tables

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// The tables from the pinned UCD files hold what unicode-segmentation 1.14.0's
// tables.rs holds (testdata/unicode_segmentation.txt).
@(test)
port__unicode_segmentation__tables_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	VERSION :: UNICODE_SEGMENTATION_VERSION
	grapheme_break, ok_break := read_ucd(t, VERSION, "auxiliary/GraphemeBreakProperty.txt")
	emoji_data, ok_emoji := read_ucd(t, VERSION, "emoji/emoji-data.txt")
	derived, ok_derived := read_ucd(t, VERSION, "DerivedCoreProperties.txt")
	golden, ok_golden := read_golden(t, "unicode_segmentation.txt")
	if !ok_break || !ok_emoji || !ok_derived || !ok_golden {
		return
	}

	tables, err := segmentation_tables_build(grapheme_break, emoji_data, derived)
	testing.expect_value(t, err, nil)
	expect_golden(t, golden, "version", {tables.version})
	rows := make([dynamic]string)
	digest: u64 = 0xcbf29ce484222325
	for r in tables.categories {
		row := fmt.aprintf("%x %x %s", r.first, r.last, r.category)
		append(&rows, row)
		for b in transmute([]u8)row {
			digest = (digest ~ u64(b)) * 0x100000001b3
		}
		digest = (digest ~ '\n') * 0x100000001b3
	}
	expect_golden(t, golden, "grapheme_cat_table", rows[:])
	expect_golden(t, golden, "grapheme_cat_table_fnv1a", {fmt.aprintf("%016x", digest)})
	clear(&rows)
	for index in tables.lookup {
		append(&rows, fmt.aprintf("%d", index))
	}
	expect_golden(t, golden, "grapheme_cat_lookup", rows[:])
	clear(&rows)
	for r in tables.incb_linker {
		append(&rows, fmt.aprintf("%x %x", r[0], r[1]))
	}
	expect_golden(t, golden, "is_incb_linker", rows[:])

	out := segmentation_tables_write(&tables)
	testing.expect(t, strings.contains(out, "\n\tAny,\n\tCR,\n\tControl,\n"))
	testing.expect(t, strings.contains(out, "\tcase 0x94d, 0x9cd, "))
	testing.expect(t, strings.contains(out, ", 0x1cf5 ..= 0x1cf6, "))
	testing.expect(t, strings.contains(out, "grapheme_category_lookup := [1025]u16{\n\t0, 5, "))
	testing.expect(t, strings.contains(out, " 1620, 1625,\n}\n"))
	testing.expect(
		t,
		strings.contains(out, "[1626]Grapheme_Category_Range{\n\t{0x0, 0x9, .Control}, {0xa, 0xa, .LF}, "),
	)
}

GRAPHEME_BREAK :: "# GraphemeBreakProperty-18.0.0.txt\n"
DERIVED :: "# DerivedCoreProperties-18.0.0.txt\n"

@(test)
port__unicode_segmentation__merges_the_files_and_skips_surrogates :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	tables, err := segmentation_tables_build(
		GRAPHEME_BREAK + "0300..0302 ; Extend # Mn\n0303 ; Extend\n0090 ; Control\nD800..DFFF ; Control\n",
		"00A9 ; Emoji\n00A9 ; Extended_Pictographic\n",
		DERIVED + "0915..0916 ; InCB; Consonant\n094D ; InCB; Linker\n0300 ; InCB; Extend\n0041 ; Alphabetic\n",
	)
	testing.expect_value(t, err, nil)
	want := []Grapheme_Range {
		{0x90, 0x90, "Control"},
		{0xA9, 0xA9, "Extended_Pictographic"},
		{0x300, 0x303, "Extend"},
		{0x915, 0x916, "InCB_Consonant"},
	}
	testing.expect_value(t, len(tables.categories), len(want))
	for w, i in want[:min(len(want), len(tables.categories))] {
		testing.expect_value(t, tables.categories[i], w)
	}
	testing.expect_value(t, len(tables.incb_linker), 1)
	testing.expect_value(t, tables.incb_linker[0], [2]u32{0x94D, 0x94D})
	// The first range that ends in each block or after it.
	testing.expect_value(t, len(tables.lookup), 0x400)
	for want_index, block in ([]int{0, 0, 2, 2, 2, 2, 2, 3}) {
		testing.expect_value(t, tables.lookup[block], want_index)
	}
	testing.expect_value(t, tables.lookup[0x3FF], 4)
}

@(test)
port__unicode_segmentation__rejects_malformed_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	_, err := segmentation_tables_build(GRAPHEME_BREAK + "0300 ; Extends\n", "", DERIVED)
	testing.expect_value(t, err, `["0300", "Extends"] isn't a GraphemeBreakProperty.txt row`)
	_, err = segmentation_tables_build(
		GRAPHEME_BREAK + "0300..0310 ; Extend\n",
		"0305 ; Extended_Pictographic\n",
		DERIVED,
	)
	testing.expect_value(t, err, "U+0305 is both Extend and Extended_Pictographic")
	_, err = segmentation_tables_build("# GraphemeBreakProperty-17.0.0.txt\n", "", DERIVED)
	testing.expect(t, err != nil)
	_, err = segmentation_tables_build(GRAPHEME_BREAK, "", "# DerivedCoreProperties-17.0.0.txt\n")
	testing.expect(t, err != nil)
}
