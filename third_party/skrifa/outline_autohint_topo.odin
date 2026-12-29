package mln_third_party_skrifa

// Topology analysis of segments and edges.
//
// The segments, the edges and the axis that holds them are in
// `outline_autohint_topo_2.odin`.

// The dimension of an axis.
Dimension :: enum u8 {
	// Metrics and geometry in the horizontal direction.
	Horizontal = 0,
	// Metrics and geometry in the vertical direction.
	Vertical   = 1,
}
