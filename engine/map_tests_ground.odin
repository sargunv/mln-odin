#+test
package mln_engine

// How the camera stands on the terrain its renderer drew, and how the map's
// updates carry that ground back to the renderer, which completes a frame only
// of an update whose camera stands as it would on its newest.

import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(private)
STYLE :: `{
    "version": 8,
    "center": [10, 20],
    "zoom": 3,
    "terrain": {"source": "dem"},
    "sources": {"dem": {"type": "raster-dem", "tiles": ["dem/{z}/{x}/{y}.png"]}},
    "layers": []
}`

// Ground of the same height everywhere, nil where the heights are still
// loading.
@(private = "file")
Flat :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	height:    Maybe(f64),
	min:       f64,
}

@(private = "file", rodata)
flat_vtable := Elevation_VTable {
	at         = flat_at,
	min_at     = flat_min_at,
	surface_at = flat_surface_at,
	range      = flat_range,
}

@(private = "file")
flat_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return container_of(self, Flat, "elevation").height.?
}

@(private = "file")
flat_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return container_of(self, Flat, "elevation").min, true
}

@(private = "file")
flat_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return container_of(self, Flat, "elevation").height.? or_else 0.0, true
}

@(private = "file")
flat_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	height := container_of(self, Flat, "elevation").height.? or_else 0.0
	return height, height, true
}

// Sea level, with a plateau `height` meters high south of the world's `y`
// (Web Mercator at zoom 0), which only the surface shows.
@(private)
Plateau :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	y:         f64,
	height:    f64,
}

@(private = "file", rodata)
plateau_vtable := Elevation_VTable {
	at         = plateau_at,
	min_at     = plateau_min_at,
	surface_at = plateau_surface_at,
	range      = plateau_range,
}

// A new strong reference from `allocator`; release it with `elevation_release`.
@(private, require_results)
plateau_create :: proc(y, height: f64, allocator := context.allocator) -> ^Elevation {
	self := support.arc_create(Plateau{y = y, height = height}, allocator)
	self.elevation = {
		owner  = &self.arc,
		vtable = &plateau_vtable,
	}
	return &self.elevation
}

@(private = "file")
plateau_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return 0.0, true
}

@(private = "file")
plateau_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return 0.0, true
}

@(private = "file")
plateau_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	plateau := container_of(self, Plateau, "elevation")
	if world.y > plateau.y {
		return plateau.height, true
	}
	return 0.0, true
}

@(private = "file")
plateau_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	plateau := container_of(self, Plateau, "elevation")
	return support.min_num(plateau.height, 0.0), support.max_num(plateau.height, 0.0), true
}

// Ground that rises `rise` meters for each unit of Web Mercator x at zoom
// 0 east of `x`, where it is `height` meters high, with a floor of
// `height` under every center.
@(private)
Slope :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	x:         f64,
	height:    f64,
	rise:      f64,
}

@(private = "file", rodata)
slope_vtable := Elevation_VTable {
	at         = slope_at,
	min_at     = slope_min_at,
	surface_at = slope_surface_at,
	range      = slope_range,
}

// A new strong reference from `allocator`; release it with `elevation_release`.
@(private, require_results)
slope_create :: proc(x, height, rise: f64, allocator := context.allocator) -> ^Elevation {
	self := support.arc_create(Slope{x = x, height = height, rise = rise}, allocator)
	self.elevation = {
		owner  = &self.arc,
		vtable = &slope_vtable,
	}
	return &self.elevation
}

@(private = "file")
slope_height :: proc(self: ^Slope, world: [2]f64) -> f64 {
	return self.height + self.rise * (support.rem_euclid(world.x, 1.0) - self.x)
}

@(private = "file")
slope_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	wrapped := mln_style.lat_lng_wrapped(location)
	return slope_height(container_of(self, Slope, "elevation"), world(&wrapped)), true
}

@(private = "file")
slope_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return container_of(self, Slope, "elevation").height, true
}

@(private = "file")
slope_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return slope_height(container_of(self, Slope, "elevation"), world), true
}

@(private = "file")
slope_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	slope := container_of(self, Slope, "elevation")
	west := slope.height - slope.rise * slope.x
	east := slope.height + slope.rise * (1.0 - slope.x)
	return support.min_num(west, east), support.max_num(west, east), true
}

// A new strong reference from `allocator`; release it with `elevation_release`.
@(private, require_results)
flat :: proc(height: Maybe(f64), min_: f64, allocator := context.allocator) -> ^Elevation {
	self := support.arc_create(Flat{height = height, min = min_}, allocator)
	self.elevation = {
		owner  = &self.arc,
		vtable = &flat_vtable,
	}
	return &self.elevation
}

// The `n`th of a run of grounds that never settles: each is new, 100 m
// high for an even `n` and 200 m for an odd one. Release it with
// `elevation_release`.
@(private = "file", require_results)
restless :: proc(n: int) -> ^Elevation {
	return flat(100.0 if n % 2 == 0 else 200.0, 100.0)
}

// The event that tells of `elevation`, of which it takes a reference of its
// own. For a ground that only the event holds, a test writes
// `Renderer_Event_Terrain_Elevation(flat(..))`, which takes over the one
// reference.
@(private, require_results)
ground_event :: proc(elevation: ^Elevation) -> Renderer_Event {
	return Renderer_Event_Terrain_Elevation(elevation_retain(elevation))
}

// Free it with `map_destroy`.
@(private = "file", require_results)
map_ :: proc(mode: Map_Mode, run_loop: ^Queue(struct {})) -> Map {
	file_source := stub_file_source_on_queue(run_loop, .Asynchronous)
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = mode
	self := test_map(&file_source.file_source, options)
	map_load_style_json(&self, STYLE)
	map_process_events(&self)
	return self
}

// A 512 by 512 map of `style` that may pitch up to 180 degrees. Returns memory
// from `allocator`; free it with `map_destroy`.
@(private, require_results)
pitchable :: proc(style: string, run_loop: ^Queue(struct {}), allocator := context.allocator) -> Map {
	file_source := stub_file_source_on_queue(run_loop, .Asynchronous, allocator)
	options := MAP_OPTIONS_DEFAULT
	options.size = {512, 512}
	self := test_map(&file_source.file_source, options, allocator)
	map_load_style_json(&self, style)
	map_process_events(&self)
	err := map_set_camera_settings(&self, &Camera_Settings_Options{max_pitch = Pitch_Limit(f64(180.0))})
	fmt.assertf(err == nil, "the map takes a pitch of 180 degrees")
	return self
}

