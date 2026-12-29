#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:slice"
import "core:sync"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// `map_snapshot`, the map's generation counters, and projections from a
// snapshot's view.

// Takes ownership of `options`. Free the map with `map_destroy`.
map_ :: proc(options: Map_Options, run_loop: ^Queue(struct {})) -> Map {
	file_source := stub_file_source_on_queue(run_loop, .Asynchronous)
	return test_map(&file_source.file_source, options)
}

ll :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(lat, lon)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lon)
	return location
}

insets :: proc(top, left, bottom, right: f64) -> Edge_Insets {
	return {top = top, left = left, bottom = bottom, right = right}
}

options_of_size :: proc(width, height: u32) -> Map_Options {
	options := MAP_OPTIONS_DEFAULT
	options.size = {width, height}
	return options
}

// An error ends the test with its text.
unwrap_none :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

unwrap_value :: proc(t: ^testing.T, value: $T, err: mln_style.Error, loc := #caller_location) -> T {
	unwrap_none(t, err, loc)
	return value
}

unwrap :: proc {
	unwrap_none,
	unwrap_value,
}

snapshot_camera :: proc(map_: ^Map) -> Camera {
	snapshot := map_snapshot(map_)
	defer map_snapshot_destroy(&snapshot)
	return snapshot.view.camera
}

// The plain values of a snapshot that a test reads after it frees the
// snapshot.
Shown :: struct {
	camera:                 Camera,
	globe_rendering:        bool,
	transition_in_progress: bool,
	update_generation:      u64,
}

shown :: proc(map_: ^Map) -> Shown {
	snapshot := map_snapshot(map_)
	defer map_snapshot_destroy(&snapshot)
	return {
		camera = snapshot.view.camera,
		globe_rendering = snapshot.globe_rendering,
		transition_in_progress = snapshot.transition_in_progress,
		update_generation = snapshot.update_generation,
	}
}

snapshot_tile :: proc(map_: ^Map) -> Tile_Settings {
	snapshot := map_snapshot(map_)
	defer map_snapshot_destroy(&snapshot)
	return snapshot.tile
}

hold_frame_clock :: proc(map_: ^Map) -> time.Tick {
	clock := map_frame_clock(map_)
	defer transform_frame_clock_destroy(&clock)
	return hold_clock(&clock)
}

// An ease at an even speed, over `duration`.
linear :: proc(duration: time.Duration) -> Animation_Options {
	return {duration = duration, easing = mln_style.unit_bezier_make(0.0, 0.0, 1.0, 1.0)}
}

// `start` and `milliseconds` more.
after :: proc(start: time.Tick, milliseconds: int) -> time.Tick {
	return time.tick_add(start, time.Duration(milliseconds) * time.Millisecond)
}

@(test)
map__tests__map_snapshot__changing_detents_preserves_held_overscroll_and_its_return :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(512, 512), &run_loop)
	defer map_destroy(&map_)
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{max_zoom = 10.0}))
	map_jump_to(&map_, &Camera_Options{zoom = 10.0})
	_, begin_err := map_apply_camera_delta(&map_, &Camera_Delta{scale = 2.0, phase = .Begin})
	testing.expect_value(t, begin_err, Camera_Error.None)
	held := map_camera(&map_).zoom
	testing.expect(t, held > 10.0)
	unwrap(
		t,
		map_set_camera_settings(
			&map_,
			&Camera_Settings_Options{detents = CAMERA_DETENTS_NONE, momentum = CAMERA_MOMENTUM_NONE},
		),
	)
	settings := map_camera_settings(&map_)
	defer camera_settings_destroy(&settings)
	testing.expect_value(t, settings.detents, CAMERA_DETENTS_NONE)
	testing.expect_value(t, settings.momentum, CAMERA_MOMENTUM_NONE)
	testing.expect_value(t, map_camera(&map_).zoom, held)
	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	testing.expect(t, snapshot.gesture_in_progress)

	_, end_err := map_apply_camera_delta(&map_, &Camera_Delta{phase = .End})
	testing.expect_value(t, end_err, Camera_Error.None)
	unwrap(
		t,
		map_set_camera_settings(
			&map_,
			&Camera_Settings_Options{detents = CAMERA_DETENTS_DEFAULT, momentum = CAMERA_MOMENTUM_DEFAULT},
		),
	)
	testing.expect(t, shown(&map_).transition_in_progress)
	testing.expect_value(t, map_camera(&map_).zoom, held)
}

