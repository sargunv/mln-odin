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
import "core:sys/posix"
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
// Returns memory from `allocator`.
unhex :: proc(tok: string, allocator: runtime.Allocator) -> (s: string, ok: bool) {
	if !strings.has_prefix(tok, "x") {
		return "", false
	}
	if len(tok) == 1 {
		return "", true
	}
	bytes, err := hex.decode(transmute([]u8)tok[1:], allocator)
	return string(bytes), err == nil
}

// The oracle's name of an enum's member: its name here without underscores.
oracle_name :: proc(v: $E) -> string {
	s, _ := strings.remove_all(fmt.tprint(v), "_", context.temp_allocator)
	return s
}

parse_enum :: proc($E: typeid, tok: string) -> (value: E, ok: bool) {
	for v in E {
		if oracle_name(v) == tok {
			return v, true
		}
	}
	return {}, false
}

parse_position :: proc(s: string) -> (p: Position, ok: bool) {
	parts := strings.split(s, ",", context.temp_allocator)
	if len(parts) != 3 {
		return {}, false
	}
	p.offset = strconv.parse_int(parts[0], 10) or_return
	p.line = strconv.parse_int(parts[1], 10) or_return
	p.column = strconv.parse_int(parts[2], 10) or_return
	return p, true
}

parse_span :: proc(s: string) -> (span: Ast_Span, ok: bool) {
	dash := strings.index_byte(s, '-')
	if dash < 0 {
		return {}, false
	}
	span.start = parse_position(s[:dash]) or_return
	span.end = parse_position(s[dash + 1:]) or_return
	return span, true
}

