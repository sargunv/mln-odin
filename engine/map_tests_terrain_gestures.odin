#+test
package mln_engine

// How gestures and their momentum move the camera over the terrain: the drawn
// ground the pointer grabbed stays under it, the gesture holds the altitude,
// lifted only to keep the eye above the ground, and its end, or its momentum's,
// comes to rest on the ground with the eye and the picture where they were.

import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// One pixel at zoom 12, in Web Mercator at zoom 0.
@(private = "file")
PIXEL :: f64(1.0) / (f64(512.0) * f64(4096.0))

// The middle of the 512 by 512 view.
@(private = "file")
MIDDLE :: [2]f64{256.0, 256.0}

// A ridge 800 m high running east and west, 100 pixels at zoom 12 south of
// the start and 60 pixels wide on each side, on sea level.
@(private = "file")
Ridge :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	y:         f64,
}

@(private = "file")
RIDGE_PEAK :: f64(800.0)

@(private = "file", rodata)
ridge_vtable := Elevation_VTable {
	at         = ridge_at,
	min_at     = ridge_min_at,
	surface_at = ridge_surface_at,
	range      = ridge_range,
}

// A new strong reference; release it with `elevation_release`.
@(private = "file", require_results)
ridge_drawn :: proc() -> ^Elevation {
	start := terrain_camera_start()
	self := support.arc_create(Ridge{y = world(&start).y + 100.0 * PIXEL})
	self.elevation = {
		owner  = &self.arc,
		vtable = &ridge_vtable,
	}
	return &self.elevation
}

@(private = "file")
ridge_height :: proc(self: ^Ridge, world: [2]f64) -> f64 {
	return RIDGE_PEAK * support.max_num(1.0 - abs(world.y - self.y) / (60.0 * PIXEL), 0.0)
}

@(private = "file")
ridge_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	wrapped := mln_style.lat_lng_wrapped(location)
	return ridge_height(container_of(self, Ridge, "elevation"), world(&wrapped)), true
}

@(private = "file")
ridge_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return 0.0, true
}

@(private = "file")
ridge_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return ridge_height(container_of(self, Ridge, "elevation"), world), true
}

@(private = "file")
ridge_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return 0.0, RIDGE_PEAK, true
}

// Ground 500 m high that the renderer drew only south of a line 50 pixels
// at zoom 12 north of the start: farther north, a pointer grabs nothing.
@(private = "file")
Patch :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	y:         f64,
}

@(private = "file")
PATCH_HEIGHT :: f64(500.0)

@(private = "file", rodata)
patch_vtable := Elevation_VTable {
	at         = patch_at,
	min_at     = patch_min_at,
	surface_at = patch_surface_at,
	range      = patch_range,
}

// A new strong reference; release it with `elevation_release`.
@(private = "file", require_results)
patch_drawn :: proc() -> ^Elevation {
	start := terrain_camera_start()
	self := support.arc_create(Patch{y = world(&start).y - 50.0 * PIXEL})
	self.elevation = {
		owner  = &self.arc,
		vtable = &patch_vtable,
	}
	return &self.elevation
}

@(private = "file")
patch_height :: proc(self: ^Patch, world: [2]f64) -> (meters: f64, ok: bool) {
	if !(world.y >= self.y) {
		return 0, false
	}
	return PATCH_HEIGHT, true
}

@(private = "file")
patch_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	wrapped := mln_style.lat_lng_wrapped(location)
	return patch_height(container_of(self, Patch, "elevation"), world(&wrapped))
}

@(private = "file")
patch_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return PATCH_HEIGHT, true
}

@(private = "file")
patch_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return patch_height(container_of(self, Patch, "elevation"), world)
}

@(private = "file")
patch_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return PATCH_HEIGHT, PATCH_HEIGHT, true
}

// Ground at sea level under the start that rises about half a meter for
// each meter east, so that a gesture that holds the start's altitude ends
// above or below the ground in front of it. Release it with
// `elevation_release`.
@(private = "file", require_results)
slope :: proc() -> ^Elevation {
	start := terrain_camera_start()
	return slope_create(world(&start).x, 0.0, 2e7)
}

@(private = "file")
view_point :: proc(point: [2]f64) -> Screen_Coordinate {
	return sc(point.x, point.y)
}

// The ground drawn under the screen point (y down) `point` of `view`.
@(private = "file", require_results)
grab :: proc(view: ^View, ground: ^Elevation, point: [2]f64) -> Ground_Hit {
	pixel := view_point(point)
	hit, ok := view_ground_at_pixel(view, &pixel, ground)
	fmt.assertf(ok, "ground under the point %v", point)
	return hit
}

// Where the ground `hit` draws on `view`, as a screen point (y down).
@(private = "file", require_results)
drawn :: proc(view: ^View, hit: ^Ground_Hit) -> [2]f64 {
	location := ground_hit_location(hit, view_world(view), .Unwrapped)
	return view_lat_lng_to_screen_coordinate_at(view, &location, hit.height)
}

