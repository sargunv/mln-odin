#+test
#+private file
package mln_engine

import "core:c/libc"
import "core:math"
import "core:slice"
import "core:testing"
import "core:time"
import "mln:support"
import "mln:support/testkit"

expect_events :: proc(t: ^testing.T, rig: ^Rig, expected: []Gesture_Event, loc := #caller_location) {
	events := gesture_recognizer_take_events(&rig.input)
	defer delete(events)
	testing.expectf(t, slice.equal(events[:], expected), "expected %v, got %v", expected, events, loc = loc)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__pinching_zooms_and_twisting_rotates_around_the_fingers :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_down(&rig, 2, .Touch, 500.0, 300.0)
	ground := rig_unproject(&rig, p(400.0, 300.0))
	// Spread to twice the distance and turn a quarter clockwise.
	for i in 1 ..= 20 {
		k := f64(i) / 20.0
		half := 100.0 * (1.0 + k)
		sin, cos := support.sin_cos(k * (f64(math.PI) / 2.0))
		dx, dy := cos * half, sin * half
		rig.now += 16.0
		rig_to(&rig, 1, 400.0 - dx, 300.0 - dy)
		rig_to(&rig, 2, 400.0 + dx, 300.0 + dy)
		rig_frame(&rig)
	}
	// The first 0.1 levels of spread only arm the zoom.
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + 0.93, epsilon = 0.02)
	// Clockwise fingers turn the map clockwise: the bearing decreases, by
	// all but the 14 degrees (25 px of arc) that arm the rotation and the 4°
	// absorbed leaving the default ±12°/0.5 displayed north detent.
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), -72.5, epsilon = 1.0)
	under := rig_project(&rig, ground)
	testing.expectf(t, distance(under, p(400.0, 300.0)) < 1.0, "%v", under)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__platform_pinches_zoom_turn_and_glide_when_they_end :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	ground := rig_unproject(&rig, p(200.0, 200.0))
	for _ in 0 ..< 10 {
		rig.now += 16.0
		rig_pinch(&rig, math.pow(f64(2.0), 0.05), -2.0)
	}
	testing.expect(
		t,
		gesture_recognizer_is_active(&rig.input) && transform_is_gesture_in_progress(&rig.input.camera.transform),
	)
	// Half a level in, and 20° counterclockwise minus the 4° absorbed leaving
	// the default displayed ±12°/0.5 north detent.
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 12.5, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), 16.0, epsilon = 1e-9)
	under := rig_project(&rig, ground)
	testing.expectf(t, distance(under, p(200.0, 200.0)) < 1e-5, "%v", under)
	testing.expect(t, rig_delta_end(&rig, nil))
	testing.expect(t, !gesture_recognizer_is_active(&rig.input))
	testing.expect(
		t,
		transform_is_gesture_in_progress(&rig.input.camera.transform),
		"the gesture lasts through its glide",
	)
	rig_settle(&rig)
	// 0.05 levels and 2 degrees per 16 ms glide on, as touch pinches do.
	testing.expectf(t, rig_zoom(&rig) > 12.7, "%v", rig_zoom(&rig))
	testing.expectf(t, rig_bearing(&rig) > 25.0, "%v", rig_bearing(&rig))
	testing.expect(t, !transform_is_gesture_in_progress(&rig.input.camera.transform))
	under = rig_project(&rig, ground)
	testing.expectf(t, distance(under, p(200.0, 200.0)) < 1e-3, "the glide holds the center: %v", under)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__a_platform_pinch_held_still_before_it_ends_doesnt_glide :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	for _ in 0 ..< 10 {
		rig.now += 16.0
		rig_pinch(&rig, math.pow(f64(2.0), 0.05), 1.5)
	}
	rig.now += 100.0
	testing.expect(t, rig_delta_end(&rig, nil))
	zoom, bearing := rig_zoom(&rig), rig_bearing(&rig)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom, epsilon = 1e-9)
	// Only the bearing snap could move it, and ~-11 degrees is past its 7.
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), bearing, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__two_fingers_moving_up_together_tilt :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 400.0)
	rig_down(&rig, 2, .Touch, 500.0, 400.0)
	for i in 1 ..= 10 {
		rig.now += 16.0
		y := 400.0 - 10.0 * f64(i)
		rig_to(&rig, 1, 300.0, y)
		rig_to(&rig, 2, 500.0, y)
	}
	testing.expectf(t, rig_pitch(&rig) > 40.0, "%v", rig_pitch(&rig))
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 12.0, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__a_negative_tap_drag_zoom_zooms_in_as_the_drag_moves_up :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.tap_drag.zoom_per_px = -1.0 / 128.0
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	tap_drag(&rig, 300.0, 300.0, -128.0, false)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + 1.0, epsilon = 1e-9)
	tap_drag(&rig, 300.0, 300.0, 256.0, false)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom - 1.0, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__a_tap_drag_anchored_on_its_press_holds_the_ground_there :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.tap_drag.anchor = .Focal_Point
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	test_camera_detents(&rig.input.camera, CAMERA_DETENTS_NONE)
	press := p(200.0, 200.0)
	ground := rig_unproject(&rig, press)
	tap_drag(&rig, press.x, press.y, 128.0, true)
	testing.expectf(t, rig_zoom(&rig) > zoom + 1.0, "%v", rig_zoom(&rig))
	under := rig_project(&rig, ground)
	testing.expectf(t, distance(under, press) < 1e-6, "%v", under)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__rotate_and_pitch_turn_their_gestures_off :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	off := GESTURE_OPTIONS_DEFAULT
	off.axes.bearing = false
	off.axes.pitch = false

	// A rotate drag neither turns nor pitches.
	{
		rig := rig_with(&off)
		defer rig_destroy(&rig)
		rig_down_with(&rig, 1, .Mouse, 400.0, 300.0, ROTATE)
		for i in 1 ..= 10 {
			rig.now += 16.0
			rig_to(&rig, 1, 400.0 + 10.0 * f64(i), 300.0 - 10.0 * f64(i))
		}
		rig_up(&rig, 1, 500.0, 200.0)
		rig_settle(&rig)
		testing.expect_value(t, rig_bearing(&rig), 0.0)
		testing.expect_value(t, rig_pitch(&rig), 0.0)
	}

	// Two fingers twisting apart zoom without turning.
	{
		rig := rig_with(&off)
		defer rig_destroy(&rig)
		rig_down(&rig, 1, .Touch, 300.0, 300.0)
		rig_down(&rig, 2, .Touch, 500.0, 300.0)
		for i in 1 ..= 20 {
			k := f64(i) / 20.0
			half := 100.0 * (1.0 + k)
			dy, dx := support.sin_cos(k * (f64(math.PI) / 2.0))
			rig.now += 16.0
			rig_to(&rig, 1, 400.0 - dx * half, 300.0 - dy * half)
			rig_to(&rig, 2, 400.0 + dx * half, 300.0 + dy * half)
			rig_frame(&rig)
		}
		testing.expectf(t, rig_zoom(&rig) > 12.5, "%v", rig_zoom(&rig))
		testing.expect_value(t, rig_bearing(&rig), 0.0)
	}

	// Two fingers moving up together pan instead of tilting.
	{
		rig := rig_with(&off)
		defer rig_destroy(&rig)
		rig_down(&rig, 1, .Touch, 300.0, 400.0)
		rig_down(&rig, 2, .Touch, 500.0, 400.0)
		for i in 1 ..= 10 {
			rig.now += 16.0
			y := 400.0 - 10.0 * f64(i)
			rig_to(&rig, 1, 300.0, y)
			rig_to(&rig, 2, 500.0, y)
		}
		testing.expect_value(t, rig_pitch(&rig), 0.0)
	}

	// A platform pinch zooms without turning.
	{
		rig := rig_with(&off)
		defer rig_destroy(&rig)
		for _ in 0 ..< 10 {
			rig.now += 16.0
			rig_pinch(&rig, math.pow(f64(2.0), 0.05), -2.0)
		}
		rig_delta_end(&rig, nil)
		rig_settle(&rig)
		testing.expectf(t, rig_zoom(&rig) > 12.5, "%v", rig_zoom(&rig))
		testing.expect_value(t, rig_bearing(&rig), 0.0)
	}

	// Deltas that only turn or tilt go unhandled.
	{
		rig := rig_with(&off)
		defer rig_destroy(&rig)
		testing.expect(t, !gesture_recognizer_handle(&rig.input, key(p(0.0, 0.0), 15.0, 0.0), rig.now))
		testing.expect(t, !gesture_recognizer_handle(&rig.input, key(p(0.0, 0.0), 0.0, 10.0), rig.now))
		rig_settle(&rig)
		testing.expect_value(t, rig_zoom(&rig), 12.0)
		testing.expect_value(t, rig_bearing(&rig), 0.0)
		testing.expect_value(t, rig_pitch(&rig), 0.0)
	}
}

