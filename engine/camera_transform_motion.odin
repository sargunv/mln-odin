package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Unified camera motion scheduler and command ledger.

// Command ledger

@(private)
Group_Id :: distinct u64

@(private)
Command_Group :: struct {
	id:            Group_Id,
	command:       Maybe(Camera_Command_Id),
	transition_id: Maybe(u64),
	change:        Camera_Change,
	gesture:       Maybe(Gesture_Serial),
	live:          u32,
	outcome:       Transition_Outcome,
}

@(private = "file")
command_group_end :: proc(self: ^Command_Group) -> Transition_End {
	return {outcome = self.outcome}
}

@(private = "file")
Command_Join :: struct {
	command:   Camera_Command_Id,
	remaining: u32,
	outcome:   Transition_Outcome,
}

// Priority: `Cancelled > Closed > Replaced > Completed`.
@(private = "file")
merge_outcome :: proc(a, b: Transition_Outcome) -> Transition_Outcome {
	switch {
	case a == .Cancelled || b == .Cancelled:
		return .Cancelled
	case a == .Closed || b == .Closed:
		return .Closed
	case a == .Replaced || b == .Replaced:
		return .Replaced
	}
	return .Completed
}

// Its default is `command_ledger_default`, not the zero value. Free it with
// `command_ledger_destroy`.
@(private)
Command_Ledger :: struct {
	next_group: u64,
	groups:     [dynamic]Command_Group, // Owned.
	joins:      [dynamic]Command_Join, // Owned.
}

// A ledger with no groups. Returns memory from `allocator`; free it with
// `command_ledger_destroy`.
@(private, require_results)
command_ledger_default :: proc(allocator := context.allocator) -> Command_Ledger {
	return {groups = make([dynamic]Command_Group, allocator), joins = make([dynamic]Command_Join, allocator)}
}

// Frees both lists, and ends no command.
@(private)
command_ledger_destroy :: proc(self: ^Command_Ledger) {
	delete(self.groups)
	delete(self.joins)
	self^ = {}
}

@(private)
command_ledger_open_group :: proc(
	self: ^Command_Ledger,
	command: Maybe(Camera_Command_Id),
	transition_id: Maybe(u64),
	change: Camera_Change,
	gesture: Maybe(Gesture_Serial),
	live: u32,
) -> Group_Id {
	id := Group_Id(self.next_group)
	self.next_group += 1
	append(
		&self.groups,
		Command_Group {
			id = id,
			command = command,
			transition_id = transition_id,
			change = change,
			gesture = gesture,
			live = live,
			outcome = .Completed,
		},
	)
	return id
}

@(private)
command_ledger_group_transition_id :: proc(self: ^Command_Ledger, id: Group_Id) -> Maybe(u64) {
	for &group in self.groups {
		if group.id == id {
			return group.transition_id
		}
	}
	return nil
}

@(private)
command_ledger_group_live :: proc(self: ^Command_Ledger, id: Group_Id) -> u32 {
	for &group in self.groups {
		if group.id == id {
			return group.live
		}
	}
	return 0
}

@(private)
command_ledger_has_gesture :: proc(self: ^Command_Ledger, serial: Gesture_Serial) -> bool {
	for &group in self.groups {
		if group.gesture == serial {
			return true
		}
	}
	return false
}

// The group, which leaves the ledger, once its last live track finishes; `ok` is false
// before.
@(private)
command_ledger_finish_track :: proc(
	self: ^Command_Ledger,
	id: Group_Id,
	outcome: Transition_Outcome,
) -> (
	finished: Command_Group,
	ok: bool,
) {
	for &group, index in self.groups {
		if group.id != id {
			continue
		}
		group.outcome = merge_outcome(group.outcome, outcome)
		group.live = intrinsics.saturating_sub(group.live, 1)
		if group.live != 0 {
			return {}, false
		}
		finished = group
		ordered_remove(&self.groups, index)
		return finished, true
	}
	return {}, false
}

@(private)
command_ledger_join_ends :: proc(self: ^Command_Ledger, id: Maybe(Camera_Command_Id), count: u32) {
	if command, ok := id.?; ok && count > 1 {
		append(&self.joins, Command_Join{command = command, remaining = count, outcome = .Completed})
	}
}

@(private)
command_ledger_resolve_end :: proc(
	self: ^Command_Ledger,
	command: Maybe(Camera_Command_Id),
	transition_id: Maybe(u64),
	end: Transition_End,
) -> (
	command_end: Command_End,
	ok: bool,
) {
	end := end
	id := command.? or_return
	for &join, index in self.joins {
		if join.command != id {
			continue
		}
		join.remaining = intrinsics.saturating_sub(join.remaining, 1)
		join.outcome = merge_outcome(join.outcome, end.outcome)
		if join.remaining > 0 {
			return {}, false
		}
		end.outcome = join.outcome
		unordered_remove(&self.joins, index)
		break
	}
	return {command = id, transition_id = transition_id, end = end}, true
}

// Track model

@(private)
Anchor_Hold :: struct {
	screen:   Screen_Coordinate,
	location: mln_style.Lat_Lng,
	height:   f64,
}

// Free it with `path_track_destroy`.
@(private)
Path_Track :: struct {
	path:                 Path, // Owned.
	duration:             time.Duration,
	easing:               Maybe(mln_style.Unit_Bezier),
	anchor:               Maybe(Anchor_Hold),
	pivot:                Maybe(Pivot),
	implicit_zoom_fields: Camera_Fields,
	during:               Axis_Regimes,
	// What a boxed track's own block is from, which `track_kind_destroy` frees
	// it with. Zero for one held by value.
	allocator:            runtime.Allocator,
}

// Destroys the path, and doesn't free the track's own block.
@(private)
path_track_destroy :: proc(self: ^Path_Track) {
	path_destroy(&self.path)
	self^ = {}
}

// Free it with `track_kind_destroy`.
@(private)
Track_Kind :: union #no_nil {
	^Path_Track, // Owned: from its `allocator`.
	Track_Kind_Pan_Glide,
	Track_Kind_Pan_Spring,
	Scalar_Track,
}

@(private)
Track_Kind_Pan_Glide :: struct {
	glide:   Glide_Plan,
	applied: f64,
	total:   Screen_Coordinate,
	turn:    Maybe(Glide_Turn),
}

@(private)
Track_Kind_Pan_Spring :: struct {
	plan:  Pan_Spring_Plan,
	start: time.Duration,
}

