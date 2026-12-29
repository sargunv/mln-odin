package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:c/libc"
import "core:math"
import "core:math/linalg"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Shared gesture recognizer turning pointers, touch pinches, and deltas into
// camera calls on a `Gesture_Camera`.

// CSS `ease` control points for discrete step eases and box zooms.
@(private)
EASE_X1 :: f64(0.25)
@(private)
EASE_Y1 :: f64(0.1)
@(private)
EASE_X2 :: f64(0.25)
@(private)
EASE_Y2 :: f64(1.0)
// `mln_style.unit_bezier_make` of the four, precomputed:
// `port__gestures__recognizer__const_asserts` recomputes it.
@(private)
EASE :: mln_style.Unit_Bezier {
	cx = 0.75,
	bx = -0.75,
	ax = 1.0,
	cy = 0.30000000000000004,
	by = 2.4000000000000004,
	ay = -1.7000000000000004,
}
// Window after a pinch drops to one finger during which the staged release
// carries over and the remaining finger's lift motion is ignored.
@(private = "file")
STAGED_RELEASE_MS :: f64(100.0)
// Time before two fingers decide they are not tilting when only one moves.
@(private = "file")
PITCH_DECIDE_MS :: f64(100.0)
// Handle length for retargeted step eases preserving instantaneous slope.
@(private = "file")
STEP_EASE_HANDLE :: f64(0.27)
@(private = "file")
STEP_EASE_DONE :: f64(1e-9)
// Maximum buffered moves kept while `Mode_Pending_Drag` waits on the host.
@(private = "file")
MAX_PENDING_MOVES :: 256

// Five camera motion channels: `[pan.x, pan.y, zoom, bearing, pitch]`.
@(private = "file")
PARTS :: 5
@(private = "file")
PAN_X :: 0
@(private = "file")
PAN_Y :: 1
@(private = "file")
ZOOM :: 2
@(private = "file")
BEARING :: 3
@(private = "file")
PITCH :: 4

@(private = "file")
Anchored_Parts :: [PARTS]Anchored_Parts_Part

// A part's amount, and the point it holds in place, nil for the camera's
// center.
@(private = "file")
Anchored_Parts_Part :: struct {
	amount: f64,
	anchor: Maybe([2]f64),
}

@(private = "file")
scalar_parts :: proc(axis: Camera_Axis, value: f64, anchor: Maybe([2]f64)) -> Anchored_Parts {
	parts: Anchored_Parts
	parts[ZOOM + camera_axis_index(axis)] = {value, anchor}
	return parts
}

@(private = "file")
Pointer :: struct {
	id:          u32,
	kind:        Pointer_Kind,
	position:    [2]f64,
	down:        [2]f64,
	down_at:     f64,
	drag_action: Drag_Action,
	flags:       Pointer_Flags,
}

@(private = "file")
Pinch :: struct {
	start:         [2][2]f64,
	last:          [2][2]f64,
	min_diameter:  f64,
	can_transform: bool,
	admitted:      bool,
	claimed:       bool,
	zooming:       bool,
	rotating:      bool,
	// Undecided (nil), tilting (true), or pinch/twist (false).
	pitch:         Maybe(bool),
	single_since:  Maybe(f64),
	panning:       bool,
	tap:           bool,
}

@(private = "file")
pinch_start :: proc(
	pointers: []Pointer,
	options: ^Gesture_Options,
	already_claimed: bool,
	from_press: bool,
	now: f64,
) -> Pinch {
	// A pinch starts from the two pointers that `gesture_recognizer_down`
	// counted.
	a, b := pointers[0].position, pointers[1].position
	vector := b - a
	can_transform := pointers[0].flags.allow_pinch && pointers[1].flags.allow_pinch
	pitch_on := can_transform && options.axes.pitch && options.gestures.pinch.pitch
	continue_pan := already_claimed && can_transform && options.axes.pan && options.gestures.pinch.pan
	pitch: Maybe(bool)
	if !pitch_on || continue_pan || abs(vector.y) > abs(vector.x) {
		pitch = false
	}
	return {
		start = {a, b},
		last = {a, b},
		min_diameter = linalg.length(vector),
		can_transform = can_transform,
		admitted = already_claimed,
		claimed = continue_pan,
		pitch = pitch,
		panning = continue_pan,
		tap = from_press &&
		now - pointers[0].down_at < time.duration_seconds(options.metrics.double_tap_interval) * 1000.0,
	}
}

// Advances pinch recognition for new finger positions, returning any
// camera delta parts and whether the bearing velocity tracker must reset.
@(private = "file")
pinch_step :: proc(
	self: ^Pinch,
	points: [2][2]f64,
	downs: [2][2]f64,
	options: ^Gesture_Options,
	now: f64,
) -> (
	parts: Maybe(Anchored_Parts),
	reset_bearing: bool,
) {
	a, b := points[0], points[1]
	la, lb := self.last[0], self.last[1]
	vector := b - a
	tap_slop := options.metrics.double_tap_slop
	if self.tap && (linalg.distance(a, downs[0]) > tap_slop || linalg.distance(b, downs[1]) > tap_slop) {
		self.tap = false
	}
	if !self.can_transform {
		self.last = points
		return nil, false
	}
	mid := (a + b) * 0.5
	distance := linalg.length(vector)
	self.min_diameter = support.min_num(self.min_diameter, distance)
	start_mid := (self.start[0] + self.start[1]) * 0.5
	start_vec := self.start[1] - self.start[0]
	start_dist := linalg.length(start_vec)

	if !self.admitted {
		pan_travel := linalg.length(mid - start_mid)
		zoom_travel: f64
		if start_dist > 0.0 {
			zoom_travel = abs(distance - start_dist) * support.min_num(distance, start_dist) / (2.0 * start_dist)
		} else {
			zoom_travel = distance * 0.5
		}
		rotate_travel := abs(math.to_radians(angle(start_vec, vector))) * (self.min_diameter * 0.5)
		travel := support.max_num(support.max_num(pan_travel, zoom_travel), rotate_travel)
		if travel <= options.metrics.touch_slop {
			self.last = points
			return nil, false
		}
		self.admitted = true
	}

	opts := options.gestures.pinch
	axes := options.axes
	if !(axes.pitch && opts.pitch) {
		self.pitch = false
	}
	if self.pitch == nil {
		slop := options.metrics.pinch_pitch_slop
		da, db := a - self.start[0], b - self.start[1]
		moved :: proc(v: [2]f64, slop: f64) -> bool {
			len_ := linalg.length(v)
			return len_ > 0.0 && len_ >= slop
		}
		moved_a, moved_b := moved(da, slop), moved(db, slop)
		if moved_a && moved_b {
			vertical :: proc(v: [2]f64) -> bool {
				return abs(v.y) > abs(v.x)
			}
			self.pitch = vertical(da) && vertical(db) && (da.y > 0.0) == (db.y > 0.0)
		} else if moved_a || moved_b {
			since, waiting := self.single_since.?
			if !waiting {
				since = now
				self.single_since = now
			}
			if now - since >= PITCH_DECIDE_MS {
				self.pitch = false
			}
		}
		if self.pitch == nil {
			return nil, false
		}
	}
	if self.pitch == true {
		self.last = points
		self.tap = false
		self.claimed = true
		pitch := support.midpoint(a.y - la.y, b.y - lb.y) * opts.pitch_per_px
		return scalar_parts(.Pitch, pitch, nil), false
	}

	last_mid := (la + lb) * 0.5
	last_dist := linalg.length(lb - la)
	if !(axes.zoom && opts.zoom) {
		self.zooming = false
	} else if !self.zooming && abs(libc.log2(distance / start_dist)) >= options.metrics.pinch_zoom_threshold {
		self.zooming = true
	}
	rotate_on := axes.bearing && opts.rotate && (opts.rotate_during_zoom || !self.zooming)
	if !rotate_on {
		reset_bearing = self.rotating
		self.rotating = false
	} else if !self.rotating {
		threshold := options.metrics.pinch_rotate_threshold / (f64(math.PI) * self.min_diameter) * 360.0
		if abs(angle(start_vec, vector)) >= threshold {
			self.rotating = true
		}
	}
	if !(axes.pan && opts.pan) {
		self.panning = false
	} else if !self.panning &&
	   (self.zooming || self.rotating || linalg.length(mid - start_mid) > options.metrics.touch_slop) {
		self.panning = true
	}

	pan := mid - last_mid if self.panning else [2]f64{}
	// Touches that meet have no distance to take a ratio of, on the step
	// into the meeting or the one out of it.
	zoom := libc.log2(distance / last_dist) if self.zooming && distance > 0.0 && last_dist > 0.0 else 0.0
	bearing := -angle(lb - la, vector) if self.rotating else 0.0
	self.last = points
	if pan == {} && zoom == 0.0 && bearing == 0.0 {
		return nil, reset_bearing
	}
	self.claimed = true
	self.tap = false
	return Anchored_Parts {
			{pan.x, mid},
			{pan.y, mid},
			{zoom, resolve_anchor(opts.zoom_anchor, mid)},
			{bearing, resolve_anchor(opts.rotate_anchor, mid)},
			{0.0, nil},
		},
		reset_bearing
}

