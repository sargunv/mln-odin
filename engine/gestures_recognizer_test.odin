#+test
package mln_engine

// The rig that the recognizer's test files share.

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The rig holds the transform's clock and moves it a frame at a time: each
// frame samples the animations 16 ms after the one before, and commands
// start at the latest frame's time, however slowly the test runs. The
// rig's camera is a bare transform (`Test_Camera`), which needs no renderer.

// A transform as the recognizer's camera. It keeps each camera change, notch,
// and release that ran. Free it with `test_camera_destroy`.
@(private)
Test_Camera :: struct {
	gesture_camera: Gesture_Camera,
	transform:      Transform, // Owned.
	changes:        [dynamic]Camera_Change, // Owned.
	notches:        [dynamic]Camera_Notch, // Owned.
	// The last release handed to the transform.
	released:       Maybe(Camera_Release),
}

@(private)
test_camera_destroy :: proc(self: ^Test_Camera) {
	transform_destroy(&self.transform)
	delete(self.changes)
	delete(self.notches)
	self^ = {}
}

@(private)
test_camera_camera :: proc(self: ^Test_Camera) -> Camera_Options {
	return transform_camera_options(&self.transform)
}

@(private)
test_camera_detents :: proc(self: ^Test_Camera, detents: Camera_Detents) {
	err := transform_set_detents(&self.transform, detents)
	fmt.assertf(err == nil, "detents refused: %v", detents)
}

// Takes what the transform reported.
@(private)
test_camera_take_events :: proc(self: ^Test_Camera) {
	for event in transform_drain_events(&self.transform) {
		#partial switch e in event {
		case Camera_Notch:
			append(&self.notches, e)
		case Transform_Event_Camera_Will_Change:
			append(&self.changes, Camera_Change(e))
		case:
		}
	}
}

@(private = "file", rodata)
test_camera_vtable := Gesture_Camera_VTable {
	zoom_headroom      = test_camera_zoom_headroom,
	camera_for_box     = test_camera_camera_for_box,
	apply_camera_delta = test_camera_apply_camera_delta,
	update_camera      = test_camera_update_camera,
}

@(private = "file")
test_camera_zoom_headroom :: proc(self: ^Gesture_Camera) -> (to_min, to_max: f64) {
	self := container_of(self, Test_Camera, "gesture_camera")
	return transform_state_zoom_headroom(&self.transform.state)
}

@(private = "file")
test_camera_camera_for_box :: proc(
	self: ^Gesture_Camera,
	a, b: Screen_Coordinate,
) -> (
	center: mln_style.Lat_Lng,
	zoom: f64,
	ok: bool,
) {
	self := container_of(self, Test_Camera, "gesture_camera")
	converter := View_Converter {
		view = view_clone(&self.transform.state.view),
	}
	defer view_converter_destroy(&converter)
	return view_converter_camera_for_box(&converter, a, b)
}

@(private = "file")
test_camera_apply_camera_delta :: proc(self: ^Gesture_Camera, delta: ^Camera_Delta) {
	self := container_of(self, Test_Camera, "gesture_camera")
	if release, ok := delta.release.?; ok {
		self.released = release
	}
	_, err := transform_apply_camera_delta(&self.transform, delta)
	fmt.assertf(err == nil, "%v", err)
	test_camera_take_events(self)
}

@(private = "file")
test_camera_update_camera :: proc(self: ^Gesture_Camera, update: ^Camera_Update) {
	self := container_of(self, Test_Camera, "gesture_camera")
	transform_update_camera(&self.transform, update)
	test_camera_take_events(self)
}

@(private = "file")
location :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
	lat_lng, err := mln_style.lat_lng_make(lat, lon)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lon)
	return lat_lng
}

@(private, require_results)
transform :: proc() -> Transform {
	transform := transform_make(.Height_Only)
	err := transform_resize(&transform, {800, 600})
	fmt.assertf(err == nil, "the size is refused")
	transform_jump_to(&transform, &Camera_Options{center = location(35.68, 139.7), zoom = 12.0})
	return transform
}

@(private)
p :: proc(x, y: f64) -> Screen_Coordinate {
	return {x, y}
}

