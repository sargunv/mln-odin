package mln_engine

import "core:c/libc"
import "core:math"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Post-gesture physics tracks: velocity glides, elastic rubber-banding and
// spring-back, wall-cushioning, and target snaps.

// Whether `value` is past the resting limits of `axis`, which may have none.
@(private = "file")
is_overscrolled :: proc(axis: Maybe(Axis_Domain), value: f64) -> bool {
	a, ok := axis.?
	return ok && axis_domain_is_overscrolled(a, value)
}

@(private)
Glide_Plan :: struct {
	distance: f64,
	duration: time.Duration,
	rate:     f64,
	easing:   Maybe(Momentum_Easing),
}

// `ok` is false for a release that doesn't glide.
@(private)
glide_plan_plan :: proc(speed: f64, decay: ^Momentum_Decay) -> (plan: Glide_Plan, ok: bool) {
	if momentum_decay_validate(decay) != nil || math.is_nan(speed) || speed <= 0.0 || speed < decay.min_speed {
		return {}, false
	}
	speed := speed
	speed = support.min_num(speed, decay.max_speed)
	distance, seconds, rate: f64
	easing: Maybe(Momentum_Easing)
	switch model in decay.model {
	case Momentum_Decay_Model_Friction:
		rate = f64(math.LN2) / time.duration_seconds(model.half_life)
		speed = support.min_num(speed, model.stop_speed + rate * decay.max_distance)
		if speed <= model.stop_speed {
			return {}, false
		}
		distance = (speed - model.stop_speed) / rate
		seconds = libc.log(speed / model.stop_speed) / rate
	case Momentum_Decay_Model_Curve:
		slope := model.easing.y1 / model.easing.x1
		secs :: proc(model: Momentum_Decay_Model_Curve, v: f64) -> f64 {
			return time.duration_seconds(model.duration) * math.pow(v / model.reference_speed, model.exponent)
		}
		dist :: proc(model: Momentum_Decay_Model_Curve, slope, v: f64) -> f64 {
			return v * secs(model, v) / slope
		}
		if dist(model, slope, speed) > decay.max_distance {
			speed *= math.pow(decay.max_distance / dist(model, slope, speed), 1.0 / (1.0 + model.exponent))
		}
		distance, seconds, rate, easing = dist(model, slope, speed), secs(model, speed), 0.0, model.easing
	}
	if !support.is_finite(distance) || distance <= 0.0 {
		return {}, false
	}
	duration := nanos_from_secs(seconds) or_return
	if duration == 0 {
		return {}, false
	}
	return {distance = distance, duration = duration, rate = rate, easing = easing}, true
}

// The glide's plan and its signed distance; `ok` is false for a release that
// doesn't glide.
@(private = "file")
glide_plan_scalar :: proc(glide: ^Momentum_Glide(f64)) -> (plan: Glide_Plan, total: f64, ok: bool) {
	plan = glide_plan_plan(abs(glide.velocity), &glide.decay) or_return
	return plan, math.copy_sign(plan.distance, glide.velocity), true
}

// The glide's plan and its offset on the screen; `ok` is false for a release
// that doesn't glide.
@(private = "file")
glide_plan_pan :: proc(
	glide: ^Momentum_Glide(Screen_Coordinate),
) -> (
	plan: Glide_Plan,
	total: Screen_Coordinate,
	ok: bool,
) {
	v := glide.velocity
	speed := libc.hypot(v.x, v.y)
	plan = glide_plan_plan(speed, &glide.decay) or_return
	s := plan.distance / speed
	return plan, v * s, true
}

@(private = "file")
glide_plan_progress :: proc(self: ^Glide_Plan, elapsed: time.Duration) -> f64 {
	if elapsed >= self.duration {
		return 1.0
	}
	if elapsed == 0 {
		return 0.0
	}
	t, total := time.duration_seconds(elapsed), time.duration_seconds(self.duration)
	e, eased := self.easing.?
	if !eased {
		return libc.expm1(-self.rate * t) / libc.expm1(-self.rate * total)
	}
	ease := mln_style.unit_bezier_make(e.x1, e.y1, e.x2, e.y2)
	return mln_style.unit_bezier_solve(&ease, t / total, 1e-6)
}

@(private)
glide_plan_speed :: proc(self: ^Glide_Plan, elapsed: time.Duration) -> f64 {
	if elapsed >= self.duration {
		return 0.0
	}
	t, total := time.duration_seconds(elapsed), time.duration_seconds(self.duration)
	e, eased := self.easing.?
	if !eased {
		return self.rate * math.exp(-self.rate * t) / -libc.expm1(-self.rate * total)
	}
	ease := mln_style.unit_bezier_make(e.x1, e.y1, e.x2, e.y2)
	p := support.max_num(mln_style.unit_bezier_solve_curve_x(&ease, t / total, 1e-6), 1e-6)
	cy := 3.0 * e.y1
	by := 3.0 * (e.y2 - e.y1) - cy
	ay := 1.0 - cy - by
	dy := (3.0 * ay * p + 2.0 * by) * p + cy
	dx := mln_style.unit_bezier_sample_curve_derivative_x(&ease, p)
	return dy / dx / total if dx > 0.0 else 0.0
}

// The share of the glide between `applied` and `elapsed`, which becomes the
// new `applied`, and whether the glide is done.
@(private = "file")
glide_plan_advance :: proc(self: ^Glide_Plan, elapsed: time.Duration, applied: ^f64) -> (fraction: f64, done: bool) {
	progress := glide_plan_progress(self, elapsed)
	previous := applied^
	applied^ = progress
	return progress - previous, progress >= 1.0
}

@(private = "file")
snap_delta :: proc(value: f64, detent: ^Detent, circular: bool) -> f64 {
	grid, ok := periodic_grid_make(detent.spacing, detent.offset, circular)
	if !ok {
		return 0.0
	}
	delta := periodic_grid_nearest_delta(&grid, value)
	return delta if abs(delta) <= detent.snap_tolerance else 0.0
}

