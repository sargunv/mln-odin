#+test
#+private file
package mln_engine

import "core:c/libc"
import "core:math"
import "core:slice"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// Camera deltas: the steps of a gesture, the changes they report, the
// ground they hold under their anchors, and the deltas refused.

delta :: proc(phase: Gesture_Phase) -> Camera_Delta {
	return {phase = phase}
}

apply :: proc(t: ^testing.T, transform: ^Transform, delta: Camera_Delta, loc := #caller_location) {
	delta := delta
	_, err := transform_apply_camera_delta(transform, &delta)
	testing.expect_value(t, err, Camera_Error.None, loc = loc)
}

// How many notches are among the events that the transform reported, all of
// which this takes.
drain_notches :: proc(transform: ^Transform) -> int {
	count := 0
	for event in transform_drain_events(transform) {
		if _, ok := event.(Camera_Notch); ok {
			count += 1
		}
	}
	return count
}

// Compares field by field: `==` compares the padding at the struct's end too.
same_change :: proc(a, b: Camera_Change) -> bool {
	return(
		a.mode == b.mode &&
		a.source == b.source &&
		a.parts == b.parts &&
		a.gesture_in_progress == b.gesture_in_progress &&
		a.transition_in_progress == b.transition_in_progress \
	)
}

expect_changes :: proc(
	t: ^testing.T,
	transform: ^Transform,
	expected: []Take_Changes_Result,
	loc := #caller_location,
) {
	changes := take_changes(transform)
	equal := len(changes) == len(expected)
	for reported, i in changes {
		equal &&=
			i < len(expected) && reported.kind == expected[i].kind && same_change(reported.change, expected[i].change)
	}
	testing.expectf(t, equal, "%v != %v", changes, expected, loc = loc)
}

@(test)
camera__transform__tests__deltas__cancelling_an_overscroll_springs_back_without_a_notch :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	start := start_clock(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {limits.max_zoom = 8.0})
	testing.expect(t, err == nil)
	notches := CAMERA_NOTCHES_NONE
	notches.zoom = slice.clone_to_dynamic([]Notch{{spacing = 1.0, offset = 0.0, kind = 1}})
	testing.expect(t, transform_set_notches(&transform, notches) == nil)
	apply(t, &transform, {scale = 2.0, phase = .Begin})
	testing.expect(t, view_zoom(&transform.state.view) > 8.04)
	apply(t, &transform, delta(.Cancel))
	testing.expect(t, transform_in_transition(&transform))
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 8.0, epsilon = 1e-9)
	testing.expect_value(t, drain_notches(&transform), 0)
}

@(test)
camera__transform__tests__deltas__a_cached_frame_doesnt_advance_the_notch_cooldown :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	testing.expect(t, transform_set_detents(&transform, CAMERA_DETENTS_NONE) == nil)
	transform_jump_to(&transform, &Camera_Options{bearing = -5.0})
	turn :: proc(degrees: f64) -> Camera_Delta {
		return {bearing = degrees, phase = .Update}
	}
	now := mln_style.clock_now(nil)
	transform_set_frame_time(&transform, time.tick_add(now, -80 * time.Millisecond))
	apply(t, &transform, turn(10.0))
	clock := transform_frame_clock(&transform)
	defer transform_frame_clock_destroy(&clock)
	transform_frame_clock_hold(&clock, time.tick_add(now, 1 * time.Millisecond))
	apply(t, &transform, turn(-10.0))
	testing.expect_value(t, drain_notches(&transform), 1)
}

@(test)
camera__transform__tests__deltas__a_final_turn_on_release_meets_the_same_detent_as_an_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	turn :: proc(t: ^testing.T, phase: Gesture_Phase) -> f64 {
		transform := zoom_8()
		defer transform_destroy(&transform)
		apply(t, &transform, delta(.Begin))
		apply(t, &transform, {bearing = 1.0, phase = phase})
		if phase == .Update {
			apply(t, &transform, delta(.End))
		}
		return bearing_degrees(&transform)
	}
	bearing := turn(t, .Update)
	testing.expect(t, bearing > 0.0 && bearing < 1.0)
	testing.expect_value(t, turn(t, .End), bearing)
}

@(test)
camera__transform__tests__deltas__detent_rebases_on_clamped_camera_limit_before_reversing :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {limits.elasticity.pitch = AXIS_ELASTICITY_NONE})
	testing.expect(t, err == nil)
	detents := CAMERA_DETENTS_DEFAULT
	detents.pitch = DETENT_PITCH
	testing.expect(t, transform_set_detents(&transform, detents) == nil)
	for pitch in ([?]f64{-5.0, -5.0, -5.0, -5.0, -5.0, 2.0}) {
		apply(t, &transform, {pitch = pitch, phase = .Update})
	}
	pitch := pitch_degrees(&transform)
	testing.expectf(t, pitch > 0.5 && pitch < 1.2, "expected detented reversal from 0°, got %v", pitch)
}

pan_release :: proc() -> Camera_Release {
	release := CAMERA_RELEASE_DEFAULT
	release.pan = sc(2000.0, 0.0)
	return release
}

@(test)
camera__transform__tests__deltas__a_gesture_reports_gesture_then_momentum_and_lasts_until_its_glide_ends :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 8.0})
	take_changes(&transform)

	pan :: proc(phase: Gesture_Phase) -> Camera_Delta {
		return {offset = sc(10.0, 0.0), phase = phase}
	}
	apply(t, &transform, pan(.Begin))
	testing.expect(t, transform_is_gesture_in_progress(&transform))
	apply(t, &transform, pan(.Update))
	expect_changes(
		t,
		&transform,
		{
			{'w', with_motion(moving(.Immediate, .Gesture, PAN), true, false)},
			{'d', with_motion(moving(.Immediate, .Gesture, PAN), true, false)},
			{'w', with_motion(moving(.Immediate, .Gesture, PAN), true, false)},
			{'d', with_motion(moving(.Immediate, .Gesture, PAN), true, false)},
		},
	)

	animation, ended := record_end()
	apply(t, &transform, {release = pan_release(), animation = animation, phase = .End})
	expect_changes(t, &transform, {{'w', with_motion(moving(.Animated, .Momentum, PAN), true, true)}})
	// The gesture's input ended, but it lasts until its momentum does.
	testing.expect(t, transform_is_gesture_in_progress(&transform))
	transform_update_transitions(&transform, nil)
	expect_changes(t, &transform, {{'d', moving(.Animated, .Momentum, PAN)}})
	testing.expect_value(t, outcome(&transform, &ended), Maybe(Transition_Outcome)(.Completed))
	testing.expect(t, !transform_is_gesture_in_progress(&transform))
}

@(test)
camera__transform__tests__deltas__a_gesture_reports_the_parts_it_moves_and_not_the_center_an_anchor_holds :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	take_changes(&transform)

	// A pinch that moves, zooms and turns about a point: its pan and its
	// anchored ease, which repeats a pitch it doesn't change.
	apply(
		t,
		&transform,
		{offset = sc(10.0, 0.0), scale = 2.0, bearing = 5.0, pitch = 0.0, anchor = sc(300.0, 300.0), phase = .Begin},
	)
	zoom_bearing := Camera_Parts {
		zoom    = true,
		bearing = true,
	}
	expect_changes(
		t,
		&transform,
		{
			{'w', with_motion(moving(.Immediate, .Gesture, PAN), true, false)},
			{'d', with_motion(moving(.Immediate, .Gesture, PAN), true, false)},
			{'w', with_motion(moving(.Immediate, .Gesture, zoom_bearing), true, false)},
			{'d', with_motion(moving(.Immediate, .Gesture, zoom_bearing), true, false)},
		},
	)

	// A zoom about a point alone doesn't pan.
	apply(t, &transform, {scale = 0.5, anchor = sc(300.0, 300.0), phase = .Update})
	zoom := Camera_Parts {
		zoom = true,
	}
	expect_changes(
		t,
		&transform,
		{
			{'w', with_motion(moving(.Immediate, .Gesture, zoom), true, false)},
			{'d', with_motion(moving(.Immediate, .Gesture, zoom), true, false)},
		},
	)

	// The glide pans and zooms, and the bearing, which the gesture turned,
	// snaps to north.
	release := pan_release()
	release.zoom = 1.0
	apply(t, &transform, {release = release, phase = .End})
	glide := Camera_Parts {
		pan     = true,
		zoom    = true,
		bearing = true,
		pitch   = false,
	}
	expect_changes(t, &transform, {{'w', with_motion(moving(.Animated, .Momentum, glide), true, true)}})
	transform_update_transitions(&transform, nil)
	expect_changes(t, &transform, {{'d', moving(.Animated, .Momentum, glide)}})

	// A command reports no parts.
	transform_jump_to(&transform, &Camera_Options{zoom = 9.0})
	for reported in take_changes(&transform) {
		testing.expect(t, camera_parts_is_empty(reported.change.parts))
	}
}