// Pinches out by about 0.93 levels and tilts by about 5° with two fingers,
// holds still so nothing glides, and lifts both; returns the zoom and pitch
// once everything settles.
pinch_and_tilt :: proc(detents: Camera_Detents) -> (zoom, pitch: f64) {
	rig := rig_make()
	defer rig_destroy(&rig)
	test_camera_detents(&rig.input.camera, detents)
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_down(&rig, 2, .Touch, 500.0, 300.0)
	for i in 1 ..= 20 {
		half := 100.0 * (1.0 + f64(i) / 20.0)
		rig.now += 16.0
		rig_to(&rig, 1, 400.0 - half, 300.0)
		rig_to(&rig, 2, 400.0 + half, 300.0)
		rig_frame(&rig)
	}
	rig.now += 100.0
	rig_up(&rig, 1, 200.0, 300.0)
	rig_up(&rig, 2, 600.0, 300.0)
	rig_settle(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 400.0)
	rig_down(&rig, 2, .Touch, 500.0, 400.0)
	for i in 1 ..= 14 {
		rig.now += 16.0
		y := 400.0 - f64(i)
		rig_to(&rig, 1, 300.0, y)
		rig_to(&rig, 2, 500.0, y)
	}
	rig.now += 100.0
	rig_up(&rig, 1, 300.0, 386.0)
	rig_up(&rig, 2, 500.0, 386.0)
	rig_settle(&rig)
	return rig_zoom(&rig), rig_pitch(&rig)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__zoom_and_pitch_settle_only_when_their_detent_snaps_are_set :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// By default zoom and pitch stay where the gesture left them.
	zoom, pitch := pinch_and_tilt(CAMERA_DETENTS_DEFAULT)
	testing.expectf(t, abs(zoom - support.round(zoom)) > 0.05, "%v", zoom)
	testing.expectf(t, pitch > 1.0, "%v", pitch)
	// Whole zoom levels and flat pitch within 7°.
	detents := CAMERA_DETENTS_DEFAULT
	detents.zoom = DETENT_ZOOM
	detents.zoom.width = 0.0
	detents.zoom.strength = 0.0
	detents.pitch = DETENT_PITCH
	detents.pitch.width = 0.0
	detents.pitch.strength = 0.0
	zoom, pitch = pinch_and_tilt(detents)
	testkit.expect_abs_diff_eq(t, zoom, support.round(zoom), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, pitch, 0.0, epsilon = 1e-6)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__lifting_a_finger_out_of_a_pinch_doesnt_fling_the_map :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Two fingers pan right at 625 px/s; one lifts, and the other jerks
	// 45 px down over the next 30 ms, then lifts. The jerk belongs to the
	// lift (motion within 100 ms of a lift is ignored), so the release is
	// the pan's.
	rig := rig_make()
	defer rig_destroy(&rig)
	ground := rig_unproject(&rig, p(400.0, 300.0))
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_down(&rig, 2, .Touch, 500.0, 300.0)
	for i in 1 ..= 10 {
		rig.now += 16.0
		dx := 10.0 * f64(i)
		rig_to(&rig, 1, 300.0 + dx, 300.0)
		rig_to(&rig, 2, 500.0 + dx, 300.0)
	}
	rig_up(&rig, 2, 600.0, 300.0)
	for i in 1 ..= 3 {
		rig.now += 10.0
		rig_to(&rig, 1, 400.0, 300.0 + 15.0 * f64(i))
	}
	rig.now += 10.0
	rig_up(&rig, 1, 400.0, 345.0)
	lifted := rig_project(&rig, ground)
	rig_settle(&rig)
	after := rig_project(&rig, ground)
	moved := p(after.x - lifted.x, after.y - lifted.y)
	// The pan's 625 px/s glides right, and nothing down.
	testkit.expect_abs_diff_eq(t, moved.x, recognizer_test_glide(625.0), epsilon = 1.0)
	testkit.expect_abs_diff_eq(t, moved.y, 0.0, epsilon = 1e-6)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__a_pinch_whose_touches_meet_keeps_zooming_and_glides_on_release :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_down(&rig, 2, .Touch, 500.0, 300.0)
	// The fingers close from 200 px apart until they meet, then spread to
	// 300 px apart. The rig's camera takes no invalid delta.
	closing_then_spreading: [4 + 10]f64
	for i in 0 ..< 4 {
		closing_then_spreading[i] = 25.0 * f64(3 - i)
	}
	for i in 1 ..= 10 {
		closing_then_spreading[3 + i] = 15.0 * f64(i)
	}
	for half in closing_then_spreading {
		rig.now += 16.0
		rig_to(&rig, 1, 400.0 - half, 300.0)
		rig_to(&rig, 2, 400.0 + half, 300.0)
		rig_frame(&rig)
	}
	// Each finger moves in turn: three levels out from 200 px to 25, where
	// the first finger reaches the other, and log2(300 / 15) in from the
	// 15 px that its first move apart opens. The steps into and out of the
	// meeting have no ratio to zoom by.
	zoom := rig_zoom(&rig)
	testkit.expect_abs_diff_eq(t, zoom, 12.0 - 2.0 + libc.log2(10.0), epsilon = 1e-6)
	rig_up(&rig, 1, 250.0, 300.0)
	rig_up(&rig, 2, 550.0, 300.0)
	rig_settle(&rig)
	testing.expectf(t, rig_zoom(&rig) > zoom + 0.1, "%v -> %v", zoom, rig_zoom(&rig))
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__pan_and_zoom_turn_their_gestures_off :: proc(t: ^testing.T) {
	testkit.begin(t)
	off := GESTURE_OPTIONS_DEFAULT
	off.axes.pan = false
	off.axes.zoom = false

	// A drag doesn't pan, and a double tap doesn't zoom but still reports.
	rig := rig_with(&off)
	defer rig_destroy(&rig)
	ground := rig_unproject(&rig, p(400.0, 300.0))
	rig_fling(&rig, 400.0, 20.0)
	testing.expect(t, distance(rig_project(&rig, ground), p(400.0, 300.0)) < 1e-6)
	rig_down(&rig, 1, .Touch, 200.0, 200.0)
	rig_up(&rig, 1, 200.0, 200.0)
	rig.now += 100.0
	rig_down(&rig, 1, .Touch, 200.0, 200.0)
	rig_up(&rig, 1, 200.0, 200.0)
	rig_settle(&rig)
	testing.expect_value(t, rig_zoom(&rig), 12.0)
	events := gesture_recognizer_take_events(&rig.input)
	defer delete(events)
	testing.expect(
		t,
		slice.contains(events[:], Gesture_Event(Gesture_Event_Double_Tap{id = 1, position = p(200.0, 200.0)})),
	)

	// Spreading and moving two fingers neither zooms nor pans.
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_down(&rig, 2, .Touch, 500.0, 300.0)
	for i in 1 ..= 10 {
		half := 100.0 * (1.0 + f64(i) / 10.0)
		rig.now += 16.0
		rig_to(&rig, 1, 450.0 - half, 300.0)
		rig_to(&rig, 2, 450.0 + half, 300.0)
	}
	rig_up(&rig, 1, 250.0, 300.0)
	rig_up(&rig, 2, 650.0, 300.0)
	rig_settle(&rig)
	testing.expect_value(t, rig_zoom(&rig), 12.0)
	testing.expect(t, distance(rig_project(&rig, ground), p(400.0, 300.0)) < 1e-6)

	// A box-zoom drag pans nothing rather than zooming to a box, and deltas
	// that pan or zoom go unhandled.
	rig_down_with(&rig, 1, .Mouse, 100.0, 100.0, BOX)
	rig_to(&rig, 1, 500.0, 400.0)
	testing.expect_value(t, gesture_recognizer_box_zoom(&rig.input), nil)
	rig_up(&rig, 1, 500.0, 400.0)
	testing.expect(t, !gesture_recognizer_handle(&rig.input, key(p(100.0, 0.0), 0.0, 0.0), rig.now))
	testing.expect(t, !gesture_recognizer_handle(&rig.input, detents(p(100.0, 100.0), -1.0), rig.now))
	rig_settle(&rig)
	testing.expect_value(t, rig_zoom(&rig), 12.0)
	testing.expect(t, distance(rig_project(&rig, ground), p(400.0, 300.0)) < 1e-6)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__disabled_tap_drag_falls_through_to_pan_while_double_tap_still_fires :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.tap_drag.enabled = false
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	grab := p(200.0, 200.0)
	ground := rig_unproject(&rig, grab)

	// Tap, then quickly press and drag: pans instead of quick-zooming.
	rig_down(&rig, 1, .Touch, grab.x, grab.y)
	rig_up(&rig, 1, grab.x, grab.y)
	rig.now += 150.0
	rig_down(&rig, 1, .Touch, grab.x, grab.y)
	rig.now += 16.0
	rig_to(&rig, 1, grab.x, grab.y + 80.0)
	rig.now += 300.0
	rig_up(&rig, 1, grab.x, grab.y + 80.0)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom, epsilon = 1e-9)
	moved := rig_project(&rig, ground)
	testing.expectf(t, distance(moved, p(grab.x, grab.y + 80.0)) < 1e-6, "%v", moved)

	// A quick second tap without dragging still fires Double_Tap and zooms.
	rig.now += 1000.0
	delete(gesture_recognizer_take_events(&rig.input))
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_up(&rig, 1, 300.0, 300.0)
	rig.now += 150.0
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_up(&rig, 1, 300.0, 300.0)
	events := gesture_recognizer_take_events(&rig.input)
	defer delete(events)
	testing.expectf(
		t,
		slice.contains(events[:], Gesture_Event(Gesture_Event_Double_Tap{id = 1, position = p(300.0, 300.0)})),
		"%v",
		events,
	)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom + 1.0, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__pointer_flags_gate_pinch_and_tap_drag :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	// Touch without allow_pinch doesn't transform, but still recognizes Two_Finger_Tap.
	no_pinch := Pointer_Flags {
		allow_pinch    = false,
		allow_tap_drag = false,
		zoom_out       = false,
	}
	rig_down_action(&rig, 1, .Touch, 300.0, 300.0, .Pan, no_pinch)
	rig_down_action(&rig, 2, .Touch, 500.0, 300.0, .Pan, no_pinch)
	rig.now += 16.0
	rig_to(&rig, 1, 200.0, 300.0)
	rig_to(&rig, 2, 600.0, 300.0)
	rig_up(&rig, 1, 200.0, 300.0)
	rig_up(&rig, 2, 600.0, 300.0)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom, epsilon = 1e-9)
	expect_events(t, &rig, {})

	rig.now += 1000.0
	rig_down_action(&rig, 1, .Touch, 300.0, 300.0, .Pan, no_pinch)
	rig_down_action(&rig, 2, .Touch, 400.0, 300.0, .Pan, no_pinch)
	rig.now += 60.0
	rig_up(&rig, 1, 300.0, 300.0)
	rig_up(&rig, 2, 400.0, 300.0)
	expect_events(t, &rig, {Gesture_Event_Two_Finger_Tap{position = p(350.0, 300.0)}})
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom - 1.0, epsilon = 1e-9)

	// A Pen pointer with allow_tap_drag can quick-zoom.
	rig.now += 1000.0
	pen_tap_drag := Pointer_Flags {
		allow_pinch    = false,
		allow_tap_drag = true,
		zoom_out       = false,
	}
	rig_down_action(&rig, 1, .Pen, 200.0, 200.0, .Pan, pen_tap_drag)
	rig_up(&rig, 1, 200.0, 200.0)
	rig.now += 150.0
	rig_down_action(&rig, 1, .Pen, 200.0, 200.0, .Pan, pen_tap_drag)
	rig.now += 16.0
	rig_to(&rig, 1, 200.0, 328.0)
	rig.now += 300.0
	rig_up(&rig, 1, 200.0, 328.0)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), zoom, epsilon = 1e-9)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__pinch_options_gate_components_and_rotate_during_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Disabling rotate_during_zoom suppresses rotation once zoom locks in.
	{
		options := GESTURE_OPTIONS_DEFAULT
		options.gestures.pinch.rotate_during_zoom = false
		rig := rig_with(&options)
		defer rig_destroy(&rig)
		rig_down(&rig, 1, .Touch, 300.0, 300.0)
		rig_down(&rig, 2, .Touch, 500.0, 300.0)
		// Spread first to activate zoom, then twist while continuing to spread.
		for i in 1 ..= 10 {
			half := 100.0 + 10.0 * f64(i)
			rig.now += 16.0
			rig_to(&rig, 1, 400.0 - half, 300.0)
			rig_to(&rig, 2, 400.0 + half, 300.0)
		}
		for i in 1 ..= 10 {
			sin, cos := support.sin_cos((f64(i) / 10.0) * (f64(math.PI) / 2.0))
			r := f64(200.0)
			rig.now += 16.0
			rig_to(&rig, 1, 400.0 - r * cos, 300.0 - r * sin)
			rig_to(&rig, 2, 400.0 + r * cos, 300.0 + r * sin)
		}
		testing.expectf(t, rig_zoom(&rig) > 12.8, "%v", rig_zoom(&rig))
		testkit.expect_abs_diff_eq(t, rig_bearing(&rig), 0.0, epsilon = 1e-9)
	}

	// Disabling pinch.pitch lets vertical two-finger drags pan instead of tilting.
	{
		options := GESTURE_OPTIONS_DEFAULT
		options.gestures.pinch.pitch = false
		rig := rig_with(&options)
		defer rig_destroy(&rig)
		ground := rig_unproject(&rig, p(400.0, 400.0))
		rig_down(&rig, 1, .Touch, 300.0, 400.0)
		rig_down(&rig, 2, .Touch, 500.0, 400.0)
		for i in 1 ..= 10 {
			rig.now += 16.0
			y := 400.0 - 10.0 * f64(i)
			rig_to(&rig, 1, 300.0, y)
			rig_to(&rig, 2, 500.0, y)
		}
		testkit.expect_abs_diff_eq(t, rig_pitch(&rig), 0.0, epsilon = 1e-9)
		testing.expect(t, rig_project(&rig, ground).y < 350.0)
	}
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__disabling_single_pointer_pan_still_allows_pinch_after_first_touch_moves__case_1_drag_pan_disabled :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	disabling_single_pointer_pan_still_allows_pinch_after_first_touch_moves(t, false, .Pan)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__disabling_single_pointer_pan_still_allows_pinch_after_first_touch_moves__case_2_no_drag_action :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	disabling_single_pointer_pan_still_allows_pinch_after_first_touch_moves(t, true, .None)
}

