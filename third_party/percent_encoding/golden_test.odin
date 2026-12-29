#+test
#+private file
// Compares lib.odin with the oracle's results in testdata/expected.txt for the
// inputs in testdata/inputs.txt (testdata/README.md).
package mln_third_party_percent_encoding

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

import "mln:support/testkit"

// At most this many mismatches are reported.
MAX_REPORTED :: 20

// The lines of the testdata file `name`, in temp memory; false (with a
// failed expectation) when it cannot be read.
read_lines :: proc(t: ^testing.T, name: string) -> (lines: []string, ok: bool) {
	path := testkit.package_file(name)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	text := string(data)
	out := make([dynamic]string, context.temp_allocator)
	for line in strings.split_lines_iterator(&text) {
		append(&out, line)
	}
	return out[:], true
}

// The bytes of an inputs.txt line: `\\` is a backslash, `\xHH` a byte; false
// on a malformed escape.
unescape :: proc(line: string) -> (bytes_: []u8, ok: bool) {
	out := make([dynamic]u8, context.temp_allocator)
	for i := 0; i < len(line); {
		if line[i] != '\\' {
			append(&out, line[i])
			i += 1
			continue
		}
		if i + 1 < len(line) && line[i + 1] == '\\' {
			append(&out, '\\')
			i += 2
			continue
		}
		if i + 3 < len(line) && line[i + 1] == 'x' {
			v := strconv.parse_u64_of_base(line[i + 2:i + 4], 16) or_return
			append(&out, u8(v))
			i += 4
			continue
		}
		return
	}
	return out[:], true
}

// `bytes` in lowercase hex, `-` when empty, as the oracle writes them.
hex_ :: proc(bytes_: []u8) -> string {
	if len(bytes_) == 0 {
		return "-"
	}
	b := strings.builder_make(context.temp_allocator)
	for v in bytes_ {
		fmt.sbprintf(&b, "%02x", v)
	}
	return strings.to_string(b)
}

// The expected.txt line this package computes for `input`; "" (with a failed
// expectation) when its decoders disagree with each other.
actual_line :: proc(t: ^testing.T, input: []u8) -> string {
	decoder := percent_decode(input)
	collected := make([dynamic]u8, context.temp_allocator)
	for b in percent_decode_next(&decoder) {
		append(&collected, b)
	}

	bytes, owned := percent_decode_bytes(percent_decode(input), context.allocator)
	agree := string(bytes) == string(collected[:])
	if owned {
		delete(bytes)
	}
	if !agree {
		testing.expectf(t, false, "%q: the Cow conversion and the cursor disagree", string(input))
		return ""
	}
	kind := owned ? "owned" : "borrowed"

	s, s_owned, ok := percent_decode_decode_utf8(percent_decode(input), context.allocator)
	if ok {
		agree = s == string(collected[:])
		if s_owned {
			delete(s)
		}
		if !agree {
			testing.expectf(t, false, "%q: decode_utf8 and the cursor disagree", string(input))
			return ""
		}
	}
	decoded_utf8 := ok ? "ok" : "err"

	if utf8.valid_string(string(input)) {
		from_str := percent_decode_str(string(input))
		decoded := make([dynamic]u8, context.temp_allocator)
		for b in percent_decode_next(&from_str) {
			append(&decoded, b)
		}
		if string(decoded[:]) != string(collected[:]) {
			testing.expectf(t, false, "%q: percent_decode_str and percent_decode disagree", string(input))
			return ""
		}
	}

	lower, upper := percent_decode_size_hint(percent_decode(input))
	upper_value, has_upper := upper.?
	if !has_upper {
		testing.expectf(t, false, "%q: size_hint has no upper bound", string(input))
		return ""
	}
	return fmt.tprintf("%s\t%s\t%s\t%d\t%d", hex_(collected[:]), kind, decoded_utf8, lower, upper_value)
}

// `line` with its `decode_utf8` field cut to `ok` or `err`:
// `percent_decode_decode_utf8` does not say where the UTF-8 is malformed.
without_utf8_error :: proc(line: string) -> string {
	fields := strings.split(line, "\t", context.temp_allocator)
	if len(fields) == 5 && strings.has_prefix(fields[2], "err") {
		fields[2] = "err"
	}
	return strings.join(fields, "\t", context.temp_allocator)
}

@(test)
port__golden__decodes_as_percent_encoding :: proc(t: ^testing.T) {
	testkit.begin(t)
	inputs, inputs_ok := read_lines(t, "testdata/inputs.txt")
	expected, expected_ok := read_lines(t, "testdata/expected.txt")
	if !inputs_ok || !expected_ok {
		return
	}
	if !testing.expect_value(t, len(inputs), len(expected)) {
		return
	}
	testing.expect(t, len(inputs) > 1000, "the corpus is the oracle's")
	mismatches := 0
	for line, i in inputs {
		input, ok := unescape(line)
		if !ok {
			testing.expectf(t, false, "inputs.txt:%d: malformed escape", i + 1)
			mismatches += 1
			continue
		}
		actual := actual_line(t, input)
		want := without_utf8_error(expected[i])
		if actual != want {
			mismatches += 1
			if mismatches <= MAX_REPORTED {
				testing.expectf(t, false, "inputs.txt:%d %q: got %q, want %q", i + 1, line, actual, want)
			}
		}
	}
	testing.expectf(t, mismatches == 0, "%d of %d inputs mismatch", mismatches, len(inputs))
}
