package mln_third_party_regex

// Returns true if and only if the given byte is considered a word character.
// This only applies to ASCII.
@(private)
utf8_is_word_byte :: #force_inline proc "contextless" (b: u8) -> bool {
	return utf8_word_bytes[b]
}

// `_`, `0-9`, `A-Z` and `a-z`.
@(private = "file", rodata)
utf8_word_bytes := #partial [256]bool {
	'_' = true,
	'0' ..= '9'    = true,
	'A' ..= 'Z'    = true,
	'a' ..= 'z'    = true,
}

// The result of decoding one codepoint: nil when there are no bytes, a `rune`
// for a valid codepoint, or a byte of an invalid sequence.
Utf8_Decoded :: union {
	rune,
	u8,
}

// Decodes the next UTF-8 encoded codepoint from the given byte slice.
//
// If no valid encoding of a codepoint exists at the beginning of the given
// byte slice, then the first byte is returned instead.
//
// This returns nil if and only if `bytes_` is empty.
utf8_decode :: proc "contextless" (bytes_: string) -> Utf8_Decoded {
	if len(bytes_) == 0 {
		return nil
	}
	b0 := bytes_[0]
	n, ok := utf8_len(b0)
	if !ok || n > len(bytes_) {
		return b0
	}
	if n == 1 {
		return rune(b0)
	}
	// The leading byte fixed the length, so the sequence is valid exactly when
	// every continuation byte is in the range the leading byte allows (no
	// overlongs, no surrogates, nothing above U+10FFFF).
	b1 := bytes_[1]
	lo, hi: u8 = 0x80, 0xBF
	switch b0 {
	case 0xE0:
		lo = 0xA0
	case 0xED:
		hi = 0x9F
	case 0xF0:
		lo = 0x90
	case 0xF4:
		hi = 0x8F
	}
	switch n {
	case 2:
		if b0 < 0xC2 || b1 < lo || b1 > hi {
			return b0
		}
		return rune(b0 & 0x1F) << 6 | rune(b1 & 0x3F)
	case 3:
		b2 := bytes_[2]
		if b1 < lo || b1 > hi || !utf8_is_continuation(b2) {
			return b0
		}
		return rune(b0 & 0x0F) << 12 | rune(b1 & 0x3F) << 6 | rune(b2 & 0x3F)
	case:
		b2 := bytes_[2]
		b3 := bytes_[3]
		if b0 > 0xF4 || b1 < lo || b1 > hi || !utf8_is_continuation(b2) || !utf8_is_continuation(b3) {
			return b0
		}
		return rune(b0 & 0x07) << 18 | rune(b1 & 0x3F) << 12 | rune(b2 & 0x3F) << 6 | rune(b3 & 0x3F)
	}
}

// Decodes the last UTF-8 encoded codepoint from the given byte slice.
//
// If no valid encoding of a codepoint exists at the end of the given byte
// slice, then the last byte is returned instead.
//
// This returns nil if and only if `bytes_` is empty.
utf8_decode_last :: proc "contextless" (bytes_: string) -> Utf8_Decoded {
	if len(bytes_) == 0 {
		return nil
	}
	start := len(bytes_) - 1
	limit := max(len(bytes_) - 4, 0)
	for start > limit && !utf8_is_leading_or_invalid_byte(bytes_[start]) {
		start -= 1
	}
	if c, ok := utf8_decode(bytes_[start:]).(rune); ok {
		return c
	}
	return bytes_[len(bytes_) - 1]
}

// Given a UTF-8 leading byte, this returns the total number of code units
// in the following encoded codepoint.
//
// If the given byte is not a valid UTF-8 leading byte, then this returns
// false.
utf8_len :: proc "contextless" (byte_: u8) -> (n: int, ok: bool) {
	switch byte_ {
	case 0b0000_0000 ..= 0b0111_1111:
		return 1, true
	case 0b1100_0000 ..= 0b1101_1111:
		return 2, true
	case 0b1110_0000 ..= 0b1110_1111:
		return 3, true
	case 0b1111_0000 ..= 0b1111_0111:
		return 4, true
	case:
		return 0, false
	}
}

// Returns true if and only if the given offset in the given bytes falls on a
// valid UTF-8 encoded codepoint boundary.
//
// If `bytes_` is not valid UTF-8, then the behavior of this routine is
// unspecified.
utf8_is_boundary :: proc "contextless" (bytes_: string, i: int) -> bool {
	if i < 0 || i >= len(bytes_) {
		// The position at the end of the bytes always represents an empty
		// string, which is a valid boundary. But anything after that doesn't
		// make much sense to call valid a boundary.
		return i == len(bytes_)
	}
	// Other than ASCII (where the most significant bit is never set),
	// valid starting bytes always have their most significant two bits
	// set, where as continuation bytes never have their second most
	// significant bit set. Therefore, this only returns true when bytes[i]
	// corresponds to a byte that begins a valid UTF-8 encoding of a
	// Unicode scalar value.
	b := bytes_[i]
	return b <= 0b0111_1111 || b >= 0b1100_0000
}

// Returns true if and only if the given byte is either a valid leading UTF-8
// byte, or is otherwise an invalid byte that can never appear anywhere in a
// valid UTF-8 sequence.
utf8_is_leading_or_invalid_byte :: proc "contextless" (b: u8) -> bool {
	// In the ASCII case, the most significant bit is never set. The leading
	// byte of a 2/3/4-byte sequence always has the top two most significant
	// bits set. For bytes that can never appear anywhere in valid UTF-8, this
	// also returns true, since every such byte has its two most significant
	// bits set:
	//
	//     \xC0 :: 11000000
	//     \xC1 :: 11000001
	//     \xF5 :: 11110101
	//     \xF6 :: 11110110
	//     \xF7 :: 11110111
	//     \xF8 :: 11111000
	//     \xF9 :: 11111001
	//     \xFA :: 11111010
	//     \xFB :: 11111011
	//     \xFC :: 11111100
	//     \xFD :: 11111101
	//     \xFE :: 11111110
	//     \xFF :: 11111111
	return (b & 0b1100_0000) != 0b1000_0000
}

// Whether `b` is a UTF-8 continuation byte (`10xxxxxx`).
@(private = "file")
utf8_is_continuation :: proc "contextless" (b: u8) -> bool {
	return b & 0b1100_0000 == 0b1000_0000
}