disabling_single_pointer_pan_still_allows_pinch_after_first_touch_moves :: proc(
	t: ^testing.T,
	drag_pan: bool,
	action: Drag_Action,
) {
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.drag.pan = drag_pan
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	flags := pointer_flags_for_kind(.Touch)
	rig_down_action(&rig, 1, .Touch, 300.0, 300.0, action, flags)
	rig.now += 16.0
	rig_to(&rig, 1, 320.0, 300.0) // crosses slop before finger 2 lands
	rig_down_action(&rig, 2, .Touch, 520.0, 300.0, action, flags)
	for i in 1 ..= 10 {
		half := 100.0 + 10.0 * f64(i)
		rig.now += 16.0
		rig_to(&rig, 1, 420.0 - half, 300.0)
		rig_to(&rig, 2, 420.0 + half, 300.0)
	}
	testing.expectf(t, rig_zoom(&rig) > zoom + 0.5, "zoom=%v", rig_zoom(&rig))
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__zero_pinch_pitch_slop_still_waits_for_both_fingers_to_move :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.metrics.pinch_pitch_slop = 0.0
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 400.0)
	rig_down(&rig, 2, .Touch, 500.0, 400.0)
	for i in 1 ..= 10 {
		rig.now += 16.0
		y := 400.0 - 5.0 * f64(i)
		rig_to(&rig, 1, 300.0, y)
		rig_to(&rig, 2, 500.0, y)
	}
	testing.expectf(t, rig_pitch(&rig) > 20.0, "pitch=%v", rig_pitch(&rig))
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__rotate_during_zoom_false_clears_bearing_momentum_when_zoom_takes_over :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.pinch.rotate_during_zoom = false
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	bearing_detents := CAMERA_DETENTS_NONE
	bearing_detents.bearing = DETENT_BEARING
	bearing_detents.bearing.snap_tolerance = 0.0
	test_camera_detents(&rig.input.camera, bearing_detents)
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_down(&rig, 2, .Touch, 500.0, 300.0)
	// Twist quickly at constant radius to build bearing velocity.
	for i in 1 ..= 5 {
		sin, cos := support.sin_cos(f64(i) * 0.15)
		rig.now += 16.0
		rig_to(&rig, 1, 400.0 - 100.0 * cos, 300.0 - 100.0 * sin)
		rig_to(&rig, 2, 400.0 + 100.0 * cos, 300.0 + 100.0 * sin)
	}
	sin, cos := support.sin_cos(f64(5.0) * f64(0.15))
	// Now spread rapidly past pinch_zoom_threshold and lift immediately.
	rig.now += 16.0
	rig_to(&rig, 1, 400.0 - 160.0 * cos, 300.0 - 160.0 * sin)
	rig_to(&rig, 2, 400.0 + 160.0 * cos, 300.0 + 160.0 * sin)
	bearing_before_up := rig_bearing(&rig)
	testing.expectf(t, abs(bearing_before_up) > 10.0, "%v", bearing_before_up)
	rig_up(&rig, 1, 400.0 - 160.0 * cos, 300.0 - 160.0 * sin)
	rig_up(&rig, 2, 400.0 + 160.0 * cos, 300.0 + 160.0 * sin)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), bearing_before_up, epsilon = 1e-6)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__pinch_keeps_staged_glide_and_snap_when_single_pointer_pan_is_off__case_1_drag_pan_disabled :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pinch_keeps_staged_glide_and_snap_when_single_pointer_pan_is_off(t, false, .Pan)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__pinch_keeps_staged_glide_and_snap_when_single_pointer_pan_is_off__case_2_no_drag_action :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pinch_keeps_staged_glide_and_snap_when_single_pointer_pan_is_off(t, true, .None)
}

