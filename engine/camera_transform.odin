package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:c/libc"
import "core:math"
import "core:strings"
import "core:sync"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// The map's camera: commands, animations, gestures, momentum, and terrain rules.

@(private)
STALE_FRAME_TIME :: 100 * time.Millisecond
@(private = "file")
BEARING_LOCK_RETURN_MIN_DURATION :: 500 * time.Millisecond
@(private = "file")
BEARING_LOCK_RETURN_MAX_DURATION :: 900 * time.Millisecond

@(private)
normalize_angle :: proc(angle, anchor_angle: f64) -> f64 {
	if math.is_nan(angle) || math.is_nan(anchor_angle) {
		return 0.0
	}
	delta := angle - anchor_angle
	return angle if abs(delta) <= math.PI else anchor_angle + mln_style.wrap(delta, -math.PI, math.PI)
}

@(private = "file")
lat_lng :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
	return mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
}

// nil, with an error in the log, for a point that has no location.
@(private)
frame_unproject :: proc(
	world: ^mln_style.World_Mapping,
	p: ^[2]f64,
	scale: f64,
	wrap_mode: mln_style.Wrap_Mode,
) -> Maybe(mln_style.Lat_Lng) {
	location, err := mln_style.world_mapping_unproject(world, p, scale, wrap_mode)
	if err != nil {
		support.log_event(
			.Error,
			LOG_TARGET_GENERAL,
			"An animation frame's point has no location",
			{"error", err.message},
		)
		return nil
	}
	return location
}

// Identifies a camera command started on `Transform`.
Camera_Command_Id :: distinct u64

// How a camera command ended.
Command_End :: struct {
	command:       Camera_Command_Id,
	// The engine's own, not for hosts.
	transition_id: Maybe(u64),
	end:           Transition_End,
}

// What the transform reports to the map that owns it.
//
// Compare events' payloads field by field: `==` also compares the padding of
// `Camera_Change`.
@(private)
Transform_Event :: union #no_nil {
	Transform_Event_Camera_Will_Change,
	Transform_Event_Camera_Is_Changing,
	Transform_Event_Camera_Did_Change,
	Camera_Notch,
	Transform_Event_Camera_Motion_Changed,
	Command_End,
}

@(private)
Transform_Event_Camera_Will_Change :: distinct Camera_Change

@(private)
Transform_Event_Camera_Is_Changing :: distinct Camera_Motion_State

@(private)
Transform_Event_Camera_Did_Change :: distinct Camera_Change

@(private)
Transform_Event_Camera_Motion_Changed :: distinct Camera_Motion_State

// A camera property that a motion can own.
@(private)
Camera_Field :: enum u8 {
	Center,
	Zoom,
	Bearing,
	Pitch,
	Focus,
	Altitude,
	Roll,
	Fov,
}

// Camera properties owned by a motion. An anchor can own the center
// without a pan being part of the gesture reported to the host.
@(private)
Camera_Fields :: distinct bit_set[Camera_Field;u8]

@(private)
CAMERA_FIELDS_POSITION :: Camera_Fields{.Center, .Zoom}

// The fields that `camera` sets. Its anchor is none of them.
@(private)
camera_fields_from_camera_options :: proc(camera: ^Camera_Options) -> Camera_Fields {
	fields: Camera_Fields
	if camera.center != nil do fields += {.Center}
	if camera.zoom != nil do fields += {.Zoom}
	if camera.bearing != nil do fields += {.Bearing}
	if camera.pitch != nil do fields += {.Pitch}
	if camera.focus != nil do fields += {.Focus}
	if camera.center_altitude != nil do fields += {.Altitude}
	if camera.roll != nil do fields += {.Roll}
	if camera.fov != nil do fields += {.Fov}
	return fields
}

// Shared host frame clock (or held clock for deterministic testing).
//
// A refcounted handle: `transform_frame_clock_clone` makes another handle to
// the same clock, and each one is freed with `transform_frame_clock_destroy`.
// Crosses threads.
Transform_Frame_Clock :: distinct ^Transform_Frame_Clock_Data // Strong.

@(private = "file")
Transform_Frame_Clock_Data :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	time:      Clock_Time, // guarded by mutex
}

@(private = "file")
Clock_Time :: union #no_nil {
	Clock_Time_Unset,
	Clock_Time_Frame,
	Clock_Time_Held,
}

@(private = "file")
Clock_Time_Unset :: struct {}

@(private = "file")
Clock_Time_Frame :: distinct time.Tick

@(private = "file")
Clock_Time_Held :: distinct time.Tick

// A clock with no time. Returns memory from `allocator`; free it with
// `transform_frame_clock_destroy`.
@(require_results)
transform_frame_clock_default :: proc(allocator := context.allocator) -> Transform_Frame_Clock {
	return Transform_Frame_Clock(support.arc_create(Transform_Frame_Clock_Data{}, allocator))
}

