#+test
#+private file
package mln_third_party_regex

import "base:runtime"
import "core:encoding/hex"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

assert_panic_message :: proc(t: ^testing.T, pattern: string, expected_msg: string, loc := #caller_location) {
	parser := parse_parser_make()
	defer parse_parser_destroy(&parser)
	ast_, err := parse_parser_parse(&parser, pattern)
	if err == nil {
		ast_destroy(&ast_, context.allocator)
		testing.expect(t, false, "regex should not have parsed", loc = loc)
		return
	}
	b := strings.builder_make(context.temp_allocator)
	ast_error_format(&b, err)
	testing.expect_value(t, strings.to_string(b), strings.trim_space(expected_msg), loc = loc)
}

// See: https://github.com/rust-lang/regex/issues/464
@(test)
port__error__tests__regression_464 :: proc(t: ^testing.T) {
	testkit.begin(t)
	parser := parse_parser_make()
	defer parse_parser_destroy(&parser)
	ast_, err := parse_parser_parse(&parser, "a{\n")
	if err == nil {
		ast_destroy(&ast_, context.allocator)
		testing.expect(t, false, "regex should not have parsed")
		return
	}
	// This test checks that the error formatter doesn't crash.
	b := strings.builder_make(context.temp_allocator)
	ast_error_format(&b, err)
	testing.expect(t, strings.builder_len(b) != 0)
}

// See: https://github.com/rust-lang/regex/issues/545
@(test)
port__error__tests__repetition_quantifier_expects_a_valid_decimal :: proc(t: ^testing.T) {
	testkit.begin(t)
	assert_panic_message(
		t,
		`\\u{[^}]*}`,
		`
regex parse error:
    \\u{[^}]*}
        ^
error: repetition quantifier expects a valid decimal
`,
	)
}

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
	bytes_, err := hex.decode(transmute([]u8)tok[1:], context.temp_allocator)
	return string(bytes_), err == nil
}

// The parser of an errors.tsv row's options (the README's tokens).
row_parser :: proc(opts: string) -> (p: Regex_Syntax_Parser, ok: bool) {
	b := PARSER_BUILDER_DEFAULT
	if opts != "-" {
		for tok in strings.split(opts, ",", context.temp_allocator) {
			switch {
			case tok == "w":
				parser_builder_ignore_whitespace(&b, true)
			case tok == "o":
				parser_builder_octal(&b, true)
			case tok == "b":
				parser_builder_utf8(&b, false)
			case tok == "i":
				parser_builder_case_insensitive(&b, true)
			case tok == "m":
				parser_builder_multi_line(&b, true)
			case tok == "s":
				parser_builder_dot_matches_new_line(&b, true)
			case tok == "R":
				parser_builder_crlf(&b, true)
			case tok == "U":
				parser_builder_swap_greed(&b, true)
			case tok == "u":
				parser_builder_unicode(&b, false)
			case strings.has_prefix(tok, "n"):
				n := strconv.parse_uint(tok[1:], 10) or_return
				parser_builder_nest_limit(&b, u32(n))
			case strings.has_prefix(tok, "l"):
				n := strconv.parse_uint(tok[1:], 16) or_return
				parser_builder_line_terminator(&b, u8(n))
			case:
				return {}, false
			}
		}
	}
	return parser_builder_build(&b), true
}

// Every parse and translate error of errors.tsv displays, character for
// character, as the oracle's: the pattern's lines, the `^` markers of each
// span, line numbers and the multi-line notes.
@(test)
port__error__display_equals_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/syntax_hir_translate/errors.tsv")
	if !ok {
		return
	}
	failures, checked := 0, 0
	for line, i in lines {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		cols := strings.split(line, "\t", context.temp_allocator)
		if len(cols) != 7 {
			testing.expectf(t, false, "errors.tsv:%d: bad row", i + 1)
			failures += 1
			continue
		}
		if cols[2] == "compile" {
			continue
		}
		pattern, pattern_ok := unhex(cols[0])
		want, want_ok := unhex(cols[6])
		p, opts_ok := row_parser(cols[1])
		if !pattern_ok || !want_ok || !opts_ok {
			if opts_ok {
				regex_syntax_parser_destroy(&p)
			}
			testing.expectf(t, false, "errors.tsv:%d: bad row", i + 1)
			failures += 1
			continue
		}
		hir, err := regex_syntax_parser_parse(&p, pattern)
		got := "(no error)"
		if err == nil {
			hir_destroy(&hir, p.hir.allocator)
		} else {
			b := strings.builder_make(context.temp_allocator)
			regex_syntax_error_format(&b, err)
			got = strings.to_string(b)
		}
		regex_syntax_parser_destroy(&p)
		checked += 1
		if got != want {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(
					t,
					false,
					"errors.tsv:%d: %q %s\n  want %q\n  got  %q",
					i + 1,
					pattern,
					cols[1],
					want,
					got,
				)
			}
		}
	}
	testing.expect(t, checked > 1000, "errors.tsv has too few syntax errors")
	testing.expectf(t, failures == 0, "%d of %d errors differ", failures, checked)
}

// A translation error displays through the same formatter, with no
// auxiliary span, and a nil error displays nothing.
@(test)
port__error__translate_error_display :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := parse("ab\n(?-u)\\xFF")
	_, is_hir := err.(Regex_Syntax_Error_Translate)
	testing.expect(t, is_hir)
	b := strings.builder_make(context.temp_allocator)
	regex_syntax_error_format(&b, err)
	testing.expect_value(
		t,
		strings.to_string(b),
		"regex parse error:\n" +
		"~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n" +
		"1: ab\n" +
		"2: (?-u)\\xFF\n" +
		"        ^^^^\n" +
		"~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n" +
		"error: pattern can match invalid UTF-8",
	)

	empty := strings.builder_make(context.temp_allocator)
	regex_syntax_error_format(&empty, nil)
	testing.expect_value(t, strings.builder_len(empty), 0)
}
