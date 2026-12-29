package mln_tools_unicode_tables

import "core:fmt"
import "core:math/bits"
import "core:slice"
import "core:strings"

// The tables of `support` (`support/unicode_tables_generated.odin`): the character properties and full
// case mappings of its text procs, in the forms that `support/unicode.odin` looks them up in. They leave
// out ASCII, which those procs answer without a table.

// The Unicode version of `support`'s tables.
SUPPORT_UNICODE_VERSION :: "17.0.0"

// The texts of the UCD files that `support`'s tables come from.
@(private)
Support_Ucd :: struct {
	readme:                  string,
	unicode_data:            string,
	derived_core_properties: string,
	prop_list:               string,
	special_casing:          string,
}

@(private)
Support_Tables :: struct {
	sets:        [Support_Set]Offset_Runs,
	lowercase:   Bitset,
	uppercase:   Bitset,
	// By a character's low byte: bit 0 is for U+0000 to U+00FF, bit 1 for U+2000
	// to U+20FF. The lookup names the other two characters, U+1680 and U+3000.
	white_space: [256]u8,
	// Of planes 0 and 1. No character of plane 1 has an expansion.
	to_lower:    [2]Case_Table,
	to_upper:    [2]Case_Table,
}

// The sets that are written as distances between their ranges' bounds.
@(private)
Support_Set :: enum {
	Alphabetic,
	Case_Ignorable,
	Default_Ignorable,
	Format,
	Grapheme_Extend,
	Number,
	Titlecase,
	Unassigned,
}

// The name of each set's tables, and what the set holds.
@(private = "file", rodata)
support_sets := [Support_Set][2]string {
	.Alphabetic        = {"alphabetic", "The property Alphabetic"},
	.Case_Ignorable    = {"case_ignorable", "The property Case_Ignorable"},
	.Default_Ignorable = {"default_ignorable", "The property Default_Ignorable_Code_Point"},
	.Format            = {"format", "The general category Cf"},
	.Grapheme_Extend   = {"grapheme_extend", "The property Grapheme_Extend"},
	.Number            = {"number", "The general categories Nd, Nl and No"},
	.Titlecase         = {"titlecase", "The general category Lt"},
	.Unassigned        = {"unassigned", "The general category Cn, up to U+3FFFD"},
}

// The last character of the set `Unassigned`: past it, only a few ranges that
// their reader names are assigned.
@(private = "file")
UNASSIGNED_LAST :: 0x3fffd

// A set of characters as the distances between the bounds of its ranges, from 0
// on. A distance over 255 ends a run; `offsets` holds a 0 for it, so that an
// offset's index says whether it is inside a range.
@(private)
Offset_Runs :: struct {
	runs:    [dynamic]Offset_Run,
	offsets: [dynamic]u8,
}

@(private)
Offset_Run :: struct {
	// The index of the run's first offset.
	first: int,
	// The code point at the run's end.
	bound: u32,
}

// The words of a `Bitset` in one chunk.
@(private)
BITSET_CHUNK :: 16

// A set of characters as a bit per code point, in words of 64 bits and chunks of
// words, each different chunk and word stored once.
@(private)
Bitset :: struct {
	// The index in `chunks` of each chunk, up to the last that isn't empty.
	chunk_map: [dynamic]u8,
	// The index of each word of a chunk: in `words`, or after those in `derived`.
	chunks:    [dynamic][BITSET_CHUNK]u8,
	words:     [dynamic]u64,
	derived:   [dynamic]Derived_Word,
}

// A word that is another one, `words[word]`, changed.
@(private)
Derived_Word :: struct {
	word:      u8,
	count:     u8,
	transform: Word_Transform,
}

// `Rotate` is to the left and `Shift` to the right, each by a word's `count`.
@(private)
Word_Transform :: enum u8 {
	Rotate,
	Invert_And_Rotate,
	Shift,
}

@(private)
Case_Table :: struct {
	ranges:     [dynamic]Case_Range,
	expansions: [dynamic]Case_Expansion,
}

// The characters `first` to `first + length` of a plane, or with `alternate`
// every second one of them, that each map to the character `delta` after it.
@(private)
Case_Range :: struct {
	first:     u16,
	length:    u8,
	alternate: bool,
	delta:     i16,
}

// A character that maps to two or three, padded with 0.
@(private)
Case_Expansion :: struct {
	from: u16,
	to:   [3]u16,
}

