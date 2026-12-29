#+test
#+private file
package mln_third_party_regex

import "base:runtime"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

import "mln:support/testkit"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// ---- unicode.rs ----

// `SimpleCaseFolder::new().unwrap().mapping(c)`.
simple_fold_ok :: proc(c_: rune) -> []rune {
	folder, err := simple_case_folder_make()
	assert(err == .None)
	return simple_case_folder_mapping(&folder, c_)
}

contains_case_map :: proc(start, end: rune) -> bool {
	folder, err := simple_case_folder_make()
	assert(err == .None)
	return simple_case_folder_overlaps(&folder, start, end)
}

@(test)
port__unicode__tests__simple_fold_k :: proc(t: ^testing.T) {
	testkit.begin(t)
	xs := simple_fold_ok('k')
	testing.expectf(t, slice.equal(xs, []rune{'K', '\u212A'}), "got %v", xs)

	xs = simple_fold_ok('K')
	testing.expectf(t, slice.equal(xs, []rune{'k', '\u212A'}), "got %v", xs)

	xs = simple_fold_ok('\u212A')
	testing.expectf(t, slice.equal(xs, []rune{'K', 'k'}), "got %v", xs)
}

@(test)
port__unicode__tests__simple_fold_a :: proc(t: ^testing.T) {
	testkit.begin(t)
	xs := simple_fold_ok('a')
	testing.expectf(t, slice.equal(xs, []rune{'A'}), "got %v", xs)

	xs = simple_fold_ok('A')
	testing.expectf(t, slice.equal(xs, []rune{'a'}), "got %v", xs)
}

@(test)
port__unicode__tests__range_contains :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, contains_case_map('A', 'A'))
	testing.expect(t, contains_case_map('Z', 'Z'))
	testing.expect(t, contains_case_map('A', 'Z'))
	testing.expect(t, contains_case_map('@', 'A'))
	testing.expect(t, contains_case_map('Z', '['))
	testing.expect(t, contains_case_map('☃', 'Ⰰ'))

	testing.expect(t, !contains_case_map('[', '['))
	testing.expect(t, !contains_case_map('[', '`'))

	testing.expect(t, !contains_case_map('☃', '☃'))
}

@(test)
port__unicode__tests__regression_466 :: proc(t: ^testing.T) {
	testkit.begin(t)
	q := Class_Query('C')
	canon, err := class_query_canonicalize(&q)
	testing.expect_value(t, err, Unicode_Error.None)
	testing.expect_value(t, canon, Canonical_Class_Query(Canonical_Class_Query_General_Category("Other")))
}

@(test)
port__unicode__tests__sym_normalize :: proc(t: ^testing.T) {
	testkit.begin(t)
	sym_norm :: proc(x: string) -> string {
		return symbolic_name_normalize(x, context.temp_allocator)
	}

	testing.expect_value(t, sym_norm("Line_Break"), "linebreak")
	testing.expect_value(t, sym_norm("Line-break"), "linebreak")
	testing.expect_value(t, sym_norm("linebreak"), "linebreak")
	testing.expect_value(t, sym_norm("BA"), "ba")
	testing.expect_value(t, sym_norm("ba"), "ba")
	testing.expect_value(t, sym_norm("Greek"), "greek")
	testing.expect_value(t, sym_norm("isGreek"), "greek")
	testing.expect_value(t, sym_norm("IS_Greek"), "greek")
	testing.expect_value(t, sym_norm("isc"), "isc")
	testing.expect_value(t, sym_norm("is c"), "isc")
	testing.expect_value(t, sym_norm("is_c"), "isc")
}

@(test)
port__unicode__tests__valid_utf8_symbolic :: proc(t: ^testing.T) {
	testkit.begin(t)
	x := [?]u8{'a', 'b', 'c', 0xFF, 'x', 'y', 'z'}
	y := symbolic_name_normalize_bytes(x[:])
	testing.expect_value(t, string(y), "abcxyz")
}

// ---- lib.rs ----

@(test)
port__tests__word_byte :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, is_word_byte('a'))
	testing.expect(t, !is_word_byte('-'))
}

@(test)
port__tests__word_char :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, is_word_character('a'), "ASCII")
	testing.expect(t, is_word_character('à'), "Latin-1")
	testing.expect(t, is_word_character('β'), "Greek")
	testing.expect(t, is_word_character('\U00011011'), "Brahmi (Unicode 6.0)")
	testing.expect(t, is_word_character('\U00011611'), "Modi (Unicode 7.0)")
	testing.expect(t, is_word_character('\U00011711'), "Ahom (Unicode 8.0)")
	testing.expect(t, is_word_character('\U00017828'), "Tangut (Unicode 9.0)")
	testing.expect(t, is_word_character('\U0001B1B1'), "Nushu (Unicode 10.0)")
	testing.expect(t, is_word_character('\U00016E40'), "Medefaidrin (Unicode 11.0)")
	testing.expect(t, !is_word_character('-'))
	testing.expect(t, !is_word_character('☃'))
}

