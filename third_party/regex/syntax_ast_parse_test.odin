#+test
#+private file
package mln_third_party_regex

// Every pattern of testdata/syntax_ast (the patterns of regex-syntax 0.8.12's
// own parser tests with their options) and testdata/syntax_ast_parse parses to
// that crate's tree and comments, or fails with its error kind, spans and text.
// Each README says how its goldens are made.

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

// The string token of `s`, as the oracle writes it.
hex_token :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, 'x')
	for i in 0 ..< len(s) {
		fmt.sbprintf(&b, "%02x", s[i])
	}
	return strings.to_string(b)
}

// A parser builder from a golden options token: `-`, or the letters `w`
// (ignore_whitespace), `o` (octal), `e` (empty_min_range) and `n<limit>`
// (nest_limit).
builder_from_options :: proc(tok: string) -> (b: Parse_Parser_Builder, ok: bool) {
	b = PARSE_PARSER_BUILDER_DEFAULT
	if tok == "-" {
		return b, true
	}
	rest := tok
	for len(rest) > 0 {
		switch rest[0] {
		case 'w':
			parse_parser_builder_ignore_whitespace(&b, true)
			rest = rest[1:]
		case 'o':
			parse_parser_builder_octal(&b, true)
			rest = rest[1:]
		case 'e':
			parse_parser_builder_empty_min_range(&b, true)
			rest = rest[1:]
		case 'n':
			limit := strconv.parse_u64(rest[1:], 10) or_return
			parse_parser_builder_nest_limit(&b, u32(limit))
			rest = ""
		case:
			return b, false
		}
	}
	return b, true
}

// An enum member as the oracle writes it: its name without underscores.
variant_name :: proc(v: $E) -> string {
	s, _ := strings.remove_all(fmt.tprint(v), "_", context.temp_allocator)
	return s
}

// `o,l,c-o,l,c`, as the oracle writes a span.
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

// The dump: the oracle's prefix notation, one token per item.

Dump :: [dynamic]string

dump_bool :: proc(out: ^Dump, v: bool) {
	append(out, "1" if v else "0")
}

dump_int :: proc(out: ^Dump, v: int) {
	append(out, fmt.tprint(v))
}

dump_flags :: proc(out: ^Dump, f: ^Ast_Flags) {
	append(out, span_text(f.span))
	dump_int(out, len(f.items))
	for item in f.items {
		append(out, span_text(item.span))
		switch k in item.kind {
		case Flags_Item_Kind_Negation:
			append(out, "Negation")
		case Flag:
			append(out, "Flag")
			append(out, variant_name(k))
		}
	}
}

dump_literal :: proc(out: ^Dump, lit: ^Ast_Literal) {
	append(out, span_text(lit.span))
	switch k in lit.kind {
	case Literal_Kind_Verbatim:
		append(out, "Verbatim")
	case Literal_Kind_Meta:
		append(out, "Meta")
	case Literal_Kind_Superfluous:
		append(out, "Superfluous")
	case Literal_Kind_Octal:
		append(out, "Octal")
	case Literal_Kind_Hex_Fixed:
		append(out, "HexFixed")
		append(out, variant_name(Hex_Literal_Kind(k)))
	case Literal_Kind_Hex_Brace:
		append(out, "HexBrace")
		append(out, variant_name(Hex_Literal_Kind(k)))
	case Special_Literal_Kind:
		append(out, "Special")
		append(out, variant_name(k))
	}
	dump_int(out, int(lit.c))
}

dump_class_unicode :: proc(out: ^Dump, x: ^Ast_Class_Unicode) {
	append(out, span_text(x.span))
	dump_bool(out, x.negated)
	switch k in x.kind {
	case rune:
		append(out, "OneLetter")
		dump_int(out, int(k))
	case string:
		append(out, "Named")
		append(out, hex_token(k))
	case Class_Unicode_Kind_Named_Value:
		append(out, "NamedValue")
		append(out, variant_name(k.op))
		append(out, hex_token(k.name))
		append(out, hex_token(k.value))
	}
}

dump_class_perl :: proc(out: ^Dump, x: ^Class_Perl) {
	append(out, span_text(x.span))
	append(out, variant_name(x.kind))
	dump_bool(out, x.negated)
}

