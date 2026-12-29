package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:c/libc"
import "core:math"
import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The camera's resolved state: the pose its limits allow, in the projection
// that its zoom selects.

// The bounds of `limits`, nil = none. Borrowed: valid until `limits` changes.
@(private = "file")
limits_bounds :: proc(limits: ^Camera_Limits) -> ^mln_style.Lat_Lng_Bounds {
	bounds, _ := &limits.bounds.?
	return bounds
}

// `bounds` nil = none.
@(private = "file")
center_world_box :: proc(world: ^mln_style.World_Mapping, bounds: ^mln_style.Lat_Lng_Bounds) -> mln_style.World_Box {
	valid := mln_style.world_mapping_valid_world_box(world)
	if bounds == nil {
		return valid
	}
	b := mln_style.world_mapping_lng_lat_box_to_world_box(world, bounds)
	return b if support.is_finite(b.min) && support.is_finite(b.max) else valid
}

// Selects the view projection from the public Mercator zoom.
//
// A `View_Projection` (Owned) is one for every zoom. Free it with
// `projection_resolver_destroy`.
@(private)
Projection_Resolver :: union #no_nil {
	View_Projection,
	Projection_Resolver_By_Zoom,
}

// Strong. Its call returns memory from the `allocator` it is given, which the
// caller frees with `view_projection_destroy`. Crosses threads.
@(private)
Projection_Resolver_By_Zoom :: distinct
^support.Arc_Closure(proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection)

// A copy of the fixed projection from `allocator`, or another reference to the
// closure. Free it with `projection_resolver_destroy`.
@(private, require_results)
projection_resolver_clone :: proc(self: ^Projection_Resolver, allocator := context.allocator) -> Projection_Resolver {
	switch &r in self {
	case View_Projection:
		return view_projection_clone(&r, allocator)
	case Projection_Resolver_By_Zoom:
		support.arc_retain(&r.arc)
		return r
	}
	return {}
}

// Destroys the fixed projection, or releases the closure.
@(private)
projection_resolver_destroy :: proc(self: ^Projection_Resolver) {
	switch &r in self {
	case View_Projection:
		view_projection_destroy(&r)
	case Projection_Resolver_By_Zoom:
		if r != nil {
			support.arc_release(&r.arc)
		}
	}
	self^ = {}
}

// Returns memory from `allocator`; free it with `view_projection_destroy`.
@(private = "file", require_results)
projection_resolver_at :: proc(
	self: ^Projection_Resolver,
	zoom: Mercator_Zoom,
	allocator := context.allocator,
) -> View_Projection {
	switch &r in self {
	case View_Projection:
		return view_projection_clone(&r, allocator)
	case Projection_Resolver_By_Zoom:
		return r.closure.call(r.closure.env, f64(zoom), allocator)
	}
	return {}
}

// Whether both are equal fixed projections, or the same closure.
@(private, require_results)
projection_resolver_equal :: proc(a, b: ^Projection_Resolver) -> bool {
	switch &x in a {
	case View_Projection:
		y := (&b.(View_Projection)) or_return
		return view_projection_equal(&x, y)
	case Projection_Resolver_By_Zoom:
		y := b.(Projection_Resolver_By_Zoom) or_return
		return x == y
	}
	return false
}

// A pose, and the projection it is in.
//
// Free it with `resolved_pose_destroy`.
@(private)
Resolved_Pose :: struct {
	pose:       Pose,
	projection: View_Projection, // Owned.
}

// Returns memory from `allocator`; free it with `resolved_pose_destroy`.
@(private, require_results)
resolved_pose_clone :: proc(self: ^Resolved_Pose, allocator := context.allocator) -> Resolved_Pose {
	return {pose = self.pose, projection = view_projection_clone(&self.projection, allocator)}
}

@(private)
resolved_pose_destroy :: proc(self: ^Resolved_Pose) {
	view_projection_destroy(&self.projection)
	self^ = {}
}

@(private, require_results)
resolved_pose_equal :: proc(a, b: ^Resolved_Pose) -> bool {
	// Copies, so that a NaN differs from itself also where `a` is `b`.
	x, y := a.pose, b.pose
	return x == y && view_projection_equal(&a.projection, &b.projection)
}

@(private)
resolved_pose_center :: proc(self: ^Resolved_Pose) -> mln_style.Lat_Lng {
	return pose_center(&self.pose, view_projection_world(&self.projection))
}

@(private)
resolved_pose_zoom :: proc(self: ^Resolved_Pose) -> Mercator_Zoom {
	return mercator_zoom_from_scale(self.pose.scale)
}

@(private)
resolved_pose_ground_zoom :: proc(self: ^Resolved_Pose) -> Ground_Zoom {
	return pose_ground_zoom(&self.pose, &self.projection)
}

// A map's camera view together with its active `Camera_Limits`.
// Non-finite inputs to setters are ignored.
//
// A value that can move between calls. Its default is
// `transform_state_default`, not the zero value. Free it with
// `transform_state_destroy`.
Transform_State :: struct {
	revision:            u64,
	// The unraised pose, retained only while terrain displaces the eye.
	desired:             Maybe(Resolved_Pose), // Owned.
	view:                View, // Owned.
	projection_resolver: Projection_Resolver, // Owned.
	limits:              Camera_Limits,
	center_world_box:    mln_style.World_Box,
	// What the owned fields are allocated from.
	allocator:           runtime.Allocator,
}

// The clone's view is another handle to the same one. Returns memory from
// `allocator`; free it with `transform_state_destroy`.
@(require_results)
transform_state_clone :: proc(self: ^Transform_State, allocator := context.allocator) -> Transform_State {
	state := self^
	if desired, ok := &self.desired.?; ok {
		state.desired = resolved_pose_clone(desired, allocator)
	}
	state.view = view_clone(&self.view)
	state.projection_resolver = projection_resolver_clone(&self.projection_resolver, allocator)
	state.allocator = allocator
	return state
}

transform_state_destroy :: proc(self: ^Transform_State) {
	transform_state_clear_desired(self)
	view_destroy(&self.view)
	projection_resolver_destroy(&self.projection_resolver)
	self^ = {}
}

@(private = "file")
transform_state_clear_desired :: proc(self: ^Transform_State) {
	if desired, ok := &self.desired.?; ok {
		resolved_pose_destroy(desired)
	}
	self.desired = nil
}