// ---- Golden file helpers ----

// The lines of a testdata file, without the final newline's empty line.
// Returns memory from the temp allocator.
read_lines :: proc(t: ^testing.T, name: string) -> (lines: []string, ok: bool) {
	path := testkit.package_file(name)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil, false
	}
	text := strings.trim_suffix(string(data), "\n")
	return strings.split(text, "\n", context.temp_allocator), true
}

// A golden string token, `x` followed by the hex of its UTF-8 bytes.
// Returns memory from the temp allocator.
unhex :: proc(tok: string) -> (s: string, ok: bool) {
	if !strings.has_prefix(tok, "x") {
		return "", false
	}
	if len(tok) == 1 {
		return "", true
	}
	bytes, err := hex.decode(transmute([]u8)tok[1:], context.temp_allocator)
	return string(bytes), err == nil
}

// FNV-1a 64 over each range's start and end as little-endian u32s, as the
// oracle hashes them.
fnv_ranges :: proc(ranges: [][2]u32) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for r in ranges {
		for v in r {
			raw := transmute([4]u8)u32le(v)
			for b in raw {
				h ~= u64(b)
				h *= 0x100000001b3
			}
		}
	}
	return h
}

// Returns memory from the temp allocator.
class_ranges_u32 :: proc(cls: ^Hir_Class_Unicode) -> [][2]u32 {
	rs := hir_class_unicode_ranges(cls)
	out := make([][2]u32, len(rs), context.temp_allocator)
	for r, i in rs {
		out[i] = {u32(r.start), u32(r.end)}
	}
	return out
}

// The oracle's name of a Unicode lookup error.
unicode_error_kind_name :: proc(err: Unicode_Error) -> string {
	switch err {
	case .None:
		return ""
	case .Property_Not_Found:
		return "UnicodePropertyNotFound"
	case .Property_Value_Not_Found:
		return "UnicodePropertyValueNotFound"
	case .Perl_Class_Not_Found:
		return "UnicodePerlClassNotFound"
	}
	return ""
}

// The oracle's result column for a class query: what `\p`, `\P` or a Perl
// class becomes in Unicode mode, built as the translator builds it (fold,
// unless Perl, then negate, then `hir_class`). Returns memory from the temp
// allocator.
class_query_result :: proc(kind, a, b: string, fold, negate: bool) -> (result: string, ok: bool) {
	cls: Hir_Class_Unicode
	err: Unicode_Error
	perl := false
	switch kind {
	case "o":
		s := unhex(a) or_return
		c, n := utf8.decode_rune(s)
		if n != len(s) {
			return "", false
		}
		cls, err = class(c)
	case "b":
		name := unhex(a) or_return
		cls, err = class(name)
	case "v":
		name := unhex(a) or_return
		value := unhex(b) or_return
		cls, err = class(Class_Query_By_Value{property_name = name, property_value = value})
	case "p":
		perl = true
		switch a {
		case "d":
			cls, err = perl_digit()
		case "s":
			cls, err = perl_space()
		case "w":
			cls, err = perl_word()
		case:
			return "", false
		}
	case:
		return "", false
	}
	if err != .None {
		return fmt.tprintf("err:%s", unicode_error_kind_name(err)), true
	}
	if fold && !perl {
		if fold_err := hir_class_unicode_try_case_fold_simple(&cls); fold_err != .None {
			hir_class_unicode_destroy(&cls)
			return "err:UnicodeCaseUnavailable", true
		}
	}
	if negate {
		hir_class_unicode_negate(&cls)
	}
	hir := hir_class(Class(cls))
	defer hir_destroy(&hir, context.allocator)
	switch &k in (&hir.kind) {
	case Class:
		switch &c in k {
		case Hir_Class_Unicode:
			r := class_ranges_u32(&c)
			return fmt.tprintf("class:%d:%016x", len(r), fnv_ranges(r)), true
		case Class_Bytes:
			if len(class_bytes_ranges(&c)) == 0 {
				return "fail", true
			}
		}
	case Hir_Literal:
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "literal:x")
		for x in k {
			fmt.sbprintf(&b, "%02x", x)
		}
		return strings.to_string(b), true
	case Hir_Kind_Empty, Look, Hir_Repetition, Capture, Hir_Kind_Concat, Hir_Kind_Alternation:
	}
	return "unexpected HIR", true
}