// Destroys a path's track, and frees its block.
@(private)
track_kind_destroy :: proc(self: ^Track_Kind) {
	switch kind in self {
	case ^Path_Track:
		if kind != nil {
			allocator := kind.allocator
			path_track_destroy(kind)
			free(kind, allocator)
		}
	case Track_Kind_Pan_Glide, Track_Kind_Pan_Spring, Scalar_Track:
	}
	self^ = {}
}

// Free it with `track_destroy`.
@(private)
Track :: struct {
	group:          Group_Id,
	fields:         Camera_Fields,
	coupled_fields: Camera_Fields,
	moving_fields:  Camera_Fields,
	source:         Camera_Change_Source,
	notch_parts:    Camera_Parts,
	start:          time.Tick,
	last_elapsed:   time.Duration,
	kind:           Track_Kind, // Owned.
	finished:       bool,
}

// Doesn't finish the track in the ledger.
@(private)
track_destroy :: proc(self: ^Track) {
	track_kind_destroy(&self.kind)
	self^ = {}
}

// nil for a track of another kind. Borrowed: valid until the track's kind
// changes.
@(private = "file")
track_as_path :: proc(self: ^Track) -> ^Path_Track {
	path, _ := self.kind.(^Path_Track)
	return path
}

@(private)
track_during :: proc(self: ^Track) -> Axis_Regimes {
	path := track_as_path(self)
	return path.during if path != nil && !self.finished else AXIS_REGIMES_RESTING
}

@(private)
track_is_path :: proc(self: ^Track) -> bool {
	return track_as_path(self) != nil
}

@(private = "file")
track_is_zero_duration_path :: proc(self: ^Track) -> bool {
	path := track_as_path(self)
	return path != nil && path.duration == 0
}

@(private)
track_is_command :: proc(self: ^Track) -> bool {
	return self.source == .Command && track_is_path(self)
}

@(private)
track_is_spring :: proc(self: ^Track) -> bool {
	if self.finished {
		return false
	}
	switch &kind in self.kind {
	case ^Path_Track, Track_Kind_Pan_Glide:
		return false
	case Track_Kind_Pan_Spring:
		return true
	case Scalar_Track:
		_, springs := kind.phase.(Scalar_Phase_Spring)
		return springs
	}
	return false
}

@(private = "file")
track_is_idle_pending_snap :: proc(self: ^Track) -> bool {
	scalar := (&self.kind.(Scalar_Track)) or_return
	_, pending := scalar.phase.(Scalar_Phase_Pending_Snap)
	return pending
}

@(private)
track_keyframe :: proc(self: ^Track, state: ^Transform_State, t: f64) -> (keyframe: Keyframe, ok: bool) {
	path := track_as_path(self)
	if path == nil {
		return {}, false
	}
	return path_sample(&path.path, state, t), true
}

@(private)
track_end_center :: proc(
	self: ^Track,
	state: ^Transform_State,
	frame: ^Pose,
	ground: ^Elevation,
) -> mln_style.Lat_Lng {
	path := track_as_path(self)
	if path == nil {
		return mln_style.lat_lng_wrapped(pose_center(frame, view_world(&state.view)))
	}
	end := path_sample(&path.path, state, 1.0)
	hold, anchored := path.anchor.?
	if !anchored {
		return mln_style.unwrapped_lat_lng_wrapped(end.center)
	}
	camera := frame^
	end_pose := keyframe_pose(&end, state)
	camera_fields_overlay(self.fields, &camera, &end_pose)
	return anchored_end(state, camera, hold, ground)
}

@(private)
track_velocity :: proc(self: ^Track) -> Camera_Velocity {
	#partial switch &kind in self.kind {
	case Track_Kind_Pan_Glide:
		share := glide_plan_speed(&kind.glide, self.last_elapsed)
		return {pan = kind.total * share}
	case Scalar_Track:
		if phase, ok := &kind.phase.(Scalar_Phase_Glide); ok {
			return axis_velocity(kind.axis, phase.total * glide_plan_speed(&phase.glide, self.last_elapsed))
		}
	}
	return {}
}

@(private = "file")
track_eased_progress :: proc(self: ^Track, now: Maybe(time.Tick)) -> f64 {
	path := track_as_path(self)
	if path == nil {
		return 1.0
	}
	t := 1.0
	if now_, ok := now.?; ok && path.duration != 0 {
		elapsed_ := max(time.tick_diff(self.start, now_), 0)
		t = mln_style.clamp_f64(f64(elapsed_) / f64(path.duration), 0.0, 1.0)
	}
	if t == 1.0 {
		return 1.0
	}
	easing := path.easing.? or_else mln_style.DEFAULT_TRANSITION_EASE
	return mln_style.unit_bezier_solve(&easing, t, 0.001)
}

@(private)
track_share :: proc(self: ^Track, now: Maybe(time.Tick)) -> f64 {
	k := track_eased_progress(self, now)
	path := track_as_path(self)
	return path_share(&path.path, k) if path != nil else k
}

@(private)
track_remaining :: proc(self: ^Track, now: Maybe(time.Tick)) -> time.Duration {
	path := track_as_path(self)
	return max(path.duration - track_elapsed(self, now), 0) if path != nil else 0
}

// The maximum `time.Duration` for no time.
@(private)
track_elapsed :: proc(self: ^Track, now: Maybe(time.Tick)) -> time.Duration {
	now_, ok := now.?
	return max(time.tick_diff(self.start, now_), 0) if ok else max(time.Duration)
}

@(private = "file")
track_has_run_out :: proc(self: ^Track, now: Maybe(time.Tick)) -> bool {
	if self.finished {
		return true
	}
	path := track_as_path(self)
	if path == nil {
		return false
	}
	now_, ok := now.?
	return !ok || (time.tick_diff(self.start, now_) >= 0 && track_elapsed(self, now_) >= path.duration)
}

// Whether the track's command has the transition id `filter`; any track does
// for none.
@(private = "file")
track_has_transition_id :: proc(self: ^Track, ledger: ^Command_Ledger, filter: Maybe(u64)) -> bool {
	return filter == nil || command_ledger_group_transition_id(ledger, self.group) == filter
}

// Keyframe & placement

@(private)
Keyframe :: struct {
	center:          mln_style.Unwrapped_Lat_Lng,
	zoom:            Mercator_Zoom,
	bearing:         f64,
	pitch:           f64,
	roll:            f64,
	fov:             f64,
	center_altitude: f64,
	focus:           Focus,
}