// Whether the views, resolvers, limits and desired poses are equal, whatever
// the revisions.
@(require_results)
transform_state_equal :: proc(a, b: ^Transform_State) -> bool {
	if !(view_equal(&a.view, &b.view) &&
		   projection_resolver_equal(&a.projection_resolver, &b.projection_resolver) &&
		   camera_limits_equal(&a.limits, &b.limits)) {
		return false
	}
	x, _ := &a.desired.?
	y, _ := &b.desired.?
	return (x == nil) == (y == nil) && (x == nil || resolved_pose_equal(x, y))
}

// A state that constrains the height only. Returns memory from `allocator`;
// free it with `transform_state_destroy`.
@(require_results)
transform_state_default :: proc(allocator := context.allocator) -> Transform_State {
	return transform_state_make(.Height_Only, allocator)
}

// Returns memory from `allocator`; free it with `transform_state_destroy`.
@(private, require_results)
transform_state_make :: proc(constrain_mode: Constrain_Mode, allocator := context.allocator) -> Transform_State {
	limits := camera_limits_default()
	limits.constrain_mode = constrain_mode
	return transform_state_from_parts(view_params_make(allocator), &limits, allocator)
}

// Takes ownership of `params`. Returns memory from `allocator`; free it with
// `transform_state_destroy`.
@(private)
transform_state_from_parts :: proc(
	params: View_Params,
	limits: ^Camera_Limits,
	allocator := context.allocator,
) -> Transform_State {
	params := params
	box := center_world_box(view_projection_world(&params.projection), limits_bounds(limits))
	resolver := Projection_Resolver(view_projection_clone(&params.projection, allocator))
	return {
		view = view_make(params, allocator),
		projection_resolver = resolver,
		limits = limits^,
		center_world_box = box,
		allocator = allocator,
	}
}

// How far the zoom is from the least and the greatest that the limits allow
// at the center: `to_min` is 0 or negative within them, and `to_max` 0 or
// positive.
@(private)
transform_state_zoom_headroom :: proc(self: ^Transform_State) -> (to_min, to_max: f64) {
	view := &self.view
	domain := transform_state_domain(self)
	range := camera_domain_zoom(&domain, view_center(view, .Unwrapped).lat, false)
	return range.rest_min - view_zoom(view), range.rest_max - view_zoom(view)
}

// The domain borrows the state: valid until it changes.
@(private)
transform_state_domain :: proc(self: ^Transform_State) -> Camera_Domain {
	return transform_state_domain_for(self, &view_params(&self.view).projection)
}

// The domain borrows the state and `projection`: valid until either changes.
@(private)
transform_state_domain_for :: proc(self: ^Transform_State, projection: ^View_Projection) -> Camera_Domain {
	world := view_projection_world(projection)
	same_world := mln_style.world_mapping_equal(world^, view_world(&self.view)^)
	bounds := self.center_world_box if same_world else center_world_box(world, limits_bounds(&self.limits))
	return camera_domain_make(&self.limits, projection, bounds, &self.view)
}

// What the view is of, to change and give to `transform_state_replace`, which
// takes ownership of it.
@(private = "file", require_results)
transform_state_params :: proc(self: ^Transform_State) -> View_Params {
	return view_params_clone(view_params(&self.view), self.allocator)
}

// Takes ownership of `params`. Whether the view changed.
@(private = "file")
transform_state_replace :: proc(self: ^Transform_State, params: View_Params) -> bool {
	params := params
	world := view_projection_world(&params.projection)
	if !mln_style.world_mapping_equal(world^, view_world(&self.view)^) {
		self.center_world_box = center_world_box(world, limits_bounds(&self.limits))
	}
	current := view_params(&self.view)
	if view_params_equal(&params, current) {
		view_params_destroy(&params)
		return false
	}
	if desired, ok := &self.desired.?; ok {
		// A turn or a focus change leaves the unraised eye's distance
		// and tilt intact. A new position supersedes the terrain correction.
		if params.pose.scale == current.pose.scale &&
		   params.pose.pitch == current.pose.pitch &&
		   params.pose.center_point == current.pose.center_point &&
		   params.pose.center_altitude == current.pose.center_altitude &&
		   view_projection_equal(&params.projection, &current.projection) {
			pose := params.pose
			pose.center_point = desired.pose.center_point
			pose.scale = desired.pose.scale
			pose.pitch = desired.pose.pitch
			desired.pose = pose
		} else {
			transform_state_clear_desired(self)
		}
	}
	self.revision = intrinsics.saturating_add(self.revision, 1)
	view_replace(&self.view, params, self.allocator)
	return true
}

// Projection

// Takes ownership of `projection`.
transform_state_set_projection :: proc(self: ^Transform_State, projection: View_Projection) {
	transform_state_set_projection_resolver(self, projection, AXIS_REGIMES_RESTING)
}

// Takes ownership of `resolver`. Returns the longitude shift of the center, as
// `transform_state_commit_pose` does.
@(private)
transform_state_set_projection_resolver :: proc(
	self: ^Transform_State,
	resolver: Projection_Resolver,
	regimes: Axis_Regimes,
) -> f64 {
	old := self.projection_resolver
	self.projection_resolver = resolver
	projection_resolver_destroy(&old)
	params := view_params(&self.view)
	projection := transform_state_projection_at(self, view_mercator_zoom(&self.view), self.allocator)
	defer view_projection_destroy(&projection)
	if view_projection_equal(&projection, &params.projection) {
		return 0.0
	}
	return transform_state_commit_pose(self, params.pose, {}, regimes, nil)
}

// Returns memory from `allocator`; free it with `view_projection_destroy`.
@(private, require_results)
transform_state_projection_at :: proc(
	self: ^Transform_State,
	zoom: Mercator_Zoom,
	allocator := context.allocator,
) -> View_Projection {
	return projection_resolver_at(&self.projection_resolver, zoom, allocator)
}

when ODIN_TEST {
	@(private)
	transform_state_is_globe_at_zoom :: proc(self: ^Transform_State, zoom: f64) -> bool {
		projection := transform_state_projection_at(self, Mercator_Zoom(zoom), self.allocator)
		defer view_projection_destroy(&projection)
		return view_projection_globe_transition(&projection) > 0.0
	}
}

