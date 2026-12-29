package mln_engine

import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"

// Gestures: camera deltas and phased updates on `Transform`.

@(private)
Drag_Plane :: union #no_nil {
	// The height of a level plane, in meters.
	f64,
	Drag_Plane_Center,
}

@(private)
Drag_Plane_Center :: struct {}

// Free it with `drag_grip_destroy`.
@(private)
Drag_Grip :: union #no_nil {
	Drag_Grip_Plane,
	// The location that stays under the cursor.
	mln_style.Lat_Lng,
	// Owned.
	Trackball_Hold,
}

@(private)
Drag_Grip_Plane :: struct {
	plane: Drag_Plane,
}

// Free it with `drag_grip_destroy`.
@(private, require_results)
drag_grip_clone :: proc(self: ^Drag_Grip) -> Drag_Grip {
	switch &grip in self {
	case Drag_Grip_Plane:
		return grip
	case mln_style.Lat_Lng:
		return grip
	case Trackball_Hold:
		return trackball_hold_clone(&grip)
	}
	return {}
}

@(private)
drag_grip_destroy :: proc(self: ^Drag_Grip) {
	if hold, ok := &self.(Trackball_Hold); ok {
		trackball_hold_destroy(hold)
	}
	self^ = {}
}

// Free it with `drag_hold_destroy`.
@(private)
Drag_Hold :: struct {
	cursor:   Screen_Coordinate,
	revision: u64,
	height:   f64,
	grip:     Drag_Grip, // Owned.
}

// Free it with `drag_hold_destroy`.
@(private, require_results)
drag_hold_clone :: proc(self: ^Drag_Hold) -> Drag_Hold {
	return {cursor = self.cursor, revision = self.revision, height = self.height, grip = drag_grip_clone(&self.grip)}
}

@(private)
drag_hold_destroy :: proc(self: ^Drag_Hold) {
	drag_grip_destroy(&self.grip)
	self^ = {}
}

@(private)
Gesture_Serial :: distinct u64

@(private = "file")
Gesture_Stage :: enum {
	Idle,
	Active,
	Gliding,
}

// Free it with `gesture_state_destroy`.
@(private)
Gesture_State :: struct {
	serial:         Gesture_Serial,
	changed:        Camera_Parts,
	caught_glide:   Camera_Velocity,
	altitude:       Maybe(f64),
	elastic_anchor: Maybe(Screen_Coordinate),
	drag_hold:      Maybe(Drag_Hold), // Owned.
	stage:          Gesture_Stage,
}

@(private)
gesture_state_destroy :: proc(self: ^Gesture_State) {
	if hold, ok := &self.drag_hold.?; ok {
		drag_hold_destroy(hold)
	}
	self^ = {}
}

@(private)
gesture_state_in_progress :: proc(self: ^Gesture_State) -> bool {
	return self.stage != .Idle
}

@(private)
gesture_state_is_active :: proc(self: ^Gesture_State) -> bool {
	return self.stage == .Active
}

@(private)
gesture_state_is_gliding :: proc(self: ^Gesture_State) -> bool {
	return self.stage == .Gliding
}

// Takes the hold out of the state, whether or not it is the one asked for.
// Returns it if it is of `revision`, has its cursor at `from`, and `pred`
// accepts its grip; the caller frees it with `drag_hold_destroy`. Else the
// hold is destroyed and `ok` is false.
@(private)
gesture_state_take_drag_hold :: proc {
	gesture_state_take_drag_hold_plain,
	gesture_state_take_drag_hold_data,
}

@(private)
gesture_state_take_drag_hold_plain :: proc(
	self: ^Gesture_State,
	revision: u64,
	from: Maybe(Screen_Coordinate),
	pred: proc(grip: ^Drag_Grip) -> bool,
) -> (
	hold: Drag_Hold,
	ok: bool,
) {
	return gesture_state_take_drag_hold_data(
		self,
		revision,
		from,
		proc(grip: ^Drag_Grip, pred: proc(grip: ^Drag_Grip) -> bool) -> bool {return pred(grip)},
		pred,
	)
}

