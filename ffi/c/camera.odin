package mln_ffi_c

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import glam "mln:third_party/glam"

// `camera.h`: the camera's commands, queries and fits, and the viewport,
// tile and limit settings of `mln_map_options`.

// The change that a caller's camera options make, with each member that
// `fields` sets checked.
@(private)
camera_options :: proc(camera: ^mln_camera_options) -> (options: mln_engine.Camera_Options, err: Error) {
	fields := check_fields(camera.fields, KNOWN_CAMERA_OPTION_FIELDS, "mln_camera_options.fields") or_return
	number :: proc(set: bool, value: f64) -> (number: Maybe(f64), err: Error) {
		if !set {
			return nil, nil
		}
		if !support.is_finite(value) {
			return nil, error_invalid_argument("enabled camera numeric fields must be finite")
		}
		return value, nil
	}
	if .CENTER in fields {
		options.center = lat_lng(camera.center) or_return
	}
	options.center_altitude = number(.CENTER_ALTITUDE in fields, camera.center_altitude) or_return
	options.zoom = number(.ZOOM in fields, camera.zoom) or_return
	options.bearing = number(.BEARING in fields, camera.bearing) or_return
	options.pitch = number(.PITCH in fields, camera.pitch) or_return
	options.roll = number(.ROLL in fields, camera.roll) or_return
	options.fov = number(.FOV in fields, camera.field_of_view) or_return
	if .FOCUS in fields {
		options.focus = focus(camera.focus, "camera") or_return
	}
	if .ANCHOR in fields {
		options.anchor = screen_point(camera.anchor) or_return
	}
	return options, nil
}

// `camera_options` for a caller's pointer.
//
// The pointer is as `read_sized` takes it.
@(private)
read_camera_options :: proc(camera: ^mln_camera_options) -> (options: mln_engine.Camera_Options, err: Error) {
	raw := read_sized(camera) or_return
	return camera_options(&raw)
}

// Camera options with the members that `camera` sets.
@(private, require_results)
from_camera_options :: proc(camera: ^mln_engine.Camera_Options) -> mln_camera_options {
	Presence :: struct {
		bit: mln_camera_option_field,
		set: bool,
	}
	presence := [9]Presence {
		{.CENTER, camera.center != nil},
		{.CENTER_ALTITUDE, camera.center_altitude != nil},
		{.FOCUS, camera.focus != nil},
		{.ANCHOR, camera.anchor != nil},
		{.ZOOM, camera.zoom != nil},
		{.BEARING, camera.bearing != nil},
		{.PITCH, camera.pitch != nil},
		{.ROLL, camera.roll != nil},
		{.FOV, camera.fov != nil},
	}
	fields: mln_camera_option_fields
	for member in presence {
		if member.set {
			fields += {member.bit}
		}
	}
	center: mln_lat_lng
	if coordinate, set := camera.center.?; set {
		center = from_lat_lng(coordinate)
	}
	return mln_camera_options {
		size = size_of(mln_camera_options),
		fields = fields,
		center = center,
		center_altitude = camera.center_altitude.? or_else 0.0,
		focus = from_focus(camera.focus.? or_else mln_engine.FOCUS_DEFAULT),
		anchor = from_screen_point(camera.anchor.? or_else {}),
		zoom = camera.zoom.? or_else 0.0,
		bearing = camera.bearing.? or_else 0.0,
		pitch = camera.pitch.? or_else 0.0,
		roll = camera.roll.? or_else 0.0,
		field_of_view = camera.fov.? or_else 0.0,
	}
}

// A camera with every member set.
@(private, require_results)
from_camera :: proc(camera: mln_engine.Camera) -> mln_camera {
	return mln_camera {
		center = from_lat_lng(camera.center),
		center_altitude = camera.center_altitude,
		focus = from_focus(camera.focus),
		zoom = camera.zoom,
		bearing = camera.bearing,
		pitch = camera.pitch,
		roll = camera.roll,
		field_of_view = camera.fov,
	}
}

// Copies a caller's struct as `read_sized` does, failing with `message` when it
// is null or smaller than the headers' struct.
//
// The pointer is as `read_sized` takes it.
@(private = "file")
read_struct :: proc(pointer: ^$T, message: string) -> (value: T, err: Error) {
	read, read_err := read_sized(pointer)
	if read_err != nil {
		return {}, error_invalid_argument(message)
	}
	return read, nil
}

// Animations

// Never nil in an `End_Handler`.
@(private = "file")
End_Callback :: mln_camera_transition_end_callback

// A camera command's `mln_camera_transition_handler`, which receives the end
// of the command's camera change once and then releases its user data.
//
// The command claims it as it sends, and gives it back to the caller when
// the send fails. An accepted handler whose command drops without ending
// its change, as when its map is gone, reports the change as cancelled.
//
// `arc` is zero when it is held by value. A claim borrows the handler, so it
// must not move while one lives. Crosses threads.
@(private)
End_Handler :: struct {
	using arc:          support.Arc,
	callback:           End_Callback,
	registration_mutex: sync.Mutex,
	// nil: the change ended.
	registration:       Maybe(Registration), // guarded by registration_mutex. Owned.
	ownership:          Ownership,
}

// Checks a caller's handler. The result is nil when it has neither a callback
// nor a queue.
//
// What queued calls share is memory from `allocator`, which any thread may free
// to. Free the handler with `end_handler_destroy`.
@(private)
end_handler_make :: proc(
	handler: ^mln_camera_transition_handler,
	allocator := context.allocator,
) -> (
	value: Maybe(End_Handler),
	err: Error,
) {
	if handler.callback == nil {
		if handler.queue != NULL {
			return nil, error_invalid_argument("camera transition handler requires a callback")
		}
		if handler.release_user_data != nil {
			return nil, error_invalid_argument("a disabled camera transition handler must not retain user data")
		}
		return nil, nil
	}
	callback, registration := registration_make(
		"camera transition handler",
		handler.callback,
		handler.user_data,
		handler.release_user_data,
		handler.queue,
		allocator,
	) or_return
	return End_Handler{callback = callback, registration = registration}, nil
}

