package mln_engine

import "core:strings"
import "core:time"
import "mln:support"

// How gestures move each part of the camera, how individual gestures behave,
// and the recognizer's platform and accessibility metrics.

// The point that a gesture's zoom or rotation holds in place. An
// `Input_Delta` or a `Fling` carries its own anchor instead.
Gesture_Anchor :: enum {
	// The gesture's focal point: pointer position, pinch midpoint, or press
	// point.
	Focal_Point,
	// The camera's center, where the camera's focus places it in the
	// visible area, the view less the viewport's padding.
	Camera_Center,
}

// Which camera axes gestures may drive.
//
// The default is `GESTURE_AXES_DEFAULT`, not the zero value.
Gesture_Axes :: struct {
	pan:     bool,
	zoom:    bool,
	bearing: bool,
	pitch:   bool,
}

GESTURE_AXES_DEFAULT :: Gesture_Axes {
	pan     = true,
	zoom    = true,
	bearing = true,
	pitch   = true,
}

// How single-pointer drags move the camera.
//
// The default is `DRAG_OPTIONS_DEFAULT`, not the zero value.
Drag_Options :: struct {
	// Whether single-pointer pan drags pan the map.
	pan:                   bool,
	// Degrees of bearing per logical pixel of rightward rotate drag; negative
	// reverses.
	rotate_bearing_per_px: f64,
	// Degrees of pitch per logical pixel of downward rotate drag; negative
	// tilts up as the pointer drags up.
	rotate_pitch_per_px:   f64,
	// The point held fixed while a rotate drag turns or tilts the map.
	rotate_anchor:         Gesture_Anchor,
}

DRAG_OPTIONS_DEFAULT :: Drag_Options {
	pan                   = true,
	rotate_bearing_per_px = 0.5,
	rotate_pitch_per_px   = -0.5,
	rotate_anchor         = .Camera_Center,
}

// How two-pointer pinch, twist, and tilt gestures move the camera.
//
// The default is `PINCH_OPTIONS_DEFAULT`, not the zero value.
Pinch_Options :: struct {
	// Whether two fingers moving together pan the map.
	pan:                bool,
	// Whether spreading or closing two fingers zooms the map.
	zoom:               bool,
	// Whether twisting two fingers rotates the map.
	rotate:             bool,
	// Whether dragging two fingers vertically tilts the map.
	pitch:              bool,
	// When false, a pinch does not rotate once it starts zooming.
	rotate_during_zoom: bool,
	// The point held fixed while a pinch zooms.
	zoom_anchor:        Gesture_Anchor,
	// The point held fixed while a pinch rotates.
	rotate_anchor:      Gesture_Anchor,
	// Degrees of pitch per logical pixel of downward two-finger drag;
	// negative tilts up as fingers move up.
	pitch_per_px:       f64,
}

PINCH_OPTIONS_DEFAULT :: Pinch_Options {
	pan                = true,
	zoom               = true,
	rotate             = true,
	pitch              = true,
	rotate_during_zoom = true,
	zoom_anchor        = .Focal_Point,
	rotate_anchor      = .Focal_Point,
	pitch_per_px       = -0.5,
}

// How a double-tap drag (quick zoom) zooms the camera.
//
// The default is `TAP_DRAG_OPTIONS_DEFAULT`, not the zero value.
Tap_Drag_Options :: struct {
	// Whether a held second press after a tap zooms on drag instead of
	// panning.
	enabled:     bool,
	// Zoom levels per logical pixel downward; negative zooms in as the
	// pointer moves up.
	zoom_per_px: f64,
	// The point held fixed while zooming.
	anchor:      Gesture_Anchor,
}

TAP_DRAG_OPTIONS_DEFAULT :: Tap_Drag_Options {
	enabled     = true,
	zoom_per_px = f64(1.0) / f64(128.0),
	anchor      = .Camera_Center,
}

// How a double tap or two-finger tap zooms the camera.
Tap_Zoom_Options :: struct {
	// Whether the tap zooms the camera. When false, the tap still reports its
	// `Gesture_Event` for the host to handle.
	enabled:     bool,
	// Zoom levels added on tap; negative zooms out.
	zoom_levels: f64,
	// The point held fixed while zooming.
	anchor:      Gesture_Anchor,
}

