package mln_third_party_i_overlay

import "base:intrinsics"

import i_float "mln:third_party/i_float"

// The snap threshold of one split pass: a rounded crossing within
// `radius_squared` (a squared distance) of a segment end snaps to that end
// unless the exact crossing lies near the rounding grid, whose protection
// `grid_shift` halves on every pass.
@(private)
Snap_Radius :: struct {
	radius_squared: u64,
	grid_shift:     u32,
}

@(private = "file")
SNAP_RADIUS_MAX_EXPONENT :: 2 * (int(i_float.I32_BITS) - 4)

@(private)
snap_radius_make :: proc(radius_squared: u64) -> Snap_Radius {
	return {radius_squared = radius_squared, grid_shift = 1}
}

// Raises the squared radius to `2^(log2(radius_squared) + step)`, capped at
// `2^SNAP_RADIUS_MAX_EXPONENT`, and halves the grid protection.
@(private)
snap_radius_increment :: proc(self: ^Snap_Radius, step: int) {
	exponent := min(
		intrinsics.saturating_add(int(i_float.u64_ilog2(self.radius_squared)), step),
		SNAP_RADIUS_MAX_EXPONENT,
	)
	self.radius_squared = u64(1) << u32(exponent)
	self.grid_shift = min(self.grid_shift + 1, i_float.U64_BITS - 1)
}

// Whether the exact crossing of two segments with directions `dir_a` and
// `dir_b` lies within the grid protection of its rounded point, where
// `cross_a` and `cross_b` are the cross products of each direction with the
// rounded point's offset from that segment's start.
@(private)
snap_radius_is_near_grid :: proc(
	self: Snap_Radius,
	dir_a: i_float.Int_Vector,
	dir_b: i_float.Int_Vector,
	cross_a: i64,
	cross_b: i64,
) -> bool {
	denominator := i_float.i64_unsigned_abs(i_float.int_vector_cross_product(dir_a, dir_b))
	dx := i_float.i64_unsigned_abs(cross_a * dir_b.x - cross_b * dir_a.x)
	dy := i_float.i64_unsigned_abs(cross_a * dir_b.y - cross_b * dir_a.y)
	axis_limit := denominator >> self.grid_shift
	if max(dx, dy) > axis_limit {
		return false
	}
	if dx + dy <= axis_limit {
		return true
	}

	x := dx << self.grid_shift
	y := dy << self.grid_shift
	sum, ok := i_float.composite_u_int_product_checked_add(
		i_float.composite_u_int_product_multiply(x, x),
		i_float.composite_u_int_product_multiply(y, y),
	)
	return(
		ok &&
		i_float.composite_u_int_product_cmp(sum, i_float.composite_u_int_product_multiply(denominator, denominator)) !=
			.Greater \
	)
}

// The snap threshold of a solver's first split pass: `2^precision.start`, the
// exponent capped at `SNAP_RADIUS_MAX_EXPONENT`.
@(private)
solver_snap_radius :: proc(self: ^Solver) -> Snap_Radius {
	exponent := min(self.precision.start, SNAP_RADIUS_MAX_EXPONENT)
	return snap_radius_make(u64(1) << u32(exponent))
}