// Another handle to the same clock; free it with
// `transform_frame_clock_destroy`.
@(require_results)
transform_frame_clock_clone :: proc(self: ^Transform_Frame_Clock) -> Transform_Frame_Clock {
	return Transform_Frame_Clock(support.arc_clone((^Transform_Frame_Clock_Data)(self^)))
}

transform_frame_clock_destroy :: proc(self: ^Transform_Frame_Clock) {
	if self^ == nil {
		return
	}
	clock := self^
	self^ = nil
	support.arc_release(clock)
}

// The clock's value, read under its lock.
@(private = "file", require_results)
transform_frame_clock_read :: proc(self: ^Transform_Frame_Clock) -> Clock_Time {
	clock := self^
	sync.mutex_guard(&clock.mutex)
	return clock.time
}

// Sets the frame's time, nil for none. A held clock keeps its time.
transform_frame_clock_set :: proc(self: ^Transform_Frame_Clock, time_: Maybe(time.Tick)) {
	clock := self^
	sync.mutex_guard(&clock.mutex)
	if _, held := clock.time.(Clock_Time_Held); held {
		return
	}
	if t, ok := time_.?; ok {
		clock.time = Clock_Time_Frame(t)
	} else {
		clock.time = Clock_Time_Unset{}
	}
}

// Holds the clock at a time, which `transform_frame_clock_set` then leaves;
// nil lets go of it and leaves the clock with no time.
transform_frame_clock_hold :: proc(self: ^Transform_Frame_Clock, time_: Maybe(time.Tick)) {
	clock := self^
	sync.mutex_guard(&clock.mutex)
	if t, ok := time_.?; ok {
		clock.time = Clock_Time_Held(t)
	} else {
		clock.time = Clock_Time_Unset{}
	}
}

@(require_results)
transform_frame_clock_get :: proc(self: ^Transform_Frame_Clock) -> (time_: time.Tick, ok: bool) {
	switch t in transform_frame_clock_read(self) {
	case Clock_Time_Unset:
	case Clock_Time_Frame:
		return time.Tick(t), true
	case Clock_Time_Held:
		return time.Tick(t), true
	}
	return {}, false
}

@(require_results)
transform_frame_clock_held :: proc(self: ^Transform_Frame_Clock) -> (time_: time.Tick, ok: bool) {
	held := transform_frame_clock_read(self).(Clock_Time_Held) or_return
	return time.Tick(held), true
}

@(private)
Command :: struct {
	id:     Maybe(Camera_Command_Id),
	source: Camera_Change_Source,
	parts:  Camera_Parts,
}

// The map's camera and the motions that move it.
//
// Free it with `transform_destroy`. Nothing keeps a transform's address, so
// it can move between calls.
Transform :: struct {
	state:           Transform_State, // Owned.
	tracks:          [dynamic]Track, // Owned.
	events:          [dynamic]Transform_Event, // Owned.
	next_command:    u64,
	ledger:          Command_Ledger, // Owned.
	gesture:         Gesture_State, // Owned.
	reported_motion: Camera_Motion_State,
	detents:         Camera_Detents,
	momentum:        Camera_Momentum,
	notches:         ^Camera_Notches, // Strong.
	notch_tracker:   Notch_Tracker,
	moving:          Camera_Fields,
	frame_time:      Transform_Frame_Clock, // Owned.
	terrain:         Maybe(Terrain_Ground), // Owned.
	last_frame:      Maybe(time.Tick),
	bearing_latch:   Bearing_Latch,
	// What the fields are allocated from.
	allocator:       runtime.Allocator,
}

// Returns memory from `allocator`; free it with `transform_destroy`.
@(require_results)
transform_make :: proc(constrain_mode: Constrain_Mode, allocator := context.allocator) -> Transform {
	return transform_from_state(transform_state_make(constrain_mode, allocator), allocator)
}

// What `default_notches` returns.
@(private = "file")
standing_notches: struct {
	once:    sync.Once,
	notches: ^Camera_Notches, // Strong. Set once, under `once`.
}

// The notches that every transform starts with, made on the first call from
// `support.process_allocator()`.
// Borrowed: valid for the process.
@(private = "file")
default_notches :: proc() -> ^Camera_Notches {
	sync.once_do(&standing_notches.once, proc() {
		allocator := support.process_allocator()
		standing_notches.notches = support.arc_create(
			camera_notches_default(allocator),
			camera_notches_destroy,
			allocator,
		)
	})
	return standing_notches.notches
}

// Takes ownership of `state`. Returns memory from `allocator`; free it with
// `transform_destroy`.
@(private, require_results)
transform_from_state :: proc(state: Transform_State, allocator := context.allocator) -> Transform {
	state := state
	bearing_latch := bearing_latch_from_state(&state)
	return Transform {
		state = state,
		tracks = make([dynamic]Track, allocator),
		events = make([dynamic]Transform_Event, allocator),
		ledger = command_ledger_default(allocator),
		gesture = {},
		detents = CAMERA_DETENTS_DEFAULT,
		momentum = CAMERA_MOMENTUM_DEFAULT,
		notches = support.arc_clone(default_notches()),
		moving = {},
		frame_time = transform_frame_clock_default(allocator),
		bearing_latch = bearing_latch,
		allocator = allocator,
	}
}