@(private)
gesture_state_take_drag_hold_data :: proc(
	self: ^Gesture_State,
	revision: u64,
	from: Maybe(Screen_Coordinate),
	pred: proc(grip: ^Drag_Grip, data: $D) -> bool,
	data: D,
) -> (
	hold: Drag_Hold,
	ok: bool,
) {
	held := self.drag_hold.? or_return
	self.drag_hold = nil
	cursor, has_cursor := from.?
	if held.revision == revision &&
	   has_cursor &&
	   support.hypot(held.cursor.x - cursor.x, held.cursor.y - cursor.y) < 1e-3 &&
	   pred(&held.grip, data) {
		return held, true
	}
	drag_hold_destroy(&held)
	return {}, false
}

// Takes ownership of `hold`; the hold that the state had is destroyed.
@(private)
gesture_state_set_drag_hold :: proc(self: ^Gesture_State, hold: Maybe(Drag_Hold)) {
	if old, ok := &self.drag_hold.?; ok {
		drag_hold_destroy(old)
	}
	self.drag_hold = hold
}

@(private = "file")
gesture_state_next :: proc(self: ^Gesture_State) {
	next := Gesture_State {
		serial         = self.serial + 1,
		stage          = self.stage,
		elastic_anchor = self.elastic_anchor,
	}
	gesture_state_destroy(self)
	self^ = next
}

@(private = "file")
gesture_source :: proc(phase: Gesture_Phase) -> Camera_Change_Source {
	return .Command if phase == .None else .Gesture
}

@(private)
transform_apply_camera_delta :: proc(
	self: ^Transform,
	delta: ^Camera_Delta,
) -> (
	command: Camera_Command_Id,
	err: Camera_Error,
) {
	camera_delta_validate(delta) or_return
	command = transform_command(self)
	transform_apply_camera_delta_now(self, Command{id = command}, delta)
	return command, .None
}

