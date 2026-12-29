package mln_engine

import "core:math"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Animated camera commands: easing and Van Wijk & Nuij flights.

// Free it with `path_destroy`.
@(private)
Path :: struct {
	ground:     Ground_Path,
	flight:     Maybe(Flight),
	from:       Keyframe,
	to:         Keyframe,
	// Interpolate in the projection in which the path began, even if
	// individual frames cross a projection boundary.
	projection: View_Projection, // Owned.
	start_zoom: Apparent_Zoom,
	end_zoom:   Apparent_Zoom,
}

@(private)
path_destroy :: proc(self: ^Path) {
	view_projection_destroy(&self.projection)
	self^ = {}
}

@(private = "file")
Ground_Path :: union #no_nil {
	Ground_Path_Endpoint,
	Ground_Path_Plane,
	Ground_Path_Globe,
	Ground_Path_Turn,
}

@(private = "file")
Ground_Path_Endpoint :: struct {}

@(private = "file")
Ground_Path_Plane :: struct {
	start:     [2]f64,
	end:       [2]f64,
	scale:     f64,
	lon_shift: f64,
}

@(private = "file")
Ground_Path_Globe :: struct {
	latitude:  f64,
	longitude: f64,
	anchored:  bool,
}

@(private = "file")
Ground_Path_Turn :: struct {
	start: Center_And_Bearing,
	end:   Center_And_Bearing,
}

@(private = "file")
Flight :: struct {
	rho:      f64,
	length:   f64,
	r0:       f64,
	span:     f64,
	distance: f64,
	close:    bool,
	linear:   bool,
	lock:     Maybe(Bearing_Lock),
}

@(private = "file")
Bearing_Lock :: struct {
	enter:  f64,
	exit:   f64,
	locked: f64,
	first:  f64,
	last:   f64,
}

// The distance between a path's ends along the globe's surface, in pixels.
@(private = "file")
surface_distance :: proc(path: ^Path, state: ^Transform_State) -> f64 {
	from := mln_style.Lat_Lng(path.from.center)
	to := mln_style.Lat_Lng(path.to.center)
	return vertical_perspective_projection_surface_distance_pixels(view_globe_radius(&state.view), &from, &to)
}

