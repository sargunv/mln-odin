#+test
#+private file
package mln_third_party_regex

// The golden tests compare the Pike VM and the meta regex over it with the
// results of the oracle in testdata/pikevm, whose README says how they are
// made. The oracle's own convenience searches (`find`, `captures`,
// `find_iter`) are run here through `pikevm_pike_vm_search` and a `Searcher`.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// At most this many mismatches are reported per test.
PIKEVM_MAX_REPORTED :: 20

// ---- Building and searching ----

// The configuration of a search case.
Pikevm_Case :: struct {
	name:             string,
	patterns:         []string,
	haystack:         string,
	case_insensitive: bool,
	unicode:          bool,
	utf8:             bool,
	line_terminator:  u8,
	anchored:         Anchored,
	kind:             Match_Kind,
	earliest:         bool,
	limit:            Maybe(int),
	start:            int,
	end:              int,
}

// A case with the defaults: Unicode, UTF-8, `\n`, unanchored, leftmost-first,
// leftmost, the whole haystack.
case_make :: proc(patterns: []string, haystack: string) -> Pikevm_Case {
	return {
		patterns = patterns,
		haystack = haystack,
		unicode = true,
		utf8 = true,
		line_terminator = '\n',
		anchored = Anchored_No{},
		kind = .Leftmost_First,
		start = 0,
		end = len(haystack),
	}
}

case_syntax :: proc(c_: ^Pikevm_Case) -> Syntax_Config {
	sc := SYNTAX_CONFIG_DEFAULT
	sc = syntax_config_case_insensitive(sc, c_.case_insensitive)
	sc = syntax_config_unicode(sc, c_.unicode)
	sc = syntax_config_utf8(sc, c_.utf8)
	sc = syntax_config_line_terminator(sc, c_.line_terminator)
	return sc
}

case_input :: proc(c_: ^Pikevm_Case) -> Input {
	input := input_make(c_.haystack)
	input_set_span(&input, Span{start = c_.start, end = c_.end})
	input_set_anchored(&input, c_.anchored)
	input_set_earliest(&input, c_.earliest)
	return input
}

// The patterns parsed with the case's syntax, compiled with its UTF-8 mode and
// line terminator, and a Pike VM with its match semantics. Free it with
// `pikevm_pike_vm_destroy`.
build_pikevm :: proc(c_: ^Pikevm_Case) -> (vm: Pikevm_Pike_VM, ok: bool) {
	hirs, syntax_err := parse_many_with(c_.patterns, case_syntax(c_))
	if syntax_err != nil {
		return {}, false
	}
	defer {
		support.destroy_list(&hirs, hir_destroy, context.allocator)
	}
	refs := make([]^Hir, len(hirs), context.temp_allocator)
	for &h, i in hirs {
		refs[i] = &h
	}
	lookm := LOOK_MATCHER_DEFAULT
	look_matcher_set_line_terminator(&lookm, c_.line_terminator)
	compiler := compiler_make()
	defer compiler_destroy(&compiler)
	compiler.config = {
		utf8         = c_.utf8,
		look_matcher = lookm,
	}
	nfa_, build_err := compiler_compile(&compiler, refs)
	if build_err != nil {
		return {}, false
	}
	vm_err: Thompson_Error_Build_Error
	vm, vm_err = pikevm_pike_vm_make_from_nfa(nfa_, {match_kind = c_.kind})
	return vm, vm_err == nil
}

// A Pike VM for `pattern` with the default syntax, compiler and Pike VM
// configurations.
pikevm_make :: proc(t: ^testing.T, pattern: string, loc := #caller_location) -> (vm: Pikevm_Pike_VM, ok: bool) {
	patterns := []string{pattern}
	c := case_make(patterns, "")
	vm, ok = build_pikevm(&c)
	testing.expectf(t, ok, "%q does not build", pattern, loc = loc)
	return
}

// A meta regex with the case's syntax and configuration. Free the regex with
// `meta_regex_destroy`.
build_meta :: proc(c_: ^Pikevm_Case) -> (re: Meta_Regex, ok: bool) {
	b := META_BUILDER_DEFAULT
	mc := Meta_Config{}
	mc = meta_config_match_kind(mc, c_.kind)
	mc = meta_config_utf8_empty(mc, c_.utf8)
	mc = meta_config_line_terminator(mc, c_.line_terminator)
	meta_builder_configure(&b, mc)
	meta_builder_syntax(&b, case_syntax(c_))
	err: Meta_Error_Build_Error
	re, err = meta_builder_build_many(&b, c_.patterns)
	return re, err == nil
}

