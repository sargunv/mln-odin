package mln_third_party_mlt_core

// The discrete Hilbert curve over `u32` coordinates.

// Number of bits in a `u32`.
@(private)
U32_U32_BITS :: u32(32)

// Maximum curve order for a `u32`.
@(private)
U32_ORDER_MAX :: U32_U32_BITS / 2

@(private = "file", rodata)
u32_luts_h2xy := [8][4][2]u32 {
	// 1 ― 2
	// |   |
	// 0   3  Index 0b000
	{{0, 0}, {0, 1}, {1, 1}, {1, 0}},
	// 3 ― 2
	//     |
	// 0 ― 1  Index 0b001
	{{0, 0}, {1, 0}, {1, 1}, {0, 1}},
	// 1 ― 0
	// |
	// 2 ― 3  Index 0b010
	{{1, 1}, {0, 1}, {0, 0}, {1, 0}},
	// 3   0
	// |   |
	// 2 ― 1  Index 0b011
	{{1, 1}, {1, 0}, {0, 0}, {0, 1}},
	// 2 ― 1
	// |   |
	// 3   0  Index 0b100
	{{1, 0}, {1, 1}, {0, 1}, {0, 0}},
	// 2 ― 3
	// |
	// 1 ― 0  Index 0b101
	{{1, 0}, {0, 0}, {0, 1}, {1, 1}},
	// 0 ― 1
	//     |
	// 3 ― 2  Index 0b110
	{{0, 1}, {1, 1}, {1, 0}, {0, 0}},
	// 0   3
	// |   |
	// 1 ― 2  Index 0b111
	{{0, 1}, {0, 0}, {1, 0}, {1, 1}},
}

@(private = "file", rodata)
u32_luts_yx2h := [8][2][2]u32 {
	// 1 ― 2
	// |   |
	// 0   3  Index 0b000
	{{0, 3}, {1, 2}},
	// 3 ― 2
	//     |
	// 0 ― 1  Index 0b001
	{{0, 1}, {3, 2}},
	// 1 ― 0
	// |
	// 2 ― 3  Index 0b010
	{{2, 3}, {1, 0}},
	// 3   0
	// |   |
	// 2 ― 1  Index 0b011
	{{2, 1}, {3, 0}},
	// 2 ― 1
	// |   |
	// 3   0  Index 0b100
	{{3, 0}, {2, 1}},
	// 2 ― 3
	// |
	// 1 ― 0  Index 0b101
	{{1, 0}, {2, 3}},
	// 0 ― 1
	//     |
	// 3 ― 2  Index 0b110
	{{3, 2}, {0, 1}},
	// 0   3
	// |   |
	// 1 ― 2  Index 0b111
	{{1, 2}, {0, 3}},
}

// Maps from a 1D index to a 2D coordinate, using a discrete approximation of the Hilbert curve.
// Recommended for images and matrices.
//
// Given `h`, this calculates the `(x, y)` coordinates for that index, in the Hilbert curve
// approximation of `order`.
//
// The value of `h` must be in the range `0 <= h < 2^(2 * order)`. The coordinates returned will be
// in the range `0 <= x/y < 2^order`.
//
// The pattern of the Hilbert curve to be constructed must be indicated by the `variant` parameter.
// See `Variant` for more details.
//
// The highest usable order is half the bits of a `u32` (16); a larger `order` acts as that one.
@(require_results)
u32_h2xy_discrete :: proc(h: u32, order: u32, variant: Variant) -> (x: u32, y: u32) {
	luts := &u32_luts_h2xy
	// Records how many >>'s are required to isolate the quadrant crumbs for each subsequent order, starting at 1
	steps := 2 * (order - 1) // Wraps for an `order` of 0, which acts as the highest one.
	if steps >= U32_U32_BITS {
		steps = U32_U32_BITS - 2
	}
	// Extract the crumb for the quadrant of order 1 from `curve_p`
	u_h := uint(h)
	cur_quadrant := (u_h >> steps) & 0b11
	// Retrieve the square coordinates for that quadrant, using the root LUT
	square_x := luts[0b000][cur_quadrant][0]
	square_y := luts[0b000][cur_quadrant][1]

	// Stop here if the given order is 1
	if steps == 0 {
		return square_x, square_y
	}

	// Depending on the curve variant, the method of choosing the LUT for the `order 1 -> order 2` transition changes
	lut_index := next_lut_index_variant(0b000, cur_quadrant, variant)

	for {
		// Extract the crumb for the next quadrant from `curve_p`
		steps -= 2
		cur_quadrant = (u_h >> steps) & 0b11

		// Retrieve the square coordinates for that quadrant, using the current LUT
		square_x = (square_x << 1) | luts[lut_index][cur_quadrant][0]
		square_y = (square_y << 1) | luts[lut_index][cur_quadrant][1]

		if steps == 0 {
			return square_x, square_y
		}
		// From `order 2 -> order 3` and beyond, the same method of choosing the next LUT is used
		lut_index = next_lut_index(lut_index, cur_quadrant)
	}
}

// Maps from a 2D coordinate to an 1D index, using a discrete approximation of the Hilbert curve.
// Recommended for images and matrices.
//
// Given `x` and `y`, this calculates the `h` index for that coordinate, in the Hilbert
// curve approximation of `order`.
//
// The value of `x` and `y` must be in the range `0 <= x/y < 2^order`. The index returned will be
// in the range `0 <= h < 2^(2 * order)`.
//
// The pattern of the Hilbert curve to be constructed must be indicated by the `variant` parameter.
// See `Variant` for more details.
//
// The highest usable order is half the bits of a `u32` (16); a larger `order` acts as that one.
@(require_results)
u32_xy2h_discrete :: proc(x: u32, y: u32, order: u32, variant: Variant) -> u32 {
	luts := &u32_luts_yx2h
	// Records how many >>'s are required to isolate the quadrant bits for each subsequent order, starting at 1
	steps := order - 1 // Wraps for an `order` of 0, which acts as the highest one.
	if steps >= U32_ORDER_MAX {
		steps = U32_ORDER_MAX - 1
	}

	// Extract the bits for the square region from the `square_x` and `square_x` coordinates
	u_x := uint(x)
	u_y := uint(y)
	q_x := (u_x >> steps) & 0b1
	q_y := (u_y >> steps) & 0b1

	// Retrieve the quadrant of order 1 equivalent to that square region
	cur_quadrant := luts[0b000][q_y][q_x]
	curve_p := cur_quadrant

	// Stop here if the given order is 1
	if steps == 0 {
		return curve_p
	}

	// Depending on the curve variant, the method of choosing the LUT for the `order 1 -> order 2` transition changes
	lut_index := next_lut_index_variant(0b000, uint(cur_quadrant), variant)

	for {
		// Extract the bits for the next square region from the `square_x` and `square_x` coordinates
		steps -= 1
		q_x = (u_x >> steps) & 0b1
		q_y = (u_y >> steps) & 0b1

		// Retrieve the quadrant equivalent to that square region, using the current LUT
		cur_quadrant = luts[lut_index][q_y][q_x]
		curve_p = (curve_p << 2) | cur_quadrant

		if steps == 0 {
			return curve_p
		}
		// From `order 2 -> order 3` and beyond, the same method of choosing the next LUT is used
		lut_index = next_lut_index(lut_index, uint(cur_quadrant))
	}
}
