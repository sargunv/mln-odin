#+test
#+private file
package mln_third_party_regex

import "base:runtime"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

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
	bytes_, err := hex.decode(transmute([]u8)tok[1:], context.temp_allocator)
	return string(bytes_), err == nil
}

// The parser of a row's options (the README's tokens), built from
// `allocator`.
row_parser :: proc(opts: string, allocator := context.allocator) -> (p: Regex_Syntax_Parser, ok: bool) {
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
	return parser_builder_build(&b, allocator), true
}

// `offset,line,column-offset,line,column`. Returns memory from the temp
// allocator.
span_text :: proc(s: Ast_Span) -> string {
	return fmt.tprintf(
		"%d,%d,%d-%d,%d,%d",
		s.start.offset,
		s.start.line,
		s.start.column,
		s.end.offset,
		s.end.line,
		s.end.column,
	)
}

// FNV-1a 64 over each range's start and end as little-endian u32s.
fnv_ranges :: proc(rs: []$R) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for r in rs {
		for v in ([2]u32{u32(r.start), u32(r.end)}) {
			for i in 0 ..< 4 {
				h ~= u64((v >> (8 * u32(i))) & 0xff)
				h *= 0x100000001b3
			}
		}
	}
	return h
}

// `[a-b,...]` with the bounds in lowercase hex for at most 16 ranges, else
// `<count>:<FNV-1a 64>`, as the oracle writes ranges.
write_ranges :: proc(b: ^strings.Builder, rs: []$R) {
	if len(rs) > 16 {
		fmt.sbprintf(b, "%d:%016x", len(rs), fnv_ranges(rs))
		return
	}
	strings.write_byte(b, '[')
	for r, i in rs {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		fmt.sbprintf(b, "%x-%x", u32(r.start), u32(r.end))
	}
	strings.write_byte(b, ']')
}

// `_` for nil, else the decimal value.
write_opt :: proc(b: ^strings.Builder, v: Maybe(int)) {
	if n, ok := v.?; ok {
		fmt.sbprintf(b, "%d", n)
	} else {
		strings.write_byte(b, '_')
	}
}

write_bool :: proc(b: ^strings.Builder, v: bool) {
	strings.write_byte(b, '1' if v else '0')
}

// The hex digits of `bytes_`, lowercase.
write_hex :: proc(b: ^strings.Builder, bytes_: []u8) {
	for x in bytes_ {
		fmt.sbprintf(b, "%02x", x)
	}
}

dump_props :: proc(b: ^strings.Builder, p: ^Properties) {
	strings.write_byte(b, '{')
	write_opt(b, p^.minimum_len)
	strings.write_byte(b, ',')
	write_opt(b, p^.maximum_len)
	fmt.sbprintf(
		b,
		",%x,%x,%x,%x,%x,",
		transmute(u32)p^.look_set,
		transmute(u32)p^.look_set_prefix,
		transmute(u32)p^.look_set_suffix,
		transmute(u32)p^.look_set_prefix_any,
		transmute(u32)p^.look_set_suffix_any,
	)
	write_bool(b, p^.utf8)
	fmt.sbprintf(b, ",%d,", p^.explicit_captures_len)
	write_opt(b, p^.static_explicit_captures_len)
	strings.write_byte(b, ',')
	write_bool(b, p^.literal)
	strings.write_byte(b, ',')
	write_bool(b, p^.alternation_literal)
	strings.write_byte(b, '}')
}