@(private = "file")
Mode :: union #no_nil {
	Mode_Idle,
	Mode_Press,
	Mode_Pending_Drag,
	Mode_Pan,
	Mode_Box_Zoom,
	Mode_Rotate,
	Mode_Tap_Drag,
	Pinch,
	Mode_No_Drag,
	Mode_Ignored,
}

@(private = "file")
Mode_Idle :: struct {}

// Single pointer held within slop; `tap_drag` marks a double-tap candidate.
@(private = "file")
Mode_Press :: struct {
	tap_drag:     bool,
	long_pressed: bool,
}

// `Drag_Action.Defer` crossed slop and buffers moves until
// `Input_Drag_Decision`.
@(private = "file")
Mode_Pending_Drag :: struct {}

@(private = "file")
Mode_Pan :: struct {}

// Box-zoom drag from `pointers[0].down` to `pointers[0].position`.
@(private = "file")
Mode_Box_Zoom :: struct {}

// Single-pointer rotate/tilt anchored per options at `pointers[0].down`.
@(private = "file")
Mode_Rotate :: struct {}

// Active double-tap-and-drag zoom (already crossed slop).
@(private = "file")
Mode_Tap_Drag :: struct {}

// Single pointer moved past slop without an active drag.
@(private = "file")
Mode_No_Drag :: struct {
	staged_release: bool,
}

// Unrecognized multi-pointer (3+) or post-cancel state until all lift.
@(private = "file")
Mode_Ignored :: struct {}

// Release speeds per second across `[pan.x, pan.y, zoom, bearing, pitch]`,
// paired with anchors `[pan, zoom, bearing, pitch]`.
@(private = "file")
Recognizer_Release :: struct {
	speeds:  [PARTS]f64,
	anchors: [4]Maybe([2]f64),
}

@(private = "file")
recognizer_release_is_empty :: proc(self: ^Recognizer_Release) -> bool {
	return self.speeds == {}
}

@(private = "file")
recognizer_release_into_release :: proc(
	self: Recognizer_Release,
	axes: Gesture_Axes,
	inferred: bool,
) -> Camera_Release {
	return {
		axes = {pan = axes.pan, zoom = axes.zoom, bearing = axes.bearing, pitch = axes.pitch},
		inferred = inferred,
		pan = Screen_Coordinate{self.speeds[PAN_X], self.speeds[PAN_Y]} if axes.pan else Screen_Coordinate{},
		pan_anchor = self.anchors[0],
		zoom = self.speeds[ZOOM] if axes.zoom else 0.0,
		zoom_anchor = self.anchors[1],
		bearing = self.speeds[BEARING] if axes.bearing else 0.0,
		bearing_anchor = self.anchors[2],
		pitch = self.speeds[PITCH] if axes.pitch else 0.0,
		pitch_anchor = self.anchors[3],
	}
}

// Cumulative gesture motion and release velocity trackers, reusing sample
// buffers across gestures.
//
// Make one with `tracking_default`; free it with `tracking_destroy`.
@(private = "file")
Tracking :: struct {
	totals:     [PARTS]f64,
	anchors:    [4]Maybe([2]f64),
	trackers:   [PARTS]Velocity_Tracker, // Owned.
	staged:     Maybe(Tracking_Staged),
	not_before: f64,
}

// When a release was staged, and the release.
@(private = "file")
Tracking_Staged :: struct {
	time:    f64,
	release: Recognizer_Release,
}

// Trackers without motion. Returns memory from `allocator`; free it with
// `tracking_destroy`.
@(private = "file")
tracking_default :: proc(allocator := context.allocator) -> Tracking {
	self: Tracking
	for &tracker in self.trackers {
		tracker = velocity_tracker_default(allocator)
	}
	return self
}

@(private = "file")
tracking_destroy :: proc(self: ^Tracking) {
	support.destroy_all(self.trackers[:], velocity_tracker_destroy)
	self^ = {}
}

@(private = "file")
tracking_reset :: proc(self: ^Tracking, now: f64) {
	self.totals = {}
	self.anchors = {}
	self.staged = nil
	self.not_before = 0.0
	for &tracker in self.trackers {
		velocity_tracker_reset(&tracker)
	}
	tracking_record(self, now, {})
}

@(private = "file")
tracking_record :: proc(self: ^Tracking, now: f64, parts: Anchored_Parts) {
	pan_moved := parts[PAN_X].amount != 0.0 || parts[PAN_Y].amount != 0.0
	if pan_moved {
		self.totals[PAN_X] += parts[PAN_X].amount
		self.totals[PAN_Y] += parts[PAN_Y].amount
		self.anchors[0] = parts[PAN_Y].anchor if parts[PAN_X].amount == 0.0 else parts[PAN_X].anchor
	}
	for part, i in ([3]Anchored_Parts_Part{parts[ZOOM], parts[BEARING], parts[PITCH]}) {
		self.totals[ZOOM + i] += part.amount
		if part.amount != 0.0 {
			self.anchors[1 + i] = part.anchor
		}
	}
	if now < self.not_before {
		return
	}
	moved := [PARTS]bool {
		pan_moved,
		pan_moved,
		parts[ZOOM].amount != 0.0,
		parts[BEARING].amount != 0.0,
		parts[PITCH].amount != 0.0,
	}
	start := true
	for &tracker in self.trackers {
		if !velocity_tracker_is_empty(&tracker) {
			start = false
			break
		}
	}
	for &tracker, i in self.trackers {
		if moved[i] || start || !velocity_tracker_is_empty(&tracker) {
			velocity_tracker_add(&tracker, now, self.totals[i])
		}
	}
}

@(private = "file")
tracking_release :: proc(self: ^Tracking, now: f64) -> Recognizer_Release {
	finite :: proc(v: f64) -> f64 {
		return v if support.is_finite(v) else 0.0
	}
	velocities: [PARTS]f64
	for &tracker, i in self.trackers {
		velocities[i] = velocity_tracker_velocity(&tracker, now)
	}
	x, y := velocities[PAN_X], velocities[PAN_Y]
	pan_ok := support.is_finite(x) && support.is_finite(y)
	speeds := [PARTS]f64 {
		x if pan_ok else 0.0,
		y if pan_ok else 0.0,
		finite(velocities[ZOOM]),
		finite(velocities[BEARING]),
		finite(velocities[PITCH]),
	}
	release := Recognizer_Release {
		speeds  = speeds,
		anchors = self.anchors,
	}
	staged, was_staged := self.staged.?
	self.staged = nil
	if was_staged && now - staged.time <= STAGED_RELEASE_MS {
		if release.speeds[PAN_X] == 0.0 && release.speeds[PAN_Y] == 0.0 {
			release.speeds[PAN_X] = staged.release.speeds[PAN_X]
			release.speeds[PAN_Y] = staged.release.speeds[PAN_Y]
			release.anchors[0] = staged.release.anchors[0]
		}
		for i in 0 ..< 3 {
			if release.speeds[ZOOM + i] == 0.0 {
				release.speeds[ZOOM + i] = staged.release.speeds[ZOOM + i]
				release.anchors[1 + i] = staged.release.anchors[1 + i]
			}
		}
	}
	return release
}

