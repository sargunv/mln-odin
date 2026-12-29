package mln_engine

import "core:math"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// The `PAN`, `ZOOM`, `BEARING` and `PITCH` constants are each part's default,
// so that every host and map start from the same glide.

// A unit cubic Bézier, from (0, 0) to (1, 1), with these control points.
//
// The default is `MOMENTUM_EASING_DEFAULT`, not the zero value.
Momentum_Easing :: struct {
	x1: f64,
	y1: f64,
	x2: f64,
	y2: f64,
}

// The curve that camera animations ease along by default.
MOMENTUM_EASING_DEFAULT :: Momentum_Easing {
	x1 = 0.0,
	y1 = 0.0,
	x2 = 0.25,
	y2 = 1.0,
}
// The curve that Android's scroll fling follows.
@(private)
MOMENTUM_EASING_ANDROID_FLING :: Momentum_Easing {
	x1 = 0.175,
	y1 = 0.5,
	x2 = 0.35,
	y2 = 1.0,
}

// How a glide unfolds from its release speed.
Momentum_Decay_Model :: union #no_nil {
	Momentum_Decay_Model_Friction,
	Momentum_Decay_Model_Curve,
}

// The speed halves every `half_life`, until it drops to `stop_speed`.
// `UIScrollView`'s normal deceleration is a half-life of 346 ms, and its
// fast deceleration 69 ms.
Momentum_Decay_Model_Friction :: struct {
	half_life:  time.Duration,
	stop_speed: f64,
}

// The glide lasts `duration` × (speed / `reference_speed`)^`exponent`
// and follows `easing`, starting at the release speed: it covers the
// speed × its duration ÷ the curve's starting slope, `y1` / `x1`.
// `exponent` is above -1, so a faster release glides farther.
// `MOMENTUM_DECAY_ANDROID_FLING` is Android's `OverScroller`.
Momentum_Decay_Model_Curve :: struct {
	reference_speed: f64,
	duration:        time.Duration,
	exponent:        f64,
	easing:          Momentum_Easing,
}

// How one part of a release glides, in the part's unit: logical pixels for
// pan, zoom levels for zoom, and degrees for bearing and pitch, with speeds
// per second.
//
// Each part has a default (`MOMENTUM_DECAY_PAN`, `_ZOOM`, `_BEARING` and
// `_PITCH`), whose copy a host changes.
//
// The default is `MOMENTUM_DECAY_DEFAULT`, not the zero value.
Momentum_Decay :: struct {
	model:        Momentum_Decay_Model,
	// A slower release doesn't glide.
	min_speed:    f64,
	// A faster release counts as this speed.
	max_speed:    f64,
	// The farthest the part glides. A release that would glide farther
	// counts as the speed that glides this far.
	max_distance: f64,
}

// Friction with a 140 ms half-life, stopping at 1 unit per second, with
// no limits.
MOMENTUM_DECAY_DEFAULT :: Momentum_Decay {
	model = Momentum_Decay_Model_Friction{half_life = 140 * time.Millisecond, stop_speed = 1.0},
	max_speed = math.INF_F64,
	max_distance = math.INF_F64,
}
// Stops at 10 px/s, needs a release of at least 200 px/s, and counts one
// faster than 10 000 px/s as 10 000.
MOMENTUM_DECAY_PAN :: Momentum_Decay {
	model = Momentum_Decay_Model_Friction{half_life = 140 * time.Millisecond, stop_speed = 10.0},
	min_speed = 200.0,
	max_speed = 10_000.0,
	max_distance = MOMENTUM_DECAY_DEFAULT.max_distance,
}
// Stops at 0.01 levels/s and glides at most 2.5 levels.
MOMENTUM_DECAY_ZOOM :: Momentum_Decay {
	model = Momentum_Decay_Model_Friction{half_life = 140 * time.Millisecond, stop_speed = 0.01},
	min_speed = MOMENTUM_DECAY_DEFAULT.min_speed,
	max_speed = MOMENTUM_DECAY_DEFAULT.max_speed,
	max_distance = 2.5,
}
// Stops at 1°/s and needs at least 60°/s.
MOMENTUM_DECAY_BEARING :: Momentum_Decay {
	model        = MOMENTUM_DECAY_DEFAULT.model,
	min_speed    = 60.0,
	max_speed    = MOMENTUM_DECAY_DEFAULT.max_speed,
	max_distance = MOMENTUM_DECAY_DEFAULT.max_distance,
}
// Stops at 1°/s and needs at least 5°/s.
MOMENTUM_DECAY_PITCH :: Momentum_Decay {
	model        = MOMENTUM_DECAY_DEFAULT.model,
	min_speed    = 5.0,
	max_speed    = MOMENTUM_DECAY_DEFAULT.max_speed,
	max_distance = MOMENTUM_DECAY_DEFAULT.max_distance,
}
// Android's scroll fling, in its density-independent pixels, which are
// logical pixels: its `OverScroller` glides a 1000 dp/s fling about
// 194 dp over 555 ms, longer as `speed^0.736`. It needs Android's
// minimum fling of 50 dp/s and caps it at Android's maximum, 8000.
MOMENTUM_DECAY_ANDROID_FLING :: Momentum_Decay {
	model = Momentum_Decay_Model_Curve {
		reference_speed = 1000.0,
		duration = 555_182 * time.Microsecond,
		exponent = 0.736_267_6,
		easing = MOMENTUM_EASING_ANDROID_FLING,
	},
	min_speed = 50.0,
	max_speed = 8000.0,
	max_distance = math.INF_F64,
}