// The data of the Pike VM's iterators: the searcher's finder runs
// `pikevm_pike_vm_search` into `caps`.
Iter_Env :: struct {
	vm:    ^Pikevm_Pike_VM,
	cache: ^Pikevm_Cache,
	caps:  ^Util_Captures,
}

iter_finder :: proc(input: ^Input, e: ^Iter_Env) -> (m: Search_Match, ok: bool, err: Match_Error) {
	pikevm_pike_vm_search(e.vm, e.cache, input, e.caps)
	return util_captures_get_match(e.caps), nil
}

// Captures with slots for the implicit groups only.
captures_matches :: proc(group_info: Group_Info) -> Util_Captures {
	slots := group_info_implicit_slot_len(group_info)
	return {group_info = group_info, pid = nil, slots = make([dynamic]Non_Max_Usize, slots)}
}

// All matches of the Pike VM, up to `limit`. Temp memory.
pikevm_find_all :: proc(vm: ^Pikevm_Pike_VM, cache: ^Pikevm_Cache, input: Input, limit: int) -> []Search_Match {
	caps := captures_matches(group_info_clone(vm.nfa.group_info))
	defer util_captures_destroy(&caps)
	env := Iter_Env {
		vm    = vm,
		cache = cache,
		caps  = &caps,
	}
	it := Searcher {
		input = input,
	}
	out := make([dynamic]Search_Match, context.temp_allocator)
	for len(out) < limit {
		append(&out, searcher_advance(&it, iter_finder, &env) or_break)
	}
	return out[:]
}

// The captures of all matches of the Pike VM, up to `limit`, each as
// `captures_text` writes it. Temp memory.
pikevm_captures_all :: proc(vm: ^Pikevm_Pike_VM, cache: ^Pikevm_Cache, input: Input, limit: int) -> []string {
	caps := pikevm_pike_vm_create_captures(vm)
	defer util_captures_destroy(&caps)
	env := Iter_Env {
		vm    = vm,
		cache = cache,
		caps  = &caps,
	}
	it := Searcher {
		input = input,
	}
	out := make([dynamic]string, context.temp_allocator)
	for len(out) < limit {
		_, _ = searcher_advance(&it, iter_finder, &env)
		if !util_captures_is_match(&caps) {
			break
		}
		append(&out, captures_text(&caps))
	}
	return out[:]
}

// ---- The oracle's text ----

span_text :: proc(b: ^strings.Builder, start, end: int) {
	fmt.sbprintf(b, "%d-%d", start, end)
}

// `pid:start-end`, the matches joined by spaces, or `-`. Temp memory.
matches_text :: proc(matches: []Search_Match) -> string {
	if len(matches) == 0 {
		return "-"
	}
	b := strings.builder_make(context.temp_allocator)
	for m, i in matches {
		if i > 0 {
			strings.write_byte(&b, ' ')
		}
		fmt.sbprintf(&b, "%d:", u32(m.pattern))
		span_text(&b, search_match_start(m), search_match_end(m))
	}
	return strings.to_string(b)
}

// `pid:` then every group of the matching pattern, `start-end` or `_`,
// joined by commas. Temp memory.
captures_text :: proc(caps: ^Util_Captures) -> string {
	b := strings.builder_make(context.temp_allocator)
	pid, _ := util_captures_pattern(caps)
	fmt.sbprintf(&b, "%d:", u32(pid))
	for i in 0 ..< util_captures_group_len(caps) {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		if span, ok := util_captures_get_group(caps, i); ok {
			span_text(&b, span.start, span.end)
		} else {
			strings.write_byte(&b, '_')
		}
	}
	return strings.to_string(b)
}

// The captures' texts joined by spaces, or `-`. Temp memory.
captures_list_text :: proc(caps: []string) -> string {
	if len(caps) == 0 {
		return "-"
	}
	return strings.join(caps, " ", context.temp_allocator)
}