// The ground `height` meters up under the screen point (y down) `point`
// of `view`, on the plane at that height.
@(private = "file", require_results)
on_plane :: proc(view: ^View, point: [2]f64, height: f64) -> Ground_Hit {
	pixel := view_point(point)
	location, err := view_screen_coordinate_to_lat_lng_at(view, &pixel, height, .Unwrapped)
	fmt.assertf(err == nil, "no location under %v", point)
	return {world = world(&location), height = height}
}

// A gesture's step that moves the pointer by `offset` to `anchor`, if it
// names one.
@(private = "file", require_results)
drag :: proc(phase: Gesture_Phase, offset: [2]f64, anchor: Maybe([2]f64)) -> Camera_Delta {
	delta := Camera_Delta {
		offset = sc(offset.x, offset.y),
		phase  = phase,
	}
	if point, ok := anchor.?; ok {
		delta.anchor = sc(point.x, point.y)
	}
	return delta
}

@(private = "file", require_results)
phase :: proc(step: int) -> Gesture_Phase {
	return .Begin if step == 0 else .Update
}

// A glide that lasts `seconds` from `speed`, along a curve that ends at
// rest.
@(private, require_results)
decay :: proc(seconds: u64, speed: f64) -> Momentum_Decay {
	result := MOMENTUM_DECAY_DEFAULT
	result.model = Momentum_Decay_Model_Curve {
		reference_speed = speed,
		duration        = time.Duration(seconds) * time.Second,
		exponent        = 0.5,
		easing          = MOMENTUM_EASING_ANDROID_FLING,
	}
	return result
}

@(private = "file")
apply :: proc(t: ^testing.T, self: ^Map, delta: Camera_Delta, loc := #caller_location) {
	delta := delta
	_, err := map_apply_camera_delta(self, &delta)
	testing.expect_value(t, err, Camera_Error.None, loc = loc)
}

@(private = "file")
settle_settings :: proc(t: ^testing.T, self: ^Map, options: Camera_Settings_Options, loc := #caller_location) {
	options := options
	testing.expect(t, map_set_camera_settings(self, &options) == nil, loc = loc)
}

@(private = "file", require_results)
in_progress :: proc(self: ^Map) -> (gesture, transition: bool) {
	snapshot := map_snapshot(self)
	defer map_snapshot_destroy(&snapshot)
	return snapshot.gesture_in_progress, snapshot.transition_in_progress
}

// A drag that carries a ridge across the screen keeps the ground it
// grabbed on the ridge's flank under the pointer at every step, where
// solving at sea level lets it slip by the ridge's parallax. The camera
// stands far enough above the ridge that no lift moves it.
@(test)
map__tests__terrain_gestures__a_drag_across_a_ridge_keeps_the_grabbed_ground_under_the_pointer :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	ridge := ridge_drawn()
	defer elevation_release(ridge)
	map_, _ := map_over(ridge, &run_loop)
	defer map_destroy(&map_)
	pointer := [2]f64{200.0, 340.0}
	grabbed := grab(&map_.transform.state.view, ridge, pointer)
	testing.expectf(
		t,
		grabbed.height >= 100.0 && grabbed.height < 700.0,
		"the pointer grabs the flank at %v m",
		grabbed.height,
	)
	offset := [2]f64{2.0, -6.0}
	highest := 0.0
	for step in 0 ..< 40 {
		pointer += offset
		apply(t, &map_, drag(phase(step), offset, pointer))
		view := &map_.transform.state.view
		error := linalg.distance(drawn(view, &grabbed), pointer)
		testing.expectf(t, error < 0.01, "step %v: the grabbed ground is %v px from the pointer", step, error)
		testing.expectf(t, view_center_altitude(view) == 0.0, "nothing lifts the camera")
		highest = support.max_num(highest, grab(view, ridge, MIDDLE).height)
	}
	testing.expectf(t, highest > 700.0, "the ridge passes the middle of the view")
}

// The first step of a drag over ground 1000 m high moves the ground under
// the pointer, or under the view's middle without an anchor, by the
// pointer's move, rather than jumping by the altitude times the tangent of
// the pitch, about 23 pixels here, as a drag solved at sea level does.
@(test)
map__tests__terrain_gestures__a_drag_over_raised_ground_moves_it_with_the_pointer :: proc(t: ^testing.T) {
	testkit.begin(t)
	for anchor in ([2]Maybe([2]f64){nil, [2]f64{300.0, 350.0}}) {
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		raised := flat(1000.0, 1000.0)
		defer elevation_release(raised)
		map_, _ := map_over(raised, &run_loop)
		defer map_destroy(&map_)
		testing.expect_value(t, view_center_altitude(&map_.transform.state.view), 1000.0)
		offset := [2]f64{0.0, 1.0}
		pointer := anchor.? or_else MIDDLE
		grabbed := on_plane(&map_.transform.state.view, pointer - offset, 1000.0)
		apply(t, &map_, drag(.Begin, offset, anchor))
		error := linalg.distance(drawn(&map_.transform.state.view, &grabbed), pointer)
		testing.expectf(t, error < 0.01, "anchor %v: the ground is %v px from the pointer", anchor, error)
	}
}

