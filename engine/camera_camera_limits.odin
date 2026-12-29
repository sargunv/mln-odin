package mln_engine

import "core:math"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Where a map's camera may go: its bounds, constrain mode, zoom, pitch,
// bearing, and globe pan mode.

// The narrowest field of view a camera may take, in radians.
MIN_FIELD_OF_VIEW :: f64(0.1) * f64(math.PI) / f64(180.0)
// The widest field of view a camera may take, in radians.
MAX_FIELD_OF_VIEW :: f64(150.0) * f64(math.PI) / f64(180.0)

// The camera's pitch ceiling in degrees, fixed or interpolated along a
// cubic Bézier curve between two ground zoom levels.
//
// Zoom-dependent limits read the ground zoom: the Web Mercator zoom that
// shows the equator at the scale the camera shows its ground. On Mercator
// that is the zoom, and on the globe the zoom that sets the planet's size.
// A registered projection's world can be far smaller or larger than the
// Earth, so its zoom shifts by the ratio of the Earth's circumference to the
// width of its zoom 0 world in the meters it declares: a view of a few
// hundred meters of a floor plan tilts like a street, whatever its zoom.
//
// `f64` is a constant pitch ceiling at every zoom level. The default is
// `PITCH_LIMIT_DEFAULT`, not the zero value.
Pitch_Limit :: union #no_nil {
	f64,
	Pitch_Limit_Curve,
}

// Holds `low_pitch` at `low_zoom` and below, `high_pitch` at `high_zoom`
// and above, and interpolates between them along `curve`.
Pitch_Limit_Curve :: struct {
	low_zoom:   f64,
	high_zoom:  f64,
	low_pitch:  f64,
	high_pitch: f64,
	curve:      mln_style.Cubic_Bezier_Interpolator,
}

// Default zoom-curved pitch ceiling in degrees: flat (`0°`) at orbital
// zoom (`≤ 3`), rising smoothly along ease-in-out to `60°` by street zoom
// (`≥ 16`).
PITCH_LIMIT_DEFAULT :: Pitch_Limit(
	Pitch_Limit_Curve {
		low_zoom = 3.0,
		high_zoom = 16.0,
		low_pitch = 0.0,
		high_pitch = 60.0,
		curve = mln_style.CUBIC_BEZIER_INTERPOLATOR_EASE_IN_OUT,
	},
)

// Default zoom-curved pitch ceiling scaled to `high_pitch` degrees at
// street zoom (`≥ 16`), keeping `0°` at orbital zoom (`≤ 3`).
@(require_results)
pitch_limit_default_with_max :: proc(high_pitch: f64) -> Pitch_Limit {
	return Pitch_Limit_Curve {
		low_zoom = 3.0,
		high_zoom = 16.0,
		low_pitch = 0.0,
		high_pitch = high_pitch,
		curve = mln_style.CUBIC_BEZIER_INTERPOLATOR_EASE_IN_OUT,
	}
}

// Highest pitch ceiling across all zoom levels.
@(require_results)
pitch_limit_max :: proc(self: Pitch_Limit) -> f64 {
	switch limit in self {
	case f64:
		return limit
	case Pitch_Limit_Curve:
		return limit.high_pitch
	}
	return 0.0
}

// Lowest pitch ceiling across all zoom levels.
@(require_results)
pitch_limit_min :: proc(self: Pitch_Limit) -> f64 {
	switch limit in self {
	case f64:
		return limit
	case Pitch_Limit_Curve:
		return limit.low_pitch
	}
	return 0.0
}

// The pitch ceiling in degrees at `ground_zoom`.
@(require_results)
pitch_limit_at :: proc(self: Pitch_Limit, ground_zoom: f64) -> f64 {
	switch limit in self {
	case f64:
		return limit
	case Pitch_Limit_Curve:
		if !support.is_finite(ground_zoom) || ground_zoom >= limit.high_zoom {
			return limit.high_pitch
		}
		if ground_zoom <= limit.low_zoom {
			return limit.low_pitch
		}
		span := limit.high_zoom - limit.low_zoom
		if span <= 0.0 || !support.is_finite(span) {
			return limit.high_pitch
		}
		t := support.clamp_nan((ground_zoom - limit.low_zoom) / span, 0.0, 1.0)
		curve := limit.curve
		s := support.clamp_nan(mln_style.cubic_bezier_interpolator_solve(&curve, t), 0.0, 1.0)
		return limit.low_pitch + (limit.high_pitch - limit.low_pitch) * s
	}
	return 0.0
}