// `len=pid:slot,slot,...`, `-` for no pattern and `_` for an absent slot.
// Temp memory.
slots_text :: proc(pid: Maybe(Pattern_ID), slots: []Non_Max_Usize) -> string {
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "%d=", len(slots))
	if p, ok := pid.?; ok {
		fmt.sbprintf(&b, "%d", u32(p))
	} else {
		strings.write_byte(&b, '-')
	}
	strings.write_byte(&b, ':')
	for s, i in slots {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		if s == 0 {
			strings.write_byte(&b, '_')
		} else {
			fmt.sbprintf(&b, "%d", non_max_usize_get(s))
		}
	}
	return strings.to_string(b)
}

// The slot counts searched: none, one, two, three, the implicit groups' and
// every group's, each at most `slot_len`, once each, in order. Temp memory.
slot_lens :: proc(slot_len, implicit: int) -> []int {
	out := make([dynamic]int, context.temp_allocator)
	for l in ([]int{0, 1, 2, 3, implicit, slot_len}) {
		if l > slot_len {
			continue
		}
		dup := false
		for x in out {
			dup = dup || x == l
		}
		if !dup {
			append(&out, l)
		}
	}
	// Sorted: insertion order is ascending but for `implicit` < 3.
	for i in 1 ..< len(out) {
		for j := i; j > 0 && out[j - 1] > out[j]; j -= 1 {
			out[j - 1], out[j] = out[j], out[j - 1]
		}
	}
	return out[:]
}

// ---- Reading testdata/pikevm ----

// The lines of a testdata file, without the final newline's empty line.
// Returns memory from `context.allocator`: free `data`, then `lines`.
read_golden_lines :: proc(t: ^testing.T, name: string) -> (data: []byte, lines: []string, ok: bool) {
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

hex_value :: proc(c_: u8) -> u8 {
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

// Undoes the oracle's byte escaping: `\\`, `\t`, `\n`, `\r` and `\xHH`.
// Temp memory.
unescape_bytes :: proc(s: string) -> string {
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
			strings.write_byte(&b, hex_value(s[i + 1]) << 4 | hex_value(s[i + 2]))
			i += 2
		case:
			strings.write_byte(&b, '\\')
			strings.write_byte(&b, s[i])
		}
	}
	return strings.to_string(b)
}

parse_int :: proc(s: string) -> int {
	n := 0
	for c in s {
		n = n * 10 + int(c - '0')
	}
	return n
}

// Parses a row's case columns (see the README); `rest` is the result
// columns. Temp memory.
parse_case :: proc(line: string) -> (c_: Pikevm_Case, rest: []string) {
	fields := strings.split(line, "\t", context.temp_allocator)
	c_.name = fields[0]
	c_.case_insensitive = fields[1] == "1"
	c_.unicode = fields[2] == "1"
	c_.utf8 = fields[3] == "1"
	c_.line_terminator = hex_value(fields[4][0]) << 4 | hex_value(fields[4][1])
	switch {
	case fields[5] == "n":
		c_.anchored = Anchored_No{}
	case fields[5] == "y":
		c_.anchored = Anchored_Yes{}
	case:
		c_.anchored = Pattern_ID(parse_int(fields[5][1:]))
	}
	c_.kind = .All if fields[6] == "all" else .Leftmost_First
	c_.earliest = fields[7] == "earliest"
	if fields[8] != "-" {
		c_.limit = parse_int(fields[8])
	}
	c_.start = parse_int(fields[9])
	c_.end = parse_int(fields[10])
	count := parse_int(fields[11])
	patterns := make([]string, count, context.temp_allocator)
	for i in 0 ..< count {
		patterns[i] = unescape_bytes(fields[12 + i])
	}
	c_.patterns = patterns
	c_.haystack = unescape_bytes(fields[12 + count])
	return c_, fields[13 + count:]
}

// Reports a mismatch; false once `PIKEVM_MAX_REPORTED` are reported.
report :: proc(t: ^testing.T, reported: ^int, n: int, c_: ^Pikevm_Case, what, got, want: string) -> bool {
	reported^ += 1
	testing.expectf(
		t,
		false,
		"line %d (%s %q on %q) %s:\ngot  %s\nwant %s",
		n + 1,
		c_.name,
		c_.patterns,
		c_.haystack,
		what,
		got,
		want,
	)
	return reported^ < PIKEVM_MAX_REPORTED
}

// ---- testdata/pikevm: golden tests ----