@(private = "file")
axis_field :: proc(self: Camera_Axis) -> Camera_Fields {
	switch self {
	case .Zoom:
		return {.Zoom}
	case .Bearing:
		return {.Bearing}
	case .Pitch:
		return {.Pitch}
	}
	return {}
}

@(private = "file")
axis_part :: proc(self: Camera_Axis) -> Camera_Parts {
	return {zoom = self == .Zoom, bearing = self == .Bearing, pitch = self == .Pitch}
}

// The axis's value in `state`, in the axis's unit.
@(private)
axis_state_value :: proc(self: Camera_Axis, state: ^Transform_State) -> f64 {
	switch self {
	case .Zoom:
		return view_zoom(&state.view)
	case .Bearing:
		return mln_style.rad2deg(view_bearing_rad(&state.view))
	case .Pitch:
		return mln_style.rad2deg(view_pitch(&state.view))
	}
	return 0.0
}

@(private = "file")
axis_momentum_of :: proc(self: Camera_Axis, m: ^Momentum_Plan) -> Anchored_Momentum {
	switch self {
	case .Zoom:
		return m.zoom
	case .Bearing:
		return m.bearing
	case .Pitch:
		return m.pitch
	}
	return {}
}

@(private)
axis_velocity :: proc(self: Camera_Axis, speed: f64) -> Camera_Velocity {
	switch self {
	case .Zoom:
		return {zoom = speed}
	case .Bearing:
		return {bearing = speed}
	case .Pitch:
		return {pitch = speed}
	}
	return {}
}

@(private)
Glide_Turn :: struct {
	turn:   Globe_Turn,
	radius: f64,
}

@(private)
Scalar_Phase :: union #no_nil {
	Scalar_Phase_Glide,
	Scalar_Phase_Spring,
	Scalar_Phase_Snap,
	Scalar_Phase_Pending_Snap,
}

@(private)
Scalar_Phase_Glide :: struct {
	glide:   Glide_Plan,
	total:   f64,
	applied: f64,
}

@(private)
Scalar_Phase_Spring :: struct {
	plan:  Axis_Spring_Plan,
	start: time.Duration,
}

@(private)
Scalar_Phase_Snap :: struct {
	delta:   f64,
	start:   time.Duration,
	applied: f64,
}

@(private)
Scalar_Phase_Pending_Snap :: struct {}

@(private)
Scalar_Track :: struct {
	axis:   Camera_Axis,
	phase:  Scalar_Phase,
	anchor: Maybe(Screen_Coordinate),
	snap:   Maybe(Detent),
}

// `P` is the spring that takes over at a wall.
@(private = "file")
Step_Result :: union($P: typeid) #no_nil {
	Step_Result_Moved,
	Step_Result_Stopped,
	P,
}

@(private = "file")
Step_Result_Moved :: struct {}

@(private = "file")
Step_Result_Stopped :: struct {}

@(private = "file", require_results)
pan_space_velocity :: proc(self: Pan_Space, view: ^View, v_screen: Screen_Coordinate) -> (u, v: f64) {
	sin, cos := support.sin_cos(-view_bearing_rad(view) + view_north_orientation_angle(view) - view_roll(view))
	vx_world := v_screen.x * cos + v_screen.y * sin
	vy_world := -v_screen.x * sin + v_screen.y * cos
	switch space in self {
	case Pan_Space_Flat:
		ratio := space.scale / support.max_num(view_scale(view), 1e-9)
		return -vx_world * ratio, -vy_world * ratio
	case Pan_Space_Globe:
		return -vx_world * space.lon_dpp, vy_world * space.lat_dpp
	}
	return 0.0, 0.0
}

// Elastic queries & rubber-band stepping

@(private, require_results)
transform_has_elastic_spring :: proc(self: ^Transform) -> bool {
	for &track in self.tracks {
		if track_is_spring(&track) {
			return true
		}
	}
	return false
}

@(private, require_results)
transform_elastic_regimes :: proc(self: ^Transform) -> Axis_Regimes {
	r := AXIS_REGIMES_RESTING
	for &t in self.tracks {
		if t.finished {
			continue
		}
		#partial switch &kind in t.kind {
		case Track_Kind_Pan_Spring:
			r.pan = .Elastic
		case Scalar_Track:
			if _, springs := kind.phase.(Scalar_Phase_Spring); springs {
				switch kind.axis {
				case .Zoom:
					r.zoom = .Elastic
				case .Bearing:
					r.bearing = .Elastic
				case .Pitch:
					r.pitch = .Elastic
				}
			}
		}
	}
	if !gesture_state_is_active(&self.gesture) {
		return r
	}
	view := &self.state.view
	domain := transform_state_domain(&self.state)
	e := self.state.limits.elasticity
	center := view_center(view, .Unwrapped)
	lat, zoom := center.lat, view_mercator_zoom(view)
	if r.pan == .Resting && axis_elasticity_is_enabled(e.pan) {
		space := camera_domain_pan(&domain, zoom, lat)
		if u, v, ok := pan_space_coords(space, view_world(view), &center); ok {
			ua, va := pan_space_axes(space, &domain, AXIS_REGIMES_RESTING)
			if is_overscrolled(ua, u) || is_overscrolled(va, v) {
				r.pan = .Elastic
			}
		}
	}
	if r.zoom == .Resting &&
	   axis_elasticity_is_enabled(e.zoom) &&
	   axis_domain_is_overscrolled(camera_domain_zoom(&domain, lat, false), f64(zoom)) {
		r.zoom = .Elastic
	}
	if r.pitch == .Resting &&
	   axis_elasticity_is_enabled(e.pitch) &&
	   axis_domain_is_overscrolled(camera_domain_pitch(&domain, view_ground_zoom(view)), view_pitch(view)) {
		r.pitch = .Elastic
	}
	if r.bearing == .Resting &&
	   axis_elasticity_is_enabled(e.bearing) &&
	   self.bearing_latch.locked &&
	   !transform_has_bearing_return_transition(self) {
		if locked_deg, locked := bearing_limit_locked_bearing(self.state.limits.bearing); locked {
			off := mln_style.wrap(view_bearing_rad(view) - mln_style.deg2rad(locked_deg), -math.PI, math.PI)
			if axis_domain_is_overscrolled(camera_domain_bearing_lock_axis(&domain), off) &&
			   abs(off) < axis_elasticity_max_overscroll_rad(e.bearing) {
				r.bearing = .Elastic
			}
		}
	}
	return r
}