// The oracle's pre-order dump: each node's token and properties, then its
// children, separated by spaces.
dump :: proc(b: ^strings.Builder, h: ^Hir) {
	if strings.builder_len(b^) > 0 {
		strings.write_byte(b, ' ')
	}
	switch &k in (&h.kind) {
	case Hir_Kind_Empty:
		strings.write_byte(b, 'E')
	case Hir_Literal:
		strings.write_byte(b, 'L')
		write_hex(b, ([]u8)(k))
	case Class:
		switch &c in k {
		case Hir_Class_Unicode:
			strings.write_byte(b, 'U')
			write_ranges(b, hir_class_unicode_ranges(&c))
		case Class_Bytes:
			strings.write_byte(b, 'B')
			write_ranges(b, class_bytes_ranges(&c))
		}
	case Look:
		fmt.sbprintf(b, "K%d", 1 << u32(k))
	case Hir_Repetition:
		fmt.sbprintf(b, "R%d,", k.min)
		if n, ok := k.max.?; ok {
			fmt.sbprintf(b, "%d", n)
		} else {
			strings.write_byte(b, '_')
		}
		strings.write_string(b, ",g" if k.greedy else ",l")
	case Capture:
		fmt.sbprintf(b, "P%d,", k.index)
		if n, ok := k.name.?; ok {
			strings.write_byte(b, 'x')
			write_hex(b, transmute([]u8)n)
		} else {
			strings.write_byte(b, '_')
		}
	case Hir_Kind_Concat:
		fmt.sbprintf(b, "C%d", len(k))
	case Hir_Kind_Alternation:
		fmt.sbprintf(b, "A%d", len(k))
	}
	strings.write_byte(b, ' ')
	dump_props(b, &h.props)
	for &sub in hir_kind_subs(&h.kind) {
		dump(b, &sub)
	}
}

// Returns memory from the temp allocator.
dump_text :: proc(h: ^Hir) -> string {
	b := strings.builder_make(context.temp_allocator)
	dump(&b, h)
	return strings.to_string(b)
}

// The oracle's name of an AST error kind.
ast_error_kind_name :: proc(kind: ^Ast_Error_Kind) -> string {
	switch _ in kind {
	case Ast_Error_Kind_Capture_Limit_Exceeded:
		return "CaptureLimitExceeded"
	case Ast_Error_Kind_Class_Escape_Invalid:
		return "ClassEscapeInvalid"
	case Ast_Error_Kind_Class_Range_Invalid:
		return "ClassRangeInvalid"
	case Ast_Error_Kind_Class_Range_Literal:
		return "ClassRangeLiteral"
	case Ast_Error_Kind_Class_Unclosed:
		return "ClassUnclosed"
	case Ast_Error_Kind_Decimal_Empty:
		return "DecimalEmpty"
	case Ast_Error_Kind_Decimal_Invalid:
		return "DecimalInvalid"
	case Ast_Error_Kind_Escape_Hex_Empty:
		return "EscapeHexEmpty"
	case Ast_Error_Kind_Escape_Hex_Invalid:
		return "EscapeHexInvalid"
	case Ast_Error_Kind_Escape_Hex_Invalid_Digit:
		return "EscapeHexInvalidDigit"
	case Ast_Error_Kind_Escape_Unexpected_Eof:
		return "EscapeUnexpectedEof"
	case Ast_Error_Kind_Escape_Unrecognized:
		return "EscapeUnrecognized"
	case Ast_Error_Kind_Flag_Dangling_Negation:
		return "FlagDanglingNegation"
	case Ast_Error_Kind_Flag_Duplicate:
		return "FlagDuplicate"
	case Ast_Error_Kind_Flag_Repeated_Negation:
		return "FlagRepeatedNegation"
	case Ast_Error_Kind_Flag_Unexpected_Eof:
		return "FlagUnexpectedEof"
	case Ast_Error_Kind_Flag_Unrecognized:
		return "FlagUnrecognized"
	case Ast_Error_Kind_Group_Name_Duplicate:
		return "GroupNameDuplicate"
	case Ast_Error_Kind_Group_Name_Empty:
		return "GroupNameEmpty"
	case Ast_Error_Kind_Group_Name_Invalid:
		return "GroupNameInvalid"
	case Ast_Error_Kind_Group_Name_Unexpected_Eof:
		return "GroupNameUnexpectedEof"
	case Ast_Error_Kind_Group_Unclosed:
		return "GroupUnclosed"
	case Ast_Error_Kind_Group_Unopened:
		return "GroupUnopened"
	case u32:
		return "NestLimitExceeded"
	case Ast_Error_Kind_Repetition_Count_Invalid:
		return "RepetitionCountInvalid"
	case Ast_Error_Kind_Repetition_Count_Decimal_Empty:
		return "RepetitionCountDecimalEmpty"
	case Ast_Error_Kind_Repetition_Count_Unclosed:
		return "RepetitionCountUnclosed"
	case Ast_Error_Kind_Repetition_Missing:
		return "RepetitionMissing"
	case Ast_Error_Kind_Special_Word_Boundary_Unclosed:
		return "SpecialWordBoundaryUnclosed"
	case Ast_Error_Kind_Special_Word_Boundary_Unrecognized:
		return "SpecialWordBoundaryUnrecognized"
	case Ast_Error_Kind_Special_Word_Or_Repetition_Unexpected_Eof:
		return "SpecialWordOrRepetitionUnexpectedEof"
	case Ast_Error_Kind_Unicode_Class_Invalid:
		return "UnicodeClassInvalid"
	case Ast_Error_Kind_Unsupported_Backreference:
		return "UnsupportedBackreference"
	case Ast_Error_Kind_Unsupported_Look_Around:
		return "UnsupportedLookAround"
	}
	return "?"
}

