#+test
package mln_engine

// How camera commands move the camera over the terrain: while they run, the
// altitude eases onto the ground under where they leave the center.

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// How long each command in these tests runs, and a frame's length.
@(private = "file")
DURATION :: 1 * time.Second
@(private)
FRAME :: 16 * time.Millisecond

// Where the commands start from, and where they go.
@(private, require_results)
terrain_camera_start :: proc() -> mln_style.Lat_Lng {
	return ll(20.0, 10.0)
}

@(private = "file", require_results)
destination :: proc() -> mln_style.Lat_Lng {
	return ll(20.05, 10.2)
}

// Ground 1000 m high at the start that rises about 280 m toward the
// destination. Release it with `elevation_release`.
@(private = "file", require_results)
slope :: proc() -> ^Elevation {
	start := terrain_camera_start()
	return slope_create(world(&start).x, 1000.0, 500_000.0)
}

// A 512 by 512 map over terrain, at rest at the start, zoom 12, pitched 40
// degrees, with `ground` drawn unless it is nil, and its clock held so that the
// test steps it. Borrows `ground`. Returns memory from `allocator`; free the
// map with `map_destroy`.
@(private, require_results)
map_over :: proc(
	ground: ^Elevation,
	run_loop: ^Queue(struct {}),
	allocator := context.allocator,
) -> (
	self: Map,
	clock: time.Tick,
) {
	self = pitchable(STYLE, run_loop, allocator)
	clock = held_time(&self)
	map_jump_to(&self, &Camera_Options{center = terrain_camera_start(), zoom = 12.0, pitch = 40.0})
	if ground != nil {
		report(&self, ground_event(ground))
	}
	return self, clock
}

@(private = "file", require_results)
held_time :: proc(self: ^Map) -> time.Tick {
	frame_clock := map_frame_clock(self)
	defer transform_frame_clock_destroy(&frame_clock)
	clock, ok := transform_frame_clock_get(&frame_clock)
	fmt.assertf(ok, "the map's clock has no time")
	return clock
}

// The camera an ease or a flight heads for.
@(private = "file", require_results)
asked :: proc() -> Camera_Options {
	return {center = destination(), zoom = 13.0, bearing = 30.0, pitch = 50.0}
}

// Starts `mode` to `camera` at the map's frame time, over `DURATION`:
// an ease with an easing of its own, so that it doesn't fly.
@(private = "file")
command :: proc(self: ^Map, mode: Camera_Update_Mode, camera: Camera_Options) {
	map_update_camera(
		self,
		&Camera_Update {
			mode = mode,
			camera = camera,
			animation = {duration = DURATION, easing = mln_style.DEFAULT_TRANSITION_EASE},
		},
	)
}

// Steps the map's frames from `clock` up to `until` after it, calling
// `each` after each.
@(private)
frames :: proc {
	frames_plain,
	frames_data,
}

@(private)
frames_plain :: proc(
	self: ^Map,
	clock: time.Tick,
	until: time.Duration,
	each: proc(self: ^Map, elapsed: time.Duration),
) {
	frames_data(
		self,
		clock,
		until,
		proc(self: ^Map, elapsed: time.Duration, each: proc(self: ^Map, elapsed: time.Duration)) {each(self, elapsed)},
		each,
	)
}

@(private)
frames_data :: proc(
	self: ^Map,
	clock: time.Tick,
	until: time.Duration,
	each: proc(self: ^Map, elapsed: time.Duration, data: $D),
	data: D,
) {
	elapsed := time.Duration(0)
	for elapsed < until {
		elapsed = min(elapsed + FRAME, until)
		set_time(self, time.tick_add(clock, elapsed))
		each(self, elapsed, data)
	}
}

@(private = "file")
nothing :: proc(self: ^Map, elapsed: time.Duration) {}

// Where a point `height` meters up at the Web Mercator point `world`
// draws, in pixels.
@(private, require_results)
terrain_camera_pixel :: proc(view: ^View, world: [2]f64, height: f64) -> [2]f64 {
	size_of_world := world_size(view_scale(view))
	clip := glam.d_mat4_mul_vec4(
		view_projection_matrix(view),
		{world.x * size_of_world, world.y * size_of_world, height, 1.0},
	)
	size := view_size(view)
	return {(clip.x / clip.w + 1.0) * f64(size.width) / 2.0, (1.0 - clip.y / clip.w) * f64(size.height) / 2.0}
}

