package mln_engine

import "core:time"
import mln_style "mln:style"
import "mln:support"

// Terrain clearance, center clamping, altitude easing, and rest-on-ground rules.

@(private = "file")
MAX_EYE_RAISES :: 8

@(private = "file")
Heights :: enum {
	Drawn,
	Clearance,
}

// The terrain that the camera stands on.
//
// Free it with `terrain_ground_destroy`.
@(private)
Terrain_Ground :: struct {
	elevation: ^Elevation, // Strong. May be nil.
	clamped:   bool,
}

@(private)
terrain_ground_destroy :: proc(self: ^Terrain_Ground) {
	ground := self.elevation
	self^ = {}
	elevation_release(ground)
}

// Takes ownership of `terrain`.
@(private)
transform_set_terrain :: proc(self: ^Transform, terrain: Maybe(Terrain_Ground)) {
	clamped := transform_clamped(self)
	goes := self.terrain != nil && terrain == nil
	old := self.terrain
	self.terrain = terrain
	if ground, ok := &old.?; ok {
		terrain_ground_destroy(ground)
	}
	if goes {
		self.gesture.altitude = nil
		transform_state_restore_desired(&self.state)
		transform_leave_ground(self)
		if clamped {
			transform_go_to_sea_level(self)
		}
	}
}

@(private = "file")
transform_leave_ground :: proc(self: ^Transform) -> bool {
	fit := view_terrain_min_elevation(&self.state.view) != nil
	if fit {
		transform_state_set_terrain_min_elevation(&self.state, nil)
	}
	return fit
}

@(private = "file")
transform_go_to_sea_level :: proc(self: ^Transform) {
	if view_center_altitude(&self.state.view) != 0.0 {
		transform_state_set_center_altitude(&self.state, 0.0)
	}
}

@(private = "file")
transform_fit_planes :: proc(self: ^Transform, elevation: ^Elevation) {
	min_elevation := lowest_ground(&self.state.view, elevation)
	if fit, ok := view_terrain_min_elevation(&self.state.view).?; !ok || min_elevation != fit {
		transform_state_set_terrain_min_elevation(&self.state, min_elevation)
	}
}

// Updates near/far planes and keeps a resting or gesturing camera clear of terrain.
@(private)
transform_follow_terrain :: proc(self: ^Transform) -> bool {
	terrain := (&self.terrain.?) or_return
	elevation, clamped := elevation_retain(terrain.elevation), terrain.clamped
	defer elevation_release(elevation)
	before := self.state.revision
	if elevation != nil {
		transform_fit_planes(self, elevation)
	} else if transform_leave_ground(self) && clamped {
		transform_go_to_sea_level(self)
	}
	at_rest := !transform_is_camera_moving(self) && !transform_in_transition(self)
	if transform_gesture_holds_altitude(self) {
		transform_lift(self, elevation)
	} else if at_rest {
		transform_place_at_rest(self, elevation, clamped)
	}
	return self.state.revision != before
}

// `elevation` may be nil.
@(private = "file")
transform_place_at_rest :: proc(self: ^Transform, elevation: ^Elevation, clamped: bool) {
	ground := elevation if clamped else nil
	trial, tries := transform_state_terrain_trial(&self.state, self.allocator)
	if tries {
		transform_stand(&trial, ground)
		if !clearance_known_under(&trial.view, elevation) {
			transform_state_destroy(&trial)
			tries = false
		}
	}
	state := &trial
	if !tries {
		transform_stand(&self.state, ground)
		state = &self.state
	}
	for _ in 0 ..< MAX_EYE_RAISES {
		transform_raise_clear_of_ground(state, elevation, .Clearance)
		if !transform_stand(state, ground) {
			break
		}
	}
	if tries {
		transform_state_display_trial(&self.state, trial)
	}
}

@(private)
transform_clamped :: proc(self: ^Transform) -> bool {
	terrain := self.terrain.? or_return
	return terrain.clamped
}

@(private)
transform_gesture_holds_altitude :: proc(self: ^Transform) -> bool {
	if gesture_state_is_active(&self.gesture) {
		return true
	}
	if !gesture_state_is_gliding(&self.gesture) {
		return false
	}
	for &track in self.tracks {
		if track_is_command(&track) {
			return false
		}
	}
	return true
}

@(private)
transform_stand_on_ground :: proc(self: ^Transform) -> bool {
	terrain := (&self.terrain.?) or_return
	return transform_stand(&self.state, terrain.elevation)
}

// `ground` may be nil.
@(private = "file")
transform_stand :: proc(state: ^Transform_State, ground: ^Elevation) -> bool {
	if ground == nil {
		return false
	}
	view := &state.view
	altitude := elevation_ground_at(ground, view_center(view, .Wrapped)) or_return
	if altitude == view_center_altitude(view) {
		return false
	}
	transform_state_set_center_altitude(state, altitude)
	return true
}

// What `transform_plan_altitude` plans for a change as it is submitted: its
// source, and the location it holds under a pixel.
@(private)
Transform_Plan_Altitude_Submission :: struct {
	source: Camera_Change_Source,
	hold:   Maybe(Anchor_Hold),
}