@(private)
keyframe_of :: proc(view: ^View) -> Keyframe {
	return {
		center = view_center_unwrapped(view),
		zoom = view_mercator_zoom(view),
		bearing = view_bearing_rad(view),
		pitch = view_pitch(view),
		roll = view_roll(view),
		fov = view_fov(view),
		center_altitude = view_center_altitude(view),
		focus = view_focus(view),
	}
}

@(private = "file")
keyframe_pose :: proc(self: ^Keyframe, state: ^Transform_State) -> Pose {
	pose := transform_state_pose_at(state, mln_style.Lat_Lng(self.center), self.zoom)
	pose.focus = self.focus
	pose.fov = self.fov
	pose.bearing = self.bearing
	pose.roll = self.roll
	pose.pitch = self.pitch
	pose.center_altitude = self.center_altitude
	return pose
}

@(private = "file")
camera_fields_overlay :: proc(self: Camera_Fields, pose: ^Pose, value: ^Pose) {
	if .Center in self {
		pose.center_point = value.center_point
	}
	if .Zoom in self {
		pose.scale = value.scale
	}
	if .Bearing in self {
		pose.bearing = value.bearing
	}
	if .Pitch in self {
		pose.pitch = value.pitch
	}
	if .Focus in self {
		pose.focus = value.focus
	}
	if .Altitude in self {
		pose.center_altitude = value.center_altitude
	}
	if .Roll in self {
		pose.roll = value.roll
	}
	if .Fov in self {
		pose.fov = value.fov
	}
}

@(private = "file")
Pivot :: struct {
	raw:             Screen_Coordinate,
	changes_bearing: bool,
	changes_pitch:   bool,
}

@(private)
Motion_Frame :: struct {
	pose:    Pose,
	fields:  Camera_Fields,
	regimes: Axis_Regimes,
	latch:   Maybe(Bearing_Latch),
	anchor:  Maybe(Motion_Frame_Anchor),
	pivot:   Maybe(Pivot),
}

// The location that a frame holds under a pixel, and the index of the track
// that holds it, if one does.
@(private)
Motion_Frame_Anchor :: struct {
	hold:        Anchor_Hold,
	track_index: Maybe(int),
}

// A frame's anchor at a location that no track holds.
@(private = "file")
untracked_anchor :: proc(hold: Maybe(Anchor_Hold)) -> Maybe(Motion_Frame_Anchor) {
	if hold_, ok := hold.?; ok {
		return Motion_Frame_Anchor{hold_, nil}
	}
	return nil
}

@(private)
anchored_end :: proc(
	state: ^Transform_State,
	camera: Pose,
	hold: Anchor_Hold,
	ground: ^Elevation,
) -> mln_style.Lat_Lng {
	camera, hold := camera, hold
	state_ := transform_state_clone(state)
	defer transform_state_destroy(&state_)
	camera.center_altitude = view_center_altitude(&state_.view)
	transform_state_commit_pose(&state_, camera, CAMERA_FIELDS_POSITION, AXIS_REGIMES_RESTING, nil)
	anchor := &hold.screen
	if view_is_globe(&state_.view) || !sees_plane(&state_.view, anchor, hold.height) {
		return view_center(&state_.view, .Wrapped)
	}
	_ = transform_state_hold_location(&state_, &hold.location, anchor, hold.height, AXIS_REGIMES_RESTING, nil)
	view := &state_.view
	center := view_center(view, .Unwrapped)
	at_ground := center
	if near, far, ok := view_line_of_sight(view, anchor); ok {
		world := mln_style.world_mapping_project(view_world(view), &center, 1.0 / mln_style.TILE_SIZE_D)
		at := [3]f64{world.x, world.y, view_center_altitude(view)}
		if hit, on_ground := view_ground_along(view, at - (far - near), at + (far - near), ground); on_ground {
			at_ground = ground_hit_location(&hit, view_world(view), .Unwrapped)
		}
	}
	return mln_style.world_mapping_wrap(view_world(view), at_ground)
}

@(private = "file")
same_zoom :: proc(target, current: f64) -> bool {
	return abs(target - current) <= 1e-9
}

@(private)
Path_Spec :: struct {
	start:                Maybe(time.Tick),
	duration:             time.Duration,
	flight:               bool,
	synchronous:          bool,
	implicit_zoom_fields: Camera_Fields,
	during:               Axis_Regimes,
}

// Transform scheduler

@(private)
transform_resolve_conditioned_anchor :: proc(
	self: ^Transform,
	anchor: Screen_Coordinate,
	changes_zoom: bool,
	changes_bearing: bool,
	changes_pitch: bool,
) -> Maybe(Anchor_Hold) {
	anchor := anchor
	height := transform_anchor_height(self, &anchor, &anchor)
	point := anchor
	ok := true
	if view_is_globe(&self.state.view) {
		if !changes_zoom && (changes_bearing || changes_pitch) {
			point, ok = vertical_perspective_projection_conditioned_pivot_anchor(
				&self.state.view,
				&point,
				height,
				changes_pitch,
			)
		}
	} else if changes_zoom {
		point, height, ok = transform_conditioned_zoom_anchor(self, &anchor, height)
		if ok && changes_pitch {
			point, ok = transform_conditioned_flat_pivot_anchor(self, &point, height, changes_bearing, true)
		}
	} else if changes_bearing || changes_pitch {
		point, ok = transform_conditioned_flat_pivot_anchor(self, &anchor, height, changes_bearing, changes_pitch)
	}
	if !ok || !view_has_lat_lng_at(&self.state.view, &point, height) {
		return nil
	}
	location, err := view_screen_coordinate_to_lat_lng_at(&self.state.view, &point, height, .Unwrapped)
	if err != nil {
		support.log_event(
			.Error,
			LOG_TARGET_GENERAL,
			"Ignoring an anchor that has no location",
			{"error", err.message},
		)
		return nil
	}
	return Anchor_Hold{screen = point, location = location, height = height}
}

// The location under the anchor before the frame, and the zoom then.
@(private = "file")
Transform_Apply_Anchor_Globe_Anchor :: struct {
	location: mln_style.Lat_Lng,
	zoom:     Apparent_Zoom,
}

