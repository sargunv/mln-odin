/*
Package mln_tools_unicode_tables is a program that writes, from the Unicode Character Database, the
tables that the engine, `support` and the third-party packages for Unicode read.

	unicode_tables [--check] [--collection <odin dir>] --ucd <ucd dir>

<ucd dir> holds one directory per Unicode version, each with that version's UCD files as
https://www.unicode.org/Public/<version>/ucd/ serves them (`fetch_ucd.sh <ucd dir>` downloads
them):

	16.0.0/  ArabicShaping.txt UnicodeData.txt BidiMirroring.txt BidiBrackets.txt ReadMe.txt
	         DerivedAge.txt CaseFolding.txt PropList.txt DerivedCoreProperties.txt
	         PropertyAliases.txt PropertyValueAliases.txt Scripts.txt ScriptExtensions.txt
	         emoji/emoji-data.txt auxiliary/GraphemeBreakProperty.txt
	         auxiliary/WordBreakProperty.txt auxiliary/SentenceBreakProperty.txt
	15.0.0/  LineBreak.txt
	17.0.0/  UnicodeData.txt DerivedCoreProperties.txt PropList.txt SpecialCasing.txt ReadMe.txt
	18.0.0/  UnicodeData.txt ReadMe.txt DerivedCoreProperties.txt emoji/emoji-data.txt
	         auxiliary/GraphemeBreakProperty.txt

and it writes, under the collection root <odin dir> (default: the `odin` directory this tool was compiled from):

	engine/text_arabic_tables_generated.odin
	engine/text_bidi_mirroring_generated.odin
	third_party/unicode_bidi/char_data_tables_generated.odin   (as unicode-bidi 0.3.18's)
	third_party/unicode_linebreak/tables_generated.odin        (as unicode-linebreak 0.1.5's)
	third_party/unicode_properties/tables_generated.odin       (as unicode-properties 0.1.5's)
	third_party/unicode_segmentation/tables_generated.odin     (as unicode-segmentation 1.14.0's)
	third_party/regex/syntax_unicode_tables_generated.odin     (the types that the tables of the next share)
	third_party/regex/syntax_unicode_tables_<module>_generated.odin
	                                                           (as regex-syntax 0.8.12's, for each module that
	                                                           regex compiles)
	support/unicode_tables_generated.odin                      (what support/unicode.odin looks up; the tool imports
	                                                           `support`, so it doesn't compile without this file)

Each table has a pinned Unicode version. The engine's and unicode-bidi's are at 16.0.0, so that the
characters unicode-bidi resolves as right to left and the ones that the engine mirrors and shapes
come from one version; regex-syntax's also at 16.0.0; unicode-linebreak's at 15.0.0;
unicode-properties' at 18.0.0, harfrust's, as unicode-segmentation's; `support`'s at 17.0.0. The tool
rejects files of another version. The engine's tables store UTF-16 code units, so every character in
them must be in the BMP.

Output is deterministic; the tool rewrites only the files whose text changed. With --check it writes
nothing and fails, naming each file, when any is out of date.
*/
package mln_tools_unicode_tables

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"

import "mln:support"

// The Unicode version of unicode-bidi's tables, and of the engine's, which must
// match them.
UNICODE_BIDI_VERSION :: "16.0.0"
// The Unicode version of unicode-linebreak's tables.
UNICODE_LINEBREAK_VERSION :: "15.0.0"
// The Unicode version of unicode-properties' tables.
UNICODE_PROPERTIES_VERSION :: "18.0.0"
// The Unicode version of unicode-segmentation's tables.
UNICODE_SEGMENTATION_VERSION :: "18.0.0"

@(private = "file")
USAGE :: `usage: unicode_tables [--check] [--collection <odin dir>] --ucd <ucd dir>

<ucd dir> holds the UCD files of each Unicode version the tables use, in a
directory named for the version: 16.0.0/ (ArabicShaping.txt, UnicodeData.txt,
BidiMirroring.txt, BidiBrackets.txt, ReadMe.txt and the files of regex-syntax's
tables), 15.0.0/ (LineBreak.txt), 17.0.0/ (UnicodeData.txt,
DerivedCoreProperties.txt, PropList.txt, SpecialCasing.txt, ReadMe.txt) and
18.0.0/ (UnicodeData.txt, ReadMe.txt, DerivedCoreProperties.txt,
emoji/emoji-data.txt, auxiliary/GraphemeBreakProperty.txt);
tools/unicode_tables/fetch_ucd.sh downloads them.`

// The command line.
Options :: struct {
	check:      bool,
	// The collection root that the outputs' paths are relative to.
	collection: string,
	ucd:        string,
}

// A generated file: its path and text.
Output :: struct {
	path: string,
	text: string,
}

