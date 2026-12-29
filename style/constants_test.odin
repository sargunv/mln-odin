#+test
#+private file
package mln_style

import "core:testing"
import "mln:support/testkit"

// `DEFAULT_TRANSITION_EASE` has the coefficients that `unit_bezier_make`
// computes.
@(test)
port__constants__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, unit_bezier_make(0.0, 0.0, 0.25, 1.0), DEFAULT_TRANSITION_EASE)
}

@(test)
port__constants__are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, TILE_SIZE == 512.0 && TILE_SIZE_D == 512.0 && TILE_SIZE_I == 512 && EXTENT == 8192)
	testing.expect_value(t, transmute(u64)LATITUDE_MAX, 0x40554345b1a549d7)
	testing.expect(t, LONGITUDE_MAX == 180.0 && DEGREES_MAX == 360.0 && EARTH_RADIUS_M == 6378137.0)
	testing.expect(t, DEFAULT_MAX_ZOOM == 22 && DEFAULT_PREFETCH_ZOOM_DELTA == 4)
	testing.expect_value(t, DEFAULT_TRANSITION_DURATION, 300_000_000)
	testing.expect_value(t, DEFAULT_STYLE_TRANSITION_EASE, [4]f64{0.65, 0.0, 0.35, 1.0})
	testing.expect_value(t, LAST_RESORT_ALPHABETIC_FONT, "Open Sans Regular")
	testing.expect_value(t, LAST_RESORT_PAN_UNICODE_FONT, "Arial Unicode MS Regular")
}
