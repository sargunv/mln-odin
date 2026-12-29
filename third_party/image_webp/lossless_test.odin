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

// The first ten bits of a code end it, or say where the rest of it is read.
@(test)
port__huffman__codes_of_every_length_read_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	read_back :: proc(t: ^testing.T, code_lengths: []u16, loc := #caller_location) {
		tables: Huffman_Tables
		defer huffman_tables_destroy(&tables)
		// Another code's tables come first.
		_, first_ok := huffman_code_build(&tables, {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 15})
		code, ok := huffman_code_build(&tables, code_lengths)
		if !testing.expect(t, first_ok && ok, loc = loc) {
			return
		}
		// Each symbol once: canonical codes count up by length and symbol.
		bits: [dynamic]u8
		defer delete(bits)
		bit_count := 0
		next := 0
		for length in u16(1) ..= 15 {
			next <<= 1
			for symbol_length in code_lengths {
				if symbol_length != length {
					continue
				}
				for i := int(length) - 1; i >= 0; i -= 1 {
					if bit_count % 8 == 0 {
						append(&bits, 0)
					}
					bits[bit_count / 8] |= u8(next >> uint(i) & 1) << uint(bit_count % 8)
					bit_count += 1
				}
				next += 1
			}
		}
		reader := Bit_Reader {
			data = bits[:],
		}
		for length in u16(1) ..= 15 {
			for symbol_length, symbol in code_lengths {
				if symbol_length != length {
					continue
				}
				bit_reader_fill(&reader)
				peeked, peeked_length, short := huffman_code_peek(code, &tables, &reader)
				testing.expect_value(t, short, length <= 10, loc = loc)
				if short {
					testing.expect_value(
						t,
						[2]int{int(peeked), int(peeked_length)},
						[2]int{symbol, int(length)},
						loc = loc,
					)
				}
				got, got_ok := huffman_code_read(code, &tables, &reader)
				testing.expect(t, got_ok, loc = loc)
				testing.expect_value(t, int(got), symbol, loc = loc)
			}
		}
	}
	read_back(t, {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 15})
	read_back(t, {2, 0, 3, 2, 3, 2})
	many: [644]u16
	for &length, symbol in many {
		length = 11 if symbol % 5 == 1 && symbol < 640 else 13
	}
	many[0], many[2], many[4], many[643] = 2, 2, 2, 3
	read_back(t, many[:])
}