// `o,l,c-o,l,c`, as the oracle writes a span.
span_text :: proc(s: ^Ast_Span) -> string {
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

// ---- The AST reader: builds an Ast from the oracle's prefix dump ----

Reader :: struct {
	tokens:    []string,
	pos:       int,
	allocator: runtime.Allocator,
	ok:        bool,
}

next :: proc(r: ^Reader) -> string {
	if r.pos >= len(r.tokens) {
		r.ok = false
		return ""
	}
	tok := r.tokens[r.pos]
	r.pos += 1
	return tok
}

next_int :: proc(r: ^Reader) -> int {
	v, ok := strconv.parse_int(next(r), 10)
	if !ok {
		r.ok = false
	}
	return v
}

next_bool :: proc(r: ^Reader) -> bool {
	switch next(r) {
	case "1":
		return true
	case "0":
		return false
	}
	r.ok = false
	return false
}

next_span :: proc(r: ^Reader) -> Ast_Span {
	s, ok := parse_span(next(r))
	if !ok {
		r.ok = false
	}
	return s
}

next_string :: proc(r: ^Reader) -> string {
	s, ok := unhex(next(r), r.allocator)
	if !ok {
		r.ok = false
	}
	return s
}

next_enum :: proc(r: ^Reader, $E: typeid) -> E {
	v, ok := parse_enum(E, next(r))
	if !ok {
		r.ok = false
	}
	return v
}

read_flags :: proc(r: ^Reader) -> Ast_Flags {
	flags_ := Ast_Flags {
		span  = next_span(r),
		items = make([dynamic]Flags_Item, r.allocator),
	}
	n := next_int(r)
	for _ in 0 ..< n {
		if !r.ok {
			break
		}
		item := Flags_Item {
			span = next_span(r),
		}
		switch next(r) {
		case "Negation":
			item.kind = Flags_Item_Kind_Negation{}
		case "Flag":
			item.kind = next_enum(r, Flag)
		case:
			r.ok = false
		}
		append(&flags_.items, item)
	}
	return flags_
}

read_literal :: proc(r: ^Reader) -> Ast_Literal {
	lit := Ast_Literal {
		span = next_span(r),
	}
	switch next(r) {
	case "Verbatim":
		lit.kind = Literal_Kind_Verbatim{}
	case "Meta":
		lit.kind = Literal_Kind_Meta{}
	case "Superfluous":
		lit.kind = Literal_Kind_Superfluous{}
	case "Octal":
		lit.kind = Literal_Kind_Octal{}
	case "HexFixed":
		lit.kind = Literal_Kind_Hex_Fixed(next_enum(r, Hex_Literal_Kind))
	case "HexBrace":
		lit.kind = Literal_Kind_Hex_Brace(next_enum(r, Hex_Literal_Kind))
	case "Special":
		lit.kind = next_enum(r, Special_Literal_Kind)
	case:
		r.ok = false
	}
	lit.c = rune(next_int(r))
	return lit
}

read_class_unicode :: proc(r: ^Reader) -> Ast_Class_Unicode {
	x := Ast_Class_Unicode {
		span    = next_span(r),
		negated = next_bool(r),
	}
	switch next(r) {
	case "OneLetter":
		x.kind = rune(next_int(r))
	case "Named":
		x.kind = next_string(r)
	case "NamedValue":
		op := next_enum(r, Class_Unicode_Op_Kind)
		name := next_string(r)
		value := next_string(r)
		x.kind = Class_Unicode_Kind_Named_Value{op, name, value}
	case:
		r.ok = false
	}
	return x
}

read_class_perl :: proc(r: ^Reader) -> Class_Perl {
	span := next_span(r)
	kind := next_enum(r, Class_Perl_Kind)
	return Class_Perl{span, kind, next_bool(r)}
}

read_class_ascii :: proc(r: ^Reader) -> Class_Ascii {
	span := next_span(r)
	kind := next_enum(r, Class_Ascii_Kind)
	return Class_Ascii{span, kind, next_bool(r)}
}

read_class_bracketed :: proc(r: ^Reader) -> Class_Bracketed {
	span := next_span(r)
	negated := next_bool(r)
	return Class_Bracketed{span, negated, read_class_set(r)}
}

read_class_set :: proc(r: ^Reader) -> Class_Set {
	switch next(r) {
	case "Item":
		return Class_Set_Item(read_class_set_item(r))
	case "BinaryOp":
		span := next_span(r)
		kind := next_enum(r, Class_Set_Binary_Op_Kind)
		lhs := new_clone(read_class_set(r), r.allocator)
		rhs := new_clone(read_class_set(r), r.allocator)
		return Class_Set_Binary_Op{span, kind, lhs, rhs}
	}
	r.ok = false
	return {}
}

read_class_set_item :: proc(r: ^Reader) -> Class_Set_Item {
	switch next(r) {
	case "Empty":
		return next_span(r)
	case "Literal":
		return read_literal(r)
	case "Range":
		span := next_span(r)
		start := read_literal(r)
		end := read_literal(r)
		return Class_Set_Range{span, start, end}
	case "Ascii":
		return read_class_ascii(r)
	case "Unicode":
		return read_class_unicode(r)
	case "Perl":
		return read_class_perl(r)
	case "Bracketed":
		return new_clone(read_class_bracketed(r), r.allocator)
	case "Union":
		u := Class_Set_Union {
			span  = next_span(r),
			items = make([dynamic]Class_Set_Item, r.allocator),
		}
		n := next_int(r)
		for _ in 0 ..< n {
			if !r.ok {
				break
			}
			append(&u.items, read_class_set_item(r))
		}
		return u
	}
	r.ok = false
	return Ast_Span{}
}

read_ast :: proc(r: ^Reader) -> Ast {
	a := r.allocator
	switch next(r) {
	case "Empty":
		return ast_empty(next_span(r), a)
	case "Flags":
		span := next_span(r)
		return new_clone(Set_Flags{span, read_flags(r)}, a)
	case "Literal":
		return new_clone(read_literal(r), a)
	case "Dot":
		return ast_dot(next_span(r), a)
	case "Assertion":
		span := next_span(r)
		return new_clone(Assertion{span, next_enum(r, Assertion_Kind)}, a)
	case "ClassUnicode":
		return new_clone(read_class_unicode(r), a)
	case "ClassPerl":
		return new_clone(read_class_perl(r), a)
	case "ClassBracketed":
		return new_clone(read_class_bracketed(r), a)
	case "Repetition":
		rep := Ast_Repetition {
			span = next_span(r),
		}
		rep.op.span = next_span(r)
		switch next(r) {
		case "ZeroOrOne":
			rep.op.kind = Repetition_Kind_Zero_Or_One{}
		case "ZeroOrMore":
			rep.op.kind = Repetition_Kind_Zero_Or_More{}
		case "OneOrMore":
			rep.op.kind = Repetition_Kind_One_Or_More{}
		case "Exactly":
			rep.op.kind = Repetition_Range(Repetition_Range_Exactly(next_int(r)))
		case "AtLeast":
			rep.op.kind = Repetition_Range(Repetition_Range_At_Least(next_int(r)))
		case "Bounded":
			m := u32(next_int(r))
			n := u32(next_int(r))
			rep.op.kind = Repetition_Range(Repetition_Range_Bounded{m, n})
		case:
			r.ok = false
		}
		rep.greedy = next_bool(r)
		rep.ast = new_clone(read_ast(r), a)
		return new_clone(rep, a)
	case "Group":
		g := Group {
			span = next_span(r),
		}
		switch next(r) {
		case "CaptureIndex":
			g.kind = u32(next_int(r))
		case "CaptureName":
			starts_with_p := next_bool(r)
			name := Capture_Name {
				span = next_span(r),
			}
			name.name = next_string(r)
			name.index = u32(next_int(r))
			g.kind = Group_Kind_Capture_Name{starts_with_p, name}
		case "NonCapturing":
			g.kind = read_flags(r)
		case:
			r.ok = false
		}
		g.ast = new_clone(read_ast(r), a)
		return new_clone(g, a)
	case "Alternation":
		alt := Alternation {
			span = next_span(r),
			asts = make([dynamic]Ast, a),
		}
		n := next_int(r)
		for _ in 0 ..< n {
			if !r.ok {
				break
			}
			append(&alt.asts, read_ast(r))
		}
		return new_clone(alt, a)
	case "Concat":
		cat := Concat {
			span = next_span(r),
			asts = make([dynamic]Ast, a),
		}
		n := next_int(r)
		for _ in 0 ..< n {
			if !r.ok {
				break
			}
			append(&cat.asts, read_ast(r))
		}
		return new_clone(cat, a)
	}
	r.ok = false
	return ast_empty({}, a)
}

// The comments and tree of an asts.tsv dump.
read_with_comments :: proc(r: ^Reader) -> With_Comments {
	wc := With_Comments {
		comments = make([dynamic]Comment, r.allocator),
	}
	n := next_int(r)
	for _ in 0 ..< n {
		if !r.ok {
			break
		}
		span := next_span(r)
		append(&wc.comments, Comment{span, next_string(r)})
	}
	wc.ast = read_ast(r)
	return wc
}

// ---- The recording visitor (the oracle's `Recorder`) ----

// Records every call as the oracle's `Recorder` does. With `fail_at >= 0`,
// the call with that index (0-based, `start` included) records itself and
// returns the events so far as the error, which ends the visit.
@(private = "package")
Trace_Visitor :: struct {
	events:  [dynamic]string, // Owned, temp memory.
	fail_at: int,
}

@(private = "package")
Trace_Error :: Maybe(string)

trace_visitor_make :: proc(fail_at: int) -> Trace_Visitor {
	return Trace_Visitor{events = make([dynamic]string, context.temp_allocator), fail_at = fail_at}
}

trace_record :: proc(self: ^Trace_Visitor, e: string) -> Trace_Error {
	k := len(self.events)
	append(&self.events, e)
	if self.fail_at == k {
		return strings.join(self.events[:], " ", context.temp_allocator)
	}
	return nil
}

FLAGS_IN_ORDER :: [?]Flag {
	.Case_Insensitive,
	.Multi_Line,
	.Dot_Matches_New_Line,
	.Swap_Greed,
	.Unicode,
	.CRLF,
	.Ignore_Whitespace,
}

// `ast_flags_flag_state` of each flag, in `Flag`'s order: `1` Some(true), `0`
// Some(false), `-` None.
flag_states :: proc(f: ^Ast_Flags) -> string {
	b := strings.builder_make(context.temp_allocator)
	for flag in FLAGS_IN_ORDER {
		state, ok := ast_flags_flag_state(f, flag)
		strings.write_byte(&b, '-' if !ok else ('1' if state else '0'))
	}
	return strings.to_string(b)
}

b01 :: proc(v: bool) -> string {
	return "1" if v else "0"
}

span_props :: proc(s: ^Ast_Span) -> string {
	return fmt.tprintf("%s/%s%s", span_text(s), b01(ast_span_is_one_line(s)), b01(ast_span_is_empty(s)))
}

literal_byte :: proc(lit: ^Ast_Literal) -> string {
	if v, ok := ast_literal_byte(lit); ok {
		return fmt.tprint(v)
	}
	return "-"
}

ast_kind_name :: proc(a: ^Ast) -> string {
	switch _ in a^ {
	case Ast_Empty:
		return "Empty"
	case ^Set_Flags:
		return "Flags"
	case ^Ast_Literal:
		return "Literal"
	case Ast_Dot:
		return "Dot"
	case ^Assertion:
		return "Assertion"
	case ^Ast_Class_Unicode:
		return "ClassUnicode"
	case ^Class_Perl:
		return "ClassPerl"
	case ^Class_Bracketed:
		return "ClassBracketed"
	case ^Ast_Repetition:
		return "Repetition"
	case ^Group:
		return "Group"
	case ^Alternation:
		return "Alternation"
	case ^Concat:
		return "Concat"
	}
	return "?"
}

ast_event :: proc(tag: string, a: ^Ast) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s:%s@%s:%s", tag, ast_kind_name(a), span_props(ast_span(a)), b01(ast_is_empty(a)))
	switch x in a^ {
	case ^Set_Flags:
		fmt.sbprintf(&b, ":%s", flag_states(&x.flags))
	case ^Ast_Literal:
		fmt.sbprintf(&b, ":%s", literal_byte(x))
	case ^Ast_Class_Unicode:
		fmt.sbprintf(&b, ":%s", b01(ast_class_unicode_is_negated(x)))
	case ^Ast_Repetition:
		if r, ok := &x.op.kind.(Repetition_Range); ok {
			fmt.sbprintf(&b, ":%s", b01(repetition_range_is_valid(&r^)))
		}
	case ^Group:
		fmt.sbprintf(&b, ":%s", b01(group_is_capturing(x)))
		if i, ok := group_capture_index(x); ok {
			fmt.sbprintf(&b, ":%d", i)
		} else {
			strings.write_string(&b, ":-")
		}
		if f := group_flags(x); f != nil {
			fmt.sbprintf(&b, ":%s", flag_states(f))
		} else {
			strings.write_string(&b, ":-")
		}
	case Ast_Empty, Ast_Dot, ^Assertion, ^Class_Perl, ^Class_Bracketed, ^Alternation, ^Concat:
	}
	return strings.to_string(b)
}

