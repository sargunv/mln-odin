#+test
#+private file
package mln_ffi_c

import "core:container/queue"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import "mln:support"
import "mln:support/testkit"

point :: proc(x, y: f64) -> mln_screen_point {
	return mln_screen_point{x = x, y = y}
}

gesture_test_input :: proc(kind: mln_gesture_input_type, data: mln_gesture_input_data) -> mln_gesture_input {
	return mln_gesture_input{size = size_of(mln_gesture_input), type = kind, data = data}
}

down :: proc(
	id: u32,
	x, y: f64,
	drag_action_: mln_gesture_drag_action,
	flags: mln_gesture_pointer_flags,
) -> mln_gesture_input {
	down_ := mln_gesture_pointer_down {
		id          = id,
		kind        = .MOUSE,
		position    = point(x, y),
		drag_action = drag_action_,
		flags       = flags,
	}
	return gesture_test_input(.POINTER_DOWN, {pointer_down = down_})
}

pointer :: proc(kind: mln_gesture_input_type, id: u32, x, y: f64) -> mln_gesture_input {
	pointer_ := mln_gesture_pointer {
		id       = id,
		position = point(x, y),
	}
	data: mln_gesture_input_data
	#partial switch kind {
	case .POINTER_MOVE:
		data.pointer_move = pointer_
	case .POINTER_UP:
		data.pointer_up = pointer_
	case:
		data.pointer_cancel = pointer_
	}
	return gesture_test_input(kind, data)
}

EMPTY_RESULT :: mln_gesture_result {
	size = size_of(mln_gesture_result),
}

// Handles `input` at `time_`; the call's status and result.
handle :: proc(
	recognizer: mln_gesture_recognizer,
	input: mln_gesture_input,
	time_: f64,
) -> (
	status_: mln_status,
	result: mln_gesture_result,
) {
	input := input
	result = EMPTY_RESULT
	status_ = _export_mln_gesture_recognizer_handle(recognizer, &input, time_, &result, nil)
	return status_, result
}

// The recognizer, or the message of the failure, in temp memory. `options` may
// be nil.
create_recognizer :: proc(
	map_: mln_map,
	options: ^mln_gesture_options,
) -> (
	recognizer: mln_gesture_recognizer,
	err: Maybe(string),
) {
	out := diagnostic(context.temp_allocator)
	status_ := _export_mln_gesture_recognizer_create(map_, options, &recognizer, out)
	return recognizer, nil if status_ == .OK else message(out)
}

// A recognizer of `map_` with `options`, whose creation must succeed.
created_recognizer :: proc(
	map_: mln_map,
	options: ^mln_gesture_options,
	loc := #caller_location,
) -> mln_gesture_recognizer {
	recognizer, err := create_recognizer(map_, options)
	if failure, failed_ := err.?; failed_ {
		fmt.panicf("mln_gesture_recognizer_create(): %s", failure, loc = loc)
	}
	return recognizer
}

GESTURE_TEST_OPTIONS :: mln_gesture_options {
	size = size_of(mln_gesture_options),
}

// The options that `recognizer` holds.
held :: proc(recognizer: mln_gesture_recognizer, loc := #caller_location) -> mln_engine.Gesture_Options {
	object, err := handle_table_get(&recognizers, u64(recognizer))
	fmt.assertf(err == nil, "the handle names no recognizer", loc = loc)
	defer support.arc_release(object)
	sync.mutex_lock(&object.mutex)
	defer sync.mutex_unlock(&object.mutex)
	return object.gestures.options
}

camera_of :: proc(map_: mln_map, loc := #caller_location) -> mln_engine.Camera {
	// The runtime's thread delivers the result, and frees what the command took
	// from here.
	context.allocator = support.process_allocator()
	Answer :: struct {
		camera: mln_engine.Camera,
		ok:     bool,
	}
	object, err := map_resolve(map_)
	fmt.assertf(err == nil, "the handle names no map", loc = loc)
	defer support.arc_release(object)
	tx, rx := support.channel_make(Answer)
	defer support.receiver_destroy(&rx)
	sent := mln_runtime.map_camera(
		&object.map_,
		mln_runtime.reply_callback(
			support.task_make(
				tx,
				proc(tx: ^support.Sender(Answer), result: mln_runtime.Reply_Result(mln_runtime.Camera_Query)) {
					support.sender_send(tx^, Answer{camera = result.value.camera, ok = result.err == nil})
				},
				proc(tx: ^support.Sender(Answer)) {support.sender_destroy(tx)},
			),
		),
	)
	fmt.assertf(sent == nil, "the runtime refused the query", loc = loc)
	answer, answered := support.receiver_recv(rx)
	fmt.assertf(answered && answer.ok, "the query failed", loc = loc)
	return answer.camera
}

@(test)
gesture__gesture_test__a_drag_moves_the_recognizers_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	recognizer := created_recognizer(map_, nil)

	// A drag to the right moves the content right: the center goes west.
	pressed, _ := handle(recognizer, down(1, 10.0, 16.0, .PAN, {}), 0.0)
	testing.expect_value(t, pressed, mln_status.OK)
	for step in 1 ..= 5 {
		x := 10.0 + 6.0 * f64(step)
		status_, result := handle(recognizer, pointer(.POINTER_MOVE, 1, x, 16.0), 16.0 * f64(step))
		testing.expect_value(t, status_, mln_status.OK)
		testing.expect(t, result.handled)
	}
	// Held still past the release window, so no glide follows.
	handle(recognizer, pointer(.POINTER_UP, 1, 40.0, 16.0), 1000.0)
	camera := camera_of(map_)
	testing.expectf(t, camera.center.lon < 0.0, "%v", camera.center)

	tests_dispose(recognizer)
	release_map(map_)
	release(runtime_)
}

tick :: proc(recognizer: mln_gesture_recognizer, time_: f64, loc := #caller_location) -> mln_gesture_result {
	status_, result := handle(recognizer, gesture_test_input(.TICK, {}), time_)
	fmt.assertf(status_ == .OK, "mln_gesture_recognizer_handle(): %v", status_, loc = loc)
	return result
}

zoom :: proc(map_: mln_map, loc := #caller_location) -> f64 {
	return camera_of(map_, loc).zoom
}

expect_tap :: proc(t: ^testing.T, tap: mln_gesture_tap, id: u32, x, y: f64, loc := #caller_location) {
	testing.expect_value(t, tap.id, id, loc = loc)
	testing.expect_value(t, tap.position, point(x, y), loc = loc)
}