// What characters map to, padded with 0.
@(private = "file")
Case_Map :: map[u32][3]u32

// The text of `support/unicode_tables_generated.odin`. Returns memory from
// `context.allocator`; error text is in temp memory.
@(private)
support_tables :: proc(ucd: Support_Ucd) -> (out: string, err: Maybe(string)) {
	tables := support_tables_build(ucd) or_return
	return support_tables_write(&tables), nil
}

@(private)
support_tables_build :: proc(ucd: Support_Ucd) -> (tables: Support_Tables, err: Maybe(string)) {
	owner :: "support's"
	version :: SUPPORT_UNICODE_VERSION
	readme_version(ucd.readme, version, owner) or_return
	ucd_version(ucd.derived_core_properties, "DerivedCoreProperties", version, owner) or_return
	ucd_version(ucd.prop_list, "PropList", version, owner) or_return
	ucd_version(ucd.special_casing, "SpecialCasing", version, owner) or_return

	sets: [Support_Set]Code_Point_Set
	for &set in sets {
		set = cp_set_make()
	}
	to_lower, to_upper: Case_Map
	unicode_data_read(ucd.unicode_data, &sets, &to_lower, &to_upper) or_return
	special_casing_read(ucd.special_casing, &to_lower, &to_upper) or_return

	lowercase, uppercase, white_space := cp_set_make(), cp_set_make(), cp_set_make()
	property_read(ucd.derived_core_properties, "Alphabetic", &sets[.Alphabetic]) or_return
	property_read(ucd.derived_core_properties, "Case_Ignorable", &sets[.Case_Ignorable]) or_return
	property_read(ucd.derived_core_properties, "Default_Ignorable_Code_Point", &sets[.Default_Ignorable]) or_return
	property_read(ucd.derived_core_properties, "Grapheme_Extend", &sets[.Grapheme_Extend]) or_return
	property_read(ucd.derived_core_properties, "Lowercase", &lowercase) or_return
	property_read(ucd.derived_core_properties, "Uppercase", &uppercase) or_return
	property_read(ucd.prop_list, "White_Space", &white_space) or_return

	for set, name in sets {
		tables.sets[name] = offset_runs_make(set)
	}
	tables.lowercase = bitset_make(lowercase) or_return
	tables.uppercase = bitset_make(uppercase) or_return
	tables.white_space = white_space_map_make(white_space) or_return
	tables.to_lower = case_tables_make(to_lower) or_return
	tables.to_upper = case_tables_make(to_upper) or_return
	return tables, nil
}

// Adds the characters of the general categories in `sets` to them, and the
// mappings to one character to `to_lower` and `to_upper`.
@(private = "file")
unicode_data_read :: proc(
	text: string,
	sets: ^[Support_Set]Code_Point_Set,
	to_lower, to_upper: ^Case_Map,
) -> (
	err: Maybe(string),
) {
	cp_set_add_range(&sets[.Unassigned], 0, UNASSIGNED_LAST)
	rows := ucd_rows(text)
	for fields in ucd_rows_next(&rows) {
		if len(fields) != 15 {
			return fmt.tprintf("UnicodeData.txt's row %s doesn't have 15 fields", debug_fields(fields))
		}
		first := code_point(fields[0]) or_return
		last := first
		category := fields[2]
		if fields[12] != "" {
			to_upper[first] = {code_point(fields[12]) or_return, 0, 0}
		}
		if fields[13] != "" {
			to_lower[first] = {code_point(fields[13]) or_return, 0, 0}
		}
		if strings.has_suffix(fields[1], ", First>") {
			end, ok := ucd_rows_next(&rows)
			if !ok || len(end) < 2 || !strings.has_suffix(end[1], ", Last>") {
				return fmt.tprintf("no row ends the range that starts at U+%04X", first)
			}
			last = code_point(end[0]) or_return
		}
		switch category {
		case "Cf":
			cp_set_add_range(&sets[.Format], first, last)
		case "Lt":
			cp_set_add_range(&sets[.Titlecase], first, last)
		case "Nd", "Nl", "No":
			cp_set_add_range(&sets[.Number], first, last)
		}
		for c in first ..= last {
			cp_set_remove(&sets[.Unassigned], c)
		}
	}
	return nil
}

