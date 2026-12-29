package mln_ffi_c

import "core:container/queue"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import "mln:support"

// `gesture.h`: a gesture recognizer that moves a map's camera.
//
// Each recognizer is a `mln_engine.Gesture_Recognizer` with the runtime
// map it moves, behind a lock: calls run on the caller's thread, and the
// camera moves they make go to the map as commands.

// A recognizer, the map it moves, and the events that a call couldn't fit
// in its result, which the next one reports first.
//
// Always behind a reference. Crosses threads.
@(private)
Recognizer :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	gestures:  mln_engine.Gesture_Recognizer(mln_runtime.Map), // guarded by mutex. Owned.
	events:    queue.Queue(mln_engine.Gesture_Event), // guarded by mutex. Owned.
}

@(private = "file")
recognizer_destroy :: proc(self: ^Recognizer) {
	mln_engine.gesture_recognizer_destroy(&self.gestures)
	queue.destroy(&self.events)
}

@(private)
recognizers := Handle_Table(Recognizer) {
	kind = .Gesture_Recognizer,
}

// Options

@(private = "file")
anchor :: proc(value: mln_gesture_anchor, name: string) -> (result: mln_engine.Gesture_Anchor, err: Error) {
	checked := enum_value(value, .FOCAL_POINT, .CAMERA_CENTER, name) or_return
	return .Camera_Center if checked == .CAMERA_CENTER else .Focal_Point, nil
}

// What the options' check found, as this package's error. nil maps to nil.
@(private = "file", require_results)
invalid_options :: proc(err: mln_engine.Invalid_Gesture_Options) -> Error {
	if err == nil {
		return nil
	}
	b := strings.builder_make(context.temp_allocator)
	mln_engine.invalid_gesture_options_format(&b, err)
	return error_invalid_argument(strings.to_string(b))
}

// `options` over the defaults, or the defaults when `options` is null, as a
// new recognizer takes them.
//
// `options` is null, or points to a readable `mln_gesture_options` of the
// size it declares whose masks and mask-selected members are
// initialized.
@(private = "file")
over_defaults :: proc(options: ^mln_gesture_options) -> (value: mln_engine.Gesture_Options, err: Error) {
	defaults := mln_engine.GESTURE_OPTIONS_DEFAULT
	if options == nil {
		return defaults, nil
	}
	raw := read_sized(options) or_return
	return gesture_options(&raw, &defaults)
}

// `options` over `current`, checked.
//
// `options` points to a readable `mln_gesture_options` whose sub-struct
// `fields` masks and each mask-selected member are initialized.
@(private = "file")
gesture_options :: proc(
	options: ^mln_gesture_options,
	current: ^mln_engine.Gesture_Options,
) -> (
	value: mln_engine.Gesture_Options,
	err: Error,
) {
	next := current^
	axes(&options.axes, &next.axes) or_return
	behavior(&options.gestures, &next.gestures) or_return
	metrics(&options.metrics, &next.metrics) or_return
	invalid_options(mln_engine.gesture_options_validate(&next)) or_return
	return next, nil
}

// `options` points to a readable `mln_gesture_axes` whose `fields` and every
// member selected by `fields` are initialized.
@(private = "file", require_results)
axes :: proc(options: ^mln_gesture_axes, next: ^mln_engine.Gesture_Axes) -> Error {
	fields := check_fields(options.fields, KNOWN_GESTURE_AXES_FIELDS, "mln_gesture_axes.fields") or_return
	if .PAN in fields {
		next.pan = options.pan
	}
	if .ZOOM in fields {
		next.zoom = options.zoom
	}
	if .BEARING in fields {
		next.bearing = options.bearing
	}
	if .PITCH in fields {
		next.pitch = options.pitch
	}
	return nil
}

