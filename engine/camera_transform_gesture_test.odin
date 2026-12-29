#+test
#+private file
package mln_engine

// Golden tests of camera_transform_gesture.odin and
// camera_transform_physics.odin.

import "base:runtime"
import "core:math"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Each `_match_rust` test runs pseudo-random gestures and compares, per
// operation, the hash of the bits of what it leaves and answers with the one
// that the oracle printed for them.

// The generator of the operations that the oracle draws too.
Rng :: distinct u64

rng_next :: proc(r: ^Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

rng_below :: proc(r: ^Rng, n: u64) -> int {
	return int((rng_next(r) >> 20) % n)
}

rng_f64 :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	unit := f64(rng_next(r) >> 11) / f64(u64(1) << 53)
	return lo + unit * (hi - lo)
}

// FNV-1a of an operation's results.
Hash :: distinct u64

HASH_START :: Hash(0xcbf29ce484222325)

hash_u64 :: proc(h: ^Hash, value: u64) {
	for i in uint(0) ..< 8 {
		h^ = (h^ ~ Hash(value >> (8 * i) & 0xff)) * 0x100000001b3
	}
}

// Every NaN hashes alike.
hash_f64s :: proc(h: ^Hash, values: ..f64) {
	for value in values {
		hash_u64(h, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
	}
}

hash_bool :: proc(h: ^Hash, value: bool) {
	hash_u64(h, u64(value))
}

hash_maybe :: proc(h: ^Hash, value: Maybe(f64)) {
	hash_bool(h, value != nil)
	hash_f64s(h, value.? or_else 0.0)
}

hash_lat_lng :: proc(h: ^Hash, l: mln_style.Lat_Lng) {
	hash_f64s(h, l.lat, l.lon)
}

hash_motion :: proc(h: ^Hash, m: Camera_Motion_State) {
	hash_bool(h, m.gesture_in_progress)
	hash_bool(h, m.transition_in_progress)
}

hash_change :: proc(h: ^Hash, c_: Camera_Change) {
	hash_u64(h, u64(c_.mode))
	hash_u64(h, u64(c_.source))
	for part in ([4]bool{c_.parts.pan, c_.parts.zoom, c_.parts.bearing, c_.parts.pitch}) {
		hash_bool(h, part)
	}
	hash_bool(h, c_.gesture_in_progress)
	hash_bool(h, c_.transition_in_progress)
}

hash_duration :: proc(h: ^Hash, d: time.Duration) {
	hash_u64(h, u64(d))
}

hash_point :: proc(h: ^Hash, p: Maybe(Screen_Coordinate)) {
	point, ok := p.?
	hash_bool(h, ok)
	if ok {
		hash_f64s(h, point.x, point.y)
	}
}

hash_parts :: proc(h: ^Hash, p: Camera_Parts) {
	for part in ([4]bool{p.pan, p.zoom, p.bearing, p.pitch}) {
		hash_bool(h, part)
	}
}

hash_regimes :: proc(h: ^Hash, r: Axis_Regimes) {
	for regime in ([4]Regime{r.pan, r.zoom, r.pitch, r.bearing}) {
		hash_u64(h, u64(regime))
	}
}

hash_velocity :: proc(h: ^Hash, v: Camera_Velocity) {
	hash_f64s(h, v.pan.x, v.pan.y, v.zoom, v.bearing, v.pitch)
}

hash_spring :: proc(h: ^Hash, p: ^Axis_Spring_Plan) {
	hash_f64s(h, p.rest, p.x0, p.v0, p.phys_min, p.phys_max)
	hash_duration(h, p.duration)
}

hash_pan_spring :: proc(h: ^Hash, p: ^Pan_Spring_Plan) {
	hash_spring(h, &p.u)
	hash_spring(h, &p.v)
}

hash_springs :: proc(h: ^Hash, s: Release_Springs) {
	s := s
	pan, pans := &s.pan.?
	hash_bool(h, pans)
	if pans {
		hash_pan_spring(h, pan)
	}
	for &maybe_scalar in s.scalars {
		scalar, ok := &maybe_scalar.?
		hash_bool(h, ok)
		if ok {
			hash_spring(h, scalar)
		}
	}
}

hash_plan :: proc(h: ^Hash, m: ^Momentum_Plan) {
	pan, pans := m.pan.?
	hash_bool(h, pans)
	if pans {
		hash_f64s(h, pan.velocity.x, pan.velocity.y, pan.decay.min_speed, pan.decay.max_speed)
	}
	hash_point(h, m.pan_anchor)
	for axis in ([3]Anchored_Momentum{m.zoom, m.bearing, m.pitch}) {
		glide, glides := axis.glide.?
		hash_bool(h, glides)
		if glides {
			hash_f64s(h, glide.velocity, glide.decay.min_speed, glide.decay.max_speed)
		}
		hash_point(h, axis.anchor)
		snap, snaps := axis.snap.?
		hash_bool(h, snaps)
		if snaps {
			hash_f64s(h, snap.spacing, snap.offset)
		}
	}
}

hash_track :: proc(h: ^Hash, track: ^Track) {
	hash_u64(h, u64(transmute(u8)track.fields))
	hash_u64(h, u64(transmute(u8)track.coupled_fields))
	hash_u64(h, u64(transmute(u8)track.moving_fields))
	hash_u64(h, u64(track.source))
	hash_parts(h, track.notch_parts)
	hash_duration(h, track.last_elapsed)
	hash_bool(h, track.finished)
	switch &kind in track.kind {
	case ^Path_Track:
		hash_u64(h, 0)
	case Track_Kind_Pan_Glide:
		hash_u64(h, 1)
		hash_f64s(h, kind.glide.distance, kind.applied, kind.total.x, kind.total.y)
		hash_duration(h, kind.glide.duration)
		hash_bool(h, kind.turn != nil)
	case Track_Kind_Pan_Spring:
		hash_u64(h, 2)
		hash_pan_spring(h, &kind.plan)
		hash_duration(h, kind.start)
	case Scalar_Track:
		hash_u64(h, 3)
		hash_u64(h, u64(camera_axis_index(kind.axis)))
		hash_point(h, kind.anchor)
		hash_bool(h, kind.snap != nil)
		switch &phase in kind.phase {
		case Scalar_Phase_Glide:
			hash_u64(h, 0)
			hash_f64s(h, phase.glide.distance, phase.total, phase.applied)
			hash_duration(h, phase.glide.duration)
		case Scalar_Phase_Spring:
			hash_u64(h, 1)
			hash_spring(h, &phase.plan)
			hash_duration(h, phase.start)
		case Scalar_Phase_Snap:
			hash_u64(h, 2)
			hash_f64s(h, phase.delta, phase.applied)
			hash_duration(h, phase.start)
		case Scalar_Phase_Pending_Snap:
			hash_u64(h, 3)
		}
	}
}

// The transform's camera, tracks and motion, and the events that it reported.
hash_transform :: proc(h: ^Hash, transform: ^Transform) {
	p := &view_params(&transform.state.view).pose
	hash_f64s(h, p.focus.x, p.focus.y, p.center_point.x, p.center_point.y, p.center_altitude)
	hash_f64s(h, p.scale, p.bearing, p.pitch, p.roll, p.fov)
	hash_u64(h, transform.state.revision)
	hash_u64(h, u64(transmute(u8)transform.moving))
	hash_u64(h, transform.next_command)
	hash_u64(h, u64(len(transform.tracks)))
	for &track in transform.tracks {
		hash_track(h, &track)
	}
	hash_motion(h, transform_motion_state(transform))
	hash_motion(h, transform.reported_motion)
	hash_maybe(h, transform.gesture.altitude)
	hash_point(h, transform.gesture.elastic_anchor)
	hash_bool(h, transform.bearing_latch.locked)
	hash_regimes(h, transform_elastic_regimes(transform))
	hash_regimes(h, transform_regimes(transform))
	hash_velocity(h, transform_current_glide_velocity(transform, nil))
	hash_velocity(h, transform_current_glide_velocity(transform, 1))
	for event in transform_drain_events(transform) {
		switch e in event {
		case Transform_Event_Camera_Will_Change:
			hash_u64(h, 0)
			hash_change(h, Camera_Change(e))
		case Transform_Event_Camera_Is_Changing:
			hash_u64(h, 1)
			hash_motion(h, Camera_Motion_State(e))
		case Transform_Event_Camera_Did_Change:
			hash_u64(h, 2)
			hash_change(h, Camera_Change(e))
		case Camera_Notch:
			hash_u64(h, 3)
			hash_u64(h, u64(camera_axis_index(e.axis)))
			hash_f64s(h, e.value)
			hash_u64(h, u64(e.kind))
			hash_u64(h, u64(e.source))
		case Transform_Event_Camera_Motion_Changed:
			hash_u64(h, 4)
			hash_motion(h, Camera_Motion_State(e))
		case Command_End:
			hash_u64(h, 5)
			hash_u64(h, u64(e.command))
			hash_u64(h, e.transition_id.? or_else max(u64))
			hash_u64(h, u64(e.end.outcome))
			hash_u64(h, e.end.generation)
		}
	}
}

random_insets :: proc(r: ^Rng) -> Edge_Insets {
	if rng_below(r, 2) == 0 {
		return {}
	}
	top := rng_f64(r, 0.0, 100.0)
	left := rng_f64(r, 0.0, 100.0)
	bottom := rng_f64(r, 0.0, 100.0)
	right := rng_f64(r, 0.0, 100.0)
	return {top = top, left = left, bottom = bottom, right = right}
}

random_orientation :: proc(r: ^Rng) -> North_Orientation {
	switch rng_below(r, 12) {
	case 0:
		return .Rightwards
	case 1:
		return .Downwards
	case 2:
		return .Leftwards
	}
	return .Upwards
}

// Hills over the world square, `height` meters high at most, drawn south of
// `edge`; the finer data that the eye clears is 25 m higher and lacks where
// the hills are lowest.
Hills :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	height:    f64,
	waves:     f64,
	edge:      f64,
}

