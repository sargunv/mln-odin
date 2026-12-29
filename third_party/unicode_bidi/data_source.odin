package mln_third_party_unicode_bidi

// The opening bracket of the pair that a bracket belongs to, *normalized*, and
// whether that bracket is the opening one.
@(private)
Bidi_Matched_Opening_Bracket :: struct {
	// The corresponding opening bracket in this bracket pair, normalized
	//
	// In case of opening brackets, this will be the bracket itself, except for when the bracket
	// is not normalized, in which case it will be the normalized form.
	opening: rune,
	// Whether or not the requested bracket was an opening bracket. True for opening
	is_open: bool,
}