@(test)
map__tests__map_snapshot__snapshot_reports_every_member :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	options := options_of_size(512, 256)
	options.scale_factor = 2.0
	options.constrain_mode = .Width_And_Height
	map_ := map_(options, &run_loop)
	defer map_destroy(&map_)

	{
		snapshot := map_snapshot(&map_)
		defer map_snapshot_destroy(&snapshot)
		testing.expect(t, !snapshot.fully_loaded)
		testing.expect(t, !snapshot.gesture_in_progress)
		testing.expect(t, !snapshot.transition_in_progress)
		testing.expect(t, snapshot.camera_settings.bounds == nil)
		testing.expect_value(t, snapshot.tile.prefetch_zoom_delta, 4)
		testing.expect_value(t, snapshot.tile.lod_zoom_tolerance, 2.5)
	}

	bounds := mln_style.lat_lng_bounds_hull(ll(-10.0, -20.0), ll(30.0, 40.0))
	limits := Camera_Settings_Options {
		bounds    = bounds,
		min_zoom  = 1.0,
		max_zoom  = 18.0,
		min_pitch = 5.0,
		max_pitch = Pitch_Limit(50.0),
	}
	unwrap(t, map_set_camera_settings(&map_, &limits))
	map_set_tile_settings(
		&map_,
		&Tile_Settings{prefetch_zoom_delta = 2, lod_zoom_tolerance = 1.5, lod_zoom_shift = -0.5},
	)
	oblique := Camera_Projection(Camera_Projection_Oblique{height_offset = {0.25, -0.5}})
	viewport := Viewport {
		padding                  = insets(10.0, 20.0, 30.0, 40.0),
		north_orientation        = .Rightwards,
		frustum_offset           = insets(1.0, 2.0, 3.0, 4.0),
		center_clamped_to_ground = false,
		camera_projection        = oblique,
	}
	map_set_viewport(&map_, &viewport)
	_, begin_err := map_apply_camera_delta(&map_, &Camera_Delta{phase = .Begin})
	testing.expect_value(t, begin_err, Camera_Error.None)
	target := Camera_Options {
		center  = ll(10.0, 20.0),
		focus   = Focus{0.25, 0.6},
		zoom    = 6.0,
		bearing = 30.0,
		pitch   = 20.0,
		roll    = 5.0,
		fov     = 40.0,
	}
	map_jump_to(&map_, &target)
	// On the held clock, the ease starts and is sampled at the same time, so
	// the snapshot shows its start.
	map_update_camera(
		&map_,
		&Camera_Update{mode = .Ease, camera = {zoom = 7.0}, animation = {duration = 10 * time.Second}},
	)

	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	testing.expect(t, snapshot.gesture_in_progress)
	testing.expect(t, snapshot.transition_in_progress)
	testing.expect(t, !snapshot.fully_loaded)

	tile := snapshot.tile
	testing.expect_value(t, tile.prefetch_zoom_delta, 2)
	testing.expect_value(t, tile.lod_zoom_tolerance, 1.5)
	testing.expect_value(t, tile.lod_zoom_shift, -0.5)

	expected := Camera_Settings {
		bounds         = bounds,
		constrain_mode = .Width_And_Height,
		min_zoom       = 1.0,
		max_zoom       = 18.0,
		min_pitch      = 5.0,
		max_pitch      = Pitch_Limit(50.0),
		bearing        = BEARING_LIMIT_DEFAULT,
		globe_pan_mode = .Turntable,
		elasticity     = CAMERA_ELASTICITY_DEFAULT,
		detents        = CAMERA_DETENTS_DEFAULT,
		notches        = support.arc_create(camera_notches_default(), camera_notches_destroy),
		momentum       = CAMERA_MOMENTUM_DEFAULT,
	}
	defer camera_settings_destroy(&expected)
	testing.expectf(
		t,
		camera_settings_equal(&snapshot.camera_settings, &expected),
		"%v != %v",
		snapshot.camera_settings,
		expected,
	)

	free_camera := view_free_camera_options(&map_.transform.state.view)
	testing.expect_value(
		t,
		snapshot.free_camera,
		Free_Camera{position = free_camera.position.?, orientation = free_camera.orientation.?},
	)
	testing.expect_value(t, free_camera_options_from_free_camera(snapshot.free_camera), free_camera)

	view := &snapshot.view
	camera := view.camera
	testkit.expect_abs_diff_eq(t, camera.center.lat, 10.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, camera.center.lon, 20.0, epsilon = 1e-9)
	testing.expect_value(t, camera.focus, Focus{0.25, 0.6})
	testkit.expect_abs_diff_eq(t, camera.zoom, 6.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, camera.bearing, 30.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, camera.pitch, 20.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, camera.roll, 5.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, camera.fov, 40.0, epsilon = 1e-9)
	testing.expect_value(t, camera_options_from_camera(camera), camera_options_from_camera(snapshot_camera(&map_)))
	testing.expect_value(t, view.extent.size, {512, 256})
	testing.expect_value(t, view.extent.scale_factor, 2.0)
	testing.expect_value(t, view.viewport.camera_projection, oblique)
	testing.expect_value(t, view.viewport.north_orientation, North_Orientation.Rightwards)
	testing.expect_value(t, snapshot.camera_settings.constrain_mode, Constrain_Mode.Width_And_Height)
	testing.expect_value(t, view.viewport.padding, insets(10.0, 20.0, 30.0, 40.0))
	testing.expect_value(t, view.viewport.frustum_offset, insets(1.0, 2.0, 3.0, 4.0))
	testing.expect(t, !view.viewport.center_clamped_to_ground)
	testing.expect(t, !map_center_clamped_to_ground(&map_))

	map_cancel_transitions(&map_)
	_, end_err := map_apply_camera_delta(&map_, &Camera_Delta{phase = .End})
	testing.expect_value(t, end_err, Camera_Error.None)
	last := map_snapshot(&map_)
	defer map_snapshot_destroy(&last)
	testing.expect(t, !last.transition_in_progress)
	testing.expect(t, !last.gesture_in_progress)
}

@(test)
map__tests__map_snapshot__bounds_that_cross_the_current_limits_change_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The least and the highest zoom of the map's snapshot.
	zooms :: proc(map_: ^Map) -> [2]f64 {
		snapshot := map_snapshot(map_)
		defer map_snapshot_destroy(&snapshot)
		return {snapshot.camera_settings.min_zoom, snapshot.camera_settings.max_zoom}
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(256, 256), &run_loop)
	defer map_destroy(&map_)
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{min_zoom = 2.0, max_zoom = 10.0}))
	generation := map_.generation

	// A minimum above the maximum that stays.
	testing.expect(t, map_set_camera_settings(&map_, &Camera_Settings_Options{min_zoom = 12.0}) != nil)
	testing.expect_value(t, zooms(&map_), [2]f64{2.0, 10.0})
	testing.expect_value(t, map_.generation, generation)

	// Both at once move the range, which lifts the zoom to its new minimum.
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{min_zoom = 12.0, max_zoom = 14.0}))
	testing.expect_value(t, zooms(&map_), [2]f64{12.0, 14.0})
	testkit.expect_abs_diff_eq(t, 12.0, snapshot_camera(&map_).zoom, epsilon = 1e-9)
}

