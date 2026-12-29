package mln_tools_unicode_tables

// regex-syntax's Unicode tables (`third_party/regex`), as the commands of
// ucd-generate 0.3.1 that wrote regex-syntax 0.8.12's make them: a file for
// each module of `unicode_tables` that regex compiles, and one of the types
// that they share. With every `unicode-*` feature on, regex compiles all but
// `perl_decimal` and `perl_space`.

import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

// The Unicode version of regex-syntax 0.8.12's tables. regex-automata 0.4.19's
// own table of Perl's word characters is the same as `perl_word`.
@(private)
REGEX_SYNTAX_UNICODE_VERSION :: "16.0.0"

// The modules of regex-syntax's `unicode_tables` that the tool writes.
@(private)
Regex_Module :: enum {
	Age,
	Case_Folding_Simple,
	General_Category,
	Grapheme_Cluster_Break,
	Perl_Word,
	Property_Bool,
	Property_Names,
	Property_Values,
	Script,
	Script_Extension,
	Sentence_Break,
	Word_Break,
}

// Each module's name and the ucd-generate command line its header names.
@(private, rodata)
regex_modules := [Regex_Module][2]string {
	.Age                    = {"age", "ucd-generate age ucd-16.0.0 --chars"},
	.Case_Folding_Simple    = {
		"case_folding_simple",
		"ucd-generate case-folding-simple ucd-16.0.0 --chars --all-pairs",
	},
	.General_Category       = {
		"general_category",
		"ucd-generate general-category ucd-16.0.0 --chars --exclude surrogate",
	},
	.Grapheme_Cluster_Break = {"grapheme_cluster_break", "ucd-generate grapheme-cluster-break ucd-16.0.0 --chars"},
	.Perl_Word              = {"perl_word", "ucd-generate perl-word ucd-16.0.0 --chars"},
	.Property_Bool          = {"property_bool", "ucd-generate property-bool ucd-16.0.0 --chars"},
	.Property_Names         = {"property_names", "ucd-generate property-names ucd-16.0.0"},
	.Property_Values        = {
		"property_values",
		"ucd-generate property-values ucd-16.0.0 --include gc,script,scx,age,gcb,wb,sb",
	},
	.Script                 = {"script", "ucd-generate script ucd-16.0.0 --chars"},
	.Script_Extension       = {"script_extension", "ucd-generate script-extension ucd-16.0.0 --chars"},
	.Sentence_Break         = {"sentence_break", "ucd-generate sentence-break ucd-16.0.0 --chars"},
	.Word_Break             = {"word_break", "ucd-generate word-break ucd-16.0.0 --chars"},
}

// The UCD files the tables are made from, by their path in a UCD directory.
@(private)
Regex_Ucd :: struct {
	unicode_data:            string, // UnicodeData.txt
	derived_age:             string, // DerivedAge.txt
	case_folding:            string, // CaseFolding.txt
	prop_list:               string, // PropList.txt
	derived_core_properties: string, // DerivedCoreProperties.txt
	emoji_data:              string, // emoji/emoji-data.txt
	property_aliases:        string, // PropertyAliases.txt
	property_value_aliases:  string, // PropertyValueAliases.txt
	scripts:                 string, // Scripts.txt
	script_extensions:       string, // ScriptExtensions.txt
	grapheme_break:          string, // auxiliary/GraphemeBreakProperty.txt
	word_break:              string, // auxiliary/WordBreakProperty.txt
	sentence_break:          string, // auxiliary/SentenceBreakProperty.txt
}

// A table of ranges of characters.
@(private)
Regex_Range_Table :: struct {
	// The property value it holds, its `BY_NAME` key ("" for `PERL_WORD`).
	name:   string,
	// The table's name, a constant's, before `regex_odin_name`.
	rust:   string,
	// The maximal runs of its code points, sorted, without the runs that start
	// or end at a surrogate, which `--chars` leaves out.
	ranges: [][2]u32,
}

// An entry of `CASE_FOLDING_SIMPLE`: a character and every other character
// that its simple case folding makes equivalent, sorted.
@(private)
Regex_Case_Folding :: struct {
	c:     u32,
	folds: []u32,
}

// An entry of `PROPERTY_VALUES`: a property and its values' normalized names
// and aliases, each with the value's canonical name, sorted.
@(private)
Regex_Property_Values :: struct {
	property: string,
	values:   [dynamic][2]string,
}

// What one regex-syntax table module holds.
@(private)
Regex_Table_File :: struct {
	// Whether the module starts with a `BY_NAME` table of `ranges`.
	by_name:         bool,
	ranges:          [dynamic]Regex_Range_Table,
	case_folding:    []Regex_Case_Folding,
	property_names:  [dynamic][2]string,
	property_values: [dynamic]Regex_Property_Values,
}

@(private)
Regex_Tables :: struct {
	version: string,
	files:   [Regex_Module]Regex_Table_File,
}

// A UCD file a table module reads, for the generated file's header.
@(private, rodata)
regex_sources := [Regex_Module]string {
	.Age                    = "DerivedAge.txt, PropertyAliases.txt and PropertyValueAliases.txt",
	.Case_Folding_Simple    = "CaseFolding.txt",
	.General_Category       = "UnicodeData.txt, PropertyAliases.txt and PropertyValueAliases.txt",
	.Grapheme_Cluster_Break = "auxiliary/GraphemeBreakProperty.txt",
	.Perl_Word              = "PropList.txt, DerivedCoreProperties.txt, UnicodeData.txt, emoji/emoji-data.txt,\n// PropertyAliases.txt and PropertyValueAliases.txt",
	.Property_Bool          = "PropList.txt, DerivedCoreProperties.txt, UnicodeData.txt and\n// emoji/emoji-data.txt",
	.Property_Names         = "PropertyAliases.txt",
	.Property_Values        = "PropertyAliases.txt and PropertyValueAliases.txt",
	.Script                 = "Scripts.txt",
	.Script_Extension       = "ScriptExtensions.txt, Scripts.txt, PropertyAliases.txt and\n// PropertyValueAliases.txt",
	.Sentence_Break         = "auxiliary/SentenceBreakProperty.txt",
	.Word_Break             = "auxiliary/WordBreakProperty.txt",
}