// The columns `stage, kind, span, aux` the oracle writes for an error.
// Returns memory from the temp allocator.
error_columns :: proc(err: Regex_Syntax_Error) -> string {
	switch e in err {
	case Regex_Syntax_Error_Parse:
		aux := "-"
		if s := ast_error_auxiliary_span(Ast_Error(e)); s != nil {
			aux = span_text(s^)
		}
		return fmt.tprintf(
			"parse\t%s\t%s\t%s",
			ast_error_kind_name(&Ast_Error(e).kind),
			span_text((&Ast_Error(e).span)^),
			aux,
		)
	case Regex_Syntax_Error_Translate:
		return fmt.tprintf(
			"translate\t%s\t%s\t-",
			hir_error_kind_debug_names[(&Hir_Error(e).kind)^],
			span_text((&Hir_Error(e).span)^),
		)
	}
	return "ok"
}

// ---- Golden tests ----

// Every pattern of hirs.tsv translates, with its row's options, to the oracle's
// `Hir` and properties, and frees without a leak.
@(test)
port__hir__translate__hirs_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/syntax_hir_translate/hirs.tsv")
	if !ok {
		return
	}
	testing.expect(t, len(lines) > 4000, "hirs.tsv has too few patterns")
	failures := 0
	for line, i in lines {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		cols := strings.split(line, "\t", context.temp_allocator)
		if len(cols) != 3 {
			testing.expectf(t, false, "hirs.tsv:%d: bad row", i + 1)
			failures += 1
			continue
		}
		pattern, pattern_ok := unhex(cols[0])
		p, opts_ok := row_parser(cols[1])
		if !pattern_ok || !opts_ok {
			if opts_ok {
				regex_syntax_parser_destroy(&p)
			}
			testing.expectf(t, false, "hirs.tsv:%d: bad row", i + 1)
			failures += 1
			continue
		}
		hir, err := regex_syntax_parser_parse(&p, pattern)
		got: string
		if err != nil {
			got = fmt.tprintf("error %s", error_columns(err))
		} else {
			got = dump_text(&hir)
			hir_destroy(&hir, p.hir.allocator)
		}
		regex_syntax_parser_destroy(&p)
		if got != cols[2] {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(
					t,
					false,
					"hirs.tsv:%d: %q %s\n  want %s\n  got  %s",
					i + 1,
					pattern,
					cols[1],
					cols[2],
					got,
				)
			}
		}
	}
	testing.expectf(t, failures == 0, "%d of %d patterns differ", failures, len(lines))
}

// Every pattern of errors.tsv fails, with its row's options, at the oracle's
// stage with its error kind, span and auxiliary span; a `compile` row's
// syntax is fine (its size limit belongs to the compiler).
@(test)
port__hir__translate__errors_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/syntax_hir_translate/errors.tsv")
	if !ok {
		return
	}
	testing.expect(t, len(lines) > 1000, "errors.tsv has too few patterns")
	failures := 0
	for line, i in lines {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		cols := strings.split(line, "\t", context.temp_allocator)
		if len(cols) != 7 {
			testing.expectf(t, false, "errors.tsv:%d: bad row", i + 1)
			failures += 1
			continue
		}
		pattern, pattern_ok := unhex(cols[0])
		p, opts_ok := row_parser(cols[1])
		if !pattern_ok || !opts_ok {
			if opts_ok {
				regex_syntax_parser_destroy(&p)
			}
			testing.expectf(t, false, "errors.tsv:%d: bad row", i + 1)
			failures += 1
			continue
		}
		hir, err := regex_syntax_parser_parse(&p, pattern)
		if err == nil {
			hir_destroy(&hir, p.hir.allocator)
		}
		regex_syntax_parser_destroy(&p)
		want := strings.join(cols[2:6], "\t", context.temp_allocator)
		got := error_columns(err)
		if cols[2] == "compile" {
			want = "ok"
		}
		if got != want {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(
					t,
					false,
					"errors.tsv:%d: %q %s\n  want %s\n  got  %s",
					i + 1,
					pattern,
					cols[1],
					want,
					got,
				)
			}
		}
	}
	testing.expectf(t, failures == 0, "%d of %d patterns differ", failures, len(lines))
}