// The claim borrows `self`.
@(private, require_results)
end_handler_claim :: proc(self: ^End_Handler) -> Claim {
	return ownership_claim(&self.ownership)
}

// Delivers `end` once: a call after the first does nothing.
@(private)
end_handler_end :: proc(self: ^End_Handler, end: ^mln_engine.Transition_End) {
	taken: Maybe(Registration)
	if sync.guard(&self.registration_mutex) {
		taken = self.registration
		self.registration = nil
	}
	registration, ok := &taken.?
	if !ok {
		return
	}
	// Destroying the accepted registration at the end releases the user data
	// after the call.
	defer registration_destroy(registration)
	if ownership_owned(&self.ownership) {
		registration_accept(registration)
	}
	Captures :: struct {
		callback: End_Callback,
		end:      mln_camera_transition_end,
	}
	// A direct call ends before `registration_deliver` returns.
	allocator := context.allocator
	if queued, is_queued := registration.(Registration_Queued); is_queued {
		allocator = queued.queue.arc.allocator
	}
	captures := Captures{self.callback, from_transition_end(end)}
	registration_deliver(
		registration,
		support.task_make(
			captures,
			proc(captured: ^Captures, user_data: User_Data) {
				// The host's end callback with its user data, and an end that stays
				// valid until it returns.
				captured.callback(rawptr(user_data), &captured.end)
			},
			allocator,
		),
	)
}

// An owned handler that heard no end reports its change as cancelled. Leaves
// the zero value but for `arc`.
@(private)
end_handler_destroy :: proc(self: ^End_Handler) {
	if ownership_is_owned(&self.ownership) {
		end_handler_end(self, &mln_engine.Transition_End{outcome = .Cancelled})
	}
	// The caller has the only reference, so nothing locks: what is left here was
	// never accepted, and releases nothing.
	if registration, ok := &self.registration.?; ok {
		registration_destroy(registration)
	}
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(private = "file", require_results)
from_transition_end :: proc(end: ^mln_engine.Transition_End) -> mln_camera_transition_end {
	from_outcome :: proc(outcome: mln_engine.Transition_Outcome) -> mln_camera_transition_outcome {
		switch outcome {
		case .Completed:
			return .COMPLETED
		case .Cancelled:
			return .CANCELLED
		case .Replaced:
			return .REPLACED
		case .Closed:
			return .CLOSED
		}
		return {}
	}
	return mln_camera_transition_end {
		size = size_of(mln_camera_transition_end),
		outcome = from_outcome(end.outcome),
		generation = end.generation,
	}
}

// A caller's animation options, checked, and the end handler that they
// register.
@(private)
Animation :: struct {
	options: mln_engine.Animation_Options,
	handler: Maybe(End_Handler), // Owned. nil: none.
}

// Allocates as `end_handler_make` does. Free the animation with
// `animation_destroy`.
@(private)
animation_make :: proc(
	animation: ^mln_animation_options,
	allocator := context.allocator,
) -> (
	value: Animation,
	err: Error,
) {
	fields := check_fields(animation.fields, KNOWN_ANIMATION_OPTION_FIELDS, "mln_animation_options.fields") or_return
	options: mln_engine.Animation_Options
	if .DURATION in fields {
		options.duration = duration_ms(animation.duration_ms, "animation duration_ms") or_return
	}
	if .MAX_DURATION in fields {
		options.max_duration = duration_ms(animation.max_duration_ms, "animation max_duration_ms") or_return
	}
	options.velocity = animation.velocity if .VELOCITY in fields else nil
	if velocity, set := options.velocity.?; set && (!support.is_finite(velocity) || velocity <= 0.0) {
		return {}, error_invalid_argument("animation velocity must be positive and finite")
	}
	options.min_zoom = animation.min_zoom if .MIN_ZOOM in fields else nil
	if min_zoom, set := options.min_zoom.?; set && !support.is_finite(min_zoom) {
		return {}, error_invalid_argument("animation min_zoom must be finite")
	}
	if .EASING in fields {
		curve := unit_bezier(animation.easing, "animation easing") or_return
		points := curve.control_points
		options.easing = mln_style.unit_bezier_make(points[0], points[1], points[2], points[3])
	}
	handler := end_handler_make(&animation.end_handler, allocator) or_return
	options.transition_id = animation.transition_id if .TRANSITION_ID in fields else nil
	return Animation{options = options, handler = handler}, nil
}

@(private)
animation_destroy :: proc(self: ^Animation) {
	if handler, ok := &self.handler.?; ok {
		end_handler_destroy(handler)
	}
	self^ = {}
}

// The end handler of a camera command that is about to be sent. End it with `end_claim_finish`.
@(private = "file")
End_Claim :: struct {
	handler: ^End_Handler, // Strong. nil: none.
	claim:   Claim, // Borrows `handler`.
}

// Claims `handler`'s user data from the caller, and returns the callback `on_end` that gives the handler the command's
// end on the runtime's thread.
//
// Takes ownership of `handler`. The command takes ownership of `on_end`, which comes from `allocator`, as does the
// handler's block: any thread may free to it.
@(private = "file", require_results)
end_claim_make :: proc(
	handler: Maybe(End_Handler),
	allocator := context.allocator,
) -> (
	claim: End_Claim,
	on_end: End_Callback_Fn,
) {
	Captures :: struct {
		ended: ^End_Handler, // Strong. nil: none.
	}
	if value, ok := handler.?; ok {
		claim.handler = support.arc_create(value, end_handler_destroy, allocator)
		claim.claim = end_handler_claim(claim.handler)
	}
	// A command that drops without an end drops the accepted handler, which
	// reports the change as cancelled.
	on_end = support.task_make(
		Captures{support.arc_clone(claim.handler)},
		proc(captures: ^Captures, result: mln_runtime.Reply_Result(mln_engine.Transition_End)) {
			result := result
			if result.err == nil && captures.ended != nil {
				end_handler_end(captures.ended, &result.value)
			}
		},
		proc(captures: ^Captures) {support.arc_release(captures.ended)},
		allocator,
	)
	return claim, on_end
}

// Ends `claim` with `sent`, what sending the command returned: the library keeps the user data, or a command that failed
// gives it back to the caller. Returns `sent`.
@(private = "file", require_results)
end_claim_finish :: proc(claim: End_Claim, sent: mln_style.Error) -> mln_style.Error {
	claim := claim
	if sent == nil {
		claim_commit(&claim.claim)
	}
	claim_destroy(&claim.claim)
	support.arc_release(claim.handler)
	return sent
}

// Moves the handler out of `handler`, which is nil afterwards.
@(private = "file", require_results)
take_handler :: proc(handler: ^Maybe(End_Handler)) -> Maybe(End_Handler) {
	taken := handler^
	handler^ = nil
	return taken
}

// What a camera command calls with its end.
@(private = "file")
End_Callback_Fn :: support.Task(mln_runtime.Reply_Result(mln_engine.Transition_End))

// `ok` is false for a mode that the headers don't name.
@(private = "file", require_results)
update_mode :: proc(mode: mln_camera_update_mode) -> (value: mln_engine.Camera_Update_Mode, ok: bool) {
	#partial switch mode {
	case .JUMP:
		return .Jump, true
	case .EASE:
		return .Ease, true
	case .FLY:
		return .Fly, true
	}
	return
}