@(private)
distance :: proc(a, b: Screen_Coordinate) -> f64 {
	return support.hypot(a.x - b.x, a.y - b.y)
}

@(private)
ROTATE :: Modes {
	rotate   = true,
	box_zoom = false,
	zoom_out = false,
}
@(private)
BOX :: Modes {
	rotate   = false,
	box_zoom = true,
	zoom_out = false,
}

// A discrete delta, as a host maps a wheel's `n` detents: a third of a level
// each, scrolling down zooming out.
@(private)
detents :: proc(at: Screen_Coordinate, n: f64) -> Input {
	return zoom_delta(at, true, -n / 3.0)
}

// A continuous delta, as a host maps a trackpad's scroll: 1/300 level per
// pixel, scrolling down zooming out.
@(private)
pixels :: proc(at: Screen_Coordinate, px: f64) -> Input {
	return zoom_delta(at, false, -px / 300.0)
}

@(private)
zoom_delta :: proc(position: Screen_Coordinate, discrete: bool, zoom: f64) -> Input {
	return Input_Delta {
		anchor = position,
		discrete = discrete,
		pan = p(0.0, 0.0),
		zoom = zoom,
		bearing = 0.0,
		pitch = 0.0,
	}
}

// A discrete delta that pans, turns or tilts, as a host maps a key.
@(private)
key :: proc(pan: Screen_Coordinate, bearing, pitch: f64) -> Input {
	return Input_Delta{anchor = nil, discrete = true, pan = pan, zoom = 0.0, bearing = bearing, pitch = pitch}
}

// Free it with `rig_destroy`.
@(private)
Rig :: struct {
	input: Gesture_Recognizer(Test_Camera), // Owned.
	now:   f64,
	time:  time.Tick,
}

@(private, require_results)
rig_make :: proc() -> Rig {
	options := GESTURE_OPTIONS_DEFAULT
	return rig_with(&options)
}

@(private, require_results)
rig_with :: proc(options: ^Gesture_Options) -> Rig {
	moved := transform()
	clock := transform_frame_clock(&moved)
	defer transform_frame_clock_destroy(&clock)
	time_ := hold_clock(&clock)
	_ = transform_drain_events(&moved)
	camera := Test_Camera {
		gesture_camera = {vtable = &test_camera_vtable},
		transform = moved,
		changes = make([dynamic]Camera_Change),
		notches = make([dynamic]Camera_Notch),
		released = nil,
	}
	input, err := gesture_recognizer_with_options(camera, options^, test_camera_destroy)
	fmt.assertf(err == nil, "the options are out of range: %v", err)
	return Rig{input = input, now = 1000.0, time = time_}
}

@(private)
rig_destroy :: proc(self: ^Rig) {
	gesture_recognizer_destroy(&self.input)
	self^ = {}
}

@(private)
rig_center :: proc(self: ^Rig) -> mln_style.Lat_Lng {
	return test_camera_camera(&self.input.camera).center.?
}

@(private)
rig_zoom :: proc(self: ^Rig) -> f64 {
	return test_camera_camera(&self.input.camera).zoom.?
}

@(private)
rig_bearing :: proc(self: ^Rig) -> f64 {
	return test_camera_camera(&self.input.camera).bearing.?
}

@(private)
rig_pitch :: proc(self: ^Rig) -> f64 {
	return test_camera_camera(&self.input.camera).pitch.?
}

@(private)
rig_unproject :: proc(self: ^Rig, at: Screen_Coordinate) -> mln_style.Lat_Lng {
	at := at
	ground, err := transform_screen_coordinate_to_lat_lng(&self.input.camera.transform, &at, .Unwrapped)
	fmt.assertf(err == nil, "%v has no location", at)
	return ground
}

@(private)
rig_project :: proc(self: ^Rig, ground: mln_style.Lat_Lng) -> Screen_Coordinate {
	ground := ground
	return transform_lat_lng_to_screen_coordinate(&self.input.camera.transform, &ground)
}

@(private)
rig_send :: proc(self: ^Rig, input: Input) {
	gesture_recognizer_handle(&self.input, input, self.now)
}