@(private)
transform_state_ground_zoom_at :: proc(self: ^Transform_State, zoom: Mercator_Zoom, latitude: f64) -> Ground_Zoom {
	projection := transform_state_projection_at(self, zoom, self.allocator)
	defer view_projection_destroy(&projection)
	return view_projection_ground_zoom(&projection, view_projection_apparent_zoom(&projection, zoom, latitude))
}

@(private)
transform_state_pose_at_center :: proc(self: ^Transform_State, center: mln_style.Lat_Lng) -> Pose {
	center := center
	pose := view_params(&self.view).pose
	pose.center_point = mln_style.world_mapping_project_from_center(
		view_world(&self.view),
		&center,
		1.0 / mln_style.TILE_SIZE_D,
	)
	return pose
}

@(private)
transform_state_pose_at :: proc(self: ^Transform_State, center: mln_style.Lat_Lng, zoom: Mercator_Zoom) -> Pose {
	pose := transform_state_pose_at_center(self, center)
	pose.scale = support.clamp_nan(mercator_zoom_to_scale(zoom), math.F64_MIN, math.F64_MAX)
	return pose
}

// Only a reachable projection may impose a screen floor. Raising the
// zoom to the globe's apparent minimum can select a higher flat minimum.
//
// `center` is called at most once. The returned
// projection is from `allocator`; free it with `view_projection_destroy`.
@(private = "file")
transform_state_before_screen_bounds :: proc(
	self: ^Transform_State,
	zoom: Mercator_Zoom,
	regimes: Axis_Regimes,
	center: proc(data: $D) -> mln_style.Lat_Lng,
	data: D,
	allocator := context.allocator,
) -> (
	bounded: Mercator_Zoom,
	projection: View_Projection,
) {
	zoom := zoom
	bounds := limits_bounds(&self.limits)
	if bounds == nil || self.limits.constrain_mode != .Screen || regimes.zoom != .Resting {
		return zoom, transform_state_projection_at(self, zoom, allocator)
	}
	zoom = support.min_num(zoom, Mercator_Zoom(self.limits.max_zoom))
	projection = transform_state_projection_at(self, zoom, allocator)
	// The equator has the highest Mercator floor. Only a request
	// below it needs the constrained latitude.
	floor := Apparent_Zoom(self.limits.min_zoom)
	if zoom < view_projection_zoom_for_apparent(&projection, floor, 0.0) {
		latitude := mln_style.lat_lng_bounds_constrain(bounds, center(data)).lat
		for {
			domain := transform_state_domain_for(self, &projection)
			least := Mercator_Zoom(camera_domain_zoom(&domain, latitude, true).rest_min)
			if least <= zoom {
				break
			}
			zoom = least
			view_projection_destroy(&projection)
			projection = transform_state_projection_at(self, zoom, allocator)
		}
	}
	return zoom, projection
}

@(private)
transform_state_plan_position :: proc(
	self: ^Transform_State,
	camera: ^Camera_Options,
	regimes: Axis_Regimes,
) -> (
	center: mln_style.Lat_Lng,
	zoom: Mercator_Zoom,
) {
	center, zoom, _ = transform_state_plan_position_inner(self, camera, regimes)
	return center, zoom
}

@(private)
transform_state_screen_clamps_current :: proc(self: ^Transform_State) -> bool {
	camera: Camera_Options
	_, _, clamped := transform_state_plan_position_inner(self, &camera, AXIS_REGIMES_RESTING)
	return clamped
}

// The captures of `transform_state_plan_position_inner`'s requested center: the
// camera's, or else the view's.
@(private = "file")
Planned_Center_Env :: struct {
	camera: ^Camera_Options, // Borrowed: valid for the call.
	view:   ^View, // Borrowed: valid for the call.
}

// `clamped` is whether the screen bounds constrain the center.
@(private = "file")
transform_state_plan_position_inner :: proc(
	self: ^Transform_State,
	camera: ^Camera_Options,
	regimes: Axis_Regimes,
) -> (
	center: mln_style.Lat_Lng,
	zoom: Mercator_Zoom,
	clamped: bool,
) {
	public_zoom, zooms := camera.zoom.?
	requested := Mercator_Zoom(public_zoom) if zooms else view_mercator_zoom(&self.view)
	env := Planned_Center_Env{camera, &self.view}
	planned_center :: proc(env: ^Planned_Center_Env) -> mln_style.Lat_Lng {
		return env.camera.center.? or_else view_center(env.view, .Unwrapped)
	}
	projection: View_Projection
	requested, projection = transform_state_before_screen_bounds(
		self,
		requested,
		regimes,
		planned_center,
		&env,
		self.allocator,
	)
	defer view_projection_destroy(&projection)
	zoom = requested
	// A higher floor may select another projection. Re-evaluate its
	// floor from the request before consuming the center or anchor.
	for {
		domain := transform_state_domain_for(self, &projection)
		raised := camera_domain_screen_zoom(&domain, requested, regimes)
		if raised > zoom {
			zoom = raised
			next := transform_state_projection_at(self, zoom, self.allocator)
			if !view_projection_equal(&next, &projection) {
				view_projection_destroy(&projection)
				projection = next
				continue
			}
			view_projection_destroy(&next)
		}
		held: mln_style.Lat_Lng
		held, clamped = camera_domain_plan_screen(&domain, camera, requested, zoom, regimes)
		center = held if clamped else planned_center(&env)
		if self.limits.bounds != nil && regimes.pan == .Resting {
			center = camera_domain_bounds_copy(&domain, center)
		}
		return center, zoom, clamped
	}
}

// `transform_state_resolve_pose`, and the longitude shift in degrees that
// brought the center into the world copy that walls hold it in. `resolved` is
// from `allocator`; free it with `resolved_pose_destroy`.
@(private = "file")
transform_state_resolve_pose_shifted :: proc(
	self: ^Transform_State,
	desired: Pose,
	fields: Camera_Fields,
	regimes: Axis_Regimes,
	latch: Maybe(Bearing_Latch),
	allocator := context.allocator,
) -> (
	resolved: Resolved_Pose,
	lon_shift: f64,
) {
	intent: Zoom_Intent = Zoom_Intent_Absolute{}
	if .Center in fields && .Zoom not_in fields {
		intent = view_apparent_zoom(&self.view)
	}
	return transform_state_resolve_with_intent(self, desired, intent, regimes, latch, allocator)
}