// `options` points to a readable `mln_gesture_behavior_options` whose nested
// `fields` and mask-selected members are initialized.
@(private = "file", require_results)
behavior :: proc(options: ^mln_gesture_behavior_options, next: ^mln_engine.Gesture_Behavior) -> Error {
	drag(&options.drag, &next.drag) or_return
	pinch(&options.pinch, &next.pinch) or_return
	tap_drag(&options.tap_drag, &next.tap_drag) or_return
	tap_zoom(&options.double_tap, &next.double_tap, "double_tap") or_return
	tap_zoom(&options.two_finger_tap, &next.two_finger_tap, "two_finger_tap") or_return
	box_zoom(&options.box_zoom, &next.box_zoom) or_return
	deltas(&options.deltas, &next.deltas) or_return
	return nil
}

// `options` points to a readable `mln_gesture_drag_options` whose `fields` and
// mask-selected members are initialized.
@(private = "file", require_results)
drag :: proc(options: ^mln_gesture_drag_options, next: ^mln_engine.Drag_Options) -> Error {
	fields := check_fields(
		options.fields,
		KNOWN_GESTURE_DRAG_OPTION_FIELDS,
		"mln_gesture_drag_options.fields",
	) or_return
	if .PAN in fields {
		next.pan = options.pan
	}
	if .ROTATE_BEARING_PER_PX in fields {
		next.rotate_bearing_per_px = options.rotate_bearing_per_px
	}
	if .ROTATE_PITCH_PER_PX in fields {
		next.rotate_pitch_per_px = options.rotate_pitch_per_px
	}
	if .ROTATE_ANCHOR in fields {
		next.rotate_anchor = anchor(options.rotate_anchor, "drag.rotate_anchor") or_return
	}
	return nil
}

// `options` points to a readable `mln_gesture_pinch_options` whose `fields`
// and mask-selected members are initialized.
@(private = "file", require_results)
pinch :: proc(options: ^mln_gesture_pinch_options, next: ^mln_engine.Pinch_Options) -> Error {
	fields := check_fields(
		options.fields,
		KNOWN_GESTURE_PINCH_OPTION_FIELDS,
		"mln_gesture_pinch_options.fields",
	) or_return
	if .PAN in fields {
		next.pan = options.pan
	}
	if .ZOOM in fields {
		next.zoom = options.zoom
	}
	if .ROTATE in fields {
		next.rotate = options.rotate
	}
	if .PITCH in fields {
		next.pitch = options.pitch
	}
	if .ROTATE_DURING_ZOOM in fields {
		next.rotate_during_zoom = options.rotate_during_zoom
	}
	if .ZOOM_ANCHOR in fields {
		next.zoom_anchor = anchor(options.zoom_anchor, "pinch.zoom_anchor") or_return
	}
	if .ROTATE_ANCHOR in fields {
		next.rotate_anchor = anchor(options.rotate_anchor, "pinch.rotate_anchor") or_return
	}
	if .PITCH_PER_PX in fields {
		next.pitch_per_px = options.pitch_per_px
	}
	return nil
}

// `options` points to a readable `mln_gesture_tap_drag_options` whose `fields`
// and mask-selected members are initialized.
@(private = "file", require_results)
tap_drag :: proc(options: ^mln_gesture_tap_drag_options, next: ^mln_engine.Tap_Drag_Options) -> Error {
	fields := check_fields(
		options.fields,
		KNOWN_GESTURE_TAP_DRAG_OPTION_FIELDS,
		"mln_gesture_tap_drag_options.fields",
	) or_return
	if .ENABLED in fields {
		next.enabled = options.enabled
	}
	if .ZOOM_PER_PX in fields {
		next.zoom_per_px = options.zoom_per_px
	}
	if .ANCHOR in fields {
		next.anchor = anchor(options.anchor, "tap_drag.anchor") or_return
	}
	return nil
}

// `options` points to a readable `mln_gesture_tap_zoom_options` whose `fields`
// and mask-selected members are initialized.
@(private = "file", require_results)
tap_zoom :: proc(options: ^mln_gesture_tap_zoom_options, next: ^mln_engine.Tap_Zoom_Options, name: string) -> Error {
	fields := check_fields(
		options.fields,
		KNOWN_GESTURE_TAP_ZOOM_OPTION_FIELDS,
		"mln_gesture_tap_zoom_options.fields",
	) or_return
	if .ENABLED in fields {
		next.enabled = options.enabled
	}
	if .ZOOM_LEVELS in fields {
		next.zoom_levels = options.zoom_levels
	}
	if .ANCHOR in fields {
		next.anchor = anchor(options.anchor, fmt.tprintf("%s.anchor", name)) or_return
	}
	return nil
}