pinch_keeps_staged_glide_and_snap_when_single_pointer_pan_is_off :: proc(
	t: ^testing.T,
	drag_pan: bool,
	action: Drag_Action,
) {
	options := GESTURE_OPTIONS_DEFAULT
	options.gestures.drag.pan = drag_pan
	flags := pointer_flags_for_kind(.Touch)
	{
		rig := rig_with(&options)
		defer rig_destroy(&rig)
		rig_down_action(&rig, 1, .Touch, 300.0, 300.0, action, flags)
		rig_down_action(&rig, 2, .Touch, 500.0, 300.0, action, flags)
		for i in 1 ..= 6 {
			rig.now += 16.0
			half := 100.0 + 25.0 * f64(i)
			rig_to(&rig, 1, 400.0 - half, 300.0)
			rig_to(&rig, 2, 400.0 + half, 300.0)
		}
		zoom_before_up := rig_zoom(&rig)
		// Lift finger 1, then move remaining finger (suppressed), then lift finger 2 within 100 ms.
		rig_up(&rig, 1, 150.0, 300.0)
		center_after_first_up := test_camera_camera(&rig.input.camera).center
		rig.now += 16.0
		rig_to(&rig, 2, 680.0, 300.0)
		testing.expect(
			t,
			test_camera_camera(&rig.input.camera).center == center_after_first_up,
			"remaining finger must not pan",
		)
		rig_up(&rig, 2, 680.0, 300.0)
		rig_settle(&rig)
		testing.expectf(t, rig_zoom(&rig) > zoom_before_up + 0.1, "%v -> %v", zoom_before_up, rig_zoom(&rig))
	}

	// Also check staged bearing snap when lifting fingers sequentially.
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	rig_down_action(&rig, 1, .Touch, 300.0, 300.0, action, flags)
	rig_down_action(&rig, 2, .Touch, 500.0, 300.0, action, flags)
	// Twist past rotate threshold then return within 7 deg of north.
	past_sin, past_cos := support.sin_cos(f64(0.35))
	rig.now += 16.0
	rig_to(&rig, 1, 400.0 - 100.0 * past_cos, 300.0 - 100.0 * past_sin)
	rig_to(&rig, 2, 400.0 + 100.0 * past_cos, 300.0 + 100.0 * past_sin)
	near_sin, near_cos := support.sin_cos(f64(0.06))
	rig.now += 16.0
	rig_to(&rig, 1, 400.0 - 100.0 * near_cos, 300.0 - 100.0 * near_sin)
	rig_to(&rig, 2, 400.0 + 100.0 * near_cos, 300.0 + 100.0 * near_sin)
	testing.expectf(t, abs(rig_bearing(&rig)) > 1.0 && abs(rig_bearing(&rig)) < 7.0, "bearing=%v", rig_bearing(&rig))
	rig.now += 300.0 // settle velocity so only snap acts on release
	rig_up(&rig, 1, 400.0 - 100.0 * near_cos, 300.0 - 100.0 * near_sin)
	rig.now += 16.0
	rig_up(&rig, 2, 400.0 + 100.0 * near_cos, 300.0 + 100.0 * near_sin)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_bearing(&rig), 0.0, epsilon = 1e-6)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__allow_tap_drag_takes_precedence_over_drag_action_none :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		with_tap_drag := Pointer_Flags {
			allow_pinch    = false,
			allow_tap_drag = true,
			zoom_out       = false,
		}
		rig_down_action(&rig, 1, .Touch, 200.0, 200.0, .None, with_tap_drag)
		rig_up(&rig, 1, 200.0, 200.0)
		rig.now += 150.0
		rig_down_action(&rig, 1, .Touch, 200.0, 200.0, .None, with_tap_drag)
		rig.now += 16.0
		rig_to(&rig, 1, 200.0, 328.0)
		rig.now += 300.0
		rig_up(&rig, 1, 200.0, 328.0)
		rig_settle(&rig)
		testing.expectf(t, rig_zoom(&rig) > 12.5, "zoom=%v", rig_zoom(&rig))
	}

	// Without allow_tap_drag, Drag_Action.None does not start a tap-drag either.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		rig_down_action(&rig, 1, .Touch, 200.0, 200.0, .None, Pointer_Flags{})
		rig_up(&rig, 1, 200.0, 200.0)
		rig.now += 150.0
		rig_down_action(&rig, 1, .Touch, 200.0, 200.0, .None, Pointer_Flags{})
		rig.now += 16.0
		rig_to(&rig, 1, 200.0, 328.0)
		rig_up(&rig, 1, 200.0, 328.0)
		rig_settle(&rig)
		testkit.expect_abs_diff_eq(t, rig_zoom(&rig), 12.0, epsilon = 1e-9)
	}
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__opted_in_second_touch_transitions_rotate_and_box_zoom_into_pinch__case_1_rotate :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	opted_in_second_touch_transitions_rotate_and_box_zoom_into_pinch(t, .Rotate)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__opted_in_second_touch_transitions_rotate_and_box_zoom_into_pinch__case_2_box_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	opted_in_second_touch_transitions_rotate_and_box_zoom_into_pinch(t, .Box_Zoom)
}

