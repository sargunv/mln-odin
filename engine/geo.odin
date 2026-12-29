package mln_engine

import mln_style "mln:style"
import "mln:support"

// The map's geometry: the camera's screen coordinates, edge insets, focus and
// orientation; the camera's frustum and the bounding volumes it culls
// (geo_bounding_volumes.odin); intersection tests and point math. How lng/lat
// maps to the world square is `mln_style.World_Mapping`.

// Logical pixels from the top left of the view, with x right and y down.
Screen_Coordinate :: [2]f64

// Logical pixel width of tile `0/0/0`'s world square at `scale` (`2^zoom`).
@(private, require_results)
world_size :: proc(scale: f64) -> f64 {
	return scale * mln_style.TILE_SIZE_D
}

// The screen direction that north points to when the bearing is 0. In a
// registered projection, the direction that its y axis points to.
// derive(Debug)
North_Orientation :: enum {
	Upwards,
	Rightwards,
	Downwards,
	Leftwards,
}

// The distance on each side between a rectangle and a rectangle within.
//
// Any values are allowed; the users of insets say which they accept.
Edge_Insets :: struct {
	// Number of pixels inset from the top edge.
	top:    f64,
	// Number of pixels inset from the left edge.
	left:   f64,
	// Number of pixels inset from the bottom edge.
	bottom: f64,
	// Number of pixels inset from the right edge.
	right:  f64,
}

// Whether every inset is finite and at least 0, as the viewport's
// padding and frustum offset must be.
@(private, require_results)
edge_insets_is_valid :: proc(self: ^Edge_Insets) -> bool {
	for value in ([?]f64{self.top, self.left, self.bottom, self.right}) {
		if !support.is_finite(value) || value < 0.0 {
			return false
		}
	}
	return true
}

edge_insets_add_assign :: proc(self: ^Edge_Insets, o: Edge_Insets) {
	self.top += o.top
	self.left += o.left
	self.bottom += o.bottom
	self.right += o.right
}

@(require_results)
edge_insets_add :: proc(self: Edge_Insets, o: Edge_Insets) -> Edge_Insets {
	self := self
	edge_insets_add_assign(&self, o)
	return self
}

// A point in the visible area, the view less the viewport's padding, as a
// fraction of its size: `x` from its left edge (0) to its right (1), and `y`
// from its top (0) to its bottom (1). The default is its middle,
// (0.5, 0.5): `FOCUS_DEFAULT`, not the zero value.
//
// A valid focus is finite and within 0 to 1 on both axes.
Focus :: struct {
	x: f64,
	y: f64,
}

// Whether both fractions are within 0 to 1, which NaN isn't.
@(require_results)
focus_is_valid :: proc(self: Focus) -> bool {
	return 0.0 <= self.x && self.x <= 1.0 && 0.0 <= self.y && self.y <= 1.0
}

// The middle of the visible area.
FOCUS_DEFAULT :: Focus {
	x = 0.5,
	y = 0.5,
}