// Reports no command's end: `transform_close` does.
transform_destroy :: proc(self: ^Transform) {
	transform_state_destroy(&self.state)
	support.destroy_list(&self.tracks, track_destroy)
	delete(self.events)
	command_ledger_destroy(&self.ledger)
	gesture_state_destroy(&self.gesture)
	support.arc_release(self.notches)
	transform_frame_clock_destroy(&self.frame_time)
	if terrain, ok := &self.terrain.?; ok {
		terrain_ground_destroy(terrain)
	}
	self^ = {}
}

// Takes the events reported since the last call, oldest first, and keeps its
// buffer for the ones that come next. Borrowed: valid until the transform next
// reports an event.
@(private)
transform_drain_events :: proc(self: ^Transform) -> []Transform_Event {
	events := self.events[:]
	clear(&self.events)
	return events
}

@(private)
transform_emit :: proc(self: ^Transform, event: Transform_Event) {
	append(&self.events, event)
}

@(private, require_results)
transform_motion_state :: proc(self: ^Transform) -> Camera_Motion_State {
	return {
		gesture_in_progress = transform_is_gesture_in_progress(self),
		transition_in_progress = transform_in_transition(self),
	}
}

@(private)
transform_sync_motion_state :: proc(self: ^Transform) {
	current := transform_motion_state(self)
	if current != self.reported_motion {
		self.reported_motion = current
		append(&self.events, Transform_Event_Camera_Motion_Changed(current))
	}
}

@(private = "file")
transform_stamped_change :: proc(self: ^Transform, change: Camera_Change) -> Camera_Change {
	change := change
	motion := transform_motion_state(self)
	change.gesture_in_progress = motion.gesture_in_progress
	change.transition_in_progress = motion.transition_in_progress
	return change
}

@(private)
transform_emit_camera_will_change :: proc(self: ^Transform, change: Camera_Change) {
	stamped := transform_stamped_change(self, change)
	append(&self.events, Transform_Event_Camera_Will_Change(stamped))
}

@(private)
transform_emit_camera_is_changing :: proc(self: ^Transform) {
	motion := transform_motion_state(self)
	append(&self.events, Transform_Event_Camera_Is_Changing(motion))
}

@(private)
transform_emit_camera_did_change :: proc(self: ^Transform, change: Camera_Change) {
	stamped := transform_stamped_change(self, change)
	append(&self.events, Transform_Event_Camera_Did_Change(stamped))
}

// View & Camera

// Resizes the view, keeping the center. Running changes go on, and
// those that hold a location under a pixel hold it where the focal
// point's move put it. Under bounds that the new size makes move the
// center, the running changes stop. Fails for an empty size.
//
// nil is success; the error lives in temp memory.
@(require_results)
transform_resize :: proc(self: ^Transform, size: mln_style.Size) -> mln_style.Error {
	if mln_style.size_is_empty(size) {
		return mln_style.error_invalid_argument("failed to resize: size is empty")
	}
	if view_size(&self.state.view) == size {
		return nil
	}
	next := transform_state_clone(&self.state, self.allocator)
	transform_state_set_size(&next, size)
	transform_reframe(self, .Center, next)
	return nil
}

when ODIN_TEST {
	// Sets the viewport's padding at once, keeping what `keep` says, as
	// `transform_reframe` does. Leaves the padding as it is for an
	// inset that is negative or not finite.
	@(private)
	transform_set_padding :: proc(self: ^Transform, padding: ^Edge_Insets, keep: Padding_Keep) {
		transform_set_frame(self, padding, keep, view_north_orientation(&self.state.view))
	}
}

// Sets the viewport's padding and north orientation together so a single
// viewport update constrains against the final frame rather than an
// intermediate one.
@(private)
transform_set_frame :: proc(
	self: ^Transform,
	padding: ^Edge_Insets,
	keep: Padding_Keep,
	orientation: North_Orientation,
) {
	view := &self.state.view
	valid_padding := edge_insets_is_valid(padding)
	if !valid_padding {
		text := strings.builder_make(context.temp_allocator)
		strings.write_string(&text, "EdgeInsets { top: ")
		support.write_rust_debug_f64(&text, padding.top)
		strings.write_string(&text, ", left: ")
		support.write_rust_debug_f64(&text, padding.left)
		strings.write_string(&text, ", bottom: ")
		support.write_rust_debug_f64(&text, padding.bottom)
		strings.write_string(&text, ", right: ")
		support.write_rust_debug_f64(&text, padding.right)
		strings.write_string(&text, " }")
		support.log_event(
			.Warn,
			LOG_TARGET_GENERAL,
			"The viewport's padding must be finite and at least 0; keeping the padding",
			{"padding", strings.to_string(text)},
		)
	}
	padding_changed := valid_padding && view_padding(view) != padding^
	orientation_changed := view_north_orientation(view) != orientation
	if padding_changed {
		next := transform_state_clone(&self.state, self.allocator)
		transform_state_set_padding(&next, padding)
		if orientation_changed {
			transform_state_set_north_orientation(&next, orientation)
		}
		transform_reframe(self, keep, next)
	} else if orientation_changed {
		transform_set_north_orientation(self, orientation)
	}
}