// Tightening limits with `Camera_Settings_Options.animation` eases the camera into the
// new limits instead of snapping immediately, while omitting `animation`
// clamps at once.
@(test)
map__tests__map_snapshot__set_bounds_animation_eases_into_tightened_limits :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(512, 512), &run_loop)
	defer map_destroy(&map_)
	free_bearing := Bearing_Limit(Bearing_Limit_Free{})
	unwrap(
		t,
		map_set_camera_settings(
			&map_,
			&Camera_Settings_Options{max_pitch = Pitch_Limit(60.0), bearing = free_bearing},
		),
	)
	map_jump_to(&map_, &Camera_Options{zoom = 14.0, pitch = 55.0, bearing = 60.0})

	start := hold_frame_clock(&map_)
	tightened := Camera_Settings_Options {
		max_pitch = Pitch_Limit(20.0),
		bearing   = BEARING_LIMIT_NORTH_UP,
		animation = linear(400 * time.Millisecond),
	}
	unwrap(t, map_set_camera_settings(&map_, &tightened))

	// Immediately after calling `map_set_camera_settings`, limits are stored in
	// the snapshot while the camera is still easing from its previous pose.
	{
		mid_snap := map_snapshot(&map_)
		defer map_snapshot_destroy(&mid_snap)
		testing.expect_value(t, mid_snap.camera_settings.max_pitch, Pitch_Limit(20.0))
		testing.expect_value(t, mid_snap.camera_settings.bearing, BEARING_LIMIT_NORTH_UP)
	}

	// Halfway through the 400ms linear ease, pitch and bearing are midway.
	set_time(&map_, after(start, 200))
	half := snapshot_camera(&map_)
	testing.expectf(t, half.pitch > 25.0 && half.pitch < 50.0, "expected mid-ease pitch, got %v", half.pitch)
	testing.expectf(t, half.bearing > 10.0 && half.bearing < 50.0, "expected mid-ease bearing, got %v", half.bearing)

	// At the end of the ease, camera rests inside the tightened limits.
	set_time(&map_, after(start, 400))
	end := snapshot_camera(&map_)
	testkit.expect_abs_diff_eq(t, end.pitch, 20.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, end.bearing, 0.0, epsilon = 1e-6)

	// An unrelated bearing-only ease started mid-way through a pitch-settling
	// ease preserves the settling pitch animation instead of snapping it.
	p_start := after(start, 400)
	unwrap(
		t,
		map_set_camera_settings(
			&map_,
			&Camera_Settings_Options{max_pitch = Pitch_Limit(60.0), bearing = free_bearing},
		),
	)
	map_jump_to(&map_, &Camera_Options{zoom = 14.0, pitch = 55.0, bearing = 0.0})
	unwrap(
		t,
		map_set_camera_settings(
			&map_,
			&Camera_Settings_Options{max_pitch = Pitch_Limit(20.0), animation = linear(400 * time.Millisecond)},
		),
	)
	set_time(&map_, after(p_start, 200))
	map_update_camera(
		&map_,
		&Camera_Update{mode = .Ease, camera = {bearing = 30.0}, animation = linear(200 * time.Millisecond)},
	)
	// Pitch must not snap to 20° when the bearing ease starts.
	mid_p := snapshot_camera(&map_).pitch
	testing.expectf(t, mid_p > 30.0 && mid_p < 45.0, "bearing ease snapped settling pitch to %v", mid_p)
	set_time(&map_, after(p_start, 400))
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).pitch, 20.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).bearing, 30.0, epsilon = 1e-6)

	// Non-animated spatial tightening publishes a renderer update (via `map_jump_to`)
	// when it moves an out-of-bounds center.
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{bounds = mln_style.LAT_LNG_BOUNDS_WORLD}))
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 0.0), zoom = 12.0})
	gen_before := shown(&map_).update_generation
	confined := mln_style.lat_lng_bounds_hull(ll(10.0, 10.0), ll(20.0, 20.0))
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{bounds = confined}))
	after_spatial := shown(&map_)
	testing.expect(t, after_spatial.camera.center.lat >= 10.0 - 1e-6)
	testing.expectf(
		t,
		after_spatial.update_generation > gen_before,
		"immediate spatial set_bounds must publish a renderer update",
	)
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{bounds = mln_style.LAT_LNG_BOUNDS_WORLD}))

	// Tightening geographic bounds in default `.Height_Only` mode eases an
	// out-of-bounds center smoothly instead of snapping, and cancelling an
	// animated limit tightening settles the camera inside the stored limits.
	start2 := after(p_start, 400)
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 0.0), zoom = 12.0})
	spatial := Camera_Settings_Options {
		bounds    = confined,
		min_zoom  = 14.0,
		animation = linear(400 * time.Millisecond),
	}
	unwrap(t, map_set_camera_settings(&map_, &spatial))
	set_time(&map_, after(start2, 200))
	mid_bounds := snapshot_camera(&map_)
	testing.expectf(
		t,
		mid_bounds.center.lat > 1.0 && mid_bounds.center.lat < 9.5,
		"expected mid-ease latitude, got %v",
		mid_bounds.center.lat,
	)
	testing.expectf(
		t,
		mid_bounds.zoom > 12.1 && mid_bounds.zoom < 13.9,
		"expected mid-ease zoom, got %v",
		mid_bounds.zoom,
	)
	map_cancel_transitions(&map_)
	settled := snapshot_camera(&map_)
	testing.expectf(t, settled.center.lat >= 10.0 - 1e-6, "lat=%v", settled.center.lat)
	testing.expectf(t, settled.zoom >= 14.0 - 1e-6, "zoom=%v", settled.zoom)

	// Animated limit tightening cancels stale in-flight animations rather than
	// letting them compose alongside the settling ease outside the new limits.
	start3 := after(start2, 200)
	loosened := Camera_Settings_Options {
		bounds    = mln_style.LAT_LNG_BOUNDS_WORLD,
		min_zoom  = 0.0,
		max_pitch = Pitch_Limit(60.0),
		bearing   = free_bearing,
	}
	unwrap(t, map_set_camera_settings(&map_, &loosened))
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 0.0), zoom = 5.0, pitch = 40.0, bearing = 0.0})
	map_update_camera(
		&map_,
		&Camera_Update {
			mode = .Ease,
			camera = {zoom = 8.0, bearing = 45.0},
			animation = linear(600 * time.Millisecond),
		},
	)
	all_tightened := tightened
	all_tightened.max_zoom = 5.0
	unwrap(t, map_set_camera_settings(&map_, &all_tightened))
	for step in 1 ..= 6 {
		set_time(&map_, after(start3, step * 100))
		cam := snapshot_camera(&map_)
		testing.expectf(t, cam.zoom <= 5.0 + 1e-6, "step %v: stale zoom ease leaked: %v", step, cam.zoom)
		testkit.expect_abs_diff_eq(t, cam.bearing, 0.0, epsilon = 1e-6)
		if step == 2 {
			testing.expectf(t, cam.pitch > 25.0 && cam.pitch < 35.0, "expected mid-ease pitch, got %v", cam.pitch)
		}
	}
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).pitch, 20.0, epsilon = 1e-6)

	// Animated `.Width_And_Height` from another world copy rebases to copy 0
	// without starting a 360° animation and still publishes a renderer update.
	unwrap(
		t,
		map_set_camera_settings(
			&map_,
			&Camera_Settings_Options{bounds = mln_style.LAT_LNG_BOUNDS_INFINITE, constrain_mode = .Height_Only},
		),
	)
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 370.0), zoom = 3.0})
	gen_before = shown(&map_).update_generation
	rebasing := Camera_Settings_Options {
		constrain_mode = .Width_And_Height,
		animation = Animation_Options{duration = 400 * time.Millisecond},
	}
	unwrap(t, map_set_camera_settings(&map_, &rebasing))
	after_rebase := shown(&map_)
	testkit.expect_abs_diff_eq(t, after_rebase.camera.center.lon, 10.0, epsilon = 1e-6)
	testing.expect(t, !after_rebase.transition_in_progress)
	testing.expect(t, after_rebase.update_generation > gen_before)

	// Enabling `.Width_And_Height` with animation mid-ease shifts the surviving path too.
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{constrain_mode = .Height_Only}))
	map_jump_to(&map_, &Camera_Options{center = ll(0.0, 370.0), zoom = 3.0})
	start4 := after(start3, 800)
	set_time(&map_, start4)
	map_update_camera(
		&map_,
		&Camera_Update {
			mode = .Ease,
			camera = {center = ll(0.0, 380.0)},
			animation = {duration = 400 * time.Millisecond},
		},
	)
	unwrap(t, map_set_camera_settings(&map_, &rebasing))
	set_time(&map_, after(start4, 400))
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).center.lon, 20.0, epsilon = 1e-6)
}

