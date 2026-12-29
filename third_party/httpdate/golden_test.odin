#+test
#+private file
// Compares lib.odin and date.odin with the oracle's results in
// testdata/expected.txt for testdata/inputs.txt (testdata/README.md).
package mln_third_party_httpdate

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// At most this many mismatches are reported.
MAX_REPORTED :: 20

// An inputs.txt line unescaped: `\\` is a backslash and `\xHH` the byte HH.
// Returns memory from the temp allocator; false on a malformed escape.
unescape :: proc(line: string) -> (s: string, ok: bool) {
	b := strings.builder_make(context.temp_allocator)
	i := 0
	for i < len(line) {
		c := line[i]
		if c != '\\' {
			strings.write_byte(&b, c)
			i += 1
			continue
		}
		if i + 1 < len(line) && line[i + 1] == '\\' {
			strings.write_byte(&b, '\\')
			i += 2
			continue
		}
		if i + 3 < len(line) && line[i + 1] == 'x' {
			v, v_ok := strconv.parse_u64_of_base(line[i + 2:i + 4], 16)
			if !v_ok || v > 0xff {
				return "", false
			}
			strings.write_byte(&b, u8(v))
			i += 4
			continue
		}
		return "", false
	}
	return strings.to_string(b), true
}

// The lines of a testdata file, without the final newline's empty line.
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

@(test)
port__date__dates_parse_as_httpdate :: proc(t: ^testing.T) {
	testkit.begin(t)
	inputs, inputs_ok := read_lines(t, "testdata/inputs.txt")
	expected, expected_ok := read_lines(t, "testdata/expected.txt")
	if !inputs_ok || !expected_ok {
		return
	}
	if !testing.expectf(
		t,
		len(inputs) == len(expected),
		"inputs.txt has %d lines, expected.txt %d",
		len(inputs),
		len(expected),
	) {
		return
	}
	mismatches := 0
	parsed := 0
	for line, i in inputs {
		input, input_ok := unescape(line)
		if !input_ok {
			testing.expectf(t, false, "inputs.txt:%d: malformed escape in %q", i + 1, line)
			continue
		}
		want := expected[i]
		got: string
		d, err := parse_http_date(input)
		if err == nil {
			parsed += 1
			got = fmt.tprintf("ok\t%d", d)
		} else {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, "err\t")
			error_format(&b, err)
			got = strings.to_string(b)
		}
		// `http_date_from_str` agrees with `parse_http_date` on success.
		_, from_str_err := http_date_from_str(input)
		if got != want || from_str_err != err {
			mismatches += 1
			if mismatches <= MAX_REPORTED {
				testing.expectf(
					t,
					false,
					"inputs.txt:%d: parse_http_date(%q) = %q (from_str: %v), want %q",
					i + 1,
					input,
					got,
					from_str_err,
					want,
				)
			}
		}
	}
	testing.expectf(t, mismatches == 0, "%d of %d inputs differ from httpdate", mismatches, len(inputs))
	testing.expectf(t, parsed > 0, "no input parsed")
}