// A pinch's zoom, a turn and a tilt around a point up a slope hold the
// ground under it, and so does the zoom's glide on every frame.
@(test)
map__tests__terrain_gestures__a_pinch_turn_tilt_and_glide_around_a_point_on_a_slope_hold_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	ground := slope()
	defer elevation_release(ground)
	map_, clock := map_over(ground, &run_loop)
	defer map_destroy(&map_)
	anchor := [2]f64{400.0, 330.0}
	grabbed := grab(&map_.transform.state.view, ground, anchor)
	testing.expectf(t, grabbed.height > 1000.0, "the anchor is up the slope, at %v m", grabbed.height)
	around := sc(anchor.x, anchor.y)
	steps := [4]Camera_Delta {
		{scale = 1.4, anchor = around, phase = .Begin},
		{bearing = 25.0, anchor = around, phase = .Update},
		{scale = 0.8, bearing = -10.0, anchor = around, phase = .Update},
		{pitch = 8.0, anchor = around, phase = .Update},
	}
	for delta, step in steps {
		apply(t, &map_, delta)
		error := linalg.distance(drawn(&map_.transform.state.view, &grabbed), anchor)
		testing.expectf(t, error < 0.01, "step %v: the ground moved %v px from the anchor", step, error)
	}

	momentum := CAMERA_MOMENTUM_NONE
	momentum.zoom = decay(1, 1.0)
	settle_settings(t, &map_, Camera_Settings_Options{momentum = momentum})
	release := CAMERA_RELEASE_DEFAULT
	release.zoom = 1.0
	release.zoom_anchor = around
	apply(t, &map_, Camera_Delta{release = release, phase = .End})
	zoom := view_zoom(&map_.transform.state.view)
	Captures :: struct {
		t:       ^testing.T,
		grabbed: Ground_Hit,
		anchor:  [2]f64,
	}
	captures := Captures{t, grabbed, anchor}
	frames(&map_, clock, 992 * time.Millisecond, proc(self: ^Map, elapsed: time.Duration, captured: ^Captures) {
			view := &self.transform.state.view
			error := linalg.distance(drawn(view, &captured.grabbed), captured.anchor)
			testing.expectf(
				captured.t,
				error < 0.01,
				"%v into the glide: the ground is %v px from the anchor",
				elapsed,
				error,
			)
		}, &captures)
	glided := view_zoom(&map_.transform.state.view) - zoom
	testing.expectf(t, glided > 0.1, "the glide zoomed in by %v", glided)
}

// A pointer over ground the renderer didn't draw grabs nothing: the drag
// then moves the map on the plane at the center's altitude, as a drag
// without an anchor does.
@(test)
map__tests__terrain_gestures__a_grab_in_the_sky_pans_on_the_center_plane :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	patch := patch_drawn()
	defer elevation_release(patch)
	pan :: proc(
		t: ^testing.T,
		patch: ^Elevation,
		run_loop: ^Queue(struct {}),
		anchor: Maybe([2]f64),
	) -> Camera_Options {
		map_, _ := map_over(patch, run_loop)
		defer map_destroy(&map_)
		view := &map_.transform.state.view
		testing.expect_value(t, view_center_altitude(view), PATCH_HEIGHT)
		offset := [2]f64{10.0, 20.0}
		if point, ok := anchor.?; ok {
			from := view_point(point - offset)
			_, grabs := view_ground_at_pixel(view, &from, patch)
			testing.expectf(t, !grabs, "grabs nothing")
		}
		for step in 0 ..< 3 {
			moving := on_plane(&map_.transform.state.view, MIDDLE - offset, PATCH_HEIGHT)
			apply(t, &map_, drag(phase(step), offset, anchor))
			error := linalg.distance(drawn(&map_.transform.state.view, &moving), MIDDLE)
			testing.expectf(
				t,
				error < 0.01,
				"anchor %v, step %v: the center's plane is %v px off",
				anchor,
				step,
				error,
			)
		}
		return transform_state_camera_options(&map_.transform.state)
	}
	unanchored := pan(t, patch, &run_loop, nil)
	testing.expect_value(t, pan(t, patch, &run_loop, [2]f64{266.0, 40.0}), unanchored)
}