dump_class_ascii :: proc(out: ^Dump, x: ^Class_Ascii) {
	append(out, span_text(x.span))
	append(out, variant_name(x.kind))
	dump_bool(out, x.negated)
}

dump_class_bracketed :: proc(out: ^Dump, x: ^Class_Bracketed) {
	append(out, span_text(x.span))
	dump_bool(out, x.negated)
	dump_class_set(out, &x.kind)
}

dump_class_set :: proc(out: ^Dump, set: ^Class_Set) {
	switch &s in set^ {
	case Class_Set_Item:
		append(out, "Item")
		dump_class_set_item(out, &s)
	case Class_Set_Binary_Op:
		append(out, "BinaryOp")
		append(out, span_text(s.span))
		append(out, variant_name(s.kind))
		dump_class_set(out, s.lhs)
		dump_class_set(out, s.rhs)
	}
}

dump_class_set_item :: proc(out: ^Dump, item: ^Class_Set_Item) {
	switch &x in item^ {
	case Ast_Span:
		append(out, "Empty")
		append(out, span_text(x))
	case Ast_Literal:
		append(out, "Literal")
		dump_literal(out, &x)
	case Class_Set_Range:
		append(out, "Range")
		append(out, span_text(x.span))
		dump_literal(out, &x.start)
		dump_literal(out, &x.end)
	case Class_Ascii:
		append(out, "Ascii")
		dump_class_ascii(out, &x)
	case Ast_Class_Unicode:
		append(out, "Unicode")
		dump_class_unicode(out, &x)
	case Class_Perl:
		append(out, "Perl")
		dump_class_perl(out, &x)
	case ^Class_Bracketed:
		append(out, "Bracketed")
		dump_class_bracketed(out, x)
	case Class_Set_Union:
		append(out, "Union")
		append(out, span_text(x.span))
		dump_int(out, len(x.items))
		for &it in x.items {
			dump_class_set_item(out, &it)
		}
	}
}

dump_ast :: proc(out: ^Dump, a: ^Ast) {
	switch x in a^ {
	case Ast_Empty:
		append(out, "Empty")
		append(out, span_text((^Ast_Span)(x)^))
	case ^Set_Flags:
		append(out, "Flags")
		append(out, span_text(x.span))
		dump_flags(out, &x.flags)
	case ^Ast_Literal:
		append(out, "Literal")
		dump_literal(out, x)
	case Ast_Dot:
		append(out, "Dot")
		append(out, span_text((^Ast_Span)(x)^))
	case ^Assertion:
		append(out, "Assertion")
		append(out, span_text(x.span))
		append(out, variant_name(x.kind))
	case ^Ast_Class_Unicode:
		append(out, "ClassUnicode")
		dump_class_unicode(out, x)
	case ^Class_Perl:
		append(out, "ClassPerl")
		dump_class_perl(out, x)
	case ^Class_Bracketed:
		append(out, "ClassBracketed")
		dump_class_bracketed(out, x)
	case ^Ast_Repetition:
		append(out, "Repetition")
		append(out, span_text(x.span))
		append(out, span_text(x.op.span))
		switch k in x.op.kind {
		case Repetition_Kind_Zero_Or_One:
			append(out, "ZeroOrOne")
		case Repetition_Kind_Zero_Or_More:
			append(out, "ZeroOrMore")
		case Repetition_Kind_One_Or_More:
			append(out, "OneOrMore")
		case Repetition_Range:
			switch r in k {
			case Repetition_Range_Exactly:
				append(out, "Exactly")
				dump_int(out, int(r))
			case Repetition_Range_At_Least:
				append(out, "AtLeast")
				dump_int(out, int(r))
			case Repetition_Range_Bounded:
				append(out, "Bounded")
				dump_int(out, int(r.min))
				dump_int(out, int(r.max))
			}
		}
		dump_bool(out, x.greedy)
		dump_ast(out, x.ast)
	case ^Group:
		append(out, "Group")
		append(out, span_text(x.span))
		switch &k in x.kind {
		case u32:
			append(out, "CaptureIndex")
			dump_int(out, int(k))
		case Group_Kind_Capture_Name:
			append(out, "CaptureName")
			dump_bool(out, k.starts_with_p)
			append(out, span_text(k.name.span))
			append(out, hex_token(k.name.name))
			dump_int(out, int(k.name.index))
		case Ast_Flags:
			append(out, "NonCapturing")
			dump_flags(out, &k)
		}
		dump_ast(out, x.ast)
	case ^Alternation:
		append(out, "Alternation")
		append(out, span_text(x.span))
		dump_int(out, len(x.asts))
		for &child in x.asts {
			dump_ast(out, &child)
		}
	case ^Concat:
		append(out, "Concat")
		append(out, span_text(x.span))
		dump_int(out, len(x.asts))
		for &child in x.asts {
			dump_ast(out, &child)
		}
	}
}