// The texts of `third_party/regex/syntax_unicode_tables_generated.odin` and of
// each module's `syntax_unicode_tables_<module>_generated.odin`, by path under
// the collection root. Returns memory from `context.allocator`; error text is
// in temp memory.
@(private)
regex_syntax_tables :: proc(ucd: Regex_Ucd) -> (outputs: []Output, err: Maybe(string)) {
	tables := regex_tables_build(ucd) or_return
	return regex_tables_write(&tables), nil
}

// Makes each module's tables as the command in its header does.
@(private)
regex_tables_build :: proc(ucd: Regex_Ucd) -> (tables: Regex_Tables, err: Maybe(string)) {
	v := REGEX_SYNTAX_UNICODE_VERSION
	owner :: "regex-syntax's"
	// UnicodeData.txt names no version: it's the 16.0.0 directory's, whose
	// ReadMe.txt `unicode_bidi_tables` checks.
	ucd_version(ucd.derived_age, "DerivedAge", v, owner) or_return
	ucd_version(ucd.case_folding, "CaseFolding", v, owner) or_return
	ucd_version(ucd.prop_list, "PropList", v, owner) or_return
	ucd_version(ucd.derived_core_properties, "DerivedCoreProperties", v, owner) or_return
	regex_emoji_version(ucd.emoji_data, v) or_return
	ucd_version(ucd.property_aliases, "PropertyAliases", v, owner) or_return
	ucd_version(ucd.property_value_aliases, "PropertyValueAliases", v, owner) or_return
	ucd_version(ucd.scripts, "Scripts", v, owner) or_return
	ucd_version(ucd.script_extensions, "ScriptExtensions", v, owner) or_return
	ucd_version(ucd.grapheme_break, "GraphemeBreakProperty", v, owner) or_return
	ucd_version(ucd.word_break, "WordBreakProperty", v, owner) or_return
	ucd_version(ucd.sentence_break, "SentenceBreakProperty", v, owner) or_return
	tables.version = v

	names := regex_property_names_build(ucd.property_aliases) or_return
	propvals := regex_property_values_build(&names, ucd.property_value_aliases) or_return
	rows := regex_unicode_data_parse(ucd.unicode_data) or_return
	assigned := regex_general_categories(rows, &propvals) or_return
	properties := regex_properties_parse(ucd, rows) or_return

	// The module `age`.
	{
		by_age := make(Regex_Sets)
		ages := regex_associations(ucd.derived_age) or_return
		for x in ages {
			name := regex_property_values_canonical(&propvals, "Age", x.value) or_return
			cp_set_add_range(regex_sets_entry(&by_age, name), x.first, x.last)
		}
		regex_by_name_file(&tables.files[.Age], &by_age, nil)
	}

	// The module `case_folding_simple`.
	tables.files[.Case_Folding_Simple].case_folding = regex_case_folding_simple(ucd.case_folding) or_return

	// The module `general_category`.
	{
		bycat := make(Regex_Sets)
		for name, set in assigned {
			regex_sets_entry(&bycat, name)^ = cp_set_clone(set)
		}
		// As a special case, collect all unassigned codepoints.
		unassigned_name := regex_property_values_canonical(&propvals, "gc", "unassigned") or_return
		all_assigned := cp_set_make()
		for _, set in assigned {
			cp_set_add_set(&all_assigned, set)
		}
		unassigned := regex_sets_entry(&bycat, unassigned_name)
		for cp in u32(0) ..< CODE_POINTS {
			if !cp_set_contains(all_assigned, cp) {
				cp_set_add(unassigned, cp)
			}
		}
		// Collect all "related" groups of categories (UAX #44 §5.7.1 Table 12).
		related := regex_related_categories(&propvals) or_return
		for group in related {
			set := cp_set_make()
			for component in group.components {
				category, found := bycat[component]
				if !found {
					return tables, fmt.tprintf("no general category %s", component)
				}
				cp_set_add_set(&set, category)
			}
			regex_sets_entry(&bycat, group.name)^ = set
		}
		exclude := regex_property_values_canonical(&propvals, "gc", "surrogate") or_return
		regex_by_name_file(&tables.files[.General_Category], &bycat, exclude)
	}

	// The modules `grapheme_cluster_break`, `word_break` and `sentence_break`.
	regex_values_file(&tables.files[.Grapheme_Cluster_Break], ucd.grapheme_break) or_return
	regex_values_file(&tables.files[.Word_Break], ucd.word_break) or_return
	regex_values_file(&tables.files[.Sentence_Break], ucd.sentence_break) or_return

	// The module `perl_word`.
	{
		perlword := cp_set_make()
		for name in ([]string{"Alphabetic", "Join_Control"}) {
			set, found := properties[name]
			if !found {
				return tables, fmt.tprintf("no property %s", name)
			}
			cp_set_add_set(&perlword, set)
		}
		for name in ([]string{"Decimal_Number", "Nonspacing_Mark", "Enclosing_Mark", "Spacing_Mark", "Connector_Punctuation"}) {
			set, found := assigned[name]
			if !found {
				return tables, fmt.tprintf("no general category %s", name)
			}
			cp_set_add_set(&perlword, set)
		}
		file := &tables.files[.Perl_Word]
		file.ranges = make([dynamic]Regex_Range_Table)
		append(&file.ranges, Regex_Range_Table{"", "PERL_WORD", regex_char_ranges(perlword)})
	}

	// The module `property_bool`.
	regex_by_name_file(&tables.files[.Property_Bool], &properties, nil)

	// The module `property_names`.
	{
		file := &tables.files[.Property_Names]
		file.property_names = make([dynamic][2]string)
		for k in sorted_keys(names) {
			append(&file.property_names, [2]string{k, names[k]})
		}
	}

	// The module `property_values`.
	{
		include := make(map[string]struct{})
		for name in ([]string{"gc", "script", "scx", "age", "gcb", "wb", "sb"}) {
			include[regex_property_names_canonical(&names, name) or_return] = {}
		}
		file := &tables.files[.Property_Values]
		file.property_values = make([dynamic]Regex_Property_Values)
		for property in sorted_keys(propvals.value) {
			if property not_in include {
				continue
			}
			values := propvals.value[property]
			entry := Regex_Property_Values {
				property = property,
				values   = make([dynamic][2]string),
			}
			for k in sorted_keys(values) {
				append(&entry.values, [2]string{k, values[k]})
			}
			append(&file.property_values, entry)
		}
	}

	// The module `script`.
	regex_values_file(&tables.files[.Script], ucd.scripts) or_return

	// The module `script_extension`.
	{
		by_name := make(Regex_Sets)
		seen := cp_set_make()
		exts := regex_associations(ucd.script_extensions) or_return
		for x in exts {
			cp_set_add_range(&seen, x.first, x.last)
			for name in strings.fields(x.value, context.temp_allocator) {
				canonical := regex_property_values_canonical(&propvals, "Script", name) or_return
				cp_set_add_range(regex_sets_entry(&by_name, canonical), x.first, x.last)
			}
		}
		// ScriptExtensions.txt does not list every codepoint. Omitted
		// codepoints default to the set of scripts containing exactly one
		// element: its corresponding Script value. c.f. UAX #24 S4.2.
		scripts := regex_associations(ucd.scripts) or_return
		for x in scripts {
			set := regex_sets_entry(&by_name, x.value)
			for cp in x.first ..= x.last {
				if !cp_set_contains(seen, cp) {
					cp_set_add(set, cp)
				}
			}
		}
		regex_by_name_file(&tables.files[.Script_Extension], &by_name, nil)
	}
	return tables, nil
}

