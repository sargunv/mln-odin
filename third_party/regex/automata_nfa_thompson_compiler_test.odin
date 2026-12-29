#+test
#+private file
package mln_third_party_regex

// The golden tests compare NFAs, and what the meta builder returns, with the
// results of the oracle in testdata/compiler, whose README says how they are
// made.

import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// Parses each pattern with `syntaxc`, or with the default syntax unless
// `use_syntaxc`, and compiles all of them into one NFA from
// `context.allocator`.
compile_patterns :: proc(
	patterns: []string,
	config: Compiler_Config,
	syntaxc := Syntax_Config{},
	use_syntaxc := false,
) -> (
	nfa_: NFA,
	syntax_err: Regex_Syntax_Error,
	build_err: Thompson_Error_Build_Error,
) {
	sc := syntaxc if use_syntaxc else SYNTAX_CONFIG_DEFAULT
	hirs, err := parse_many_with(patterns, sc)
	if err != nil {
		return {}, err, nil
	}
	defer {
		support.destroy_list(&hirs, hir_destroy, context.allocator)
	}
	refs := make([]^Hir, len(hirs), context.temp_allocator)
	for &h, i in hirs {
		refs[i] = &h
	}
	c := compiler_make()
	defer compiler_destroy(&c)
	c.config = config
	nfa_, build_err = compiler_compile(&c, refs)
	return
}

build :: proc(t: ^testing.T, pattern: string, loc := #caller_location) -> (nfa_: NFA, ok: bool) {
	config := Compiler_Config {
		which_captures    = .None,
		unanchored_prefix = false,
	}
	return build_with(t, {pattern}, config, loc = loc)
}

// `compile_patterns`, with an error reported as a failure.
build_with :: proc(
	t: ^testing.T,
	patterns: []string,
	config: Compiler_Config,
	syntaxc := Syntax_Config{},
	use_syntaxc := false,
	loc := #caller_location,
) -> (
	nfa_: NFA,
	ok: bool,
) {
	syntax_err: Regex_Syntax_Error
	build_err: Thompson_Error_Build_Error
	nfa_, syntax_err, build_err = compile_patterns(patterns, config, syntaxc, use_syntaxc)
	if syntax_err != nil {
		testing.expectf(t, false, "%v: syntax error: %s", patterns, syntax_error_text(syntax_err), loc = loc)
		return {}, false
	}
	if build_err != nil {
		testing.expectf(t, false, "%v: build error: %s", patterns, build_error_text(build_err), loc = loc)
		return {}, false
	}
	return nfa_, true
}

pid :: proc(id: int) -> Pattern_ID {
	return Pattern_ID(id)
}

s_byte :: proc(byte_: u8, next: int) -> Nfa_State {
	return Nfa_State_Byte_Range{trans = Nfa_Transition{start = byte_, end = byte_, next = State_ID(next)}}
}

s_range :: proc(start, end: u8, next: int) -> Nfa_State {
	return Nfa_State_Byte_Range{trans = Nfa_Transition{start = start, end = end, next = State_ID(next)}}
}

// `transitions`: (start, end, next) triples. Temp memory.
s_sparse :: proc(transitions: [][3]int) -> Nfa_State {
	trans := make([]Nfa_Transition, len(transitions), context.temp_allocator)
	for tr, i in transitions {
		trans[i] = Nfa_Transition {
			start = u8(tr[0]),
			end   = u8(tr[1]),
			next  = State_ID(tr[2]),
		}
	}
	return Sparse_Transitions{transitions = trans}
}

s_look :: proc(look: Look, next: int) -> Nfa_State {
	return Nfa_State_Look{look = look, next = State_ID(next)}
}

s_bin_union :: proc(alt1, alt2: int) -> Nfa_State {
	return Nfa_State_Binary_Union{alt1 = State_ID(alt1), alt2 = State_ID(alt2)}
}

s_cap :: proc(next, pattern, index, slot: int) -> Nfa_State {
	return Nfa_State_Capture {
		next = State_ID(next),
		pattern_id = Pattern_ID(pattern),
		group_index = Small_Index(index),
		slot = Small_Index(slot),
	}
}

s_match :: proc(id: int) -> Nfa_State {
	return Nfa_State_Match{pattern_id = Pattern_ID(id)}
}

