package mln_third_party_image_webp

import "base:intrinsics"
import "core:encoding/endian"

// The boolean entropy decoder of VP8 (RFC 6386, 7).
@(private)
Arithmetic_Decoder :: struct {
	data:      []u8, // Borrowed.
	position:  int, // Of the byte of `data` to load next.
	value:     u64,
	range:     u32, // From 128 to 255.
	bit_count: i32, // How many bits of `value` lie below the current byte; negative when it needs more.
	// More than one byte past the end was needed, and everything read since is
	// false. Check it after a run of reads.
	past_end:  bool,
}

@(private)
arithmetic_decoder_make :: proc(data: []u8) -> Arithmetic_Decoder {
	return {data = data, range = 255, bit_count = -8}
}

@(private = "file")
arithmetic_decoder_load :: #force_inline proc(self: ^Arithmetic_Decoder) -> (ok: bool) {
	rest := self.data[min(self.position, len(self.data)):]
	if next, whole := endian.get_u32(rest, .Big); whole {
		self.value = self.value << 32 | u64(next)
		self.bit_count += 32
		self.position += 4
		return true
	}
	// Encoders may leave out one last byte, a zero.
	if self.position > len(self.data) {
		self.past_end = true
		return false
	}
	self.value = self.value << 8 | u64(rest[0] if len(rest) > 0 else 0)
	self.bit_count += 8
	self.position += 1
	return true
}

// Reads a bit that is false with a probability of `probability` in 256.
@(private)
arithmetic_decoder_read_bool :: #force_inline proc(self: ^Arithmetic_Decoder, probability: u8) -> bool {
	if self.bit_count < 0 && !arithmetic_decoder_load(self) {
		return false
	}
	split := 1 + ((self.range - 1) * u32(probability)) >> 8
	split_value := u64(split) << u32(self.bit_count)
	bit := self.value >= split_value
	if bit {
		self.range -= split
		self.value -= split_value
	} else {
		self.range = split
	}
	shift := intrinsics.count_leading_zeros(self.range) - 24
	self.range <<= shift
	self.bit_count -= i32(shift)
	return bit
}

@(private)
arithmetic_decoder_read_flag :: #force_inline proc(self: ^Arithmetic_Decoder) -> bool {
	return arithmetic_decoder_read_bool(self, 128)
}

// `arithmetic_decoder_read_flag` for a sign, which is never the first thing read:
// after a bit, `range` is 254 at most, so either half of it needs one shift.
@(private)
arithmetic_decoder_read_sign :: #force_inline proc(self: ^Arithmetic_Decoder) -> bool {
	if self.bit_count < 0 && !arithmetic_decoder_load(self) {
		return false
	}
	half := self.range / 2
	split := self.range - half
	split_value := u64(split) << u32(self.bit_count)
	bit := self.value >= split_value
	if bit {
		self.range = half
		self.value -= split_value
	} else {
		self.range = split
	}
	self.range <<= 1
	self.bit_count -= 1
	return bit
}

// Reads the integer in the next `count` bits, 8 at most.
@(private)
arithmetic_decoder_read_literal :: proc(self: ^Arithmetic_Decoder, count: int) -> (value: u8) {
	for _ in 0 ..< count {
		value = value << 1 | u8(arithmetic_decoder_read_flag(self))
	}
	return value
}

// Reads an integer of `count` bits and its sign, or 0 if a flag before them
// says that they are left out.
@(private)
arithmetic_decoder_read_optional_signed :: proc(self: ^Arithmetic_Decoder, count: int) -> i32 {
	if !arithmetic_decoder_read_flag(self) {
		return 0
	}
	magnitude := i32(arithmetic_decoder_read_literal(self, count))
	return -magnitude if arithmetic_decoder_read_flag(self) else magnitude
}

// Reads a value by `tree`, whose nodes are pairs of an index of another node,
// or of a value, negated. `probabilities` has one for each node.
@(private)
arithmetic_decoder_read_tree :: #force_inline proc(
	self: ^Arithmetic_Decoder,
	tree: ^[$N]i8,
	probabilities: ^[$M]u8,
	start: i8 = 0,
) -> u8 where N ==
	2 * M {
	i := start
	for {
		bit := arithmetic_decoder_read_bool(self, probabilities[i >> 1])
		i = tree[i + i8(bit)]
		if i <= 0 {
			return u8(-i)
		}
	}
}
