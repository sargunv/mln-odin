package mln_style

import "mln:support"

// A spherical position (radial, azimuthal, polar) with its cached cartesian
// form. Two are equal when both forms are: an interpolated position has
// only the cartesian one.
//
// Build a position with `position_make` and read it through
// `position_cartesian` and `position_spherical`.
// derive(Wire)
Position :: struct {
	radial:    f32,
	azimuthal: f32,
	polar:     f32,
	x:         f32,
	y:         f32,
	z:         f32,
}

@(require_results)
position_make :: proc(position: [3]f32) -> Position {
	p := Position {
		radial    = position[0],
		azimuthal = position[1],
		polar     = position[2],
	}
	position_calculate_cartesian(&p)
	return p
}

@(require_results)
position_cartesian :: proc(self: Position) -> [3]f32 {
	return {self.x, self.y, self.z}
}

@(require_results)
position_spherical :: proc(self: Position) -> [3]f32 {
	return {self.radial, self.azimuthal, self.polar}
}

// Utility function to be used only during interpolation; this leaves
// spherical coordinates undefined.
@(private)
position_set_cartesian :: proc(self: ^Position, position: [3]f32) {
	self.x = position[0]
	self.y = position[1]
	self.z = position[2]
}

@(private = "file")
position_calculate_cartesian :: proc(self: ^Position) {
	// We abstract "north"/"up" (compass-wise) to be 0° when really this is
	// 90° (π/2): we correct for that here
	a := deg2radf(self.azimuthal + 90.0)
	p := deg2radf(self.polar)

	// Taken together: the sine and the cosine alone can differ in the last bit.
	sin_a, cos_a := support.sin_cos(a)
	sin_p, cos_p := support.sin_cos(p)

	self.x = self.radial * cos_a * sin_p
	self.y = self.radial * sin_a * sin_p
	self.z = self.radial * cos_p
}

// Interpolates the cartesian coordinates.
// impl(Interpolate)
@(require_results)
position_interpolate :: proc(self, to: Position, t: f64) -> Position {
	pos: Position
	position_set_cartesian(&pos, array_interpolate(position_cartesian(self), position_cartesian(to), t))
	return pos
}
