#+test
#+private file
package mln_engine

// Golden tests of camera_transform_motion.odin and
// camera_transform_animation.odin.

import "base:runtime"
import "core:math"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Golden tests

// Each `_match_rust` test runs pseudo-random transforms, animated commands and
// turns and compares, per operation, the hash of the bits of what it answers
// with the one that the oracle printed for them.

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

hash_text :: proc(h: ^Hash, value: string) {
	for i in 0 ..< len(value) {
		hash_u64(h, u64(value[i]))
	}
}

hash_lat_lng :: proc(h: ^Hash, l: mln_style.Lat_Lng) {
	hash_f64s(h, l.lat, l.lon)
}

hash_pose :: proc(h: ^Hash, p: ^Pose) {
	hash_f64s(h, p.focus.x, p.focus.y, p.center_point.x, p.center_point.y, p.center_altitude)
	hash_f64s(h, p.scale, p.bearing, p.pitch, p.roll, p.fov)
}

hash_state :: proc(h: ^Hash, s: ^Transform_State) {
	params := view_params(&s.view)
	hash_u64(h, s.revision)
	hash_pose(h, &params.pose)
	hash_f64s(h, params.projection.transition)
	hash_text(h, mln_style.map_projection_name(&params.projection.from))
	hash_u64(h, u64(params.size.width))
	hash_u64(h, u64(params.size.height))
	hash_f64s(h, params.padding.top, params.padding.left, params.padding.bottom, params.padding.right)
	hash_maybe(h, params.terrain_min_elevation)
	trial, tries := transform_state_terrain_trial(s)
	hash_bool(h, tries)
	if tries {
		transform_state_destroy(&trial)
	}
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

// The transform's state and motion, and the events that it reported.
hash_transform :: proc(h: ^Hash, transform: ^Transform) {
	hash_state(h, &transform.state)
	hash_u64(h, u64(transmute(u8)transform.moving))
	hash_u64(h, u64(len(transform.tracks)))
	hash_u64(h, transform.next_command)
	hash_motion(h, transform_motion_state(transform))
	hash_motion(h, transform.reported_motion)
	hash_bool(h, transform_is_camera_moving(transform))
	hash_maybe(h, transform.gesture.altitude)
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

random_pixel :: proc(r: ^Rng, size: mln_style.Size) -> Screen_Coordinate {
	x := rng_f64(r, -0.05, 1.05) * f64(size.width)
	y := rng_f64(r, -0.05, 1.05) * f64(size.height)
	return {x, y}
}

OBLIQUE :: Camera_Projection_Oblique {
	height_offset = {0.3, -0.7},
}

// Takes ownership of `projection`.
random_params :: proc(r: ^Rng, projection: View_Projection) -> View_Params {
	params := view_params_make()
	view_projection_destroy(&params.projection)
	params.projection = projection
	width := u32(100 + rng_below(r, 1500))
	height := u32(100 + rng_below(r, 1200))
	params.size = {0, height} if rng_below(r, 100) == 0 else {width, height}
	params.padding = random_insets(r)
	params.north_orientation = random_orientation(r)
	if rng_below(r, 20) == 0 {
		params.camera_projection = OBLIQUE
	}
	pose := &params.pose
	x := rng_f64(r, -0.7, 0.7)
	y := rng_f64(r, -0.45, 0.45)
	pose.center_point = {x, y}
	if rng_below(r, 3) == 0 {
		pose.center_altitude = rng_f64(r, -300.0, 4000.0)
	}
	if rng_below(r, 4) == 0 {
		pose.scale = zoom_scale(rng_f64(r, -1.0, 5.0))
	} else {
		pose.scale = zoom_scale(rng_f64(r, 4.0, 18.0))
	}
	if rng_below(r, 3) != 0 {
		pose.bearing = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 5) != 0 {
		pose.pitch = rng_f64(r, 1.5, 1.6) if rng_below(r, 8) == 0 else rng_f64(r, -0.2, 1.5)
	}
	if rng_below(r, 4) == 0 {
		pose.roll = rng_f64(r, -3.2, 3.2)
	}
	if rng_below(r, 4) == 0 {
		pose.fov = rng_f64(r, 0.1, 2.0)
	}
	return params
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

// The caller's to destroy.
random_terrain :: proc(r: ^Rng) -> Maybe(Terrain_Ground) {
	height := rng_f64(r, 0.0, 6000.0)
	waves := zoom_scale(rng_f64(r, 0.0, 12.0))
	edge := rng_f64(r, 0.0, 1.0) if rng_below(r, 3) == 0 else -1.0
	kind := rng_below(r, 6)
	clamped := rng_below(r, 4) != 0
	switch kind {
	case 0, 1:
		return nil
	case 2:
		return Terrain_Ground{elevation = nil, clamped = clamped}
	}
	hills := support.arc_create(Hills{height = height, waves = waves, edge = edge})
	hills.elevation = {
		owner  = &hills.arc,
		vtable = &hills_vtable,
	}
	return Terrain_Ground{elevation = &hills.elevation, clamped = clamped}
}

// The drag in progress and the clock that holds the transform's.
Hand :: struct {
	cursor: Maybe(Screen_Coordinate),
	now:    i64, // In milliseconds past `base`.
	base:   time.Tick,
}

random_place :: proc(r: ^Rng, view: ^View) -> mln_style.Lat_Lng {
	if rng_below(r, 3) != 0 {
		near := view_center(view, .Unwrapped)
		lat := near.lat + rng_f64(r, -60.0, 60.0) / view_scale(view)
		lon := near.lon + rng_f64(r, -90.0, 90.0) / view_scale(view)
		return mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
	}
	lat := rng_f64(r, -80.0, 80.0)
	lon := rng_f64(r, -400.0, 400.0)
	return mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
}

random_limits :: proc(r: ^Rng) -> Camera_Limits {
	limits: Camera_Limits
	switch rng_below(r, 3) {
	case 0:
		limits = camera_limits_default()
	case 1:
		limits = camera_limits_fixed()
	case:
		limits = camera_limits_widest()
	}
	if rng_below(r, 3) == 0 {
		lat := rng_f64(r, -80.0, 70.0)
		lon := rng_f64(r, -200.0, 170.0)
		high := rng_f64(r, 1.0, 60.0)
		wide := rng_f64(r, 1.0, 200.0)
		sw := mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
		ne := mln_style.lat_lng_saturating(lat + high, lon + wide, .Unwrapped)
		limits.bounds = mln_style.lat_lng_bounds_hull(sw, ne)
	}
	switch rng_below(r, 6) {
	case 0:
		limits.constrain_mode = .None
	case 1:
		limits.constrain_mode = .Width_And_Height
	case 2:
		limits.constrain_mode = .Screen
	case:
		limits.constrain_mode = .Height_Only
	}
	if rng_below(r, 4) == 0 {
		limits.min_zoom = rng_f64(r, 0.0, 7.0)
		limits.max_zoom = limits.min_zoom + rng_f64(r, 0.0, 16.0)
	}
	switch rng_below(r, 6) {
	case 0:
		limits.bearing = Bearing_Limit_Locked {
			bearing = rng_f64(r, -180.0, 180.0),
		}
	case 1:
		limits.bearing = Bearing_Limit_Locked_Below {
			min_zoom = rng_f64(r, 0.0, 12.0),
			bearing  = 0.0,
		}
	case:
		limits.bearing = Bearing_Limit_Free{}
	}
	limits.globe_pan_mode = .Trackball if rng_below(r, 2) == 0 else .Turntable
	limits.elasticity = CAMERA_ELASTICITY_DEFAULT if rng_below(r, 3) == 0 else CAMERA_ELASTICITY_NONE
	return limits
}

// What a transform draws in, by the zoom: `kind` as the oracle's `resolver`
// counts them. The caller's to destroy.
make_resolver :: proc(kind: int, transition: f64) -> Projection_Resolver {
	resolver: Projection_Resolver
	switch kind {
	case 0:
		resolver = view_projection_mercator()
	case 1:
		resolver = view_projection_vertical_perspective()
	case 2:
		between, err := view_projection_between(
			mln_style.map_projection_vertical_perspective(),
			mln_style.map_projection_mercator(),
			transition,
		)
		assert(err == nil)
		resolver = between
	case 4:
		resolver = view_projection_single(mln_style.map_projection_identity())
	case:
		resolver = Projection_Resolver_By_Zoom(
			support.arc_closure_from_proc(proc(_: rawptr, zoom: f64, _: runtime.Allocator) -> View_Projection {
					return view_projection_vertical_perspective() if zoom < 5.0 else view_projection_mercator()
				}),
		)
	}
	return resolver
}

random_camera :: proc(r: ^Rng, view: ^View) -> Camera_Options {
	camera: Camera_Options
	if rng_below(r, 2) == 0 {
		camera.center = random_place(r, view)
	}
	if rng_below(r, 2) == 0 {
		if rng_below(r, 3) == 0 {
			camera.zoom = rng_f64(r, -1.0, 20.0)
		} else {
			camera.zoom = view_zoom(view) + rng_f64(r, -1.5, 1.5)
		}
	}
	if rng_below(r, 3) == 0 {
		camera.bearing = rng_f64(r, -200.0, 200.0)
	}
	if rng_below(r, 3) == 0 {
		camera.pitch = rng_f64(r, 0.0, 85.0)
	}
	if rng_below(r, 8) == 0 {
		camera.roll = rng_f64(r, -180.0, 180.0)
	}
	if rng_below(r, 8) == 0 {
		camera.center_altitude = rng_f64(r, -300.0, 4000.0)
	}
	if rng_below(r, 4) == 0 {
		camera.anchor = random_pixel(r, view_size(view))
	}
	return camera
}

// One step of a drag: a delta that holds the cursor, sometimes with a pinch,
// and its phase.
drag :: proc(transform: ^Transform, r: ^Rng, h: ^Hash, hand: ^Hand) {
	delta: Camera_Delta
	cursor, began := hand.cursor.?
	if !began {
		cursor = random_pixel(r, view_size(&transform.state.view))
	}
	x := rng_f64(r, -40.0, 40.0)
	y := rng_f64(r, -40.0, 40.0)
	to := Screen_Coordinate{cursor.x + x, cursor.y + y}
	if rng_below(r, 6) != 0 {
		delta.offset = Screen_Coordinate{x, y}
	}
	if rng_below(r, 3) == 0 {
		delta.scale = rng_f64(r, 0.8, 1.25)
	}
	if rng_below(r, 3) == 0 {
		delta.bearing = rng_f64(r, -10.0, 10.0)
	}
	if rng_below(r, 3) == 0 {
		delta.pitch = rng_f64(r, -10.0, 10.0)
	}
	moves := delta.offset != nil || delta.scale != nil || delta.bearing != nil || delta.pitch != nil
	if moves && rng_below(r, 5) != 0 {
		delta.anchor = to
	}
	delta.discrete = rng_below(r, 8) == 0
	hand.cursor = to
	delta.phase = .Update if began else .Begin
	switch rng_below(r, 8) {
	case 0:
		hand.cursor = nil
		delta.phase = .End
		if rng_below(r, 2) == 0 {
			release := CAMERA_RELEASE_DEFAULT
			release.pan = {x * 30.0, y * 30.0}
			release.zoom = rng_f64(r, -3.0, 3.0)
			release.bearing = rng_f64(r, -90.0, 90.0)
			release.pitch = rng_f64(r, -60.0, 60.0)
			release.pan_anchor = to
			release.zoom_anchor = to
			release.inferred = rng_below(r, 2) == 0
			delta.release = release
		}
	case 1:
		hand.cursor = nil
		delta.phase = .Cancel
	}
	id, err := transform_apply_camera_delta(transform, &delta)
	hash_bool(h, err == .None)
	if err == .None {
		hash_u64(h, u64(id))
	}
}

// The grids of a setting; one in ten sets has a grid that isn't valid. The
// caller's to destroy.
random_notches :: proc(r: ^Rng) -> Camera_Notches {
	notches := Camera_Notches {
		zoom    = make([dynamic]Notch),
		bearing = make([dynamic]Notch),
		pitch   = make([dynamic]Notch),
	}
	if rng_below(r, 2) == 0 {
		append(&notches.zoom, Notch{spacing = 0.25, offset = 0.1, kind = 1})
		append(&notches.zoom, Notch{spacing = 1.0, offset = 0.0, kind = 2})
	}
	if rng_below(r, 2) == 0 {
		append(&notches.bearing, Notch{spacing = 15.0, offset = 0.0, kind = 3})
	}
	if rng_below(r, 2) == 0 {
		append(&notches.pitch, Notch{spacing = 5.0, offset = 0.0, kind = 4})
	}
	if rng_below(r, 10) == 0 {
		append(&notches.pitch, Notch{spacing = -1.0, offset = 0.0, kind = 5})
	}
	return notches
}

// The animation of a path: its duration, easing curve and id, and, for a
// flight, its velocity, lowest zoom and longest duration.
path_animation :: proc(r: ^Rng) -> Animation_Options {
	animation: Animation_Options
	if rng_below(r, 3) != 0 {
		animation.duration = time.Duration(rng_below(r, 1500)) * time.Millisecond
	}
	if rng_below(r, 3) == 0 {
		x1 := rng_f64(r, 0.0, 1.0)
		y1 := rng_f64(r, -0.5, 1.5)
		x2 := rng_f64(r, 0.0, 1.0)
		y2 := rng_f64(r, -0.5, 1.5)
		animation.easing = mln_style.unit_bezier_make(x1, y1, x2, y2)
	}
	if rng_below(r, 3) == 0 {
		animation.velocity = rng_f64(r, 0.2, 8.0)
	}
	if rng_below(r, 3) == 0 {
		animation.min_zoom = rng_f64(r, 0.0, 16.0)
	}
	if rng_below(r, 4) == 0 {
		animation.max_duration = time.Duration(rng_below(r, 3000)) * time.Millisecond
	}
	if rng_below(r, 3) == 0 {
		animation.transition_id = u64(rng_below(r, 4))
	}
	return animation
}

// Random options with a focus and a field of view, a few invalid.
path_camera :: proc(r: ^Rng, view: ^View) -> Camera_Options {
	camera := random_camera(r, view)
	if rng_below(r, 5) == 0 {
		camera.fov = rng_f64(r, 10.0, 100.0)
	}
	if rng_below(r, 5) == 0 {
		x := rng_f64(r, 0.0, 1.02)
		y := rng_f64(r, 0.0, 1.02)
		camera.focus = Focus{x, y}
	}
	if rng_below(r, 60) == 0 {
		camera.pitch = math.nan_f64()
	}
	return camera
}

// The command `id` of a random source.
command_of :: proc(r: ^Rng, id: Maybe(Camera_Command_Id)) -> Command {
	source := Camera_Change_Source.Command
	switch rng_below(r, 5) {
	case 0:
		source = .Gesture
	case 1:
		source = .Momentum
	}
	zoom := rng_below(r, 2) == 0
	bearing := rng_below(r, 2) == 0
	return {id = id, source = source, parts = {zoom = zoom, bearing = bearing, pitch = zoom}}
}

// The operations that are hashed apart, as the oracle numbers and prints them.
Operation :: enum {
	Start,
	Ease,
	Fly,
	Limits,
	Bearing_Return,
	Cancel,
	Held,
	Drag,
	Advance,
	Close,
}

hash_held :: proc(h: ^Hash, held: []Maybe(Transform_Held_Locations_Result)) {
	for location in held {
		shown, ok := location.?
		hash_bool(h, ok)
		if ok {
			hash_lat_lng(h, shown.location)
			hash_f64s(h, shown.height)
		}
	}
}

// `camera`, or, for a transform at the seam, one near the antimeridian and zoom
// 5.
seam_camera :: proc(camera: Camera_Options, seam: bool, r: ^Rng) -> Camera_Options {
	camera := camera
	if seam {
		if camera.center != nil {
			latitude := rng_f64(r, -60.0, 60.0)
			longitude := rng_f64(r, 170.0, 190.0)
			camera.center = mln_style.lat_lng_saturating(latitude, longitude, .Unwrapped)
		}
		camera.zoom = rng_f64(r, 3.0, 7.0)
	}
	return camera
}

step :: proc(transform: ^Transform, op: Operation, r: ^Rng, h: ^Hash, hand: ^Hand, seam: bool) {
	switch op {
	case .Start:
	case .Ease:
		camera := seam_camera(path_camera(r, &transform.state.view), seam, r)
		animation := path_animation(r)
		id := transform_command(transform)
		transform_ease(transform, command_of(r, id), &camera, &animation)
		hash_u64(h, u64(id))
	case .Fly:
		camera := seam_camera(path_camera(r, &transform.state.view), seam, r)
		animation := path_animation(r)
		linear := rng_below(r, 4) == 0
		id := transform_command(transform)
		transform_fly(transform, command_of(r, id), &camera, &animation, linear)
		hash_u64(h, u64(id))
	case .Limits:
		camera := seam_camera(path_camera(r, &transform.state.view), seam, r)
		animation := path_animation(r)
		hash_u64(h, u64(transform_ease_to_limits(transform, &camera, &animation)))
	case .Bearing_Return:
		bearing := rng_f64(r, -200.0, 200.0)
		duration := time.Duration(rng_below(r, 600)) * time.Millisecond
		start: Maybe(time.Tick)
		if rng_below(r, 2) == 0 {
			start = time.tick_add(hand.base, time.Duration(hand.now + i64(rng_below(r, 50))) * time.Millisecond)
		}
		transform_ease_bearing_return(transform, bearing, duration, start)
	case .Cancel:
		switch rng_below(r, 6) {
		case 0:
			transform_cancel_transitions(transform)
		case 1:
			transform_cancel_elastic_transitions(transform)
		case 2:
			transform_cancel_bearing_return(transform)
		case 3:
			transform_cancel_transitions_for_gesture_begin(transform, nil)
		case 4:
			transform_cancel_transitions_for_gesture_begin(transform, u64(rng_below(r, 4)))
		case:
			hash_bool(h, transform_cancel_transitions_with_id(transform, u64(rng_below(r, 4))))
		}
	case .Held:
		held := transform_held_locations(transform, context.temp_allocator)
		hash_held(h, held)
		if rng_below(r, 3) == 0 && len(held) != 0 {
			held = held[:len(held) - 1]
		}
		if rng_below(r, 3) == 0 && len(held) != 0 {
			held[0] = nil
		}
		x := rng_f64(r, -20.0, 20.0)
		y := rng_f64(r, -20.0, 20.0)
		transform_move_held_pixels(transform, held, {x, y})
		moved := transform_held_locations(transform, context.temp_allocator)
		hash_held(h, moved)
	case .Drag:
		drag(transform, r, h, hand)
	case .Advance:
		hand.now += i64(rng_below(r, 400))
		now := time.tick_add(hand.base, time.Duration(hand.now) * time.Millisecond)
		transform_frame_clock_hold(&transform.frame_time, now)
		transform_update_transitions(transform, now if rng_below(r, 20) != 0 else nil)
	case .Close:
		animation := Animation_Options {
			duration = time.Duration(rng_below(r, 100)) * time.Millisecond,
		}
		id := Camera_Command_Id(1000)
		transform_join_ends(transform, id, u32(rng_below(r, 4)))
		transform_end_unstarted(transform, id, &animation, .Replaced)
		transform_close(transform)
	}
}

// What the scheduler answers of its tracks.
hash_tracks :: proc(h: ^Hash, transform: ^Transform, r: ^Rng, hand: ^Hand) {
	now := time.tick_add(hand.base, time.Duration(hand.now + i64(rng_below(r, 200))) * time.Millisecond)
	bearing := rng_f64(r, -3.0, 3.0)
	hash_f64s(h, f64(transform_end_zoom(transform)))
	hash_lat_lng(h, transform_end_center(transform))
	hash_bool(h, transform_in_transition(transform))
	hash_bool(h, transform_is_settling_limits(transform))
	hash_bool(h, transform_has_bearing_return_transition(transform))
	hash_bool(h, transform_center_follows_a_path(transform))
	hash_bool(h, transform_is_easing_bearing_to(transform, bearing))
	hash_bool(h, transform_is_easing_bearing_to(transform, view_bearing_rad(&transform.state.view)))
	hills := Hills {
		height = 3000.0,
		waves  = 64.0,
		edge   = -1.0,
	}
	hills.elevation.vtable = &hills_vtable
	pose := view_params(&transform.state.view).pose
	for &track in transform.tracks {
		for fields in ([3]Camera_Fields{track.fields, track.coupled_fields, track.moving_fields}) {
			hash_u64(h, u64(transmute(u8)fields))
		}
		hash_bool(h, track_is_command(&track))
		hash_bool(h, track_is_spring(&track))
		hash_lat_lng(h, track_end_center(&track, &transform.state, &pose, &hills.elevation))
		velocity := track_velocity(&track)
		hash_f64s(h, velocity.pan.x, velocity.pan.y, velocity.zoom, velocity.bearing, velocity.pitch)
		hash_f64s(h, track_share(&track, now), track_share(&track, nil))
		hash_u64(h, u64(track_remaining(&track, now)))
		hash_u64(h, u64(track_elapsed(&track, now)))
	}
}

STEPS :: 20

// What the transforms of a group have in common.
Group :: struct {
	count:   int,
	seed:    u64,
	// The kind of resolver that every transform has, nil for one drawn each
	// time.
	fixed:   Maybe(int),
	// Elastic limits of a narrow zoom, and mostly drags.
	elastic: bool,
	// Walled where flat, and near the antimeridian and zoom 5, where kind 3's
	// projection changes.
	seam:    bool,
}

// One transform of the oracle's `paths`: its setup, then each operation.
run_path :: proc(t: ^testing.T, group: Group, r: ^Rng, h: ^[Operation]Hash) {
	transform := transform_make(.Screen if rng_below(r, 4) == 0 else .Height_Only)
	defer transform_destroy(&transform)
	hand := Hand {
		base = mln_style.clock_now(nil),
	}
	transform_frame_clock_hold(&transform.frame_time, hand.base)
	width := u32(200 + rng_below(r, 1200))
	height := u32(200 + rng_below(r, 900))
	size := mln_style.Size{0, height} if rng_below(r, 50) == 0 else mln_style.Size{width, height}
	hash_bool(&h[.Start], transform_resize(&transform, size) == nil)
	padding := random_insets(r)
	transform_set_frame(&transform, &padding, .Center, .Upwards)
	kind := group.fixed.? or_else rng_below(r, 4)
	transition := rng_f64(r, 0.0, 1.0)
	transform_set_projection(&transform, make_resolver(kind, transition))
	ground := random_terrain(r)
	if rng_below(r, 3) == 0 {
		transform_set_terrain(&transform, ground)
	} else if terrain, has_terrain := &ground.?; has_terrain {
		terrain_ground_destroy(terrain)
	}
	if rng_below(r, 2) == 0 {
		testing.expect(t, transform_set_detents(&transform, {DETENT_ZOOM, DETENT_BEARING, DETENT_PITCH}) == nil)
	}
	hash_bool(&h[.Start], transform_set_notches(&transform, random_notches(r)) == nil)
	limits := random_limits(r)
	if limit, locks := &limits.bearing.(Bearing_Limit_Locked_Below); locks {
		limit.bearing = rng_f64(r, -180.0, 180.0)
	}
	if group.elastic {
		limits.elasticity = CAMERA_ELASTICITY_DEFAULT
		limits.min_zoom = rng_f64(r, 3.0, 7.0)
		limits.max_zoom = limits.min_zoom + rng_f64(r, 0.0, 2.0)
	}
	if group.seam {
		limits.bounds = nil
		limits.constrain_mode = .Width_And_Height
		limits.min_zoom = 0.0
		limits.max_zoom = 22.0
	}
	if group.elastic || group.seam || rng_below(r, 3) != 0 {
		camera, moves, err := transform_limit_destination(&transform, &limits, false)
		hash_bool(&h[.Start], err == nil)
		if err == nil && moves {
			transform_ease_to_limits(&transform, &camera, &Animation_Options{})
		}
	}
	start := seam_camera(path_camera(r, &transform.state.view), group.seam, r)
	transform_jump_to(&transform, &start)
	hash_transform(&h[.Start], &transform)
	for index in 0 ..= STEPS {
		op := Operation.Close
		if index != STEPS {
			switch rng_below(r, 32 if group.elastic else 16) {
			case 0 ..< 3:
				op = .Ease
			case 3 ..< 6:
				op = .Fly
			case 6:
				op = .Limits
			case 7:
				op = .Bearing_Return
			case 8:
				op = .Cancel
			case 9:
				op = .Held
			case 10, 11, 16 ..< 24:
				op = .Drag
			case:
				op = .Advance
			}
		}
		step(&transform, op, r, &h[op], &hand, group.seam)
		hash_transform(&h[op], &transform)
		hash_tracks(&h[op], &transform, r, &hand)
	}
}

expect_paths :: proc(t: ^testing.T, group: Group, expected: [Operation]Hash) {
	r := Rng(group.seed)
	h: [Operation]Hash
	for &hash in h {
		hash = HASH_START
	}
	for _ in 0 ..< group.count {
		defer free_all(context.temp_allocator)
		run_path(t, group, &r, &h)
	}
	for hash, op in h {
		testing.expectf(t, testkit.golden_hash(hash, expected[op]), "%v: got %#16x, not %#16x", op, hash, expected[op])
	}
}

@(test)
port__camera_motion__commands_on_the_flat_map_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_paths(
		t,
		{count = 3000, seed = 0x7234_5678_9abc_def1, fixed = 0},
		{
			.Start = 0xccf9315810e3db97,
			.Ease = 0x636d10ff630cf22c,
			.Fly = 0x277e9a361a1b0411,
			.Limits = 0x4357e2c0b5c0bcf7,
			.Bearing_Return = 0x518f3a3a736f5db8,
			.Cancel = 0x82785f8d262b18c7,
			.Held = 0x64af8f4fb2acc9bc,
			.Drag = 0x1e3e7140e77ffb86,
			.Advance = 0x30471c809de87c24,
			.Close = 0x9c939d01f7dc17cc,
		},
	)
}

@(test)
port__camera_motion__commands_on_the_globe_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_paths(
		t,
		{count = 2000, seed = 0x8234_5678_9abc_def1, fixed = 1},
		{
			.Start = 0xf517eeb7ecfd53da,
			.Ease = 0x40a6cc16c7f11df5,
			.Fly = 0xc5aa453162aea447,
			.Limits = 0x8cccce43cf748d5a,
			.Bearing_Return = 0x16a0979b7c806bc0,
			.Cancel = 0xdf3db8ffde129db0,
			.Held = 0x4e940e632f3b7a94,
			.Drag = 0x0e2d514a13ecd0de,
			.Advance = 0x89e5f64af6961b6e,
			.Close = 0xde6f0cb065ebacb0,
		},
	)
}

@(test)
port__camera_motion__commands_in_a_registered_projection_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_paths(
		t,
		{count = 1000, seed = 0xb234_5678_9abc_def1, fixed = 4},
		{
			.Start = 0x8002d914f2bd9c64,
			.Ease = 0xb1cbbc0a203fdf59,
			.Fly = 0x086802b9e6a3bb3b,
			.Limits = 0x9e136be12b8b7cbe,
			.Bearing_Return = 0x3c944d2746db4219,
			.Cancel = 0x7a27f7f20334293f,
			.Held = 0x40df6c5f78b4cce9,
			.Drag = 0x4370ed4f4ee4b63d,
			.Advance = 0x2fe4a56aa9af32b9,
			.Close = 0xb0cd7ba4cc9fb593,
		},
	)
}