// Moving the center preserves the planet's apparent size unless the
// motion also owns the public zoom, even when that zoom hasn't changed.
//
// Returns memory from `allocator`; free it with `resolved_pose_destroy`.
@(private, require_results)
transform_state_resolve_pose :: proc(
	self: ^Transform_State,
	desired: Pose,
	fields: Camera_Fields,
	regimes: Axis_Regimes,
	latch: Maybe(Bearing_Latch),
	allocator := context.allocator,
) -> Resolved_Pose {
	resolved, _ := transform_state_resolve_pose_shifted(self, desired, fields, regimes, latch, allocator)
	return resolved
}

// Returns memory from `allocator`; free it with `resolved_pose_destroy`.
@(private, require_results)
transform_state_resolve_center_at_apparent_zoom :: proc(
	self: ^Transform_State,
	center: mln_style.Lat_Lng,
	zoom: Apparent_Zoom,
	allocator := context.allocator,
) -> Resolved_Pose {
	resolved, _ := transform_state_resolve_with_intent(
		self,
		transform_state_pose_at_center(self, center),
		zoom,
		AXIS_REGIMES_RESTING,
		nil,
		allocator,
	)
	return resolved
}

// The captures of `transform_state_resolve_with_intent`'s requested center.
@(private = "file")
Desired_Center_Env :: struct {
	desired: ^Pose, // Borrowed: valid for the call.
	world:   ^mln_style.World_Mapping, // Borrowed: valid for the call.
}

// As `transform_state_resolve_pose_shifted`, under `intent`.
@(private = "file")
transform_state_resolve_with_intent :: proc(
	self: ^Transform_State,
	desired: Pose,
	intent: Zoom_Intent,
	regimes: Axis_Regimes,
	latch: Maybe(Bearing_Latch),
	allocator := context.allocator,
) -> (
	resolved: Resolved_Pose,
	lon_shift: f64,
) {
	desired, intent := desired, intent
	world := view_world(&self.view)
	was_walled := transform_state_walled_in_one_copy(self)
	scaled := support.is_finite(desired.scale) && desired.scale > 0.0
	scale := desired.scale if scaled else view_scale(&self.view)
	requested := mercator_zoom_from_scale(scale)
	env := Desired_Center_Env{&desired, world}
	desired_center :: proc(env: ^Desired_Center_Env) -> mln_style.Lat_Lng {
		return pose_center(env.desired, env.world)
	}
	limited, projection := transform_state_before_screen_bounds(
		self,
		requested,
		regimes,
		desired_center,
		&env,
		allocator,
	)
	if limited != requested {
		scale = mercator_zoom_to_scale(limited)
	}
	for {
		candidate := desired
		if scaled {
			candidate.scale = scale
		}
		target := view_projection_world(&projection)
		if !mln_style.world_mapping_equal(target^, world^) {
			center := pose_center(&desired, world)
			point := mln_style.world_mapping_project_from_center(target, &center, 1.0 / mln_style.TILE_SIZE_D)
			candidate.center_point = point if support.is_finite(point) else {}
		}
		lon_shift = 0.0
		will_wall :=
			mln_style.world_mapping_wraps(target) &&
			view_projection_globe_transition(&projection) == 0.0 &&
			self.limits.constrain_mode == .Width_And_Height
		if !was_walled && will_wall && self.limits.bounds == nil {
			center := pose_center(&candidate, target)
			longitude := center.lon
			if !(longitude >= -mln_style.LONGITUDE_MAX && longitude <= mln_style.LONGITUDE_MAX) {
				wrapped := mln_style.world_mapping_wrap(target, center)
				lon_shift = wrapped.lon - longitude
				point := mln_style.world_mapping_project_from_center(target, &wrapped, 1.0 / mln_style.TILE_SIZE_D)
				if support.is_finite(point) {
					candidate.center_point = point
				}
			}
		}
		domain := transform_state_domain_for(self, &projection)
		pose := camera_domain_constrain_pose(&domain, candidate, intent, regimes, latch)
		// A new projection can raise the floor again. The ceiling is
		// common to all projections, so after the first clamp only a
		// higher floor can change the zoom. Reuse only the landed scale.
		_, by_zoom := self.projection_resolver.(Projection_Resolver_By_Zoom)
		if by_zoom && pose.scale != scale && (scale == desired.scale || pose.scale > scale) {
			next := transform_state_projection_at(self, mercator_zoom_from_scale(pose.scale), allocator)
			if !view_projection_equal(&next, &projection) {
				view_projection_destroy(&projection)
				projection = next
				intent = Zoom_Intent_Absolute{}
				scale = pose.scale
				continue
			}
			view_projection_destroy(&next)
		}
		return {pose = pose, projection = projection}, lon_shift
	}
}

// Takes ownership of `resolved`. Whether the view changed.
@(private = "file")
transform_state_replace_pose :: proc(self: ^Transform_State, resolved: Resolved_Pose) -> bool {
	// The projection is the only field of the parameters that owns memory, so
	// a copy of the view's with another one owns just that.
	params := view_params(&self.view)^
	params.pose = resolved.pose
	params.projection = resolved.projection
	return transform_state_replace(self, params)
}

// Moves the view to where the limits allow `desired`, and returns the
// longitude shift in degrees that brought the center into the world copy that
// walls hold it in.
@(private)
transform_state_commit_pose :: proc(
	self: ^Transform_State,
	desired: Pose,
	fields: Camera_Fields,
	regimes: Axis_Regimes,
	latch: Maybe(Bearing_Latch),
) -> f64 {
	resolved, lon_shift := transform_state_resolve_pose_shifted(self, desired, fields, regimes, latch, self.allocator)
	transform_state_replace_pose(self, resolved)
	return lon_shift
}

// Free camera