// A style that draws the globe below zoom 5 and Mercator from it.
GLOBE_BELOW_5 :: `{"version":8,"sources":{},"layers":[],"projection":{"type":["step",["zoom"],"vertical-perspective",5,"mercator"]}}`

// Tightening `min_zoom` with animation across a globe-to-Mercator projection
// switch preserves a legal negative high-latitude globe zoom at the start
// instead of snapping to Mercator's z=0 floor.
@(test)
map__tests__map_snapshot__set_bounds_animation_preserves_negative_zoom_across_projection_change :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(512, 512), &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, GLOBE_BELOW_5)
	map_process_events(&map_)
	map_jump_to(&map_, &Camera_Options{center = ll(60.0, 0.0), zoom = -0.75})
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).zoom, -0.75, epsilon = 1e-6)

	start := hold_frame_clock(&map_)
	unwrap(
		t,
		map_set_camera_settings(
			&map_,
			&Camera_Settings_Options{min_zoom = 8.0, animation = linear(400 * time.Millisecond)},
		),
	)

	// Immediately after starting, zoom stays near -0.75 instead of snapping to 0.
	at_start := snapshot_camera(&map_).zoom
	testing.expectf(t, at_start < -0.5, "snapped at start: %v", at_start)
	set_time(&map_, after(start, 20))
	early := snapshot_camera(&map_).zoom
	testing.expectf(t, early < 0.0, "early settling frame snapped past 0: %v", early)
	set_time(&map_, after(start, 200))
	mid := snapshot_camera(&map_).zoom
	testing.expectf(t, mid > 1.0 && mid < 7.0, "expected mid-ease zoom, got %v", mid)
	set_time(&map_, after(start, 400))
	end := shown(&map_)
	testing.expect(t, !end.globe_rendering)
	testkit.expect_abs_diff_eq(t, end.camera.zoom, 8.0, epsilon = 1e-6)
}

// Tightening `max_zoom` across a Mercator-to-globe projection switch resolves
// the destination projection before clamping pitch so high-latitude globe
// apparent zoom preserves a legal pitch (both immediately and animated).
@(test)
map__tests__map_snapshot__set_bounds_mercator_to_globe_preserves_legal_globe_pitch :: proc(t: ^testing.T) {
	testkit.begin(t)
	for animated in ([2]bool{false, true}) {
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		map_ := map_(options_of_size(512, 512), &run_loop)
		defer map_destroy(&map_)
		map_load_style_json(&map_, GLOBE_BELOW_5)
		map_process_events(&map_)
		curve := Pitch_Limit_Curve {
			low_zoom   = 5.0,
			high_zoom  = 6.0,
			low_pitch  = 0.0,
			high_pitch = 60.0,
			curve      = mln_style.CUBIC_BEZIER_INTERPOLATOR_LINEAR,
		}
		unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{max_pitch = Pitch_Limit(curve)}))
		map_jump_to(&map_, &Camera_Options{center = ll(60.0, 0.0), zoom = 6.0, pitch = 30.0})
		testing.expect(t, !shown(&map_).globe_rendering)
		testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).pitch, 30.0, epsilon = 1e-6)

		start := hold_frame_clock(&map_)
		tightened := Camera_Settings_Options {
			max_zoom = 4.9,
		}
		if animated {
			tightened.animation = Animation_Options {
				duration = 300 * time.Millisecond,
			}
		}
		unwrap(t, map_set_camera_settings(&map_, &tightened))
		if animated {
			set_time(&map_, after(start, 300))
		}
		end := shown(&map_)
		testing.expect(t, end.globe_rendering)
		testkit.expect_abs_diff_eq(t, end.camera.zoom, 4.9, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, end.camera.pitch, 30.0, epsilon = 1e-6)
	}
}