// Where `location` is in Web Mercator at zoom 0.
@(private, require_results)
world :: proc(location: ^mln_style.Lat_Lng) -> [2]f64 {
	return mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, location)
}

// Hands `event` to the map as its renderer would, and has the map handle it.
// Takes ownership of `event`.
@(private)
report :: proc(self: ^Map, event: Renderer_Event) {
	events := map_renderer_events(self)
	defer event_queue_destroy(&events)
	event_queue_push(&events, event)
	map_process_events(self)
}

// The center's altitude and the floor of the view's planes.
@(private, require_results)
tests_ground :: proc(self: ^Map) -> (altitude: f64, floor: Maybe(f64)) {
	view := &self.transform.state.view
	return view_center_altitude(view), view_terrain_min_elevation(view)
}

// Whether the map's latest update carries `elevation` as its ground, or none
// for nil.
@(private = "file", require_results)
carries :: proc(self: ^Map, elevation: ^Elevation) -> bool {
	reader := map_update_reader(self)
	defer update_reader_destroy(&reader)
	update, ok := update_reader_latest(&reader)
	fmt.assertf(ok, "an update")
	defer update_destroy(&update)
	return update.parameters.elevation == elevation
}

// The `update_id` of the map's latest update.
@(private = "file", require_results)
latest_update :: proc(self: ^Map) -> Update_Id {
	reader := map_update_reader(self)
	defer update_reader_destroy(&reader)
	update, ok := update_reader_latest(&reader)
	if !ok {
		return {}
	}
	defer update_destroy(&update)
	return update.parameters.update_id
}

// The still image request numbered `n`.
@(private = "file", require_results)
still :: proc(n: u64) -> Still_Image_Id {
	fmt.assertf(n != 0, "requests number from 1")
	return Still_Image_Id(n)
}

// The report of a frame in `mode` of the update `update_id`, of the still
// image `still_image`, or of none (0).
@(private = "file", require_results)
frame :: proc(mode: Render_Mode, still_image: Still_Image_Id, update_id: Update_Id) -> Renderer_Event {
	return Renderer_Event_Render_Frame_Finished {
		mode = mode,
		repaint = Repaint_Idle{},
		placement_changed = false,
		still_image = still_image,
		update_id = update_id,
		stats = mln_gfx.shared_rendering_stats_create({}),
		error = nil,
	}
}

// Reports a frame of the map's latest update in `mode`, of the still image
// `still_image`, or of none (0).
@(private = "file")
report_frame :: proc(self: ^Map, mode: Render_Mode, still_image: Still_Image_Id) {
	update_id := latest_update(self)
	report(self, frame(mode, still_image, update_id))
}

@(private = "file", require_results)
camera_events :: proc(events: []Map_Event) -> int {
	count := 0
	for event in events {
		#partial switch _ in event {
		case Map_Event_Camera_Will_Change, Map_Event_Camera_Did_Change:
			count += 1
		}
	}
	return count
}

// What the tests count among the map's events since the last drain.
@(private = "file")
Drained :: struct {
	// How many tell of a camera's change (`camera_events`).
	camera: int,
	// How many are `Map_Event_Idle`.
	idle:   int,
}

// Counts what `map_drain_events` gives, and frees it.
@(private = "file")
drain :: proc(self: ^Map) -> Drained {
	events := map_drain_events(self)
	defer {
		support.destroy_all(events[:], map_event_destroy)
		delete(events, context.allocator)
	}
	drained := Drained {
		camera = camera_events(events),
	}
	for event in events {
		if _, ok := event.(Map_Event_Idle); ok {
			drained.idle += 1
		}
	}
	return drained
}

// Fails unless `tests_ground` gives `altitude` and `floor`.
@(private = "file")
expect_ground :: proc(
	t: ^testing.T,
	self: ^Map,
	altitude: f64,
	floor: Maybe(f64),
	what := "the ground",
	loc := #caller_location,
) {
	actual_altitude, actual_floor := tests_ground(self)
	testing.expectf(
		t,
		actual_altitude == altitude && actual_floor == floor,
		"%s: expected %v and %v, got %v and %v",
		what,
		altitude,
		floor,
		actual_altitude,
		actual_floor,
		loc = loc,
	)
}

// A number a test compares, NaN for nil, which passes no comparison.
@(private = "file", require_results)
number :: proc(value: Maybe(f64)) -> f64 {
	return value.? or_else math.nan_f64()
}

@(private = "file")
remove_terrain :: proc(t: ^testing.T, self: ^Map, loc := #caller_location) {
	edit := map_edit_style(self)
	testing.expect(t, mln_style.style_apply(edit.style, mln_style.Edit_Set_Terrain{}) == nil, loc = loc)
}

// A camera at rest stands on the ground under its center, which the
// update that answers the ground shows, without camera events. One that an
// animation moves keeps its altitude, though the planes fit the terrain,
// until it comes to rest.
@(test)
map__tests__ground__a_camera_at_rest_stands_on_the_ground_and_a_moving_one_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(.Continuous, &run_loop)
	defer map_destroy(&map_)
	drain(&map_)

	updates := map_update_generation(&map_)
	ground := flat(500.0, 300.0)
	defer elevation_release(ground)
	report(&map_, ground_event(ground))
	expect_ground(t, &map_, 500.0, 300.0)
	testing.expectf(t, updates + 1 == map_update_generation(&map_), "the answer's update")
	testing.expect(t, carries(&map_, ground))
	testing.expect_value(t, drain(&map_).camera, 0)

	map_update_camera(
		&map_,
		&Camera_Update{mode = .Ease, camera = {zoom = 10.0}, animation = {duration = 60 * time.Second}},
	)
	report(&map_, Renderer_Event_Terrain_Elevation(flat(800.0, 700.0)))
	altitude, floor := tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, altitude, 500.0, epsilon = 1e-6)
	testing.expect_value(t, floor, Maybe(f64)(700.0))

	map_cancel_transitions(&map_)
	altitude, _ = tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, altitude, 800.0, epsilon = 1e-6)
}

