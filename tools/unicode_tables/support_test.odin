#+test
#+private file
package mln_tools_unicode_tables

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// The tables from the pinned UCD files hold what the oracle's do
// (testdata/support.txt).
@(test)
port__support__tables_equal_the_standard_librarys :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	read_all :: proc(t: ^testing.T) -> (ucd: Support_Ucd, ok: bool) {
		version :: SUPPORT_UNICODE_VERSION
		ucd.readme = read_ucd(t, version, "ReadMe.txt") or_return
		ucd.unicode_data = read_ucd(t, version, "UnicodeData.txt") or_return
		ucd.derived_core_properties = read_ucd(t, version, "DerivedCoreProperties.txt") or_return
		ucd.prop_list = read_ucd(t, version, "PropList.txt") or_return
		ucd.special_casing = read_ucd(t, version, "SpecialCasing.txt") or_return
		return ucd, true
	}
	ucd, ok_ucd := read_all(t)
	golden, ok_golden := read_golden(t, "support.txt")
	if !ok_ucd || !ok_golden {
		return
	}
	tables, err := support_tables_build(ucd)
	testing.expect_value(t, err, nil)

	expect_golden(t, golden, "version", {SUPPORT_UNICODE_VERSION})
	for &set, name in tables.sets {
		runs := make([dynamic]string)
		for run in set.runs {
			append(&runs, fmt.aprintf("%d %d", run.first, run.bound))
		}
		expect_golden(t, golden, fmt.tprintf("%v.runs", name), runs[:])
		expect_golden(t, golden, fmt.tprintf("%v.offsets", name), byte_rows(set.offsets[:]))
	}
	expect_bitset(t, golden, "Lowercase", &tables.lowercase)
	expect_bitset(t, golden, "Uppercase", &tables.uppercase)
	expect_golden(t, golden, "white_space_map", byte_rows(tables.white_space[:]))
	for planes, i in ([2]^[2]Case_Table{&tables.to_lower, &tables.to_upper}) {
		for &table, plane in planes {
			name := fmt.tprintf("%s[%d]", "to_lower" if i == 0 else "to_upper", plane)
			ranges, expansions := make([dynamic]string), make([dynamic]string)
			for r in table.ranges {
				last := r.first + u16(r.length)
				append(&ranges, fmt.aprintf("%x %x %d %d", r.first, last, 2 if r.alternate else 1, r.delta))
			}
			for e in table.expansions {
				append(&expansions, fmt.aprintf("%x %x %x %x", e.from, e.to[0], e.to[1], e.to[2]))
			}
			expect_golden(t, golden, fmt.tprintf("%s.ranges", name), ranges[:])
			if plane == 0 {
				expect_golden(t, golden, fmt.tprintf("%s.expansions", name), expansions[:])
			} else {
				testing.expect_value(t, len(expansions), 0)
			}
		}
	}
}

byte_rows :: proc(items: []u8) -> []string {
	rows := make([]string, len(items))
	for b, i in items {
		rows[i] = fmt.aprintf("%d", b)
	}
	return rows
}

expect_bitset :: proc(t: ^testing.T, golden: map[string]Golden_Table, name: string, set: ^Bitset) {
	chunks, words, derived := make([dynamic]string), make([dynamic]string), make([dynamic]string)
	for chunk in set.chunks {
		chunk := chunk
		append(&chunks, strings.join(byte_rows(chunk[:]), " "))
	}
	for word in set.words {
		append(&words, fmt.aprintf("%016x", word))
	}
	for d in set.derived {
		// The golden packs a transform into a byte: bit 7 shifts, bit 6
		// inverts, and the others count.
		packed := d.count
		switch d.transform {
		case .Rotate:
		case .Invert_And_Rotate:
			packed |= 1 << 6
		case .Shift:
			packed |= 1 << 7
		}
		append(&derived, fmt.aprintf("%d %d", d.word, packed))
	}
	expect_golden(t, golden, fmt.tprintf("%s.chunk_map", name), byte_rows(set.chunk_map[:]))
	expect_golden(t, golden, fmt.tprintf("%s.chunks", name), chunks[:])
	expect_golden(t, golden, fmt.tprintf("%s.words", name), words[:])
	expect_golden(t, golden, fmt.tprintf("%s.derived", name), derived[:])
}

// UCD texts of version 17.0.0 with just enough rows for every table; each
// parameter adds rows.
small_ucd :: proc(unicode_data: string, prop_list := "", special_casing := "") -> Support_Ucd {
	properties := strings.builder_make()
	strings.write_string(&properties, "# DerivedCoreProperties-17.0.0.txt\n")
	for name in ([]string{"Alphabetic", "Case_Ignorable", "Default_Ignorable_Code_Point", "Grapheme_Extend", "Lowercase", "Uppercase"}) {
		fmt.sbprintf(&properties, "0061..007A ; %s # Ll\n00AA ; %s\n00AB ; InCB; Extend\n", name, name)
	}
	return {
		readme = "for Version 17.0.0 of the Unicode Standard.\n",
		unicode_data = unicode_data,
		derived_core_properties = strings.to_string(properties),
		prop_list = strings.concatenate({"# PropList-17.0.0.txt\n0009..000D ; White_Space\n", prop_list}),
		special_casing = strings.concatenate({"# SpecialCasing-17.0.0.txt\n", special_casing}),
	}
}