@(private = "file")
transform_apply_camera_delta_now :: proc(self: ^Transform, cmd: Command, delta: ^Camera_Delta) {
	source := gesture_source(delta.phase)
	gesture := delta.phase != .None
	offset, pans := delta.offset.?
	pan := Camera_Parts {
		pan = gesture && pans && offset != {},
	}
	scale, scales := delta.scale.?
	delta_bearing, turns := delta.bearing.?
	delta_pitch, tilts := delta.pitch.?
	ease := Camera_Parts {
		zoom    = gesture && scales && scale != 1.0,
		bearing = gesture && turns && delta_bearing != 0.0,
		pitch   = gesture && tilts && delta_pitch != 0.0,
	}
	eases := scales || turns || tilts
	release, releases := &delta.release.?
	anim: Animation_Options
	id: Maybe(Camera_Command_Id)
	if !releases {
		anim = delta.animation
		id = cmd.id
	}
	transform_join_ends(self, id, u32(pans) + u32(eases))
	transform_gesture_phase_before(self, delta.phase, delta.interrupt_only)
	self.gesture.changed = camera_parts_bitor(self.gesture.changed, ease)
	start := transform_axis_values(self)
	before := self.state.revision

	if pans {
		command := Command {
			id     = id,
			source = source,
			parts  = pan,
		}
		if transform_move_by_now(self, command, &offset, delta.anchor, &anim) != nil {
			transform_end_unstarted(self, id, &anim, .Cancelled)
		}
	}
	if eases {
		duration, timed := anim.duration.?
		immediate := !timed || duration == 0
		detents := CAMERA_DETENTS_NONE
		if (delta.phase == .Begin || delta.phase == .Update || delta.phase == .End) && !delta.discrete && immediate {
			detents = self.detents
		}
		filter :: proc(self: ^Transform, detents: ^Camera_Detents, axis: Camera_Axis, value: f64) -> f64 {
			detent := camera_detents_get(detents^, axis)
			if !detent_is_enabled(&detent) {
				return value
			}
			current := axis_state_value(axis, &self.state)
			return detent_filter(&detent, current, value, camera_axis_circular(axis)) - current
		}
		elastic := gesture && immediate && camera_elasticity_is_enabled(self.state.limits.elasticity)
		zoom: Maybe(f64)
		if scales {
			dz := filter(self, &detents, .Zoom, support.log2(scale))
			zoom = transform_elastic_step_zoom(self, dz) if elastic else view_zoom(&self.state.view) + dz
		}
		pitch: Maybe(f64)
		if tilts {
			dp := filter(self, &detents, .Pitch, delta_pitch)
			if elastic {
				resolved_zoom := zoom.? or_else view_zoom(&self.state.view)
				pitch = transform_elastic_step_pitch(self, dp, resolved_zoom)
			} else {
				pitch = mln_style.rad2deg(view_pitch(&self.state.view)) + dp
			}
		}
		bearing: Maybe(f64)
		if turns {
			db := filter(self, &detents, .Bearing, delta_bearing)
			if transform_is_bearing_locked_for(self, &Camera_Options{zoom = zoom, anchor = delta.anchor}) {
				if locked, ok := bearing_limit_locked_bearing(self.state.limits.bearing); ok && elastic {
					bearing = transform_elastic_step_bearing(self, db, locked)
				}
			} else {
				bearing = mln_style.rad2deg(view_bearing_rad(&self.state.view)) + db
			}
		}
		target := Camera_Options {
			zoom    = zoom,
			bearing = bearing,
			pitch   = pitch,
			anchor  = delta.anchor,
		}
		e := self.state.limits.elasticity
		during := AXIS_REGIMES_RESTING
		if elastic {
			during.zoom = .Elastic if zoom != nil && axis_elasticity_is_enabled(e.zoom) else .Resting
			during.pitch = .Elastic if pitch != nil && axis_elasticity_is_enabled(e.pitch) else .Resting
			during.bearing = .Elastic if bearing != nil && axis_elasticity_is_enabled(e.bearing) else .Resting
		}
		command := Command {
			id     = id,
			source = source,
			parts  = ease,
		}
		transform_ease_with(self, command, &target, &anim, during, nil)
	}
	if self.state.revision != before {
		self.gesture.elastic_anchor = delta.anchor
	}
	transform_latch_bearing_lock(self)

	if gesture && delta.phase != .Cancel && gesture_state_is_active(&self.gesture) {
		transform_sample_notches(self, start, ease, .Active)
	}
	releasing := delta.phase == .End || delta.phase == .Cancel
	if delta.phase == .Cancel {
		transform_cancel_transitions_for_gesture_begin(self, delta.interrupt_only)
	}
	caught: Camera_Velocity
	if releasing {
		caught = self.gesture.caught_glide
		self.gesture.caught_glide = {}
	}
	// Empty unless the delta releases.
	momentum: Momentum_Plan
	if releases {
		momentum = transform_resolve_release(self, release, caught)
	}
	springs: Release_Springs
	if releasing {
		springs = transform_elastic_release_springs(self, &momentum if releases else nil, delta.phase == .Cancel)
	}
	has_post := releases || !release_springs_is_empty(&springs)
	if has_post {
		if releases && self.bearing_latch.locked {
			momentum.bearing = {}
		}
		if gesture_state_is_active(&self.gesture) {
			self.gesture.stage = .Gliding
		}
		owner: Maybe(Camera_Command_Id)
		if releases || !(pans || eases) {
			owner = cmd.id
		}
		transform_start_momentum_now(self, owner, &momentum, &springs, &delta.animation, delta.phase)
	} else if !pans && !eases {
		transform_end_unstarted(self, cmd.id, &delta.animation, .Completed)
	}
	if releasing && !transform_has_elastic_spring(self) {
		self.gesture.elastic_anchor = nil
	}
	transform_gesture_phase_after_delta(self, delta.phase, has_post)
	transform_update_bearing_lock(self)
}

