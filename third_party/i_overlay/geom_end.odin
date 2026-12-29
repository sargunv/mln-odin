package mln_third_party_i_overlay

import i_float "mln:third_party/i_float"

// The far end of a link or segment and the index of its owner.
@(private)
End :: struct {
	index: int,
	point: i_float.Int_Point,
}
