#+test
package mln_engine

// How commands over a clamped center come to rest on the ground under the
// center, before their last camera event, so the camera at rest moves no more:
// a command ends at the center and zoom it asked for, its altitude on the
// ground there, without a visible jump on the frame that brings it to rest, and
// a cancel moves the center onto the ground along the view, with the eye where
// it is.

import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// An ease over a second, with an easing of its own so that it doesn't fly.
@(private = "file")
EASED_ANIMATION :: Animation_Options {
	duration = 1 * time.Second,
	easing   = mln_style.DEFAULT_TRANSITION_EASE,
}

// The location `north` meters north of the start.
@(private = "file", require_results)
north_of_start :: proc(north: f64) -> mln_style.Lat_Lng {
	start := terrain_camera_start()
	place := world(&start) - {0.0, north / meters()}
	location, err := mln_style.world_mapping_lat_lng_from_world(&mln_style.mercator, &place)
	fmt.assertf(err == nil, "no location %v m north of the start", north)
	return location
}

// What a camera shows: its eye, and the ground drawn under three points of
// the screen (the center, and points left and right of it), with where
// that ground draws. Free it with `picture_destroy`.
@(private = "file")
Picture :: struct {
	eye:    [3]f64,
	ground: [dynamic]Picture_Ground, // Owned.
}

// A point of the ground, its height and where it draws.
@(private = "file")
Picture_Ground :: struct {
	ground: [2]f64,
	height: f64,
	drawn:  [2]f64,
}

// Free it with `picture_destroy`.
@(private = "file", require_results)
picture_of :: proc(view: ^View, ground: ^Elevation) -> Picture {
	points := make([dynamic]Picture_Ground, 0, 3)
	for at in ([3][2]f64{{256.0, 256.0}, {100.0, 200.0}, {412.0, 200.0}}) {
		point := sc(at[0], f64(view_size(view).height) - at[1])
		hit, ok := view_ground_at_pixel(view, &point, ground)
		fmt.assertf(ok, "ground under the point %v", point)
		append(&points, Picture_Ground{hit.world, hit.height, terrain_camera_pixel(view, hit.world, hit.height)})
	}
	return {eye = view_eye_position(view), ground = points}
}

@(private = "file")
picture_destroy :: proc(self: ^Picture) {
	delete(self.ground)
	self^ = {}
}

// Checks that `view`'s eye stands within `eye_tolerance` meters of
// this one's, that the ground draws within `tolerance` px of where it
// drew, and that the center stands on `ground`.
@(private = "file")
picture_assert_kept_by :: proc(
	t: ^testing.T,
	self: ^Picture,
	view: ^View,
	ground: ^Elevation,
	eye_tolerance: f64,
	tolerance: f64,
	what: string,
	loc := #caller_location,
) {
	moved := eye_moved(view_eye_position(view) - self.eye)
	testing.expectf(t, moved < eye_tolerance, "%s: the eye moved %v m", what, moved, loc = loc)
	for point in self.ground {
		now := terrain_camera_pixel(view, point.ground, point.height)
		testing.expectf(
			t,
			linalg.distance(now, point.drawn) < tolerance,
			"%s: the ground at %v moved to %v",
			what,
			point.drawn,
			now,
			loc = loc,
		)
	}
	center := view_center(view, .Wrapped)
	ground_height, over_ground := elevation_at(ground, center)
	testing.expectf(
		t,
		over_ground && ground_height == view_center_altitude(view),
		"%s: the center stands on the ground",
		what,
		loc = loc,
	)
}

// The length in meters of `offset`, a move of the eye in the units of
// `view_eye_position`.
@(private = "file", require_results)
eye_moved :: proc(offset: [3]f64) -> f64 {
	return linalg.length([3]f64{offset.x * meters(), offset.y * meters(), offset.z})
}

// Checks that the next update leaves the map's camera where it is.
@(private = "file")
assert_at_rest :: proc(t: ^testing.T, self: ^Map, what: string, loc := #caller_location) {
	view := view_clone(&self.transform.state.view)
	defer view_destroy(&view)
	map_trigger_repaint(self)
	testing.expectf(
		t,
		view_equal(&view, &self.transform.state.view),
		"%s: the next update moves the camera",
		what,
		loc = loc,
	)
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

@(private = "file", require_results)
transition_in_progress :: proc(self: ^Map) -> bool {
	snapshot := map_snapshot(self)
	defer map_snapshot_destroy(&snapshot)
	return snapshot.transition_in_progress
}

@(private = "file")
apply :: proc(t: ^testing.T, self: ^Map, delta: Camera_Delta, loc := #caller_location) {
	delta := delta
	_, err := map_apply_camera_delta(self, &delta)
	testing.expect_value(t, err, Camera_Error.None, loc = loc)
}

@(private = "file")
no_step :: proc(self: ^Map, elapsed: time.Duration) {}

// A command cancelled halfway up a hill, its altitude eased toward the
// ground beyond it, ends with its center moved onto the hill along the
// view: neither the eye nor the picture moves, the cancel's
// `Map_Event_Camera_Did_Change` is the last camera event, and the camera at
// rest moves no more.
@(test)
map__tests__terrain_rest__a_cancelled_command_ends_on_the_ground_with_the_eye_where_it_was :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	hill := hill_create(8000.0)
	defer elevation_release(hill)
	map_, clock := map_over(hill, &run_loop)
	defer map_destroy(&map_)
	testing.expect_value(t, view_center_altitude(&map_.transform.state.view), 0.0)
	destination := north_of_start(16000.0)
	map_update_camera(
		&map_,
		&Camera_Update{mode = .Ease, camera = {center = destination}, animation = EASED_ANIMATION},
	)
	// Cancelled once the center is a kilometer under the hill.
	Captures :: struct {
		hill:   ^Elevation,
		before: Maybe(Picture),
	}
	captures := Captures {
		hill = hill,
	}
	frames(&map_, clock, 1 * time.Second, proc(self: ^Map, elapsed: time.Duration, captured: ^Captures) {
			view := &self.transform.state.view
			height := elevation_at(captured.hill, view_center(view, .Wrapped)) or_else math.nan_f64()
			off := height - view_center_altitude(view)
			if captured.before == nil && off > 1000.0 {
				captured.before = picture_of(view, captured.hill)
				camera_events(self)
				map_cancel_transitions(self)
			}
		}, &captures)
	before, passes := captures.before.?
	defer picture_destroy(&before)
	testing.expectf(t, passes, "the ease passes over the hill")
	// A few centimeters of the eye, a thousandth of a pixel of the ground at
	// zoom 12, is what the move along the view leaves for the altitude.
	picture_assert_kept_by(t, &before, &map_.transform.state.view, hill, 0.1, 0.05, "cancelled")
	events := camera_events(&map_)
	testing.expectf(t, slice.equal(events, []Camera_Events_Result{{true, .Command}}), "%v", events)
	assert_at_rest(t, &map_, "cancelled")
	events = camera_events(&map_)
	testing.expectf(t, len(events) == 0, "%v", events)
}