// The terrain moves a camera at rest without camera events, whatever moves
// it: ground that loads, changes or stops drawing under it, the clamp
// turned on, and the style dropping its terrain. Hosts see those moves in
// the snapshot.
@(test)
map__tests__ground__ground_at_rest_emits_no_camera_events :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(.Continuous, &run_loop)
	defer map_destroy(&map_)
	drain(&map_)
	silent :: proc(t: ^testing.T, self: ^Map, altitude: f64, what: string, loc := #caller_location) {
		actual, _ := tests_ground(self)
		testing.expectf(t, altitude == actual, "%s: expected %v m, got %v m", what, altitude, actual, loc = loc)
		testing.expectf(t, drain(self).camera == 0, "%s", what, loc = loc)
	}

	report(&map_, Renderer_Event_Terrain_Elevation(flat(500.0, 300.0)))
	silent(t, &map_, 500.0, "ground that loads")
	report(&map_, Renderer_Event_Terrain_Elevation(flat(800.0, 700.0)))
	silent(t, &map_, 800.0, "ground that changes")
	report(&map_, Renderer_Event_Terrain_Elevation(flat(0.0, 0.0)))
	silent(t, &map_, 0.0, "ground drawn flat")
	_, floor := tests_ground(&map_)
	testing.expectf(t, floor == 0.0, "ground drawn flat floors the view at sea level")
	report(&map_, Renderer_Event_Terrain_Elevation(flat(800.0, 700.0)))
	silent(t, &map_, 800.0, "ground that rises again")
	report(&map_, Renderer_Event_Terrain_Elevation(flat(nil, 0.0)))
	silent(t, &map_, 800.0, "ground that loads again")
	map_set_center_clamped_to_ground(&map_, false)
	report(&map_, Renderer_Event_Terrain_Elevation(flat(200.0, 100.0)))
	silent(t, &map_, 800.0, "unclamped ground")
	map_set_center_clamped_to_ground(&map_, true)
	silent(t, &map_, 200.0, "the clamp turned on")
	report(&map_, Renderer_Event_Terrain_Elevation(nil))
	silent(t, &map_, 0.0, "ground that stops drawing")
	report(&map_, Renderer_Event_Terrain_Elevation(flat(500.0, 300.0)))
	silent(t, &map_, 500.0, "ground that draws again")
	remove_terrain(t, &map_)
	silent(t, &map_, 0.0, "the style's terrain dropped")
}

// The map answers each new ground the renderer tells of with an update
// that carries it, though the camera doesn't move: the renderer completes
// a frame only of an update that carries its ground. Ground the map
// already holds, which the renderer tells of again for an update that was
// in flight, gets no update.
@(test)
map__tests__ground__each_ground_gets_an_update_that_carries_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	for mode in ([?]Map_Mode{.Continuous, .Static}) {
		mode_name := map_mode_debug_names[mode]
		map_ := map_(mode, &run_loop)
		defer map_destroy(&map_)
		if mode == .Static {
			testing.expect(t, map_request_still_image(&map_) == nil)
		}
		first := flat(500.0, 300.0)
		defer elevation_release(first)
		report(&map_, ground_event(first))
		testing.expectf(t, carries(&map_, first), "%v", mode_name)

		updates := map_update_generation(&map_)
		same := flat(500.0, 300.0)
		defer elevation_release(same)
		report(&map_, ground_event(same))
		expect_ground(t, &map_, 500.0, 300.0, fmt.tprintf("%v: nothing moved", mode_name))
		testing.expectf(t, updates + 1 == map_update_generation(&map_), "%v", mode_name)
		testing.expectf(t, carries(&map_, same), "%v", mode_name)
		report(&map_, ground_event(same))
		testing.expectf(t, updates + 1 == map_update_generation(&map_), "%v: the ground it holds", mode_name)

		report(&map_, Renderer_Event_Terrain_Elevation(nil))
		testing.expectf(t, carries(&map_, nil), "%v", mode_name)
		report(&map_, Renderer_Event_Terrain_Elevation(nil))
		testing.expectf(t, updates + 2 == map_update_generation(&map_), "%v: no ground again", mode_name)
	}
}

// With its center unclamped, the camera keeps the altitude it was given,
// and the planes still fit the terrain.
@(test)
map__tests__ground__an_unclamped_center_keeps_its_altitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(.Continuous, &run_loop)
	defer map_destroy(&map_)
	map_set_center_clamped_to_ground(&map_, false)
	map_jump_to(&map_, &Camera_Options{center_altitude = 2000.0})
	report(&map_, Renderer_Event_Terrain_Elevation(flat(500.0, 300.0)))
	altitude, floor := tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, altitude, 2000.0, epsilon = 1e-6)
	testing.expect_value(t, floor, Maybe(f64)(300.0))

	// Clamping it again stands it on the ground.
	map_set_center_clamped_to_ground(&map_, true)
	expect_ground(t, &map_, 500.0, 300.0)
}

// A change of the padding that keeps the picture, over terrain that clamps
// the center, makes the ground drawn at the new focal point the center: it
// stays where it drew, and the center stands on it.
@(test)
map__tests__ground__a_padding_change_that_keeps_the_picture_centers_the_ground_drawn_at_the_new_focal_point :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	start := terrain_camera_start()
	slope := slope_create(world(&start).x, 1000.0, 1e7)
	defer elevation_release(slope)
	map_, _ := map_over(slope, &run_loop)
	defer map_destroy(&map_)
	// The visible area is 312 by 412 pixels, 200 from the left edge.
	focal := sc(200.0 + 0.5 * 312.0, 0.5 * 412.0)
	view := &map_.transform.state.view
	hit, hit_ok := view_ground_at_pixel(view, &focal, slope)
	testing.expectf(t, hit_ok, "ground at the new focal point")
	testing.expectf(t, hit.height > view_center_altitude(view) + 100.0, "the ground there rises above the center")

	map_set_viewport_options(
		&map_,
		&Viewport_Options {
			padding = Edge_Insets{top = 0.0, left = 200.0, bottom = 100.0, right = 0.0},
			padding_keep = .Picture,
		},
	)
	view = &map_.transform.state.view
	drawn := terrain_camera_pixel(view, hit.world, hit.height)
	testkit.expect_abs_diff_eq(t, focal.x, drawn.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, focal.y, drawn.y, epsilon = 1e-6)
	expect_present(t, elevation_at(slope, view_center(view, .Wrapped)), view_center_altitude(view))
}