opted_in_second_touch_transitions_rotate_and_box_zoom_into_pinch :: proc(t: ^testing.T, action: Drag_Action) {
	rig := rig_make()
	defer rig_destroy(&rig)
	flags := pointer_flags_for_kind(.Touch)
	rig_down_action(&rig, 1, .Touch, 300.0, 300.0, action, flags)
	rig.now += 16.0
	rig_to(&rig, 1, 340.0, 320.0)
	if action == .Box_Zoom {
		testing.expect(t, gesture_recognizer_box_zoom(&rig.input) != nil)
	}
	zoom_before := rig_zoom(&rig)
	rig_down_action(&rig, 2, .Touch, 540.0, 320.0, action, flags)
	testing.expect_value(t, gesture_recognizer_box_zoom(&rig.input), nil)
	for i in 1 ..= 8 {
		rig.now += 16.0
		half := 100.0 + 15.0 * f64(i)
		rig_to(&rig, 1, 440.0 - half, 320.0)
		rig_to(&rig, 2, 440.0 + half, 320.0)
	}
	testing.expectf(t, rig_zoom(&rig) > zoom_before + 0.5, "action=%v, zoom=%v", action, rig_zoom(&rig))
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__deferred_drag_ends_cleanly_on_lift_cancel_pinch_tap_and_stale_decisions :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Lifting during Pending_Drag does not emit Tap and ignores a late Drag_Decision.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		initial := rig_center(&rig)
		rig_down_action(&rig, 1, .Touch, 200.0, 200.0, .Defer, pointer_flags_for_kind(.Touch))
		rig.now += 16.0
		rig_to(&rig, 1, 230.0, 200.0)
		events := gesture_recognizer_take_events(&rig.input)
		defer delete(events)
		testing.expect_value(t, len(events), 1)
		rig.now += 16.0
		rig_up(&rig, 1, 230.0, 200.0)
		expect_events(t, &rig, {})
		testing.expect(
			t,
			!gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 1, drag_action = .Pan}, rig.now),
		)
		testing.expect_value(t, rig_center(&rig), initial)

		// Tap without crossing slop still emits Tap, not Drag_Pending.
		rig.now += 100.0
		rig_down_action(&rig, 2, .Touch, 200.0, 200.0, .Defer, pointer_flags_for_kind(.Touch))
		rig.now += 16.0
		rig_to(&rig, 2, 202.0, 200.0)
		rig.now += 14.0
		rig_up(&rig, 2, 202.0, 200.0)
		expect_events(t, &rig, {Gesture_Event_Tap{id = 2, position = p(202.0, 200.0)}})
	}

	// Second touch finger during Pending_Drag starts Pinch; lifting one finger does not pan an unresolved press.
	rig := rig_make()
	defer rig_destroy(&rig)
	flags := pointer_flags_for_kind(.Touch)
	rig_down_action(&rig, 1, .Touch, 300.0, 300.0, .Defer, flags)
	rig.now += 16.0
	rig_to(&rig, 1, 320.0, 300.0)
	delete(gesture_recognizer_take_events(&rig.input))
	zoom_before := rig_zoom(&rig)
	rig_down_action(&rig, 2, .Touch, 520.0, 300.0, .Defer, flags)
	testing.expect(t, !gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 1, drag_action = .Pan}, rig.now))
	for i in 1 ..= 6 {
		rig.now += 16.0
		spread := 100.0 + 15.0 * f64(i)
		rig_to(&rig, 1, 420.0 - spread, 300.0)
		rig_to(&rig, 2, 420.0 + spread, 300.0)
	}
	testing.expect(t, rig_zoom(&rig) > zoom_before + 0.3)
	rig_up(&rig, 2, 610.0, 300.0)
	after_pinch := rig_center(&rig)
	rig.now += 16.0
	rig_to(&rig, 1, 280.0, 300.0)
	testing.expect_value(t, rig_center(&rig), after_pinch)
	rig_up(&rig, 1, 280.0, 300.0)

	// Invalid decision inputs (wrong id, Defer) are ignored.
	rig.now += 100.0
	rig_down_action(&rig, 3, .Mouse, 200.0, 200.0, .Defer, Pointer_Flags{})
	testing.expect(
		t,
		!gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 99, drag_action = .Pan}, rig.now),
	)
	testing.expect(
		t,
		!gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 3, drag_action = .Defer}, rig.now),
	)
	rig_send(&rig, Input_Pointer_Cancel{id = 3})
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__two_finger_transforms_wait_for_touch_slop_before_claiming__case_1_pan :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	two_finger_transforms_wait_for_touch_slop_before_claiming(t, proc(s: f64) -> (p1, p2: Screen_Coordinate) {
		return p(90.0 + s, 150.0), p(210.0 + s, 150.0)
	}, proc(t: ^testing.T, rig: ^Rig, start: Camera) {
		testing.expect(t, rig_center(rig) != start.center)
	})
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__two_finger_transforms_wait_for_touch_slop_before_claiming__case_2_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	two_finger_transforms_wait_for_touch_slop_before_claiming(t, proc(s: f64) -> (p1, p2: Screen_Coordinate) {
		return p(90.0 - s, 150.0), p(210.0 + s, 150.0)
	}, proc(t: ^testing.T, rig: ^Rig, start: Camera) {
		testing.expect(t, rig_zoom(rig) > start.zoom)
	})
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__two_finger_transforms_wait_for_touch_slop_before_claiming__case_3_rotate :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	two_finger_transforms_wait_for_touch_slop_before_claiming(t, proc(s: f64) -> (p1, p2: Screen_Coordinate) {
		sin, cos := support.sin_cos(s / 60.0)
		dx, dy := 60.0 * cos, 60.0 * sin
		return p(150.0 - dx, 150.0 - dy), p(150.0 + dx, 150.0 + dy)
	}, proc(t: ^testing.T, rig: ^Rig, start: Camera) {
		testing.expect(t, abs(rig_bearing(rig)) > 0.1)
	})
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__two_finger_transforms_wait_for_touch_slop_before_claiming__case_4_pitch :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	two_finger_transforms_wait_for_touch_slop_before_claiming(t, proc(s: f64) -> (p1, p2: Screen_Coordinate) {
		return p(90.0, 150.0 - s), p(210.0, 150.0 - s)
	}, proc(t: ^testing.T, rig: ^Rig, start: Camera) {
		testing.expect(t, rig_pitch(rig) > start.pitch)
	})
}