// Ground about a quarter of a meter up for each meter east of the start,
// 1000 m high there. Release it with `elevation_release`.
@(private = "file", require_results)
steep :: proc() -> ^Elevation {
	start := terrain_camera_start()
	return slope_create(world(&start).x, 1000.0, 1e7)
}

// A transform 512 by 512 over `ground`, which clamps its center, at rest at
// the start at zoom 12, pitched `pitch`, its clock held. Free it with
// `transform_destroy`.
@(private = "file", require_results)
transform_over :: proc(ground: ^Elevation, pitch: f64) -> (transform: Transform, clock: time.Tick) {
	transform = sized(512, 512)
	limits := transform.state.limits
	limits.max_pitch = Pitch_Limit(f64(85.0))
	err := transform_set_limits(&transform, limits)
	fmt.assertf(err == nil, "the transform takes a pitch limit of 85 degrees")
	transform_set_terrain(&transform, Terrain_Ground{elevation = elevation_retain(ground), clamped = true})
	clock = start_clock(&transform)
	transform_jump_to(
		&transform,
		&Camera_Options{center = terrain_camera_start(), zoom = 12.0, pitch = pitch, bearing = -30.0},
	)
	transform_follow_terrain(&transform)
	return transform, clock
}

// Steps `transform`'s frames from `from` to `until`, as the map updates:
// the frame, then, while a command runs, the ground; calls `each`
// before each frame.
@(private = "file")
transform_frames :: proc {
	transform_frames_plain,
	transform_frames_data,
}

@(private = "file")
transform_frames_plain :: proc(
	transform: ^Transform,
	from, until: time.Tick,
	each: proc(transform: ^Transform, now: time.Tick),
) {
	transform_frames_data(
		transform,
		from,
		until,
		proc(transform: ^Transform, now: time.Tick, each: proc(transform: ^Transform, now: time.Tick)) {each(
				transform,
				now,
			)},
		each,
	)
}

@(private = "file")
transform_frames_data :: proc(
	transform: ^Transform,
	from, until: time.Tick,
	each: proc(transform: ^Transform, now: time.Tick, data: $D),
	data: D,
) {
	now := from
	for time.tick_diff(now, until) > 0 {
		now = time.tick_add(now, min(FRAME, time.tick_diff(now, until)))
		hold_frame(transform, now)
		each(transform, now, data)
		transform_update_transitions(transform, now)
		if transform_in_transition(transform) {
			transform_follow_terrain(transform)
		}
	}
}

@(private = "file")
hold_frame :: proc(transform: ^Transform, now: time.Tick) {
	clock := transform_frame_clock(transform)
	defer transform_frame_clock_destroy(&clock)
	transform_frame_clock_hold(&clock, now)
}

// An anchored zoom over a steady slope, under which a separate command
// changes the pitch, solves its end again in the camera the pitch leaves:
// its last frame stands on the ground at the zoom it asked for, without a
// move onto the ground to finish it.
@(test)
map__tests__terrain_rest__an_anchored_zoom_under_a_pitch_change_ends_on_the_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := steep()
	defer elevation_release(ground)
	transform, clock := transform_over(ground, 60.0)
	defer transform_destroy(&transform)
	zoom := view_zoom(&transform.state.view) + 1.0
	animation := EASED_ANIMATION
	transform_ease_to(&transform, &Camera_Options{zoom = zoom, anchor = sc(120.0, 400.0)}, &animation)
	pitched := time.tick_add(clock, 208 * time.Millisecond)
	transform_frames(
		&transform,
		clock,
		time.tick_add(clock, 1 * time.Second),
		proc(transform: ^Transform, now: time.Tick, pitched: ^time.Tick) {
			if now == pitched^ {
				shorter := EASED_ANIMATION
				shorter.duration = 500 * time.Millisecond
				transform_ease_to(transform, &Camera_Options{pitch = 70.0}, &shorter)
			}
		},
		&pitched,
	)
	testing.expect(t, !transform_in_transition(&transform))
	view := &transform.state.view
	testing.expect_value(t, support.round(math.to_degrees(view_pitch(view))), 70.0)
	testing.expectf(t, zoom == view_zoom(view), "the zoom it asked for")
	testkit.expect_abs_diff_eq(
		t,
		view_center_altitude(view),
		elevation_at(ground, view_center(view, .Wrapped)) or_else math.nan_f64(),
		epsilon = 1e-6,
	)
}

// A command whose anchor first leaves the plane it holds on at its last
// frame, as after a long frame, gives up its anchor there and still ends
// on the ground, with its events in order: its end, then its
// `Transform_Event_Camera_Did_Change`, and nothing after.
@(test)
map__tests__terrain_rest__an_anchor_dropped_on_the_last_frame_ends_on_the_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := steep()
	defer elevation_release(ground)
	transform, clock := transform_over(ground, 60.0)
	defer transform_destroy(&transform)
	horizon := view_focal_point(&transform.state.view).y - view_mercator_horizon(&transform.state.view)
	animation := EASED_ANIMATION
	transform_ease_to(&transform, &Camera_Options{pitch = 85.0, anchor = sc(330.0, horizon + 150.0)}, &animation)
	center := view_center(&transform.state.view, .Unwrapped)
	hold_frame(&transform, time.tick_add(clock, FRAME))
	transform_update_transitions(&transform, time.tick_add(clock, FRAME))
	transform_follow_terrain(&transform)
	testing.expectf(t, center != view_center(&transform.state.view, .Unwrapped), "the first frame holds the anchor")
	transform_drain_events(&transform)

	end := time.tick_add(clock, 1 * time.Second)
	hold_frame(&transform, end)
	transform_update_transitions(&transform, end)
	testing.expect(t, !transform_in_transition(&transform))
	view := view_clone(&transform.state.view)
	defer view_destroy(&view)
	testkit.expect_abs_diff_eq(
		t,
		view_center_altitude(&view),
		elevation_at(ground, view_center(&view, .Wrapped)) or_else math.nan_f64(),
		epsilon = 1e-3,
	)
	events := make([dynamic]string, context.temp_allocator)
	for event in transform_drain_events(&transform) {
		switch _ in event {
		case Transform_Event_Camera_Will_Change:
			append(&events, "will")
		case Transform_Event_Camera_Is_Changing:
			append(&events, "changing")
		case Transform_Event_Camera_Did_Change:
			append(&events, "did")
		case Command_End:
			append(&events, "ended")
		case Camera_Notch:
			append(&events, "notch")
		case Transform_Event_Camera_Motion_Changed:
			append(&events, "motion")
		}
	}
	testing.expectf(t, slice.equal(events[:], []string{"ended", "did", "motion"}), "%v", events[:])
	testing.expectf(t, !transform_follow_terrain(&transform), "at rest")
	testing.expect(t, view_equal(&view, &transform.state.view))
}