@(private = "file")
transform_apply_anchor :: proc(
	self: ^Transform,
	hold: Anchor_Hold,
	index: Maybe(int),
	globe_anchor: Maybe(Transform_Apply_Anchor_Globe_Anchor),
	before_center: mln_style.Unwrapped_Lat_Lng,
	regimes: Axis_Regimes,
	latch: Maybe(Bearing_Latch),
) {
	hold := hold
	zoom := view_apparent_zoom(&self.state.view)
	if globe, zooms := globe_anchor.?; zooms && transform_globe_on_screen(self) && abs(f64(zoom - globe.zoom)) > 1e-9 {
		zoom_delta := f64(zoom - globe.zoom)
		if center, bearing, ok := vertical_perspective_projection_zoom_around_point(
			&self.state.view,
			&hold.screen,
			&globe.location,
			hold.height,
			zoom_delta,
			transform_is_globe_trackball(self),
		); ok {
			pose := transform_state_pose_at_center(&self.state, center)
			if bearing_, turns := bearing.?; turns {
				pose.bearing = bearing_
			}
			transform_state_commit_pose(&self.state, pose, {.Center}, regimes, latch)
		}
		if index_, tracked := index.?; tracked && zoom_delta < 0.0 {
			now_under, err := transform_screen_coordinate_to_lat_lng_at(self, &hold.screen, hold.height, .Unwrapped)
			if err == nil {
				if path := track_as_path(&self.tracks[index_]); path != nil {
					if anchor, anchored := &path.anchor.?; anchored {
						anchor.location = now_under
					}
				}
			}
		}
		return
	}
	if !view_is_globe(&self.state.view) && !sees_plane(&self.state.view, &hold.screen, hold.height) {
		transform_state_commit_pose(
			&self.state,
			transform_state_pose_at_center(&self.state, mln_style.Lat_Lng(before_center)),
			{.Center},
			regimes,
			latch,
		)
		if index_, tracked := index.?; tracked {
			if path := track_as_path(&self.tracks[index_]); path != nil {
				path.anchor = nil
			}
			self.tracks[index_].fields -= {.Center}
		}
		return
	}
	err := transform_state_hold_location(&self.state, &hold.location, &hold.screen, hold.height, regimes, latch)
	if err != nil {
		support.log_event(.Error, LOG_TARGET_GENERAL, "Can't hold the anchor at its location", {"error", err.message})
	}
}

@(private)
transform_shift_tracks_longitude :: proc(self: ^Transform, delta: f64) {
	for &track in self.tracks {
		switch &kind in track.kind {
		case ^Path_Track:
			path_shift_longitude(&kind.path, delta)
			if anchor, ok := &kind.anchor.?; ok {
				anchor.location = mln_style.lat_lng_saturating(
					anchor.location.lat,
					anchor.location.lon + delta,
					.Unwrapped,
				)
			}
		case Track_Kind_Pan_Spring:
			pan_spring_plan_shift_longitude(&kind.plan, delta)
		case Track_Kind_Pan_Glide, Scalar_Track:
		}
	}
}

// What one motion makes of a frame: its pose, the fields it owns, its limit
// rules, and its source.
@(private = "file")
Transform_Compose_Frame_Sample :: struct {
	pose:    Pose,
	fields:  Camera_Fields,
	regimes: Axis_Regimes,
	source:  Camera_Change_Source,
}

@(private = "file")
transform_compose_frame :: proc(self: ^Transform, samples: []Transform_Compose_Frame_Sample) -> Motion_Frame {
	frame := Motion_Frame {
		pose    = view_params(&self.state.view).pose,
		regimes = transform_regimes(self),
	}
	interactive := false
	command_bearing := false
	for &sample in samples {
		fields, source := sample.fields, sample.source
		camera_fields_overlay(fields, &frame.pose, &sample.pose)
		frame.fields |= fields
		frame.regimes = axis_regimes_merge(frame.regimes, sample.regimes)
		interactive |= source != .Command
		command_bearing |= source == .Command && .Bearing in fields
	}
	if interactive && !command_bearing {
		frame.latch = self.bearing_latch
	}
	return frame
}

@(private = "file")
transform_evaluate_frame :: proc(
	self: ^Transform,
	frame: Motion_Frame,
	now: Maybe(time.Tick),
	submission: Maybe(Transform_Plan_Altitude_Submission),
) {
	frame := frame
	lands := transform_plan_altitude(self, &frame.pose, now, submission)
	transform_place_frame(self, frame)
	if lands {
		transform_stand_on_ground(self)
	}
	transform_keep_clear_of_ground(self)
}

@(private)
transform_place_frame :: proc(self: ^Transform, frame: Motion_Frame) {
	frame := frame
	pivot, ok := frame.pivot.?
	frame.pivot = nil
	if ok {
		// The two operations can have different usable anchors. Solve
		// the second ray in the view that the zoom actually produced.
		bearing, pitch := frame.pose.bearing, frame.pose.pitch
		regimes := frame.regimes
		frame.pose.bearing = view_bearing_rad(&self.state.view)
		frame.pose.pitch = view_pitch(&self.state.view)
		frame.regimes.bearing = .Elastic
		frame.regimes.pitch = .Elastic
		transform_place_anchored(self, &frame)
		frame.pose = view_params(&self.state.view).pose
		frame.pose.bearing = bearing
		frame.pose.pitch = pitch
		frame.regimes = regimes
		frame.anchor = untracked_anchor(
			transform_resolve_conditioned_anchor(self, pivot.raw, false, pivot.changes_bearing, pivot.changes_pitch),
		)
	}
	transform_place_anchored(self, &frame)
}

@(private = "file")
transform_place_anchored :: proc(self: ^Transform, frame: ^Motion_Frame) {
	anchor, anchored := frame.anchor.?
	if !anchored {
		shift := transform_state_commit_pose(&self.state, frame.pose, frame.fields, frame.regimes, frame.latch)
		if shift != 0.0 {
			transform_shift_tracks_longitude(self, shift)
		}
		return
	}
	hold, index := anchor.hold, anchor.track_index
	before := view_center_unwrapped(&self.state.view)
	globe: Maybe(Transform_Apply_Anchor_Globe_Anchor)
	if transform_globe_on_screen(self) {
		location, err := view_screen_coordinate_to_lat_lng_at(&self.state.view, &hold.screen, hold.height, .Unwrapped)
		if err != nil {
			support.log_event(
				.Error,
				LOG_TARGET_GENERAL,
				"Zooming around the anchor's location at the start, as it has none now",
				{"error", err.message},
			)
			location = hold.location
		}
		globe = Transform_Apply_Anchor_Globe_Anchor{location, view_apparent_zoom(&self.state.view)}
	}
	shift := transform_state_commit_pose(&self.state, frame.pose, frame.fields, frame.regimes, frame.latch)
	if shift != 0.0 {
		before = mln_style.unwrapped_lat_lng_saturating(before.lat, before.lon + shift)
		transform_shift_tracks_longitude(self, shift)
		hold.location = mln_style.lat_lng_saturating(hold.location.lat, hold.location.lon + shift, .Unwrapped)
	}
	transform_apply_anchor(self, hold, index, globe, before, frame.regimes, frame.latch)
}