// A result asks for a tick every frame while something moves, at a time
// in the caller's milliseconds while a press waits to become a long press,
// and for none once the recognizer idles. The delta's zoom reaches the map,
// and the tick at the asked time reports the long press.
@(test)
gesture__gesture_test__a_result_says_when_the_recognizer_next_needs_a_tick :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	recognizer := created_recognizer(map_, nil)

	delta := mln_gesture_delta {
		has_anchor = true,
		anchor     = point(32.0, 16.0),
		discrete   = true,
		zoom       = 1.0,
	}
	status_, result := handle(recognizer, gesture_test_input(.DELTA, {delta = delta}), 0.0)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, result.handled)
	testing.expect_value(t, result.next_tick, mln_gesture_next_tick.FRAME)
	time_ := 0.0
	for tick(recognizer, time_).next_tick != .NONE {
		time_ += 16.0
		if !testing.expect(t, time_ < 2000.0, "the delta idles") {
			return
		}
	}
	testkit.expect_abs_diff_eq(t, zoom(map_), 1.0, epsilon = 1e-6)

	time_ += 1000.0
	_, result = handle(recognizer, down(2, 30.0, 16.0, .PAN, {}), time_)
	testing.expect_value(t, result.next_tick, mln_gesture_next_tick.AT)
	testing.expect_value(t, result.next_tick_ms, time_ + 500.0)
	result = tick(recognizer, result.next_tick_ms)
	testing.expect_value(t, result.event_count, 1)
	event := result.events[0]
	testing.expect_value(t, event.type, mln_gesture_event_type.LONG_PRESS)
	expect_tap(t, event.data.long_press, 2, 30.0, 16.0)
	handle(recognizer, pointer(.POINTER_UP, 2, 30.0, 16.0), result.next_tick_ms + 10.0)

	// A tap reports TAP on lift and confirms SINGLE_TAP when the double-tap window elapses.
	time_ = result.next_tick_ms + 100.0
	handle(recognizer, down(3, 24.0, 20.0, .PAN, {}), time_)
	_, up_result := handle(recognizer, pointer(.POINTER_UP, 3, 24.0, 20.0), time_ + 50.0)
	testing.expect_value(t, up_result.event_count, 1)
	testing.expect_value(t, up_result.events[0].type, mln_gesture_event_type.TAP)
	confirm := tick(recognizer, time_ + 350.0)
	testing.expect_value(t, confirm.event_count, 1)
	testing.expect_value(t, confirm.events[0].type, mln_gesture_event_type.SINGLE_TAP)
	expect_tap(t, confirm.events[0].data.single_tap, 3, 24.0, 20.0)

	tests_dispose(recognizer)
	release_map(map_)
	release(runtime_)
}

@(test)
gesture__gesture_test__each_mode_and_pointer_flag_bit_sets_only_its_own_flag :: proc(t: ^testing.T) {
	testkit.begin(t)
	Mode_Case :: struct {
		bits:     mln_gesture_modes,
		expected: mln_engine.Modes,
	}
	for case_ in ([?]Mode_Case{{{}, {}}, {{.ROTATE}, {rotate = true}}, {{.BOX_ZOOM}, {box_zoom = true}}, {{.ZOOM_OUT}, {zoom_out = true}}}) {
		value, err := modes(case_.bits)
		testing.expectf(t, err == nil, "bits %v", case_.bits)
		testing.expectf(t, value == case_.expected, "bits %v: %v", case_.bits, value)
	}

	Flag_Case :: struct {
		bits:     mln_gesture_pointer_flags,
		expected: mln_engine.Pointer_Flags,
	}
	for case_ in ([?]Flag_Case{{{}, {}}, {{.ALLOW_PINCH}, {allow_pinch = true}}, {{.ALLOW_TAP_DRAG}, {allow_tap_drag = true}}, {{.ZOOM_OUT}, {zoom_out = true}}}) {
		value, err := pointer_flags(case_.bits)
		testing.expectf(t, err == nil, "bits %v", case_.bits)
		testing.expectf(t, value == case_.expected, "bits %v: %v", case_.bits, value)
	}
}

@(test)
gesture__gesture_test__deltas_end_with_the_platforms_fling_or_cancel :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	recognizer := created_recognizer(map_, nil)
	end :: proc(fling: Maybe(mln_gesture_fling)) -> mln_gesture_input {
		delta_end: mln_gesture_delta_end
		delta_end.fling, delta_end.has_fling = fling.?
		return gesture_test_input(.DELTA_END, {delta_end = delta_end})
	}
	cancel := gesture_test_input(.DELTA_CANCEL, {})
	// Nothing under way: only a fling has something to do.
	_, result := handle(recognizer, end(nil), 0.0)
	testing.expect(t, !result.handled)
	_, result = handle(recognizer, cancel, 0.0)
	testing.expect(t, !result.handled)
	fling := mln_gesture_fling {
		pan = point(1000.0, 0.0),
	}
	status_: mln_status
	status_, result = handle(recognizer, end(fling), 0.0)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, result.handled)

	// Without `has_anchor`, `anchor` is ignored even if it holds non-finite garbage.
	delta := mln_gesture_delta {
		has_anchor = false,
		anchor     = point(math.nan_f64(), math.INF_F64),
		pan        = point(10.0, 0.0),
	}
	_, result = handle(recognizer, gesture_test_input(.DELTA, {delta = delta}), 100.0)
	testing.expect(t, result.handled)
	_, result = handle(recognizer, cancel, 116.0)
	testing.expect(t, result.handled)
	tests_dispose(recognizer)
	release_map(map_)
	release(runtime_)
}