// The pattern the hir oracle wrote for a classes.tsv query (its
// `Query::pattern`). Returns memory from the temp allocator.
class_pattern :: proc(kind, a, b: string, fold, negate: bool) -> (pattern: string, ok: bool) {
	sb := strings.builder_make(context.temp_allocator)
	if fold {
		strings.write_string(&sb, "(?i)")
	}
	switch kind {
	case "o":
		strings.write_string(&sb, "\\P" if negate else "\\p")
		strings.write_string(&sb, unhex(a) or_return)
	case "b":
		strings.write_string(&sb, "\\P{" if negate else "\\p{")
		strings.write_string(&sb, unhex(a) or_return)
		strings.write_byte(&sb, '}')
	case "v":
		strings.write_string(&sb, "\\P{" if negate else "\\p{")
		strings.write_string(&sb, unhex(a) or_return)
		strings.write_byte(&sb, '=')
		strings.write_string(&sb, unhex(b) or_return)
		strings.write_byte(&sb, '}')
	case "p":
		if len(a) != 1 {
			return "", false
		}
		strings.write_byte(&sb, '\\')
		strings.write_byte(&sb, a[0] - 'a' + 'A' if negate else a[0])
	case:
		return "", false
	}
	return strings.to_string(sb), true
}

// FNV-1a 64 of a Unicode class's ranges, as classes.tsv writes it.
class_result :: proc(h: ^Hir) -> string {
	switch &k in (&h.kind) {
	case Class:
		switch &c in k {
		case Hir_Class_Unicode:
			rs := hir_class_unicode_ranges(&c)
			return fmt.tprintf("class:%d:%016x", len(rs), fnv_ranges(rs))
		case Class_Bytes:
			if len(class_bytes_ranges(&c)) == 0 {
				return "fail"
			}
		}
	case Hir_Literal:
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "literal:x")
		write_hex(&b, ([]u8)(k))
		return strings.to_string(b)
	case Hir_Kind_Empty, Look, Hir_Repetition, Capture, Hir_Kind_Concat, Hir_Kind_Alternation:
	}
	return "unexpected HIR"
}

// Every class query of testdata/syntax_hir/classes.tsv, written as the hir
// oracle wrote it (with `(?i)` and `\P`/`\D`/`\S`/`\W` for the flags), parses
// through the whole parser to the oracle's class or translation error.
@(test)
port__hir__translate__classes_equal_the_crates :: proc(t: ^testing.T) {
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
		flags_ := cols[3]
		pattern, pattern_ok := class_pattern(
			cols[0],
			cols[1],
			cols[2],
			strings.contains_rune(flags_, 'i'),
			strings.contains_rune(flags_, 'n'),
		)
		got := "bad row"
		if pattern_ok {
			hir, err := parse(pattern)
			switch e in err {
			case nil:
				got = class_result(&hir)
				hir_destroy(&hir, context.allocator)
			case Regex_Syntax_Error_Translate:
				got = fmt.tprintf("err:%s", hir_error_kind_debug_names[(&Hir_Error(e).kind)^])
			case Regex_Syntax_Error_Parse:
				got = fmt.tprintf("parse error %s", ast_error_kind_name(&Ast_Error(e).kind))
			}
		}
		if got != cols[4] {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(t, false, "classes.tsv:%d: %q\n  want %s\n  got  %s", i + 1, pattern, cols[4], got)
			}
		}
	}
	testing.expectf(t, failures == 0, "%d of %d queries differ", failures, len(lines))
}