expect_states :: proc(t: ^testing.T, nfa_: NFA, want: []Nfa_State, loc := #caller_location) {
	got := nfa_.states[:]
	equal := len(got) == len(want)
	for i in 0 ..< len(got) {
		if !equal {
			break
		}
		equal = nfa_state_equal(&got[i], &want[i])
	}
	testing.expectf(t, equal, "states:\ngot  %v\nwant %v", got, want, loc = loc)
}

// Test that building an unanchored NFA has an appropriate `(?s:.)*?`
// prefix.
@(test)
port__nfa__thompson__compiler__tests__compile_unanchored_prefix :: proc(t: ^testing.T) {
	testkit.begin(t)
	config := Compiler_Config {
		which_captures = .None,
	}
	nfa_, ok := build_with(t, {`a`}, config)
	if !ok {
		return
	}
	defer nfa_destroy(&nfa_)
	expect_states(t, nfa_, {s_bin_union(2, 1), s_range(0, 255, 0), s_byte('a', 3), s_match(0)})
}

@(test)
port__nfa__thompson__compiler__tests__compile_no_unanchored_prefix_with_start_anchor :: proc(t: ^testing.T) {
	testkit.begin(t)
	config := Compiler_Config {
		which_captures = .None,
	}
	nfa_, ok := build_with(t, {`^a`}, config)
	if !ok {
		return
	}
	defer nfa_destroy(&nfa_)
	expect_states(t, nfa_, {s_look(.Start, 1), s_byte('a', 2), s_match(0)})
}

@(test)
port__nfa__thompson__compiler__tests__compile_yes_unanchored_prefix_with_end_anchor :: proc(t: ^testing.T) {
	testkit.begin(t)
	config := Compiler_Config {
		which_captures = .None,
	}
	nfa_, ok := build_with(t, {`a$`}, config)
	if !ok {
		return
	}
	defer nfa_destroy(&nfa_)
	expect_states(t, nfa_, {s_bin_union(2, 1), s_range(0, 255, 0), s_byte('a', 3), s_look(.End, 4), s_match(0)})
}

@(test)
port__nfa__thompson__compiler__tests__compile_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	nfa_, ok := build(t, "")
	if !ok {
		return
	}
	defer nfa_destroy(&nfa_)
	expect_states(t, nfa_, {s_match(0)})
}

@(test)
port__nfa__thompson__compiler__tests__compile_literal :: proc(t: ^testing.T) {
	testkit.begin(t)
	if nfa_, ok := build(t, "a"); ok {
		expect_states(t, nfa_, {s_byte('a', 1), s_match(0)})
		nfa_destroy(&nfa_)
	}
	if nfa_, ok := build(t, "ab"); ok {
		expect_states(t, nfa_, {s_byte('a', 1), s_byte('b', 2), s_match(0)})
		nfa_destroy(&nfa_)
	}
	if nfa_, ok := build(t, "☃"); ok {
		expect_states(t, nfa_, {s_byte(0xE2, 1), s_byte(0x98, 2), s_byte(0x83, 3), s_match(0)})
		nfa_destroy(&nfa_)
	}

	// Check that non-UTF-8 literals work.
	config := Compiler_Config {
		which_captures    = .None,
		unanchored_prefix = false,
	}
	syntaxc := syntax_config_utf8(SYNTAX_CONFIG_DEFAULT, false)
	if nfa_, ok := build_with(t, {`(?-u)\xFF`}, config, syntaxc, true); ok {
		expect_states(t, nfa_, {s_byte(0xFF, 1), s_match(0)})
		nfa_destroy(&nfa_)
	}
}

@(test)
port__nfa__thompson__compiler__tests__compile_class_ascii :: proc(t: ^testing.T) {
	testkit.begin(t)
	if nfa_, ok := build(t, `[a-z]`); ok {
		expect_states(t, nfa_, {s_range('a', 'z', 1), s_match(0)})
		nfa_destroy(&nfa_)
	}
	if nfa_, ok := build(t, `[x-za-c]`); ok {
		expect_states(t, nfa_, {s_sparse({{'a', 'c', 1}, {'x', 'z', 1}}), s_match(0)})
		nfa_destroy(&nfa_)
	}
}