// Settings

@(private = "file")
padding_keep :: proc(keep: mln_padding_keep) -> (value: mln_engine.Padding_Keep, err: Error) {
	#partial switch keep {
	case .CENTER:
		return .Center, nil
	case .PICTURE:
		return .Picture, nil
	}
	return {}, error_invalid_argument("padding_keep is invalid")
}

// The viewport settings of a caller's map options.
//
// `options` points to a readable `mln_map_options` whose members that
// `fields` marks are initialized.
@(private)
viewport_options :: proc(
	fields: mln_map_option_fields,
	options: ^mln_map_options,
) -> (
	value: mln_engine.Viewport_Options,
	err: Error,
) {
	// Each member is read only when its bit is set.
	if .NORTH_ORIENTATION in fields {
		#partial switch options.north_orientation {
		case .UP:
			value.north_orientation = .Upwards
		case .RIGHT:
			value.north_orientation = .Rightwards
		case .DOWN:
			value.north_orientation = .Downwards
		case .LEFT:
			value.north_orientation = .Leftwards
		case:
			return {}, error_invalid_argument("north_orientation is invalid")
		}
	}
	if .PADDING in fields {
		value.padding = edge_insets(options.padding, "padding") or_return
	}
	if .PADDING_KEEP in fields {
		value.padding_keep = padding_keep(options.padding_keep) or_return
	}
	if .FRUSTUM_OFFSET in fields {
		value.frustum_offset = edge_insets(options.frustum_offset, "frustum offset") or_return
	}
	if .CAMERA_PROJECTION in fields {
		value.camera_projection = camera_projection(options.camera_projection) or_return
	}
	if .CENTER_CLAMPED_TO_GROUND in fields {
		value.center_clamped_to_ground = options.center_clamped_to_ground
	}
	return value, nil
}

// The tile settings of a caller's map options.
//
// As `viewport_options`.
@(private)
tile_options :: proc(
	fields: mln_map_option_fields,
	options: ^mln_map_options,
) -> (
	value: mln_engine.Tile_Options,
	err: Error,
) {
	// Each member is read only when its bit is set.
	if .PREFETCH_ZOOM_DELTA in fields {
		levels, fits := support.try_int_cast(u8, options.prefetch_zoom_delta)
		if !fits {
			return {}, error_invalid_argument("prefetch_zoom_delta must be at most 255")
		}
		value.prefetch_zoom_delta = levels
	}
	if .LOD_ZOOM_TOLERANCE in fields {
		if !support.is_finite(options.lod_zoom_tolerance) || options.lod_zoom_tolerance < 0.0 {
			return {}, error_invalid_argument("lod_zoom_tolerance must be finite and not negative")
		}
		value.lod_zoom_tolerance = options.lod_zoom_tolerance
	}
	if .LOD_ZOOM_SHIFT in fields {
		if !support.is_finite(options.lod_zoom_shift) {
			return {}, error_invalid_argument("lod_zoom_shift must be finite")
		}
		value.lod_zoom_shift = options.lod_zoom_shift
	}
	return value, nil
}

@(private)
pitch_limit :: proc(limit: mln_pitch_limit) -> (value: mln_engine.Pitch_Limit, err: Error) {
	// Each arm reads the member that `kind` selects.
	#partial switch limit.kind {
	case .FIXED:
		pitch := limit.data.fixed
		if !support.is_finite(pitch) {
			return {}, error_invalid_argument("max_pitch must be finite")
		}
		value = pitch
	case .CURVE:
		curve_data := limit.data.curve
		for v in ([4]f64{curve_data.low_zoom, curve_data.high_zoom, curve_data.low_pitch, curve_data.high_pitch}) {
			if !support.is_finite(v) {
				return {}, error_invalid_argument("max_pitch curve values must be finite")
			}
		}
		if curve_data.low_zoom >= curve_data.high_zoom {
			return {}, error_invalid_argument("max_pitch curve low_zoom must be less than high_zoom")
		}
		if curve_data.low_pitch > curve_data.high_pitch {
			return {}, error_invalid_argument("max_pitch curve low_pitch must be at most high_pitch")
		}
		curve := unit_bezier(curve_data.curve, "max_pitch.curve") or_return
		value = mln_engine.Pitch_Limit_Curve {
			low_zoom   = curve_data.low_zoom,
			high_zoom  = curve_data.high_zoom,
			low_pitch  = curve_data.low_pitch,
			high_pitch = curve_data.high_pitch,
			curve      = curve,
		}
	case:
		return {}, error_invalid_argumentf("max_pitch kind %d is invalid", u32(limit.kind))
	}
	return value, nil
}

