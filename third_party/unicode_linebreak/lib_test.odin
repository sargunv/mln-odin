#+test
#+private file
package mln_third_party_unicode_linebreak

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
port__lib__tests__it_works :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, break_property(0xA), Break_Class.Line_Feed)
	testing.expect_value(t, break_property(0xDB80), Break_Class.Surrogate)
	testing.expect_value(t, break_property(0xe01ef), Break_Class.Combining_Mark)
	testing.expect_value(t, break_property(0x10ffff), Break_Class.Unknown)
}

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// The lines of the golden file `name` that are not comments, with their line
// numbers; false (after failing the test) when it can't be read.
read_golden :: proc(t: ^testing.T, name: string) -> (lines: []string, path: string, ok: bool) {
	path = testkit.package_file(name)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil, path, false
	}
	lines = strings.split_lines(strings.trim_suffix(string(data), "\n"), context.temp_allocator)
	return lines, path, true
}

// The class of number `field`, which the golden file calls `name`; false on a
// malformed field.
parse_class :: proc(field, name: string) -> (class: Break_Class, ok: bool) {
	d := strconv.parse_u64_of_base(field, 10) or_return
	if d > u64(max(Break_Class)) {
		return
	}
	class = Break_Class(d)
	return class, break_class_debug_names[class] == name
}

// Every code point's class, and the class of `u32`s past them, equal the
// oracle's (testdata/break_property.tsv).
@(test)
port__lib__break_property_matches_unicode_linebreak :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, path, ok := read_golden(t, "testdata/break_property.tsv")
	if !ok {
		return
	}
	mismatches := 0
	next_run: u64 = 0
	probes := 0
	for line, n in lines {
		if line == "" || line[0] == '#' {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		switch {
		case fields[0] == "run" && len(fields) == 5:
			first, ok_first := strconv.parse_u64_of_base(fields[1], 16)
			last, ok_last := strconv.parse_u64_of_base(fields[2], 16)
			want, ok_class := parse_class(fields[3], fields[4])
			if !ok_first || !ok_last || !ok_class || first != next_run || last < first || last > 0x10FFFF {
				testing.expectf(t, false, "%s:%d: malformed row %q", path, n + 1, line)
				return
			}
			for cp in first ..= last {
				got := break_property(u32(cp))
				if got != want {
					mismatches += 1
					if mismatches <= MAX_REPORTED {
						testing.expectf(
							t,
							false,
							"%s:%d: break_property(0x%X) = %v, want %v",
							path,
							n + 1,
							cp,
							got,
							want,
						)
					}
				}
			}
			next_run = last + 1
		case fields[0] == "probe" && len(fields) == 4:
			value, ok_value := strconv.parse_u64_of_base(fields[1], 16)
			want, ok_class := parse_class(fields[2], fields[3])
			if !ok_value || !ok_class || value > u64(max(u32)) {
				testing.expectf(t, false, "%s:%d: malformed row %q", path, n + 1, line)
				return
			}
			probes += 1
			got := break_property(u32(value))
			if got != want {
				mismatches += 1
				if mismatches <= MAX_REPORTED {
					testing.expectf(
						t,
						false,
						"%s:%d: break_property(0x%X) = %v, want %v",
						path,
						n + 1,
						value,
						got,
						want,
					)
				}
			}
		case:
			testing.expectf(t, false, "%s:%d: malformed row %q", path, n + 1, line)
			return
		}
	}
	testing.expectf(t, next_run == 0x110000, "%s covers code points up to 0x%X, want all", path, next_run)
	testing.expectf(t, probes > 0, "%s has no probe rows", path)
	testing.expectf(t, mismatches == 0, "%d classes differ from unicode-linebreak", mismatches)
}

// The opportunities of `text`, as the golden writes them: `6A,12M`.
format_breaks :: proc(text: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	it := linebreaks(text)
	first := true
	for offset, op in linebreaks_next(&it) {
		if !first {
			strings.write_byte(&b, ',')
		}
		first = false
		fmt.sbprintf(&b, "%d%s", offset, "M" if op == .Mandatory else "A")
	}
	return strings.to_string(b)
}