// The eye and where three points of `ground` draw: the center, and points
// left and right of it on the screen.
@(private = "file", require_results)
picture :: proc(self: ^Map, ground: ^Elevation) -> (eye: [3]f64, pixels: [3][2]f64) {
	view := &self.transform.state.view
	points: [3][2]f64
	for x, i in ([3]f64{256.0, 100.0, 412.0}) {
		location, err := view_screen_coordinate_to_lat_lng(view, &Screen_Coordinate{x, 200.0}, .Unwrapped)
		fmt.assertf(err == nil, "a location under %v, 200", x)
		points[i] = world(&location)
	}
	eye = view_eye_position(view)
	for point, i in points {
		height, ok := elevation_surface_at(ground, point)
		fmt.assertf(ok, "ground at %v", point)
		pixels[i] = terrain_camera_pixel(view, point, height)
	}
	return eye, pixels
}

// The last frame of an ease, a flight or an anchored zoom over terrain
// already stands on the ground the camera comes to rest on: neither the
// eye nor the ground on screen visibly moves at the end.
@(test)
map__tests__terrain_camera__an_animation_end_moves_neither_the_eye_nor_the_picture :: proc(t: ^testing.T) {
	testkit.begin(t)
	anchored := Camera_Options {
		zoom   = 13.0,
		anchor = sc(100.0, 150.0),
	}
	Case :: struct {
		mode:   Camera_Update_Mode,
		camera: Camera_Options,
	}
	for c in ([3]Case{{.Ease, asked()}, {.Fly, asked()}, {.Ease, anchored}}) {
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		ground := slope()
		defer elevation_release(ground)
		map_, clock := map_over(ground, &run_loop)
		defer map_destroy(&map_)
		command(&map_, c.mode, c.camera)
		// A millisecond before the end.
		last := 999 * time.Millisecond
		frames(&map_, clock, last, nothing)
		eye, pixels := picture(&map_, ground)
		frames(&map_, time.tick_add(clock, last), 1 * time.Millisecond, nothing)
		rest_eye, rest_pixels := picture(&map_, ground)
		// The eye would drop or climb tens of meters, if not hundreds, were
		// the altitude held to the end; a meter is a tenth of a pixel of the
		// ground here, at zoom 13.
		testkit.expect_abs_diff_eq(t, eye.z, rest_eye.z, epsilon = 1.0)
		// Within about a pixel: no jump the eye could see.
		for pixel, i in pixels {
			testing.expectf(
				t,
				linalg.distance(pixel, rest_pixels[i]) < 1.0,
				"%v: the ground at %v moved to %v",
				c.mode,
				pixel,
				rest_pixels[i],
			)
		}
	}
}

// Ground that lands under the destination halfway through a flight turns
// the altitude toward it without a jump: no frame climbs much more than
// its share of the rest of the way, and the flight ends on the ground.
@(test)
map__tests__terrain_camera__ground_that_lands_mid_flight_bends_the_altitude_without_a_jump :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_, clock := map_over(nil, &run_loop)
	defer map_destroy(&map_)
	duration := 2 * time.Second
	map_update_camera(
		&map_,
		&Camera_Update{mode = .Fly, camera = {center = destination()}, animation = {duration = duration}},
	)
	landed := flat(1000.0, 0.0)
	defer elevation_release(landed)
	Captures :: struct {
		t:             ^testing.T,
		landed:        ^Elevation,
		last, largest: f64,
	}
	captures := Captures {
		t      = t,
		landed = landed,
	}
	captures.last, _ = tests_ground(&map_)
	frames(&map_, clock, duration, proc(self: ^Map, elapsed: time.Duration, captured: ^Captures) {
			if elapsed == 1008 * time.Millisecond {
				report(self, ground_event(captured.landed))
			}
			altitude, _ := tests_ground(self)
			testing.expectf(captured.t, altitude >= 0.0 && altitude <= 1000.0, "%v", altitude)
			captured.largest = support.max_num(captured.largest, abs(altitude - captured.last))
			captured.last = altitude
		}, &captures)
	// About 1000 m over the flight's last 62 frames, with the easing's
	// steepest frames above the mean.
	testing.expectf(t, captures.largest < 60.0, "%v m in one frame", captures.largest)
	altitude, _ := tests_ground(&map_)
	testing.expect_value(t, altitude, 1000.0)
}