@(private)
rig_down :: proc(self: ^Rig, id: u32, kind: Pointer_Kind, x, y: f64) {
	rig_down_action(self, id, kind, x, y, .Pan, pointer_flags_for_kind(kind))
}

@(private)
rig_down_action :: proc(
	self: ^Rig,
	id: u32,
	kind: Pointer_Kind,
	x, y: f64,
	drag_action: Drag_Action,
	flags: Pointer_Flags,
) {
	rig_send(
		self,
		Input_Pointer_Down{id = id, kind = kind, position = p(x, y), drag_action = drag_action, flags = flags},
	)
}

@(private)
rig_down_with :: proc(self: ^Rig, id: u32, kind: Pointer_Kind, x, y: f64, modes: Modes) {
	drag_action: Drag_Action
	if modes.rotate {
		drag_action = .Rotate
	} else if modes.box_zoom {
		drag_action = .Box_Zoom
	} else {
		drag_action = .Pan
	}
	flags := pointer_flags_for_kind(kind)
	flags.zoom_out = modes.zoom_out
	rig_down_action(self, id, kind, x, y, drag_action, flags)
}

@(private)
rig_to :: proc(self: ^Rig, id: u32, x, y: f64) {
	rig_send(self, Input_Pointer_Move{id = id, position = p(x, y)})
}

@(private)
rig_up :: proc(self: ^Rig, id: u32, x, y: f64) {
	rig_send(self, Input_Pointer_Up{id = id, position = p(x, y)})
}

// One update of a pinch the platform recognized around (200, 200), as a
// host sends it: scaling by `scale` and turning the fingers `rotation`
// degrees clockwise.
@(private)
rig_pinch :: proc(self: ^Rig, scale, rotation: f64) {
	anchor, pan := p(200.0, 200.0), p(0.0, 0.0)
	rig_send(
		self,
		Input_Delta {
			anchor = anchor,
			discrete = false,
			pan = pan,
			zoom = support.log2(scale),
			bearing = -rotation,
			pitch = 0.0,
		},
	)
}

// A scroll the platform recognized, as Android Auto's `onScroll`: the
// content moves `dx` px right, at once.
@(private)
rig_scroll :: proc(self: ^Rig, dx: f64) {
	rig_send(
		self,
		Input_Delta{anchor = nil, discrete = false, pan = p(dx, 0.0), zoom = 0.0, bearing = 0.0, pitch = 0.0},
	)
}

@(private)
rig_delta_end :: proc(self: ^Rig, fling: Maybe(Fling)) -> bool {
	return gesture_recognizer_handle(&self.input, Input_Delta_End{fling = fling}, self.now)
}

// One display frame: 16 ms on, for the recognizer and the transform.
// Returns whether either needs another.
@(private)
rig_frame :: proc(self: ^Rig) -> bool {
	self.now += 16.0
	gesture := gesture_recognizer_tick(&self.input, self.now) != nil
	self.time = time.tick_add(self.time, 16 * time.Millisecond)
	transform_update_transitions(&self.input.camera.transform, self.time)
	clock := transform_frame_clock(&self.input.camera.transform)
	defer transform_frame_clock_destroy(&clock)
	transform_frame_clock_hold(&clock, self.time)
	test_camera_take_events(&self.input.camera)
	return gesture || transform_in_transition(&self.input.camera.transform)
}

// Runs frames until nothing moves; returns how many.
@(private)
rig_settle :: proc(self: ^Rig) -> u32 {
	frames: u32 = 0
	for rig_frame(self) {
		frames += 1
		fmt.assertf(frames < 1000, "settles")
	}
	return frames
}

// A mouse drag from `x` to the right at `speed` px per 16 ms move,
// released at once; returns where the ground under its start ends up
// once everything settles, relative to the release point.
@(private)
rig_fling :: proc(self: ^Rig, x, speed: f64) -> f64 {
	ground := rig_unproject(self, p(x, 300.0))
	rig_down(self, 1, .Mouse, x, 300.0)
	at := x
	for _ in 0 ..< 8 {
		self.now += 16.0
		at += speed
		rig_to(self, 1, at, 300.0)
	}
	rig_up(self, 1, at, 300.0)
	rig_settle(self)
	return rig_project(self, ground).x - at
}