// Puts the mappings that hold in every language and context over the ones to
// one character.
@(private = "file")
special_casing_read :: proc(text: string, to_lower, to_upper: ^Case_Map) -> (err: Maybe(string)) {
	characters :: proc(field: string) -> (to: [3]u32, err: Maybe(string)) {
		rest := field
		for i := 0; rest != ""; i += 1 {
			if i == len(to) {
				return to, fmt.tprintf("SpecialCasing.txt's mapping %s has more than three characters", field)
			}
			c, _, after := strings.partition(rest, " ")
			to[i] = code_point(c) or_return
			rest = after
		}
		return to, nil
	}

	rows := ucd_rows(text)
	for fields in ucd_rows_next(&rows) {
		// A row ends in a semicolon; before the last one stands a condition, if any.
		if len(fields) == 6 {
			continue
		}
		if len(fields) != 5 {
			return fmt.tprintf("SpecialCasing.txt's row %s doesn't have 4 or 5 fields", debug_fields(fields))
		}
		c := code_point(fields[0]) or_return
		to_lower[c] = characters(fields[1]) or_return
		to_upper[c] = characters(fields[3]) or_return
	}
	return nil
}

// Adds the characters that a UCD file gives the property `name` to `set`.
@(private = "file")
property_read :: proc(text, name: string, set: ^Code_Point_Set) -> (err: Maybe(string)) {
	found := false
	rows := ucd_rows(text)
	for fields in ucd_rows_next(&rows) {
		if len(fields) != 2 || fields[1] != name {
			continue
		}
		first, dots, last := strings.partition(fields[0], "..")
		cp_set_add_range(set, code_point(first) or_return, code_point(last if dots != "" else first) or_return)
		found = true
	}
	if !found {
		return fmt.tprintf("no character has the property %s", name)
	}
	return nil
}

@(private = "file")
cp_set_remove :: proc(s: ^Code_Point_Set, cp: u32) {
	s.bits[cp / 64] &~= 1 << (cp % 64)
}

// A copy of `set` without ASCII.
@(private = "file")
cp_set_without_ascii :: proc(set: Code_Point_Set) -> Code_Point_Set {
	out := cp_set_clone(set)
	out.bits[0], out.bits[1] = 0, 0
	return out
}

@(private)
offset_runs_make :: proc(set: Code_Point_Set) -> (out: Offset_Runs) {
	bounds := make([dynamic]u32)
	last: u32
	for range in regex_char_ranges(cp_set_without_ascii(set)) {
		last = range[1] + 1
		append(&bounds, range[0], last)
	}
	// Ends the last run past every character.
	append(&bounds, last + CODE_POINTS)

	first := 0
	previous: u32
	for bound in bounds {
		offset := bound - previous
		previous = bound
		if offset <= u32(max(u8)) {
			append(&out.offsets, u8(offset))
			continue
		}
		append(&out.offsets, 0)
		append(&out.runs, Offset_Run{first, bound})
		first = len(out.offsets)
	}
	return out
}

@(private)
bitset_make :: proc(set: Code_Point_Set) -> (out: Bitset, err: Maybe(string)) {
	all := cp_set_without_ascii(set).bits
	used := len(all)
	for used > 0 && all[used - 1] == 0 {
		used -= 1
	}
	// Whole chunks, and at least one empty word.
	words := all[:(used / BITSET_CHUNK + 1) * BITSET_CHUNK]

	distinct_words := slice.clone(words)
	slice.sort(distinct_words)
	distinct_words = slice.unique(distinct_words)
	if len(distinct_words) > int(max(u8)) + 1 {
		return out, fmt.tprintf("a bitset has %d different words", len(distinct_words))
	}

	// By each word, those that a transform makes from it.
	Source :: struct {
		index:     int,
		count:     u8,
		transform: Word_Transform,
	}
	made := make([][dynamic]Source, len(distinct_words))
	for word, i in distinct_words {
		for from, j in distinct_words {
			if i == j {
				continue
			}
			if transform, count, ok := word_transform(from, word); ok {
				append(&made[j], Source{i, count, transform})
			}
		}
	}

	// Stores the empty word first, then again and again the word that makes the
	// most others that have no place yet; the larger one if two make as many.
	// A word that is made has the place -1, -2, ... until `words` is complete.
	places := make([]Maybe(int), len(distinct_words))
	for {
		best, best_count := -1, -1
		for others, j in made {
			if len(others) == 0 || places[j] != nil {
				continue
			}
			count := 0
			for other in others {
				if places[other.index] == nil {
					count += 1
				}
			}
			if count >= best_count {
				best, best_count = j, count
			}
			if distinct_words[j] == 0 {
				break
			}
		}
		if best < 0 {
			break
		}
		places[best] = len(out.words)
		for other in made[best] {
			if places[other.index] != nil {
				continue
			}
			append(&out.derived, Derived_Word{u8(len(out.words)), other.count, other.transform})
			places[other.index] = -len(out.derived)
		}
		append(&out.words, distinct_words[best])
	}
	for word, i in distinct_words {
		if places[i] == nil {
			places[i] = len(out.words)
			append(&out.words, word)
		}
	}

	chunks := make([][BITSET_CHUNK]u8, len(words) / BITSET_CHUNK)
	for word, i in words {
		at, _ := slice.binary_search(distinct_words, word)
		place := places[at].?
		if place < 0 {
			place = len(out.words) - 1 - place
		}
		chunks[i / BITSET_CHUNK][i % BITSET_CHUNK] = u8(place)
	}
	distinct_chunks := slice.clone(chunks)
	slice.sort_by(distinct_chunks, chunk_less)
	append(&out.chunks, ..slice.unique(distinct_chunks))
	if len(out.chunks) > int(max(u8)) + 1 {
		return out, fmt.tprintf("a bitset has %d different chunks", len(out.chunks))
	}
	for &chunk in chunks {
		for &other, i in out.chunks {
			if other == chunk {
				append(&out.chunk_map, u8(i))
			}
		}
	}
	return out, nil
}