// ---- Tests that the corpus cannot hold ----

// Translates a hand-built `Ast` with a default translator; the tree comes
// from `context.allocator` and is destroyed here.
translate_ast :: proc(ast_: ^Ast) -> (hir: Hir, err: Hir_Error) {
	trans := translator_make()
	defer translator_destroy(&trans)
	defer ast_destroy(ast_, context.allocator)
	return translator_translate(&trans, "", ast_)
}

@(test)
port__hir__translate__tests__regression_alt_empty_concat :: proc(t: ^testing.T) {
	testkit.begin(t)
	span := ast_span_splat(Position{0, 0, 0})
	concat_asts := make([dynamic]Ast)
	alt_asts := make([dynamic]Ast)
	append(&alt_asts, new_clone(Concat{span = span, asts = concat_asts}))
	ast_: Ast = new_clone(Alternation{span = span, asts = alt_asts})

	hir, err := translate_ast(&ast_)
	defer hir_destroy(&hir, context.allocator)
	want := hir_empty()
	defer hir_destroy(&want, context.allocator)
	testing.expect_value(t, err, nil)
	testing.expect(t, hir_equal(&hir, &want))
}

@(test)
port__hir__translate__tests__regression_empty_alt :: proc(t: ^testing.T) {
	testkit.begin(t)
	span := ast_span_splat(Position{0, 0, 0})
	alt_asts := make([dynamic]Ast)
	concat_asts := make([dynamic]Ast)
	append(&concat_asts, new_clone(Alternation{span = span, asts = alt_asts}))
	ast_: Ast = new_clone(Concat{span = span, asts = concat_asts})

	hir, err := translate_ast(&ast_)
	defer hir_destroy(&hir, context.allocator)
	want := hir_fail()
	defer hir_destroy(&want, context.allocator)
	testing.expect_value(t, err, nil)
	testing.expect(t, hir_equal(&hir, &want))
}

@(test)
port__hir__translate__tests__regression_singleton_alt :: proc(t: ^testing.T) {
	testkit.begin(t)
	span := ast_span_splat(Position{0, 0, 0})
	alt_asts := make([dynamic]Ast)
	append(&alt_asts, ast_dot(span))
	concat_asts := make([dynamic]Ast)
	append(&concat_asts, new_clone(Alternation{span = span, asts = alt_asts}))
	ast_: Ast = new_clone(Concat{span = span, asts = concat_asts})

	hir, err := translate_ast(&ast_)
	defer hir_destroy(&hir, context.allocator)
	want := hir_dot(Dot_Any_Char_Except_LF{})
	defer hir_destroy(&want, context.allocator)
	testing.expect_value(t, err, nil)
	testing.expect(t, hir_equal(&hir, &want))
}

// See: https://bugs.chromium.org/p/oss-fuzz/issues/detail?id=63168
@(test)
port__hir__translate__tests__regression_fuzz_match :: proc(t: ^testing.T) {
	testkit.begin(t)
	pat := "[(\u0006 \x00-\U000afdf5]  \x00 "
	pb := PARSE_PARSER_BUILDER_DEFAULT
	parse_parser_builder_octal(&pb, false)
	parse_parser_builder_ignore_whitespace(&pb, true)
	parser := parse_parser_builder_build(&pb)
	defer parse_parser_destroy(&parser)
	ast_, ast_err := parse_parser_parse(&parser, pat)
	defer ast_destroy(&ast_, context.allocator)
	if !testing.expect_value(t, ast_err, nil) {
		return
	}
	tb := TRANSLATOR_BUILDER_DEFAULT
	translator_builder_utf8(&tb, true)
	translator_builder_case_insensitive(&tb, false)
	translator_builder_multi_line(&tb, false)
	translator_builder_dot_matches_new_line(&tb, false)
	translator_builder_swap_greed(&tb, true)
	translator_builder_unicode(&tb, true)
	trans := translator_builder_build(&tb)
	defer translator_destroy(&trans)
	hir, err := translator_translate(&trans, pat, &ast_)
	defer hir_destroy(&hir, context.allocator)
	if !testing.expect_value(t, err, nil) {
		return
	}

	subs := make([dynamic]Hir)
	append(
		&subs,
		hir_class(Class(hir_class_unicode_make([]Class_Unicode_Range{class_unicode_range_make(0, 0xafdf5)}))),
	)
	lit := make([]u8, 1)
	lit[0] = 0
	append(&subs, hir_literal(lit))
	want := hir_concat(subs)
	defer hir_destroy(&want, context.allocator)
	testing.expect(t, hir_equal(&hir, &want))
}