@(rodata)
hills_vtable := Elevation_VTable {
	at           = hills_at,
	min_at       = hills_min_at,
	surface_at   = hills_surface_at,
	clearance_at = hills_clearance_at,
	range        = hills_range,
}

hills_hill :: proc(self: ^Hills, x, y: f64) -> f64 {
	across := x * self.waves
	down := y * self.waves
	return (1.0 - abs(2.0 * (across - math.floor(across)) - 1.0)) * (down - math.floor(down))
}

hills_at :: proc(elevation: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	self := container_of(elevation, Hills, "elevation")
	y := 0.5 - location.lat / 180.0
	if y > self.edge {
		return self.height * hills_hill(self, 0.5 + location.lon / 360.0, y), true
	}
	return 0, false
}

hills_min_at :: proc(elevation: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	height := hills_at(elevation, location) or_return
	return 0.5 * height - 50.0, true
}

hills_surface_at :: proc(elevation: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	self := container_of(elevation, Hills, "elevation")
	if world.y > self.edge {
		return self.height * hills_hill(self, world.x, world.y), true
	}
	return 0, false
}

hills_clearance_at :: proc(elevation: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	self := container_of(elevation, Hills, "elevation")
	hill := hills_hill(self, world.x, world.y)
	if world.y > self.edge && hill > 0.05 {
		return self.height * hill + 25.0, true
	}
	return 0, false
}