// `options` points to a readable `mln_gesture_box_zoom_options` whose `fields`
// and mask-selected members are initialized.
@(private = "file", require_results)
box_zoom :: proc(options: ^mln_gesture_box_zoom_options, next: ^mln_engine.Box_Zoom_Options) -> Error {
	fields := check_fields(
		options.fields,
		KNOWN_GESTURE_BOX_ZOOM_OPTION_FIELDS,
		"mln_gesture_box_zoom_options.fields",
	) or_return
	if .ENABLED in fields {
		next.enabled = options.enabled
	}
	if .DURATION_MS in fields {
		next.duration = duration_ms(options.duration_ms, "box_zoom.duration_ms") or_return
	}
	return nil
}

// `options` points to a readable `mln_gesture_delta_options` whose `fields`
// and mask-selected members are initialized.
@(private = "file", require_results)
deltas :: proc(options: ^mln_gesture_delta_options, next: ^mln_engine.Delta_Options) -> Error {
	fields := check_fields(
		options.fields,
		KNOWN_GESTURE_DELTA_OPTION_FIELDS,
		"mln_gesture_delta_options.fields",
	) or_return
	if .STEP_DURATION_MS in fields {
		next.step_duration = duration_ms(options.step_duration_ms, "deltas.step_duration_ms") or_return
	}
	if .MAX_STEP_ZOOM in fields {
		next.max_step_zoom = options.max_step_zoom
	}
	if .IDLE_MS in fields {
		next.idle = duration_ms(options.idle_ms, "deltas.idle_ms") or_return
	}
	return nil
}

// `options` points to a readable `mln_gesture_metrics` whose `fields` and
// mask-selected members are initialized.
@(private = "file", require_results)
metrics :: proc(options: ^mln_gesture_metrics, next: ^mln_engine.Gesture_Metrics) -> Error {
	fields := check_fields(options.fields, KNOWN_GESTURE_METRIC_FIELDS, "mln_gesture_metrics.fields") or_return
	if .TOUCH_SLOP in fields {
		next.touch_slop = options.touch_slop
	}
	if .POINTER_SLOP in fields {
		next.pointer_slop = options.pointer_slop
	}
	if .DOUBLE_TAP_SLOP in fields {
		next.double_tap_slop = options.double_tap_slop
	}
	if .DOUBLE_TAP_INTERVAL_MS in fields {
		next.double_tap_interval = duration_ms(
			options.double_tap_interval_ms,
			"metrics.double_tap_interval_ms",
		) or_return
	}
	if .LONG_PRESS_MS in fields {
		next.long_press = positive_duration_ms(options.long_press_ms, "metrics.long_press_ms") or_return
	}
	if .PINCH_ZOOM_THRESHOLD in fields {
		next.pinch_zoom_threshold = options.pinch_zoom_threshold
	}
	if .PINCH_ROTATE_THRESHOLD in fields {
		next.pinch_rotate_threshold = options.pinch_rotate_threshold
	}
	if .PINCH_PITCH_SLOP in fields {
		next.pinch_pitch_slop = options.pinch_pitch_slop
	}
	return nil
}

// Settings

@(private = "file", require_results)
milliseconds :: proc(duration: time.Duration) -> f64 {
	return time.duration_seconds(duration) * 1000.0
}

@(private = "file", require_results)
anchor_value :: proc(anchor_: mln_engine.Gesture_Anchor) -> mln_gesture_anchor {
	return .CAMERA_CENTER if anchor_ == .Camera_Center else .FOCAL_POINT
}