// Default double-tap zoom: one level in around the tap.
TAP_ZOOM_OPTIONS_DOUBLE_TAP :: Tap_Zoom_Options {
	enabled     = true,
	zoom_levels = 1.0,
	anchor      = .Focal_Point,
}
// Default two-finger-tap zoom: one level out around the fingers' middle.
TAP_ZOOM_OPTIONS_TWO_FINGER_TAP :: Tap_Zoom_Options {
	enabled     = true,
	zoom_levels = -1.0,
	anchor      = .Focal_Point,
}

// How a box-zoom drag zooms the camera.
//
// The default is `BOX_ZOOM_OPTIONS_DEFAULT`, not the zero value.
Box_Zoom_Options :: struct {
	// Whether box-zoom drags draw a box and zoom to it on release.
	enabled:  bool,
	// How long the ease into the boxed bounds lasts; zero jumps immediately.
	duration: time.Duration,
}

BOX_ZOOM_OPTIONS_DEFAULT :: Box_Zoom_Options {
	enabled  = true,
	duration = 500 * time.Millisecond,
}

// How discrete and continuous deltas (wheel, trackpad, keys, rotary, tap
// zooms) step and end. Each delta holds the anchor it carries.
//
// The default is `DELTA_OPTIONS_DEFAULT`, not the zero value.
Delta_Options :: struct {
	// How long a discrete delta eases; zero applies the full delta immediately
	// within the zoom range without stepping across frames.
	step_duration: time.Duration,
	// Maximum zoom levels applied in one step for continuous deltas and eased
	// discrete steps; eased discrete deltas carry the rest to later frames.
	// Does not cap immediate discrete deltas when `step_duration` is zero.
	// Finite and at least `1e-6`.
	max_step_zoom: f64,
	// Deltas remain one gesture until this long after their last input and
	// ease.
	idle:          time.Duration,
}

DELTA_OPTIONS_DEFAULT :: Delta_Options {
	step_duration = 200 * time.Millisecond,
	max_step_zoom = 1.0,
	idle          = 200 * time.Millisecond,
}

// Per-gesture recognition and mapping rules.
//
// The default is `GESTURE_BEHAVIOR_DEFAULT`, not the zero value.
Gesture_Behavior :: struct {
	drag:           Drag_Options,
	pinch:          Pinch_Options,
	tap_drag:       Tap_Drag_Options,
	double_tap:     Tap_Zoom_Options,
	two_finger_tap: Tap_Zoom_Options,
	box_zoom:       Box_Zoom_Options,
	deltas:         Delta_Options,
}

GESTURE_BEHAVIOR_DEFAULT :: Gesture_Behavior {
	drag           = DRAG_OPTIONS_DEFAULT,
	pinch          = PINCH_OPTIONS_DEFAULT,
	tap_drag       = TAP_DRAG_OPTIONS_DEFAULT,
	double_tap     = TAP_ZOOM_OPTIONS_DOUBLE_TAP,
	two_finger_tap = TAP_ZOOM_OPTIONS_TWO_FINGER_TAP,
	box_zoom       = BOX_ZOOM_OPTIONS_DEFAULT,
	deltas         = DELTA_OPTIONS_DEFAULT,
}

// Platform and accessibility metrics: slops, timeouts, and multi-touch
// recognition thresholds. Distances are in logical pixels.
//
// The default is `GESTURE_METRICS_DEFAULT`, not the zero value.
Gesture_Metrics :: struct {
	// How far a touch or pen gesture may move before it starts; drags,
	// tap-drags, and two-finger transforms start past it.
	touch_slop:             f64,
	// How far a mouse press may move and still be a tap; drags start past it.
	pointer_slop:           f64,
	// Maximum distance between the two taps of a double tap, and maximum
	// travel of a two-finger tap's fingers.
	double_tap_slop:        f64,
	// Maximum time between the two taps of a double tap, and between the two
	// fingers of a two-finger tap.
	double_tap_interval:    time.Duration,
	// How long a press stays still to become a long press (positive).
	long_press:             time.Duration,
	// Zoom levels a pinch spreads or closes before it starts zooming.
	pinch_zoom_threshold:   f64,
	// Logical pixels along the fingers' circle a twist travels before it
	// starts rotating.
	pinch_rotate_threshold: f64,
	// Logical pixels both fingers must move before two-finger tilt vs pinch
	// is decided.
	pinch_pitch_slop:       f64,
}