// Under a clamped center, the ground decides the altitude, not the one a
// command gives, whether it jumps or eases there: before the ground has
// loaded, the altitude stays where it is.
@(test)
map__tests__terrain_camera__a_clamped_command_lets_the_ground_decide_its_altitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_, clock := map_over(nil, &run_loop)
	defer map_destroy(&map_)
	jump := Camera_Options {
		center          = destination(),
		center_altitude = 5000.0,
	}
	before, _ := tests_ground(&map_)
	map_jump_to(&map_, &jump)
	altitude, _ := tests_ground(&map_)
	testing.expectf(t, before == altitude, "before the ground loads: %v m, then %v m", before, altitude)
	ground := slope()
	defer elevation_release(ground)
	report(&map_, ground_event(ground))
	at_destination, has_ground := elevation_at(ground, destination())
	testing.expect(t, has_ground)
	altitude, _ = tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, at_destination, altitude, epsilon = 1e-6)
	back := jump
	back.center = terrain_camera_start()
	map_jump_to(&map_, &back)
	map_jump_to(&map_, &jump)
	altitude, _ = tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, at_destination, altitude, epsilon = 1e-6)

	command(&map_, .Ease, Camera_Options{center = terrain_camera_start(), center_altitude = 5000.0})
	Captures :: struct {
		t:              ^testing.T,
		at_destination: f64,
	}
	captures := Captures{t, at_destination}
	frames(&map_, clock, DURATION, proc(self: ^Map, elapsed: time.Duration, captured: ^Captures) {
			eased, _ := tests_ground(self)
			testing.expectf(captured.t, eased >= 1000.0 - 1e-6 && eased <= captured.at_destination + 1e-6, "%v", eased)
		}, &captures)
	altitude, _ = tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, 1000.0, altitude, epsilon = 1e-6)
}

// With its center unclamped, an ease over terrain keeps the altitude it
// starts with, or heads for the one it was given.
@(test)
map__tests__terrain_camera__an_unclamped_ease_keeps_its_altitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	ground := slope()
	defer elevation_release(ground)
	map_, clock := map_over(ground, &run_loop)
	defer map_destroy(&map_)
	map_set_center_clamped_to_ground(&map_, false)
	map_jump_to(&map_, &Camera_Options{center_altitude = 3000.0})
	command(&map_, .Ease, asked())
	frames(&map_, clock, DURATION, proc(self: ^Map, elapsed: time.Duration, t: ^testing.T) {
			altitude, _ := tests_ground(self)
			testing.expect_value(t, altitude, 3000.0)
		}, t)
	altitude, _ := tests_ground(&map_)
	testing.expect_value(t, altitude, 3000.0)

	clock = time.tick_add(clock, DURATION)
	command(&map_, .Ease, Camera_Options{center = terrain_camera_start(), center_altitude = 2000.0})
	frames(&map_, clock, DURATION, nothing)
	altitude, _ = tests_ground(&map_)
	testing.expect_value(t, altitude, 2000.0)
}