// emoji-data.txt names its file without a version, and its version in a
// comment: `# Used with Emoji Version 16.0 and subsequent minor revisions`.
@(private)
regex_emoji_version :: proc(text, expected: string) -> (err: Maybe(string)) {
	major, minor, _ := version_parts(expected)
	want := fmt.tprintf("Emoji Version %s.%s ", major, minor)
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, "#") {
			break
		}
		if at := strings.index(line, "Emoji Version "); at >= 0 {
			if strings.has_prefix(line[at:], want) {
				return nil
			}
			return fmt.tprintf(
				"emoji-data.txt is not of Unicode %s (%s): download Unicode %s's files into the %s directory",
				expected,
				strings.trim_space(line[1:]),
				expected,
				expected,
			)
		}
	}
	return "emoji-data.txt names no Emoji version"
}

// Sets of code points

// A set of code points 0 to U+10FFFF, as a bit per code point.
@(private)
Code_Point_Set :: struct {
	bits: []u64,
}

@(private)
cp_set_make :: proc() -> Code_Point_Set {
	return {bits = make([]u64, CODE_POINTS / 64)}
}

@(private)
cp_set_clone :: proc(s: Code_Point_Set) -> Code_Point_Set {
	return {bits = slice.clone(s.bits)}
}

@(private)
cp_set_add :: proc(s: ^Code_Point_Set, cp: u32) {
	s.bits[cp / 64] |= 1 << (cp % 64)
}

@(private)
cp_set_add_range :: proc(s: ^Code_Point_Set, first, last: u32) {
	for cp in first ..= last {
		cp_set_add(s, cp)
	}
}

@(private)
cp_set_add_set :: proc(s: ^Code_Point_Set, other: Code_Point_Set) {
	for word, i in other.bits {
		s.bits[i] |= word
	}
}

@(private)
cp_set_contains :: proc(s: Code_Point_Set, cp: u32) -> bool {
	return s.bits[cp / 64] & (1 << (cp % 64)) != 0
}

// The code points of each value of a property, by the value's name. Iterate
// over its `sorted_keys`: the output must not depend on a map's order.
@(private)
Regex_Sets :: map[string]Code_Point_Set

// Adds the code points of each value in the UCD file `text` to the value's set.
@(private = "file")
regex_sets_add :: proc(m: ^Regex_Sets, text: string) -> (err: Maybe(string)) {
	associations := regex_associations(text) or_return
	for x in associations {
		cp_set_add_range(regex_sets_entry(m, x.value), x.first, x.last)
	}
	return nil
}

// The set of `name`, added empty if it's missing. Valid until another is added.
@(private)
regex_sets_entry :: proc(m: ^Regex_Sets, name: string) -> ^Code_Point_Set {
	if name not_in m {
		m[name] = cp_set_make()
	}
	return &m[name]
}

// The maximal runs of `set`, without those that start or end at a surrogate.
@(private)
regex_char_ranges :: proc(set: Code_Point_Set) -> [][2]u32 {
	ranges := make([dynamic][2]u32)
	start := -1
	end_run :: proc(ranges: ^[dynamic][2]u32, start: ^int, end: int) {
		first, last := u32(start^), u32(end - 1)
		if !regex_is_surrogate(first) && !regex_is_surrogate(last) {
			append(ranges, [2]u32{first, last})
		}
		start^ = -1
	}
	for word, w in set.bits {
		// Whole words in or out of the current run need no look at their bits.
		if word == 0 && start < 0 || word == max(u64) && start >= 0 {
			continue
		}
		for bit in 0 ..< 64 {
			cp := w * 64 + bit
			in_set := word & (1 << uint(bit)) != 0
			if in_set && start < 0 {
				start = cp
			} else if !in_set && start >= 0 {
				end_run(&ranges, &start, cp)
			}
		}
	}
	if start >= 0 {
		end_run(&ranges, &start, CODE_POINTS)
	}
	return ranges[:]
}

