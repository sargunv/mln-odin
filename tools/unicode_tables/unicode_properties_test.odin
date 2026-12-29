#+test
#+private file
package mln_tools_unicode_tables

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// The tables from the pinned UCD files hold what unicode-properties 0.1.5's
// tables.rs holds (testdata/unicode_properties.txt).
@(test)
port__unicode_properties__tables_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	readme, ok_readme := read_ucd(t, UNICODE_PROPERTIES_VERSION, "ReadMe.txt")
	unicode_data, ok_data := read_ucd(t, UNICODE_PROPERTIES_VERSION, "UnicodeData.txt")
	golden, ok_golden := read_golden(t, "unicode_properties.txt")
	if !ok_readme || !ok_data || !ok_golden {
		return
	}

	tables, err := properties_tables_build(readme, unicode_data)
	testing.expect_value(t, err, nil)
	expect_golden(t, golden, "version", {tables.version})
	rows := make([dynamic]string)
	for r in tables.general_category {
		append(&rows, fmt.aprintf("%x %x %s", r.first, r.last, general_categories[r.category].rust_name))
	}
	expect_golden(t, golden, "general_category", rows[:])

	out := properties_tables_write(&tables)
	testing.expect(t, strings.contains(out, "\nUNICODE_VERSION :: Unicode_Version{18, 0, 0}\n"))
	testing.expect(
		t,
		strings.contains(out, "\nGeneral_Category :: enum {\n\t// `Lu`, an uppercase letter\n\tUppercase_Letter,\n"),
	)
	testing.expect(
		t,
		strings.contains(
			out,
			"general_category_table := [3466]General_Category_Entry{\n\t{0x0, 0x1f, .Control}, {0x20, 0x20, .Space_Separator}, ",
		),
	)
	testing.expect(t, strings.has_suffix(out, "\t{0x100000, 0x10fffd, .Private_Use},\n}\n"))
}

// A UnicodeData.txt row with the code, name and general category.
category_row :: proc(b: ^strings.Builder, code, name, category: string) {
	fmt.sbprintf(b, "%s;%s;%s;0;L;;;;;N;;;;;\n", code, name, category)
}

README :: "Version 18.0.0 of the Unicode Standard.\n"

@(test)
port__unicode_properties__merges_runs_and_ranges_and_skips_surrogates :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	b := strings.builder_make()
	strings.write_string(&b, "# not a row\n")
	category_row(&b, "0041", "LATIN CAPITAL LETTER A", "Lu")
	category_row(&b, "0042", "LATIN CAPITAL LETTER B", "Lu")
	category_row(&b, "0044", "LATIN CAPITAL LETTER D", "Lu") // after a gap
	category_row(&b, "0045", "<control>", "Cc")
	category_row(&b, "3400", "<CJK Ideograph Extension A, First>", "Lo")
	category_row(&b, "4DBF", "<CJK Ideograph Extension A, Last>", "Lo")
	category_row(&b, "4DC0", "HEXAGRAM FOR THE CREATIVE HEAVEN", "Lo") // merges with the range
	category_row(&b, "D800", "<Non Private Use High Surrogate, First>", "Cs")
	category_row(&b, "DB7F", "<Non Private Use High Surrogate, Last>", "Cs")
	category_row(&b, "E000", "<Private Use, First>", "Co")
	category_row(&b, "F8FF", "<Private Use, Last>", "Co")
	tables, err := properties_tables_build(README, strings.to_string(b))
	testing.expect_value(t, err, nil)
	testing.expect_value(t, tables.version, "18.0.0")
	want := []General_Category_Range {
		{0x41, 0x42, category_index("Lu")},
		{0x44, 0x44, category_index("Lu")},
		{0x45, 0x45, category_index("Cc")},
		{0x3400, 0x4DC0, category_index("Lo")},
		{0xE000, 0xF8FF, category_index("Co")},
	}
	testing.expect_value(t, len(tables.general_category), len(want))
	for w, i in want {
		if i < len(tables.general_category) {
			testing.expect_value(t, tables.general_category[i], w)
		}
	}
}

category_index :: proc(abbreviation: string) -> int {
	for c, i in general_categories {
		if c.abbreviation == abbreviation {
			return i
		}
	}
	return -1
}

@(test)
port__unicode_properties__rejects_malformed_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	build :: proc(rows: ..[3]string) -> Maybe(string) {
		b := strings.builder_make()
		for r in rows {
			category_row(&b, r[0], r[1], r[2])
		}
		_, err := properties_tables_build(README, strings.to_string(b))
		return err
	}
	testing.expect_value(
		t,
		build({"3400", "<CJK Ideograph, First>", "Lo"}, {"4DBF", "<Hangul Syllable, Last>", "Lo"}),
		"U+4DBF's <Hangul Syllable, Last> doesn't end the range that starts at U+3400",
	)
	testing.expect_value(
		t,
		build({"3400", "<CJK Ideograph, First>", "Lo"}, {"4DBF", "<CJK Ideograph, Last>", "Lu"}),
		"U+4DBF's <CJK Ideograph, Last> doesn't end the range that starts at U+3400",
	)
	testing.expect_value(t, build({"0041", "<A", "Lu"}), "U+0041's name <A isn't a UnicodeData.txt name")
	testing.expect_value(t, build({"0041", "A", "Qq"}), "U+0041's general category Qq is unknown")

	_, err := properties_tables_build("Version 17.0.0 of the Unicode Standard.\n", "")
	testing.expect(t, err != nil)
	_, err = properties_tables_build("", "")
	testing.expect_value(t, err, "ReadMe.txt names no Unicode version")
}