// Once terrain stops drawing, the planes fit the flat map and a clamped
// center goes back to sea level, once: an altitude the camera takes while
// the clamp is off stays once it is on again.
@(test)
map__tests__ground__the_camera_returns_to_sea_level_once_terrain_stops :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(.Continuous, &run_loop)
	defer map_destroy(&map_)
	report(&map_, Renderer_Event_Terrain_Elevation(flat(500.0, 300.0)))
	state := transform_state_clone(&map_.transform.state)
	defer transform_state_destroy(&state)
	transform_state_set_terrain_min_elevation(&state, nil)
	transform_state_set_center_altitude(&state, 0.0)
	flat_view := &state.view

	report(&map_, Renderer_Event_Terrain_Elevation(nil))
	expect_ground(t, &map_, 0.0, nil)
	testing.expect(t, view_equal(flat_view, &map_.transform.state.view))

	map_set_center_clamped_to_ground(&map_, false)
	map_jump_to(&map_, &Camera_Options{center_altitude = 100.0})
	map_set_center_clamped_to_ground(&map_, true)
	map_trigger_repaint(&map_)
	altitude, _ := tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, altitude, 100.0, epsilon = 1e-6)
}

// A still map that waits for no still image publishes no update, but its
// camera stands on the ground all the same, and the next still image's
// first update carries it.
@(test)
map__tests__ground__a_still_map_between_images_stands_on_the_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(.Static, &run_loop)
	defer map_destroy(&map_)
	ground := flat(500.0, 300.0)
	defer elevation_release(ground)
	report(&map_, ground_event(ground))
	expect_ground(t, &map_, 500.0, 300.0)
	testing.expect(t, map_request_still_image(&map_) == nil)
	testing.expect(t, carries(&map_, ground))
	report(&map_, Renderer_Event_Terrain_Elevation(nil))
	expect_ground(t, &map_, 0.0, nil)
}

// Only a complete frame ends a still image or leaves a continuous map
// idle: the renderer reports one of an update that carries an earlier
// ground as partial.
@(test)
map__tests__ground__a_partial_frame_ends_no_still_and_no_idle :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	still_map := map_(.Static, &run_loop)
	defer map_destroy(&still_map)
	testing.expect(t, map_request_still_image(&still_map) == nil)
	report_frame(&still_map, .Partial, still(1))
	_, ended := map_take_still_image(&still_map)
	testing.expect(t, !ended)
	report_frame(&still_map, .Full, still(1))
	err: mln_style.Error
	err, ended = map_take_still_image(&still_map)
	testing.expect(t, ended && err == nil)

	map_ := map_(.Continuous, &run_loop)
	defer map_destroy(&map_)
	drain(&map_)
	report_frame(&map_, .Partial, 0)
	testing.expect(t, drain(&map_).idle == 0)
	report_frame(&map_, .Full, 0)
	testing.expect(t, drain(&map_).idle > 0)
}

// A continuous map goes idle only on a frame of its last update. A frame
// that took in new ground, or a tile's data whose wake reaches the map
// late, reports it before it finishes, and the map answers with an
// update: the frame, complete as it is, leaves that update to draw, and
// the update's frame leaves the map idle, once.
@(test)
map__tests__ground__a_continuous_map_goes_idle_only_on_a_frame_of_its_last_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(.Continuous, &run_loop)
	defer map_destroy(&map_)
	Case :: struct {
		what:     string,
		taken_in: Renderer_Event,
	}
	cases := [2]Case {
		{"new ground", Renderer_Event_Terrain_Elevation(flat(0.0, 0.0))},
		{"a late wake", Renderer_Event_Invalidate{}},
	}
	for c in cases {
		report_frame(&map_, .Full, 0)
		testing.expectf(t, drain(&map_).idle == 1, "the map isn't idle before %s", c.what)
		drawn := latest_update(&map_)
		events := map_renderer_events(&map_)
		defer event_queue_destroy(&events)
		event_queue_push(&events, c.taken_in)
		event_queue_push(&events, frame(.Full, 0, drawn))
		map_process_events(&map_)
		testing.expectf(t, drawn != latest_update(&map_), "the map answers %s with an update", c.what)
		testing.expectf(t, drain(&map_).idle == 0, "idle on a frame before the answer to %s", c.what)
		answer := latest_update(&map_)
		report_frame(&map_, .Full, 0)
		testing.expectf(t, drain(&map_).idle == 1, "the answer to %s leaves the map idle", c.what)
		testing.expectf(t, answer == latest_update(&map_), "the idle map asks for another frame after %s", c.what)
	}
}

// A camera whose ground changes with each move stops following it after
// eight moves in a still image, though the map still answers each ground
// with an update that carries it, so the renderer completes the image.
@(test)
map__tests__ground__a_still_image_stops_following_ground_that_never_settles :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(.Static, &run_loop)
	defer map_destroy(&map_)
	testing.expect(t, map_request_still_image(&map_) == nil)
	altitudes: [20]f64
	for n in 0 ..< 20 {
		updates := map_update_generation(&map_)
		ground := restless(n)
		defer elevation_release(ground)
		report(&map_, ground_event(ground))
		testing.expectf(t, updates + 1 == map_update_generation(&map_), "an answer to each")
		testing.expect(t, carries(&map_, ground))
		altitudes[n], _ = tests_ground(&map_)
	}
	moves: [20]f64
	for &move, n in moves {
		move = 100.0 if n < 8 && n % 2 == 0 else 200.0
	}
	testing.expect_value(t, altitudes, moves)
	report_frame(&map_, .Full, still(1))
	err, ended := map_take_still_image(&map_)
	testing.expect(t, ended && err == nil)

	// The next still image follows the ground again.
	testing.expect(t, map_request_still_image(&map_) == nil)
	report(&map_, Renderer_Event_Terrain_Elevation(restless(0)))
	altitude, _ := tests_ground(&map_)
	testing.expect_value(t, altitude, 100.0)
}