// Ground `height` meters high at the start that rises `east` meters for
// each meter east and `north` for each meter north, and is rough by up to
// `rough` meters, as a DEM's rounding leaves it.
@(private = "file")
Incline :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	height:    f64,
	east:      f64,
	north:     f64,
	rough:     f64,
}

@(private = "file", rodata)
incline_vtable := Elevation_VTable {
	at         = incline_at,
	min_at     = incline_min_at,
	surface_at = incline_surface_at,
	range      = incline_range,
}

// A new strong reference; release it with `elevation_release`.
@(private = "file", require_results)
incline_create :: proc(height, east, north, rough: f64) -> ^Elevation {
	self := support.arc_create(Incline{height = height, east = east, north = north, rough = rough})
	self.elevation = {
		owner  = &self.arc,
		vtable = &incline_vtable,
	}
	return &self.elevation
}

// Release it with `elevation_release`.
@(private = "file", require_results)
incline_steady :: proc(east, north: f64) -> ^Elevation {
	return incline_create(1000.0, east, north, 0.0)
}

@(private = "file")
incline_height :: proc(self: ^Incline, at: [2]f64) -> f64 {
	start := terrain_camera_start()
	moved := (at - world(&start)) * meters()
	noise := math.sin(at.x * 1e9 + at.y * 3e9) * 43_758.545_3
	rough := self.rough * (noise - support.trunc(noise))
	return self.height + self.east * moved.x - self.north * moved.y + rough
}

@(private = "file")
incline_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	location := location
	return incline_height(container_of(self, Incline, "elevation"), world(&location)), true
}

@(private = "file")
incline_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return container_of(self, Incline, "elevation").height, true
}

@(private = "file")
incline_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return incline_height(container_of(self, Incline, "elevation"), world), true
}

@(private = "file")
incline_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return -1e5, 1e5, true
}

// A point of the ground, and its height.
@(private = "file")
Ground_Under_Result :: struct {
	ground: [2]f64,
	height: f64,
}

// Where `ground` draws under `point` (y down) of `view`: the ground there,
// and its height.
@(private = "file", require_results)
ground_under :: proc(view: ^View, ground: ^Elevation, point: Screen_Coordinate) -> Ground_Under_Result {
	point := point
	hit, ok := view_ground_at_pixel(view, &point, ground)
	fmt.assertf(ok, "ground under the point %v", point)
	return {hit.world, hit.height}
}

// Within about a pixel: the eye can't tell a grabbed point from the
// pointer, or a picture from one a pixel off, at that distance.
@(private = "file")
ABOUT_A_PIXEL :: f64(1.0)

// Checks that the ground `held` draws within about a pixel of `point` (y
// down) on `view`.
@(private = "file")
assert_holds :: proc(
	t: ^testing.T,
	view: ^View,
	held: Ground_Under_Result,
	point: Screen_Coordinate,
	what: string,
	loc := #caller_location,
) {
	drawn := terrain_camera_pixel(view, held.ground, held.height)
	off := linalg.distance(drawn, point)
	testing.expectf(t, off < ABOUT_A_PIXEL, "%s: the ground under the anchor moved %v px", what, off, loc = loc)
}

// Checks that `view`'s center stands exactly on `ground`.
@(private = "file")
assert_on_ground :: proc(t: ^testing.T, view: ^View, ground: ^Elevation, what: string, loc := #caller_location) {
	at, over_ground := elevation_at(ground, view_center(view, .Wrapped))
	testing.expectf(
		t,
		over_ground && at == view_center_altitude(view),
		"%s: the center stands on the ground, at %v, not %v",
		what,
		at,
		view_center_altitude(view),
		loc = loc,
	)
}

// Starts `camera` as a command of `mode` over a second.
@(private = "file")
run :: proc(self: ^Map, mode: Camera_Update_Mode, camera: Camera_Options, animation: Animation_Options) {
	map_update_camera(self, &Camera_Update{mode = mode, camera = camera, animation = animation})
}