item_kind_name :: proc(item: ^Class_Set_Item) -> string {
	switch _ in item^ {
	case Ast_Span:
		return "Empty"
	case Ast_Literal:
		return "Literal"
	case Class_Set_Range:
		return "Range"
	case Class_Ascii:
		return "Ascii"
	case Ast_Class_Unicode:
		return "Unicode"
	case Class_Perl:
		return "Perl"
	case ^Class_Bracketed:
		return "Bracketed"
	case Class_Set_Union:
		return "Union"
	}
	return "?"
}

item_event :: proc(tag: string, item: ^Class_Set_Item) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%s:%s@%s", tag, item_kind_name(item), span_props(class_set_item_span(item)))
	switch &x in item^ {
	case Ast_Literal:
		fmt.sbprintf(&b, ":%s", literal_byte(&x))
	case Class_Set_Range:
		fmt.sbprintf(&b, ":%s", b01(class_set_range_is_valid(&x)))
	case Ast_Class_Unicode:
		fmt.sbprintf(&b, ":%s", b01(ast_class_unicode_is_negated(&x)))
	case Ast_Span, Class_Ascii, Class_Perl, ^Class_Bracketed, Class_Set_Union:
	}
	return strings.to_string(b)
}

op_event :: proc(tag: string, op: ^Class_Set_Binary_Op) -> string {
	return fmt.tprintf(
		"%s:%s@%s:%s:%s",
		tag,
		oracle_name(op.kind),
		span_props(&op.span),
		span_text(class_set_span(op.lhs)),
		span_text(class_set_span(op.rhs)),
	)
}