@(private = "file")
transform_active_track_anchor :: proc(self: ^Transform) -> Maybe(Motion_Frame_Anchor) {
	#reverse for &track, index in self.tracks {
		path := track_as_path(&track)
		if path == nil || .Center not_in track.fields {
			continue
		}
		if hold, ok := path.anchor.?; ok {
			return Motion_Frame_Anchor{hold, index}
		}
	}
	return nil
}

// Whether a running change moves the center along a path of its own,
// as a flight, an ease to a center and a pan's spring back inside the
// bounds do, rather than holding a location under a pixel or moving
// the center on from where it is.
@(private)
transform_center_follows_a_path :: proc(self: ^Transform) -> bool {
	for &track in self.tracks {
		switch kind in track.kind {
		case ^Path_Track:
			if .Center in track.fields && kind.anchor == nil {
				return true
			}
		case Track_Kind_Pan_Spring:
			return true
		case Track_Kind_Pan_Glide, Scalar_Track:
		}
	}
	return false
}

// A location that a running change holds under a pixel, and its height.
@(private)
Transform_Held_Locations_Result :: struct {
	location: mln_style.Lat_Lng,
	height:   f64,
}

// The location under each pixel that a running change holds, with its
// height: an anchored command's, an anchored glide's, and a rubber
// band's, in the order `transform_move_held_pixels`
// visits them. nil for a pixel that shows no location.
//
// Returns memory from `allocator`.
@(private, require_results)
transform_held_locations :: proc(
	self: ^Transform,
	allocator := context.allocator,
) -> []Maybe(Transform_Held_Locations_Result) {
	under :: proc(self: ^Transform, pixel: ^Screen_Coordinate) -> Maybe(Transform_Held_Locations_Result) {
		height := transform_anchor_height(self, pixel, pixel)
		location, err := view_screen_coordinate_to_lat_lng_at(&self.state.view, pixel, height, .Unwrapped)
		if err != nil {
			return nil
		}
		return Transform_Held_Locations_Result{location, height}
	}

	locations := make([dynamic]Maybe(Transform_Held_Locations_Result), allocator)
	for &track in self.tracks {
		switch &kind in track.kind {
		case ^Path_Track:
			if hold, ok := kind.anchor.?; ok {
				append(&locations, Transform_Held_Locations_Result{hold.location, hold.height})
			}
		case Scalar_Track:
			if anchor, ok := &kind.anchor.?; ok {
				append(&locations, under(self, anchor))
			}
		case Track_Kind_Pan_Glide, Track_Kind_Pan_Spring:
		}
	}
	if anchor, ok := &self.gesture.elastic_anchor.?; ok {
		append(&locations, under(self, anchor))
	}
	return locations[:]
}

// Moves each pixel that a running change holds to where its location,
// from `transform_held_locations`, is now, so that the
// change goes on holding the location where a change of the view moved
// it. A pixel that showed no location moves by `shift`.
@(private)
transform_move_held_pixels :: proc(
	self: ^Transform,
	locations: []Maybe(Transform_Held_Locations_Result),
	shift: Screen_Coordinate,
) {
	view := &self.state.view
	// Borrowed: valid until the tracks or the gesture change.
	pixels := make([dynamic]^Screen_Coordinate, context.temp_allocator)
	for &track in self.tracks {
		switch &kind in track.kind {
		case ^Path_Track:
			if hold, ok := &kind.anchor.?; ok {
				append(&pixels, &hold.screen)
			}
		case Scalar_Track:
			if anchor, ok := &kind.anchor.?; ok {
				append(&pixels, anchor)
			}
		case Track_Kind_Pan_Glide, Track_Kind_Pan_Spring:
		}
	}
	if anchor, ok := &self.gesture.elastic_anchor.?; ok {
		append(&pixels, anchor)
	}
	for index in 0 ..< min(len(pixels), len(locations)) {
		pixel := pixels[index]
		moved := pixel^ + shift
		if held, ok := locations[index].?; ok {
			p := view_lat_lng_to_screen_coordinate_at(view, &held.location, held.height)
			if support.is_finite(p) {
				moved = p
			}
		}
		pixel^ = moved
	}
}

// Immediate & animated path submission