// Every case of suite.tsv: whether the Pike VM matches, all its matches, and
// their captures.
@(test)
port__nfa__thompson__pikevm__suite_matches_the_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden_lines(t, "testdata/pikevm/suite.tsv")
	if !ok {
		return
	}
	defer delete(data)
	defer delete(lines)
	testing.expect(t, len(lines) > 0, "no rows")
	reported := 0
	for line, n in lines {
		defer free_all(context.temp_allocator)
		c, want := parse_case(line)
		vm, built := build_pikevm(&c)
		if !built {
			if !report(t, &reported, n, &c, "build", "error", "ok") {
				return
			}
			continue
		}
		defer pikevm_pike_vm_destroy(&vm)
		cache := pikevm_cache_make(&vm)
		defer pikevm_cache_destroy(&cache)
		limit := c.limit.? or_else max(int)
		got := [3]string {
			"1" if pikevm_pike_vm_is_match(&vm, &cache, case_input(&c)) else "0",
			matches_text(pikevm_find_all(&vm, &cache, case_input(&c), limit)),
			captures_list_text(pikevm_captures_all(&vm, &cache, case_input(&c), limit)),
		}
		names := [3]string{"is_match", "find", "captures"}
		for i in 0 ..< 3 {
			if got[i] != want[i] && !report(t, &reported, n, &c, names[i], got[i], want[i]) {
				return
			}
		}
	}
}

// Every case of slots.tsv: `pikevm_pike_vm_search_slots` with every slot
// count of `slot_lens`, including too few for the UTF-8 empty-match checks
// (one pattern's stack slots and several patterns' heap slots).
@(test)
port__nfa__thompson__pikevm__search_slots_match_the_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden_lines(t, "testdata/pikevm/slots.tsv")
	if !ok {
		return
	}
	defer delete(data)
	defer delete(lines)
	testing.expect(t, len(lines) > 0, "no rows")
	reported := 0
	for line, n in lines {
		defer free_all(context.temp_allocator)
		c, want := parse_case(line)
		vm, built := build_pikevm(&c)
		if !built {
			if !report(t, &reported, n, &c, "build", "error", "ok") {
				return
			}
			continue
		}
		defer pikevm_pike_vm_destroy(&vm)
		cache := pikevm_cache_make(&vm)
		defer pikevm_cache_destroy(&cache)
		gi := vm.nfa.group_info
		lens := slot_lens(group_info_slot_len(gi), group_info_implicit_slot_len(gi))
		if len(lens) != len(want) {
			if !report(
				t,
				&reported,
				n,
				&c,
				"slot counts",
				fmt.tprint(lens),
				strings.join(want, "\t", context.temp_allocator),
			) {
				return
			}
			continue
		}
		for l, i in lens {
			slots := make([]Non_Max_Usize, l, context.temp_allocator)
			input := case_input(&c)
			pid := pikevm_pike_vm_search_slots(&vm, &cache, &input, slots)
			got := slots_text(pid, slots)
			if got != want[i] && !report(t, &reported, n, &c, "search_slots", got, want[i]) {
				return
			}
		}
	}
}