@(private = "file")
regex_is_surrogate :: proc(cp: u32) -> bool {
	return cp >= 0xD800 && cp <= 0xDFFF
}

// `name` as a constant's name: `_` for `.`, and ASCII letters in upper case.
@(private)
regex_const_name :: proc(name: string) -> string {
	b := strings.builder_make()
	for i in 0 ..< len(name) {
		c := name[i]
		switch {
		case c == '.':
			c = '_'
		case c >= 'a' && c <= 'z':
			c -= 'a' - 'A'
		}
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

// Gives `file` a table of each set of `sets` that `exclude` does not name, by
// name, and a `BY_NAME` table.
@(private = "file")
regex_by_name_file :: proc(file: ^Regex_Table_File, sets: ^Regex_Sets, exclude: Maybe(string)) {
	file.by_name = true
	file.ranges = make([dynamic]Regex_Range_Table)
	for name in sorted_keys(sets^) {
		if x, ok := exclude.?; ok && x == name {
			continue
		}
		append(&file.ranges, Regex_Range_Table{name, regex_const_name(name), regex_char_ranges(sets[name])})
	}
}

// Gives `file` a table of the code points of each value in the UCD file `text`,
// by the value's name there, and a `BY_NAME` table.
@(private = "file")
regex_values_file :: proc(file: ^Regex_Table_File, text: string) -> (err: Maybe(string)) {
	sets := make(Regex_Sets)
	regex_sets_add(&sets, text) or_return
	regex_by_name_file(file, &sets, nil)
	return nil
}

// Reading the UCD's files

// A line of a UCD file that associates code points with a value.
@(private)
Regex_Association :: struct {
	first, last: u32,
	value:       string,
}

// The records of a UCD file: each line that doesn't start with `#` and isn't
// blank.
@(private)
regex_ucd_lines :: proc(text: string) -> []string {
	lines := make([dynamic]string)
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "#") || strings.trim_space(line) == "" {
			continue
		}
		append(&lines, line)
	}
	return lines[:]
}

// The associations of every record of `text`.
@(private)
regex_associations :: proc(text: string) -> (out: []Regex_Association, err: Maybe(string)) {
	list := make([dynamic]Regex_Association)
	for line in regex_ucd_lines(text) {
		append(&list, regex_association(line) or_return)
	}
	return list[:], nil
}

// The code points and value of a line matching
// `^\s*([^\s;]+)\s*;\s*([^;#]+)\s*`, the value trimmed.
@(private)
regex_association :: proc(line: string) -> (a: Regex_Association, err: Maybe(string)) {
	data := strings.trim_space(line)
	codepoints, rest, ok := regex_scan_token(data)
	if !ok || !strings.has_prefix(rest, ";") {
		return a, fmt.tprintf("invalid PropList line: '%s'", line)
	}
	rest = rest[1:]
	end := len(rest)
	if i := strings.index_any(rest, ";#"); i >= 0 {
		end = i
	}
	if end == 0 {
		return a, fmt.tprintf("invalid PropList line: '%s'", line)
	}
	a.first, a.last = regex_codepoints(codepoints) or_return
	a.value = strings.trim_space(rest[:end])
	return a, nil
}

// One code point, `XXXX`, or a range of them, `XXXX..YYYY`.
@(private)
regex_codepoints :: proc(s: string) -> (first, last: u32, err: Maybe(string)) {
	if dots := strings.index(s, ".."); dots >= 0 {
		first = regex_codepoint(s[:dots]) or_return
		last = regex_codepoint(s[dots + 2:]) or_return
		if first > last {
			return 0, 0, fmt.tprintf("invalid codepoint range: '%s'", s)
		}
		return first, last, nil
	}
	first = regex_codepoint(s) or_return
	return first, first, nil
}

// A code point in hexadecimal, at most U+10FFFF.
@(private)
regex_codepoint :: proc(s: string) -> (c_: u32, err: Maybe(string)) {
	c_ = code_point(s) or_return
	if c_ > 0x10FFFF {
		return 0, fmt.tprintf("%x is not a valid Unicode codepoint", c_)
	}
	return c_, nil
}

// `\s*([^\s;]+)\s*` at the start of `s`: the token and what follows the
// whitespace after it.
@(private)
regex_scan_token :: proc(s: string) -> (token, rest: string, ok: bool) {
	i := 0
	for i < len(s) && regex_is_space(s[i]) {
		i += 1
	}
	start := i
	for i < len(s) && !regex_is_space(s[i]) && s[i] != ';' {
		i += 1
	}
	if i == start {
		return "", s, false
	}
	token = s[start:i]
	for i < len(s) && regex_is_space(s[i]) {
		i += 1
	}
	return token, s[i:], true
}

// `regex_scan_token` of what follows the `;` that `s` starts with; not ok if it
// starts with something else.
@(private = "file")
regex_scan_next_token :: proc(s: string) -> (token, rest: string, ok: bool) {
	if !strings.has_prefix(s, ";") {
		return "", s, false
	}
	return regex_scan_token(s[1:])
}

@(private = "file")
regex_is_space :: proc(c_: u8) -> bool {
	return c_ == ' ' || c_ == '\t' || c_ == '\n' || c_ == '\r' || c_ == '\v' || c_ == '\f'
}

// The aliases after a PropertyAliases.txt or PropertyValueAliases.txt
// record's names: every match of `\s*([^\s;]+)\s*;?\s*`, that is every run
// of characters other than whitespace and `;`, up to a `#` run when
// `comment` is set.
@(private)
regex_aliases :: proc(s: string, comment: bool) -> []string {
	out := make([dynamic]string)
	i := 0
	for i < len(s) {
		if regex_is_space(s[i]) || s[i] == ';' {
			i += 1
			continue
		}
		start := i
		for i < len(s) && !regex_is_space(s[i]) && s[i] != ';' {
			i += 1
		}
		alias := s[start:i]
		if comment && alias == "#" {
			break
		}
		append(&out, alias)
	}
	return out[:]
}