// Solves the Van Wijk & Nuij flight curve, sized to the visible area.
@(private = "file")
flight_solve :: proc(
	path: ^Path,
	state: ^Transform_State,
	animation: ^Animation_Options,
	linear: bool,
) -> (
	flight: Flight,
	duration: time.Duration,
	apex_apparent_zoom: Apparent_Zoom,
) {
	visible := view_visible_area(&state.view)
	w0 := support.max_num(screen_rect_width(&visible), screen_rect_height(&visible))
	w1 := w0 / zoom_scale(f64(path.end_zoom - path.start_zoom))
	u1: f64
	is_globe := false
	switch &ground in path.ground {
	case Ground_Path_Endpoint:
		u1 = 0.0
	case Ground_Path_Plane:
		u1 = support.hypot(ground.end.x - ground.start.x, ground.end.y - ground.start.y)
	case Ground_Path_Globe:
		is_globe = true
		u1 = surface_distance(path, state)
	case Ground_Path_Turn:
		u1 = surface_distance(path, state)
	}

	rho := 1.42
	lat := path.to.center.lat
	if is_globe || animation.min_zoom != nil || linear {
		domain := transform_state_domain(state)
		floor := camera_domain_min_zoom(&domain)
		requested := floor if is_globe else path.start_zoom
		if zoom, ok := animation.min_zoom.?; ok {
			requested = view_projection_apparent_zoom(&path.projection, Mercator_Zoom(zoom), lat)
		}
		ceiling := view_projection_apparent_zoom(&path.projection, Mercator_Zoom(state.limits.max_zoom), lat)
		min_zoom := support.min_num(
			support.max_num(support.min_num(support.min_num(requested, path.start_zoom), path.end_zoom), floor),
			ceiling,
		)
		if u1 != 0.0 {
			curve := math.sqrt(w0 / zoom_scale(f64(min_zoom - path.start_zoom)) / u1 * 2.0)
			rho = support.min_num(rho, curve) if is_globe else curve
		} else if !is_globe {
			rho = 1.0
		}
	}

	rho2 := rho * rho
	r :: proc(sign, w, w0, w1, u1, rho2: f64) -> f64 {
		b := (w1 * w1 - w0 * w0 + sign * rho2 * rho2 * u1 * u1) / (2.0 * w * rho2 * u1)
		return support.ln(math.sqrt(b * b + 1.0) - b)
	}
	r0, r1 := math.INF_F64, math.INF_F64
	if u1 != 0.0 {
		r0, r1 = r(1.0, w0, w0, w1, u1, rho2), r(-1.0, w1, w0, w1, u1, rho2)
	}
	close := abs(u1) < 1e-6 || !support.is_finite(r0) || !support.is_finite(r1)
	total_s := abs(support.ln(w1 / w0)) / rho if close else (r1 - r0) / rho

	if given, ok := animation.duration.?; ok {
		duration = given
	} else {
		velocity := 1.2
		if v, has_velocity := animation.velocity.?; has_velocity {
			velocity = v / rho
		}
		duration = nanos_from_secs(total_s / velocity) or_else 0
	}
	if longest, ok := animation.max_duration.?; ok && !linear && duration > longest {
		duration = 0
	}

	has_arc_apex := !linear && !close && r0 < 0.0 && r1 > 0.0
	if has_arc_apex {
		apex_apparent_zoom = path.start_zoom + Apparent_Zoom(scale_zoom(1.0 / support.cosh(r0)))
	} else {
		apex_apparent_zoom = support.min_num(path.start_zoom, path.end_zoom)
	}

	lock: Maybe(Bearing_Lock)
	if limit, ok := state.limits.bearing.(Bearing_Limit_Locked_Below); ok && has_arc_apex && total_s > 0.0 {
		threshold := view_projection_apparent_for_ground(&path.projection, Ground_Zoom(limit.min_zoom))
		if apex_apparent_zoom < threshold {
			locked := mln_style.deg2rad(limit.bearing)
			rotates :=
				abs(mln_style.wrap(path.from.bearing - locked, -math.PI, math.PI)) > 1e-6 ||
				abs(mln_style.wrap(path.to.bearing - locked, -math.PI, math.PI)) > 1e-6
			if rotates {
				d := support.acosh(
					support.max_num(support.cosh(r0) / zoom_scale(f64(path.start_zoom - threshold)), 1.0),
				)
				lock = Bearing_Lock {
					enter  = support.clamp_nan((-r0 - d) / (rho * total_s), 0.0, 1.0),
					exit   = support.clamp_nan((-r0 + d) / (rho * total_s), 0.0, 1.0),
					locked = locked,
					first  = normalize_angle(locked, path.from.bearing),
					last   = normalize_angle(locked, path.to.bearing),
				}
			}
		}
	}
	flight = {
		rho      = rho,
		length   = total_s,
		r0       = r0,
		span     = w0,
		distance = u1,
		close    = close,
		linear   = linear,
		lock     = lock,
	}
	return flight, duration, apex_apparent_zoom
}

@(private = "file")
flight_along :: proc(self: ^Flight, t: f64) -> f64 {
	if self.close || t == 1.0 {
		return t
	}
	return(
		self.span *
		(support.cosh(self.r0) * support.tanh(self.r0 + self.rho * (t * self.length)) - support.sinh(self.r0)) /
		(self.rho * self.rho) /
		self.distance \
	)
}

// Returns memory from `allocator`; free it with `path_destroy`.
@(private, require_results)
path_turn :: proc(view: ^View, start, end: Center_And_Bearing, allocator := context.allocator) -> Path {
	z := view_apparent_zoom(view)
	cur := keyframe_of(view)
	return {
		projection = view_projection_clone(&view_params(view).projection, allocator),
		ground = Ground_Path_Turn{start = start, end = end},
		from = cur,
		to = cur,
		start_zoom = z,
		end_zoom = z,
	}
}

@(private)
path_share :: proc(self: ^Path, t: f64) -> f64 {
	if flight, ok := &self.flight.?; ok {
		return flight_along(flight, t)
	}
	return t
}

@(private = "file")
shifted_longitude :: proc(ll: mln_style.Lat_Lng, delta: f64) -> mln_style.Lat_Lng {
	return mln_style.lat_lng_saturating(ll.lat, ll.lon + delta, .Unwrapped)
}