@(private = "file")
transform_state_update_state_from_camera :: proc(self: ^Transform_State, camera: ^Camera_Pose) {
	pos := camera.position
	forward := camera_pose_forward(camera)
	dz := forward.z
	new_roll, raw_pitch, new_bearing := camera_pose_orientation_angles(camera)
	domain := transform_state_domain(self)
	new_pitch := camera_domain_trial_pitch(&domain, raw_pitch)
	dist := view_camera_to_center_distance(&self.view)
	zoom, travel: f64
	if dz < -1e-9 && pos.z > 1e-9 && new_pitch <= max_mercator_horizon_angle() {
		zoom = libc.log2(dist / (pos.z / math.cos(new_pitch) * mln_style.TILE_SIZE_D))
		travel = -pos.z / dz
	} else {
		// The scale of zoom 14.
		new_scale := mln_style.clamp_f64(16_384.0, transform_state_min_scale(self), transform_state_max_scale(self))
		zoom, travel = 14.0, dist / new_scale / mln_style.TILE_SIZE_D
	}
	ground := pos.xy + forward.xy * travel
	center, err := mln_style.world_mapping_lat_lng_from_world(view_world(&self.view), &ground)
	if err != nil {
		return
	}
	pose := transform_state_pose_at(self, center, Mercator_Zoom(zoom))
	pose.bearing = new_bearing
	pose.pitch = new_pitch
	pose.roll = new_roll
	height := pos.z + dz * travel
	if height == 0.0 {
		pose.center_altitude = 0.0
	} else {
		// A horizontal or upward ray can end above the surface. Convert
		// its world height at the center the constraints actually allow.
		target := transform_state_resolve_pose(
			self,
			pose,
			CAMERA_FIELDS_POSITION,
			AXIS_REGIMES_RESTING,
			nil,
			self.allocator,
		)
		defer resolved_pose_destroy(&target)
		target_center := resolved_pose_center(&target)
		pose.center_altitude =
			height *
			mln_style.world_mapping_height_meters_per_world_unit(
				view_projection_world(&target.projection),
				&target_center,
			)
	}
	transform_state_commit_pose(self, pose, CAMERA_FIELDS_POSITION, AXIS_REGIMES_RESTING, nil)
}

@(private = "file")
transform_state_constrained_camera_position :: proc(
	self: ^Transform_State,
	position: [3]f64,
) -> (
	constrained: [3]f64,
	ok: bool,
) {
	if glam.d_vec3_is_nan(position) {
		return {}, false
	}
	dist := view_camera_to_center_distance(&self.view)
	ground := position.xy
	center, err := mln_style.world_mapping_lat_lng_from_world(view_world(&self.view), &ground)
	if err != nil {
		return {}, false
	}
	domain := transform_state_domain(self)
	zoom := camera_domain_zoom(&domain, center.lat, false)
	z := mln_style.clamp_f64(
		position.z,
		dist / world_size(zoom_scale(zoom.rest_max)),
		dist / world_size(zoom_scale(zoom.rest_min)),
	)
	return [3]f64{position.x, position.y, z}, true
}

@(private = "file")
transform_state_constrained_camera_orientation :: proc(
	orientation: quaternion256,
) -> (
	constrained: quaternion256,
	ok: bool,
) {
	if glam.d_quat_is_nan(orientation) || glam.d_quat_length(orientation) == 0.0 {
		return {}, false
	}
	q := glam.d_quat_normalize(orientation)
	return camera_pose_orientation_from_frame(glam.d_quat_mul_vec3(q, {0, 0, -1}), glam.d_quat_mul_vec3(q, {0, -1, 0}))
}

@(private)
transform_state_set_free_camera_options :: proc(self: ^Transform_State, options: ^Free_Camera_Options) {
	if !transform_state_is_valid(self) {
		return
	}
	camera := view_camera_pose(&self.view)
	changed := false
	if orientation, ok := options.orientation.?; ok && orientation != camera.orientation {
		if o, constrained := transform_state_constrained_camera_orientation(orientation); constrained {
			camera.orientation = o
			changed = true
		}
	}
	if position, ok := options.position.?; ok && position != camera.position {
		if p, constrained := transform_state_constrained_camera_position(self, position); constrained {
			camera.position = p
			changed = true
		}
	}
	if changed {
		transform_state_update_state_from_camera(self, &camera)
	}
}

// Dimensions, setters & options

transform_state_set_size :: proc(self: ^Transform_State, size: mln_style.Size) {
	params := transform_state_params(self)
	params.size = size
	transform_state_replace(self, params)
}

@(private)
transform_state_set_frustum_offset :: proc(self: ^Transform_State, offset: ^Edge_Insets) {
	params := transform_state_params(self)
	params.frustum_offset = offset^
	transform_state_replace(self, params)
}

@(private)
transform_state_set_north_orientation :: proc(self: ^Transform_State, orientation: North_Orientation) {
	params := transform_state_params(self)
	params.north_orientation = orientation
	transform_state_replace(self, params)
}

@(private)
transform_state_set_center_clamped_to_ground :: proc(self: ^Transform_State, clamped: bool) {
	params := transform_state_params(self)
	params.center_clamped_to_ground = clamped
	transform_state_replace(self, params)
}

@(private)
transform_state_set_padding :: proc(self: ^Transform_State, padding: ^Edge_Insets) {
	params := transform_state_params(self)
	params.padding = padding^
	transform_state_replace(self, params)
}

@(private)
transform_state_set_focus :: proc(self: ^Transform_State, focus: Focus) {
	params := transform_state_params(self)
	params.pose.focus = focus
	transform_state_replace(self, params)
}

@(private, require_results)
transform_state_camera_options :: proc(self: ^Transform_State) -> Camera_Options {
	return camera_options_from_camera(view_camera(&self.view))
}

// Zoom & limits

// Validates and stores `limits`, returning whether they changed, and whether
// their bounds or constrain mode did. The error lives in temp memory.
@(private)
transform_state_set_limits_deferred :: proc(
	self: ^Transform_State,
	limits: ^Camera_Limits,
) -> (
	changed: bool,
	bounds_or_constrain_changed: bool,
	err: mln_style.Error,
) {
	limits := camera_limits_validated(limits^) or_return
	domain := transform_state_domain(self)
	least_scale := camera_domain_min_scale_for_mode(&domain, limits.constrain_mode, zoom_scale(limits.min_zoom))
	if zoom_scale(limits.max_zoom) < least_scale {
		return false, false, mln_style.error_invalid_argument(
			"the maximum zoom must be at least the least zoom the view allows",
		)
	}
	bounds, current := limits_bounds(&limits), limits_bounds(&self.limits)
	bounds_changed :=
		(bounds != nil) != (current != nil) || (bounds != nil && !mln_style.lat_lng_bounds_equal(bounds, current))
	constrain_changed := limits.constrain_mode != self.limits.constrain_mode
	changed = !camera_limits_equal(&limits, &self.limits)
	self.limits = limits
	if bounds_changed {
		self.center_world_box = center_world_box(view_world(&self.view), limits_bounds(&self.limits))
	}
	return changed, bounds_changed || constrain_changed, nil
}