// Every case of meta.tsv, on a meta regex: whether it matches, all its matches,
// their captures, the first half match, and `meta_regex_search_slots` with
// every slot count of `slot_lens`. `*` marks a result the oracle leaves
// unspecified, which is skipped.
@(test)
port__meta__strategy__core_matches_the_crate :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, lines, ok := read_golden_lines(t, "testdata/pikevm/meta.tsv")
	if !ok {
		return
	}
	defer delete(data)
	defer delete(lines)
	testing.expect(t, len(lines) > 0, "no rows")
	reported := 0
	for line, n in lines {
		defer free_all(context.temp_allocator)
		c, want := parse_case(line)
		re, built := build_meta(&c)
		if !built {
			if !report(t, &reported, n, &c, "build", "error", "ok") {
				return
			}
			continue
		}
		defer meta_regex_destroy(&re)
		limit := c.limit.? or_else max(int)

		is_match := "1" if meta_regex_is_match(&re, case_input(&c)) else "0"

		finds := make([dynamic]Search_Match, context.temp_allocator)
		find_it := meta_regex_find_iter(&re, case_input(&c))
		for len(finds) < limit {
			append(&finds, find_matches_next(&find_it) or_break)
		}

		caps := make([dynamic]string, context.temp_allocator)
		caps_it := meta_regex_captures_iter(&re, case_input(&c))
		for len(caps) < limit {
			cm := captures_matches_next(&caps_it) or_break
			append(&caps, captures_text(&cm))
			util_captures_destroy(&cm)
		}
		captures_matches_destroy(&caps_it)

		half_input := case_input(&c)
		half := "-"
		if hm, found := meta_regex_search_half(&re, &half_input); found {
			half = fmt.tprintf("%d:%d", u32(hm.pattern), hm.offset)
		}

		got := make([dynamic]string, context.temp_allocator)
		append(&got, is_match, matches_text(finds[:]), captures_list_text(caps[:]), half)
		gi := meta_regex_group_info(&re)^
		for l in slot_lens(group_info_slot_len(gi), group_info_implicit_slot_len(gi)) {
			slots := make([]Non_Max_Usize, l, context.temp_allocator)
			input := case_input(&c)
			pid := meta_regex_search_slots(&re, &input, slots)
			append(&got, slots_text(pid, slots))
		}
		names := []string{"is_match", "find", "captures", "search_half"}
		if len(got) != len(want) {
			if !report(
				t,
				&reported,
				n,
				&c,
				"columns",
				strings.join(got[:], "\t", context.temp_allocator),
				strings.join(want, "\t", context.temp_allocator),
			) {
				return
			}
			continue
		}
		for i in 0 ..< len(got) {
			if want[i] == "*" || got[i] == want[i] {
				continue
			}
			what := names[i] if i < len(names) else "search_slots"
			if !report(t, &reported, n, &c, what, got[i], want[i]) {
				return
			}
		}
	}
}

// ---- Regressions ----

// What the slots hold before a search in the tests below.
SENTINEL :: Non_Max_Usize(124)

// Tests that we can call the Pike VM with more slots than is actually in the
// compiled regex.
@(test)
port__nfa__thompson__pikevm__regression__too_many_slots_normal_pattern :: proc(t: ^testing.T) {
	testkit.begin(t)
	expr, ok := pikevm_make(t, `abc`)
	if !ok {
		return
	}
	defer pikevm_pike_vm_destroy(&expr)
	s := "abc"
	input, span_ok := input_span(input_make(s), Span{start = 0, end = len(s)})
	testing.expect(t, span_ok)
	input = input_anchored(input, Anchored_Yes{})

	cache := pikevm_cache_make(&expr)
	defer pikevm_cache_destroy(&cache)
	// Reuse the cache with both partial and oversized slot slices.
	for count in ([]int{0, 1, 2, 32, 4, 2}) {
		slots := make([]Non_Max_Usize, count, context.temp_allocator)
		slice.fill(slots, SENTINEL)
		pid := pikevm_pike_vm_search_slots(&expr, &cache, &input, slots)
		testing.expect_value(t, pid, Maybe(Pattern_ID)(Pattern_ID(0)))
		expected := [2]Non_Max_Usize{non_max_usize_make(0), non_max_usize_make(3)}
		for slot, i in slots {
			testing.expect_value(t, slot, expected[i] if i < len(expected) else SENTINEL)
		}
	}
}

// The same with an optional capture, and with a pattern that can match empty
// strings.
@(test)
port__nfa__thompson__pikevm__regression__too_many_slots_capturing_pattern :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		haystack: string,
		expected: [6]Non_Max_Usize,
	}
	n :: non_max_usize_make
	cases := []Case{{"ab", {n(0), n(2), n(0), n(1), n(1), n(2)}}, {"a", {n(0), n(1), n(0), n(1), 0, 0}}}
	for pattern in ([]string{`(a)(b)?`, `(a*)(b)?`}) {
		re := pikevm_make(t, pattern) or_continue
		defer pikevm_pike_vm_destroy(&re)
		cache := pikevm_cache_make(&re)
		defer pikevm_cache_destroy(&cache)
		for c in cases {
			slots: [32]Non_Max_Usize
			slice.fill(slots[:], SENTINEL)
			input := input_make(c.haystack)
			pid := pikevm_pike_vm_search_slots(&re, &cache, &input, slots[:])
			testing.expect_value(t, pid, Maybe(Pattern_ID)(Pattern_ID(0)))
			for slot, i in slots {
				testing.expect_value(t, slot, c.expected[i] if i < len(c.expected) else SENTINEL)
			}
		}
	}
}