// Tightening geographic bounds on a globe moves the center without applying
// latitude-compensation zoom inflation (both immediately and animated).
@(test)
map__tests__map_snapshot__set_bounds_moving_globe_center_preserves_resolved_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	for animated in ([2]bool{false, true}) {
		run_loop := queue_make(struct {})
		defer queue_destroy(&run_loop)
		map_ := map_(options_of_size(512, 512), &run_loop)
		defer map_destroy(&map_)
		map_load_style_json(
			&map_,
			`{"version":8,"sources":{},"layers":[],"projection":{"type":"vertical-perspective"}}`,
		)
		map_process_events(&map_)
		map_jump_to(&map_, &Camera_Options{center = ll(60.0, 0.0), zoom = 5.0})
		testing.expect(t, shown(&map_).globe_rendering)

		start := hold_frame_clock(&map_)
		tightened := Camera_Settings_Options {
			bounds = mln_style.lat_lng_bounds_hull(ll(-1.0, -10.0), ll(1.0, 10.0)),
		}
		if animated {
			tightened.animation = Animation_Options {
				duration = 300 * time.Millisecond,
			}
		}
		unwrap(t, map_set_camera_settings(&map_, &tightened))
		if animated {
			set_time(&map_, after(start, 300))
		}
		end := snapshot_camera(&map_)
		testkit.expect_abs_diff_eq(t, end.center.lat, 1.0, epsilon = 1e-4)
		testkit.expect_abs_diff_eq(t, end.zoom, 5.0, epsilon = 1e-5)
	}
}

// `map_jump_to` crossing from globe to Mercator preserves bearing and pitch
// that are legal at the destination zoom instead of discarding them at the
// pre-jump zoom during projection installation.
@(test)
map__tests__map_snapshot__jump_to_globe_to_mercator_preserves_legal_destination_orientation :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(512, 512), &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, GLOBE_BELOW_5)
	map_process_events(&map_)
	// At lat=60°, z=4.9 on globe has apparent zoom ~5.9 (> 5.5, pitch ceiling
	// ~6.1°), so 45° bearing and 5° pitch are legal (whereas Mercator z=4.9
	// would lock bearing to 0° and clamp pitch to ~2.5°).
	map_jump_to(&map_, &Camera_Options{center = ll(60.0, 0.0), zoom = 4.9, bearing = 45.0, pitch = 5.0})
	testing.expect(t, shown(&map_).globe_rendering)
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).bearing, 45.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).pitch, 5.0, epsilon = 1e-6)

	// Jumping to Mercator z=6.0 with only `zoom` specified preserves both 45°
	// bearing and 5° pitch (both legal at Mercator z=6.0).
	map_jump_to(&map_, &Camera_Options{zoom = 6.0})
	landed := shown(&map_)
	testing.expect(t, !landed.globe_rendering)
	testkit.expect_abs_diff_eq(t, landed.camera.zoom, 6.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, landed.camera.bearing, 45.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, landed.camera.pitch, 5.0, epsilon = 1e-6)
}

// Leaving the globe for Mercator mid-animation drops apparent zoom at high
// latitude; the map's update enforces the new projection's bearing limit before
// publishing the Mercator frame.
@(test)
map__tests__map_snapshot__projection_switch_to_mercator_enforces_bearing_limit_on_published_frame :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(512, 512), &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, GLOBE_BELOW_5)
	map_process_events(&map_)
	// At 60° latitude, z=4.9 on the globe has apparent zoom ~5.9 (> 5.5), so
	// 45° bearing is legal before the switch to Mercator at z=5.0.
	map_jump_to(&map_, &Camera_Options{center = ll(60.0, 0.0), zoom = 4.9, bearing = 45.0})
	testing.expect(t, shown(&map_).globe_rendering)
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).bearing, 45.0, epsilon = 1e-6)

	start := hold_frame_clock(&map_)
	map_update_camera(
		&map_,
		&Camera_Update {
			mode = .Ease,
			camera = {zoom = 6.0, bearing = 45.0},
			animation = linear(1100 * time.Millisecond),
		},
	)
	saw_mercator_below_lock := false
	for step in 1 ..= 11 {
		set_time(&map_, after(start, step * 100))
		snap := shown(&map_)
		if !snap.globe_rendering && snap.camera.zoom < BEARING_LIMIT_DEFAULT_LOCKED_BELOW_ZOOM {
			saw_mercator_below_lock = true
			testkit.expect_abs_diff_eq(t, snap.camera.bearing, 0.0, epsilon = 1e-6)
		}
	}
	testing.expectf(t, saw_mercator_below_lock, "expected Mercator frames below z=5.5")
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).bearing, 45.0, epsilon = 1e-6)

	// An interactive ease ending right on the globe-to-Mercator switch at
	// z=5.0 starts the 300 ms smooth return ease instead of snapping north.
	gest_start := after(start, 1200)
	set_time(&map_, gest_start)
	map_jump_to(&map_, &Camera_Options{center = ll(60.0, 0.0), zoom = 4.9, bearing = 45.0})
	map_update_camera(
		&map_,
		&Camera_Update {
			mode = .Ease,
			camera = {zoom = 5.0},
			animation = linear(200 * time.Millisecond),
			phase = .Begin,
		},
	)
	set_time(&map_, after(gest_start, 200))
	at_switch := shown(&map_)
	testing.expect(t, !at_switch.globe_rendering)
	testkit.expect_abs_diff_eq(t, at_switch.camera.bearing, 45.0, epsilon = 1e-6)

	set_time(&map_, after(gest_start, 450))
	mid_return := snapshot_camera(&map_).bearing
	testing.expectf(
		t,
		mid_return > 1.0 && mid_return < 44.0,
		"expected smooth bearing return on Mercator, got %v",
		mid_return,
	)

	set_time(&map_, after(gest_start, 850))
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).bearing, 0.0, epsilon = 1e-6)

	// Reverse direction: easing interactively from Mercator z=5.6 to globe
	// z=5.4 at latitude 60° (style switching at z=5.5) lands on globe with
	// apparent zoom ~6.4 (> 5.5), so no northward return ease starts.
	map_load_style_json(
		&map_,
		`{"version":8,"sources":{},"layers":[],"projection":{"type":["step",["zoom"],"vertical-perspective",5.5,"mercator"]}}`,
	)
	map_process_events(&map_)
	rev_start := after(gest_start, 900)
	set_time(&map_, rev_start)
	map_jump_to(&map_, &Camera_Options{center = ll(60.0, 0.0), zoom = 5.6, bearing = 45.0})
	testing.expect(t, !shown(&map_).globe_rendering)
	map_update_camera(
		&map_,
		&Camera_Update {
			mode = .Ease,
			camera = {zoom = 5.4},
			animation = linear(200 * time.Millisecond),
			phase = .Begin,
		},
	)
	set_time(&map_, after(rev_start, 200))
	landed := shown(&map_)
	testing.expect(t, landed.globe_rendering)
	testkit.expect_abs_diff_eq(t, landed.camera.bearing, 45.0, epsilon = 1e-6)
	set_time(&map_, after(rev_start, 550))
	testkit.expect_abs_diff_eq(t, snapshot_camera(&map_).bearing, 45.0, epsilon = 1e-6)
}

