#+test
#+private file
package mln_third_party_fastpfor

// The golden tests read the `pack` rows of testdata/codec.tsv
// (testdata/README.md).

import "core:math/rand"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

@(test)
port__rust__integer_compression__bit_pack32__tests__pack_unpack_roundtrip :: proc(t: ^testing.T) {
	testkit.begin(t)
	n := 32
	times := 1000
	data := make([]u32, n)
	defer delete(data)
	compressed := make([]u32, n)
	defer delete(compressed)
	uncompressed := make([]u32, n)
	defer delete(uncompressed)

	for bit in u8(0) ..< 31 {
		for _ in 0 ..< times {
			for &value in data {
				value = rand.uint32_range(0, u32(1) << bit)
			}
			fast_pack(data, 0, compressed, 0, bit)
			fast_unpack(compressed, 0, uncompressed, 0, bit)
			if !testing.expectf(t, slice.equal(uncompressed, data), "Mismatch for bit %d", bit) {
				return
			}
		}
	}
}

@(test)
port__rust__integer_compression__bit_pack32__tests__pack_unpack_with_masking :: proc(t: ^testing.T) {
	testkit.begin(t)
	N :: 32
	TIMES :: 1000
	data := make([]u32, N)
	defer delete(data)
	compressed := make([]u32, N)
	defer delete(compressed)
	uncompressed := make([]u32, N)
	defer delete(uncompressed)

	for bit in u8(0) ..< 31 {
		for _ in 0 ..< TIMES {
			for &value in data {
				value = rand.uint32()
			}
			fast_pack(data, 0, compressed, 0, bit)
			fast_unpack(compressed, 0, uncompressed, 0, bit)
			for &value in data {
				value &= (u32(1) << bit) - 1
			}
			if !testing.expect(t, slice.equal(data, uncompressed), "Data does not match uncompressed output") {
				return
			}
		}
	}
}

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

// Checks one `pack <bit> <32 values> <words>` row: at the start of both
// slices, and inside larger ones at other positions, where the words around
// the windows must stay as they are.
check_pack_row :: proc(t: ^testing.T, line_no: int, fields: []string, seen: ^[33]int) {
	if len(fields) != 4 {
		testing.expectf(t, false, "codec.tsv:%d: malformed pack row", line_no)
		return
	}
	bit, bit_ok := strconv.parse_u64_of_base(fields[1], 10)
	values, values_ok := parse_values(fields[2])
	want, words_ok := parse_hex_words(fields[3])
	if !bit_ok || !values_ok || !words_ok || bit > 32 || u64(len(want)) != bit {
		testing.expectf(t, false, "codec.tsv:%d: malformed pack row", line_no)
		return
	}
	seen[bit] += 1

	// One word past the window shows a write beyond it.
	got: [33]u32
	slice.fill(got[:], SENTINEL)
	fast_pack(values[:], 0, got[:], 0, u8(bit))
	for i in 0 ..< len(got) {
		expected := SENTINEL
		if i < len(want) {
			expected = want[i]
		}
		if got[i] != expected {
			testing.expectf(
				t,
				false,
				"codec.tsv:%d: width %d: word %d is %x, want %x",
				line_no,
				bit,
				i,
				got[i],
				expected,
			)
			break
		}
	}

	// The same values at input position 3 of a longer slice, packed to
	// output position 5.
	INPOS :: 3
	OUTPOS :: 5
	input: [INPOS + 32 + 2]u32
	slice.fill(input[:], SENTINEL)
	copy(input[INPOS:], values[:])
	output: [OUTPOS + 32 + 3]u32
	slice.fill(output[:], SENTINEL)
	fast_pack(input[:], INPOS, output[:], OUTPOS, u8(bit))
	for i in 0 ..< len(output) {
		expected := SENTINEL
		if i >= OUTPOS && i < OUTPOS + len(want) {
			expected = want[i - OUTPOS]
		}
		if output[i] != expected {
			testing.expectf(
				t,
				false,
				"codec.tsv:%d: width %d at offsets: output word %d is %x, want %x",
				line_no,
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
port__bit_pack32__every_width_matches_rust :: proc(t: ^testing.T) {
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
		if strings.has_prefix(row, "pack\t") {
			check_pack_row(t, line_no, strings.split(row, "\t", context.temp_allocator), &seen)
		}
		free_all(context.temp_allocator)
	}
	// Two rows per width 0 to 32, values masked to the width and full 32-bit
	// values (a truncated file fails).
	for count, bit in seen {
		testing.expectf(t, count == 2, "width %d has %d pack rows, want 2", bit, count)
	}
}

// A width above 32 leaves the output as it is.
@(test)
port__bit_pack32__unsupported_width_writes_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	input: [32]u32
	slice.fill(input[:], 0xFFFF_FFFF)
	output: [33]u32
	slice.fill(output[:], SENTINEL)
	fast_pack(input[:], 0, output[:], 0, 33)
	for value in output {
		testing.expect_value(t, value, SENTINEL)
	}
}