@(test)
gesture__gesture_test__options_change_only_what_their_bits_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	defaults := created_recognizer(map_, nil)
	testing.expect_value(t, held(defaults), mln_engine.GESTURE_OPTIONS_DEFAULT)
	tests_dispose(defaults)

	// The options a recognizer is created with are read the same way.
	created := GESTURE_TEST_OPTIONS
	created.gestures.double_tap.fields = {.ZOOM_LEVELS, .ANCHOR}
	created.gestures.double_tap.zoom_levels = 2.0
	created.gestures.double_tap.anchor = .CAMERA_CENTER
	recognizer := created_recognizer(map_, &created)
	expected := mln_engine.GESTURE_OPTIONS_DEFAULT
	expected.gestures.double_tap.zoom_levels = 2.0
	expected.gestures.double_tap.anchor = .Camera_Center
	testing.expect_value(t, held(recognizer), expected)

	next := GESTURE_TEST_OPTIONS
	next.axes.fields = {.ZOOM, .BEARING}
	next.axes.zoom = false
	next.axes.bearing = false

	next.gestures.drag.fields = {.ROTATE_BEARING_PER_PX, .ROTATE_PITCH_PER_PX, .ROTATE_ANCHOR}
	next.gestures.drag.rotate_bearing_per_px = 0.8
	next.gestures.drag.rotate_pitch_per_px = -0.3
	next.gestures.drag.rotate_anchor = .FOCAL_POINT

	next.gestures.pinch.fields = {.PAN, .ROTATE_DURING_ZOOM, .ZOOM_ANCHOR, .PITCH_PER_PX}
	next.gestures.pinch.pan = false
	next.gestures.pinch.rotate_during_zoom = false
	next.gestures.pinch.zoom_anchor = .CAMERA_CENTER
	next.gestures.pinch.pitch_per_px = -0.3

	next.gestures.tap_drag.fields = {.ENABLED, .ZOOM_PER_PX, .ANCHOR}
	next.gestures.tap_drag.enabled = false
	next.gestures.tap_drag.zoom_per_px = -0.01
	next.gestures.tap_drag.anchor = .FOCAL_POINT

	next.gestures.box_zoom.fields = {.DURATION_MS}
	next.gestures.box_zoom.duration_ms = 0.0

	next.gestures.deltas.fields = {.STEP_DURATION_MS, .IDLE_MS}
	next.gestures.deltas.step_duration_ms = 300.0
	next.gestures.deltas.idle_ms = 150.0

	next.metrics.fields = {.TOUCH_SLOP, .LONG_PRESS_MS}
	next.metrics.touch_slop = 12.0
	next.metrics.long_press_ms = 400.0

	testing.expect_value(t, _export_mln_gesture_recognizer_set_options(recognizer, &next, nil), mln_status.OK)
	held_ := held(recognizer)
	testing.expect_value(
		t,
		held_.axes,
		mln_engine.Gesture_Axes{pan = true, zoom = false, bearing = false, pitch = true},
	)
	testing.expect_value(
		t,
		held_.gestures.drag,
		mln_engine.Drag_Options {
			pan = true,
			rotate_bearing_per_px = 0.8,
			rotate_pitch_per_px = -0.3,
			rotate_anchor = .Focal_Point,
		},
	)
	pinch_ := mln_engine.PINCH_OPTIONS_DEFAULT
	pinch_.pan = false
	pinch_.rotate_during_zoom = false
	pinch_.zoom_anchor = .Camera_Center
	pinch_.pitch_per_px = -0.3
	testing.expect_value(t, held_.gestures.pinch, pinch_)
	testing.expect_value(
		t,
		held_.gestures.tap_drag,
		mln_engine.Tap_Drag_Options{enabled = false, zoom_per_px = -0.01, anchor = .Focal_Point},
	)
	testing.expect_value(t, held_.gestures.double_tap.zoom_levels, 2.0)
	testing.expect_value(t, held_.gestures.box_zoom.duration, time.Duration(0))
	testing.expect_value(t, held_.gestures.deltas.step_duration, 300 * time.Millisecond)
	testing.expect_value(t, held_.gestures.deltas.idle, 150 * time.Millisecond)
	testing.expect_value(t, held_.metrics.touch_slop, 12.0)
	testing.expect_value(t, held_.metrics.long_press, 400 * time.Millisecond)

	// Settings out of range fail and change nothing.
	bad := GESTURE_TEST_OPTIONS
	bad.axes.fields = transmute(mln_gesture_axes_fields)u32(1 << 4)
	out := diagnostic()
	defer free(out)
	testing.expect_value(
		t,
		_export_mln_gesture_recognizer_set_options(recognizer, &bad, out),
		mln_status.INVALID_ARGUMENT,
	)
	testing.expect(t, strings.contains(message(out), "axes.fields"), message(out))

	expect_refused :: proc(
		t: ^testing.T,
		map_: mln_map,
		options: ^mln_gesture_options,
		loc := #caller_location,
	) -> string {
		_, err := create_recognizer(map_, options)
		failure, refused := err.?
		testing.expect(t, refused, "the options are accepted", loc = loc)
		return failure
	}
	bad = GESTURE_TEST_OPTIONS
	bad.gestures.tap_drag.fields = {.ANCHOR}
	bad.gestures.tap_drag.anchor = mln_gesture_anchor(2)
	testing.expect_value(t, expect_refused(t, map_, &bad), "tap_drag.anchor 2 is out of range")

	bad = GESTURE_TEST_OPTIONS
	bad.gestures.tap_drag.fields = {.ZOOM_PER_PX}
	bad.gestures.tap_drag.zoom_per_px = math.INF_F64
	testing.expect_value(t, expect_refused(t, map_, &bad), "gesture rates and tap zoom levels must be finite")

	bad = GESTURE_TEST_OPTIONS
	bad.metrics.fields = {.LONG_PRESS_MS}
	bad.metrics.long_press_ms = 0.0
	refusal_ := expect_refused(t, map_, &bad)
	testing.expect(t, strings.contains(refusal_, "metrics.long_press_ms"), refusal_)

	testing.expect_value(
		t,
		_export_mln_gesture_recognizer_set_options(recognizer, &bad, nil),
		mln_status.INVALID_ARGUMENT,
	)
	testing.expect_value(t, held(recognizer), held_)

	tests_dispose(recognizer)
	release_map(map_)
	release(runtime_)
}

// What `options` resolve to: the settings, and the status of the call.
// `options` may be nil.
gesture_test_resolve :: proc(options: ^mln_gesture_options) -> (settings_: mln_gesture_settings, status_: mln_status) {
	settings_ = mln_gesture_settings {
		size = size_of(mln_gesture_settings),
	}
	status_ = _export_mln_gesture_resolve_options(options, &settings_, nil)
	return settings_, status_
}

