package mln_tools_unicode_tables

// unicode-bidi's tables (`third_party/unicode_bidi`), as the crate's own
// tools/generate.py (servo/unicode-bidi at 580b9c6c) makes them: each
// character's `Bidi_Class` from `UnicodeData.txt`, with the defaults of
// `DerivedBidiClass.txt` for the unassigned characters of right-to-left blocks,
// and the bracket pairs of `BidiBrackets.txt`.

import "core:fmt"
import "core:slice"
import "core:strings"

// The code points that `UnicodeData.txt` can name.
@(private)
CODE_POINTS :: 0x110000

// The default `Bidi_Class` of unassigned characters in these ranges, which
// generate.py lists from `DerivedBidiClass.txt` (as of an earlier version:
// the tables keep its list). Other unassigned characters are `L`, which the
// crate's lookup gives for any character its table leaves out.
@(private = "file")
bidi_default_ranges := [?]Bidi_Default_Range {
	{0x0600, 0x07BF, "AL"},
	{0x08A0, 0x08FF, "AL"},
	{0xFB50, 0xFDCF, "AL"},
	{0xFDF0, 0xFDFF, "AL"},
	{0xFE70, 0xFEFF, "AL"},
	{0x1EE00, 0x1EEFF, "AL"},
	{0x0590, 0x05FF, "R"},
	{0x07C0, 0x089F, "R"},
	{0xFB1D, 0xFB4F, "R"},
	{0x10800, 0x10FFF, "R"},
	{0x1E800, 0x1EDFF, "R"},
	{0x1EF00, 0x1EFFF, "R"},
	{0x20A0, 0x20CF, "ET"},
}

@(private = "file")
Bidi_Default_Range :: struct {
	first, last: u32,
	class:       string,
}

// What the generated file holds.
@(private)
Bidi_Tables :: struct {
	// `UNICODE_VERSION`, as `ReadMe.txt` names it.
	version:      string,
	// The members of `Bidi_Class`: every class the data uses, sorted.
	classes:      []string,
	// `bidi_class_table`: maximal runs of characters of one class, sorted, as
	// indices into `classes`. Characters without a class are left out.
	class_ranges: [dynamic]Bidi_Class_Range,
	// `bidi_pairs_table`: each opening bracket, its closing bracket, and its
	// canonical decomposition, if it has one, in `BidiBrackets.txt`'s order.
	pairs:        [dynamic]Bidi_Pair,
}

@(private)
Bidi_Class_Range :: struct {
	first, last: u32,
	class:       int,
}

@(private)
Bidi_Pair :: struct {
	opening, closing: u32,
	decomposition:    Maybe(u32),
}

// The text of `third_party/unicode_bidi/char_data_tables_generated.odin`.
// Returns memory from `context.allocator`; error text is in temp memory.
unicode_bidi_tables :: proc(readme, unicode_data, bidi_brackets: string) -> (out: string, err: Maybe(string)) {
	tables := bidi_tables_build(readme, unicode_data, bidi_brackets) or_return
	return bidi_tables_write(&tables), nil
}

