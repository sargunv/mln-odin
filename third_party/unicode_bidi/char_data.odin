package mln_third_party_unicode_bidi

// The `Bidi_Class` of a single character.
bidi_class :: proc(c_: rune) -> Bidi_Class {
	// The last run that begins at or before `c_`, else the first one.
	base := 0
	for size := len(bidi_class_table); size > 1; {
		half := size / 2
		base = base + half if bidi_class_table[base + half].first <= c_ else base
		size -= half
	}
	entry := bidi_class_table[base]
	// UCD/extracted/DerivedBidiClass.txt: "All code points not explicitly listed
	// for Bidi_Class have the value Left_To_Right (L)."
	return entry.class if entry.first <= c_ && c_ <= entry.last else .L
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