// Validates that all zoom and pitch values are finite and ordered
// (`low_zoom < high_zoom` and `low_pitch <= high_pitch` for curves). nil is
// success; the error lives in temp memory.
@(private, require_results)
pitch_limit_validate :: proc(self: Pitch_Limit) -> mln_style.Error {
	switch limit in self {
	case f64:
		if !support.is_finite(limit) {
			return mln_style.error_invalid_argument("camera max_pitch must be finite")
		}
	case Pitch_Limit_Curve:
		if !support.is_finite([4]f64{limit.low_zoom, limit.high_zoom, limit.low_pitch, limit.high_pitch}) {
			return mln_style.error_invalid_argument("camera max_pitch curve values must be finite")
		}
		if limit.low_zoom >= limit.high_zoom {
			return mln_style.error_invalid_argument("camera max_pitch curve low_zoom must be less than high_zoom")
		}
		if limit.low_pitch > limit.high_pitch {
			return mln_style.error_invalid_argument("camera max_pitch curve low_pitch must be at most high_pitch")
		}
	}
	return nil
}

// How a map constrains camera bearing, in degrees clockwise from north.
//
// The default is `BEARING_LIMIT_DEFAULT`, not the zero value.
Bearing_Limit :: union #no_nil {
	Bearing_Limit_Free,
	Bearing_Limit_Locked,
	Bearing_Limit_Locked_Below,
}

// Bearing is unconstrained at every zoom level.
Bearing_Limit_Free :: struct {}

// Bearing is locked to `bearing` degrees at every zoom level.
Bearing_Limit_Locked :: struct {
	bearing: f64,
}

// Bearing is free at high zoom and locks to `bearing` degrees below
// `min_zoom`, a ground zoom as `Pitch_Limit` defines it.
Bearing_Limit_Locked_Below :: struct {
	min_zoom: f64,
	bearing:  f64,
}

// Default ground zoom threshold below which bearing locks to north.
BEARING_LIMIT_DEFAULT_LOCKED_BELOW_ZOOM :: f64(5.5)

// Always locked to north (`0°`).
BEARING_LIMIT_NORTH_UP :: Bearing_Limit(Bearing_Limit_Locked{bearing = 0.0})

// Default bearing limit: free at high zoom, north-up below zoom `5.5`.
BEARING_LIMIT_DEFAULT :: Bearing_Limit(
	Bearing_Limit_Locked_Below{min_zoom = BEARING_LIMIT_DEFAULT_LOCKED_BELOW_ZOOM, bearing = 0.0},
)

// Normalizes a finite bearing in degrees into `(-180, 180]`, canonicalizing
// `-0.0` to `0.0`.
@(private = "file")
bearing_limit_normalize_bearing :: proc(bearing: f64) -> f64 {
	wrapped := mln_style.wrap(bearing, -180.0, 180.0)
	return 0.0 if wrapped == 0.0 else wrapped
}

// Validates that zoom and bearing parameters are finite, normalizing the
// bearing into `(-180, 180]`. The error lives in temp memory.
@(private, require_results)
bearing_limit_validated :: proc(self: Bearing_Limit) -> (limit: Bearing_Limit, err: mln_style.Error) {
	switch bearing_limit in self {
	case Bearing_Limit_Free:
		return bearing_limit, nil
	case Bearing_Limit_Locked:
		if !support.is_finite(bearing_limit.bearing) {
			return {}, mln_style.error_invalid_argument("camera bearing limit must be finite")
		}
		return Bearing_Limit_Locked{bearing = bearing_limit_normalize_bearing(bearing_limit.bearing)}, nil
	case Bearing_Limit_Locked_Below:
		if !support.is_finite(bearing_limit.min_zoom) || !support.is_finite(bearing_limit.bearing) {
			return {}, mln_style.error_invalid_argument("camera bearing limit must be finite")
		}
		bearing := bearing_limit_normalize_bearing(bearing_limit.bearing)
		return Bearing_Limit_Locked_Below{min_zoom = bearing_limit.min_zoom, bearing = bearing}, nil
	}
	return {}, nil
}