// An anchored ease of the zoom, the pitch and the bearing over a steep
// slope at a high pitch ends with its center on the ground under it, also
// when that ground changes on the way, and slows into its rest: the frame
// that brings it to rest moves the picture no more than the frame before.
@(test)
map__tests__terrain_camera__an_anchored_ease_on_a_steep_slope_ends_at_rest :: proc(t: ^testing.T) {
	testkit.begin(t)
	start := terrain_camera_start()
	// About a quarter of a meter up for each meter east, 15 degrees.
	steep := slope_create(world(&start).x, 1000.0, 1e7)
	defer elevation_release(steep)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	limits := transform.state.limits
	limits.max_pitch = Pitch_Limit(f64(85.0))
	testing.expect(t, transform_set_limits(&transform, limits) == nil)
	transform_set_terrain(&transform, Terrain_Ground{elevation = elevation_retain(steep), clamped = true})
	frame_clock := transform_frame_clock(&transform)
	defer transform_frame_clock_destroy(&frame_clock)
	clock := hold_clock(&frame_clock)
	transform_jump_to(&transform, &Camera_Options{center = start, zoom = 12.0, pitch = 60.0, bearing = -30.0})
	transform_follow_terrain(&transform)
	now := clock
	// The last ease's ground rises 300 m halfway through it.
	risen := slope_create(world(&start).x, 1300.0, 1e7)
	defer elevation_release(risen)
	ground := steep
	Case :: struct {
		anchor: [2]f64,
		pitch:  f64,
		rises:  bool,
	}
	cases := [4]Case {
		{{120.0, 400.0}, 70.0, false},
		{{400.0, 300.0}, 80.0, false},
		{{60.0, 480.0}, 75.0, false},
		{{200.0, 450.0}, 70.0, true},
	}
	for c in cases {
		view := &transform.state.view
		transform_ease_to(
			&transform,
			&Camera_Options {
				zoom = view_zoom(view) + 1.0,
				pitch = c.pitch,
				bearing = mln_style.rad2deg(view_bearing_rad(view)) - 20.0,
				anchor = sc(c.anchor[0], c.anchor[1]),
			},
			&Animation_Options{duration = DURATION, easing = mln_style.DEFAULT_TRANSITION_EASE},
		)
		// As the map updates: the frame, then the ground. How far each frame
		// moves the picture, the last two.
		end := time.tick_add(now, DURATION)
		moves: [2]f64
		for time.tick_diff(now, end) > 0 {
			now = time.tick_add(now, min(FRAME, time.tick_diff(now, end)))
			transform_frame_clock_hold(&frame_clock, now)
			if c.rises && time.tick_diff(now, end) <= DURATION / 2 && ground != risen {
				ground = risen
				transform_set_terrain(&transform, Terrain_Ground{elevation = elevation_retain(ground), clamped = true})
			}
			before := view_clone(&transform.state.view)
			defer view_destroy(&before)
			transform_update_transitions(&transform, now)
			if transform_in_transition(&transform) {
				transform_follow_terrain(&transform)
			}
			moves = {moves[1], picture_moved(&before, &transform.state.view, ground)}
		}
		rest := view_clone(&transform.state.view)
		defer view_destroy(&rest)
		center := view_center(&rest, .Wrapped)
		ground_height, over_ground := elevation_at(ground, center)
		testing.expectf(
			t,
			over_ground && ground_height == view_center_altitude(&rest),
			"%v: on the ground at rest",
			c.anchor,
		)
		testing.expectf(
			t,
			moves[1] <= moves[0],
			"%v: the rest frame moves the picture %v px, after %v px",
			c.anchor,
			moves[1],
			moves[0],
		)
		testing.expectf(t, !transform_follow_terrain(&transform), "%v: at rest", c.anchor)
	}
}

// A clamp turned off mid-ease leaves the altitude where it is, and one
// turned on again leaves it there at first, then heads for the ground
// again, no faster than the ease set out: the ease ends at the camera it
// asked for, on the ground.
@(test)
map__tests__terrain_camera__a_clamp_turned_on_again_mid_ease_heads_for_the_ground_from_where_it_is :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	ground := slope()
	defer elevation_release(ground)
	map_, clock := map_over(ground, &run_loop)
	defer map_destroy(&map_)
	command(&map_, .Ease, asked())
	Captures :: struct {
		t:             ^testing.T,
		last:          f64,
		// The largest climb in a frame, before the clamp turns off and after it
		// turns on again.
		before, after: f64,
	}
	captures := Captures {
		t = t,
	}
	captures.last, _ = tests_ground(&map_)
	frames(&map_, clock, DURATION, proc(self: ^Map, elapsed: time.Duration, captures: ^Captures) {
			OFF :: 304 * time.Millisecond
			ON :: 608 * time.Millisecond
			captured := captures
			altitude, _ := tests_ground(self)
			if elapsed == OFF {
				map_set_center_clamped_to_ground(self, false)
				captured.last, _ = tests_ground(self)
			} else if elapsed == ON {
				testing.expectf(captured.t, captured.last == altitude, "unclamped, the altitude stays")
				map_set_center_clamped_to_ground(self, true)
				clamped, _ := tests_ground(self)
				testing.expectf(captured.t, captured.last == clamped, "clamped again, the altitude stays at first")
			} else if elapsed > OFF && elapsed < ON {
				testing.expectf(captured.t, captured.last == altitude, "%v", elapsed)
			} else if elapsed < OFF {
				captured.before = support.max_num(captured.before, abs(altitude - captured.last))
			} else {
				captured.after = support.max_num(captured.after, abs(altitude - captured.last))
			}
			captured.last, _ = tests_ground(self)
		}, &captures)
	testing.expectf(
		t,
		captures.after < captures.before,
		"%v m in one frame once clamped again, %v m at the start",
		captures.after,
		captures.before,
	)
	camera := transform_state_camera_options(&map_.transform.state)
	center, has_center := camera.center.?
	testing.expect(t, has_center)
	expect_at_destination(t, center)
	testing.expect_value(t, camera.zoom, Maybe(f64)(13.0))
	altitude, _ := tests_ground(&map_)
	ground_height, over_ground := elevation_at(ground, mln_style.lat_lng_wrapped(center))
	testing.expectf(t, over_ground && ground_height == altitude, "at rest on the ground")
}

