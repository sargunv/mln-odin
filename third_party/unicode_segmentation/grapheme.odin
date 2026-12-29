package mln_third_party_unicode_segmentation

import "core:unicode/utf8"

// The grapheme clusters of a text, for `graphemes_next`.
Graphemes_Iter :: struct {
	// Borrowed: valid until the iteration ends. The text from the next cluster on.
	text: string,
}

// The extended grapheme clusters of `text`, in order. A byte that isn't UTF-8 is
// a cluster's character of its own.
graphemes :: proc "contextless" (text: string) -> Graphemes_Iter {
	return {text}
}

// The next cluster, a part of the text, or `ok = false` at the end.
graphemes_next :: proc "contextless" (it: ^Graphemes_Iter) -> (cluster: string, ok: bool) {
	if it.text == "" {
		return "", false
	}
	n := first_cluster_len(it.text)
	cluster = it.text[:n]
	it.text = it.text[n:]
	return cluster, true
}

// How far a cluster is through the sequence that keeps emoji joined, a
// pictograph, any number of `Extend` and a ZWJ.
@(private = "file")
Emoji_Sequence :: enum u8 {
	None,
	Pictograph,
	Joiner,
}

// The length in bytes of the first cluster of `text`, which is not empty.
@(private = "file")
first_cluster_len :: proc "contextless" (text: string) -> int {
	// Of all pairs of ASCII characters only CR LF is joined.
	if len(text) > 1 && text[0] < 0x80 && text[1] < 0x80 && !(text[0] == '\r' && text[1] == '\n') {
		return 1
	}

	ch, end := utf8.decode_rune_in_string(text)
	before := grapheme_category(ch)
	// The state of the rules that take more than two characters. They need none
	// from before the cluster, as each sequence they look for is itself joined.
	after_linker := is_incb_linker(ch)
	emoji: Emoji_Sequence = .Pictograph if before == .Extended_Pictographic else .None
	odd_regional := before == .Regional_Indicator

	for end < len(text) {
		width: int
		ch, width = utf8.decode_rune_in_string(text[end:])
		after := grapheme_category(ch)

		is_break: bool
		switch check_pair(before, after) {
		case .Break:
			is_break = true
		case .No_Break:
		case .Incb_Consonant:
			is_break = !after_linker
		case .Emoji:
			is_break = emoji != .Joiner
		case .Regional:
			is_break = !odd_regional
		}
		if is_break {
			break
		}

		after_linker = is_incb_linker(ch) || (after_linker && is_incb_extend(after, ch))
		#partial switch after {
		case .Extended_Pictographic:
			emoji = .Pictograph
		case .ZWJ:
			emoji = .Joiner if emoji == .Pictograph else .None
		case .Extend:
			emoji = .Pictograph if emoji == .Pictograph else .None
		case:
			emoji = .None
		}
		odd_regional = after == .Regional_Indicator && !odd_regional
		before = after
		end += width
	}
	return end
}

// What two neighboring characters say of a boundary between them.
@(private = "file")
Pair_Result :: enum u8 {
	No_Break,
	Break,
	// A break unless a conjunct's linker is before it, perhaps with extending
	// characters after the linker.
	Incb_Consonant,
	// A break unless a pictograph is before the ZWJ, perhaps with extending
	// characters after the pictograph.
	Emoji,
	// A break if an even number of regional indicators is before it.
	Regional,
}

@(private = "file")
check_pair :: proc "contextless" (before, after: Grapheme_Category) -> Pair_Result {
	// GB3
	if before == .CR && after == .LF {
		return .No_Break
	}
	// GB4, GB5
	if before == .Control || before == .CR || before == .LF {
		return .Break
	}
	if after == .Control || after == .CR || after == .LF {
		return .Break
	}
	#partial switch before {
	case .L:
		// GB6
		if after == .L || after == .V || after == .LV || after == .LVT {
			return .No_Break
		}
	case .LV, .V:
		// GB7
		if after == .V || after == .T {
			return .No_Break
		}
	case .LVT, .T:
		// GB8
		if after == .T {
			return .No_Break
		}
	}
	// GB9, GB9a, GB9b
	if after == .Extend || after == .ZWJ || after == .Spacing_Mark || before == .Prepend {
		return .No_Break
	}
	// GB9c
	if after == .In_CB_Consonant {
		return .Incb_Consonant
	}
	// GB11
	if before == .ZWJ && after == .Extended_Pictographic {
		return .Emoji
	}
	// GB12, GB13
	if before == .Regional_Indicator && after == .Regional_Indicator {
		return .Regional
	}
	// GB999
	return .Break
}

// Whether `ch`, whose category is `category`, has Indic_Conjunct_Break=Extend:
// all of `Extend` and `ZWJ` that isn't a linker, but U+200C.
@(private = "file")
is_incb_extend :: proc "contextless" (category: Grapheme_Category, ch: rune) -> bool {
	return (category == .Extend || category == .ZWJ) && ch != 0x200c && !is_incb_linker(ch)
}

@(private)
grapheme_category :: proc "contextless" (ch: rune) -> Grapheme_Category {
	if ch < 0x7f {
		if ch >= 0x20 {
			return .Any
		}
		return .LF if ch == '\n' else .CR if ch == '\r' else .Control
	}
	block := min(int(ch) / GRAPHEME_CATEGORY_BLOCK, len(grapheme_category_lookup) - 2)
	// The last range that begins at or before `ch`.
	low := int(grapheme_category_lookup[block])
	high := int(grapheme_category_lookup[block + 1]) + 1
	for high - low > 1 {
		middle := low + (high - low) / 2
		if grapheme_category_ranges[middle].first <= ch {
			low = middle
		} else {
			high = middle
		}
	}
	range := grapheme_category_ranges[low]
	return range.category if range.first <= ch && ch <= range.last else .Any
}

// The characters from `first` to `last`, both included, and their category.
@(private)
Grapheme_Category_Range :: struct {
	first, last: rune,
	category:    Grapheme_Category,
}