// The pan friction's glide from `speed` px/s: (v − 10 px/s) / (ln 2 / 140 ms).
@(private)
recognizer_test_glide :: proc(speed: f64) -> f64 {
	return (speed - 10.0) / (f64(math.LN2) / f64(0.14))
}

// A rig on the globe, centered at `latitude`. Free it with `rig_destroy`.
@(private, require_results)
globe_rig :: proc(latitude, zoom, pitch: f64) -> Rig {
	rig := rig_make()
	transform_set_projection(&rig.input.camera.transform, view_projection_vertical_perspective())
	transform_jump_to(
		&rig.input.camera.transform,
		&Camera_Options{center = location(latitude, 20.0), zoom = zoom, pitch = pitch},
	)
	return rig
}

// The points from `from` to `to`, at most `step` px apart. Returns memory from
// `allocator`; free it with `delete`.
@(private, require_results)
line :: proc(from, to: Screen_Coordinate, step: f64, allocator := context.allocator) -> []Screen_Coordinate {
	steps := math.ceil(distance(from, to) / step)
	points := make([dynamic]Screen_Coordinate, allocator)
	for i in 0 ..= support.saturating_cast(u32, steps) {
		t := f64(i) / steps
		append(&points, p(from.x + (to.x - from.x) * t, from.y + (to.y - from.y) * t))
	}
	return points[:]
}

// Taps at `x, y`, presses there again and drags `dy` down in 16 px moves a
// frame apart, then holds still before lifting, or lifts at once to glide.
@(private)
tap_drag :: proc(rig: ^Rig, x, y, dy: f64, glide: bool) {
	rig_down(rig, 1, .Touch, x, y)
	rig_up(rig, 1, x, y)
	rig.now += 150.0
	rig_down(rig, 1, .Touch, x, y)
	at := y
	for abs(at - y) < abs(dy) {
		rig.now += 16.0
		at += 16.0 * support.signum(dy)
		rig_to(rig, 1, x, at)
		rig_frame(rig)
	}
	if !glide {
		rig.now += 300.0
	}
	rig_up(rig, 1, x, at)
	rig_settle(rig)
}

// `EASE` is what `unit_bezier_make` gives for its control points.
@(test)
port__gestures__recognizer__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, EASE, mln_style.unit_bezier_make(EASE_X1, EASE_Y1, EASE_X2, EASE_Y2))
}

// The caller owns the camera, and nothing else is left to free.
@(test)
port__gestures__recognizer__into_camera_gives_the_camera_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	rig_down(&rig, 1, .Mouse, 200.0, 300.0)
	rig_to(&rig, 1, 260.0, 300.0)
	center := rig_center(&rig)
	camera := gesture_recognizer_into_camera(rig.input)
	rig = {}
	defer test_camera_destroy(&camera)
	testing.expect_value(t, test_camera_camera(&camera).center, center)
	testing.expect(t, len(camera.changes) > 0)
}

// A refusal frees the camera it was given.
@(test)
port__gestures__recognizer__refused_options_drop_the_camera_and_say_why :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.metrics.touch_slop = -1.0
	camera := Test_Camera {
		gesture_camera = {vtable = &test_camera_vtable},
		transform = transform(),
		changes = make([dynamic]Camera_Change),
		notches = make([dynamic]Camera_Notch),
	}
	_, err := gesture_recognizer_with_options(camera, options, test_camera_destroy)
	b := strings.builder_make(context.temp_allocator)
	invalid_gesture_options_format(&b, err)
	testing.expect_value(t, strings.to_string(b), "gesture metric touch_slop must be finite and not negative")
}

// Scripts of inputs, answered as the oracle's recognizer answers them.

// A camera that writes down what the recognizer asks of it.
@(private = "file")
Recorder :: struct {
	gesture_camera: Gesture_Camera,
	headroom:       [2]f64,
	out:            ^strings.Builder,
}

@(private = "file", rodata)
recorder_vtable := Gesture_Camera_VTable {
	zoom_headroom      = recorder_zoom_headroom,
	camera_for_box     = recorder_camera_for_box,
	apply_camera_delta = recorder_apply_camera_delta,
	update_camera      = recorder_update_camera,
}

