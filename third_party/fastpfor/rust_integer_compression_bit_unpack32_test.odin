#+test
#+private file
package mln_third_party_fastpfor

// Tests against the `unpack` rows of testdata/codec.tsv, which the oracle's
// kernels wrote (testdata/README.md).

import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// What the tests prefill output with, so a word the kernel should not write
// shows up.
SENTINEL :: u32(0xDEAD_BEEF)

// A `<words>` field: hex words, `-` for none; in temp memory.
parse_hex_words :: proc(field: string) -> (words: []u32, ok: bool) {
	list := make([dynamic]u32, context.temp_allocator)
	if field == "-" {
		return list[:], true
	}
	for word in strings.split(field, " ", context.temp_allocator) {
		value := strconv.parse_u64_of_base(word, 16) or_return
		if value > u64(max(u32)) {
			return list[:], false
		}
		append(&list, u32(value))
	}
	return list[:], true
}

// A `<32 values>` field: 32 decimal values.
parse_values :: proc(field: string) -> (values: [32]u32, ok: bool) {
	fields := strings.split(field, " ", context.temp_allocator)
	if len(fields) != 32 {
		return values, false
	}
	for word, i in fields {
		value := strconv.parse_u64_of_base(word, 10) or_return
		if value > u64(max(u32)) {
			return values, false
		}
		values[i] = u32(value)
	}
	return values, true
}

// Checks one `unpack <bit> <words> <32 values>` row: at the start of both
// slices, and inside larger ones at other positions, where the words around
// the windows must stay as they are.
check_unpack_row :: proc(t: ^testing.T, line_no: int, fields: []string, seen: ^[33]int) {
	if len(fields) != 4 {
		testing.expectf(t, false, "codec.tsv:%d: malformed unpack row", line_no)
		return
	}
	bit, bit_ok := strconv.parse_u64_of_base(fields[1], 10)
	words, words_ok := parse_hex_words(fields[2])
	want, values_ok := parse_values(fields[3])
	if !bit_ok || !words_ok || !values_ok || bit > 32 || u64(len(words)) != bit {
		testing.expectf(t, false, "codec.tsv:%d: malformed unpack row", line_no)
		return
	}
	seen[bit] += 1

	got: [32]u32
	slice.fill(got[:], SENTINEL)
	fast_unpack(words, 0, got[:], 0, u8(bit))
	for i in 0 ..< 32 {
		if got[i] != want[i] {
			testing.expectf(t, false, "width %d: value %d is %d, want %d", bit, i, got[i], want[i])
			break
		}
	}

	// The same words at input position 3 of a longer slice, unpacked to
	// output position 5.
	INPOS :: 3
	OUTPOS :: 5
	input := make([]u32, INPOS + len(words) + 2, context.temp_allocator)
	slice.fill(input, SENTINEL)
	copy(input[INPOS:], words)
	output: [OUTPOS + 32 + 3]u32
	slice.fill(output[:], SENTINEL)
	fast_unpack(input, INPOS, output[:], OUTPOS, u8(bit))
	for i in 0 ..< len(output) {
		expected := SENTINEL
		if i >= OUTPOS && i < OUTPOS + 32 {
			expected = want[i - OUTPOS]
		}
		if output[i] != expected {
			testing.expectf(
				t,
				false,
				"width %d at offsets: output word %d is %d, want %d",
				bit,
				i,
				output[i],
				expected,
			)
			break
		}
	}
}

@(test)
port__bit_unpack32__every_width_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/codec.tsv", context.allocator)
	defer delete(path)
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
		return
	}
	defer delete(data)

	seen: [33]int
	line_no := 0
	text := string(data)
	for row in strings.split_lines_iterator(&text) {
		line_no += 1
		if strings.has_prefix(row, "unpack\t") {
			check_unpack_row(t, line_no, strings.split(row, "\t", context.temp_allocator), &seen)
		}
		free_all(context.temp_allocator)
	}
	// One row per width 0 to 32 (a truncated file fails).
	for count, bit in seen {
		testing.expectf(t, count == 1, "width %d has %d unpack rows, want 1", bit, count)
	}
}

// A width above 32 leaves the output as it is.
@(test)
port__bit_unpack32__unsupported_width_writes_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	input: [33]u32
	slice.fill(input[:], 0xFFFF_FFFF)
	output: [32]u32
	slice.fill(output[:], SENTINEL)
	fast_unpack(input[:], 0, output[:], 0, 33)
	for value in output {
		testing.expect_value(t, value, SENTINEL)
	}
}