// impl(Visitor)
@(private = "package")
trace_visitor_finish :: proc(self: Trace_Visitor) -> (output: string, err: Trace_Error) {
	self := self
	trace_record(&self, "finish") or_return
	return strings.join(self.events[:], " ", context.temp_allocator), nil
}

// impl(Visitor)
@(private = "package")
trace_visitor_start :: proc(self: ^Trace_Visitor) {
	// `start` cannot fail: it never stops the visit.
	append(&self.events, "start")
}

// impl(Visitor)
@(private = "package")
trace_visitor_visit_pre :: proc(self: ^Trace_Visitor, ast_: ^Ast) -> Trace_Error {
	return trace_record(self, ast_event("pre", ast_))
}

// impl(Visitor)
@(private = "package")
trace_visitor_visit_post :: proc(self: ^Trace_Visitor, ast_: ^Ast) -> Trace_Error {
	return trace_record(self, ast_event("post", ast_))
}

// impl(Visitor)
@(private = "package")
trace_visitor_visit_alternation_in :: proc(self: ^Trace_Visitor) -> Trace_Error {
	return trace_record(self, "alt")
}

// impl(Visitor)
@(private = "package")
trace_visitor_visit_concat_in :: proc(self: ^Trace_Visitor) -> Trace_Error {
	return trace_record(self, "cat")
}

// impl(Visitor)
@(private = "package")
trace_visitor_visit_class_set_item_pre :: proc(self: ^Trace_Visitor, ast_: ^Class_Set_Item) -> Trace_Error {
	return trace_record(self, item_event("ipre", ast_))
}

// impl(Visitor)
@(private = "package")
trace_visitor_visit_class_set_item_post :: proc(self: ^Trace_Visitor, ast_: ^Class_Set_Item) -> Trace_Error {
	return trace_record(self, item_event("ipost", ast_))
}

// impl(Visitor)
@(private = "package")
trace_visitor_visit_class_set_binary_op_pre :: proc(self: ^Trace_Visitor, ast_: ^Class_Set_Binary_Op) -> Trace_Error {
	return trace_record(self, op_event("bpre", ast_))
}

// impl(Visitor)
@(private = "package")
trace_visitor_visit_class_set_binary_op_post :: proc(self: ^Trace_Visitor, ast_: ^Class_Set_Binary_Op) -> Trace_Error {
	return trace_record(self, op_event("bpost", ast_))
}

// impl(Visitor)
@(private = "package")
trace_visitor_visit_class_set_binary_op_in :: proc(self: ^Trace_Visitor, ast_: ^Class_Set_Binary_Op) -> Trace_Error {
	return trace_record(self, op_event("bin", ast_))
}

// ---- Golden tests ----

// Every pattern of asts.tsv: the tree the oracle's parser built, read back into
// this package's types, visits with the same calls in the same order (each
// call's node, span and results included), stops at the call that fails, and is
// freed without a leak.
@(test)
port__ast__visitor__visit_traces_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/syntax_ast/asts.tsv")
	if !ok {
		return
	}
	testing.expect(t, len(lines) > 700, "asts.tsv has too few patterns")
	failures := 0
	for line, i in lines {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		cols := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(cols) == 5, "asts.tsv:%d: %d columns", i + 1, len(cols)) {
			failures += 1
			continue
		}
		pattern, _ := unhex(cols[0], context.temp_allocator)
		r := Reader {
			tokens    = strings.split(cols[2], " ", context.temp_allocator),
			allocator = context.allocator,
			ok        = true,
		}
		wc := read_with_comments(&r)
		defer with_comments_destroy(&wc, context.allocator)
		if !r.ok || r.pos != len(r.tokens) {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(t, false, "asts.tsv:%d: unreadable dump of %q", i + 1, pattern)
			}
			continue
		}

		trace, err := visit(&wc.ast, trace_visitor_make(-1), string, Trace_Error)
		if err != nil || trace != cols[3] {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(t, false, "asts.tsv:%d: %q visits as\n%s\nnot\n%s", i + 1, pattern, trace, cols[3])
			}
			continue
		}

		mid, mid_ok := strconv.parse_int(cols[4], 10)
		events := strings.split(cols[3], " ", context.temp_allocator)
		if !mid_ok || mid + 1 > len(events) {
			failures += 1
			testing.expectf(t, false, "asts.tsv:%d: bad stop index %q", i + 1, cols[4])
			continue
		}
		want_stopped := strings.join(events[:mid + 1], " ", context.temp_allocator)
		stopped_output, stopped := visit(&wc.ast, trace_visitor_make(mid), string, Trace_Error)
		got_stopped, stopped_ok := stopped.?
		if !stopped_ok || got_stopped != want_stopped || stopped_output != "" {
			failures += 1
			if failures <= MAX_REPORTED {
				testing.expectf(
					t,
					false,
					"asts.tsv:%d: %q stopped at call %d as\n%v\nnot\n%s",
					i + 1,
					pattern,
					mid,
					stopped,
					want_stopped,
				)
			}
		}
	}
	testing.expectf(t, failures == 0, "%d of %d patterns differ", failures, len(lines))
}