@(private, require_results)
transform_regimes :: proc(self: ^Transform) -> Axis_Regimes {
	regimes := transform_elastic_regimes(self)
	for &track in self.tracks {
		regimes = axis_regimes_merge(regimes, track_during(&track))
	}
	return regimes
}

// The center after the rubber band's resistance, and whether it is outside
// the resting bounds.
@(private)
transform_elastic_step_pan :: proc(
	self: ^Transform,
	raw_center: mln_style.Lat_Lng,
) -> (
	center: mln_style.Lat_Lng,
	over: bool,
) {
	if !axis_elasticity_is_enabled(self.state.limits.elasticity.pan) {
		return raw_center, false
	}
	raw := raw_center
	view := &self.state.view
	cur, globe := view_center(view, .Unwrapped), view_is_globe(view)
	domain := transform_state_domain(&self.state)
	space := camera_domain_pan(&domain, view_mercator_zoom(view), cur.lat)
	cu, cv, cur_ok := pan_space_coords(space, view_world(view), &cur)
	ru, rv, raw_ok := pan_space_coords(space, view_world(view), &raw)
	if !cur_ok || !raw_ok {
		return raw_center, false
	}
	du := mln_style.wrap(ru - cu, -180.0, 180.0) if globe else ru - cu
	ua, va := pan_space_axes(space, &domain, AXIS_REGIMES_RESTING)
	next_u, next_v := cu + du, cv + (rv - cv)
	if a, ok := ua.?; ok {
		next_u = axis_domain_step(a, cu, du)
	}
	if a, ok := va.?; ok {
		next_v = axis_domain_step(a, cv, rv - cv)
	}
	over = is_overscrolled(ua, next_u) || is_overscrolled(va, next_v)
	return pan_space_unproject(space, view_world(view), next_u, next_v), over
}

@(private)
transform_elastic_step_zoom :: proc(self: ^Transform, zoom_delta: f64) -> f64 {
	view := &self.state.view
	domain := transform_state_domain(&self.state)
	lat := view_center(view, .Unwrapped).lat
	return axis_domain_step(camera_domain_zoom(&domain, lat, false), view_zoom(view), zoom_delta)
}

@(private)
transform_elastic_step_pitch :: proc(self: ^Transform, pitch_delta_deg, resolved_zoom: f64) -> f64 {
	view := &self.state.view
	lat := view_center(view, .Unwrapped).lat
	domain := transform_state_domain(&self.state)
	ground := transform_state_ground_zoom_at(&self.state, Mercator_Zoom(resolved_zoom), lat)
	axis := camera_domain_pitch(&domain, ground)
	return mln_style.rad2deg(axis_domain_step(axis, view_pitch(view), mln_style.deg2rad(pitch_delta_deg)))
}

@(private)
transform_elastic_step_bearing :: proc(self: ^Transform, bearing_delta_deg, locked_deg: f64) -> Maybe(f64) {
	cfg := self.state.limits.elasticity.bearing
	if !axis_elasticity_is_enabled(cfg) {
		return nil
	}
	bearing := view_bearing_rad(&self.state.view)
	offset := mln_style.wrap(bearing - mln_style.deg2rad(locked_deg), -math.PI, math.PI)
	if !(abs(offset) < axis_elasticity_max_overscroll_rad(cfg)) {
		return nil
	}
	domain := transform_state_domain(&self.state)
	axis := camera_domain_bearing_lock_axis(&domain)
	return locked_deg + mln_style.rad2deg(axis_domain_step(axis, offset, mln_style.deg2rad(bearing_delta_deg)))
}

