#+test
#+private file
package mln_third_party_unicode_properties

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
port__general_category__general_category_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, rune_general_category('A'), General_Category.Uppercase_Letter)
	testing.expect_value(t, rune_general_category_group('A'), General_Category_Group.Letter)
	testing.expect(t, rune_is_letter_cased('A'))
	testing.expect_value(t, rune_general_category(' '), General_Category.Space_Separator)
	testing.expect_value(t, rune_general_category_group(' '), General_Category_Group.Separator)
	testing.expect(t, !rune_is_letter_cased(' '))
	testing.expect_value(t, rune_general_category('一'), General_Category.Other_Letter)
	testing.expect_value(t, rune_general_category_group('一'), General_Category_Group.Letter)
	testing.expect(t, !rune_is_letter_cased('一'))
	testing.expect_value(t, rune_general_category('🦀'), General_Category.Other_Symbol)
	testing.expect_value(t, rune_general_category_group('🦀'), General_Category_Group.Symbol)
	testing.expect(t, !rune_is_letter_cased('🦀'))
}

// The golden file's name of an enum member: the name without underscores
// (`Uppercase_Letter` -> `UppercaseLetter`).
variant_name :: proc(member: any) -> string {
	name, _ := strings.remove_all(fmt.tprint(member), "_", context.temp_allocator)
	return name
}

// The member of `E` that the golden file calls `name`.
parse_variant :: proc($E: typeid, name: string) -> (value: E, ok: bool) {
	for v in E {
		if variant_name(v) == name {
			return v, true
		}
	}
	return
}

@(test)
port__lib__general_category_equals_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/general_category.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	text := string(data)
	versions := 0
	// The next code point the runs must start at: they cover every `char`.
	next: u32 = 0
	checked := 0
	mismatches := 0
	line_no := 0
	for row in strings.split_lines_iterator(&text) {
		line_no += 1
		if row == "" || row[0] == '#' {
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		if fields[0] == "version" {
			if !testing.expectf(t, len(fields) == 4, "line %d: malformed version row %q", line_no, row) {
				return
			}
			major, ok_major := strconv.parse_u64(fields[1], 10)
			minor, ok_minor := strconv.parse_u64(fields[2], 10)
			update, ok_update := strconv.parse_u64(fields[3], 10)
			if !testing.expectf(t, ok_major && ok_minor && ok_update, "line %d: malformed version %q", line_no, row) {
				return
			}
			testing.expect_value(t, UNICODE_VERSION, Unicode_Version{major, minor, update})
			versions += 1
			continue
		}
		if !testing.expectf(t, len(fields) == 5, "line %d: malformed row %q", line_no, row) {
			return
		}
		first, ok_first := strconv.parse_u64(fields[0], 16)
		last, ok_last := strconv.parse_u64(fields[1], 16)
		category, ok_category := parse_variant(General_Category, fields[2])
		group, ok_group := parse_variant(General_Category_Group, fields[3])
		cased, ok_cased := strconv.parse_bool(fields[4])
		if !testing.expectf(
			t,
			ok_first && ok_last && ok_category && ok_group && ok_cased && first <= last && last <= 0x10FFFF,
			"line %d: malformed row %q",
			line_no,
			row,
		) {
			return
		}
		// The surrogates are not `char`s: the runs skip them.
		if next == 0xD800 {
			next = 0xE000
		}
		testing.expectf(t, u32(first) == next, "line %d: run starts at %x, want %x", line_no, first, next)
		next = u32(last) + 1
		for cp in u32(first) ..= u32(last) {
			c := rune(cp)
			got_category := rune_general_category(c)
			got_group := rune_general_category_group(c)
			got_cased := rune_is_letter_cased(c)
			checked += 1
			if got_category == category && got_group == group && got_cased == cased {
				continue
			}
			mismatches += 1
			if mismatches <= 20 {
				testing.expectf(
					t,
					false,
					"U+%04X: got (%v, %v, %v), unicode-properties says (%v, %v, %v)",
					cp,
					got_category,
					got_group,
					got_cased,
					category,
					group,
					cased,
				)
			}
		}
	}
	testing.expect_value(t, versions, 1)
	testing.expectf(t, next == 0x110000, "the runs end at %x, want 110000", next)
	// Every `char`: U+0000 to U+10FFFF less the 2048 surrogates.
	testing.expect_value(t, checked, 0x110000 - 0x800)
	testing.expect_value(t, mismatches, 0)
}