@(test)
gesture__gesture_test__null_options_resolve_to_the_defaults_that_the_header_lists :: proc(t: ^testing.T) {
	testkit.begin(t)
	defaults, status_ := gesture_test_resolve(nil)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, defaults.axes.pan && defaults.axes.zoom && defaults.axes.bearing && defaults.axes.pitch)
	testing.expect_value(t, defaults.gestures.drag.rotate_anchor, mln_gesture_anchor.CAMERA_CENTER)
	testing.expect_value(t, defaults.gestures.pinch.zoom_anchor, mln_gesture_anchor.FOCAL_POINT)
	testkit.expect_abs_diff_eq(t, defaults.gestures.tap_drag.zoom_per_px, f64(1.0) / f64(128.0))
	testkit.expect_abs_diff_eq(t, defaults.gestures.two_finger_tap.zoom_levels, -1.0)
	testkit.expect_abs_diff_eq(t, defaults.gestures.box_zoom.duration_ms, 500.0)
	testkit.expect_abs_diff_eq(t, defaults.gestures.deltas.idle_ms, 200.0)
	testkit.expect_abs_diff_eq(t, defaults.metrics.touch_slop, 8.0)
	testkit.expect_abs_diff_eq(t, defaults.metrics.double_tap_interval_ms, 300.0)
}

@(test)
gesture__gesture_test__options_resolve_over_the_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := GESTURE_TEST_OPTIONS
	options.axes.fields = {.ZOOM}
	options.axes.zoom = false
	options.gestures.pinch.fields = {.ROTATE_ANCHOR}
	options.gestures.pinch.rotate_anchor = .CAMERA_CENTER
	options.metrics.fields = {.LONG_PRESS_MS}
	options.metrics.long_press_ms = 400.0

	settings_, status_ := gesture_test_resolve(&options)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, settings_.axes.pan && !settings_.axes.zoom && settings_.axes.bearing && settings_.axes.pitch)
	testing.expect_value(t, settings_.gestures.pinch.rotate_anchor, mln_gesture_anchor.CAMERA_CENTER)
	testkit.expect_abs_diff_eq(t, settings_.metrics.long_press_ms, 400.0)
	testkit.expect_abs_diff_eq(t, settings_.metrics.touch_slop, 8.0)
}

drag_decision :: proc(id: u32, drag_action_: mln_gesture_drag_action) -> mln_gesture_input {
	return gesture_test_input(.DRAG_DECISION, {drag_decision = {id = id, drag_action = drag_action_}})
}

@(test)
gesture__gesture_test__deferred_drag_waits_for_host_decision :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	recognizer := created_recognizer(map_, nil)

	// Deferred drag emits DRAG_PENDING with origin and position, then pans on decision.
	status_, pressed := handle(recognizer, down(1, 10.0, 16.0, .DEFER, {}), 0.0)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, !pressed.pointer_gesture_active)
	pending: mln_gesture_result
	status_, pending = handle(recognizer, pointer(.POINTER_MOVE, 1, 30.0, 16.0), 16.0)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, pending.handled)
	testing.expect(t, !pending.pointer_gesture_active)
	testing.expect_value(t, pending.event_count, 1)
	testing.expect_value(t, pending.events[0].type, mln_gesture_event_type.DRAG_PENDING)
	event := pending.events[0].data.drag_pending
	testing.expect_value(t, event.id, 1)
	testing.expect_value(t, event.origin, point(10.0, 16.0))
	testing.expect_value(t, event.position, point(30.0, 16.0))
	decided: mln_gesture_result
	status_, decided = handle(recognizer, drag_decision(1, .PAN), 24.0)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, decided.handled)
	testing.expect(t, decided.pointer_gesture_active)
	_, lifted := handle(recognizer, pointer(.POINTER_UP, 1, 30.0, 16.0), 1000.0)
	testing.expect(t, !lifted.pointer_gesture_active)
	camera := camera_of(map_)
	testing.expectf(t, camera.center.lon < 0.0, "%v", camera.center)

	// Resolving to NONE keeps the camera where it was.
	before := camera.center
	handle(recognizer, down(2, 10.0, 16.0, .DEFER, {}), 1100.0)
	handle(recognizer, pointer(.POINTER_MOVE, 2, 40.0, 16.0), 1116.0)
	_, declined := handle(recognizer, drag_decision(2, .NONE), 1124.0)
	testing.expect(t, declined.handled)
	testing.expect(t, !declined.pointer_gesture_active)
	_, ignored_move := handle(recognizer, pointer(.POINTER_MOVE, 2, 70.0, 16.0), 1140.0)
	testing.expect(t, !ignored_move.handled)
	testing.expect(t, !ignored_move.pointer_gesture_active)
	handle(recognizer, pointer(.POINTER_UP, 2, 70.0, 16.0), 2000.0)
	after := camera_of(map_).center
	testkit.expect_abs_diff_eq(t, after.lon, before.lon, epsilon = 1e-9)

	tests_dispose(recognizer)
	release_map(map_)
	release(runtime_)
}

@(test)
gesture__gesture_test__pinch_waits_for_touch_slop_and_reports_pointer_gesture_active :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	opts := GESTURE_TEST_OPTIONS
	opts.metrics.fields = {.TOUCH_SLOP}
	opts.metrics.touch_slop = 18.0
	recognizer := created_recognizer(map_, &opts)

	touch_down :: proc(id: u32, x, y: f64) -> mln_gesture_input {
		down_ := mln_gesture_pointer_down {
			id          = id,
			kind        = .TOUCH,
			position    = point(x, y),
			drag_action = .PAN,
			flags       = {.ALLOW_PINCH, .ALLOW_TAP_DRAG},
		}
		return gesture_test_input(.POINTER_DOWN, {pointer_down = down_})
	}

	_, result := handle(recognizer, touch_down(1, 90.0, 150.0), 0.0)
	testing.expect(t, !result.pointer_gesture_active)
	_, result = handle(recognizer, touch_down(2, 210.0, 150.0), 0.0)
	testing.expect(t, !result.pointer_gesture_active)

	// 10 px spread exceeds pinch_zoom_threshold (0.1 levels) but stays below touch_slop (18 px).
	_, result = handle(recognizer, pointer(.POINTER_MOVE, 1, 80.0, 150.0), 16.0)
	testing.expect(t, !result.pointer_gesture_active)
	_, result = handle(recognizer, pointer(.POINTER_MOVE, 2, 220.0, 150.0), 16.0)
	testing.expect(t, !result.pointer_gesture_active)

	// Crossing touch_slop claims the pinch.
	handle(recognizer, pointer(.POINTER_MOVE, 1, 60.0, 150.0), 32.0)
	status_, active := handle(recognizer, pointer(.POINTER_MOVE, 2, 240.0, 150.0), 32.0)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, active.handled)
	testing.expect(t, active.pointer_gesture_active)

	handle(recognizer, pointer(.POINTER_CANCEL, 1, 60.0, 150.0), 48.0)
	_, ended := handle(recognizer, pointer(.POINTER_CANCEL, 2, 240.0, 150.0), 48.0)
	testing.expect(t, !ended.pointer_gesture_active)

	tests_dispose(recognizer)
	release_map(map_)
	release(runtime_)
}

