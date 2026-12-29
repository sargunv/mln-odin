package mln_third_party_regex

/*
Converts ranges of Unicode scalar values to equivalent ranges of UTF-8 bytes.

This is useful for constructing byte based automatons that need
to embed UTF-8 decoding. The most common use is in conjunction
with the `Class_Unicode_Range` type.

See the documentation on the `Utf8_Sequences` iterator for more details.

# Wait, what is this?

This is simplest to explain with an example. Let's say you wanted to test
whether a particular byte sequence was a Cyrillic character. One possible
scalar value range is `[0400-04FF]`. The set of allowed bytes for this
range can be expressed as a sequence of byte ranges:

    [D0-D3][80-BF]

This is simple enough: simply encode the boundaries, `0400` encodes to
`D0 80` and `04FF` encodes to `D3 BF`, and create ranges from each
corresponding pair of bytes: `D0` to `D3` and `80` to `BF`.

However, what if you wanted to add the Cyrillic Supplementary characters to
your range? Your range might then become `[0400-052F]`. The same procedure
as above doesn't quite work because `052F` encodes to `D4 AF`. The byte ranges
you'd get from the previous transformation would be `[D0-D4][80-AF]`. However,
this isn't quite correct because this range doesn't capture many characters,
for example, `04FF` (because its last byte, `BF` isn't in the range `80-AF`).

Instead, you need multiple sequences of byte ranges:

    [D0-D3][80-BF]  # matches codepoints 0400-04FF
    [D4][80-AF]     # matches codepoints 0500-052F

This gets even more complicated if you want bigger ranges, particularly if
they naively contain surrogate codepoints. For example, the sequence of byte
ranges for the basic multilingual plane (`[0000-FFFF]`) look like this:

    [0-7F]
    [C2-DF][80-BF]
    [E0][A0-BF][80-BF]
    [E1-EC][80-BF][80-BF]
    [ED][80-9F][80-BF]
    [EE-EF][80-BF][80-BF]

Note that the byte ranges above will *not* match any erroneous encoding of
UTF-8, including encodings of surrogate codepoints.

And, of course, for all of Unicode (`[000000-10FFFF]`):

    [0-7F]
    [C2-DF][80-BF]
    [E0][A0-BF][80-BF]
    [E1-EC][80-BF][80-BF]
    [ED][80-9F][80-BF]
    [EE-EF][80-BF][80-BF]
    [F0][90-BF][80-BF][80-BF]
    [F1-F3][80-BF][80-BF][80-BF]
    [F4][80-8F][80-BF][80-BF]

This module automates the process of creating these byte ranges from ranges of
Unicode scalar values.

# Lineage

I got the idea and general implementation strategy from Russ Cox in his
article on regexps (https://web.archive.org/web/20160404141123/https://swtch.com/~rsc/regexp/regexp3.html)
and RE2. Russ Cox got it from Ken Thompson's `grep` (no source, folk lore?).
I also got the idea from Lucene
(https://github.com/apache/lucene-solr/blob/ae93f4e7ac6a3908046391de35d4f50a0d3c59ca/lucene/core/src/java/org/apache/lucene/util/automaton/UTF32ToUTF8.java),
which uses it for executing automata on their term index.
*/

import "core:slice"
import "core:unicode/utf8"

@(private = "file")
MAX_UTF8_BYTES :: 4

// A sequence of one to four byte ranges.
//
// To match it, a candidate byte sequence must match each successive range.
//
// For example, if there are two ranges, `[C2-DF][80-BF]`, then the byte
// sequence `\xDD\x61` would not match because `0x61 < 0x80`.
//
// Compare with `utf8_sequence_cmp`.
@(private)
Utf8_Sequence :: union #no_nil {
	Utf8_Range,
	[2]Utf8_Range,
	[3]Utf8_Range,
	[4]Utf8_Range,
}

// Creates a new UTF-8 sequence from the encoded bytes of the bounds of a scalar
// value range.
//
// `ok` is false if a bound is not a scalar value, or if they don't encode to
// the same number of bytes, 2, 3 or 4.
@(private = "file")
utf8_sequence_from_scalar_range :: proc(r: Scalar_Range) -> (seq: Utf8_Sequence, ok: bool) {
	if !utf8.valid_rune(rune(r.start)) || !utf8.valid_rune(rune(r.end)) {
		return
	}
	start, start_len := utf8.encode_rune(rune(r.start))
	end, end_len := utf8.encode_rune(rune(r.end))
	if start_len != end_len {
		return
	}
	switch start_len {
	case 2:
		return [2]Utf8_Range{{start[0], end[0]}, {start[1], end[1]}}, true
	case 3:
		return [3]Utf8_Range{{start[0], end[0]}, {start[1], end[1]}, {start[2], end[2]}}, true
	case 4:
		return [4]Utf8_Range{{start[0], end[0]}, {start[1], end[1]}, {start[2], end[2]}, {start[3], end[3]}}, true
	}
	return
}

// Returns the underlying sequence of byte ranges as a slice. Borrowed: valid
// while `seq` is.
@(private)
utf8_sequence_as_slice :: proc(seq: ^Utf8_Sequence) -> []Utf8_Range {
	switch &r in seq^ {
	case Utf8_Range:
		return slice.from_ptr(&r, 1)
	case [2]Utf8_Range:
		return r[:]
	case [3]Utf8_Range:
		return r[:]
	case [4]Utf8_Range:
		return r[:]
	}
	return nil
}

// Returns the number of byte ranges in this sequence.
//
// The length is guaranteed to be in the closed interval `[1, 4]`.
@(private)
utf8_sequence_len :: proc(seq: Utf8_Sequence) -> int {
	seq := seq
	return len(utf8_sequence_as_slice(&seq))
}

