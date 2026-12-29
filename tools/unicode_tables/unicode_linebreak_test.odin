#+test
#+private file
package mln_tools_unicode_tables

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// A class's index in break_classes, by its LineBreak.txt abbreviation.
class :: proc(abbreviation: string) -> u8 {
	for c, i in break_classes {
		if c[0] == abbreviation {
			return u8(i)
		}
	}
	return 255
}

// The FNV-1a 64 hash of every code point's class, as the oracle hashes
// unicode-linebreak's `break_property`.
classes_hash :: proc(trie: ^Cp_Trie) -> string {
	digest: u64 = 0xcbf2_9ce4_8422_2325
	for c in u32(0) ..= 0x10FFFF {
		digest = (digest ~ u64(cp_trie_get(trie, c))) * 0x100_0000_01b3
	}
	return fmt.aprintf("%016x", digest)
}

// The tables from the pinned UCD file hold what unicode-linebreak 0.1.5's
// tables.rs holds (testdata/unicode_linebreak.txt), and the trie gives every
// code point the class the crate's `break_property` gives it.
@(test)
port__unicode_linebreak__tables_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	line_break, ok_ucd := read_ucd(t, UNICODE_LINEBREAK_VERSION, "LineBreak.txt")
	golden, ok_golden := read_golden(t, "unicode_linebreak.txt")
	if !ok_ucd || !ok_golden {
		return
	}

	version, version_err := ucd_version(line_break, "LineBreak", UNICODE_LINEBREAK_VERSION, "")
	testing.expect_value(t, version_err, nil)
	tables, err := linebreak_tables_build(line_break)
	testing.expect_value(t, err, nil)
	expect_golden(t, golden, "version", {version})
	expect_golden(t, golden, "break_prop_trie_high_start", {fmt.aprintf("%d", tables.trie.high_start)})
	rows := make([dynamic]string)
	for v in tables.trie.index {
		append(&rows, fmt.aprintf("%d", v))
	}
	expect_golden(t, golden, "break_prop_trie_index", rows[:])
	clear(&rows)
	for v in tables.trie.data {
		append(&rows, break_classes[v][1])
	}
	expect_golden(t, golden, "break_prop_trie_data", rows[:])
	clear(&rows)
	for row in tables.pair_table {
		for v in row {
			append(&rows, fmt.aprintf("%d", v))
		}
	}
	expect_golden(t, golden, "pair_table", rows[:])
	expect_golden(t, golden, "break_property_fnv1a", {classes_hash(&tables.trie)})

	out := linebreak_tables_write(&tables, version)
	testing.expect(t, strings.contains(out, "\nBREAK_PROP_TRIE_HIGH_START: u32 : 918016\n"))
	testing.expect(t, strings.contains(out, "\nbreak_prop_trie_index := [2844]u16{\n\t0, 64, 127, 191, "))
	testing.expect(
		t,
		strings.contains(out, "\nbreak_prop_trie_data := [12996]Break_Class{\n\t.Combining_Mark, .Combining_Mark, "),
	)
	testing.expect(t, strings.contains(out, "\npair_table := [53][44]u8{\n\t{192, 193, 194, 221, "))
}

// Compaction keeps every code point's class: the built trie reads back what
// the builder held.
@(test)
port__unicode_linebreak__trie_reads_back_the_builders_classes :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	line_break, ok := read_ucd(t, UNICODE_LINEBREAK_VERSION, "LineBreak.txt")
	if !ok {
		return
	}

	builder, err := linebreak_trie_builder(line_break)
	testing.expect_value(t, err, nil)
	want := make([]u8, 0x110000)
	for c in u32(0) ..< 0x110000 {
		want[c] = cp_trie_builder_get(&builder, c) if int(c >> SHIFT_3) < len(builder.index) else XX_CLASS
	}
	trie, build_err := cp_trie_builder_build(&builder)
	testing.expect_value(t, build_err, nil)
	mismatches := 0
	for c in u32(0) ..< 0x110000 {
		if got := cp_trie_get(&trie, c); got != want[c] {
			if mismatches < 5 {
				testing.expectf(
					t,
					false,
					"U+%04X: %s, the builder held %s",
					c,
					break_classes[got][0],
					break_classes[want[c]][0],
				)
			}
			mismatches += 1
		}
	}
	testing.expect_value(t, mismatches, 0)
	testing.expect_value(t, want[0xA], class("LF"))
	testing.expect_value(t, want[0x41], class("AL"))
	testing.expect_value(t, want[0xE01EF], class("CM"))
	testing.expect_value(t, want[0x10FFFF], class("XX"))
}