// The locked bearing in degrees at `ground_zoom`, or none when
// bearing is free there.
@(require_results)
bearing_limit_locked_bearing_at :: proc(self: Bearing_Limit, ground_zoom: f64) -> (degrees: f64, ok: bool) {
	switch limit in self {
	case Bearing_Limit_Free:
	case Bearing_Limit_Locked:
		return limit.bearing, true
	case Bearing_Limit_Locked_Below:
		if support.is_finite(ground_zoom) && ground_zoom < limit.min_zoom {
			return limit.bearing, true
		}
	}
	return 0, false
}

// The locked bearing in clockwise radians at `ground_zoom`, or none
// when bearing is free there.
@(private, require_results)
bearing_limit_locked_bearing_rad_at :: proc(
	self: Bearing_Limit,
	ground_zoom: Ground_Zoom,
) -> (
	radians: f64,
	ok: bool,
) {
	bearing := bearing_limit_locked_bearing_at(self, f64(ground_zoom)) or_return
	return mln_style.deg2rad(bearing), true
}

// Target bearing when locked, if this limit ever locks bearing.
@(require_results)
bearing_limit_locked_bearing :: proc(self: Bearing_Limit) -> (degrees: f64, ok: bool) {
	switch limit in self {
	case Bearing_Limit_Free:
	case Bearing_Limit_Locked:
		return limit.bearing, true
	case Bearing_Limit_Locked_Below:
		return limit.bearing, true
	}
	return 0, false
}

// Elastic rubber-band and spring-back parameters for a single camera axis.
//
// Setting `max_overscroll` to `0.0` disables elasticity on that axis so
// interactive gestures stop hard at the resting limit.
Axis_Elasticity :: struct {
	// Asymptotic maximum overscroll past a resting limit: zoom levels for
	// zoom, degrees for pitch and bearing.
	max_overscroll: f64,
	// Initial rubber-band slope at the resting limit, in `(0.0, 1.0]`.
	// Lower values feel stiffer.
	resistance:     f64,
	// Natural period of the return spring.
	response:       time.Duration,
	// Damping ratio of the return spring (`1.0` = critically damped,
	// `< 1.0` = underdamped/bouncy, `> 1.0` = overdamped).
	damping_ratio:  f64,
}

// Disabled elasticity: gestures stop hard at the resting limit.
AXIS_ELASTICITY_NONE :: Axis_Elasticity {
	resistance    = 0.55,
	response      = SPRING_DEFAULT.response,
	damping_ratio = SPRING_DEFAULT.damping_ratio,
}

// Default zoom elasticity (`±0.75` zoom levels, `0.55` resistance,
// critically damped 320 ms spring).
AXIS_ELASTICITY_DEFAULT_ZOOM :: Axis_Elasticity {
	max_overscroll = 0.75,
	resistance     = 0.55,
	response       = SPRING_DEFAULT.response,
	damping_ratio  = SPRING_DEFAULT.damping_ratio,
}

// Default pitch elasticity in degrees (`12°`, `0.50` resistance,
// critically damped 320 ms spring).
AXIS_ELASTICITY_DEFAULT_PITCH :: Axis_Elasticity {
	max_overscroll = 12.0,
	resistance     = 0.50,
	response       = SPRING_DEFAULT.response,
	damping_ratio  = SPRING_DEFAULT.damping_ratio,
}