@(test)
camera__transform__tests__deltas__a_new_gesture_catches_the_last_ones_glide_and_keeps_the_gesture_going :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	start := start_clock(&transform)
	apply(t, &transform, {offset = sc(10.0, 0.0), phase = .Begin})
	animation, ended := record_end()
	apply(t, &transform, {release = pan_release(), animation = animation, phase = .End})
	transform_update_transitions(&transform, time.tick_add(start, 100 * time.Millisecond))

	// A press mid-glide: the glide is cancelled and the new gesture is in
	// progress.
	apply(t, &transform, {offset = sc(1.0, 0.0), phase = .Begin})
	end, has_ended := end_log_get(&ended, &transform)
	testing.expect(t, has_ended, "the glide ended")
	testing.expect_value(t, end.outcome, Transition_Outcome.Cancelled)
	testing.expect(t, transform_is_gesture_in_progress(&transform))
	testing.expect(t, !transform_in_transition(&transform))

	// An earlier gesture's momentum can't end a later gesture: start a glide
	// for the new one, then begin a third gesture with `.Update`, which keeps
	// the glide; the glide's end leaves the third gesture in progress.
	apply(t, &transform, {release = pan_release(), phase = .End})
	apply(t, &transform, {scale = 1.01, phase = .Update})
	testing.expect(t, transform_in_transition(&transform))
	transform_update_transitions(&transform, nil)
	testing.expect(t, !transform_in_transition(&transform))
	testing.expect(t, transform_is_gesture_in_progress(&transform))
	apply(t, &transform, delta(.End))
	testing.expect(t, !transform_is_gesture_in_progress(&transform))
}

@(test)
camera__transform__tests__deltas__only_the_parts_a_gesture_changed_settle :: proc(t: ^testing.T) {
	testkit.begin(t)
	settled :: proc(t: ^testing.T, gesture: Camera_Delta) -> (zoom, bearing, pitch: f64) {
		detents := Camera_Detents {
			zoom    = DETENT_ZOOM,
			bearing = DETENT_BEARING,
			pitch   = DETENT_PITCH,
		}
		detents.zoom.width, detents.zoom.strength = 0.0, 0.0
		detents.bearing.width, detents.bearing.strength, detents.bearing.snap_duration = 0.0, 0.0, 0
		detents.pitch.width, detents.pitch.strength = 0.0, 0.0
		transform := zoom_8()
		defer transform_destroy(&transform)
		testing.expect(t, transform_set_detents(&transform, detents) == nil)
		transform_jump_to(&transform, &Camera_Options{zoom = 8.3, bearing = 3.0, pitch = 4.0})
		begin := gesture
		begin.phase = .Begin
		apply(t, &transform, begin)
		apply(t, &transform, {release = CAMERA_RELEASE_DEFAULT, phase = .End})
		transform_update_transitions(&transform, nil)
		zoom = view_zoom(&transform.state.view)
		bearing = bearing_degrees(&transform)
		pitch = pitch_degrees(&transform)
		return zoom, bearing, pitch
	}

	// A pan changes none of them: nothing settles.
	zoom, bearing, pitch := settled(t, {offset = sc(10.0, 0.0)})
	testkit.expect_abs_diff_eq(t, zoom, 8.3, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, bearing, 3.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, pitch, 4.0, epsilon = 1e-9)

	// A turn settles the bearing alone.
	zoom, bearing, pitch = settled(t, {bearing = 1.0})
	testkit.expect_abs_diff_eq(t, zoom, 8.3, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, bearing, 0.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, pitch, 4.0, epsilon = 1e-9)
}

@(test)
camera__transform__tests__deltas__a_lone_end_glides_without_a_gesture_in_progress_and_settles_what_it_turned :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 8.0, bearing = 3.0})
	apply(t, &transform, {bearing = 1.0, release = pan_release(), phase = .End})
	testing.expect(t, transform_in_transition(&transform))
	testing.expect(t, !transform_is_gesture_in_progress(&transform))
	transform_update_transitions(&transform, nil)
	testing.expect(t, !transform_in_transition(&transform))
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-9)
}

@(test)
camera__transform__tests__deltas__an_animated_snap_settles_without_a_clock :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{bearing = 3.0})
	apply(t, &transform, {bearing = 1.0, phase = .Begin})
	apply(t, &transform, {release = CAMERA_RELEASE_DEFAULT, phase = .End})
	transform_update_transitions(&transform, nil)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 0.0, epsilon = 1e-9)
	testing.expect(t, !transform_in_transition(&transform))
}

@(test)
camera__transform__tests__deltas__a_delta_pans_and_zooms_around_its_anchor_and_ends_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	anchor := sc(800.0, 300.0)
	// The pan applies first and brings this ground under the anchor, which
	// the zoom and turn then hold in place.
	ground := flat_ground_under(t, &transform, sc(anchor.x + 50.0, anchor.y - 20.0))
	animation, ended := record_end()
	apply(
		t,
		&transform,
		{offset = sc(-50.0, 20.0), scale = 2.0, bearing = 90.0, anchor = anchor, animation = animation},
	)
	testing.expect_value(t, outcome(&transform, &ended), Maybe(Transition_Outcome)(.Completed))
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 9.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 90.0, epsilon = 1e-9)
	under := transform_lat_lng_to_screen_coordinate(&transform, &ground)
	testkit.expect_abs_diff_eq(t, under.x, anchor.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, under.y, anchor.y, epsilon = 1e-6)

	// Animated, both commands end the delta's one command together.
	animation, ended = record_end()
	start := start_clock(&transform)
	animation.duration = 1 * time.Second
	apply(t, &transform, {offset = sc(10.0, 0.0), scale = 2.0, animation = animation})
	transform_update_transitions(&transform, time.tick_add(start, 500 * time.Millisecond))
	testing.expect_value(t, outcome(&transform, &ended), nil)
	transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	testing.expect_value(t, outcome(&transform, &ended), Maybe(Transition_Outcome)(.Completed))
}

@(test)
camera__transform__tests__deltas__a_turn_around_an_anchor_keeps_the_ground_under_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := zoom_8()
	defer transform_destroy(&transform)
	anchor := sc(700.0, 200.0)
	ground := flat_ground_under(t, &transform, anchor)
	apply(t, &transform, {bearing = 90.0, anchor = anchor})
	testkit.expect_abs_diff_eq(t, bearing_degrees(&transform), 90.0, epsilon = 1e-9)
	under := transform_lat_lng_to_screen_coordinate(&transform, &ground)
	testkit.expect_abs_diff_eq(t, under.x, anchor.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, under.y, anchor.y, epsilon = 1e-6)
}

// A drag through `transform_apply_camera_delta` holds the point its anchor
// names, as `transform_move_by_with_anchor` does. On the globe the planet turns
// to keep the grabbed location under the cursor, which a drag around the view
// center doesn't; on a flat map seen from straight above at sea level every
// point moves alike, so the anchor changes nothing.
@(test)
camera__transform__tests__deltas__a_drag_delta_holds_its_anchor :: proc(t: ^testing.T) {
	testkit.begin(t)
	offset := sc(30.0, 12.0)
	cursor := sc(330.0, 200.0)
	drag :: proc(
		t: ^testing.T,
		transform: ^Transform,
		offset: Screen_Coordinate,
		anchor: Maybe(Screen_Coordinate),
	) -> mln_style.Lat_Lng {
		apply(t, transform, {offset = offset, anchor = anchor})
		return view_center(&transform.state.view, .Unwrapped)
	}
	planet :: proc() -> Transform {
		return square_globe(ll(30.0, 20.0), 1.0)
	}

	held := planet()
	defer transform_destroy(&held)
	through_the_delta := drag(t, &held, offset, cursor)
	direct := planet()
	defer transform_destroy(&direct)
	_, err := transform_move_by_with_anchor(&direct, &offset, cursor, &Animation_Options{})
	testing.expect(t, err == nil)
	testing.expect_value(t, through_the_delta, view_center(&direct.state.view, .Unwrapped))
	testing.expect_value(t, view_zoom(&held.state.view), view_zoom(&direct.state.view))
	centered := planet()
	defer transform_destroy(&centered)
	around_the_center := drag(t, &centered, offset, nil)
	testing.expectf(
		t,
		abs(through_the_delta.lat - around_the_center.lat) > 0.1 ||
		abs(through_the_delta.lon - around_the_center.lon) > 0.1,
		"%v %v",
		through_the_delta,
		around_the_center,
	)

	flat :: proc() -> Transform {
		transform := sized(512, 512)
		transform_jump_to(&transform, &Camera_Options{center = ll(30.0, 20.0), zoom = 3.0})
		return transform
	}
	flat_anchored, flat_unanchored := flat(), flat()
	defer transform_destroy(&flat_anchored)
	defer transform_destroy(&flat_unanchored)
	anchored := drag(t, &flat_anchored, offset, cursor)
	unanchored := drag(t, &flat_unanchored, offset, nil)
	testkit.expect_abs_diff_eq(t, anchored.lat, unanchored.lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, anchored.lon, unanchored.lon, epsilon = 1e-9)
}