// Every kind of command of the center or the zoom over terrain, alone or
// beside another command that changes the pitch or the bearing, ends at
// the center and zoom it asked for, its altitude on the ground there, and
// the next update moves nothing: a host that asked for zoom 13 reads 13.
// An anchored command ends with the ground it grabbed under its anchor.
@(test)
map__tests__terrain_rest__a_command_ends_at_the_center_and_zoom_it_asked_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	destination := ll(20.02, 10.05)
	anchor := sc(120.0, 400.0)
	to := Camera_Options {
		center = destination,
		zoom   = 13.0,
	}
	around := Camera_Options {
		zoom   = 13.0,
		anchor = anchor,
	}
	turned := around
	turned.bearing = 20.0
	Command_Case :: struct {
		name:   string,
		mode:   Camera_Update_Mode,
		camera: Camera_Options,
	}
	commands := [5]Command_Case {
		{"an ease", .Ease, to},
		{"a flight", .Fly, to},
		{"a jump", .Jump, to},
		{"an anchored ease", .Ease, turned},
		{"an anchored zoom", .Ease, around},
	}
	// Beside it: nothing, the pitch over the same second, or the bearing
	// from 208 ms to 708 ms.
	Other :: struct {
		camera: Camera_Options,
		delay:  time.Duration,
	}
	Beside :: struct {
		name:  string,
		other: Maybe(Other),
	}
	besides := [3]Beside {
		{"alone", nil},
		{"beside a pitch", Other{{pitch = 55.0}, 0}},
		{"beside a turn", Other{{bearing = -25.0}, 208 * time.Millisecond}},
	}
	other_animation :: proc(delay: time.Duration) -> Animation_Options {
		animation := EASED_ANIMATION
		animation.duration = 1000 * time.Millisecond if delay == 0 else 500 * time.Millisecond
		return animation
	}
	for c in commands {
		for beside in besides {
			other, has_other := beside.other.?
			if c.camera.bearing != nil && has_other && other.camera.bearing != nil {
				continue
			}
			what := fmt.tprintf("%s %s", c.name, beside.name)
			run_loop := queue_make(struct {})
			defer queue_destroy(&run_loop)
			ground := incline_steady(0.25, 0.1)
			defer elevation_release(ground)
			map_, clock := map_over(ground, &run_loop)
			defer map_destroy(&map_)
			grabbed := ground_under(&map_.transform.state.view, ground, anchor)
			if has_other && other.delay == 0 {
				run(&map_, .Ease, other.camera, other_animation(0))
			}
			run(&map_, c.mode, c.camera, EASED_ANIMATION)
			later := beside
			frames(&map_, clock, 1 * time.Second, proc(self: ^Map, elapsed: time.Duration, later: ^Beside) {
					other, has_other := later.other.?
					if has_other && other.delay != 0 && elapsed == other.delay {
						run(self, .Ease, other.camera, other_animation(other.delay))
					}
				}, &later)
			testing.expectf(t, !transition_in_progress(&map_), "%s", what)
			view := view_clone(&map_.transform.state.view)
			defer view_destroy(&view)
			testing.expectf(t, view_zoom(&view) == 13.0, "%s: the zoom it asked for", what)
			if c.camera.anchor != nil {
				assert_holds(t, &view, grabbed, anchor, what)
			} else {
				center := view_center(&view, .Wrapped)
				testkit.expect_abs_diff_eq(t, center.lat, destination.lat, epsilon = 1e-9)
				testkit.expect_abs_diff_eq(t, center.lon, destination.lon, epsilon = 1e-9)
			}
			assert_on_ground(t, &view, ground, what)
			assert_at_rest(t, &map_, what)
		}
	}
}

// An anchored zoom over a slope that a DEM's rounding leaves rough by a
// fraction of a millimeter ends at the zoom it asked for, with the ground
// it grabbed under its anchor and its center on the ground.
@(test)
map__tests__terrain_rest__an_anchored_zoom_on_rough_ground_ends_where_it_asked :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := incline_create(1000.0, 0.25, 0.1, 5e-5)
	defer elevation_release(ground)
	anchors := [5]Screen_Coordinate{{120.0, 400.0}, {400.0, 300.0}, {60.0, 480.0}, {256.0, 450.0}, {450.0, 200.0}}
	for anchor in anchors {
		what := fmt.tprintf("around %v", anchor)
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		map_, clock := map_over(ground, &run_loop)
		defer map_destroy(&map_)
		grabbed := ground_under(&map_.transform.state.view, ground, anchor)
		run(&map_, .Ease, Camera_Options{zoom = 13.0, anchor = anchor}, EASED_ANIMATION)
		frames(&map_, clock, 1 * time.Second, no_step)
		view := view_clone(&map_.transform.state.view)
		defer view_destroy(&view)
		testing.expectf(t, view_zoom(&view) == 13.0, "%s: the zoom it asked for", what)
		assert_holds(t, &view, grabbed, anchor, what)
		assert_on_ground(t, &view, ground, what)
		assert_at_rest(t, &map_, what)
	}
}

// An anchored zoom with a pitch change that ends with it estimates its end
// in the camera of each frame, the pitch that frame reaches included: it
// ends at the zoom it asked for, with the ground it grabbed under its
// anchor and its center on the ground.
@(test)
map__tests__terrain_rest__an_anchored_zoom_ending_with_a_pitch_change_ends_where_it_asked :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := steep()
	defer elevation_release(ground)
	transform, clock := transform_over(ground, 60.0)
	defer transform_destroy(&transform)
	anchor := sc(120.0, 400.0)
	grabbed := ground_under(&transform.state.view, ground, anchor)
	animation := EASED_ANIMATION
	transform_ease_to(&transform, &Camera_Options{pitch = 70.0}, &animation)
	transform_ease_to(&transform, &Camera_Options{zoom = 13.0, anchor = anchor}, &animation)
	transform_frames(
		&transform,
		clock,
		time.tick_add(clock, 1 * time.Second),
		proc(transform: ^Transform, now: time.Tick) {},
	)
	testing.expect(t, !transform_in_transition(&transform))
	view := view_clone(&transform.state.view)
	defer view_destroy(&view)
	testing.expectf(t, view_zoom(&view) == 13.0, "the zoom it asked for")
	testing.expect_value(t, support.round(math.to_degrees(view_pitch(&view))), 70.0)
	assert_holds(t, &view, grabbed, anchor, "at the end")
	assert_on_ground(t, &view, ground, "at the end")
	testing.expectf(t, !transform_follow_terrain(&transform), "at rest")
}

// Ground that falls 4,000 m to the north across 5 km of the start, from
// 3,000 m to -1,000 m, at 39 degrees at the start: 1000 - 2000 tanh(meters
// north / 2500).
@(private = "file")
Escarpment :: struct {
	using arc: support.Arc,
	elevation: Elevation,
}

@(private = "file", rodata)
escarpment_vtable := Elevation_VTable {
	at         = escarpment_at,
	min_at     = escarpment_min_at,
	surface_at = escarpment_surface_at,
	range      = escarpment_range,
}

@(private = "file")
escarpment_height :: proc(at: [2]f64) -> f64 {
	start := terrain_camera_start()
	north := (world(&start).y - at.y) * meters()
	return 1000.0 - 2000.0 * libc.tanh(north / 2500.0)
}

@(private = "file")
escarpment_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	location := location
	return escarpment_height(world(&location)), true
}

@(private = "file")
escarpment_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return -1000.0, true
}

@(private = "file")
escarpment_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return escarpment_height(world), true
}

@(private = "file")
escarpment_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return -1000.0, 3000.0, true
}

