package mln_tools_unicode_tables

// unicode-properties' table (`third_party/unicode_properties`), as the crate's
// own scripts/unicode.py (unicode-rs/unicode-properties at b5594806) makes it:
// each character's `General_Category` from `UnicodeData.txt`. The crate's emoji
// tables are left out, as nothing reads them.

import "core:fmt"
import "core:strings"

// The members of `General_Category`, in order: their `UnicodeData.txt`
// abbreviations, their names in camel case and their comments.
@(private, rodata)
general_categories := [?]General_Category_Name {
	{"Lu", "UppercaseLetter", "`Lu`, an uppercase letter"},
	{"Ll", "LowercaseLetter", "`Ll`, a lowercase letter"},
	{"Lt", "TitlecaseLetter", "`Lt`, a digraphic character, with first part uppercase"},
	{"Lm", "ModifierLetter", "`Lm`, a modifier letter"},
	{"Lo", "OtherLetter", "`Lo`, other letters, including syllables and ideographs"},
	{"Mn", "NonspacingMark", "`Mn`, a nonspacing combining mark (zero advance width)"},
	{"Mc", "SpacingMark", "`Mc`, a spacing combining mark (positive advance width)"},
	{"Me", "EnclosingMark", "`Me`, an enclosing combining mark"},
	{"Nd", "DecimalNumber", "`Nd`, a decimal digit"},
	{"Nl", "LetterNumber", "`Nl`, a letterlike numeric character"},
	{"No", "OtherNumber", "`No`, a numeric character of other type"},
	{"Pc", "ConnectorPunctuation", "`Pc`, a connecting punctuation mark, like a tie"},
	{"Pd", "DashPunctuation", "`Pd`, a dash or hyphen punctuation mark"},
	{"Ps", "OpenPunctuation", "`Ps`, an opening punctuation mark (of a pair)"},
	{"Pe", "ClosePunctuation", "`Pe`, a closing punctuation mark (of a pair)"},
	{"Pi", "InitialPunctuation", "`Pi`, an initial quotation mark"},
	{"Pf", "FinalPunctuation", "`Pf`, a final quotation mark"},
	{"Po", "OtherPunctuation", "`Po`, a punctuation mark of other type"},
	{"Sm", "MathSymbol", "`Sm`, a symbol of mathematical use"},
	{"Sc", "CurrencySymbol", "`Sc`, a currency sign"},
	{"Sk", "ModifierSymbol", "`Sk`, a non-letterlike modifier symbol"},
	{"So", "OtherSymbol", "`So`, a symbol of other type"},
	{"Zs", "SpaceSeparator", "`Zs`, a space character (of various non-zero widths)"},
	{"Zl", "LineSeparator", "`Zl`, U+2028 LINE SEPARATOR only"},
	{"Zp", "ParagraphSeparator", "`Zp`, U+2029 PARAGRAPH SEPARATOR only"},
	{"Cc", "Control", "`Cc`, a C0 or C1 control code"},
	{"Cf", "Format", "`Cf`, a format control character"},
	{"Cs", "Surrogate", "`Cs`, a surrogate code point"},
	{"Co", "PrivateUse", "`Co`, a private-use character"},
	{"Cn", "Unassigned", "`Cn`, a reserved unassigned code point or a noncharacter"},
}

@(private)
General_Category_Name :: struct {
	abbreviation, rust_name, doc: string,
}

// The members of `General_Category_Group`, in order, their comments, and the
// first letter of the abbreviations of the categories that each groups.
@(private = "file", rodata)
general_category_groups := [?][3]string {
	{"Letter", "Lu | Ll | Lt | Lm | Lo", "L"},
	{"Mark", "Mn | Mc | Me", "M"},
	{"Number", "Nd | Nl | No", "N"},
	{"Punctuation", "Pc | Pd | Ps | Pe | Pi | Pf | Po", "P"},
	{"Symbol", "Sm | Sc | Sk | So", "S"},
	{"Separator", "Zs | Zl | Zp", "Z"},
	{"Other", "Cc | Cf | Cs | Co | Cn", "C"},
}

