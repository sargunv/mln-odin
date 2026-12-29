#+test
#+private file
package mln_third_party_i_overlay

import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"

@(test)
port__split__snap_radius__tests__squared_radius_preserves_initial_progression :: proc(t: ^testing.T) {
	testkit.begin(t)
	snap := solver_snap_radius(&solver_auto)
	for c in ([][2]u64{{1, 1}, {2, 2}, {4, 3}, {8, 4}}) {
		expected, grid_shift := c[0], u32(c[1])
		testing.expect_value(t, snap.radius_squared, expected)
		testing.expect_value(t, snap.grid_shift, grid_shift)
		snap_radius_increment(&snap, 1)
	}
	solver := solver_with_precision(PRECISION_ABSOLUTE)
	snap = solver_snap_radius(&solver)
	snap_radius_increment(&snap, 0)
	testing.expect_value(t, snap.radius_squared, 1)
	testing.expect_value(t, snap.grid_shift, 2)
}

@(test)
port__split__snap_radius__tests__squared_radius_saturates_at_each_engine_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_limit :: proc(t: ^testing.T, exponent: int) {
		solver := solver_with_precision(Precision{start = exponent - 1, progression = 1})
		snap := solver_snap_radius(&solver)
		limit: u64 = 1 << u32(exponent)
		testing.expect_value(t, snap.radius_squared, limit / 2)
		snap_radius_increment(&snap, 1)
		testing.expect_value(t, snap.radius_squared, limit)
		for _ in 0 ..< 256 {
			snap_radius_increment(&snap, max(int))
		}
		testing.expect_value(t, snap.radius_squared, limit)
		testing.expect_value(t, snap.grid_shift, i_float.U64_BITS - 1)
	}
	check_limit(t, 56)
}