confirm_tap :: proc(id: u32) -> mln_gesture_input {
	return gesture_test_input(.CONFIRM_TAP, {confirm_tap = {id = id}})
}

@(test)
gesture__gesture_test__confirm_tap_reports_single_tap_immediately_and_blocks_double_tap :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	recognizer := created_recognizer(map_, nil)

	handle(recognizer, down(1, 20.0, 24.0, .PAN, {}), 0.0)
	status_, lifted := handle(recognizer, pointer(.POINTER_UP, 1, 20.0, 24.0), 50.0)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect_value(t, lifted.event_count, 1)
	testing.expect_value(t, lifted.next_tick, mln_gesture_next_tick.AT)
	testing.expect_value(t, lifted.events[0].type, mln_gesture_event_type.TAP)

	confirmed: mln_gesture_result
	status_, confirmed = handle(recognizer, confirm_tap(1), 60.0)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, confirmed.handled)
	testing.expect_value(t, confirmed.event_count, 1)
	testing.expect_value(t, confirmed.next_tick, mln_gesture_next_tick.NONE)
	testing.expect_value(t, confirmed.events[0].type, mln_gesture_event_type.SINGLE_TAP)
	expect_tap(t, confirmed.events[0].data.single_tap, 1, 20.0, 24.0)

	// A quick second tap at the same point is not paired as a double tap.
	handle(recognizer, down(2, 20.0, 24.0, .PAN, {}), 100.0)
	second: mln_gesture_result
	status_, second = handle(recognizer, pointer(.POINTER_UP, 2, 20.0, 24.0), 150.0)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect_value(t, second.event_count, 1)
	testing.expect_value(t, second.events[0].type, mln_gesture_event_type.TAP)

	// Wrong or stale id is ignored without error.
	ignored: mln_gesture_result
	status_, ignored = handle(recognizer, confirm_tap(1), 160.0)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect(t, !ignored.handled)
	testing.expect_value(t, ignored.event_count, 0)

	tests_dispose(recognizer)
	release_map(map_)
	release(runtime_)
}

@(test)
gesture__gesture_test__invalid_inputs_fail :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	recognizer := created_recognizer(map_, nil)
	nan_delta := mln_gesture_delta {
		zoom = math.nan_f64(),
	}
	nan_anchor_delta := mln_gesture_delta {
		has_anchor = true,
		anchor     = point(math.nan_f64(), 0.0),
	}
	nan_fling := mln_gesture_delta_end {
		has_fling = true,
		fling = {zoom = math.nan_f64()},
	}
	inputs := [?]mln_gesture_input {
		gesture_test_input(mln_gesture_input_type(99), {}),
		gesture_test_input(.MODES, {modes = transmute(mln_gesture_modes)u32(8)}),
		gesture_test_input(.DELTA, {delta = nan_delta}),
		gesture_test_input(.DELTA, {delta = nan_anchor_delta}),
		down(1, math.INF_F64, 0.0, .PAN, {}),
		down(1, 0.0, 0.0, mln_gesture_drag_action(5), {}),
		down(1, 0.0, 0.0, .PAN, transmute(mln_gesture_pointer_flags)u32(8)),
		gesture_test_input(.DELTA_END, {delta_end = nan_fling}),
		drag_decision(1, .DEFER),
		drag_decision(1, mln_gesture_drag_action(5)),
	}
	for invalid in inputs {
		status_, _ := handle(recognizer, invalid, 0.0)
		testing.expectf(t, status_ == .INVALID_ARGUMENT, "input %v: %v", invalid.type, status_)
	}
	tests_dispose(recognizer)
	release_map(map_)
	release(runtime_)
}

@(test)
gesture__gesture_test__unmasked_option_bytes_are_never_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)

	// Fill the whole options struct with `0xAA` (no valid `bool`,
	// non-zero pointers, out-of-range enums) and initialize only `size`, the
	// sub-struct `fields` masks, and the single member selected by a bit.
	raw: mln_gesture_options
	mem.set(&raw, 0xAA, size_of(raw))
	raw.size = size_of(mln_gesture_options)
	raw.axes.fields = {.PAN}
	raw.axes.pan = false
	raw.gestures.drag.fields = {}
	raw.gestures.pinch.fields = {}
	raw.gestures.tap_drag.fields = {}
	raw.gestures.double_tap.fields = {}
	raw.gestures.two_finger_tap.fields = {}
	raw.gestures.box_zoom.fields = {}
	raw.gestures.deltas.fields = {}
	raw.metrics.fields = {}

	recognizer := mln_gesture_recognizer(NULL)
	created := _export_mln_gesture_recognizer_create(map_, &raw, &recognizer, nil)
	if !testing.expect_value(t, created, mln_status.OK) {
		return
	}
	testing.expect(t, !held(recognizer).axes.pan)

	// Update one masked field while leaving all other bytes `0xAA`.
	raw.axes.fields = {}
	raw.gestures.pinch.fields = {.ROTATE_DURING_ZOOM}
	raw.gestures.pinch.rotate_during_zoom = false
	testing.expect_value(t, _export_mln_gesture_recognizer_set_options(recognizer, &raw, nil), mln_status.OK)
	testing.expect(t, !held(recognizer).axes.pan)
	testing.expect(t, !held(recognizer).gestures.pinch.rotate_during_zoom)

	tests_dispose(recognizer)
	release_map(map_)
	release(runtime_)
}