// The largest move, in pixels, from `before` to `after` of the ground
// drawn under a grid of points across `before`.
@(private, require_results)
picture_moved :: proc(before, after: ^View, ground: ^Elevation) -> f64 {
	size := view_size(before)
	moved := 0.0
	for x := u32(0); x <= size.width; x += 32 {
		for y := u32(0); y <= size.height; y += 32 {
			point := sc(f64(x), f64(y))
			if hit, ok := view_ground_at_pixel(before, &point, ground); ok {
				from := terrain_camera_pixel(before, hit.world, hit.height)
				to := terrain_camera_pixel(after, hit.world, hit.height)
				moved = support.max_num(moved, linalg.distance(from, to))
			}
		}
	}
	return moved
}

// A second's ease from zoom 12 to 13 around a point up an escarpment,
// pitched 50 degrees, holds the ground it grabbed under its anchor within
// about a pixel on every frame and ends at zoom 13, on the ground: the
// frame that brings it to rest moves no ground on screen by more than
// about a pixel, and the eye by less than a meter. Where the ground is
// steep along the anchor's line of sight, a meter of altitude moves the
// end of such a zoom far across the slope, and an end taken up in altitude
// alone on its last frame moved the ground on screen 108 px.
@(test)
map__tests__terrain_rest__an_anchored_zoom_up_an_escarpment_comes_to_rest_without_a_jump :: proc(t: ^testing.T) {
	testkit.begin(t)
	escarpment := support.arc_create(Escarpment{})
	defer support.arc_release(escarpment)
	escarpment.elevation = {
		owner  = &escarpment.arc,
		vtable = &escarpment_vtable,
	}
	ground := &escarpment.elevation
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_terrain(&transform, Terrain_Ground{elevation = elevation_retain(ground), clamped = true})
	clock := start_clock(&transform)
	transform_jump_to(&transform, &Camera_Options{center = terrain_camera_start(), zoom = 12.0, pitch = 50.0})
	transform_follow_terrain(&transform)
	anchor := sc(450.0, 200.0)
	grabbed := ground_under(&transform.state.view, ground, anchor)
	animation := EASED_ANIMATION
	transform_ease_to(&transform, &Camera_Options{zoom = 13.0, anchor = anchor}, &animation)
	Captures :: struct {
		t:                 ^testing.T,
		grabbed:           Ground_Under_Result,
		anchor:            Screen_Coordinate,
		last, before_rest: View, // Owned.
	}
	captures := Captures {
		t           = t,
		grabbed     = grabbed,
		anchor      = anchor,
		last        = view_clone(&transform.state.view),
		before_rest = view_clone(&transform.state.view),
	}
	defer {
		view_destroy(&captures.last)
		view_destroy(&captures.before_rest)
	}
	transform_frames(
		&transform,
		clock,
		time.tick_add(clock, 1 * time.Second),
		proc(transform: ^Transform, now: time.Tick, captured: ^Captures) {
			view_destroy(&captured.before_rest)
			captured.before_rest = captured.last
			captured.last = view_clone(&transform.state.view)
			assert_holds(captured.t, &captured.last, captured.grabbed, captured.anchor, "a frame")
		},
		&captures,
	)
	testing.expect(t, !transform_in_transition(&transform))
	rest := view_clone(&transform.state.view)
	defer view_destroy(&rest)
	testing.expectf(t, view_zoom(&rest) == 13.0, "the zoom it asked for")
	assert_holds(t, &rest, grabbed, anchor, "at rest")
	assert_on_ground(t, &rest, ground, "at rest")
	moved := picture_moved(&captures.last, &rest, ground)
	testing.expectf(t, moved < ABOUT_A_PIXEL, "the frame that brings the camera to rest moves the ground %v px", moved)
	eye := eye_moved(view_eye_position(&rest) - view_eye_position(&captures.last))
	// A meter is a fraction of a pixel of the ground at zoom 13, 9 m a pixel.
	testing.expectf(t, eye < 1.0, "the eye moved %v m", eye)
	testing.expectf(
		t,
		picture_moved(&captures.before_rest, &captures.last, ground) > moved,
		"the motion slows to its rest",
	)
}

// A pitch-only ease during which the ground under the center lands
// thousands of meters above the altitude the camera holds eases onto it
// by its end, as it ends at the pitch it asked for: no frame climbs more
// than its share of the rest of the way, and the camera at rest moves no
// more.
@(test)
map__tests__terrain_rest__a_pitch_ease_under_which_the_ground_lands_eases_onto_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_, clock := map_over(nil, &run_loop)
	defer map_destroy(&map_)
	ground := flat(2000.0, 2000.0)
	defer elevation_release(ground)
	run(&map_, .Ease, Camera_Options{pitch = 60.0}, EASED_ANIMATION)
	Captures :: struct {
		ground:        ^Elevation,
		last, largest: f64,
	}
	captures := Captures {
		ground = ground,
		last   = view_center_altitude(&map_.transform.state.view),
	}
	frames(&map_, clock, 1 * time.Second, proc(self: ^Map, elapsed: time.Duration, captured: ^Captures) {
			if elapsed == 496 * time.Millisecond {
				report(self, ground_event(captured.ground))
			}
			altitude := view_center_altitude(&self.transform.state.view)
			captured.largest = support.max_num(captured.largest, altitude - captured.last)
			captured.last = altitude
		}, &captures)
	testing.expect(t, !transition_in_progress(&map_))
	view := view_clone(&map_.transform.state.view)
	defer view_destroy(&view)
	testing.expect_value(t, support.round(math.to_degrees(view_pitch(&view))), 60.0)
	testing.expect_value(t, view_zoom(&view), 12.0)
	assert_on_ground(t, &view, ground, "at rest")
	// 2000 m over the ease's last 31 frames, with its steepest frames above
	// the mean.
	testing.expectf(t, captures.largest < 200.0, "%v m in one frame", captures.largest)
	assert_at_rest(t, &map_, "at rest")
}