@(private = "file")
recorder_zoom_headroom :: proc(self: ^Gesture_Camera) -> (to_min, to_max: f64) {
	self := container_of(self, Recorder, "gesture_camera")
	return self.headroom[0], self.headroom[1]
}

// Finds no camera for a box that starts right of x = 500.
@(private = "file")
recorder_camera_for_box :: proc(
	self: ^Gesture_Camera,
	a, b: Screen_Coordinate,
) -> (
	center: mln_style.Lat_Lng,
	zoom: f64,
	ok: bool,
) {
	if a.x > 500 {
		return
	}
	err: mln_style.Error
	center, err = mln_style.lat_lng_make(a.y / 100, a.x / 100)
	return center, (b.x - a.x) / 100 + (b.y - a.y) / 10, err == nil
}

@(private = "file")
recorder_apply_camera_delta :: proc(self: ^Gesture_Camera, delta: ^Camera_Delta) {
	out := container_of(self, Recorder, "gesture_camera").out
	fmt.sbprintf(out, "> delta %d", int(delta.phase))
	put_point(out, "offset", delta.offset)
	put_number(out, "scale", delta.scale)
	put_number(out, "bearing", delta.bearing)
	put_number(out, "pitch", delta.pitch)
	put_point(out, "anchor", delta.anchor)
	put_animation(out, &delta.animation)
	if id, ok := delta.interrupt_only.?; ok {
		fmt.sbprintf(out, " only %d", id)
	}
	if delta.discrete {
		strings.write_string(out, " discrete")
	}
	if r, ok := delta.release.?; ok {
		strings.write_string(out, " release ")
		for on in ([?]bool{r.axes.pan, r.axes.zoom, r.axes.bearing, r.axes.pitch, r.inferred}) {
			strings.write_byte(out, '1' if on else '0')
		}
		put_point(out, "pan", r.pan)
		put_point(out, "at", r.pan_anchor)
		put_number(out, "zoom", r.zoom)
		put_point(out, "at", r.zoom_anchor)
		put_number(out, "bearing", r.bearing)
		put_point(out, "at", r.bearing_anchor)
		put_number(out, "pitch", r.pitch)
		put_point(out, "at", r.pitch_anchor)
	}
	strings.write_byte(out, '\n')
}

@(private = "file")
recorder_update_camera :: proc(self: ^Gesture_Camera, update: ^Camera_Update) {
	out := container_of(self, Recorder, "gesture_camera").out
	fmt.sbprintf(out, "> update %d %d", int(update.mode), int(update.phase))
	if center, ok := update.camera.center.?; ok {
		put_point(out, "center", Screen_Coordinate{center.lon, center.lat})
	}
	put_number(out, "zoom", update.camera.zoom)
	put_number(out, "bearing", update.camera.bearing)
	put_number(out, "pitch", update.camera.pitch)
	put_animation(out, &update.animation)
	strings.write_byte(out, '\n')
}

@(private = "file")
put_value :: proc(out: ^strings.Builder, value: f64) {
	if math.is_nan(value) {
		strings.write_string(out, " nan")
	} else if abs(value) >= 1e15 {
		strings.write_string(out, " huge" if value > 0 else " -huge")
	} else {
		strings.write_byte(out, ' ')
		support.write_rust_display_f64(out, value)
	}
}

@(private = "file")
put_number :: proc(out: ^strings.Builder, name: string, value: Maybe(f64)) {
	if v, ok := value.?; ok {
		fmt.sbprintf(out, " %s", name)
		put_value(out, v)
	}
}

@(private = "file")
put_point :: proc(out: ^strings.Builder, name: string, value: Maybe(Screen_Coordinate)) {
	if v, ok := value.?; ok {
		fmt.sbprintf(out, " %s", name)
		put_value(out, v.x)
		put_value(out, v.y)
	}
}