// The oracle's dump of a parse: the comment count, each comment's span and
// text, then the tree. Returns memory from the temp allocator.
dump_with_comments :: proc(wc: ^With_Comments) -> string {
	out := make(Dump, context.temp_allocator)
	dump_int(&out, len(wc.comments))
	for c in wc.comments {
		append(&out, span_text(c.span))
		append(&out, hex_token(c.comment))
	}
	dump_ast(&out, &wc.ast)
	return strings.join(out[:], " ", context.temp_allocator)
}

// The oracle's token of an error kind: its name, with `:<span>` for the
// original span of the duplicate and repeated-negation kinds and `:<limit>` for
// the nest limit.
error_kind_token :: proc(kind: ^Ast_Error_Kind) -> string {
	switch k in kind^ {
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
		return fmt.tprintf("FlagDuplicate:%s", span_text(k.original))
	case Ast_Error_Kind_Flag_Repeated_Negation:
		return fmt.tprintf("FlagRepeatedNegation:%s", span_text(k.original))
	case Ast_Error_Kind_Flag_Unexpected_Eof:
		return "FlagUnexpectedEof"
	case Ast_Error_Kind_Flag_Unrecognized:
		return "FlagUnrecognized"
	case Ast_Error_Kind_Group_Name_Duplicate:
		return fmt.tprintf("GroupNameDuplicate:%s", span_text(k.original))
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
		return fmt.tprintf("NestLimitExceeded:%d", k)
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

// The goldens of both corpora: `testdata/<dir>/<name>`.
GOLDEN_DIRS :: [?]string{"syntax_ast", "syntax_ast_parse"}

// Every pattern of both asts.tsv files parses, with its row's options, to
// the crate's tree and comments, and both free without a leak.
@(test)
port__ast__parse__asts_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	total, failures := 0, 0
	for dir in GOLDEN_DIRS {
		name := fmt.tprintf("testdata/%s/asts.tsv", dir)
		lines := read_lines(t, name) or_continue
		for line, i in lines {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			total += 1
			cols := strings.split(line, "\t", context.temp_allocator)
			if !testing.expectf(t, len(cols) >= 3, "%s:%d: %d columns", name, i + 1, len(cols)) {
				failures += 1
				continue
			}
			pattern, pattern_ok := unhex(cols[0])
			b, options_ok := builder_from_options(cols[1])
			if !testing.expectf(t, pattern_ok && options_ok, "%s:%d: unreadable row", name, i + 1) {
				failures += 1
				continue
			}
			parser := parse_parser_builder_build(&b)
			defer parse_parser_destroy(&parser)
			wc, err := parse_parser_parse_with_comments(&parser, pattern)
			defer with_comments_destroy(&wc, parser.allocator)
			if err != nil {
				failures += 1
				if failures <= MAX_REPORTED {
					testing.expectf(
						t,
						false,
						"%s:%d: %q (%s) fails with %s at %s",
						name,
						i + 1,
						pattern,
						cols[1],
						error_kind_token(&err.kind),
						span_text(err.span),
					)
				}
				continue
			}
			got := dump_with_comments(&wc)
			if got != cols[2] {
				failures += 1
				if failures <= MAX_REPORTED {
					testing.expectf(
						t,
						false,
						"%s:%d: %q (%s) parses as\n%s\nnot\n%s",
						name,
						i + 1,
						pattern,
						cols[1],
						got,
						cols[2],
					)
				}
			}
		}
	}
	testing.expect(t, total > 900, "the asts.tsv files have too few patterns")
	testing.expectf(t, failures == 0, "%d of %d patterns differ", failures, total)
}

// Every pattern of both errors.tsv files fails, with its row's options, with
// the crate's error kind, span, auxiliary span and text, and leaves nothing
// behind once the parser is destroyed.
@(test)
port__ast__parse__errors_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	total, failures := 0, 0
	for dir in GOLDEN_DIRS {
		name := fmt.tprintf("testdata/%s/errors.tsv", dir)
		lines := read_lines(t, name) or_continue
		for line, i in lines {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			total += 1
			cols := strings.split(line, "\t", context.temp_allocator)
			if !testing.expectf(t, len(cols) == 6, "%s:%d: %d columns", name, i + 1, len(cols)) {
				failures += 1
				continue
			}
			pattern, pattern_ok := unhex(cols[0])
			b, options_ok := builder_from_options(cols[1])
			if !testing.expectf(t, pattern_ok && options_ok, "%s:%d: unreadable row", name, i + 1) {
				failures += 1
				continue
			}
			parser := parse_parser_builder_build(&b)
			defer parse_parser_destroy(&parser)
			wc, err := parse_parser_parse_with_comments(&parser, pattern)
			defer with_comments_destroy(&wc, parser.allocator)
			if err == nil {
				failures += 1
				if failures <= MAX_REPORTED {
					testing.expectf(t, false, "%s:%d: %q (%s) parses, not fails", name, i + 1, pattern, cols[1])
				}
				continue
			}
			kind := error_kind_token(&err.kind)
			span := span_text(err.span)
			aux := ast_error_auxiliary_span(err)
			aux_text := "-" if aux == nil else span_text(aux^)
			text := strings.builder_make(context.temp_allocator)
			ast_error_kind_format(&text, &err.kind)
			if err.pattern != pattern ||
			   kind != cols[2] ||
			   span != cols[3] ||
			   aux_text != cols[4] ||
			   strings.to_string(text) != cols[5] {
				failures += 1
				if failures <= MAX_REPORTED {
					testing.expectf(
						t,
						false,
						"%s:%d: %q (%s) fails with %s %s %s %q, not %s %s %s %q",
						name,
						i + 1,
						pattern,
						cols[1],
						kind,
						span,
						aux_text,
						strings.to_string(text),
						cols[2],
						cols[3],
						cols[4],
						cols[5],
					)
				}
			}
		}
	}
	testing.expect(t, total > 300, "the errors.tsv files have too few patterns")
	testing.expectf(t, failures == 0, "%d of %d patterns differ", failures, total)
}