// A golden error kind token: its name, with `:<span>` for the variants holding
// the original span and `:<limit>` for NestLimitExceeded.
parse_error_kind :: proc(tok: string) -> (kind: Ast_Error_Kind, ok: bool) {
	name, arg := tok, ""
	if colon := strings.index_byte(tok, ':'); colon >= 0 {
		name, arg = tok[:colon], tok[colon + 1:]
	}
	switch name {
	case "CaptureLimitExceeded":
		return Ast_Error_Kind_Capture_Limit_Exceeded{}, true
	case "ClassEscapeInvalid":
		return Ast_Error_Kind_Class_Escape_Invalid{}, true
	case "ClassRangeInvalid":
		return Ast_Error_Kind_Class_Range_Invalid{}, true
	case "ClassRangeLiteral":
		return Ast_Error_Kind_Class_Range_Literal{}, true
	case "ClassUnclosed":
		return Ast_Error_Kind_Class_Unclosed{}, true
	case "DecimalEmpty":
		return Ast_Error_Kind_Decimal_Empty{}, true
	case "DecimalInvalid":
		return Ast_Error_Kind_Decimal_Invalid{}, true
	case "EscapeHexEmpty":
		return Ast_Error_Kind_Escape_Hex_Empty{}, true
	case "EscapeHexInvalid":
		return Ast_Error_Kind_Escape_Hex_Invalid{}, true
	case "EscapeHexInvalidDigit":
		return Ast_Error_Kind_Escape_Hex_Invalid_Digit{}, true
	case "EscapeUnexpectedEof":
		return Ast_Error_Kind_Escape_Unexpected_Eof{}, true
	case "EscapeUnrecognized":
		return Ast_Error_Kind_Escape_Unrecognized{}, true
	case "FlagDanglingNegation":
		return Ast_Error_Kind_Flag_Dangling_Negation{}, true
	case "FlagDuplicate":
		original := parse_span(arg) or_return
		return Ast_Error_Kind_Flag_Duplicate{original}, true
	case "FlagRepeatedNegation":
		original := parse_span(arg) or_return
		return Ast_Error_Kind_Flag_Repeated_Negation{original}, true
	case "FlagUnexpectedEof":
		return Ast_Error_Kind_Flag_Unexpected_Eof{}, true
	case "FlagUnrecognized":
		return Ast_Error_Kind_Flag_Unrecognized{}, true
	case "GroupNameDuplicate":
		original := parse_span(arg) or_return
		return Ast_Error_Kind_Group_Name_Duplicate{original}, true
	case "GroupNameEmpty":
		return Ast_Error_Kind_Group_Name_Empty{}, true
	case "GroupNameInvalid":
		return Ast_Error_Kind_Group_Name_Invalid{}, true
	case "GroupNameUnexpectedEof":
		return Ast_Error_Kind_Group_Name_Unexpected_Eof{}, true
	case "GroupUnclosed":
		return Ast_Error_Kind_Group_Unclosed{}, true
	case "GroupUnopened":
		return Ast_Error_Kind_Group_Unopened{}, true
	case "NestLimitExceeded":
		limit := strconv.parse_u64(arg, 10) or_return
		return u32(limit), true
	case "RepetitionCountInvalid":
		return Ast_Error_Kind_Repetition_Count_Invalid{}, true
	case "RepetitionCountDecimalEmpty":
		return Ast_Error_Kind_Repetition_Count_Decimal_Empty{}, true
	case "RepetitionCountUnclosed":
		return Ast_Error_Kind_Repetition_Count_Unclosed{}, true
	case "RepetitionMissing":
		return Ast_Error_Kind_Repetition_Missing{}, true
	case "SpecialWordBoundaryUnclosed":
		return Ast_Error_Kind_Special_Word_Boundary_Unclosed{}, true
	case "SpecialWordBoundaryUnrecognized":
		return Ast_Error_Kind_Special_Word_Boundary_Unrecognized{}, true
	case "SpecialWordOrRepetitionUnexpectedEof":
		return Ast_Error_Kind_Special_Word_Or_Repetition_Unexpected_Eof{}, true
	case "UnicodeClassInvalid":
		return Ast_Error_Kind_Unicode_Class_Invalid{}, true
	case "UnsupportedBackreference":
		return Ast_Error_Kind_Unsupported_Backreference{}, true
	case "UnsupportedLookAround":
		return Ast_Error_Kind_Unsupported_Look_Around{}, true
	}
	return {}, false
}

kind_text :: proc(kind: ^Ast_Error_Kind) -> string {
	b := strings.builder_make(context.temp_allocator)
	ast_error_kind_format(&b, kind)
	return strings.to_string(b)
}

// Every error kind (NestLimitExceeded with four limits) displays as the
// oracle's.
@(test)
port__ast__error_kinds_display_as_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/syntax_ast/error_kinds.tsv")
	if !ok {
		return
	}
	testing.expect_value(t, len(lines), 37)
	for line, i in lines {
		cols := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(cols) == 2, "error_kinds.tsv:%d: %d columns", i + 1, len(cols)) {
			continue
		}
		kind, kind_ok := parse_error_kind(cols[0])
		if !testing.expectf(t, kind_ok, "error_kinds.tsv:%d: unknown kind %q", i + 1, cols[0]) {
			continue
		}
		testing.expectf(
			t,
			kind_text(&kind) == cols[1],
			"%s displays as %q, not %q",
			cols[0],
			kind_text(&kind),
			cols[1],
		)
	}
}

