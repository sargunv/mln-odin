#+test
#+private file
package mln_tools_unicode_tables

import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// FNV-1a 64 of `rows`, each followed by a newline, in lowercase hex: the
// oracle's digest of a table.
fnv1a :: proc(rows: []string) -> string {
	h: u64 = 0xcbf2_9ce4_8422_2325
	for row in rows {
		for i in 0 ..= len(row) {
			c := i < len(row) ? row[i] : '\n'
			h = (h ~ u64(c)) * 0x100_0000_01b3
		}
	}
	return fmt.aprintf("%016x", h)
}

range_rows :: proc(ranges: [][2]u32) -> []string {
	rows := make([dynamic]string)
	for r in ranges {
		append(&rows, fmt.aprintf("%x %x", r[0], r[1]))
	}
	return rows[:]
}

// The UCD files of regex-syntax's tables.
read_regex_ucd_files :: proc(t: ^testing.T) -> (ucd: Regex_Ucd, ok: bool) {
	v := REGEX_SYNTAX_UNICODE_VERSION
	ok = true
	fields := [?]struct {
		dst:  ^string,
		name: string,
	} {
		{&ucd.unicode_data, "UnicodeData.txt"},
		{&ucd.derived_age, "DerivedAge.txt"},
		{&ucd.case_folding, "CaseFolding.txt"},
		{&ucd.prop_list, "PropList.txt"},
		{&ucd.derived_core_properties, "DerivedCoreProperties.txt"},
		{&ucd.emoji_data, "emoji/emoji-data.txt"},
		{&ucd.property_aliases, "PropertyAliases.txt"},
		{&ucd.property_value_aliases, "PropertyValueAliases.txt"},
		{&ucd.scripts, "Scripts.txt"},
		{&ucd.script_extensions, "ScriptExtensions.txt"},
		{&ucd.grapheme_break, "auxiliary/GraphemeBreakProperty.txt"},
		{&ucd.word_break, "auxiliary/WordBreakProperty.txt"},
		{&ucd.sentence_break, "auxiliary/SentenceBreakProperty.txt"},
	}
	for f in fields {
		text, read_ok := read_ucd(t, v, f.name)
		f.dst^ = text
		ok = ok && read_ok
	}
	return ucd, ok
}

// The tables from the pinned UCD files hold what regex-syntax 0.8.12's
// src/unicode_tables/*.rs hold (testdata/regex_syntax.txt): every table's
// length and digest, and a sample of its entries.
@(test)
port__regex_syntax__tables_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	ucd, ok_ucd := read_regex_ucd_files(t)
	golden, ok_golden := read_golden(t, "regex_syntax.txt")
	if !ok_ucd || !ok_golden {
		return
	}

	tables, err := regex_tables_build(ucd)
	testing.expect_value(t, err, nil)
	if err != nil {
		return
	}
	digests := make([dynamic]string)
	expect_table :: proc(
		t: ^testing.T,
		golden: map[string]Golden_Table,
		digests: ^[dynamic]string,
		name: string,
		rows: []string,
		loc := #caller_location,
	) {
		append(digests, fmt.aprintf("%s %s", name, fnv1a(rows)))
		expect_golden(t, golden, name, rows, loc)
	}
	for m in Regex_Module {
		module := regex_modules[m][0]
		file := &tables.files[m]
		expect_table(t, golden, &digests, fmt.aprintf("%s.header", module), {regex_modules[m][1], tables.version})
		if file.by_name {
			rows := make([dynamic]string)
			for r in file.ranges {
				append(&rows, fmt.aprintf("%s %d %s", r.name, len(r.ranges), fnv1a(range_rows(r.ranges[:]))))
			}
			expect_table(t, golden, &digests, fmt.aprintf("%s.BY_NAME", module), rows[:])
		}
		for r in file.ranges {
			expect_table(t, golden, &digests, fmt.aprintf("%s.%s", module, r.rust), range_rows(r.ranges[:]))
		}
		if file.case_folding != nil {
			rows := make([dynamic]string)
			for e in file.case_folding {
				b := strings.builder_make()
				fmt.sbprintf(&b, "%x ", e.c)
				for v, i in e.folds {
					fmt.sbprintf(&b, "%s%x", i > 0 ? "," : "", v)
				}
				append(&rows, strings.to_string(b))
			}
			expect_table(t, golden, &digests, fmt.aprintf("%s.CASE_FOLDING_SIMPLE", module), rows[:])
		}
		if file.property_names != nil {
			rows := make([dynamic]string)
			for e in file.property_names {
				append(&rows, fmt.aprintf("%s %s", e[0], e[1]))
			}
			expect_table(t, golden, &digests, fmt.aprintf("%s.PROPERTY_NAMES", module), rows[:])
		}
		if file.property_values != nil {
			outer := make([dynamic]string)
			inner := make([dynamic][]string)
			for e in file.property_values {
				rows := make([dynamic]string)
				for v in e.values {
					append(&rows, fmt.aprintf("%s %s", v[0], v[1]))
				}
				append(&outer, fmt.aprintf("%s %d %s", e.property, len(rows), fnv1a(rows[:])))
				append(&inner, rows[:])
			}
			expect_table(t, golden, &digests, fmt.aprintf("%s.PROPERTY_VALUES", module), outer[:])
			for e, i in file.property_values {
				expect_table(t, golden, &digests, fmt.aprintf("%s.%s", module, e.property), inner[i])
			}
		}
	}
	// Every table of the crate's, in order, with every entry: the digests.
	expect_golden(t, golden, "fnv1a", digests[:])
}