// A style that drops its terrain while a still image waits takes the
// camera back to the flat map at once, before the renderer has drawn the
// style without terrain, and its updates carry no ground.
@(test)
map__tests__ground__a_style_without_terrain_lets_go_of_the_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(.Static, &run_loop)
	defer map_destroy(&map_)
	testing.expect(t, map_request_still_image(&map_) == nil)
	ground := flat(500.0, 300.0)
	defer elevation_release(ground)
	report(&map_, ground_event(ground))
	expect_ground(t, &map_, 500.0, 300.0)

	remove_terrain(t, &map_)
	expect_ground(t, &map_, 0.0, nil)
	testing.expect(t, carries(&map_, nil))
	// A ground the renderer sent before it drew the flat map doesn't ground
	// the camera again.
	report(&map_, ground_event(ground))
	expect_ground(t, &map_, 0.0, nil)
	testing.expect(t, carries(&map_, nil))
}

// A still image that used up its moves on ground that never settles still
// goes back to the flat map once terrain stops drawing.
@(test)
map__tests__ground__the_camera_returns_to_sea_level_after_a_still_image_used_its_moves :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(.Static, &run_loop)
	defer map_destroy(&map_)
	testing.expect(t, map_request_still_image(&map_) == nil)
	for n in 0 ..< 10 {
		report(&map_, Renderer_Event_Terrain_Elevation(restless(n)))
	}
	altitude, _ := tests_ground(&map_)
	testing.expect(t, altitude > 0.0)
	report(&map_, Renderer_Event_Terrain_Elevation(nil))
	expect_ground(t, &map_, 0.0, nil)
	testing.expect(t, carries(&map_, nil))
}

// An animation of the pitch alone eases the altitude onto ground that
// lands under the center, by its end, rather than jumping onto it. One of
// the altitude alone, which the clamp decides, has nothing to animate: it
// ends at once, with the center on the ground.
@(test)
map__tests__ground__a_pitch_animation_eases_onto_ground_that_lands :: proc(t: ^testing.T) {
	testkit.begin(t)
	animate :: proc(self: ^Map, camera: Camera_Options) {
		map_update_camera(
			self,
			&Camera_Update{mode = .Ease, camera = camera, animation = {duration = 60 * time.Second}},
		)
		map_trigger_repaint(self)
	}
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(.Continuous, &run_loop)
	defer map_destroy(&map_)
	report(&map_, Renderer_Event_Terrain_Elevation(flat(500.0, 300.0)))
	animate(&map_, Camera_Options{center_altitude = 2000.0})
	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	testing.expectf(t, !snapshot.transition_in_progress, "the altitude alone")
	altitude, floor := tests_ground(&map_)
	testing.expectf(t, altitude == 500.0, "the altitude alone: %v m", altitude)

	animate(&map_, Camera_Options{pitch = 40.0})
	report(&map_, Renderer_Event_Terrain_Elevation(flat(800.0, 700.0)))
	altitude, floor = tests_ground(&map_)
	testing.expect_value(t, floor, Maybe(f64)(700.0))
	testing.expectf(
		t,
		altitude >= 500.0 && altitude < 501.0,
		"a minute's pitch heads for the ground slowly: %v",
		altitude,
	)

	map_cancel_transitions(&map_)
	altitude, _ = tests_ground(&map_)
	testkit.expect_abs_diff_eq(t, altitude, 800.0, epsilon = 1e-6)
}

// A jump that would put the eye below sea level before the renderer drew
// any ground raises it to sea level by pitch and zoom, with the eye where
// it was across the ground and the center where the jump put it.
@(test)
map__tests__ground__a_jump_below_sea_level_before_any_ground_looks_from_sea_level :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := pitchable(STYLE, &run_loop)
	defer map_destroy(&map_)
	center := ll(47.34487, 11.52517)
	map_jump_to(&map_, &Camera_Options{center = center, zoom = 13.0, pitch = 95.0, center_altitude = 0.0})
	camera := transform_state_camera_options(&map_.transform.state)
	testkit.expect_abs_diff_eq(t, 90.0, number(camera.pitch), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(
		t,
		13.0 + libc.log2(1.0 / math.sin(math.to_radians(f64(95.0)))),
		number(camera.zoom),
		epsilon = 1e-9,
	)
	moved := view_center(&map_.transform.state.view, .Unwrapped)
	expect_near(t, center, moved, 1e-9)
	testing.expect_value(t, camera.center_altitude, Maybe(f64)(0.0))
}

// Compares a location's latitude and longitude, in degrees.
@(private = "file")
expect_near :: proc(t: ^testing.T, expected, actual: mln_style.Lat_Lng, epsilon: f64, loc := #caller_location) {
	testkit.expect_abs_diff_eq(t, expected.lat, actual.lat, epsilon = epsilon, loc = loc)
	testkit.expect_abs_diff_eq(t, expected.lon, actual.lon, epsilon = epsilon, loc = loc)
}

// A jump that would put the eye, or the near plane, into raised ground is
// raised by pitch and zoom until both clear it, keeping the center, its
// altitude and the bearing. The eye would be about 2,300 m below the
// plateau.
@(test)
map__tests__ground__a_jump_into_raised_ground_keeps_the_eye_above_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := pitchable(STYLE, &run_loop)
	defer map_destroy(&map_)
	map_set_center_clamped_to_ground(&map_, false)
	center := ll(20.0, 10.0)
	plateau := plateau_create(world(&center).y + 1e-6, 4000.0)
	defer elevation_release(plateau)
	report(&map_, ground_event(plateau))
	jump := Camera_Options {
		center          = center,
		zoom            = 14.0,
		pitch           = 70.0,
		bearing         = 30.0,
		center_altitude = 500.0,
	}
	map_jump_to(&map_, &jump)

	view := &map_.transform.state.view
	eye := view_eye_position(view)
	testing.expectf(t, eye.z >= (elevation_surface_at(plateau, eye.xy) or_else math.nan_f64()), "the eye at %v", eye)
	// The raises only approach the ground: they leave the near plane less
	// than a thousandth of a pixel short, out of sight.
	tolerance := view_meters_per_pixel(view) / 1000.0
	for point in view_near_plane_points(view) {
		testing.expectf(
			t,
			point.z >= (elevation_surface_at(plateau, point.xy) or_else math.nan_f64()) - tolerance,
			"the near plane at %v",
			point,
		)
	}
	camera := transform_state_camera_options(&map_.transform.state)
	testing.expectf(t, number(camera.pitch) < 70.0 && number(camera.zoom) < 14.0, "%v", camera)
	moved := view_center(view, .Unwrapped)
	expect_near(t, center, moved, 1e-9)
	testing.expect_value(t, camera.center_altitude, Maybe(f64)(500.0))
	testkit.expect_abs_diff_eq(t, 30.0, number(camera.bearing), epsilon = 1e-9)
}