hills_range :: proc(elevation: ^Elevation) -> (low, high: f64, ok: bool) {
	return 0.0, container_of(elevation, Hills, "elevation").height, true
}

// The speeds that releases of the pan, zoom, bearing and pitch are about.
SPEEDS :: [4]f64{1500.0, 4.0, 200.0, 100.0}

@(rodata)
spacings := [3][4]f64{{0.25, 1.0, 1.0, 5.0}, {15.0, 90.0, 100.0, 360.0}, {5.0, 15.0, 90.0, 90.0}}

chance :: proc(r: ^Rng, n: u64) -> bool {
	return rng_below(r, n) == 0
}

random_millis :: proc(r: ^Rng, from: int, below: u64) -> time.Duration {
	return time.Duration(from + rng_below(r, below)) * time.Millisecond
}

random_pixel :: proc(r: ^Rng, size: mln_style.Size) -> Screen_Coordinate {
	x := rng_f64(r, 0.0, 1.0) * f64(size.width)
	y := rng_f64(r, 0.0, 1.0) * f64(size.height)
	return {x, y}
}

maybe_pixel :: proc(r: ^Rng, size: mln_style.Size) -> Maybe(Screen_Coordinate) {
	if !chance(r, 2) {
		return nil
	}
	return random_pixel(r, size)
}

// How a part whose releases are about `speed` slows down.
random_decay :: proc(r: ^Rng, speed: f64) -> Momentum_Decay {
	decay := Momentum_Decay {
		max_speed    = math.INF_F64,
		max_distance = math.INF_F64,
	}
	if chance(r, 2) {
		friction: Momentum_Decay_Model_Friction
		friction.half_life = random_millis(r, 30, 300)
		friction.stop_speed = speed * rng_f64(r, 0.001, 0.2)
		decay.model = friction
	} else {
		curve: Momentum_Decay_Model_Curve
		curve.reference_speed = speed * rng_f64(r, 0.2, 2.0)
		curve.duration = random_millis(r, 100, 900)
		curve.exponent = rng_f64(r, -0.5, 1.5)
		curve.easing.x1 = rng_f64(r, 0.05, 1.0)
		curve.easing.y1 = rng_f64(r, 0.05, 1.0)
		curve.easing.x2 = rng_f64(r, 0.0, 1.0)
		curve.easing.y2 = rng_f64(r, 0.0, 1.0)
		decay.model = curve
	}
	if chance(r, 2) {
		decay.min_speed = speed * rng_f64(r, 0.0, 0.3)
	}
	if chance(r, 3) {
		decay.max_speed = speed * rng_f64(r, 0.3, 2.0)
	}
	if chance(r, 3) {
		decay.max_distance = speed * rng_f64(r, 0.02, 0.3)
	}
	return decay
}

random_detent :: proc(r: ^Rng, axis: int) -> Detent {
	if chance(r, 3) {
		return DETENT_DISABLED
	}
	detent: Detent
	detent.spacing = spacings[axis][rng_below(r, 4)]
	if chance(r, 3) {
		detent.offset = detent.spacing * rng_f64(r, -0.2, 0.2)
	}
	detent.width = detent.spacing * rng_f64(r, 0.0, 0.3)
	detent.strength = rng_f64(r, 0.0, 1.0)
	if !chance(r, 4) {
		detent.snap_tolerance = detent.spacing * rng_f64(r, 0.0, 0.7)
	}
	if !chance(r, 2) {
		detent.snap_duration = random_millis(r, 0, 600)
	}
	return detent
}

random_elasticity :: proc(r: ^Rng, base: Axis_Elasticity) -> Axis_Elasticity {
	elasticity := base
	switch rng_below(r, 5) {
	case 0:
		elasticity = AXIS_ELASTICITY_NONE
	case 1, 2:
		elasticity.max_overscroll = base.max_overscroll * rng_f64(r, 0.2, 2.0)
		elasticity.resistance = rng_f64(r, 0.2, 1.0)
		elasticity.response = random_millis(r, 50, 600)
		elasticity.damping_ratio = rng_f64(r, 0.3, 1.5)
	}
	return elasticity
}

// Limits near the camera that looks at `center` at `zoom`, so that gestures
// meet them.
random_limits :: proc(r: ^Rng, center: mln_style.Lat_Lng, zoom: f64) -> Camera_Limits {
	limits := camera_limits_default() if chance(r, 2) else camera_limits_fixed()
	if chance(r, 2) {
		scale := zoom_scale(zoom)
		south := rng_f64(r, 0.0, 150.0) / scale
		west := rng_f64(r, 0.0, 400.0) / scale
		north := rng_f64(r, 0.0, 150.0) / scale
		east := rng_f64(r, 0.0, 400.0) / scale
		lat, lon := center.lat, center.lon
		sw := mln_style.lat_lng_saturating(lat - south, lon - west, .Unwrapped)
		ne := mln_style.lat_lng_saturating(lat + north, lon + east, .Unwrapped)
		limits.bounds = mln_style.lat_lng_bounds_hull(sw, ne)
	}
	switch rng_below(r, 6) {
	case 0:
		limits.constrain_mode = .None
	case 1, 2:
		limits.constrain_mode = .Width_And_Height
	case 3, 4:
		limits.constrain_mode = .Screen
	case:
		limits.constrain_mode = .Height_Only
	}
	if chance(r, 2) {
		limits.min_zoom = max(zoom - rng_f64(r, 0.0, 2.0), 0.0)
		limits.max_zoom = max(zoom + rng_f64(r, 0.0, 2.0), limits.min_zoom)
	}
	switch rng_below(r, 5) {
	case 0:
		limits.bearing = Bearing_Limit_Locked {
			bearing = rng_f64(r, -180.0, 180.0),
		}
	case 1:
		locked: Bearing_Limit_Locked_Below
		locked.min_zoom = zoom + rng_f64(r, -1.0, 1.0)
		locked.bearing = rng_f64(r, -180.0, 180.0)
		limits.bearing = locked
	case:
		limits.bearing = Bearing_Limit_Free{}
	}
	limits.globe_pan_mode = .Trackball if chance(r, 2) else .Turntable
	limits.elasticity.zoom = random_elasticity(r, AXIS_ELASTICITY_DEFAULT_ZOOM)
	limits.elasticity.pitch = random_elasticity(r, AXIS_ELASTICITY_DEFAULT_PITCH)
	limits.elasticity.bearing = random_elasticity(r, AXIS_ELASTICITY_DEFAULT_BEARING)
	limits.elasticity.pan = random_elasticity(r, AXIS_ELASTICITY_DEFAULT_PAN)
	return limits
}