// The tables, from the texts of the UCD files.
@(private)
bidi_tables_build :: proc(readme, unicode_data, bidi_brackets: string) -> (tables: Bidi_Tables, err: Maybe(string)) {
	tables.version = readme_version(readme, UNICODE_BIDI_VERSION, "unicode-bidi's") or_return
	ucd_version(bidi_brackets, "BidiBrackets", UNICODE_BIDI_VERSION, "unicode-bidi's") or_return

	// Each character's class (as an index into `names`, in the order the data
	// names them) and, for those with a one-character decomposition, that
	// decomposition. -1: not in `UnicodeData.txt`.
	class_of := make([]int, CODE_POINTS)
	slice.fill(class_of, -1)
	decomposition_of := make(map[u32]u32)
	names := make([dynamic]string)
	class_index :: proc(names: ^[dynamic]string, name: string) -> int {
		if i, found := slice.linear_search(names[:], name); found {
			return i
		}
		append(names, name)
		return len(names) - 1
	}

	range_start := -1
	rest := unicode_data
	for line in strings.split_lines_iterator(&rest) {
		data := strings.split(line, ";", context.temp_allocator)
		if len(data) != 15 {
			continue
		}
		cp := code_point(data[0]) or_return
		if cp >= CODE_POINTS {
			return tables, fmt.tprintf("U+%04X is past U+10FFFF", cp)
		}
		// A surrogate is no character.
		if cp >= 0xD800 && cp <= 0xDFFF {
			continue
		}
		class := class_index(&names, data[4])
		decomposition: Maybe(u32)
		if data[5] != "" && strings.index_byte(data[5], ' ') < 0 {
			decomposition = code_point(data[5]) or_return
		}
		if range_start >= 0 {
			for c in u32(range_start) ..< cp {
				class_of[c] = class
				if d, ok := decomposition.?; ok {
					decomposition_of[c] = d
				}
			}
			range_start = -1
		}
		if strings.has_suffix(data[1], ", First>") {
			range_start = int(cp)
			continue
		}
		class_of[cp] = class
		if d, ok := decomposition.?; ok {
			decomposition_of[cp] = d
		}
	}
	// Default Bidi_Class for unassigned codepoints.
	for r in bidi_default_ranges {
		class := class_index(&names, r.class)
		for c in r.first ..= r.last {
			if class_of[c] < 0 {
				class_of[c] = class
			}
		}
	}

	// The classes sorted, and each one's index in that order.
	tables.classes = slice.clone(names[:])
	slice.sort(tables.classes)
	order := make([]int, len(names))
	for name, i in names {
		order[i], _ = slice.binary_search(tables.classes, name)
	}
	tables.class_ranges = make([dynamic]Bidi_Class_Range)
	for c in 0 ..< u32(CODE_POINTS) {
		if class_of[c] < 0 {
			continue
		}
		class := order[class_of[c]]
		n := len(tables.class_ranges)
		if n > 0 && tables.class_ranges[n - 1].last + 1 == c && tables.class_ranges[n - 1].class == class {
			tables.class_ranges[n - 1].last = c
		} else {
			append(&tables.class_ranges, Bidi_Class_Range{c, c, class})
		}
	}

	tables.pairs = make([dynamic]Bidi_Pair)
	rows := ucd_rows(bidi_brackets)
	defer ucd_rows_destroy(&rows)
	for fields in ucd_rows_next(&rows) {
		// Only a map of opening to closing: the reverse follows from it.
		if len(fields) != 3 || !strings.has_prefix(fields[2], "o") {
			continue
		}
		opening := code_point(fields[0]) or_return
		closing := code_point(fields[1]) or_return
		pair := Bidi_Pair {
			opening = opening,
			closing = closing,
		}
		if d, ok := decomposition_of[opening]; ok {
			pair.decomposition = d
		}
		append(&tables.pairs, pair)
	}
	return tables, nil
}

