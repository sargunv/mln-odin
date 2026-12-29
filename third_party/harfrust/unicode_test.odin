#+test
#+private file
package mln_third_party_harfrust

// The tests of the Unicode properties and of algs.odin that harfrust has, and
// golden tests: of both and of the normalizer against testdata/unicode-02/, and
// of the Unicode tables against testdata/unicode-01/ (each has a README.md).

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// ---- harfrust's tests of the properties ----

@(test)
port__unicode__tests__telugu_length_marks_reorder_before_virama :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, u32_modified_combining_class(0x0C55), 4)
	testing.expect_value(t, u32_modified_combining_class(0x0C56), 5)
	testing.expect_value(t, u32_modified_combining_class(0x0C4D), 9)
	testing.expect_value(t, combining_class_for(0x0C55), 84)
	testing.expect_value(t, combining_class_for(0x0C56), 91)
}

@(test)
port__unicode__tests__unicode_18_scripts :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		first, last: u32,
		script:      Script,
		category:    General_Category,
	}
	cases := [?]Case {
		{0x125A8, 0x1264B, SCRIPT_PROTO_CUNEIFORM, GENERAL_CATEGORY_LETTER_NUMBER},
		{0x18E00, 0x19191, SCRIPT_JURCHEN, GENERAL_CATEGORY_OTHER_LETTER},
		{0x191A0, 0x191D2, SCRIPT_JURCHEN, GENERAL_CATEGORY_OTHER_LETTER},
		{0x3D000, 0x3FC3F, SCRIPT_SEAL, GENERAL_CATEGORY_OTHER_LETTER},
	}
	for want in cases {
		for cp in want.first ..= want.last {
			testing.expectf(t, script_for(cp) == want.script, "U+%04X", cp)
			testing.expectf(t, general_category_for(cp) == want.category, "U+%04X", cp)
			testing.expectf(t, combining_class_for(cp) == 0, "U+%04X", cp)
		}
	}
}

@(test)
port__unicode__tests__general_category_ranges :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(
		t,
		!general_category_in_range_inclusive(
			GENERAL_CATEGORY_CONTROL,
			GENERAL_CATEGORY_FORMAT,
			GENERAL_CATEGORY_NON_SPACING_MARK,
		),
	)
	testing.expect(
		t,
		general_category_in_range_inclusive(
			GENERAL_CATEGORY_LOWERCASE_LETTER,
			GENERAL_CATEGORY_LOWERCASE_LETTER,
			GENERAL_CATEGORY_UPPERCASE_LETTER,
		),
	)
	testing.expect(
		t,
		general_category_in_range_inclusive(
			GENERAL_CATEGORY_UPPERCASE_LETTER,
			GENERAL_CATEGORY_LOWERCASE_LETTER,
			GENERAL_CATEGORY_UPPERCASE_LETTER,
		),
	)
	testing.expect(
		t,
		!general_category_in_range_inclusive(
			GENERAL_CATEGORY_SPACING_MARK,
			GENERAL_CATEGORY_LOWERCASE_LETTER,
			GENERAL_CATEGORY_UPPERCASE_LETTER,
		),
	)
}

// ---- harfrust's tests of algs.odin ----

@(test)
port__algs__tests__heap_sort_matches_std_sort :: proc(t: ^testing.T) {
	testkit.begin(t)
	for len_ in u32(0) ..< 200 {
		items := make([]u32, int(len_), context.temp_allocator)
		for &item, i in items {
			item = (u32(i) * 173 + 31) % 37
		}
		expected := slice.clone(items, context.temp_allocator)
		support.sort_unstable(expected)
		sort_unstable_by(items, proc(a, b: u32) -> slice.Ordering {return slice.cmp(a, b)})
		testing.expectf(t, slice.equal(items, expected), "%v != %v", items, expected)
	}
}

