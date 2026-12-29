package mln_tools_unicode_tables

// unicode-segmentation's tables of grapheme clusters
// (`third_party/unicode_segmentation`), as the crate's own scripts/unicode.py
// makes them: each character's `Grapheme_Cluster_Break` from
// `GraphemeBreakProperty.txt`, with `Extended_Pictographic` from `emoji-data.txt`
// and the consonants and linkers of `Indic_Conjunct_Break` from
// `DerivedCoreProperties.txt`.

import "core:fmt"
import "core:slice"
import "core:strings"

// The categories, in the order of the crate's enum, by their names in the UCD.
// `Any` is that of the characters which no range has.
@(private = "file", rodata)
grapheme_categories := [?]string {
	"Any",
	"CR",
	"Control",
	"Extend",
	"Extended_Pictographic",
	"InCB_Consonant",
	"L",
	"LF",
	"LV",
	"LVT",
	"Prepend",
	"Regional_Indicator",
	"SpacingMark",
	"T",
	"V",
	"ZWJ",
}

// The characters of an entry of the lookup table.
@(private = "file")
GRAPHEME_LOOKUP_INTERVAL :: 0x80
// How many entries the lookup table has: it covers all characters below U+20000.
@(private = "file")
GRAPHEME_LOOKUP_LEN :: 0x20000 / GRAPHEME_LOOKUP_INTERVAL

// What the generated file holds that varies with the data.
@(private)
Segmentation_Tables :: struct {
	version:     string,
	// Runs of characters of one category, sorted.
	categories:  [dynamic]Grapheme_Range,
	// For each interval of characters, the index of the first range that ends in
	// it or after it.
	lookup:      [dynamic]int,
	// The characters with `Indic_Conjunct_Break=Linker`, sorted.
	incb_linker: [dynamic][2]u32,
}

@(private)
Grapheme_Range :: struct {
	first, last: u32,
	category:    string,
}

// The text of `third_party/unicode_segmentation/tables_generated.odin`. Returns
// memory from `context.allocator`; error text is in temp memory.
unicode_segmentation_tables :: proc(
	grapheme_break, emoji_data, derived_core_properties: string,
) -> (
	out: string,
	err: Maybe(string),
) {
	tables := segmentation_tables_build(grapheme_break, emoji_data, derived_core_properties) or_return
	return segmentation_tables_write(&tables), nil
}

// The tables, from the texts of the UCD files.
@(private)
segmentation_tables_build :: proc(
	grapheme_break, emoji_data, derived_core_properties: string,
) -> (
	tables: Segmentation_Tables,
	err: Maybe(string),
) {
	OWNER :: "unicode-segmentation's"
	tables.version = ucd_version(
		grapheme_break,
		"GraphemeBreakProperty",
		UNICODE_SEGMENTATION_VERSION,
		OWNER,
	) or_return
	_ = ucd_version(derived_core_properties, "DerivedCoreProperties", UNICODE_SEGMENTATION_VERSION, OWNER) or_return

	ranges := make([dynamic]Grapheme_Range)
	rows := ucd_rows(grapheme_break)
	for row in ucd_rows_next(&rows) {
		if len(row) != 2 || row[1] == "Any" || !slice.contains(grapheme_categories[:], row[1]) {
			return tables, fmt.tprintf("%s isn't a GraphemeBreakProperty.txt row", debug_fields(row))
		}
		first, last := code_point_range(row[0]) or_return
		// The surrogates, which are no characters, are in one row.
		if first <= 0xD800 && last >= 0xDFFF {
			if first < 0xD800 {
				append(&ranges, Grapheme_Range{first, 0xD7FF, row[1]})
			}
			if last > 0xDFFF {
				append(&ranges, Grapheme_Range{0xE000, last, row[1]})
			}
			continue
		}
		append(&ranges, Grapheme_Range{first, last, row[1]})
	}
	rows = ucd_rows(emoji_data)
	for row in ucd_rows_next(&rows) {
		if len(row) == 2 && row[1] == "Extended_Pictographic" {
			first, last := code_point_range(row[0]) or_return
			append(&ranges, Grapheme_Range{first, last, row[1]})
		}
	}
	tables.incb_linker = make([dynamic][2]u32)
	rows = ucd_rows(derived_core_properties)
	for row in ucd_rows_next(&rows) {
		if len(row) != 3 || row[1] != "InCB" {
			continue
		}
		first, last := code_point_range(row[0]) or_return
		switch row[2] {
		case "Consonant":
			append(&ranges, Grapheme_Range{first, last, "InCB_Consonant"})
		case "Linker":
			append(&tables.incb_linker, [2]u32{first, last})
		}
	}

	slice.sort_by(ranges[:], proc(a, b: Grapheme_Range) -> bool {return a.first < b.first})
	tables.categories = make([dynamic]Grapheme_Range)
	for r in ranges {
		n := len(tables.categories)
		if n > 0 && tables.categories[n - 1].last >= r.first {
			return tables, fmt.tprintf(
				"U+%04X is both %s and %s",
				r.first,
				tables.categories[n - 1].category,
				r.category,
			)
		}
		if n > 0 && tables.categories[n - 1].last + 1 == r.first && tables.categories[n - 1].category == r.category {
			tables.categories[n - 1].last = r.last
		} else {
			append(&tables.categories, r)
		}
	}

	tables.lookup = make([dynamic]int, 0, GRAPHEME_LOOKUP_LEN)
	index := 0
	for i in 0 ..< GRAPHEME_LOOKUP_LEN {
		for index < len(tables.categories) && tables.categories[index].last < u32(i * GRAPHEME_LOOKUP_INTERVAL) {
			index += 1
		}
		append(&tables.lookup, index)
	}
	return tables, nil
}

