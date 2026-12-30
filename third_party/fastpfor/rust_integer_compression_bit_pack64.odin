package mln_third_party_fastpfor

import "core:slice"

// Unpacks 32 values of either width in the sequential layout.
@(private)
unpack_32 :: proc {
	fast_unpack,
	unpack_wide,
}

// Unpacks 32 `u64` values from the `bit` words at `input[inpos:]` into
// `output[outpos:]`; either window out of range is a bounds-check failure.
//
// The layout is that of `fast_unpack`, a little-endian bitstream where value
// `j` occupies bits `[j*bit, (j+1)*bit)`, so a value spans one to three words.
// `bit` is at most 64, which the caller checks.
@(private)
unpack_wide :: proc(input: []u32, inpos: int, output: []u64, outpos: int, bit: u8) {
	values := output[outpos:outpos + 32]
	if bit == 0 {
		slice.zero(values)
		return
	}
	words := input[inpos:inpos + int(bit)]
	width := uint(bit)
	mask := max(u64) >> (64 - width)
	for &value, j in values {
		word, shift := uint(j) * width / 32, uint(j) * width % 32
		v := u64(words[word]) >> shift
		if shift + width > 32 {
			v |= u64(words[word + 1]) << (32 - shift)
		}
		if shift + width > 64 {
			v |= u64(words[word + 2]) << (64 - shift)
		}
		value = v & mask
	}
}