// The Odin text: a name that more than one module declares takes its module's
// name, the tables a `BY_NAME` lists are constants, and the others `rodata`
// arrays.
@(test)
port__regex_syntax__writes_the_tables_as_odin :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	ucd, ok := read_regex_ucd_files(t)
	if !ok {
		return
	}

	outputs, err := regex_syntax_tables(ucd)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(outputs), 13)
	text := make(map[string]string)
	for o in outputs {
		text[o.path] = o.text
		testing.expectf(t, strings.has_prefix(o.text, "// Generated by tools/unicode_tables"), "%s", o.path)
		testing.expectf(t, strings.contains(o.text, "\npackage mln_third_party_regex\n"), "%s", o.path)
	}
	file :: proc(text: map[string]string, module: string) -> string {
		if module == "" {
			return text["third_party/regex/syntax_unicode_tables_generated.odin"]
		}
		return text[fmt.tprintf("third_party/regex/syntax_unicode_tables_%s_generated.odin", module)]
	}
	testing.expect(t, strings.contains(file(text, ""), "\nRange_Entry :: struct {\n\tfirst, last: rune,\n}\n"))
	testing.expect(
		t,
		strings.contains(
			file(text, ""),
			"\nBy_Name_Entry :: struct {\n\tname:   string,\n\tranges: []Range_Entry,\n}\n",
		),
	)

	age := file(text, "age")
	testing.expect(t, strings.contains(age, "\n// `ucd-generate age ucd-16.0.0 --chars`\n"))
	testing.expect(
		t,
		strings.contains(
			age,
			"\n@(private, rodata)\nage_by_name := [27]By_Name_Entry{\n\t{\"V10_0\", V10_0}, {\"V11_0\", V11_0}, ",
		),
	)
	testing.expect(
		t,
		strings.contains(age, "\n@(private)\nV10_0 :: []Range_Entry{\n\t{0x860, 0x86a}, {0x9fc, 0x9fd}, "),
	)

	gc := file(text, "general_category")
	testing.expect(
		t,
		strings.contains(gc, "\ngeneral_category_by_name := [37]By_Name_Entry{\n\t{\"Cased_Letter\", CASED_LETTER}, "),
	)
	// Declared by grapheme_cluster_break, sentence_break and word_break too.
	testing.expect(t, strings.contains(gc, "\nGENERAL_CATEGORY_CONTROL :: []Range_Entry{\n"))
	testing.expect(t, strings.contains(gc, "\nDECIMAL_NUMBER :: []Range_Entry{\n\t{0x30, 0x39}, "))
	// The surrogates sit inside a run of `Other` whose ends are characters.
	testing.expect(t, strings.contains(gc, "{0xd7fc, 0xf8ff},"))
	testing.expect(t, !strings.contains(gc, "SURROGATE"))

	testing.expect(
		t,
		strings.contains(
			file(text, "grapheme_cluster_break"),
			"\nGRAPHEME_CLUSTER_BREAK_CR :: []Range_Entry{\n\t{0xd, 0xd},\n}\n",
		),
	)
	testing.expect(t, strings.contains(file(text, "grapheme_cluster_break"), "\nSPACINGMARK :: []Range_Entry{\n"))
	testing.expect(t, strings.contains(file(text, "script"), "\nSCRIPT_LATIN :: []Range_Entry{\n"))
	testing.expect(t, strings.contains(file(text, "script_extension"), "\nSCRIPT_EXTENSION_LATIN :: []Range_Entry{\n"))
	testing.expect(
		t,
		strings.contains(file(text, "property_bool"), "\nWHITE_SPACE :: []Range_Entry{\n\t{0x9, 0xd}, {0x20, 0x20}, "),
	)
	testing.expect(
		t,
		strings.contains(
			file(text, "perl_word"),
			"\n@(private, rodata)\nperl_word_table := [796]Range_Entry{\n\t{0x30, 0x39}, {0x41, 0x5a}, {0x5f, 0x5f}, ",
		),
	)
	testing.expect(
		t,
		strings.contains(
			file(text, "case_folding_simple"),
			"\ncase_folding_simple := [2938]Case_Folding_Simple_Entry{\n\t{0x41, {0x61}}, {0x42, {0x62}}, ",
		),
	)
	testing.expect(t, strings.contains(file(text, "case_folding_simple"), "{0x4b, {0x6b, 0x212a}},"))
	testing.expect(
		t,
		strings.contains(
			file(text, "property_names"),
			"\nproperty_names := [271]Property_Names_Entry{\n\t{\"age\", \"Age\"}, ",
		),
	)
	testing.expect(
		t,
		strings.contains(
			file(text, "property_values"),
			"\nproperty_values_table := [7]Property_Values_Entry{\n\t{\n\t\t\"Age\",\n\t\t{\n\t\t\t{\"1.1\", \"V1_1\"},\n",
		),
	)

	// Deterministic.
	again, _ := regex_syntax_tables(ucd)
	for o, i in outputs {
		testing.expectf(t, o.text == again[i].text, "%s differs between runs", o.path)
	}
}