// A 800 by 600 flat map at (30, 20), zoom 10, pitched 55 degrees and turned
// 20, with its center `altitude` meters up, its clock started. Free it with
// `transform_destroy`.
pitched_flat_map :: proc(altitude: f64) -> (transform: Transform, start: time.Tick) {
	transform = sized(800, 600)
	transform_jump_to(
		&transform,
		&Camera_Options {
			center = ll(30.0, 20.0),
			zoom = 10.0,
			pitch = 55.0,
			bearing = 20.0,
			center_altitude = altitude,
		},
	)
	start = start_clock(&transform)
	return transform, start
}

// How far, in pixels, the flat map's ground at `location` draws from
// `point` (y down): the flat map's ground is the plane at sea level.
off_by :: proc(transform: ^Transform, location: ^mln_style.Lat_Lng, point: Screen_Coordinate) -> f64 {
	drawn := transform_lat_lng_to_screen_coordinate(transform, location)
	return libc.hypot(drawn.x - point.x, drawn.y - point.y)
}

// The flat map's ground under `point` (y down).
flat_ground_under :: proc(
	t: ^testing.T,
	transform: ^Transform,
	point: Screen_Coordinate,
	loc := #caller_location,
) -> mln_style.Lat_Lng {
	point := point
	ground, err := transform_screen_coordinate_to_lat_lng(transform, &point, .Unwrapped)
	testing.expect(t, err == nil, loc = loc)
	return ground
}

// Where the transform's projection matrix draws `lat_lng`, `height` meters
// above sea level (y down).
drawn_at :: proc(transform: ^Transform, lat_lng: ^mln_style.Lat_Lng, height: f64) -> Screen_Coordinate {
	view := &transform.state.view
	point := mln_style.world_mapping_project(&mln_style.mercator, lat_lng, view_scale(view))
	clip := glam.d_mat4_mul_vec4(view_projection_matrix(view), {point.x, point.y, height, 1.0})
	size := view_size(view)
	return sc(
		support.midpoint(clip.x / clip.w, 1.0) * f64(size.width),
		(1.0 - clip.y / clip.w) / 2.0 * f64(size.height),
	)
}

// Where the sky starts on the screen of a flat map that isn't rolled (y
// down): above it, a line of sight doesn't descend to the ground.
horizon_row :: proc(transform: ^Transform) -> f64 {
	view := &transform.state.view
	return view_focal_point(view).y - view_mercator_horizon(view)
}

// Within about a pixel: the eye can't tell a grabbed point from the pointer
// at that distance.
ABOUT_A_PIXEL :: f64(1.0)

// A pitched drag holds the ground at sea level even when the center is raised.
a_drag_keeps_the_grabbed_ground_under_the_pointer :: proc(t: ^testing.T, transform: ^Transform, altitude: f64) {
	pointer := sc(600.0, 520.0)
	grabbed := flat_ground_under(t, transform, pointer)
	for step in 0 ..< 20 {
		offset := sc(-6.0, -12.0)
		pointer = sc(pointer.x + offset.x, pointer.y + offset.y)
		apply(t, transform, {offset = offset, anchor = pointer, phase = .Begin if step == 0 else .Update})
		off := off_by(transform, &grabbed, pointer)
		testing.expectf(t, off < ABOUT_A_PIXEL, "%v m, step %v: the grabbed ground is %v px off", altitude, step, off)
	}
	testing.expect(t, altitude == view_center_altitude(&transform.state.view), "the drag keeps the altitude")
}

@(test)
camera__transform__tests__deltas__a_drag_keeps_the_grabbed_ground_under_the_pointer__case_1_flat_at_sea_level :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform, _ := pitched_flat_map(0.0)
	defer transform_destroy(&transform)
	a_drag_keeps_the_grabbed_ground_under_the_pointer(t, &transform, 0.0)
}

@(test)
camera__transform__tests__deltas__a_drag_keeps_the_grabbed_ground_under_the_pointer__case_2_raised_flat_map :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform, _ := pitched_flat_map(800.0)
	defer transform_destroy(&transform)
	a_drag_keeps_the_grabbed_ground_under_the_pointer(t, &transform, 800.0)
}

@(test)
camera__transform__tests__deltas__a_drag_keeps_the_grabbed_ground_under_the_pointer__case_3_globe_at_sea_level :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := raised_at_zoom_13(view_projection_vertical_perspective(), 0.0)
	defer transform_destroy(&transform)
	a_drag_keeps_the_grabbed_ground_under_the_pointer(t, &transform, 0.0)
}

@(test)
camera__transform__tests__deltas__a_drag_keeps_the_grabbed_ground_under_the_pointer__case_4_raised_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := raised_at_zoom_13(view_projection_vertical_perspective(), 3000.0)
	defer transform_destroy(&transform)
	a_drag_keeps_the_grabbed_ground_under_the_pointer(t, &transform, 3000.0)
}

// The first pan of a pitched flat map whose center stands 800 m up moves
// the ground at the view's center by the pan, as at sea level, without a
// jump of the altitude times the tangent of the pitch.
@(test)
camera__transform__tests__deltas__the_first_pan_of_a_raised_flat_map_does_not_jump :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform, _ := pitched_flat_map(800.0)
	defer transform_destroy(&transform)
	middle := sc(400.0, 300.0)
	offset := sc(0.0, 2.0)
	ground, ground_err := transform_screen_coordinate_to_lat_lng_at(
		&transform,
		&Screen_Coordinate{middle.x - offset.x, middle.y - offset.y},
		800.0,
		.Unwrapped,
	)
	testing.expect(t, ground_err == nil)
	_, err := transform_move_by(&transform, &offset, &Animation_Options{})
	testing.expect(t, err == nil)
	drawn := drawn_at(&transform, &ground, 800.0)
	off := libc.hypot(drawn.x - middle.x, drawn.y - middle.y)
	testing.expectf(t, off < ABOUT_A_PIXEL, "the ground at the center is %v px off", off)
}

// On a pitched flat map 800 m up, a pinch's zoom and turn, an anchored
// ease, and the momentum that carries a pinch on hold the ground under
// their anchors, at sea level, within about a pixel at each step and frame.
@(test)
camera__transform__tests__deltas__anchored_moves_on_a_raised_pitched_flat_map_hold_their_ground :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	anchor := sc(600.0, 450.0)
	{
		transform, start := pitched_flat_map(800.0)
		defer transform_destroy(&transform)
		grabbed := flat_ground_under(t, &transform, anchor)
		pinch := [?]Camera_Delta {
			{scale = 1.3, bearing = -12.0, phase = .Begin},
			{scale = 0.8, pitch = 5.0, phase = .Update},
		}
		for change, step in pinch {
			anchored := change
			anchored.anchor = anchor
			apply(t, &transform, anchored)
			off := off_by(&transform, &grabbed, anchor)
			testing.expectf(t, off < ABOUT_A_PIXEL, "pinch step %v: the ground is %v px off", step, off)
		}

		momentum := CAMERA_MOMENTUM_NONE
		momentum.zoom = MOMENTUM_DECAY_DEFAULT
		momentum.bearing = MOMENTUM_DECAY_DEFAULT
		testing.expect(t, transform_set_momentum(&transform, &momentum) == nil)
		testing.expect(t, transform_set_detents(&transform, CAMERA_DETENTS_NONE) == nil)
		release := CAMERA_RELEASE_DEFAULT
		release.zoom = 1.5
		release.zoom_anchor = anchor
		release.bearing = 40.0
		release.bearing_anchor = anchor
		apply(t, &transform, {release = release, phase = .End})
		for ms := 16; ms < 2000; ms += 16 {
			transform_update_transitions(&transform, time.tick_add(start, time.Duration(ms) * time.Millisecond))
			off := off_by(&transform, &grabbed, anchor)
			testing.expectf(t, off < ABOUT_A_PIXEL, "%v ms of momentum: the ground is %v px off", ms, off)
		}
		testing.expect(t, !transform_in_transition(&transform))
	}

	transform, start := pitched_flat_map(800.0)
	defer transform_destroy(&transform)
	grabbed := flat_ground_under(t, &transform, anchor)
	transform_ease_to(
		&transform,
		&Camera_Options{zoom = 11.5, bearing = -30.0, pitch = 40.0, center_altitude = 1000.0, anchor = anchor},
		&Animation_Options{duration = 500 * time.Millisecond},
	)
	for ms := 16; ms <= 512; ms += 16 {
		transform_update_transitions(&transform, time.tick_add(start, time.Duration(ms) * time.Millisecond))
		off := off_by(&transform, &grabbed, anchor)
		testing.expectf(t, off < ABOUT_A_PIXEL, "%v ms of the ease: the ground is %v px off", ms, off)
	}
	camera := transform_camera_options(&transform)
	testing.expect(
		t,
		camera.zoom == f64(11.5) && camera.center_altitude == f64(1000.0),
		"the ease ends where it asked",
	)
}