@(private, require_results)
from_pitch_limit :: proc(limit: mln_engine.Pitch_Limit) -> mln_pitch_limit {
	switch limit in limit {
	case f64:
		return {kind = .FIXED, data = {fixed = limit}}
	case mln_engine.Pitch_Limit_Curve:
		curve := limit.curve
		points := curve.control_points
		return {
			kind = .CURVE,
			data = {
				curve = {
					low_zoom = limit.low_zoom,
					high_zoom = limit.high_zoom,
					low_pitch = limit.low_pitch,
					high_pitch = limit.high_pitch,
					curve = {x1 = points[0], y1 = points[1], x2 = points[2], y2 = points[3]},
				},
			},
		}
	}
	return {}
}

@(private)
bearing_limit :: proc(limit: mln_bearing_limit) -> (value: mln_engine.Bearing_Limit, err: Error) {
	// Each arm reads the member that `kind` selects.
	#partial switch limit.kind {
	case .FREE:
		value = mln_engine.Bearing_Limit_Free{}
	case .LOCKED:
		bearing := limit.data.locked
		if !support.is_finite(bearing) {
			return {}, error_invalid_argument("bearing_limit must be finite")
		}
		value = mln_engine.Bearing_Limit_Locked {
			bearing = bearing,
		}
	case .LOCKED_BELOW:
		locked := limit.data.locked_below
		if !support.is_finite(locked.min_zoom) || !support.is_finite(locked.bearing) {
			return {}, error_invalid_argument("bearing_limit values must be finite")
		}
		value = mln_engine.Bearing_Limit_Locked_Below {
			min_zoom = locked.min_zoom,
			bearing  = locked.bearing,
		}
	case:
		return {}, error_invalid_argumentf("bearing_limit kind %d is invalid", u32(limit.kind))
	}
	return value, nil
}

@(private, require_results)
from_bearing_limit :: proc(limit: mln_engine.Bearing_Limit) -> mln_bearing_limit {
	switch limit in limit {
	case mln_engine.Bearing_Limit_Free:
		return {kind = .FREE}
	case mln_engine.Bearing_Limit_Locked:
		return {kind = .LOCKED, data = {locked = limit.bearing}}
	case mln_engine.Bearing_Limit_Locked_Below:
		return {kind = .LOCKED_BELOW, data = {locked_below = {min_zoom = limit.min_zoom, bearing = limit.bearing}}}
	}
	return {}
}

@(private, require_results)
from_constrain_mode :: proc(mode: mln_engine.Constrain_Mode) -> mln_constrain_mode {
	switch mode {
	case .None:
		return .NONE
	case .Height_Only:
		return .HEIGHT_ONLY
	case .Width_And_Height:
		return .WIDTH_AND_HEIGHT
	case .Screen:
		return .SCREEN
	}
	return {}
}

@(private, require_results)
from_globe_pan_mode :: proc(mode: mln_engine.Globe_Pan_Mode) -> mln_globe_pan_mode {
	return .TRACKBALL if mode == .Trackball else .TURNTABLE
}

@(private = "file")
axis_elasticity :: proc(axis: mln_axis_elasticity, name: string) -> (value: mln_engine.Axis_Elasticity, err: Error) {
	if !support.is_finite(axis.max_overscroll) || axis.max_overscroll < 0.0 {
		return {}, error_invalid_argumentf("%s.max_overscroll must be finite and non-negative", name)
	}
	if !support.is_finite(axis.resistance) || axis.resistance < 0.0 || axis.resistance > 1.0 {
		return {}, error_invalid_argumentf("%s.resistance must be finite and in [0, 1]", name)
	}
	if !support.is_finite(axis.damping_ratio) || axis.damping_ratio < 0.0 {
		return {}, error_invalid_argumentf("%s.damping_ratio must be finite and non-negative", name)
	}
	if axis.max_overscroll > 0.0 {
		if axis.resistance == 0.0 {
			return {}, error_invalid_argumentf("%s.resistance must be positive when max_overscroll is positive", name)
		}
		if axis.response_ms == 0 || axis.damping_ratio == 0.0 {
			return {}, error_invalid_argumentf("%s response_ms and damping_ratio must be positive when max_overscroll is positive", name)
		}
	}
	// A response past `max(time.Duration)`, 292 years, is that maximum.
	response := max(time.Duration)
	if axis.response_ms <= u64(max(time.Duration) / time.Millisecond) {
		response = time.Duration(axis.response_ms) * time.Millisecond
	}
	return mln_engine.Axis_Elasticity {
			max_overscroll = axis.max_overscroll,
			resistance = axis.resistance,
			response = response,
			damping_ratio = axis.damping_ratio,
		},
		nil
}

@(private)
camera_elasticity :: proc(elasticity: mln_camera_elasticity) -> (value: mln_engine.Camera_Elasticity, err: Error) {
	value.zoom = axis_elasticity(elasticity.zoom, "elasticity.zoom") or_return
	value.pitch = axis_elasticity(elasticity.pitch, "elasticity.pitch") or_return
	value.bearing = axis_elasticity(elasticity.bearing, "elasticity.bearing") or_return
	value.pan = axis_elasticity(elasticity.pan, "elasticity.pan") or_return
	return value, nil
}

