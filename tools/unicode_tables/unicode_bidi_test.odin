#+test
#+private file
package mln_tools_unicode_tables

import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// The tables from the pinned UCD files hold what unicode-bidi 0.3.18's
// tables.rs holds (testdata/unicode_bidi.txt).
@(test)
port__unicode_bidi__tables_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	readme, ok_readme := read_ucd(t, UNICODE_BIDI_VERSION, "ReadMe.txt")
	unicode_data, ok_data := read_ucd(t, UNICODE_BIDI_VERSION, "UnicodeData.txt")
	brackets, ok_brackets := read_ucd(t, UNICODE_BIDI_VERSION, "BidiBrackets.txt")
	golden, ok_golden := read_golden(t, "unicode_bidi.txt")
	if !ok_readme || !ok_data || !ok_brackets || !ok_golden {
		return
	}

	tables, err := bidi_tables_build(readme, unicode_data, brackets)
	testing.expect_value(t, err, nil)
	expect_golden(t, golden, "version", {tables.version})
	expect_golden(t, golden, "bidi_class", tables.classes)
	rows := make([dynamic]string)
	for r in tables.class_ranges {
		append(&rows, fmt.aprintf("%x %x %s", r.first, r.last, tables.classes[r.class]))
	}
	expect_golden(t, golden, "bidi_class_table", rows[:])
	clear(&rows)
	for p in tables.pairs {
		if d, ok := p.decomposition.?; ok {
			append(&rows, fmt.aprintf("%x %x %x", p.opening, p.closing, d))
		} else {
			append(&rows, fmt.aprintf("%x %x -", p.opening, p.closing))
		}
	}
	expect_golden(t, golden, "bidi_pairs_table", rows[:])

	out := bidi_tables_write(&tables)
	testing.expect(t, strings.contains(out, "\nUNICODE_VERSION :: Unicode_Version{16, 0, 0}\n"))
	testing.expect(t, strings.contains(out, "\nBidi_Class :: enum {\n\tAL,\n\tAN,\n\tB,\n"))
	testing.expect(
		t,
		strings.contains(
			out,
			"bidi_class_table := [1505]Bidi_Class_Table_Entry{\n\t{0x0, 0x8, .BN}, {0x9, 0x9, .S}, ",
		),
	)
	testing.expect(t, strings.contains(out, "{0x2329, 0x232a, rune(0x3008)},"))
	testing.expect(t, strings.has_suffix(out, "{0xff62, 0xff63, nil},\n}\n"))
}

// A UnicodeData.txt row with the code, name, bidi class and decomposition.
bidi_row :: proc(b: ^strings.Builder, code, name, class, decomposition: string) {
	fmt.sbprintf(b, "%s;%s;Lo;0;%s;%s;;;;N;;;;;\n", code, name, class, decomposition)
}

@(test)
port__unicode_bidi__classes_ranges_defaults_and_pairs :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	b := strings.builder_make()
	bidi_row(&b, "0028", "LEFT PARENTHESIS", "ON", "")
	bidi_row(&b, "0029", "RIGHT PARENTHESIS", "ON", "")
	bidi_row(&b, "0041", "A", "L", "")
	bidi_row(&b, "0042", "B", "L", "")
	bidi_row(&b, "05D0", "ALEF", "R", "")
	bidi_row(&b, "0600", "NUMBER SIGN", "AN", "")
	bidi_row(&b, "2329", "LEFT ANGLE", "ON", "3008")
	bidi_row(&b, "3008", "LEFT ANGLE BRACKET", "ON", "")
	bidi_row(&b, "4E00", "<CJK Ideograph, First>", "L", "")
	bidi_row(&b, "4E05", "<CJK Ideograph, Last>", "L", "")
	bidi_row(&b, "D800", "<Non Private Use High Surrogate, First>", "L", "")
	bidi_row(&b, "DB7F", "<Non Private Use High Surrogate, Last>", "L", "")
	strings.write_string(&b, "not a row\n")
	brackets := "# BidiBrackets-16.0.0.txt\n0028; 0029; o # (\n0029; 0028; c # )\n2329; 232A; o\n3008; 3009; o\n"
	readme := "for Version 16.0.0 of the Unicode Standard.\n"

	tables, err := bidi_tables_build(readme, strings.to_string(b), brackets)
	testing.expect_value(t, err, nil)
	testing.expectf(t, slice.equal(tables.classes, []string{"AL", "AN", "ET", "L", "ON", "R"}), "%v", tables.classes)
	ranges := make([dynamic]string)
	for r in tables.class_ranges {
		append(&ranges, fmt.aprintf("%x..%x %s", r.first, r.last, tables.classes[r.class]))
	}
	want := []string {
		"28..29 ON",
		"41..42 L",
		"590..5ff R",
		"600..600 AN",
		"601..7bf AL",
		"7c0..89f R",
		"8a0..8ff AL",
		"20a0..20cf ET",
		"2329..2329 ON",
		"3008..3008 ON",
		"4e00..4e05 L",
		"fb1d..fb4f R",
		"fb50..fdcf AL",
		"fdf0..fdff AL",
		"fe70..feff AL",
		"10800..10fff R",
		"1e800..1edff R",
		"1ee00..1eeff AL",
		"1ef00..1efff R",
	}
	testing.expectf(t, slice.equal(ranges[:], want), "%v", ranges[:])
	testing.expect_value(t, len(tables.pairs), 3)
	testing.expect_value(t, tables.pairs[0], Bidi_Pair{0x28, 0x29, nil})
	testing.expect_value(t, tables.pairs[1], Bidi_Pair{0x2329, 0x232A, 0x3008})
	testing.expect_value(t, tables.pairs[2], Bidi_Pair{0x3008, 0x3009, nil})

	_, err = bidi_tables_build("for version 15.1.0 of the\n", "", brackets)
	testing.expect_value(
		t,
		err,
		"ReadMe.txt is of Unicode 15.1.0, not unicode-bidi's 16.0.0: download Unicode 16.0.0's files into the 16.0.0 directory",
	)
	_, err = bidi_tables_build(readme, "", "0028; 0029; o\n")
	testing.expect_value(t, err, "not a BidiBrackets.txt")
}