@(test)
port__nfa__thompson__compiler__tests__compile_class_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	if nfa_, ok := build(t, `[\u03B1-\u03B4]`); ok {
		expect_states(t, nfa_, {s_range(0xB1, 0xB4, 2), s_byte(0xCE, 0), s_match(0)})
		nfa_destroy(&nfa_)
	}
	if nfa_, ok := build(t, `[\u03B1-\u03B4\u{1F919}-\u{1F91E}]`); ok {
		expect_states(
			t,
			nfa_,
			{
				s_range(0xB1, 0xB4, 5),
				s_range(0x99, 0x9E, 5),
				s_byte(0xA4, 1),
				s_byte(0x9F, 2),
				s_sparse({{0xCE, 0xCE, 0}, {0xF0, 0xF0, 3}}),
				s_match(0),
			},
		)
		nfa_destroy(&nfa_)
	}
	if nfa_, ok := build(t, `[a-z☃]`); ok {
		expect_states(
			t,
			nfa_,
			{s_byte(0x83, 3), s_byte(0x98, 0), s_sparse({{'a', 'z', 3}, {0xE2, 0xE2, 1}}), s_match(0)},
		)
		nfa_destroy(&nfa_)
	}
}

@(test)
port__nfa__thompson__compiler__tests__compile_repetition :: proc(t: ^testing.T) {
	testkit.begin(t)
	if nfa_, ok := build(t, `a?`); ok {
		expect_states(t, nfa_, {s_bin_union(1, 2), s_byte('a', 2), s_match(0)})
		nfa_destroy(&nfa_)
	}
	if nfa_, ok := build(t, `a??`); ok {
		expect_states(t, nfa_, {s_bin_union(2, 1), s_byte('a', 2), s_match(0)})
		nfa_destroy(&nfa_)
	}
}

@(test)
port__nfa__thompson__compiler__tests__compile_group :: proc(t: ^testing.T) {
	testkit.begin(t)
	if nfa_, ok := build(t, `ab+`); ok {
		expect_states(t, nfa_, {s_byte('a', 1), s_byte('b', 2), s_bin_union(1, 3), s_match(0)})
		nfa_destroy(&nfa_)
	}
	if nfa_, ok := build(t, `(ab)`); ok {
		expect_states(t, nfa_, {s_byte('a', 1), s_byte('b', 2), s_match(0)})
		nfa_destroy(&nfa_)
	}
	if nfa_, ok := build(t, `(ab)+`); ok {
		expect_states(t, nfa_, {s_byte('a', 1), s_byte('b', 2), s_bin_union(0, 3), s_match(0)})
		nfa_destroy(&nfa_)
	}
}

@(test)
port__nfa__thompson__compiler__tests__compile_alternation :: proc(t: ^testing.T) {
	testkit.begin(t)
	if nfa_, ok := build(t, `a|b`); ok {
		expect_states(t, nfa_, {s_range('a', 'b', 1), s_match(0)})
		nfa_destroy(&nfa_)
	}
	if nfa_, ok := build(t, `ab|cd`); ok {
		expect_states(t, nfa_, {s_byte('b', 3), s_byte('d', 3), s_sparse({{'a', 'a', 0}, {'c', 'c', 1}}), s_match(0)})
		nfa_destroy(&nfa_)
	}
	if nfa_, ok := build(t, `|b`); ok {
		expect_states(t, nfa_, {s_byte('b', 2), s_bin_union(2, 0), s_match(0)})
		nfa_destroy(&nfa_)
	}
	if nfa_, ok := build(t, `a|`); ok {
		expect_states(t, nfa_, {s_byte('a', 2), s_bin_union(0, 2), s_match(0)})
		nfa_destroy(&nfa_)
	}
}