// At 85° pitch over terrain, dragging continuously across the horizon in
// either direction keeps per-step travel bounded and avoids a speed jump when
// crossing between sky and land.
@(test)
map__tests__terrain_gestures__a_drag_over_terrain_across_the_horizon_stays_smooth_and_bounded :: proc(t: ^testing.T) {
	testkit.begin(t)
	for downward in ([2]bool{false, true}) {
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		ridge := ridge_drawn()
		defer elevation_release(ridge)
		map_, _ := map_over(ridge, &run_loop)
		defer map_destroy(&map_)
		settle_settings(t, &map_, Camera_Settings_Options{max_pitch = Pitch_Limit(f64(85.0))})
		map_jump_to(&map_, &Camera_Options{center = terrain_camera_start(), zoom = 12.0, pitch = 85.0})
		horizon_y := 256.0 - view_mercator_horizon(&map_.transform.state.view)
		pointer := [2]f64{256.0, horizon_y - 40.0 if downward else horizon_y + 40.0}
		offset := [2]f64{0.0, 4.0 if downward else -4.0}
		prev_dist: Maybe(f64)
		for step in 0 ..< 20 {
			center := view_center(&map_.transform.state.view, .Unwrapped)
			before := world(&center)
			pointer += offset
			apply(t, &map_, drag(phase(step), offset, pointer))
			center = view_center(&map_.transform.state.view, .Unwrapped)
			after := world(&center)
			moved_px := linalg.length(after - before) / PIXEL
			testing.expectf(
				t,
				moved_px > 0.0 && moved_px <= 12.05,
				"downward=%v, step %v: moved %v px for 4 px drag",
				downward,
				step,
				moved_px,
			)
			if prev, ok := prev_dist.?; ok {
				testing.expectf(
					t,
					abs(moved_px - prev) < 1.0,
					"downward=%v, step %v: speed jumped from %v to %v px",
					downward,
					step,
					prev,
					moved_px,
				)
			}
			prev_dist = moved_px
		}
	}
}

// A drag on the globe in ten steps over a plateau 2000 m high below the
// center, with the bearing held and free, keeps the ground it grabbed
// under the pointer at every step, where a drag solved on the sea-level
// sphere carries the plateau farther than the pointer.
@(test)
map__tests__terrain_gestures__a_drag_on_the_globe_holds_the_grabbed_plateau :: proc(t: ^testing.T) {
	testkit.begin(t)
	for free_bearing in ([2]bool{false, true}) {
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		style, _ := strings.replace_all(
			STYLE,
			`"layers": []`,
			`"layers": [], "projection": {"type": "vertical-perspective"}`,
			context.temp_allocator,
		)
		map_ := pitchable(style, &run_loop)
		defer map_destroy(&map_)
		start := terrain_camera_start()
		map_jump_to(&map_, &Camera_Options{center = start, zoom = 14.0, pitch = 40.0})
		plateau := plateau_create(world(&start).y + 300.0 / meters(), 2000.0)
		defer elevation_release(plateau)
		report(&map_, ground_event(plateau))
		map_set_globe_pan_mode(&map_, .Trackball if free_bearing else .Turntable)
		testing.expect(t, view_is_globe(&map_.transform.state.view))

		pointer := [2]f64{200.0, 460.0}
		grabbed := grab(&map_.transform.state.view, plateau, pointer)
		testing.expectf(t, grabbed.height == 2000.0, "the pointer grabs the plateau, at %v m", grabbed.height)
		offset := [2]f64{8.0, -6.0}
		for step in 0 ..< 10 {
			pointer += offset
			apply(t, &map_, drag(phase(step), offset, pointer))
			error := linalg.distance(drawn(&map_.transform.state.view, &grabbed), pointer)
			testing.expectf(
				t,
				error < 0.01,
				"free bearing %v, step %v: the plateau is %v px off",
				free_bearing,
				step,
				error,
			)
		}
		altitude := view_center_altitude(&map_.transform.state.view)
		testing.expectf(t, altitude == 0.0, "nothing lifts the camera, at %v m", altitude)
	}
}

// How far the eye, or a point of the near plane, of `view` is below
// `ground`, in meters: zero or less while they are clear.
@(private = "file", require_results)
under_ground :: proc(view: ^View, ground: ^Elevation) -> f64 {
	below :: proc(ground: ^Elevation, point: [3]f64) -> f64 {
		surface, ok := elevation_surface_at(ground, point.xy)
		fmt.assertf(ok, "ground at %v", point)
		return surface - point.z
	}
	under := support.max_num(math.NEG_INF_F64, below(ground, view_eye_position(view)))
	for point in view_near_plane_points(view) {
		under = support.max_num(under, below(ground, point))
	}
	return under
}