@(test)
port__camera_motion__commands_across_the_projections_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_paths(
		t,
		{count = 3000, seed = 0x9234_5678_9abc_def1},
		{
			.Start = 0x9be7e34360cef457,
			.Ease = 0x2570cd958f37886c,
			.Fly = 0xe1b447de786e0e22,
			.Limits = 0x09b0eb313f673a70,
			.Bearing_Return = 0x4d9f17fe11fcbec2,
			.Cancel = 0xa9295aeaac543f62,
			.Held = 0xa0d7036e02ab43e7,
			.Drag = 0x56989d92400c9f57,
			.Advance = 0x213f59c008f5fd5a,
			.Close = 0xb4418bdc9afe51d2,
		},
	)
}

@(test)
port__camera_motion__commands_among_elastic_drags_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_paths(
		t,
		{count = 3000, seed = 0xc234_5678_9abc_def1, elastic = true},
		{
			.Start = 0xfd16ef3dcaef4b77,
			.Ease = 0x0c217c78fe358898,
			.Fly = 0x51ecf0ae1e54c161,
			.Limits = 0xea3140e00532affb,
			.Bearing_Return = 0x4d00816ed3b3865c,
			.Cancel = 0x9d0ca347e193af38,
			.Held = 0x94bbb10f29e8f84d,
			.Drag = 0x66458e5a6683056a,
			.Advance = 0xe5aed435aa2e6488,
			.Close = 0x90187e44efedb47a,
		},
	)
}