// Each setter sets its option and returns the builder.
@(test)
port__ast__parse__parser_builder_defaults_and_setters :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := PARSE_PARSER_BUILDER_DEFAULT
	testing.expect_value(t, b, PARSE_PARSER_BUILDER_DEFAULT)
	testing.expect_value(t, b.nest_limit, 250)
	testing.expect(t, !b.octal)
	testing.expect(t, !b.ignore_whitespace)
	testing.expect(t, !b.empty_min_range)
	testing.expect(t, parse_parser_builder_nest_limit(&b, 7) == &b)
	testing.expect(t, parse_parser_builder_octal(&b, true) == &b)
	testing.expect(t, parse_parser_builder_ignore_whitespace(&b, true) == &b)
	testing.expect(t, parse_parser_builder_empty_min_range(&b, true) == &b)
	testing.expect_value(
		t,
		b,
		Parse_Parser_Builder{ignore_whitespace = true, nest_limit = 7, octal = true, empty_min_range = true},
	)

	p := parse_parser_builder_build(&b)
	defer parse_parser_destroy(&p)
	testing.expect_value(t, p.pos, Position{offset = 0, line = 1, column = 1})
	testing.expect_value(t, p.nest_limit, 7)
	testing.expect(t, p.octal && p.empty_min_range && p.ignore_whitespace && p.initial_ignore_whitespace)

	q := parse_parser_make()
	defer parse_parser_destroy(&q)
	testing.expect_value(t, q.nest_limit, 250)
	testing.expect(t, !q.octal && !q.empty_min_range && !q.ignore_whitespace)
}