// ---- Examples ----

// `pikevm_pike_vm_is_match`: basic usage.
@(test)
port__nfa__thompson__pikevm__pike_vm__is_match__basic :: proc(t: ^testing.T) {
	testkit.begin(t)
	re, ok := pikevm_make(t, "foo[0-9]+bar")
	if !ok {
		return
	}
	defer pikevm_pike_vm_destroy(&re)
	cache := pikevm_cache_make(&re)
	defer pikevm_cache_destroy(&cache)

	testing.expect(t, pikevm_pike_vm_is_match(&re, &cache, input_make("foo12345bar")))
	testing.expect(t, !pikevm_pike_vm_is_match(&re, &cache, input_make("foobar")))
}

// `pikevm_pike_vm_is_match`: consistency with search APIs, with and without
// UTF-8 mode.
@(test)
port__nfa__thompson__pikevm__pike_vm__is_match__utf8 :: proc(t: ^testing.T) {
	testkit.begin(t)
	re, ok := pikevm_make(t, "a*")
	if !ok {
		return
	}
	defer pikevm_pike_vm_destroy(&re)
	cache := pikevm_cache_make(&re)
	defer pikevm_cache_destroy(&cache)
	input, span_ok := input_span(input_make("☃"), Span{start = 1, end = 2})
	testing.expect(t, span_ok)
	testing.expect(t, !pikevm_pike_vm_is_match(&re, &cache, input))

	patterns := []string{"a*"}
	c := case_make(patterns, "")
	// UTF-8 mode is off in the NFA; the syntax stays UTF-8.
	hirs, syntax_err := parse_many_with(c.patterns, SYNTAX_CONFIG_DEFAULT)
	testing.expect(t, syntax_err == nil)
	defer {
		support.destroy_list(&hirs, hir_destroy, context.allocator)
	}
	compiler := compiler_make()
	defer compiler_destroy(&compiler)
	compiler.config.utf8 = false
	nfa_, build_err := compiler_build_from_hir(&compiler, &hirs[0])
	testing.expect(t, build_err == nil)
	re2, vm_err := pikevm_pike_vm_make_from_nfa(nfa_)
	testing.expect(t, vm_err == nil)
	defer pikevm_pike_vm_destroy(&re2)
	cache2 := pikevm_cache_make(&re2)
	defer pikevm_cache_destroy(&cache2)
	testing.expect(t, pikevm_pike_vm_is_match(&re2, &cache2, input))
}

// Leftmost-first semantics.
@(test)
port__nfa__thompson__pikevm__pike_vm__find :: proc(t: ^testing.T) {
	testkit.begin(t)
	re, ok := pikevm_make(t, "foo[0-9]+")
	if !ok {
		return
	}
	defer pikevm_pike_vm_destroy(&re)
	cache := pikevm_cache_make(&re)
	defer pikevm_cache_destroy(&cache)
	caps := pikevm_pike_vm_create_captures(&re)
	defer util_captures_destroy(&caps)
	input := input_make("foo12345")
	pikevm_pike_vm_search(&re, &cache, &input, &caps)
	expected, _ := search_match_make(0, Span{start = 0, end = 8})
	testing.expect_value(t, testkit.maybe(util_captures_get_match(&caps)), Maybe(Search_Match)(expected))

	// Even though a match is found after reading the first byte (`a`),
	// the leftmost first match semantics demand that we find the earliest
	// match that prefers earlier parts of the pattern over later parts.
	re2, ok2 := pikevm_make(t, "abc|a")
	if !ok2 {
		return
	}
	defer pikevm_pike_vm_destroy(&re2)
	cache2 := pikevm_cache_make(&re2)
	defer pikevm_cache_destroy(&cache2)
	caps2 := pikevm_pike_vm_create_captures(&re2)
	defer util_captures_destroy(&caps2)
	input2 := input_make("abc")
	pikevm_pike_vm_search(&re2, &cache2, &input2, &caps2)
	expected2, _ := search_match_make(0, Span{start = 0, end = 3})
	testing.expect_value(t, testkit.maybe(util_captures_get_match(&caps2)), Maybe(Search_Match)(expected2))
}