@(test)
port__regex_syntax__ucd_util__name__tests__sym_normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	sym_norm :: proc(s: string) -> string {
		return symbolic_name_normalize(s, context.temp_allocator)
	}
	testing.expect_value(t, sym_norm("Line_Break"), "linebreak")
	testing.expect_value(t, sym_norm("Line-break"), "linebreak")
	testing.expect_value(t, sym_norm("linebreak"), "linebreak")
	testing.expect_value(t, sym_norm("BA"), "ba")
	testing.expect_value(t, sym_norm("ba"), "ba")
	testing.expect_value(t, sym_norm("Greek"), "greek")
	testing.expect_value(t, sym_norm("isGreek"), "greek")
	testing.expect_value(t, sym_norm("IS_Greek"), "greek")
	testing.expect_value(t, sym_norm("isc"), "isc")
	testing.expect_value(t, sym_norm("is c"), "isc")
	testing.expect_value(t, sym_norm("is_c"), "isc")
	testing.expect_value(t, sym_norm("IS"), "is")
}

@(test)
port__regex_syntax__ucd_util__name__tests__valid_utf8_symbolic :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, symbolic_name_normalize("abc\xFFxyz", context.temp_allocator), "abcxyz")
}

PROPERTY_ALIASES ::
	"# PropertyAliases-16.0.0.txt\n" +
	"age                      ; Age\n" +
	"gc                       ; General_Category\n" +
	"sc                       ; Script\n" +
	"scx                      ; Script_Extensions\n" +
	"ccc                      ; Canonical_Combining_Class\n" +
	"WSpace                   ; White_Space                 ; space\n"

