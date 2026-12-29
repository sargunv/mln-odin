package mln_support

import "core:math/bits"

// Lookups in the tables of unicode_tables_generated.odin: Unicode 17.0's character properties and full
// case mappings. The tables leave ASCII out: a lookup says false for it, or maps it to itself.

// Whether `r` has the property Alphabetic.
@(private)
unicode_is_alphabetic :: proc "contextless" (r: rune) -> bool {
	return offset_runs_contain(alphabetic_runs[:], alphabetic_offsets[:], r)
}

// Whether `r` has the property Case_Ignorable.
@(private)
unicode_is_case_ignorable :: proc "contextless" (r: rune) -> bool {
	return offset_runs_contain(case_ignorable_runs[:], case_ignorable_offsets[:], r)
}

// Whether `r` has the property Default_Ignorable_Code_Point.
@(private)
unicode_is_default_ignorable :: proc "contextless" (r: rune) -> bool {
	return offset_runs_contain(default_ignorable_runs[:], default_ignorable_offsets[:], r)
}

// Whether `r`'s general category is Cf (Format).
@(private)
unicode_is_format :: proc "contextless" (r: rune) -> bool {
	return offset_runs_contain(format_runs[:], format_offsets[:], r)
}

// Whether `r` has the property Grapheme_Extend.
@(private)
unicode_is_grapheme_extend :: proc "contextless" (r: rune) -> bool {
	return offset_runs_contain(grapheme_extend_runs[:], grapheme_extend_offsets[:], r)
}

// Whether `r` has the property Lowercase.
@(private)
unicode_is_lowercase :: proc "contextless" (r: rune) -> bool {
	return bitset_contains(lowercase_chunk_map[:], lowercase_chunks[:], lowercase_words[:], lowercase_derived[:], r)
}

// Whether `r`'s general category is Nd, Nl or No (Number).
@(private)
unicode_is_number :: proc "contextless" (r: rune) -> bool {
	return offset_runs_contain(number_runs[:], number_offsets[:], r)
}

// Whether `r`'s general category is Lt (Titlecase_Letter).
@(private)
unicode_is_titlecase :: proc "contextless" (r: rune) -> bool {
	return offset_runs_contain(titlecase_runs[:], titlecase_offsets[:], r)
}

// Whether `r`, at most U+3FFFD, is unassigned (general category Cn).
@(private)
unicode_is_unassigned :: proc "contextless" (r: rune) -> bool {
	return offset_runs_contain(unassigned_runs[:], unassigned_offsets[:], r)
}

// Whether `r` has the property Uppercase.
@(private)
unicode_is_uppercase :: proc "contextless" (r: rune) -> bool {
	return bitset_contains(uppercase_chunk_map[:], uppercase_chunks[:], uppercase_words[:], uppercase_derived[:], r)
}

// Whether `r` has the property White_Space.
@(private)
unicode_is_white_space :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 0 ..= 0xff:
		return white_space_map[r] & 1 != 0
	case 0x2000 ..= 0x20ff:
		return white_space_map[r & 0xff] & 2 != 0
	case 0x1680, 0x3000:
		return true
	}
	return false
}

// The one to three characters of `r`'s uppercase mapping, padded with 0.
@(private)
unicode_to_uppercase :: proc "contextless" (r: rune) -> [3]rune {
	switch r {
	case 0 ..= 0xffff:
		return case_map(uppercase_ranges_plane_0[:], uppercase_expansions[:], r)
	case 0x10000 ..= 0x1ffff:
		return case_map(uppercase_ranges_plane_1[:], nil, r)
	}
	return {r, 0, 0}
}

// The one or two characters of `r`'s lowercase mapping, padded with 0. A
// capital sigma maps to the small one that doesn't end a word.
@(private)
unicode_to_lowercase :: proc "contextless" (r: rune) -> [3]rune {
	switch r {
	case 0 ..= 0xffff:
		return case_map(lowercase_ranges_plane_0[:], lowercase_expansions[:], r)
	case 0x10000 ..= 0x1ffff:
		return case_map(lowercase_ranges_plane_1[:], nil, r)
	}
	return {r, 0, 0}
}