@(private = "file")
tracking_stage :: proc(self: ^Tracking, now: f64) {
	release := tracking_release(self, now)
	self.staged = Tracking_Staged{now, release}
	for &tracker in self.trackers {
		velocity_tracker_reset(&tracker)
	}
	self.not_before = now + STAGED_RELEASE_MS
}

@(private = "file")
Delta_Gesture :: struct {
	idle_until: f64,
	eases:      [PARTS]Maybe(Step_Ease),
}

// Whether a discrete delta still eases on some part.
@(private = "file")
delta_gesture_is_easing :: proc(self: ^Delta_Gesture) -> bool {
	for ease in self.eases {
		if ease != nil {
			return true
		}
	}
	return false
}

@(private = "file")
Step_Ease :: struct {
	start:    f64,
	distance: f64,
	applied:  f64,
	anchor:   Maybe([2]f64),
	x1:       f64,
	y1:       f64,
}

// The ease of `ease`'s rest and `step` from `now`, over a distance that `limit`
// keeps in range.
@(private = "file")
step_ease_retarget :: proc(
	ease: Maybe(Step_Ease),
	step: f64,
	anchor: Maybe([2]f64),
	now: f64,
	duration: f64,
	limit: proc(value: f64, data: $D) -> f64,
	data: D,
) -> Step_Ease {
	distance: f64
	x1, y1 := EASE_X1, EASE_Y1
	if ease, ok := ease.?; ok {
		distance = limit(ease.distance - ease.applied + step, data)
		if step_ease_progress(&ease, now, duration) < 1.0 {
			slope := 0.0 if distance == 0.0 else step_ease_speed(&ease, now, duration) * duration / distance
			x1 = STEP_EASE_HANDLE / math.sqrt(1.0 + slope * slope)
			y1 = slope * x1
		}
	} else {
		distance = limit(step, data)
	}
	return {start = now, distance = distance, anchor = anchor, x1 = x1, y1 = y1}
}

@(private = "file")
step_ease_progress :: proc(self: ^Step_Ease, now: f64, duration: f64) -> f64 {
	return support.clamp_nan((now - self.start) / duration, 0.0, 1.0)
}

@(private = "file")
step_ease_value :: proc(self: ^Step_Ease, now: f64, duration: f64) -> f64 {
	t := step_ease_progress(self, now, duration)
	if t >= 1.0 {
		return self.distance
	}
	curve := mln_style.unit_bezier_make(self.x1, self.y1, EASE_X2, EASE_Y2)
	return self.distance * mln_style.unit_bezier_solve(&curve, t, 1e-6)
}

@(private = "file")
step_ease_speed :: proc(self: ^Step_Ease, now: f64, duration: f64) -> f64 {
	dt := 1.0
	return (step_ease_value(self, now + dt, duration) - step_ease_value(self, now, duration)) / dt
}

// When a recognizer next needs `gesture_recognizer_tick`.
Next_Tick :: union #no_nil {
	Next_Tick_Frame,
	// At this time, on the inputs' clock: when a press becomes a long press, a
	// tap is confirmed, or idle deltas end.
	f64,
}

// Every display frame, while a delta eases.
Next_Tick_Frame :: struct {}

// The earlier of two optional times, nil when there is neither.
@(private = "file")
earlier :: proc(a, b: Maybe(f64)) -> Maybe(f64) {
	first, has_first := a.?
	second, has_second := b.?
	if !has_second || has_first && support.total_cmp(second, first) != .Less {
		return a
	}
	return b
}

@(private = "file")
Finish :: enum {
	Cancel,
	Stop,
	Settle,
	Glide,
}

@(private = "file")
Pending_Tap :: struct {
	id:         u32,
	position:   [2]f64,
	at:         f64,
	kind:       Pointer_Kind,
	confirm_at: Maybe(f64),
}

// Recognizes pointer, touch, and delta gestures for one map and drives its
// `Gesture_Camera`, continuing releases with the map's momentum.
//
// `C` is the camera's type, which embeds the interface as its field
// `gesture_camera`. Free the recognizer with `gesture_recognizer_destroy`, or
// take its camera back with `gesture_recognizer_into_camera`. Nothing keeps a
// recognizer's address, so it can move between calls.
Gesture_Recognizer :: struct($C: typeid) where intrinsics.type_has_field(C, "gesture_camera") {
	camera:        C, // Owned.
	options:       Gesture_Options,
	pointers:      [dynamic]Pointer, // Owned.
	mode:          Mode,
	tracking:      Tracking, // Owned.
	begun:         bool,
	last_tap:      Maybe(Pending_Tap),
	modes:         Modes,
	deltas:        Maybe(Delta_Gesture),
	pending_moves: [dynamic]Gesture_Recognizer_Pending_Move, // Owned.
	events:        [dynamic]Gesture_Event, // Owned.
	destroy_c:     proc(camera: ^C), // nil when `C` owns nothing.
	// What the fields are allocated from.
	allocator:     runtime.Allocator,
}

// A move's time and position.
@(private = "file")
Gesture_Recognizer_Pending_Move :: struct {
	time:     f64,
	position: [2]f64,
}

// A recognizer that moves `camera`, with the default options.
//
// Takes ownership of `camera`, which `destroy_c` frees (nil when it owns
// nothing). Returns memory from `allocator`; free it with
// `gesture_recognizer_destroy`.
@(require_results)
gesture_recognizer_make :: proc(
	camera: $C,
	destroy_c: proc(camera: ^C),
	allocator := context.allocator,
) -> Gesture_Recognizer(C) {
	return gesture_recognizer_with(camera, GESTURE_OPTIONS_DEFAULT, destroy_c, allocator)
}

// A recognizer that moves `camera`, with `options`, which must be in range.
//
// Takes ownership of `camera`, which `destroy_c` frees (nil when it owns
// nothing), also when it fails. Returns memory from `allocator`; free it with
// `gesture_recognizer_destroy`.
@(require_results)
gesture_recognizer_with_options :: proc(
	camera: $C,
	options: Gesture_Options,
	destroy_c: proc(camera: ^C),
	allocator := context.allocator,
) -> (
	recognizer: Gesture_Recognizer(C),
	err: Invalid_Gesture_Options,
) {
	options := options
	if invalid := gesture_options_validate(&options); invalid != nil {
		camera := camera
		if destroy_c != nil {
			destroy_c(&camera)
		}
		return {}, invalid
	}
	return gesture_recognizer_with(camera, options, destroy_c, allocator), nil
}

@(private = "file")
gesture_recognizer_with :: proc(
	camera: $C,
	options: Gesture_Options,
	destroy_c: proc(camera: ^C),
	allocator := context.allocator,
) -> Gesture_Recognizer(C) {
	return {
		camera = camera,
		options = options,
		pointers = make([dynamic]Pointer, allocator),
		tracking = tracking_default(allocator),
		pending_moves = make([dynamic]Gesture_Recognizer_Pending_Move, allocator),
		events = make([dynamic]Gesture_Event, allocator),
		destroy_c = destroy_c,
		allocator = allocator,
	}
}