// Without terrain, a jump keeps the pitch it was given, though the eye is
// below sea level.
@(test)
map__tests__ground__without_terrain_a_pitch_95_jump_stays_at_95 :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := pitchable(`{"version": 8, "sources": {}, "layers": []}`, &run_loop)
	defer map_destroy(&map_)
	map_jump_to(&map_, &Camera_Options{zoom = 13.0, pitch = 95.0})
	testing.expect(t, view_eye_position(&map_.transform.state.view).z < 0.0)
	camera := transform_state_camera_options(&map_.transform.state)
	testkit.expect_abs_diff_eq(t, 95.0, number(camera.pitch), epsilon = 1e-9)
	testing.expect_value(t, camera.zoom, Maybe(f64)(13.0))
}

// Ground that loads above the eye of a camera at rest, or above its near
// plane, as under a camera that a jump placed before any ground drew,
// raises the eye by pitch and zoom without camera events, keeping the
// eye's place across the ground, the bearing and the center on the ground
// under it. The eye would be about 2,500 m below the plateau. Once clear,
// the camera stays where it is.
@(test)
map__tests__ground__ground_that_loads_over_a_resting_eye_raises_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	for mode in ([?]Map_Mode{.Continuous, .Static}) {
		mode_name := map_mode_debug_names[mode]
		map_ := map_(mode, &run_loop) if mode == .Static else pitchable(STYLE, &run_loop)
		defer map_destroy(&map_)
		if mode == .Static {
			testing.expect(t, map_request_still_image(&map_) == nil)
		}
		center := ll(20.0, 10.0)
		map_jump_to(&map_, &Camera_Options{center = center, zoom = 14.0, pitch = 60.0, bearing = 30.0})
		drain(&map_)
		eye := view_eye_position(&map_.transform.state.view)

		plateau := plateau_create(world(&center).y + 1e-6, 4000.0)
		defer elevation_release(plateau)
		report(&map_, ground_event(plateau))

		view := view_clone(&map_.transform.state.view)
		defer view_destroy(&view)
		raised := view_eye_position(&view)
		testing.expectf(
			t,
			raised.z >= (elevation_surface_at(plateau, raised.xy) or_else math.nan_f64()),
			"%v: the eye at %v",
			mode_name,
			raised,
		)
		tolerance := view_meters_per_pixel(&view) / 1000.0
		for point in view_near_plane_points(&view) {
			testing.expectf(
				t,
				point.z >= (elevation_surface_at(plateau, point.xy) or_else math.nan_f64()) - tolerance,
				"%v: the near plane at %v",
				mode_name,
				point,
			)
		}
		testkit.expect_abs_diff_eq(t, eye.xy, raised.xy, epsilon = 1e-12)
		camera := transform_state_camera_options(&map_.transform.state)
		testing.expectf(t, number(camera.pitch) < 60.0 && number(camera.zoom) < 14.0, "%v: %v", mode_name, camera)
		testkit.expect_abs_diff_eq(t, 30.0, number(camera.bearing), epsilon = 1e-9)
		moved := view_center(&view, .Unwrapped)
		expect_near(t, center, moved, 1e-9)
		testing.expectf(t, camera.center_altitude == 0.0, "%v", mode_name)
		testing.expectf(t, drain(&map_).camera == 0, "%v", mode_name)

		map_trigger_repaint(&map_)
		testing.expectf(t, view_equal(&view, &map_.transform.state.view), "%v", mode_name)
	}
}

// A resting eye that ground raised lowers again, back to the zoom and
// pitch that the camera was given, once the ground under its center rises
// to clear it: the camera comes to stand where the ground it ends on puts
// it, whatever order that ground loaded in. A still image then shows the
// camera that was asked for.
@(test)
map__tests__ground__a_raised_resting_eye_lowers_again_once_the_ground_clears_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	center := ll(20.0, 10.0)
	camera := Camera_Options {
		center  = center,
		zoom    = 14.0,
		pitch   = 60.0,
		bearing = 30.0,
	}
	for mode in ([?]Map_Mode{.Continuous, .Static}) {
		mode_name := map_mode_debug_names[mode]
		new_map :: proc(t: ^testing.T, mode: Map_Mode, run_loop: ^Queue(struct {}), camera: ^Camera_Options) -> Map {
			self: Map
			if mode == .Static {
				self = map_(mode, run_loop)
				err := map_set_camera_settings(&self, &Camera_Settings_Options{max_pitch = Pitch_Limit(f64(60.0))})
				testing.expect(t, err == nil)
			} else {
				self = pitchable(STYLE, run_loop)
			}
			if mode == .Static {
				testing.expect(t, map_request_still_image(&self) == nil)
			}
			map_jump_to(&self, camera)
			return self
		}
		landed := flat(4000.0, 4000.0)
		defer elevation_release(landed)

		// The ground toward the eye loads first, while the center's is at sea
		// level, and raises the eye.
		map_ := new_map(t, mode, &run_loop, &camera)
		defer map_destroy(&map_)
		report(&map_, Renderer_Event_Terrain_Elevation(plateau_create(world(&center).y + 1e-6, 4000.0)))
		raised := transform_state_camera_options(&map_.transform.state)
		testing.expectf(t, number(raised.pitch) < 60.0 && number(raised.zoom) < 14.0, "%v: %v", mode_name, raised)

		// The center's ground lands on the plateau too, with the eye clear
		// of it at the camera that was asked for.
		report(&map_, ground_event(landed))
		lowered := transform_state_camera_options(&map_.transform.state)
		testkit.expect_abs_diff_eq(t, 60.0, number(lowered.pitch), epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, 14.0, number(lowered.zoom), epsilon = 1e-9)
		testing.expectf(t, lowered.center_altitude == 4000.0, "%v", mode_name)

		// As where the ground loaded at once, but for rounding.
		direct := new_map(t, mode, &run_loop, &camera)
		defer map_destroy(&direct)
		report(&direct, ground_event(landed))
		eye :: proc(self: ^Map) -> [3]f64 {
			return view_eye_position(&self.transform.state.view)
		}
		testkit.expect_abs_diff_eq(t, eye(&direct), eye(&map_), epsilon = 1e-6)
	}
}