// Default locked-bearing elasticity in degrees (`15°`, `0.45` resistance,
// critically damped 320 ms spring).
AXIS_ELASTICITY_DEFAULT_BEARING :: Axis_Elasticity {
	max_overscroll = 15.0,
	resistance     = 0.45,
	response       = SPRING_DEFAULT.response,
	damping_ratio  = SPRING_DEFAULT.damping_ratio,
}

// Default 2D pan/bounds elasticity in logical pixels (`120 px`, `0.55`
// resistance, critically damped 320 ms spring).
AXIS_ELASTICITY_DEFAULT_PAN :: Axis_Elasticity {
	max_overscroll = 120.0,
	resistance     = 0.55,
	response       = SPRING_DEFAULT.response,
	damping_ratio  = SPRING_DEFAULT.damping_ratio,
}

// Whether rubber-band overscroll is active on this axis.
@(require_results)
axis_elasticity_is_enabled :: proc(self: Axis_Elasticity) -> bool {
	return self.max_overscroll > 0.0 && self.resistance > 0.0
}

// Return spring parameters for this axis.
@(require_results)
axis_elasticity_spring :: proc(self: Axis_Elasticity) -> Spring {
	return Spring{response = self.response, damping_ratio = self.damping_ratio}
}

// `max_overscroll` converted from degrees to radians (for pitch and
// bearing).
@(private, require_results)
axis_elasticity_max_overscroll_rad :: proc(self: Axis_Elasticity) -> f64 {
	return mln_style.deg2rad(self.max_overscroll)
}

// nil is success; the error lives in temp memory.
@(private, require_results)
axis_elasticity_validate :: proc(self: Axis_Elasticity) -> mln_style.Error {
	if !support.is_finite(self.max_overscroll) || self.max_overscroll < 0.0 {
		return mln_style.error_invalid_argument("elasticity max_overscroll must be finite and non-negative")
	}
	if !support.is_finite(self.resistance) || self.resistance < 0.0 || self.resistance > 1.0 {
		return mln_style.error_invalid_argument("elasticity resistance must be finite and in [0, 1]")
	}
	if !support.is_finite(self.damping_ratio) || self.damping_ratio < 0.0 {
		return mln_style.error_invalid_argument("elasticity damping_ratio must be finite and non-negative")
	}
	if self.max_overscroll > 0.0 {
		if self.resistance == 0.0 {
			return mln_style.error_invalid_argument(
				"elasticity resistance must be positive when max_overscroll is positive",
			)
		}
		spring_validate(axis_elasticity_spring(self)) or_return
	}
	return nil
}

// Interactive rubber-band and spring-back configuration for zoom, pitch,
// locked bearing, and 2D pan/bounds limits (zoom in zoom levels; pitch and
// bearing in degrees; pan in logical pixels).
//
// The default is `CAMERA_ELASTICITY_DEFAULT`, not the zero value.
Camera_Elasticity :: struct {
	zoom:    Axis_Elasticity,
	pitch:   Axis_Elasticity,
	bearing: Axis_Elasticity,
	pan:     Axis_Elasticity,
}

// Elasticity disabled on all axes.
CAMERA_ELASTICITY_NONE :: Camera_Elasticity {
	zoom    = AXIS_ELASTICITY_NONE,
	pitch   = AXIS_ELASTICITY_NONE,
	bearing = AXIS_ELASTICITY_NONE,
	pan     = AXIS_ELASTICITY_NONE,
}

// Default elasticity.
CAMERA_ELASTICITY_DEFAULT :: Camera_Elasticity {
	zoom    = AXIS_ELASTICITY_DEFAULT_ZOOM,
	pitch   = AXIS_ELASTICITY_DEFAULT_PITCH,
	bearing = AXIS_ELASTICITY_DEFAULT_BEARING,
	pan     = AXIS_ELASTICITY_DEFAULT_PAN,
}

// Whether any axis has elasticity enabled.
@(require_results)
camera_elasticity_is_enabled :: proc(self: Camera_Elasticity) -> bool {
	return(
		axis_elasticity_is_enabled(self.zoom) ||
		axis_elasticity_is_enabled(self.pitch) ||
		axis_elasticity_is_enabled(self.bearing) ||
		axis_elasticity_is_enabled(self.pan) \
	)
}