two_finger_transforms_wait_for_touch_slop_before_claiming :: proc(
	t: ^testing.T,
	positions: proc(s: f64) -> (p1, p2: Screen_Coordinate),
	assert_moved: proc(t: ^testing.T, rig: ^Rig, start: Camera),
) {
	options := GESTURE_OPTIONS_DEFAULT
	options.metrics.touch_slop = 18.0
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	start := view_camera(&rig.input.camera.transform.state.view)
	rig_down(&rig, 1, .Touch, 90.0, 150.0)
	rig_down(&rig, 2, .Touch, 210.0, 150.0)
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input), "active on down")

	// Crossing an individual component's threshold still requires touch slop.
	for step in 1 ..= 35 {
		p1, p2 := positions(f64(step))
		rig.now += 16.0
		rig_to(&rig, 1, p1.x, p1.y)
		rig_to(&rig, 2, p2.x, p2.y)
		if f64(step) < options.metrics.touch_slop {
			testing.expectf(
				t,
				!gesture_recognizer_pointer_gesture_active(&rig.input),
				"step %d: claimed below touch_slop",
				step,
			)
			testing.expectf(t, rig_center(&rig) == start.center, "step %d: panned below touch_slop", step)
			testing.expectf(t, rig_zoom(&rig) == start.zoom, "step %d: zoomed below touch_slop", step)
			testing.expectf(t, rig_bearing(&rig) == start.bearing, "step %d: rotated below touch_slop", step)
			testing.expectf(t, rig_pitch(&rig) == start.pitch, "step %d: pitched below touch_slop", step)
		}
	}
	testing.expect(t, gesture_recognizer_pointer_gesture_active(&rig.input), "inactive past touch_slop")
	assert_moved(t, &rig, start)
	rig_send(&rig, Input_Pointer_Cancel{id = 1})
	rig_send(&rig, Input_Pointer_Cancel{id = 2})
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input), "still active after cancel")
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__vertical_jitter_within_touch_slop_preserves_a_two_finger_tap :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 400.0)
	rig_down(&rig, 2, .Touch, 500.0, 400.0)
	rig.now += 16.0
	rig_to(&rig, 1, 300.0, 396.0)
	rig_to(&rig, 2, 500.0, 396.0)
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
	testing.expect_value(t, rig_pitch(&rig), 0.0)
	rig.now += 16.0
	rig_up(&rig, 1, 300.0, 396.0)
	rig_up(&rig, 2, 500.0, 396.0)
	testing.expect_value(t, rig_pitch(&rig), 0.0)
	expect_events(t, &rig, {Gesture_Event_Two_Finger_Tap{position = p(400.0, 396.0)}})
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__the_remaining_finger_must_cross_slop_after_a_stationary_hold :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	before := rig_center(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 400.0)
	rig_down(&rig, 2, .Touch, 500.0, 400.0)
	rig.now += 400.0
	rig_up(&rig, 2, 500.0, 400.0)
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
	rig.now += 16.0
	rig_to(&rig, 1, 304.0, 400.0)
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
	testing.expect_value(t, rig_center(&rig), before)
	rig.now += 16.0
	rig_to(&rig, 1, 320.0, 400.0)
	testing.expect(t, gesture_recognizer_pointer_gesture_active(&rig.input))
	testing.expect(t, rig_center(&rig) != before)
	rig_up(&rig, 1, 320.0, 400.0)
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__an_inward_pinch_scales_radial_travel_before_testing_slop :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Inward pinch scales radial travel by min(d, d0) / d0 so it stays within
	// slop at d = 102 (|d - d0| / 2 = 9 > 8, scaled = 7.65 <= 8) and zooms out past it.
	rig := rig_make()
	defer rig_destroy(&rig)
	initial_zoom := rig_zoom(&rig)
	rig_down(&rig, 1, .Touch, 90.0, 150.0)
	rig_down(&rig, 2, .Touch, 210.0, 150.0)
	for step in 1 ..= 25 {
		s := f64(step)
		rig.now += 16.0
		rig_to(&rig, 1, 90.0 + s, 150.0)
		rig_to(&rig, 2, 210.0 - s, 150.0)
		if step <= 9 {
			testing.expectf(
				t,
				!gesture_recognizer_pointer_gesture_active(&rig.input),
				"inward step %d: claimed early",
				step,
			)
			testing.expectf(t, rig_zoom(&rig) == initial_zoom, "inward step %d: zoomed early", step)
		}
	}
	testing.expect(t, gesture_recognizer_pointer_gesture_active(&rig.input))
	testing.expect(t, rig_zoom(&rig) < initial_zoom)
	rig_send(&rig, Input_Pointer_Cancel{id = 1})
	rig_send(&rig, Input_Pointer_Cancel{id = 2})
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__moving_past_double_tap_slop_after_one_finger_lifts_cancels_the_tap :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	narrow_tap := GESTURE_OPTIONS_DEFAULT
	narrow_tap.metrics.touch_slop = 18.0
	narrow_tap.metrics.double_tap_slop = 5.0
	rig := rig_with(&narrow_tap)
	defer rig_destroy(&rig)
	initial_zoom := rig_zoom(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_down(&rig, 2, .Touch, 400.0, 300.0)
	rig.now += 20.0
	rig_up(&rig, 2, 400.0, 300.0)
	rig.now += 16.0
	rig_to(&rig, 1, 310.0, 300.0)
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
	rig.now += 16.0
	rig_up(&rig, 1, 310.0, 300.0)
	expect_events(t, &rig, {})
	testing.expect_value(t, rig_zoom(&rig), initial_zoom)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__pen_uses_touch_slop_and_mouse_uses_pointer_slop :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	slop_opts := GESTURE_OPTIONS_DEFAULT
	slop_opts.metrics.touch_slop = 18.0
	slop_opts.metrics.pointer_slop = 2.0
	rig := rig_with(&slop_opts)
	defer rig_destroy(&rig)
	rig_down(&rig, 1, .Pen, 200.0, 200.0)
	rig.now += 16.0
	rig_to(&rig, 1, 210.0, 200.0)
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
	rig.now += 16.0
	rig_to(&rig, 1, 225.0, 200.0)
	testing.expect(t, gesture_recognizer_pointer_gesture_active(&rig.input))
	rig_up(&rig, 1, 225.0, 200.0)
	rig_down(&rig, 2, .Mouse, 200.0, 200.0)
	rig.now += 16.0
	rig_to(&rig, 2, 205.0, 200.0)
	testing.expect(t, gesture_recognizer_pointer_gesture_active(&rig.input))
	rig_up(&rig, 2, 205.0, 200.0)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__a_single_finger_drag_is_active_from_slop_until_lift__case_1_pan :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_single_finger_drag_is_active_from_slop_until_lift(t, .Pan)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__a_single_finger_drag_is_active_from_slop_until_lift__case_2_rotate :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_single_finger_drag_is_active_from_slop_until_lift(t, .Rotate)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__a_single_finger_drag_is_active_from_slop_until_lift__case_3_box_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_single_finger_drag_is_active_from_slop_until_lift(t, .Box_Zoom)
}

