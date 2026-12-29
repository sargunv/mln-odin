package mln_third_party_i_overlay

import i_float "mln:third_party/i_float"

// A point with the id of the graph node it belongs to.
@(private)
Id_Point :: struct {
	id:    int,
	point: i_float.Int_Point,
}