// nil is success; the error lives in temp memory.
@(private, require_results)
camera_elasticity_validate :: proc(self: Camera_Elasticity) -> mln_style.Error {
	axis_elasticity_validate(self.zoom) or_return
	axis_elasticity_validate(self.pitch) or_return
	axis_elasticity_validate(self.bearing) or_return
	axis_elasticity_validate(self.pan) or_return
	return nil
}

// The limits a map's camera rests within.
//
// The default is `camera_limits_default`, not the zero value. Compare with
// `camera_limits_equal`.
Camera_Limits :: struct {
	// The area the center stays within, or nil when no area limits it.
	bounds:         Maybe(mln_style.Lat_Lng_Bounds),
	// How the map constrains the camera to the world or `bounds`.
	constrain_mode: Constrain_Mode,
	// Minimum apparent zoom. On the globe this limits the planet's size
	// on screen, so the center's Mercator zoom can be lower near a pole.
	min_zoom:       f64,
	// Maximum Mercator zoom at the center, also on the globe.
	max_zoom:       f64,
	// The least pitch, in degrees.
	min_pitch:      f64,
	// The pitch ceiling, in degrees (fixed, or curved by ground zoom).
	max_pitch:      Pitch_Limit,
	// Bearing constraint (in degrees).
	bearing:        Bearing_Limit,
	// How pan, fling, and anchored zoom move the camera on a globe.
	globe_pan_mode: Globe_Pan_Mode,
	// Interactive rubber-band and spring-back parameters (zoom levels, degrees).
	elasticity:     Camera_Elasticity,
}

// NaNs differ, and bounds compare by `mln_style.lat_lng_bounds_equal`.
@(require_results)
camera_limits_equal :: proc(a, b: ^Camera_Limits) -> bool {
	// Copies, so that a NaN differs from itself also where `a` is `b`.
	x, y := a^, b^
	x_bounds, x_bounded := &x.bounds.?
	y_bounds, y_bounded := &y.bounds.?
	return(
		x_bounded == y_bounded &&
		(!x_bounded || mln_style.lat_lng_bounds_equal(x_bounds, y_bounds)) &&
		x.constrain_mode == y.constrain_mode &&
		x.min_zoom == y.min_zoom &&
		x.max_zoom == y.max_zoom &&
		x.min_pitch == y.min_pitch &&
		x.max_pitch == y.max_pitch &&
		x.bearing == y.bearing &&
		x.globe_pan_mode == y.globe_pan_mode &&
		x.elasticity == y.elasticity \
	)
}

@(require_results)
camera_limits_default :: proc() -> Camera_Limits {
	return Camera_Limits {
		constrain_mode = .Height_Only,
		min_zoom = MIN_ZOOM,
		max_zoom = f64(mln_style.DEFAULT_MAX_ZOOM),
		min_pitch = mln_style.rad2deg(PITCH_MIN),
		max_pitch = PITCH_LIMIT_DEFAULT,
		bearing = BEARING_LIMIT_DEFAULT,
		globe_pan_mode = .Turntable,
		elasticity = CAMERA_ELASTICITY_DEFAULT,
	}
}

// The widest limits that any map allows (no spatial bounds, no constrain
// mode, full zoom and pitch range, free bearing, no elasticity).
@(private, require_results)
camera_limits_widest :: proc() -> Camera_Limits {
	return Camera_Limits {
		constrain_mode = .None,
		min_zoom = MIN_ZOOM,
		max_zoom = MAX_ZOOM,
		min_pitch = mln_style.rad2deg(PITCH_MIN),
		max_pitch = mln_style.rad2deg(PITCH_MAX),
		bearing = Bearing_Limit_Free{},
		globe_pan_mode = .Turntable,
		elasticity = CAMERA_ELASTICITY_NONE,
	}
}