// The code points of a UCD row's first field, `0000..001F` or `0020`.
@(private = "file")
code_point_range :: proc(field: string) -> (first, last: u32, err: Maybe(string)) {
	dots := strings.index(field, "..")
	if dots < 0 {
		first = code_point(field) or_return
		return first, first, nil
	}
	first = code_point(field[:dots]) or_return
	last = code_point(field[dots + 2:]) or_return
	return first, last, nil
}

// The Odin text of `tables`.
@(private)
segmentation_tables_write :: proc(tables: ^Segmentation_Tables) -> string {
	b := strings.builder_make()
	fmt.sbprintf(
		&b,
		"// Generated by tools/unicode_tables from the Unicode Character Database's\n" +
		"// GraphemeBreakProperty.txt, emoji-data.txt and DerivedCoreProperties.txt,\n" +
		"// version %s. Do not edit.\n" +
		"package mln_third_party_unicode_segmentation\n" +
		"\n" +
		"// What decides where a character's cluster may begin or end: its\n" +
		"// Grapheme_Cluster_Break, or that it is a pictograph or a consonant that forms\n" +
		"// conjuncts.\n" +
		"@(private)\n" +
		"Grapheme_Category :: enum u8 {{\n",
		tables.version,
	)
	for c in grapheme_categories {
		fmt.sbprintf(&b, "\t%s,\n", ada_case(c, context.temp_allocator))
	}
	strings.write_string(
		&b,
		"}\n" +
		"\n" +
		"// Whether `ch` joins the consonants of a conjunct, Indic_Conjunct_Break=Linker.\n" +
		"@(private)\n" +
		"is_incb_linker :: proc \"contextless\" (ch: rune) -> bool {\n" +
		"\tswitch ch {\n" +
		"\tcase",
	)
	for r, i in tables.incb_linker {
		if r[0] == r[1] {
			fmt.sbprintf(&b, "%s 0x%x", "" if i == 0 else ",", r[0])
		} else {
			fmt.sbprintf(&b, "%s 0x%x ..= 0x%x", "" if i == 0 else ",", r[0], r[1])
		}
	}
	fmt.sbprintf(
		&b,
		":\n" +
		"\t\treturn true\n" +
		"\t}}\n" +
		"\treturn false\n" +
		"}}\n" +
		"\n" +
		"// The characters of a block of the lookup table.\n" +
		"@(private)\n" +
		"GRAPHEME_CATEGORY_BLOCK :: 0x%x\n" +
		"\n" +
		"// For each block, the index of the first range that ends in it or after it. The\n" +
		"// ranges of the last one, which is U+%X, go on to the end, and so does the\n" +
		"// index after it.\n" +
		"@(private, rodata)\n" +
		"grapheme_category_lookup := [%d]u16{{\n",
		GRAPHEME_LOOKUP_INTERVAL,
		(GRAPHEME_LOOKUP_LEN - 1) * GRAPHEME_LOOKUP_INTERVAL,
		GRAPHEME_LOOKUP_LEN + 1,
	)
	lines: Packed_Lines
	for index in tables.lookup {
		packed_lines_add(&lines, &b, fmt.tprintf("%d", index))
	}
	packed_lines_add(&lines, &b, fmt.tprintf("%d", len(tables.categories) - 1))
	packed_lines_end(&lines, &b)
	fmt.sbprintf(
		&b,
		"}}\n" +
		"\n" +
		"// Runs of characters of one category, sorted. A character that they leave out is\n" +
		"// `Any`.\n" +
		"@(private, rodata)\n" +
		"grapheme_category_ranges := [%d]Grapheme_Category_Range{{\n",
		len(tables.categories),
	)
	for r in tables.categories {
		packed_lines_add(
			&lines,
			&b,
			fmt.tprintf("{{0x%x, 0x%x, .%s}}", r.first, r.last, ada_case(r.category, context.temp_allocator)),
		)
	}
	packed_lines_end(&lines, &b)
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}
