package mln_third_party_regex

// A simple binary sum type.
//
// This is occasionally useful in an ad hoc fashion.
@(private)
Either :: union($Left, $Right: typeid) #no_nil {
	Left,
	Right,
}