// The bytes that `field` spells in hex; false on a malformed field.
parse_hex :: proc(field: string) -> (bytes_: []u8, ok: bool) {
	if len(field) % 2 != 0 {
		return
	}
	bytes_ = make([]u8, len(field) / 2, context.temp_allocator)
	for i in 0 ..< len(bytes_) {
		v := strconv.parse_u64_of_base(field[2 * i:][:2], 16) or_return
		bytes_[i] = u8(v)
	}
	return bytes_, true
}

// The opportunities of every text of the corpus, in order and with their
// types, equal the oracle's (testdata/linebreaks.tsv).
@(test)
port__lib__linebreaks_matches_unicode_linebreak :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, path, ok := read_golden(t, "testdata/linebreaks.tsv")
	if !ok {
		return
	}
	checked := 0
	mismatches := 0
	for line, n in lines {
		if line == "" || line[0] == '#' {
			continue
		}
		fields := strings.split(line, "\t", context.temp_allocator)
		if len(fields) != 3 {
			testing.expectf(t, false, "%s:%d: malformed row %q", path, n + 1, line)
			return
		}
		bytes, ok_hex := parse_hex(fields[1])
		if !ok_hex {
			testing.expectf(t, false, "%s:%d: malformed row %q", path, n + 1, line)
			return
		}
		text := string(bytes)
		checked += 1
		got := format_breaks(text)
		if got != fields[2] {
			mismatches += 1
			if mismatches <= MAX_REPORTED {
				testing.expectf(
					t,
					false,
					"%s:%d (%s): linebreaks(%q) = %q, want %q",
					path,
					n + 1,
					fields[0],
					text,
					got,
					fields[2],
				)
			}
		}
	}
	testing.expectf(t, checked > 0, "%s has no rows", path)
	testing.expectf(t, mismatches == 0, "%d of %d texts break differently from unicode-linebreak", mismatches, checked)
}

// A byte that does not start a valid UTF-8 sequence breaks as one U+FFFD.
@(test)
port__lib__linebreaks_reads_invalid_utf8_as_replacement_characters :: proc(t: ^testing.T) {
	testkit.begin(t)
	// U+FFFD is three bytes long; each invalid byte below is one.
	testing.expect_value(t, format_breaks("\xff"), "1M")
	testing.expect_value(t, format_breaks("\uFFFD"), "3M")
	testing.expect_value(t, format_breaks("a \xff b"), "2A,4A,5M")
	testing.expect_value(t, format_breaks("a \uFFFD b"), "2A,6A,7M")
	// A truncated sequence: each of its bytes reads as one U+FFFD.
	testing.expect_value(t, format_breaks("a \xe6\x97 b"), format_breaks("a \xff\xff b"))
}

// A copy of the cursor goes on from where it was copied, apart from the
// original.
@(test)
port__lib__linebreaks_iter_copies_continue_independently :: proc(t: ^testing.T) {
	testkit.begin(t)
	it := linebreaks("a b \nc")
	offset, op, ok := linebreaks_next(&it)
	testing.expect_value(t, offset, 2)
	testing.expect_value(t, op, Break_Opportunity.Allowed)
	testing.expect(t, ok)
	copied := it
	for want in ([]struct {
			offset: int,
			op:     Break_Opportunity,
		}{{5, .Mandatory}, {6, .Mandatory}}) {
		offset, op, ok = linebreaks_next(&it)
		testing.expect(t, ok && offset == want.offset && op == want.op)
		offset, op, ok = linebreaks_next(&copied)
		testing.expect(t, ok && offset == want.offset && op == want.op)
	}
	_, _, ok = linebreaks_next(&it)
	testing.expect(t, !ok)
	_, _, ok = linebreaks_next(&copied)
	testing.expect(t, !ok)
	// A finished cursor stays finished.
	_, _, ok = linebreaks_next(&it)
	testing.expect(t, !ok)
}