// An 800 by 600 map under `projection`, which it takes ownership of, at
// (45, 7), zoom 13, pitched 60 degrees, with its center `altitude` meters up.
// Free it with `transform_destroy`.
raised_at_zoom_13 :: proc(projection: View_Projection, altitude: f64) -> Transform {
	transform := sized(800, 600)
	transform_set_projection(&transform, projection)
	transform_jump_to(
		&transform,
		&Camera_Options{center = ll(45.0, 7.0), zoom = 13.0, pitch = 60.0, center_altitude = altitude},
	)
	return transform
}

// A pan without an anchor on a pitched globe whose center stands 3000 m up
// moves the center as far down the screen as Mercator's pan at the same
// camera does.
@(test)
camera__transform__tests__deltas__a_pan_of_a_raised_globe_moves_the_center_as_far_as_on_mercator :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pan :: proc(t: ^testing.T, projection: View_Projection) -> Screen_Coordinate {
		transform := raised_at_zoom_13(projection, 3000.0)
		defer transform_destroy(&transform)
		from := view_center(&transform.state.view, .Unwrapped)
		_, err := transform_move_by(&transform, &Screen_Coordinate{0.0, 50.0}, &Animation_Options{})
		testing.expect(t, err == nil)
		return view_lat_lng_to_screen_coordinate_at(&transform.state.view, &from, 3000.0)
	}
	on_globe := pan(t, view_projection_vertical_perspective())
	on_mercator := pan(t, view_projection_mercator())
	off := libc.hypot(on_globe.x - on_mercator.x, on_globe.y - on_mercator.y)
	testing.expectf(t, off < ABOUT_A_PIXEL, "the globe's center lands at %v, Mercator's at %v", on_globe, on_mercator)
}

// On a map seen from straight above at sea level, a drag pans by its offset
// at the view's center, and a pinch's zoom and turn hold the location under
// the anchor, as the state's own conversions put them.
@(test)
camera__transform__tests__deltas__from_straight_above_at_sea_level_gestures_move_as_the_state_converts :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(800, 600)
	defer transform_destroy(&transform)
	testing.expect(t, transform_set_detents(&transform, CAMERA_DETENTS_NONE) == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(30.0, 20.0), zoom = 10.0, bearing = 20.0})
	anchor := sc(500.0, 400.0)

	panned := transform_state_clone(&transform.state)
	defer transform_state_destroy(&panned)
	offset := sc(12.0, -30.0)
	apply(t, &transform, {offset = offset, anchor = anchor, phase = .Begin})
	from, from_err := view_screen_coordinate_to_lat_lng(
		&panned.view,
		&Screen_Coordinate{400.0 - offset.x, 300.0 - offset.y},
		.Unwrapped,
	)
	testing.expect(t, from_err == nil)
	unwrapped := mln_style.Unwrapped_Lat_Lng(from)
	transform_state_set_lat_lng_zoom(&panned, &unwrapped, 10.0)
	actual_center := view_center(&transform.state.view, .Unwrapped)
	expected_center := view_center(&panned.view, .Unwrapped)
	expect_near(t, expected_center, actual_center)

	pinched := transform_state_clone(&transform.state)
	defer transform_state_destroy(&pinched)
	before := transform_camera_options(&transform)
	location, location_err := view_screen_coordinate_to_lat_lng(&pinched.view, &anchor, .Unwrapped)
	testing.expect(t, location_err == nil)
	apply(t, &transform, {scale = 1.3, bearing = -12.0, anchor = anchor, phase = .Update})
	before_bearing, has_bearing := before.bearing.?
	before_center, has_center := before.center.?
	before_zoom, has_zoom := before.zoom.?
	testing.expect(t, has_bearing && has_center && has_zoom)
	transform_state_set_bearing_rad(&pinched, mln_style.deg2rad(before_bearing - 12.0))
	unwrapped = mln_style.Unwrapped_Lat_Lng(before_center)
	transform_state_set_lat_lng_zoom(&pinched, &unwrapped, before_zoom + f64(libc.log2(libc.double(1.3))))
	testing.expect(t, transform_state_move_lat_lng(&pinched, &location, &anchor) == nil)
	expected, actual := transform_state_camera_options(&pinched), transform_camera_options(&transform)
	testing.expectf(
		t,
		expected.zoom == actual.zoom && expected.bearing == actual.bearing,
		"the pinch: %v != %v",
		expected,
		actual,
	)
	expected_center, has_center = expected.center.?
	testing.expect(t, has_center)
	actual_center, has_center = actual.center.?
	testing.expect(t, has_center)
	expect_near(t, expected_center, actual_center)
}

// Compares the latitudes, then the longitudes, within 1e-9 degrees.
expect_near :: proc(t: ^testing.T, expected, actual: mln_style.Lat_Lng, loc := #caller_location) {
	testkit.expect_abs_diff_eq(t, expected.lat, actual.lat, epsilon = 1e-9, loc = loc)
	testkit.expect_abs_diff_eq(t, expected.lon, actual.lon, epsilon = 1e-9, loc = loc)
}

pitch_to_85 :: proc(limits: ^Camera_Limits) {
	limits.max_pitch = 85.0
}

// A tilt around a point just below the horizon of a flat map, which
// carries it above the horizon, turns the camera around the view's center
// instead, as a tilt without an anchor does: a gesture's step, and the
// frames of a command once they carry it there.
@(test)
camera__transform__tests__deltas__a_tilt_that_carries_its_anchor_into_the_sky_turns_around_the_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	flat_map :: proc(t: ^testing.T, pitch: f64) -> Transform {
		transform := new_transform()
		testing.expect(t, limit(&transform, pitch_to_85) == nil)
		testing.expect(t, transform_resize(&transform, {800, 600}) == nil)
		transform_jump_to(&transform, &Camera_Options{center = ll(30.0, 20.0), zoom = 12.0, pitch = pitch})
		return transform
	}
	tilt :: proc(t: ^testing.T, anchored: bool) -> Camera_Options {
		transform := flat_map(t, 70.0)
		defer transform_destroy(&transform)
		anchor := sc(330.0, horizon_row(&transform) + 10.0)
		change := Camera_Delta {
			pitch = 10.0,
			phase = .Begin,
		}
		if anchored {
			change.anchor = anchor
		}
		apply(t, &transform, change)
		testing.expect(t, anchor.y < horizon_row(&transform), "the tilt carries the anchor into the sky")
		return transform_camera_options(&transform)
	}
	testing.expect(t, tilt(t, false) == tilt(t, true), "a gesture's tilt")

	transform := flat_map(t, 60.0)
	defer transform_destroy(&transform)
	start := start_clock(&transform)
	// Well-conditioned at 60° pitch (holds 1:1 at the start), then carried
	// above the horizon before 85°.
	anchor := sc(330.0, 225.0)
	grabbed := flat_ground_under(t, &transform, anchor)
	transform_ease_to(
		&transform,
		&Camera_Options{pitch = 85.0, anchor = anchor},
		&Animation_Options{duration = 1 * time.Second},
	)
	held, skyward := 0, 0
	last := view_center(&transform.state.view, .Unwrapped)
	for ms := 16; ms <= 1008; ms += 16 {
		transform_update_transitions(&transform, time.tick_add(start, time.Duration(ms) * time.Millisecond))
		now := view_center(&transform.state.view, .Unwrapped)
		if skyward > 0 || anchor.y < horizon_row(&transform) {
			skyward += 1
			// Recomputed each frame, so equal only to rounding.
			moved := support.max_num(abs(now.lat - last.lat), abs(now.lon - last.lon))
			testing.expectf(t, moved < 1e-9, "%v ms: the anchor reached the sky, and the center moved %v°", ms, moved)
		} else {
			held += 1
			off := off_by(&transform, &grabbed, anchor)
			testing.expectf(t, off < 1e-6, "%v ms: the ground is %v px off", ms, off)
		}
		last = now
	}
	testing.expectf(t, held > 5 && skyward > 5, "%v frames held the anchor, and %v didn't", held, skyward)
}