// The groups of a date.
@(test)
port__nfa__thompson__pikevm__pike_vm__captures :: proc(t: ^testing.T) {
	testkit.begin(t)
	re, ok := pikevm_make(t, `^([0-9]{4})-([0-9]{2})-([0-9]{2})$`)
	if !ok {
		return
	}
	defer pikevm_pike_vm_destroy(&re)
	cache := pikevm_cache_make(&re)
	defer pikevm_cache_destroy(&cache)
	caps := pikevm_pike_vm_create_captures(&re)
	defer util_captures_destroy(&caps)

	input := input_make("2010-03-14")
	pikevm_pike_vm_search(&re, &cache, &input, &caps)
	testing.expect(t, util_captures_is_match(&caps))
	g1, ok1 := util_captures_get_group(&caps, 1)
	testing.expect(t, ok1)
	testing.expect_value(t, g1, Span{start = 0, end = 4})
	g2, ok2 := util_captures_get_group(&caps, 2)
	testing.expect(t, ok2)
	testing.expect_value(t, g2, Span{start = 5, end = 7})
	g3, ok3 := util_captures_get_group(&caps, 3)
	testing.expect(t, ok3)
	testing.expect_value(t, g3, Span{start = 8, end = 10})
}

// Specific pattern search.
@(test)
port__nfa__thompson__pikevm__pike_vm__search__specific_pattern :: proc(t: ^testing.T) {
	testkit.begin(t)
	patterns := []string{"[a-z0-9]{6}", "[a-z][a-z0-9]{5}"}
	c := case_make(patterns, "")
	re, ok := build_pikevm(&c)
	testing.expect(t, ok)
	if !ok {
		return
	}
	defer pikevm_pike_vm_destroy(&re)
	cache := pikevm_cache_make(&re)
	defer pikevm_cache_destroy(&cache)
	caps := pikevm_pike_vm_create_captures(&re)
	defer util_captures_destroy(&caps)
	haystack := "foo123"

	// Since we are using the default leftmost-first match and both
	// patterns match at the same starting position, only the first pattern
	// will be returned in this case when doing a search for any of the
	// patterns.
	expected, _ := search_match_make(0, Span{start = 0, end = 6})
	input := input_make(haystack)
	pikevm_pike_vm_search(&re, &cache, &input, &caps)
	testing.expect_value(t, testkit.maybe(util_captures_get_match(&caps)), Maybe(Search_Match)(expected))

	// But if we want to check whether some other pattern matches, then we
	// can provide its pattern ID.
	expected2, _ := search_match_make(1, Span{start = 0, end = 6})
	input2 := input_anchored(input_make(haystack), Pattern_ID(1))
	pikevm_pike_vm_search(&re, &cache, &input2, &caps)
	testing.expect_value(t, testkit.maybe(util_captures_get_match(&caps)), Maybe(Search_Match)(expected2))
}

// Specifying the bounds of a search.
@(test)
port__nfa__thompson__pikevm__pike_vm__search__bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	re, ok := pikevm_make(t, `\b[0-9]{3}\b`)
	if !ok {
		return
	}
	defer pikevm_pike_vm_destroy(&re)
	cache := pikevm_cache_make(&re)
	defer pikevm_cache_destroy(&cache)
	caps := pikevm_pike_vm_create_captures(&re)
	defer util_captures_destroy(&caps)
	haystack := "foo123bar"

	// Since we sub-slice the haystack, the search doesn't know about
	// the larger context and assumes that `123` is surrounded by word
	// boundaries. And of course, the match position is reported relative
	// to the sub-slice as well, which means we get `0..3` instead of
	// `3..6`.
	expected, _ := search_match_make(0, Span{start = 0, end = 3})
	input := input_make(haystack[3:6])
	pikevm_pike_vm_search(&re, &cache, &input, &caps)
	testing.expect_value(t, testkit.maybe(util_captures_get_match(&caps)), Maybe(Search_Match)(expected))

	// But if we provide the bounds of the search within the context of the
	// entire haystack, then the search can take the surrounding context
	// into account. (And if we did find a match, it would be reported
	// as a valid offset into `haystack` instead of its sub-slice.)
	input2, span_ok := input_span(input_make(haystack), Span{start = 3, end = 6})
	testing.expect(t, span_ok)
	pikevm_pike_vm_search(&re, &cache, &input2, &caps)
	testing.expect_value(t, testkit.maybe(util_captures_get_match(&caps)), Maybe(Search_Match)(nil))
}