@(private)
transform_plan_altitude :: proc(
	self: ^Transform,
	pose: ^Pose,
	now: Maybe(time.Tick),
	submission: Maybe(Transform_Plan_Altitude_Submission),
) -> bool {
	before := self.last_frame
	self.last_frame = now
	terrain := (&self.terrain.?) or_return
	if terrain.elevation == nil || !terrain.clamped {
		return false
	}
	ground := terrain.elevation
	if transform_gesture_holds_altitude(self) {
		return false
	}
	end: mln_style.Lat_Lng
	share, reached: f64
	lands: bool
	if submitted, submits := submission.?; submits {
		if submitted.source != .Command {
			return false
		}
		if hold, holds := submitted.hold.?; holds {
			end = anchored_end(&self.state, pose^, hold, ground)
		} else {
			end = mln_style.lat_lng_wrapped(pose_center(pose, view_world(&self.state.view)))
		}
		share, reached, lands = 1.0, 0.0, true
	} else {
		// The center owner picks the destination. The longest remaining
		// command sets the pace, including across an overlapping jump.
		pacing, owner: ^Track
		longest: time.Duration
		for &track in self.tracks {
			if !track_is_command(&track) {
				continue
			}
			// Of tracks with the same time left, the last one sets the pace.
			if remaining := track_remaining(&track, now); pacing == nil || remaining >= longest {
				pacing, longest = &track, remaining
			}
			if owner == nil && .Center in track.fields {
				owner = &track
			}
		}
		if pacing == nil {
			return false
		}
		if owner != nil {
			end = track_end_center(owner, &self.state, pose, ground)
		} else {
			end = view_center(&self.state.view, .Wrapped)
		}
		share = support.clamp_nan(track_share(pacing, now), 0.0, 1.0)
		if before != nil {
			reached = support.min_num(support.clamp_nan(track_share(pacing, before), 0.0, 1.0), share)
		}
		lands = track_remaining(pacing, now) == 0
	}
	target := elevation_ground_at(ground, end) or_return
	altitude := view_center_altitude(&self.state.view)
	if lands || reached == 1.0 {
		pose.center_altitude = target
	} else {
		pose.center_altitude = altitude + (target - altitude) * (share - reached) / (1.0 - reached)
	}
	return lands
}

@(private)
transform_come_to_rest :: proc(self: ^Transform) -> bool {
	terrain := (&self.terrain.?) or_return
	if terrain.elevation == nil || !terrain.clamped {
		return false
	}
	view := &self.state.view
	height := elevation_ground_at(terrain.elevation, view_center(view, .Wrapped)) or_return
	if height == view_center_altitude(view) || gesture_state_in_progress(&self.gesture) || len(self.tracks) != 0 {
		return false
	}
	ground := elevation_retain(terrain.elevation)
	defer elevation_release(ground)
	center := view_focal_point(view)
	if hit, met := view_ground_at_pixel(view, &center, ground); met {
		transform_state_recenter_on(&self.state, &hit)
	}
	transform_stand_on_ground(self)
	return true
}

@(private)
transform_keep_clear_of_ground :: proc(self: ^Transform) {
	terrain, ok := &self.terrain.?
	if !ok {
		return
	}
	elevation := elevation_retain(terrain.elevation)
	defer elevation_release(elevation)
	if elevation != nil {
		transform_fit_planes(self, elevation)
	}
	if transform_gesture_holds_altitude(self) {
		transform_lift(self, elevation)
		return
	}
	self.gesture.altitude = nil
	transform_raise_clear_of_ground(&self.state, elevation, .Drawn)
}

// `elevation` may be nil.
@(private = "file")
transform_raise_clear_of_ground :: proc(state: ^Transform_State, elevation: ^Elevation, heights: Heights) {
	for _ in 0 ..< MAX_EYE_RAISES {
		view := &state.view
		shortfall := eye_shortfall(view, elevation, heights)
		if !(shortfall > view_meters_per_pixel(view) / 1000.0 && transform_state_raise_eye(state, shortfall)) {
			return
		}
	}
}

// `elevation` may be nil.
@(private = "file")
transform_lift :: proc(self: ^Transform, elevation: ^Elevation) {
	view := &self.state.view
	altitude, ok := self.gesture.altitude.?
	if !ok {
		altitude = view_center_altitude(view)
		self.gesture.altitude = altitude
	}
	for raise in 0 ..= MAX_EYE_RAISES {
		if view_center_altitude(view) != altitude {
			transform_state_set_center_altitude(&self.state, altitude)
		}
		shortfall := eye_shortfall(view, elevation, .Drawn)
		if !(shortfall > 0.0 && raise < MAX_EYE_RAISES) {
			return
		}
		altitude += shortfall
	}
}

@(private)
lowest_ground :: proc(view: ^View, elevation: ^Elevation) -> f64 {
	return elevation_min_at(elevation, view_center(view, .Wrapped)) or_else 0.0
}

// `elevation` may be nil.
@(private = "file")
clearance_known_under :: proc(view: ^View, elevation: ^Elevation) -> (known: bool) {
	if elevation == nil {
		return true
	}
	_ = elevation_clearance_at(elevation, view_eye_position(view).xy) or_return
	for point in view_near_plane_points(view) {
		_ = elevation_clearance_at(elevation, point.xy) or_return
	}
	return true
}

// `elevation` may be nil.
@(private = "file")
eye_shortfall :: proc(view: ^View, elevation: ^Elevation, heights: Heights) -> f64 {
	// How far the ground is above `point`; `ok` is false where it isn't known.
	above :: proc(elevation: ^Elevation, heights: Heights, point: [3]f64) -> (meters: f64, ok: bool) {
		if elevation == nil {
			return 0, false
		}
		height: f64
		switch heights {
		case .Drawn:
			height = elevation_surface_at(elevation, point.xy) or_return
		case .Clearance:
			height = elevation_clearance_at(elevation, point.xy) or_return
		}
		return height - point.z, true
	}

	eye := view_eye_position(view)
	shortfall := above(elevation, heights, eye) or_else -eye.z
	if elevation != nil {
		for point in view_near_plane_points(view) {
			rise := above(elevation, heights, point) or_continue
			shortfall = support.max_num(shortfall, rise)
		}
	}
	return shortfall
}