// A transform under `Constrain_Mode.Screen`, 512 by 512, over ground
// that rises to the north, whose bounds end 3 km north of the start: at
// rest at the start at zoom 13, pitched 50 degrees. Free it with
// `transform_destroy`.
@(private = "file", require_results)
transform_under_screen_bounds :: proc(ground: ^Elevation) -> Transform {
	transform := transform_make(.Screen)
	err := transform_resize(&transform, {512, 512})
	fmt.assertf(err == nil, "512 by 512 is a size")
	start := terrain_camera_start()
	latitude, longitude := start.lat, start.lon
	north := north_of_start(3000.0)
	limits := transform.state.limits
	limits.bounds = mln_style.lat_lng_bounds_hull(ll(latitude - 1.0, longitude - 1.0), ll(north.lat, longitude + 1.0))
	err = transform_set_limits(&transform, limits)
	fmt.assertf(err == nil, "the transform takes the bounds")
	transform_set_terrain(&transform, Terrain_Ground{elevation = elevation_retain(ground), clamped = true})
	start_clock(&transform)
	transform_jump_to(&transform, &Camera_Options{center = start, zoom = 13.0, pitch = 50.0})
	transform_follow_terrain(&transform)
	return transform
}

// Checks that `transform`'s bounds take its camera as it is, but for the
// rounding of the center's round trip through the projection.
@(private = "file")
assert_within_screen_bounds :: proc(t: ^testing.T, transform: ^Transform, what: string, loc := #caller_location) {
	view := &transform.state.view
	center := view_center(view, .Unwrapped)
	camera := Camera_Options {
		center = center,
	}
	_, planned := transform_state_plan_position(&transform.state, &camera, AXIS_REGIMES_RESTING)
	zoom := f64(planned)
	constrained, has_center := camera.center.?
	testing.expect(t, has_center, loc = loc)
	moved := libc.hypot(constrained.lat - center.lat, constrained.lon - center.lon)
	testing.expectf(
		t,
		moved < 1e-12 && zoom == view_zoom(view),
		"%s: the bounds move the camera to %v at %v",
		what,
		constrained,
		zoom,
		loc = loc,
	)
}

// A zoom-only jump that the bounds under `Constrain_Mode.Screen` move
// south of its center ends there, at the zoom it asked for, its altitude
// on the ground, within the bounds.
@(test)
map__tests__terrain_rest__a_jump_that_screen_bounds_move_ends_within_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := incline_steady(0.0, 0.25)
	defer elevation_release(ground)
	transform := transform_under_screen_bounds(ground)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 12.0})
	view := &transform.state.view
	testing.expect_value(t, view_zoom(view), 12.0)
	testing.expectf(
		t,
		view_center(view, .Wrapped).lat < terrain_camera_start().lat,
		"the bounds move the center south",
	)
	assert_on_ground(t, view, ground, "the jump")
	assert_within_screen_bounds(t, &transform, "the jump")
	testing.expectf(t, !transform_follow_terrain(&transform), "at rest")
}

// A gesture that ends over ground lower than the altitude it held, at the
// bounds' north edge under `Constrain_Mode.Screen`, where moving the
// center along the view onto the ground would take the view past the
// bounds, ends with its center where it was, on the ground there.
@(test)
map__tests__terrain_rest__a_gesture_end_that_screen_bounds_refuse_stands_the_center_on_the_ground :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	ground := incline_steady(0.0, 0.25)
	defer elevation_release(ground)
	transform := transform_under_screen_bounds(ground)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{zoom = 12.0})
	center := view_center(&transform.state.view, .Unwrapped)
	begin := step(.Begin, nil, nil)
	_, err := transform_apply_camera_delta(&transform, &begin)
	testing.expect_value(t, err, Camera_Error.None)
	lower := incline_create(500.0, 0.0, 0.25, 0.0)
	defer elevation_release(lower)
	transform_set_terrain(&transform, Terrain_Ground{elevation = elevation_retain(lower), clamped = true})
	transform_follow_terrain(&transform)
	under := elevation_at(lower, center) or_else math.nan_f64()
	testing.expectf(t, view_center_altitude(&transform.state.view) > under + 400.0, "the gesture holds")
	end := step(.End, nil, nil)
	_, err = transform_apply_camera_delta(&transform, &end)
	testing.expect_value(t, err, Camera_Error.None)
	view := &transform.state.view
	testing.expect_value(t, view_center(view, .Unwrapped), center)
	testing.expect_value(t, view_zoom(view), 12.0)
	assert_on_ground(t, view, lower, "the gesture's end")
	assert_within_screen_bounds(t, &transform, "the gesture's end")
}

// A gesture's step: a pan by `offset`, or a turn by `bearing`.
@(private = "file", require_results)
step :: proc(phase: Gesture_Phase, offset: Maybe([2]f64), bearing: Maybe(f64)) -> Camera_Delta {
	delta := Camera_Delta {
		bearing = bearing,
		phase   = phase,
	}
	if by, ok := offset.?; ok {
		delta.offset = sc(by[0], by[1])
	}
	return delta
}