// The overall match offsets of a multi-pattern search, without a
// `Util_Captures`.
@(test)
port__nfa__thompson__pikevm__pike_vm__search_slots :: proc(t: ^testing.T) {
	testkit.begin(t)
	patterns := []string{`\pL+`, `\d+`}
	c := case_make(patterns, "")
	re, ok := build_pikevm(&c)
	testing.expect(t, ok)
	if !ok {
		return
	}
	defer pikevm_pike_vm_destroy(&re)
	cache := pikevm_cache_make(&re)
	defer pikevm_cache_destroy(&cache)
	input := input_make("!@#123")

	// We only care about the overall match offsets here, so we just
	// allocate two slots for each pattern. Each slot records the start
	// and end of the match.
	slots: [4]Non_Max_Usize
	pid := pikevm_pike_vm_search_slots(&re, &cache, &input, slots[:])
	testing.expect_value(t, pid, Maybe(Pattern_ID)(Pattern_ID(1)))

	// The overall match offsets are always at 'pid * 2' and 'pid * 2 + 1'. See
	// `Group_Info` for more details on the mapping between groups and slot
	// indices.
	slot_start := int(pid.? or_else 0) * 2
	slot_end := slot_start + 1
	testing.expect_value(t, non_max_usize_get(slots[slot_start]), 3)
	testing.expect_value(t, non_max_usize_get(slots[slot_end]), 6)
}

// Re-purposing a cache for another Pike VM.
@(test)
port__nfa__thompson__pikevm__pike_vm__reset_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	re1, ok1 := pikevm_make(t, `\w`)
	if !ok1 {
		return
	}
	defer pikevm_pike_vm_destroy(&re1)
	re2, ok2 := pikevm_make(t, `\W`)
	if !ok2 {
		return
	}
	defer pikevm_pike_vm_destroy(&re2)

	cache := pikevm_cache_make(&re1)
	defer pikevm_cache_destroy(&cache)
	got1 := pikevm_find_all(&re1, &cache, input_make("Δ"), 1)
	expected1, _ := search_match_make(0, Span{start = 0, end = 2})
	testing.expect_value(t, len(got1), 1)
	if len(got1) == 1 {
		testing.expect_value(t, got1[0], expected1)
	}

	// Using 'cache' with re2 is not allowed. It may result in bounds failures
	// or incorrect results. In order to re-purpose the cache, we must reset it
	// with the Pike VM we'd like to use it with.
	//
	// Similarly, after this reset, using the cache with 're1' is also not
	// allowed.
	pikevm_pike_vm_reset_cache(&re2, &cache)
	got2 := pikevm_find_all(&re2, &cache, input_make("☃"), 1)
	expected2, _ := search_match_make(0, Span{start = 0, end = 3})
	testing.expect_value(t, len(got2), 1)
	if len(got2) == 1 {
		testing.expect_value(t, got2[0], expected2)
	}
	free_all(context.temp_allocator)
}

// Unicode word boundaries by default.
@(test)
port__nfa__thompson__pikevm__pike_vm__unicode_word_boundary :: proc(t: ^testing.T) {
	testkit.begin(t)
	re, ok := pikevm_make(t, `\b\w+\b`)
	if !ok {
		return
	}
	defer pikevm_pike_vm_destroy(&re)
	cache := pikevm_cache_make(&re)
	defer pikevm_cache_destroy(&cache)

	got := pikevm_find_all(&re, &cache, input_make("Шерлок Холмс"), max(int))
	testing.expect_value(t, matches_text(got), "0:0-12 0:13-23")
	free_all(context.temp_allocator)
}

// The number of patterns and the configuration.
@(test)
port__nfa__thompson__pikevm__pike_vm__pattern_len :: proc(t: ^testing.T) {
	testkit.begin(t)
	patterns := []string{"[0-9]+", "[a-z]+", "[A-Z]+"}
	c := case_make(patterns, "")
	c.kind = .All
	re, ok := build_pikevm(&c)
	testing.expect(t, ok)
	if !ok {
		return
	}
	defer pikevm_pike_vm_destroy(&re)
	testing.expect_value(t, pikevm_pike_vm_pattern_len(&re), 3)
	testing.expect_value(t, pikevm_config_get_match_kind(re.config), Match_Kind.All)
	testing.expect_value(t, len(re.nfa.start_pattern), 3)
}