// Changes the view's frame, its size or its padding, to that of `next`, the
// state with only its frame changed. Takes ownership of `next`.
// Running changes go on along their own paths, and under bounds that
// the new frame makes move the center, they stop.
//
// `Padding_Keep.Center` keeps the center's location, and a change
// that holds a location under a pixel holds it where the focal point's
// move put it. `Padding_Keep.Picture` keeps the pixels that changes
// hold, and makes the location drawn at the new focal point, from
// `transform_location_shown_at`, the center, unless
// the view shows none there or a running change moves the center along
// a path of its own.
@(private = "file")
transform_reframe :: proc(self: ^Transform, keep: Padding_Keep, next: Transform_State) {
	next := next
	transform_emit_camera_will_change(self, {})
	from, to := view_focal_point(&self.state.view), view_focal_point(&next.view)
	held: []Maybe(Transform_Held_Locations_Result)
	defer delete(held, self.allocator)
	center: mln_style.Lat_Lng
	center_altitude: f64
	shown := false
	switch keep {
	case .Center:
		held = transform_held_locations(self, self.allocator)
	case .Picture:
		if !transform_center_follows_a_path(self) {
			center, center_altitude, shown = transform_location_shown_at(self, &to)
		}
	}
	transform_state_destroy(&self.state)
	self.state = next
	if shown {
		pose := transform_state_pose_at_center(&self.state, center)
		pose.center_altitude = center_altitude
		transform_state_commit_pose(&self.state, pose, {.Center}, transform_regimes(self), nil)
	}
	if transform_in_transition(self) && transform_state_screen_clamps_current(&self.state) {
		transform_cancel_transitions_inner(self)
	}
	pose := view_params(&self.state.view).pose
	transform_state_commit_pose(&self.state, pose, {}, transform_regimes(self), nil)
	transform_move_held_pixels(self, held, to - from)
	transform_emit_camera_did_change(self, {})
	transform_sync_motion_state(self)
}

// The location that `pixel` shows, and its altitude: under terrain that
// clamps the center, the ground drawn there, and elsewhere the plane at
// the center's altitude. `ok` is false where it shows none, as in the sky or
// the space around the globe.
@(private = "file")
transform_location_shown_at :: proc(
	self: ^Transform,
	pixel: ^Screen_Coordinate,
) -> (
	location: mln_style.Lat_Lng,
	altitude: f64,
	ok: bool,
) {
	view := &self.state.view
	if terrain, has_terrain := &self.terrain.?; has_terrain && terrain.elevation != nil && terrain.clamped {
		if hit, met := view_ground_at_pixel(view, pixel, terrain.elevation); met {
			return ground_hit_location(&hit, view_world(view), .Unwrapped), hit.height, true
		}
	}
	height := view_center_altitude(view)
	if !sees_plane(view, pixel, height) {
		return {}, 0, false
	}
	shown, err := view_screen_coordinate_to_lat_lng_at(view, pixel, height, .Unwrapped)
	if err != nil {
		return {}, 0, false
	}
	return shown, height, true
}

@(private, require_results)
transform_camera_options :: proc(self: ^Transform) -> Camera_Options {
	return transform_state_camera_options(&self.state)
}

@(private)
transform_jump_to :: proc(self: ^Transform, camera: ^Camera_Options) -> Camera_Command_Id {
	id := transform_command(self)
	transform_ease(self, Command{id = id}, camera, &Animation_Options{})
	return id
}

@(private)
transform_globe_on_screen :: proc(self: ^Transform) -> bool {
	view := &self.state.view
	return view_is_globe(view) && !mln_style.size_is_empty(view_size(view))
}

when ODIN_TEST {
	// The error lives in temp memory.
	@(private)
	transform_move_by :: proc(
		self: ^Transform,
		offset: ^Screen_Coordinate,
		animation: ^Animation_Options,
	) -> (
		command: Camera_Command_Id,
		err: mln_style.Error,
	) {
		return transform_move_by_with_anchor(self, offset, nil, animation)
	}

	// The error lives in temp memory.
	@(private)
	transform_move_by_with_anchor :: proc(
		self: ^Transform,
		offset: ^Screen_Coordinate,
		anchor: Maybe(Screen_Coordinate),
		animation: ^Animation_Options,
	) -> (
		command: Camera_Command_Id,
		err: mln_style.Error,
	) {
		id := transform_command(self)
		transform_move_by_now(self, Command{id = id}, offset, anchor, animation) or_return
		return id, nil
	}
}