// `momentum` is nil for a gesture that ends without a release.
@(private)
transform_elastic_release_springs :: proc(
	self: ^Transform,
	momentum: ^Momentum_Plan,
	cancel: bool,
) -> Release_Springs {
	occupied := Camera_Fields{}
	if cancel {
		for &t in self.tracks {
			occupied |= t.fields
		}
	}
	view := &self.state.view
	e := self.state.limits.elasticity
	cur := view_center(view, .Unwrapped)
	zoom := view_zoom(view)
	springs: Release_Springs
	scalar_vel :: proc(axis: Camera_Axis, momentum: ^Momentum_Plan, cancel: bool) -> f64 {
		if cancel || momentum == nil {
			return 0.0
		}
		glide, ok := axis_momentum_of(axis, momentum).glide.?
		return glide.velocity if ok else 0.0
	}

	if axis_elasticity_is_enabled(e.zoom) && .Zoom not_in occupied {
		domain := transform_state_domain(&self.state)
		springs.scalars[0] = axis_domain_spring_from_release(
			camera_domain_zoom(&domain, cur.lat, false),
			zoom,
			scalar_vel(.Zoom, momentum, cancel),
			axis_elasticity_spring(e.zoom),
		)
	}
	rest := zoom
	if z, ok := springs.scalars[0].?; ok {
		rest = z.rest
	}
	rest_zoom := Mercator_Zoom(rest)
	projection := transform_state_projection_at(&self.state, rest_zoom)
	defer view_projection_destroy(&projection)

	if axis_elasticity_is_enabled(e.pan) && .Center not_in occupied {
		domain := transform_state_domain_for(&self.state, &projection)
		space := camera_domain_pan(&domain, rest_zoom, cur.lat)
		if cu, cv, ok := pan_space_coords(space, view_projection_world(&projection), &cur); ok {
			ua, va := pan_space_axes(space, &domain, AXIS_REGIMES_RESTING)
			u_eps, v_eps := pan_space_eps(space)
			v_scr: Screen_Coordinate
			if !cancel && momentum != nil {
				if g, pans := momentum.pan.?; pans {
					v_scr = g.velocity
				}
			}
			vu, vv := pan_space_velocity(space, view, v_scr)
			sp := axis_elasticity_spring(e.pan)
			up, vp: Maybe(Axis_Spring_Plan)
			if a, limited := ua.?; limited {
				up = axis_domain_spring_from_release(a, cu, vu, sp)
			}
			if a, limited := va.?; limited {
				vp = axis_domain_spring_from_release(a, cv, vv, sp)
			}
			if up != nil || vp != nil {
				springs.pan = Pan_Spring_Plan {
					space = space,
					u     = up.? or_else coast_axis(cu, vu, ua, sp, u_eps),
					v     = vp.? or_else coast_axis(cv, vv, va, sp, v_eps),
				}
			}
		}
	}

	rest_lat := cur.lat
	if p, ok := &springs.pan.?; ok {
		rest_lat = pan_spring_plan_rest_center(p, view_projection_world(&projection)).lat
	}
	if axis_elasticity_is_enabled(e.pitch) && .Pitch not_in occupied {
		v := mln_style.deg2rad(scalar_vel(.Pitch, momentum, cancel))
		domain := transform_state_domain(&self.state)
		ground := view_projection_ground_zoom(
			&projection,
			view_projection_apparent_zoom(&projection, rest_zoom, rest_lat),
		)
		springs.scalars[2] = axis_domain_spring_from_release(
			camera_domain_pitch(&domain, ground),
			view_pitch(view),
			v,
			axis_elasticity_spring(e.pitch),
		)
	}
	if axis_elasticity_is_enabled(e.bearing) &&
	   .Bearing not_in occupied &&
	   self.bearing_latch.locked &&
	   !transform_has_bearing_return_transition(self) {
		if locked_deg, locked := bearing_limit_locked_bearing(self.state.limits.bearing); locked {
			locked_rad := mln_style.deg2rad(locked_deg)
			offset := mln_style.wrap(view_bearing_rad(view) - locked_rad, -math.PI, math.PI)
			if abs(offset) < axis_elasticity_max_overscroll_rad(e.bearing) {
				domain := transform_state_domain(&self.state)
				release := axis_domain_spring_from_release(
					camera_domain_bearing_lock_axis(&domain),
					offset,
					mln_style.deg2rad(scalar_vel(.Bearing, momentum, cancel)),
					axis_elasticity_spring(e.bearing),
				)
				if plan, ok := release.?; ok {
					plan.rest += locked_rad
					plan.phys_min += locked_rad
					plan.phys_max += locked_rad
					springs.scalars[1] = plan
				}
			}
		}
	}
	return springs
}

@(private = "file")
transform_pan_wall_spring :: proc(
	self: ^Transform,
	raw_center: ^mln_style.Lat_Lng,
	velocity_screen: Screen_Coordinate,
) -> (
	plan: Pan_Spring_Plan,
	ok: bool,
) {
	cfg := self.state.limits.elasticity.pan
	if !axis_elasticity_is_enabled(cfg) {
		return {}, false
	}
	view := &self.state.view
	globe, cur := view_is_globe(view), view_center(view, .Unwrapped)
	domain := transform_state_domain(&self.state)
	raw := camera_domain_bounds_copy(&domain, raw_center^) if globe else raw_center^
	space := camera_domain_pan(&domain, view_mercator_zoom(view), cur.lat)
	cu, cv := pan_space_coords(space, view_world(view), &cur) or_return
	ru, rv := pan_space_coords(space, view_world(view), &raw) or_return
	ua, va := pan_space_axes(space, &domain, AXIS_REGIMES_RESTING)
	vu, vv := pan_space_velocity(space, view, velocity_screen)
	sp := axis_elasticity_spring(cfg)
	uw, vw: Maybe(Axis_Spring_Plan)
	if a, limited := ua.?; limited {
		uw = axis_domain_spring_from_wall_hit(a, ru, cu, vu, sp)
	}
	if a, limited := va.?; limited {
		vw = axis_domain_spring_from_wall_hit(a, rv, cv, vv, sp)
	}
	if uw == nil && vw == nil {
		return {}, false
	}
	u_eps, v_eps := pan_space_eps(space)
	plan = {
		space = space,
		u     = uw.? or_else coast_axis(cu, vu, ua, sp, u_eps),
		v     = vw.? or_else coast_axis(cv, vv, va, sp, v_eps),
	}
	return plan, true
}

// Momentum & elastic release submission

when ODIN_TEST {
	@(private)
	transform_start_momentum :: proc(
		self: ^Transform,
		options: ^Momentum_Plan,
		animation: ^Animation_Options,
	) -> Camera_Command_Id {
		id := transform_command(self)
		transform_start_momentum_now(self, id, options, &Release_Springs{}, animation, .None)
		return id
	}
}