a_single_finger_drag_is_active_from_slop_until_lift :: proc(t: ^testing.T, action: Drag_Action) {
	rig := rig_make()
	defer rig_destroy(&rig)
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
	rig_down_action(&rig, 1, .Touch, 200.0, 200.0, action, pointer_flags_for_kind(.Touch))
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input), "active on down")
	rig.now += 16.0
	rig_to(&rig, 1, 204.0, 200.0)
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input), "active below slop")
	rig.now += 16.0
	rig_to(&rig, 1, 220.0, 200.0)
	testing.expect(t, gesture_recognizer_pointer_gesture_active(&rig.input), "inactive past slop")
	rig.now += 16.0
	rig_up(&rig, 1, 220.0, 200.0)
	testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input), "active after up")
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__pointer_gesture_active_tracks_claimed_gestures_and_ignores_disabled_moves :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// Tap_Drag: false on second press and below slop, true once dragging.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		rig_down(&rig, 1, .Touch, 200.0, 200.0)
		rig.now += 20.0
		rig_up(&rig, 1, 200.0, 200.0)
		rig.now += 80.0
		rig_down(&rig, 2, .Touch, 200.0, 200.0)
		testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
		rig.now += 16.0
		rig_to(&rig, 2, 200.0, 204.0)
		testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
		rig.now += 16.0
		rig_to(&rig, 2, 200.0, 220.0)
		testing.expect(t, gesture_recognizer_pointer_gesture_active(&rig.input))
		rig_up(&rig, 2, 200.0, 220.0)
		testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
	}

	// Defer: false while pending, true after resolving to Pan, false after resolving to None.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		rig_down_action(&rig, 1, .Touch, 200.0, 200.0, .Defer, pointer_flags_for_kind(.Touch))
		rig.now += 16.0
		rig_to(&rig, 1, 220.0, 200.0)
		testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
		testing.expect(
			t,
			gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 1, drag_action = .Pan}, rig.now),
		)
		testing.expect(t, gesture_recognizer_pointer_gesture_active(&rig.input))
		// Adding a second touch pointer during an already-claimed Pan keeps it active
		// and pans immediately on the next move without waiting for pitch disambiguation.
		before_join := rig_center(&rig)
		rig_down(&rig, 2, .Touch, 400.0, 200.0)
		testing.expect(t, gesture_recognizer_pointer_gesture_active(&rig.input))
		rig.now += 16.0
		rig_to(&rig, 1, 240.0, 200.0)
		testing.expect(t, rig_center(&rig) != before_join)
		rig_send(&rig, Input_Pointer_Cancel{id = 1})
		rig_send(&rig, Input_Pointer_Cancel{id = 2})
		testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
	}

	// Lifting the second finger from an unclaimed pinch does not reopen a canceled deferred drag.
	{
		rig := rig_make()
		defer rig_destroy(&rig)
		flags := pointer_flags_for_kind(.Touch)
		rig_down_action(&rig, 1, .Touch, 200.0, 200.0, .Defer, flags)
		rig.now += 16.0
		rig_to(&rig, 1, 220.0, 200.0)
		rig_down_action(&rig, 2, .Touch, 400.0, 200.0, .Defer, flags)
		rig.now += 400.0
		rig_up(&rig, 2, 400.0, 200.0)
		testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
		testing.expect(
			t,
			!gesture_recognizer_handle(&rig.input, Input_Drag_Decision{id = 1, drag_action = .Pan}, rig.now),
		)
		rig_up(&rig, 1, 220.0, 200.0)
	}

	// Disabled pinch transforms report handled=false on moves and do not inherit an active pan claim.
	{
		no_pinch := GESTURE_OPTIONS_DEFAULT
		no_pinch.gestures.pinch.pan = false
		no_pinch.gestures.pinch.zoom = false
		no_pinch.gestures.pinch.rotate = false
		no_pinch.gestures.pinch.pitch = false
		rig := rig_with(&no_pinch)
		defer rig_destroy(&rig)
		rig_down(&rig, 1, .Touch, 200.0, 200.0)
		rig.now += 16.0
		rig_to(&rig, 1, 230.0, 200.0)
		testing.expect(t, gesture_recognizer_pointer_gesture_active(&rig.input))
		rig_down(&rig, 2, .Touch, 400.0, 200.0)
		testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
		rig.now += 16.0
		testing.expect(
			t,
			!gesture_recognizer_handle(&rig.input, Input_Pointer_Move{id = 1, position = p(260.0, 200.0)}, rig.now),
		)
		testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
		rig_send(&rig, Input_Pointer_Cancel{id = 1})
		rig_send(&rig, Input_Pointer_Cancel{id = 2})
	}

	// Disabled drag (Drag_Action.None or pan disabled): never claims and ignores moves past slop.
	{
		no_pan := GESTURE_OPTIONS_DEFAULT
		no_pan.axes.pan = false
		rig := rig_with(&no_pan)
		defer rig_destroy(&rig)
		rig_down(&rig, 1, .Touch, 200.0, 200.0)
		rig.now += 16.0
		testing.expect(
			t,
			!gesture_recognizer_handle(&rig.input, Input_Pointer_Move{id = 1, position = p(230.0, 200.0)}, rig.now),
		)
		testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
		rig.now += 16.0
		testing.expect(
			t,
			!gesture_recognizer_handle(&rig.input, Input_Pointer_Move{id = 1, position = p(260.0, 200.0)}, rig.now),
		)
		testing.expect(t, !gesture_recognizer_pointer_gesture_active(&rig.input))
		rig_up(&rig, 1, 260.0, 200.0)
	}
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__confirm_tap_emits_single_tap_early_and_prevents_double_tap_or_tap_drag :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	options := GESTURE_OPTIONS_DEFAULT
	options.metrics.double_tap_interval = 300 * time.Millisecond
	rig := rig_with(&options)
	defer rig_destroy(&rig)
	pos := p(200.0, 200.0)

	// Confirming a pending tap emits Single_Tap immediately, clears the confirmation
	// tick, and stops a quick follow-up tap from pairing as Double_Tap or zooming.
	before_zoom := rig_zoom(&rig)
	rig_down(&rig, 1, .Touch, pos.x, pos.y)
	rig_up(&rig, 1, pos.x, pos.y)
	expect_events(t, &rig, {Gesture_Event_Tap{id = 1, position = pos}})
	testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), Next_Tick(rig.now + 300.0))

	rig.now += 10.0
	testing.expect(t, gesture_recognizer_handle(&rig.input, Input_Confirm_Tap{id = 1}, rig.now))
	expect_events(t, &rig, {Gesture_Event_Single_Tap{id = 1, position = pos}})
	testing.expect_value(t, gesture_recognizer_next_tick(&rig.input), nil)

	// A duplicate Confirm_Tap is ignored.
	testing.expect(t, !gesture_recognizer_handle(&rig.input, Input_Confirm_Tap{id = 1}, rig.now))
	expect_events(t, &rig, {})

	// A second tap at the same point within double_tap_interval starts a fresh tap,
	// not a Double_Tap, and does not zoom.
	rig.now += 100.0
	rig_down(&rig, 2, .Touch, pos.x, pos.y)
	rig_up(&rig, 2, pos.x, pos.y)
	expect_events(t, &rig, {Gesture_Event_Tap{id = 2, position = pos}})
	rig.now += 300.0
	gesture_recognizer_tick(&rig.input, rig.now)
	expect_events(t, &rig, {Gesture_Event_Single_Tap{id = 2, position = pos}})
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), before_zoom, epsilon = 1e-9)

	// Confirming also prevents a quick follow-up press-and-drag from starting Tap_Drag:
	// the second press pans instead of zooming.
	rig.now += 500.0
	before_zoom = rig_zoom(&rig)
	before_center := rig_center(&rig)
	rig_down(&rig, 3, .Touch, pos.x, pos.y)
	rig_up(&rig, 3, pos.x, pos.y)
	delete(gesture_recognizer_take_events(&rig.input))
	rig.now += 10.0
	testing.expect(t, gesture_recognizer_handle(&rig.input, Input_Confirm_Tap{id = 3}, rig.now))
	delete(gesture_recognizer_take_events(&rig.input))
	rig.now += 80.0
	rig_down(&rig, 4, .Touch, pos.x, pos.y)
	rig.now += 16.0
	rig_to(&rig, 4, pos.x, pos.y + 64.0)
	rig_up(&rig, 4, pos.x, pos.y + 64.0)
	rig_settle(&rig)
	testkit.expect_abs_diff_eq(t, rig_zoom(&rig), before_zoom, epsilon = 1e-9)
	testing.expect(t, rig_center(&rig) != before_center)
}