// Destroys the camera first, then the rest.
gesture_recognizer_destroy :: proc(self: ^Gesture_Recognizer($C)) {
	if self.destroy_c != nil {
		self.destroy_c(&self.camera)
	}
	delete(self.pointers)
	tracking_destroy(&self.tracking)
	delete(self.pending_moves)
	delete(self.events)
	self^ = {}
}

// Consumes the recognizer and returns the camera it drove, which the caller
// owns.
@(require_results)
gesture_recognizer_into_camera :: proc(self: Gesture_Recognizer($C)) -> C {
	self := self
	delete(self.pointers)
	tracking_destroy(&self.tracking)
	delete(self.pending_moves)
	delete(self.events)
	return self.camera
}

// Takes effect with the next input (and for gesture recognition, the next
// gesture), if the options are in range. nil is success.
@(require_results)
gesture_recognizer_set_options :: proc(
	self: ^Gesture_Recognizer($C),
	options: Gesture_Options,
) -> Invalid_Gesture_Options {
	options := options
	gesture_options_validate(&options) or_return
	self.options = options
	return nil
}

when ODIN_TEST {
	@(private, require_results)
	gesture_recognizer_is_active :: proc(self: ^Gesture_Recognizer($C)) -> bool {
		_, idle := self.mode.(Mode_Idle)
		return !idle || self.deltas != nil
	}
}

// Whether a pointer gesture has crossed its thresholds and is actively
// driving the camera or a box zoom.
@(require_results)
gesture_recognizer_pointer_gesture_active :: proc(self: ^Gesture_Recognizer($C)) -> bool {
	#partial switch mode in self.mode {
	case Mode_Pan:
		return gesture_recognizer_pan_drag_enabled(self)
	case Mode_Rotate:
		return self.options.axes.bearing || self.options.axes.pitch
	case Mode_Box_Zoom:
		return gesture_recognizer_box_zoom_enabled(self)
	case Mode_Tap_Drag:
		return self.options.axes.zoom && self.options.gestures.tap_drag.enabled
	case Pinch:
		return mode.claimed && gesture_recognizer_has_enabled_pinch_transform(self)
	case:
		return false
	}
}

// The box a box-zoom drag zooms to, corner to corner in logical pixels,
// while it is drawn: hosts show it.
@(require_results)
gesture_recognizer_box_zoom :: proc(self: ^Gesture_Recognizer($C)) -> Maybe([2]Screen_Coordinate) {
	_, drawing := self.mode.(Mode_Box_Zoom)
	if !drawing || !gesture_recognizer_box_zoom_enabled(self) || len(self.pointers) == 0 {
		return nil
	}
	pointer := &self.pointers[0]
	return [2]Screen_Coordinate{pointer.down, pointer.position}
}

// When the recognizer next needs `gesture_recognizer_tick`.
@(require_results)
gesture_recognizer_next_tick :: proc(self: ^Gesture_Recognizer($C)) -> Maybe(Next_Tick) {
	deltas, under_way := self.deltas.?
	if under_way && delta_gesture_is_easing(&deltas) {
		return Next_Tick_Frame{}
	}
	next: Maybe(f64)
	if len(self.pointers) == 1 {
		if press, pressing := self.mode.(Mode_Press); pressing && !press.long_pressed {
			next = self.pointers[0].down_at + gesture_recognizer_long_press_ms(self)
		}
	}
	if tap, waiting := self.last_tap.?; waiting {
		next = earlier(next, tap.confirm_at)
	}
	if under_way {
		next = earlier(next, deltas.idle_until)
	}
	if at, ok := next.?; ok {
		return at
	}
	return nil
}

// Gestures recognized since the last call. The caller owns the list, which is
// from the recognizer's allocator: free it with `delete`.
@(require_results)
gesture_recognizer_take_events :: proc(self: ^Gesture_Recognizer($C)) -> [dynamic]Gesture_Event {
	return take_all(&self.events)
}

// A host's own command to an absolute camera through the recognizer: stops
// conflicting delta eases and runs as an update of an active gesture or a
// standalone gesture. `update.phase` is ignored.
gesture_recognizer_step_to :: proc(self: ^Gesture_Recognizer($C), update: ^Camera_Update) {
	set := &update.camera
	center := set.center != nil
	if gesture, ok := &self.deltas.?; ok {
		stops := [PARTS]bool{center, center, set.zoom != nil, set.bearing != nil, set.pitch != nil}
		for stop, i in stops {
			if stop {
				gesture.eases[i] = nil
			}
		}
	}
	phased := update^
	phased.phase = .Update if self.begun else .End
	gesture_camera_update_camera(&self.camera.gesture_camera, &phased)
}

// Times long presses and single-tap confirmations, steps discrete delta
// eases and ends idle deltas at `now` (ms).
gesture_recognizer_tick :: proc(self: ^Gesture_Recognizer($C), now: f64) -> Maybe(Next_Tick) {
	gesture_recognizer_confirm_single_tap(self, now)
	if press, pressing := &self.mode.(Mode_Press); pressing && !press.long_pressed && len(self.pointers) == 1 {
		pointer := self.pointers[0]
		if now - pointer.down_at >= gesture_recognizer_long_press_ms(self) {
			press.long_pressed = true
			self.last_tap = nil
			append(&self.events, Gesture_Event_Long_Press{id = pointer.id, position = pointer.position})
		}
	}
	gesture_recognizer_delta_frame(self, now)
	return gesture_recognizer_next_tick(self)
}

// Handles one input at host time `now`, in milliseconds. Returns whether
// the map used it.
gesture_recognizer_handle :: proc(self: ^Gesture_Recognizer($C), input: Input, now: f64) -> bool {
	switch e in input {
	case Input_Pointer_Down:
		return gesture_recognizer_down(
			self,
			Pointer {
				id = e.id,
				kind = e.kind,
				position = e.position,
				down = e.position,
				down_at = now,
				drag_action = e.drag_action,
				flags = e.flags,
			},
		)
	case Input_Pointer_Move:
		return gesture_recognizer_moved(self, e.id, e.position, now)
	case Input_Pointer_Up:
		return gesture_recognizer_up(self, e.id, e.position, now)
	case Input_Pointer_Cancel:
		return gesture_recognizer_up(self, e.id, nil, now)
	case Modes:
		self.modes = e
		return false
	case Input_Delta:
		return gesture_recognizer_delta(
			self,
			e.anchor,
			e.discrete,
			{e.pan.x, e.pan.y, e.zoom, e.bearing, e.pitch},
			now,
		)
	case Input_Delta_End:
		return gesture_recognizer_delta_end(self, e.fling, now)
	case Input_Delta_Cancel:
		return gesture_recognizer_delta_cancel(self)
	case Input_Drag_Decision:
		return gesture_recognizer_drag_decision(self, e.id, e.drag_action)
	case Input_Confirm_Tap:
		return gesture_recognizer_confirm_tap(self, e.id)
	}
	return false
}

@(private = "file")
gesture_recognizer_pan_drag_enabled :: proc(self: ^Gesture_Recognizer($C)) -> bool {
	return self.options.axes.pan && self.options.gestures.drag.pan
}

@(private = "file")
gesture_recognizer_box_zoom_enabled :: proc(self: ^Gesture_Recognizer($C)) -> bool {
	return self.options.gestures.box_zoom.enabled && self.options.axes.zoom
}

@(private = "file")
gesture_recognizer_has_enabled_pinch_transform :: proc(self: ^Gesture_Recognizer($C)) -> bool {
	p, a := self.options.gestures.pinch, self.options.axes
	return (a.pan && p.pan) || (a.zoom && p.zoom) || (a.bearing && p.rotate) || (a.pitch && p.pitch)
}