// nil is success; the error lives in temp memory.
@(require_results)
transform_state_set_limits :: proc(self: ^Transform_State, limits: Camera_Limits) -> mln_style.Error {
	limits := limits
	_, err := transform_state_apply_limits(self, &limits)
	return err
}

// Whether the limits changed. The error lives in temp memory.
@(private)
transform_state_apply_limits :: proc(
	self: ^Transform_State,
	limits: ^Camera_Limits,
) -> (
	changed: bool,
	err: mln_style.Error,
) {
	constrain_changed: bool
	changed, constrain_changed = transform_state_set_limits_deferred(self, limits) or_return
	if constrain_changed {
		transform_state_rebase_copy_for_limits(self)
		transform_state_commit_pose(self, view_params(&self.view).pose, {}, AXIS_REGIMES_POSITION, nil)
	}
	return changed, nil
}

@(private = "file")
transform_state_min_scale :: proc(self: ^Transform_State) -> f64 {
	return zoom_scale(self.limits.min_zoom)
}

@(private = "file")
transform_state_max_scale :: proc(self: ^Transform_State) -> f64 {
	return zoom_scale(self.limits.max_zoom)
}

@(require_results)
transform_state_min_zoom :: proc(self: ^Transform_State) -> f64 {
	domain := transform_state_domain(self)
	return f64(camera_domain_min_zoom(&domain))
}

// Sets the bearing clockwise from north, in radians.
transform_state_set_bearing_rad :: proc(self: ^Transform_State, bearing: f64) {
	if !support.is_finite(bearing) {
		return
	}
	params := transform_state_params(self)
	params.pose.bearing = bearing
	transform_state_replace(self, params)
}

when ODIN_TEST {
	@(private)
	transform_state_set_fov :: proc(self: ^Transform_State, fov: f64) {
		if !support.is_finite(fov) {
			return
		}
		params := transform_state_params(self)
		params.pose.fov = fov
		transform_state_replace(self, params)
	}

	@(private)
	transform_state_set_roll :: proc(self: ^Transform_State, roll: f64) {
		if !support.is_finite(roll) {
			return
		}
		params := transform_state_params(self)
		params.pose.roll = roll
		transform_state_replace(self, params)
	}
}

transform_state_set_pitch :: proc(self: ^Transform_State, pitch: f64) {
	if !support.is_finite(pitch) {
		return
	}
	params := transform_state_params(self)
	params.pose.pitch = pitch
	transform_state_replace(self, params)
}

transform_state_set_camera_projection :: proc(self: ^Transform_State, proj: Camera_Projection) {
	if !camera_projection_is_finite(proj) {
		return
	}
	params := transform_state_params(self)
	params.camera_projection = proj
	transform_state_replace(self, params)
}

@(private, require_results)
transform_state_is_valid :: proc(self: ^Transform_State) -> bool {
	scale := view_scale(&self.view)
	return(
		view_is_valid(&self.view) &&
		(scale > 0.0 if view_is_globe(&self.view) else scale >= transform_state_min_scale(self)) &&
		scale <= transform_state_max_scale(self) \
	)
}

// Whether `Constrain_Mode.Width_And_Height` walls the view in the first
// copy of the world, as it does a flat view of a world that wraps.
@(private = "file")
transform_state_walled_in_one_copy :: proc(self: ^Transform_State) -> bool {
	return(
		mln_style.world_mapping_wraps(view_world(&self.view)) &&
		!view_is_globe(&self.view) &&
		self.limits.constrain_mode == .Width_And_Height \
	)
}

// Keeps the visible meridian when a view enters a single-copy walled flat
// mode (`Constrain_Mode.Width_And_Height` without explicit bounds) from
// another world copy. Longitudes already in `[-180, 180]` stay untouched
// so `+180°` stays on the east wall.
@(private = "file")
transform_state_enter_single_copy :: proc(
	self: ^Transform_State,
	center: mln_style.Unwrapped_Lat_Lng,
) -> mln_style.Unwrapped_Lat_Lng {
	longitude := center.lon
	if transform_state_walled_in_one_copy(self) &&
	   self.limits.bounds == nil &&
	   !(longitude >= -mln_style.LONGITUDE_MAX && longitude <= mln_style.LONGITUDE_MAX) {
		return mln_style.Unwrapped_Lat_Lng(
			mln_style.world_mapping_wrap(view_world(&self.view), mln_style.Lat_Lng(center)),
		)
	}
	return center
}

// Re-expresses the center in the world copy the current limits apply to
// (nearest copy of narrow bounds, or `[-180, 180)` when entering
// `Constrain_Mode.Width_And_Height` without bounds from another copy),
// returning the whole-turn longitude offset applied. Moves only by whole
// turns so the visible map stays identical.
@(private)
transform_state_rebase_copy_for_limits :: proc(self: ^Transform_State) -> f64 {
	current := view_center_unwrapped(&self.view)
	copy_: mln_style.Unwrapped_Lat_Lng
	if self.limits.bounds != nil {
		domain := transform_state_domain(self)
		copy_ = mln_style.Unwrapped_Lat_Lng(camera_domain_bounds_copy(&domain, mln_style.Lat_Lng(current)))
	} else {
		copy_ = transform_state_enter_single_copy(self, current)
	}
	shift := copy_.lon - current.lon
	if abs(shift) > 1e-9 {
		center := mln_style.Lat_Lng(copy_)
		point := mln_style.world_mapping_project_from_center(
			view_world(&self.view),
			&center,
			1.0 / mln_style.TILE_SIZE_D,
		)
		if support.is_finite(point) {
			params := transform_state_params(self)
			params.pose.center_point = point
			transform_state_replace(self, params)
			return shift
		}
	}
	return 0.0
}