@(private = "file", require_results)
drag_settings :: proc(drag_: ^mln_engine.Drag_Options) -> mln_gesture_drag_settings {
	return mln_gesture_drag_settings {
		pan = drag_.pan,
		rotate_bearing_per_px = drag_.rotate_bearing_per_px,
		rotate_pitch_per_px = drag_.rotate_pitch_per_px,
		rotate_anchor = anchor_value(drag_.rotate_anchor),
	}
}

@(private = "file", require_results)
pinch_settings :: proc(pinch_: ^mln_engine.Pinch_Options) -> mln_gesture_pinch_settings {
	return mln_gesture_pinch_settings {
		pan = pinch_.pan,
		zoom = pinch_.zoom,
		rotate = pinch_.rotate,
		pitch = pinch_.pitch,
		rotate_during_zoom = pinch_.rotate_during_zoom,
		zoom_anchor = anchor_value(pinch_.zoom_anchor),
		rotate_anchor = anchor_value(pinch_.rotate_anchor),
		pitch_per_px = pinch_.pitch_per_px,
	}
}

@(private = "file", require_results)
tap_zoom_settings :: proc(tap: ^mln_engine.Tap_Zoom_Options) -> mln_gesture_tap_zoom_settings {
	return mln_gesture_tap_zoom_settings {
		enabled = tap.enabled,
		zoom_levels = tap.zoom_levels,
		anchor = anchor_value(tap.anchor),
	}
}

@(private = "file", require_results)
behavior_settings :: proc(gestures: ^mln_engine.Gesture_Behavior) -> mln_gesture_behavior_settings {
	return mln_gesture_behavior_settings {
		drag = drag_settings(&gestures.drag),
		pinch = pinch_settings(&gestures.pinch),
		tap_drag = mln_gesture_tap_drag_settings {
			enabled = gestures.tap_drag.enabled,
			zoom_per_px = gestures.tap_drag.zoom_per_px,
			anchor = anchor_value(gestures.tap_drag.anchor),
		},
		double_tap = tap_zoom_settings(&gestures.double_tap),
		two_finger_tap = tap_zoom_settings(&gestures.two_finger_tap),
		box_zoom = mln_gesture_box_zoom_settings {
			enabled = gestures.box_zoom.enabled,
			duration_ms = milliseconds(gestures.box_zoom.duration),
		},
		deltas = mln_gesture_delta_settings {
			step_duration_ms = milliseconds(gestures.deltas.step_duration),
			max_step_zoom = gestures.deltas.max_step_zoom,
			idle_ms = milliseconds(gestures.deltas.idle),
		},
	}
}

@(private = "file", require_results)
metric_settings :: proc(metrics_: ^mln_engine.Gesture_Metrics) -> mln_gesture_metric_settings {
	return mln_gesture_metric_settings {
		touch_slop = metrics_.touch_slop,
		pointer_slop = metrics_.pointer_slop,
		double_tap_slop = metrics_.double_tap_slop,
		double_tap_interval_ms = milliseconds(metrics_.double_tap_interval),
		long_press_ms = milliseconds(metrics_.long_press),
		pinch_zoom_threshold = metrics_.pinch_zoom_threshold,
		pinch_rotate_threshold = metrics_.pinch_rotate_threshold,
		pinch_pitch_slop = metrics_.pinch_pitch_slop,
	}
}

// Every setting of `options`, as `mln_gesture_resolve_options()` reports
// them.
@(private = "file", require_results)
settings :: proc(options: ^mln_engine.Gesture_Options) -> mln_gesture_settings {
	return mln_gesture_settings {
		size = size_of(mln_gesture_settings),
		axes = mln_gesture_axes_settings {
			pan = options.axes.pan,
			zoom = options.axes.zoom,
			bearing = options.axes.bearing,
			pitch = options.axes.pitch,
		},
		gestures = behavior_settings(&options.gestures),
		metrics = metric_settings(&options.metrics),
	}
}

// Inputs and results

@(private)
pointer_flags :: proc(bits_: mln_gesture_pointer_flags) -> (value: mln_engine.Pointer_Flags, err: Error) {
	fields := check_fields(bits_, KNOWN_GESTURE_POINTER_FLAGS, "mln_gesture_pointer_flags") or_return
	return mln_engine.Pointer_Flags {
			allow_pinch = .ALLOW_PINCH in fields,
			allow_tap_drag = .ALLOW_TAP_DRAG in fields,
			zoom_out = .ZOOM_OUT in fields,
		},
		nil
}