// Every pattern of errors.tsv: the error the oracle's parser returned, read
// back into an `Ast_Error`, gives the oracle's kind text, span and auxiliary
// span through the accessors.
@(test)
port__ast__parse_errors_have_the_crates_spans :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/syntax_ast/errors.tsv")
	if !ok {
		return
	}
	testing.expect(t, len(lines) > 100, "errors.tsv has too few patterns")
	for line, i in lines {
		cols := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(cols) == 6, "errors.tsv:%d: %d columns", i + 1, len(cols)) {
			continue
		}
		pattern, _ := unhex(cols[0], context.temp_allocator)
		kind, kind_ok := parse_error_kind(cols[2])
		span, span_ok := parse_span(cols[3])
		if !testing.expectf(t, kind_ok && span_ok, "errors.tsv:%d: unreadable row", i + 1) {
			continue
		}
		data := Ast_Error_Data{kind, pattern, span}
		err := Ast_Error(&data)
		testing.expectf(t, err.pattern == pattern, "errors.tsv:%d: pattern", i + 1)
		testing.expectf(t, span_text(&err.span) == cols[3], "errors.tsv:%d: span", i + 1)
		testing.expectf(t, kind_text(&err.kind) == cols[5], "errors.tsv:%d: %q", i + 1, kind_text(&err.kind))
		aux := ast_error_auxiliary_span(err)
		got_aux := "-" if aux == nil else span_text(aux)
		testing.expectf(t, got_aux == cols[4], "errors.tsv:%d: auxiliary span %s, not %s", i + 1, got_aux, cols[4])
	}
}

// What the thread of no_stack_overflow_on_drop gets and reports back.
No_Stack_Overflow_Probe :: struct {
	ctx:       runtime.Context,
	not_empty: bool,
}

// We use a thread with an explicit stack size to test that our destructor
// for Ast can handle arbitrarily sized expressions in constant stack
// space.
@(test)
port__ast__tests__no_stack_overflow_on_drop :: proc(t: ^testing.T) {
	testkit.begin(t)
	run :: proc "c" (arg: rawptr) -> rawptr {
		probe := (^No_Stack_Overflow_Probe)(arg)
		context = probe.ctx
		span :: proc() -> Ast_Span {
			return ast_span_splat(Position{0, 0, 0})
		}
		ast_ := ast_empty(span())
		for i in 0 ..< 200 {
			ast_ = new_clone(Group{span = span(), kind = u32(i), ast = new_clone(ast_)})
		}
		probe.not_empty = !ast_is_empty(&ast_)
		ast_destroy(&ast_, context.allocator)
		return nil
	}

	// We run our test on a thread with a small stack size so we can force the
	// issue more easily.
	//
	// It turns out that some platforms (like FreeBSD) will just barf with very
	// small stack sizes. So this is a bit larger, to give more room to breathe.
	// A recursive destroy still fails with a stack overflow.
	//
	// See: https://github.com/rust-lang/regex/issues/967
	probe := No_Stack_Overflow_Probe {
		ctx = context,
	}
	attr: posix.pthread_attr_t
	testing.expect_value(t, posix.pthread_attr_init(&attr), posix.Errno.NONE)
	testing.expect_value(t, posix.pthread_attr_setstacksize(&attr, 16 << 10), posix.Errno.NONE)
	thread: posix.pthread_t
	testing.expect_value(t, posix.pthread_create(&thread, &attr, run, &probe), posix.Errno.NONE)
	testing.expect_value(t, posix.pthread_join(thread), posix.Errno.NONE)
	posix.pthread_attr_destroy(&attr)
	testing.expect(t, probe.not_empty)
}

// This tests that our `Ast` has a reasonable size. This isn't a hard rule
// and it can be increased if given a good enough reason. But this test
// exists because the size of `Ast` was at one point over 200 bytes on a
// 64-bit target. Wow.
@(test)
port__ast__tests__ast_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	max_ := 2 * size_of(uint)
	size := size_of(Ast)
	testing.expectf(t, size <= max_, "Ast size of %d bytes is bigger than suggested max %d", size, max_)
}

@(test)
port__ast__class_ascii_kind_from_name_knows_every_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	for kind in Class_Ascii_Kind {
		name := strings.to_lower(oracle_name(kind), context.temp_allocator)
		got, ok := class_ascii_kind_from_name(name)
		testing.expectf(t, ok && got == kind, "%s", name)
	}
	testing.expect(t, testkit.maybe(class_ascii_kind_from_name("Alnum")) == nil)
	testing.expect(t, testkit.maybe(class_ascii_kind_from_name("")) == nil)
	testing.expect(t, testkit.maybe(class_ascii_kind_from_name("letter")) == nil)
}

@(test)
port__ast__spans_order_by_start_then_end_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	p :: proc(offset: int) -> Position {
		return Position{offset, 9, 9}
	}
	testing.expect_value(t, position_cmp(Position{1, 1, 2}, Position{1, 5, 7}), slice.Ordering.Equal)
	testing.expect_value(t, position_cmp(p(1), p(2)), slice.Ordering.Less)
	testing.expect_value(t, position_cmp(p(3), p(2)), slice.Ordering.Greater)
	testing.expect_value(t, ast_span_cmp(Ast_Span{p(1), p(5)}, Ast_Span{p(2), p(3)}), slice.Ordering.Less)
	testing.expect_value(t, ast_span_cmp(Ast_Span{p(1), p(5)}, Ast_Span{p(1), p(3)}), slice.Ordering.Greater)
	testing.expect_value(
		t,
		ast_span_cmp(Ast_Span{Position{1, 1, 1}, p(5)}, Ast_Span{Position{1, 2, 2}, p(5)}),
		slice.Ordering.Equal,
	)
	s := Ast_Span{p(1), p(5)}
	testing.expect_value(t, ast_span_with_start(s, p(0)), Ast_Span{p(0), p(5)})
	testing.expect_value(t, ast_span_with_end(s, p(9)), Ast_Span{p(1), p(9)})
	testing.expect_value(t, ast_span_splat(p(4)), Ast_Span{p(4), p(4)})
}