// Reverses the ranges in this sequence.
//
// For example, if this corresponds to the following sequence:
//
//     [D0-D3][80-BF]
//
// Then after reversal, it will be
//
//     [80-BF][D0-D3]
//
// This is useful when one is constructing a UTF-8 automaton to match
// character classes in reverse.
@(private)
utf8_sequence_reverse :: proc(seq: ^Utf8_Sequence) {
	switch &x in seq^ {
	case Utf8_Range:
	case [2]Utf8_Range:
		slice.reverse(x[:])
	case [3]Utf8_Range:
		slice.reverse(x[:])
	case [4]Utf8_Range:
		slice.reverse(x[:])
	}
}

// Returns true if and only if a prefix of `bytes` matches this sequence
// of byte ranges.
@(private)
utf8_sequence_matches :: proc(seq: Utf8_Sequence, bytes_: []u8) -> bool {
	seq := seq
	if len(bytes_) < utf8_sequence_len(seq) {
		return false
	}
	for r, i in utf8_sequence_as_slice(&seq) {
		if !utf8_range_matches(r, bytes_[i]) {
			return false
		}
	}
	return true
}

// Orders by the number of ranges, then by the ranges in order.
@(private)
utf8_sequence_cmp :: proc(a, b: Utf8_Sequence) -> slice.Ordering {
	a, b := a, b
	if o := slice.cmp(utf8_sequence_len(a), utf8_sequence_len(b)); o != .Equal {
		return o
	}
	ra := utf8_sequence_as_slice(&a)
	rb := utf8_sequence_as_slice(&b)
	for i in 0 ..< len(ra) {
		if o := utf8_range_cmp(ra[i], rb[i]); o != .Equal {
			return o
		}
	}
	return .Equal
}

// A single inclusive range of UTF-8 bytes.
@(private)
Utf8_Range :: struct {
	// Start of byte range (inclusive).
	start: u8,
	// End of byte range (inclusive).
	end:   u8,
}

// Returns true if and only if the given byte is in this range.
@(private)
utf8_range_matches :: proc(r: Utf8_Range, b: u8) -> bool {
	return r.start <= b && b <= r.end
}

// Orders by start, then end.
@(private)
utf8_range_cmp :: proc(a, b: Utf8_Range) -> slice.Ordering {
	if o := slice.cmp(a.start, b.start); o != .Equal {
		return o
	}
	return slice.cmp(a.end, b.end)
}

// An iterator over ranges of matching UTF-8 byte sequences.
//
// The iteration represents an alternation of comprehensive byte sequences that
// match precisely the set of UTF-8 encoded scalar values.
//
// A byte sequence corresponds to one of the scalar values in the range given if
// and only if it completely matches exactly one of the sequences of byte ranges
// produced by this iterator.
//
// Each sequence of byte ranges matches a unique set of bytes. That is, no two
// sequences will match the same bytes.
//
// Iterate with `utf8_sequences_next`; once it returns false it keeps returning
// false. Free with `utf8_sequences_destroy`.
@(private)
Utf8_Sequences :: struct {
	range_stack: [dynamic]Scalar_Range, // Owned.
}

// Create a new iterator over UTF-8 byte ranges for the scalar value range
// given.
//
// Returns memory from `allocator`; free with `utf8_sequences_destroy`.
@(private)
utf8_sequences_make :: proc(start, end: rune, allocator := context.allocator) -> Utf8_Sequences {
	it := Utf8_Sequences {
		range_stack = make([dynamic]Scalar_Range, 0, 1, allocator),
	}
	utf8_sequences_push(&it, u32(start), u32(end))
	return it
}

@(private = "file")
utf8_sequences_push :: proc(it: ^Utf8_Sequences, start, end: u32) {
	append(&it.range_stack, Scalar_Range{start = start, end = end})
}

// Frees the iterator's stack.
@(private)
utf8_sequences_destroy :: proc(it: ^Utf8_Sequences) {
	delete(it.range_stack)
	it^ = {}
}

// The next sequence of byte ranges, or false when the iteration is done.
@(private)
utf8_sequences_next :: proc(it: ^Utf8_Sequences) -> (seq: Utf8_Sequence, ok: bool) {
	TOP: for len(it.range_stack) > 0 {
		r := pop(&it.range_stack)
		INNER: for {
			// Splits a range that overlaps with the surrogate codepoints.
			// Either or both parts may be invalid.
			if r.start < 0xE000 && r.end > 0xD7FF {
				utf8_sequences_push(it, 0xE000, r.end)
				r.end = 0xD7FF
				continue INNER
			}
			if r.start > r.end {
				continue TOP
			}
			// The largest scalar values encoded with one, two and three bytes.
			for largest in ([MAX_UTF8_BYTES - 1]u32{0x007F, 0x07FF, 0xFFFF}) {
				if r.start <= largest && largest < r.end {
					utf8_sequences_push(it, largest + 1, r.end)
					r.end = largest
					continue INNER
				}
			}
			if r.end <= 0x7F {
				return Utf8_Range{u8(r.start), u8(r.end)}, true
			}
			for i in 1 ..< MAX_UTF8_BYTES {
				m := u32(1 << (6 * uint(i))) - 1
				if (r.start & ~m) != (r.end & ~m) {
					if (r.start & m) != 0 {
						utf8_sequences_push(it, (r.start | m) + 1, r.end)
						r.end = r.start | m
						continue INNER
					}
					if (r.end & m) != m {
						utf8_sequences_push(it, r.end & ~m, r.end)
						r.end = (r.end & ~m) - 1
						continue INNER
					}
				}
			}
			return utf8_sequence_from_scalar_range(r)
		}
	}
	return
}

@(private = "file")
Scalar_Range :: struct {
	start: u32,
	end:   u32,
}