// A UnicodeData.txt record, as ucd-generate reads it.
@(private)
Regex_Unicode_Data :: struct {
	codepoint:        u32,
	name:             string,
	general_category: string,
	bidi_mirrored:    bool,
}

// Every record of UnicodeData.txt, unexpanded.
@(private)
regex_unicode_data_parse :: proc(text: string) -> (rows: []Regex_Unicode_Data, err: Maybe(string)) {
	list := make([dynamic]Regex_Unicode_Data)
	for line in regex_ucd_lines(text) {
		fields := strings.split(strings.trim_right(line, "\r"), ";", context.temp_allocator)
		if len(fields) != 15 {
			return nil, fmt.tprintf("invalid UnicodeData line: '%s'", line)
		}
		append(
			&list,
			Regex_Unicode_Data {
				codepoint = regex_codepoint(fields[0]) or_return,
				name = fields[1],
				general_category = fields[2],
				bidi_mirrored = fields[9] == "Y",
			},
		)
	}
	return list[:], nil
}

// Whether a UnicodeData.txt name, such as `<Hangul Syllable, First>`, is that
// of a range's end that `word` names.
@(private = "file")
regex_is_range :: proc(name, word: string) -> bool {
	return strings.has_prefix(name, "<") && strings.has_suffix(name, ">") && strings.contains(name, word)
}

// The code points of each general category, by its canonical name, without the
// unassigned ones. A `<.., First>` record and the `<.., Last>` one after it
// stand for the range between them.
@(private)
regex_general_categories :: proc(
	rows: []Regex_Unicode_Data,
	propvals: ^Regex_Property_Values_Map,
) -> (
	bycat: Regex_Sets,
	err: Maybe(string),
) {
	bycat = make(Regex_Sets)
	for i := 0; i < len(rows); i += 1 {
		row := rows[i]
		first, last := row.codepoint, row.codepoint
		if regex_is_range(row.name, "First") && i + 1 < len(rows) && regex_is_range(rows[i + 1].name, "Last") {
			last = rows[i + 1].codepoint
			i += 1
		}
		gc := regex_property_values_canonical(propvals, "gc", row.general_category) or_return
		cp_set_add_range(regex_sets_entry(&bycat, gc), first, last)
	}
	return bycat, nil
}

// A group of "related" general categories and its components' canonical names.
@(private = "file")
Regex_Related :: struct {
	name:       string,
	components: [dynamic]string,
}

@(private = "file")
regex_related_categories :: proc(propvals: ^Regex_Property_Values_Map) -> (out: []Regex_Related, err: Maybe(string)) {
	groups := [?][2]string {
		{"Cased_Letter", "lu ll lt"},
		{"Letter", "lu ll lt lm lo"},
		{"Mark", "mn mc me"},
		{"Number", "nd nl no"},
		{"Punctuation", "pc pd ps pe pi pf po"},
		{"Symbol", "sm sc sk so"},
		{"Separator", "zs zl zp"},
		{"Other", "cc cf cs co cn"},
	}
	list := make([dynamic]Regex_Related)
	for g in groups {
		r := Regex_Related {
			name       = regex_property_values_canonical(propvals, "gc", g[0]) or_return,
			components = make([dynamic]string),
		}
		for c in strings.fields(g[1], context.temp_allocator) {
			append(&r.components, regex_property_values_canonical(propvals, "gc", c) or_return)
		}
		append(&list, r)
	}
	return list[:], nil
}

// The code points of each property of PropList.txt, DerivedCoreProperties.txt
// and emoji/emoji-data.txt, and of `Bidi_Mirrored`, from UnicodeData.txt's
// records as they are, without the characters inside its ranges.
@(private)
regex_properties_parse :: proc(
	ucd: Regex_Ucd,
	rows: []Regex_Unicode_Data,
) -> (
	by_name: Regex_Sets,
	err: Maybe(string),
) {
	by_name = make(Regex_Sets)
	regex_sets_add(&by_name, ucd.prop_list) or_return
	regex_sets_add(&by_name, ucd.derived_core_properties) or_return
	bidi_mirrored := cp_set_make()
	for row in rows {
		if row.bidi_mirrored {
			cp_set_add(&bidi_mirrored, row.codepoint)
		}
	}
	by_name["Bidi_Mirrored"] = bidi_mirrored
	regex_sets_add(&by_name, ucd.emoji_data) or_return
	return by_name, nil
}