@(test)
port__ast__into_ast_unwraps_zero_and_one_children :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := context.allocator
	span := Ast_Span{Position{0, 1, 1}, Position{2, 1, 3}}
	lit :: proc(offset: int, c_: rune) -> Ast_Literal {
		return Ast_Literal {
			span = Ast_Span{Position{offset, 1, offset + 1}, Position{offset + 1, 1, offset + 2}},
			kind = Literal_Kind_Verbatim{},
			c = c_,
		}
	}

	empty_alt := alternation_into_ast(Alternation{span, make([dynamic]Ast, a)}, a)
	testing.expect(t, ast_is_empty(&empty_alt))
	testing.expect_value(t, ast_span(&empty_alt)^, span)
	ast_destroy(&empty_alt, a)

	one := Concat{span, make([dynamic]Ast, a)}
	append(&one.asts, new_clone(lit(0, 'a'), a))
	one_ast := concat_into_ast(one, a)
	x, is_lit := one_ast.(^Ast_Literal)
	testing.expect(t, is_lit && x.c == 'a')
	ast_destroy(&one_ast, a)

	two := Alternation{span, make([dynamic]Ast, a)}
	append(&two.asts, new_clone(lit(0, 'a'), a))
	append(&two.asts, new_clone(lit(1, 'b'), a))
	two_ast := alternation_into_ast(two, a)
	alt, is_alt := two_ast.(^Alternation)
	testing.expect(t, is_alt && len(alt.asts) == 2)
	ast_destroy(&two_ast, a)
	testing.expect_value(t, two_ast, Ast(Ast_Empty(nil)))
	ast_destroy(&two_ast, a)
}

@(test)
port__ast__class_set_union_push_extends_its_span :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := context.allocator
	lit :: proc(offset: int, c_: rune) -> Ast_Literal {
		return Ast_Literal {
			span = Ast_Span{Position{offset, 1, offset + 1}, Position{offset + 1, 1, offset + 2}},
			kind = Literal_Kind_Verbatim{},
			c = c_,
		}
	}
	u := Class_Set_Union {
		span  = ast_span_splat(Position{7, 1, 8}),
		items = make([dynamic]Class_Set_Item, a),
	}
	empty := class_set_union_into_item(u)
	testing.expect_value(t, empty.(Ast_Span), ast_span_splat(Position{7, 1, 8}))

	u = Class_Set_Union {
		span  = ast_span_splat(Position{7, 1, 8}),
		items = make([dynamic]Class_Set_Item, a),
	}
	class_set_union_push(&u, lit(2, 'a'))
	testing.expect_value(t, u.span, Ast_Span{Position{2, 1, 3}, Position{3, 1, 4}})
	single := class_set_union_into_item(u)
	got, is_lit := single.(Ast_Literal)
	testing.expect(t, is_lit && got.c == 'a')

	u = Class_Set_Union {
		span  = ast_span_splat(Position{2, 1, 3}),
		items = make([dynamic]Class_Set_Item, a),
	}
	class_set_union_push(&u, lit(2, 'a'))
	class_set_union_push(
		&u,
		Ast_Class_Unicode{span = Ast_Span{Position{3, 1, 4}, Position{9, 1, 10}}, kind = strings.clone("Greek", a)},
	)
	testing.expect_value(t, u.span, Ast_Span{Position{2, 1, 3}, Position{9, 1, 10}})
	many := class_set_union_into_item(u)
	union_, is_union := many.(Class_Set_Union)
	testing.expect(t, is_union && len(union_.items) == 2)
	class_set_item_destroy(&many, a)
}

@(test)
port__ast__flags_add_item_reports_duplicates :: proc(t: ^testing.T) {
	testkit.begin(t)
	sp := ast_span_splat(Position{0, 1, 1})
	f := Ast_Flags {
		span  = sp,
		items = make([dynamic]Flags_Item, context.allocator),
	}
	defer ast_flags_destroy(&f, context.allocator)
	testing.expect_value(t, testkit.maybe(ast_flags_add_item(&f, Flags_Item{sp, Flag.Case_Insensitive})), nil)
	testing.expect_value(t, testkit.maybe(ast_flags_add_item(&f, Flags_Item{sp, Flags_Item_Kind_Negation{}})), nil)
	testing.expect_value(t, testkit.maybe(ast_flags_add_item(&f, Flags_Item{sp, Flag.Multi_Line})), nil)
	testing.expect_value(t, testkit.maybe(ast_flags_add_item(&f, Flags_Item{sp, Flag.Case_Insensitive})), 0)
	testing.expect_value(t, testkit.maybe(ast_flags_add_item(&f, Flags_Item{sp, Flags_Item_Kind_Negation{}})), 1)
	testing.expect_value(t, len(f.items), 3)
	testing.expect_value(t, testkit.maybe(ast_flags_flag_state(&f, .Case_Insensitive)), true)
	testing.expect_value(t, testkit.maybe(ast_flags_flag_state(&f, .Multi_Line)), false)
	testing.expect_value(t, testkit.maybe(ast_flags_flag_state(&f, .Unicode)), nil)
	testing.expect(t, flags_item_kind_is_negation(Flags_Item_Kind_Negation{}))
	testing.expect(t, !flags_item_kind_is_negation(Flag.CRLF))
}