// The transform that makes `to` from `from`, if one does.
@(private = "file")
word_transform :: proc(from, to: u64) -> (transform: Word_Transform, count: u8, ok: bool) {
	for n in 1 ..< 64 {
		if bits.rotate_left64(from, n) == to {
			return .Rotate, u8(n), true
		}
	}
	for n in 0 ..< 64 {
		if bits.rotate_left64(~from, n) == to {
			return .Invert_And_Rotate, u8(n), true
		}
	}
	for n in 1 ..< 64 {
		if from >> uint(n) == to {
			return .Shift, u8(n), true
		}
	}
	return
}

@(private = "file")
chunk_less :: proc(a, b: [BITSET_CHUNK]u8) -> bool {
	for x, i in a {
		if x != b[i] {
			return x < b[i]
		}
	}
	return false
}

// The map of `Support_Tables.white_space`. Fails if the lookup would miss a
// character.
@(private)
white_space_map_make :: proc(set: Code_Point_Set) -> (out: [256]u8, err: Maybe(string)) {
	for range in regex_char_ranges(cp_set_without_ascii(set)) {
		for c in range[0] ..= range[1] {
			switch c {
			case 0 ..= 0xff:
				out[c] |= 1
			case 0x2000 ..= 0x20ff:
				out[c & 0xff] |= 2
			case 0x1680, 0x3000:
			case:
				return out, fmt.tprintf("support's lookup of white space doesn't know U+%04X", c)
			}
		}
	}
	return out, nil
}

@(private)
case_tables_make :: proc(mappings: map[u32][3]u32) -> (out: [2]Case_Table, err: Maybe(string)) {
	for c in sorted_keys(mappings) {
		to := mappings[c]
		if c < 0x80 || to == {c, 0, 0} {
			continue
		}
		plane := c >> 16
		if plane >= len(out) || to[0] >> 16 != plane || to[1] != 0 && plane != 0 || max(to[1], to[2]) > 0xffff {
			return out, fmt.tprintf("support's case tables have no place for the mapping of U+%04X", c)
		}
		table := &out[plane]
		from := u16(c)
		if to[1] != 0 {
			append(&table.expansions, Case_Expansion{from, {u16(to[0]), u16(to[1]), u16(to[2])}})
			continue
		}
		delta := i16(u16(to[0]) - from) // Wraps, as the lookup's sum does.
		if len(table.ranges) > 0 {
			range := &table.ranges[len(table.ranges) - 1]
			step := from - (range.first + u16(range.length))
			length := from - range.first
			// The second character of a range says whether it alternates.
			fits := step == (2 if range.alternate else 1) || range.length == 0 && step == 2
			if delta == range.delta && fits && length <= u16(max(u8)) {
				range.alternate = step == 2
				range.length = u8(length)
				continue
			}
		}
		append(&table.ranges, Case_Range{first = from, delta = delta})
	}
	return out, nil
}