// nil is success; the error lives in temp memory.
@(private, require_results)
transform_move_by_now :: proc(
	self: ^Transform,
	cmd: Command,
	offset: ^Screen_Coordinate,
	anchor: Maybe(Screen_Coordinate),
	animation: ^Animation_Options,
) -> mln_style.Error {
	// The state's own field: it shows the camera after each change below.
	view := &self.state.view
	focal_point := view_focal_point(view)
	duration := animation.duration.? or_else 0
	immediate := duration == 0
	interactive_elastic := cmd.source != .Command && gesture_state_is_active(&self.gesture) && immediate
	elastic_pan := interactive_elastic && axis_elasticity_is_enabled(self.state.limits.elasticity.pan)
	during := AXIS_REGIMES_RESTING
	if elastic_pan {
		during.pan = .Elastic
	}
	// `from` is set where `anchored`.
	anchor_, anchored := anchor.?
	from: Maybe(Screen_Coordinate)
	from_: Screen_Coordinate
	if anchored {
		from_ = anchor_ - offset^
		from = from_
	}

	if transform_globe_on_screen(self) {
		if math.is_nan(offset.x) || math.is_nan(offset.y) {
			return mln_style.error_invalid_argument("offset must not be NaN")
		}
		if !support.is_finite(offset^) {
			return mln_style.error_invalid_argument("offset must not be infinite")
		}
		if !immediate {
			if transform_is_globe_trackball(self) {
				start := Center_And_Bearing {
					center  = view_center(view, .Unwrapped),
					bearing = mln_style.rad2deg(view_bearing_rad(view)),
				}
				end := vertical_perspective_projection_fling_camera(view, &focal_point, offset)
				path := path_turn(view, start, end, self.allocator)
				fields := Camera_Options {
					center  = end.center,
					zoom    = view_zoom(view),
					bearing = end.bearing,
				}
				transform_start_path(self, cmd, &fields, animation, path, {duration = duration})
			} else {
				center := vertical_perspective_projection_pan_center(view, offset)
				lon := view_center(view, .Unwrapped).lon
				turn := center.lon - lon
				if abs(turn) > 180.0 {
					center = lat_lng(center.lat, lon + math.copy_sign(f64(179.5), turn))
				}
				transform_ease(self, cmd, &Camera_Options{center = center}, animation)
			}
			return nil
		}

		free_bearing := transform_is_globe_trackball(self)
		hold, held := gesture_state_take_drag_hold(
			&self.gesture,
			self.state.revision,
			from,
			proc(grip: ^Drag_Grip, free_bearing: bool) -> bool {
				switch _ in grip {
				case Trackball_Hold:
					return free_bearing
				case mln_style.Lat_Lng:
					return !free_bearing
				case Drag_Grip_Plane:
				}
				return false
			},
			free_bearing,
		)
		height: f64
		held_grip: Maybe(Drag_Grip) // Owned: taken out of `hold`.
		if held {
			height = hold.height
			held_grip = hold.grip
		} else if anchored {
			height = transform_anchor_height(self, &from_, &anchor_)
		} else {
			height = view_center_altitude(view)
		}
		defer if grip, ok := &held_grip.?; ok {
			drag_grip_destroy(grip)
		}
		on_globe :: vertical_perspective_projection_screen_coordinate_hits_globe
		anchor_on_globe := anchored && on_globe(view, &anchor_, height)
		grab := anchor_ if anchor_on_globe else focal_point
		// The grip to hold next, with the anchor as its cursor.
		next_grip: Maybe(Drag_Grip) // Owned.
		bearing: Maybe(f64)

		center: mln_style.Lat_Lng
		centered := false
		if !free_bearing && anchor_on_globe {
			grabbed: mln_style.Lat_Lng
			grabs := false
			if grip, ok := held_grip.?; ok {
				// The hold taken above is one of a location.
				grabbed, grabs = grip.(mln_style.Lat_Lng)
			}
			if !grabs && on_globe(view, &from_, height) {
				err: mln_style.Error
				grabbed, err = view_screen_coordinate_to_lat_lng_at(view, &from_, height, .Unwrapped)
				grabs = err == nil
			}
			if grabs {
				center, centered = vertical_perspective_projection_drag_center_holding(
					view,
					&grabbed,
					&anchor_,
					height,
				)
			}
			if centered {
				next_grip = Drag_Grip(grabbed)
			}
		}
		if centered {
			// Held above.
		} else if free_bearing {
			drag: Center_And_Bearing
			turned := false
			if anchor_on_globe {
				grip: Trackball_Hold
				grabs := false
				if held_, ok := held_grip.?; ok {
					// The hold taken above is one of a trackball.
					grip, grabs = held_.(Trackball_Hold)
					if grabs {
						held_grip = nil
					}
				}
				if !grabs {
					grip = vertical_perspective_projection_trackball_grab(view, &from_, height)
				}
				near := view_center(view, .Unwrapped)
				drag, turned = vertical_perspective_projection_trackball_drag(&grip, &anchor_, height, &near)
				if turned {
					next_grip = Drag_Grip(grip)
				} else {
					trackball_hold_destroy(&grip)
				}
			}
			if !turned {
				drag = vertical_perspective_projection_drag_camera(view, &grab, offset, height)
			}
			bearing = drag.bearing
			center = drag.center
		} else {
			center = vertical_perspective_projection_drag_center(view, &grab, offset, height)
		}

		pan_overscrolled := false
		if elastic_pan {
			center, pan_overscrolled = transform_elastic_step_pan(self, center)
		}
		transform_ease_with(self, cmd, &Camera_Options{center = center, bearing = bearing}, animation, during, nil)
		next_hold: Maybe(Drag_Hold)
		if grip, ok := &next_grip.?; ok {
			if pan_overscrolled {
				drag_grip_destroy(grip)
			} else {
				next_hold = Drag_Hold {
					cursor   = anchor_,
					revision = self.state.revision,
					height   = height,
					grip     = grip^,
				}
			}
		}
		gesture_state_set_drag_hold(&self.gesture, next_hold)
		return nil
	}

	// Flat / registered projection pan.
	center_offset := offset^
	pitch, distance := view_pitch(view), libc.hypot(offset.x, offset.y)
	if !anchored && pitch > 0.0 && distance > 0.0 {
		h := f64(view_size(view).height)
		max_off := support.max_num(abs(0.5 * h / libc.tan(view_fov(view) / 2.0) / libc.tan(pitch)) * 0.75, h)
		if max_off < distance {
			s := max_off / distance
			center_offset = offset^ * s
		}
	}
	point_on_screen := focal_point - center_offset
	// The plane to drag next, with the anchor as its cursor: set where
	// `anchored`.
	plane: Drag_Plane
	pan_from, pan_to := point_on_screen, focal_point
	height := view_center_altitude(view)
	if anchored {
		grabbed := from_
		held := false
		if gesture_state_is_active(&self.gesture) {
			taken, takes := gesture_state_take_drag_hold(
				&self.gesture,
				self.state.revision,
				grabbed,
				proc(grip: ^Drag_Grip) -> bool {
					_, is_plane := grip.(Drag_Grip_Plane)
					return is_plane
				},
			)
			if takes {
				// The hold taken is one of a plane, which owns nothing.
				grip: Drag_Grip_Plane
				grip, held = taken.grip.(Drag_Grip_Plane)
				plane = grip.plane
			}
		}
		if !held {
			if h, ok := transform_grabbed_height(self, &grabbed); ok {
				plane = h
			} else if sees_plane(view, &grabbed, view_center_altitude(view)) {
				plane = Drag_Plane_Center{}
			} else {
				plane = view_center_altitude(view)
			}
		}
		switch h in plane {
		case f64:
			pan_from, pan_to, height = grabbed, anchor_, transform_clamp_anchor_height(self, h)
		case Drag_Plane_Center:
		// The focal point's pan, at the center's altitude.
		}
	} else {
		gesture_state_set_drag_hold(&self.gesture, nil)
	}
	center := transform_center_panning_on_plane(self, &pan_from, &pan_to, height) or_return
	if elastic_pan {
		center, _ = transform_elastic_step_pan(self, center)
	}
	transform_ease_with(self, cmd, &Camera_Options{center = center}, animation, during, nil)
	if gesture_state_is_active(&self.gesture) && immediate {
		hold: Maybe(Drag_Hold)
		if anchored {
			hold = Drag_Hold {
				cursor   = anchor_,
				revision = self.state.revision,
				height   = 0.0,
				grip     = Drag_Grip_Plane{plane},
			}
		}
		gesture_state_set_drag_hold(&self.gesture, hold)
	}
	return nil
}

