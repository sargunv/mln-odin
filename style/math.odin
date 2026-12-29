package mln_style

import "core:math"
import "mln:support"

// Math helpers: angle conversion, clamping, wrapping, and floating-point
// minimum and maximum.
//
// The floating-point minimum and maximum are `fmin`/`fmax` and
// `fminf`/`fmaxf`: a NaN argument loses to a number, and when the two
// compare equal (`-0.0` and `+0.0`) they return the first. Don't use
// Odin's `min`/`max` (or `support.min_num`/`max_num`) where signed zeros
// matter: they leave that choice to the operand order of their own.

// --- Angles ---

// Converts degrees to radians.
@(require_results)
deg2rad :: proc(deg: f64) -> f64 {
	return deg * math.PI / 180.0
}

// Converts degrees to radians (f32).
@(require_results)
deg2radf :: proc(deg: f32) -> f32 {
	return deg * math.PI / 180.0
}

// Converts radians to degrees.
@(require_results)
rad2deg :: proc(rad: f64) -> f64 {
	return rad * 180.0 / math.PI
}

// --- Min and max ---

@(private = "file")
max_of :: proc(a, b: $F) -> F {
	if math.is_nan(a) {
		return b
	}
	if math.is_nan(b) || a >= b {
		return a
	}
	return b
}

@(private = "file")
min_of :: proc(a, b: $F) -> F {
	if math.is_nan(a) {
		return b
	}
	if math.is_nan(b) || a <= b {
		return a
	}
	return b
}

// The maximum: NaN loses; equal operands (±0) return `a`.
@(require_results)
fmax :: proc(a, b: f64) -> f64 {
	return max_of(a, b)
}

// The minimum: NaN loses; equal operands (±0) return `a`.
@(require_results)
fmin :: proc(a, b: f64) -> f64 {
	return min_of(a, b)
}

// The maximum of two f32s: NaN loses; equal operands (±0) return `a`.
@(require_results)
fmaxf :: proc(a, b: f32) -> f32 {
	return max_of(a, b)
}

// The minimum of two f32s: NaN loses; equal operands (±0) return `a`.
@(require_results)
fminf :: proc(a, b: f32) -> f32 {
	return min_of(a, b)
}

// --- Clamp ---
// `fmax(min, fmin(max, value))`: a NaN value clamps to `max` rather than
// propagating.

// Clamp for f64.
@(require_results)
clamp_f64 :: proc(value: f64, min_: f64, max_: f64) -> f64 {
	return fmax(min_, fmin(max_, value))
}

// Clamp for f32.
@(require_results)
clamp_f32 :: proc(value: f32, min_: f32, max_: f32) -> f32 {
	return fmaxf(min_, fminf(max_, value))
}

// --- Wrap ---

// `value` moved by whole periods of `max_ - min_` into `[min_, max_)`. A value
// already there stays exactly as it is, and NaN stays NaN.
@(require_results)
wrap :: proc(value: f64, min_: f64, max_: f64) -> f64 {
	if value >= min_ && value < max_ {
		return value
	}
	wrapped := min_ + support.rem_euclid(value - min_, max_ - min_)
	// A value just under a whole period below `min_` rounds up to `max_`.
	return min_ if wrapped >= max_ else wrapped
}