@(private = "file")
put_animation :: proc(out: ^strings.Builder, animation: ^Animation_Options) {
	if d, ok := animation.duration.?; ok {
		put_number(out, "duration", time.duration_seconds(d) * 1000)
	}
	put_number(out, "velocity", animation.velocity)
	put_number(out, "min_zoom", animation.min_zoom)
	if d, ok := animation.max_duration.?; ok {
		put_number(out, "max_duration", time.duration_seconds(d) * 1000)
	}
	if easing, ok := animation.easing.?; ok {
		put_number(out, "easing", mln_style.unit_bezier_solve(&easing, 0.3, 1e-9))
	}
	if id, ok := animation.transition_id.?; ok {
		fmt.sbprintf(out, " id %d", id)
	}
}

// A script's recognizer, the options it has set and the time.
@(private = "file")
Session :: struct {
	recognizer: Gesture_Recognizer(Recorder), // Owned.
	options:    Gesture_Options,
	now:        f64,
}

// Applies the options that `op` sets. Whether it set some.
@(private = "file")
apply_options :: proc(options: ^Gesture_Options, op: string, a: []f64) -> bool {
	ms :: proc(v: f64) -> time.Duration {
		return time.Duration(v) * time.Millisecond
	}
	g, m := &options.gestures, &options.metrics
	switch op {
	case "axes":
		options.axes = {
			pan     = a[0] != 0,
			zoom    = a[1] != 0,
			bearing = a[2] != 0,
			pitch   = a[3] != 0,
		}
	case "drag":
		g.drag = {
			pan                   = a[0] != 0,
			rotate_bearing_per_px = a[1],
			rotate_pitch_per_px   = a[2],
			rotate_anchor         = Gesture_Anchor(a[3]),
		}
	case "pinch":
		g.pinch = {
			pan                = a[0] != 0,
			zoom               = a[1] != 0,
			rotate             = a[2] != 0,
			pitch              = a[3] != 0,
			rotate_during_zoom = a[4] != 0,
			zoom_anchor        = Gesture_Anchor(a[5]),
			rotate_anchor      = Gesture_Anchor(a[6]),
			pitch_per_px       = a[7],
		}
	case "tap_drag":
		g.tap_drag = {
			enabled     = a[0] != 0,
			zoom_per_px = a[1],
			anchor      = Gesture_Anchor(a[2]),
		}
	case "double_tap":
		g.double_tap = {
			enabled     = a[0] != 0,
			zoom_levels = a[1],
			anchor      = Gesture_Anchor(a[2]),
		}
	case "two_finger_tap":
		g.two_finger_tap = {
			enabled     = a[0] != 0,
			zoom_levels = a[1],
			anchor      = Gesture_Anchor(a[2]),
		}
	case "box_zoom":
		g.box_zoom = {
			enabled  = a[0] != 0,
			duration = ms(a[1]),
		}
	case "deltas":
		g.deltas = {
			step_duration = ms(a[0]),
			max_step_zoom = a[1],
			idle          = ms(a[2]),
		}
	case "metrics":
		m^ = {
			touch_slop             = a[0],
			pointer_slop           = a[1],
			double_tap_slop        = a[2],
			double_tap_interval    = ms(a[3]),
			long_press             = ms(a[4]),
			pinch_zoom_threshold   = a[5],
			pinch_rotate_threshold = a[6],
			pinch_pitch_slop       = a[7],
		}
	case:
		return false
	}
	return true
}