// A drag at zoom 15 and pitch 60, the pointer low on the screen, that
// carries the camera north over a hill 3000 m high, which rises above the
// eye: the gesture keeps the pitch and the zoom its fingers set, and the
// eye and the near plane above the ground at every step, lifted no faster
// than the 45-degree hill rises under them, and lowers to the altitude the
// gesture holds once the hill is past. Each step that doesn't lift holds
// the ground the pointer grabbed under it, unless that ground stands in
// the top tenth of the way up from the center to the eye, so near that
// holding it would stall the drag: then the map moves on all the same.
@(test)
map__tests__terrain_gestures__a_drag_over_a_hill_lifts_the_eye_over_it_and_lowers_past_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_, _ := map_over(nil, &run_loop)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{zoom = 15.0, pitch = 60.0})
	hill := hill_create(8000.0)
	defer elevation_release(hill)
	report(&map_, ground_event(hill))
	testing.expectf(t, view_eye_position(&map_.transform.state.view).z < 3000.0, "the hill rises above the eye")

	start := terrain_camera_start()
	pointer := [2]f64{256.0, 450.0}
	offset := [2]f64{0.0, 12.0}
	highest, slowest, steps := 0.0, math.INF_F64, 0
	passed := false
	for !passed {
		before := view_clone(&map_.transform.state.view)
		defer view_destroy(&before)
		grabbed := grab(&before, hill, pointer - offset)
		apply(t, &map_, drag(phase(steps), offset, pointer))
		view := &map_.transform.state.view
		testkit.expect_abs_diff_eq(t, 60.0, math.to_degrees(view_pitch(view)), epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, 15.0, view_zoom(view), epsilon = 1e-9)
		under := under_ground(view, hill)
		testing.expectf(t, under <= 1e-6, "step %v: the eye or the near plane is %v m under the ground", steps, under)
		altitude, eye := view_center_altitude(view), view_eye_position(view)
		rose := abs(altitude - view_center_altitude(&before))
		eye_moved := linalg.length(eye.xy - view_eye_position(&before).xy) * meters()
		testing.expectf(
			t,
			rose <= eye_moved + 0.01,
			"step %v: lifted %v m as the eye moved %v m",
			steps,
			rose,
			eye_moved,
		)
		held := view_center_altitude(&before)
		near_eye := grabbed.height - held >= 0.9 * (view_eye_position(&before).z - held)
		slipped := linalg.distance(drawn(view, &grabbed), pointer)
		if rose == 0.0 && !near_eye {
			testing.expectf(t, slipped < 0.01, "step %v: the grabbed ground is %v px from the pointer", steps, slipped)
		}
		center, center_before := view_center(view, .Unwrapped), view_center(&before, .Unwrapped)
		moved := linalg.length(world(&center) - world(&center_before))
		slowest = support.min_num(slowest, moved * meters())
		highest = support.max_num(highest, altitude)
		passed = world(&center).y < world(&start).y - 16000.0 / meters()
		steps += 1
		if !testing.expectf(t, steps < 5000, "the drag didn't pass the hill") {
			return
		}
	}
	testing.expectf(t, highest > 500.0, "the hill lifted the camera %v m", highest)
	testing.expectf(t, slowest > 2.0, "a step moved the map only %v m", slowest)
	altitude := view_center_altitude(&map_.transform.state.view)
	testing.expectf(t, altitude == 0.0, "the lift lowers past the hill, to %v m", altitude)
	gesture, _ := in_progress(&map_)
	testing.expect(t, gesture)
}

// Ground that loads under a gesture held still, above its eye, lifts the
// camera just over it in the update that brings it, with the center
// clamped or not.
@(test)
map__tests__terrain_gestures__ground_that_loads_under_a_held_gesture_lifts_the_eye_over_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	for clamped in ([2]bool{true, false}) {
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		sea := flat(0.0, 0.0)
		defer elevation_release(sea)
		map_, _ := map_over(sea, &run_loop)
		defer map_destroy(&map_)
		map_set_center_clamped_to_ground(&map_, clamped)
		map_jump_to(&map_, &Camera_Options{zoom = 16.0, pitch = 60.0})
		apply(t, &map_, drag(.Begin, {0.0, 1.0}, nil))
		held := transform_state_camera_options(&map_.transform.state)
		high := flat(3000.0, 3000.0)
		defer elevation_release(high)
		report(&map_, ground_event(high))
		under := under_ground(&map_.transform.state.view, high)
		testing.expectf(t, under >= -1e-6 && under <= 1e-6, "clamped %v: %v m under the ground", clamped, under)
		lifted := transform_state_camera_options(&map_.transform.state)
		testing.expect_value(t, lifted.center, held.center)
		testing.expect_value(t, lifted.zoom, held.zoom)
		testing.expect_value(t, lifted.pitch, held.pitch)
	}
}

// The ground under three points of the screen: the center, and points left
// and right of it.
@(private = "file", require_results)
picture_points :: proc(view: ^View, ground: ^Elevation) -> [3]Ground_Hit {
	return {grab(view, ground, {256.0, 256.0}), grab(view, ground, {100.0, 200.0}), grab(view, ground, {412.0, 200.0})}
}

// Where `view` draws each of `picture_points`' hits.
@(private = "file", require_results)
drawn_points :: proc(view: ^View, points: ^[3]Ground_Hit) -> [3][2]f64 {
	return {drawn(view, &points[0]), drawn(view, &points[1]), drawn(view, &points[2])}
}