// Whether the camera may move from one copy of the world to another:
// where the world wraps and neither bounds nor walls keep it in one.
@(private, require_results)
transform_state_moves_between_copies :: proc(self: ^Transform_State) -> bool {
	return(
		mln_style.world_mapping_wraps(view_world(&self.view)) &&
		self.limits.bounds == nil &&
		!transform_state_walled_in_one_copy(self) \
	)
}

// Placement & movement

when ODIN_TEST {
	// nil is success; the error lives in temp memory.
	@(private, require_results)
	transform_state_move_lat_lng :: proc(
		self: ^Transform_State,
		lat_lng: ^mln_style.Lat_Lng,
		anchor: ^Screen_Coordinate,
	) -> mln_style.Error {
		return transform_state_move_lat_lng_at(self, lat_lng, anchor, 0.0)
	}

	// nil is success; the error lives in temp memory.
	@(private, require_results)
	transform_state_move_lat_lng_at :: proc(
		self: ^Transform_State,
		lat_lng: ^mln_style.Lat_Lng,
		anchor: ^Screen_Coordinate,
		height: f64,
	) -> mln_style.Error {
		return transform_state_hold_location(self, lat_lng, anchor, height, AXIS_REGIMES_RESTING, nil)
	}
}

// nil is success; the error lives in temp memory.
@(private, require_results)
transform_state_hold_location :: proc(
	self: ^Transform_State,
	lat_lng: ^mln_style.Lat_Lng,
	anchor: ^Screen_Coordinate,
	height: f64,
	regimes: Axis_Regimes,
	latch: Maybe(Bearing_Latch),
) -> mln_style.Error {
	center: mln_style.Lat_Lng
	if view_is_globe(&self.view) {
		held: bool
		center, held = vertical_perspective_projection_center_for_location_at_point(
			&self.view,
			lat_lng,
			anchor,
			height,
		)
		if !held {
			return nil
		}
	} else {
		center = transform_state_center_for_lat_lng_at(self, lat_lng, anchor, height) or_return
	}
	transform_state_commit_pose(self, transform_state_pose_at_center(self, center), {.Center}, regimes, latch)
	return nil
}

// The error lives in temp memory.
@(private)
transform_state_center_for_lat_lng_at :: proc(
	self: ^Transform_State,
	lat_lng: ^mln_style.Lat_Lng,
	anchor: ^Screen_Coordinate,
	height: f64,
) -> (
	center: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	view := &self.view
	if view_is_globe(view) && !mln_style.size_is_empty(view_size(view)) {
		held, ok := vertical_perspective_projection_center_for_location_at_point(view, lat_lng, anchor, height)
		if !ok {
			return {}, mln_style.error_invalid_argument("no center holds the location at the point")
		}
		return held, nil
	}
	scale, world := view_scale(view), view_world(view)
	view_center_ := view_center(view, .Unwrapped)
	cc := mln_style.world_mapping_project(world, &view_center_, scale)
	lc := mln_style.world_mapping_project(world, lat_lng, scale)
	anchored := view_screen_coordinate_to_lat_lng_at(view, anchor, height, .Unwrapped) or_return
	ac := mln_style.world_mapping_project(world, &anchored, scale)
	point := cc + lc - ac
	return mln_style.world_mapping_unproject(world, &point, scale, .Unwrapped)
}

transform_state_set_lat_lng_zoom :: proc(self: ^Transform_State, lat_lng: ^mln_style.Unwrapped_Lat_Lng, zoom: f64) {
	if !support.is_finite(zoom) {
		return
	}
	desired := transform_state_pose_at(self, mln_style.Lat_Lng(lat_lng^), Mercator_Zoom(zoom))
	projection := transform_state_projection_at(self, Mercator_Zoom(zoom), self.allocator)
	defer view_projection_destroy(&projection)
	same_projection := view_projection_equal(&projection, &view_params(&self.view).projection)
	regimes := AXIS_REGIMES_POSITION if same_projection else AXIS_REGIMES_RESTING
	transform_state_commit_pose(self, desired, CAMERA_FIELDS_POSITION, regimes, nil)
}

@(private)
transform_state_set_center_altitude :: proc(self: ^Transform_State, alt_m: f64) {
	if !support.is_finite(alt_m) {
		return
	}
	desired := self.desired
	self.desired = nil
	params := transform_state_params(self)
	params.pose.center_altitude = alt_m
	transform_state_replace(self, params)
	self.desired = desired
}

@(private)
transform_state_set_terrain_min_elevation :: proc(self: ^Transform_State, min_elevation: Maybe(f64)) {
	if elevation, ok := min_elevation.?; ok && !support.is_finite(elevation) {
		return
	}
	params := transform_state_params(self)
	params.terrain_min_elevation = min_elevation
	transform_state_replace(self, params)
}

// Terrain helpers

@(private)
transform_state_raise_eye :: proc(self: ^Transform_State, lift: f64) -> bool {
	view := &self.view
	if !support.is_finite(lift) || !view_is_valid(view) {
		return false
	}
	distance := view_camera_to_center_distance(view)
	sin_pitch, cos_pitch := support.sin_cos(view_pitch(view))
	across := sin_pitch * distance
	up := cos_pitch * distance + lift / transform_state_height_meters_per_pixel(view)
	raised := libc.hypot(across, up)
	if raised == 0.0 {
		return false
	}
	pose := view_params(view).pose
	pose.scale = view_scale(view) * (distance / raised)
	pose.pitch = libc.atan2(across, up)
	resolved := transform_state_resolve_pose(self, pose, {.Zoom}, AXIS_REGIMES_RESTING, nil, self.allocator)
	desired, already_raised := self.desired.?
	self.desired = nil
	if !already_raised {
		params := view_params(view)
		desired = Resolved_Pose {
			pose       = params.pose,
			projection = view_projection_clone(&params.projection, self.allocator),
		}
	}
	changed := transform_state_replace_pose(self, resolved)
	if changed || already_raised {
		self.desired = desired
	} else {
		resolved_pose_destroy(&desired)
	}
	return changed
}