// What a transform draws in, by the zoom.
World :: enum {
	Flat,
	Globe,
	By_Zoom,
	Identity,
}

// The caller's to destroy.
make_resolver :: proc(kind: World) -> Projection_Resolver {
	resolver: Projection_Resolver
	switch kind {
	case .Flat:
		resolver = view_projection_mercator()
	case .Globe:
		resolver = view_projection_vertical_perspective()
	case .By_Zoom:
		resolver = Projection_Resolver_By_Zoom(
			support.arc_closure_from_proc(proc(_: rawptr, zoom: f64, _: runtime.Allocator) -> View_Projection {
					return view_projection_vertical_perspective() if zoom < 5.0 else view_projection_mercator()
				}),
		)
	case .Identity:
		resolver = view_projection_single(mln_style.map_projection_identity())
	}
	return resolver
}

random_animation :: proc(r: ^Rng) -> Animation_Options {
	animation: Animation_Options
	if chance(r, 3) {
		animation.duration = 0 if chance(r, 4) else random_millis(r, 0, 800)
	}
	if chance(r, 2) {
		animation.transition_id = u64(rng_below(r, 3))
	}
	return animation
}

random_near :: proc(r: ^Rng, view: ^View) -> mln_style.Lat_Lng {
	center := view_center(view, .Unwrapped)
	lat := center.lat + rng_f64(r, -200.0, 200.0) / view_scale(view)
	lon := center.lon + rng_f64(r, -300.0, 300.0) / view_scale(view)
	return mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
}

// A camera with some fields of the transform's own, which don't change it.
random_camera :: proc(r: ^Rng, transform: ^Transform) -> Camera_Options {
	current := transform_camera_options(transform)
	view := &transform.state.view
	camera: Camera_Options
	if chance(r, 2) {
		camera.center = current.center if chance(r, 4) else random_near(r, view)
	}
	if chance(r, 2) {
		camera.zoom = current.zoom if chance(r, 4) else view_zoom(view) + rng_f64(r, -2.0, 2.0)
	}
	if chance(r, 2) {
		camera.bearing = current.bearing if chance(r, 4) else rng_f64(r, -200.0, 200.0)
	}
	if chance(r, 2) {
		camera.pitch = current.pitch if chance(r, 4) else rng_f64(r, 0.0, 80.0)
	}
	if chance(r, 4) {
		camera.anchor = random_pixel(r, view_size(view))
	}
	return camera
}

random_release :: proc(r: ^Rng, size: mln_style.Size, pan: Screen_Coordinate) -> Camera_Release {
	release := CAMERA_RELEASE_DEFAULT
	if chance(r, 6) {
		return release
	}
	release.axes.pan = !chance(r, 8)
	release.axes.zoom = !chance(r, 8)
	release.axes.bearing = !chance(r, 8)
	release.axes.pitch = !chance(r, 8)
	release.inferred = chance(r, 2)
	if !chance(r, 6) {
		release.pan = pan
	}
	if !chance(r, 4) {
		release.zoom = rng_f64(r, -8.0, 8.0)
	}
	if !chance(r, 4) {
		release.bearing = rng_f64(r, -400.0, 400.0)
	}
	if !chance(r, 4) {
		release.pitch = rng_f64(r, -150.0, 150.0)
	}
	release.pan_anchor = maybe_pixel(r, size)
	release.zoom_anchor = maybe_pixel(r, size)
	release.bearing_anchor = maybe_pixel(r, size)
	release.pitch_anchor = maybe_pixel(r, size)
	return release
}

// A plan that no release of this transform made.
random_plan :: proc(r: ^Rng, size: mln_style.Size) -> Momentum_Plan {
	speeds := SPEEDS
	plan: Momentum_Plan
	if chance(r, 2) {
		glide: Momentum_Glide(Screen_Coordinate)
		glide.velocity.x = 0.0 if chance(r, 3) else rng_f64(r, -3000.0, 3000.0)
		glide.velocity.y = rng_f64(r, -3000.0, 3000.0)
		glide.decay = random_decay(r, speeds[0])
		plan.pan = glide
	}
	plan.pan_anchor = maybe_pixel(r, size)
	for axis, i in ([3]^Anchored_Momentum{&plan.zoom, &plan.bearing, &plan.pitch}) {
		if chance(r, 3) {
			glide: Momentum_Glide(f64)
			glide.velocity = speeds[i + 1] * rng_f64(r, -2.0, 2.0)
			glide.decay = random_decay(r, speeds[i + 1])
			axis.glide = glide
		}
		axis.anchor = maybe_pixel(r, size)
		if chance(r, 2) {
			snap := random_detent(r, i)
			if detent_has_snap(&snap) {
				axis.snap = snap
			}
		}
	}
	return plan
}