// What the generated file holds that varies with the data.
@(private)
Properties_Tables :: struct {
	// `UNICODE_VERSION`, as `ReadMe.txt` names it.
	version:          string,
	// Maximal runs of characters of one category, sorted, as indices into
	// general_categories. The surrogates and unassigned characters are left
	// out.
	general_category: [dynamic]General_Category_Range,
}

@(private)
General_Category_Range :: struct {
	first, last: u32,
	category:    int,
}

// The text of `third_party/unicode_properties/tables_generated.odin`. Returns
// memory from `context.allocator`; error text is in temp memory.
unicode_properties_tables :: proc(readme, unicode_data: string) -> (out: string, err: Maybe(string)) {
	tables := properties_tables_build(readme, unicode_data) or_return
	return properties_tables_write(&tables), nil
}

// The table, from the texts of the UCD files.
@(private)
properties_tables_build :: proc(readme, unicode_data: string) -> (tables: Properties_Tables, err: Maybe(string)) {
	tables.version = readme_version(readme, UNICODE_PROPERTIES_VERSION, "unicode-properties'") or_return
	tables.general_category = make([dynamic]General_Category_Range)
	group_first: u32
	group_text, group_category: string
	rest := unicode_data
	for line in strings.split_lines_iterator(&rest) {
		// `^([0-9A-F]+);([^;]+);([A-Za-z]+);.*$`
		fields := strings.split_n(line, ";", 4, context.temp_allocator)
		if len(fields) != 4 || !is_upper_hex(fields[0]) || fields[1] == "" || !is_ascii_letters(fields[2]) {
			continue
		}
		code := code_point(fields[0]) or_return
		name := strings.trim_space(fields[1])
		category := strings.trim_space(fields[2])
		first, last := code, code
		switch {
		case !strings.has_prefix(name, "<"):
		case strings.has_suffix(name, ", First>"):
			group_first = code
			group_text = name[1:len(name) - len(", First>")]
			group_category = category
			continue
		case strings.has_suffix(name, ", Last>"):
			if group_text != name[1:len(name) - len(", Last>")] || group_category != category {
				return tables, fmt.tprintf(
					"U+%04X's %s doesn't end the range that starts at U+%04X",
					code,
					name,
					group_first,
				)
			}
			first = group_first
		case strings.has_suffix(name, ">"):
		case:
			return tables, fmt.tprintf("U+%04X's name %s isn't a UnicodeData.txt name", code, name)
		}
		// A surrogate is no character.
		if category == "Cs" {
			continue
		}
		index := -1
		for c, i in general_categories {
			if c.abbreviation == category {
				index = i
			}
		}
		if index < 0 {
			return tables, fmt.tprintf("U+%04X's general category %s is unknown", code, category)
		}
		n := len(tables.general_category)
		if n > 0 &&
		   tables.general_category[n - 1].last + 1 == first &&
		   tables.general_category[n - 1].category == index {
			tables.general_category[n - 1].last = last
		} else {
			append(&tables.general_category, General_Category_Range{first, last, index})
		}
	}
	return tables, nil
}

@(private = "file")
is_upper_hex :: proc(s: string) -> bool {
	for c in transmute([]u8)s {
		if !(c >= '0' && c <= '9' || c >= 'A' && c <= 'F') {
			return false
		}
	}
	return s != ""
}

@(private = "file")
is_ascii_letters :: proc(s: string) -> bool {
	for c in transmute([]u8)s {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			return false
		}
	}
	return s != ""
}