// A minimum zoom on the globe keeps a lower zoom that the center's latitude
// allows, where the globe shows more of the world at each zoom.
@(test)
map__tests__map_snapshot__a_globes_minimum_zoom_keeps_a_lower_zoom_its_latitude_allows :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(256, 256), &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, `{"version":8,"projection":{"type":"vertical-perspective"},"sources":{},"layers":[]}`)
	map_process_events(&map_)
	map_jump_to(&map_, &Camera_Options{center = ll(70.0, 0.0), zoom = -1.5})
	testkit.expect_abs_diff_eq(t, -1.5, snapshot_camera(&map_).zoom, epsilon = 1e-9)

	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{min_zoom = 0.0}))
	testkit.expect_abs_diff_eq(t, -1.5, snapshot_camera(&map_).zoom, epsilon = 1e-9)
}

@(test)
map__tests__map_snapshot__generation_grows_with_each_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	assert_changed :: proc(
		t: ^testing.T,
		map_: ^Map,
		last: ^u64,
		changed: bool,
		what: string,
		loc := #caller_location,
	) {
		generation := map_.generation
		snapshot := map_snapshot(map_)
		defer map_snapshot_destroy(&snapshot)
		testing.expect_value(t, snapshot.generation, generation, loc)
		if changed {
			testing.expectf(t, generation > last^, "%s kept the generation", what, loc = loc)
		} else {
			testing.expectf(t, generation == last^, "%s changed the generation", what, loc = loc)
		}
		last^ = generation
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(256, 256), &run_loop)
	defer map_destroy(&map_)

	last := map_.generation
	{
		snapshot := map_snapshot(&map_)
		defer map_snapshot_destroy(&snapshot)
	}
	assert_changed(t, &map_, &last, false, "reading")

	map_jump_to(&map_, &Camera_Options{zoom = 3.0})
	assert_changed(t, &map_, &last, true, "jump_to")
	tile := snapshot_tile(&map_)
	tile.lod_zoom_tolerance = 2.0
	map_set_tile_settings(&map_, &tile)
	assert_changed(t, &map_, &last, true, "set_tile_settings")
	map_set_tile_settings(&map_, &tile)
	assert_changed(t, &map_, &last, false, "set_tile_settings to the same settings")
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{min_pitch = 10.0}))
	assert_changed(t, &map_, &last, true, "set_bounds")
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{}))
	assert_changed(t, &map_, &last, false, "set_bounds with no limits")
	map_load_style_json(&map_, `{"version":8,"sources":{},"layers":[]}`)
	assert_changed(t, &map_, &last, true, "load_json")
	map_set_free_camera_options(&map_, &Free_Camera_Options{position = [3]f64{0.4, 0.4, 0.1}})
	assert_changed(t, &map_, &last, true, "set_free_camera_options")
}

// A source changes through the style that the map shares, as a host's
// command changes it: the map counts the change once it handles the
// style's report.
@(test)
map__tests__map_snapshot__a_source_that_reloads_its_description_changes_the_generation :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(256, 256), &run_loop)
	defer map_destroy(&map_)
	waker := support.arc_closure_create(queue_downgrade(&run_loop), proc(env: rawptr) {
			if upgraded, ok := weak_queue_upgrade((^Weak_Queue(struct {}))(env)); ok {
				defer queue_destroy(&upgraded)
				queue_wake(&upgraded)
			}
		}, weak_queue_destroy)
	map_set_waker(&map_, waker)
	map_load_style_json(
		&map_,
		`{"version":8,"sources":{"points":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},"layers":[]}`,
	)
	// The source indexes its GeoJSON in the background.
	map_process_events(&map_)
	for !map_style_loaded(&map_) {
		queue_park(&run_loop)
		map_process_events(&map_)
	}
	generation := map_.generation

	{
		edit := map_edit_style(&map_)
		unwrap(t, mln_style.style_apply(edit.style, mln_style.geo_json_source_type_set_url("points", "http://points")))
	}
	testing.expect(t, !map_style_loaded(&map_))
	testing.expect(t, map_.generation > generation)
}

// The times that a reader woke. Crosses threads.
Wakes :: struct {
	using arc: support.Arc,
	count:     u64, // atomic
}

// A reader of `map_`'s updates, and the times that it woke. Free them with
// `update_reader_destroy` and `support.arc_release`.
count_wakes :: proc(map_: ^Map) -> (reader: Update_Reader, wakes: ^Wakes) {
	reader = map_update_reader(map_)
	wakes = support.arc_create(Wakes{})
	waker := support.arc_closure_create(support.arc_clone(wakes), proc(env: rawptr) {
		counter := (^^Wakes)(env)^
		sync.atomic_add_explicit(&counter.count, 1, .Seq_Cst)
	}, proc(env: ^^Wakes) {
		support.arc_release(env^)
	})
	update_reader_set_waker(&reader, waker)
	return reader, wakes
}

// Free the update with `update_destroy`.
latest :: proc(map_: ^Map) -> (update: Update, ok: bool) {
	reader := map_update_reader(map_)
	defer update_reader_destroy(&reader)
	return update_reader_latest(&reader)
}