GESTURE_METRICS_DEFAULT :: Gesture_Metrics {
	touch_slop             = 8.0,
	pointer_slop           = 3.0,
	double_tap_slop        = 40.0,
	double_tap_interval    = 300 * time.Millisecond,
	long_press             = 500 * time.Millisecond,
	pinch_zoom_threshold   = 0.1,
	pinch_rotate_threshold = 25.0,
	pinch_pitch_slop       = 2.0,
}

// Why `Gesture_Options` are out of range; nil is success.
Invalid_Gesture_Options :: union {
	Invalid_Gesture_Options_Rate,
	Invalid_Gesture_Options_Max_Step_Zoom,
	Invalid_Gesture_Options_Metric,
	Invalid_Gesture_Options_Long_Press,
}

Invalid_Gesture_Options_Rate :: struct {}

Invalid_Gesture_Options_Max_Step_Zoom :: struct {}

// The metric's name, a constant.
Invalid_Gesture_Options_Metric :: distinct string

Invalid_Gesture_Options_Long_Press :: struct {}

// Writes the message of `err`; nothing for nil.
invalid_gesture_options_format :: proc(b: ^strings.Builder, err: Invalid_Gesture_Options) {
	switch e in err {
	case Invalid_Gesture_Options_Rate:
		strings.write_string(b, "gesture rates and tap zoom levels must be finite")
	case Invalid_Gesture_Options_Max_Step_Zoom:
		strings.write_string(b, "deltas.max_step_zoom must be finite and at least 1e-6")
	case Invalid_Gesture_Options_Metric:
		strings.write_string(b, "gesture metric ")
		strings.write_string(b, string(e))
		strings.write_string(b, " must be finite and not negative")
	case Invalid_Gesture_Options_Long_Press:
		strings.write_string(b, "long_press must be positive")
	}
}

// How the recognizer moves each part of the camera, interprets gestures, and
// applies platform slops and timeouts.
//
// The default is `GESTURE_OPTIONS_DEFAULT`, not the zero value.
Gesture_Options :: struct {
	axes:                 Gesture_Axes,
	gestures:             Gesture_Behavior,
	metrics:              Gesture_Metrics,

	// Whether a press stops every camera animation, so that the map holds
	// still under it, or only the recognizer's own.
	interrupt_animations: bool,
	// The `Animation_Options.transition_id` of the eases and momentum the
	// recognizer starts.
	transition_id:        u64,
}

// Checks every gesture rate and platform metric. nil is success.
@(require_results)
gesture_options_validate :: proc(self: ^Gesture_Options) -> Invalid_Gesture_Options {
	rates := [?]f64 {
		self.gestures.drag.rotate_bearing_per_px,
		self.gestures.drag.rotate_pitch_per_px,
		self.gestures.pinch.pitch_per_px,
		self.gestures.tap_drag.zoom_per_px,
		self.gestures.double_tap.zoom_levels,
		self.gestures.two_finger_tap.zoom_levels,
	}
	for value in rates {
		if !support.is_finite(value) {
			return Invalid_Gesture_Options_Rate{}
		}
	}
	if !support.is_finite(self.gestures.deltas.max_step_zoom) || self.gestures.deltas.max_step_zoom < 1e-6 {
		return Invalid_Gesture_Options_Max_Step_Zoom{}
	}
	Named :: struct {
		name:  string,
		value: f64,
	}
	metrics := [?]Named {
		{"touch_slop", self.metrics.touch_slop},
		{"pointer_slop", self.metrics.pointer_slop},
		{"double_tap_slop", self.metrics.double_tap_slop},
		{"pinch_zoom_threshold", self.metrics.pinch_zoom_threshold},
		{"pinch_rotate_threshold", self.metrics.pinch_rotate_threshold},
		{"pinch_pitch_slop", self.metrics.pinch_pitch_slop},
	}
	for metric in metrics {
		if !support.is_finite(metric.value) || metric.value < 0.0 {
			return Invalid_Gesture_Options_Metric(metric.name)
		}
	}
	if self.metrics.long_press == 0 {
		return Invalid_Gesture_Options_Long_Press{}
	}
	return nil
}

GESTURE_OPTIONS_DEFAULT :: Gesture_Options {
	axes                 = GESTURE_AXES_DEFAULT,
	gestures             = GESTURE_BEHAVIOR_DEFAULT,
	metrics              = GESTURE_METRICS_DEFAULT,
	interrupt_animations = true,
	// "gestures" in ASCII.
	transition_id        = 0x6765_7374_7572_6573,
}