// Takes ownership of `path`.
@(private)
transform_start_path :: proc(
	self: ^Transform,
	cmd: Command,
	camera: ^Camera_Options,
	animation: ^Animation_Options,
	path: Path,
	spec: Path_Spec,
) {
	fields := camera_fields_from_camera_options(camera) | spec.implicit_zoom_fields
	if transform_clamped(self) {
		fields -= {.Altitude}
	}
	coupled_fields := CAMERA_FIELDS_POSITION if spec.flight else {}
	fields |= coupled_fields
	path_track := Path_Track {
		path                 = path,
		duration             = spec.duration,
		easing               = animation.easing,
		implicit_zoom_fields = spec.implicit_zoom_fields,
		during               = spec.during,
	}
	landing := path_sample(&path_track.path, &self.state, 1.0)
	target := keyframe_pose(&landing, &self.state)
	zoom := scale_zoom(target.scale)
	dz := (spec.duration != 0 || .Zoom in fields) && !same_zoom(zoom, view_zoom(&self.state.view))
	db := .Bearing in fields && abs(target.bearing - view_bearing_rad(&self.state.view)) > 1e-12
	dp := .Pitch in fields && abs(target.pitch - view_pitch(&self.state.view)) > 1e-12
	raw_anchor := camera.anchor if camera.center == nil else nil
	if raw, anchored := raw_anchor.?; anchored {
		if spec.duration == 0 && dz && (db || dp) {
			zoom_hold := transform_resolve_conditioned_anchor(self, raw, true, false, false)
			if zoom_hold != transform_resolve_conditioned_anchor(self, raw, false, db, dp) {
				path_track.pivot = Pivot {
					raw             = raw,
					changes_bearing = db,
					changes_pitch   = dp,
				}
			}
			path_track.anchor = zoom_hold
		} else {
			path_track.anchor = transform_resolve_conditioned_anchor(self, raw, dz, db, dp)
		}
	}
	if path_track.anchor != nil || path_track.pivot != nil {
		fields |= {.Center}
		// The focus only places the center that holding the anchor
		// decides, so it goes on alone when a later command takes the
		// center.
		coupled_fields = fields
		coupled_fields -= {.Focus}
	}
	if fields == {} {
		path_track.duration = 0
	}
	change := Camera_Change {
		mode   = .Immediate if path_track.duration == 0 else .Animated,
		source = cmd.source,
		parts  = cmd.parts,
	}
	finished_groups: [dynamic]Command_Group
	interrupted: bool
	if spec.during == AXIS_REGIMES_PHYSICAL && path_track.duration != 0 {
		reaper := track_reaper_make(self)
		for _ in track_reaper_next(&reaper) {
			track_reaper_end(&reaper, .Cancelled)
		}
		finished_groups = reaper.groups
		interrupted = reaper.interrupted_physical || reaper.interrupted_spring
	} else {
		finished_groups, interrupted = transform_release_fields(self, fields)
	}

	if spec.synchronous {
		defer path_track_destroy(&path_track)
		transform_update_movement_flags(self)
		transform_finish_groups(self, finished_groups, interrupted)
		transform_emit_camera_will_change(self, change)
		frame := transform_compose_frame(self, {{target, fields, spec.during, cmd.source}})
		frame.pivot = path_track.pivot
		frame.anchor =
			transform_active_track_anchor(self) if raw_anchor == nil else untracked_anchor(path_track.anchor)
		transform_evaluate_frame(
			self,
			frame,
			transform_now(self),
			Transform_Plan_Altitude_Submission{cmd.source, path_track.anchor},
		)
		transform_come_to_rest(self)
		transform_report_end(self, cmd.id, animation.transition_id, Transition_End{})
		transform_emit_camera_did_change(self, change)
		return
	}

	moving_fields := Camera_Fields{}
	center, centered := camera.center.?
	if spec.flight || path_track.anchor != nil || !centered || center != view_center(&self.state.view, .Unwrapped) {
		moving_fields |= {.Center}
	}
	if spec.flight || zoom != view_zoom(&self.state.view) {
		moving_fields |= {.Zoom}
	}
	if target.bearing != view_bearing_rad(&self.state.view) {
		moving_fields |= {.Bearing}
	}
	start := spec.start.? or_else transform_now(self)
	duration := path_track.duration
	group := command_ledger_open_group(&self.ledger, cmd.id, animation.transition_id, change, nil, 1)
	path_track.allocator = self.allocator
	append(
		&self.tracks,
		Track {
			group = group,
			fields = fields,
			coupled_fields = coupled_fields,
			moving_fields = moving_fields,
			source = cmd.source,
			notch_parts = cmd.parts,
			start = start,
			kind = new_clone(path_track, self.allocator),
		},
	)
	transform_update_movement_flags(self)
	transform_finish_groups(self, finished_groups, interrupted)
	transform_emit_camera_will_change(self, change)

	if duration == 0 {
		index := len(self.tracks) - 1
		transform_apply_path_tracks(self, index, start)
		track := self.tracks[index]
		defer track_destroy(&track)
		ordered_remove(&self.tracks, index)
		finished, ok := command_ledger_finish_track(&self.ledger, track.group, .Completed)
		transform_update_movement_flags(self)
		if ok {
			groups := make([dynamic]Command_Group, 0, 1)
			append(&groups, finished)
			transform_finish_groups(self, groups, false)
		}
	}
}

// Frame update loop

@(private)
transform_update_transitions :: proc(self: ^Transform, now: Maybe(time.Tick)) {
	if len(self.tracks) == 0 {
		return
	}
	start := transform_axis_values(self)
	ran_interactive := false
	has_path := false
	for &track in self.tracks {
		ran_interactive |= track.source != .Command
		has_path |= track_is_path(&track)
	}
	if has_path {
		transform_apply_path_tracks(self, nil, now)
	}
	ran_physics := false
	track_count := len(self.tracks)
	for index in 0 ..< track_count {
		if !track_is_path(&self.tracks[index]) {
			ran_physics = true
			transform_step_physics_track(self, index, now)
		}
	}
	if ran_physics {
		transform_keep_clear_of_ground(self)
	}
	if ran_interactive {
		active: Camera_Parts
		momentum: Camera_Parts
		for &track in self.tracks {
			parts: ^Camera_Parts
			#partial switch track.source {
			case .Gesture:
				if !gesture_state_is_active(&self.gesture) {
					continue
				}
				parts = &active
			case .Momentum:
				parts = &momentum
			case:
				continue
			}
			parts.zoom |= track.notch_parts.zoom && .Zoom in track.fields
			parts.bearing |= track.notch_parts.bearing && .Bearing in track.fields
			parts.pitch |= track.notch_parts.pitch && .Pitch in track.fields
		}
		transform_sample_notches(self, start, active, .Active)
		transform_sample_notches(self, start, momentum, .Momentum)
	}
	completed := track_reaper_make(self)
	for track in track_reaper_next(&completed) {
		if track_has_run_out(track, now) || track.fields == {} {
			track_reaper_end(&completed, .Completed)
		}
	}
	transform_update_movement_flags(self)
	if transform_in_transition(self) {
		transform_emit_camera_is_changing(self)
	}
	transform_finish_groups(self, completed.groups, false)
	if ran_interactive {
		transform_update_bearing_lock_at(self, now)
	}
	transform_sync_motion_state(self)
}

@(private = "file")
transform_apply_path_tracks :: proc(self: ^Transform, only: Maybe(int), now: Maybe(time.Tick)) {
	// A completing path contributes its endpoint but loses any temporary
	// exemption before placement, including for concurrent physics steps.
	active := self.tracks[:]
	if index, ok := only.?; ok {
		active = self.tracks[index:index + 1]
	}
	for &track in active {
		if axis_regimes_has_physical_only(track_during(&track)) && track_has_run_out(&track, now) {
			track.finished = true
		}
	}
	samples := make([dynamic]Transform_Compose_Frame_Sample, 0, len(active), context.temp_allocator)
	pivot: Maybe(Pivot)
	for &track in active {
		path := track_as_path(&track)
		if path == nil {
			continue
		}
		keyframe := path_sample(&path.path, &self.state, track_eased_progress(&track, now))
		pose := keyframe_pose(&keyframe, &self.state)
		append(&samples, Transform_Compose_Frame_Sample{pose, track.fields, track_during(&track), track.source})
		if pivot == nil {
			pivot = path.pivot
		}
	}
	frame := transform_compose_frame(self, samples[:])
	frame.pivot = pivot
	frame.anchor = transform_active_track_anchor(self)
	if frame.anchor == nil {
		if raw, ok := transform_active_scalar_anchor(self, nil).?; ok {
			current := &view_params(&self.state.view).pose
			frame.anchor = untracked_anchor(
				transform_resolve_conditioned_anchor(
					self,
					raw,
					frame.pose.scale != current.scale,
					frame.pose.bearing != current.bearing,
					frame.pose.pitch != current.pitch,
				),
			)
		}
	}
	transform_evaluate_frame(self, frame, now, nil)
}