// Checks that every number is in range: speeds, distances and durations
// positive (`min_speed` may be 0, and the maximums infinite), and a
// curve's control points within [0, 1] with a rising start. nil is success;
// the error lives in temp memory.
@(require_results)
momentum_decay_validate :: proc(self: ^Momentum_Decay) -> mln_style.Error {
	positive :: proc(value: f64) -> bool {
		return support.is_finite(value) && value > 0.0
	}
	limits :=
		support.is_finite(self.min_speed) && self.min_speed >= 0.0 && self.max_speed > 0.0 && self.max_distance > 0.0
	model: bool
	switch decay in self.model {
	case Momentum_Decay_Model_Friction:
		model = decay.half_life > 0 && positive(decay.stop_speed)
	case Momentum_Decay_Model_Curve:
		easing := decay.easing
		model =
			positive(decay.reference_speed) &&
			decay.duration > 0 &&
			support.is_finite(decay.exponent) &&
			decay.exponent > -1.0
		for value in ([4]f64{easing.x1, easing.y1, easing.x2, easing.y2}) {
			model &&= value >= 0.0 && value <= 1.0
		}
		model &&= easing.x1 > 0.0 && easing.y1 > 0.0
	}
	if !limits || !model {
		return mln_style.error_invalid_argument(
			"a momentum decay needs positive speeds, distances and durations, a minimum speed that isn't negative, and a curve within [0, 1] that starts rising",
		)
	}
	return nil
}

// Per-axis glide decay rules owned by the map's camera.
//
// The default is `CAMERA_MOMENTUM_DEFAULT`, not the zero value
// (`CAMERA_MOMENTUM_NONE`).
Camera_Momentum :: struct {
	pan:     Maybe(Momentum_Decay),
	zoom:    Maybe(Momentum_Decay),
	bearing: Maybe(Momentum_Decay),
	pitch:   Maybe(Momentum_Decay),
}

// Default friction glides on every axis.
CAMERA_MOMENTUM_DEFAULT :: Camera_Momentum {
	pan     = MOMENTUM_DECAY_PAN,
	zoom    = MOMENTUM_DECAY_ZOOM,
	bearing = MOMENTUM_DECAY_BEARING,
	pitch   = MOMENTUM_DECAY_PITCH,
}

// Disables gliding on every axis.
CAMERA_MOMENTUM_NONE :: Camera_Momentum{}

@(private, require_results)
camera_momentum_get :: proc(self: ^Camera_Momentum, axis: Camera_Axis) -> (decay: Momentum_Decay, ok: bool) {
	switch axis {
	case .Zoom:
		return self.zoom.?
	case .Bearing:
		return self.bearing.?
	case .Pitch:
		return self.pitch.?
	}
	return {}, false
}

// nil is success; the error lives in temp memory.
@(require_results)
camera_momentum_validate :: proc(self: ^Camera_Momentum) -> mln_style.Error {
	decays := [4]Maybe(Momentum_Decay){self.pan, self.zoom, self.bearing, self.pitch}
	for &decay_ in decays {
		if decay, ok := &decay_.?; ok {
			momentum_decay_validate(decay) or_return
		}
	}
	return nil
}

// Raw gesture release velocities and anchors, in each part's unit per second:
// logical pixels/s for pan, zoom levels/s for zoom, and degrees/s for bearing
// and pitch.
//
// The map applies its configured `Camera_Momentum` and `Camera_Detents` to
// these velocities when a gesture ends.
//
// The default is `CAMERA_RELEASE_DEFAULT`, not the zero value.
Camera_Release :: struct {
	// Axes enabled for post-release glide and snap. Defaults to all four axes.
	axes:           Camera_Parts,
	// Velocities inferred from pointer motion still need the camera's detent
	// gain applied; explicit platform flings do not.
	inferred:       bool,
	pan:            Screen_Coordinate,
	// The screen point the pan held as it was released. On the globe with
	// the bearing free, the pan glides on turning the planet as a drag there
	// turned it; without one, as a drag around the view's center.
	pan_anchor:     Maybe(Screen_Coordinate),
	zoom:           f64,
	zoom_anchor:    Maybe(Screen_Coordinate),
	bearing:        f64,
	bearing_anchor: Maybe(Screen_Coordinate),
	pitch:          f64,
	pitch_anchor:   Maybe(Screen_Coordinate),
}

@(private, require_results)
camera_release_allows :: proc(self: ^Camera_Release, axis: Camera_Axis) -> bool {
	switch axis {
	case .Zoom:
		return self.axes.zoom
	case .Bearing:
		return self.axes.bearing
	case .Pitch:
		return self.axes.pitch
	}
	return false
}

// Every axis enabled, at rest.
CAMERA_RELEASE_DEFAULT :: Camera_Release {
	axes = {pan = true, zoom = true, bearing = true, pitch = true},
}

// How one part glides after release: from `velocity`, per second, by `decay`.
@(private)
Momentum_Glide :: struct($T: typeid) {
	velocity: T,
	decay:    Momentum_Decay,
}

// How a gesture's zoom, bearing or pitch keeps changing after release.
@(private)
Anchored_Momentum :: struct {
	glide:  Maybe(Momentum_Glide(f64)),
	anchor: Maybe(Screen_Coordinate),
	snap:   Maybe(Detent),
}

// Resolved per-part momentum plan executed by `Transform`.
@(private)
Momentum_Plan :: struct {
	pan:        Maybe(Momentum_Glide(Screen_Coordinate)),
	pan_anchor: Maybe(Screen_Coordinate),
	zoom:       Anchored_Momentum,
	bearing:    Anchored_Momentum,
	pitch:      Anchored_Momentum,
}