@(test)
port__algs__tests__insertion_sort_is_stable :: proc(t: ^testing.T) {
	testkit.begin(t)
	for len_ in u32(0) ..< 64 {
		items := make([][2]u32, int(len_), context.temp_allocator)
		for &item, i in items {
			item = {(u32(i) * 7 + 3) % 5, u32(i)}
		}
		expected := slice.clone(items, context.temp_allocator)
		slice.sort_by_key(expected, proc(item: [2]u32) -> u32 {return item[0]})
		stable_sort_by(items, proc(a, b: [2]u32) -> slice.Ordering {return slice.cmp(a[0], b[0])})
		testing.expectf(t, slice.equal(items, expected), "%v != %v", items, expected)
	}
}

// ---- The golden tests (testdata/unicode-02/README.md) ----

// The rows of a golden file, each of `columns` fields. In the temp allocator.
golden_rows :: proc(t: ^testing.T, name: string, columns: int, dir := "unicode-02") -> [][]string {
	path := testkit.package_file(strings.concatenate({"testdata/", dir, "/", name}, context.temp_allocator))
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err))
		return nil
	}
	rows := make([dynamic][]string, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}
		row := strings.split(line, "\t", context.temp_allocator)
		if testing.expectf(t, len(row) == columns, "%s: %d fields in %v", name, len(row), row) {
			append(&rows, row)
		}
	}
	testing.expectf(t, len(rows) > 0, "%s has no rows", name)
	return rows[:]
}

parse_hex :: proc(t: ^testing.T, text: string) -> u32 {
	value, ok := strconv.parse_u64_of_base(text, 16)
	testing.expectf(t, ok && value <= u64(max(u32)), "hex number %q", text)
	return u32(value)
}

parse_decimal :: proc(t: ^testing.T, text: string) -> u32 {
	value, ok := strconv.parse_u64_of_base(text, 10)
	testing.expectf(t, ok && value <= u64(max(u32)), "number %q", text)
	return u32(value)
}

// A row's input field: numbers separated by spaces.
parse_input :: proc(
	t: ^testing.T,
	text: string,
	$N: int,
	parse: proc(t: ^testing.T, text: string) -> u32,
) -> (
	values: [N]u32,
) {
	fields := strings.fields(text, context.temp_allocator)
	if testing.expectf(t, len(fields) == N, "%d numbers in %q", N, text) {
		for field, i in fields {
			values[i] = parse(t, field)
		}
	}
	return values
}

// What a property says of a code point: a number, or a code point and the
// parts of a decomposition. `NONE` is "-", `HANGUL` "hangul".
Property_Value :: [3]u32

NONE :: max(u32)
HANGUL :: max(u32) - 1

Property :: proc(t: ^testing.T, cp: u32) -> Property_Value

number :: proc(value: u32) -> Property_Value {
	return {value, 0, 0}
}

code_point :: proc(cp: u32, ok: bool) -> Property_Value {
	return {cp if ok else NONE, 0, 0}
}

is_hangul_syllable :: proc(cp: u32) -> bool {
	return 0xAC00 <= cp && cp < 0xAC00 + 11172
}

// The one or two code points that `cp` decomposes to, and what two compose to.
decomposition :: proc(t: ^testing.T, cp: u32) -> Property_Value {
	a, b, ok := decompose_impl(cp)
	decomposed, decomposed_ok := unicode_decompose(cp)
	testing.expectf(t, ok == decomposed_ok, "U+%04X: decompose_impl %v, unicode_decompose %v", cp, ok, decomposed_ok)
	if !ok {
		return {NONE, 0, 0}
	}
	switch d in decomposed {
	case u32:
		testing.expectf(t, d == a && b == 0, "U+%04X: %x and %x, a single %x", cp, a, b, d)
		return {a, 0, 0}
	case Decomposed_Pair:
		testing.expectf(t, d == {a, b}, "U+%04X: %x and %x, a pair %x and %x", cp, a, b, d.a, d.b)
	}
	ab, composed := compose_impl(a, b)
	return {a, b, ab if composed else NONE}
}

