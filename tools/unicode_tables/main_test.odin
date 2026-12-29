#+test
#+private file
package mln_tools_unicode_tables

import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// The tool allocates without freeing, as a process that exits does; each test
// gives it an arena that the test destroys.

@(test)
port__main__parses_its_command_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	// As build.sh's `gen` runs it.
	opts, err := parse_args({"--check", "--collection", "/o", "--ucd", "/ucd"})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, opts, Options{check = true, collection = "/o", ucd = "/ucd"})
	// As the held copies are written.
	opts, err = parse_args({"--check", "--collection", "/h", "--ucd", "/ucd"})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, opts, Options{check = true, collection = "/h", ucd = "/ucd"})

	opts, err = parse_args({"--ucd", "/ucd"})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, opts.check, false)
	testing.expect_value(t, opts.ucd, "/ucd")
	testing.expect(t, os.exists(join(opts.collection, "tools/unicode_tables/main.odin")))

	for args in ([][]string{{}, {"/ucd"}, {"-x", "--ucd", "/ucd"}, {"--ucd"}, {"--ucd", "/ucd", "--collection"}, {"--check"}}) {
		_, err = parse_args(args)
		message, failed := err.?
		testing.expectf(t, failed && strings.has_prefix(message, "usage: unicode_tables "), "%v: %v", args, err)
	}
}

@(test)
port__main__reads_the_data_of_ucd_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	rows := ucd_rows("# BidiMirroring-16.0.0.txt\n\n0028; 0029 # LEFT PARENTHESIS\n  # comment\n0622 ; R ; ALEF ;  \n")
	defer ucd_rows_destroy(&rows)
	fields, ok := ucd_rows_next(&rows)
	testing.expect(t, ok)
	testing.expect_value(t, debug_fields(fields), `["0028", "0029"]`)
	fields, ok = ucd_rows_next(&rows)
	testing.expect(t, ok)
	testing.expect_value(t, debug_fields(fields), `["0622", "R", "ALEF", ""]`)
	_, ok = ucd_rows_next(&rows)
	testing.expect(t, !ok)
}

@(test)
port__main__reads_code_points_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	c, err := code_point("0644")
	testing.expect_value(t, c, 0x0644)
	testing.expect_value(t, err, nil)
	c, err = code_point("+10FFFF")
	testing.expect_value(t, c, 0x10FFFF)
	testing.expect_value(t, err, nil)
	c, err = code_point("fe70")
	testing.expect_value(t, c, 0xFE70)
	testing.expect_value(t, err, nil)
	_, err = code_point("")
	testing.expect_value(t, err, `"" isn't a code point`)
	_, err = code_point("06 44")
	testing.expect_value(t, err, `"06 44" isn't a code point`)
	_, err = code_point("100000000")
	testing.expect_value(t, err, `"100000000" isn't a code point`)
	_, err = code_point("a\"b")
	testing.expect_value(t, err, `"a\"b" isn't a code point`)
}

@(test)
port__main__stores_only_bmp_characters :: proc(t: ^testing.T) {
	testkit.begin(t)
	unit, err := bmp(0xFFFF)
	testing.expect_value(t, unit, 0xFFFF)
	testing.expect_value(t, err, nil)
	_, err = bmp(0x10000)
	testing.expect_value(t, err, "U+10000 is outside the BMP")
	_, err = bmp(0x1EE00)
	testing.expect_value(t, err, "U+1EE00 is outside the BMP")
}

@(test)
port__main__accepts_only_the_pinned_unicode_versions :: proc(t: ^testing.T) {
	testkit.begin(t)
	version, err := ucd_version("# ArabicShaping-16.0.0.txt\n# Date\n", "ArabicShaping", "16.0.0", "unicode-bidi's")
	testing.expect_value(t, version, "16.0.0")
	testing.expect_value(t, err, nil)
	_, err = ucd_version("# ArabicShaping-17.0.0.txt\n", "ArabicShaping", "16.0.0", "unicode-bidi's")
	testing.expect_value(
		t,
		err,
		"ArabicShaping.txt is of Unicode 17.0.0, not unicode-bidi's 16.0.0: download Unicode 16.0.0's files into the 16.0.0 directory",
	)
	_, err = ucd_version("# BidiMirroring-16.0.0.txt\n", "ArabicShaping", "16.0.0", "unicode-bidi's")
	testing.expect_value(t, err, "not a ArabicShaping.txt")

	version, err = readme_version(
		"x\nfor the Unicode Character Database, for Version 16.0.0 of the Unicode Standard.\n",
		"16.0.0",
		"o",
	)
	testing.expect_value(t, version, "16.0.0")
	testing.expect_value(t, err, nil)
	version, err = readme_version(
		"This directory contains final data files for version 18.0.0 of the\nUnicode",
		"18.0.0",
		"o",
	)
	testing.expect_value(t, version, "18.0.0")
	testing.expect_value(t, err, nil)
	_, err = readme_version("final data files for version 17.0.0 of the\n", "18.0.0", "unicode-properties'")
	testing.expect_value(
		t,
		err,
		"ReadMe.txt is of Unicode 17.0.0, not unicode-properties' 18.0.0: download Unicode 18.0.0's files into the 18.0.0 directory",
	)
	_, err = readme_version("see https://www.unicode.org/versions/Unicode16.0.0/\n", "16.0.0", "o")
	testing.expect_value(t, err, "ReadMe.txt names no Unicode version")
}