// Every option reaches the setting of its name. Each pass gives the booleans
// and the anchors another pattern, so that no two of them agree in all passes,
// and none keeps its default.
@(test)
port__gesture__every_option_reaches_the_setting_of_its_name :: proc(t: ^testing.T) {
	testkit.begin(t)
	flag :: proc(index, pass: uint) -> bool {
		return (index >> pass) & 1 == 1
	}
	anchor_of :: proc(index, pass: uint) -> mln_gesture_anchor {
		return .CAMERA_CENTER if flag(index, pass) else .FOCAL_POINT
	}
	for pass in uint(0) ..< 4 {
		expected := mln_gesture_settings {
			size = size_of(mln_gesture_settings),
			axes = {pan = flag(1, pass), zoom = flag(2, pass), bearing = flag(3, pass), pitch = flag(4, pass)},
			gestures = {
				drag = {
					pan = flag(5, pass),
					rotate_bearing_per_px = 0.1,
					rotate_pitch_per_px = 0.2,
					rotate_anchor = anchor_of(1, pass),
				},
				pinch = {
					pan = flag(6, pass),
					zoom = flag(7, pass),
					rotate = flag(8, pass),
					pitch = flag(9, pass),
					rotate_during_zoom = flag(10, pass),
					zoom_anchor = anchor_of(2, pass),
					rotate_anchor = anchor_of(3, pass),
					pitch_per_px = 0.3,
				},
				tap_drag = {enabled = flag(11, pass), zoom_per_px = 0.4, anchor = anchor_of(4, pass)},
				double_tap = {enabled = flag(12, pass), zoom_levels = 0.5, anchor = anchor_of(5, pass)},
				two_finger_tap = {enabled = flag(13, pass), zoom_levels = 0.6, anchor = anchor_of(6, pass)},
				box_zoom = {enabled = flag(14, pass), duration_ms = 125.0},
				deltas = {step_duration_ms = 250.0, max_step_zoom = 0.7, idle_ms = 375.0},
			},
			metrics = {
				touch_slop = 1.0,
				pointer_slop = 2.0,
				double_tap_slop = 3.0,
				double_tap_interval_ms = 625.0,
				long_press_ms = 750.0,
				pinch_zoom_threshold = 4.0,
				pinch_rotate_threshold = 5.0,
				pinch_pitch_slop = 6.0,
			},
		}
		from := &expected.gestures
		options := GESTURE_TEST_OPTIONS
		options.axes = {
			fields  = KNOWN_GESTURE_AXES_FIELDS,
			pan     = expected.axes.pan,
			zoom    = expected.axes.zoom,
			bearing = expected.axes.bearing,
			pitch   = expected.axes.pitch,
		}
		options.gestures.drag = {
			fields                = KNOWN_GESTURE_DRAG_OPTION_FIELDS,
			pan                   = from.drag.pan,
			rotate_bearing_per_px = from.drag.rotate_bearing_per_px,
			rotate_pitch_per_px   = from.drag.rotate_pitch_per_px,
			rotate_anchor         = from.drag.rotate_anchor,
		}
		options.gestures.pinch = {
			fields             = KNOWN_GESTURE_PINCH_OPTION_FIELDS,
			pan                = from.pinch.pan,
			zoom               = from.pinch.zoom,
			rotate             = from.pinch.rotate,
			pitch              = from.pinch.pitch,
			rotate_during_zoom = from.pinch.rotate_during_zoom,
			zoom_anchor        = from.pinch.zoom_anchor,
			rotate_anchor      = from.pinch.rotate_anchor,
			pitch_per_px       = from.pinch.pitch_per_px,
		}
		options.gestures.tap_drag = {
			fields      = KNOWN_GESTURE_TAP_DRAG_OPTION_FIELDS,
			enabled     = from.tap_drag.enabled,
			zoom_per_px = from.tap_drag.zoom_per_px,
			anchor      = from.tap_drag.anchor,
		}
		options.gestures.double_tap = {
			fields      = KNOWN_GESTURE_TAP_ZOOM_OPTION_FIELDS,
			enabled     = from.double_tap.enabled,
			zoom_levels = from.double_tap.zoom_levels,
			anchor      = from.double_tap.anchor,
		}
		options.gestures.two_finger_tap = {
			fields      = KNOWN_GESTURE_TAP_ZOOM_OPTION_FIELDS,
			enabled     = from.two_finger_tap.enabled,
			zoom_levels = from.two_finger_tap.zoom_levels,
			anchor      = from.two_finger_tap.anchor,
		}
		options.gestures.box_zoom = {
			fields      = KNOWN_GESTURE_BOX_ZOOM_OPTION_FIELDS,
			enabled     = from.box_zoom.enabled,
			duration_ms = from.box_zoom.duration_ms,
		}
		options.gestures.deltas = {
			fields           = KNOWN_GESTURE_DELTA_OPTION_FIELDS,
			step_duration_ms = from.deltas.step_duration_ms,
			max_step_zoom    = from.deltas.max_step_zoom,
			idle_ms          = from.deltas.idle_ms,
		}
		options.metrics = {
			fields                 = KNOWN_GESTURE_METRIC_FIELDS,
			touch_slop             = expected.metrics.touch_slop,
			pointer_slop           = expected.metrics.pointer_slop,
			double_tap_slop        = expected.metrics.double_tap_slop,
			double_tap_interval_ms = expected.metrics.double_tap_interval_ms,
			long_press_ms          = expected.metrics.long_press_ms,
			pinch_zoom_threshold   = expected.metrics.pinch_zoom_threshold,
			pinch_rotate_threshold = expected.metrics.pinch_rotate_threshold,
			pinch_pitch_slop       = expected.metrics.pinch_pitch_slop,
		}
		settings_, status_ := gesture_test_resolve(&options)
		testing.expect_value(t, status_, mln_status.OK)
		testing.expect_value(t, settings_, expected)
	}
}

// A refused option is named.
@(test)
port__gesture__a_refused_option_is_named :: proc(t: ^testing.T) {
	testkit.begin(t)
	DURATION :: " must be finite, not negative, and fit the native duration range"
	BAD :: mln_gesture_anchor(2)
	refusal_of :: proc(t: ^testing.T, options: mln_gesture_options, expected: string, loc := #caller_location) {
		options := options
		settings_ := mln_gesture_settings {
			size = size_of(mln_gesture_settings),
		}
		out := diagnostic(context.temp_allocator)
		status_ := _export_mln_gesture_resolve_options(&options, &settings_, out)
		testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT, loc = loc)
		testing.expect_value(t, message(out), expected, loc = loc)
	}
	SIZE :: size_of(mln_gesture_options)
	refusal_of(
		t,
		{size = SIZE, gestures = {drag = {fields = {.ROTATE_ANCHOR}, rotate_anchor = BAD}}},
		"drag.rotate_anchor 2 is out of range",
	)
	refusal_of(
		t,
		{size = SIZE, gestures = {pinch = {fields = {.ZOOM_ANCHOR}, zoom_anchor = BAD}}},
		"pinch.zoom_anchor 2 is out of range",
	)
	refusal_of(
		t,
		{size = SIZE, gestures = {pinch = {fields = {.ROTATE_ANCHOR}, rotate_anchor = BAD}}},
		"pinch.rotate_anchor 2 is out of range",
	)
	refusal_of(
		t,
		{size = SIZE, gestures = {double_tap = {fields = {.ANCHOR}, anchor = BAD}}},
		"double_tap.anchor 2 is out of range",
	)
	refusal_of(
		t,
		{size = SIZE, gestures = {two_finger_tap = {fields = {.ANCHOR}, anchor = BAD}}},
		"two_finger_tap.anchor 2 is out of range",
	)
	refusal_of(
		t,
		{size = SIZE, gestures = {box_zoom = {fields = {.DURATION_MS}, duration_ms = -1.0}}},
		"box_zoom.duration_ms" + DURATION,
	)
	refusal_of(
		t,
		{size = SIZE, gestures = {deltas = {fields = {.STEP_DURATION_MS}, step_duration_ms = math.INF_F64}}},
		"deltas.step_duration_ms" + DURATION,
	)
	refusal_of(
		t,
		{size = SIZE, gestures = {deltas = {fields = {.IDLE_MS}, idle_ms = math.nan_f64()}}},
		"deltas.idle_ms" + DURATION,
	)
	refusal_of(
		t,
		{size = SIZE, metrics = {fields = {.DOUBLE_TAP_INTERVAL_MS}, double_tap_interval_ms = 1e300}},
		"metrics.double_tap_interval_ms" + DURATION,
	)
	refusal_of(
		t,
		{size = SIZE, metrics = {fields = {.POINTER_SLOP}, pointer_slop = -1.0}},
		"gesture metric pointer_slop must be finite and not negative",
	)
}