main :: proc() {
	// The tool allocates without freeing, as a process that exits does.
	arena: virtual.Arena
	if err := virtual.arena_init_growing(&arena); err != nil {
		fmt.eprintln("unicode_tables: out of memory")
		os.exit(1)
	}
	context.allocator = virtual.arena_allocator(&arena)

	stale: [dynamic]string
	opts, err := parse_args(os.args[1:])
	if err == nil {
		stale, err = run(opts)
	}
	if message, ok := err.?; ok {
		fmt.eprintfln("unicode_tables: %s", message)
		os.exit(1)
	}
	if len(stale) > 0 {
		for path in stale {
			fmt.eprintfln("unicode_tables: %s is out of date; run tools/unicode_tables", path)
		}
		os.exit(1)
	}
}

// Reads the command line (without the program name).
parse_args :: proc(args: []string) -> (opts: Options, err: Maybe(string)) {
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--check":
			opts.check = true
		case "--collection", "--ucd":
			if i + 1 >= len(args) {
				return opts, USAGE
			}
			value := args[i + 1]
			if args[i] == "--collection" {
				opts.collection = value
			} else {
				opts.ucd = value
			}
			i += 1
		case:
			return opts, USAGE
		}
	}
	if opts.ucd == "" {
		return opts, USAGE
	}
	if opts.collection == "" {
		opts.collection = compiled_collection()
	}
	return opts, nil
}

