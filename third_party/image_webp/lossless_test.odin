#+test
#+private file
package mln_third_party_image_webp

import "core:testing"
import "mln:support/testkit"

expect_bits :: proc(t: ^testing.T, reader: ^Bit_Reader, count: uint, expected: int, loc := #caller_location) {
	value, ok := bit_reader_read(reader, count)
	testing.expect(t, ok, loc = loc)
	testing.expect_value(t, value, expected, loc = loc)
}

@(test)
port__lossless__test__bit_read_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 10011100 01000001 11100001
	data := [3]u8{0x9c, 0x41, 0xe1}
	reader := Bit_Reader {
		data = data[:],
	}
	expect_bits(t, &reader, 3, 4) // 100
	expect_bits(t, &reader, 2, 3) // 11
	expect_bits(t, &reader, 6, 12) // 001100
	expect_bits(t, &reader, 10, 40) // 0000101000
	expect_bits(t, &reader, 3, 7) // 111
}

@(test)
port__lossless__test__bit_read_error_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	// 01101010
	data := [1]u8{0x6a}
	reader := Bit_Reader {
		data = data[:],
	}
	expect_bits(t, &reader, 3, 2) // 010
	expect_bits(t, &reader, 5, 13) // 01101
	_, ok := bit_reader_read(&reader, 4)
	testing.expect(t, !ok)
}

@(test)
port__huffman__codes_must_be_complete :: proc(t: ^testing.T) {
	testkit.begin(t)
	builds :: proc(code_lengths: ..u16) -> bool {
		tables: Huffman_Tables
		defer huffman_tables_destroy(&tables)
		_, ok := huffman_code_build(&tables, code_lengths)
		return ok
	}
	testing.expect(t, builds(0, 5, 0))
	testing.expect(t, builds(1, 1))
	testing.expect(t, builds(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 15))
	testing.expect(t, !builds(0, 0))
	testing.expect(t, !builds(1, 2))
	testing.expect(t, !builds(1, 1, 1))
	testing.expect(t, !builds(1, 1, 15))
	testing.expect(t, !builds(1, 1, 1, 1))
	testing.expect(t, !builds(2, 2, 2, 16))
}