// Sea level with a ledge `height` meters high under every center, and a
// plateau `plateau` meters high south of the world's `y` (Web Mercator at
// zoom 0), which only the surface shows.
@(private = "file")
Ledge :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	y:         f64,
	height:    f64,
	plateau:   f64,
}

@(private = "file", rodata)
ledge_vtable := Elevation_VTable {
	at         = ledge_at,
	min_at     = ledge_min_at,
	surface_at = ledge_surface_at,
	range      = ledge_range,
}

@(private = "file")
ledge_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return container_of(self, Ledge, "elevation").height, true
}

@(private = "file")
ledge_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return container_of(self, Ledge, "elevation").height, true
}

@(private = "file")
ledge_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	ledge := container_of(self, Ledge, "elevation")
	if world.y > ledge.y {
		return ledge.plateau, true
	}
	return ledge.height, true
}

@(private = "file")
ledge_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	ledge := container_of(self, Ledge, "elevation")
	return ledge.height, ledge.plateau, true
}

// Ground that stops drawing while the style keeps its terrain takes a
// clamped center back to sea level, and a resting eye that ground raised
// is placed again from the camera that was asked for: the ground under the
// center changed.
@(test)
map__tests__ground__a_raised_resting_eye_is_placed_again_once_the_ground_stops_drawing :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := pitchable(STYLE, &run_loop)
	defer map_destroy(&map_)
	center := ll(20.0, 10.0)
	map_jump_to(&map_, &Camera_Options{center = center, zoom = 14.0, pitch = 60.0})
	ledge := support.arc_create(Ledge{y = world(&center).y + 1e-6, height = 500.0, plateau = 4500.0})
	defer support.arc_release(ledge)
	ledge.elevation = {
		owner  = &ledge.arc,
		vtable = &ledge_vtable,
	}
	report(&map_, ground_event(&ledge.elevation))
	raised := transform_state_camera_options(&map_.transform.state)
	testing.expectf(t, number(raised.zoom) < 14.0, "%v", raised)
	testing.expect_value(t, raised.center_altitude, Maybe(f64)(500.0))

	report(&map_, Renderer_Event_Terrain_Elevation(nil))
	placed := transform_state_camera_options(&map_.transform.state)
	testing.expect_value(t, placed.center_altitude, Maybe(f64)(0.0))
	testkit.expect_abs_diff_eq(t, 14.0, number(placed.zoom), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 60.0, number(placed.pitch), epsilon = 1e-9)
}

// Sea level whose surface hasn't drawn yet: the heights under the center
// are known, and the ground around it shows nothing.
@(private = "file")
Undrawn :: struct {
	using arc: support.Arc,
	elevation: Elevation,
}

@(private = "file", rodata)
undrawn_vtable := Elevation_VTable {
	at         = undrawn_at,
	min_at     = undrawn_min_at,
	surface_at = undrawn_surface_at,
	range      = undrawn_range,
}

@(private = "file")
undrawn_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return 0.0, true
}

@(private = "file")
undrawn_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return 0.0, true
}

@(private = "file")
undrawn_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return 0, false
}

@(private = "file")
undrawn_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return 0.0, 0.0, true
}

// A 512 by 512 map at zoom 14 and pitch 60 over the center, whose eye a
// plateau toward it raised, and the zoom and pitch the plateau left. Free the
// map with `map_destroy`.
@(private = "file", require_results)
raised_by_a_plateau :: proc(run_loop: ^Queue(struct {})) -> (self: Map, zoom_and_pitch: [2]f64) {
	self = pitchable(STYLE, run_loop)
	center := ll(20.0, 10.0)
	map_jump_to(&self, &Camera_Options{center = center, zoom = 14.0, pitch = 60.0})
	report(&self, Renderer_Event_Terrain_Elevation(plateau_create(world(&center).y + 1e-6, 4000.0)))
	raised := transform_state_camera_options(&self.transform.state)
	fmt.assertf(number(raised.zoom) < 14.0 && number(raised.pitch) < 60.0, "%v", raised)
	return self, {number(raised.zoom), number(raised.pitch)}
}

// The zoom and pitch of the map's camera.
@(private = "file", require_results)
zoom_and_pitch :: proc(self: ^Map) -> [2]f64 {
	camera := transform_state_camera_options(&self.transform.state)
	return {number(camera.zoom), number(camera.pitch)}
}

// Ground still loading under the eye of the camera that was asked for
// shows nothing about whether that camera clears it, and leaves a resting
// eye that ground raised where it is, as the ground under the camera's own
// moves would otherwise swing it up and down. Once the ground there is
// known to clear it, the camera that was asked for comes back.
@(test)
map__tests__ground__a_raised_resting_eye_lowers_only_on_ground_known_to_clear_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_, raised := raised_by_a_plateau(&run_loop)
	defer map_destroy(&map_)

	undrawn := support.arc_create(Undrawn{})
	defer support.arc_release(undrawn)
	undrawn.elevation = {
		owner  = &undrawn.arc,
		vtable = &undrawn_vtable,
	}
	report(&map_, ground_event(&undrawn.elevation))
	testing.expect_value(t, zoom_and_pitch(&map_), raised)

	report(&map_, Renderer_Event_Terrain_Elevation(flat(0.0, 0.0)))
	lowered := zoom_and_pitch(&map_)
	testkit.expect_abs_diff_eq(t, 14.0, lowered[0], epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 60.0, lowered[1], epsilon = 1e-9)
}