@(test)
port__nfa__thompson__compiler__tests__compile_many_start_pattern :: proc(t: ^testing.T) {
	testkit.begin(t)
	config := Compiler_Config {
		which_captures    = .None,
		unanchored_prefix = false,
	}
	nfa_, ok := build_with(t, {"a", "b"}, config)
	if !ok {
		return
	}
	defer nfa_destroy(&nfa_)
	expect_states(t, nfa_, {s_byte('a', 1), s_match(0), s_byte('b', 3), s_match(1), s_bin_union(0, 2)})
	testing.expect_value(t, int(nfa_.start_anchored), 4)
	testing.expect_value(t, int(nfa_.start_unanchored), 4)
	// Test that the start states for each individual pattern are correct.
	start0, ok0 := nfa_start_pattern(nfa_, Pattern_ID(0))
	testing.expect(t, ok0)
	testing.expect_value(t, start0, State_ID(0))
	start1, ok1 := nfa_start_pattern(nfa_, Pattern_ID(1))
	testing.expect(t, ok1)
	testing.expect_value(t, start1, State_ID(2))
}

// Compiles a hand-written HIR the way the empty class tests do.
build_from_hir :: proc(t: ^testing.T, hir: ^Hir) -> (nfa_: NFA, ok: bool) {
	config := Compiler_Config {
		which_captures    = .None,
		unanchored_prefix = false,
	}
	c := compiler_make()
	defer compiler_destroy(&c)
	c.config = config
	err: Thompson_Error_Build_Error
	nfa_, err = compiler_build_from_hir(&c, hir)
	if err != nil {
		testing.expectf(t, false, "build error: %s", build_error_text(err))
		return {}, false
	}
	return nfa_, true
}

// This tests that our compiler can handle an empty character class. At the
// time of writing, the regex parser forbids it, so the only way to test it
// is to provide a hand written HIR.
@(test)
port__nfa__thompson__compiler__tests__empty_class_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	hir := hir_class(class_bytes_make(nil))
	defer hir_destroy(&hir, context.allocator)
	nfa_, ok := build_from_hir(t, &hir)
	if !ok {
		return
	}
	defer nfa_destroy(&nfa_)
	expect_states(t, nfa_, {Nfa_State(Nfa_State_Fail{}), s_match(0)})
}

// Like empty_class_bytes, but for a Unicode class.
@(test)
port__nfa__thompson__compiler__tests__empty_class_unicode :: proc(t: ^testing.T) {
	testkit.begin(t)
	hir := hir_class(hir_class_unicode_make(nil))
	defer hir_destroy(&hir, context.allocator)
	nfa_, ok := build_from_hir(t, &hir)
	if !ok {
		return
	}
	defer nfa_destroy(&nfa_)
	expect_states(t, nfa_, {Nfa_State(Nfa_State_Fail{}), s_match(0)})
}

@(test)
port__nfa__thompson__compiler__tests__compile_captures_all :: proc(t: ^testing.T) {
	testkit.begin(t)
	config := Compiler_Config {
		which_captures    = .All,
		unanchored_prefix = false,
	}
	nfa_, ok := build_with(t, {"a(b)c"}, config)
	if !ok {
		return
	}
	defer nfa_destroy(&nfa_)
	expect_states(
		t,
		nfa_,
		{
			s_cap(1, 0, 0, 0),
			s_byte('a', 2),
			s_cap(3, 0, 1, 2),
			s_byte('b', 4),
			s_cap(5, 0, 1, 3),
			s_byte('c', 6),
			s_cap(7, 0, 0, 1),
			s_match(0),
		},
	)
	ginfo := &nfa_.group_info
	testing.expect_value(t, group_info_all_group_len(ginfo^), 2)
}

@(test)
port__nfa__thompson__compiler__tests__compile_captures_implicit :: proc(t: ^testing.T) {
	testkit.begin(t)
	config := Compiler_Config {
		which_captures    = .Implicit,
		unanchored_prefix = false,
	}
	nfa_, ok := build_with(t, {"a(b)c"}, config)
	if !ok {
		return
	}
	defer nfa_destroy(&nfa_)
	expect_states(
		t,
		nfa_,
		{s_cap(1, 0, 0, 0), s_byte('a', 2), s_byte('b', 3), s_byte('c', 4), s_cap(5, 0, 0, 1), s_match(0)},
	)
	ginfo := &nfa_.group_info
	testing.expect_value(t, group_info_all_group_len(ginfo^), 1)
}

@(test)
port__nfa__thompson__compiler__tests__compile_captures_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	config := Compiler_Config {
		which_captures    = .None,
		unanchored_prefix = false,
	}
	nfa_, ok := build_with(t, {"a(b)c"}, config)
	if !ok {
		return
	}
	defer nfa_destroy(&nfa_)
	expect_states(t, nfa_, {s_byte('a', 1), s_byte('b', 2), s_byte('c', 3), s_match(0)})
	ginfo := &nfa_.group_info
	testing.expect_value(t, group_info_all_group_len(ginfo^), 0)
}

