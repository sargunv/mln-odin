package mln_third_party_mlt_core

// Mapping between 1D and 2D space along the Hilbert curve, after the hilbert_2d
// crate 1.1.0:
//
// ```odin
// x, y := u32_h2xy_discrete(7, 2, .Hilbert) // (1, 2)
// h := u32_xy2h_discrete(2, 1, 2, .Hilbert) // 13
// ```
//
// Some of the pattern variants of the curve exist too (`Variant`).

// Indicates the pattern variant of the Hilbert curve to be constructed.
Variant :: enum {
	// The traditional pattern, as presented by David Hilbert. [(Hilbert, D., 1935)](https://doi.org/10.1007/BF01199431)
	Hilbert,
	// The pattern variant introduced by E. H. Moore. [(Moore, E.H., 1900)](https://doi.org/10.1090/S0002-9947-1900-1500526-4)
	Moore,
	// The pattern L1, as presented by Xian Liu. [(Liu, X., 2004)](https://doi.org/10.1016/S0096-3003(02)00808-1)
	Liu1,
	// The pattern L2, as presented by Xian Liu. [(Liu, X., 2004)](https://doi.org/10.1016/S0096-3003(02)00808-1)
	Liu2,
	// The pattern L3, as presented by Xian Liu. [(Liu, X., 2004)](https://doi.org/10.1016/S0096-3003(02)00808-1)
	Liu3,
	// The pattern L4, as presented by Xian Liu. [(Liu, X., 2004)](https://doi.org/10.1016/S0096-3003(02)00808-1)
	Liu4,
}

// Determines the index of the next lookup table to be used.
//
// The conversion from/to the Hilbert curve is done using a matrix, that is transformed after each subsequent order,
// based on the curve quadrant for that transition. We, instead, use a set of lookup tables containing all possible
// transition matrices, and simply change the lookup index to indicate which matrix to use next.
@(private)
next_lut_index :: #force_inline proc(lut_index: uint, quadrant: uint) -> uint {
	switch quadrant {
	case 0:
		return lut_index ~ 0b001
	case 3:
		return lut_index ~ 0b010
	case:
		return lut_index
	}
}

// Determines the index of the lookup table to be used in the transition from order 1 to order 2.
//
// See `next_lut_index` for more details.
@(private)
next_lut_index_variant :: proc(lut_index: uint, cur_quadrant: uint, variant: Variant) -> uint {
	switch variant {
	case .Hilbert:
		return next_lut_index(lut_index, cur_quadrant)
	case .Moore:
		switch cur_quadrant {
		case 0, 1:
			return (lut_index ~ 0b10) ~ 0b111
		case:
			return (lut_index ~ 0b01) ~ 0b111
		}
	case .Liu1:
		switch cur_quadrant {
		case 0, 3:
			return (lut_index ~ 0b01) ~ 0b10
		case:
			return lut_index
		}
	case .Liu2:
		switch cur_quadrant {
		case 1:
			return (lut_index ~ 0b10) ~ 0b111
		case 2:
			return (lut_index ~ 0b01) ~ 0b111
		case:
			return lut_index ~ 0b111
		}
	case .Liu3:
		switch cur_quadrant {
		case 0:
			return lut_index ~ 0b01
		case 3:
			return (lut_index ~ 0b01) ~ 0b10
		case:
			return lut_index
		}
	case .Liu4:
		switch cur_quadrant {
		case 0:
			return lut_index ~ 0b111
		case 1:
			return (lut_index ~ 0b10) ~ 0b111
		case:
			return (lut_index ~ 0b01) ~ 0b111
		}
	}
	return lut_index
}
