package mln_engine

// We can choose to constrain the map both horizontally or vertically, only
// vertically e.g. while panning, or screen to the specified bounds.
//
// The default is `.Height_Only`, not the zero value.
Constrain_Mode :: enum u32 {
	None,
	Height_Only,
	Width_And_Height,
	Screen,
}

// How pan, fling, and anchored zoom gestures move the camera on a globe.
Globe_Pan_Mode :: enum u32 {
	// Holds the camera's bearing fixed while panning and zooming, stopping at
	// the poles.
	Turntable = 0,
	// Turns the planet freely in 3D like a trackball: drags and anchored zooms
	// turn the bearing with the planet and can carry the camera over a pole.
	// Falls back to `.Turntable` when the map's `Bearing_Limit` locks the
	// bearing at the current zoom.
	Trackball = 1,
}