// Each input keeps its members, and a refused one is named.
@(test)
port__gesture__an_input_keeps_its_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	Input_Case :: struct {
		input:    mln_gesture_input,
		expected: Maybe(mln_engine.Input),
	}
	delta := mln_gesture_delta {
		has_anchor = true,
		anchor     = point(1.0, 2.0),
		discrete   = true,
		pan        = point(3.0, 4.0),
		zoom       = 5.0,
		bearing    = 6.0,
		pitch      = 7.0,
	}
	fling := mln_gesture_fling {
		has_anchor = true,
		anchor     = point(1.0, 2.0),
		pan        = point(3.0, 4.0),
		zoom       = 5.0,
		bearing    = 6.0,
		pitch      = 7.0,
	}
	free_fling := fling
	free_fling.has_anchor = false
	pressed :: proc(kind: mln_pointer_kind, action: mln_gesture_drag_action) -> mln_gesture_input {
		input := down(7, 1.0, 2.0, action, {.ALLOW_TAP_DRAG})
		input.data.pointer_down.kind = kind
		return input
	}
	press :: proc(kind: mln_engine.Pointer_Kind, action: mln_engine.Drag_Action) -> mln_engine.Input {
		return mln_engine.Input_Pointer_Down {
			id = 7,
			kind = kind,
			position = {1.0, 2.0},
			drag_action = action,
			flags = {allow_tap_drag = true},
		}
	}
	engine_fling := mln_engine.Fling {
		anchor  = mln_engine.Screen_Coordinate{1.0, 2.0},
		pan     = {3.0, 4.0},
		zoom    = 5.0,
		bearing = 6.0,
		pitch   = 7.0,
	}
	engine_free_fling := engine_fling
	engine_free_fling.anchor = nil
	cases := [?]Input_Case {
		{pressed(.MOUSE, .PAN), press(.Mouse, .Pan)},
		{pressed(.TOUCH, .NONE), press(.Touch, .None)},
		{pressed(.PEN, .ROTATE), press(.Pen, .Rotate)},
		{pressed(.MOUSE, .BOX_ZOOM), press(.Mouse, .Box_Zoom)},
		{pressed(.MOUSE, .DEFER), press(.Mouse, .Defer)},
		{
			pointer(.POINTER_MOVE, 7, 1.0, 2.0),
			mln_engine.Input(mln_engine.Input_Pointer_Move{id = 7, position = {1.0, 2.0}}),
		},
		{
			pointer(.POINTER_UP, 7, 1.0, 2.0),
			mln_engine.Input(mln_engine.Input_Pointer_Up{id = 7, position = {1.0, 2.0}}),
		},
		{pointer(.POINTER_CANCEL, 7, 1.0, 2.0), mln_engine.Input(mln_engine.Input_Pointer_Cancel{id = 7})},
		{gesture_test_input(.MODES, {modes = {.BOX_ZOOM}}), mln_engine.Input(mln_engine.Modes{box_zoom = true})},
		{
			gesture_test_input(.DELTA, {delta = delta}),
			mln_engine.Input(
				mln_engine.Input_Delta {
					anchor = mln_engine.Screen_Coordinate{1.0, 2.0},
					discrete = true,
					pan = {3.0, 4.0},
					zoom = 5.0,
					bearing = 6.0,
					pitch = 7.0,
				},
			),
		},
		{
			gesture_test_input(.DELTA_END, {delta_end = {has_fling = true, fling = fling}}),
			mln_engine.Input(mln_engine.Input_Delta_End{fling = engine_fling}),
		},
		{
			gesture_test_input(.DELTA_END, {delta_end = {has_fling = true, fling = free_fling}}),
			mln_engine.Input(mln_engine.Input_Delta_End{fling = engine_free_fling}),
		},
		{
			gesture_test_input(.DELTA_END, {delta_end = {fling = fling}}),
			mln_engine.Input(mln_engine.Input_Delta_End{}),
		},
		{gesture_test_input(.DELTA_CANCEL, {}), mln_engine.Input(mln_engine.Input_Delta_Cancel{})},
		{drag_decision(7, .ROTATE), mln_engine.Input(mln_engine.Input_Drag_Decision{id = 7, drag_action = .Rotate})},
		{confirm_tap(7), mln_engine.Input(mln_engine.Input_Confirm_Tap{id = 7})},
		{gesture_test_input(.TICK, {}), nil},
	}
	for &expected in cases {
		read, ok, err := gesture_input(&expected.input)
		value := testkit.maybe(read, ok)
		testing.expectf(t, err == nil, "input %v", expected.input.type)
		testing.expectf(t, value == expected.expected, "input %v: %v", expected.input.type, value)
	}

	Refused_Case :: struct {
		input:   mln_gesture_input,
		message: string,
	}
	nan := math.nan_f64()
	not_finite := point(nan, 0.0)
	unknown_pointer := down(1, nan, 0.0, mln_gesture_drag_action(5), {})
	unknown_pointer.data.pointer_down.kind = mln_pointer_kind(3)
	refused := [?]Refused_Case {
		{unknown_pointer, "pointer kind 3 is invalid"},
		{down(1, nan, 0.0, mln_gesture_drag_action(5), {}), "drag_action 5 is out of range"},
		{down(1, nan, 0.0, .PAN, transmute(mln_gesture_pointer_flags)u32(8)), "screen point values must be finite"},
		{
			down(1, 0.0, 0.0, .PAN, transmute(mln_gesture_pointer_flags)u32(8)),
			"mln_gesture_pointer_flags has unknown bits 0x8",
		},
		{
			gesture_test_input(.MODES, {modes = transmute(mln_gesture_modes)u32(8)}),
			"mln_gesture_modes has unknown bits 0x8",
		},
		{gesture_test_input(.DELTA, {delta = {pan = not_finite, zoom = nan}}), "screen point values must be finite"},
		{
			gesture_test_input(.DELTA, {delta = {zoom = nan, bearing = nan, pitch = nan}}),
			"a delta's zoom must be finite",
		},
		{gesture_test_input(.DELTA, {delta = {bearing = nan, pitch = nan}}), "a delta's bearing must be finite"},
		{gesture_test_input(.DELTA, {delta = {pitch = math.INF_F64}}), "a delta's pitch must be finite"},
		{
			gesture_test_input(.DELTA_END, {delta_end = {has_fling = true, fling = {zoom = nan, bearing = nan}}}),
			"a fling's zoom must be finite",
		},
		{
			gesture_test_input(.DELTA_END, {delta_end = {has_fling = true, fling = {bearing = nan, pitch = nan}}}),
			"a fling's bearing must be finite",
		},
		{
			gesture_test_input(.DELTA_END, {delta_end = {has_fling = true, fling = {pitch = nan}}}),
			"a fling's pitch must be finite",
		},
		{drag_decision(1, .DEFER), "drag_decision.drag_action 4 is out of range"},
		{gesture_test_input(mln_gesture_input_type(99), {}), "gesture input type 99 is invalid"},
	}
	for &expected in refused {
		_, _, err := gesture_input(&expected.input)
		if testing.expect(t, err != nil, expected.message) {
			testing.expect_value(t, err.message, expected.message)
		}
	}
}