@(private = "file")
gesture_recognizer_enabled_parts :: proc(self: ^Gesture_Recognizer($C)) -> [PARTS]bool {
	a := self.options.axes
	return {a.pan, a.pan, a.zoom, a.bearing, a.pitch}
}

@(private = "file")
gesture_recognizer_slop :: proc(self: ^Gesture_Recognizer($C), kind: Pointer_Kind) -> f64 {
	switch kind {
	case .Touch, .Pen:
		return self.options.metrics.touch_slop
	case .Mouse:
		return self.options.metrics.pointer_slop
	}
	return 0
}

@(private = "file")
gesture_recognizer_double_tap_interval_ms :: proc(self: ^Gesture_Recognizer($C)) -> f64 {
	return time.duration_seconds(self.options.metrics.double_tap_interval) * 1000.0
}

@(private = "file")
gesture_recognizer_long_press_ms :: proc(self: ^Gesture_Recognizer($C)) -> f64 {
	return time.duration_seconds(self.options.metrics.long_press) * 1000.0
}

@(private = "file")
gesture_recognizer_step_duration_ms :: proc(self: ^Gesture_Recognizer($C)) -> f64 {
	return time.duration_seconds(self.options.gestures.deltas.step_duration) * 1000.0
}

@(private = "file")
gesture_recognizer_delta_idle_ms :: proc(self: ^Gesture_Recognizer($C)) -> f64 {
	return time.duration_seconds(self.options.gestures.deltas.idle) * 1000.0
}

@(private = "file")
gesture_recognizer_confirm_single_tap :: proc(self: ^Gesture_Recognizer($C), now: f64) {
	if tap, waiting := self.last_tap.?; waiting {
		if at, unconfirmed := tap.confirm_at.?; unconfirmed && now >= at {
			self.last_tap = nil
			append(&self.events, Gesture_Event_Single_Tap{id = tap.id, position = tap.position})
		}
	}
}

@(private = "file")
gesture_recognizer_confirm_tap :: proc(self: ^Gesture_Recognizer($C), id: u32) -> bool {
	if tap, waiting := self.last_tap.?; waiting && tap.id == id && tap.confirm_at != nil {
		self.last_tap = nil
		append(&self.events, Gesture_Event_Single_Tap{id = tap.id, position = tap.position})
		return true
	}
	return false
}

@(private = "file")
gesture_recognizer_begin :: proc(self: ^Gesture_Recognizer($C)) {
	if self.begun {
		return
	}
	self.begun = true
	interrupt_only: Maybe(u64)
	if !self.options.interrupt_animations {
		interrupt_only = self.options.transition_id
	}
	gesture_camera_apply_camera_delta(
		&self.camera.gesture_camera,
		&Camera_Delta{phase = .Begin, interrupt_only = interrupt_only},
	)
}

// Applies non-zero parts coalesced by shared anchor into minimal
// `Camera_Delta` updates in axis order.
@(private = "file")
gesture_recognizer_apply_parts :: proc(self: ^Gesture_Recognizer($C), parts: Anchored_Parts, discrete: bool) {
	parts := parts
	for i in 0 ..< PARTS {
		if parts[i].amount == 0.0 {
			continue
		}
		anchor := parts[i].anchor
		g: [PARTS]f64
		for j in i ..< PARTS {
			if parts[j].amount != 0.0 && parts[j].anchor == anchor {
				g[j] = parts[j].amount
				parts[j].amount = 0.0
			}
		}
		delta := Camera_Delta {
			phase    = .Update,
			discrete = discrete,
			anchor   = anchor,
		}
		if g[PAN_X] != 0.0 || g[PAN_Y] != 0.0 {
			delta.offset = [2]f64{g[PAN_X], g[PAN_Y]}
		}
		if g[ZOOM] != 0.0 {
			delta.scale = libc.exp2(g[ZOOM])
		}
		if g[BEARING] != 0.0 {
			delta.bearing = g[BEARING]
		}
		if g[PITCH] != 0.0 {
			delta.pitch = g[PITCH]
		}
		gesture_recognizer_begin(self)
		gesture_camera_apply_camera_delta(&self.camera.gesture_camera, &delta)
	}
}

@(private = "file")
gesture_recognizer_end_phase :: proc(self: ^Gesture_Recognizer($C), release: Maybe(Camera_Release)) {
	if !self.begun {
		return
	}
	self.begun = false
	gesture_camera_apply_camera_delta(
		&self.camera.gesture_camera,
		&Camera_Delta{release = release, animation = {transition_id = self.options.transition_id}, phase = .End},
	)
}

@(private = "file")
gesture_recognizer_cancel_phase :: proc(self: ^Gesture_Recognizer($C)) {
	if !self.begun {
		return
	}
	self.begun = false
	interrupt_only: Maybe(u64)
	if !self.options.interrupt_animations {
		interrupt_only = self.options.transition_id
	}
	gesture_camera_apply_camera_delta(
		&self.camera.gesture_camera,
		&Camera_Delta {
			animation = {transition_id = self.options.transition_id},
			phase = .Cancel,
			interrupt_only = interrupt_only,
		},
	)
}

@(private = "file")
gesture_recognizer_delta_frame :: proc(self: ^Gesture_Recognizer($C), now: f64) {
	gesture, ok := self.deltas.?
	if !ok {
		return
	}
	duration := gesture_recognizer_step_duration_ms(self)
	max_zoom := self.options.gestures.deltas.max_step_zoom
	idle_ms := gesture_recognizer_delta_idle_ms(self)
	pending: Anchored_Parts
	enabled := gesture_recognizer_enabled_parts(self)
	for &slot, part in gesture.eases {
		ease := slot.? or_continue
		if !enabled[part] {
			slot = nil
			continue
		}
		amount := (step_ease_value(&ease, now, duration) if duration > 0.0 else ease.distance) - ease.applied
		if part == ZOOM && duration > 0.0 {
			amount = support.clamp_nan(amount, -max_zoom, max_zoom)
		}
		ease.applied += amount
		pending[part] = {amount, ease.anchor}
		done :=
			(duration == 0.0 || step_ease_progress(&ease, now, duration) >= 1.0) &&
			abs(ease.distance - ease.applied) <= STEP_EASE_DONE
		if done {
			slot = nil
			gesture.idle_until = support.max_num(gesture.idle_until, now + idle_ms)
		} else {
			slot = ease
		}
	}
	moves := false
	for part in pending {
		if part.amount != 0.0 {
			moves = true
			break
		}
	}
	if !self.begun && moves {
		self.begun = true
		tracking_reset(&self.tracking, now)
		gesture_camera_apply_camera_delta(&self.camera.gesture_camera, &Camera_Delta{phase = .Update})
	}
	gesture_recognizer_apply_parts(self, pending, true)
	if !delta_gesture_is_easing(&gesture) && now >= gesture.idle_until {
		self.deltas = nil
		if _, idle := self.mode.(Mode_Idle); idle {
			gesture_recognizer_end_phase(self, nil)
		}
		return
	}
	self.deltas = gesture
}

@(private = "file")
gesture_recognizer_can_pan_drag :: proc(self: ^Gesture_Recognizer($C), pointer: Pointer) -> bool {
	return pointer.drag_action == .Pan && gesture_recognizer_pan_drag_enabled(self)
}

@(private = "file")
gesture_recognizer_resolve_drag_mode :: proc(self: ^Gesture_Recognizer($C), drag_action: Drag_Action) -> Mode {
	action := drag_action
	if drag_action == .Pan && self.modes.rotate {
		action = .Rotate
	} else if drag_action == .Pan && self.modes.box_zoom {
		action = .Box_Zoom
	}
	switch action {
	case .Defer:
		return Mode_Pending_Drag{}
	case .Rotate:
		return Mode_Rotate{}
	case .Box_Zoom:
		if gesture_recognizer_box_zoom_enabled(self) {
			return Mode_Box_Zoom{}
		}
	case .Pan:
		if gesture_recognizer_pan_drag_enabled(self) {
			return Mode_Pan{}
		}
	case .None:
	}
	return Mode_No_Drag{}
}