// Each character with a simple or common case folding, and each character that
// one folds to, with every character that the folding relates it to and the
// characters those relate to, but itself.
@(private)
regex_case_folding_simple :: proc(text: string) -> (out: []Regex_Case_Folding, err: Maybe(string)) {
	// Each code point's records, in file order.
	Case_Fold :: struct {
		status:  u8,
		mapping: [dynamic]u32,
	}
	by_cp := make(map[u32][dynamic]Case_Fold)
	for line in regex_ucd_lines(text) {
		data := strings.trim_space(line)
		codepoint, rest, ok := regex_scan_token(data)
		status: string
		if ok {
			status, rest, ok = regex_scan_next_token(rest)
		}
		// `\s*([^;]+)\s*;`: the mapping is the text up to the next `;`.
		mapping_end := -1
		if ok && strings.has_prefix(rest, ";") {
			rest = rest[1:]
			mapping_end = strings.index_byte(rest, ';')
		}
		if mapping_end <= 0 {
			return nil, fmt.tprintf("invalid CaseFolding line: '%s'", line)
		}
		fold := Case_Fold {
			mapping = make([dynamic]u32),
		}
		for cp in strings.fields(rest[:mapping_end], context.temp_allocator) {
			append(&fold.mapping, regex_codepoint(cp) or_return)
		}
		c := regex_codepoint(codepoint) or_return
		switch status {
		case "C", "F", "S", "T":
			fold.status = status[0]
		case:
			return nil, fmt.tprintf("unrecognized case status: '%s' (must be one of C, F, S or T)", status)
		}
		if c not_in by_cp {
			by_cp[c] = make([dynamic]Case_Fold)
		}
		append(&by_cp[c], fold)
	}

	table_all := make(map[u32][dynamic]u32)
	relate :: proc(m: ^map[u32][dynamic]u32, a, b: u32) {
		if a not_in m {
			m[a] = make([dynamic]u32)
		}
		append(&m[a], b)
	}
	for cp in sorted_keys(by_cp) {
		// The one simple or common mapping.
		choice: ^Case_Fold
		for &fold in by_cp[cp] {
			if fold.status == 'S' || fold.status == 'C' {
				if choice != nil {
					return nil, fmt.tprintf("found multiple simple case foldings of U+%04X", cp)
				}
				choice = &fold
			}
		}
		if choice == nil {
			continue
		}
		if len(choice.mapping) != 1 {
			return nil, fmt.tprintf(
				"the simple case folding of U+%04X maps to %d code points",
				cp,
				len(choice.mapping),
			)
		}
		a, b := cp, choice.mapping[0]
		relate(&table_all, a, b)
		relate(&table_all, b, a)
	}

	list := make([dynamic]Regex_Case_Folding)
	for k in sorted_keys(table_all) {
		set := make([dynamic]u32)
		for v in table_all[k] {
			append(&set, v)
			for v2 in table_all[v] {
				append(&set, v2)
			}
		}
		slice.sort(set[:])
		folds := make([dynamic]u32)
		for v, i in set {
			if v != k && (i == 0 || set[i - 1] != v) {
				append(&folds, v)
			}
		}
		append(&list, Regex_Case_Folding{k, folds[:]})
	}
	return list[:], nil
}

// Property names and values

// Each property name and alias, normalized (UAX44-LM3), and the property's long
// name.
@(private)
Regex_Property_Names :: map[string]string

@(private)
regex_property_names_build :: proc(text: string) -> (names: Regex_Property_Names, err: Maybe(string)) {
	names = make(Regex_Property_Names)
	for line in regex_ucd_lines(text) {
		// `^\s*([^\s;]+)\s*;\s*([^\s;]+)\s*(?:;(.*))?`.
		data := strings.trim_space(line)
		abbreviation, rest, ok := regex_scan_token(data)
		long: string
		if ok {
			long, rest, ok = regex_scan_next_token(rest)
		}
		if !ok {
			return names, fmt.tprintf("invalid PropertyAliases line: '%s'", line)
		}
		if strings.has_prefix(rest, ";") {
			for alias in regex_aliases(rest[1:], false) {
				names[symbolic_name_normalize(alias)] = long
			}
		}
		names[symbolic_name_normalize(abbreviation)] = long
		names[symbolic_name_normalize(long)] = long
	}
	// UAX#51 defines several Emoji properties that aren't technically part of
	// UCD and don't appear in the property alias file, so we manually add
	// them here.
	for name in ([]string{"Emoji", "Emoji_Presentation", "Emoji_Modifier", "Emoji_Modifier_Base", "Emoji_Component", "Extended_Pictographic"}) {
		names[symbolic_name_normalize(name)] = name
	}
	return names, nil
}

// The long name of the property that `key` names, itself or as an alias.
@(private)
regex_property_names_canonical :: proc(
	names: ^Regex_Property_Names,
	key: string,
) -> (
	name: string,
	err: Maybe(string),
) {
	normalized := symbolic_name_normalize(key, context.temp_allocator)
	if v, found := names[normalized]; found {
		return v, nil
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "unrecognized property: ")
	write_debug_str(&b, normalized)
	return "", strings.to_string(b)
}

// For each property, by long name, each of its values' names and aliases,
// normalized, and the value's long name.
@(private)
Regex_Property_Values_Map :: struct {
	property: ^Regex_Property_Names,
	value:    map[string]map[string]string,
}

@(private)
regex_property_values_build :: proc(
	names: ^Regex_Property_Names,
	text: string,
) -> (
	propvals: Regex_Property_Values_Map,
	err: Maybe(string),
) {
	propvals.property = names
	propvals.value = make(map[string]map[string]string)
	for line in regex_ucd_lines(text) {
		property, abbreviation, long: string
		numeric: Maybe(int)
		aliases: []string
		if strings.has_prefix(line, "ccc;") {
			// `^ccc;\s*([0-9]+)\s*;\s*([^\s;]+)\s*;\s*([^\s;]+)`.
			number, rest, ok := regex_scan_token(strings.trim_space(line)[len("ccc;"):])
			n, n_ok := strconv.parse_int(number, 10)
			if ok {
				abbreviation, rest, ok = regex_scan_next_token(rest)
			}
			if ok {
				long, rest, ok = regex_scan_next_token(rest)
			}
			if !ok || !n_ok || strings.trim_left(number, "0123456789") != "" {
				return propvals, "invalid PropertyValueAliases (ccc) line"
			}
			if n > 255 {
				return propvals, fmt.tprintf(
					"failed to parse ccc number '%s': number too large to fit in target type",
					number,
				)
			}
			property = line[:3]
			numeric = n
		} else {
			// `^\s*([^\s;]+)\s*;\s*([^\s;]+)\s*;\s*([^\s;]+)\s*(?:;(.*))?`.
			data := strings.trim_space(line)
			rest: string
			ok: bool
			property, rest, ok = regex_scan_token(data)
			if ok {
				abbreviation, rest, ok = regex_scan_next_token(rest)
			}
			if ok {
				long, rest, ok = regex_scan_next_token(rest)
			}
			if !ok {
				return propvals, "invalid PropertyValueAliases line"
			}
			if strings.has_prefix(rest, ";") {
				aliases = regex_aliases(rest[1:], true)
			}
		}

		prop := regex_property_names_canonical(names, property) or_return
		if prop not_in propvals.value {
			propvals.value[prop] = make(map[string]string)
		}
		inner := &propvals.value[prop]
		if n, ok := numeric.?; ok {
			inner[symbolic_name_normalize(fmt.tprint(n))] = long
		}
		for alias in aliases {
			inner[symbolic_name_normalize(alias)] = long
		}
		inner[symbolic_name_normalize(abbreviation)] = long
		inner[symbolic_name_normalize(long)] = long
	}
	// Special case Script_Extensions, which is just a copy of Script.
	scripts, found := propvals.value["Script"]
	if !found {
		return propvals, "PropertyValueAliases.txt has no Script values"
	}
	script_extensions := make(map[string]string)
	for k, v in scripts {
		script_extensions[k] = v
	}
	propvals.value["Script_Extensions"] = script_extensions
	return propvals, nil
}

