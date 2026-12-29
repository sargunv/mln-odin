package mln_engine

// What hosts feed the recognizer, and the gestures it reports back.
//
// Hosts translate each platform event on its own, with no memory: which
// buttons and keys map to a pointer's `Drag_Action`, `Pointer_Flags` and
// `Modes`, and how far a wheel, dial or key moves the camera
// (`Input_Delta`). The recognizer interprets them over time.

// What kind of device a pointer is. Determines which slop applies and pairs
// double taps by device kind; touches may also track multiple pointers.
Pointer_Kind :: enum {
	Mouse,
	Touch,
	Pen,
}

// What a single-pointer drag does once the pointer crosses its slop.
Drag_Action :: enum {
	// Pans the map, unless held `Modes` override it.
	Pan,
	// Never starts a single-pointer drag; taps, long presses, and any
	// gestures opted into via `Pointer_Flags` (pinch, double-tap drag) still
	// run.
	None,
	// Sideways turns the map and up and down tilts it.
	Rotate,
	// Draws a box that the map zooms to when the pointer lifts.
	Box_Zoom,
	// Holds the drag when the pointer crosses slop and emits
	// `Gesture_Event_Drag_Pending` until the host supplies the resolved
	// action with `Input_Drag_Decision` (which may also arrive before slop
	// is crossed). `Pointer_Flags.allow_tap_drag` still takes precedence
	// over `drag_action`. Hosts must use a fresh pointer `id` for each
	// deferred press while an earlier press's decision may still be in flight.
	Defer,
}

// Per-pointer gesture capabilities on `Input_Pointer_Down`.
Pointer_Flags :: struct {
	// May join a two-pointer pinch, twist, or tilt (independent of
	// `drag_action`).
	allow_pinch:    bool,
	// May start a double-tap drag (quick zoom) when pressed right after a tap
	// (takes precedence over `drag_action`, including `Drag_Action.None`).
	allow_tap_drag: bool,
	// A double tap by this pointer zooms out instead of in.
	zoom_out:       bool,
}

// The default flags for `kind`: touches allow pinch and double-tap drag;
// mouse and pen pointers start with none.
@(require_results)
pointer_flags_for_kind :: proc(kind: Pointer_Kind) -> Pointer_Flags {
	touch := kind == .Touch
	return {allow_pinch = touch, allow_tap_drag = touch}
}

// What held keys select for `Drag_Action.Pan` drags and double taps
// (`Input`'s `Modes`). A drag reads the modes when it crosses slop (or when
// `Input_Drag_Decision` resolves a pending drag to `Drag_Action.Pan`)
// and keeps them until it ends, and a double tap when it lifts; rotating wins
// over a box zoom.
Modes :: struct {
	// Sideways turns the map and up and down tilts it.
	rotate:   bool,
	// Draws a box that the map zooms to when the pointer lifts.
	box_zoom: bool,
	// A double tap zooms out instead of in.
	zoom_out: bool,
}

// One input, in logical pixels from the viewport's top-left corner.
//
// When the view loses focus, hosts cancel the pointers they sent and send
// empty modes.
Input :: union #no_nil {
	Input_Pointer_Down,
	Input_Pointer_Move,
	Input_Pointer_Up,
	Input_Pointer_Cancel,
	// The modes that held keys select, for every pointer.
	Modes,
	Input_Delta,
	Input_Delta_End,
	Input_Delta_Cancel,
	Input_Drag_Decision,
	Input_Confirm_Tap,
}

// A pointer went down with the host's chosen `drag_action` and `flags`.
// Hosts send no pointer whose buttons mean nothing, such as a mouse's
// middle button.
Input_Pointer_Down :: struct {
	id:          u32,
	kind:        Pointer_Kind,
	position:    Screen_Coordinate,
	drag_action: Drag_Action,
	flags:       Pointer_Flags,
}

Input_Pointer_Move :: struct {
	id:       u32,
	position: Screen_Coordinate,
}

Input_Pointer_Up :: struct {
	id:       u32,
	position: Screen_Coordinate,
}

// The platform or the host took the pointer away (a system gesture,
// lost capture, Escape during a box zoom): no tap and no momentum.
Input_Pointer_Cancel :: struct {
	id: u32,
}

