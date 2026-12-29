package mln_third_party_geo_straight_skeleton

// Small 2D vector helpers.

import "core:c/libc"
import "core:math"
import "core:math/linalg"

import "mln:support"

@(private)
V2 :: [2]f64

@(private)
PI :: f64(math.PI)
@(private)
TAU :: f64(math.TAU)

@(private)
norm :: #force_inline proc(a: V2) -> f64 {
	return libc.hypot(a[0], a[1])
}

// Rotate by `ang` radians counter-clockwise.
@(private)
rot :: #force_inline proc(a: V2, ang: f64) -> V2 {
	sin, cos := support.sin_cos(ang)
	return {a[0] * cos - a[1] * sin, a[0] * sin + a[1] * cos}
}

// Angle of `a` in `[0, 2π)`.
@(private)
angle :: #force_inline proc(a: V2) -> f64 {
	t := libc.atan2(a[1], a[0])
	return t + TAU if t < 0.0 else t
}

// Counter-clockwise angle from `a` to `b`, in `[0, 2π)`.
@(private)
ccw_angle :: #force_inline proc(a, b: V2) -> f64 {
	t := libc.atan2(linalg.cross(a, b), linalg.dot(a, b))
	return t + TAU if t < 0.0 else t
}

// Twice the signed area of a ring (positive for counter-clockwise).
@(private)
ring_area2 :: proc(pts: []V2) -> f64 {
	a := 0.0
	for p, i in pts {
		a += linalg.cross(p, pts[(i + 1) % len(pts)])
	}
	return a
}