// Whether the set that `runs` and `offsets` hold contains `r`.
//
// `offsets` are the distances between the bounds of the set's ranges, from 0
// on, so those at odd indexes span the ranges. A distance over 255 is a 0 in
// `offsets` and ends a run. A run is `first_offset << 21 | bound`: the index of
// its first offset, and the code point at its end. The last bound is past
// U+10FFFF.
@(private = "file")
offset_runs_contain :: proc "contextless" (runs: []u32, offsets: []u8, r: rune) -> bool {
	BOUND_BITS :: 21
	BOUND_MASK :: 1 << BOUND_BITS - 1

	// The first run that ends after `r`.
	lo, hi := 0, len(runs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if runs[mid] & BOUND_MASK <= u32(r) {
			lo = mid + 1
		} else {
			hi = mid
		}
	}

	index := int(runs[lo] >> BOUND_BITS)
	end := int(runs[lo + 1] >> BOUND_BITS) if lo + 1 < len(runs) else len(offsets)
	bound := runs[lo - 1] & BOUND_MASK if lo > 0 else 0
	// The run's last offset is the 0 that stands for the distance to its end.
	for index < end - 1 {
		bound += u32(offsets[index])
		if bound > u32(r) {
			break
		}
		index += 1
	}
	return index % 2 == 1
}

// Whether the set of a bitset in three levels contains `r`.
//
// The set is a bit per code point, in words of 64 and chunks of 16 words.
// `chunk_map` has the index in `chunks` of each chunk up to the last one that
// isn't empty, and a chunk the index of each of its words: in `words`, or after
// those in `derived`, a word made from another one.
@(private = "file")
bitset_contains :: proc "contextless" (
	chunk_map: []u8,
	chunks: [][16]u8,
	words: []u64,
	derived: []Derived_Word,
	r: rune,
) -> bool {
	word_index := int(r) / 64
	if word_index / 16 >= len(chunk_map) {
		return false
	}
	index := int(chunks[chunk_map[word_index / 16]][word_index % 16])
	word: u64
	if index < len(words) {
		word = words[index]
	} else {
		d := derived[index - len(words)]
		word = words[d.word]
		switch d.transform {
		case .Rotate:
			word = bits.rotate_left64(word, int(d.count))
		case .Invert_And_Rotate:
			word = bits.rotate_left64(~word, int(d.count))
		case .Shift:
			word >>= d.count
		}
	}
	return word & (1 << (uint(r) % 64)) != 0
}

// A word of a bitset that is another one, `words[word]`, changed.
@(private)
Derived_Word :: struct {
	word, count: u8,
	transform:   Word_Transform,
}

@(private)
Word_Transform :: enum u8 {
	// Rotated left by `count`.
	Rotate,
	// Inverted, then rotated left by `count`.
	Invert_And_Rotate,
	// Shifted right by `count`.
	Shift,
}

// The characters `first` to `first + length` of a plane, or with `alternate`
// every second one of them: each maps to the character `delta` after it.
@(private)
Case_Range :: struct {
	first:     u16,
	length:    u8,
	alternate: bool,
	delta:     i16,
}

// A character that maps to two or three, padded with 0.
@(private)
Case_Expansion :: struct {
	from: u16,
	to:   [3]u16,
}

// What `r` maps to by the tables of its plane, both sorted; `r` itself where
// they have nothing for it.
@(private = "file")
case_map :: proc "contextless" (ranges: []Case_Range, expansions: []Case_Expansion, r: rune) -> [3]rune {
	plane, low := r &~ 0xffff, u16(r)

	lo, hi := 0, len(ranges)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		range := ranges[mid]
		if low < range.first {
			hi = mid
		} else if low > range.first + u16(range.length) {
			lo = mid + 1
		} else if range.alternate && (low - range.first) % 2 != 0 {
			break
		} else {
			// Wraps: a delta may be negative, or over 32767.
			return {plane | rune(low + u16(range.delta)), 0, 0}
		}
	}

	lo, hi = 0, len(expansions)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		expansion := expansions[mid]
		if low < expansion.from {
			hi = mid
		} else if low > expansion.from {
			lo = mid + 1
		} else {
			return {rune(expansion.to[0]), rune(expansion.to[1]), rune(expansion.to[2])}
		}
	}
	return {r, 0, 0}
}