// The collection root this tool was compiled from.
compiled_collection :: proc() -> string {
	dir := strings.trim_right(#directory, "/") // <collection>/tools/unicode_tables
	return os.dir(os.dir(dir))
}

// Generates every output and writes the ones that changed, or with
// `opts.check` returns their paths instead.
run :: proc(opts: Options) -> (stale: [dynamic]string, err: Maybe(string)) {
	stale = make([dynamic]string)
	outputs := generate(opts.ucd, opts.collection) or_return
	for out in outputs {
		existing, read_err := os.read_entire_file_from_path(out.path, context.allocator)
		if read_err == nil && string(existing) == out.text {
			continue
		}
		if opts.check {
			append(&stale, out.path)
			continue
		}
		dir := os.dir(out.path)
		if mkdir_err := os.make_directory_all(dir); mkdir_err != nil && mkdir_err != .Exist {
			return stale, fmt.tprintf("%s: %s", dir, os.error_string(mkdir_err))
		}
		if write_err := os.write_entire_file(out.path, out.text); write_err != nil {
			return stale, fmt.tprintf("%s: %s", out.path, os.error_string(write_err))
		}
	}
	return stale, nil
}

// Every output, from the UCD files under `ucd` (one directory per version),
// with paths under the collection root `collection`.
generate :: proc(ucd, collection: string) -> (outputs: []Output, err: Maybe(string)) {
	list := make([dynamic]Output)
	bidi_dir := join(ucd, UNICODE_BIDI_VERSION)
	linebreak_dir := join(ucd, UNICODE_LINEBREAK_VERSION)
	properties_dir := join(ucd, UNICODE_PROPERTIES_VERSION)
	segmentation_dir := join(ucd, UNICODE_SEGMENTATION_VERSION)

	unicode_data_16 := read(bidi_dir, "UnicodeData.txt") or_return
	arabic_tables := arabic_shaping_table(read(bidi_dir, "ArabicShaping.txt") or_return, unicode_data_16) or_return
	bidi_mirroring := bidi_mirroring_table(read(bidi_dir, "BidiMirroring.txt") or_return) or_return
	bidi_tables := unicode_bidi_tables(
		read(bidi_dir, "ReadMe.txt") or_return,
		unicode_data_16,
		read(bidi_dir, "BidiBrackets.txt") or_return,
	) or_return
	linebreak_tables := unicode_linebreak_tables(read(linebreak_dir, "LineBreak.txt") or_return) or_return
	properties_tables := unicode_properties_tables(
		read(properties_dir, "ReadMe.txt") or_return,
		read(properties_dir, "UnicodeData.txt") or_return,
	) or_return
	segmentation_tables := unicode_segmentation_tables(
		read(segmentation_dir, "auxiliary/GraphemeBreakProperty.txt") or_return,
		read(segmentation_dir, "emoji/emoji-data.txt") or_return,
		read(segmentation_dir, "DerivedCoreProperties.txt") or_return,
	) or_return
	regex_dir := join(ucd, REGEX_SYNTAX_UNICODE_VERSION)
	regex_tables := regex_syntax_tables(read_regex_ucd(regex_dir) or_return) or_return
	support_dir := join(ucd, SUPPORT_UNICODE_VERSION)
	support_text := support_tables(
		{
			readme = read(support_dir, "ReadMe.txt") or_return,
			unicode_data = read(support_dir, "UnicodeData.txt") or_return,
			derived_core_properties = read(support_dir, "DerivedCoreProperties.txt") or_return,
			prop_list = read(support_dir, "PropList.txt") or_return,
			special_casing = read(support_dir, "SpecialCasing.txt") or_return,
		},
	) or_return

	append(&list, Output{join(collection, "engine/text_arabic_tables_generated.odin"), arabic_tables})
	append(&list, Output{join(collection, "engine/text_bidi_mirroring_generated.odin"), bidi_mirroring})
	append(&list, Output{join(collection, "third_party/unicode_bidi/char_data_tables_generated.odin"), bidi_tables})
	append(&list, Output{join(collection, "third_party/unicode_linebreak/tables_generated.odin"), linebreak_tables})
	append(&list, Output{join(collection, "third_party/unicode_properties/tables_generated.odin"), properties_tables})
	append(
		&list,
		Output{join(collection, "third_party/unicode_segmentation/tables_generated.odin"), segmentation_tables},
	)
	for out in regex_tables {
		append(&list, Output{join(collection, out.path), out.text})
	}
	append(&list, Output{join(collection, "support/unicode_tables_generated.odin"), support_text})
	return list[:], nil
}

// The UCD files of regex-syntax's tables, from the directory `dir`.
@(private = "file")
read_regex_ucd :: proc(dir: string) -> (ucd: Regex_Ucd, err: Maybe(string)) {
	ucd.unicode_data = read(dir, "UnicodeData.txt") or_return
	ucd.derived_age = read(dir, "DerivedAge.txt") or_return
	ucd.case_folding = read(dir, "CaseFolding.txt") or_return
	ucd.prop_list = read(dir, "PropList.txt") or_return
	ucd.derived_core_properties = read(dir, "DerivedCoreProperties.txt") or_return
	ucd.emoji_data = read(dir, "emoji/emoji-data.txt") or_return
	ucd.property_aliases = read(dir, "PropertyAliases.txt") or_return
	ucd.property_value_aliases = read(dir, "PropertyValueAliases.txt") or_return
	ucd.scripts = read(dir, "Scripts.txt") or_return
	ucd.script_extensions = read(dir, "ScriptExtensions.txt") or_return
	ucd.grapheme_break = read(dir, "auxiliary/GraphemeBreakProperty.txt") or_return
	ucd.word_break = read(dir, "auxiliary/WordBreakProperty.txt") or_return
	ucd.sentence_break = read(dir, "auxiliary/SentenceBreakProperty.txt") or_return
	return ucd, nil
}

// The text of the file `name` in `dir`.
@(private = "file")
read :: proc(dir, name: string) -> (text: string, err: Maybe(string)) {
	path := join(dir, name)
	data, read_err := os.read_entire_file_from_path(path, context.allocator)
	if read_err == .Not_Exist {
		return "", fmt.tprintf(
			"%s: %s (tools/unicode_tables/fetch_ucd.sh downloads the UCD files)",
			path,
			os.error_string(read_err),
		)
	}
	if read_err != nil {
		return "", fmt.tprintf("%s: %s", path, os.error_string(read_err))
	}
	return string(data), nil
}

// `a/b`. Returns memory from `context.allocator`.
join :: proc(a, b: string) -> string {
	return strings.concatenate({strings.trim_right(a, "/"), "/", b})
}

// The version that a UCD file's header line names, `# <name>-<version>.txt`,
// if it's `expected`, the version of `owner`'s tables.
ucd_version :: proc(text, name, expected, owner: string) -> (version: string, err: Maybe(string)) {
	prefix := fmt.tprintf("# %s-", name)
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if !strings.has_prefix(line, prefix) || !strings.has_suffix(line, ".txt") {
			continue
		}
		named := line[len(prefix):len(line) - len(".txt")]
		if named != expected {
			return "", fmt.tprintf(
				"%s.txt is of Unicode %s, not %s %s: download Unicode %s's files into the %s directory",
				name,
				named,
				owner,
				expected,
				expected,
				expected,
			)
		}
		return expected, nil
	}
	return "", fmt.tprintf("not a %s.txt", name)
}

// The version that a UCD directory's `ReadMe.txt` names (`... for Version
// 16.0.0 of the Unicode Standard`, `... data files for version 18.0.0 of
// the`), if it's `expected`, the version of `owner`'s tables: the version
// of the directory's files that, as UnicodeData.txt, have no header.
readme_version :: proc(readme, expected, owner: string) -> (version: string, err: Maybe(string)) {
	rest := readme
	for line in strings.split_lines_iterator(&rest) {
		lower := strings.to_lower(line, context.temp_allocator)
		at := strings.index(lower, "version ")
		if at < 0 {
			continue
		}
		words := strings.fields(line[at + len("version "):], context.temp_allocator)
		if len(words) < 3 || words[1] != "of" || words[2] != "the" {
			continue
		}
		if words[0] != expected {
			return "", fmt.tprintf(
				"ReadMe.txt is of Unicode %s, not %s %s: download Unicode %s's files into the %s directory",
				words[0],
				owner,
				expected,
				expected,
				expected,
			)
		}
		return expected, nil
	}
	return "", "ReadMe.txt names no Unicode version"
}

