package mln_third_party_fastpfor

import "base:intrinsics"
import "core:slice"

// Interleaved bit packing: the block layout of the C++ `SIMDFastPFor` codec.
//
// A *group* is `GROUP` (128) values, viewed as a 128-bit vector of lanes (4 of
// `u32`, or 2 of `u64`). Value `i` belongs to lane `i % lanes`, at row
// `i / lanes`. Each lane is bit-packed on its own at `bit` bits per value,
// little-endian, into `bit` words of the lane width: row `r` occupies bits
// `[r*bit, (r+1)*bit)` of the lane's stream. Word `w` of every lane is then
// stored as one 128-bit vector, so a group always takes `4 * bit` `u32` words.
//
// The `u32` layout is byte-compatible with C++ `SIMD_fastpack_32`. C++ has no
// 64-bit counterpart: the `u64` layout is an extension of the same scheme, the
// low word of a lane first.

// Unpacks a group of 128 values from the `4 * bit` words at `input[inpos:]`
// into `output[outpos:]`; either window out of range is a bounds-check failure.
//
// `bit` is at most the width of `T`, which the caller checks.
@(private)
unpack_group :: proc(input: []u32, inpos: int, output: []$T, outpos: int, bit: u8) where T == u32 || T == u64 {
	values := output[outpos:outpos + GROUP]
	if bit == 0 {
		slice.zero(values)
		return
	}
	words := input[inpos:inpos + 4 * int(bit)]
	when T == u32 {
		unpack_group_u32(words, values, bit)
	} else {
		// 64-bit streams are rare enough that a kernel for each of 64 widths isn't worth its code.
		unpack_rows(words, values, uint(bit))
	}
}

// Each width has its own unrolled kernel, whose offsets and shifts fold to constants.
@(private = "file")
unpack_group_u32 :: proc(words: []u32, values: []u32, bit: u8) {
	switch bit {
	case 1:
		unpack_rows(words, values, 1)
	case 2:
		unpack_rows(words, values, 2)
	case 3:
		unpack_rows(words, values, 3)
	case 4:
		unpack_rows(words, values, 4)
	case 5:
		unpack_rows(words, values, 5)
	case 6:
		unpack_rows(words, values, 6)
	case 7:
		unpack_rows(words, values, 7)
	case 8:
		unpack_rows(words, values, 8)
	case 9:
		unpack_rows(words, values, 9)
	case 10:
		unpack_rows(words, values, 10)
	case 11:
		unpack_rows(words, values, 11)
	case 12:
		unpack_rows(words, values, 12)
	case 13:
		unpack_rows(words, values, 13)
	case 14:
		unpack_rows(words, values, 14)
	case 15:
		unpack_rows(words, values, 15)
	case 16:
		unpack_rows(words, values, 16)
	case:
		unpack_rows(words, values, uint(bit))
	}
}

// Unpacks the rows of a group whose words and values are exactly `words` and
// `values`, at `bit` bits, 1 to the width of `T`.
@(private = "file")
unpack_rows :: #force_inline proc(words: []u32, values: []$T, bit: uint) {
	BITS :: size_of(T) * 8
	LANES :: 16 / size_of(T)
	V :: #simd[LANES]T
	mask: V = max(T) >> (BITS - bit)
	for r in uint(0) ..< BITS {
		word, shift := r * bit / BITS, r * bit % BITS
		row := intrinsics.simd_shr(intrinsics.unaligned_load((^V)(&words[4 * word])), V(T(shift)))
		if shift + bit > BITS {
			// The rest of the row is in the low bits of the next word.
			next := intrinsics.unaligned_load((^V)(&words[4 * (word + 1)]))
			row |= intrinsics.simd_shl(next, V(T(BITS - shift)))
		}
		intrinsics.unaligned_store((^V)(&values[LANES * r]), row & mask)
	}
}