@(private = "file")
gesture_recognizer_drag_parts :: proc(
	self: ^Gesture_Recognizer($C),
	from, to: [2]f64,
) -> (
	parts: Anchored_Parts,
	ok: bool,
) {
	delta := to - from
	#partial switch _ in self.mode {
	case Mode_Rotate:
		drag := self.options.gestures.drag
		bearing := delta.x * drag.rotate_bearing_per_px if self.options.axes.bearing else 0.0
		pitch := delta.y * drag.rotate_pitch_per_px if self.options.axes.pitch else 0.0
		if bearing == 0.0 && pitch == 0.0 {
			return {}, false
		}
		anchor := resolve_anchor(drag.rotate_anchor, self.pointers[0].down)
		return {{0.0, nil}, {0.0, nil}, {0.0, nil}, {bearing, anchor}, {pitch, anchor}}, true
	case Mode_Pan:
		if gesture_recognizer_pan_drag_enabled(self) {
			return {{delta.x, to}, {delta.y, to}, {0.0, nil}, {0.0, nil}, {0.0, nil}}, true
		}
	}
	return {}, false
}

@(private = "file")
gesture_recognizer_drag_step :: proc(self: ^Gesture_Recognizer($C), from, to: [2]f64, now: f64) {
	if parts, ok := gesture_recognizer_drag_parts(self, from, to); ok {
		gesture_recognizer_apply_parts(self, parts, false)
		tracking_record(&self.tracking, now, parts)
	}
}

@(private = "file")
gesture_recognizer_drag_decision :: proc(self: ^Gesture_Recognizer($C), id: u32, drag_action: Drag_Action) -> bool {
	if drag_action == .Defer || len(self.pointers) != 1 {
		return false
	}
	pointer := &self.pointers[0]
	if pointer.id != id || pointer.drag_action != .Defer {
		return false
	}
	#partial switch mode in self.mode {
	case Mode_Press:
		if mode.tap_drag {
			return false
		}
		pointer.drag_action = drag_action
		return true
	case Mode_Pending_Drag:
		down, position := pointer.down, pointer.position
		pointer.drag_action = drag_action
		moves := self.pending_moves
		defer delete(moves)
		self.pending_moves = make([dynamic]Gesture_Recognizer_Pending_Move, self.allocator)
		self.mode = gesture_recognizer_resolve_drag_mode(self, drag_action)
		#partial switch _ in self.mode {
		case Mode_Pan, Mode_Rotate:
			if position != down {
				if parts, ok := gesture_recognizer_drag_parts(self, down, position); ok {
					gesture_recognizer_apply_parts(self, parts, false)
				}
			}
			if len(moves) > 0 {
				first_at, prev := moves[0].time, moves[0].position
				tracking_reset(&self.tracking, first_at)
				for move in moves[1:] {
					if parts, ok := gesture_recognizer_drag_parts(self, prev, move.position); ok {
						tracking_record(&self.tracking, move.time, parts)
					}
					prev = move.position
				}
			}
		}
		return true
	case:
		return false
	}
}

// Where the pointer `id` is among those that are down.
@(private = "file")
gesture_recognizer_pointer_index :: proc(self: ^Gesture_Recognizer($C), id: u32) -> (index: int, ok: bool) {
	for &p, i in self.pointers {
		if p.id == id {
			return i, true
		}
	}
	return 0, false
}

@(private = "file")
gesture_recognizer_down :: proc(self: ^Gesture_Recognizer($C), pointer: Pointer) -> bool {
	now := pointer.down_at
	if _, held := gesture_recognizer_pointer_index(self, pointer.id); held {
		return false
	}
	touch := pointer.kind == .Touch
	if !touch && len(self.pointers) != 0 {
		return false
	}
	append(&self.pointers, pointer)
	self.deltas = nil
	gesture_recognizer_begin(self)
	gesture_recognizer_confirm_single_tap(self, now)
	idle, joins: bool
	switch _ in self.mode {
	case Mode_Idle:
		idle = len(self.pointers) == 1
	case Mode_Press, Mode_Pending_Drag, Mode_Pan, Mode_Tap_Drag, Mode_No_Drag:
		joins = len(self.pointers) == 2 && touch
	case Mode_Rotate, Mode_Box_Zoom:
		joins =
			len(self.pointers) == 2 &&
			touch &&
			self.pointers[0].flags.allow_pinch &&
			self.pointers[1].flags.allow_pinch
	case Pinch, Mode_Ignored:
	}
	if idle {
		follows := gesture_recognizer_follows_tap(self, pointer.kind, pointer.position, now)
		if follows {
			if tap, ok := &self.last_tap.?; ok {
				tap.confirm_at = nil
			}
		} else {
			tap, waiting := self.last_tap.?
			self.last_tap = nil
			if waiting && tap.confirm_at != nil {
				append(&self.events, Gesture_Event_Single_Tap{id = tap.id, position = tap.position})
			}
		}
		tap_drag :=
			self.options.gestures.tap_drag.enabled && self.options.axes.zoom && pointer.flags.allow_tap_drag && follows
		self.mode = Mode_Press {
			tap_drag = tap_drag,
		}
		tracking_reset(&self.tracking, now)
	} else if joins {
		self.last_tap = nil
		clear(&self.pending_moves)
		press, pressing := self.mode.(Mode_Press)
		from_press := pressing && !press.tap_drag
		self.mode = pinch_start(
			self.pointers[:],
			&self.options,
			gesture_recognizer_pointer_gesture_active(self),
			from_press,
			now,
		)
		tracking_record(&self.tracking, now, {})
	} else {
		clear(&self.pending_moves)
		self.mode = Mode_Ignored{}
	}
	return true
}

@(private = "file")
gesture_recognizer_moved :: proc(self: ^Gesture_Recognizer($C), id: u32, position: [2]f64, now: f64) -> bool {
	index := gesture_recognizer_pointer_index(self, id) or_return
	last := self.pointers[index].position
	slop := gesture_recognizer_slop(self, self.pointers[index].kind)
	self.pointers[index].position = position
	switch mode in self.mode {
	case Mode_Press:
		if mode.tap_drag {
			if linalg.distance(position, self.pointers[0].down) > slop {
				self.mode = Mode_Tap_Drag{}
				gesture_recognizer_tap_drag_step(self, position.y - last.y, now)
			}
			return true
		}
		pointer := self.pointers[index]
		if linalg.distance(position, pointer.down) > slop {
			self.last_tap = nil
			self.mode = gesture_recognizer_resolve_drag_mode(self, pointer.drag_action)
			#partial switch _ in self.mode {
			case Mode_Pending_Drag:
				clear(&self.pending_moves)
				append(&self.pending_moves, Gesture_Recognizer_Pending_Move{pointer.down_at, pointer.down})
				append(&self.pending_moves, Gesture_Recognizer_Pending_Move{now, position})
				append(
					&self.events,
					Gesture_Event_Drag_Pending{id = pointer.id, origin = pointer.down, position = position},
				)
			case Mode_Pan, Mode_Rotate:
				gesture_recognizer_drag_step(self, pointer.down, position, now)
			case Mode_No_Drag:
				return false
			}
		}
	case Mode_Tap_Drag:
		gesture_recognizer_tap_drag_step(self, position.y - last.y, now)
	case Mode_Pending_Drag:
		if len(self.pending_moves) >= MAX_PENDING_MOVES {
			remove_range(&self.pending_moves, 0, MAX_PENDING_MOVES / 2)
		}
		append(&self.pending_moves, Gesture_Recognizer_Pending_Move{now, position})
	case Mode_Pan, Mode_Rotate:
		gesture_recognizer_drag_step(self, last, position, now)
	case Pinch:
		pinch := mode
		if len(self.pointers) < 2 {
			down := self.pointers[0].down
			if pinch.tap && linalg.distance(position, down) > self.options.metrics.double_tap_slop {
				pinch.tap = false
			}
			can_pan := gesture_recognizer_can_pan_drag(self, self.pointers[0])
			if linalg.distance(position, down) > slop || (!pinch.tap && !can_pan) {
				if can_pan {
					self.mode = Mode_Pan{}
					gesture_recognizer_drag_step(self, down, position, now)
				} else {
					self.mode = Mode_No_Drag{}
					return false
				}
			} else {
				self.mode = pinch
			}
			return true
		}
		if index > 1 {
			return false
		}
		points := [2][2]f64{self.pointers[0].position, self.pointers[1].position}
		downs := [2][2]f64{self.pointers[0].down, self.pointers[1].down}
		stepped, reset_bearing := pinch_step(&pinch, points, downs, &self.options, now)
		if reset_bearing {
			velocity_tracker_reset(&self.tracking.trackers[BEARING])
		}
		if parts, ok := stepped.?; ok {
			focal, center: Anchored_Parts
			for part, i in parts {
				if part.anchor != nil {
					focal[i] = part
				} else {
					center[i] = part
				}
			}
			gesture_recognizer_apply_parts(self, focal, false)
			gesture_recognizer_apply_parts(self, center, false)
			tracking_record(&self.tracking, now, parts)
		}
		handled := pinch.can_transform && gesture_recognizer_has_enabled_pinch_transform(self)
		self.mode = pinch
		return handled
	case Mode_Box_Zoom:
	case Mode_No_Drag, Mode_Idle, Mode_Ignored:
		return false
	}
	return true
}