property_named :: proc(t: ^testing.T, name: string) -> Property {
	switch name {
	case "general_category":
		return proc(t: ^testing.T, cp: u32) -> Property_Value {return number(u32(general_category_for(cp)))}
	case "combining_class":
		return proc(t: ^testing.T, cp: u32) -> Property_Value {
				class := combining_class_for(cp)
				testing.expectf(t, combining_class_for(cp) == class, "U+%04X", cp)
				return number(u32(class))
			}
	case "modified_combining_class":
		return proc(t: ^testing.T, cp: u32) -> Property_Value {return number(u32(u32_modified_combining_class(cp)))}
	case "mirroring":
		return proc(t: ^testing.T, cp: u32) -> Property_Value {return code_point(mirroring_for(cp))}
	case "space_fallback":
		return proc(t: ^testing.T, cp: u32) -> Property_Value {return number(u32(u32_space_fallback(cp)))}
	case "extended_pictographic":
		return proc(t: ^testing.T, cp: u32) -> Property_Value {
				return number(u32(is_Extended_Pictographic(cp)))
			}
	case "default_ignorable":
		return proc(t: ^testing.T, cp: u32) -> Property_Value {return number(u32(u32_is_default_ignorable(cp)))}
	case "variation_selector":
		return proc(t: ^testing.T, cp: u32) -> Property_Value {return number(u32(u32_is_variation_selector(cp)))}
	case "vertical":
		return proc(t: ^testing.T, cp: u32) -> Property_Value {return code_point(u32_vertical(cp))}
	case "decompose":
		return proc(t: ^testing.T, cp: u32) -> Property_Value {
				return {HANGUL, 0, 0} if is_hangul_syllable(cp) else decomposition(t, cp)
			}
	}
	testing.expectf(t, false, "property %q", name)
	return nil
}

// A golden value of the named property, read back.
parse_property_value :: proc(t: ^testing.T, name: string, text: string) -> Property_Value {
	switch text {
	case "-":
		return {NONE, 0, 0}
	case "hangul":
		return {HANGUL, 0, 0}
	}
	switch name {
	case "mirroring", "vertical":
		return {parse_hex(t, text), 0, 0}
	case "decompose":
		parts := strings.split(text, ":", context.temp_allocator)
		if len(parts) == 1 {
			return {parse_hex(t, parts[0]), 0, 0}
		}
		if testing.expectf(t, len(parts) == 3, "decomposition %q", text) {
			return {
				parse_hex(t, parts[0]),
				parse_hex(t, parts[1]),
				NONE if parts[2] == "-" else parse_hex(t, parts[2]),
			}
		}
		return {}
	}
	return number(parse_decimal(t, text))
}

// Every property of every code point, and of a few values past the last.
@(test)
port__unicode__golden_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows := golden_rows(t, "properties.tsv", 3)
	for row, i in rows {
		name := row[0]
		property := property_named(t, name)
		if property == nil {
			return
		}
		want := parse_property_value(t, name, row[2])
		first := parse_hex(t, row[1])
		end := u32(0x11_0010)
		if i + 1 < len(rows) && rows[i + 1][0] == name {
			end = parse_hex(t, rows[i + 1][1])
		}
		for cp in first ..< end {
			if got := property(t, cp); got != want {
				testing.expectf(t, false, "%s of U+%04X: got %x, want %x", name, cp, got, want)
				break
			}
		}
	}
}

FNV_OFFSET :: u64(0xcbf2_9ce4_8422_2325)
FNV_PRIME :: u64(0x0000_0100_0000_01b3)

fnv1a_u32 :: proc(hash_: ^u64, value: u32) {
	value := value
	for _ in 0 ..< 4 {
		hash_^ ~= u64(value & 0xff)
		hash_^ *= FNV_PRIME
		value >>= 8
	}
}