@(private = "file", require_results)
from_axis_elasticity :: proc(axis: mln_engine.Axis_Elasticity) -> mln_axis_elasticity {
	return mln_axis_elasticity {
		max_overscroll = axis.max_overscroll,
		resistance = axis.resistance,
		response_ms = u64(axis.response / time.Millisecond),
		damping_ratio = axis.damping_ratio,
	}
}

@(private, require_results)
from_camera_elasticity :: proc(elasticity: mln_engine.Camera_Elasticity) -> mln_camera_elasticity {
	return mln_camera_elasticity {
		zoom = from_axis_elasticity(elasticity.zoom),
		pitch = from_axis_elasticity(elasticity.pitch),
		bearing = from_axis_elasticity(elasticity.bearing),
		pan = from_axis_elasticity(elasticity.pan),
	}
}

@(private = "file")
axis_detent :: proc(d: mln_axis_detent, axis: string) -> (value: mln_engine.Detent, err: Error) {
	snap_duration := duration_ms(d.snap_duration_ms, fmt.tprintf("detents.%s.snap_duration_ms", axis)) or_return
	detent := mln_engine.Detent {
		spacing        = d.spacing,
		offset         = d.offset,
		width          = d.width,
		strength       = d.strength,
		snap_tolerance = d.snap_tolerance,
		snap_duration  = snap_duration,
	}
	if error := mln_engine.detent_validate(&detent); error != nil {
		return {}, error_invalid_argumentf("detents.%s: %s", axis, error.message)
	}
	return detent, nil
}

@(private = "file")
camera_detents :: proc(d: mln_camera_detents) -> (value: mln_engine.Camera_Detents, err: Error) {
	value.zoom = axis_detent(d.zoom, "zoom") or_return
	value.bearing = axis_detent(d.bearing, "bearing") or_return
	value.pitch = axis_detent(d.pitch, "pitch") or_return
	return value, nil
}

@(private, require_results)
from_camera_detents :: proc(d: mln_engine.Camera_Detents) -> mln_camera_detents {
	axis :: proc(detent: mln_engine.Detent) -> mln_axis_detent {
		return mln_axis_detent {
			spacing = detent.spacing,
			offset = detent.offset,
			width = detent.width,
			strength = detent.strength,
			snap_tolerance = detent.snap_tolerance,
			snap_duration_ms = time.duration_seconds(detent.snap_duration) * 1000.0,
		}
	}
	return mln_camera_detents{zoom = axis(d.zoom), bearing = axis(d.bearing), pitch = axis(d.pitch)}
}

#assert(mln_engine.MAX_AXIS_NOTCHES == MLN_CAMERA_AXIS_NOTCH_CAPACITY)

// Each count of `n` and the entries it names must be initialized.
//
// Returns memory from `allocator`; free it with
// `mln_engine.camera_notches_destroy`.
@(private)
camera_notches :: proc(
	n: ^mln_camera_notches,
	allocator := context.allocator,
) -> (
	value: mln_engine.Camera_Notches,
	err: Error,
) {
	axis :: proc(
		a: ^mln_axis_notches,
		allocator: runtime.Allocator,
	) -> (
		notches: [dynamic]mln_engine.Notch,
		err: Error,
	) {
		// Only the initialized prefix is read, after checking its length.
		count := a.notch_count
		if count > mln_engine.MAX_AXIS_NOTCHES {
			return nil, error_invalid_argument("too many notches on a camera axis")
		}
		notches = make([dynamic]mln_engine.Notch, 0, int(count), allocator)
		for &notch in a.notches[:count] {
			append(&notches, mln_engine.Notch{spacing = notch.spacing, offset = notch.offset, kind = notch.kind})
		}
		return notches, nil
	}
	notches: mln_engine.Camera_Notches
	defer if err != nil {
		mln_engine.camera_notches_destroy(&notches)
	}
	notches.zoom = axis(&n.zoom, allocator) or_return
	notches.bearing = axis(&n.bearing, allocator) or_return
	notches.pitch = axis(&n.pitch, allocator) or_return
	error_from_error(mln_engine.camera_notches_validate(&notches)) or_return
	return notches, nil
}

@(private, require_results)
from_camera_notches :: proc(n: ^mln_engine.Camera_Notches) -> mln_camera_notches {
	axis :: proc(grids: []mln_engine.Notch) -> mln_axis_notches {
		result := mln_axis_notches {
			notch_count = uint(len(grids)),
		}
		for grid, i in grids[:min(len(grids), len(result.notches))] {
			result.notches[i] = {
				spacing = grid.spacing,
				offset  = grid.offset,
				kind    = grid.kind,
			}
		}
		return result
	}
	return mln_camera_notches{zoom = axis(n.zoom[:]), bearing = axis(n.bearing[:]), pitch = axis(n.pitch[:])}
}

// The result is nil when the axis doesn't glide.
//
// `m` points to a readable `mln_axis_momentum` whose `model` is initialized.
// When `model` is not `MLN_MOMENTUM_MODEL_NONE`, the active variant of `data`
// and `min_speed`, `max_speed`, and `max_distance` must also be initialized.
@(private = "file")
axis_momentum :: proc(m: ^mln_axis_momentum, axis: string) -> (value: Maybe(mln_engine.Momentum_Decay), err: Error) {
	// `model` is always initialized; the other members are read only when it
	// selects an active decay, and of `data` the variant that it selects.
	model: mln_engine.Momentum_Decay_Model
	#partial switch m.model {
	case .NONE:
		return nil, nil
	case .FRICTION:
		f := &m.data.friction
		half_life := positive_duration_ms(f.half_life_ms, fmt.tprintf("momentum.%s.half_life_ms", axis)) or_return
		model = mln_engine.Momentum_Decay_Model_Friction {
			half_life  = half_life,
			stop_speed = f.stop_speed,
		}
	case .CURVE:
		c_ := &m.data.curve
		duration := positive_duration_ms(c_.duration_ms, fmt.tprintf("momentum.%s.duration_ms", axis)) or_return
		easing := mln_engine.Momentum_Easing {
			x1 = c_.easing.x1,
			y1 = c_.easing.y1,
			x2 = c_.easing.x2,
			y2 = c_.easing.y2,
		}
		model = mln_engine.Momentum_Decay_Model_Curve {
			reference_speed = c_.reference_speed,
			duration        = duration,
			exponent        = c_.duration_exponent,
			easing          = easing,
		}
	case:
		return nil, error_invalid_argumentf("momentum.%s has invalid model %d", axis, u32(m.model))
	}
	decay := mln_engine.Momentum_Decay {
		model        = model,
		min_speed    = m.min_speed,
		max_speed    = m.max_speed,
		max_distance = m.max_distance,
	}
	if error := mln_engine.momentum_decay_validate(&decay); error != nil {
		return nil, error_invalid_argumentf("momentum.%s: %s", axis, error.message)
	}
	return decay, nil
}