@(private)
modes :: proc(bits_: mln_gesture_modes) -> (value: mln_engine.Modes, err: Error) {
	fields := check_fields(bits_, KNOWN_GESTURE_MODES, "mln_gesture_modes") or_return
	return mln_engine.Modes {
			rotate = .ROTATE in fields,
			box_zoom = .BOX_ZOOM in fields,
			zoom_out = .ZOOM_OUT in fields,
		},
		nil
}

// `value`, or the error that names it when it isn't finite.
@(private)
finite :: proc(value: f64, name: string) -> (checked: f64, err: Error) {
	if !support.is_finite(value) {
		return 0, error_invalid_argumentf("%s must be finite", name)
	}
	return value, nil
}

@(private = "file")
drag_action :: proc(
	value: mln_gesture_drag_action,
	allow_defer: bool,
	name: string,
) -> (
	action: mln_engine.Drag_Action,
	err: Error,
) {
	last := mln_gesture_drag_action.DEFER if allow_defer else mln_gesture_drag_action.BOX_ZOOM
	#partial switch enum_value(value, .PAN, last, name) or_return {
	case .NONE:
		return .None, nil
	case .ROTATE:
		return .Rotate, nil
	case .BOX_ZOOM:
		return .Box_Zoom, nil
	case .DEFER:
		return .Defer, nil
	}
	return .Pan, nil
}

// The input that a caller's `mln_gesture_input` gives; `ok` is false for
// a tick.
//
// `input` points to a readable `mln_gesture_input` whose `type` and the
// active union member for that `type` are initialized.
@(private)
gesture_input :: proc(input: ^mln_gesture_input) -> (value: mln_engine.Input, ok: bool, err: Error) {
	// Each case reads only the active member that `type` names.
	data := &input.data
	#partial switch input.type {
	case .POINTER_DOWN:
		down := data.pointer_down
		pointer_kind: mln_engine.Pointer_Kind
		#partial switch down.kind {
		case .MOUSE:
			pointer_kind = .Mouse
		case .TOUCH:
			pointer_kind = .Touch
		case .PEN:
			pointer_kind = .Pen
		case:
			return {}, false, error_invalid_argumentf("pointer kind %d is invalid", u32(down.kind))
		}
		action := drag_action(down.drag_action, true, "drag_action") or_return
		value = mln_engine.Input_Pointer_Down {
			id          = down.id,
			kind        = pointer_kind,
			position    = screen_point(down.position) or_return,
			drag_action = action,
			flags       = pointer_flags(down.flags) or_return,
		}
	case .POINTER_MOVE:
		pointer := data.pointer_move
		value = mln_engine.Input_Pointer_Move {
			id       = pointer.id,
			position = screen_point(pointer.position) or_return,
		}
	case .POINTER_UP:
		pointer := data.pointer_up
		value = mln_engine.Input_Pointer_Up {
			id       = pointer.id,
			position = screen_point(pointer.position) or_return,
		}
	case .POINTER_CANCEL:
		value = mln_engine.Input_Pointer_Cancel {
			id = data.pointer_cancel.id,
		}
	case .MODES:
		value = modes(data.modes) or_return
	case .DELTA:
		// Without `has_anchor`, `anchor` may be uninitialized: read each
		// initialized member directly rather than copying the whole struct.
		delta := &data.delta
		anchor_: Maybe(mln_engine.Screen_Coordinate)
		if delta.has_anchor {
			anchor_ = screen_point(delta.anchor) or_return
		}
		value = mln_engine.Input_Delta {
			anchor   = anchor_,
			discrete = delta.discrete,
			pan      = screen_point(delta.pan) or_return,
			zoom     = finite(delta.zoom, "a delta's zoom") or_return,
			bearing  = finite(delta.bearing, "a delta's bearing") or_return,
			pitch    = finite(delta.pitch, "a delta's pitch") or_return,
		}
	case .DELTA_END:
		// Without `has_fling` or `has_anchor`, the inactive payload may be
		// uninitialized: read only the active members.
		end := &data.delta_end
		fling_: Maybe(mln_engine.Fling)
		if end.has_fling {
			fling := &end.fling
			anchor_: Maybe(mln_engine.Screen_Coordinate)
			if fling.has_anchor {
				anchor_ = screen_point(fling.anchor) or_return
			}
			fling_ = mln_engine.Fling {
				anchor  = anchor_,
				pan     = screen_point(fling.pan) or_return,
				zoom    = finite(fling.zoom, "a fling's zoom") or_return,
				bearing = finite(fling.bearing, "a fling's bearing") or_return,
				pitch   = finite(fling.pitch, "a fling's pitch") or_return,
			}
		}
		value = mln_engine.Input_Delta_End {
			fling = fling_,
		}
	case .DELTA_CANCEL:
		value = mln_engine.Input_Delta_Cancel{}
	case .DRAG_DECISION:
		decision := data.drag_decision
		action := drag_action(decision.drag_action, false, "drag_decision.drag_action") or_return
		value = mln_engine.Input_Drag_Decision {
			id          = decision.id,
			drag_action = action,
		}
	case .CONFIRM_TAP:
		value = mln_engine.Input_Confirm_Tap {
			id = data.confirm_tap.id,
		}
	case .TICK:
		return
	case:
		return {}, false, error_invalid_argumentf("gesture input type %d is invalid", u32(input.type))
	}
	return value, true, nil
}