// nil is success; the error lives in temp memory.
@(private, require_results)
transform_set_detents :: proc(self: ^Transform, detents: Camera_Detents) -> mln_style.Error {
	detents := detents
	camera_detents_validate(&detents) or_return
	self.detents = detents
	return nil
}

// nil is success; the error lives in temp memory.
@(private, require_results)
transform_set_momentum :: proc(self: ^Transform, momentum: ^Camera_Momentum) -> mln_style.Error {
	camera_momentum_validate(momentum) or_return
	self.momentum = momentum^
	return nil
}

// Limits & bearing lock

when ODIN_TEST {
	// nil is success; the error lives in temp memory.
	@(private, require_results)
	transform_set_limits :: proc(self: ^Transform, limits: Camera_Limits) -> mln_style.Error {
		limits := limits
		changed := transform_state_apply_limits(&self.state, &limits) or_return
		if changed {
			transform_cancel_elastic_transitions(self)
			bearing_latch_sync(&self.bearing_latch, &self.state)
			transform_sync_motion_state(self)
		}
		return nil
	}
}

// Sets the limits, and returns the camera that they move the view to
// (`ok`), which the caller then goes to; none where the view is within them
// already. The error lives in temp memory.
@(private)
transform_limit_destination :: proc(
	self: ^Transform,
	limits: ^Camera_Limits,
	animated: bool,
) -> (
	destination: Camera_Options,
	ok: bool,
	err: mln_style.Error,
) {
	changed, constrain_changed := transform_state_set_limits_deferred(&self.state, limits) or_return
	if !changed {
		return {}, false, nil
	}
	transform_cancel_elastic_transitions(self)
	bearing_latch_sync(&self.bearing_latch, &self.state)
	if animated && constrain_changed {
		shift := transform_state_rebase_copy_for_limits(&self.state)
		if shift != 0.0 {
			transform_shift_tracks_longitude(self, shift)
		}
	}

	before := &self.state.view
	target: Resolved_Pose
	defer resolved_pose_destroy(&target)
	if !animated && constrain_changed {
		preview := transform_state_clone(&self.state, self.allocator)
		defer transform_state_destroy(&preview)
		transform_state_rebase_copy_for_limits(&preview)
		target = transform_state_resolve_pose(
			&preview,
			view_params(&preview.view).pose,
			{},
			AXIS_REGIMES_RESTING,
			nil,
			self.allocator,
		)
	} else {
		target = transform_state_resolve_pose(
			&self.state,
			view_params(before).pose,
			{},
			AXIS_REGIMES_RESTING,
			nil,
			self.allocator,
		)
	}
	from, to := view_center(before, .Unwrapped), resolved_pose_center(&target)
	moved := abs(to.lat - from.lat) > 1e-9 || abs(to.lon - from.lon) > 1e-9
	zoomed := moved || abs(f64(resolved_pose_zoom(&target) - view_mercator_zoom(before))) > 1e-9
	tilted := abs(target.pose.pitch - view_pitch(before)) > 1e-9
	turned := abs(mln_style.wrap(target.pose.bearing - view_bearing_rad(before), -math.PI, math.PI)) > 1e-6
	if !(zoomed || tilted || turned) {
		transform_sync_motion_state(self)
		return {}, false, nil
	}
	if moved {
		destination.center = to
	}
	if zoomed {
		destination.zoom = f64(resolved_pose_zoom(&target))
	}
	if tilted {
		destination.pitch = mln_style.rad2deg(target.pose.pitch)
	}
	if turned {
		destination.bearing = mln_style.rad2deg(target.pose.bearing)
	}
	return destination, true, nil
}