@(private)
transform_start_momentum_now :: proc(
	self: ^Transform,
	id: Maybe(Camera_Command_Id),
	options: ^Momentum_Plan,
	springs: ^Release_Springs,
	animation: ^Animation_Options,
	phase: Gesture_Phase,
) {
	gesture: Maybe(Gesture_Serial)
	if phase != .None {
		gesture = self.gesture.serial
	}
	report_notches := phase == .End && gesture_state_is_gliding(&self.gesture)
	change_of :: proc(mode: Camera_Change_Mode, parts: Camera_Parts) -> Camera_Change {
		return {mode = mode, source = .Momentum, parts = parts}
	}
	moving, settling: Camera_Fields
	moving_parts, settling_parts: Camera_Parts
	Planned :: struct {
		fields:        Camera_Fields,
		moving_fields: Camera_Fields,
		kind:          Track_Kind,
	}
	planned := make([dynamic]Planned, context.temp_allocator)
	immediate_pan: Maybe(mln_style.Lat_Lng)
	pan_is_spring := false

	if plan, ok := &springs.pan.?; ok {
		if pan_spring_plan_duration(plan) == 0 {
			immediate_pan = pan_spring_plan_rest_center(plan, view_world(&self.state.view))
			settling |= {.Center}
			settling_parts.pan = true
		} else {
			pan_is_spring = true
			append(&planned, Planned{{.Center}, {.Center}, Track_Kind_Pan_Spring{plan = plan^, start = 0}})
			moving |= {.Center}
			moving_parts.pan = true
		}
	} else if pan, pans := &options.pan.?; pans {
		if glide, total, glides := glide_plan_pan(pan); glides {
			turn := transform_glide_turn(self, options.pan_anchor, &total)
			f := Camera_Fields{.Center, .Bearing} if turn != nil else {.Center}
			append(&planned, Planned{f, f, Track_Kind_Pan_Glide{glide = glide, total = total, turn = turn}})
			moving |= f
			moving_parts.pan = true
		}
	}

	instant := true
	Immediate_Scalar :: struct {
		rest:   f64,
		anchor: Maybe(Screen_Coordinate),
	}
	immediate_scalars: [3]Maybe(Immediate_Scalar)
	Instant_Snap :: struct {
		snap:   Detent,
		anchor: Maybe(Screen_Coordinate),
	}
	instant_snaps: [3]Maybe(Instant_Snap)

	occupied_center := false
	if phase == .Cancel {
		for &t in self.tracks {
			occupied_center ||= .Center in t.fields
		}
	}
	for axis in CAMERA_AXIS_ALL {
		momentum := axis_momentum_of(axis, options)
		part, field, idx := axis_part(axis), axis_field(axis), camera_axis_index(axis)
		if plan, ok := &springs.scalars[idx].?; ok {
			eff: Maybe(Screen_Coordinate)
			if !pan_is_spring {
				eff = momentum.anchor
				if eff == nil && !occupied_center {
					eff = self.gesture.elastic_anchor
				}
			}
			f := field | (Camera_Fields{.Center} if eff != nil else {})
			if plan.duration == 0 {
				immediate_scalars[idx] = Immediate_Scalar{plan.rest, eff}
				settling |= f
				settling_parts = camera_parts_bitor(settling_parts, part)
			} else {
				scalar := Scalar_Track {
					axis = axis,
					phase = Scalar_Phase_Spring{plan = plan^, start = 0},
					anchor = eff,
				}
				append(&planned, Planned{f, f, scalar})
				moving |= f
				moving_parts = camera_parts_bitor(moving_parts, part)
			}
			continue
		}
		eff := nil if pan_is_spring else momentum.anchor
		f := field | (Camera_Fields{.Center} if eff != nil else {})
		glide: Glide_Plan
		total: f64
		glides := false
		if g, ok := &momentum.glide.?; ok {
			glide, total, glides = glide_plan_scalar(g)
		}
		snap, snaps := &momentum.snap.?
		if glides {
			scalar := Scalar_Track {
				axis = axis,
				phase = Scalar_Phase_Glide{glide = glide, total = total},
				anchor = eff,
				snap = momentum.snap,
			}
			append(&planned, Planned{f, f, scalar})
			moving |= f
			moving_parts = camera_parts_bitor(moving_parts, part)
			if snaps {
				settling |= f
				settling_parts = camera_parts_bitor(settling_parts, part)
				instant &&= snap.snap_duration == 0
			}
		} else if snaps && snap_delta(axis_state_value(axis, &self.state), snap, camera_axis_circular(axis)) != 0.0 {
			settling |= f
			settling_parts = camera_parts_bitor(settling_parts, part)
			if snap.snap_duration == 0 {
				instant_snaps[idx] = Instant_Snap{snap^, eff}
			} else {
				instant = false
				scalar := Scalar_Track {
					axis   = axis,
					phase  = Scalar_Phase_Pending_Snap{},
					anchor = eff,
					snap   = snap^,
				}
				append(&planned, Planned{f, {}, scalar})
			}
		}
	}

	start_values := transform_axis_values(self)
	land_springs :: proc(
		t: ^Transform,
		immediate_pan: Maybe(mln_style.Lat_Lng),
		immediate_scalars: ^[3]Maybe(Immediate_Scalar),
	) {
		if center, ok := immediate_pan.?; ok {
			z_sp := transform_regimes(t).zoom == .Elastic
			transform_place_pan(t, center, z_sp, false)
		}
		for axis in CAMERA_AXIS_ALL {
			if scalar, ok := immediate_scalars[camera_axis_index(axis)].?; ok {
				r := transform_regimes(t)
				transform_place_scalar(
					t,
					axis,
					scalar.rest,
					scalar.anchor,
					transform_physics_regimes(t, axis != .Zoom && r.zoom == .Elastic, r.pan == .Elastic),
				)
			}
		}
	}

	start := transform_now(self)
	if moving == {} && (settling == {} || instant) {
		if settling != {} {
			groups, interrupted := transform_release_fields(self, settling)
			transform_update_movement_flags(self)
			transform_finish_groups(self, groups, interrupted)
			transform_emit_camera_will_change(self, change_of(.Immediate, settling_parts))
			land_springs(self, immediate_pan, &immediate_scalars)
			for axis in CAMERA_AXIS_ALL {
				if settle, ok := &instant_snaps[camera_axis_index(axis)].?; ok {
					delta := snap_delta(axis_state_value(axis, &self.state), &settle.snap, camera_axis_circular(axis))
					transform_step_scalar(self, axis, delta, nil, settle.anchor)
				}
			}
			transform_keep_clear_of_ground(self)
		}
		if report_notches {
			transform_sample_notches(self, start_values, settling_parts, .Momentum)
		}
		transform_end_gesture_momentum(self, gesture)
		rests := transform_come_to_rest(self)
		if settling == {} && rests {
			transform_emit_camera_will_change(self, change_of(.Immediate, {}))
		}
		transform_end_unstarted(self, id, animation, .Completed)
		if settling != {} || rests {
			transform_emit_camera_did_change(self, change_of(.Immediate, settling_parts))
		}
		return
	}

	for axis in CAMERA_AXIS_ALL {
		if settle, ok := instant_snaps[camera_axis_index(axis)].?; ok {
			f := axis_field(axis) | (Camera_Fields{.Center} if settle.anchor != nil else {})
			scalar := Scalar_Track {
				axis   = axis,
				phase  = Scalar_Phase_Pending_Snap{},
				anchor = settle.anchor,
				snap   = settle.snap,
			}
			append(&planned, Planned{f, {}, scalar})
		}
	}
	change := change_of(.Animated, camera_parts_bitor(moving_parts, settling_parts))
	finished_groups, interrupted := transform_release_fields(self, moving | settling)
	group := command_ledger_open_group(&self.ledger, id, animation.transition_id, change, gesture, u32(len(planned)))
	for &p in planned {
		notch_parts: Camera_Parts
		if scalar, ok := &p.kind.(Scalar_Track); ok && report_notches {
			notch_parts = axis_part(scalar.axis)
		}
		append(
			&self.tracks,
			Track {
				group = group,
				fields = p.fields,
				coupled_fields = p.fields,
				moving_fields = p.moving_fields,
				source = .Momentum,
				notch_parts = notch_parts,
				start = start,
				kind = p.kind,
			},
		)
	}
	land_springs(self, immediate_pan, &immediate_scalars)
	if report_notches {
		transform_sample_notches(self, start_values, settling_parts, .Momentum)
	}
	transform_update_movement_flags(self)
	transform_finish_groups(self, finished_groups, interrupted)
	transform_emit_camera_will_change(self, change)
}