@(private = "file", require_results)
gesture_event :: proc(event: mln_engine.Gesture_Event) -> mln_gesture_event {
	tap :: proc(id: u32, position: mln_engine.Screen_Coordinate) -> mln_gesture_tap {
		return mln_gesture_tap{id = id, position = from_screen_point(position)}
	}
	result: mln_gesture_event
	switch e in event {
	case mln_engine.Gesture_Event_Tap:
		result.type = .TAP
		result.data.tap = tap(e.id, e.position)
	case mln_engine.Gesture_Event_Single_Tap:
		result.type = .SINGLE_TAP
		result.data.single_tap = tap(e.id, e.position)
	case mln_engine.Gesture_Event_Long_Press:
		result.type = .LONG_PRESS
		result.data.long_press = tap(e.id, e.position)
	case mln_engine.Gesture_Event_Double_Tap:
		result.type = .DOUBLE_TAP
		result.data.double_tap = tap(e.id, e.position)
	case mln_engine.Gesture_Event_Two_Finger_Tap:
		result.type = .TWO_FINGER_TAP
		result.data.two_finger_tap = tap(0, e.position)
	case mln_engine.Gesture_Event_Drag_Pending:
		result.type = .DRAG_PENDING
		result.data.drag_pending = mln_gesture_drag_pending {
			id       = e.id,
			origin   = from_screen_point(e.origin),
			position = from_screen_point(e.position),
		}
	}
	return result
}

// What the call just made did, with as many of the events as fit. The caller
// holds the recognizer's lock.
@(private = "file")
recognizer_result :: proc(
	self: ^Recognizer,
	handled: bool,
	next_tick: Maybe(mln_engine.Next_Tick),
) -> mln_gesture_result {
	new_events := mln_engine.gesture_recognizer_take_events(&self.gestures)
	defer delete(new_events)
	for event in new_events {
		queue.push_back(&self.events, event)
	}
	// Zeros are a valid result: no events, no box.
	result: mln_gesture_result
	result.handled = handled
	if tick, ok := next_tick.?; ok {
		switch at in tick {
		case mln_engine.Next_Tick_Frame:
			result.next_tick, result.next_tick_ms = .FRAME, 0.0
		case f64:
			result.next_tick, result.next_tick_ms = .AT, at
		}
	} else {
		result.next_tick, result.next_tick_ms = .NONE, 0.0
	}
	if corners, drawn := mln_engine.gesture_recognizer_box_zoom(&self.gestures).?; drawn {
		result.box_zoom_active = true
		result.box_zoom = mln_screen_box {
			min = from_screen_point(corners[0]),
			max = from_screen_point(corners[1]),
		}
	}
	result.pointer_gesture_active = mln_engine.gesture_recognizer_pointer_gesture_active(&self.gestures)
	count := min(queue.len(self.events), MLN_GESTURE_RESULT_EVENT_CAPACITY)
	for &slot in result.events[:count] {
		slot = gesture_event(queue.pop_front(&self.events))
	}
	result.event_count = uint(count)
	return result
}