@(private = "file")
gesture_recognizer_tap_drag_step :: proc(self: ^Gesture_Recognizer($C), dy: f64, now: f64) {
	if self.options.axes.zoom && self.options.gestures.tap_drag.enabled {
		td := self.options.gestures.tap_drag
		parts := scalar_parts(.Zoom, dy * td.zoom_per_px, resolve_anchor(td.anchor, self.pointers[0].down))
		gesture_recognizer_apply_parts(self, parts, false)
		tracking_record(&self.tracking, now, parts)
	}
}

@(private = "file")
gesture_recognizer_up :: proc(self: ^Gesture_Recognizer($C), id: u32, position: Maybe([2]f64), now: f64) -> bool {
	index := gesture_recognizer_pointer_index(self, id) or_return
	pointer := self.pointers[index]
	ordered_remove(&self.pointers, index)
	cancelled := position == nil
	lifted := len(self.pointers) == 0
	if cancelled && !lifted {
		gesture_recognizer_finish(self, now, .Cancel)
		self.mode = Mode_Ignored{}
		return true
	}
	end :: proc(finish: Finish, cancelled: bool) -> Finish {
		return .Cancel if cancelled else finish
	}
	switch mode in self.mode {
	case Pinch:
		pinch := mode
		if !lifted {
			tap := pinch.tap && now - pointer.down_at < gesture_recognizer_double_tap_interval_ms(self)
			if tap {
				self.mode = pinch
			} else if !pinch.claimed {
				if gesture_recognizer_can_pan_drag(self, self.pointers[0]) {
					self.pointers[0].down = self.pointers[0].position
					self.mode = Mode_Press {
						long_pressed = true,
					}
				} else {
					self.mode = Mode_No_Drag{}
				}
			} else {
				tracking_stage(&self.tracking, now)
				if gesture_recognizer_can_pan_drag(self, self.pointers[0]) {
					self.mode = Mode_Pan{}
				} else {
					self.mode = Mode_No_Drag {
						staged_release = true,
					}
				}
			}
		} else {
			gesture_recognizer_finish(self, now, end(.Settle if pinch.tap else .Glide, cancelled))
			if pinch.tap && !cancelled {
				mid := (pinch.last[0] + pinch.last[1]) * 0.5
				append(&self.events, Gesture_Event_Two_Finger_Tap{position = mid})
				two := self.options.gestures.two_finger_tap
				if two.enabled {
					gesture_recognizer_tap_zoom(self, mid, two.zoom_levels, two.anchor, now)
				}
			}
		}
	case Mode_Press:
		if !lifted {
			break
		}
		press := mode
		if press.tap_drag {
			self.last_tap = nil
		}
		gesture_recognizer_finish(self, now, end(.Settle, cancelled))
		if cancelled || press.long_pressed {
			break
		}
		pos := pointer.down if press.tap_drag else pointer.position
		if now - pointer.down_at >= gesture_recognizer_long_press_ms(self) {
			self.last_tap = nil
			append(&self.events, Gesture_Event_Long_Press{id = pointer.id, position = pos})
		} else if press.tap_drag {
			append(
				&self.events,
				Gesture_Event_Tap{id = pointer.id, position = pos},
				Gesture_Event_Double_Tap{id = pointer.id, position = pos},
			)
			gesture_recognizer_double_tap_zoom(self, pointer, pos, now)
		} else {
			gesture_recognizer_tap(self, pointer, now)
		}
	case Mode_Tap_Drag:
		if lifted {
			self.last_tap = nil
			gesture_recognizer_finish(self, now, end(.Glide, cancelled))
		}
	case Mode_Box_Zoom:
		gesture_recognizer_finish(self, now, end(.Stop, cancelled))
		if !cancelled && gesture_recognizer_box_zoom_enabled(self) {
			gesture_recognizer_zoom_to_box(self, pointer.down, position.? or_else pointer.position)
		}
	case Mode_Pan:
		if lifted {
			gesture_recognizer_finish(self, now, end(.Glide, cancelled))
		}
	case Mode_Rotate:
		gesture_recognizer_finish(self, now, end(.Glide, cancelled))
	case Mode_No_Drag:
		if lifted {
			gesture_recognizer_finish(self, now, end(.Glide if mode.staged_release else .Stop, cancelled))
		}
	case Mode_Pending_Drag:
		clear(&self.pending_moves)
		if lifted {
			gesture_recognizer_finish(self, now, end(.Stop, cancelled))
		}
	case Mode_Idle, Mode_Ignored:
		if lifted {
			gesture_recognizer_finish(self, now, end(.Stop, cancelled))
		}
	}
	return true
}

@(private = "file")
gesture_recognizer_tap :: proc(self: ^Gesture_Recognizer($C), pointer: Pointer, now: f64) {
	id, position := pointer.id, pointer.position
	append(&self.events, Gesture_Event_Tap{id = id, position = position})
	if gesture_recognizer_follows_tap(self, pointer.kind, pointer.down, pointer.down_at) {
		self.last_tap = nil
		append(&self.events, Gesture_Event_Double_Tap{id = id, position = position})
		gesture_recognizer_double_tap_zoom(self, pointer, position, now)
	} else {
		interval := gesture_recognizer_double_tap_interval_ms(self)
		if interval == 0.0 {
			self.last_tap = nil
			append(&self.events, Gesture_Event_Single_Tap{id = id, position = position})
		} else {
			self.last_tap = Pending_Tap {
				id         = id,
				position   = position,
				at         = now,
				kind       = pointer.kind,
				confirm_at = now + interval,
			}
		}
	}
}

@(private = "file")
gesture_recognizer_double_tap_zoom :: proc(self: ^Gesture_Recognizer($C), pointer: Pointer, at: [2]f64, now: f64) {
	dt := self.options.gestures.double_tap
	if dt.enabled {
		levels := -dt.zoom_levels if pointer.flags.zoom_out || self.modes.zoom_out else dt.zoom_levels
		gesture_recognizer_tap_zoom(self, at, levels, dt.anchor, now)
	}
}