// Under a roll, where the horizon isn't a row of the screen, a turn around
// a point whose line of sight doesn't descend to the ground turns around
// the view's center, as a turn without an anchor does, and a turn around a
// point on the ground holds that ground under it.
@(test)
camera__transform__tests__deltas__a_turn_under_a_roll_holds_only_a_point_on_the_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	rolled :: proc(t: ^testing.T) -> Transform {
		transform := new_transform()
		testing.expect(t, limit(&transform, pitch_to_85) == nil)
		testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
		transform_jump_to(&transform, &Camera_Options{center = ll(30.0, 20.0), zoom = 12.0, pitch = 80.0, roll = 90.0})
		return transform
	}
	turn :: proc(t: ^testing.T, anchor: Maybe(Screen_Coordinate)) -> Transform {
		transform := rolled(t)
		apply(t, &transform, {bearing = 15.0, anchor = anchor, phase = .Begin})
		return transform
	}
	transform := rolled(t)
	defer transform_destroy(&transform)
	descends :: proc(t: ^testing.T, view: ^View, point: Screen_Coordinate) -> bool {
		point := point
		near, far, ok := view_line_of_sight(view, &point)
		testing.expect(t, ok)
		return far.z < near.z
	}
	view := &transform.state.view
	// The roll puts the sky on one side of the screen and the ground on the
	// other.
	left, right := sc(20.0, 480.0), sc(492.0, 480.0)
	sky, ground := left, right
	if descends(t, view, left) {
		sky, ground = right, left
	}
	testing.expect(t, !descends(t, view, sky) && descends(t, view, ground), "the roll turns the horizon upright")
	testing.expect(t, sky.y > horizon_row(&transform), "below the row of the unrolled horizon")

	around_the_center, around_the_sky := turn(t, nil), turn(t, sky)
	defer transform_destroy(&around_the_center)
	defer transform_destroy(&around_the_sky)
	testing.expect(
		t,
		transform_camera_options(&around_the_center) == transform_camera_options(&around_the_sky),
		"a turn around the sky",
	)

	grabbed := flat_ground_under(t, &transform, ground)
	around_the_ground := turn(t, ground)
	defer transform_destroy(&around_the_ground)
	off := off_by(&around_the_ground, &grabbed, ground)
	testing.expectf(t, off < 0.01, "the ground moved %v px from the anchor", off)
}

// A drag whose pointer comes back below the horizon after a step above it
// grabs no ground on its way back: it moves the map on the plane at the
// center's altitude, as a drag without an anchor does, rather than solving
// for a point in the sky.
@(test)
camera__transform__tests__deltas__a_drag_back_from_the_sky_pans_on_the_center_plane :: proc(t: ^testing.T) {
	testkit.begin(t)
	pan :: proc(t: ^testing.T, anchored: bool) -> Camera_Options {
		transform := new_transform()
		defer transform_destroy(&transform)
		testing.expect(t, limit(&transform, pitch_to_85) == nil)
		testing.expect(t, transform_resize(&transform, {800, 600}) == nil)
		transform_jump_to(&transform, &Camera_Options{center = ll(30.0, 20.0), zoom = 12.0, pitch = 75.0})
		below := sc(330.0, horizon_row(&transform) + 15.0)
		offset := sc(0.0, -30.0)
		Step :: struct {
			offset, pointer: Screen_Coordinate,
		}
		// Up across the horizon, then back.
		steps := [?]Step{{offset, sc(below.x, below.y + offset.y)}, {sc(0.0, -offset.y), below}}
		for s, step in steps {
			change := Camera_Delta {
				offset = s.offset,
				phase  = .Begin if step == 0 else .Update,
			}
			if anchored {
				change.anchor = s.pointer
			}
			apply(t, &transform, change)
		}
		return transform_camera_options(&transform)
	}
	unanchored, anchored := pan(t, false), pan(t, true)
	testing.expectf(t, unanchored == anchored, "%v != %v", unanchored, anchored)
}

// The center in the world's pixels.
world_px :: proc(transform: ^Transform) -> [2]f64 {
	return world_px_at(transform, view_scale(&transform.state.view))
}

// `world_px` in a world at `scale`.
world_px_at :: proc(transform: ^Transform, scale: f64) -> [2]f64 {
	view := &transform.state.view
	at := view_center(view, .Unwrapped)
	return mln_style.world_mapping_project(view_world(view), &at, scale)
}

// At 85° pitch, dragging in the foreground holds the grabbed ground 1:1 under
// the pointer, vertical and horizontal ground speed stay bounded all the way
// into the sky, crossing the horizon has no speed discontinuity, off-center
// vertical drags in the sky don't drift sideways, and dragging across the
// horizon and back returns to the start.
@(test)
camera__transform__tests__deltas__a_drag_at_extreme_pitch_stays_bounded_and_continuous_across_the_horizon :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	setup :: proc(t: ^testing.T) -> Transform {
		transform := new_transform()
		testing.expect(t, limit(&transform, pitch_to_85) == nil)
		testing.expect(t, transform_resize(&transform, {800, 600}) == nil)
		transform_jump_to(&transform, &Camera_Options{center = ll(30.0, 20.0), zoom = 12.0, pitch = 85.0})
		return transform
	}
	step_ground_px :: proc(t: ^testing.T, from, offset: Screen_Coordinate) -> (dx, dy: f64) {
		transform := setup(t)
		defer transform_destroy(&transform)
		before := world_px(&transform)
		to := sc(from.x + offset.x, from.y + offset.y)
		apply(t, &transform, {offset = offset, anchor = to, phase = .Begin})
		after := world_px(&transform)
		return after.x - before.x, after.y - before.y
	}

	// Foreground dragging still pins the grabbed ground 1:1 under the pointer.
	fg := setup(t)
	defer transform_destroy(&fg)
	pointer := sc(520.0, 520.0)
	grabbed := flat_ground_under(t, &fg, pointer)
	for step in 0 ..< 10 {
		offset := sc(-6.0, -8.0)
		pointer = sc(pointer.x + offset.x, pointer.y + offset.y)
		apply(t, &fg, {offset = offset, anchor = pointer, phase = .Begin if step == 0 else .Update})
		off := off_by(&fg, &grabbed, pointer)
		testing.expectf(t, off < 0.01, "foreground step %v: grabbed ground is %v px off", step, off)
	}

	// Sweeping 1 px vertical and horizontal drags from foreground through the
	// horizon into the sky stays bounded and has no jump across the horizon.
	at_rest := setup(t)
	defer transform_destroy(&at_rest)
	horizon := horizon_row(&at_rest)
	prev_vy: Maybe(f64)
	prev_hx: Maybe(f64)
	for row := 40; row <= 560; row += 4 {
		y := f64(row)
		vdx, vdy := step_ground_px(t, sc(400.0, y), sc(0.0, -1.0))
		testkit.expect_abs_diff_eq(t, vdx, 0.0, epsilon = 1e-6)
		testing.expectf(t, vdy > 0.0 && vdy <= 3.01, "y=%v: vertical gain %v out of bounds", y, vdy)
		if prev, has_prev := prev_vy.?; has_prev {
			testing.expectf(t, abs(vdy - prev) < 0.35, "y=%v: vertical gain jumped from %v to %v", y, prev, vdy)
		}
		prev_vy = vdy

		hdx, hdy := step_ground_px(t, sc(400.0, y), sc(1.0, 0.0))
		testkit.expect_abs_diff_eq(t, hdy, 0.0, epsilon = 1e-6)
		hgain := -hdx
		testing.expectf(t, hgain > 0.0 && hgain <= 2.01, "y=%v: horizontal gain %v out of bounds", y, hgain)
		if prev, has_prev := prev_hx.?; has_prev {
			testing.expectf(t, abs(hgain - prev) < 0.35, "y=%v: horizontal gain jumped from %v to %v", y, prev, hgain)
		}
		prev_hx = hgain
	}

	// Directly straddling the horizon: 1 px above and 1 px below move at the same speed.
	_, below_v := step_ground_px(t, sc(400.0, horizon + 2.0), sc(0.0, -1.0))
	_, above_v := step_ground_px(t, sc(400.0, horizon - 2.0), sc(0.0, -1.0))
	testkit.expect_abs_diff_eq(t, below_v, above_v, epsilon = 1e-6)
	below_h, _ := step_ground_px(t, sc(400.0, horizon + 2.0), sc(1.0, 0.0))
	above_h, _ := step_ground_px(t, sc(400.0, horizon - 2.0), sc(1.0, 0.0))
	testkit.expect_abs_diff_eq(t, below_h, above_h, epsilon = 1e-6)

	// Horizontal drag at screen center stays 1:1 even at 85° pitch.
	center_hdx, center_hdy := step_ground_px(t, sc(400.0, 300.0), sc(10.0, 0.0))
	testkit.expect_abs_diff_eq(t, -center_hdx, 10.0, epsilon = 1e-3)
	testkit.expect_abs_diff_eq(t, center_hdy, 0.0, epsilon = 1e-6)

	// Off-center vertical drag in the sky has no sideways drift.
	sky_dx, sky_dy := step_ground_px(t, sc(700.0, horizon - 60.0), sc(0.0, -20.0))
	testkit.expect_abs_diff_eq(t, sky_dx, 0.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, sky_dy, 60.0, epsilon = 1e-6)

	// Dragging across the horizon and right back returns to the starting center.
	roundtrip := setup(t)
	defer transform_destroy(&roundtrip)
	start := world_px(&roundtrip)
	pos := sc(620.0, 480.0)
	step := sc(-4.0, -16.0)
	for i in 0 ..< 25 {
		pos = sc(pos.x + step.x, pos.y + step.y)
		apply(t, &roundtrip, {offset = step, anchor = pos, phase = .Begin if i == 0 else .Update})
	}
	testing.expect(t, pos.y < horizon - 50.0, "crossed well into the sky")
	back := sc(-step.x, -step.y)
	for _ in 0 ..< 25 {
		pos = sc(pos.x + back.x, pos.y + back.y)
		apply(t, &roundtrip, {offset = back, anchor = pos, phase = .Update})
	}
	end := world_px(&roundtrip)
	testkit.expect_abs_diff_eq(t, start.x, end.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, start.y, end.y, epsilon = 1e-6)
}