// The long name of `property`'s value `value`.
@(private)
regex_property_values_canonical :: proc(
	propvals: ^Regex_Property_Values_Map,
	property, value: string,
) -> (
	canonical: string,
	err: Maybe(string),
) {
	prop := regex_property_names_canonical(propvals.property, property) or_return
	normalized := symbolic_name_normalize(value, context.temp_allocator)
	if values, found := propvals.value[prop]; found {
		if v, ok := values[normalized]; ok {
			return v, nil
		}
	}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "unrecognized property name/value: (")
	write_debug_str(&b, prop)
	strings.write_string(&b, ", ")
	write_debug_str(&b, normalized)
	strings.write_string(&b, ")")
	return "", strings.to_string(b)
}

// Normalizes a name for loose matching (UAX44-LM3): drops an `is` prefix,
// spaces, `_` and `-` and non-ASCII bytes, and lowercases the rest; `isc` stays
// `isc` (ISO_Comment's abbreviation, not `c`). Returns memory from `allocator`.
@(private)
symbolic_name_normalize :: proc(name: string, allocator := context.allocator) -> string {
	start := 0
	starts_with_is := false
	if len(name) > 2 {
		// Ignore any "is" prefix.
		prefix := name[:2]
		starts_with_is = prefix == "is" || prefix == "IS" || prefix == "iS" || prefix == "Is"
		if starts_with_is {
			start = 2
		}
	}
	b := strings.builder_make(allocator)
	for i in start ..< len(name) {
		c := name[i]
		switch {
		case c == ' ' || c == '_' || c == '-':
			continue
		case c >= 'A' && c <= 'Z':
			strings.write_byte(&b, c + ('a' - 'A'))
		case c <= 0x7F:
			strings.write_byte(&b, c)
		}
	}
	out := strings.to_string(b)
	// Special case: ISO_Comment has a 'isc' abbreviation. Since we generally
	// ignore 'is' prefixes, the 'isc' abbreviation gets caught in the cross
	// fire and ends up creating an alias for 'c' to 'ISO_Comment', but it is
	// actually an alias for the 'Other' general category.
	if starts_with_is && out == "c" {
		return strings.clone("isc", allocator)
	}
	return out
}

// The Odin text

// The name of the table `rust` of module `m` in the package: a name that more
// than one module declares takes its module's name as a prefix, and a reserved
// name a trailing `_`.
@(private)
regex_odin_name :: proc(tables: ^Regex_Tables, m: Regex_Module, rust: string) -> string {
	declared := 0
	for file in tables.files {
		declared += int(regex_file_declares(file, rust))
	}
	name := rust
	if declared > 1 {
		name = strings.concatenate({regex_const_name(regex_modules[m][0]), "_", rust})
	}
	switch name {
	case "NS", "CF", "CG", "CT", "MTL", "CA", "AV", "CM":
		name = strings.concatenate({name, "_"})
	}
	return name
}

// The name of the variable that holds the table `rust` of module `m`: that of
// `regex_odin_name` in snake case, with `_table` where the package has a proc of
// the name.
@(private = "file")
regex_variable_name :: proc(tables: ^Regex_Tables, m: Regex_Module, rust: string) -> string {
	name := strings.to_lower(regex_odin_name(tables, m, rust))
	switch name {
	case "perl_word", "property_values":
		name = strings.concatenate({name, "_table"})
	}
	return name
}

@(private = "file")
regex_file_declares :: proc(file: Regex_Table_File, rust: string) -> bool {
	if file.by_name && rust == "BY_NAME" {
		return true
	}
	for r in file.ranges {
		if r.rust == rust {
			return true
		}
	}
	switch rust {
	case "CASE_FOLDING_SIMPLE":
		return file.case_folding != nil
	case "PROPERTY_NAMES":
		return file.property_names != nil
	case "PROPERTY_VALUES":
		return file.property_values != nil
	}
	return false
}

// The generated files, by path under the collection root.
@(private)
regex_tables_write :: proc(tables: ^Regex_Tables) -> []Output {
	outputs := make([dynamic]Output)
	append(
		&outputs,
		Output{"third_party/regex/syntax_unicode_tables_generated.odin", regex_shared_types_write(tables)},
	)
	for m in Regex_Module {
		path := fmt.aprintf("third_party/regex/syntax_unicode_tables_%s_generated.odin", regex_modules[m][0])
		append(&outputs, Output{path, regex_file_write(tables, m)})
	}
	return outputs[:]
}

