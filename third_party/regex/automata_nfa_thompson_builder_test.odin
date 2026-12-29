#+test
#+private file
package mln_third_party_regex

// The golden test compares the builder and the NFAs it makes with the results
// of the oracle in testdata/nfa, whose README says how they are made.

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// The assertion a testdata file writes as `1 << look`.
look_from_repr :: proc(repr: u32) -> (look: Look, ok: bool) {
	if intrinsics.count_ones(repr) != 1 || repr >= 1 << len(Look) {
		return
	}
	return Look(intrinsics.count_trailing_zeros(repr)), true
}

// At most this many mismatches are reported per test.
MAX_REPORTED :: 20

// This asserts that the size counted for a builder state isn't changed. A size
// limit is compared with a sum of such sizes, so another size would admit other
// patterns.
@(test)
port__nfa__thompson__builder__tests__state_has_small_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, COUNTED_SIZE_OF_BUILDER_STATE, 32)
}

// This asserts that the size counted for an NFA state isn't changed; see the
// test above.
@(test)
port__nfa__thompson__nfa__tests__state_has_small_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, COUNTED_SIZE_OF_NFA_STATE, 24)
}

// ---- builder.tsv: scripts of builder calls ----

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

parse_int :: proc(s: string) -> int {
	v, _ := strconv.parse_int(s, 10)
	return v
}

parse_hex :: proc(s: string) -> int {
	v, _ := strconv.parse_int(s, 16)
	return v
}

sid :: proc(s: string) -> State_ID {
	return State_ID(parse_int(s))
}

// `<hh>-<hh>><n>`.
trans :: proc(s: string) -> Nfa_Transition {
	range, _, next := strings.partition(s, ">")
	start, _, end := strings.partition(range, "-")
	return {start = u8(parse_hex(start)), end = u8(parse_hex(end)), next = sid(next)}
}

// A comma-separated list of state IDs, from `context.allocator`.
id_list :: proc(s: string) -> [dynamic]State_ID {
	out := make([dynamic]State_ID)
	if s == "" {
		return out
	}
	for part in strings.split(s, ",", context.temp_allocator) {
		append(&out, sid(part))
	}
	return out
}

// `err:<message>`, with the message of the `Group_Info_Error` after it if there
// is one, or `panic:<text>` for a misuse, on which the oracle panics.
error_text :: proc(err: Thompson_Error_Build_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	if misuse, ok := err.kind.(Thompson_Error_Build_Error_Kind_Misuse); ok {
		fmt.sbprintf(&b, "panic:%s", string(misuse))
		return strings.to_string(b)
	}
	strings.write_string(&b, "err:")
	thompson_error_build_error_format(&b, err)
	if gi_err, ok := err.kind.(Group_Info_Error); ok {
		strings.write_string(&b, ": ")
		group_info_error_format(&b, gi_err)
	}
	return strings.to_string(b)
}