// Compares the pairs `b` ends and what they compose to, `a:ab` for each `a`
// in the oracle's `compose_firsts`, with the row's.
check_composed :: proc(t: ^testing.T, b: u32, want: string) {
	got := strings.builder_make(context.temp_allocator)
	firsts := [?][2]u32{{0, 0x3400}, {0x1_1000, 0x1_2000}, {0x1_6000, 0x1_7000}}
	for range in firsts {
		for a in range[0] ..< range[1] {
			if ab, ok := compose_impl(a, b); ok {
				if strings.builder_len(got) > 0 {
					strings.write_byte(&got, ' ')
				}
				fmt.sbprintf(&got, "%x:%x", a, ab)
			}
		}
	}
	testing.expectf(
		t,
		strings.to_string(got) == want,
		"compose with %x: got %s, want %s",
		b,
		strings.to_string(got),
		want,
	)
}

hangul_compose_hash :: proc(range: [4]u32) -> string {
	hash := FNV_OFFSET
	for a in range[0] ..< range[1] {
		for b in range[2] ..< range[3] {
			ab, ok := compose_impl(a, b)
			fnv1a_u32(&hash, ab if ok else 0)
		}
	}
	return fmt.tprintf("%016x", hash)
}

// ---- The golden tests of the tables (testdata/unicode-01/README.md) ----

// The lookups of a golden row, in the order of its fields.
table_lookups :: proc(cp: u32) -> [6]u32 {
	return {
		u32(ucd_gc(int(cp))),
		u32(ucd_ccc(int(cp))),
		u32(ucd_bmg(int(cp))),
		u32(ucd_sc(int(cp))),
		u32(ucd_dm(int(cp))),
		u32(emoji_is_extended_pictographic_u8(int(cp))),
	}
}

// A table's length and the hash of its elements.
table_summary :: proc(values: []$T) -> string {
	hash := FNV_OFFSET
	for value in values {
		when T == Script {
			fnv1a_u32(&hash, u32(transmute(u32be)([4]u8)(font_types.Tag(value))))
		} else when T == u64 {
			fnv1a_u32(&hash, u32(value & 0xFFFF_FFFF))
			fnv1a_u32(&hash, u32(value >> 32))
		} else {
			fnv1a_u32(&hash, u32(value))
		}
	}
	return fmt.tprintf("%d %016x", len(values), hash)
}

// Each table, and what each lookup returns for every code point.
@(test)
port__unicode__ucd_table__golden_tables :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in golden_rows(t, "tables.tsv", 3, "unicode-01") {
		input, want := row[1], row[2]
		got: string
		switch row[0] {
		case "table":
			switch input {
			case "ucd_sc_map":
				got = table_summary(ucd_sc_map[:])
			case "ucd_dm1_p0_map":
				got = table_summary(ucd_dm1_p0_map[:])
			case "ucd_dm1_p2_map":
				got = table_summary(ucd_dm1_p2_map[:])
			case "ucd_dm2_u32_map":
				got = table_summary(ucd_dm2_u32_map[:])
			case "ucd_dm2_u64_map":
				got = table_summary(ucd_dm2_u64_map[:])
			case "emoji_u8":
				got = table_summary(emoji_u8[:])
			}
		case "block":
			first := parse_hex(t, input)
			hashes: [6]u64 = FNV_OFFSET
			for cp in first ..< first + 0x1000 {
				values := table_lookups(cp)
				for value, i in values {
					fnv1a_u32(&hashes[i], value)
				}
				testing.expectf(t, is_Extended_Pictographic(cp) == (values[5] != 0), "U+%04X", cp)
			}
			got = fmt.tprintf(
				"%016x %016x %016x %016x %016x %016x",
				hashes[0],
				hashes[1],
				hashes[2],
				hashes[3],
				hashes[4],
				hashes[5],
			)
		case "values":
			values := table_lookups(parse_hex(t, input))
			got = fmt.tprintf("%x %x %x %x %x %x", values[0], values[1], values[2], values[3], values[4], values[5])
		}
		testing.expectf(t, got == want, "%s %s: got %q, want %q", row[0], input, got, want)
	}
}

// ---- The golden tests of the module (testdata/unicode-02/README.md) ----