// Physics track stepping

@(private)
transform_step_physics_track :: proc(self: ^Transform, index: int, now: Maybe(time.Tick)) {
	elapsed := track_elapsed(&self.tracks[index], now)
	self.tracks[index].last_elapsed = elapsed

	// A copy, which the arms write back while the track goes on.
	kind := self.tracks[index].kind
	switch &k in kind {
	case ^Path_Track:
	case Track_Kind_Pan_Glide:
		fraction, done := glide_plan_advance(&k.glide, elapsed, &k.applied)
		speed := glide_plan_speed(&k.glide, elapsed)
		velocity := k.total * speed
		step: Step_Result(Pan_Spring_Plan) = Step_Result_Moved{}
		if fraction != 0.0 {
			ez := transform_regimes(self).zoom == .Elastic
			if turn, turns := &k.turn.?; turns && transform_globe_on_screen(self) {
				step = transform_step_glide_turn(self, turn, k.glide.distance * fraction, velocity, ez)
			} else {
				offset := k.total * fraction
				step = transform_step_pan(self, offset, velocity, ez)
			}
		}
		switch plan in step {
		case Step_Result_Moved:
			if fraction != 0.0 {
				transform_latch_bearing_lock(self)
			}
			if done {
				self.tracks[index].finished = true
			} else {
				self.tracks[index].kind = k
			}
		case Step_Result_Stopped:
			self.tracks[index].finished = true
		case Pan_Spring_Plan:
			self.tracks[index].fields = {.Center}
			self.tracks[index].coupled_fields = {.Center}
			self.tracks[index].moving_fields |= {.Center}
			self.tracks[index].kind = Track_Kind_Pan_Spring {
				plan  = plan,
				start = elapsed,
			}
			for &other in self.tracks {
				if _, ok := other.kind.(Scalar_Track); ok {
					other.fields -= {.Center}
					other.coupled_fields = other.fields
				}
			}
			transform_latch_bearing_lock(self)
		}
	case Track_Kind_Pan_Spring:
		t := time.duration_seconds(max(elapsed - k.start, 0))
		finished := now == nil || t >= time.duration_seconds(pan_spring_plan_duration(&k.plan))
		center := pan_spring_plan_sample(&k.plan, view_world(&self.state.view), t, finished)
		if finished {
			self.tracks[index].finished = true
		}
		r := transform_regimes(self)
		ez := r.zoom == .Elastic
		transform_place_pan(self, center, ez, r.pan == .Elastic || ez)
		transform_latch_bearing_lock(self)
	case Scalar_Track:
		anchor: Maybe(Screen_Coordinate)
		if .Center in self.tracks[index].fields {
			anchor = k.anchor
		}
		became_idle := false
		// A copy, as an arm assigns `k.phase`.
		phase := k.phase
		switch &p in phase {
		case Scalar_Phase_Glide:
			fraction, done := glide_plan_advance(&p.glide, elapsed, &p.applied)
			step: Step_Result(Axis_Spring_Plan) = Step_Result_Moved{}
			if fraction != 0.0 {
				speed := p.total * glide_plan_speed(&p.glide, elapsed)
				step = transform_step_scalar(self, k.axis, p.total * fraction, speed, anchor)
			}
			switch plan in step {
			case Step_Result_Moved:
				if !done {
					k.phase = p
				} else {
					became_idle = true
				}
			case Step_Result_Stopped:
				became_idle = true
			case Axis_Spring_Plan:
				k.phase = Scalar_Phase_Spring {
					plan  = plan,
					start = elapsed,
				}
				k.snap = nil
				track := &self.tracks[index]
				track.moving_fields |= track.fields
			}
		case Scalar_Phase_Spring:
			t := time.duration_seconds(max(elapsed - p.start, 0))
			finished := now == nil || t >= time.duration_seconds(p.plan.duration)
			if finished {
				self.tracks[index].finished = true
			}
			r := transform_regimes(self)
			transform_place_scalar(
				self,
				k.axis,
				axis_spring_plan_sample(&p.plan, t, finished),
				anchor,
				transform_physics_regimes(self, r.zoom == .Elastic, r.pan == .Elastic),
			)
		case Scalar_Phase_Snap:
			snap, snaps := k.snap.?
			if !snaps {
				self.tracks[index].finished = true
				self.tracks[index].kind = k
				return
			}
			dur := snap.snap_duration
			t := 1.0
			if dur != 0 && now != nil {
				t = mln_style.clamp_f64(f64(max(elapsed - p.start, 0)) / f64(dur), 0.0, 1.0)
			}
			eased := 1.0
			if t < 1.0 {
				ease := mln_style.DEFAULT_TRANSITION_EASE
				eased = mln_style.unit_bezier_solve(&ease, t, 0.001)
			}
			fraction := eased - p.applied
			p.applied = eased
			moved := fraction == 0.0
			if !moved {
				_, moved = transform_step_scalar(self, k.axis, p.delta * fraction, nil, anchor).(Step_Result_Moved)
			}
			if t >= 1.0 || !moved {
				self.tracks[index].finished = true
			} else {
				k.phase = p
			}
		case Scalar_Phase_Pending_Snap:
			became_idle = true
		}
		if became_idle {
			taken := k.snap
			k.snap = nil
			if snap, snaps := &taken.?; snaps {
				delta := snap_delta(axis_state_value(k.axis, &self.state), snap, camera_axis_circular(k.axis))
				if delta == 0.0 {
					self.tracks[index].finished = true
				} else if snap.snap_duration == 0 || now == nil {
					transform_step_scalar(self, k.axis, delta, nil, anchor)
					self.tracks[index].finished = true
				} else {
					k.snap = snap^
					k.phase = Scalar_Phase_Snap {
						delta = delta,
						start = elapsed,
					}
					track := &self.tracks[index]
					track.moving_fields |= track.fields
				}
			} else {
				self.tracks[index].finished = true
			}
		}
		self.tracks[index].kind = k
	}
}