@(private)
path_shift_longitude :: proc(self: ^Path, delta: f64) {
	self.from.center = mln_style.Unwrapped_Lat_Lng(shifted_longitude(mln_style.Lat_Lng(self.from.center), delta))
	self.to.center = mln_style.Unwrapped_Lat_Lng(shifted_longitude(mln_style.Lat_Lng(self.to.center), delta))
	switch &ground in self.ground {
	case Ground_Path_Endpoint, Ground_Path_Globe:
	case Ground_Path_Plane:
		ground.lon_shift += delta
	case Ground_Path_Turn:
		ground.start.center = shifted_longitude(ground.start.center, delta)
		ground.end.center = shifted_longitude(ground.end.center, delta)
	}
}

@(private)
path_sample :: proc(self: ^Path, state: ^Transform_State, t: f64) -> Keyframe {
	if ground, ok := &self.ground.(Ground_Path_Turn); ok {
		camera := vertical_perspective_projection_interpolate_camera(&ground.start, &ground.end, t)
		// Sample the turn at its original size, independent of earlier frames.
		turn := transform_state_resolve_center_at_apparent_zoom(state, camera.center, self.start_zoom)
		defer resolved_pose_destroy(&turn)
		frame := keyframe_of(&state.view)
		frame.center = mln_style.Unwrapped_Lat_Lng(resolved_pose_center(&turn))
		frame.zoom = resolved_pose_zoom(&turn)
		frame.bearing = mln_style.deg2rad(camera.bearing)
		return frame
	}
	a, b := &self.from, &self.to
	flight, has_flight := &self.flight.?
	travel := path_share(self, t)
	along := 0.0 if has_flight && flight.close && t != 1.0 else travel
	apparent: Apparent_Zoom
	if has_flight && !flight.linear && !flight.close {
		apparent =
			self.start_zoom +
			Apparent_Zoom(
				scale_zoom(support.cosh(flight.r0 + flight.rho * (t * flight.length)) / support.cosh(flight.r0)),
			)
	} else {
		apparent = interpolate(self.start_zoom, self.end_zoom, t)
	}
	center: Maybe(mln_style.Lat_Lng)
	zoom: Mercator_Zoom
	if globe, is_globe := &self.ground.(Ground_Path_Globe); is_globe && globe.anchored {
		at := view_center(&state.view, .Unwrapped)
		center = at
		zoom = view_projection_zoom_for_apparent(&self.projection, apparent, at.lat)
	} else if t == 1.0 {
		center = mln_style.Lat_Lng(b.center)
		zoom = b.zoom
	} else {
		switch &ground in self.ground {
		case Ground_Path_Globe:
			frac := along
			if !has_flight {
				frac =
					t *
					math.pow(support.clamp_nan(zoom_scale(f64(self.end_zoom - self.start_zoom)), 0.5, 2.0), 1.0 - t)
			}
			from := mln_style.Lat_Lng(a.center)
			at := vertical_perspective_projection_interpolate_lat_lng(&from, ground.latitude, ground.longitude, frac)
			center = at
			if !has_flight && a.zoom == b.zoom {
				zoom = a.zoom
			} else {
				zoom = view_projection_zoom_for_apparent(&self.projection, apparent, at.lat)
			}
		case Ground_Path_Plane:
			point := interpolate(ground.start, ground.end, along)
			center = frame_unproject(view_projection_world(&self.projection), &point, ground.scale, .Unwrapped)
			if at, ok := center.?; ok && ground.lon_shift != 0.0 {
				center = shifted_longitude(at, ground.lon_shift)
			}
			zoom = view_projection_zoom_for_apparent(&self.projection, apparent, 0.0)
		case Ground_Path_Endpoint, Ground_Path_Turn:
			center = mln_style.Lat_Lng(b.center)
			zoom = b.zoom
		}
	}
	bearing: f64
	lock := flight.lock if has_flight else nil
	if locks, ok := lock.?; ok {
		if t < locks.enter && locks.enter > 1e-9 {
			bearing = interpolate(a.bearing, locks.first, t / locks.enter)
		} else if t > locks.exit && 1.0 - locks.exit > 1e-9 {
			bearing = interpolate(locks.last, b.bearing, (t - locks.exit) / (1.0 - locks.exit))
		} else {
			bearing = locks.locked
		}
	} else {
		bearing = interpolate(a.bearing, b.bearing, t)
	}
	at, has_center := center.?
	return {
		center = mln_style.Unwrapped_Lat_Lng(at) if has_center else view_center_unwrapped(&state.view),
		zoom = b.zoom if math.is_nan(f64(zoom)) else zoom,
		center_altitude = interpolate(a.center_altitude, b.center_altitude, travel),
		bearing = mln_style.wrap(bearing, -math.PI, math.PI),
		focus = Focus{interpolate(a.focus.x, b.focus.x, t), interpolate(a.focus.y, b.focus.y, t)},
		pitch = interpolate(a.pitch, b.pitch, t),
		roll = interpolate(a.roll, b.roll, t),
		fov = interpolate(a.fov, b.fov, t),
	}
}