// The input that `op` names; `ok` is false when it names none.
@(private = "file")
read_input :: proc(op: string, a: []f64) -> (input: Input, ok: bool) {
	maybe_at :: proc(a: []f64) -> Maybe(Screen_Coordinate) {
		if len(a) == 0 {
			return nil
		}
		return Screen_Coordinate{a[0], a[1]}
	}
	switch op {
	case "modes":
		input = Modes {
			rotate   = a[0] != 0,
			box_zoom = a[1] != 0,
			zoom_out = a[2] != 0,
		}
	case "down":
		input = Input_Pointer_Down {
			id = support.saturating_cast(u32, a[0]),
			kind = Pointer_Kind(a[1]),
			position = {a[2], a[3]},
			drag_action = Drag_Action(a[4]),
			flags = {allow_pinch = a[5] != 0, allow_tap_drag = a[6] != 0, zoom_out = a[7] != 0},
		}
	case "move":
		input = Input_Pointer_Move {
			id       = support.saturating_cast(u32, a[0]),
			position = {a[1], a[2]},
		}
	case "up":
		input = Input_Pointer_Up {
			id       = support.saturating_cast(u32, a[0]),
			position = {a[1], a[2]},
		}
	case "cancel":
		input = Input_Pointer_Cancel {
			id = support.saturating_cast(u32, a[0]),
		}
	case "delta":
		input = Input_Delta {
			discrete = a[0] != 0,
			pan      = {a[1], a[2]},
			zoom     = a[3],
			bearing  = a[4],
			pitch    = a[5],
			anchor   = maybe_at(a[6:]),
		}
	case "end":
		input = Input_Delta_End{}
	case "fling":
		input = Input_Delta_End {
			fling = Fling{pan = {a[0], a[1]}, zoom = a[2], bearing = a[3], pitch = a[4], anchor = maybe_at(a[5:])},
		}
	case "stop":
		input = Input_Delta_Cancel{}
	case "decide":
		input = Input_Drag_Decision {
			id          = support.saturating_cast(u32, a[0]),
			drag_action = Drag_Action(a[1]),
		}
	case "confirm":
		input = Input_Confirm_Tap {
			id = support.saturating_cast(u32, a[0]),
		}
	case:
		return {}, false
	}
	return input, true
}

// A host's command to the parts of the camera that `a` turns on.
@(private = "file")
step_to :: proc(recognizer: ^Gesture_Recognizer(Recorder), a: []f64) {
	update := Camera_Update {
		mode = .Fly,
		animation = {velocity = 1.5},
		phase = .Cancel,
	}
	if a[0] != 0 {
		center, err := mln_style.lat_lng_make(10, 20)
		assert(err == nil)
		update.camera.center = center
	}
	if a[1] != 0 {
		update.camera.zoom = 11
	}
	if a[2] != 0 {
		update.camera.bearing = 12
	}
	if a[3] != 0 {
		update.camera.pitch = 13
	}
	gesture_recognizer_step_to(recognizer, &update)
}

@(private = "file")
put_event :: proc(out: ^strings.Builder, event: Gesture_Event) {
	put :: proc(out: ^strings.Builder, name: string, id: u32, position: Screen_Coordinate) {
		fmt.sbprintf(out, " %s %d", name, id)
		put_point(out, "at", position)
	}
	switch e in event {
	case Gesture_Event_Tap:
		put(out, "tap", e.id, e.position)
	case Gesture_Event_Single_Tap:
		put(out, "single_tap", e.id, e.position)
	case Gesture_Event_Long_Press:
		put(out, "long_press", e.id, e.position)
	case Gesture_Event_Double_Tap:
		put(out, "double_tap", e.id, e.position)
	case Gesture_Event_Two_Finger_Tap:
		put(out, "two_finger_tap", 0, e.position)
	case Gesture_Event_Drag_Pending:
		put_point(out, "from", e.origin)
		put(out, "drag_pending", e.id, e.position)
	}
}

// Runs one line of a script and writes what it did to `out`.
@(private = "file")
run_line :: proc(session: ^Session, op: string, a: []f64, out: ^strings.Builder) {
	r := &session.recognizer
	switch op {
	case "at":
		session.now = a[0]
		return
	case "headroom":
		r.camera.headroom = {a[0], a[1]}
		return
	}
	if apply_options(&session.options, op, a) {
		err := gesture_recognizer_set_options(r, session.options)
		strings.write_string(out, "= ")
		if err == nil {
			strings.write_string(out, "set")
		} else {
			invalid_gesture_options_format(out, err)
		}
		strings.write_byte(out, '\n')
		return
	}
	used := "-"
	if input, ok := read_input(op, a); ok {
		used = "1" if gesture_recognizer_handle(r, input, session.now) else "0"
	} else if op == "tick" {
		next := gesture_recognizer_tick(r, session.now)
		used = "1" if next == gesture_recognizer_next_tick(r) else "0"
	} else {
		fmt.assertf(op == "step_to", "no such operation: %s", op)
		step_to(r, a)
	}
	fmt.sbprintf(out, "= %s %s", used, "active" if gesture_recognizer_pointer_gesture_active(r) else "-")
	if next, ok := gesture_recognizer_next_tick(r).?; ok {
		switch at in next {
		case Next_Tick_Frame:
			strings.write_string(out, " frame")
		case f64:
			put_number(out, "tick", at)
		}
	}
	if box, ok := gesture_recognizer_box_zoom(r).?; ok {
		put_point(out, "box", box[0])
		put_point(out, "to", box[1])
	}
	events := gesture_recognizer_take_events(r)
	defer delete(events)
	for event in events {
		put_event(out, event)
	}
	strings.write_byte(out, '\n')
}