@(test)
map__tests__map_snapshot__update_generation_counts_the_updates_published :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(256, 256), &run_loop)
	defer map_destroy(&map_)
	before := map_update_generation(&map_)
	reader, wakes := count_wakes(&map_)
	defer support.arc_release(wakes)
	defer update_reader_destroy(&reader)

	map_jump_to(&map_, &Camera_Options{zoom = 2.0})
	tile := snapshot_tile(&map_)
	tile.prefetch_zoom_delta = 1
	map_set_tile_settings(&map_, &tile)
	published := sync.atomic_load_explicit(&wakes.count, .Seq_Cst)
	testing.expect(t, published >= 2)
	testing.expect_value(t, map_update_generation(&map_), before + published)
	testing.expect_value(t, shown(&map_).update_generation, map_update_generation(&map_))
	update, has_update := latest(&map_)
	defer update_destroy(&update)
	if !testing.expect(t, has_update, "an update") {
		return
	}
	testing.expect_value(t, update.generation, map_update_generation(&map_))
	testing.expect_value(t, update.parameters.prefetch_zoom_delta, 1)
}

@(test)
map__tests__map_snapshot__a_static_map_changes_without_publishing_updates :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	options := options_of_size(256, 256)
	options.map_mode = .Static
	map_ := map_(options, &run_loop)
	defer map_destroy(&map_)
	reader, wakes := count_wakes(&map_)
	defer support.arc_release(wakes)
	defer update_reader_destroy(&reader)

	before := map_snapshot(&map_)
	defer map_snapshot_destroy(&before)
	map_jump_to(&map_, &Camera_Options{zoom = 2.0})
	changed := map_snapshot(&map_)
	defer map_snapshot_destroy(&changed)
	testing.expect(t, changed.generation > before.generation)
	testing.expect_value(t, changed.update_generation, 0)
	testing.expect_value(t, sync.atomic_load_explicit(&wakes.count, .Seq_Cst), 0)
	update, has_update := latest(&map_)
	defer update_destroy(&update)
	testing.expect(t, !has_update)
}

@(test)
map__tests__map_snapshot__projection_from_a_view_matches_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	options := options_of_size(400, 300)
	options.scale_factor = 1.5
	map_ := map_(options, &run_loop)
	defer map_destroy(&map_)
	// Bounds past the antimeridian keep the center's copy of the world, which
	// the view keeps too.
	bounds := mln_style.lat_lng_bounds_hull(ll(-20.0, 170.0), ll(20.0, 200.0))
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{bounds = bounds}))
	map_jump_to(
		&map_,
		&Camera_Options{center = ll(5.0, 185.0), zoom = 4.0, bearing = 15.0, pitch = 30.0, focus = Focus{0.4, 0.6}},
	)
	map_set_viewport_options(&map_, &Viewport_Options{padding = insets(0.0, 40.0, 0.0, 0.0)})

	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	view := &snapshot.view
	testing.expect(t, view.camera.center.lon > 180.0)
	projection := unwrap(t, view_converter_from_view(view))
	defer view_converter_destroy(&projection)
	lat_lngs := [3]mln_style.Lat_Lng{ll(5.0, 185.0), ll(-10.0, 178.0), ll(12.0, -170.0)}
	for &lat_lng in lat_lngs {
		expected := map_pixel_for_lat_lng(&map_, &lat_lng).point
		actual := view_converter_pixel_for_lat_lng(&projection, &lat_lng).point
		testkit.expect_abs_diff_eq(t, actual.x, expected.x, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, actual.y, expected.y, epsilon = 1e-6)
	}

	engine_view := unwrap(t, map_view_to_view(view))
	defer view_destroy(&engine_view)
	round_trip := view_map_view(&engine_view, view.extent.scale_factor)
	defer map_view_destroy(&round_trip)
	testing.expect_value(t, round_trip.extent, view.extent)
	testing.expect_value(t, round_trip.viewport, view.viewport)
	testkit.expect_abs_diff_eq(t, round_trip.camera.center.lat, view.camera.center.lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, round_trip.camera.center.lon, view.camera.center.lon, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, round_trip.camera.zoom, view.camera.zoom, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, round_trip.camera.bearing, view.camera.bearing, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, round_trip.camera.pitch, view.camera.pitch, epsilon = 1e-9)
	testing.expect_value(t, round_trip.camera.focus, view.camera.focus)

	_, err := view_converter_lat_lng_for_pixel(&projection, &Screen_Coordinate{220.0, 150.0}, .Unwrapped)
	testing.expect(t, err == nil)
}

@(test)
map__tests__map_snapshot__projection_from_a_view_rejects_views_no_map_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(256, 256), &run_loop)
	defer map_destroy(&map_)
	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	valid, valid_err := view_converter_from_view(&snapshot.view)
	defer view_converter_destroy(&valid)
	testing.expect(t, valid_err == nil)

	invalid := [11]proc(view: ^Map_View) {
		proc(view: ^Map_View) {view.camera.zoom = math.nan_f64()},
		proc(view: ^Map_View) {view.camera.zoom = 26.0},
		proc(view: ^Map_View) {view.camera.pitch = -181.0},
		proc(view: ^Map_View) {view.camera.fov = 170.0},
		proc(view: ^Map_View) {view.camera.focus.x = math.nan_f64()},
		proc(view: ^Map_View) {view.camera.focus.y = 1.5},
		proc(view: ^Map_View) {view.viewport.padding.left = -1.0},
		proc(view: ^Map_View) {view.viewport.frustum_offset.top = math.INF_F64},
		proc(view: ^Map_View) {view.extent.size = {0, 256}},
		proc(view: ^Map_View) {view.extent.scale_factor = 0.0},
		proc(view: ^Map_View) {
			view.viewport.camera_projection = Camera_Projection_Oblique{{math.nan_f64(), 0.0}}
		},
	}
	for change_view, index in invalid {
		changed := map_view_clone(&snapshot.view)
		defer map_view_destroy(&changed)
		change_view(&changed)
		converter, err := view_converter_from_view(&changed)
		defer view_converter_destroy(&converter)
		testing.expectf(t, err != nil && err.kind == .Invalid_Argument, "view %v", index)
	}
}

