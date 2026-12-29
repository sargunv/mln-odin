package mln_third_party_brotli_decompressor

import "core:encoding/endian"

// Reads a stream's bits, from the least significant of each byte on.
@(private)
Bit_Reader :: struct {
	input: []u8, // Borrowed: valid until the decode ends.
	next:  int, // the first byte of `input` whose bits `count` doesn't have
	// The unread bits, the next one lowest. Bits above the lowest `count` are
	// zero or already those of the bytes from `next` on.
	bits:  u64,
	count: uint, // how many bits of `bits` are read from `input`, at most 63
}

// Loads as many whole bytes as fit: 56 bits or more, unless the input ends
// before.
@(private)
bit_reader_refill :: #force_inline proc(self: ^Bit_Reader) {
	if word, ok := endian.get_u64(self.input[self.next:], .Little); ok {
		self.bits |= word << (self.count & 63)
		loaded := (63 - self.count) >> 3
		self.next += int(loaded)
		self.count += loaded * 8
		return
	}
	for self.count < 56 && self.next < len(self.input) {
		self.bits |= u64(self.input[self.next]) << (self.count & 63)
		self.next += 1
		self.count += 8
	}
}

// Drops `n` bits, which must be loaded.
@(private)
bit_reader_drop :: #force_inline proc(self: ^Bit_Reader, n: uint) {
	self.bits >>= n & 63
	self.count -= n
}

// Returns the next `n` bits, at most 32, and leaves them unread.
@(private)
bit_reader_peek :: #force_inline proc(self: ^Bit_Reader, n: uint) -> (value: int, err: Decode_Error) {
	if self.count < n {
		bit_reader_refill(self)
		if self.count < n {
			return 0, .Needs_More_Input
		}
	}
	return int(self.bits & (1 << (n & 63) - 1)), nil
}

// Reads `n` bits, at most 32.
@(private)
bit_reader_read :: #force_inline proc(self: ^Bit_Reader, n: uint) -> (value: int, err: Decode_Error) {
	value = bit_reader_peek(self, n) or_return
	bit_reader_drop(self, n)
	return value, nil
}

// Reads one bit, true for 1.
@(private)
bit_reader_flag :: #force_inline proc(self: ^Bit_Reader) -> (flag: bool, err: Decode_Error) {
	value := bit_reader_read(self, 1) or_return
	return value == 1, nil
}

// Skips to the next byte boundary. The bits skipped must be zeros. The reader
// has no bits loaded afterwards: `next` is the byte that comes next.
@(private)
bit_reader_align :: proc(self: ^Bit_Reader) -> (err: Decode_Error) {
	padding := self.bits & (1 << (self.count & 7) - 1)
	self.next -= int(self.count >> 3)
	self.bits = 0
	self.count = 0
	return .Corrupt if padding != 0 else nil
}