@(test)
port__camera_motion__commands_at_the_antimeridian_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_paths(
		t,
		{count = 3000, seed = 0xd234_5678_9abc_def1, fixed = 3, seam = true},
		{
			.Start = 0x0a265c2b9e0f5a47,
			.Ease = 0xc52d6e64b2b38d31,
			.Fly = 0xa2e73fba3656eed4,
			.Limits = 0x3ad6ac19505cbba5,
			.Bearing_Return = 0x3d44a9d7d9adc7d0,
			.Cancel = 0xb2924aea8e66e825,
			.Held = 0xd6f94298847d6d41,
			.Drag = 0x5d5b6cc1da45d8f4,
			.Advance = 0x1a9daf7dcf8bfa76,
			.Close = 0x8fe80f0da5de550f,
		},
	)
}

@(test)
port__camera_motion__turns_of_the_globe_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	r, h := Rng(0xa234_5678_9abc_def1), HASH_START
	for _ in 0 ..< 4000 {
		defer free_all(context.temp_allocator)
		params := random_params(&r, view_projection_vertical_perspective())
		limits := camera_limits_default()
		state := transform_state_from_parts(params, &limits)
		defer transform_state_destroy(&state)
		view := &state.view
		start := Center_And_Bearing{view_center(view, .Unwrapped), rng_f64(&r, -180.0, 180.0)}
		center := random_place(&r, view)
		end := Center_And_Bearing{center, rng_f64(&r, -180.0, 180.0)}
		path := path_turn(view, start, end)
		defer path_destroy(&path)
		for _ in 0 ..< 3 {
			time_ := rng_f64(&r, 0.0, 1.0)
			key := path_sample(&path, &state, time_)
			hash_lat_lng(&h, mln_style.Lat_Lng(key.center))
			hash_f64s(&h, f64(key.zoom), key.bearing, key.pitch, key.roll, key.fov)
			hash_f64s(&h, key.center_altitude, key.focus.x, key.focus.y, path_share(&path, time_))
			path_shift_longitude(&path, 360.0 * f64(rng_below(&r, 3) - 1))
		}
	}
	testing.expectf(t, testkit.golden_hash(h, 0xc3ba8c7ff9277dc6), "got %#16x", h)
}