XX_CLASS :: 42

// A trie of a few ranges, built from scratch, reads back each one.
@(test)
port__unicode_linebreak__small_trie_reads_back_its_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	builder := cp_trie_builder_make(XX_CLASS)
	testing.expect_value(t, cp_trie_builder_set_range(&builder, 0x41, 0x5B, 1), nil)
	testing.expect_value(t, cp_trie_builder_set_range(&builder, 0x5B, 0x5B, 2), nil) // empty
	testing.expect_value(t, cp_trie_builder_set_range(&builder, 0x3003, 0x3005, 3), nil) // in one small block
	testing.expect_value(t, cp_trie_builder_set_range(&builder, 0x10000, 0x10001, 5), nil)
	testing.expect_value(t, cp_trie_builder_set_range(&builder, 0x1F000, 0x1F100, 4), nil)
	trie, err := cp_trie_builder_build(&builder)
	testing.expect_value(t, err, nil)
	expect_class :: proc(t: ^testing.T, trie: ^Cp_Trie, c_: u32, want: u8, loc := #caller_location) {
		testing.expectf(
			t,
			cp_trie_get(trie, c_) == want,
			"U+%04X: %d, want %d",
			c_,
			cp_trie_get(trie, c_),
			want,
			loc = loc,
		)
	}
	expect_class(t, &trie, 0x40, XX_CLASS)
	expect_class(t, &trie, 0x41, 1)
	expect_class(t, &trie, 0x5A, 1)
	expect_class(t, &trie, 0x5B, XX_CLASS)
	expect_class(t, &trie, 0x3002, XX_CLASS)
	expect_class(t, &trie, 0x3003, 3)
	expect_class(t, &trie, 0x3004, 3)
	expect_class(t, &trie, 0x3005, XX_CLASS)
	expect_class(t, &trie, 0x10000, 5)
	expect_class(t, &trie, 0x10001, XX_CLASS)
	expect_class(t, &trie, 0x1F000, 4)
	expect_class(t, &trie, 0x1F0FF, 4)
	expect_class(t, &trie, 0x1F100, XX_CLASS)
	expect_class(t, &trie, 0x10FFFF, XX_CLASS)
	// The trie ends at the 512-code-point boundary past the last mixed data.
	testing.expect_value(t, trie.high_start, 0x1F200)
}

// gen-tables resizes the index to a range's end whenever the end, a code
// point, exceeds the number of index entries, so a range below the highest
// one set drops the blocks above it. The tables depend on this.
@(test)
port__unicode_linebreak__a_lower_range_can_shrink_the_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	builder := cp_trie_builder_make(XX_CLASS)
	testing.expect_value(t, cp_trie_builder_set_range(&builder, 0x1F000, 0x1F100, 4), nil)
	testing.expect_value(t, len(builder.index), 0x1F200 >> SHIFT_3)
	testing.expect_value(t, cp_trie_builder_set_range(&builder, 0x41, 0x42, 1), nil)
	testing.expect_value(t, len(builder.index), 0x1F200 >> SHIFT_3)
	testing.expect_value(t, cp_trie_builder_set_range(&builder, 0x10000, 0x10001, 5), nil)
	testing.expect_value(t, len(builder.index), 0x10200 >> SHIFT_3)
	trie, err := cp_trie_builder_build(&builder)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, cp_trie_get(&trie, 0x41), 1)
	testing.expect_value(t, cp_trie_get(&trie, 0x10000), 5)
	testing.expect_value(t, cp_trie_get(&trie, 0x1F000), XX_CLASS)
}