// Functions

// Each pointer is null or valid for the header's use of it.
@(private)
mln_gesture_recognizer_create :: proc(
	map_: mln_map,
	options: ^mln_gesture_options,
	out_recognizer: ^mln_gesture_recognizer,
) -> Error {
	out_handle(out_recognizer, "out_recognizer") or_return
	object := map_resolve(map_) or_return
	camera := mln_runtime.map_clone(&object.map_)
	support.arc_release(object)
	checked, options_err := over_defaults(options)
	if options_err != nil {
		mln_runtime.map_destroy(&camera)
		return options_err
	}
	allocator := support.process_allocator()
	gestures, invalid := mln_engine.gesture_recognizer_with_options(
		camera, // Takes it over, also when it fails.
		checked,
		mln_runtime.map_destroy,
		allocator,
	)
	invalid_options(invalid) or_return
	recognizer := Recognizer {
		gestures = gestures,
	}
	queue.init(&recognizer.events, allocator = allocator)
	handle := handle_table_insert(
		&recognizers,
		support.arc_create(recognizer, recognizer_destroy, allocator),
	) or_return
	out_recognizer^ = mln_gesture_recognizer(handle)
	return nil
}

// Disposes of `recognizer`, as `mln_handle_dispose()` does.
@(private, require_results)
gesture_dispose :: proc(recognizer: mln_gesture_recognizer) -> Error {
	retired := handle_table_retire(&recognizers, u64(recognizer)) or_return
	support.arc_release(retired)
	return nil
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_gesture_recognizer_set_options :: proc(
	recognizer: mln_gesture_recognizer,
	options: ^mln_gesture_options,
) -> Error {
	object := handle_table_get(&recognizers, u64(recognizer)) or_return
	defer support.arc_release(object)
	raw := read_sized(options) or_return
	sync.mutex_lock(&object.mutex)
	defer sync.mutex_unlock(&object.mutex)
	next := gesture_options(&raw, &object.gestures.options) or_return
	return invalid_options(mln_engine.gesture_recognizer_set_options(&object.gestures, next))
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_gesture_resolve_options :: proc(options: ^mln_gesture_options, out_settings: ^mln_gesture_settings) -> Error {
	resolved := over_defaults(options) or_return
	value := settings(&resolved)
	return write_sized(out_settings, &value)
}

// Each pointer is null or valid for the header's use of it.
@(private)
mln_gesture_recognizer_handle :: proc(
	recognizer: mln_gesture_recognizer,
	input: ^mln_gesture_input,
	time_ms: f64,
	out_result: ^mln_gesture_result,
) -> Error {
	object := handle_table_get(&recognizers, u64(recognizer)) or_return
	defer support.arc_release(object)
	check_out_size(out_result) or_return
	raw := read_sized(input) or_return
	value, has_input := gesture_input(&raw) or_return
	time_ := finite(time_ms, "time_ms") or_return
	sync.mutex_lock(&object.mutex)
	defer sync.mutex_unlock(&object.mutex)
	handled: bool
	next_tick: Maybe(mln_engine.Next_Tick)
	if has_input {
		handled = mln_engine.gesture_recognizer_handle(&object.gestures, value, time_)
		next_tick = mln_engine.gesture_recognizer_next_tick(&object.gestures)
	} else {
		next_tick = mln_engine.gesture_recognizer_tick(&object.gestures, time_)
	}
	result := recognizer_result(object, handled, next_tick)
	return write_sized(out_result, &result)
}