// What the random commands don't reach

// A command split into parts ends once, with the worst of their ends, in the
// order cancelled, closed, replaced, completed.
@(test)
port__camera_motion__a_joined_command_ends_once_with_the_worst_outcome :: proc(t: ^testing.T) {
	testkit.begin(t)
	ORDER :: [4]Transition_Outcome{.Completed, .Replaced, .Closed, .Cancelled}
	for first, i in ORDER {
		for second, j in ORDER {
			ledger := command_ledger_default()
			defer command_ledger_destroy(&ledger)
			id := Camera_Command_Id(3)
			command_ledger_join_ends(&ledger, id, 2)
			expect_absent(t, command_ledger_resolve_end(&ledger, id, u64(9), {outcome = first}))
			other, other_some := command_ledger_resolve_end(&ledger, Camera_Command_Id(4), nil, {outcome = .Closed})
			testing.expect(t, other_some && other.end.outcome == .Closed, "a command that is not joined ends at once")
			end, ok := command_ledger_resolve_end(&ledger, id, u64(9), {outcome = second})
			testing.expect(t, ok && end.command == id && end.transition_id == u64(9))
			worst := ORDER
			testing.expect_value(t, end.end.outcome, worst[max(i, j)])
			expect_absent(t, command_ledger_resolve_end(&ledger, nil, nil, {}))
			later, later_some := command_ledger_resolve_end(&ledger, id, nil, {outcome = .Completed})
			testing.expect(t, later_some && later.end.outcome == .Completed, "the join is used up")
			command_ledger_join_ends(&ledger, nil, 2)
			_, unjoined := command_ledger_resolve_end(&ledger, Camera_Command_Id(0), nil, {})
			testing.expect(t, unjoined, "no command joins no ends")

			// So does a group of tracks.
			group := command_ledger_open_group(&ledger, id, nil, {}, nil, 2)
			expect_absent(t, command_ledger_finish_track(&ledger, group, first))
			testing.expect_value(t, command_ledger_group_live(&ledger, group), 1)
			finished, done := command_ledger_finish_track(&ledger, group, second)
			testing.expect(t, done && finished.outcome == worst[max(i, j)])
			expect_absent(t, command_ledger_finish_track(&ledger, group, second))
		}
	}
}