// See: https://bugs.chromium.org/p/oss-fuzz/issues/detail?id=63155
@(test)
port__hir__translate__tests__regression_fuzz_difference1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	pat := `\W\W|\W[^\v--\W\W\P{Script_Extensions:Pau_Cin_Hau}\u10A1A1-\U{3E3E3}--~~~~--~~~~~~~~------~~~~~~--~~~~~~]*`
	// shouldn't panic (the test's `t` parses with octal on).
	b := PARSER_BUILDER_DEFAULT
	parser_builder_octal(&b, true)
	p := parser_builder_build(&b)
	defer regex_syntax_parser_destroy(&p)
	hir, err := regex_syntax_parser_parse(&p, pat)
	testing.expect_value(t, err, nil)
	hir_destroy(&hir, context.allocator)
}

// See: https://bugs.chromium.org/p/oss-fuzz/issues/detail?id=63153
@(test)
port__hir__translate__tests__regression_fuzz_char_decrement1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	pat := "w[w[^w?\rw\rw[^w?\rw[^w?\rw[^w?\rw[^w?\rw[^w?\rw[^w?\r\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00w?\rw[^w?\rw[^w?\rw[^w\x00\x00\u0001\x00]\x00\x00-*\x00]\x00\x00\x00\x00\x00\x00\u0001\x00]\x00\x00-*\x00]\x00\x00\x00\x00\x00\u0001\x00]\x00\x00\x00\x00\x00\x00\x00\x00\x00*\x00\x00\u0001\x00]\x00\x00-*\x00][^w?\rw[^w?\rw[^w?\rw[^w?\rw[^w?\rw[^w?\rw[^w\x00\x00\u0001\x00]\x00\x00-*\x00]\x00\x00\x00\x00\x00\x00\u0001\x00]\x00\x00-*\x00]\x00\x00\x00\x00\x00\u0001\x00]\x00\x00\x00\x00\x00\x00\x00\x00\x00x\x00\x00\u0001\x00]\x00\x00-*\x00]\x00\x00\x00\x00\x00\x00\x00\x00\x00*??\x00\u007f{2}\u0010??\x00\x00\x00\x00\x00\x00\x00\x00\x00\u0003\x00\x00\x00}\x00-*\x00]\x00\x00\x00\x00\x00\x00\u0001\x00]\x00\x00-*\x00]\x00\x00\x00\x00\x00\x00\u0001\x00]\x00\x00-*\x00]\x00\x00\x00\x00\x00\u0001\x00]\x00\x00-*\x00]\x00\x00\x00\x00\x00\x00\x00\u0001\x00]\x00\u0001\u0001H-i]-]\x00\x00\x00\x00\u0001\x00]\x00\x00\x00\u0001\x00]\x00\x00-*\x00\x00\x00\x00\u00019-\u007f]\x00'|-\u007f]\x00'|(?i-ux)[-\u007f]\x00'\u0003\x00\x00\x00}\x00-*\x00]<D\x00\x00\x00\x00\x00\x00\u0001]\x00\x00\x00\x00]\x00\x00-*\x00]\x00\x00 "
	// shouldn't panic (the test's `t` parses with octal on).
	b := PARSER_BUILDER_DEFAULT
	parser_builder_octal(&b, true)
	p := parser_builder_build(&b)
	defer regex_syntax_parser_destroy(&p)
	hir, err := regex_syntax_parser_parse(&p, pat)
	testing.expect_value(t, err, nil)
	hir_destroy(&hir, context.allocator)
}

