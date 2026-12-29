package mln_style

import "core:time"

// The style spec's constants: the tile size and extent, the bounds of
// longitude and latitude, and the defaults of sources, transitions and
// fonts.

TILE_SIZE_D :: f64(512.0)
TILE_SIZE_I :: u16(512)
// Another name for `TILE_SIZE_D`.
TILE_SIZE :: TILE_SIZE_D

// The maximum extent of a feature that can be safely stored in the buffer.
// In practice, all features are converted to this extent before being added.
//
// Positions are stored as signed 16bit integers.
// One bit is lost for signedness to support features extending past the left
// edge of the tile. One bit is lost because the line vertex buffer used to pack
// 1 bit of other data into the int. This is no longer the case but we're
// reserving this bit anyway. One bit is lost to support features extending past
// the extent on the right edge of the tile. This leaves us with 2^13 = 8192
EXTENT :: i32(8192)

LATITUDE_MAX :: f64(85.051_128_779_806_6)
LONGITUDE_MAX :: f64(180.0)
DEGREES_MAX :: f64(360.0)

// The radius in meters of the sphere that Web Mercator projects, the
// earth's equatorial radius.
EARTH_RADIUS_M :: f64(6_378_137.0)

// The highest zoom level of a source's tiles, unless it says otherwise.
DEFAULT_MAX_ZOOM :: u8(22)

DEFAULT_PREFETCH_ZOOM_DELTA :: u8(4)

DEFAULT_TRANSITION_DURATION :: 300 * time.Millisecond

// The camera's default easing: `unit_bezier_make(0.0, 0.0, 0.25, 1.0)`, as a
// constant.
DEFAULT_TRANSITION_EASE :: Unit_Bezier {
	cx = 0.0,
	bx = 0.75,
	ax = 0.25,
	cy = 0.0,
	by = 3.0,
	ay = -2.0,
}

// The control points of the style's property transitions' default easing:
// slow at both ends and halfway at the middle, within 1% of the style spec's
// cubic ease in and out.
DEFAULT_STYLE_TRANSITION_EASE :: [4]f64{0.65, 0.0, 0.35, 1.0}

// The fonts of `text-font`'s default.
LAST_RESORT_ALPHABETIC_FONT :: "Open Sans Regular"
LAST_RESORT_PAN_UNICODE_FONT :: "Arial Unicode MS Regular"