Operation :: enum {
	Start,
	Delta,
	Update,
	Advance,
	Plan,
	Cancel,
	Finish,
	Resize,
	Limits,
	Ask,
}

// The gesture in progress, and the clock that holds the transform's.
Hand :: struct {
	dragging: bool,
	cursor:   Screen_Coordinate, // Where the drag is.
	now:      i64, // In milliseconds past `base`.
	base:     time.Tick,
}

random_phase :: proc(r: ^Rng, dragging: bool) -> Gesture_Phase {
	drawn := rng_below(r, 12)
	phase: Gesture_Phase
	if dragging {
		switch drawn {
		case 0, 1:
			phase = .End
		case 2:
			phase = .Cancel
		case 3:
			phase = .Begin
		case 4:
			phase = .None
		case:
			phase = .Update
		}
	} else {
		switch drawn {
		case 0:
			phase = .None
		case 1:
			phase = .End
		case 2:
			phase = .Cancel
		case 3:
			phase = .Update
		case:
			phase = .Begin
		}
	}
	return phase
}

apply_delta :: proc(transform: ^Transform, r: ^Rng, h: ^Hash, hand: ^Hand) {
	size := view_size(&transform.state.view)
	delta: Camera_Delta
	delta.phase = random_phase(r, hand.dragging)
	if delta.phase != .None {
		hand.dragging = delta.phase == .Begin || delta.phase == .Update
	}
	reach := 600.0 if chance(r, 6) else 60.0
	x := 0.0 if chance(r, 4) else rng_f64(r, -reach, reach)
	y := rng_f64(r, -reach, reach)
	switch rng_below(r, 12) {
	case 0 ..= 2:
	case 3:
		delta.offset = Screen_Coordinate{0.0, 0.0}
	case:
		delta.offset = Screen_Coordinate{x, y}
	}
	if chance(r, 3) {
		delta.scale = 1.0 if chance(r, 8) else rng_f64(r, 0.5, 1.8)
	}
	if chance(r, 3) {
		delta.bearing = 0.0 if chance(r, 8) else rng_f64(r, -25.0, 25.0)
	}
	if chance(r, 3) {
		delta.pitch = 0.0 if chance(r, 8) else rng_f64(r, -20.0, 20.0)
	}
	if delta.phase == .Begin {
		hand.cursor = random_pixel(r, size)
	}
	if offset, pans := delta.offset.?; pans {
		hand.cursor += offset
	}
	if delta.offset != nil || delta.scale != nil || delta.bearing != nil || delta.pitch != nil {
		delta.anchor = hand.cursor if chance(r, 2) else maybe_pixel(r, size)
	}
	delta.discrete = chance(r, 8)
	if chance(r, 5) {
		delta.interrupt_only = u64(rng_below(r, 3))
	}
	if chance(r, 2) {
		delta.animation = random_animation(r)
	}
	if delta.phase == .End && !chance(r, 4) {
		delta.release = random_release(r, size, {x * 25.0, y * 25.0})
		delta.animation.duration = nil
	}
	_, err := transform_apply_camera_delta(transform, &delta)
	hash_bool(h, err == .None)
}

// What a transform answers without changing.
ask :: proc(transform: ^Transform, r: ^Rng, h: ^Hash) {
	view := &transform.state.view
	center, over := transform_elastic_step_pan(transform, random_near(r, view))
	hash_lat_lng(h, center)
	hash_bool(h, over)
	hash_f64s(h, transform_elastic_step_zoom(transform, rng_f64(r, -2.0, 2.0)))
	pitch := rng_f64(r, -30.0, 30.0)
	resolved := view_zoom(view) + rng_f64(r, -3.0, 3.0)
	hash_f64s(h, transform_elastic_step_pitch(transform, pitch, resolved))
	bearing := rng_f64(r, -40.0, 40.0)
	locked := mln_style.rad2deg(view_bearing_rad(view)) + rng_f64(r, -30.0, 30.0)
	hash_maybe(h, transform_elastic_step_bearing(transform, bearing, locked))
	caught: Camera_Velocity
	caught.pan.x = rng_f64(r, -900.0, 900.0)
	caught.pan.y = rng_f64(r, -900.0, 900.0)
	caught.zoom = rng_f64(r, -3.0, 3.0)
	caught.bearing = rng_f64(r, -100.0, 100.0)
	caught.pitch = rng_f64(r, -60.0, 60.0)
	pan: Screen_Coordinate
	pan.x = rng_f64(r, -900.0, 900.0)
	pan.y = rng_f64(r, -900.0, 900.0)
	release := random_release(r, view_size(view), pan)
	plan := transform_resolve_release(transform, &release, caught)
	hash_plan(h, &plan)
	hash_springs(h, transform_elastic_release_springs(transform, &plan, false))
	hash_springs(h, transform_elastic_release_springs(transform, &plan, true))
	hash_springs(h, transform_elastic_release_springs(transform, nil, false))
}

random_size :: proc(r: ^Rng) -> mln_style.Size {
	width := u32(200 + rng_below(r, 1200))
	height := u32(200 + rng_below(r, 1000))
	return {width, height}
}