@(private)
transform_resolve_release :: proc(
	self: ^Transform,
	release: ^Camera_Release,
	caught: Camera_Velocity,
) -> Momentum_Plan {
	plan := Momentum_Plan {
		pan_anchor = release.pan_anchor,
	}
	if decay, decays := self.momentum.pan.?; release.axes.pan && decays {
		speed := support.hypot(release.pan.x, release.pan.y)
		if !(speed == 0.0 || speed < decay.min_speed) {
			carry := linalg.dot(release.pan, caught.pan) > 0.0
			velocity := release.pan
			if carry {
				velocity += caught.pan
			}
			plan.pan = Momentum_Glide(Screen_Coordinate) {
				velocity = velocity,
				decay    = decay,
			}
		}
	}
	changed := self.gesture.changed
	driven := [3]bool{changed.zoom, changed.bearing, changed.pitch}
	speeds := [3]f64{release.zoom, release.bearing, release.pitch}
	anchors := [3]Maybe(Screen_Coordinate){release.zoom_anchor, release.bearing_anchor, release.pitch_anchor}
	caught_scalars := [3]f64{caught.zoom, caught.bearing, caught.pitch}
	momenta := [3]^Anchored_Momentum{&plan.zoom, &plan.bearing, &plan.pitch}
	for axis in CAMERA_AXIS_ALL {
		i := camera_axis_index(axis)
		allowed := camera_release_allows(release, axis)
		detent := camera_detents_get(self.detents, axis)
		momentum := momenta[i]
		momentum.anchor = anchors[i]
		if allowed && driven[i] && detent_has_snap(&detent) {
			momentum.snap = detent
		}
		if !allowed {
			continue
		}
		decay, decays := camera_momentum_get(&self.momentum, axis)
		velocity := speeds[i]
		if !decays || velocity == 0.0 {
			continue
		}
		if release.inferred {
			velocity *= detent_gain(&detent, axis_state_value(axis, &self.state), camera_axis_circular(axis))
		}
		// Only a release fast enough on its own can carry an interrupted glide.
		if abs(velocity) < decay.min_speed {
			continue
		}
		if velocity * caught_scalars[i] > 0.0 {
			velocity += caught_scalars[i]
		}
		momentum.glide = Momentum_Glide(f64) {
			velocity = velocity,
			decay    = decay,
		}
	}
	return plan
}

@(private)
transform_update_camera :: proc(self: ^Transform, update: ^Camera_Update) -> Camera_Command_Id {
	id := transform_command(self)
	transform_update_camera_now(self, Command{id = id}, update)
	return id
}

@(private = "file")
transform_is_bearing_locked_for :: proc(self: ^Transform, camera: ^Camera_Options) -> bool {
	preview := camera^
	_, target := transform_destination(self, &preview, AXIS_REGIMES_RESTING)
	defer resolved_pose_destroy(&target)
	limit := self.state.limits.bearing
	_, locked := bearing_latch_eval_at(self.bearing_latch, limit, resolved_pose_ground_zoom(&target))
	return locked
}

