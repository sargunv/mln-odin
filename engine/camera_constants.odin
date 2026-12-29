package mln_engine

import "core:math"

// The camera's limits: its pitch, field of view and zoom.

@(private)
PITCH_MIN :: f64(0.0)
@(private)
PITCH_MAX :: f64(math.PI)
// This fov value is somewhat arbitrary. The altitude of the camera used
// to be defined as 1.5 screen heights above the ground, which was an
// arbitrary choice. This is the fov equivalent to that value calculated
// with: `fov = 2 * arctan((height / 2) / (height * 1.5))`
DEFAULT_FOV :: f64(0.643_501_108_793_284_4)
MIN_ZOOM :: f64(0.0)
MAX_ZOOM :: f64(25.5)
