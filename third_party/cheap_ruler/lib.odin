// Package cheap_ruler has very fast approximations to common geodesic
// measurements, for code that measures things on a city scale. It follows the
// cheap-ruler crate 0.4.0 (ISC), which comes from Mapbox's cheap-ruler
// (JavaScript) and cheap-ruler-cpp, and gives the same bits.
//
// A `Cheap_Ruler` is made for one latitude and one unit (`cheap_ruler_make`). A
// point is `[2]f64{longitude, latitude}`. The WGS84 ellipsoid is used, not the
// Clarke 1866 parameters of the FCC formulas (see cheap-ruler-cpp#13).
package mln_third_party_cheap_ruler

import "core:math"
import "mln:support"

// The operands are typed, so each step rounds to f64. An untyped constant
// expression would round once, at the end, and change FE's last bits.
@(private = "file")
RE :: f64(6378.137) // equatorial radius in km
@(private = "file")
FE :: f64(1.0) / f64(298.257223563) // flattening
@(private = "file")
E2 :: FE * (f64(2.0) - FE)

@(private = "file")
RADS_PER_DEG :: f64(math.PI) / f64(180.0)

// A ruler for the latitude it was made for. Points are `{longitude, latitude}`.
Cheap_Ruler :: struct {
	kx: f64,
	ky: f64,
}

cheap_ruler_make :: proc(latitude: f64, distance_unit: Distance_Unit) -> Cheap_Ruler {
	// Curvature formulas from https://en.wikipedia.org/wiki/Earth_radius#Meridional
	coslat := math.cos(latitude * RADS_PER_DEG)
	w2 := 1 / (1 - E2 * (1 - coslat * coslat))
	w := math.sqrt(w2)

	// multipliers for converting longitude and latitude degrees into distance
	dkx := w * coslat // based on normal radius of curvature
	dky := w * w2 * (1 - E2) // based on meridonal radius of curvature

	mul := distance_unit_conversion_factor_kilometers(distance_unit) * RADS_PER_DEG * RE
	return {kx = mul * dkx, ky = mul * dky}
}

// The square of the approximate distance between two points.
cheap_ruler_square_distance :: proc(r: ^Cheap_Ruler, a, b: [2]f64) -> f64 {
	dx := long_diff(a.x, b.x) * r.kx
	dy := (a.y - b.y) * r.ky
	return dx * dx + dy * dy
}

// The approximate distance between two points, in the ruler's unit.
//
//     cr := cheap_ruler_make(44.7192003, .Meters)
//     dist := cheap_ruler_distance(&cr, {14.8901816, 44.7209699}, {14.8905188, 44.7209699})
//     assert(dist < 38.0)
cheap_ruler_distance :: proc(r: ^Cheap_Ruler, a, b: [2]f64) -> f64 {
	return math.sqrt(cheap_ruler_square_distance(r, a, b))
}

// The shortest distance from `p` to the line segment from `start` to `end`.
cheap_ruler_point_to_segment_distance :: proc(r: ^Cheap_Ruler, p, start, end: [2]f64) -> f64 {
	nearest := start
	dx := long_diff(end.x, start.x) * r.kx
	dy := (end.y - start.y) * r.ky

	if dx != 0 || dy != 0 {
		t := (long_diff(p.x, start.x) * r.kx * dx + (p.y - start.y) * r.ky * dy) / (dx * dx + dy * dy)
		if t > 1 {
			nearest = end
		} else if t > 0 {
			nearest.x += (dx / r.kx) * t
			nearest.y += (dy / r.ky) * t
		}
	}
	return cheap_ruler_distance(r, p, nearest)
}

@(private = "file")
long_diff :: proc(a, b: f64) -> f64 {
	diff := a - b
	return diff - support.round(diff / 360) * 360
}