@(private = "file")
transform_physics_regimes :: proc(self: ^Transform, zoom_elastic, pan_elastic: bool) -> Axis_Regimes {
	regimes := transform_regimes(self)
	if regimes.pan != .Physical_Only {
		regimes.pan = .Elastic if pan_elastic else .Resting
	}
	if regimes.zoom != .Physical_Only {
		regimes.zoom = .Elastic if zoom_elastic else .Resting
	}
	return regimes
}

@(private = "file")
transform_place_pan :: proc(self: ^Transform, center: mln_style.Lat_Lng, zoom_elastic, pan_elastic: bool) {
	regimes := transform_physics_regimes(self, zoom_elastic, pan_elastic)
	// A concurrent zoom spring owns Mercator zoom even as the center moves.
	fields := Camera_Fields{.Center}
	if zoom_elastic {
		fields |= {.Zoom}
	}
	pose := transform_state_pose_at_center(&self.state, center)
	transform_place_frame(
		self,
		Motion_Frame{pose = pose, fields = fields, regimes = regimes, latch = self.bearing_latch},
	)
}

@(private = "file")
transform_place_scalar :: proc(
	self: ^Transform,
	axis: Camera_Axis,
	value: f64,
	anchor: Maybe(Screen_Coordinate),
	regimes: Axis_Regimes,
) {
	pose := view_params(&self.state.view).pose
	frame := Motion_Frame {
		pose    = pose,
		fields  = axis_field(axis),
		regimes = regimes,
		latch   = self.bearing_latch,
	}
	if p, ok := anchor.?; ok {
		hold := transform_resolve_conditioned_anchor(self, p, axis == .Zoom, axis == .Bearing, axis == .Pitch)
		if h, held := hold.?; held {
			frame.anchor = Motion_Frame_Anchor{h, nil}
		}
	}
	switch axis {
	case .Zoom:
		frame.pose.scale = zoom_scale(value)
	case .Bearing:
		frame.pose.bearing = mln_style.wrap(value, -math.PI, math.PI)
	case .Pitch:
		frame.pose.pitch = value
	}
	transform_place_frame(self, frame)
	transform_latch_bearing_lock(self)
}

@(private = "file")
transform_step_scalar :: proc(
	self: ^Transform,
	axis: Camera_Axis,
	delta: f64,
	wall_velocity: Maybe(f64),
	anchor: Maybe(Screen_Coordinate),
) -> Step_Result(Axis_Spring_Plan) {
	r := transform_regimes(self)
	regimes := transform_physics_regimes(self, r.zoom == .Elastic, r.pan == .Elastic)
	if axis == .Bearing {
		if !self.bearing_latch.locked {
			bearing := view_bearing_rad(&self.state.view) + mln_style.deg2rad(delta)
			transform_place_scalar(self, axis, bearing, anchor, regimes)
		}
		return Step_Result_Moved{}
	}
	is_zoom := axis == .Zoom
	value :: proc(self: ^Transform, is_zoom: bool) -> f64 {
		return view_zoom(&self.state.view) if is_zoom else view_pitch(&self.state.view)
	}
	before := value(self, is_zoom)
	raw := before + (delta if is_zoom else mln_style.deg2rad(delta))
	if is_zoom {
		step_regimes := transform_physics_regimes(self, false, r.pan == .Elastic)
		transform_place_scalar(self, axis, raw, anchor, step_regimes)
	} else {
		domain := transform_state_domain(&self.state)
		pitch := camera_domain_pitch(&domain, view_ground_zoom(&self.state.view))
		target := axis_domain_clamp_resting(pitch, raw)
		if target != before {
			transform_place_scalar(self, axis, target, anchor, regimes)
		}
	}
	if vel, ok := wall_velocity.?; ok {
		view := &self.state.view
		lat := view_center(view, .Unwrapped).lat
		domain := transform_state_domain(&self.state)
		c: Axis_Elasticity
		dom: Axis_Domain
		cur, v_in: f64
		if is_zoom {
			c = self.state.limits.elasticity.zoom
			dom, cur, v_in = camera_domain_zoom(&domain, lat, false), view_zoom(view), vel
		} else {
			c = self.state.limits.elasticity.pitch
			dom = camera_domain_pitch(&domain, view_ground_zoom(view))
			cur, v_in = view_pitch(view), mln_style.deg2rad(vel)
		}
		if axis_elasticity_is_enabled(c) {
			if plan, bounced := axis_domain_spring_from_wall_hit(dom, raw, cur, v_in, axis_elasticity_spring(c)).?;
			   bounced {
				return plan
			}
		}
	}
	after := value(self, is_zoom)
	if after == before {
		return Step_Result_Stopped{}
	}
	return Step_Result_Moved{}
}

