package mln_third_party_mlt_core

import "mln:support"

// Front coding, which stores a sorted dictionary as shared-prefix lengths and the suffixes that follow them.
//
// Entry `i` is the first `prefix_lengths[i]` bytes of entry `i - 1` followed by its own suffix.
// Prefixes are measured in bytes and may split a character, since only the concatenation has to
// be valid UTF-8.

// Rebuild a front-coded dictionary into its entries back to back, with each entry's byte length.
// `lengths` holds every prefix length, then every suffix length.
//
// Each copied prefix is charged to `dec` before it is copied, since repeated long prefixes
// can grow the entries far beyond the suffix blob.
//
// Returns memory from `allocator`; free both with `delete`.
@(private)
front_decode :: proc(
	lengths: []u32,
	suffixes: []u8,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	corpus: [dynamic]u8,
	entry_lengths: [dynamic]u32,
	err: Mlt_Error,
) {
	if len(lengths) % 2 != 0 {
		return nil, nil, Mlt_Error_Front_Coded_Odd_Length_Count(len(lengths))
	}
	count := len(lengths) / 2
	prefix_lengths, suffix_lengths := lengths[:count], lengths[count:]
	decoder_consume_items(u8, dec, len(suffixes)) or_return
	entry_lengths = decoder_alloc(u32, dec, count, allocator) or_return
	corpus = make([dynamic]u8, 0, len(suffixes), allocator)
	defer if err != nil {
		delete(corpus)
		delete(entry_lengths)
	}
	// Where the previous entry starts in `corpus`, so its prefix can be copied forward.
	previous_start := 0
	remaining := suffixes
	for index in 0 ..< count {
		shared, suffix_len := int(prefix_lengths[index]), int(suffix_lengths[index])
		if available := len(corpus) - previous_start; shared > available {
			return corpus, entry_lengths, Mlt_Error_Front_Coded_Prefix_Too_Long{index, shared, available}
		}
		if suffix_len > len(remaining) {
			return corpus, entry_lengths, Mlt_Error_Front_Coded_Suffix_Out_Of_Bounds{index, suffix_len, len(remaining)}
		}
		suffix := remaining[:suffix_len]
		remaining = remaining[suffix_len:]

		decoder_consume_items(u8, dec, shared) or_return
		start := len(corpus)
		// The prefix is copied out of the array that it is appended to.
		resize(&corpus, start + shared)
		copy(corpus[start:], corpus[previous_start:previous_start + shared])
		append(&corpus, ..suffix)
		previous_start = start
		// The budget, a u32, holds every byte of the corpus.
		append(&entry_lengths, u32(shared + suffix_len))
	}
	if len(remaining) != 0 {
		return corpus, entry_lengths, Mlt_Error_Front_Coded_Trailing_Suffix_Bytes(len(remaining))
	}
	if utf8_err, ok := support.utf8_validate(corpus[:]); !ok {
		return corpus, entry_lengths, Mlt_Error_From_Utf8(utf8_err)
	}
	return corpus, entry_lengths, nil
}