// A transform of its own with this one's state, and none of its motions.
// Returns memory from `allocator`; free it with `transform_destroy`.
@(private, require_results)
transform_for_query :: proc(self: ^Transform, allocator := context.allocator) -> Transform {
	return transform_from_state(transform_state_clone(&self.state, allocator), allocator)
}

// This transform's state in the projection that it resolves at `zoom`.
// Returns memory from `allocator`; free it with `transform_state_destroy`.
@(private, require_results)
transform_at_zoom :: proc(self: ^Transform, zoom: f64, allocator := context.allocator) -> Transform_State {
	state := transform_state_clone(&self.state, allocator)
	transform_state_set_projection(&state, transform_state_projection_at(&self.state, Mercator_Zoom(zoom), allocator))
	return state
}

@(private, require_results)
transform_is_globe_trackball :: proc(self: ^Transform) -> bool {
	return self.state.limits.globe_pan_mode == .Trackball && !self.bearing_latch.locked
}

@(private)
transform_latch_bearing_lock :: proc(self: ^Transform) -> (degrees: f64, ok: bool) {
	return bearing_latch_latch(&self.bearing_latch, &self.state, transform_regimes(self).zoom == .Elastic)
}

@(private)
transform_update_bearing_lock :: proc(self: ^Transform) {
	transform_update_bearing_lock_at(self, nil)
}

@(private)
transform_update_bearing_lock_at :: proc(self: ^Transform, start: Maybe(time.Tick)) {
	if transform_regimes(self).bearing == .Elastic {
		return
	}
	target_bearing, locked := transform_latch_bearing_lock(self)
	if !locked {
		transform_cancel_bearing_return(self)
		return
	}
	target_rad := mln_style.deg2rad(target_bearing)
	delta := abs(mln_style.wrap(view_bearing_rad(&self.state.view) - target_rad, -math.PI, math.PI))
	if delta <= 1e-6 || transform_is_easing_bearing_to(self, target_rad) {
		return
	}
	min_ms := time.duration_seconds(BEARING_LOCK_RETURN_MIN_DURATION) * 1000.0
	max_ms := time.duration_seconds(BEARING_LOCK_RETURN_MAX_DURATION) * 1000.0
	millis := support.round(min_ms + (max_ms - min_ms) * support.clamp_nan(delta / math.PI, 0.0, 1.0))
	duration := time.Duration(support.saturating_cast(u64, millis)) * time.Millisecond
	transform_ease_bearing_return(self, target_bearing, duration, start)
}

@(private)
transform_set_frustum_offset :: proc(self: ^Transform, frustum_offset: ^Edge_Insets) {
	transform_state_set_frustum_offset(&self.state, frustum_offset)
}

// Takes ownership of `resolver`.
@(private)
transform_set_projection :: proc(self: ^Transform, resolver: Projection_Resolver) {
	shift := transform_state_set_projection_resolver(&self.state, resolver, transform_regimes(self))
	if shift != 0.0 {
		transform_shift_tracks_longitude(self, shift)
	}
}