// The fields of each line of a UCD file that holds data, without comments.
Ucd_Rows_Iter :: struct {
	rest:   string,
	fields: [dynamic]string,
}

// A cursor over the rows of `text`. Destroy it with `ucd_rows_destroy`.
ucd_rows :: proc(text: string, allocator := context.allocator) -> Ucd_Rows_Iter {
	return {rest = text, fields = make([dynamic]string, allocator)}
}

// The next row's fields, trimmed. They borrow the text and stay valid until
// the next call.
ucd_rows_next :: proc(it: ^Ucd_Rows_Iter) -> (fields: []string, ok: bool) {
	for line in strings.split_lines_iterator(&it.rest) {
		data := line
		if hash := strings.index_byte(line, '#'); hash >= 0 {
			data = line[:hash]
		}
		data = strings.trim_space(data)
		if data == "" {
			continue
		}
		clear(&it.fields)
		// Every field, a trailing empty one included (split_iterator drops it).
		rest := data
		for {
			semicolon := strings.index_byte(rest, ';')
			if semicolon < 0 {
				append(&it.fields, strings.trim_space(rest))
				break
			}
			append(&it.fields, strings.trim_space(rest[:semicolon]))
			rest = rest[semicolon + 1:]
		}
		return it.fields[:], true
	}
	return nil, false
}

ucd_rows_destroy :: proc(it: ^Ucd_Rows_Iter) {
	delete(it.fields)
	it^ = {}
}

// The keys of `m`, sorted. Returns memory from `context.allocator`.
@(private)
sorted_keys :: proc(m: map[$K]$V) -> []K {
	keys, _ := slice.map_keys(m)
	slice.sort(keys)
	return keys
}

// A code point that a UCD file writes in hexadecimal.
code_point :: proc(field: string) -> (c_: u32, err: Maybe(string)) {
	value, ok := support.parse_int_radix(u32, field, 16)
	if !ok {
		return 0, not_a_code_point(field)
	}
	return value, nil
}

@(private = "file")
not_a_code_point :: proc(field: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	write_debug_str(&b, field)
	strings.write_string(&b, " isn't a code point")
	return strings.to_string(b)
}

// The character as the engine's tables store it.
bmp :: proc(c_: u32) -> (unit: u16, err: Maybe(string)) {
	if c_ > u32(max(u16)) {
		return 0, fmt.tprintf("U+%04X is outside the BMP", c_)
	}
	return u16(c_), nil
}

// Writes `s` in quotes, with `"`, `\` and control characters escaped, and all
// others as they are: enough for the UCD's ASCII fields.
write_debug_str :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for r in s {
		switch r {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\r':
			strings.write_string(b, `\r`)
		case '\t':
			strings.write_string(b, `\t`)
		case 0 ..= 0x1f, 0x7f:
			fmt.sbprintf(b, `\u{{%x}}`, u32(r))
		case:
			strings.write_rune(b, r)
		}
	}
	strings.write_byte(b, '"')
}

// A row's fields as `["0628", "BEH", "D"]`, in temp memory.
debug_fields :: proc(fields: []string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '[')
	for field, i in fields {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		write_debug_str(&b, field)
	}
	strings.write_byte(&b, ']')
	return strings.to_string(b)
}

// A name in camel case (`CombiningMark`, `HangulLJamo`, `AL`) as an Odin type
// or enum member: words split at case changes, acronym runs kept
// (`Combining_Mark`, `Hangul_L_Jamo`, `AL`). Returns memory from `allocator`.
ada_case :: proc(name: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	upper :: proc(c_: u8) -> bool {return c_ >= 'A' && c_ <= 'Z'}
	lower :: proc(c_: u8) -> bool {return c_ >= 'a' && c_ <= 'z' || c_ >= '0' && c_ <= '9'}
	for i in 0 ..< len(name) {
		c := name[i]
		if i > 0 && upper(c) {
			prev := name[i - 1]
			next_lower := i + 1 < len(name) && lower(name[i + 1])
			if lower(prev) || (upper(prev) && next_lower) {
				strings.write_byte(&b, '_')
			}
		}
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

// The name of a table's entry type: `letter_forms` gives `Letter_Forms`.
// Returns memory from `allocator`.
ada_case_of_snake :: proc(name: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	start_of_word := true
	for i in 0 ..< len(name) {
		c := name[i]
		switch {
		case c == '_':
			start_of_word = true
		case start_of_word:
			start_of_word = false
			c -= 'a' - 'A'
		}
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}