// High-pitch panning respects bearing, roll, padding, and center altitude:
// foreground drags stay 1:1 under the pointer, and sky drags move in the
// camera's rolled screen direction at the capped speed.
high_pitch_pan_respects_bearing_roll_padding_and_altitude :: proc(
	t: ^testing.T,
	bearing, roll: f64,
	padding: Edge_Insets,
	altitude: f64,
) {
	padding := padding
	transform := new_transform()
	defer transform_destroy(&transform)
	testing.expect(t, limit(&transform, pitch_to_85) == nil)
	testing.expect(t, transform_resize(&transform, {800, 600}) == nil)
	transform_jump_to(
		&transform,
		&Camera_Options {
			center = ll(30.0, 20.0),
			zoom = 12.0,
			bearing = bearing,
			pitch = 85.0,
			roll = roll,
			center_altitude = altitude,
		},
	)
	transform_set_padding(&transform, &padding, .Center)
	middle := view_focal_point(&transform.state.view)
	// Screen direction pointing down into the foreground under `roll`.
	sin_r, cos_r := support.sin_cos(mln_style.deg2rad(roll))
	// Unrolled (u=0, v=-1) maps to screen (sx = sin_r, sy = -cos_r), so in
	// y-down screen coordinates: (dx = sin_r, dy = cos_r).
	fg_start := sc(middle.x + 180.0 * sin_r, middle.y + 180.0 * cos_r)
	fg_offset := sc(5.0 * cos_r - 5.0 * sin_r, -5.0 * sin_r - 5.0 * cos_r)
	fg_to := sc(fg_start.x + fg_offset.x, fg_start.y + fg_offset.y)
	grabbed := flat_ground_under(t, &transform, fg_start)
	apply(t, &transform, {offset = fg_offset, anchor = fg_to, phase = .Begin})
	off := off_by(&transform, &grabbed, fg_to)
	testing.expectf(
		t,
		off < 0.05,
		"bearing=%v, roll=%v, altitude=%v: foreground drag is %v px off",
		bearing,
		roll,
		altitude,
		off,
	)

	// Now drag purely toward the sky along the rolled horizon normal, well
	// into the sky: should move 3x ground pixels strictly along the
	// camera's ground-forward axis with zero sideways drift.
	sky_from := sc(middle.x - 160.0 * sin_r, middle.y - 160.0 * cos_r)
	sky_offset := sc(-10.0 * sin_r, -10.0 * cos_r)
	sky_to := sc(sky_from.x + sky_offset.x, sky_from.y + sky_offset.y)
	before := world_px(&transform)
	apply(t, &transform, {offset = sky_offset, anchor = sky_to, phase = .Begin})
	after := world_px(&transform)
	dx, dy := after.x - before.x, after.y - before.y
	sin_a, cos_a := support.sin_cos(-view_bearing_rad(&transform.state.view))
	// Expected world shift for `dy_ground = +30`, `dx_ground = 0`.
	testkit.expect_abs_diff_eq(t, dx, 30.0 * sin_a, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, dy, 30.0 * cos_a, epsilon = 1e-4)
}

@(test)
camera__transform__tests__deltas__high_pitch_pan_respects_bearing_roll_padding_and_altitude__case_1_north_up :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	high_pitch_pan_respects_bearing_roll_padding_and_altitude(t, 0.0, 0.0, {}, 0.0)
}

@(test)
camera__transform__tests__deltas__high_pitch_pan_respects_bearing_roll_padding_and_altitude__case_2_east_up :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	high_pitch_pan_respects_bearing_roll_padding_and_altitude(t, 90.0, 0.0, {}, 0.0)
}

@(test)
camera__transform__tests__deltas__high_pitch_pan_respects_bearing_roll_padding_and_altitude__case_3_turned_and_padded :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	padding := Edge_Insets {
		top    = 120.0,
		left   = 40.0,
		bottom = 20.0,
		right  = 80.0,
	}
	high_pitch_pan_respects_bearing_roll_padding_and_altitude(t, -135.0, 0.0, padding, 0.0)
}

@(test)
camera__transform__tests__deltas__high_pitch_pan_respects_bearing_roll_padding_and_altitude__case_4_rolled_sideways :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	high_pitch_pan_respects_bearing_roll_padding_and_altitude(t, 35.0, 90.0, {}, 0.0)
}

@(test)
camera__transform__tests__deltas__high_pitch_pan_respects_bearing_roll_padding_and_altitude__case_5_raised_rolled_and_padded :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	padding := Edge_Insets {
		top    = 60.0,
		left   = 30.0,
		bottom = 10.0,
		right  = 50.0,
	}
	high_pitch_pan_respects_bearing_roll_padding_and_altitude(t, 25.0, -30.0, padding, 600.0)
}

invalid_camera_deltas_are_refused :: proc(t: ^testing.T, change: Camera_Delta, error: Camera_Error) {
	change := change
	transform := zoom_8()
	defer transform_destroy(&transform)
	_, err := transform_apply_camera_delta(&transform, &change)
	testing.expect_value(t, err, error)
	// A rejected delta changes nothing; an empty one ends at once.
	testkit.expect_abs_diff_eq(t, view_zoom(&transform.state.view), 8.0, epsilon = 1e-9)
	animation, ended := record_end()
	apply(t, &transform, {animation = animation})
	testing.expect_value(t, outcome(&transform, &ended), Maybe(Transition_Outcome)(.Completed))
}

@(test)
camera__transform__tests__deltas__invalid_camera_deltas_are_refused__case_1_nan_offset :: proc(t: ^testing.T) {
	testkit.begin(t)
	invalid_camera_deltas_are_refused(t, {offset = sc(math.nan_f64(), 0.0)}, .Not_Finite)
}

@(test)
camera__transform__tests__deltas__invalid_camera_deltas_are_refused__case_2_zero_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	invalid_camera_deltas_are_refused(t, {scale = 0.0}, .Invalid_Scale)
}

@(test)
camera__transform__tests__deltas__invalid_camera_deltas_are_refused__case_3_infinite_bearing :: proc(t: ^testing.T) {
	testkit.begin(t)
	invalid_camera_deltas_are_refused(t, {bearing = math.INF_F64}, .Not_Finite)
}

@(test)
camera__transform__tests__deltas__invalid_camera_deltas_are_refused__case_4_anchor_without_motion :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	invalid_camera_deltas_are_refused(t, {anchor = sc(1.0, 1.0)}, .Anchor_Without_Change)
}

@(test)
camera__transform__tests__deltas__invalid_camera_deltas_are_refused__case_5_release_during_update :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	invalid_camera_deltas_are_refused(t, {release = CAMERA_RELEASE_DEFAULT, phase = .Update}, .Release_Outside_End)
}

@(test)
camera__transform__tests__deltas__invalid_camera_deltas_are_refused__case_6_animated_release :: proc(t: ^testing.T) {
	testkit.begin(t)
	invalid_camera_deltas_are_refused(
		t,
		{release = CAMERA_RELEASE_DEFAULT, animation = {duration = 1 * time.Second}, phase = .End},
		.Release_With_Animation,
	)
}

@(test)
camera__transform__tests__deltas__invalid_camera_deltas_are_refused__case_7_animated_anchored_offset :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	invalid_camera_deltas_are_refused(
		t,
		{offset = sc(1.0, 0.0), scale = 2.0, anchor = sc(1.0, 1.0), animation = {duration = 1 * time.Second}},
		.Animated_Anchored_Offset,
	)
}