@(private = "file")
gesture_recognizer_tap_zoom :: proc(
	self: ^Gesture_Recognizer($C),
	at: [2]f64,
	levels: f64,
	anchor: Gesture_Anchor,
	now: f64,
) {
	if levels != 0.0 {
		gesture_recognizer_delta(self, resolve_anchor(anchor, at), true, {0.0, 0.0, levels, 0.0, 0.0}, now)
	}
}

@(private = "file")
gesture_recognizer_finish :: proc(self: ^Gesture_Recognizer($C), now: f64, finish: Finish) {
	clear(&self.pending_moves)
	switch finish {
	case .Cancel:
		self.mode = Mode_Idle{}
		self.deltas = nil
		self.last_tap = nil
		gesture_recognizer_cancel_phase(self)
	case .Stop:
		self.mode = Mode_Idle{}
		gesture_recognizer_end_phase(self, nil)
	case .Settle:
		gesture_recognizer_release(self, {}, false)
	case .Glide:
		gesture_recognizer_release(self, tracking_release(&self.tracking, now), true)
	}
}

@(private = "file")
gesture_recognizer_release :: proc(self: ^Gesture_Recognizer($C), release: Recognizer_Release, inferred: bool) {
	self.mode = Mode_Idle{}
	gesture_recognizer_end_phase(self, recognizer_release_into_release(release, self.options.axes, inferred))
}

@(private = "file")
gesture_recognizer_follows_tap :: proc(
	self: ^Gesture_Recognizer($C),
	kind: Pointer_Kind,
	position: [2]f64,
	now: f64,
) -> bool {
	tap, waiting := self.last_tap.?
	return(
		waiting &&
		tap.kind == kind &&
		now - tap.at < gesture_recognizer_double_tap_interval_ms(self) &&
		linalg.distance(tap.position, position) < self.options.metrics.double_tap_slop \
	)
}

@(private = "file")
gesture_recognizer_zoom_to_box :: proc(self: ^Gesture_Recognizer($C), a, b: [2]f64) {
	size := linalg.abs(b - a)
	if size.x < 1.0 || size.y < 1.0 {
		return
	}
	center, zoom, ok := gesture_camera_camera_for_box(&self.camera.gesture_camera, a, b)
	if !ok {
		return
	}
	update := Camera_Update {
		mode = .Jump,
		camera = {center = center, zoom = zoom},
		phase = .None,
	}
	if duration := self.options.gestures.box_zoom.duration; duration != 0 {
		update.mode = .Ease
		update.animation = {
			duration      = duration,
			easing        = EASE,
			transition_id = self.options.transition_id,
		}
	}
	gesture_recognizer_step_to(self, &update)
}

// What the limit of a step's ease captures.
@(private = "file")
Step_Limit_Env :: struct {
	camera: ^Gesture_Camera, // Borrowed: valid until the call returns.
	part:   int,
}

// Keeps a step's zoom in the camera's range; the other parts have no limit.
@(private = "file")
step_limit :: proc(value: f64, captures: ^Step_Limit_Env) -> f64 {
	return within_zoom_range(captures.camera, value) if captures.part == ZOOM else value
}

@(private = "file")
gesture_recognizer_delta :: proc(
	self: ^Gesture_Recognizer($C),
	anchor: Maybe([2]f64),
	discrete: bool,
	amounts: [PARTS]f64,
	now: f64,
) -> bool {
	amounts := amounts
	enabled := gesture_recognizer_enabled_parts(self)
	for &amount, i in amounts {
		if !enabled[i] || !support.is_finite(amount) {
			amount = 0.0
		}
	}
	if amounts == {} {
		return false
	}
	duration := gesture_recognizer_step_duration_ms(self)
	max_zoom := self.options.gestures.deltas.max_step_zoom
	gesture := self.deltas.? or_else Delta_Gesture{idle_until = now}
	gesture.idle_until = now + gesture_recognizer_delta_idle_ms(self)
	if !self.begun {
		tracking_reset(&self.tracking, now)
	}
	gesture_recognizer_begin(self)
	if discrete && duration > 0.0 {
		for amount, part in amounts {
			if amount == 0.0 {
				continue
			}
			env := Step_Limit_Env {
				camera = &self.camera.gesture_camera,
				part   = part,
			}
			gesture.eases[part] = step_ease_retarget(
				gesture.eases[part],
				amount,
				anchor,
				now,
				duration,
				step_limit,
				&env,
			)
		}
	} else {
		if discrete {
			amounts[ZOOM] = within_zoom_range(&self.camera.gesture_camera, amounts[ZOOM])
		} else {
			amounts[ZOOM] = support.clamp_nan(amounts[ZOOM], -max_zoom, max_zoom)
		}
		parts: Anchored_Parts
		for amount, i in amounts {
			parts[i] = {amount, anchor}
		}
		gesture_recognizer_apply_parts(self, parts, discrete)
		if _, idle := self.mode.(Mode_Idle); !discrete && idle {
			tracking_record(&self.tracking, now, parts)
		}
	}
	self.deltas = gesture
	return true
}

@(private = "file")
gesture_recognizer_delta_end :: proc(self: ^Gesture_Recognizer($C), fling: Maybe(Fling), now: f64) -> bool {
	if _, idle := self.mode.(Mode_Idle); !idle {
		return false
	}
	under_way := self.begun && self.deltas != nil
	release: Recognizer_Release
	if thrown, ok := fling.?; ok {
		release = gesture_recognizer_fling_release(self, thrown)
	} else if under_way {
		release = tracking_release(&self.tracking, now)
	} else {
		return false
	}
	if !under_way {
		if recognizer_release_is_empty(&release) {
			return false
		}
		gesture_recognizer_begin(self)
	}
	if deltas, ok := self.deltas.?; ok && !delta_gesture_is_easing(&deltas) {
		self.deltas = nil
	}
	gesture_recognizer_release(self, release, fling == nil)
	return true
}

@(private = "file")
gesture_recognizer_fling_release :: proc(self: ^Gesture_Recognizer($C), fling: Fling) -> Recognizer_Release {
	raw := [PARTS]f64{fling.pan.x, fling.pan.y, fling.zoom, fling.bearing, fling.pitch}
	speeds: [PARTS]f64
	enabled := gesture_recognizer_enabled_parts(self)
	for value, i in raw {
		if enabled[i] && support.is_finite(value) {
			speeds[i] = value
		}
	}
	if !support.is_finite(fling.pan.x) || !support.is_finite(fling.pan.y) {
		speeds[PAN_X] = 0.0
		speeds[PAN_Y] = 0.0
	}
	return {speeds = speeds, anchors = {fling.anchor, fling.anchor, fling.anchor, fling.anchor}}
}

// Ends the deltas alone: a tap waiting to confirm isn't theirs to drop.
@(private = "file")
gesture_recognizer_delta_cancel :: proc(self: ^Gesture_Recognizer($C)) -> bool {
	if _, idle := self.mode.(Mode_Idle); !idle || self.deltas == nil {
		return false
	}
	self.deltas = nil
	gesture_recognizer_cancel_phase(self)
	return true
}

@(private = "file")
resolve_anchor :: proc(anchor: Gesture_Anchor, focal: [2]f64) -> Maybe([2]f64) {
	if anchor == .Focal_Point {
		return focal
	}
	return nil
}

@(private = "file")
within_zoom_range :: proc(camera: ^Gesture_Camera, levels: f64) -> f64 {
	to_min, to_max := gesture_camera_zoom_headroom(camera)
	return support.clamp_nan(levels, support.min_num(to_min, 0.0), support.max_num(to_max, 0.0))
}

@(private = "file")
angle :: proc(a, b: [2]f64) -> f64 {
	return math.to_degrees(libc.atan2(linalg.cross(a, b), linalg.dot(a, b)))
}
