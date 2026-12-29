#+test
#+private file
package mln_third_party_regex

// The results of the regex crate 1.13.2 are in testdata/replace.tsv: see
// testdata/README.md.

import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// At most this many mismatches are reported.
MAX_REPORTED :: 20

// A replace.tsv field unescaped: `\\`, `\t`, `\n`, `\r` and `\xHH`. Returns
// memory from the temp allocator; false on a malformed escape.
unescape :: proc(field: string) -> (s: string, ok: bool) {
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(field) {
		c := field[i]
		if c != '\\' {
			strings.write_byte(&b, c)
			i += 1
			continue
		}
		if i + 1 >= len(field) {
			return "", false
		}
		switch field[i + 1] {
		case '\\':
			strings.write_byte(&b, '\\')
			i += 2
		case 't':
			strings.write_byte(&b, '\t')
			i += 2
		case 'n':
			strings.write_byte(&b, '\n')
			i += 2
		case 'r':
			strings.write_byte(&b, '\r')
			i += 2
		case 'x':
			if i + 3 >= len(field) {
				return "", false
			}
			v, v_ok := strconv.parse_u64_of_base(field[i + 2:i + 4], 16)
			if !v_ok || v > 0xff {
				return "", false
			}
			strings.write_byte(&b, u8(v))
			i += 4
		case:
			return "", false
		}
	}
	return strings.to_string(b), true
}

// A row of replace.tsv, its fields unescaped.
Row :: struct {
	kind:     string,
	pattern:  string,
	haystack: string,
	key:      string,
	expected: string,
}

// The rows of testdata/replace.tsv, in temp memory.
read_rows :: proc(t: ^testing.T) -> (rows: []Row, ok: bool) {
	path := testkit.package_file("testdata/replace.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil, false
	}
	text := strings.trim_suffix(string(data), "\n")
	list := make([dynamic]Row, context.temp_allocator)
	for line, n in strings.split(text, "\n", context.temp_allocator) {
		fields := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(fields) == 5, "replace.tsv:%d: %d fields", n + 1, len(fields)) {
			return nil, false
		}
		row: Row
		row.kind = fields[0]
		u_ok: [4]bool
		row.pattern, u_ok[0] = unescape(fields[1])
		row.haystack, u_ok[1] = unescape(fields[2])
		row.key, u_ok[2] = unescape(fields[3])
		row.expected, u_ok[3] = unescape(fields[4])
		if !testing.expectf(t, u_ok == {true, true, true, true}, "replace.tsv:%d: malformed escape", n + 1) {
			return nil, false
		}
		append(&list, row)
	}
	return list[:], true
}

// Every replace.tsv row: `regex_is_match`, `regex_replace_all` with the
// row's template, `regex_captures` then `captures_name` with the row's group
// name, and `regex_make`'s result or error text, equal regex 1.13.2's results
// exactly.
@(test)
port__regex__string__replace_all_and_name_equal_the_crates :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, ok := read_rows(t)
	if !ok {
		return
	}
	testing.expect(t, len(rows) > 0)
	mismatches := 0
	re: Regex
	compiled := ""
	have := false
	defer if have {
		regex_destroy(&re)
	}
	for row, n in rows {
		if row.kind == "new" {
			// `regex_make` on its own: `ok`, or `err=` and the error's text.
			new_re, new_err := regex_make(row.pattern)
			got := "ok"
			if new_err != nil {
				b := strings.builder_make(context.temp_allocator)
				strings.write_string(&b, "err=")
				error_format(&b, new_err)
				got = strings.to_string(b)
			}
			regex_destroy(&new_re)
			if got != row.expected {
				mismatches += 1
				if mismatches <= MAX_REPORTED {
					testing.expectf(
						t,
						false,
						"replace.tsv:%d: new %q: got %q, want %q",
						n + 1,
						row.pattern,
						got,
						row.expected,
					)
				}
			}
			continue
		}
		if !have || row.pattern != compiled {
			if have {
				regex_destroy(&re)
				have = false
			}
			err: Error
			re, err = regex_make(row.pattern)
			if !testing.expectf(t, err == nil, "replace.tsv:%d: %q does not compile", n + 1, row.pattern) {
				return
			}
			compiled = row.pattern
			have = true
		}
		got: string
		switch row.kind {
		case "match":
			got = "true" if regex_is_match(&re, row.haystack) else "false"
		case "replace":
			got = regex_replace_all(&re, row.haystack, row.key)
		case "name":
			caps, found := regex_captures(&re, row.haystack)
			if !found {
				got = "none"
			} else {
				m, m_ok := captures_name(&caps, row.key)
				got = strings.concatenate({"=", match_as_str(m)}, context.temp_allocator) if m_ok else "unset"
				captures_destroy(&caps)
			}
		case:
			testing.expectf(t, false, "replace.tsv:%d: unknown row kind %q", n + 1, row.kind)
			return
		}
		if got != row.expected {
			mismatches += 1
			if mismatches <= MAX_REPORTED {
				testing.expectf(
					t,
					false,
					"replace.tsv:%d: %s %q on %q with %q: got %q, want %q",
					n + 1,
					row.kind,
					row.pattern,
					row.haystack,
					row.key,
					got,
					row.expected,
				)
			}
		}
	}
	testing.expectf(t, mismatches == 0, "%d of %d rows differ", mismatches, len(rows))
}