// The rules apply from the last to the first, so an earlier rule wins.
@(test)
port__unicode_linebreak__earlier_rules_override_later_ones :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	table := pair_table_make()
	BREAKS :: u8(ALLOWED_BREAK_BIT | MANDATORY_BREAK_BIT)
	// LB2 (sot ×) over LB31 (÷ ALL).
	testing.expect_value(t, table[44][class("AL")] & BREAKS, 0)
	// LB4 (BK !) over LB6 (× BK).
	testing.expect_value(t, table[class("BK")][class("AL")] & BREAKS, BREAKS)
	// LB5: CR × LF, then CR !.
	testing.expect_value(t, table[class("CR")][class("LF")] & BREAKS, 0)
	testing.expect_value(t, table[class("CR")][class("AL")] & BREAKS, BREAKS)
	// LB28: AL × AL; LB31 breaks between ideographs.
	testing.expect_value(t, table[class("AL")][class("AL")] & BREAKS, 0)
	testing.expect_value(t, table[class("ID")][class("ID")] & BREAKS, ALLOWED_BREAK_BIT)
	// LB1: SA is treated as AL.
	testing.expect_value(t, table[class("SA")], table[class("AL")])
	// LB30a: RI RI goes to the RIRI state, which breaks before another RI.
	riri := table[class("RI")][class("RI")] & ~BREAKS
	testing.expect_value(t, riri, 52)
	testing.expect_value(t, table[riri][class("RI")] & BREAKS, ALLOWED_BREAK_BIT)
}

@(test)
port__unicode_linebreak__reads_line_break_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	start, end, c, err := line_break_row("0000..0008;CM     # Cc     [9] <control-0000>..<control-0008>")
	testing.expect_value(t, err, nil)
	testing.expect_value(t, start, 0)
	testing.expect_value(t, end, 8)
	testing.expect_value(t, c, class("CM"))
	start, end, c, err = line_break_row("200D;ZWJ    # Cf         ZERO WIDTH JOINER")
	testing.expect_value(t, err, nil)
	testing.expect_value(t, start, 0x200D)
	testing.expect_value(t, end, 0x200D)
	testing.expect_value(t, c, class("ZWJ"))
	_, _, _, err = line_break_row("000;CM")
	testing.expect_value(t, err, `"000;CM" isn't a LineBreak.txt row`)
	_, _, _, err = line_break_row("0000 ; CM")
	testing.expect_value(t, err, `"0000 ; CM" isn't a LineBreak.txt row`)
	_, _, _, err = line_break_row("0000;QQ")
	testing.expect_value(t, err, `"QQ" isn't a line break class`)
	_, _, _, err = line_break_row("0000;CMX")
	testing.expect_value(t, err, `"CMX" isn't a line break class`)
}

@(test)
port__unicode_linebreak__overlap_and_block_index :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	testing.expect_value(t, overlap([]u8{1, 2, 3}, []u8{2, 3, 4}), 2)
	testing.expect_value(t, overlap([]u8{1, 2, 3}, []u8{3}), 0) // shorter than both
	testing.expect_value(t, overlap([]u8{}, []u8{1}), 0)
	testing.expect_value(t, overlap([]u16{7, 7, 7}, []u16{7, 7, 7, 7}), 2)

	bi := block_index_make(u16, 2)
	data := []u16{5, 6, 5, 6, 7}
	block_index_extend(&bi, data[:3])
	start, found := block_index_find_block(&bi, data, {5, 6})
	testing.expect(t, found)
	testing.expect_value(t, start, 0) // the first window that matches
	_, found = block_index_find_block(&bi, data, {6, 7})
	testing.expect(t, !found)
	block_index_extend(&bi, data)
	start, found = block_index_find_block(&bi, data, {6, 7})
	testing.expect(t, found)
	testing.expect_value(t, start, 3)
	_, found = block_index_find_block(&bi, data, {6})
	testing.expect(t, !found) // a shorter block matches no window
	block_index_clear(&bi, 3)
	block_index_skip(&bi, 1)
	block_index_extend(&bi, data)
	_, found = block_index_find_block(&bi, data, {5, 6, 5})
	testing.expect(t, !found) // skipped: windows start at 1
	start, found = block_index_find_block(&bi, data, {6, 5, 6})
	testing.expect(t, found)
	testing.expect_value(t, start, 1)
}
