package mln_style

import "mln:support"
import mln_wire "mln:wire"

// derive(Wire)
Exponential_Interpolator :: struct {
	base: f64,
}

// It crosses the wire as its control points.
Cubic_Bezier_Interpolator :: struct {
	bezier:         Unit_Bezier,
	// The control points as given, for serialization. Recomputing them from
	// `bezier`'s polynomial coefficients has rounding errors (0.1 comes back as
	// 0.10000000000000002, 1 as 1.0000000000000002), so the serialized
	// expression might not parse back ("values between 0 and 1") or might
	// parse to another curve.
	control_points: [4]f64,
}

// impl(Wire)
cubic_bezier_interpolator_write :: proc(self: ^Cubic_Bezier_Interpolator, w: ^mln_wire.Writer) {
	mln_wire.array_write(&self.control_points, w)
}

// Reads the control points, failing ("invalid cubic Bézier control points")
// unless `cubic_bezier_interpolator_make_checked` takes them.
// impl(Wire)
cubic_bezier_interpolator_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	Cubic_Bezier_Interpolator {
	points := mln_wire.array_read([4]f64, r) or_return
	interpolator, valid := cubic_bezier_interpolator_make_checked(points[0], points[1], points[2], points[3])
	if !valid {
		mln_wire.reader_fail(r, "invalid cubic Bézier control points")
		return {}, false
	}
	return interpolator, true
}

// Linear curve from `(0, 0)` to `(1, 1)`.
//
// The coefficients are `unit_bezier_make`'s, precomputed:
// `port__expression__interpolator__const_asserts` recomputes them.
CUBIC_BEZIER_INTERPOLATOR_LINEAR :: Cubic_Bezier_Interpolator {
	bezier = Unit_Bezier{cx = 0.0, bx = 3.0, ax = -2.0, cy = 0.0, by = 3.0, ay = -2.0},
	control_points = {0.0, 0.0, 1.0, 1.0},
}

// Symmetric ease-in-out curve `(0.42, 0.0, 0.58, 1.0)`.
//
// The coefficients are `unit_bezier_make`'s, precomputed:
// `port__expression__interpolator__const_asserts` recomputes them.
CUBIC_BEZIER_INTERPOLATOR_EASE_IN_OUT :: Cubic_Bezier_Interpolator {
	bezier = Unit_Bezier{cx = 1.26, bx = -0.78, ax = 0.52, cy = 0.0, by = 3.0, ay = -2.0},
	control_points = {0.42, 0.0, 0.58, 1.0},
}

// The curve through the control points (x1, y1, x2, y2); false unless
// every point is finite and x1 and x2 are within [0, 1].
@(require_results)
cubic_bezier_interpolator_make_checked :: proc(
	x1: f64,
	y1: f64,
	x2: f64,
	y2: f64,
) -> (
	curve: Cubic_Bezier_Interpolator,
	ok: bool,
) {
	if support.is_finite([4]f64{x1, y1, x2, y2}) && 0.0 <= x1 && x1 <= 1.0 && 0.0 <= x2 && x2 <= 1.0 {
		return cubic_bezier_interpolator_make(x1, y1, x2, y2), true
	}
	return {}, false
}

@(private)
@(require_results)
cubic_bezier_interpolator_make :: proc(x1: f64, y1: f64, x2: f64, y2: f64) -> Cubic_Bezier_Interpolator {
	return Cubic_Bezier_Interpolator{bezier = unit_bezier_make(x1, y1, x2, y2), control_points = {x1, y1, x2, y2}}
}

// Evaluates the curve at `x` in `[0, 1]`.
@(require_results)
cubic_bezier_interpolator_solve :: proc(self: ^Cubic_Bezier_Interpolator, x: f64) -> f64 {
	return unit_bezier_solve(&self.bezier, x, 1e-6)
}

@(private)
@(require_results)
cubic_bezier_interpolator_interpolation_factor :: proc(
	self: ^Cubic_Bezier_Interpolator,
	input_levels: Range(f64),
	input: f64,
) -> f64 {
	return unit_bezier_solve(&self.bezier, interpolation_factor(1.0, input_levels, input), 1e-6)
}

// How an `interpolate` expression eases between its stops.
// derive(Wire)
Interpolator :: union #no_nil {
	Exponential_Interpolator,
	Cubic_Bezier_Interpolator,
}

@(private)
@(require_results)
interpolator_interpolation_factor :: proc(self: ^Interpolator, input_levels: Range(f64), input: f64) -> f64 {
	switch &i in self {
	case Exponential_Interpolator:
		return interpolation_factor(i.base, input_levels, input)
	case Cubic_Bezier_Interpolator:
		return cubic_bezier_interpolator_interpolation_factor(&i, input_levels, input)
	}
	return 0
}