@(test)
port__camera_motion__a_finished_spring_is_none_and_only_paths_are_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	track := Track {
		kind = Track_Kind_Pan_Spring{},
	}
	testing.expect(t, track_is_spring(&track) && !track_is_command(&track) && !track_is_path(&track))
	track.finished = true
	testing.expect(t, !track_is_spring(&track))
	track = Track {
		kind = Scalar_Track{phase = Scalar_Phase_Spring{}},
	}
	testing.expect(t, track_is_spring(&track) && !track_is_command(&track))
	track.finished = true
	testing.expect(t, !track_is_spring(&track))
}

// A bearing whole turns away from a path's end is the end's.
@(test)
port__camera_motion__a_bearing_is_eased_to_in_any_turn :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := fixed_sized(800, 600)
	defer transform_destroy(&transform)
	_ = start_clock(&transform)
	animation := linear_second()
	transform_ease_to(&transform, &Camera_Options{bearing = 90.0}, &animation)
	for turns in ([3]f64{-1.0, 0.0, 1.0}) {
		testing.expect(t, transform_is_easing_bearing_to(&transform, math.PI / 2.0 + turns * math.TAU))
	}
	testing.expect(t, !transform_is_easing_bearing_to(&transform, math.PI / 2.0 + 1e-3))
}