// Fingers that go down again while a command eases the center it took from
// a gesture's glide hold the altitude where it was while they are down.
// Lifted before the command ends, the command eases the altitude again and
// ends at its center, on the ground; lifted after, the motion ends on the
// ground with the eye where its last frame put it. Either way the frame
// that brings the camera to rest doesn't move it, and it moves no more.
@(test)
map__tests__terrain_rest__a_second_gesture_during_a_command_holds_the_altitude_while_its_fingers_are_down :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	destination := ll(20.0, 10.02)
	// Ground at sea level under the start that rises half a meter for each
	// meter east.
	start := terrain_camera_start()
	ground := slope_create(world(&start).x, 0.0, 2e7)
	defer elevation_release(ground)
	for lifted in ([2]time.Duration{608 * time.Millisecond, 1500 * time.Millisecond}) {
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		map_, clock := map_over(ground, &run_loop)
		defer map_destroy(&map_)
		apply(t, &map_, step(.Begin, [2]f64{-60.0, 40.0}, nil))
		momentum := CAMERA_MOMENTUM_NONE
		momentum.pan = decay(1, 1000.0)
		testing.expect(t, map_set_camera_settings(&map_, &Camera_Settings_Options{momentum = momentum}) == nil)
		release := CAMERA_RELEASE_DEFAULT
		release.pan = sc(-600.0, 800.0)
		lift := step(.End, nil, nil)
		lift.release = release
		apply(t, &map_, lift)
		started := time.tick_add(clock, 96 * time.Millisecond)
		set_time(&map_, started)
		map_update_camera(
			&map_,
			&Camera_Update{mode = .Ease, camera = {center = destination}, animation = EASED_ANIMATION},
		)
		Captures :: struct {
			t:      ^testing.T,
			lifted: time.Duration,
			held:   Maybe(f64),
		}
		captures := Captures {
			t      = t,
			lifted = lifted,
		}
		last := 999 * time.Millisecond
		frames(&map_, started, last, proc(self: ^Map, elapsed: time.Duration, captures: ^Captures) {
				DOWN :: 304 * time.Millisecond
				captured := captures
				altitude := view_center_altitude(&self.transform.state.view)
				if elapsed == DOWN {
					apply(captured.t, self, step(.Update, nil, 10.0))
					captured.held = view_center_altitude(&self.transform.state.view)
				} else if held, ok := captured.held.?; ok && elapsed <= captured.lifted {
					testing.expectf(
						captured.t,
						held == altitude,
						"lifted at %v: the altitude at %v",
						captured.lifted,
						elapsed,
					)
				}
				if elapsed == captured.lifted {
					apply(captured.t, self, step(.End, nil, nil))
				}
			}, &captures)
		held, was_held := captures.held.?
		testing.expect(t, was_held)
		end := elevation_at(ground, destination) or_else math.nan_f64()
		testing.expectf(t, end - held > 100.0, "lifted at %v: held %v m, under the ground at %v m", lifted, held, end)

		// The command's last millisecond.
		before := picture_of(&map_.transform.state.view, ground)
		defer picture_destroy(&before)
		set_time(&map_, time.tick_add(started, 1 * time.Second))
		testing.expect(t, !transition_in_progress(&map_))
		view := &map_.transform.state.view
		if lifted < 1 * time.Second {
			picture_assert_kept_by(t, &before, view, ground, 0.05, 0.05, "the command's end")
			center := view_center(view, .Wrapped)
			testkit.expect_abs_diff_eq(t, center.lon, destination.lon, epsilon = 1e-9)
			testkit.expect_abs_diff_eq(t, center.lat, destination.lat, epsilon = 1e-9)
		} else {
			testing.expectf(t, held == view_center_altitude(view), "the fingers are down")
			set_time(&map_, time.tick_add(started, lifted))
			apply(t, &map_, step(.End, nil, nil))
			// As for a cancel, a few centimeters of the eye are what the move
			// along the view leaves for the altitude.
			view = &map_.transform.state.view
			picture_assert_kept_by(t, &before, view, ground, 0.1, 0.05, "the gesture's end")
		}
		snapshot := map_snapshot(&map_)
		defer map_snapshot_destroy(&snapshot)
		testing.expect(t, !snapshot.gesture_in_progress)
		assert_at_rest(t, &map_, fmt.tprintf("lifted at %v", lifted))
	}
}

// Before any ground is drawn, a clamped center stays at the altitude it
// has, through a jump and an anchored ease given other altitudes, which
// the clamp decides; terrain that goes partway then takes it to sea level,
// as once it had drawn ground.
@(test)
map__tests__terrain_rest__terrain_that_goes_before_any_ground_takes_a_clamped_center_to_sea_level :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	clock := start_clock(&transform)
	camera := Camera_Options {
		center          = terrain_camera_start(),
		zoom            = 12.0,
		pitch           = 50.0,
		center_altitude = 1000.0,
	}
	transform_jump_to(&transform, &camera)
	transform_set_terrain(&transform, Terrain_Ground{elevation = nil, clamped = true})
	camera.center_altitude = 2000.0
	transform_jump_to(&transform, &camera)
	transform_follow_terrain(&transform)
	testing.expectf(t, view_center_altitude(&transform.state.view) == 1000.0, "the ground is loading")
	animation := EASED_ANIMATION
	transform_ease_to(
		&transform,
		&Camera_Options{zoom = 13.0, center_altitude = 2000.0, anchor = sc(120.0, 400.0)},
		&animation,
	)
	Captures :: struct {
		t:    ^testing.T,
		// When the terrain goes.
		goes: time.Tick,
		gone: bool,
	}
	captures := Captures {
		t    = t,
		goes = time.tick_add(clock, 500 * time.Millisecond),
	}
	transform_frames(
		&transform,
		clock,
		time.tick_add(clock, 1 * time.Second),
		proc(transform: ^Transform, now: time.Tick, captured: ^Captures) {
			if time.tick_diff(captured.goes, now) >= 0 && !captured.gone {
				transform_set_terrain(transform, nil)
				transform_follow_terrain(transform)
				captured.gone = true
			}
			expected := 0.0 if captured.gone else 1000.0
			altitude := view_center_altitude(&transform.state.view)
			testing.expectf(
				captured.t,
				expected == altitude,
				"gone %v: expected %v m, got %v m",
				captured.gone,
				expected,
				altitude,
			)
		},
		&captures,
	)
	testing.expect(t, captures.gone && !transform_in_transition(&transform))
	testing.expect_value(t, view_center_altitude(&transform.state.view), 0.0)
}

@(test)
map__tests__terrain_rest__an_empty_jump_keeps_the_camera_to_restore_when_terrain_leaves :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = terrain_camera_start(), zoom = 14.0, pitch = 60.0})
	asked := view_camera(&transform.state.view)
	transform_set_terrain(&transform, Terrain_Ground{elevation = flat(5000.0, 5000.0), clamped = false})
	transform_follow_terrain(&transform)
	testing.expect(t, view_zoom(&transform.state.view) < 14.0)

	transform_jump_to(&transform, &Camera_Options{})
	transform_set_terrain(&transform, nil)
	testing.expect_value(t, view_camera(&transform.state.view), asked)
}

@(test)
map__tests__terrain_rest__turning_and_refocusing_a_raised_camera_preserve_the_requested_zoom_and_pitch :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = terrain_camera_start(), zoom = 14.0, pitch = 60.0})
	asked := view_camera(&transform.state.view)
	transform_set_terrain(&transform, Terrain_Ground{elevation = flat(5000.0, 5000.0), clamped = false})
	transform_follow_terrain(&transform)
	testing.expect(t, view_zoom(&transform.state.view) < asked.zoom)
	asked.bearing = 45.0
	asked.focus = Focus{0.5, 0.52}
	transform_jump_to(&transform, &Camera_Options{bearing = asked.bearing})
	transform_jump_to(&transform, &Camera_Options{focus = asked.focus})
	transform_set_terrain(&transform, nil)
	testing.expect_value(t, view_camera(&transform.state.view), asked)
}