@(test)
map__tests__map_snapshot__projection_from_a_globe_view_matches_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(400, 300), &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, `{"version":8,"sources":{},"layers":[],"projection":{"type":"globe"}}`)
	map_process_events(&map_)
	// The globe lets the zoom fall below 0 toward a pole, and the center past
	// Mercator's latitudes.
	map_jump_to(&map_, &Camera_Options{center = ll(87.0, 40.0), zoom = -0.5, bearing = 20.0, pitch = 10.0})
	map_set_globe_pan_mode(&map_, .Trackball)

	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	testing.expect(t, snapshot.globe_rendering)
	testing.expect_value(t, snapshot.camera_settings.globe_pan_mode, Globe_Pan_Mode.Trackball)
	view := &snapshot.view
	vertical_perspective := view_projection_vertical_perspective()
	defer view_projection_destroy(&vertical_perspective)
	testing.expect(t, view_projection_equal(&view.projection, &vertical_perspective))
	testing.expectf(t, view.camera.zoom < 0.0 && view.camera.center.lat > 85.0, "%v", view.camera)

	projection := unwrap(t, view_converter_from_view(view))
	defer view_converter_destroy(&projection)
	testing.expect_value(t, view_converter_camera(&projection), view.camera)
	far_side := ll(-60.0, -140.0)
	testing.expect(t, map_is_location_occluded(&map_, &far_side))
	lat_lngs := [3]mln_style.Lat_Lng{ll(87.0, 40.0), ll(60.0, 100.0), far_side}
	for &lat_lng in lat_lngs {
		expected := map_pixel_for_lat_lng(&map_, &lat_lng).point
		actual := view_converter_pixel_for_lat_lng(&projection, &lat_lng).point
		testkit.expect_abs_diff_eq(t, actual.x, expected.x, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, actual.y, expected.y, epsilon = 1e-6)
		testing.expectf(
			t,
			view_converter_is_location_occluded(&projection, &lat_lng) == map_is_location_occluded(&map_, &lat_lng),
			"%v",
			lat_lng,
		)
	}

	// Resolving a `globe` definition against the registry at the view's zoom
	// matches the map.
	registry_ := map_.style.style.registry
	globe := mln_style.projection_definition_make("globe")
	defer mln_style.projection_definition_destroy(&globe)
	named := view^
	named.projection = unwrap(t, view_projection_from_definition(&globe, view.camera.zoom, registry_))
	defer view_projection_destroy(&named.projection)
	named_converter := unwrap(t, view_converter_from_view(&named))
	defer view_converter_destroy(&named_converter)
	testing.expect_value(
		t,
		view_converter_pixel_for_lat_lng(&named_converter, &far_side).point,
		view_converter_pixel_for_lat_lng(&projection, &far_side).point,
	)
	flat := view^
	flat.projection = view_projection_mercator()
	defer view_projection_destroy(&flat.projection)
	flat_converter, flat_err := view_converter_from_view(&flat)
	defer view_converter_destroy(&flat_converter)
	testing.expect(t, flat_err != nil, "Mercator has no zoom below 0")
	between := mln_style.projection_definition_between("vertical-perspective", "mercator", math.nan_f64())
	defer mln_style.projection_definition_destroy(&between)
	nan, nan_err := view_projection_from_definition(&between, view.camera.zoom, registry_)
	defer view_projection_destroy(&nan)
	testing.expect(t, nan_err != nil && nan_err.kind == .Invalid_Argument)
}

// Clamping a globe's center latitude to `.Screen` bounds re-evaluates the
// local zoom floor at the clamped latitude, and the published view
// round-trips through `view_converter_from_view`.
@(test)
map__tests__map_snapshot__screen_bounded_globe_view_round_trips_through_converter :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(96, 96), &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, `{"version":8,"sources":{},"layers":[],"projection":{"type":"globe"}}`)
	map_process_events(&map_)
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{max_pitch = Pitch_Limit(60.0)}))
	map_jump_to(&map_, &Camera_Options{center = ll(70.0, 0.0), zoom = -1.0, pitch = 60.0})
	free_camera := view_free_camera_options(&map_.transform.state.view)
	bounded := Camera_Settings_Options {
		bounds         = mln_style.lat_lng_bounds_hull(ll(-80.0, -150.0), ll(80.0, 150.0)),
		constrain_mode = .Screen,
		max_pitch      = Pitch_Limit(60.0),
	}
	unwrap(t, map_set_camera_settings(&map_, &bounded))
	map_set_free_camera_options(&map_, &free_camera)
	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	view := &snapshot.view
	domain := transform_state_domain(&map_.transform.state)
	local_min := camera_domain_zoom(&domain, view.camera.center.lat, true).rest_min
	testing.expectf(
		t,
		view.camera.zoom >= local_min - 1e-9,
		"expected zoom %v >= local floor %v at %v",
		view.camera.zoom,
		local_min,
		view.camera,
	)
	converter := unwrap(t, view_converter_from_view(view))
	defer view_converter_destroy(&converter)
	testing.expect_value(t, view_converter_camera(&converter), view.camera)
}

@(test)
map__tests__map_snapshot__feel_only_set_camera_settings_succeeds_when_resized_viewport_exceeds_max_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(options_of_size(256, 256), &run_loop)
	defer map_destroy(&map_)
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{constrain_mode = .Height_Only, max_zoom = 0.0}))
	// Resizing taller raises the Mercator `.Height_Only` screen-zoom floor above 0.0.
	unwrap(t, map_resize(&map_, Logical_Extent{size = {1024, 1024}, scale_factor = 1.0}))

	detents := CAMERA_DETENTS_DEFAULT
	detents.zoom = DETENT_ZOOM
	detents.pitch = DETENT_PITCH
	notches := CAMERA_NOTCHES_NONE
	notches.zoom = slice.clone_to_dynamic([]Notch{{spacing = 1.0, offset = 0.0, kind = 3}})
	defer camera_notches_destroy(&notches)
	feel := Camera_Settings_Options {
		detents  = detents,
		notches  = camera_notches_clone(&notches),
		momentum = CAMERA_MOMENTUM_NONE,
	}
	defer camera_settings_options_destroy(&feel)
	unwrap(t, map_set_camera_settings(&map_, &feel))

	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	settings := &snapshot.camera_settings
	testing.expect_value(t, settings.detents, detents)
	testing.expect(t, camera_notches_equal(settings.notches, &notches))
	testing.expect_value(t, settings.momentum, CAMERA_MOMENTUM_NONE)
}