@(test)
port__regex_syntax__reads_property_aliases_and_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	names, err := regex_property_names_build(PROPERTY_ALIASES)
	testing.expect_value(t, err, nil)
	canonical, name_err := regex_property_names_canonical(&names, "Script")
	testing.expect_value(t, canonical, "Script")
	testing.expect_value(t, name_err, nil)
	canonical, name_err = regex_property_names_canonical(&names, "space")
	testing.expect_value(t, canonical, "White_Space")
	canonical, name_err = regex_property_names_canonical(&names, "isWSpace")
	testing.expect_value(t, canonical, "White_Space")
	canonical, name_err = regex_property_names_canonical(&names, "Extended Pictographic")
	testing.expect_value(t, canonical, "Extended_Pictographic")
	_, name_err = regex_property_names_canonical(&names, "Line_Break")
	testing.expect_value(t, name_err, `unrecognized property: "linebreak"`)

	values :=
		"# PropertyValueAliases-16.0.0.txt\n" +
		"# @missing: 0000..10FFFF; Age; Unassigned\n" +
		"age; 1.1                              ; V1_1\n" +
		"ccc;   0; NR                         ; Not_Reordered\n" +
		"gc ; C                                ; Other                            # Cc | Cf | Cn | Co | Cs\n" +
		"gc ; Cc                               ; Control                          ; cntrl\n" +
		"gc ; M                                ; Mark                             ; Combining_Mark                   # Mc | Me | Mn\n" +
		"sc ; Zinh                             ; Inherited                        ; Qaai\n"
	propvals, values_err := regex_property_values_build(&names, values)
	testing.expect_value(t, values_err, nil)
	expect_canonical :: proc(
		t: ^testing.T,
		p: ^Regex_Property_Values_Map,
		property, value, want: string,
		loc := #caller_location,
	) {
		got, err := regex_property_values_canonical(p, property, value)
		testing.expect_value(t, err, nil, loc = loc)
		testing.expect_value(t, got, want, loc = loc)
	}
	expect_canonical(t, &propvals, "Age", "1.1", "V1_1")
	expect_canonical(t, &propvals, "age", "V1_1", "V1_1")
	expect_canonical(t, &propvals, "ccc", "0", "Not_Reordered")
	expect_canonical(t, &propvals, "ccc", "nr", "Not_Reordered")
	expect_canonical(t, &propvals, "gc", "c", "Other")
	expect_canonical(t, &propvals, "gc", "isOther", "Other")
	expect_canonical(t, &propvals, "gc", "cntrl", "Control")
	expect_canonical(t, &propvals, "gc", "Combining_Mark", "Mark")
	expect_canonical(t, &propvals, "General_Category", "M", "Mark")
	expect_canonical(t, &propvals, "sc", "Qaai", "Inherited")
	// Script_Extensions takes Script's values.
	expect_canonical(t, &propvals, "scx", "zinh", "Inherited")
	// `#` ends the aliases: `Mc` isn't one.
	_, mc_err := regex_property_values_canonical(&propvals, "gc", "Mc")
	testing.expect_value(t, mc_err, `unrecognized property name/value: ("General_Category", "mc")`)
	_, prop_err := regex_property_values_canonical(&propvals, "lb", "BA")
	testing.expect_value(t, prop_err, `unrecognized property: "lb"`)

	_, bad := regex_property_values_build(&names, "gc ; Lu\n")
	testing.expect_value(t, bad, "invalid PropertyValueAliases line")
	_, bad = regex_property_values_build(&names, "ccc; x; NR; Not_Reordered\n")
	testing.expect_value(t, bad, "invalid PropertyValueAliases (ccc) line")
	_, bad = regex_property_values_build(&names, "lb ; BA ; Break_After\n")
	testing.expect_value(t, bad, `unrecognized property: "lb"`)
	_, bad = regex_property_values_build(&names, "gc ; Lu ; Uppercase_Letter\n")
	testing.expect_value(t, bad, "PropertyValueAliases.txt has no Script values")
	_, bad = regex_property_names_build("age\n")
	testing.expect_value(t, bad, "invalid PropertyAliases line: 'age'")
}

@(test)
port__regex_syntax__reads_codepoint_associations :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	rows, err := regex_associations(
		"# Scripts-16.0.0.txt\n" +
		"\n" +
		"0000..001F    ; Common # Cc  [32] <control-0000>..<control-001F>\n" +
		"  # an indented comment is a record of ucd-parse's, and an invalid one\n",
	)
	testing.expect_value(
		t,
		err,
		`invalid PropList line: '  # an indented comment is a record of ucd-parse's, and an invalid one'`,
	)
	rows, err = regex_associations(
		"0000..001F    ; Common # Cc  [32] <control-0000>..<control-001F>\n" +
		"0951          ; Beng Deva Dogr ; x\n" +
		"0915..0939    ; InCB; Consonant # Lo  [37] DEVANAGARI LETTER KA..DEVANAGARI LETTER HA\n",
	)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, len(rows), 3)
	if len(rows) == 3 {
		testing.expect_value(t, rows[0], Regex_Association{0x0, 0x1F, "Common"})
		testing.expect_value(t, rows[1], Regex_Association{0x951, 0x951, "Beng Deva Dogr"})
		testing.expect_value(t, rows[2], Regex_Association{0x915, 0x939, "InCB"})
	}
	_, err = regex_associations("0000;#x\n")
	testing.expect_value(t, err, "invalid PropList line: '0000;#x'")
	_, err = regex_associations("110000; X\n")
	testing.expect_value(t, err, "110000 is not a valid Unicode codepoint")
	_, err = regex_associations("0041..0040; X\n")
	testing.expect_value(t, err, "invalid codepoint range: '0041..0040'")
}