// ---- testdata/compiler: golden tests ----

// The lines of a testdata file, without the final newline's empty line.
// Returns memory from `context.allocator`: free `data`, then `lines`.
read_lines :: proc(t: ^testing.T, name: string) -> (data: []byte, lines: []string, ok: bool) {
	path := testkit.package_file(name)
	err: os.Error
	data, err = os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil, nil, false
	}
	text := strings.trim_suffix(string(data), "\n")
	return data, strings.split(text, "\n"), true
}

// Undoes the oracle's escaping: `\\`, `\t`, `\n`, `\r` and `\xHH`. Temp
// memory.
unescape :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(s); i += 1 {
		if s[i] != '\\' || i + 1 >= len(s) {
			strings.write_byte(&b, s[i])
			continue
		}
		i += 1
		switch s[i] {
		case '\\':
			strings.write_byte(&b, '\\')
		case 't':
			strings.write_byte(&b, '\t')
		case 'n':
			strings.write_byte(&b, '\n')
		case 'r':
			strings.write_byte(&b, '\r')
		case 'x':
			strings.write_byte(&b, u8(hex_digit(s[i + 1]) << 4 | hex_digit(s[i + 2])))
			i += 2
		case:
			strings.write_byte(&b, '\\')
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

hex_digit :: proc(c_: u8) -> u8 {
	switch c_ {
	case '0' ..= '9':
		return c_ - '0'
	case 'a' ..= 'f':
		return c_ - 'a' + 10
	case 'A' ..= 'F':
		return c_ - 'A' + 10
	case:
		return 0
	}
}

// The oracle's escaping, for comparing error messages.
escape :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r in s {
		switch {
		case r == '\\':
			strings.write_string(&b, `\\`)
		case r == '\t':
			strings.write_string(&b, `\t`)
		case r == '\n':
			strings.write_string(&b, `\n`)
		case r == '\r':
			strings.write_string(&b, `\r`)
		case r < 0x20 || r == 0x7f:
			fmt.sbprintf(&b, "\\x%02x", u32(r))
		case:
			strings.write_rune(&b, r)
		}
	}
	return strings.to_string(b)
}

syntax_error_text :: proc(err: Regex_Syntax_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	regex_syntax_error_format(&b, err)
	return strings.to_string(b)
}

build_error_text :: proc(err: Thompson_Error_Build_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	thompson_error_build_error_format(&b, err)
	return strings.to_string(b)
}

// The NFA as the oracle dumps it (testdata/compiler/README.md).
dump :: proc(b: ^strings.Builder, nfa_: NFA) {
	fmt.sbprintf(b, "sa=%d su=%d sp=[", nfa_.start_anchored, nfa_.start_unanchored)
	for p in 0 ..< len(nfa_.start_pattern) {
		if p > 0 {
			strings.write_byte(b, ',')
		}
		start, _ := nfa_start_pattern(nfa_, Pattern_ID(p))
		fmt.sbprintf(b, "%d", start)
	}
	gi := nfa_.group_info
	fmt.sbprintf(
		b,
		"] pl=%d cap=%d emp=%d u8=%d rev=%d asa=%d lt=%02x any=%x pre=%x mem=%d gi=%d/%d/%d states=[",
		len(nfa_.start_pattern),
		int(nfa_.has_capture),
		int(nfa_.has_empty),
		int(nfa_.utf8),
		int(nfa_.reverse),
		int(nfa_is_always_start_anchored(nfa_)),
		nfa_.look_matcher.lineterm,
		transmute(u32)nfa_.look_set_any,
		transmute(u32)nfa_.look_set_prefix_any,
		nfa_memory_usage(nfa_),
		group_info_pattern_len(gi),
		group_info_all_group_len(gi),
		group_info_slot_len(gi),
	)
	for state, i in nfa_.states {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		switch s in state {
		case Nfa_State_Byte_Range:
			fmt.sbprintf(b, "r%02x-%02x>%d", s.trans.start, s.trans.end, s.trans.next)
		case Sparse_Transitions:
			strings.write_string(b, "s(")
			for tr, j in s.transitions {
				if j > 0 {
					strings.write_byte(b, ' ')
				}
				fmt.sbprintf(b, "%02x-%02x>%d", tr.start, tr.end, tr.next)
			}
			strings.write_byte(b, ')')
		case Dense_Transitions:
			strings.write_byte(b, 'd')
		case Nfa_State_Look:
			fmt.sbprintf(b, "k%x>%d", 1 << u32(s.look), s.next)
		case Nfa_State_Union:
			strings.write_string(b, "u(")
			for alt, j in s.alternates {
				if j > 0 {
					strings.write_byte(b, ' ')
				}
				fmt.sbprintf(b, "%d", alt)
			}
			strings.write_byte(b, ')')
		case Nfa_State_Binary_Union:
			fmt.sbprintf(b, "b%d/%d", s.alt1, s.alt2)
		case Nfa_State_Capture:
			fmt.sbprintf(b, "c%d/%d/%d/%d", s.next, s.pattern_id, s.group_index, s.slot)
		case Nfa_State_Fail:
			strings.write_byte(b, 'f')
		case Nfa_State_Match:
			fmt.sbprintf(b, "m%d", s.pattern_id)
		}
	}
	strings.write_byte(b, ']')
}

// A dump longer than this is written as its length and FNV-1a hash.
BIG :: 16 * 1024

TEN_MIB :: 10 * (1 << 20)

// What the oracle's `thompson_config` makes: `meta_config_to_thompson_config`
// spelled out on a `Compiler_Config`.
thompson_config :: proc(which: Which_Captures, utf8_: bool, limit: Maybe(int), lineterm: u8) -> Compiler_Config {
	lookm := LOOK_MATCHER_DEFAULT
	look_matcher_set_line_terminator(&lookm, lineterm)
	return {utf8 = utf8_, nfa_size_limit = limit, which_captures = which, look_matcher = lookm}
}

// The meta configuration regex's builder makes (the oracle's
// `meta_builder`).
regex_meta_config :: proc() -> Meta_Config {
	c := Meta_Config{}
	c = meta_config_nfa_size_limit(c, TEN_MIB)
	c = meta_config_hybrid_cache_capacity(c, 2 * (1 << 20))
	c = meta_config_match_kind(c, .Leftmost_First)
	c = meta_config_utf8_empty(c, true)
	return c
}

// The configurations of nfas.tsv (testdata/compiler/README.md).
nfa_config :: proc(id: string) -> (syntaxc: Syntax_Config, nfac: Compiler_Config) {
	syntaxc = SYNTAX_CONFIG_DEFAULT
	switch id {
	case "d":
		// regex's own, through the meta configuration.
		syntaxc = syntax_config_utf8(syntaxc, true)
		nfac = meta_config_to_thompson_config(regex_meta_config())
	case "i":
		nfac = thompson_config(.Implicit, true, TEN_MIB, '\n')
	case "n":
		nfac = thompson_config(.None, true, TEN_MIB, '\n')
	case "b":
		syntaxc = syntax_config_utf8(syntaxc, false)
		nfac = meta_config_to_thompson_config(meta_config_utf8_empty(regex_meta_config(), false))
	case "t":
		nfac = thompson_config(.All, true, TEN_MIB, 0)
	case "u":
		nfac = Compiler_Config{}
	case:
		limit := 0
		for c in id[1:] {
			limit = limit * 10 + int(c - '0')
		}
		nfac = thompson_config(.All, true, limit, '\n')
	}
	return
}

nfa_result :: proc(syntaxc: Syntax_Config, nfac: Compiler_Config, patterns: []string) -> string {
	nfa_, syntax_err, build_err := compile_patterns(patterns, nfac, syntaxc, true)
	if syntax_err != nil {
		return fmt.tprintf("syntax:%s", escape(syntax_error_text(syntax_err)))
	}
	if build_err != nil {
		return fmt.tprintf("err:%s", build_error_text(build_err))
	}
	defer nfa_destroy(&nfa_)
	b := strings.builder_make(context.temp_allocator)
	dump(&b, nfa_)
	text := strings.to_string(b)
	if len(text) > BIG {
		return fmt.tprintf("big:%d:%016x", len(text), hash.fnv64a(transmute([]byte)text))
	}
	return text
}

@(test)
port__nfa__thompson__compiler__nfas_match_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_lines(t, "testdata/compiler/nfas.tsv")
	if !ok {
		return
	}
	defer delete(data)
	defer delete(lines)
	testing.expect(t, len(lines) > 0, "no rows")
	reported := 0
	for line, n in lines {
		defer free_all(context.temp_allocator)
		fields := strings.split(line, "\t", context.temp_allocator)
		id := fields[0]
		count := 0
		for c in fields[1] {
			count = count * 10 + int(c - '0')
		}
		patterns := make([]string, count, context.temp_allocator)
		for i in 0 ..< count {
			patterns[i] = unescape(fields[2 + i])
		}
		want := strings.join(fields[2 + count:], "\t", context.temp_allocator)
		syntaxc, nfac := nfa_config(id)
		got := nfa_result(syntaxc, nfac, patterns)
		if got != want {
			reported += 1
			testing.expectf(t, false, "line %d (%s %q):\ngot  %s\nwant %s", n + 1, id, patterns, got, want)
			if reported >= MAX_REPORTED {
				return
			}
		}
	}
}