// Checks that the map's eye stands within a meter of `eye`, a few
// hundredths of a pixel at zoom 12, that the ground at `points` draws
// within 0.05 px of where it did, at `pixels`,
// that the center stands on the ground, and that the camera is at rest:
// the next update moves it no more, and reports no change.
@(private = "file")
assert_came_to_rest :: proc(
	t: ^testing.T,
	self: ^Map,
	ground: ^Elevation,
	eye: [3]f64,
	points: []Ground_Hit,
	pixels: [][2]f64,
	loc := #caller_location,
) {
	view := view_clone(&self.transform.state.view)
	defer view_destroy(&view)
	offset := view_eye_position(&view) - eye
	moved := linalg.length([3]f64{offset.x * meters(), offset.y * meters(), offset.z})
	testing.expectf(t, moved < 1.0, "the eye moved %v m", moved, loc = loc)
	for &point, i in points {
		now := drawn(&view, &point)
		testing.expectf(
			t,
			linalg.distance(now, pixels[i]) < 0.05,
			"the ground at %v moved to %v",
			pixels[i],
			now,
			loc = loc,
		)
	}
	center := view_center(&view, .Wrapped)
	ground_height, over_ground := elevation_at(ground, center)
	testing.expectf(
		t,
		over_ground && ground_height == view_center_altitude(&view),
		"the center stands on the ground",
		loc = loc,
	)
	map_trigger_repaint(self)
	testing.expectf(t, view_equal(&view, &self.transform.state.view), "the next update moves the camera", loc = loc)
	expect_camera_events(t, self, {}, "at rest", loc)
}

// Whether it is a `Map_Event_Camera_Did_Change`, and its source.
@(private = "file")
Camera_Events_Result :: struct {
	did_change: bool,
	source:     Camera_Change_Source,
}

// The camera events since the last drain, as (whether it is a
// `Map_Event_Camera_Did_Change`, its source). The list is in temp memory.
@(private = "file")
camera_events :: proc(self: ^Map) -> []Camera_Events_Result {
	changes := make([dynamic]Camera_Events_Result, context.temp_allocator)
	events := map_drain_events(self)
	defer delete(events, context.allocator)
	for &event in events {
		#partial switch change in event {
		case Map_Event_Camera_Will_Change:
			append(&changes, Camera_Events_Result{false, change.source})
		case Map_Event_Camera_Did_Change:
			append(&changes, Camera_Events_Result{true, change.source})
		}
		map_event_destroy(&event)
	}
	return changes[:]
}

@(private = "file")
expect_camera_events :: proc(
	t: ^testing.T,
	self: ^Map,
	expected: []Camera_Events_Result,
	what: string,
	loc := #caller_location,
) {
	events := camera_events(self)
	testing.expectf(
		t,
		slice.equal(events, expected),
		"%s: expected the camera events %v, got %v",
		what,
		expected,
		events,
		loc = loc,
	)
}

// A gesture's step that pans by `offset` or zooms by `scale` around a
// point.
@(private = "file", require_results)
step :: proc(phase: Gesture_Phase, offset: Maybe([2]f64), scale: Maybe(f64)) -> Camera_Delta {
	delta := Camera_Delta {
		scale = scale,
		phase = phase,
	}
	if by, ok := offset.?; ok {
		delta.offset = sc(by[0], by[1])
	}
	if scale != nil {
		delta.anchor = sc(100.0, 150.0)
	}
	return delta
}

// A gesture that held the altitude while it panned and zoomed up a slope
// ends with its center moved onto the slope along the view: neither the
// eye nor the ground on the screen moves, and the end reports the change
// before the camera is at rest.
@(test)
map__tests__terrain_gestures__a_gesture_end_comes_to_rest_without_moving_the_picture :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	ground := slope()
	defer elevation_release(ground)
	map_, _ := map_over(ground, &run_loop)
	defer map_destroy(&map_)
	apply(t, &map_, step(.Begin, [2]f64{-60.0, 40.0}, nil))
	apply(t, &map_, step(.Update, nil, 1.5))
	apply(t, &map_, step(.Update, [2]f64{-40.0, 10.0}, nil))
	held := transform_state_camera_options(&map_.transform.state)
	testing.expectf(t, held.center_altitude == 0.0, "the gesture holds the altitude: %v", held.center_altitude)
	view := &map_.transform.state.view
	eye := view_eye_position(view)
	points := picture_points(view, ground)
	pixels := drawn_points(view, &points)
	camera_events(&map_)

	apply(t, &map_, step(.End, nil, nil))
	ended := transform_state_camera_options(&map_.transform.state)
	altitude := ended.center_altitude.? or_else math.nan_f64()
	testing.expectf(t, altitude > 200.0, "the center moved onto the slope, to %v m", altitude)
	zoom, held_zoom := ended.zoom.? or_else math.nan_f64(), held.zoom.? or_else math.nan_f64()
	testing.expectf(t, zoom > held_zoom + 0.01, "the zoom follows the nearer center")
	testing.expect_value(t, ended.pitch, held.pitch)
	testing.expect_value(t, ended.bearing, held.bearing)
	expect_camera_events(t, &map_, {{false, .Gesture}, {true, .Gesture}}, "the end")
	assert_came_to_rest(t, &map_, ground, eye, points[:], pixels[:])
}