// Anchored zoom at extreme pitch (75°, 85°, and 88.5°) stays 1:1 in the
// foreground, saturates smoothly toward the horizon without blowing up or
// cliff-dropping at the far plane or at `r_exact`, decays smoothly to
// center-zoom in open sky, is frame-rate independent, and round-trips cleanly
// on zoom-in then zoom-out.
@(test)
camera__transform__tests__deltas__anchored_zoom_at_extreme_pitch_is_bounded_continuous_and_reversible :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	setup :: proc(t: ^testing.T, pitch: f64) -> Transform {
		transform := new_transform()
		err := limit(&transform, proc(limits: ^Camera_Limits) {limits.max_pitch = 89.0})
		testing.expect(t, err == nil)
		testing.expect(t, transform_resize(&transform, {800, 600}) == nil)
		transform_jump_to(&transform, &Camera_Options{center = ll(30.0, 20.0), zoom = 12.0, pitch = pitch})
		return transform
	}
	zoom_shift :: proc(t: ^testing.T, pitch, scale0: f64, before: [2]f64, y: f64) -> f64 {
		transform := setup(t, pitch)
		defer transform_destroy(&transform)
		apply(t, &transform, {scale = 2.0, anchor = sc(400.0, y), phase = .Begin})
		after := world_px_at(&transform, scale0)
		dx, dy := after.x - before.x, before.y - after.y
		testkit.expect_abs_diff_eq(t, dx, 0.0, epsilon = 1e-4)
		testing.expectf(t, abs(dy) <= 680.0, "pitch=%v, y=%v: zoom shift %v px exceeded bound", pitch, y, dy)
		return dy
	}

	for pitch in ([?]f64{75.0, 85.0, 88.5}) {
		// Foreground zoom stays locked 1:1 under the pointer.
		fg := setup(t, pitch)
		defer transform_destroy(&fg)
		fg_anchor := sc(520.0, 500.0)
		grabbed := flat_ground_under(t, &fg, fg_anchor)
		apply(t, &fg, {scale = 2.0, anchor = fg_anchor, phase = .Begin})
		off := off_by(&fg, &grabbed, fg_anchor)
		testing.expectf(t, off < 0.01, "pitch=%v: foreground zoom is %v px off", pitch, off)

		// Sweeping anchor from foreground through the horizon into open sky:
		// displacement for +1 zoom stays bounded (`<= 0.75 * d = 675 px`),
		// varies monotonically on each side of the horizon with no cliff across
		// `r_exact`, the far plane, or the horizon, and fades to 0 in open sky.
		base := setup(t, pitch)
		defer transform_destroy(&base)
		base_view := &base.state.view
		scale0 := view_scale(base_view)
		before := world_px_at(&base, scale0)
		horizon := horizon_row(&base)
		true_horizon :=
			view_focal_point(base_view).y - view_camera_to_center_distance(base_view) / libc.tan(view_pitch(base_view))

		// Fine sweep across the horizon band catches any discontinuity at
		// `r_exact`, the far plane, or the geometric horizon itself (including
		// 88.5° pitch where the far plane sits inside `ZOOM_ANCHOR_EXACT_REACH`).
		Previous :: struct {
			y, dy: f64,
		}
		previous: Maybe(Previous)
		for step in -80 ..= 160 {
			y := support.clamp_nan(true_horizon + f64(step) * 0.25, 20.0, 560.0)
			dy := zoom_shift(t, pitch, scale0, before, y)
			if prev, has_prev := previous.?; has_prev {
				testing.expectf(
					t,
					abs(dy - prev.dy) < 25.0,
					"pitch=%v, y=%v->%v: cliff from %v to %v",
					pitch,
					prev.y,
					y,
					prev.dy,
					dy,
				)
				if prev.y >= true_horizon {
					testing.expectf(
						t,
						dy <= prev.dy + 1e-4,
						"pitch=%v, y=%v->%v: non-monotonic below horizon (%v -> %v)",
						pitch,
						prev.y,
						y,
						prev.dy,
						dy,
					)
				} else if y <= true_horizon {
					testing.expectf(
						t,
						dy >= prev.dy - 1e-4,
						"pitch=%v, y=%v->%v: non-monotonic in sky (%v -> %v)",
						pitch,
						prev.y,
						y,
						prev.dy,
						dy,
					)
				}
			}
			previous = Previous{y, dy}
		}

		// Coarse sweep across the full viewport height.
		prev_dy: Maybe(f64)
		for row := 20; row <= 560; row += 4 {
			y := f64(row)
			dy := zoom_shift(t, pitch, scale0, before, y)
			if prev, has_prev := prev_dy.?; has_prev {
				if y > true_horizon + 4.0 {
					testing.expectf(t, dy <= prev + 1e-4, "pitch=%v, y=%v: non-monotonic ground zoom", pitch, y)
				} else if y < true_horizon - 4.0 {
					testing.expectf(t, dy >= prev - 1e-4, "pitch=%v, y=%v: non-monotonic sky fade", pitch, y)
				}
			}
			prev_dy = dy
		}

		// Open sky well above the horizon zooms strictly around the center.
		if horizon > 140.0 {
			sky := setup(t, pitch)
			defer transform_destroy(&sky)
			apply(t, &sky, {scale = 2.0, anchor = sc(550.0, 10.0), phase = .Begin})
			after := world_px_at(&sky, scale0)
			testkit.expect_abs_diff_eq(t, after.x, before.x, epsilon = 1e-6)
			testkit.expect_abs_diff_eq(t, after.y, before.y, epsilon = 1e-6)
		}

		// Frame-rate independence in the saturated near-horizon zone:
		// 1 step of +1 zoom matches 60 micro-steps of +1/60 zoom.
		near_horizon := sc(480.0, horizon + 1.0)
		one := setup(t, pitch)
		defer transform_destroy(&one)
		apply(t, &one, {scale = 2.0, anchor = near_horizon, phase = .Begin})
		many := setup(t, pitch)
		defer transform_destroy(&many)
		step_scale := f64(libc.exp2(libc.double(f64(1.0) / f64(60.0))))
		for i in 0 ..< 60 {
			apply(t, &many, {scale = step_scale, anchor = near_horizon, phase = .Begin if i == 0 else .Update})
		}
		p_one := world_px_at(&one, scale0)
		p_many := world_px_at(&many, scale0)
		testkit.expect_abs_diff_eq(t, p_one.x, p_many.x, epsilon = 1e-3)
		testkit.expect_abs_diff_eq(t, p_one.y, p_many.y, epsilon = 1e-3)

		// Zooming in +1 and back out -1 at a stationary near-horizon anchor
		// returns to the starting center.
		apply(t, &one, {scale = 0.5, anchor = near_horizon, phase = .Update})
		roundtrip := world_px_at(&one, scale0)
		testkit.expect_abs_diff_eq(t, roundtrip.x, before.x, epsilon = 1e-4)
		testkit.expect_abs_diff_eq(t, roundtrip.y, before.y, epsilon = 1e-4)
	}
}