// What the oracle writes for a meta build: `ok`, or the error's fields.
meta_result :: proc(patterns: []string) -> string {
	b := META_BUILDER_DEFAULT
	meta_builder_configure(&b, regex_meta_config())
	meta_builder_syntax(&b, syntax_config_utf8(SYNTAX_CONFIG_DEFAULT, true))
	re, err := meta_builder_build_many(&b, patterns)
	if err == nil {
		meta_regex_destroy(&re)
		return "ok"
	}
	out := strings.builder_make(context.temp_allocator)
	strings.write_string(&out, "err\t")
	meta_error_build_error_format(&out, err)
	if pid, has_pid := meta_error_build_error_pattern(err); has_pid {
		fmt.sbprintf(&out, "\t%d", pid)
	} else {
		strings.write_string(&out, "\t-")
	}
	if limit, has_limit := meta_error_build_error_size_limit(err); has_limit {
		fmt.sbprintf(&out, "\t%d", limit)
	} else {
		strings.write_string(&out, "\t-")
	}
	if syntax := meta_error_build_error_syntax_error(err); syntax != nil {
		fmt.sbprintf(&out, "\t%s", escape(syntax_error_text(syntax)))
	} else {
		strings.write_string(&out, "\t-")
	}
	return strings.to_string(out)
}