@(test)
gestures__recognizer__recognizer_test__pinch_and_zoom__box_zoom_in_sky_at_extreme_tilt_does_not_move_camera :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	limits := rig.input.camera.transform.state.limits
	limits.max_pitch = 85.0
	err := transform_set_limits(&rig.input.camera.transform, limits)
	testing.expect(t, err == nil)
	transform_jump_to(&rig.input.camera.transform, &Camera_Options{pitch = 85.0})
	before := test_camera_camera(&rig.input.camera)

	gesture_recognizer_handle(&rig.input, BOX, rig.now)
	rig_down(&rig, 1, .Mouse, 200.0, 20.0)
	rig.now += 16.0
	rig_to(&rig, 1, 500.0, 140.0)
	rig.now += 16.0
	rig_up(&rig, 1, 500.0, 140.0)
	rig_settle(&rig)

	after := test_camera_camera(&rig.input.camera)
	testing.expect_value(t, before.center, after.center)
	testing.expect_value(t, before.zoom, after.zoom)
}

// While one finger of two moves, whether they tilt the map stays open
// for 100 ms from its first move, and no longer.
@(test)
port__gestures__recognizer__one_moving_finger_pinches_after_a_wait :: proc(t: ^testing.T) {
	testkit.begin(t)
	rig := rig_make()
	defer rig_destroy(&rig)
	zoom := rig_zoom(&rig)
	rig_down(&rig, 1, .Touch, 300.0, 300.0)
	rig_down(&rig, 2, .Touch, 500.0, 300.0)
	rig.now += 16.0
	moved := rig.now
	rig_to(&rig, 2, 600.0, 300.0)
	testing.expect_value(t, rig_zoom(&rig), zoom)
	rig.now = moved + 99.0
	rig_to(&rig, 2, 601.0, 300.0)
	testing.expect_value(t, rig_zoom(&rig), zoom)
	rig.now = moved + 100.0
	rig_to(&rig, 2, 602.0, 300.0)
	testing.expectf(t, rig_zoom(&rig) > zoom + 0.1, "%v -> %v", zoom, rig_zoom(&rig))
	testing.expect_value(t, rig_pitch(&rig), 0.0)
}

// A pinch goes on by itself if its second finger lifts within 100 ms
// of the first, and stays where it is if it lifts later.
@(test)
port__gestures__recognizer__a_pinch_glides_if_its_fingers_lift_together :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		apart:  f64,
		glides: bool,
	}
	flags := pointer_flags_for_kind(.Touch)
	for c in ([3]Case{{16.0, true}, {100.0, true}, {101.0, false}}) {
		rig := rig_make()
		defer rig_destroy(&rig)
		rig_down_action(&rig, 1, .Touch, 300.0, 300.0, .None, flags)
		rig_down_action(&rig, 2, .Touch, 500.0, 300.0, .None, flags)
		for i in 1 ..= 6 {
			rig.now += 16.0
			half := 100.0 + 25.0 * f64(i)
			rig_to(&rig, 1, 400.0 - half, 300.0)
			rig_to(&rig, 2, 400.0 + half, 300.0)
		}
		zoom := rig_zoom(&rig)
		rig_up(&rig, 1, 150.0, 300.0)
		rig.now += c.apart
		rig_up(&rig, 2, 650.0, 300.0)
		rig_settle(&rig)
		testing.expectf(t, (rig_zoom(&rig) > zoom + 0.1) == c.glides, "%v: %v -> %v", c, zoom, rig_zoom(&rig))
		testing.expectf(t, (rig_zoom(&rig) == zoom) == !c.glides, "%v: %v -> %v", c, zoom, rig_zoom(&rig))
	}
}