@(test)
port__regex_syntax__relates_case_foldings_in_all_pairs :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	folds, err := regex_case_folding_simple(
		"# CaseFolding-16.0.0.txt\n" +
		"004B; C; 006B; # LATIN CAPITAL LETTER K\n" +
		"00DF; F; 0073 0073; # LATIN SMALL LETTER SHARP S\n" +
		"1E9E; F; 0073 0073; # LATIN CAPITAL LETTER SHARP S\n" +
		"1E9E; S; 00DF; # LATIN CAPITAL LETTER SHARP S\n" +
		"0130; T; 0069; # LATIN CAPITAL LETTER I WITH DOT ABOVE\n" +
		"212A; C; 006B; # KELVIN SIGN\n",
	)
	testing.expect_value(t, err, nil)
	want := [?]struct {
		c:     u32,
		folds: []u32,
	}{{0x4B, {0x6B, 0x212A}}, {0x6B, {0x4B, 0x212A}}, {0xDF, {0x1E9E}}, {0x1E9E, {0xDF}}, {0x212A, {0x4B, 0x6B}}}
	testing.expect_value(t, len(folds), len(want))
	for w, i in want {
		if i < len(folds) {
			testing.expect_value(t, folds[i].c, w.c)
			testing.expectf(
				t,
				fmt.tprint(folds[i].folds) == fmt.tprint(w.folds),
				"%x: %v, want %v",
				w.c,
				folds[i].folds,
				w.folds,
			)
		}
	}

	_, err = regex_case_folding_simple("004B; C; 006B; #\n004B; S; 006B; #\n")
	testing.expect_value(t, err, "found multiple simple case foldings of U+004B")
	_, err = regex_case_folding_simple("004B; C; 006B 006B; #\n")
	testing.expect_value(t, err, "the simple case folding of U+004B maps to 2 code points")
	_, err = regex_case_folding_simple("004B; X; 006B; #\n")
	testing.expect_value(t, err, "unrecognized case status: 'X' (must be one of C, F, S or T)")
	_, err = regex_case_folding_simple("004B; C; 006B\n")
	testing.expect_value(t, err, "invalid CaseFolding line: '004B; C; 006B'")
}

// A run that starts or ends at a surrogate is left out, one that spans them is
// kept.
@(test)
port__regex_syntax__leaves_out_runs_that_end_at_a_surrogate :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	testing.expect_value(t, virtual.arena_init_growing(&arena), nil)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	set := cp_set_make()
	cp_set_add_range(&set, 0x41, 0x42)
	cp_set_add_range(&set, 0xD7F0, 0xD800)
	cp_set_add_range(&set, 0xDA00, 0xDA00)
	cp_set_add_range(&set, 0xDFFF, 0xE000)
	cp_set_add_range(&set, 0xF000, 0x1003F)
	cp_set_add(&set, 0x10FFFF)
	ranges := regex_char_ranges(set)
	want := [][2]u32{{0x41, 0x42}, {0xF000, 0x1003F}, {0x10FFFF, 0x10FFFF}}
	testing.expect_value(t, len(ranges), len(want))
	for w, i in want {
		if i < len(ranges) {
			testing.expect_value(t, ranges[i], w)
		}
	}

	set = cp_set_make()
	cp_set_add_range(&set, 0xD7FC, 0xF8FF)
	ranges = regex_char_ranges(set)
	testing.expect_value(t, len(ranges), 1)
	if len(ranges) == 1 {
		testing.expect_value(t, ranges[0], [2]u32{0xD7FC, 0xF8FF})
	}
}

@(test)
port__regex_syntax__accepts_only_the_pinned_emoji_version :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		regex_emoji_version(
			"# emoji-data.txt\n# Used with Emoji Version 16.0 and subsequent minor revisions (if any)\n",
			"16.0.0",
		),
		nil,
	)
	testing.expect_value(
		t,
		regex_emoji_version(
			"# emoji-data.txt\n# Used with Emoji Version 15.1 and subsequent minor revisions (if any)\n",
			"16.0.0",
		),
		"emoji-data.txt is not of Unicode 16.0.0 (Used with Emoji Version 15.1 and subsequent minor revisions (if any)): download Unicode 16.0.0's files into the 16.0.0 directory",
	)
	testing.expect_value(
		t,
		regex_emoji_version("# emoji-data.txt\n0023 ; Emoji\n", "16.0.0"),
		"emoji-data.txt names no Emoji version",
	)
}
