#+test
#+private file
package mln_style

import "core:math"
import "core:testing"

import "mln:support/testkit"
import mln_wire "mln:wire"

@(test)
expression__interpolator__tests__a_cubic_bezier_needs_finite_points_and_x_within_zero_and_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	_, ok := cubic_bezier_interpolator_make_checked(0.0, -0.5, 1.0, 1.5)
	testing.expect(t, ok)
	for points in ([][4]f64{{-0.1, 0.0, 0.5, 1.0}, {0.0, 0.0, 1.1, 1.0}, {math.nan_f64(), 0.0, 0.5, 1.0}, {0.0, math.inf_f64(1), 0.5, 1.0}}) {
		x1, y1, x2, y2 := points[0], points[1], points[2], points[3]
		_, made := cubic_bezier_interpolator_make_checked(x1, y1, x2, y2)
		testing.expectf(t, !made, "%v", points)
	}
}

@(test)
expression__interpolator__tests__invalid_cubic_bezier_control_points_fail_to_decode :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := [4]f64{2.0, 0.0, 0.5, 1.0}
	encoded, encode_err := mln_wire.to_bytes(&points)
	defer delete(encoded, context.allocator)
	if !testing.expect(t, encode_err == nil) {
		return
	}
	// The read succeeds only when the value reads and no bytes follow it.
	r := mln_wire.Reader {
		bytes = encoded,
	}
	_, read_ok := cubic_bezier_interpolator_read(Cubic_Bezier_Interpolator, &r)
	testing.expect(t, !(read_ok && len(r.bytes) == 0))
}

// The coefficients `CUBIC_BEZIER_INTERPOLATOR_LINEAR` and
// `CUBIC_BEZIER_INTERPOLATOR_EASE_IN_OUT` precompute are `unit_bezier_make`'s.
@(test)
port__expression__interpolator__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, CUBIC_BEZIER_INTERPOLATOR_LINEAR, cubic_bezier_interpolator_make(0.0, 0.0, 1.0, 1.0))
	testing.expect_value(
		t,
		CUBIC_BEZIER_INTERPOLATOR_EASE_IN_OUT,
		cubic_bezier_interpolator_make(0.42, 0.0, 0.58, 1.0),
	)
	testing.expect_value(t, CUBIC_BEZIER_INTERPOLATOR_LINEAR.bezier, unit_bezier_make(0.0, 0.0, 1.0, 1.0))
	testing.expect_value(t, CUBIC_BEZIER_INTERPOLATOR_EASE_IN_OUT.bezier, unit_bezier_make(0.42, 0.0, 0.58, 1.0))
}