// Each axis of `m` satisfies `axis_momentum`'s contract.
@(private = "file")
camera_momentum :: proc(m: ^mln_camera_momentum) -> (value: mln_engine.Camera_Momentum, err: Error) {
	value.pan = axis_momentum(&m.pan, "pan") or_return
	value.zoom = axis_momentum(&m.zoom, "zoom") or_return
	value.bearing = axis_momentum(&m.bearing, "bearing") or_return
	value.pitch = axis_momentum(&m.pitch, "pitch") or_return
	return value, nil
}

@(private, require_results)
from_camera_momentum :: proc(m: ^mln_engine.Camera_Momentum) -> mln_camera_momentum {
	axis :: proc(decay: Maybe(mln_engine.Momentum_Decay)) -> mln_axis_momentum {
		decay, ok := decay.?
		if !ok {
			return mln_axis_momentum{model = .NONE}
		}
		result := mln_axis_momentum {
			min_speed    = decay.min_speed,
			max_speed    = decay.max_speed,
			max_distance = decay.max_distance,
		}
		switch model in decay.model {
		case mln_engine.Momentum_Decay_Model_Friction:
			result.model = .FRICTION
			result.data.friction = {
				half_life_ms = time.duration_seconds(model.half_life) * 1000.0,
				stop_speed   = model.stop_speed,
			}
		case mln_engine.Momentum_Decay_Model_Curve:
			easing := model.easing
			result.model = .CURVE
			result.data.curve = {
				reference_speed = model.reference_speed,
				duration_ms = time.duration_seconds(model.duration) * 1000.0,
				duration_exponent = model.exponent,
				easing = {x1 = easing.x1, y1 = easing.y1, x2 = easing.x2, y2 = easing.y2},
			}
		}
		return result
	}
	return mln_camera_momentum {
		pan = axis(m.pan),
		zoom = axis(m.zoom),
		bearing = axis(m.bearing),
		pitch = axis(m.pitch),
	}
}

// The camera settings of a caller's map options.
//
// As `viewport_options`. Returns memory from `allocator`; free it with
// `mln_engine.camera_settings_options_destroy`.
@(private)
camera_settings_options :: proc(
	fields: mln_map_option_fields,
	options: ^mln_map_options,
	allocator := context.allocator,
) -> (
	value: mln_engine.Camera_Settings_Options,
	err: Error,
) {
	// Each member is read only when its bit is set. `notches` and `momentum` are
	// parsed directly by pointer so inactive entries and fields are never read.
	if .BOUNDS in fields && .UNBOUNDED in fields {
		return {}, error_invalid_argument("MLN_MAP_OPTION_BOUNDS and MLN_MAP_OPTION_UNBOUNDED are mutually exclusive")
	}
	settings: mln_engine.Camera_Settings_Options
	defer if err != nil {
		mln_engine.camera_settings_options_destroy(&settings)
	}
	if .BOUNDS in fields {
		settings.bounds = lat_lng_bounds(options.bounds) or_return
	}
	if .UNBOUNDED in fields {
		settings.bounds = mln_style.LAT_LNG_BOUNDS_INFINITE
	}
	if .CONSTRAIN_MODE in fields {
		#partial switch options.constrain_mode {
		case .NONE:
			settings.constrain_mode = .None
		case .HEIGHT_ONLY:
			settings.constrain_mode = .Height_Only
		case .WIDTH_AND_HEIGHT:
			settings.constrain_mode = .Width_And_Height
		case .SCREEN:
			settings.constrain_mode = .Screen
		case:
			return {}, error_invalid_argument("constrain_mode is invalid")
		}
	}
	if .GLOBE_PAN_MODE in fields {
		#partial switch options.globe_pan_mode {
		case .TURNTABLE:
			settings.globe_pan_mode = .Turntable
		case .TRACKBALL:
			settings.globe_pan_mode = .Trackball
		case:
			return {}, error_invalid_argument("globe_pan_mode is invalid")
		}
	}
	settings.min_zoom = options.min_zoom if .MIN_ZOOM in fields else nil
	settings.max_zoom = options.max_zoom if .MAX_ZOOM in fields else nil
	settings.min_pitch = options.min_pitch if .MIN_PITCH in fields else nil
	for bound in ([3]Maybe(f64){settings.min_zoom, settings.max_zoom, settings.min_pitch}) {
		if number, set := bound.?; set && !support.is_finite(number) {
			return {}, error_invalid_argument("bound numeric fields must be finite")
		}
	}
	if .MAX_PITCH in fields {
		settings.max_pitch = pitch_limit(options.max_pitch) or_return
	}
	if .BEARING_LIMIT in fields {
		settings.bearing = bearing_limit(options.bearing_limit) or_return
	}
	if .ELASTICITY in fields {
		settings.elasticity = camera_elasticity(options.elasticity) or_return
	}
	if .DETENTS in fields {
		settings.detents = camera_detents(options.detents) or_return
	}
	if .NOTCHES in fields {
		settings.notches = camera_notches(&options.notches, allocator) or_return
	}
	if .MOMENTUM in fields {
		settings.momentum = camera_momentum(&options.momentum) or_return
	}
	if .BOUNDS_ANIMATION in fields {
		handler := &options.bounds_animation.end_handler
		if handler.callback != nil || handler.release_user_data != nil {
			return {}, error_invalid_argument("bounds_animation does not support end_handler")
		}
		// It has no handler to free.
		parsed := animation_make(&options.bounds_animation, allocator) or_return
		settings.animation = parsed.options
	}
	lowest_zoom, has_min_zoom := settings.min_zoom.?
	highest_zoom, has_max_zoom := settings.max_zoom.?
	if has_min_zoom && has_max_zoom && lowest_zoom > highest_zoom {
		return {}, error_invalid_argument("min_zoom must be less than or equal to max_zoom")
	}
	lowest_pitch, has_min_pitch := settings.min_pitch.?
	highest_pitch, has_max_pitch := settings.max_pitch.?
	if has_min_pitch && has_max_pitch && lowest_pitch > mln_engine.pitch_limit_max(highest_pitch) {
		return {}, error_invalid_argument("min_pitch must be less than or equal to max_pitch")
	}
	return settings, nil
}