// Scripts of pointers, deltas, decisions, options and ticks move the camera,
// time their ticks and report their events as the oracle's do
// (testdata/engine-gestures-01/README.md).
@(test)
port__gestures__recognizer__scripts_match_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/engine-gestures-01/scripts.txt")
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.fail_now(t, path)
	}
	defer delete(data)

	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	start :: proc(out: ^strings.Builder) -> Session {
		return Session {
			recognizer = gesture_recognizer_make(
				Recorder{gesture_camera = {vtable = &recorder_vtable}, headroom = {-30, 30}, out = out},
				nil,
			),
			options = GESTURE_OPTIONS_DEFAULT,
		}
	}
	session := start(&out)
	defer gesture_recognizer_destroy(&session.recognizer)

	text := string(data)
	name, op_line: string
	scripts, failed := 0, false
	for line in support.lines_next(&text) {
		if line == "" {
			continue
		}
		if line[0] == '>' || line[0] == '=' {
			// What the last operation did, line by line.
			if failed {
				continue
			}
			answer := string(out.buf[:])
			first, _, _ := strings.partition(answer, "\n")
			if !testkit.golden_text(first, line) {
				testing.expectf(t, false, "%s, at %v, %s:\n%s\nnot\n%s", name, session.now, op_line, first, line)
				failed = true
				continue
			}
			remove_range(&out.buf, 0, len(first) + 1)
			continue
		}
		if len(out.buf) > 0 && !failed {
			testing.expectf(t, false, "%s, at %v, %s: also\n%s", name, session.now, op_line, string(out.buf[:]))
			failed = true
		}
		strings.builder_reset(&out)
		op_line = line
		words := strings.split(line, " ", context.temp_allocator)
		if words[0] == "script" {
			gesture_recognizer_destroy(&session.recognizer)
			session = start(&out)
			name = words[1]
			scripts, failed = scripts + 1, false
			continue
		}
		a := make([dynamic]f64, 0, 8, context.temp_allocator)
		for word in words[1:] {
			switch word {
			case "-": // An anchor that isn't set, always the last argument.
			case "nan":
				append(&a, math.nan_f64())
			case "inf":
				append(&a, math.INF_F64)
			case "-inf":
				append(&a, math.NEG_INF_F64)
			case:
				value, ok := strconv.parse_f64(word)
				fmt.assertf(ok, "%q is no number", word)
				append(&a, value)
			}
		}
		run_line(&session, words[0], a[:], &out)
	}
	testing.expect(t, scripts > 0)
	testing.expectf(t, len(out.buf) == 0 || failed, "%s: also\n%s", name, string(out.buf[:]))
}

// A recognizer that leaves the map's other animations alone interrupts only its
// own when a gesture begins, and when one is cancelled.
@(test)
port__gestures__recognizer__a_cancelled_gesture_interrupts_only_its_own_animations :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := strings.builder_make()
	defer strings.builder_destroy(&out)
	options := GESTURE_OPTIONS_DEFAULT
	options.interrupt_animations = false
	options.transition_id = 7
	recognizer, err := gesture_recognizer_with_options(
		Recorder{gesture_camera = {vtable = &recorder_vtable}, headroom = {-30, 30}, out = &out},
		options,
		nil,
	)
	testing.expect_value(t, err, nil)
	defer gesture_recognizer_destroy(&recognizer)
	gesture_recognizer_handle(&recognizer, Input_Pointer_Down{id = 1, kind = .Mouse}, 0)
	gesture_recognizer_handle(&recognizer, Input_Pointer_Cancel{id = 1}, 16)
	testing.expect_value(t, strings.to_string(out), "> delta 1 only 7\n> delta 4 id 7 only 7\n")
}