// Fails unless `center` is at `destination`, within 1e-9 degrees.
@(private = "file")
expect_at_destination :: proc(t: ^testing.T, center: mln_style.Lat_Lng, loc := #caller_location) {
	expected := destination()
	testkit.expect_abs_diff_eq(t, expected.lat, center.lat, epsilon = 1e-9, loc = loc)
	testkit.expect_abs_diff_eq(t, expected.lon, center.lon, epsilon = 1e-9, loc = loc)
}

// A cone of ground 3000 m high, sloping 45 degrees, `north` meters north
// of the start (`hill_create`).
@(private)
Hill :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	peak:      [2]f64,
}

@(private = "file")
HILL_HEIGHT :: f64(3000.0)

@(private = "file", rodata)
hill_vtable := Elevation_VTable {
	at         = hill_at,
	min_at     = hill_min_at,
	surface_at = hill_surface_at,
	range      = hill_range,
}

// A new strong reference from `allocator`; release it with `elevation_release`.
@(private, require_results)
hill_create :: proc(north: f64, allocator := context.allocator) -> ^Elevation {
	start := terrain_camera_start()
	peak := world(&start) - {0.0, north / meters()}
	self := support.arc_create(Hill{peak = peak}, allocator)
	self.elevation = {
		owner  = &self.arc,
		vtable = &hill_vtable,
	}
	return &self.elevation
}

@(private = "file", require_results)
hill_height :: proc(self: ^Hill, world: [2]f64) -> f64 {
	return support.max_num(HILL_HEIGHT - linalg.length(world - self.peak) * meters(), 0.0)
}

// Meters along the ground in a unit of Web Mercator at zoom 0, at the
// start, on the sphere heights scale on.
@(private, require_results)
meters :: proc() -> f64 {
	start := terrain_camera_start()
	return mln_style.world_mapping_height_meters_per_world_unit(&mln_style.mercator, &start)
}

@(private = "file")
hill_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	wrapped := mln_style.lat_lng_wrapped(location)
	return hill_height(container_of(self, Hill, "elevation"), world(&wrapped)), true
}

@(private = "file")
hill_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return 0.0, true
}

@(private = "file")
hill_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return hill_height(container_of(self, Hill, "elevation"), world), true
}

@(private = "file")
hill_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return 0.0, HILL_HEIGHT, true
}

// A flight on the globe over ground that rises toward its end eases onto
// that ground as it flies: a hundredth of a second before its end, it
// stands within a meter of the ground it ends on, at the center and zoom
// it asked for.
@(test)
map__tests__terrain_camera__a_flight_on_the_globe_eases_onto_the_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	style, _ := strings.replace_all(
		STYLE,
		`"layers": []`,
		`"layers": [], "projection": {"type": "vertical-perspective"}`,
		context.temp_allocator,
	)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := pitchable(style, &run_loop)
	defer map_destroy(&map_)
	clock := held_time(&map_)
	map_jump_to(&map_, &Camera_Options{center = terrain_camera_start(), zoom = 14.0, pitch = 40.0})
	ground := slope()
	defer elevation_release(ground)
	report(&map_, ground_event(ground))
	testing.expect(t, view_is_globe(&map_.transform.state.view))
	altitude, _ := tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, 1000.0, altitude, epsilon = 1e-6)
	command(&map_, .Fly, Camera_Options{center = destination(), zoom = 13.0})
	end, has_end := elevation_at(ground, destination())
	testing.expect(t, has_end)
	frames(&map_, clock, 990 * time.Millisecond, nothing)
	altitude, _ = tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, end, altitude, epsilon = 1.0)
	frames(&map_, time.tick_add(clock, 990 * time.Millisecond), 10 * time.Millisecond, nothing)

	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	testing.expect(t, !snapshot.transition_in_progress)
	camera := transform_state_camera_options(&map_.transform.state)
	center, has_center := camera.center.?
	testing.expect(t, has_center)
	expect_at_destination(t, center)
	testing.expect_value(t, camera.zoom, Maybe(f64)(13.0))
	ground_there, has_ground := elevation_at(ground, mln_style.lat_lng_wrapped(center))
	testing.expect(t, has_ground)
	testing.expect_value(t, camera.center_altitude, Maybe(f64)(ground_there))
}

