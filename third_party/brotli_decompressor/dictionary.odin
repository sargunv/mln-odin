package mln_third_party_brotli_decompressor

// The lengths of the dictionary's words.
@(private)
MIN_WORD_LENGTH :: 4
@(private)
MAX_WORD_LENGTH :: 24

// The words of the static dictionary, RFC 7932's appendix A: those of 4 bytes,
// then those of 5, and so on.
// lint: load-path (the dictionary is data of this package)
@(private, rodata)
dictionary := #load("dictionary.bin")

// Where the words of each length begin in `dictionary`.
@(private, rodata)
word_offsets := [MAX_WORD_LENGTH + 1]int {
	5  = 4096,
	6  = 9216,
	7  = 21504,
	8  = 35840,
	9  = 44032,
	10 = 53248,
	11 = 63488,
	12 = 74752,
	13 = 87040,
	14 = 93696,
	15 = 100864,
	16 = 104704,
	17 = 106752,
	18 = 108928,
	19 = 113536,
	20 = 115968,
	21 = 118528,
	22 = 119872,
	23 = 121280,
	24 = 122016,
}

// How many words of each length there are, as a power of two. An entry of a
// length without words is 0.
@(private, rodata)
word_count_bits := [MAX_WORD_LENGTH + 1]uint {
	4  = 10,
	5  = 10,
	6  = 11,
	7  = 11,
	8  = 10,
	9  = 10,
	10 = 10,
	11 = 10,
	12 = 10,
	13 = 9,
	14 = 9,
	15 = 8,
	16 = 7,
	17 = 7,
	18 = 8,
	19 = 7,
	20 = 7,
	21 = 6,
	22 = 6,
	23 = 5,
	24 = 5,
}

// Returns the word of `length` bytes and the transform that the reference `id`,
// its distance past the last byte that a copy could begin at, stands for.
@(private)
dictionary_lookup :: proc(length, id: int) -> (word: []u8, transform: Transform, ok: bool) {
	if length < MIN_WORD_LENGTH || length > MAX_WORD_LENGTH {
		return
	}
	bits := word_count_bits[length]
	if id >> bits >= len(transforms) {
		return
	}
	index := id & (1 << bits - 1)
	return dictionary[word_offsets[length] + index * length:][:length], transforms[id >> bits], true
}