@(test)
map__tests__terrain_rest__an_immediate_gesture_obeys_the_same_bearing_lock_with_a_concurrent_terrain_track :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	zoom_out :: proc(t: ^testing.T, terrain: bool) -> Camera {
		transform := sized(512, 512)
		defer transform_destroy(&transform)
		transform_jump_to(&transform, &Camera_Options{zoom = 7.0, bearing = 45.0})
		if terrain {
			transform_set_terrain(&transform, Terrain_Ground{elevation = flat(0.0, 0.0), clamped = true})
		}
		// The destination has locked the bearing. A gesture takes over
		// the zoom while the roll continues.
		animation := EASED_ANIMATION
		transform_ease_to(&transform, &Camera_Options{zoom = 5.0, roll = 15.0}, &animation)
		_, err := transform_apply_camera_delta(&transform, &Camera_Delta{phase = .Update, scale = 0.25})
		testing.expect_value(t, err, Camera_Error.None)
		testing.expect(t, transform_in_transition(&transform))
		return view_camera(&transform.state.view)
	}
	immediate := zoom_out(t, false)
	testing.expect_value(t, immediate.bearing, 0.0)
	testing.expect_value(t, zoom_out(t, true), immediate)
}

@(test)
map__tests__terrain_rest__an_anchored_jump_keeps_its_pivot_during_an_unrelated_terrain_animation :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	ground := flat(1000.0, 1000.0)
	defer elevation_release(ground)
	immediate, _ := transform_over(ground, 60.0)
	defer transform_destroy(&immediate)
	scheduled, _ := transform_over(ground, 60.0)
	defer transform_destroy(&scheduled)
	jump := Camera_Options {
		anchor  = sc(384.0, 10.0),
		zoom    = 13.0,
		bearing = 25.0,
	}
	transform_jump_to(&immediate, &jump)
	animation := EASED_ANIMATION
	transform_ease_to(&scheduled, &Camera_Options{roll = 15.0}, &animation)
	transform_jump_to(&scheduled, &jump)
	testing.expect(t, transform_in_transition(&scheduled))
	testing.expect_value(t, view_camera(&scheduled.state.view), view_camera(&immediate.state.view))
}

@(test)
map__tests__terrain_rest__removing_terrain_restores_the_latest_command_even_before_the_next_frame :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_terrain(&transform, Terrain_Ground{elevation = flat(5000.0, 5000.0), clamped = false})
	for zoom in ([2]f64{14.0, 15.0}) {
		transform_jump_to(&transform, &Camera_Options{center = terrain_camera_start(), zoom = zoom, pitch = 45.0})
		testing.expect(t, view_zoom(&transform.state.view) < zoom)
	}
	transform_set_terrain(&transform, nil)
	testing.expect_value(t, view_zoom(&transform.state.view), 15.0)
	testkit.expect_abs_diff_eq(t, 45.0, view_camera(&transform.state.view).pitch, epsilon = 1e-9)
}

@(test)
map__tests__terrain_rest__a_center_jump_keeps_the_running_commands_altitude_timing :: proc(t: ^testing.T) {
	testkit.begin(t)
	ground := incline_steady(0.0, 0.25)
	defer elevation_release(ground)
	transform, clock := transform_over(ground, 0.0)
	defer transform_destroy(&transform)
	animation := EASED_ANIMATION
	transform_ease_to(&transform, &Camera_Options{zoom = 13.0}, &animation)
	halfway := time.tick_add(clock, 500 * time.Millisecond)
	hold_frame(&transform, halfway)
	transform_update_transitions(&transform, halfway)
	altitude := view_center_altitude(&transform.state.view)
	destination := north_of_start(2000.0)
	target := elevation_at(ground, destination) or_else math.nan_f64()
	testing.expect(t, target > altitude)

	transform_jump_to(&transform, &Camera_Options{center = destination})
	testkit.expect_abs_diff_eq(t, view_center_altitude(&transform.state.view), altitude, epsilon = 1e-6)
	transform_update_transitions(&transform, time.tick_add(clock, 750 * time.Millisecond))
	rising := view_center_altitude(&transform.state.view)
	testing.expect(t, altitude < rising && rising < target)
	transform_update_transitions(&transform, time.tick_add(clock, 1 * time.Second))
	testing.expect_value(t, view_zoom(&transform.state.view), 13.0)
	testkit.expect_abs_diff_eq(t, view_center_altitude(&transform.state.view), target, epsilon = 1e-6)
}

@(test)
map__tests__terrain_rest__changing_center_altitude_of_a_raised_camera_supersedes_the_terrain_raise :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	limits := transform.state.limits
	limits.max_pitch = Pitch_Limit(f64(180.0))
	testing.expect(t, transform_set_limits(&transform, limits) == nil)
	transform_set_terrain(&transform, Terrain_Ground{elevation = nil, clamped = true})
	transform_jump_to(
		&transform,
		&Camera_Options{center = terrain_camera_start(), zoom = 13.0, pitch = 95.0, center_altitude = 0.0},
	)
	transform_follow_terrain(&transform)
	raised := view_camera(&transform.state.view)
	testkit.expect_abs_diff_eq(t, 90.0, raised.pitch, epsilon = 1e-9)

	transform_set_center_clamped_to_ground(&transform, false)
	transform_set_terrain(&transform, Terrain_Ground{elevation = nil, clamped = false})
	transform_jump_to(&transform, &Camera_Options{center_altitude = 1500.0})
	transform_follow_terrain(&transform)
	testkit.expect_abs_diff_eq(t, 90.0, view_camera(&transform.state.view).pitch, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, raised.zoom, view_zoom(&transform.state.view), epsilon = 1e-9)
	testing.expect_value(t, view_center_altitude(&transform.state.view), 1500.0)

	transform_set_terrain(&transform, nil)
	testkit.expect_abs_diff_eq(t, 90.0, view_camera(&transform.state.view).pitch, epsilon = 1e-9)
}

// Rough ground differs from point to point by up to its roughness.
@(test)
port__map__tests__terrain_rest__a_rough_incline_varies :: proc(t: ^testing.T) {
	testkit.begin(t)
	rough := incline_create(1000.0, 0.0, 0.0, 0.5)
	defer elevation_release(rough)
	start := terrain_camera_start()
	at := world(&start)
	low, high := max(f64), min(f64)
	for i in 0 ..< 16 {
		height, over_ground := elevation_surface_at(rough, at + {f64(i) * 1e-6, 0.0})
		testing.expectf(t, over_ground && abs(height - 1000.0) < 0.5, "%v", height)
		low, high = min(low, height), max(high, height)
	}
	testing.expectf(t, high - low > 0.1, "%v..%v", low, high)
}