@(test)
port__ast__small_enum_methods :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, hex_literal_kind_digits(.X), 2)
	testing.expect_value(t, hex_literal_kind_digits(.Unicode_Short), 4)
	testing.expect_value(t, hex_literal_kind_digits(.Unicode_Long), 8)
	testing.expect(t, class_unicode_op_kind_is_equal(.Equal))
	testing.expect(t, class_unicode_op_kind_is_equal(.Colon))
	testing.expect(t, !class_unicode_op_kind_is_equal(.Not_Equal))
	bounded: Repetition_Range = Repetition_Range_Bounded{5, 3}
	testing.expect(t, !repetition_range_is_valid(&bounded))
	bounded = Repetition_Range_Bounded{3, 3}
	testing.expect(t, repetition_range_is_valid(&bounded))
	exactly: Repetition_Range = Repetition_Range_Exactly(0)
	testing.expect(t, repetition_range_is_valid(&exactly))
	lit := Ast_Literal {
		kind = Literal_Kind_Hex_Fixed(.X),
		c    = 0xff,
	}
	testing.expect_value(t, testkit.maybe(ast_literal_byte(&lit)), 0xff)
	lit.c = 0x100
	testing.expect_value(t, testkit.maybe(ast_literal_byte(&lit)), nil)
	lit.kind = Literal_Kind_Hex_Brace(.X)
	lit.c = 'a'
	testing.expect_value(t, testkit.maybe(ast_literal_byte(&lit)), nil)
}

// The destroy procs of the pieces the parser holds while it builds a tree (and
// drops on an error) free every piece without a leak, allow nil and leave the
// zero value.
@(test)
port__ast__destroy_frees_partial_trees :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := context.allocator
	sp := ast_span_splat(Position{0, 1, 1})

	name := Capture_Name{sp, strings.clone("name", a), 1}
	g := Group {
		span = sp,
		kind = Group_Kind_Capture_Name{true, name},
		ast  = new_clone(ast_dot(sp, a), a),
	}
	group_destroy(&g, a)
	testing.expect(t, g.ast == nil)
	group_destroy(&g, a)
	group_destroy(nil, a)

	rep := Ast_Repetition {
		span   = sp,
		op     = Repetition_Op{sp, Repetition_Kind_Zero_Or_More{}},
		greedy = true,
		ast    = new_clone(ast_empty(sp, a), a),
	}
	ast_repetition_destroy(&rep, a)
	testing.expect(t, rep.ast == nil)

	inner := Class_Bracketed {
		span = sp,
		kind = Class_Set_Item(
			Ast_Class_Unicode {
				sp,
				false,
				Class_Unicode_Kind_Named_Value{.Equal, strings.clone("scx", a), strings.clone("Greek", a)},
			},
		),
	}
	op := Class_Set_Binary_Op {
		span = sp,
		kind = .Difference,
		lhs  = new_clone(Class_Set(Class_Set_Item(new_clone(inner, a))), a),
		rhs  = new_clone(Class_Set(Class_Set_Item(Ast_Span(sp))), a),
	}
	class_set_binary_op_destroy(&op, a)
	testing.expect(t, op.lhs == nil && op.rhs == nil)

	empty_op := Class_Set(
		Class_Set_Binary_Op {
			span = sp,
			kind = .Intersection,
			lhs = new_clone(Class_Set(Class_Set_Item(Ast_Span(sp))), a),
			rhs = new_clone(Class_Set(Class_Set_Item(Ast_Span(sp))), a),
		},
	)
	class_set_destroy(&empty_op, a)

	u := Class_Set_Union {
		span  = sp,
		items = make([dynamic]Class_Set_Item, a),
	}
	append(&u.items, Class_Set_Item(Ast_Class_Unicode{sp, true, strings.clone("L", a)}))
	append(&u.items, Class_Set_Item(new_clone(Class_Bracketed{sp, true, Class_Set_Item(Ast_Span(sp))}, a)))
	class_set_union_destroy(&u, a)
	testing.expect(t, u.items == nil)

	sf := Set_Flags{sp, Ast_Flags{sp, make([dynamic]Flags_Item, a)}}
	append(&sf.flags.items, Flags_Item{sp, Flag.Swap_Greed})
	set_flags_destroy(&sf, a)

	alt := Alternation{sp, make([dynamic]Ast, a)}
	append(&alt.asts, ast_dot(sp, a))
	append(&alt.asts, new_clone(Group{sp, u32(1), new_clone(ast_dot(sp, a), a)}, a))
	alternation_destroy(&alt, a)
	cat := Concat{sp, make([dynamic]Ast, a)}
	append(&cat.asts, ast_dot(sp, a))
	concat_destroy(&cat, a)

	wc := With_Comments {
		ast      = ast_empty(sp, a),
		comments = make([dynamic]Comment, a),
	}
	append(&wc.comments, Comment{sp, strings.clone(" a comment", a)})
	with_comments_destroy(&wc, a)
	with_comments_destroy(&wc, a)

	zero: Ast
	ast_destroy(&zero, a)
	ast_destroy(nil, a)
	zero_set: Class_Set
	class_set_destroy(&zero_set, a)
}