// The end of a gesture's glide, too, moves the center onto the ground
// along the view, with the eye and the picture where its last frame left
// them, before the glide's `Map_Event_Camera_Did_Change`.
@(test)
map__tests__terrain_gestures__a_glide_end_comes_to_rest_without_moving_the_picture :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	ground := slope()
	defer elevation_release(ground)
	map_, clock := map_over(ground, &run_loop)
	defer map_destroy(&map_)
	apply(t, &map_, step(.Begin, [2]f64{-60.0, 40.0}, nil))
	momentum := CAMERA_MOMENTUM_NONE
	momentum.pan = decay(1, 1000.0)
	settle_settings(t, &map_, Camera_Settings_Options{momentum = momentum})
	release := CAMERA_RELEASE_DEFAULT
	release.pan = sc(-600.0, 800.0)
	end := step(.End, nil, nil)
	end.release = release
	apply(t, &map_, end)
	gesture, transition := in_progress(&map_)
	testing.expect(t, gesture)

	// A tenth of a millisecond before the end, the glide has all but stopped.
	set_time(&map_, time.tick_add(clock, 999_900 * time.Microsecond))
	view := &map_.transform.state.view
	testing.expectf(t, view_center_altitude(view) == 0.0, "the glide holds the altitude")
	eye := view_eye_position(view)
	points := picture_points(view, ground)
	pixels := drawn_points(view, &points)
	camera_events(&map_)
	set_time(&map_, time.tick_add(clock, 1 * time.Second))
	gesture, transition = in_progress(&map_)
	testing.expect(t, !transition && !gesture)
	altitude := view_center_altitude(&map_.transform.state.view)
	testing.expectf(t, abs(altitude) > 500.0, "the center moved onto the slope, to %v m", altitude)
	expect_camera_events(t, &map_, {{true, .Momentum}}, "the glide's end")
	assert_came_to_rest(t, &map_, ground, eye, points[:], pixels[:])
}

// A momentum with nothing to move ends its gesture at once, and the end's
// move onto the ground reports its change as every camera change does:
// will change, the command's end, did change.
@(test)
map__tests__terrain_gestures__an_empty_momentum_reports_its_rest_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	transform_set_terrain(&transform, Terrain_Ground{elevation = slope(), clamped = true})
	transform_jump_to(&transform, &Camera_Options{center = terrain_camera_start(), zoom = 12.0, pitch = 40.0})
	transform_follow_terrain(&transform)
	begin := step(.Begin, [2]f64{-60.0, 40.0}, nil)
	_, err := transform_apply_camera_delta(&transform, &begin)
	testing.expect_value(t, err, Camera_Error.None)
	held := view_center_altitude(&transform.state.view)
	transform_drain_events(&transform)
	end := step(.End, nil, nil)
	end.release = CAMERA_RELEASE_DEFAULT
	_, err = transform_apply_camera_delta(&transform, &end)
	testing.expect_value(t, err, Camera_Error.None)
	testing.expect(t, !transform_is_gesture_in_progress(&transform))
	testing.expectf(t, held != view_center_altitude(&transform.state.view), "the end came to rest on the ground")
	events := make([dynamic]string, context.temp_allocator)
	for event in transform_drain_events(&transform) {
		switch change in event {
		case Transform_Event_Camera_Will_Change:
			append(&events, fmt.tprintf("will %s", camera_change_source_debug_names[change.source]))
		case Transform_Event_Camera_Is_Changing:
			append(&events, "changing")
		case Transform_Event_Camera_Did_Change:
			append(&events, fmt.tprintf("did %s", camera_change_source_debug_names[change.source]))
		case Command_End:
			append(&events, "ended")
		case Camera_Notch:
			append(&events, "notch")
		case Transform_Event_Camera_Motion_Changed:
			append(&events, "motion")
		}
	}
	testing.expectf(
		t,
		slice.equal(events[:], []string{"will Momentum", "ended", "did Momentum", "motion"}),
		"%v",
		events[:],
	)
}