// Canonical composition, and the properties of values that are no code point.
@(test)
port__unicode__golden_cases :: proc(t: ^testing.T) {
	testkit.begin(t)
	for row in golden_rows(t, "cases.tsv", 3) {
		input, want := row[1], row[2]
		got: string
		switch row[0] {
		case "past_end":
			fields := strings.fields(input, context.temp_allocator)
			property := property_named(t, fields[0])
			if property == nil {
				return
			}
			value, expected := property(t, parse_hex(t, fields[1])), parse_property_value(t, fields[0], want)
			testing.expectf(t, value == expected, "%s: got %x, want %x", input, value, expected)
			continue
		case "compose":
			check_composed(t, parse_hex(t, input), want)
			continue
		case "compose_pair":
			pair := parse_input(t, input, 2, parse_hex)
			ab, ok := compose_impl(pair[0], pair[1])
			got = fmt.tprintf("%x", ab) if ok else "-"
		case "hangul_compose_lv", "hangul_compose_lvt":
			got = hangul_compose_hash(parse_input(t, input, 4, parse_hex))
		case "hangul_decompose":
			range := parse_input(t, input, 2, parse_hex)
			hash := FNV_OFFSET
			for cp in range[0] ..< range[1] {
				a, b, ok := decompose_impl(cp)
				fnv1a_u32(&hash, a if ok else 0)
				fnv1a_u32(&hash, b if ok else 0)
			}
			got = fmt.tprintf("%016x", hash)
		case "category":
			category := General_Category(parse_decimal(t, input))
			marks := fmt.tprintf(
				"%d %d",
				u8(general_category_is_mark(category)),
				u8(general_category_is_letter(category)),
			)
			// `general_category_flag` is only for the categories below 32.
			flag := fmt.tprintf("%x", general_category_flag(category)) if category < 32 else "-"
			got = fmt.tprintf("%s %s %x", marks, flag, general_category_flag_unsafe(category))
		case "category_range":
			range := parse_input(t, input, 2, parse_decimal)
			start, end := General_Category(range[0]), General_Category(range[1])
			bits: u64
			for x in u8(0) ..< 64 {
				if general_category_in_range_inclusive(General_Category(x), start, end) {
					bits |= 1 << x
				}
			}
			got = fmt.tprintf("%x", bits)
		case "flag", "flag64", "flag_past_end", "encode", "sort", "stable_sort":
			continue // `port__algs__golden_cases`
		case:
			testing.expectf(t, false, "cases.tsv: %s", row[0])
			continue
		}
		testing.expectf(t, got == want, "%s of %s: got %s, want %s", row[0], input, got, want)
	}
}

// An item to sort: its key, and its index before sorting.
Sort_Item :: struct {
	key:   u32,
	index: int,
}

// The sorts' order of equal items, and the bit fields.
@(test)
port__algs__golden_cases :: proc(t: ^testing.T) {
	testkit.begin(t)
	checked := 0
	for row in golden_rows(t, "cases.tsv", 3) {
		input, want := row[1], row[2]
		got: string
		switch row[0] {
		case "flag":
			x := parse_decimal(t, input)
			got = fmt.tprintf("%x %x", rb_flag(x), rb_flag_unsafe(x))
		case "flag64":
			x := parse_decimal(t, input)
			got = fmt.tprintf("%x %x", rb_flag64(x), rb_flag64_unsafe(x))
		case "flag_past_end":
			x := parse_decimal(t, input)
			got = fmt.tprintf("%x %x", rb_flag_unsafe(x), rb_flag64_unsafe(x))
		case "encode":
			xyz := parse_input(t, input, 3, parse_hex)
			v := HB_CODEPOINT_ENCODE3(xyz[0], xyz[1], xyz[2])
			u := HB_CODEPOINT_ENCODE3_11_7_14(xyz[0], xyz[1], xyz[2])
			got = fmt.tprintf(
				"%x %x %x %x %x %x %x %x",
				v,
				HB_CODEPOINT_DECODE3_1(v),
				HB_CODEPOINT_DECODE3_2(v),
				HB_CODEPOINT_DECODE3_3(v),
				u,
				HB_CODEPOINT_DECODE3_11_7_14_1(u),
				HB_CODEPOINT_DECODE3_11_7_14_2(u),
				HB_CODEPOINT_DECODE3_11_7_14_3(u),
			)
		case "sort", "stable_sort":
			items := make([dynamic]Sort_Item, context.temp_allocator)
			for key, index in strings.fields(input, context.temp_allocator) {
				append(&items, Sort_Item{parse_decimal(t, key), index})
			}
			if row[0] == "sort" {
				sort_unstable_by(items[:], proc(a, b: Sort_Item) -> slice.Ordering {return slice.cmp(a.key, b.key)})
			} else {
				stable_sort_by(items[:], proc(a, b: Sort_Item) -> slice.Ordering {return slice.cmp(a.key, b.key)})
			}
			b := strings.builder_make(context.temp_allocator)
			for item, i in items {
				if i > 0 {
					strings.write_byte(&b, ' ')
				}
				strings.write_int(&b, item.index)
			}
			got = strings.to_string(b)
		case:
			continue // `port__unicode__golden_cases`
		}
		checked += 1
		testing.expectf(t, got == want, "%s of %s: got %s, want %s", row[0], input, got, want)
	}
	testing.expect(t, checked > 0)
}