// The caller's to destroy.
random_transform :: proc(r: ^Rng, h: ^Hash, base: time.Tick, kind: World) -> Transform {
	speeds := SPEEDS
	transform := transform_make(.Screen if chance(r, 4) else .Height_Only)
	transform_frame_clock_hold(&transform.frame_time, base)
	hash_bool(h, transform_resize(&transform, random_size(r)) == nil)
	padding := random_insets(r)
	transform_set_frame(&transform, &padding, .Center, random_orientation(r))
	transform_set_projection(&transform, make_resolver(kind))
	lat := rng_f64(r, -75.0, 75.0)
	lon := rng_f64(r, 170.0, 190.0) if chance(r, 4) else rng_f64(r, -180.0, 180.0)
	zoom := rng_f64(r, 4.0, 6.0) if kind == .By_Zoom && !chance(r, 3) else rng_f64(r, 0.0, 16.0)
	camera := Camera_Options {
		center = mln_style.lat_lng_saturating(lat, lon, .Unwrapped),
		zoom   = zoom,
	}
	if chance(r, 2) {
		camera.bearing = rng_f64(r, -180.0, 180.0)
	}
	if chance(r, 2) {
		camera.pitch = rng_f64(r, 0.0, 75.0)
	}
	if chance(r, 6) {
		camera.roll = rng_f64(r, -180.0, 180.0)
	}
	if chance(r, 5) {
		camera.center_altitude = rng_f64(r, 0.0, 3000.0)
	}
	transform_jump_to(&transform, &camera)
	if chance(r, 3) {
		height := rng_f64(r, 0.0, 3000.0)
		waves := zoom_scale(rng_f64(r, 0.0, 12.0))
		edge := rng_f64(r, 0.0, 1.0) if chance(r, 3) else -1.0
		clamped := !chance(r, 4)
		hills := support.arc_create(Hills{height = height, waves = waves, edge = edge})
		hills.elevation = {
			owner  = &hills.arc,
			vtable = &hills_vtable,
		}
		transform_set_terrain(&transform, Terrain_Ground{elevation = &hills.elevation, clamped = clamped})
	}
	view := &transform.state.view
	limits := random_limits(r, view_center(view, .Unwrapped), view_zoom(view))
	destination, moves, err := transform_limit_destination(&transform, &limits, false)
	hash_bool(h, err == nil)
	if err == nil && moves {
		transform_ease_to_limits(&transform, &destination, &Animation_Options{})
	}
	detents: Camera_Detents
	detents.zoom = random_detent(r, 0)
	detents.bearing = random_detent(r, 1)
	detents.pitch = random_detent(r, 2)
	hash_bool(h, transform_set_detents(&transform, detents) == nil)
	momentum := CAMERA_MOMENTUM_DEFAULT
	if !chance(r, 3) {
		for decay, i in ([4]^Maybe(Momentum_Decay){&momentum.pan, &momentum.zoom, &momentum.bearing, &momentum.pitch}) {
			decay^ = nil
			if !chance(r, 5) {
				decay^ = random_decay(r, speeds[i])
			}
		}
	}
	hash_bool(h, transform_set_momentum(&transform, &momentum) == nil)
	if chance(r, 2) {
		notches := Camera_Notches {
			zoom    = make([dynamic]Notch),
			bearing = make([dynamic]Notch),
			pitch   = make([dynamic]Notch),
		}
		append(&notches.zoom, Notch{spacing = 0.25, offset = 0.1, kind = 1})
		append(&notches.bearing, Notch{spacing = 15.0, offset = 0.0, kind = 2})
		append(&notches.pitch, Notch{spacing = 5.0, offset = 0.0, kind = 3})
		hash_bool(h, transform_set_notches(&transform, notches) == nil)
	}
	return transform
}

step :: proc(transform: ^Transform, op: Operation, r: ^Rng, h: ^Hash, hand: ^Hand) {
	switch op {
	case .Start:
	case .Delta:
		apply_delta(transform, r, h, hand)
	case .Update:
		update: Camera_Update
		update.phase = Gesture_Phase(rng_below(r, 5))
		update.mode = Camera_Update_Mode(rng_below(r, 3))
		update.camera = random_camera(r, transform)
		update.animation = random_animation(r)
		transform_update_camera(transform, &update)
	case .Advance:
		hand.now += i64(rng_below(r, 1500) if chance(r, 4) else rng_below(r, 120))
		now := time.tick_add(hand.base, time.Duration(hand.now) * time.Millisecond)
		transform_frame_clock_hold(&transform.frame_time, now)
		transform_update_transitions(transform, now)
	case .Plan:
		plan := random_plan(r, view_size(&transform.state.view))
		animation := random_animation(r)
		transform_start_momentum(transform, &plan, &animation)
	case .Cancel:
		hash_bool(h, transform_cancel_transitions_with_id(transform, u64(rng_below(r, 3))))
	case .Finish:
		transform_update_transitions(transform, nil)
	case .Resize:
		hash_bool(h, transform_resize(transform, random_size(r)) == nil)
	case .Limits:
		view := &transform.state.view
		center := random_near(r, view)
		zoom := view_zoom(view) + rng_f64(r, -2.0, 2.0)
		limits := random_limits(r, center, zoom)
		animation := random_animation(r)
		animated := (animation.duration.? or_else 0) != 0
		destination, moves, err := transform_limit_destination(transform, &limits, animated)
		hash_bool(h, err == nil)
		if err == nil && moves {
			transform_ease_to_limits(transform, &destination, &animation)
		}
	case .Ask:
		ask(transform, r, h)
	}
}

STEPS :: 40