@(private)
transform_state_restore_desired :: proc(self: ^Transform_State) {
	desired, ok := self.desired.?
	if !ok {
		return
	}
	self.desired = nil
	defer resolved_pose_destroy(&desired)
	pose := desired.pose
	world := view_world(&self.view)
	if !mln_style.world_mapping_equal(view_projection_world(&desired.projection)^, world^) {
		center := resolved_pose_center(&desired)
		pose.center_point = mln_style.world_mapping_project_from_center(world, &center, 1.0 / mln_style.TILE_SIZE_D)
	}
	pose.center_altitude = view_center_altitude(&self.view)
	transform_state_commit_pose(self, pose, CAMERA_FIELDS_POSITION, AXIS_REGIMES_RESTING, nil)
}

// Probe clearance off-screen so a repeated correction leaves the displayed revision alone.
//
// Returns memory from `allocator`; free it with `transform_state_destroy`.
@(private, require_results)
transform_state_terrain_trial :: proc(
	self: ^Transform_State,
	allocator := context.allocator,
) -> (
	trial: Transform_State,
	ok: bool,
) {
	if self.desired == nil {
		return {}, false
	}
	trial = transform_state_clone(self, allocator)
	transform_state_restore_desired(&trial)
	return trial, true
}

// Takes ownership of `trial`.
@(private)
transform_state_display_trial :: proc(self: ^Transform_State, trial: Transform_State) {
	trial := trial
	transform_state_replace(self, view_params_clone(view_params(&trial.view), self.allocator))
	transform_state_clear_desired(self)
	self.desired = trial.desired
	trial.desired = nil
	transform_state_destroy(&trial)
}

@(private)
transform_state_recenter_on :: proc(self: ^Transform_State, hit: ^Ground_Hit) -> bool {
	if !view_is_valid(&self.view) {
		return false
	}
	center: mln_style.Unwrapped_Lat_Lng
	altitude: f64
	zoom: Mercator_Zoom
	found: bool
	if view_is_globe(&self.view) {
		center, altitude, zoom, found = transform_state_recentered_on_sphere(&self.view, hit)
	} else {
		center, altitude, zoom, found = transform_state_recentered_on_plane(self, hit)
	}
	if !found {
		return false
	}
	// Refuse a correction that would move the eye off the line of sight.
	desired := transform_state_pose_at(self, mln_style.Lat_Lng(center), zoom)
	desired.center_altitude = altitude
	moved := transform_state_resolve_pose(
		self,
		desired,
		CAMERA_FIELDS_POSITION,
		AXIS_REGIMES_RESTING,
		nil,
		self.allocator,
	)
	landed := resolved_pose_center(&moved)
	latitude_off := landed.lat - center.lat
	longitude_off := landed.lon - center.lon
	if abs(f64(resolved_pose_zoom(&moved) - zoom)) > 1e-9 ||
	   abs(latitude_off) > 1e-9 ||
	   abs(mln_style.wrap(longitude_off, -180.0, 180.0)) > 1e-9 ||
	   abs(moved.pose.pitch - desired.pitch) > 1e-9 ||
	   abs(mln_style.wrap(moved.pose.bearing - desired.bearing, -math.PI, math.PI)) > 1e-6 {
		resolved_pose_destroy(&moved)
		return false
	}
	transform_state_replace_pose(self, moved)
	return true
}

@(private = "file")
transform_state_recentered_on_plane :: proc(
	self: ^Transform_State,
	hit: ^Ground_Hit,
) -> (
	center: mln_style.Unwrapped_Lat_Lng,
	altitude: f64,
	zoom: Mercator_Zoom,
	ok: bool,
) {
	view := &self.view
	mapping := view_world(view)
	eye := view_eye_position(view)
	camera := view_camera_pose(view)
	forward := camera_pose_forward(&camera)
	location := ground_hit_location(hit, mapping, .Unwrapped)
	meters := mln_style.world_mapping_height_meters_per_world_unit(mapping, &location)
	distance := linalg.dot(
		[3]f64{(hit.world.x - eye.x) * meters, (hit.world.y - eye.y) * meters, hit.height - eye.z},
		forward,
	)
	if !(support.is_finite(distance) && distance > 0.0) {
		return {}, 0.0, 0.0, false
	}
	world := eye.xy + forward.xy * distance / meters
	unprojected, err := mln_style.world_mapping_unproject(mapping, &world, 1.0 / mln_style.TILE_SIZE_D, .Unwrapped)
	if err != nil {
		return {}, 0.0, 0.0, false
	}
	return mln_style.Unwrapped_Lat_Lng(unprojected),
		eye.z + forward.z * distance,
		mercator_zoom_from_scale(view_camera_to_center_distance(view) * meters / distance / mln_style.TILE_SIZE_D),
		true
}

@(private = "file")
transform_state_recentered_on_sphere :: proc(
	view: ^View,
	hit: ^Ground_Hit,
) -> (
	center: mln_style.Unwrapped_Lat_Lng,
	altitude: f64,
	zoom: Mercator_Zoom,
	ok: bool,
) {
	radius :: proc(h: f64) -> f64 {
		return 1.0 + h / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
	}
	eye := view_globe_camera_position(view)
	view_center_ := view_center(view, .Unwrapped)
	middle := vertical_perspective_projection_surface_vector(&view_center_) * radius(view_center_altitude(view))
	forward := glam.d_vec3_normalize(middle - eye)
	location := ground_hit_location(hit, view_world(view), .Unwrapped)
	target := vertical_perspective_projection_surface_vector(&location) * radius(hit.height)
	distance := linalg.dot(target - eye, forward)
	if !(support.is_finite(distance) && distance > 0.0) {
		return {}, 0.0, 0.0, false
	}
	point := eye + forward * distance
	length := linalg.length(point)
	surface := vertical_perspective_projection_surface_vector_to_lat_lng(point / length) or_return
	loc := mln_style.Unwrapped_Lat_Lng(view_lat_lng_near_center(view, &surface))
	base := Apparent_Zoom(MIN_ZOOM)
	r0 := vertical_perspective_projection_globe_radius_at(base)
	apparent := base + Apparent_Zoom(scale_zoom(view_camera_to_center_distance(view) / distance / r0))
	return loc,
		(length - 1.0) * VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS,
		view_projection_zoom_for_apparent(&view_params(view).projection, apparent, loc.lat),
		true
}

@(private = "file")
transform_state_height_meters_per_pixel :: proc(view: ^View) -> f64 {
	if view_is_globe(view) {
		return VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS / view_globe_radius(view)
	}
	return view_meters_per_pixel(view)
}