// Patterns and haystacks that are not UTF-8 or cut sequences short, and random
// pattern syntax neither crash nor leak. A pattern either compiles or returns
// an error with text; a compiled regex's matches lie inside the haystack, in
// order, without overlapping, and `regex_is_match` agrees with
// `regex_find_iter`.
@(test)
port__regex__string__malformed_patterns_and_haystacks_do_not_crash :: proc(t: ^testing.T) {
	testkit.begin(t)
	pieces := []string {
		"a",
		"b",
		"(",
		")",
		"(?:",
		"(?P<n>",
		"[",
		"]",
		"^",
		"-",
		"|",
		"*",
		"+?",
		"?",
		"{2}",
		"{1,",
		"\\",
		"\\b",
		"\\w",
		"\\pL",
		".",
		"$",
		"(?i)",
		"(?-u)",
		"\u00E9",
		"\u2603",
		"\U0001F600",
		"\xE2",
		"\xE2\x98",
		"\x80",
		"\xFF",
		"\xC0\xAF",
		"\xED\xA0\x80",
		"\xF4\x90\x80\x80",
	}
	state: u64 = 0xD1B54A32D192ED03
	next :: proc(x: ^u64) -> u64 {
		x^ ~= x^ << 13
		x^ ~= x^ >> 7
		x^ ~= x^ << 17
		return x^
	}
	random_text :: proc(state: ^u64, pieces: []string, max_len: u64) -> string {
		b := strings.builder_make(context.temp_allocator)
		n := next(state) % max_len
		for _ in 0 ..< n {
			strings.write_string(&b, pieces[next(state) % u64(len(pieces))])
		}
		return strings.to_string(b)
	}
	compiled := 0
	for _ in 0 ..< 3000 {
		pattern := random_text(&state, pieces, 8)
		re, err := regex_make(pattern)
		defer regex_destroy(&re)
		if err != nil {
			b := strings.builder_make(context.temp_allocator)
			error_format(&b, err)
			testing.expectf(t, len(strings.to_string(b)) > 0, "%q: an error without text", pattern)
			continue
		}
		compiled += 1
		for _ in 0 ..< 4 {
			haystack := random_text(&state, pieces, 12)
			it := regex_find_iter(&re, haystack)
			last_end := 0
			found := false
			for m in matches_next(&it) {
				found = true
				testing.expectf(
					t,
					last_end <= m.start && m.start <= m.end && m.end <= len(haystack),
					"%q on %q: match %d..%d after %d",
					pattern,
					haystack,
					m.start,
					m.end,
					last_end,
				)
				last_end = m.end
			}
			testing.expectf(
				t,
				regex_is_match(&re, haystack) == found,
				"%q on %q: is_match disagrees",
				pattern,
				haystack,
			)
			_ = regex_replace_all(&re, haystack, "<$1$n>")
			caps, caps_ok := regex_captures(&re, haystack)
			testing.expectf(t, caps_ok == found, "%q on %q: captures disagrees", pattern, haystack)
			if caps_ok {
				captures_destroy(&caps)
			}
		}
	}
	testing.expectf(t, compiled > 100, "only %d random patterns compiled", compiled)
}