// The hooks with which the oracle's shaper normalizes: this one decomposes
// U+0065, and U+00E9 not at all.
hook_decompose :: proc(_: ^Normalize_Context, ab: Codepoint) -> (a: Codepoint, b: Codepoint, ok: bool) {
	switch ab {
	case 0x0065:
		return 0x0061, 0x0323, true
	case 0x00E9:
		return 0, 0, false
	}
	return decompose_impl(ab)
}

// Composes no mark with what follows, and U+05D9 with U+05B4 in a font without
// mark positioning.
hook_compose :: proc(ctx: ^Normalize_Context, a: Codepoint, b: Codepoint) -> (ab: Codepoint, ok: bool) {
	if general_category_is_mark(general_category_for(a)) {
		return 0, false
	}
	composed, found := compose_impl(a, b)
	if !found && !ctx.plan.has_gpos_mark && a == 0x05D9 && b == 0x05B4 {
		return 0xFB1D, true
	}
	return composed, found
}

// Merges the clusters of the marks, and swaps the first and the last.
hook_reorder :: proc(_: ^Shape_Plan, buffer: ^Buffer, start: int, end: int) {
	buffer_merge_clusters(buffer, start, end)
	slice.swap(buffer.info[:], start, end - 1)
}

Normalize_Font :: struct {
	name: string,
	font: read_fonts.Font, // Owned.
}

// The font of a normalize.tsv row; the caller owns it.
normalize_font :: proc(t: ^testing.T, name: string) -> (font: read_fonts.Font, ok: bool) {
	NOTO_SANS :: "testdata/assets/glyphs/Noto Sans Regular/"
	data: []u8
	switch name {
	case "unpositioned-marks.ttf":
		data = testkit.read_crate_file(
			t,
			"crates/core/engine",
			"tests/fixtures/unpositioned-marks.ttf",
			context.temp_allocator,
		) or_return
	case "noto-sans-devanagari.ttf":
		data = testkit.read_crate_file(
			t,
			"tools/render-test",
			NOTO_SANS + "devanagari.ttf",
			context.temp_allocator,
		) or_return
	case "noto-sans-khmer.ttf":
		data = testkit.read_crate_file(
			t,
			"tools/render-test",
			NOTO_SANS + "khmer.ttf",
			context.temp_allocator,
		) or_return
	case "noto-sans-myanmar.ttf":
		data = testkit.read_crate_file(
			t,
			"tools/render-test",
			NOTO_SANS + "myanmar.ttf",
			context.temp_allocator,
		) or_return
	case:
		path := testkit.package_file(strings.concatenate({"testdata/unicode-02/fonts/", name}, context.temp_allocator))
		err: os.Error
		data, err = os.read_entire_file(path, context.temp_allocator)
		if err != nil {
			testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err))
			return {}, false
		}
	}
	font, ok = read_fonts.font_make(
		read_fonts.source_from_blob(read_fonts.blob_from_dynamic(slice.clone_to_dynamic(data))),
		0,
	)
	testing.expectf(t, ok, "%s: not a font", name)
	return font, ok
}