@(private = "file")
Travel :: enum {
	Ease,
	Timed,
	Fly,
}

when ODIN_TEST {
	@(private)
	transform_ease_to :: proc(
		self: ^Transform,
		camera: ^Camera_Options,
		animation: ^Animation_Options,
	) -> Camera_Command_Id {
		id := transform_command(self)
		transform_ease(self, Command{id = id}, camera, animation)
		return id
	}
}

@(private)
transform_ease_to_limits :: proc(
	self: ^Transform,
	camera: ^Camera_Options,
	animation: ^Animation_Options,
) -> Camera_Command_Id {
	id := transform_command(self)
	transform_ease_with(self, Command{id = id}, camera, animation, AXIS_REGIMES_PHYSICAL, nil)
	return id
}

@(private)
transform_ease_bearing_return :: proc(
	self: ^Transform,
	target_bearing: f64,
	duration: time.Duration,
	start: Maybe(time.Tick),
) {
	camera := Camera_Options {
		bearing = target_bearing,
	}
	animation := Animation_Options {
		duration = duration,
		easing   = mln_style.unit_bezier_make(0.42, 0.0, 0.58, 1.0),
	}
	transform_ease_with(self, Command{}, &camera, &animation, AXIS_REGIMES_BEARING_RETURN, start)
}

@(private)
transform_ease :: proc(self: ^Transform, cmd: Command, input_camera: ^Camera_Options, animation: ^Animation_Options) {
	transform_ease_with(self, cmd, input_camera, animation, AXIS_REGIMES_RESTING, nil)
}

@(private)
transform_ease_with :: proc(
	self: ^Transform,
	cmd: Command,
	input_camera: ^Camera_Options,
	animation: ^Animation_Options,
	during: Axis_Regimes,
	start: Maybe(time.Tick),
) {
	duration := animation.duration.? or_else 0
	timed :=
		during == AXIS_REGIMES_RESTING &&
		!view_is_globe(&self.state.view) &&
		self.state.limits.bounds == nil &&
		!transform_is_gesture_in_progress(self) &&
		duration != 0 &&
		animation.easing == nil
	transform_plan(self, cmd, input_camera, animation, during, start, .Timed if timed else .Ease)
}

when ODIN_TEST {
	@(private)
	transform_fly_to :: proc(
		self: ^Transform,
		camera: ^Camera_Options,
		animation: ^Animation_Options,
		linear: bool,
	) -> Camera_Command_Id {
		id := transform_command(self)
		transform_fly(self, Command{id = id}, camera, animation, linear)
		return id
	}
}

@(private)
transform_fly :: proc(
	self: ^Transform,
	cmd: Command,
	input_camera: ^Camera_Options,
	animation: ^Animation_Options,
	linear: bool,
) {
	transform_plan(self, cmd, input_camera, animation, AXIS_REGIMES_RESTING, nil, .Timed if linear else .Fly)
}

// Preview the same landed pose for path planning and gesture lock prediction.
//
// `resolved` is from `allocator`; free it with `resolved_pose_destroy`.
@(private)
transform_destination :: proc(
	self: ^Transform,
	camera: ^Camera_Options,
	regimes: Axis_Regimes,
	allocator := context.allocator,
) -> (
	center: mln_style.Unwrapped_Lat_Lng,
	resolved: Resolved_Pose,
) {
	fields := camera_fields_from_camera_options(camera)
	position, zoom := transform_state_plan_position(&self.state, camera, regimes)
	pose := transform_state_pose_at(&self.state, position, zoom)
	if focus, ok := camera.focus.?; ok {
		pose.focus = focus
	}
	if fov, ok := camera.fov.?; ok {
		pose.fov = mln_style.deg2rad(fov)
	}
	if pitch, ok := camera.pitch.?; ok {
		pose.pitch = mln_style.deg2rad(pitch)
	}
	if bearing, ok := camera.bearing.?; ok {
		pose.bearing = mln_style.deg2rad(bearing)
	}
	// A registered mapping can project a location to a point whose
	// inverse is only approximate. Keep the requested path coordinate.
	resolved = transform_state_resolve_pose(&self.state, pose, fields, regimes, nil, allocator)
	if view_projection_globe_transition(&resolved.projection) > 0.0 {
		position = resolved_pose_center(&resolved)
	}
	return mln_style.Unwrapped_Lat_Lng(position), resolved
}