// An anchor above the square of a registered projection, which the map shows as
// it shows the sky, holds no location, without an error in the log.
@(test)
port__camera_motion__an_anchor_outside_the_map_is_no_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := fixed_sized(800, 600)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_single(mln_style.map_projection_identity()))
	transform_jump_to(&transform, &Camera_Options{center = ll(90.0, 0.0), zoom = 2.0})
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	testing.expect(t, transform_resolve_conditioned_anchor(&transform, {400.0, -50.0}, true, false, false) == nil)
	testing.expect(t, transform_resolve_conditioned_anchor(&transform, {400.0, 590.0}, true, false, false) != nil)
	testing.expect_value(t, log_capture_unchecked_count(&logs), 0)
}

// A held location that projects to no pixel leaves its pixel to move with the
// view's own shift.
@(test)
port__camera_motion__a_held_pixel_that_projects_nowhere_shifts :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(800, 600)
	defer transform_destroy(&transform)
	transform.gesture.elastic_anchor = Screen_Coordinate{100.0, 200.0}
	held := transform_held_locations(&transform, context.temp_allocator)
	location, ok := held[0].?
	testing.expect(t, ok)
	location.height = math.INF_F64
	transform_move_held_pixels(&transform, {location}, {5.0, -7.0})
	testing.expect_value(t, transform.gesture.elastic_anchor.?, Screen_Coordinate{105.0, 193.0})
}