// `parse` returns the tree `parse_with_comments` does and frees the
// comments.
@(test)
port__ast__parse__parse_drops_the_comments :: proc(t: ^testing.T) {
	testkit.begin(t)
	pattern := "(?x) a # one\n b # two\n"
	with := parse_parser_make()
	defer parse_parser_destroy(&with)
	wc, wc_err := parse_parser_parse_with_comments(&with, pattern)
	defer with_comments_destroy(&wc, with.allocator)
	testing.expect(t, wc_err == nil)
	testing.expect_value(t, len(wc.comments), 2)

	without := parse_parser_make()
	defer parse_parser_destroy(&without)
	ast_, err := parse_parser_parse(&without, pattern)
	defer ast_destroy(&ast_, without.allocator)
	testing.expect(t, err == nil)
	tree := make(Dump, context.temp_allocator)
	dump_ast(&tree, &ast_)
	want := make(Dump, context.temp_allocator)
	dump_ast(&want, &wc.ast)
	testing.expect_value(
		t,
		strings.join(tree[:], " ", context.temp_allocator),
		strings.join(want[:], " ", context.temp_allocator),
	)
}

// Each invalid byte reads as one U+FFFD character one byte wide, so the parse
// never indexes inside a sequence.
@(test)
port__ast__parse__invalid_utf8_reads_as_replacement_chars :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := parse_parser_make()
	defer parse_parser_destroy(&p)
	ast_, err := parse_parser_parse(&p, "a\xffb")
	defer ast_destroy(&ast_, p.allocator)
	testing.expect(t, err == nil)
	tree := make(Dump, context.temp_allocator)
	dump_ast(&tree, &ast_)
	testing.expect_value(
		t,
		strings.join(tree[:], " ", context.temp_allocator),
		"Concat 0,1,1-3,1,4 3 Literal 0,1,1-1,1,2 Verbatim 97 Literal 1,1,2-2,1,3 Verbatim 65533 Literal 2,1,3-3,1,4 Verbatim 98",
	)

	q := parse_parser_make()
	defer parse_parser_destroy(&q)
	_, class_err := parse_parser_parse(&q, "[\xff")
	testing.expect(t, class_err != nil)
	if class_err != nil {
		testing.expect_value(t, error_kind_token(&class_err.kind), "ClassUnclosed")
		testing.expect_value(t, span_text(class_err.span), "0,1,1-1,1,2")
	}
}

// A failed parse leaves its open groups and classes on the parser's stacks;
// destroying the parser frees them.
@(test)
port__ast__parse__failed_parse_state_is_freed_on_destroy :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := parse_parser_make()
	defer parse_parser_destroy(&p)
	_, err := parse_parser_parse(&p, "(?P<a>x|(y[a-z&&[^b]")
	testing.expect(t, err != nil)
	testing.expect(t, len(p.stack_group) > 0)
	testing.expect(t, len(p.stack_class) > 0)
	testing.expect_value(t, len(p.capture_names), 1)
}

// Each parse starts anew: capture indices restart, and the names of an earlier
// parse are no duplicates, whether it failed or not.
@(test)
port__ast__parse__tests__parser_can_be_reused :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := parse_parser_make()
	defer parse_parser_destroy(&p)
	first: string
	for pattern in ([]string{"a", "a", "b+", "(a)", "(a)", "(?P<foo>a)", "(?P<foo>a)", "(?<bar>a)", "(?<bar>(["}) {
		ast_, err := parse_parser_parse(&p, pattern)
		defer ast_destroy(&ast_, p.allocator)
		testing.expect_value(t, err == nil, pattern != "(?<bar>([")
		if pattern != "(a)" {
			continue
		}
		dump := make(Dump, context.temp_allocator)
		dump_ast(&dump, &ast_)
		text := strings.join(dump[:], " ", context.temp_allocator)
		testing.expect_value(t, text, first if first != "" else text)
		first = text
	}
	ast_, err := parse_parser_parse(&p, "(?<bar>a)")
	defer ast_destroy(&ast_, p.allocator)
	testing.expect(t, err == nil)
}