@(test)
port__main__names_types_as_guide_section_3_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, ada_case("CombiningMark", context.temp_allocator), "Combining_Mark")
	testing.expect_value(t, ada_case("HangulLJamo", context.temp_allocator), "Hangul_L_Jamo")
	testing.expect_value(t, ada_case("HangulLvtSyllable", context.temp_allocator), "Hangul_Lvt_Syllable")
	testing.expect_value(t, ada_case("GpuImage", context.temp_allocator), "Gpu_Image")
	testing.expect_value(t, ada_case("ProjectionUBO", context.temp_allocator), "Projection_UBO")
	testing.expect_value(t, ada_case("HTTPHeader", context.temp_allocator), "HTTP_Header")
	testing.expect_value(t, ada_case("Vec2I16", context.temp_allocator), "Vec2_I16")
	testing.expect_value(t, ada_case("FSI", context.temp_allocator), "FSI")
	testing.expect_value(t, ada_case_of_snake("letter_forms", context.temp_allocator), "Letter_Forms")
	testing.expect_value(t, ada_case_of_snake("bidi_mirroring_glyph", context.temp_allocator), "Bidi_Mirroring_Glyph")
}

// Every output, by path under the collection root.
OUTPUT_PATHS :: [?]string {
	"engine/text_arabic_tables_generated.odin",
	"engine/text_bidi_mirroring_generated.odin",
	"third_party/unicode_bidi/char_data_tables_generated.odin",
	"third_party/unicode_linebreak/tables_generated.odin",
	"third_party/unicode_properties/tables_generated.odin",
	"third_party/unicode_segmentation/tables_generated.odin",
	"third_party/regex/syntax_unicode_tables_generated.odin",
	"third_party/regex/syntax_unicode_tables_age_generated.odin",
	"third_party/regex/syntax_unicode_tables_case_folding_simple_generated.odin",
	"third_party/regex/syntax_unicode_tables_general_category_generated.odin",
	"third_party/regex/syntax_unicode_tables_grapheme_cluster_break_generated.odin",
	"third_party/regex/syntax_unicode_tables_perl_word_generated.odin",
	"third_party/regex/syntax_unicode_tables_property_bool_generated.odin",
	"third_party/regex/syntax_unicode_tables_property_names_generated.odin",
	"third_party/regex/syntax_unicode_tables_property_values_generated.odin",
	"third_party/regex/syntax_unicode_tables_script_generated.odin",
	"third_party/regex/syntax_unicode_tables_script_extension_generated.odin",
	"third_party/regex/syntax_unicode_tables_sentence_break_generated.odin",
	"third_party/regex/syntax_unicode_tables_word_break_generated.odin",
	"support/unicode_tables_generated.odin",
}

// The whole run: it writes every output under `--collection`, reports nothing
// stale afterwards, and with --check names a changed or missing file and writes nothing.
@(test)
port__main__writes_outputs_and_checks_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Made before the arena: the directory and its cleanup outlive it.
	out := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	if _, ok := read_ucd(t, UNICODE_BIDI_VERSION, "ReadMe.txt"); !ok {
		return
	}
	paths := OUTPUT_PATHS

	stale, err := run({check = true, collection = out, ucd = ucd_dir()})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(stale), len(paths))
	testing.expect(t, !os.exists(join(out, "engine")))

	stale, err = run({collection = out, ucd = ucd_dir()})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(stale), 0)
	for path in paths {
		text, read_err := os.read_entire_file_from_path(join(out, path), context.allocator)
		testing.expect_value(t, read_err, nil)
		testing.expectf(t, strings.has_prefix(string(text), "// Generated by tools/unicode_tables "), "%s", path)
	}

	stale, err = run({check = true, collection = out, ucd = ucd_dir()})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(stale), 0)

	changed := join(out, paths[3])
	testing.expect_value(t, os.write_entire_file(changed, "package edited\n"), nil)
	stale, err = run({check = true, collection = out, ucd = ucd_dir()})
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(stale), 1)
	if len(stale) == 1 {
		testing.expect_value(t, stale[0], changed)
	}
	text, _ := os.read_entire_file_from_path(changed, context.allocator)
	testing.expect_value(t, string(text), "package edited\n")

	// Generating twice gives the same text.
	first, first_err := generate(ucd_dir(), out)
	second, second_err := generate(ucd_dir(), out)
	testing.expect_value(t, first_err, nil)
	testing.expect_value(t, second_err, nil)
	testing.expect_value(t, len(first), len(paths))
	for o, i in first {
		testing.expectf(t, o.path == join(out, paths[i]), "%s, want %s", o.path, paths[i])
		testing.expectf(t, o.text == second[i].text, "%s differs between runs", o.path)
	}
}

@(test)
port__main__names_the_missing_ucd_file :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Made before the arena: the directory and its cleanup outlive it.
	empty := testkit.temp_dir(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	_, err := generate(empty, empty)
	message, failed := err.?
	path := join(empty, "16.0.0/UnicodeData.txt")
	testing.expectf(t, failed && strings.has_prefix(message, path) && message[len(path):] != "", "%v", err)
}