// Lifecycle, reaping, cancellation & queries

@(private)
transform_update_movement_flags :: proc(self: ^Transform) {
	moving := Camera_Fields{}
	for &track in self.tracks {
		moving |= track.fields & track.moving_fields
	}
	self.moving = moving
}

// Takes ownership of `groups`; nil for none.
@(private)
transform_finish_groups :: proc(self: ^Transform, groups: [dynamic]Command_Group, clamp_limits: bool) {
	groups := groups
	defer delete(groups)
	if clamp_limits {
		physical_only := false
		for &track in self.tracks {
			if axis_regimes_has_physical_only(track_during(&track)) {
				physical_only = true
				break
			}
		}
		if !physical_only && !transform_has_elastic_spring(self) {
			transform_state_commit_pose(&self.state, view_params(&self.state.view).pose, {}, AXIS_REGIMES_RESTING, nil)
			bearing_latch_sync(&self.bearing_latch, &self.state)
		}
	}
	if !transform_has_elastic_spring(self) && !gesture_state_is_active(&self.gesture) {
		self.gesture.elastic_anchor = nil
	}
	for &group in groups {
		transform_end_gesture_momentum(self, group.gesture)
	}
	if len(groups) != 0 {
		transform_come_to_rest(self)
	}
	for &group in groups {
		transform_report_end(self, group.command, group.transition_id, command_group_end(&group))
		transform_emit_camera_did_change(self, group.change)
	}
}

// Ends some of a transform's tracks, for field replacement, completion,
// cancellation and close: go through all of them with `track_reaper_next`, and
// end those that go with `track_reaper_end`. The others stay, in order. Stop
// only once `track_reaper_next` has no more.
@(private = "file")
Track_Reaper :: struct {
	transform:            ^Transform,
	index:                int, // The track last returned; -1 before the first.
	ended:                bool, // Whether that one ended.
	kept:                 int,
	reaped:               int,
	// The commands whose last track ended, from the allocator of
	// `track_reaper_make`: pass them to `transform_finish_groups`, or free them
	// with `delete`.
	groups:               [dynamic]Command_Group,
	interrupted_physical: bool,
	interrupted_spring:   bool,
}

@(private = "file", require_results)
track_reaper_make :: proc(self: ^Transform, allocator := context.allocator) -> Track_Reaper {
	return {transform = self, index = -1, groups = make([dynamic]Command_Group, allocator)}
}

// Borrowed: valid until the next call.
@(private = "file", require_results)
track_reaper_next :: proc(self: ^Track_Reaper) -> (track: ^Track, ok: bool) {
	tracks := &self.transform.tracks
	if self.index >= 0 && !self.ended {
		if self.kept != self.index {
			tracks[self.kept] = tracks[self.index]
		}
		self.kept += 1
	}
	self.index += 1
	self.ended = false
	if self.index >= len(tracks) {
		resize(tracks, self.kept)
		return nil, false
	}
	return &tracks[self.index], true
}

// Ends the track that `track_reaper_next` last returned.
@(private = "file")
track_reaper_end :: proc(self: ^Track_Reaper, outcome: Transition_Outcome) {
	track := &self.transform.tracks[self.index]
	self.interrupted_physical |= axis_regimes_has_physical_only(track_during(track))
	self.interrupted_spring |= track_is_spring(track)
	if group, ok := command_ledger_finish_track(&self.transform.ledger, track.group, outcome); ok {
		append(&self.groups, group)
	}
	track_destroy(track)
	self.ended = true
	self.reaped += 1
}

// Takes `fields` from the running tracks and ends those left with none.
// `interrupted` is whether one of those was a spring or moved past the limits.
// `groups` is from `allocator`; pass it to `transform_finish_groups`, or free
// it with `delete`.
@(private)
transform_release_fields :: proc(
	self: ^Transform,
	fields: Camera_Fields,
	allocator := context.allocator,
) -> (
	groups: [dynamic]Command_Group,
	interrupted: bool,
) {
	for &active in self.tracks {
		replaced := fields
		coupled := active.coupled_fields & active.fields
		if coupled & replaced != {} {
			replaced |= coupled
		}
		if .Zoom in replaced {
			if path := track_as_path(&active); path != nil {
				replaced |= path.implicit_zoom_fields
			}
		}
		active.fields -= replaced
	}
	reaper := track_reaper_make(self, allocator)
	for track in track_reaper_next(&reaper) {
		if track.fields != {} {
			continue
		}
		settled := track_is_idle_pending_snap(track) && command_ledger_group_live(&self.ledger, track.group) > 1
		track_reaper_end(&reaper, .Completed if settled else .Replaced)
	}
	return reaper.groups, reaper.interrupted_physical || reaper.interrupted_spring
}

// Finishes the commands of the tracks that `reaper` ended, whose groups it
// takes. Whether there were any.
@(private = "file")
transform_finish_reaped :: proc(self: ^Transform, reaper: ^Track_Reaper, interrupted: bool) -> bool {
	groups := reaper.groups
	reaper.groups = nil
	if reaper.reaped == 0 {
		delete(groups)
		return false
	}
	transform_update_movement_flags(self)
	transform_finish_groups(self, groups, interrupted)
	return true
}

@(private = "file")
transform_active_scalar_anchor :: proc(self: ^Transform, filter: Maybe(u64)) -> Maybe(Screen_Coordinate) {
	for &track in self.tracks {
		if _, gliding := &track.kind.(Track_Kind_Pan_Glide);
		   gliding && track_has_transition_id(&track, &self.ledger, filter) {
			return nil
		}
	}
	#reverse for &track in self.tracks {
		if !track_has_transition_id(&track, &self.ledger, filter) || .Center not_in track.fields {
			continue
		}
		if scalar, ok := &track.kind.(Scalar_Track); ok && scalar.anchor != nil {
			return scalar.anchor
		}
	}
	return nil
}