// The builders' defaults, and each setter's effect on the flags (`unicode`
// is the one whose `false` is the explicit state).
@(test)
port__hir__translate__builder_defaults_and_setters :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := TRANSLATOR_BUILDER_DEFAULT
	testing.expect_value(t, b.utf8, true)
	testing.expect_value(t, b.line_terminator, '\n')
	testing.expect_value(t, b.flags.case_insensitive, nil)
	testing.expect_value(t, b.flags.unicode, nil)

	translator_builder_case_insensitive(
		translator_builder_multi_line(
			translator_builder_dot_matches_new_line(
				translator_builder_crlf(
					translator_builder_swap_greed(translator_builder_unicode(&b, false), true),
					true,
				),
				true,
			),
			true,
		),
		true,
	)
	translator_builder_utf8(translator_builder_line_terminator(&b, 0), false)
	testing.expect_value(t, b.utf8, false)
	testing.expect_value(t, b.line_terminator, 0)
	testing.expect_value(t, b.flags.case_insensitive, true)
	testing.expect_value(t, b.flags.multi_line, true)
	testing.expect_value(t, b.flags.dot_matches_new_line, true)
	testing.expect_value(t, b.flags.crlf, true)
	testing.expect_value(t, b.flags.swap_greed, true)
	testing.expect_value(t, b.flags.unicode, false)

	translator_builder_case_insensitive(&b, false)
	translator_builder_unicode(&b, true)
	testing.expect_value(t, b.flags.case_insensitive, nil)
	testing.expect_value(t, b.flags.unicode, nil)

	pb := PARSER_BUILDER_DEFAULT
	parser_builder_nest_limit(&pb, 7)
	parser_builder_octal(&pb, true)
	parser_builder_ignore_whitespace(&pb, true)
	parser_builder_utf8(&pb, false)
	parser_builder_line_terminator(&pb, 'x')
	parser_builder_unicode(&pb, false)
	testing.expect_value(t, pb.ast.nest_limit, 7)
	testing.expect_value(t, pb.ast.octal, true)
	testing.expect_value(t, pb.ast.ignore_whitespace, true)
	testing.expect_value(t, pb.hir.utf8, false)
	testing.expect_value(t, pb.hir.line_terminator, 'x')
	testing.expect_value(t, pb.hir.flags.unicode, false)
}

// A translator that failed inside a flag group translates the next pattern with
// its own flags, and nothing leaks.
@(test)
port__hir__translate__translator_is_reusable_after_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	trans := translator_make()
	defer translator_destroy(&trans)

	bad_pattern := `(a(?-u:\xFF)b|c)`
	bad_parser := parse_parser_make()
	bad_ast, ast_err := parse_parser_parse(&bad_parser, bad_pattern)
	parse_parser_destroy(&bad_parser)
	testing.expect_value(t, ast_err, nil)
	_, err := translator_translate(&trans, bad_pattern, &bad_ast)
	ast_destroy(&bad_ast, context.allocator)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, Hir_Error_Kind.Invalid_Utf8)
	}
	testing.expect_value(t, len(trans.stack), 0)
	testing.expect(t, trans.flags.unicode == nil)

	// With Unicode still off, `.` would match invalid UTF-8.
	parser := parse_parser_make()
	ast_, ast_err2 := parse_parser_parse(&parser, ".")
	parse_parser_destroy(&parser)
	defer ast_destroy(&ast_, context.allocator)
	testing.expect_value(t, ast_err2, nil)
	hir, err2 := translator_translate(&trans, ".", &ast_)
	defer hir_destroy(&hir, trans.allocator)
	testing.expect_value(t, err2, nil)
	_, is_class := hir.kind.(Class)
	testing.expect(t, is_class)
}

// The free `parse` uses the default options: octal is off and UTF-8 on.
@(test)
port__parser__parse_uses_the_default_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, err := parse(`\1`)
	e, is_ast := err.(Regex_Syntax_Error_Parse)
	if testing.expect(t, is_ast) {
		testing.expect_value(t, ast_error_kind_name(&Ast_Error(e).kind), "UnsupportedBackreference")
	}
	_, err2 := parse(`(?-u)\xFF`)
	_, is_hir := err2.(Regex_Syntax_Error_Translate)
	testing.expect(t, is_hir)
	hir, err3 := parse(`\pL`)
	defer hir_destroy(&hir, context.allocator)
	testing.expect_value(t, err3, nil)
}