@(private = "file")
transform_update_camera_now :: proc(self: ^Transform, cmd: Command, update: ^Camera_Update) {
	cmd := cmd
	transform_gesture_phase_before(self, update.phase, nil)
	camera := update.camera
	parts: Camera_Parts
	if update.phase != .None {
		if camera.bearing != nil && transform_is_bearing_locked_for(self, &camera) {
			camera.bearing = nil
		}
		current := transform_camera_options(self)
		parts = Camera_Parts {
			pan     = camera.center != nil && camera.center != current.center,
			zoom    = camera.zoom != nil && camera.zoom != current.zoom,
			bearing = camera.bearing != nil && camera.bearing != current.bearing,
			pitch   = camera.pitch != nil && camera.pitch != current.pitch,
		}
		self.gesture.changed = camera_parts_bitor(self.gesture.changed, parts)
	}
	cmd.source = gesture_source(update.phase)
	cmd.parts = parts
	start := transform_axis_values(self)
	switch update.mode {
	case .Jump:
		animation := update.animation
		animation.duration = nil
		transform_ease(self, cmd, &camera, &animation)
	case .Ease:
		transform_ease(self, cmd, &camera, &update.animation)
	case .Fly:
		transform_fly(self, cmd, &camera, &update.animation, false)
	}
	if (update.phase == .Begin || update.phase == .Update || update.phase == .End) &&
	   gesture_state_is_active(&self.gesture) {
		transform_sample_notches(self, start, parts, .Active)
	}
	if update.phase == .Cancel {
		transform_cancel_transitions_inner(self)
	}
	transform_gesture_phase_after_delta(self, update.phase, false)
	if update.phase != .None {
		transform_update_bearing_lock(self)
	}
}

// The summed velocity of the running tracks, those of the commands with the
// transition id `filter` if there is one.
@(private)
transform_current_glide_velocity :: proc(self: ^Transform, filter: Maybe(u64)) -> Camera_Velocity {
	acc: Camera_Velocity
	for &track in self.tracks {
		if filter != nil && command_ledger_group_transition_id(&self.ledger, track.group) != filter {
			continue
		}
		v := track_velocity(&track)
		acc.pan += v.pan
		acc.zoom += v.zoom
		acc.bearing += v.bearing
		acc.pitch += v.pitch
	}
	return acc
}

@(private = "file")
transform_gesture_phase_before :: proc(self: ^Transform, phase: Gesture_Phase, interrupt_only: Maybe(u64)) {
	if phase == .Begin || phase == .Cancel || (phase == .Update && !gesture_state_in_progress(&self.gesture)) {
		notch_tracker_reset(&self.notch_tracker)
	}
	caught_glide: Camera_Velocity
	if phase == .Begin {
		caught_glide = transform_current_glide_velocity(self, interrupt_only)
	}
	if phase != .None && (phase == .Begin || !gesture_state_is_active(&self.gesture)) {
		gesture_state_next(&self.gesture)
	}
	if phase == .Begin || phase == .Update {
		self.gesture.stage = .Active
	}
	if phase == .Begin {
		self.gesture.caught_glide = caught_glide
		transform_cancel_transitions_for_gesture_begin(self, interrupt_only)
	}
}

@(private = "file")
transform_gesture_phase_after_delta :: proc(self: ^Transform, phase: Gesture_Phase, momentum: bool) {
	if (phase == .End || phase == .Cancel) && !momentum {
		self.gesture.stage = .Idle
		if transform_come_to_rest(self) {
			change := Camera_Change {
				mode   = .Immediate,
				source = .Gesture,
				parts  = {},
			}
			transform_emit_camera_will_change(self, change)
			transform_emit_camera_did_change(self, change)
		}
	}
}

@(private)
transform_end_gesture_momentum :: proc(self: ^Transform, gesture: Maybe(Gesture_Serial)) {
	if gesture == self.gesture.serial &&
	   gesture_state_is_gliding(&self.gesture) &&
	   !command_ledger_has_gesture(&self.ledger, self.gesture.serial) {
		self.gesture.stage = .Idle
	}
}

when ODIN_TEST {
	@(private)
	transform_set_gesture_in_progress :: proc(self: ^Transform, in_progress: bool) {
		self.gesture.stage = .Gliding if in_progress else .Idle
		self.reported_motion = transform_motion_state(self)
	}
}

@(private, require_results)
transform_is_gesture_in_progress :: proc(self: ^Transform) -> bool {
	return gesture_state_in_progress(&self.gesture)
}