// A result has room for four events. The rest wait for the next call, before
// the events that it adds, and each kind keeps its members.
@(test)
port__gesture__events_past_a_results_capacity_wait_for_the_next_call :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	recognizer := created_recognizer(map_, nil)
	{
		object, err := handle_table_get(&recognizers, u64(recognizer))
		if !testing.expect(t, err == nil, "the handle names no recognizer") {
			return
		}
		defer support.arc_release(object)
		sync.mutex_lock(&object.mutex)
		defer sync.mutex_unlock(&object.mutex)
		queue.push_back(&object.events, mln_engine.Gesture_Event_Tap{id = 1, position = {10.0, 11.0}})
		queue.push_back(&object.events, mln_engine.Gesture_Event_Single_Tap{id = 2, position = {20.0, 21.0}})
		queue.push_back(&object.events, mln_engine.Gesture_Event_Long_Press{id = 3, position = {30.0, 31.0}})
		queue.push_back(&object.events, mln_engine.Gesture_Event_Double_Tap{id = 4, position = {40.0, 41.0}})
		queue.push_back(&object.events, mln_engine.Gesture_Event_Two_Finger_Tap{position = {50.0, 51.0}})
		queue.push_back(
			&object.events,
			mln_engine.Gesture_Event_Drag_Pending{id = 6, origin = {60.0, 61.0}, position = {62.0, 63.0}},
		)
	}

	_, first := handle(recognizer, down(7, 24.0, 20.0, .PAN, {}), 0.0)
	if !testing.expect_value(t, first.event_count, 4) {
		return
	}
	testing.expect_value(t, first.events[0].type, mln_gesture_event_type.TAP)
	expect_tap(t, first.events[0].data.tap, 1, 10.0, 11.0)
	testing.expect_value(t, first.events[1].type, mln_gesture_event_type.SINGLE_TAP)
	expect_tap(t, first.events[1].data.single_tap, 2, 20.0, 21.0)
	testing.expect_value(t, first.events[2].type, mln_gesture_event_type.LONG_PRESS)
	expect_tap(t, first.events[2].data.long_press, 3, 30.0, 31.0)
	testing.expect_value(t, first.events[3].type, mln_gesture_event_type.DOUBLE_TAP)
	expect_tap(t, first.events[3].data.double_tap, 4, 40.0, 41.0)

	_, second := handle(recognizer, pointer(.POINTER_UP, 7, 24.0, 20.0), 50.0)
	if !testing.expect_value(t, second.event_count, 3) {
		return
	}
	testing.expect_value(t, second.events[0].type, mln_gesture_event_type.TWO_FINGER_TAP)
	expect_tap(t, second.events[0].data.two_finger_tap, 0, 50.0, 51.0)
	testing.expect_value(t, second.events[1].type, mln_gesture_event_type.DRAG_PENDING)
	pending := second.events[1].data.drag_pending
	testing.expect_value(t, pending.id, 6)
	testing.expect_value(t, pending.origin, point(60.0, 61.0))
	testing.expect_value(t, pending.position, point(62.0, 63.0))
	testing.expect_value(t, second.events[2].type, mln_gesture_event_type.TAP)
	expect_tap(t, second.events[2].data.tap, 7, 24.0, 20.0)
	testing.expect_value(t, tick(recognizer, 60.0).event_count, 0)

	tests_dispose(recognizer)
	release_map(map_)
	release(runtime_)
}

// A result has the box that a box zoom draws, from where the pointer went down
// to where it is.
@(test)
port__gesture__a_result_has_the_box_of_a_box_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	recognizer := created_recognizer(map_, nil)

	_, result := handle(recognizer, down(1, 4.0, 6.0, .BOX_ZOOM, {}), 0.0)
	testing.expect(t, !result.box_zoom_active)
	testing.expect_value(t, result.box_zoom, mln_screen_box{})
	_, result = handle(recognizer, pointer(.POINTER_MOVE, 1, 28.0, 25.0), 16.0)
	testing.expect(t, result.handled)
	testing.expect(t, result.box_zoom_active)
	testing.expect_value(t, result.box_zoom, mln_screen_box{min = point(4.0, 6.0), max = point(28.0, 25.0)})
	_, result = handle(recognizer, pointer(.POINTER_CANCEL, 1, 28.0, 25.0), 32.0)
	testing.expect(t, !result.box_zoom_active)
	testing.expect_value(t, result.box_zoom, mln_screen_box{})

	tests_dispose(recognizer)
	release_map(map_)
	release(runtime_)
}