// The Odin text of `tables`.
@(private)
properties_tables_write :: proc(tables: ^Properties_Tables) -> string {
	b := strings.builder_make()
	major, minor, update := version_parts(tables.version)
	fmt.sbprintf(
		&b,
		"// Generated by tools/unicode_tables from the Unicode Character Database's\n" +
		"// UnicodeData.txt, version %s. Do not edit.\n" +
		"package mln_third_party_unicode_properties\n" +
		"\n" +
		"// The version of [Unicode](http://www.unicode.org/) that the table is of.\n" +
		"UNICODE_VERSION :: Unicode_Version{{%s, %s, %s}}\n" +
		"\n" +
		"// A Unicode version.\n" +
		"Unicode_Version :: struct {{\n" +
		"\tmajor, minor, update: u64,\n" +
		"}}\n" +
		"\n" +
		"// The most general classification of a character.\n" +
		"General_Category :: enum {{\n",
		tables.version,
		major,
		minor,
		update,
	)
	for c in general_categories {
		fmt.sbprintf(&b, "\t// %s\n\t%s,\n", c.doc, ada_case(c.rust_name, context.temp_allocator))
	}
	strings.write_string(
		&b,
		"}\n" +
		"\n" +
		"// Groupings of the most general classification of a character.\n" +
		"General_Category_Group :: enum {\n",
	)
	for g in general_category_groups {
		fmt.sbprintf(&b, "\t// %s\n\t%s,\n", g[1], g[0])
	}
	strings.write_string(
		&b,
		"}\n" +
		"\n" +
		"@(private)\n" +
		"general_category_of_char :: proc \"contextless\" (c_: rune) -> General_Category {\n" +
		"\treturn bsearch_range_value_table(c_, general_category_table[:]) or_else .Unassigned\n" +
		"}\n" +
		"\n" +
		"@(private)\n" +
		"general_category_is_letter_cased :: proc \"contextless\" (gc: General_Category) -> bool {\n" +
		"\treturn gc == .Uppercase_Letter || gc == .Lowercase_Letter || gc == .Titlecase_Letter\n" +
		"}\n" +
		"\n" +
		"@(private)\n" +
		"general_category_group :: proc \"contextless\" (gc: General_Category) -> General_Category_Group {\n" +
		"\tswitch gc {\n",
	)
	for g in general_category_groups {
		strings.write_string(&b, "\tcase ")
		first := true
		for c in general_categories {
			if c.abbreviation[:1] != g[2] {
				continue
			}
			fmt.sbprintf(&b, "%s.%s", "" if first else ", ", ada_case(c.rust_name, context.temp_allocator))
			first = false
		}
		fmt.sbprintf(&b, ":\n\t\treturn .%s\n", g[0])
	}
	fmt.sbprintf(
		&b,
		"\t}}\n" +
		"\treturn {{}}\n" +
		"}}\n" +
		"\n" +
		"// The value of the run in `r` that\n" +
		"// holds `c_`, if one does.\n" +
		"@(private = \"file\")\n" +
		"bsearch_range_value_table :: proc \"contextless\" (c_: rune, r: []General_Category_Entry) -> (value: General_Category, ok: bool) {{\n" +
		"\tlo, hi := 0, len(r)\n" +
		"\tfor lo < hi {{\n" +
		"\t\tmid := lo + (hi - lo) / 2\n" +
		"\t\tentry := r[mid]\n" +
		"\t\tswitch {{\n" +
		"\t\tcase entry.first <= c_ && c_ <= entry.last:\n" +
		"\t\t\treturn entry.category, true\n" +
		"\t\tcase entry.last < c_:\n" +
		"\t\t\tlo = mid + 1\n" +
		"\t\tcase:\n" +
		"\t\t\thi = mid\n" +
		"\t\t}}\n" +
		"\t}}\n" +
		"\treturn\n" +
		"}}\n" +
		"\n" +
		"// A run of characters, `last` included, and their category.\n" +
		"@(private = \"file\")\n" +
		"General_Category_Entry :: struct {{\n" +
		"\tfirst, last: rune,\n" +
		"\tcategory:    General_Category,\n" +
		"}}\n" +
		"\n" +
		"// General category table: each run of characters of one category, sorted. A\n" +
		"// character it leaves out is `Unassigned`.\n" +
		"@(private = \"file\", rodata)\n" +
		"general_category_table := [%d]General_Category_Entry{{\n",
		len(tables.general_category),
	)
	lines: Packed_Lines
	for r in tables.general_category {
		packed_lines_add(
			&lines,
			&b,
			fmt.tprintf(
				"{{0x%x, 0x%x, .%s}}",
				r.first,
				r.last,
				ada_case(general_categories[r.category].rust_name, context.temp_allocator),
			),
		)
	}
	packed_lines_end(&lines, &b)
	strings.write_string(&b, "}\n")
	return strings.to_string(b)
}