// Runs the rows of meta.tsv; with `syntax_only`, only the rows whose result
// is a syntax error, which the builder reports before it makes a strategy.
run_meta_rows :: proc(t: ^testing.T, syntax_only: bool) {
	data, lines, ok := read_lines(t, "testdata/compiler/meta.tsv")
	if !ok {
		return
	}
	defer delete(data)
	defer delete(lines)
	reported := 0
	checked := 0
	for line, n in lines {
		defer free_all(context.temp_allocator)
		fields := strings.split(line, "\t", context.temp_allocator)
		count := 0
		for c in fields[0] {
			count = count * 10 + int(c - '0')
		}
		patterns := make([]string, count, context.temp_allocator)
		for i in 0 ..< count {
			patterns[i] = unescape(fields[1 + i])
		}
		rest := fields[1 + count:]
		want := strings.join(rest, "\t", context.temp_allocator)
		if syntax_only && (len(rest) < 5 || rest[4] == "-") {
			continue
		}
		checked += 1
		got := meta_result(patterns)
		if got != want {
			reported += 1
			testing.expectf(t, false, "line %d (%q):\ngot  %s\nwant %s", n + 1, patterns, got, want)
			if reported >= MAX_REPORTED {
				return
			}
		}
	}
	testing.expect(t, checked > 0, "no rows checked")
}

// The meta builder's syntax errors (parse and translate, with the pattern that
// failed) match the oracle's.
@(test)
port__meta__regex__builder_syntax_errors_match_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_meta_rows(t, true)
}

// Every meta build of meta.tsv: which builds succeed, and every error with
// its pattern, size limit and syntax error.
@(test)
port__meta__regex__builder_matches_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_meta_rows(t, false)
}