@(test)
port__unicode__classes_match_regex_syntax :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/syntax_hir/classes.tsv")
	if !ok {
		return
	}
	testing.expect(t, len(lines) > 10000, "classes.tsv has too few queries")
	failures := 0
	for line, i in lines {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		cols := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(cols) == 5, "classes.tsv:%d: %d columns", i + 1, len(cols)) {
			failures += 1
			continue
		}
		flags := cols[3]
		fold := strings.contains_rune(flags, 'i')
		negate := strings.contains_rune(flags, 'n')
		got, parsed := class_query_result(cols[0], cols[1], cols[2], fold, negate)
		if !parsed || got != cols[4] {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(t, false, "classes.tsv:%d: %s\n  want %s\n  got  %s", i + 1, line, cols[4], got)
			}
		}
	}
	testing.expectf(t, failures == 0, "%d of %d queries differ", failures, len(lines))
}

// The 0/1 flags of a predicate over the codepoints or bytes 0..<256.
// Returns memory from the temp allocator.
flags_text :: proc(f: proc(c: u32) -> bool) -> string {
	out := make([]u8, 256, context.temp_allocator)
	for c in 0 ..< u32(256) {
		out[c] = '1' if f(c) else '0'
	}
	return string(out)
}

@(test)
port__lib__predicates_match_regex_syntax :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/syntax_hir/lib.tsv")
	if !ok {
		return
	}
	seen := 0
	for line, i in lines {
		cols := strings.split(line, "\t", context.temp_allocator)
		switch cols[0] {
		case "meta":
			seen += 1
			got := flags_text(proc(c_: u32) -> bool {return is_meta_character(rune(c_))})
			testing.expectf(t, got == cols[1], "lib.tsv:%d: meta\n  want %s\n  got  %s", i + 1, cols[1], got)
		case "escapeable":
			seen += 1
			got := flags_text(proc(c_: u32) -> bool {return is_escapeable_character(rune(c_))})
			testing.expectf(t, got == cols[1], "lib.tsv:%d: escapeable\n  want %s\n  got  %s", i + 1, cols[1], got)
		case "word_byte":
			seen += 1
			got := flags_text(proc(c_: u32) -> bool {return is_word_byte(u8(c_))})
			testing.expectf(t, got == cols[1], "lib.tsv:%d: word_byte\n  want %s\n  got  %s", i + 1, cols[1], got)
		case "word_character":
			seen += 1
			ranges := make([dynamic][2]u32, context.temp_allocator)
			agree := true
			for c in 0 ..= u32(0x10FFFF) {
				if c >= 0xD800 && c <= 0xDFFF {
					continue
				}
				if is_word_character(rune(c)) {
					is_word, err := unicode_is_word_character(rune(c))
					agree = agree && is_word && err == .None
					if len(ranges) > 0 && ranges[len(ranges) - 1][1] + 1 == c {
						ranges[len(ranges) - 1][1] = c
					} else {
						append(&ranges, [2]u32{c, c})
					}
				}
			}
			testing.expect(t, agree, "try_is_word_character disagrees with is_word_character")
			got := fmt.tprintf("%d\t%016x", len(ranges), fnv_ranges(ranges[:]))
			want := strings.join(cols[1:], "\t", context.temp_allocator)
			testing.expectf(t, got == want, "lib.tsv:%d: word_character\n  want %s\n  got  %s", i + 1, want, got)
		case "properties_memory_usage":
			seen += 1
			hir := hir_empty()
			want, _ := strconv.parse_int(cols[1])
			testing.expect_value(t, properties_memory_usage(&hir.props), want)
			hir_destroy(&hir, context.allocator)
		case "look_set_debug":
			seen += 1
			for entry in cols[1:] {
				parts := strings.split_n(entry, "=", 2, context.temp_allocator)
				if !testing.expectf(t, len(parts) == 2, "lib.tsv:%d: bad entry %q", i + 1, entry) {
					continue
				}
				bits, bits_ok := strconv.parse_u64_of_base(parts[0], 16)
				want, want_ok := unhex(parts[1])
				if !testing.expectf(t, bits_ok && want_ok, "lib.tsv:%d: bad entry %q", i + 1, entry) {
					continue
				}
				b := strings.builder_make(context.temp_allocator)
				look_set_debug_format(&b, transmute(Look_Set)u32(bits))
				testing.expectf(
					t,
					strings.to_string(b) == want,
					"look set %x: want %q, got %q",
					bits,
					want,
					strings.to_string(b),
				)
			}
		case:
			testing.expectf(t, false, "lib.tsv:%d: unknown row %q", i + 1, cols[0])
		}
	}
	testing.expect_value(t, seen, 6)
}