// The Odin text of `tables`.
@(private)
bidi_tables_write :: proc(tables: ^Bidi_Tables) -> string {
	b := strings.builder_make()
	major, minor, update := version_parts(tables.version)
	fmt.sbprintf(
		&b,
		"// Generated by tools/unicode_tables from the Unicode Character Database's\n" +
		"// UnicodeData.txt and BidiBrackets.txt, version %s. Do not edit.\n" +
		"package mln_third_party_unicode_bidi\n" +
		"\n" +
		"// The [Unicode version](http://www.unicode.org/versions/) of data\n" +
		"UNICODE_VERSION :: Unicode_Version{{%s, %s, %s}}\n" +
		"\n" +
		"// A Unicode version.\n" +
		"Unicode_Version :: struct {{\n" +
		"\tmajor, minor, update: u64,\n" +
		"}}\n" +
		"\n" +
		"// Represents values of the Unicode character property\n" +
		"// [`Bidi_Class`](http://www.unicode.org/reports/tr44/#Bidi_Class), also\n" +
		"// known as the *bidirectional character type*.\n" +
		"//\n" +
		"// * <http://www.unicode.org/reports/tr9/#Bidirectional_Character_Types>\n" +
		"// * <http://www.unicode.org/reports/tr44/#Bidi_Class_Values>\n" +
		"Bidi_Class :: enum {{\n",
		tables.version,
		major,
		minor,
		update,
	)
	for class in tables.classes {
		fmt.sbprintf(&b, "\t%s,\n", ada_case(class, context.temp_allocator))
	}
	fmt.sbprintf(
		&b,
		"}}\n" +
		"\n" +
		"// A run of characters, `last` included, and their class.\n" +
		"@(private)\n" +
		"Bidi_Class_Table_Entry :: struct {{\n" +
		"\tfirst, last: rune,\n" +
		"\tclass:       Bidi_Class,\n" +
		"}}\n" +
		"\n" +
		"// Each run of characters of one class, sorted. A character it leaves out is `L`.\n" +
		"@(private, rodata)\n" +
		"bidi_class_table := [%d]Bidi_Class_Table_Entry{{\n",
		len(tables.class_ranges),
	)
	lines: Packed_Lines
	for r in tables.class_ranges {
		packed_lines_add(
			&lines,
			&b,
			fmt.tprintf(
				"{{0x%x, 0x%x, .%s}}",
				r.first,
				r.last,
				ada_case(tables.classes[r.class], context.temp_allocator),
			),
		)
	}
	packed_lines_end(&lines, &b)
	fmt.sbprintf(
		&b,
		"}}\n" +
		"\n" +
		"// A bracket pair.\n" +
		"@(private)\n" +
		"Bidi_Pairs_Table_Entry :: struct {{\n" +
		"\topening, closing: rune,\n" +
		"\t// The opening bracket's canonical decomposition, if it has one.\n" +
		"\tdecomposed:       Maybe(rune),\n" +
		"}}\n" +
		"\n" +
		"// Each bracket pair of `BidiBrackets.txt`, by opening bracket.\n" +
		"@(private, rodata)\n" +
		"bidi_pairs_table := [%d]Bidi_Pairs_Table_Entry{{\n",
		len(tables.pairs),
	)
	for p in tables.pairs {
		if d, ok := p.decomposition.?; ok {
			packed_lines_add(&lines, &b, fmt.tprintf("{{0x%x, 0x%x, rune(0x%x)}}", p.opening, p.closing, d))
		} else {
			packed_lines_add(&lines, &b, fmt.tprintf("{{0x%x, 0x%x, nil}}", p.opening, p.closing))
		}
	}
	packed_lines_end(&lines, &b)
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}

// `16.0.0`'s numbers, as text.
@(private)
version_parts :: proc(version: string) -> (major, minor, update: string) {
	parts := strings.split(version, ".", context.temp_allocator)
	if len(parts) != 3 {
		return version, "0", "0"
	}
	return parts[0], parts[1], parts[2]
}

// Items of a composite literal, written as many to a line as fit.
@(private)
Packed_Lines :: struct {
	// Columns used on the current line; 0 before its first item.
	width: int,
}

// The column past which a line holds no more items (a tab counts 4).
@(private = "file")
PACKED_LINE_WIDTH :: 100

@(private)
packed_lines_add :: proc(lines: ^Packed_Lines, b: ^strings.Builder, item: string) {
	if lines.width > 0 && lines.width + 1 + len(item) + 1 > PACKED_LINE_WIDTH {
		strings.write_byte(b, '\n')
		lines.width = 0
	}
	if lines.width == 0 {
		strings.write_byte(b, '\t')
		lines.width = 4
	} else {
		strings.write_byte(b, ' ')
		lines.width += 1
	}
	strings.write_string(b, item)
	strings.write_byte(b, ',')
	lines.width += len(item) + 1
}

// Ends the last line, if it has items.
@(private)
packed_lines_end :: proc(lines: ^Packed_Lines, b: ^strings.Builder) {
	if lines.width > 0 {
		strings.write_byte(b, '\n')
	}
	lines.width = 0
}