// Anchored bearing and pitch pivots at extreme pitch stay 1:1 in the
// foreground, slide smoothly to the view center near the horizon (for both
// direct deltas and momentum/north-snap), and simultaneous zoom+twist near
// the horizon keeps zoom directional without slinging the camera sideways.
@(test)
camera__transform__tests__deltas__anchored_pivots_at_extreme_pitch_slide_smoothly_to_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	setup :: proc(t: ^testing.T) -> Transform {
		transform := new_transform()
		testing.expect(t, limit(&transform, pitch_to_85) == nil)
		testing.expect(t, transform_resize(&transform, {800, 600}) == nil)
		transform_jump_to(
			&transform,
			&Camera_Options{center = ll(30.0, 20.0), zoom = 12.0, bearing = 6.0, pitch = 85.0},
		)
		return transform
	}
	// How far, in the world's pixels, the center is from `before`.
	moved_from :: proc(transform: ^Transform, before: [2]f64) -> f64 {
		at := world_px(transform)
		return libc.hypot(at.x - before.x, at.y - before.y)
	}
	base := setup(t)
	defer transform_destroy(&base)
	before := world_px(&base)
	horizon := horizon_row(&base)
	near_horizon := sc(450.0, horizon + 2.0)

	// Foreground twist stays 1:1 under the pointer.
	fg := setup(t)
	defer transform_destroy(&fg)
	fg_anchor := sc(520.0, 500.0)
	grabbed := flat_ground_under(t, &fg, fg_anchor)
	apply(t, &fg, {bearing = 15.0, anchor = fg_anchor, phase = .Begin})
	testing.expect(t, off_by(&fg, &grabbed, fg_anchor) < 0.01)

	// Sweeping a 10° bearing twist from foreground to horizon keeps lateral
	// center swing bounded and reaches 0 before the horizon.
	for y := 200; y <= 560; y += 8 {
		transform := setup(t)
		defer transform_destroy(&transform)
		apply(t, &transform, {bearing = 10.0, anchor = sc(400.0, f64(y)), phase = .Begin})
		moved := moved_from(&transform, before)
		testing.expectf(t, moved < 450.0, "y=%v: 10° twist swung center %v px", y, moved)
	}

	// Just below the horizon, bearing twist, north-snap momentum, and 1° pitch
	// tilt all pivot cleanly in place around the view center.
	twist := setup(t)
	defer transform_destroy(&twist)
	apply(t, &twist, {bearing = 15.0, anchor = near_horizon, phase = .Begin})
	testing.expect(t, moved_from(&twist, before) < 1e-6)

	snap := setup(t)
	defer transform_destroy(&snap)
	apply(t, &snap, {bearing = -1.0, anchor = near_horizon, phase = .Begin})
	release := CAMERA_RELEASE_DEFAULT
	release.bearing_anchor = near_horizon
	apply(t, &snap, {release = release, phase = .End})
	transform_update_transitions(&snap, nil)
	bearing, has_bearing := transform_camera_options(&snap).bearing.?
	testing.expect(t, has_bearing)
	testkit.expect_abs_diff_eq(t, bearing, 0.0, epsilon = 1e-6)
	testing.expect(t, moved_from(&snap, before) < 1e-6)

	tilt := setup(t)
	defer transform_destroy(&tilt)
	apply(t, &tilt, {pitch = -1.0, anchor = near_horizon, phase = .Begin})
	testing.expect(t, moved_from(&tilt, before) < 1e-6)

	// Simultaneous zoom + bearing near the horizon: zoom advances forward at
	// capped reach, while the twist does not sling the center sideways.
	zoom_only := setup(t)
	defer transform_destroy(&zoom_only)
	apply(t, &zoom_only, {scale = 1.05, anchor = near_horizon, phase = .Begin})
	pinch := setup(t)
	defer transform_destroy(&pinch)
	apply(t, &pinch, {scale = 1.05, bearing = 15.0, anchor = near_horizon, phase = .Begin})
	testing.expect(t, moved_from(&pinch, world_px(&zoom_only)) < 1.0)
}

@(test)
camera__transform__tests__deltas__camera_motion_events_report_silent_gesture_transitions_and_avoid_flickers :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	motion :: proc(gesture_in_progress, transition_in_progress: bool) -> Camera_Motion_State {
		return {gesture_in_progress = gesture_in_progress, transition_in_progress = transition_in_progress}
	}
	// Takes every event, and checks the changes of the motion state among them.
	expect_motion :: proc(
		t: ^testing.T,
		transform: ^Transform,
		expected: []Camera_Motion_State,
		loc := #caller_location,
	) {
		states := make([dynamic]Camera_Motion_State, context.temp_allocator)
		for event in transform_drain_events(transform) {
			if state, ok := event.(Transform_Event_Camera_Motion_Changed); ok {
				append(&states, Camera_Motion_State(state))
			}
		}
		testing.expectf(t, slice.equal(states[:], expected), "%v != %v", states, expected, loc = loc)
	}

	transform := zoom_8()
	defer transform_destroy(&transform)
	_ = transform_drain_events(&transform)

	// Empty `.Begin` flips `gesture_in_progress` with no camera move.
	apply(t, &transform, delta(.Begin))
	expect_changes(t, &transform, {})
	expect_motion(t, &transform, {motion(true, false)})

	// Plain `.End` without momentum flips `gesture_in_progress` back to false with no camera move.
	apply(t, &transform, delta(.End))
	expect_changes(t, &transform, {})
	expect_motion(t, &transform, {motion(false, false)})

	// Sub-threshold release in momentum path ends the gesture silently without camera change events.
	apply(t, &transform, {offset = sc(10.0, 0.0), phase = .Begin})
	expect_motion(t, &transform, {motion(true, false)})
	apply(t, &transform, {release = CAMERA_RELEASE_DEFAULT, phase = .End})
	expect_changes(t, &transform, {})
	expect_motion(t, &transform, {motion(false, false)})

	// `.Cancel` without movement also reports idle motion state.
	apply(t, &transform, delta(.Begin))
	expect_motion(t, &transform, {motion(true, false)})
	apply(t, &transform, delta(.Cancel))
	expect_changes(t, &transform, {})
	expect_motion(t, &transform, {motion(false, false)})

	// Zero-duration `transform_fly_to` (`max_duration` = 0) does not flicker `transition_in_progress`.
	transform_fly_to(
		&transform,
		&Camera_Options{zoom = 9.0},
		&Animation_Options{max_duration = time.Duration(0)},
		false,
	)
	changes := take_changes(&transform)
	testing.expect_value(t, len(changes), 2)
	for reported in changes {
		testing.expect(t, !reported.change.gesture_in_progress && !reported.change.transition_in_progress)
	}
	expect_motion(t, &transform, {})

	// Animated command -> `Camera_Is_Changing` -> replaced by another animated command -> interrupted by gesture
	// `.Begin`.
	start := start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{zoom = 10.0}, &Animation_Options{duration = 2 * time.Second})
	ease_events := make([dynamic]Transform_Event, context.temp_allocator)
	for event in transform_drain_events(&transform) {
		append(&ease_events, event)
	}
	testing.expect_value(t, len(ease_events), 2)
	if len(ease_events) == 2 {
		will_change, is_will_change := ease_events[0].(Transform_Event_Camera_Will_Change)
		expected := with_motion(change(.Animated, .Command), false, true)
		testing.expectf(
			t,
			is_will_change && same_change(Camera_Change(will_change), expected),
			"%v != %v",
			ease_events[0],
			expected,
		)
		testing.expect_value(
			t,
			ease_events[1],
			Transform_Event(Transform_Event_Camera_Motion_Changed(motion(false, true))),
		)
	}

	transform_update_transitions(&transform, time.tick_add(start, 500 * time.Millisecond))
	changing := make([dynamic]Camera_Motion_State, context.temp_allocator)
	for event in transform_drain_events(&transform) {
		if state, ok := event.(Transform_Event_Camera_Is_Changing); ok {
			append(&changing, Camera_Motion_State(state))
		}
	}
	testing.expectf(t, slice.equal(changing[:], []Camera_Motion_State{motion(false, true)}), "%v", changing)

	// Replacing the running zoom ease with a new zoom ease keeps `transition_in_progress` true without flickering.
	transform_ease_to(&transform, &Camera_Options{zoom = 11.0}, &Animation_Options{duration = 2 * time.Second})
	replaced := take_changes(&transform)
	testing.expect_value(t, len(replaced), 2)
	for reported in replaced {
		testing.expect(t, !reported.change.gesture_in_progress && reported.change.transition_in_progress)
	}
	expect_motion(t, &transform, {})

	// An animated gesture `.Begin` replacing a running ease transitions directly from (false, true) to (true, true).
	transform_update_camera(
		&transform,
		&Camera_Update{mode = .Ease, camera = {zoom = 12.0}, animation = {duration = 2 * time.Second}, phase = .Begin},
	)
	expect_motion(t, &transform, {motion(true, true)})

	// Gesture `.Begin` cancels the transition and enters active gesture directly: (true, true) -> (true, false).
	apply(t, &transform, delta(.Begin))
	cancelled := take_changes(&transform)
	testing.expect_value(t, len(cancelled), 1)
	if len(cancelled) == 1 {
		testing.expect_value(t, cancelled[0].kind, 'd')
		testing.expect_value(t, cancelled[0].change.gesture_in_progress, true)
		testing.expect_value(t, cancelled[0].change.transition_in_progress, false)
	}
	expect_motion(t, &transform, {motion(true, false)})
	apply(t, &transform, delta(.End))
	expect_motion(t, &transform, {motion(false, false)})

	// An animated command interrupting a gesture's elastic spring transitions directly from (true, true) to (false,
	// true).
	limits := transform.state.limits
	limits.max_zoom = 10.0
	testing.expect(t, transform_set_limits(&transform, limits) == nil)
	transform_jump_to(&transform, &Camera_Options{zoom = 10.0})
	_ = transform_drain_events(&transform)
	apply(t, &transform, {scale = 2.0, phase = .Begin})
	expect_motion(t, &transform, {motion(true, false)})
	apply(t, &transform, delta(.End))
	expect_motion(t, &transform, {motion(true, true)})
	transform_ease_to(&transform, &Camera_Options{zoom = 8.0}, &Animation_Options{duration = 2 * time.Second})
	expect_motion(t, &transform, {motion(false, true)})
}