@(private = "file")
transform_step_pan :: proc(
	self: ^Transform,
	offset: Screen_Coordinate,
	velocity: Screen_Coordinate,
	elastic_zoom: bool,
) -> Step_Result(Pan_Spring_Plan) {
	MAX_STEP :: f64(16.0)
	MAX_STEPS :: f64(100.0)
	distance := libc.hypot(offset.x, offset.y)
	if math.is_nan(distance) || distance <= 0.0 {
		return Step_Result_Moved{}
	}
	before := view_center(&self.state.view, .Unwrapped)
	steps := support.min_num(support.ceil(distance / MAX_STEP), MAX_STEPS)
	step := offset / steps

	count := support.saturating_cast(u32, steps)
	for _ in 0 ..< count {
		if transform_globe_on_screen(self) {
			if plan, bounced := transform_step_globe_pan(self, &step, velocity, elastic_zoom); bounced {
				return plan
			}
			continue
		}
		center := view_focal_point(&self.state.view)
		pt := center - step
		altitude := view_center_altitude(&self.state.view)
		unwrapped, err := transform_center_panning_on_plane(self, &pt, &center, altitude)
		if err != nil {
			support.log_event(
				.Error,
				LOG_TARGET_GENERAL,
				"Stopping a momentum step that has no location",
				{"error", err.message},
			)
			break
		}
		transform_place_pan(self, unwrapped, elastic_zoom, false)
		if plan, bounced := transform_pan_wall_spring(self, &unwrapped, velocity); bounced {
			return plan
		}
	}
	if view_center(&self.state.view, .Unwrapped) == before {
		return Step_Result_Stopped{}
	}
	return Step_Result_Moved{}
}

@(private = "file")
transform_glide_turn :: proc(
	self: ^Transform,
	anchor: Maybe(Screen_Coordinate),
	total: ^Screen_Coordinate,
) -> Maybe(Glide_Turn) {
	len_ := libc.hypot(total.x, total.y)
	if !transform_globe_on_screen(self) || !transform_is_globe_trackball(self) || math.is_nan(len_) || len_ <= 0.0 {
		return nil
	}
	view := &self.state.view
	anchor := anchor
	point, anchored := &anchor.?
	height := transform_anchor_height(self, point, point) if anchored else view_center_altitude(view)
	direction := total^ / len_
	turn, turns := vertical_perspective_projection_drag_turn(view, point, &direction, height)
	if !turns {
		return nil
	}
	return Glide_Turn{turn = turn, radius = view_globe_radius(view)}
}

@(private = "file")
transform_step_glide_turn :: proc(
	self: ^Transform,
	turn: ^Glide_Turn,
	pixels: f64,
	velocity: Screen_Coordinate,
	elastic_zoom: bool,
) -> Step_Result(Pan_Spring_Plan) {
	view := &self.state.view
	angle := pixels * turn.turn.radians_per_pixel * turn.radius / view_globe_radius(view)
	if !support.is_finite(angle) {
		return Step_Result_Stopped{}
	}
	before_center, before_bearing := view_center(view, .Unwrapped), view_bearing_rad(view)
	camera := vertical_perspective_projection_turn_camera(view, &turn.turn, angle)
	transform_set_globe_center_and_bearing(self, &camera.center, camera.bearing, elastic_zoom)
	if plan, bounced := transform_pan_wall_spring(self, &camera.center, velocity); bounced {
		return plan
	}
	after := &self.state.view
	if view_center(after, .Unwrapped) == before_center && view_bearing_rad(after) == before_bearing {
		return Step_Result_Stopped{}
	}
	return Step_Result_Moved{}
}

@(private = "file")
transform_step_globe_pan :: proc(
	self: ^Transform,
	step: ^Screen_Coordinate,
	velocity: Screen_Coordinate,
	elastic_zoom: bool,
) -> (
	plan: Pan_Spring_Plan,
	ok: bool,
) {
	view := &self.state.view
	vc, height := view_focal_point(view), view_center_altitude(view)
	center: mln_style.Lat_Lng
	bearing: Maybe(f64)
	if transform_is_globe_trackball(self) {
		drag := vertical_perspective_projection_drag_camera(view, &vc, step, height)
		center, bearing = drag.center, drag.bearing
	} else {
		center = vertical_perspective_projection_drag_center(view, &vc, step, height)
	}
	transform_set_globe_center_and_bearing(self, &center, bearing, elastic_zoom)
	return transform_pan_wall_spring(self, &center, velocity)
}

@(private = "file")
transform_set_globe_center_and_bearing :: proc(
	self: ^Transform,
	center: ^mln_style.Lat_Lng,
	bearing: Maybe(f64),
	elastic_zoom: bool,
) {
	regimes := transform_physics_regimes(self, elastic_zoom, false)
	pose := transform_state_pose_at_center(&self.state, center^)
	fields := Camera_Fields{.Center}
	if b, ok := bearing.?; ok {
		pose.bearing = mln_style.deg2rad(b)
		fields |= {.Bearing}
	}
	transform_place_frame(
		self,
		Motion_Frame{pose = pose, fields = fields, regimes = regimes, latch = self.bearing_latch},
	)
}