// Camera movement from anything but a pointer (a wheel, a trackpad
// scroll, a dial, a crown, keys, buttons, a pinch or a pan the platform
// recognized), which the host converts into camera units: `pan` moves
// the map's content on screen in logical pixels, `zoom` adds levels,
// `bearing` turns clockwise in degrees, and `pitch` tilts in degrees.
// Zoom and turns hold `anchor` in place, or the camera's center when
// `anchor` is nil. A pinch the platform recognized, which scales by
// `s` and turns its fingers `r` degrees clockwise, is a zoom of `log2(s)`
// and a bearing of `-r` around its center: the map turns with the
// fingers.
//
// A continuous delta (a trackpad scroll, a platform pinch) applies at
// once. A discrete one (a wheel detent, a key press) eases, and a quick
// run of them merges into one ease that speeds up. Deltas are one
// gesture until they idle, or until `Input_Delta_End` or
// `Input_Delta_Cancel` ends them. During a pointer gesture they join
// it, and a pointer that goes down takes over from them.
Input_Delta :: struct {
	anchor:   Maybe(Screen_Coordinate),
	discrete: bool,
	pan:      Screen_Coordinate,
	zoom:     f64,
	bearing:  f64,
	pitch:    f64,
}

// The platform ended the deltas under way, as when the fingers of a
// pinch or a pan it recognized lift: they glide on at `fling`, or
// without one at the speed their continuous deltas had over their last
// 100 ms, by the map's configured momentum. With no deltas under way, a fling
// starts and releases a gesture of its own, such as an Android Auto
// `onFling`. Discrete deltas still easing finish their ease. During a
// pointer gesture it does nothing: the pointers end the gesture.
Input_Delta_End :: struct {
	fling: Maybe(Fling),
}

// The platform took the deltas under way away: nothing continues, and
// the camera's animations stop. During a pointer gesture it does
// nothing.
Input_Delta_Cancel :: struct {}

// Resolves a pointer's `Drag_Action.Defer` with `drag_action` (any
// action other than `Drag_Action.Defer`). May be sent either before
// the pointer crosses slop or in response to
// `Gesture_Event_Drag_Pending`; ignored if the pointer is no longer
// waiting on a decision. Because decisions match by `id`, do not reuse a
// pointer `id` across deferred presses while an earlier decision may
// still arrive.
Input_Drag_Decision :: struct {
	id:          u32,
	drag_action: Drag_Action,
}

// Confirms a pending tap by pointer `id` immediately: reports it as a
// `Gesture_Event_Single_Tap` now instead of waiting for
// `metrics.double_tap_interval`, and pairs no later press with it.
// Ignored if that tap is no longer pending (it was already confirmed,
// paired with a later press, or cleared). Because confirmations match
// by `id`, do not reuse a pointer `id` across taps while an earlier
// tap's confirmation may still arrive.
Input_Confirm_Tap :: struct {
	id: u32,
}

// The speeds of a release the platform measured, per second in
// `Input_Delta`'s units. Zooms and turns hold `anchor` in place, or the
// camera's center when nil.
Fling :: struct {
	anchor:  Maybe(Screen_Coordinate),
	pan:     Screen_Coordinate,
	zoom:    f64,
	bearing: f64,
	pitch:   f64,
}

// What a gesture means beyond moving the camera. Double taps and two-finger
// taps also zoom, as the options say.
Gesture_Event :: union #no_nil {
	Gesture_Event_Tap,
	Gesture_Event_Single_Tap,
	Gesture_Event_Long_Press,
	Gesture_Event_Double_Tap,
	Gesture_Event_Two_Finger_Tap,
	Gesture_Event_Drag_Pending,
}

// The pointer `id` pressed and lifted without moving the map, before a
// long press. Emitted immediately on lift, including for each tap of a
// double tap.
Gesture_Event_Tap :: struct {
	id:       u32,
	position: Screen_Coordinate,
}

// A `Gesture_Event_Tap` confirmed not to be the first tap of a double tap
// or double-tap drag, once `metrics.double_tap_interval` elapses (or
// immediately on lift when that interval is zero, when the host sends
// `Input_Confirm_Tap`, or when a later press cannot pair with it).
Gesture_Event_Single_Tap :: struct {
	id:       u32,
	position: Screen_Coordinate,
}

// The pointer `id` stayed pressed and still for the long-press timeout;
// its lift makes no tap.
Gesture_Event_Long_Press :: struct {
	id:       u32,
	position: Screen_Coordinate,
}

// The second tap of a double tap, by pointer `id`.
Gesture_Event_Double_Tap :: struct {
	id:       u32,
	position: Screen_Coordinate,
}

// Two fingers tapped together, around `position`.
Gesture_Event_Two_Finger_Tap :: struct {
	position: Screen_Coordinate,
}

// The pointer `id` went down with `Drag_Action.Defer` at `origin` and
// crossed its slop at `position`. The recognizer holds the drag until the
// host sends `Input_Drag_Decision`, a second finger starts a pinch, or
// the pointer ends.
Gesture_Event_Drag_Pending :: struct {
	id:       u32,
	origin:   Screen_Coordinate,
	position: Screen_Coordinate,
}