@(private = "file")
transform_path_end :: proc(self: ^Transform, field: Camera_Field) -> (keyframe: Keyframe, ok: bool) {
	#reverse for &track in self.tracks {
		if field in track.fields {
			return track_keyframe(&track, &self.state, 1.0)
		}
	}
	return {}, false
}

@(private, require_results)
transform_is_settling_limits :: proc(self: ^Transform) -> bool {
	for &track in self.tracks {
		if track_during(&track) == AXIS_REGIMES_PHYSICAL {
			return true
		}
	}
	return false
}

@(private, require_results)
transform_has_bearing_return_transition :: proc(self: ^Transform) -> bool {
	for &track in self.tracks {
		if track_during(&track) == AXIS_REGIMES_BEARING_RETURN {
			return true
		}
	}
	return false
}

@(private, require_results)
transform_in_transition :: proc(self: ^Transform) -> bool {
	for &track in self.tracks {
		if !track_is_zero_duration_path(&track) {
			return true
		}
	}
	return false
}

@(private, require_results)
transform_is_easing_bearing_to :: proc(self: ^Transform, target_bearing: f64) -> bool {
	for &track in self.tracks {
		if .Bearing not_in track.fields {
			continue
		}
		frame, ok := track_keyframe(&track, &self.state, 1.0)
		if ok && abs(mln_style.wrap(frame.bearing - target_bearing, -math.PI, math.PI)) <= 1e-6 {
			return true
		}
	}
	return false
}

@(private, require_results)
transform_end_zoom :: proc(self: ^Transform) -> Mercator_Zoom {
	if end, ok := transform_path_end(self, .Zoom); ok {
		return end.zoom
	}
	return view_mercator_zoom(&self.state.view)
}

@(private, require_results)
transform_end_center :: proc(self: ^Transform) -> mln_style.Lat_Lng {
	if end, ok := transform_path_end(self, .Center); ok {
		return mln_style.Lat_Lng(end.center)
	}
	return view_center(&self.state.view, .Unwrapped)
}

@(private)
transform_cancel_elastic_transitions :: proc(self: ^Transform) {
	self.gesture.elastic_anchor = nil
	reaper := track_reaper_make(self)
	for track in track_reaper_next(&reaper) {
		if track_is_spring(track) {
			live := command_ledger_group_live(&self.ledger, track.group)
			track_reaper_end(&reaper, .Cancelled if live <= 1 else .Completed)
		}
	}
	transform_finish_reaped(self, &reaper, false)
}

@(private)
transform_cancel_bearing_return :: proc(self: ^Transform) {
	reaper := track_reaper_make(self)
	for track in track_reaper_next(&reaper) {
		if track_during(track) == AXIS_REGIMES_BEARING_RETURN {
			track_reaper_end(&reaper, .Cancelled)
		}
	}
	transform_finish_reaped(self, &reaper, reaper.interrupted_physical || reaper.interrupted_spring)
}

@(private)
transform_cancel_transitions_inner :: proc(self: ^Transform) {
	self.gesture.elastic_anchor = nil
	reaper := track_reaper_make(self)
	for _ in track_reaper_next(&reaper) {
		track_reaper_end(&reaper, .Cancelled)
	}
	transform_finish_reaped(self, &reaper, reaper.interrupted_physical || reaper.interrupted_spring)
}

@(private)
transform_cancel_transitions :: proc(self: ^Transform) {
	transform_cancel_transitions_inner(self)
	transform_sync_motion_state(self)
}

@(private)
transform_cancel_transitions_for_gesture_begin :: proc(self: ^Transform, filter: Maybe(u64)) {
	anchor := transform_active_scalar_anchor(self, filter)
	if anchor == nil {
		anchor = self.gesture.elastic_anchor
	}
	reaper := track_reaper_make(self)
	for track in track_reaper_next(&reaper) {
		if track_has_transition_id(track, &self.ledger, filter) {
			track_reaper_end(&reaper, .Cancelled)
		}
	}
	transform_finish_reaped(self, &reaper, reaper.interrupted_physical)
	self.gesture.elastic_anchor = anchor
}

@(private)
transform_cancel_transitions_with_id :: proc(self: ^Transform, transition_id: u64) -> bool {
	reaper := track_reaper_make(self)
	for track in track_reaper_next(&reaper) {
		if command_ledger_group_transition_id(&self.ledger, track.group) == transition_id {
			track_reaper_end(&reaper, .Cancelled)
		}
	}
	stopped := transform_finish_reaped(self, &reaper, reaper.interrupted_physical || reaper.interrupted_spring)
	if stopped {
		transform_sync_motion_state(self)
	}
	return stopped
}

@(private)
transform_close :: proc(self: ^Transform) {
	gesture_state_destroy(&self.gesture)
	// Teardown closes command completions without emitting map events (no `CameraDidChange`).
	self.reported_motion = {}
	reaper := track_reaper_make(self)
	defer delete(reaper.groups)
	for _ in track_reaper_next(&reaper) {
		track_reaper_end(&reaper, .Closed)
	}
	for &group in reaper.groups {
		transform_report_end(self, group.command, group.transition_id, command_group_end(&group))
	}
	transform_update_movement_flags(self)
}

// Takes the id of a camera command, which the caller starts before the end of
// its scope: there the motion state takes in what started.
@(private, deferred_in = transform_sync_motion_state, require_results)
transform_command :: proc(self: ^Transform) -> Camera_Command_Id {
	id := Camera_Command_Id(self.next_command)
	self.next_command += 1
	return id
}

@(private)
transform_join_ends :: proc(self: ^Transform, id: Maybe(Camera_Command_Id), count: u32) {
	command_ledger_join_ends(&self.ledger, id, count)
}

@(private = "file")
transform_report_end :: proc(
	self: ^Transform,
	command: Maybe(Camera_Command_Id),
	transition_id: Maybe(u64),
	end: Transition_End,
) {
	if ended, ok := command_ledger_resolve_end(&self.ledger, command, transition_id, end); ok {
		transform_emit(self, ended)
	}
}

@(private)
transform_end_unstarted :: proc(
	self: ^Transform,
	id: Maybe(Camera_Command_Id),
	animation: ^Animation_Options,
	outcome: Transition_Outcome,
) {
	transform_report_end(self, id, animation.transition_id, Transition_End{outcome = outcome})
}