// The text of the file that has the types that the modules' tables share.
@(private = "file")
regex_shared_types_write :: proc(tables: ^Regex_Tables) -> string {
	return fmt.aprintf(
		"// Generated by tools/unicode_tables for the tables of regex-syntax 0.8.12's\n" +
		"// src/unicode_tables (Unicode %s): the types they share. Do not edit.\n" +
		"package mln_third_party_regex\n" +
		"\n" +
		"// The characters `first` to `last`, inclusive.\n" +
		"@(private)\n" +
		"Range_Entry :: struct {{\n" +
		"\tfirst, last: rune,\n" +
		"}}\n" +
		"\n" +
		"// A property value's name and its characters: an entry of a module's `BY_NAME`\n" +
		"// table, sorted by name.\n" +
		"@(private)\n" +
		"By_Name_Entry :: struct {{\n" +
		"\tname:   string,\n" +
		"\tranges: []Range_Entry,\n" +
		"}}\n",
		tables.version,
	)
}

@(private = "file")
regex_file_write :: proc(tables: ^Regex_Tables, m: Regex_Module) -> string {
	module, command := regex_modules[m][0], regex_modules[m][1]
	file := &tables.files[m]
	b := strings.builder_make()
	fmt.sbprintf(
		&b,
		"// Generated by tools/unicode_tables from the Unicode Character Database's\n" +
		"// %s, version %s, as\n" +
		"// `%s`\n" +
		"// writes regex-syntax 0.8.12's src/unicode_tables/%s.rs. Do not edit.\n" +
		"package mln_third_party_regex\n",
		regex_sources[m],
		tables.version,
		command,
		module,
	)
	lines: Packed_Lines
	if file.by_name {
		fmt.sbprintf(
			&b,
			"\n" +
			"// Each value's name and characters, sorted by name.\n" +
			"@(private, rodata)\n" +
			"%s := [%d]By_Name_Entry{{\n",
			regex_variable_name(tables, m, "BY_NAME"),
			len(file.ranges),
		)
		for r in file.ranges {
			packed_lines_add(&lines, &b, fmt.tprintf("{{%q, %s}}", r.name, regex_odin_name(tables, m, r.rust)))
		}
		packed_lines_end(&lines, &b)
		strings.write_string(&b, "}\n")
	}
	for r in file.ranges {
		// A table that a `BY_NAME` lists is a constant, as `rodata` can only
		// point at constants; `PERL_WORD` is an array, as its users index it.
		if file.by_name {
			fmt.sbprintf(&b, "\n@(private)\n%s :: []Range_Entry{{", regex_odin_name(tables, m, r.rust))
		} else {
			fmt.sbprintf(
				&b,
				"\n@(private, rodata)\n%s := [%d]Range_Entry{{",
				regex_variable_name(tables, m, r.rust),
				len(r.ranges),
			)
		}
		if len(r.ranges) > 0 {
			strings.write_byte(&b, '\n')
			for cps in r.ranges {
				packed_lines_add(&lines, &b, fmt.tprintf("{{0x%x, 0x%x}}", cps[0], cps[1]))
			}
			packed_lines_end(&lines, &b)
		}
		strings.write_string(&b, "}\n")
	}
	if file.case_folding != nil {
		fmt.sbprintf(
			&b,
			"\n" +
			"// A character and the other characters that simple case folding makes\n" +
			"// equivalent to it, sorted.\n" +
			"@(private)\n" +
			"Case_Folding_Simple_Entry :: struct {{\n" +
			"\tchar:  rune,\n" +
			"\tfolds: []rune,\n" +
			"}}\n" +
			"\n" +
			"@(private, rodata)\n" +
			"%s := [%d]Case_Folding_Simple_Entry{{\n",
			regex_variable_name(tables, m, "CASE_FOLDING_SIMPLE"),
			len(file.case_folding),
		)
		for e in file.case_folding {
			item := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&item, "{{0x%x, {{", e.c)
			for v, i in e.folds {
				fmt.sbprintf(&item, "%s0x%x", ", " if i > 0 else "", v)
			}
			strings.write_string(&item, "}}")
			packed_lines_add(&lines, &b, strings.to_string(item))
		}
		packed_lines_end(&lines, &b)
		strings.write_string(&b, "}\n")
	}
	if file.property_names != nil {
		fmt.sbprintf(
			&b,
			"\n" +
			"// A name and its canonical name.\n" +
			"@(private)\n" +
			"Property_Names_Entry :: struct {{\n" +
			"\tname, canonical: string,\n" +
			"}}\n" +
			"\n" +
			"@(private, rodata)\n" +
			"%s := [%d]Property_Names_Entry{{\n",
			regex_variable_name(tables, m, "PROPERTY_NAMES"),
			len(file.property_names),
		)
		for e in file.property_names {
			packed_lines_add(&lines, &b, fmt.tprintf("{{%q, %q}}", e[0], e[1]))
		}
		packed_lines_end(&lines, &b)
		strings.write_string(&b, "}\n")
	}
	if file.property_values != nil {
		fmt.sbprintf(
			&b,
			"\n" +
			"// A property and its values' names and aliases, each with the value's\n" +
			"// canonical name.\n" +
			"@(private)\n" +
			"Property_Values_Entry :: struct {{\n" +
			"\tproperty: string,\n" +
			"\tvalues:   []Property_Names_Entry,\n" +
			"}}\n" +
			"\n" +
			"@(private, rodata)\n" +
			"%s := [%d]Property_Values_Entry{{\n",
			regex_variable_name(tables, m, "PROPERTY_VALUES"),
			len(file.property_values),
		)
		for e in file.property_values {
			fmt.sbprintf(&b, "\t{{\n\t\t%q,\n\t\t{{\n", e.property)
			for v in e.values {
				fmt.sbprintf(&b, "\t\t\t{{%q, %q}},\n", v[0], v[1])
			}
			strings.write_string(&b, "\t\t},\n\t},\n")
		}
		strings.write_string(&b, "}\n")
	}
	return strings.to_string(b)
}
