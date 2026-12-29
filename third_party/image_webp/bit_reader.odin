package mln_third_party_image_webp

import "core:encoding/endian"

// Reads bits, the lowest of each byte first.
@(private)
Bit_Reader :: struct {
	data:   []u8, // What isn't in `buffer` yet. Borrowed.
	buffer: u64, // The next bits. Bits past `count` are 0 or the stream's own.
	count:  uint, // How many bits of `buffer` were taken from `data`.
}

// Fills the buffer to at least 56 bits, or to the stream's end.
@(private)
bit_reader_fill :: #force_inline proc(self: ^Bit_Reader) {
	if len(self.data) >= 8 {
		next, _ := endian.get_u64(self.data, .Little)
		self.data = self.data[(63 - self.count) / 8:]
		self.buffer |= next << self.count
		self.count |= 56
		return
	}
	for len(self.data) > 0 && self.count < 56 {
		self.buffer |= u64(self.data[0]) << self.count
		self.count += 8
		self.data = self.data[1:]
	}
}

// Drops `count` bits. Fails if the buffer has fewer.
@(private)
bit_reader_consume :: #force_inline proc(self: ^Bit_Reader, count: uint) -> (ok: bool) {
	if self.count < count {
		return false
	}
	self.buffer >>= count
	self.count -= count
	return true
}

// Reads the integer in the next `count` bits, 32 at most.
@(private)
bit_reader_read :: proc(self: ^Bit_Reader, count: uint) -> (value: int, ok: bool) {
	if self.count < count {
		bit_reader_fill(self)
	}
	value = int(self.buffer & (1 << count - 1))
	return value, bit_reader_consume(self, count)
}