@(test)
port__support__reads_ranges_and_mappings_and_leaves_out_ascii :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	tables, err := support_tables_build(
		small_ucd(
			unicode_data = "0061;LATIN SMALL LETTER A;Ll;0;L;;;;;N;;;0041;;0041\n" +
			"00AD;SOFT HYPHEN;Cf;0;BN;;;;;N;;;;;\n" +
			"00B5;MICRO SIGN;Ll;0;L;;;;;N;;;039C;;039C\n" +
			"00DF;LATIN SMALL LETTER SHARP S;Ll;0;L;;;;;N;;;;;\n" +
			"0101;A;Ll;0;L;;;;;N;;;0100;;0100\n" +
			"0103;B;Ll;0;L;;;;;N;;;0102;;0102\n" +
			"0104;C;Ll;0;L;;;;;N;;;0103;;0103\n" +
			"3400;<Range, First>;Nd;0;L;;;;;N;;;;;\n" +
			"3500;<Range, Last>;Nd;0;L;;;;;N;;;;;\n",
			prop_list = "0085 ; White_Space\n2000..2001 ; White_Space\n3000 ; White_Space\n",
			special_casing = "00DF; 00DF; 0053 0073; 0053 0053; # SHARP S\n0101; 0101; 0101; 0101; tr; # not everywhere\n",
		),
	)
	testing.expect_value(t, err, nil)
	expect_items(t, tables.sets[.Alphabetic].offsets[:], {0xaa, 1, 0})
	expect_items(t, tables.sets[.Format].runs[:], {{0, 0xae + CODE_POINTS}})
	// A distance over 255 ends a run and leaves a 0.
	expect_items(t, tables.sets[.Number].offsets[:], {0, 0, 0})
	expect_items(t, tables.sets[.Number].runs[:], {{0, 0x3400}, {1, 0x3501}, {2, 0x3501 + CODE_POINTS}})
	expect_items(t, tables.sets[.Unassigned].offsets[:4], {0x80, 0xad - 0x80, 1, 0xb5 - 0xae})

	testing.expect_value(t, tables.white_space[0x85], 1)
	testing.expect_value(t, tables.white_space[0x00], 2)
	testing.expect_value(t, tables.white_space['\t'], 0)

	expect_items(
		t,
		tables.to_upper[0].ranges[:],
		{{0xb5, 0, false, 0x39c - 0xb5}, {0x101, 2, true, -1}, {0x104, 0, false, -1}},
	)
	expect_items(t, tables.to_upper[0].expansions[:], {{0xdf, {'S', 'S', 0}}})
	testing.expect_value(t, len(tables.to_lower[0].ranges), 0)
	testing.expect_value(t, len(tables.to_lower[0].expansions), 0)
}

expect_items :: proc(t: ^testing.T, got, want: []$T, loc := #caller_location) {
	testing.expectf(t, len(got) == len(want), "%v, want %v", got, want, loc = loc)
	for item, i in want {
		if i < len(got) {
			testing.expect_value(t, got[i], item, loc)
		}
	}
}

@(test)
port__support__rejects_what_the_lookups_have_no_place_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	letter :: "00AA;ORDINAL;Lo;0;L;;;;;N;;;;;\n"
	Case :: struct {
		ucd:  Support_Ucd,
		want: string,
	}
	other_version := small_ucd(letter)
	other_version.prop_list = "# PropList-16.0.0.txt\n"
	for c in ([]Case{{small_ucd("00AA;ORDINAL;Lo\n"), `UnicodeData.txt's row ["00AA", "ORDINAL", "Lo"] doesn't have 15 fields`}, {small_ucd("3400;<Range, First>;Lo;0;L;;;;;N;;;;;\n" + letter), "no row ends the range that starts at U+3400"}, {small_ucd(letter, "180E ; White_Space\n"), "support's lookup of white space doesn't know U+180E"}, {small_ucd(letter, "", "10400; 10428 10429; 10400; 10400; #\n"), "support's case tables have no place for the mapping of U+10400"}, {small_ucd("AB70;A;Ll;0;L;;;;;N;;;13A0;;13A0\n20000;B;Ll;0;L;;;;;N;;;20001;;20001\n"), "support's case tables have no place for the mapping of U+20000"}, {small_ucd(letter, "", "00DF; 0073; 0053; 0053 0053 0053 0053; #\n"), "SpecialCasing.txt's mapping 0053 0053 0053 0053 has more than three characters"}, {other_version, "PropList.txt is of Unicode 16.0.0, not support's 17.0.0: download Unicode 17.0.0's files into the 17.0.0 directory"}}) {
		_, err := support_tables_build(c.ucd)
		testing.expect_value(t, err, c.want)
	}
}