// Fixed-limit defaults (`max_pitch: 60°`, `bearing: Bearing_Limit_Free`,
// `elasticity: CAMERA_ELASTICITY_NONE`), for callers or tests that want
// unconstrained pitch/bearing and hard-wall behavior.
@(require_results)
camera_limits_fixed :: proc() -> Camera_Limits {
	limits := camera_limits_default()
	limits.max_pitch = pitch_limit_max(PITCH_LIMIT_DEFAULT)
	limits.bearing = Bearing_Limit_Free{}
	limits.elasticity = CAMERA_ELASTICITY_NONE
	return limits
}

// The resting maximum pitch at `ground_zoom`, in degrees (never below
// `min_pitch`).
@(require_results)
camera_limits_max_pitch_at :: proc(self: ^Camera_Limits, ground_zoom: f64) -> f64 {
	return support.max_num(pitch_limit_at(self.max_pitch, ground_zoom), self.min_pitch)
}

@(private)
camera_limits_min_pitch_rad :: proc(self: ^Camera_Limits) -> f64 {
	return mln_style.deg2rad(self.min_pitch)
}

@(private)
camera_limits_max_pitch_rad :: proc(self: ^Camera_Limits) -> f64 {
	return mln_style.deg2rad(pitch_limit_max(self.max_pitch))
}

@(private)
camera_limits_max_pitch_rad_at :: proc(self: ^Camera_Limits, ground_zoom: Ground_Zoom) -> f64 {
	return mln_style.deg2rad(camera_limits_max_pitch_at(self, f64(ground_zoom)))
}

// These limits with each zoom and pitch clamped to the range that any
// map allows, or an error for limits that leave the camera nowhere to go:
// a number that isn't finite, a minimum above its maximum, an invalid
// pitch curve, bearing limit, elasticity config, or invalid bounds.
// Infinite bounds become nil. The error lives in temp memory.
@(private, require_results)
camera_limits_validated :: proc(self: Camera_Limits) -> (limits: Camera_Limits, err: mln_style.Error) {
	if !support.is_finite([3]f64{self.min_zoom, self.max_zoom, self.min_pitch}) {
		return {}, mln_style.error_invalid_argument("camera limits must be finite")
	}
	pitch_limit_validate(self.max_pitch) or_return
	bearing := bearing_limit_validated(self.bearing) or_return
	camera_elasticity_validate(self.elasticity) or_return
	bounds, bounded := self.bounds.?
	if bounded && !mln_style.lat_lng_bounds_valid(&bounds) {
		return {}, mln_style.error_invalid_argument("camera bounds are invalid")
	}
	if self.min_zoom > self.max_zoom {
		return {}, mln_style.error_invalid_argument("the minimum zoom must be at most the maximum zoom")
	}
	if self.min_pitch > pitch_limit_max(self.max_pitch) {
		return {}, mln_style.error_invalid_argument("the minimum pitch must be at most the maximum pitch")
	}
	clamp_pitch :: proc(pitch: f64) -> f64 {
		return support.clamp_nan(pitch, mln_style.rad2deg(PITCH_MIN), mln_style.rad2deg(PITCH_MAX))
	}
	max_pitch := self.max_pitch
	switch &limit in max_pitch {
	case f64:
		limit = clamp_pitch(limit)
	case Pitch_Limit_Curve:
		limit.low_pitch = clamp_pitch(limit.low_pitch)
		limit.high_pitch = clamp_pitch(limit.high_pitch)
	}
	limits = Camera_Limits {
		constrain_mode = self.constrain_mode,
		min_zoom       = support.clamp_nan(self.min_zoom, MIN_ZOOM, MAX_ZOOM),
		max_zoom       = support.clamp_nan(self.max_zoom, MIN_ZOOM, MAX_ZOOM),
		min_pitch      = clamp_pitch(self.min_pitch),
		max_pitch      = max_pitch,
		bearing        = bearing,
		globe_pan_mode = self.globe_pan_mode,
		elasticity     = self.elasticity,
	}
	infinite := mln_style.LAT_LNG_BOUNDS_INFINITE
	if bounded && !mln_style.lat_lng_bounds_equal(&bounds, &infinite) {
		limits.bounds = bounds
	}
	return limits, nil
}