// The pan glide of another command doesn't hide the anchor of a glide that a
// gesture interrupts by its id.
@(test)
port__camera_motion__an_interrupted_glide_leaves_its_anchor :: proc(t: ^testing.T) {
	testkit.begin(t)
	for same in ([2]bool{false, true}) {
		transform := sized(800, 600)
		defer transform_destroy(&transform)
		anchor := Screen_Coordinate{10.0, 20.0}
		kinds := [2]Track_Kind{Track_Kind_Pan_Glide{}, Scalar_Track{anchor = anchor}}
		for kind, i in kinds {
			id := u64(7) if i == 1 || same else u64(8)
			group := command_ledger_open_group(&transform.ledger, nil, id, {}, nil, 1)
			append(&transform.tracks, Track{group = group, fields = {.Center}, kind = kind})
		}
		transform_cancel_transitions_for_gesture_begin(&transform, u64(7))
		testing.expect_value(t, len(transform.tracks), 0 if same else 1)
		kept, ok := transform.gesture.elastic_anchor.?
		testing.expect(t, ok != same && (same || kept == anchor))
	}
}

// A zoom that a projection can't give lands on the path's own.
@(test)
port__camera_motion__a_path_without_a_zoom_takes_its_last :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(800, 600)
	defer transform_destroy(&transform)
	_ = start_clock(&transform)
	animation := linear_second()
	transform_ease_to(&transform, &Camera_Options{center = ll(1.0, 1.0), zoom = 3.0}, &animation)
	track, ok := transform.tracks[0].kind.(^Path_Track)
	testing.expect(t, ok)
	track.path.start_zoom = Apparent_Zoom(math.nan_f64())
	key := path_sample(&track.path, &transform.state, 0.5)
	testing.expect_value(t, f64(key.zoom), 3.0)
}