// Camera commands

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_update_camera :: proc(map_: mln_map, update: ^mln_camera_update, completion: ^mln_completion) -> Error {
	raw := read_struct(update, "camera update must have a valid size") or_return
	mode, known := update_mode(raw.mode)
	if !known {
		return error_invalid_argument("camera update mode is invalid")
	}
	// The update versions the camera that it holds.
	camera := camera_options(&raw.camera) or_return
	animation := animation_make(&raw.animation) or_return
	defer animation_destroy(&animation)
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	camera_update := mln_engine.Camera_Update {
		mode      = mode,
		camera    = camera,
		animation = animation.options,
		phase     = .None,
	}
	claim, on_end := end_claim_make(take_handler(&animation.handler))
	sent := mln_runtime.map_update_camera_then(&object.map_, camera_update, on_end, reply)
	return error_from_error(end_claim_finish(claim, sent))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_apply_camera_delta :: proc(map_: mln_map, delta: ^mln_camera_delta, completion: ^mln_completion) -> Error {
	raw := read_struct(delta, "camera delta must have a valid size") or_return
	fields := check_fields(raw.fields, KNOWN_CAMERA_DELTA_FIELDS, "mln_camera_delta.fields") or_return
	camera_delta: mln_engine.Camera_Delta
	if .OFFSET in fields {
		camera_delta.offset = screen_point(raw.offset) or_return
	}
	animation := animation_make(&raw.animation) or_return
	defer animation_destroy(&animation)
	camera_delta.scale = raw.scale if .SCALE in fields else nil
	camera_delta.bearing = raw.bearing if .BEARING in fields else nil
	camera_delta.pitch = raw.pitch if .PITCH in fields else nil
	if .ANCHOR in fields {
		camera_delta.anchor = mln_engine.Screen_Coordinate{raw.anchor.x, raw.anchor.y}
	}
	camera_delta.animation = animation.options
	camera_delta.phase = .None
	if error := mln_engine.camera_delta_validate(&camera_delta); error != .None {
		b := strings.builder_make(context.temp_allocator)
		mln_engine.camera_error_format(&b, error)
		return error_invalid_argument(strings.to_string(b))
	}
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	claim, on_end := end_claim_make(take_handler(&animation.handler))
	sent := mln_runtime.map_apply_camera_delta_then(&object.map_, camera_delta, on_end, reply)
	return error_from_error(end_claim_finish(claim, sent))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_cancel_camera_transitions :: proc(map_: mln_map, transition_id: ^u64, completion: ^mln_completion) -> Error {
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	if transition_id != nil {
		return error_from_error(mln_runtime.map_cancel_camera_transitions_with_id(&object.map_, transition_id^, reply))
	}
	return error_from_error(mln_runtime.map_cancel_camera_transitions(&object.map_, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_get_camera :: proc(map_: mln_map, completion: ^mln_completion) -> Error {
	object, reply := query_begin(
		mln_runtime.Camera_Query,
		map_,
		completion,
		proc(queried: mln_runtime.Camera_Query) -> Completion_Value {
			result := mln_camera_query_result {
				generation = queried.generation,
				camera     = from_camera(queried.camera),
			}
			return plain_completion_value(result)
		},
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_camera(&object.map_, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_lat_lng_bounds_for_camera :: proc(
	map_: mln_map,
	camera: ^mln_camera_options,
	completion: ^mln_completion,
) -> Error {
	options := read_camera_options(camera) or_return
	object, reply := query_begin(
		mln_style.Lat_Lng_Bounds,
		map_,
		completion,
		proc(bounds: mln_style.Lat_Lng_Bounds) -> Completion_Value {
			return plain_completion_value(from_lat_lng_bounds(bounds))
		},
	) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_lat_lng_bounds_for_camera(&object.map_, options, reply))
}

// Fits

// The members of fit options, whose size the struct that holds them
// versions.
@(private)
fit_fields :: proc(fit: ^mln_camera_fit_options) -> (value: mln_engine.Camera_Fit_Options, err: Error) {
	fields := check_fields(fit.fields, KNOWN_CAMERA_FIT_OPTION_FIELDS, "mln_camera_fit_options.fields") or_return
	if .MARGIN in fields {
		value.margin = edge_insets(fit.margin, "margin") or_return
	}
	if .FOCUS in fields {
		value.focus = focus(fit.focus, "camera fit") or_return
	}
	if .CENTER in fields {
		value.center = lat_lng(fit.center) or_return
	}
	value.bearing = fit.bearing if .BEARING in fields else nil
	value.pitch = fit.pitch if .PITCH in fields else nil
	value.max_zoom = fit.max_zoom if .MAX_ZOOM in fields else nil
	for member in ([3]Maybe(f64){value.bearing, value.pitch, value.max_zoom}) {
		if number, set := member.?; set && !support.is_finite(number) {
			return {}, error_invalid_argument("camera fit bearing, pitch and max_zoom must be finite")
		}
	}
	return value, nil
}

// A caller's fit options, which may be null for the defaults.
//
// The pointer is as `read_sized` takes it.
@(private = "file")
fit_options :: proc(options: ^mln_camera_fit_options) -> (value: mln_engine.Camera_Fit_Options, err: Error) {
	if options == nil {
		return {}, nil
	}
	fit := read_sized(options) or_return
	return fit_fields(&fit)
}

// The area of a caller's `mln_camera_fit_area`.
//
// `area` is null or points to a readable area of the size it declares, whose
// member for its kind is initialized and whose pointers are valid.
//
// Returns memory from `allocator`; free it with
// `mln_engine.camera_fit_area_destroy`.
@(private)
fit_area :: proc(
	area: ^mln_camera_fit_area,
	allocator := context.allocator,
) -> (
	value: mln_engine.Camera_Fit_Area,
	err: Error,
) {
	area := read_struct(area, "camera fit area must have a valid size") or_return
	// Each arm reads the member that `kind` names.
	#partial switch area.kind {
	case .BOUNDS:
		value = lat_lng_bounds(area.data.bounds) or_return
	case .COORDINATES:
		coordinates := area.data.coordinates
		if coordinates.coordinate_count == 0 {
			return {}, error_invalid_argument("coordinate_count must be greater than 0")
		}
		value = lat_lngs(coordinates.coordinates, coordinates.coordinate_count, allocator) or_return
	case .GEOMETRY_JSON:
		json_ := buffer_text(area.data.geometry_json, "geometry") or_return
		geometry := geo_geometry(json_, "geometry", allocator) or_return
		empty := true
		mln_style.for_each_point(&geometry, proc(point: ^[2]f64, empty: ^bool) {empty^ = false}, &empty)
		if empty {
			geo_types.geometry_destroy(&geometry)
			return {}, error_invalid_argument("geometry must contain at least one coordinate")
		}
		value = mln_engine.Camera_Fit_Area_Geometry{geometry}
	case:
		return {}, error_invalid_argumentf("camera fit area kind %d is invalid", u32(area.kind))
	}
	return value, nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_camera_for_area :: proc(
	map_: mln_map,
	area: ^mln_camera_fit_area,
	options: ^mln_camera_fit_options,
	completion: ^mln_completion,
) -> Error {
	area := fit_area(area) or_return
	defer mln_engine.camera_fit_area_destroy(&area)
	options := fit_options(options) or_return
	object, reply := query_begin(
		mln_engine.Camera_Options,
		map_,
		completion,
		proc(camera: mln_engine.Camera_Options) -> Completion_Value {
			camera := camera
			return plain_completion_value(from_camera_options(&camera))
		},
	) or_return
	defer support.arc_release(object)
	taken := area
	area = {}
	return error_from_error(mln_runtime.map_camera_for(&object.map_, taken, options, reply))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_fit_camera :: proc(
	map_: mln_map,
	area: ^mln_camera_fit_area,
	update: ^mln_camera_fit_update,
	completion: ^mln_completion,
) -> Error {
	area := fit_area(area) or_return
	defer mln_engine.camera_fit_area_destroy(&area)
	raw := read_struct(update, "camera fit update must have a valid size") or_return
	mode, known := update_mode(raw.mode)
	if !known {
		return error_invalid_argument("camera fit update mode is invalid")
	}
	// The update versions the fit options that it holds.
	fit := fit_fields(&raw.fit) or_return
	animation := animation_make(&raw.animation) or_return
	defer animation_destroy(&animation)
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	fit_update := mln_engine.Camera_Fit_Update {
		mode      = mode,
		fit       = fit,
		animation = animation.options,
	}
	claim, on_end := end_claim_make(take_handler(&animation.handler))
	taken := area
	area = {}
	sent := mln_runtime.map_fit_camera_then(&object.map_, taken, &fit_update, on_end, reply)
	return error_from_error(end_claim_finish(claim, sent))
}

// Limits and placement

@(private = "file")
free_camera_options :: proc(options: ^mln_free_camera_options) -> (value: mln_engine.Free_Camera_Options, err: Error) {
	fields := check_fields(options.fields, KNOWN_FREE_CAMERA_OPTION_FIELDS, "mln_free_camera_options.fields") or_return
	if .POSITION in fields {
		position := options.position
		place := [3]f64{position.x, position.y, position.z}
		if !glam.d_vec3_is_finite(place) {
			return {}, error_invalid_argument("free camera position values must be finite")
		}
		value.position = place
	}
	if .ORIENTATION in fields {
		orientation := options.orientation
		rotation := glam.d_quat_from_xyzw(orientation.x, orientation.y, orientation.z, orientation.w)
		if !glam.d_quat_is_finite(rotation) {
			return {}, error_invalid_argument("free camera orientation values must be finite")
		}
		if glam.d_quat_length_squared(rotation) == 0.0 {
			return {}, error_invalid_argument("free camera orientation must not be zero length")
		}
		value.orientation = rotation
	}
	return value, nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_map_set_free_camera_options :: proc(
	map_: mln_map,
	options: ^mln_free_camera_options,
	completion: ^mln_completion,
) -> Error {
	raw := read_sized(options) or_return
	checked := free_camera_options(&raw) or_return
	object, reply := command_begin(map_, completion) or_return
	defer support.arc_release(object)
	return error_from_error(mln_runtime.map_set_free_camera_options(&object.map_, checked, reply))
}