// An easing that overshoots its end and comes back takes the altitude onto
// the ground it heads for without passing it or jumping: from ground
// 1000 m high to ground 2000 m high, the altitude only climbs, never past
// 2000 m, and no frame climbs more than the easing's steepest stretch.
@(test)
map__tests__terrain_camera__an_overshooting_ease_climbs_onto_the_ground_without_a_jump :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	start, end := terrain_camera_start(), destination()
	rise := 1000.0 / (world(&end).x - world(&start).x)
	ground := slope_create(world(&start).x, 1000.0, rise)
	defer elevation_release(ground)
	map_, clock := map_over(ground, &run_loop)
	defer map_destroy(&map_)
	target := elevation_at(ground, end) or_else math.nan_f64()
	testkit.expect_abs_diff_eq(t, 2000.0, target, epsilon = 1e-6)
	altitude, _ := tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, 1000.0, altitude, epsilon = 1e-6)
	map_update_camera(
		&map_,
		&Camera_Update {
			mode = .Ease,
			camera = {center = end},
			animation = {
				duration = DURATION,
				easing = mln_style.unit_bezier_make(f64(1.0) / f64(3.0), 0.0, f64(2.0) / f64(3.0), 2.0),
			},
		},
	)
	Captures :: struct {
		t:                     ^testing.T,
		target, last, largest: f64,
	}
	captures := Captures {
		t      = t,
		target = target,
	}
	captures.last, _ = tests_ground(&map_)
	frames(&map_, clock, DURATION, proc(self: ^Map, elapsed: time.Duration, captured: ^Captures) {
			now, _ := tests_ground(self)
			testing.expectf(
				captured.t,
				now >= captured.last - 1e-9,
				"%v: the altitude falls from %v to %v m",
				elapsed,
				captured.last,
				now,
			)
			testing.expectf(
				captured.t,
				now <= captured.target + 1e-9,
				"%v: the altitude passes the ground, at %v m",
				elapsed,
				now,
			)
			captured.largest = support.max_num(captured.largest, now - captured.last)
			captured.last = now
		}, &captures)
	altitude, _ = tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, target, altitude, epsilon = 1e-6)
	testing.expectf(t, captures.largest < 60.0, "%v m in one frame", captures.largest)
}

// Removing terrain restores the saved camera clamped against the current
// limits, so a bearing limit tightened while terrain held the camera north
// cannot be bypassed when terrain turns off.
@(test)
map__tests__terrain_camera__removing_terrain_clamps_restored_pose_against_current_limits :: proc(t: ^testing.T) {
	testkit.begin(t)
	snapshot_camera :: proc(self: ^Map) -> Camera {
		snapshot := map_snapshot(self)
		defer map_snapshot_destroy(&snapshot)
		return snapshot.view.camera
	}
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	high := flat(5_000.0, 5_000.0)
	defer elevation_release(high)
	map_ := pitchable(STYLE, &run_loop)
	defer map_destroy(&map_)
	map_set_center_clamped_to_ground(&map_, false)
	err := map_set_camera_settings(
		&map_,
		&Camera_Settings_Options {
			max_pitch = Pitch_Limit(f64(60.0)),
			bearing = Bearing_Limit(Bearing_Limit_Locked_Below{min_zoom = 13.9, bearing = 0.0}),
		},
	)
	testing.expect(t, err == nil)
	// Start just above the 13.9 bearing-lock threshold at 45° bearing; a 5 km
	// terrain surface raises the eye (lowering zoom below 13.9), which locks
	// the visible camera north while caching the requested 45° pose.
	map_jump_to(&map_, &Camera_Options{center = terrain_camera_start(), zoom = 14.0, bearing = 45.0, pitch = 60.0})
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).bearing, 45.0, epsilon = 1e-6)
	report(&map_, ground_event(high))
	testing.expectf(t, snapshot_camera(&map_).zoom < 13.9, "terrain eye-raising should lower zoom below 13.9")
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).bearing, 0.0, epsilon = 1e-6)

	// Tighten the lock before removing terrain and restoring the desired pose.
	err = map_set_camera_settings(&map_, &Camera_Settings_Options{bearing = BEARING_LIMIT_NORTH_UP})
	testing.expect(t, err == nil)
	{
		edit := map_edit_style(&map_)
		err = mln_style.style_set_root_property_json(edit.style, "terrain", "null")
	}
	testing.expect(t, err == nil)
	map_process_events(&map_)
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).bearing, 0.0, epsilon = 1e-6)
}
