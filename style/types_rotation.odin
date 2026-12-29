package mln_style

import "core:math"

// An angle in degrees, wrapped into 0..360.
//
// Build a rotation with `rotation_make`, which wraps `angle`.
// derive(Wire)
Rotation :: struct {
	angle: f64,
}

@(require_results)
rotation_make :: proc(angle: f64) -> Rotation {
	return {angle = wrap(angle, 0.0, ROTATION_PERIOD)}
}

@(private = "file")
ROTATION_PERIOD :: f64(360.0)

// The same as `rotation_make`.
@(require_results)
rotation_from_f64 :: proc(angle: f64) -> Rotation {
	return rotation_make(angle)
}

// Interpolates along the shorter way around the period.
// impl(Interpolate)
@(require_results)
rotation_interpolate :: proc(self, to: Rotation, t: f64) -> Rotation {
	period := ROTATION_PERIOD
	a_angle := math.mod(self.angle, period)
	b_angle := math.mod(to.angle, period)

	if a_angle - b_angle > period * 0.5 {
		return rotation_make(math.mod(a_angle * (1.0 - t) + (b_angle + period) * t, period))
	}

	if a_angle - b_angle < period * -0.5 {
		return rotation_make(math.mod((a_angle + period) * (1.0 - t) + b_angle * t, period))
	}

	return rotation_make(a_angle * (1.0 - t) + b_angle * t)
}