// The oracle's `gestures`.
expect_gestures :: proc(t: ^testing.T, expected: [Operation]Hash, kind: World, count: int, seed: u64) {
	r := Rng(seed)
	h: [Operation]Hash
	for &hash in h {
		hash = HASH_START
	}
	for _ in 0 ..< count {
		defer free_all(context.temp_allocator)
		hand := Hand {
			base = mln_style.clock_now(nil),
		}
		transform := random_transform(&r, &h[.Start], hand.base, kind)
		defer transform_destroy(&transform)
		hash_transform(&h[.Start], &transform)
		for _ in 0 ..< STEPS {
			op: Operation
			switch rng_below(&r, 32) {
			case 0 ..= 13:
				op = .Delta
			case 14 ..= 16:
				op = .Update
			case 17 ..= 27:
				op = .Advance
			case 28:
				op = .Plan
			case 29:
				op = Operation(int(Operation.Cancel) + rng_below(&r, 3))
			case 30:
				op = .Limits
			case:
				op = .Ask
			}
			step(&transform, op, &r, &h[op], &hand)
			hash_transform(&h[op], &transform)
		}
	}
	for hash, op in h {
		testing.expectf(t, testkit.golden_hash(hash, expected[op]), "%v: got %#16x, not %#16x", op, hash, expected[op])
	}
}

@(test)
port__camera_gesture__gestures_on_the_flat_map_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start   = 0x4f7e3a52217061f8,
		.Delta   = 0x71a5206de552cc8c,
		.Update  = 0x50cf0a0ff0c72fd2,
		.Advance = 0x3fc67a819cac0eae,
		.Plan    = 0x36354848883670cc,
		.Cancel  = 0xe8af7dec96dab9e9,
		.Finish  = 0xa010b33ddde1ebf8,
		.Resize  = 0x97a18a9b1aefd8ff,
		.Limits  = 0x169773564d59bba7,
		.Ask     = 0x2c4732b9de5009be,
	}
	expect_gestures(t, expected, .Flat, 3_000, 0x1234_5678_9abc_def1)
}

@(test)
port__camera_gesture__gestures_on_the_globe_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start   = 0xfcaa67aa9248a388,
		.Delta   = 0x69886f105021bf2a,
		.Update  = 0x713dd78b498a5c03,
		.Advance = 0xbac6b170c4b654b3,
		.Plan    = 0xb9856f851c2d3820,
		.Cancel  = 0x1c844b6b8de138c0,
		.Finish  = 0x72d9a306a856e596,
		.Resize  = 0x9b5cbd1ffb3db6df,
		.Limits  = 0x226fcbadac2d3f3a,
		.Ask     = 0x4c75ecd363ae2561,
	}
	expect_gestures(t, expected, .Globe, 3_000, 0x2234_5678_9abc_def1)
}

@(test)
port__camera_gesture__gestures_across_the_projections_of_zooms_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start   = 0x4f22dd4cd226a34c,
		.Delta   = 0xa7ea7bf4a6c7d325,
		.Update  = 0x77e8fcfcc5d7436f,
		.Advance = 0x58b9e0a5226ceaf6,
		.Plan    = 0x9bbe07fdef44d473,
		.Cancel  = 0x0054107bdbc77da9,
		.Finish  = 0x58a28d410d1df7e2,
		.Resize  = 0xf05e868ae4426d9a,
		.Limits  = 0xa60de9a626b37dc0,
		.Ask     = 0xdcd0c6c96f5361b0,
	}
	expect_gestures(t, expected, .By_Zoom, 1_500, 0x3234_5678_9abc_def1)
}

@(test)
port__camera_gesture__gestures_on_a_plane_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start   = 0x53659f1c7edb7c70,
		.Delta   = 0xc1eceae052fd1131,
		.Update  = 0xb2c1be505b53e5a2,
		.Advance = 0x2d85b5564519c7a9,
		.Plan    = 0x8b3bc5c13121230b,
		.Cancel  = 0x2fba499a7e5b23ec,
		.Finish  = 0xb4c20b6a15f71659,
		.Resize  = 0xb1eaaef79351c31b,
		.Limits  = 0xbd53abb874fd451e,
		.Ask     = 0x04d3b258a2b64838,
	}
	expect_gestures(t, expected, .Identity, 1_500, 0x4234_5678_9abc_def1)
}

// A release at the decay's least speed glides, a slower one doesn't, and
// neither does one without a speed.
@(test)
port__camera_physics__a_release_glides_from_the_least_speed_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	decay := MOMENTUM_DECAY_PAN
	decay.min_speed = 200.0
	_, glides := glide_plan_plan(200.0, &decay)
	testing.expect(t, glides)
	expect_absent(t, glide_plan_plan(support.next_down(f64(200.0)), &decay))
	expect_absent(t, glide_plan_plan(math.nan_f64(), &decay))
	decay.min_speed = 0.0
	expect_absent(t, glide_plan_plan(0.0, &decay))
}