@(private = "file")
transform_plan :: proc(
	self: ^Transform,
	cmd: Command,
	input_camera: ^Camera_Options,
	animation: ^Animation_Options,
	during: Axis_Regimes,
	start: Maybe(time.Tick),
	travel: Travel,
) {
	has_nan := false
	for value in ([5]Maybe(f64){input_camera.zoom, input_camera.bearing, input_camera.pitch, input_camera.roll, input_camera.fov}) {
		has_nan |= math.is_nan(value.? or_else 0.0)
	}
	input_focus, has_focus := input_camera.focus.?
	if has_nan ||
	   (has_focus && !focus_is_valid(input_focus)) ||
	   (travel != .Ease && mln_style.size_is_empty(view_size(&self.state.view))) {
		transform_end_unstarted(self, cmd.id, animation, .Cancelled)
		return
	}
	if cmd.source == .Command && during == AXIS_REGIMES_RESTING {
		transform_cancel_elastic_transitions(self)
	}
	camera := input_camera^
	globe := view_is_globe(&self.state.view)
	given_duration, has_duration := animation.duration.?
	duration := given_duration if has_duration else 0
	elastic := axis_regimes_is_elastic(during)
	regimes := AXIS_REGIMES_RESTING
	if cmd.source != .Command {
		regimes = axis_regimes_merge(transform_elastic_regimes(self), during)
	}

	is_immediate := (has_duration && given_duration == 0) || (travel == .Ease && duration == 0)
	start_lat_lng := view_center_unwrapped(&self.state.view)
	lat_lng_end, destination := transform_destination(self, &camera, regimes)
	defer resolved_pose_destroy(&destination)
	zoom := resolved_pose_zoom(&destination)
	focus := camera.focus.? or_else view_focus(&self.state.view)
	bearing := view_bearing_rad(&self.state.view)
	if degrees, ok := camera.bearing.?; ok {
		bearing = mln_style.deg2rad(degrees)
	}
	pitch := view_pitch(&self.state.view)
	if degrees, ok := camera.pitch.?; ok {
		pitch = mln_style.deg2rad(degrees)
	}
	fov := destination.pose.fov
	center_alt := camera.center_altitude.? or_else view_center_altitude(&self.state.view)
	roll := view_roll(&self.state.view)
	if degrees, ok := camera.roll.?; ok {
		roll = mln_style.deg2rad(degrees)
	}

	owns_zoom := travel == .Fly || camera.zoom != nil || is_immediate || (globe && camera.center != nil)
	limit_zoom := zoom if owns_zoom else transform_end_zoom(self)
	limit_center: mln_style.Lat_Lng
	if camera.center != nil || is_immediate {
		limit_center = mln_style.Lat_Lng(lat_lng_end)
	} else {
		limit_center = transform_end_center(self)
	}
	endpoint: Resolved_Pose
	if owns_zoom && (camera.center != nil || is_immediate) {
		endpoint = destination
		destination = {}
	} else {
		pose := transform_state_pose_at(&self.state, limit_center, limit_zoom)
		pose.focus = focus
		pose.bearing = bearing
		pose.pitch = pitch
		endpoint = transform_state_resolve_pose(&self.state, pose, CAMERA_FIELDS_POSITION, regimes, nil)
	}
	defer resolved_pose_destroy(&endpoint)
	ground := resolved_pose_ground_zoom(&endpoint)
	domain := transform_state_domain_for(&self.state, &endpoint.projection)
	raw_pitch := pitch
	if regimes.pitch == .Elastic {
		pitch = axis_domain_clamp_elastic(camera_domain_pitch(&domain, ground), pitch)
	} else {
		pitch = endpoint.pose.pitch
	}
	moves_limits := owns_zoom || camera.center != nil || !transform_is_settling_limits(self)
	pitch_clamped :=
		!elastic &&
		during != AXIS_REGIMES_BEARING_RETURN &&
		abs(pitch - raw_pitch) > 1e-12 &&
		(camera.pitch != nil || moves_limits)

	_, bearing_locked := camera_domain_bearing(&domain, ground, nil)
	bearing_clamped :=
		!elastic &&
		(cmd.source == .Command || camera.bearing != nil) &&
		(camera.bearing != nil || moves_limits) &&
		abs(endpoint.pose.bearing - bearing) > 1e-12
	if bearing_clamped {
		bearing = endpoint.pose.bearing
	}
	if cmd.source == .Command {
		bearing_latch_set(&self.bearing_latch, bearing_locked)
	}

	moves_around_anchor := camera.anchor != nil && camera.center == nil
	moves_center :=
		camera.center != nil ||
		(camera.zoom != nil &&
				mln_style.unwrapped_lat_lng_wrapped(lat_lng_end) != mln_style.unwrapped_lat_lng_wrapped(start_lat_lng))
	if travel == .Ease && globe && (moves_center || moves_around_anchor) {
		camera.zoom = f64(zoom)
		if !moves_around_anchor {
			camera.center = mln_style.Lat_Lng(lat_lng_end)
		}
	}
	implicit_zoom_fields := Camera_Fields{}
	if pitch_clamped && camera.pitch == nil {
		implicit_zoom_fields |= {.Pitch}
	}
	if bearing_clamped && camera.bearing == nil {
		implicit_zoom_fields |= {.Bearing}
	}

	projection := &view_params(&self.state.view).projection
	normalized_zoom := view_projection_apparent_zoom(projection, zoom, lat_lng_end.lat)
	// The camera lands on the center it was given, by the shortest path:
	// the start moves to the copy of the world nearest that center, which
	// draws the same. A gesture's own moves stay in the copy it is in.
	if transform_state_moves_between_copies(&self.state) && (travel != .Ease || cmd.source == .Command) {
		mln_style.unwrapped_lat_lng_unwrap_for_shortest_path(&start_lat_lng, lat_lng_end)
	}
	bearing = normalize_angle(bearing, view_bearing_rad(&self.state.view))

	ground_path: Ground_Path
	if globe {
		ground_path = Ground_Path_Globe {
			latitude  = lat_lng_end.lat - start_lat_lng.lat,
			longitude = lat_lng_end.lon - start_lat_lng.lon,
			anchored  = moves_around_anchor && travel == .Ease,
		}
	} else if travel == .Ease && duration == 0 {
		ground_path = Ground_Path_Endpoint{}
	} else {
		scale, world := view_scale(&self.state.view), view_world(&self.state.view)
		from := mln_style.Lat_Lng(start_lat_lng)
		to := mln_style.Lat_Lng(lat_lng_end)
		ground_path = Ground_Path_Plane {
			start = mln_style.world_mapping_project(world, &from, scale),
			end   = mln_style.world_mapping_project(world, &to, scale),
			scale = scale,
		}
	}
	from := keyframe_of(&self.state.view)
	from.center = start_lat_lng
	from.bearing = normalize_angle(view_bearing_rad(&self.state.view), bearing)
	path := Path {
		projection = view_projection_clone(projection, self.allocator),
		ground = ground_path,
		start_zoom = view_apparent_zoom(&self.state.view),
		end_zoom = normalized_zoom,
		from = from,
		to = Keyframe {
			center = lat_lng_end,
			zoom = zoom,
			bearing = bearing,
			pitch = pitch,
			roll = roll,
			fov = fov,
			center_altitude = center_alt,
			focus = focus,
		},
	}
	if travel != .Ease {
		flight, flight_duration, apex_apparent := flight_solve(&path, &self.state, animation, travel == .Timed)
		if travel == .Fly && camera.pitch == nil {
			state_domain := transform_state_domain(&self.state)
			apex_ground := view_projection_ground_zoom(&path.projection, apex_apparent)
			if support.max_num(path.from.pitch, pitch) >
			   camera_domain_pitch(&state_domain, apex_ground).rest_max + 1e-6 {
				implicit_zoom_fields |= {.Pitch}
			}
		}
		if flight.lock != nil && camera.bearing == nil {
			implicit_zoom_fields |= {.Bearing}
		}
		path.flight = flight
		duration = flight_duration
	}
	transform_start_path(
		self,
		cmd,
		&camera,
		animation,
		path,
		Path_Spec {
			duration = duration,
			flight = travel == .Fly,
			synchronous = travel == .Ease && duration == 0 && (len(self.tracks) == 0 || self.terrain == nil),
			implicit_zoom_fields = implicit_zoom_fields,
			start = start,
			during = during,
		},
	)
}
