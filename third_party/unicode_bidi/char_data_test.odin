#+test
#+private file
package mln_third_party_unicode_bidi

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
port__char_data__tests__test_ascii :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, bidi_class('\u0000'), Bidi_Class.BN)
	testing.expect_value(t, bidi_class('\u0040'), Bidi_Class.ON)
	testing.expect_value(t, bidi_class('\u0041'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\u0062'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\u007F'), Bidi_Class.BN)
}

@(test)
port__char_data__tests__test_bmp :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Hebrew
	testing.expect_value(t, bidi_class('\u0590'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\u05D0'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\u05D1'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\u05FF'), Bidi_Class.R)

	// Arabic
	testing.expect_value(t, bidi_class('\u0600'), Bidi_Class.AN)
	testing.expect_value(t, bidi_class('\u0627'), Bidi_Class.AL)
	testing.expect_value(t, bidi_class('\u07BF'), Bidi_Class.AL)

	// Default R + Arabic Extras
	testing.expect_value(t, bidi_class('\u07C0'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\u085F'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\u0860'), Bidi_Class.AL)
	testing.expect_value(t, bidi_class('\u0870'), Bidi_Class.AL)
	testing.expect_value(t, bidi_class('\u089F'), Bidi_Class.NSM)
	testing.expect_value(t, bidi_class('\u08A0'), Bidi_Class.AL)
	testing.expect_value(t, bidi_class('\u089F'), Bidi_Class.NSM)
	testing.expect_value(t, bidi_class('\u08FF'), Bidi_Class.NSM)

	// Default ET
	testing.expect_value(t, bidi_class('\u20A0'), Bidi_Class.ET)
	testing.expect_value(t, bidi_class('\u20CF'), Bidi_Class.ET)

	// Arabic Presentation Forms
	testing.expect_value(t, bidi_class('\uFB1D'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\uFB4F'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\uFB50'), Bidi_Class.AL)
	testing.expect_value(t, bidi_class('\uFDCF'), Bidi_Class.ON)
	testing.expect_value(t, bidi_class('\uFDF0'), Bidi_Class.AL)
	testing.expect_value(t, bidi_class('\uFDFF'), Bidi_Class.ON)
	testing.expect_value(t, bidi_class('\uFE70'), Bidi_Class.AL)
	testing.expect_value(t, bidi_class('\uFEFE'), Bidi_Class.AL)
	testing.expect_value(t, bidi_class('\uFEFF'), Bidi_Class.BN)

	// noncharacters
	testing.expect_value(t, bidi_class('\uFDD0'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\uFDD1'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\uFDEE'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\uFDEF'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\uFFFE'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\uFFFF'), Bidi_Class.L)
}

@(test)
port__char_data__tests__test_smp :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Default AL + R
	testing.expect_value(t, bidi_class('\U00010800'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\U00010FFF'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\U0001E800'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\U0001EDFF'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\U0001EE00'), Bidi_Class.AL)
	testing.expect_value(t, bidi_class('\U0001EEFF'), Bidi_Class.AL)
	testing.expect_value(t, bidi_class('\U0001EF00'), Bidi_Class.R)
	testing.expect_value(t, bidi_class('\U0001EFFF'), Bidi_Class.R)
}

@(test)
port__char_data__tests__test_unassigned_planes :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, bidi_class('\U00030000'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\U00040000'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\U00050000'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\U00060000'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\U00070000'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\U00080000'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\U00090000'), Bidi_Class.L)
	testing.expect_value(t, bidi_class('\U000a0000'), Bidi_Class.L)
}

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// The member of `Bidi_Class` that is called `name`.
parse_bidi_class :: proc(name: string) -> (class: Bidi_Class, ok: bool) {
	for c in Bidi_Class {
		if fmt.tprint(c) == name {
			return c, true
		}
	}
	return
}

@(test)
port__char_data__bidi_class_equals_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/bidi_class.tsv")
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
		if !testing.expectf(t, len(fields) == 3, "line %d: malformed row %q", line_no, row) {
			return
		}
		first, ok_first := strconv.parse_u64(fields[0], 16)
		last, ok_last := strconv.parse_u64(fields[1], 16)
		class, ok_class := parse_bidi_class(fields[2])
		if !testing.expectf(
			t,
			ok_first && ok_last && ok_class && first <= last && last <= 0x10FFFF,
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
			got := bidi_class(rune(cp))
			checked += 1
			if got == class {
				continue
			}
			mismatches += 1
			if mismatches <= MAX_REPORTED {
				testing.expectf(t, false, "U+%04X: bidi_class is %v, the crate's %v", cp, got, class)
			}
		}
	}
	testing.expect_value(t, versions, 1)
	testing.expect_value(t, next, u32(0x110000))
	testing.expect_value(t, mismatches, 0)
	// Every char but the surrogates.
	testing.expect_value(t, checked, 0x110000 - 0x800)
}