// A clone of a gesture's state and hold keeps what it was made from after that
// one is destroyed.
@(test)
port__camera_gesture__a_clone_keeps_the_hold_of_its_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {800, 600}) == nil)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	view := &transform.state.view
	pixel := Screen_Coordinate{410.0, 290.0}
	location := view_center(view, .Unwrapped)
	grips := [4]Drag_Grip {
		Drag_Grip_Plane{f64(12.0)},
		Drag_Grip_Plane{Drag_Plane_Center{}},
		location,
		vertical_perspective_projection_trackball_grab(view, &pixel, 0.0),
	}
	accept :: proc(grip: ^Drag_Grip) -> bool {return true}
	// The transform's reference, and the one of the hold above.
	testing.expect_value(t, support.arc_strong_count(view^), 2)
	for grip, i in grips {
		state := Gesture_State {
			serial   = 5,
			altitude = 7.0,
			stage    = .Active,
		}
		gesture_state_set_drag_hold(&state, Drag_Hold{cursor = pixel, revision = 9, height = 3.0, grip = grip})
		clone := gesture_state_clone(&state)
		gesture_state_destroy(&state)
		gesture_state_destroy(&state)
		testing.expect(t, state.serial == 0 && state.drag_hold == nil && !gesture_state_in_progress(&state))
		defer gesture_state_destroy(&clone)
		testing.expect(t, clone.serial == 5 && clone.altitude == 7.0 && gesture_state_is_active(&clone))

		hold, ok := gesture_state_take_drag_hold(&clone, 9, pixel, accept)
		defer drag_hold_destroy(&hold)
		testing.expect(t, ok && hold.cursor == pixel && hold.revision == 9 && hold.height == 3.0)
		testing.expect(t, clone.drag_hold == nil)
		switch &held in hold.grip {
		case Drag_Grip_Plane:
			height, at_height := held.plane.(f64)
			testing.expect(t, i < 2 && at_height == (i == 0) && (!at_height || height == 12.0))
		case mln_style.Lat_Lng:
			testing.expect(t, i == 2 && held == location)
		case Trackball_Hold:
			testing.expect(t, i == 3 && held.start == view^)
			back, holds := vertical_perspective_projection_trackball_drag(&held, &pixel, 0.0, &location)
			testing.expect(t, holds && back.center == location)
		}

		// Another revision, no pixel, another pixel, or a grip that is refused.
		gesture_state_set_drag_hold(&clone, drag_hold_clone(&hold))
		gesture_state_set_drag_hold(&clone, drag_hold_clone(&hold))
		expect_absent(t, gesture_state_take_drag_hold(&clone, 8, pixel, accept))
		gesture_state_set_drag_hold(&clone, drag_hold_clone(&hold))
		expect_absent(t, gesture_state_take_drag_hold(&clone, 9, nil, accept))
		gesture_state_set_drag_hold(&clone, drag_hold_clone(&hold))
		aside := Screen_Coordinate{pixel.x + 1.5e-3, pixel.y}
		expect_absent(t, gesture_state_take_drag_hold(&clone, 9, aside, accept))
		gesture_state_set_drag_hold(&clone, drag_hold_clone(&hold))
		_, taken := gesture_state_take_drag_hold(&clone, 9, pixel, proc(grip: ^Drag_Grip) -> bool {return false})
		testing.expect(t, !taken && clone.drag_hold == nil)
		// No pixel is none, not the corner of the view.
		hold.cursor = {}
		gesture_state_set_drag_hold(&clone, drag_hold_clone(&hold))
		expect_absent(t, gesture_state_take_drag_hold(&clone, 9, nil, accept))
	}
	testing.expect_value(t, support.arc_strong_count(view^), 1)
}

// A release that settles one part at once and springs another back reports the
// notch that the first one crosses, once the gesture is a glide's.
@(test)
port__camera_physics__a_part_that_settles_beside_a_spring_reports_its_notch :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		phase:    Gesture_Phase,
		glides:   bool,
		reported: int,
	}
	for c in ([3]Case{{.End, true, 1}, {.End, false, 0}, {.Cancel, true, 0}}) {
		transform := fixed_sized(800, 600)
		defer transform_destroy(&transform)
		transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 4.5})
		notches := camera_notches_default()
		append(&notches.zoom, Notch{spacing = 1.0, kind = 6})
		testing.expect(t, transform_set_notches(&transform, notches) == nil)
		_ = start_clock(&transform)
		transform_set_gesture_in_progress(&transform, c.glides)
		springs: Release_Springs
		springs.scalars[0] = Axis_Spring_Plan {
			rest = 3.5,
		}
		springs.scalars[2] = Axis_Spring_Plan {
			rest = 0.1,
			phys_max = 1.0,
			spring = {response = 200 * time.Millisecond, damping_ratio = 1.0},
			duration = 200 * time.Millisecond,
		}
		transform_start_momentum_now(&transform, nil, &Momentum_Plan{}, &springs, &Animation_Options{}, c.phase)
		testing.expect_value(t, view_zoom(&transform.state.view), 3.5)
		testing.expect_value(t, len(transform.tracks), 1)
		reported := 0
		for event in transform.events {
			if notch, ok := event.(Camera_Notch); ok {
				testing.expect_value(t, notch, Camera_Notch{axis = .Zoom, value = 4.0, kind = 6, source = .Momentum})
				reported += 1
			}
		}
		testing.expect_value(t, reported, c.reported)
	}
}

@(test)
port__camera_gesture__a_pan_past_every_place_is_cancelled :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := fixed_sized(800, 600)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{bearing = 45.0, zoom = 1.0})
	before := view_center(&transform.state.view, .Unwrapped)
	// Finite, but turned by the bearing its distance on the ground isn't.
	delta := Camera_Delta {
		offset = Screen_Coordinate{max(f64), -max(f64)},
	}
	ended := end_log_install(&delta.animation)
	_, err := transform_apply_camera_delta(&transform, &delta)
	testing.expect_value(t, err, Camera_Error.None)
	end, has_ended := end_log_get(&ended, &transform)
	testing.expect(t, has_ended, "the command ends")
	testing.expect_value(t, end.outcome, Transition_Outcome.Cancelled)
	testing.expect_value(t, view_center(&transform.state.view, .Unwrapped), before)
}

// Free it with `gesture_state_destroy`.
@(require_results)
gesture_state_clone :: proc(self: ^Gesture_State) -> Gesture_State {
	clone := self^
	if hold, ok := &self.drag_hold.?; ok {
		clone.drag_hold = drag_hold_clone(hold)
	}
	return clone
}
