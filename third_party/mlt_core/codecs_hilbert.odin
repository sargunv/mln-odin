package mln_third_party_mlt_core

import "core:math/bits"

// Return the 1-D Hilbert curve index for `(x, y)` at the given `level`.
//
// The grid has side `2^level`; both `x` and `y` must be in `[0, 2^level)`,
// and `level` must be in `[1, 16]`.  The returned index is in
// `[0, 4^level)` and fits in a `u32` for all valid levels.
@(require_results)
hilbert_xy_to_index :: proc(level: u32, coord: [2]u32) -> u32 {
	assert(level >= 1 && level <= 16, "level must be in [1, 16]")
	assert(u64(coord.x) < u64(1) << level, "x out of range for level")
	assert(u64(coord.y) < u64(1) << level, "y out of range for level")

	return u32_xy2h_discrete(coord.x, coord.y, level, .Hilbert)
}

// Compute a Hilbert curve sort key from signed integer coordinates.
//
// `shift` is added to both axes to move the origin into the non-negative
// range (use the global minimum across *all* vertices for the layer, not
// per-axis).  `bits` is the grid level - both shifted components must
// fit in `[0, 2^bits)`.
//
// Use `hilbert_curve_params_from_bounds` to compute `shift` and `bits`
// from global min/max coordinates.
// Levels above 16 are clamped, which only coarsens the ordering.
@(require_results)
hilbert_sort_key :: proc(c_: [2]i32, params: Curve_Params) -> u32 {
	assert(params.bits >= 1)
	// shift brings value into [0, extent]; masked to 16 bits immediately after
	sx := u32(i64(c_.x) + i64(params.shift)) & 0xFFFF
	// shift brings value into [0, extent]; masked to 16 bits immediately after
	sy := u32(i64(c_.y) + i64(params.shift)) & 0xFFFF
	return hilbert_xy_to_index(min(params.bits, 16), [2]u32{sx, sy})
}

// Compute the coordinate shift and grid level from pre-computed global
// min/max values across all vertex coordinates (both axes combined).
//
// Returns `(shift, bits)` where:
// - `shift` is subtracted from the global minimum (i.e. it equals
//   `min_val.unsigned_abs()` when `min_val < 0`, else `0`), ensuring all
//   shifted coordinates are non-negative.
// - `bits` is the smallest level `l >= 1` such that all shifted values fit
//   in `[0, 2^l)`.
//
// `bits` may exceed the 16 levels a curve key can represent.
// Reporting that instead of clamping is what lets `morton_make` reject the
// layer, so the vertex dictionaries never dedup coordinates that alias onto
// the same 16-bit curve key.
//
// If `min > max` (empty input), returns `(0, 1)`.
@(require_results)
hilbert_curve_params_from_bounds :: proc(min_val: i32, max_val: i32) -> Curve_Params {
	if min_val > max_val {
		return Curve_Params{shift = 0, bits = 1}
	}
	shift: u32 = u32(-i64(min_val)) if min_val < 0 else 0
	// extent = largest shifted coordinate value that any vertex can take.
	extent_signed := i64(max_val) + i64(shift)
	extent := u64(extent_signed) if extent_signed >= 0 else u64(-extent_signed)
	// bits = ceil(log2(extent + 1)), i.e. the smallest l s.t. 2^l > extent.
	// For extent = 0 the grid degenerates to a single cell; use level 1.
	bits_ := u32(1) if extent == 0 else u32(64 - bits.count_leading_zeros(extent))

	return Curve_Params{shift = shift, bits = bits_}
}