dump :: proc(b: ^strings.Builder, nfa: NFA) {
	fmt.sbprintf(b, "sa=%d su=%d sp=[", nfa.start_anchored, nfa.start_unanchored)
	for p in 0 ..< len(nfa.start_pattern) {
		if p > 0 {
			strings.write_byte(b, ',')
		}
		start, _ := nfa_start_pattern(nfa, Pattern_ID(p))
		fmt.sbprintf(b, "%d", start)
	}
	gi := nfa.group_info
	fmt.sbprintf(
		b,
		"] pl=%d cap=%d emp=%d u8=%d rev=%d asa=%d lt=%02x any=%x pre=%x mem=%d gi=%d/%d/%d states=[",
		len(nfa.start_pattern),
		int(nfa.has_capture),
		int(nfa.has_empty),
		int(nfa.utf8),
		int(nfa.reverse),
		int(nfa_is_always_start_anchored(nfa)),
		nfa.look_matcher.lineterm,
		transmute(u32)nfa.look_set_any,
		transmute(u32)nfa.look_set_prefix_any,
		nfa_memory_usage(nfa),
		group_info_pattern_len(gi),
		group_info_all_group_len(gi),
		group_info_slot_len(gi),
	)
	for state, i in nfa.states {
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

// Runs one op of a script (testdata/nfa/README.md) and returns its result,
// in the temp allocator.
run_op :: proc(b: ^Thompson_Builder, op: string) -> string {
	code, arg := op[:1], op[1:]
	out := strings.builder_make(context.temp_allocator)
	err: Thompson_Error_Build_Error
	id: State_ID
	is_id := true
	switch code {
	case "P":
		pid: Pattern_ID
		pid, err = thompson_builder_start_pattern(b)
		id = State_ID(pid)
	case "F":
		pid: Pattern_ID
		pid, err = thompson_builder_finish_pattern(b, sid(arg))
		id = State_ID(pid)
	case "E":
		id, err = thompson_builder_add_empty(b)
	case "U":
		id, err = thompson_builder_add_union(b, id_list(arg))
	case "V":
		id, err = thompson_builder_add_union_reverse(b, id_list(arg))
	case "R":
		id, err = thompson_builder_add_range(b, trans(arg))
	case "S":
		ts := make([dynamic]Nfa_Transition)
		if arg != "" {
			for part in strings.split(arg, ",", context.temp_allocator) {
				append(&ts, trans(part))
			}
		}
		id, err = thompson_builder_add_sparse(b, ts)
	case "K":
		repr, _, next := strings.partition(arg, ">")
		look, _ := look_from_repr(u32(parse_hex(repr)))
		id, err = thompson_builder_add_look(b, sid(next), look)
	case "C":
		index, eq, name := strings.partition(arg, "=")
		name_: Maybe(string)
		if eq != "" {
			name_ = name
		}
		gi, _ := strconv.parse_u64(index, 10)
		id, err = thompson_builder_add_capture_start(b, STATE_ID_ZERO, u32(gi), name_)
	case "D":
		gi, _ := strconv.parse_u64(arg, 10)
		id, err = thompson_builder_add_capture_end(b, STATE_ID_ZERO, u32(gi))
	case "X":
		id, err = thompson_builder_add_fail(b)
	case "M":
		id, err = thompson_builder_add_match(b)
	case "H":
		from, _, to := strings.partition(arg, ">")
		err = thompson_builder_patch(b, sid(from), sid(to))
		is_id = false
	case "L":
		limit: Maybe(int)
		if arg != "_" {
			limit = parse_int(arg)
		}
		err = thompson_builder_set_size_limit(b, limit)
		is_id = false
	case "u":
		b.utf8 = arg == "1"
		is_id = false
	case "r":
		b.reverse = arg == "1"
		is_id = false
	case "T":
		b.look_matcher = LOOK_MATCHER_DEFAULT
		look_matcher_set_line_terminator(&b.look_matcher, u8(parse_hex(arg)))
		is_id = false
	case "Z":
		thompson_builder_clear(b)
		is_id = false
	case "B":
		a, _, u := strings.partition(arg, ",")
		nfa, build_err := thompson_builder_build(b, sid(a), sid(u))
		if build_err != nil {
			return error_text(build_err)
		}
		defer nfa_destroy(&nfa)
		strings.write_string(&out, "ok:")
		dump(&out, nfa)
		return strings.to_string(out)
	case:
		return fmt.tprintf("unknown op %s", op)
	}
	if err != nil {
		return error_text(err)
	}
	if is_id {
		return fmt.tprintf("ok:%d", id)
	}
	return "ok:"
}

run_script :: proc(script: string) -> string {
	b := thompson_builder_make(context.allocator)
	defer thompson_builder_destroy(&b)
	out := strings.builder_make(context.temp_allocator)
	for op, i in strings.split(script, " ", context.temp_allocator) {
		if i > 0 {
			strings.write_byte(&out, ';')
		}
		fmt.sbprintf(&out, "%s@%d", run_op(&b, op), thompson_builder_memory_usage(&b))
	}
	return strings.to_string(out)
}

@(test)
port__nfa__thompson__builder__scripts_match_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines, ok := read_lines(t, "testdata/nfa/builder.tsv")
	if !ok {
		return
	}
	reported := 0
	for line, n in lines {
		script, _, want := strings.partition(line, "\t")
		got := run_script(script)
		if got != want {
			reported += 1
			testing.expectf(t, false, "line %d (%s):\ngot  %s\nwant %s", n + 1, script, got, want)
			if reported >= MAX_REPORTED {
				return
			}
		}
	}
}
