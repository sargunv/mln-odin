package mln_third_party_fastpfor

import "core:slice"

// Unpacks 32 integers from `input` into `output` using `bit` bits per integer.
//
// Reads the `bit` words at `input[inpos:]` and writes the 32 words at
// `output[outpos:]`; either window out of range is a bounds-check failure. A
// `bit` above 32, which the codec never passes, writes nothing.
@(private)
fast_unpack :: #force_inline proc(input: []u32, inpos: int, output: []u32, outpos: int, bit: u8) {
	switch bit {
	case 0:
		slice.zero(output[outpos:outpos + 32])
	case 1:
		fast_unpack_width(input, inpos, output, outpos, 1)
	case 2:
		fast_unpack_width(input, inpos, output, outpos, 2)
	case 3:
		fast_unpack_width(input, inpos, output, outpos, 3)
	case 4:
		fast_unpack_width(input, inpos, output, outpos, 4)
	case 5:
		fast_unpack_width(input, inpos, output, outpos, 5)
	case 6:
		fast_unpack_width(input, inpos, output, outpos, 6)
	case 7:
		fast_unpack_width(input, inpos, output, outpos, 7)
	case 8:
		fast_unpack_width(input, inpos, output, outpos, 8)
	case 9:
		fast_unpack_width(input, inpos, output, outpos, 9)
	case 10:
		fast_unpack_width(input, inpos, output, outpos, 10)
	case 11:
		fast_unpack_width(input, inpos, output, outpos, 11)
	case 12:
		fast_unpack_width(input, inpos, output, outpos, 12)
	case 13:
		fast_unpack_width(input, inpos, output, outpos, 13)
	case 14:
		fast_unpack_width(input, inpos, output, outpos, 14)
	case 15:
		fast_unpack_width(input, inpos, output, outpos, 15)
	case 16:
		fast_unpack_width(input, inpos, output, outpos, 16)
	case 17:
		fast_unpack_width(input, inpos, output, outpos, 17)
	case 18:
		fast_unpack_width(input, inpos, output, outpos, 18)
	case 19:
		fast_unpack_width(input, inpos, output, outpos, 19)
	case 20:
		fast_unpack_width(input, inpos, output, outpos, 20)
	case 21:
		fast_unpack_width(input, inpos, output, outpos, 21)
	case 22:
		fast_unpack_width(input, inpos, output, outpos, 22)
	case 23:
		fast_unpack_width(input, inpos, output, outpos, 23)
	case 24:
		fast_unpack_width(input, inpos, output, outpos, 24)
	case 25:
		fast_unpack_width(input, inpos, output, outpos, 25)
	case 26:
		fast_unpack_width(input, inpos, output, outpos, 26)
	case 27:
		fast_unpack_width(input, inpos, output, outpos, 27)
	case 28:
		fast_unpack_width(input, inpos, output, outpos, 28)
	case 29:
		fast_unpack_width(input, inpos, output, outpos, 29)
	case 30:
		fast_unpack_width(input, inpos, output, outpos, 30)
	case 31:
		fast_unpack_width(input, inpos, output, outpos, 31)
	case 32:
		copy(output[outpos:outpos + 32], input[inpos:inpos + 32])
	}
}

// `fast_unpack` for one width: value `i` starts at bit `i * BIT` of the window,
// and one that runs past its word takes its high bits from the low bits of the
// next.
//
// The two windows are the bounds check of the whole call; the unrolled body's
// shifts and masks fold to constants.
@(private = "file")
fast_unpack_width :: #force_inline proc(
	input: []u32,
	inpos: int,
	output: []u32,
	outpos: int,
	$BIT: u8,
) where BIT >= 1 &&
	BIT <= 31 {
	words := input[inpos:inpos + int(BIT)]
	values := output[outpos:outpos + 32]
	MASK :: (u32(1) << BIT) - 1
	#unroll for i in 0 ..< 32 {
		start := u32(i) * u32(BIT)
		word := start / 32
		shift := start % 32
		if shift + u32(BIT) <= 32 {
			values[i] = (words[word] >> shift) & MASK
		} else {
			// The `rest` low bits of the next word are the value's high bits.
			rest := shift + u32(BIT) - 32
			values[i] = (words[word] >> shift) | ((words[word + 1] & ((u32(1) << rest) - 1)) << (u32(BIT) - rest))
		}
	}
}