// A snap that waits for the other parts of its release completes where a command
// takes its field; alone it was replaced.
@(test)
port__camera_motion__a_waiting_snap_that_is_taken_completes :: proc(t: ^testing.T) {
	testkit.begin(t)
	for parts in u32(1) ..= 2 {
		transform := sized(800, 600)
		defer transform_destroy(&transform)
		group := command_ledger_open_group(&transform.ledger, nil, nil, {}, nil, parts)
		append(
			&transform.tracks,
			Track{group = group, fields = {.Zoom}, kind = Scalar_Track{phase = Scalar_Phase_Pending_Snap{}}},
		)
		groups, interrupted := transform_release_fields(&transform, {.Zoom})
		defer delete(groups)
		testing.expect(t, !interrupted && len(transform.tracks) == 0)
		if parts == 1 {
			testing.expect(t, len(groups) == 1 && groups[0].outcome == .Replaced)
		} else {
			finished, done := command_ledger_finish_track(&transform.ledger, group, .Completed)
			testing.expect(t, len(groups) == 0 && done && finished.outcome == .Completed)
		}
	}
}

// A gesture that interrupts a spring takes the camera where it is, past the
// limits; one that interrupts an ease to the limits finds it within them.
@(test)
port__camera_motion__an_interrupted_spring_stays_past_the_limits :: proc(t: ^testing.T) {
	testkit.begin(t)
	for springs in ([2]bool{true, false}) {
		transform := fixed_sized(800, 600)
		defer transform_destroy(&transform)
		err := limit(&transform, proc(limits: ^Camera_Limits) {
			limits.elasticity = CAMERA_ELASTICITY_DEFAULT
			limits.max_zoom = 4.0
		})
		testing.expect(t, err == nil)
		pose := view_params(&transform.state.view).pose
		pose.scale = zoom_scale(4.5)
		transform_state_commit_pose(&transform.state, pose, {.Zoom}, AXIS_REGIMES_PHYSICAL, nil)
		testing.expect_value(t, view_zoom(&transform.state.view), 4.5)
		if springs {
			group := command_ledger_open_group(&transform.ledger, nil, nil, {}, nil, 1)
			kind := Scalar_Track {
				axis  = .Zoom,
				phase = Scalar_Phase_Spring{},
			}
			append(&transform.tracks, Track{group = group, fields = {.Zoom}, kind = kind})
		} else {
			_ = start_clock(&transform)
			animation := linear_second()
			transform_ease_to_limits(&transform, &Camera_Options{zoom = 4.0}, &animation)
		}
		transform_cancel_transitions_for_gesture_begin(&transform, nil)
		testing.expect_value(t, len(transform.tracks), 0)
		testing.expect_value(t, view_zoom(&transform.state.view), 4.5 if springs else 4.0)
	}
}

// A path over the flat map goes on in the copy of the world that the camera
// moved to.
@(test)
port__camera_motion__a_path_moves_with_its_copy_of_the_world :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(800, 600)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, 20.0), zoom = 5.0})
	_ = start_clock(&transform)
	animation := linear_second()
	transform_ease_to(&transform, &Camera_Options{center = ll(20.0, 30.0)}, &animation)
	track := &transform.tracks[0]
	for at in ([3]f64{0.0, 0.5, 1.0}) {
		before, _ := track_keyframe(track, &transform.state, at)
		transform_shift_tracks_longitude(&transform, -360.0)
		after, _ := track_keyframe(track, &transform.state, at)
		transform_shift_tracks_longitude(&transform, 360.0)
		from := mln_style.Lat_Lng(before.center)
		to := mln_style.Lat_Lng(after.center)
		testing.expect_value(t, to.lat, from.lat)
		testkit.expect_abs_diff_eq(t, to.lon, from.lon - 360.0, epsilon = 1e-9)
	}
}
