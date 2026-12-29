package mln_third_party_unicode_bidi

import "core:slice"

// The `Bidi_Class` of a single character.
bidi_class :: proc(c_: rune) -> Bidi_Class {
	i, ok := slice.binary_search_by(
		bidi_class_table[:],
		c_,
		proc(entry: Bidi_Class_Table_Entry, c_: rune) -> slice.Ordering {
			if entry.first <= c_ && c_ <= entry.last {
				return .Equal
			}
			return .Less if entry.last < c_ else .Greater
		},
	)
	// UCD/extracted/DerivedBidiClass.txt: "All code points not explicitly listed
	// for Bidi_Class have the value Left_To_Right (L)."
	return bidi_class_table[i].class if ok else .L
}

// If this character is a bracket according to BidiBrackets.txt,
// return the corresponding *normalized* *opening bracket* of the pair,
// and whether or not it itself is an opening bracket.
@(private)
bidi_matched_opening_bracket :: proc(c_: rune) -> (bracket: Bidi_Matched_Opening_Bracket, ok: bool) {
	for pair in bidi_pairs_table {
		if pair.opening == c_ || pair.closing == c_ {
			return {opening = pair.decomposed.? or_else pair.opening, is_open = pair.opening == c_}, true
		}
	}
	return {}, false
}

// Whether `bidi_class` opens a right-to-left embedding, override or isolate.
@(private)
is_rtl :: proc(bidi_class: Bidi_Class) -> bool {
	return bidi_class == .RLE || bidi_class == .RLO || bidi_class == .RLI
}