// Turning the clamp off leaves a resting eye that ground still reaches
// raised as far as the ground needs.
@(test)
map__tests__ground__unclamping_a_raised_resting_eye_keeps_the_raise_its_ground_needs :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_, raised := raised_by_a_plateau(&run_loop)
	defer map_destroy(&map_)
	map_set_center_clamped_to_ground(&map_, false)
	map_trigger_repaint(&map_)
	kept := zoom_and_pitch(&map_)
	testkit.expect_abs_diff_eq(t, raised[0], kept[0], epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, raised[1], kept[1], epsilon = 1e-9)
}

// A style that drops its terrain gives a resting eye that only the terrain
// raised the zoom and pitch it was asked for again.
@(test)
map__tests__ground__a_raised_resting_eye_lowers_once_the_terrain_goes :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_, _ := raised_by_a_plateau(&run_loop)
	defer map_destroy(&map_)
	testing.expect(t, map_set_size(&map_, {513, 512}) == nil)
	remove_terrain(t, &map_)
	lowered := zoom_and_pitch(&map_)
	testkit.expect_abs_diff_eq(t, 14.0, lowered[0], epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 60.0, lowered[1], epsilon = 1e-9)
}

// Ground whose drawn surface is `drawn`, as a raised camera's coarser
// tiles draw it, and whose finest loaded DEM data is `finest`.
@(private = "file")
Coarse :: struct {
	using arc: support.Arc,
	elevation: Elevation,
	drawn:     ^Elevation, // Strong.
	finest:    ^Elevation, // Strong.
}

@(private = "file", rodata)
coarse_vtable := Elevation_VTable {
	at           = coarse_at,
	ground_at    = coarse_ground_at,
	min_at       = coarse_min_at,
	surface_at   = coarse_surface_at,
	clearance_at = coarse_clearance_at,
	range        = coarse_range,
}

// Takes ownership of both references. A new strong reference; release it with
// `elevation_release`.
@(private = "file", require_results)
coarse_create :: proc(drawn, finest: ^Elevation) -> ^Elevation {
	self := support.arc_create(Coarse{drawn = drawn, finest = finest}, coarse_destroy)
	self.elevation = {
		owner  = &self.arc,
		vtable = &coarse_vtable,
	}
	return &self.elevation
}

@(private = "file")
coarse_destroy :: proc(self: ^Coarse) {
	elevation_release(self.drawn)
	elevation_release(self.finest)
}

@(private = "file")
coarse_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return elevation_at(container_of(self, Coarse, "elevation").drawn, location)
}

@(private = "file")
coarse_min_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return elevation_min_at(container_of(self, Coarse, "elevation").drawn, location)
}

@(private = "file")
coarse_surface_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return elevation_surface_at(container_of(self, Coarse, "elevation").drawn, world)
}

@(private = "file")
coarse_ground_at :: proc(self: ^Elevation, location: mln_style.Lat_Lng) -> (meters: f64, ok: bool) {
	return elevation_at(container_of(self, Coarse, "elevation").finest, location)
}

@(private = "file")
coarse_clearance_at :: proc(self: ^Elevation, world: [2]f64) -> (meters: f64, ok: bool) {
	return elevation_surface_at(container_of(self, Coarse, "elevation").finest, world)
}

@(private = "file")
coarse_range :: proc(self: ^Elevation) -> (low, high: f64, ok: bool) {
	return elevation_range(container_of(self, Coarse, "elevation").drawn)
}

// Fine DEM data with a ridge toward the eye raises it, and the raised view
// draws coarser tiles, which smooth the ridge away: the eye clears the
// finest data loaded, which still has the ridge, and stays raised, or the
// camera would lower onto the ridge and rise again. Once the finest data
// clears the camera that was asked for, that camera comes back.
@(test)
map__tests__ground__a_raised_resting_eye_clears_the_finest_ground_whatever_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_, raised := raised_by_a_plateau(&run_loop)
	defer map_destroy(&map_)
	center := ll(20.0, 10.0)
	ridge := plateau_create(world(&center).y + 1e-6, 4000.0)

	report(&map_, Renderer_Event_Terrain_Elevation(coarse_create(flat(0.0, 0.0), ridge)))
	testing.expect_value(t, zoom_and_pitch(&map_), raised)

	report(&map_, Renderer_Event_Terrain_Elevation(flat(0.0, 0.0)))
	lowered := zoom_and_pitch(&map_)
	testkit.expect_abs_diff_eq(t, 14.0, lowered[0], epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 60.0, lowered[1], epsilon = 1e-9)
}

// A resting center stands on the finest DEM data loaded, though the frame
// draws the tile under it flat, as a zoomed-out view draws a tile whose
// own DEM is still loading: where it stands doesn't depend on which camera
// drew the frame.
@(test)
map__tests__ground__a_resting_center_stands_on_the_finest_ground_whatever_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(.Continuous, &run_loop)
	defer map_destroy(&map_)
	report(&map_, Renderer_Event_Terrain_Elevation(coarse_create(flat(0.0, 0.0), flat(500.0, 500.0))))
	altitude, _ := tests_ground(&map_)
	testing.expect_value(t, altitude, 500.0)
}

// The ground of these tests rises east from its height at `x`, which is all it
// knows of a location's lowest ground.
@(test)
port__map__tests__ground__a_slope_rises_east :: proc(t: ^testing.T) {
	testkit.begin(t)
	slope := slope_create(0.5, 1000.0, 400.0)
	defer elevation_release(slope)
	east := ll(0.0, 90.0)
	elevation, over_slope := elevation_at(slope, east)
	testing.expect(t, over_slope)
	testkit.expect_abs_diff_eq(t, elevation, 1100.0, epsilon = 1e-9)
	expect_present(t, elevation_min_at(slope, east), 1000.0)
	low, high, ok := elevation_range(slope)
	testing.expect(t, ok)
	testing.expect_value(t, low, 800.0)
	testing.expect_value(t, high, 1200.0)
}