normalization_mode_named :: proc(t: ^testing.T, name: string) -> Normalization_Mode {
	switch name {
	case "none":
		return .None
	case "decomposed":
		return .Decomposed
	case "composed":
		return .Composed_Diacritics
	case "no-short-circuit":
		return .Composed_Diacritics_No_Short_Circuit
	case "auto":
		return .Auto
	}
	testing.expectf(t, false, "mode %q", name)
	return .None
}

infos_text :: proc(infos: []Glyph_Info) -> string {
	b := strings.builder_make(context.temp_allocator)
	for info, i in infos {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, "%x:%x:%d:%x:%x", info.glyph_id, info.mask, info.cluster, info.vars[0], info.vars[1])
	}
	return strings.to_string(b)
}

check_normalize :: proc(t: ^testing.T, row: []string, font: ^read_fonts.Font) {
	shaper := default_shaper
	shaper.normalization_preference = normalization_mode_named(t, row[1])
	if strings.contains(row[2], "d") {
		shaper.decompose = hook_decompose
	}
	if strings.contains(row[2], "c") {
		shaper.compose = hook_compose
	}
	if strings.contains(row[2], "r") {
		shaper.reorder_marks = hook_reorder
	}
	plan := Shape_Plan {
		shaper        = &shaper,
		has_gpos_mark = row[3] == "1",
	}
	shaper_font := shaper_font_make(font)

	buffer := buffer_make()
	defer buffer_destroy(&buffer)
	buffer.cluster_level = parse_decimal(t, row[4])
	if row[6] != "-" {
		buffer.invisible = font_types.Glyph_Id(parse_decimal(t, row[6]))
	}
	if row[7] != "-" {
		buffer.not_found_variation_selector = parse_decimal(t, row[7])
	}
	for item in strings.fields(row[8], context.temp_allocator) {
		parts := strings.split(item, ":", context.temp_allocator)
		buffer_push(&buffer, parse_hex(t, parts[0]), parse_decimal(t, parts[1]))
	}
	buffer.max_len = int(parse_decimal(t, row[5]))
	buffer_allocate_unicode_vars(&buffer)
	for &info in buffer_info_slice(&buffer) {
		glyph_info_init_unicode_props(&info, &buffer.scratch_flags)
	}
	buffer_allocate_var(&buffer, GLYPH_INFO_NORMALIZER_GLYPH_INDEX_VAR)

	ok := normalize(&plan, &buffer, &shaper_font)
	got := fmt.tprintf("%d %d %x", u8(ok), u8(buffer.successful), transmute(u32)buffer.scratch_flags)
	want := strings.join(row[9:12], " ", context.temp_allocator)
	testing.expectf(t, got == want, "%v: got %s, want %s", row[:9], got, want)
	glyphs := infos_text(buffer.info[:buffer.len])
	testing.expectf(t, glyphs == row[12], "%v: got %s, want %s", row[:9], glyphs, row[12])
}

// The normalizer over fonts with and without the characters each step wants.
@(test)
port__normalize__golden_rows :: proc(t: ^testing.T) {
	testkit.begin(t)
	fonts := make([dynamic]Normalize_Font)
	defer {
		for &entry in fonts {
			read_fonts.font_destroy(&entry.font)
		}
		delete(fonts)
	}
	for row in golden_rows(t, "normalize.tsv", 13) {
		index := -1
		for entry, i in fonts {
			if entry.name == row[0] {
				index = i
			}
		}
		if index < 0 {
			font, ok := normalize_font(t, row[0])
			if !ok {
				return
			}
			index = len(fonts)
			append(&fonts, Normalize_Font{row[0], font})
		}
		check_normalize(t, row, &fonts[index].font)
	}
}