when ODIN_TEST {
	@(private)
	transform_set_globe_pan_mode :: proc(self: ^Transform, mode: Globe_Pan_Mode) {
		limits := self.state.limits
		limits.globe_pan_mode = mode
		_ = transform_set_limits(self, limits)
	}

	@(private)
	transform_is_location_occluded :: proc(self: ^Transform, location: ^mln_style.Lat_Lng) -> bool {
		return view_is_location_occluded(&self.state.view, location)
	}
}

@(private)
transform_set_north_orientation :: proc(self: ^Transform, orientation: North_Orientation) {
	transform_state_set_north_orientation(&self.state, orientation)
	pose := view_params(&self.state.view).pose
	transform_state_commit_pose(&self.state, pose, {}, transform_regimes(self), nil)
}

@(private)
transform_set_center_clamped_to_ground :: proc(self: ^Transform, clamped: bool) {
	transform_state_set_center_clamped_to_ground(&self.state, clamped)
}

@(private)
transform_set_camera_projection :: proc(self: ^Transform, projection: Camera_Projection) {
	transform_state_set_camera_projection(&self.state, projection)
}

// Frame clock & accessors

@(private)
transform_set_frame_time :: proc(self: ^Transform, time_: Maybe(time.Tick)) {
	transform_frame_clock_set(&self.frame_time, time_)
}

// A new handle to the clock; free it with `transform_frame_clock_destroy`.
@(private, require_results)
transform_frame_clock :: proc(self: ^Transform) -> Transform_Frame_Clock {
	return transform_frame_clock_clone(&self.frame_time)
}

@(private)
transform_frame_time :: proc(self: ^Transform) -> (time_: time.Tick, ok: bool) {
	return transform_fresh_frame_time(self, mln_style.clock_now(nil))
}

// The clock's time, unless `STALE_FRAME_TIME` has passed since the frame that
// set it. A held clock's never goes stale.
@(private = "file")
transform_fresh_frame_time :: proc(self: ^Transform, now: time.Tick) -> (time_: time.Tick, ok: bool) {
	switch t in transform_frame_clock_read(&self.frame_time) {
	case Clock_Time_Held:
		return time.Tick(t), true
	case Clock_Time_Frame:
		if intrinsics.saturating_sub(now._nsec, t._nsec) <= i64(STALE_FRAME_TIME) {
			return time.Tick(t), true
		}
	case Clock_Time_Unset:
	}
	return {}, false
}

@(private)
transform_now :: proc(self: ^Transform) -> time.Tick {
	now := mln_style.clock_now(nil)
	return transform_fresh_frame_time(self, now) or_else now
}

@(private)
transform_clock_now :: proc(self: ^Transform) -> time.Tick {
	return transform_frame_clock_held(&self.frame_time) or_else mln_style.clock_now(nil)
}

@(private, require_results)
transform_is_camera_moving :: proc(self: ^Transform) -> bool {
	return gesture_state_in_progress(&self.gesture) || self.moving & (CAMERA_FIELDS_POSITION | {.Bearing}) != {}
}

when ODIN_TEST {
	@(private)
	transform_is_rotating :: proc(self: ^Transform) -> bool {
		return .Bearing in self.moving
	}

	@(private)
	transform_is_scaling :: proc(self: ^Transform) -> bool {
		return .Zoom in self.moving
	}

	@(private)
	transform_is_panning :: proc(self: ^Transform) -> bool {
		return .Center in self.moving
	}
}

@(private, require_results)
transform_lat_lng_to_screen_coordinate :: proc(self: ^Transform, location: ^mln_style.Lat_Lng) -> Screen_Coordinate {
	return view_lat_lng_to_screen_coordinate(&self.state.view, location)
}

// The error lives in temp memory.
@(private)
transform_screen_coordinate_to_lat_lng :: proc(
	self: ^Transform,
	point: ^Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
) -> (
	location: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	return view_screen_coordinate_to_lat_lng(&self.state.view, point, wrap_mode)
}

// The error lives in temp memory.
@(private)
transform_screen_coordinate_to_lat_lng_at :: proc(
	self: ^Transform,
	point: ^Screen_Coordinate,
	height: f64,
	wrap_mode: mln_style.Wrap_Mode,
) -> (
	location: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	return view_screen_coordinate_to_lat_lng_at(&self.state.view, point, height, wrap_mode)
}

@(private)
transform_set_free_camera_options :: proc(self: ^Transform, options: ^Free_Camera_Options) {
	transform_cancel_transitions(self)
	transform_state_set_free_camera_options(&self.state, options)
	bearing_latch_sync(&self.bearing_latch, &self.state)
}

// `seconds` as a duration, cut to whole nanoseconds; `ok` is false where it is
// negative, NaN, or 2^64 nanoseconds or more. One longer than `time.Duration`
// holds is its maximum.
@(private)
nanos_from_secs :: proc(seconds: f64) -> (duration: time.Duration, ok: bool) {
	if !(seconds >= 0.0 && seconds * 1e9 < f64(max(u64))) {
		return 0, false
	}
	return time.Duration(support.saturating_cast(i64, seconds * 1e9)), true
}
