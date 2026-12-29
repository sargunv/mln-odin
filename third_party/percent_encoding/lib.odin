// Package percent_encoding decodes the percent-encoding of URLs, in which `%20`
// stands for the byte 0x20, a space. It has the lenient decoder of the
// percent-encoding crate 2.3.2 (MIT or Apache-2.0): a `%` that two hexadecimal
// digits do not follow stands for itself.
//
// `percent_decode_str` and `percent_decode` return a `Percent_Decode` to read
// the bytes from. The package doesn't encode.
package mln_third_party_percent_encoding

import "core:bytes"
import "core:unicode/utf8"

// Percent-decodes `input`; see `percent_decode`.
//
// <https://url.spec.whatwg.org/#string-percent-decode>
percent_decode_str :: proc(input: string) -> Percent_Decode {
	return percent_decode(transmute([]u8)input)
}

// A cursor over `input` with each `%` and two hexadecimal digits decoded to a
// byte. `percent_decode_next` reads it byte by byte, `percent_decode_bytes`
// whole and `percent_decode_decode_utf8` as UTF-8. The latter two borrow
// `input` when nothing in it is encoded.
//
//	percent_decode_decode_utf8(percent_decode_str("foo%20bar%3f")) // "foo bar?"
//
// <https://url.spec.whatwg.org/#percent-decode>
percent_decode :: proc(input: []u8) -> Percent_Decode {
	return {bytes = input}
}

// A cursor over decoded bytes. A copy is an independent cursor.
Percent_Decode :: struct {
	// The bytes not decoded yet. Borrowed: valid until the input of
	// `percent_decode` is freed.
	bytes: []u8,
}

// The value of an ASCII hex digit of either case.
@(private = "file")
hex_digit :: proc(c_: u8) -> (value: u8, ok: bool) {
	switch c_ {
	case '0' ..= '9':
		return c_ - '0', true
	case 'a' ..= 'f':
		return c_ - 'a' + 10, true
	case 'A' ..= 'F':
		return c_ - 'A' + 10, true
	}
	return
}

// The byte that the two hexadecimal digits at the start of `digits` name;
// `ok` is false when it does not start with two.
@(private = "file")
hex_pair :: proc(digits: []u8) -> (value: u8, ok: bool) {
	if len(digits) < 2 {
		return
	}
	high := hex_digit(digits[0]) or_return
	low := hex_digit(digits[1]) or_return
	return high << 4 | low, true
}

// The next decoded byte; `ok` is false at the end. A `%` that two hexadecimal
// digits do not follow stands for itself.
percent_decode_next :: proc(self: ^Percent_Decode) -> (byte_: u8, ok: bool) {
	if len(self.bytes) == 0 {
		return
	}
	if self.bytes[0] == '%' {
		if value, encoded := hex_pair(self.bytes[1:]); encoded {
			self.bytes = self.bytes[3:]
			return value, true
		}
	}
	byte_ = self.bytes[0]
	self.bytes = self.bytes[1:]
	return byte_, true
}

// Bounds on the number of bytes left to decode.
percent_decode_size_hint :: proc(self: Percent_Decode) -> (lower: int, upper: Maybe(int)) {
	n := len(self.bytes)
	return (n + 2) / 3, n
}

// The decoded bytes: the rest of `iter`'s input when it contains no
// percent-encoded sequence (`owned` false), else a new buffer (`owned` true).
// Returns memory from `allocator` when `owned`; free it with
// `delete(decoded, allocator)`.
percent_decode_bytes :: proc(
	iter: Percent_Decode,
	allocator := context.temp_allocator,
) -> (
	decoded: []u8,
	owned: bool,
) {
	input := iter.bytes
	first := 0 // The first percent-encoded sequence.
	for {
		percent := bytes.index_byte(input[first:], '%')
		if percent < 0 {
			return input, false
		}
		first += percent
		if _, encoded := hex_pair(input[first + 1:]); encoded {
			break
		}
		first += 1
	}
	// The sequence takes three bytes for one.
	buffer := make([dynamic]u8, 0, len(input) - 2, allocator)
	append(&buffer, ..input[:first])
	rest := Percent_Decode{input[first:]}
	for byte_ in percent_decode_next(&rest) {
		append(&buffer, byte_)
	}
	return buffer[:], true
}

// The decoded bytes as UTF-8; `ok` is false when they are not well-formed.
//
// `s` borrows the input when it contains no percent-encoded sequence (`owned`
// false), else it is a new string (`owned` true). Returns memory from
// `allocator` when `owned`; free it with `delete(s, allocator)`.
percent_decode_decode_utf8 :: proc(
	self: Percent_Decode,
	allocator := context.temp_allocator,
) -> (
	s: string,
	owned: bool,
	ok: bool,
) {
	decoded: []u8
	decoded, owned = percent_decode_bytes(self, allocator)
	// `utf8.valid_string` accepts no overlong form, surrogate or code point past
	// U+10FFFF.
	if !utf8.valid_string(string(decoded)) {
		if owned {
			delete(decoded, allocator)
		}
		return "", false, false
	}
	return string(decoded), owned, true
}