@(private = "file")
support_tables_write :: proc(tables: ^Support_Tables) -> string {
	b := strings.builder_make()
	fmt.sbprintf(
		&b,
		"// Generated by tools/unicode_tables from the Unicode Character Database's UnicodeData.txt,\n" +
		"// DerivedCoreProperties.txt, PropList.txt and SpecialCasing.txt, version %s. Do not edit.\n" +
		"package mln_support\n",
		SUPPORT_UNICODE_VERSION,
	)
	for &set, name in tables.sets {
		variable := support_sets[name][0]
		fmt.sbprintf(&b, "\n// %s, for `offset_runs_contain`.\n", support_sets[name][1])
		table_write(&b, fmt.tprintf("%s_runs", variable), "u32", set.runs[:], proc(run: Offset_Run) -> string {
			return fmt.tprintf("%d << 21 | %d", run.first, run.bound)
		})
		table_write(&b, fmt.tprintf("%s_offsets", variable), "u8", set.offsets[:], number_text)
	}
	bitset_write(&b, "lowercase", "The property Lowercase", &tables.lowercase)
	bitset_write(&b, "uppercase", "The property Uppercase", &tables.uppercase)
	strings.write_string(
		&b,
		"\n// The property White_Space, by a character's low byte: bit 0 is for U+0000 to\n" +
		"// U+00FF, bit 1 for U+2000 to U+20FF. U+1680 and U+3000 have it too.\n",
	)
	table_write(&b, "white_space_map", "u8", tables.white_space[:], number_text)
	case_tables_write(&b, "lowercase", &tables.to_lower)
	case_tables_write(&b, "uppercase", &tables.to_upper)
	return strings.to_string(b)
}

@(private = "file")
bitset_write :: proc(b: ^strings.Builder, name, doc: string, set: ^Bitset) {
	fmt.sbprintf(b, "\n// %s, for `bitset_contains`.\n", doc)
	table_write(b, fmt.tprintf("%s_chunk_map", name), "u8", set.chunk_map[:], number_text)
	table_write(b, fmt.tprintf("%s_chunks", name), "[16]u8", set.chunks[:], proc(chunk: [BITSET_CHUNK]u8) -> string {
		text := strings.builder_make(context.temp_allocator)
		for word, i in chunk {
			fmt.sbprintf(&text, "%s%d", "{" if i == 0 else ", ", word)
		}
		strings.write_byte(&text, '}')
		return strings.to_string(text)
	})
	table_write(b, fmt.tprintf("%s_words", name), "u64", set.words[:], proc(word: u64) -> string {
		return fmt.tprintf("0x%016x", word)
	})
	table_write(b, fmt.tprintf("%s_derived", name), "Derived_Word", set.derived[:], proc(d: Derived_Word) -> string {
		return fmt.tprintf("{{%d, %d, .%v}}", d.word, d.count, d.transform)
	})
}

@(private = "file")
case_tables_write :: proc(b: ^strings.Builder, name: string, planes: ^[2]Case_Table) {
	fmt.sbprintf(b, "\n// The %s mappings, for `case_map`.\n", name)
	for &table, plane in planes {
		table_write(
			b,
			fmt.tprintf("%s_ranges_plane_%d", name, plane),
			"Case_Range",
			table.ranges[:],
			proc(range: Case_Range) -> string {
				return fmt.tprintf("{{0x%04x, %d, %v, %d}}", range.first, range.length, range.alternate, range.delta)
			},
		)
	}
	table_write(
		b,
		fmt.tprintf("%s_expansions", name),
		"Case_Expansion",
		planes[0].expansions[:],
		proc(expansion: Case_Expansion) -> string {
			to := expansion.to
			return fmt.tprintf("{{0x%04x, {{0x%04x, 0x%04x, 0x%04x}}}}", expansion.from, to[0], to[1], to[2])
		},
	)
}

@(private = "file")
number_text :: proc(n: u8) -> string {
	return fmt.tprintf("%d", n)
}

// Writes a table of `support` whose items have the texts that `text` gives.
@(private = "file")
table_write :: proc(b: ^strings.Builder, name, type: string, items: []$T, text: proc(item: T) -> string) {
	fmt.sbprintf(b, "@(private, rodata)\n%s := [%d]%s {{\n", name, len(items), type)
	lines: Packed_Lines
	for item in items {
		packed_lines_add(&lines, b, text(item))
	}
	packed_lines_end(&lines, b)
	strings.write_string(b, "}\n")
}
