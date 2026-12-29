package mln_engine

import "mln:support"

// How the camera projects the 3D scene onto the screen.
Camera_Projection :: union #no_nil {
	Camera_Projection_Perspective,
	Camera_Projection_Oblique,
}

// Standard perspective projection: farther geometry shrinks toward a
// vanishing point according to `Camera.fov`.
Camera_Projection_Perspective :: struct {}

// Oblique parallel height projection: height does not participate in the
// perspective divide and instead shifts points by `height_offset` screen
// pixels per pixel of height at the camera's center, with x right and y
// down (so `{0.0, -1.0}` draws heights straight up). Applies to the
// planar part of the view; spherical globe rendering always uses
// perspective.
Camera_Projection_Oblique :: struct {
	height_offset: [2]f64,
}

// Oblique projection with height offset `(x, y)` screen pixels per pixel
// of height at camera center (x right, y down).
@(require_results)
camera_projection_oblique :: proc(x, y: f64) -> Camera_Projection {
	return Camera_Projection_Oblique{height_offset = {x, y}}
}

// Whether this projection uses oblique parallel height extrusion.
@(require_results)
camera_projection_is_oblique :: proc(self: Camera_Projection) -> bool {
	_, oblique := self.(Camera_Projection_Oblique)
	return oblique
}

// Whether every numeric parameter of this projection is finite.
@(require_results)
camera_projection_is_finite :: proc(self: Camera_Projection) -> bool {
	switch projection in self {
	case Camera_Projection_Perspective:
		return true
	case Camera_Projection_Oblique:
		return support.is_finite(projection.height_offset)
	}
	return false
}