// A command that takes the center from a gesture's glide, once the fingers
// are up, eases its altitude onto the ground it ends on, as any command
// does: its last frame stands on that ground, and neither the glide's end,
// the turn the glide goes on with, nor the camera at rest moves the center,
// the zoom or the altitude after it.
@(test)
map__tests__terrain_gestures__a_command_that_takes_the_center_from_a_glide_ends_on_the_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	destination := ll(20.0, 10.02)
	for turns in ([2]bool{false, true}) {
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		ground := slope()
		defer elevation_release(ground)
		map_, clock := map_over(ground, &run_loop)
		defer map_destroy(&map_)
		apply(t, &map_, step(.Begin, [2]f64{-60.0, 40.0}, nil))
		momentum := CAMERA_MOMENTUM_NONE
		momentum.pan = decay(1, 1000.0)
		if turns {
			momentum.bearing = decay(3, 30.0)
		}
		settle_settings(t, &map_, Camera_Settings_Options{momentum = momentum})
		release := CAMERA_RELEASE_DEFAULT
		release.pan = sc(-600.0, 800.0)
		release.bearing = 30.0 if turns else 0.0
		lift := step(.End, nil, nil)
		lift.release = release
		apply(t, &map_, lift)
		set_time(&map_, time.tick_add(clock, 96 * time.Millisecond))
		from := view_center_altitude(&map_.transform.state.view)
		map_update_camera(
			&map_,
			&Camera_Update {
				mode = .Ease,
				camera = {center = destination},
				animation = {duration = 1 * time.Second, easing = mln_style.DEFAULT_TRANSITION_EASE},
			},
		)
		end := elevation_at(ground, destination) or_else math.nan_f64()
		testing.expectf(t, end > from + 500.0, "%v m to %v m", from, end)
		// Every frame stands on the line from where it started to that
		// ground, at the ease's progress.
		Captures :: struct {
			t:         ^testing.T,
			from, end: f64,
		}
		captures := Captures{t, from, end}
		frames(
			&map_,
			time.tick_add(clock, 96 * time.Millisecond),
			1 * time.Second,
			proc(self: ^Map, elapsed: time.Duration, captured: ^Captures) {
				ease := mln_style.DEFAULT_TRANSITION_EASE
				k := mln_style.unit_bezier_solve(&ease, time.duration_seconds(elapsed), 0.001)
				altitude := view_center_altitude(&self.transform.state.view)
				testkit.expect_abs_diff_eq(
					captured.t,
					captured.from + (captured.end - captured.from) * k,
					altitude,
					epsilon = 1e-6,
				)
			},
			&captures,
		)
		ended := transform_state_camera_options(&map_.transform.state)
		testing.expectf(t, ended.center_altitude == end, "turns %v: the command ends on the ground", turns)
		gesture, _ := in_progress(&map_)
		testing.expectf(t, turns == gesture, "turns %v", turns)
		set_time(&map_, time.tick_add(clock, 5 * time.Second))
		map_trigger_repaint(&map_)
		gesture, _ = in_progress(&map_)
		testing.expect(t, !gesture)
		rest := transform_state_camera_options(&map_.transform.state)
		testing.expectf(
			t,
			ended.center == rest.center && ended.zoom == rest.zoom && ended.center_altitude == rest.center_altitude,
			"turns %v: at rest, %v moved to %v",
			turns,
			ended,
			rest,
		)
	}
}

// Over 3D terrain at 85° pitch, zooming around an anchor near the horizon
// stays bounded and continuous across the horizon into open sky, while a
// foreground anchor stays locked 1:1 on the drawn terrain.
@(test)
map__tests__terrain_gestures__anchored_zoom_over_terrain_at_extreme_pitch_is_bounded_near_horizon :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	ground := slope()
	defer elevation_release(ground)
	map_, _ := map_over(ground, &run_loop)
	defer map_destroy(&map_)
	settle_settings(t, &map_, Camera_Settings_Options{max_pitch = Pitch_Limit(f64(85.0))})
	start := terrain_camera_start()
	map_jump_to(&map_, &Camera_Options{center = start, zoom = 12.0, pitch = 85.0})
	map_trigger_repaint(&map_)

	// Foreground terrain anchor stays locked 1:1.
	fg := [2]f64{260.0, 440.0}
	grabbed := grab(&map_.transform.state.view, ground, fg)
	apply(t, &map_, Camera_Delta{scale = 1.5, anchor = sc(fg.x, fg.y), phase = .Begin})
	err := linalg.distance(drawn(&map_.transform.state.view, &grabbed), fg)
	testing.expectf(t, err < 0.05, "foreground terrain zoom moved %v px off", err)
	apply(t, &map_, Camera_Delta{phase = .End})

	// Reset and zoom +1 near the horizon (y just below the geometric horizon
	// on the 512x512 view, where `d = 768` and `v_horizon = 67.2 px`, so
	// `y_horizon = 188.8 px`).
	map_jump_to(&map_, &Camera_Options{center = start, zoom = 12.0, pitch = 85.0})
	view := &map_.transform.state.view
	scale0 := view_scale(view)
	before := mln_style.world_mapping_project(view_world(view), &start, scale0)
	apply(t, &map_, Camera_Delta{scale = 2.0, anchor = sc(256.0, 195.0), phase = .Begin})
	view = &map_.transform.state.view
	after_center := view_center(view, .Unwrapped)
	after := mln_style.world_mapping_project(view_world(view), &after_center, scale0)
	moved := libc.hypot(after.x - before.x, after.y - before.y)
	// Bounded by `0.5 * 1.5 * d = 576 px` instead of blowing up to thousands.
	testing.expectf(t, moved > 100.0 && moved < 580.0, "terrain horizon zoom moved %v px", moved)
}
