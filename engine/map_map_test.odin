#+test
#+private file
package mln_engine

// Tests of the map on its own, beside those of map_tests_*.odin. They hand the
// map its renderer's events directly, so none needs an attached target.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

EMPTY :: `{"version":8,"sources":{},"layers":[]}`
PLACED :: `{"version":8,"center":[10,20],"zoom":3,"sources":{},"layers":[]}`
TERRAIN :: `{"version":8,"terrain":{"source":"dem"},"sources":{"dem":{"type":"raster-dem","tiles":["dem/{z}/{x}/{y}.png"]}},"layers":[]}`
POINTS :: `{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}`

// A map on a pool that runs when the test runs it, its clock held. Takes
// ownership of each argument. Free it with `map_destroy`.
map_over :: proc(file_source: ^File_Source, registry_: ^Registry, options: Map_Options) -> Map {
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	map_, err := map_with_file_source(file_source, options, registry_, &pool_)
	fmt.assertf(err == nil, "map: %v", err)
	map_tests_hold_clock(&map_)
	return map_
}

// A `map_over` a file source that answers nothing.
map_of :: proc(options: Map_Options) -> Map {
	return map_over(&stub_file_source_create(.Manual).file_source, registry(), options)
}

// A `map_of` of `mode`, with `style` loaded unless it is empty.
map_in :: proc(mode: Map_Mode, style := "") -> Map {
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = mode
	map_ := map_of(options)
	if style != "" {
		map_load_style_json(&map_, style)
	}
	return map_
}

unwrap :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

expect_error :: proc(
	t: ^testing.T,
	err: mln_style.Error,
	kind: mln_style.Error_Kind,
	message: string,
	loc := #caller_location,
) {
	if err == nil {
		testing.fail_now(t, "an error", loc)
	}
	testing.expect_value(t, err.kind, kind, loc)
	testing.expect_value(t, err.message, message, loc)
}

// Free it with `update_destroy`.
latest :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) -> Update {
	update, ok := map_latest_update(map_)
	if !ok {
		testing.fail_now(t, "an update", loc)
	}
	return update
}

// Frees the events that wait for the map's owner, and returns how many there
// were of the variant `T`.
take_events :: proc(map_: ^Map, $T: typeid) -> (count, total: int) {
	events := event_queue_take(&map_.events)
	defer delete(events)
	for &event in events {
		if _, is := event.(T); is {
			count += 1
		}
		map_event_destroy(&event)
	}
	return count, len(events)
}

finished :: proc(
	map_: ^Map,
	repaint: Repaint = Repaint_Idle{},
	still_image := Still_Image_Id(0),
	error: mln_style.Error = nil,
	mode := Render_Mode.Full,
) {
	map_handle_renderer_event(
		map_,
		Renderer_Event_Render_Frame_Finished {
			mode = mode,
			repaint = repaint,
			still_image = still_image,
			update_id = map_.update_id,
			stats = mln_gfx.shared_rendering_stats_create({}, support.process_allocator()),
			error = mln_style.error_clone(error, support.process_allocator()),
		},
	)
}

fully_loaded :: proc(map_: ^Map) -> bool {
	snapshot := map_snapshot(map_)
	defer map_snapshot_destroy(&snapshot)
	return snapshot.fully_loaded
}

now_of :: proc(map_: ^Map) -> time.Tick {
	return transform_clock_now(&map_.transform)
}

// Applies `edit` to the loaded style. Takes ownership of `edit`.
apply :: proc(map_: ^Map, edit: mln_style.Edit) -> (err: mln_style.Error) {
	next := map_edit_loaded_style(map_) or_return
	return mln_style.style_apply(next.style, edit)
}

image_of :: proc(id: string, source: mln_style.Style_Image_Source) -> mln_style.Style_Image {
	image, err := mln_style.style_image_make(strings.clone(id), source, 1.0, false, {}, {}, nil, nil, nil)
	fmt.assertf(err == nil, "image: %v", err)
	return image
}

pixels :: proc(size: mln_style.Size) -> Image_Frame {
	return mln_style.bitmap_image_make(mln_style.Premultiplied, size)
}

// Runs the map's pool and has the map take its loader's replies until none
// are left.
settle :: proc(map_: ^Map) {
	for {
		pool_run_all(&map_.pool)
		if !map_has_reports(map_) {
			return
		}
		map_process_reports(map_)
	}
}

@(test)
port__map__map__a_loaded_style_places_the_camera_unless_a_command_came_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		map_ := map_in(.Continuous)
		defer map_destroy(&map_)
		unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{max_pitch = Pitch_Limit(f64(180.0))}))
		map_load_style_json(
			&map_,
			`{"version":8,"center":[10,20],"centerAltitude":30,"zoom":7,"bearing":40,"pitch":50,"roll":6,"sources":{},"layers":[]}`,
		)
		camera := map_camera(&map_)
		testkit.expect_abs_diff_eq(t, camera.center.lon, 10.0, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, camera.center.lat, 20.0, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, camera.zoom, 7.0, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, camera.bearing, 40.0, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, camera.pitch, 50.0, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, camera.roll, 6.0, epsilon = 1e-9)
		style_options := style_camera(&map_.style.style)
		testing.expect_value(t, style_options.center_altitude, Maybe(f64)(30.0))
	}
	commands := [?]proc(map_: ^Map) {
		proc(map_: ^Map) {map_jump_to(map_, &Camera_Options{zoom = 1.0})},
		proc(map_: ^Map) {
			_, err := map_apply_camera_delta(map_, &Camera_Delta{scale = 2.0})
			fmt.assertf(err == .None, "%v", err)
		},
		proc(map_: ^Map) {map_update_camera(map_, &Camera_Update{camera = {zoom = 1.0}})},
		proc(map_: ^Map) {
			err := map_set_camera_settings(
				map_,
				&Camera_Settings_Options{min_zoom = 1.0, animation = Animation_Options{duration = time.Second}},
			)
			fmt.assertf(err == nil, "%v", err)
		},
		proc(map_: ^Map) {
			err := map_set_camera_settings(map_, &Camera_Settings_Options{min_zoom = 1.0})
			fmt.assertf(err == nil, "%v", err)
		},
		proc(map_: ^Map) {
			options := view_free_camera_options(&map_.transform.state.view)
			map_set_free_camera_options(map_, &options)
		},
	}
	for command, i in commands {
		map_ := map_in(.Continuous)
		defer map_destroy(&map_)
		command(&map_)
		map_load_style_json(&map_, PLACED)
		testing.expectf(t, abs(map_camera(&map_).center.lon) < 1e-9, "command %v lost to the style", i)
	}
}

@(test)
port__map__map__options_reach_the_map_and_its_updates :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := MAP_OPTIONS_DEFAULT
	options.north_orientation = .Leftwards
	options.center_clamped_to_ground = false
	options.cross_source_collisions = false
	options.fade_duration = 40 * time.Millisecond
	options.scale_factor = 1.5
	map_ := map_of(options)
	defer map_destroy(&map_)
	{
		snapshot := map_snapshot(&map_)
		defer map_snapshot_destroy(&snapshot)
		testing.expect_value(t, snapshot.view.viewport.north_orientation, North_Orientation.Leftwards)
		testing.expect(t, !snapshot.view.viewport.center_clamped_to_ground)
	}
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{min_zoom = 2.0, max_zoom = 7.0}))
	color := mln_style.color_rgba(0.5, 0.25, 0.125, 1.0)
	generation := map_update_generation(&map_)
	map_set_clear_color(&map_, color)
	map_set_clear_color(&map_, color)
	testing.expect_value(t, map_update_generation(&map_), generation + 1)

	update := latest(t, &map_)
	defer update_destroy(&update)
	p := update.parameters
	testing.expect(t, !p.style_loaded)
	testing.expect(t, p.sprite_loaded == style_loader_sprites_loaded(&map_.loader))
	testing.expect(t, !p.camera_moving)
	testing.expect(t, !p.cross_source_collisions)
	testing.expect_value(t, p.fade_duration, Maybe(time.Duration)(40 * time.Millisecond))
	testing.expect(t, !p.fades)
	testing.expect_value(t, p.pixel_ratio, 1.5)
	testing.expect_value(t, p.min_zoom, 2.0)
	testing.expect_value(t, p.max_zoom, 7.0)
	testing.expect_value(t, p.clear_color, color)
	testing.expect(t, p.file_source == map_.file_source)
	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	testing.expect_value(t, snapshot.clear_color, color)

	map_load_style_json(&map_, EMPTY)
	map_update_camera(&map_, &Camera_Update{mode = .Ease, camera = {zoom = 5.0}, animation = {duration = time.Second}})
	moving := latest(t, &map_)
	defer update_destroy(&moving)
	testing.expect(t, moving.parameters.style_loaded)
	testing.expect(t, moving.parameters.sprite_loaded)
	testing.expect(t, moving.parameters.camera_moving)
}

@(test)
port__map__map__a_context_map_checks_its_options_and_takes_the_fallback_faces :: proc(t: ^testing.T) {
	testkit.begin(t)
	status := support.arc_create(network_status_make(), network_status_destroy)
	defer support.arc_release(status)
	context_, context_err := context_with_registry(&Context_Options{network_status = status}, registry())
	unwrap(t, context_err)
	defer context_destroy(&context_)
	{
		options := MAP_OPTIONS_DEFAULT
		options.size = {0, 5}
		_, err := map_with_context(context_clone(&context_), &options)
		expect_error(t, err, .Invalid_Argument, "the map's size must not be empty")
	}
	{
		options := MAP_OPTIONS_DEFAULT
		options.scale_factor = 0.0
		_, err := map_with_context(context_clone(&context_), &options)
		expect_error(t, err, .Invalid_Argument, "scale factor 0 isn't finite and positive")
	}
	{
		options := MAP_OPTIONS_DEFAULT
		options.fallback_font_faces = "7"
		_, err := map_with_context(context_clone(&context_), &options)
		testing.expect(t, err != nil && err.kind == .Invalid_Argument)
	}
	options := MAP_OPTIONS_DEFAULT
	options.fallback_font_faces = `[{"url":"http://a/one.ttf"},{"url":"http://a/two.ttf"}]`
	map_, err := map_with_context(context_clone(&context_), &options)
	unwrap(t, err)
	defer map_destroy(&map_)
	testing.expect(t, map_context(&map_) != nil)
	map_load_style_json(&map_, EMPTY)
	when FEATURE_FONT_FACE_SHAPER {
		map_trigger_repaint(&map_)
		update := latest(t, &map_)
		defer update_destroy(&update)
		faces := update.parameters.font_faces
		if faces == nil {
			testing.fail_now(t, "the update carries the fallback faces")
		}
		testing.expect_value(t, len(faces.font_faces), 2)
	}
}

@(test)
port__map__map__invalidated_expression_functions_count_in_the_updates :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	before := latest(t, &map_)
	defer update_destroy(&before)
	map_invalidate_expression_functions(&map_, nil)
	map_invalidate_expression_functions(&map_, []string{})
	map_invalidate_expression_functions(&map_, {"b", "a", "b"})
	testing.expect_value(t, map_update_generation(&map_), before.generation + 3)
	update := latest(t, &map_)
	defer update_destroy(&update)
	epochs := update.parameters.host_expression_epochs
	testing.expect_value(t, epochs.all, 2)
	a, has_a := mln_style.sorted_map_get(&epochs.by_name, "a")
	b, has_b := mln_style.sorted_map_get(&epochs.by_name, "b")
	testing.expect(t, has_a && a^ == 1 && has_b && b^ == 2)
	testing.expect_value(t, before.parameters.host_expression_epochs.all, 0)
}

@(test)
port__map__map__a_waker_reaches_every_reporter_and_reports_are_pending :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous)
	defer map_destroy(&map_)
	wakes := 0 // atomic
	map_set_waker(&map_, support.arc_closure_create(&wakes, proc(env: rawptr) {
			sync.atomic_add_explicit((^^int)(env)^, 1, .Seq_Cst)
		}))
	sync.mutex_lock(&map_.waker_slot.mutex)
	slot := map_.waker_slot.waker
	sync.mutex_unlock(&map_.waker_slot.mutex)
	testing.expect(t, slot != nil)
	testing.expect(t, !map_has_reports(&map_))
	events := map_renderer_events(&map_)
	defer event_queue_destroy(&events)
	event_queue_push(&events, Renderer_Event_Invalidate{})
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 1)
	testing.expect(t, map_has_reports(&map_))
	map_process_reports(&map_)
	testing.expect(t, !map_has_reports(&map_))
	sync.atomic_store_explicit(&map_.tiles_dirty.dirty, true, .Release)
	testing.expect(t, map_has_reports(&map_))
	sync.atomic_store_explicit(&map_.tiles_dirty.dirty, false, .Release)
	map_set_waker(&map_, nil)
	testing.expect(t, map_.waker_slot.waker == nil)
}

// Without a target, an update, a running animation and a scheduled change
// that came due are pending.
@(test)
port__map__map__updates_animations_and_due_repaints_are_pending :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		map_ := map_in(.Continuous)
		defer map_destroy(&map_)
		testing.expect(t, !map_has_pending_update(&map_))
		map_trigger_repaint(&map_)
		testing.expect(t, map_has_pending_update(&map_))
	}
	{
		map_ := map_in(.Continuous)
		defer map_destroy(&map_)
		map_begin_command_group(&map_)
		map_jump_to(&map_, &Camera_Options{zoom = 2.0})
		testing.expect(t, !map_has_pending_update(&map_))
		map_update_camera(
			&map_,
			&Camera_Update{mode = .Ease, camera = {zoom = 5.0}, animation = {duration = time.Second}},
		)
		testing.expect(t, map_has_pending_update(&map_))
	}
	map_ := map_in(.Continuous)
	defer map_destroy(&map_)
	now := now_of(&map_)
	finished(&map_, Repaint_At(time.tick_add(now, 5 * time.Millisecond)))
	testing.expect(t, !map_has_pending_update(&map_))
	clock := map_frame_clock(&map_)
	defer transform_frame_clock_destroy(&clock)
	transform_frame_clock_hold(&clock, time.tick_add(now, 5 * time.Millisecond))
	testing.expect(t, map_has_pending_update(&map_))
}

// A repaint after the time that the map changes next shows the later of the
// two times.
@(test)
port__map__map__a_late_repaint_shows_the_clocks_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous)
	defer map_destroy(&map_)
	now := now_of(&map_)
	finished(&map_, Repaint_At(time.tick_add(now, -5 * time.Millisecond)))
	map_trigger_repaint(&map_)
	update := latest(t, &map_)
	defer update_destroy(&update)
	testing.expect_value(t, update.parameters.time_point, Maybe(time.Tick)(now))
}

@(test)
port__map__map__a_load_finishes_once_with_its_first_full_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	take_events(&map_, Map_Event_Idle)
	for load in 0 ..< 2 {
		map_handle_renderer_event(&map_, Renderer_Event_Render_Map_Finished{})
		count, total := take_events(&map_, Map_Event_Loading_Finished)
		testing.expectf(t, count == 1 && total == 2, "load %v: %v of %v", load, count, total)
		map_handle_renderer_event(&map_, Renderer_Event_Render_Map_Finished{})
		_, total = take_events(&map_, Map_Event_Loading_Finished)
		testing.expect_value(t, total, 0)

		generation := map_.generation
		finished(&map_)
		testing.expect_value(t, map_.generation, generation + 1)
		testing.expect(t, fully_loaded(&map_))
		finished(&map_)
		testing.expect_value(t, map_.generation, generation + 1)
		map_load_style_json(&map_, EMPTY)
		testing.expect(t, !fully_loaded(&map_))
		take_events(&map_, Map_Event_Idle)
	}
	// A frame of what the map shows meanwhile isn't of the document on its way.
	map_load_style_url(&map_, "http://style")
	finished(&map_)
	testing.expect(t, !fully_loaded(&map_))
}

@(test)
port__map__map__the_first_idle_frame_turns_fades_on :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	finished(&map_, mode = .Partial)
	map_trigger_repaint(&map_)
	testing.expect(t, !map_.idled)
	finished(&map_)
	map_trigger_repaint(&map_)
	update := latest(t, &map_)
	defer update_destroy(&update)
	testing.expect(t, update.parameters.fades)
}

// A still map reports no frames, plans no repaint and fails only the image
// that it waits for.
@(test)
port__map__map__a_still_map_ignores_what_only_a_continuous_map_reports :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Static, EMPTY)
	defer map_destroy(&map_)
	take_events(&map_, Map_Event_Idle)
	map_handle_renderer_event(&map_, Renderer_Event_Render_Frame_Started{})
	map_handle_renderer_event(&map_, Renderer_Event_Render_Map_Started{})
	finished(&map_, Repaint_At(now_of(&map_)))
	map_handle_renderer_event(&map_, Renderer_Event_Render_Map_Finished{})
	_, total := take_events(&map_, Map_Event_Idle)
	testing.expect_value(t, total, 0)
	testing.expect(t, map_.repaint_at == nil)

	fail :: proc(map_: ^Map, request: Still_Image_Id, message: string) {
		error := mln_style.error_clone(mln_style.error_failed(message), support.process_allocator())
		map_handle_renderer_event(map_, Renderer_Event_Still_Image_Failed{request = request, error = error})
	}
	unwrap(t, map_request_still_image(&map_))
	first := map_pending_still_image(&map_)
	fail(&map_, first, "first")
	// A new request drops the last result, taken or not.
	unwrap(t, map_request_still_image(&map_))
	_, ended := map_take_still_image(&map_)
	testing.expect(t, !ended)
	fail(&map_, first, "late")
	_, ended = map_take_still_image(&map_)
	testing.expect(t, !ended)
	fail(&map_, map_pending_still_image(&map_), "second")
	err: mln_style.Error
	err, ended = map_take_still_image(&map_)
	testing.expect(t, ended)
	expect_error(t, err, .Failed, "second")
}

@(test)
port__map__map__a_still_image_waits_for_no_open_group :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Static, EMPTY)
	defer map_destroy(&map_)
	map_begin_command_group(&map_)
	expect_error(
		t,
		map_request_still_image(&map_),
		.Invalid_State,
		"a still image can't render while a command group is open",
	)
	unwrap(t, map_end_command_group(&map_))
	unwrap(t, map_request_still_image(&map_))
	expect_error(t, map_request_still_image(&map_), .Invalid_State, "Map is currently rendering an image")
}

@(test)
port__map__map__a_failed_frame_draws_again_after_the_delay_or_when_its_repaint_comes :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	now := now_of(&map_)
	finished(&map_, error = mln_style.error_failed("lost"))
	testing.expect_value(t, map_.repaint_at, Maybe(time.Tick)(time.tick_add(now, 200 * time.Millisecond)))
	finished(&map_)
	at := time.tick_add(now, 7 * time.Second)
	finished(&map_, Repaint_At(at), error = mln_style.error_failed("lost"))
	testing.expect_value(t, map_.repaint_at, Maybe(time.Tick)(at))
	status, _ := take_events(&map_, Render_Frame_Status)
	testing.expect_value(t, status, 3)
}

@(test)
port__map__map__a_missing_image_brings_an_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	updates := map_update_generation(&map_)
	map_handle_renderer_event(&map_, strings.clone("absent", support.process_allocator()))
	testing.expect_value(t, map_update_generation(&map_), updates + 1)
	expect_error(t, map_remove_style_image(&map_, "absent"), .Not_Found, "style image \"absent\" does not exist")
}

// Tile mode draws neither the globe nor terrain.
@(test)
port__map__map__tile_mode_draws_flat_mercator :: proc(t: ^testing.T) {
	testkit.begin(t)
	globe :: proc(map_: ^Map) -> bool {
		snapshot := map_snapshot(map_)
		defer map_snapshot_destroy(&snapshot)
		return snapshot.globe_rendering
	}
	for mode in ([2]Map_Mode{.Static, .Tile}) {
		logs := log_capture_make()
		defer log_capture_destroy(&logs)
		context.logger = logs.logger
		map_ := map_in(
			mode,
			`{"version":8,"projection":{"type":"globe"},"terrain":{"source":"dem"},"sources":{"dem":{"type":"raster-dem","tiles":["dem/{z}/{x}/{y}.png"]}},"layers":[]}`,
		)
		defer map_destroy(&map_)
		testing.expect_value(t, globe(&map_), mode == .Static)
		testing.expect_value(t, log_capture_unchecked_count(&logs), 0)
		ground := flat(500.0, 300.0)
		defer elevation_release(ground)
		// The renderer tells of ground in the world that the view draws.
		map_load_style_json(&map_, TERRAIN)
		map_handle_renderer_event(&map_, ground_event(ground))
		drawn := map_ground(&map_)
		defer elevation_release(drawn)
		testing.expect(t, drawn == (ground if mode == .Static else nil))
		altitude, _ := tests_ground(&map_)
		testing.expect_value(t, altitude, 500.0 if mode == .Static else 0.0)
		unwrap(t, map_request_still_image(&map_))
		update := latest(t, &map_)
		defer update_destroy(&update)
		testing.expect_value(t, update.parameters.subdivision_granularity.terrain == 16, mode == .Static)
	}
}

// Ground that moves the camera with each frame settles after eight moves, and
// each image starts the count again.
@(test)
port__map__map__a_still_image_that_never_settles_warns_once_per_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	map_ := map_in(.Static, TERRAIN)
	defer map_destroy(&map_)
	for image in 1 ..= 2 {
		unwrap(t, map_request_still_image(&map_))
		for n in 0 ..< 12 {
			ground := flat(f64(100 + 100 * (n % 2)) + f64(image), 0.0)
			map_handle_renderer_event(&map_, Renderer_Event_Terrain_Elevation(ground))
		}
		warnings := log_capture_count(
			&logs,
			.Warn,
			LOG_TARGET_RENDER,
			"The camera didn't settle on the terrain: the still image shows it where it last moved",
		)
		testing.expect_value(t, warnings, image)
		finished(&map_, still_image = map_pending_still_image(&map_))
		err, ended := map_take_still_image(&map_)
		testing.expect(t, ended && err == nil)
	}
}

@(test)
port__map__map__cancelling_updates_only_what_it_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	updates := map_update_generation(&map_)
	map_cancel_transitions_with_id(&map_, 7)
	testing.expect_value(t, map_update_generation(&map_), updates)
	map_cancel_transitions(&map_)
	testing.expect_value(t, map_update_generation(&map_), updates + 1)
	map_update_camera(
		&map_,
		&Camera_Update{mode = .Ease, camera = {zoom = 5.0}, animation = {duration = time.Second, transition_id = 7}},
	)
	map_cancel_transitions_with_id(&map_, 7)
	testing.expect_value(t, map_update_generation(&map_), updates + 3)
	testing.expect(t, !map_is_animating(&map_))
	map_set_center_clamped_to_ground(&map_, map_center_clamped_to_ground(&map_))
	unwrap(t, map_set_scale_factor_logical(&map_, map_.scale_factor))
	testing.expect_value(t, map_update_generation(&map_), updates + 3)
}

@(test)
port__map__map__camera_settings_change_the_generation_and_keep_the_other_limits :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	limits := Camera_Settings_Options {
		min_zoom       = 1.0,
		max_zoom       = 9.0,
		min_pitch      = 3.0,
		max_pitch      = Pitch_Limit(f64(40.0)),
		bearing        = Bearing_Limit(Bearing_Limit_Free{}),
		constrain_mode = .Screen,
		globe_pan_mode = .Trackball,
		elasticity     = CAMERA_ELASTICITY_NONE,
	}
	unwrap(t, map_set_camera_settings(&map_, &limits))
	// A change that moves nothing counts all the same, of limits or of feel.
	generation := map_.generation
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{max_zoom = 8.0}))
	testing.expect_value(t, map_.generation, generation + 1)
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{detents = CAMERA_DETENTS_NONE}))
	testing.expect_value(t, map_.generation, generation + 2)
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{}))
	testing.expect_value(t, map_.generation, generation + 2)
	settings := map_camera_settings(&map_)
	defer camera_settings_destroy(&settings)
	testing.expect_value(t, settings.min_zoom, 1.0)
	testing.expect_value(t, settings.max_zoom, 8.0)
	testing.expect_value(t, settings.min_pitch, 3.0)
	testing.expect_value(t, settings.max_pitch, Pitch_Limit(f64(40.0)))
	testing.expect_value(t, settings.bearing, Bearing_Limit(Bearing_Limit_Free{}))
	testing.expect_value(t, settings.constrain_mode, Constrain_Mode.Screen)
	testing.expect_value(t, settings.globe_pan_mode, Globe_Pan_Mode.Trackball)
	testing.expect_value(t, settings.elasticity, CAMERA_ELASTICITY_NONE)
	testing.expect_value(t, settings.detents, CAMERA_DETENTS_NONE)

	// An animation without a duration is none: the camera is there at once.
	still := Animation_Options {
		duration = time.Duration(0),
	}
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{min_zoom = 4.0, animation = still}))
	testing.expect(t, !map_is_animating(&map_))
	testkit.expect_abs_diff_eq(t, map_camera(&map_).zoom, 4.0, epsilon = 1e-9)
}

// The least zoom that fills a wide view with the world grows when north turns
// to the side, past a highest zoom that fits it upright.
@(test)
port__map__map__settings_are_checked_against_the_viewport_they_bring :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := MAP_OPTIONS_DEFAULT
	options.size = {2048, 256}
	map_ := map_of(options)
	defer map_destroy(&map_)
	map_load_style_json(&map_, EMPTY)
	unwrap(t, map_set_camera_settings(&map_, &Camera_Settings_Options{max_zoom = 1.0}))
	generation := map_.generation
	settings := Map_Map_Settings {
		viewport = {north_orientation = .Rightwards},
		clear_color = mln_style.color_rgba(1.0, 0.0, 0.0, 1.0),
	}
	testing.expect(t, map_apply_settings(&map_, &settings) != nil)
	testing.expect_value(t, map_.generation, generation)
	// Limits that fail leave the viewport as it was too.
	crossed := Map_Map_Settings {
		viewport = {padding = Edge_Insets{top = 1.0, left = 2.0, bottom = 3.0, right = 4.0}},
		camera = {min_zoom = 5.0},
	}
	testing.expect(t, map_apply_settings(&map_, &crossed) != nil)
	testing.expect_value(t, map_.generation, generation)
}

@(test)
port__map__map__settings_apply_what_they_set_and_keep_the_rest :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	color := mln_style.color_rgba(1.0, 0.0, 0.0, 1.0)
	easing, made := mln_style.cubic_bezier_interpolator_make_checked(0.0, 0.0, 0.25, 1.0)
	testing.expect(t, made)
	first := Map_Map_Settings {
		viewport = {padding = Edge_Insets{top = 1.0, left = 2.0, bottom = 3.0, right = 4.0}},
		tiles = {prefetch_zoom_delta = 2},
		camera = {max_zoom = 7.0},
		transition_easing = easing,
		clear_color = color,
	}
	unwrap(t, map_apply_settings(&map_, &first))
	snapshot := map_snapshot(&map_)
	defer map_snapshot_destroy(&snapshot)
	testing.expect_value(
		t,
		snapshot.view.viewport.padding,
		Edge_Insets{top = 1.0, left = 2.0, bottom = 3.0, right = 4.0},
	)
	testing.expect_value(t, snapshot.tile.prefetch_zoom_delta, 2)
	testing.expect_value(t, snapshot.camera_settings.max_zoom, 7.0)
	testing.expect_value(t, snapshot.clear_color, color)
	testing.expect_value(
		t,
		snapshot.host_transition,
		mln_style.Host_Transition_Settings{easing = easing, placement_transitions = true},
	)
	unwrap(t, map_apply_settings(&map_, &Map_Map_Settings{placement_transitions = false}))
	host := map_.style.style.host_transition_settings
	testing.expect_value(t, host, mln_style.Host_Transition_Settings{easing = easing, placement_transitions = false})
	updates := map_.generation
	unwrap(t, map_apply_settings(&map_, &Map_Map_Settings{}))
	testing.expect_value(t, map_.generation, updates)
}

@(test)
port__map__map__a_fit_checks_its_focus_and_margin :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	corner := mln_style.Lat_Lng{}
	_, err := map_camera_for_lat_lngs(&map_, {corner}, &Camera_Fit_Options{focus = Focus{2.0, 0.5}})
	expect_error(t, err, .Invalid_Argument, "camera fit focus must be within 0 and 1")
	_, err = map_camera_for_lat_lngs(&map_, {corner}, &Camera_Fit_Options{margin = {top = -1.0}})
	expect_error(t, err, .Invalid_Argument, "camera fit margin must be finite and at least 0")
	camera: Camera_Options
	camera, err = map_camera_for_lat_lngs(&map_, {}, &Camera_Fit_Options{focus = Focus{2.0, 0.5}})
	testing.expect(t, err == nil && camera == {})
}

@(test)
port__map__map__layer_infos_describe_the_layers_from_the_bottom_up :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(
		.Continuous,
		`{"version":8,"sources":{"v":{"type":"vector","tiles":["t/{z}/{x}/{y}.pbf"]}},"layers":[
			{"id":"paper","type":"background","layout":{"visibility":"none"}},
			{"id":"roads","type":"line","source":"v","source-layer":"road","minzoom":3,"maxzoom":9}]}`,
	)
	defer map_destroy(&map_)
	infos := map_layer_infos(&map_)
	defer {
		support.destroy_list(&infos, layer_info_destroy)
	}
	if len(infos) != 2 {
		testing.fail_now(t, "two layers")
	}
	paper := Layer_Info {
		id         = "paper",
		layer_type = "background",
	}
	roads := Layer_Info {
		id           = "roads",
		layer_type   = "line",
		source_id    = "v",
		source_layer = "road",
		min_zoom     = 3.0,
		max_zoom     = 9.0,
		visible      = true,
	}
	testing.expectf(t, layer_info_equal(&infos[0], &paper), "%v", infos[0])
	testing.expectf(t, layer_info_equal(&infos[1], &roads), "%v", infos[1])
	clone := layer_info_clone(&infos[1])
	defer layer_info_destroy(&clone)
	testing.expect(t, layer_info_equal(&clone, &roads))
	unwrap(t, map_move_style_layer(&map_, "roads", "paper"))
	expect_error(t, map_remove_style_source(&map_, "v"), .Invalid_State, "source \"v\" is used by layer \"roads\"")
	expect_error(t, map_remove_style_source(&map_, "w"), .Not_Found, "source \"w\" does not exist")
}

@(test)
port__map__map__source_json_carries_an_attribution_that_is_not_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(
		.Continuous,
		`{"version":8,"sources":{"b":{"type":"vector","tiles":["t"],"attribution":"\u00a9 us"},"a":{"type":"vector","tiles":["t"]}},"layers":[]}`,
	)
	defer map_destroy(&map_)
	b, ok := map_source_json(&map_, "b")
	defer delete(b)
	testing.expect(t, ok && strings.contains(b, "\"attribution\":\"© us\""), b)
	a, _ := map_source_json(&map_, "a")
	defer delete(a)
	testing.expect(t, !strings.contains(a, "attribution"), a)
	expect_absent(t, map_source_json(&map_, "c"))
	all := map_sources_json(&map_)
	defer delete(all)
	testing.expect_value(t, all, fmt.tprintf("{{\"b\":%s,\"a\":%s}}", b, a))
}

// An edit reports the sources it changed, not one it replaced by another of
// its name or left alone.
@(test)
port__map__map__an_edit_reports_the_sources_it_changed_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	for id in ([3]string{"changed", "replaced", "kept"}) {
		unwrap(t, map_add_source_json(&map_, id, POINTS))
	}
	settle(&map_)
	take_events(&map_, Map_Event_Idle)
	{
		edit, err := map_edit_loaded_style(&map_)
		unwrap(t, err)
		unwrap(t, mln_style.style_apply(edit.style, mln_style.Edit_Remove_Source(strings.clone("replaced"))))
		source := mln_style.tileset_vector_source(
			"replaced",
			strings.clone("url"),
			mln_style.Partial_Tileset{allocator = context.allocator},
		)
		unwrap(t, mln_style.style_apply(edit.style, mln_style.Edit_Add_Source(source)))
		unwrap(t, mln_style.style_apply(edit.style, mln_style.geo_json_source_type_set_url("changed", "http://u")))
	}
	events := event_queue_take(&map_.events)
	defer delete(events)
	ids := make([dynamic]string, context.temp_allocator)
	for &event in events {
		if changed, is := event.(Map_Event_Source_Changed); is {
			append(&ids, strings.clone(changed.source_id, context.temp_allocator))
		}
		map_event_destroy(&event)
	}
	testing.expectf(t, slice.equal(ids[:], []string{"changed"}), "%v", ids)
}

@(test)
port__map__map__dynamic_frames_are_checked_before_any_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	Stub :: struct {}
	texture :: proc(x, y, width, height: u32) -> Image_Frame {
		return Image_Frame_Texture {
			source = mln_gfx.gpu_image_create(Stub{}),
			region = {x = x, y = y, size = {width, height}},
		}
	}
	update :: proc(map_: ^Map, target: Dynamic_Image_Target, frame: Image_Frame) -> mln_style.Error {
		return map_update_dynamic_frames(map_, {{target, frame}})
	}
	image :: proc() -> Dynamic_Image_Target {
		return Dynamic_Image_Target_Style_Image(strings.clone("image"))
	}
	source :: proc() -> Dynamic_Image_Target {
		return Dynamic_Image_Target_Image_Source(strings.clone("source"))
	}
	map_ := map_in(.Continuous)
	defer map_destroy(&map_)
	size := mln_style.Size{2, 1}
	expect_error(t, map_update_style_image(&map_, "image", pixels(size)), .Invalid_State, "style is not loaded")
	map_load_style_json(
		&map_,
		`{"version":8,"sources":{"source":{"type":"image","coordinates":[[0,10],[10,10],[10,0],[0,0]]},"points":{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}},"layers":[]}`,
	)
	unwrap(t, map_set_style_image(&map_, image_of("image", size)))
	unwrap(
		t,
		map_set_style_image(&map_, image_of("static", mln_style.bitmap_image_make(mln_style.Premultiplied, size))),
	)
	updates := map_update_generation(&map_)
	unwrap(t, map_update_dynamic_frames(&map_, {}))
	max_ := max(u32)
	overflows :: "frame region is empty or overflows"
	expect_error(t, update(&map_, image(), texture(max_ - 1, 0, 2, 1)), .Invalid_Argument, overflows)
	expect_error(t, update(&map_, image(), texture(0, max_, 2, 1)), .Invalid_Argument, overflows)
	expect_error(t, update(&map_, source(), texture(0, 0, 0, 1)), .Invalid_Argument, overflows)
	expect_error(t, update(&map_, source(), pixels({})), .Invalid_Argument, "invalid frame byte length")
	expect_error(
		t,
		map_update_style_images(&map_, {{"image", pixels(size)}, {"image", pixels(size)}}),
		.Invalid_Argument,
		"duplicate style image image",
	)
	expect_error(
		t,
		map_update_dynamic_frames(&map_, {{source(), pixels(size)}, {source(), pixels(size)}}),
		.Invalid_Argument,
		"duplicate image source source",
	)
	expect_error(
		t,
		map_update_style_image(&map_, "static", pixels(size)),
		.Invalid_State,
		"style image static is static",
	)
	expect_error(t, map_update_style_image(&map_, "none", pixels(size)), .Not_Found, "unknown image none")
	expect_error(
		t,
		map_update_style_image(&map_, "image", pixels({1, 1})),
		.Invalid_Argument,
		"frame dimensions differ from style image image",
	)
	expect_error(
		t,
		update(&map_, Dynamic_Image_Target_Image_Source(strings.clone("points")), pixels(size)),
		.Invalid_Argument,
		"source \"points\" is not an image source",
	)
	testing.expect_value(t, map_update_generation(&map_), updates)
	unwrap(
		t,
		map_update_dynamic_frames(&map_, {{image(), texture(max_ - 2, max_ - 1, 2, 1)}, {source(), pixels(size)}}),
	)
	testing.expect_value(t, map_update_generation(&map_), updates + 1)

	// A source that was given an image takes no frames.
	unwrap(t, apply(&map_, set_image("source", mln_style.bitmap_image_make(mln_style.Premultiplied, size))))
	expect_error(t, update(&map_, source(), pixels(size)), .Invalid_State, "image source \"source\" is static")
}

@(test)
port__map__map__a_source_of_a_type_the_map_lacks_is_refused :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_over(
		&stub_file_source_create(.Manual).file_source,
		registry_builder_build(registry_builder_make()),
		MAP_OPTIONS_DEFAULT,
	)
	defer map_destroy(&map_)
	source := mln_style.tileset_vector_source(
		"v",
		strings.clone("url"),
		mln_style.Partial_Tileset{allocator = context.allocator},
	)
	expect_error(t, map_add_source(&map_, source), .Invalid_Argument, "source type is not registered on this map")
}

// Runs the stub's queue and the map's pool until neither brings the map more.
run :: proc(map_: ^Map, run_loop: ^Queue(struct {})) {
	state: struct{}
	for _ in 0 ..< 4 {
		queue_run_once(run_loop, &state)
		settle(map_)
	}
}

// A source that fails to load is logged, and fails the still image that waits.
@(test)
port__map__map__a_source_that_fails_fails_the_still_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	stub_file_source_set_global_response(file_source, {
		call = proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {return response_not_found("gone")},
	})
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	map_ := map_over(&file_source.file_source, registry(), options)
	defer map_destroy(&map_)
	map_load_style_json(&map_, `{"version":8,"sources":{"bad":{"type":"vector","url":"http://t"}},"layers":[]}`)
	unwrap(t, map_request_still_image(&map_))
	run(&map_, &run_loop)
	err, ended := map_take_still_image(&map_)
	if !ended || err == nil {
		testing.fail_now(t, "the source fails the image")
	}
	line := fmt.tprintf("Failed to load a source source_id=bad error=%s", err.message)
	testing.expect_value(t, log_capture_count(&logs, .Error, LOG_TARGET_STYLE, line), 1)
}

// A projection that changes the world describes again the sources whose
// descriptions depend on it, though no source changed.
@(test)
port__map__map__a_new_world_describes_its_sources_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	same :: proc(env: rawptr, position: [2]f64) -> [2]f64 {return position}
	builder := registry_builder_make()
	testing.expect(t, mln_style.register_builtin_functions(&builder.functions) == nil)
	testing.expect(t, register_builtin_projections(&builder) == nil)
	in_world := test_geo_json_source_type
	in_world.DESCRIBES_IN_WORLD = true
	testing.expect(t, registry_builder_add_source_type(&builder, &in_world) == nil)
	plate := crs("test:plate", {call = same}, {call = same}, {-180.0, 180.0}, 360.0)
	testing.expect(t, registry_builder_add_projection(&builder, plate) == nil)
	map_ := map_over(
		&stub_file_source_create(.Manual).file_source,
		registry_builder_build(builder),
		MAP_OPTIONS_DEFAULT,
	)
	defer map_destroy(&map_)
	map_load_style_json(&map_, EMPTY)
	unwrap(t, map_add_source_json(&map_, "points", POINTS))
	settle(&map_)
	testing.expect(t, map_style_loaded(&map_))
	unwrap(t, map_set_style_root_property(&map_, "projection", `{"type":"test:plate"}`))
	testing.expect(t, !map_style_loaded(&map_))
	settle(&map_)
	testing.expect(t, map_style_loaded(&map_))
}

// A sprite that fails unblocks the tiles that wait for it with an update, and
// a new scale factor loads the sprites of its resolution.
@(test)
port__map__map__sprites_follow_the_scale_factor_and_report_failures :: proc(t: ^testing.T) {
	testkit.begin(t)
	Requests :: struct {
		urls: [dynamic]string, // Owned, as is each URL.
	}
	requests := Requests {
		urls = make([dynamic]string),
	}
	defer {
		for url in requests.urls {
			delete(url)
		}
		delete(requests.urls)
	}
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	stub_file_source_set_global_response(
		file_source,
		{
			call = proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
				append(&(^Requests)(env).urls, strings.clone(resource.url))
				// An index without images, and an image that is none.
				return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic([]u8{'{', '}'})))
			},
			env = &requests,
		},
	)
	map_ := map_over(&file_source.file_source, registry(), MAP_OPTIONS_DEFAULT)
	defer map_destroy(&map_)
	map_load_style_json(&map_, `{"version":8,"sprite":"http://s/sprite","sources":{},"layers":[]}`)
	updates := map_update_generation(&map_)
	run(&map_, &run_loop)
	testing.expect(t, map_update_generation(&map_) > updates)
	errors, _ := take_events(&map_, Map_Event_Sprite_Error)
	testing.expect(t, errors > 0)
	count := len(requests.urls)
	unwrap(t, map_set_scale_factor_logical(&map_, 2.0))
	run(&map_, &run_loop)
	testing.expect(t, len(requests.urls) > count)
	for url, i in requests.urls {
		testing.expectf(t, strings.contains(url, "@2x") == (i >= count), "%v: %s", i, url)
	}
}

@(test)
port__map__map__the_debug_dump_lists_the_sources :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	unwrap(t, map_add_source_json(&map_, "points", POINTS))
	logs := log_capture_make()
	defer log_capture_destroy(&logs)
	context.logger = logs.logger
	map_dump_debug_logs(&map_)
	settle(&map_)
	map_load_style_url(&map_, "http://style")
	map_dump_debug_logs(&map_)
	count :: proc(logs: ^Log_Capture, line: string) -> int {
		return log_capture_count(logs, .Info, LOG_TARGET_GENERAL, line)
	}
	testing.expect_value(t, count(&logs, strings.repeat("-", 80, context.temp_allocator)), 4)
	testing.expect_value(t, count(&logs, "styleURL: "), 1)
	testing.expect_value(t, count(&logs, "styleURL: http://style"), 1)
	testing.expect_value(t, count(&logs, "Source::id: points"), 2)
	testing.expect_value(t, count(&logs, "Source::loaded: 0"), 1)
	testing.expect_value(t, count(&logs, "Source::loaded: 1"), 1)
	testing.expect_value(t, log_capture_unchecked_count(&logs), 0)
}

// A player that does nothing, and the players that open it, which keep the
// sink of the last request.
Idle_Players :: struct {
	using arc:     support.Arc,
	video_players: Video_Players,
	sink:          Frame_Sink, // Owned.
	opened:        int,
}

@(rodata)
idle_player_vtable := Video_Player_VTable {
	play = proc(_: ^Video_Player) {},
	pause = proc(_: ^Video_Player) {},
	seek = proc(_: ^Video_Player, _: time.Duration) {},
	destroy = proc(self: ^Video_Player) {free(self, support.process_allocator())},
}

@(rodata)
idle_players_vtable := Video_Players_VTable {
	open = proc(
		self: ^Video_Players,
		request: Open_Request,
		allocator: runtime.Allocator,
	) -> (
		player: ^Video_Player,
		err: Maybe(string),
	) {
		request := request
		defer open_request_destroy(&request)
		players := container_of(self, Idle_Players, "video_players")
		frame_sink_destroy(&players.sink)
		players.sink = frame_sink_clone(&request.frames)
		players.opened += 1
		return new_clone(Video_Player{vtable = &idle_player_vtable}, support.process_allocator()), nil
	},
}

// A source that a video describes plays from the edit that adds it to the one
// that removes it, by the map's own players, and its GPU frames go with the
// images'.
@(test)
port__map__map__the_videos_follow_the_styles_edits :: proc(t: ^testing.T) {
	testkit.begin(t)
	Stub :: struct {}
	players := support.arc_create(Idle_Players{}, proc(self: ^Idle_Players) {
		frame_sink_destroy(&self.sink)
	})
	defer support.arc_release(players)
	players.video_players = {
		owner  = &players.arc,
		vtable = &idle_players_vtable,
	}
	options := MAP_OPTIONS_DEFAULT
	options.video_players = video_players_retain(&players.video_players)
	map_ := map_of(options)
	defer map_destroy(&map_)
	_, err := map_video_player(&map_, "video")
	expect_error(t, err, .Invalid_State, "style is not loaded")
	map_load_style_json(&map_, EMPTY)
	_, err = map_video_player(&map_, "video")
	expect_error(t, err, .Not_Found, "source \"video\" does not exist")

	urls := make([dynamic]string)
	append(&urls, strings.clone("a.mp4"))
	video := video_make(
		support.shared_slice_from_dynamic(urls, proc(url: ^string) {delete(url^)}),
		no_players_create(),
	)
	source := mln_style.source_make(
		"video",
		mln_style.Source_Data(mln_style.Image_Source_Type) {
			options = mln_style.Image_Source_Options{},
			description = support.arc_erased_create(support.erased_make(video, video_destroy)),
		},
	)
	unwrap(t, apply(&map_, mln_style.Edit_Add_Source(source)))
	testing.expect_value(t, players.opened, 1)
	player: ^Video_Player
	player, err = map_video_player(&map_, "video")
	testing.expect(t, player != nil && err == nil)

	image := mln_gfx.gpu_image_create(Stub{})
	weak := support.arc_downgrade(image)
	defer support.weak_release(&weak)
	texture := Image_Frame_Texture {
		source = image,
		region = {size = {1, 1}},
	}
	frame_sink_push(&players.sink, {size = {1, 1}, pixels = Video_Pixels_Image{texture}})
	testing.expect(t, mln_gfx.weak_gpu_image_is_live(&weak))
	map_clear_gpu_image_frames(&map_)
	testing.expect(t, !mln_gfx.weak_gpu_image_is_live(&weak))

	removed, ok := map_remove_source(&map_, "video")
	defer mln_style.source_destroy(&removed)
	testing.expect(t, ok)
	_, err = videos_player(&map_.videos, "video")
	testing.expect(t, err != nil)
}

// A TileJSON's attribution, which the source's own members lack, joins its
// JSON, and the source that changes so brings a second update.
@(test)
port__map__map__a_tilejsons_attribution_joins_the_sources_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	stub_file_source_set_global_response(file_source, {
		call = proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
			json_ := transmute([]u8)string(`{"tiles":["t"],"attribution":"us"}`)
			return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(json_)))
		},
	})
	map_ := map_over(&file_source.file_source, registry(), MAP_OPTIONS_DEFAULT)
	defer map_destroy(&map_)
	map_load_style_json(&map_, `{"version":8,"sources":{"v":{"type":"vector","url":"http://t"}},"layers":[]}`)
	json_, _ := map_source_json(&map_, "v")
	testing.expect_value(t, json_, `{"type":"vector","url":"http://t"}`)
	delete(json_)
	take_events(&map_, Map_Event_Idle)
	updates := map_update_generation(&map_)
	run(&map_, &run_loop)
	testing.expect_value(t, map_update_generation(&map_), updates + 2)
	changes, _ := take_events(&map_, Map_Event_Source_Changed)
	testing.expect_value(t, changes, 1)
	json_, _ = map_source_json(&map_, "v")
	testing.expect_value(t, json_, `{"type":"vector","url":"http://t","attribution":"us"}`)
	delete(json_)
}

// A camera command's events are the map's once its update is out.
@(test)
port__map__map__a_jump_reports_its_change_with_its_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := map_in(.Continuous, EMPTY)
	defer map_destroy(&map_)
	take_events(&map_, Map_Event_Idle)
	map_jump_to(&map_, &Camera_Options{zoom = 2.0})
	changes, _ := take_events(&map_, Map_Event_Camera_Did_Change)
	testing.expect_value(t, changes, 1)
	testing.expect(t, len(map_drain_command_ends(&map_)) > 0)
	testing.expect(t, len(map_drain_command_ends(&map_)) == 0)
}

PROJECTIONS :: [7]string {
	`"mercator"`,
	`"globe"`,
	`["step",["zoom"],"vertical-perspective",3,"mercator"]`,
	`["step",["zoom"],"vertical-perspective",5,"mercator"]`,
	`["step",["zoom"],"mercator",4,"vertical-perspective"]`,
	`["interpolate",["linear"],["zoom"],3,"vertical-perspective",3.2,"mercator"]`,
	`["step",["zoom"],"vertical-perspective",6,"mercator"]`,
}

// What the map answers to a case of `camera_fitting.tsv`: its first 19 columns,
// then the fits, their bounds and the camera that shows the first. In temp
// memory.
fitted_line :: proc(columns: []string) -> string {
	put :: proc(b: ^strings.Builder, value: Maybe(f64)) {
		if number, ok := value.?; ok {
			fmt.sbprintf(b, "\t%016x", transmute(u64)number)
		} else {
			strings.write_string(b, "\t-")
		}
	}
	put_camera :: proc(b: ^strings.Builder, camera: Camera_Options, err: mln_style.Error) {
		if err != nil {
			fmt.sbprintf(b, "\t!%s", err.message)
			return
		}
		center, ok := camera.center.?
		put(b, center.lat if ok else nil)
		put(b, center.lon if ok else nil)
		put(b, camera.zoom)
		put(b, camera.bearing)
		put(b, camera.pitch)
	}
	put_bounds :: proc(b: ^strings.Builder, bounds: mln_style.Lat_Lng_Bounds, err: mln_style.Error) {
		if err != nil {
			fmt.sbprintf(b, "\t!%s", err.message)
			return
		}
		bounds := bounds
		put(b, bounds.sw.lat)
		put(b, bounds.sw.lon)
		put(b, bounds.ne.lat)
		put(b, bounds.ne.lon)
	}
	location :: proc(lat, lon: f64) -> mln_style.Lat_Lng {
		location, err := mln_style.lat_lng_make(lat, lon)
		fmt.assertf(err == nil, "%v, %v is no location", lat, lon)
		return location
	}
	integer :: proc($T: typeid, text: string, base: int) -> T {
		value, ok := support.parse_int_radix(T, text, base)
		fmt.assertf(ok, "%q is no number", text)
		return value
	}

	v: [16]f64
	for &value, i in v {
		value = transmute(f64)integer(u64, columns[3 + i], 16)
	}
	options := MAP_OPTIONS_DEFAULT
	options.size = {integer(u32, columns[1], 10), integer(u32, columns[2], 10)}
	map_ := map_of(options)
	defer map_destroy(&map_)
	projections := PROJECTIONS
	projection := projections[integer(uint, columns[0], 10)]
	map_load_style_json(
		&map_,
		strings.concatenate(
			{`{"version":8,"projection":{"type":`, projection, `},"sources":{},"layers":[]}`},
			context.temp_allocator,
		),
	)
	settings := Camera_Settings_Options {
		min_zoom = v[10],
		max_zoom = v[11],
	}
	if v[12] >= 0.0 {
		settings.max_pitch = Pitch_Limit(v[12])
	} // Else the default limit, which grows with the zoom.
	settings_err := map_set_camera_settings(&map_, &settings)
	fmt.assertf(settings_err == nil, "%v", settings_err)

	line := strings.builder_make(context.temp_allocator)
	strings.write_string(&line, strings.join(columns[:19], "\t", context.temp_allocator))
	a, b := location(v[0], v[1]), location(v[2], v[3])
	fit := Camera_Fit_Options {
		pitch = v[4],
		bearing = v[5],
		margin = Edge_Insets{top = v[6], left = v[7], bottom = v[8], right = v[9]},
		focus = Focus{v[13], v[14]},
	}
	hull := mln_style.lat_lng_bounds_hull(a, b)
	camera, err := map_camera_for_lat_lng_bounds(&map_, &hull, &fit)
	put_camera(&line, camera, err)
	fit.max_zoom = v[15]
	fit.center = a
	fit.pitch = nil
	put_camera(&line, map_camera_for_lat_lngs(&map_, {a, b}, &fit))
	if err == nil {
		put_bounds(&line, map_lat_lng_bounds_for_camera(&map_, &camera))
		put_bounds(&line, map_lat_lng_bounds_for_camera_unwrapped(&map_, &camera))
		map_jump_to(&map_, &camera)
		put_camera(&line, camera_options_from_camera(map_camera(&map_)), nil)
	}
	return strings.to_string(line)
}

// The camera fits, the bounds of what they show and the jumps to them, bit for
// bit what the oracle's map gives (testdata/engine-map-02/README.md). Some of
// the fits never settle, as the projection changes between the zooms that they
// alternate between, and end on the lower zoom.
@(test)
port__map__map__camera_fits_match_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/engine-map-02/camera_fitting.tsv")
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.fail_now(t, path)
	}
	defer delete(data)
	rest := string(data)
	count := 0
	for expected in support.lines_next(&rest) {
		line := fitted_line(strings.split(expected, "\t", context.temp_allocator))
		testing.expectf(t, testkit.golden_text(line, expected), "case %v:\n%s\nnot\n%s", count, line, expected)
		count += 1
	}
	testing.expect(t, count > 0)
}

// The arguments of an operation of `camera_ops.txt`, nil for `-`.
Op_Values :: [16]Maybe(f64)

// What `apply_op` keeps between the operations of a script.
Replay :: struct {
	map_:  Map, // Owned.
	start: time.Tick,
	now:   time.Tick,
}

put_bits :: proc(b: ^strings.Builder, value: f64) {
	fmt.sbprintf(b, " %016x", transmute(u64)value)
}

location_of :: proc(lat, lon: Maybe(f64)) -> Maybe(mln_style.Lat_Lng) {
	if lat == nil || lon == nil {
		return nil
	}
	location, err := mln_style.lat_lng_make(lat.?, lon.?)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lon)
	return location
}

insets_of :: proc(v: []Maybe(f64)) -> Maybe(Edge_Insets) {
	if v[0] == nil {
		return nil
	}
	return Edge_Insets{top = v[0].?, left = v[1].?, bottom = v[2].?, right = v[3].?}
}

animation_of :: proc(milliseconds: Maybe(f64)) -> Animation_Options {
	duration, ok := milliseconds.?
	return {duration = time.Duration(i64(duration)) * time.Millisecond} if ok else {}
}

projection_json :: proc(index: Maybe(f64)) -> string {
	projections := PROJECTIONS
	return strings.concatenate({`{"type":`, projections[int(index.? or_else 0)], `}`}, context.temp_allocator)
}

hold_at :: proc(map_: ^Map, now: time.Tick) {
	clock := map_frame_clock(map_)
	defer transform_frame_clock_destroy(&clock)
	transform_frame_clock_hold(&clock, now)
}

start_map :: proc(replay: ^Replay, v: ^Op_Values) {
	map_destroy(&replay.map_)
	options := MAP_OPTIONS_DEFAULT
	options.size = {u32(v[0].? or_else 0), u32(v[1].? or_else 0)}
	switch v[2].? or_else 0 {
	case 1:
		options.map_mode = .Static
	case 2:
		options.map_mode = .Tile
	}
	replay.map_ = map_of(options)
	replay.now = replay.start
	hold_at(&replay.map_, replay.now)
	map_load_style_json(
		&replay.map_,
		strings.concatenate(
			{
				`{"version":8,`,
				`"terrain":{"source":"dem"},` if v[4] == 1.0 else "",
				`"projection":`,
				projection_json(v[3]),
				`,"sources":{"dem":{"type":"raster-dem","tiles":["t"]}},"layers":[]}`,
			},
			context.temp_allocator,
		),
	)
}

// Does the operation `op` of a script, and writes what it answers.
apply_op :: proc(replay: ^Replay, op: string, v: ^Op_Values, out: ^strings.Builder) {
	map_ := &replay.map_
	err: mln_style.Error
	switch op {
	case "map":
		start_map(replay, v)
	case "jump", "update":
		camera := Camera_Options {
			center          = location_of(v[0], v[1]),
			zoom            = v[2],
			bearing         = v[3],
			pitch           = v[4],
			roll            = v[5],
			center_altitude = v[6],
		}
		if op == "jump" {
			map_jump_to(map_, &camera)
			break
		}
		update := Camera_Update {
			mode      = Camera_Update_Mode(int(v[7].?)),
			camera    = camera,
			animation = animation_of(v[9]),
			phase     = Gesture_Phase(int(v[8].?)),
		}
		map_update_camera(map_, &update)
	case "delta":
		delta := Camera_Delta {
			phase     = Gesture_Phase(int(v[0].?)),
			scale     = v[3],
			bearing   = v[4],
			pitch     = v[5],
			animation = animation_of(v[8]),
		}
		if v[1] != nil {
			delta.offset = Screen_Coordinate{v[1].?, v[2].?}
		}
		if v[6] != nil {
			delta.anchor = Screen_Coordinate{v[6].?, v[7].?}
		}
		if _, delta_err := map_apply_camera_delta(map_, &delta); delta_err != .None {
			strings.write_string(out, " !")
			camera_error_format(out, delta_err)
		}
	case "settings":
		options := Camera_Settings_Options {
			min_zoom  = v[0],
			max_zoom  = v[1],
			min_pitch = v[2],
		}
		if v[3] != nil {
			options.max_pitch = Pitch_Limit(v[3].?)
		}
		if v[4] != nil {
			options.constrain_mode = Constrain_Mode(int(v[4].?))
		}
		if v[5] != nil {
			options.animation = animation_of(v[5])
		}
		if v[6] != nil {
			options.bounds = mln_style.lat_lng_bounds_hull(location_of(v[6], v[7]).?, location_of(v[8], v[9]).?)
		}
		err = map_set_camera_settings(map_, &options)
	case "viewport":
		options := Viewport_Options {
			padding        = insets_of(v[0:4]),
			padding_keep   = .Picture if v[4] == 1.0 else .Center,
			frustum_offset = insets_of(v[7:11]),
		}
		if v[5] != nil {
			options.north_orientation = North_Orientation(int(v[5].?))
		}
		if v[6] != nil {
			options.center_clamped_to_ground = v[6] == 1.0
		}
		if v[11] != nil {
			options.camera_projection = Camera_Projection(Camera_Projection_Oblique{{v[11].?, v[12].?}})
		}
		map_set_viewport_options(map_, &options)
	case "tick":
		replay.now = time.tick_add(replay.now, time.Duration(i64(v[0].?)) * time.Millisecond)
		hold_at(map_, replay.now)
		map_sample_frame(map_)
	case "free":
		snapshot := map_snapshot(map_)
		defer map_snapshot_destroy(&snapshot)
		position := snapshot.free_camera.position
		position.x += v[0].?
		position.y += v[1].?
		position.z *= v[2].?
		camera := Free_Camera_Options {
			position    = position,
			orientation = snapshot.free_camera.orientation,
		}
		map_set_free_camera_options(map_, &camera)
	case "ground":
		ground := slope_create(v[0].?, v[1].?, v[2].?) if v[0] != nil else nil
		map_handle_renderer_event(map_, Renderer_Event_Terrain_Elevation(ground))
	case "projection":
		err = map_set_style_root_property(map_, "projection", projection_json(v[0]))
	case "still":
		err = map_request_still_image(map_)
	case "frame":
		repaint: Repaint = Repaint_Idle{}
		if v[0] == 1.0 {
			repaint = Repaint_Now{}
		} else if v[0] != 0.0 {
			repaint = Repaint_At(time.tick_add(replay.now, time.Duration(i64(v[0].?)) * time.Millisecond))
		}
		finished(
			map_,
			repaint,
			map_pending_still_image(map_),
			mln_style.error_failed("lost") if v[2] == 1.0 else nil,
			.Partial if v[1] == 1.0 else .Full,
		)
	case "cancel":
		map_cancel_transitions(map_)
	case "pixel":
		location, pixel_err := map_lat_lng_for_pixel(map_, &Screen_Coordinate{v[0].?, v[1].?}, .Unwrapped)
		if pixel_err != nil {
			err = pixel_err
			break
		}
		projected := map_pixel_for_lat_lng(map_, &location)
		put_bits(out, location.lat)
		put_bits(out, location.lon)
		put_bits(out, projected.point.x)
		put_bits(out, projected.point.y)
		put_bits(out, projected.camera_distance)
	case:
		fmt.panicf("no operation %q", op)
	}
	if err != nil {
		fmt.sbprintf(out, " !%s", err.message)
	}
}

// Writes what the map shows and reports after an operation.
put_state :: proc(replay: ^Replay, out: ^strings.Builder) {
	map_ := &replay.map_
	if still_err, ended := map_take_still_image(map_); ended {
		fmt.sbprintf(out, " still:%s", still_err.message if still_err != nil else "")
	}
	strings.write_string(out, " |")
	snapshot := map_snapshot(map_)
	defer map_snapshot_destroy(&snapshot)
	camera := snapshot.view.camera
	put_bits(out, camera.center.lat)
	put_bits(out, camera.center.lon)
	put_bits(out, camera.center_altitude)
	put_bits(out, camera.focus.x)
	put_bits(out, camera.focus.y)
	put_bits(out, camera.zoom)
	put_bits(out, camera.bearing)
	put_bits(out, camera.pitch)
	put_bits(out, camera.roll)
	fmt.sbprintf(
		out,
		" | %d %d %d %d %d %d ",
		snapshot.generation,
		snapshot.update_generation,
		int(snapshot.transition_in_progress),
		int(snapshot.gesture_in_progress),
		int(snapshot.globe_rendering),
		int(map_has_pending_update(map_)),
	)
	if at, ok := map_.repaint_at.?; ok {
		fmt.sbprintf(out, "%d ", i64(time.tick_diff(replay.start, at) / time.Millisecond))
	} else {
		strings.write_string(out, "- ")
	}
	// The ends first: that brings the camera's events to the map's.
	ends := map_drain_command_ends(map_)
	events := event_queue_take(&map_.events)
	defer delete(events)
	for &event in events {
		letter: byte = 'o'
		#partial switch e in event {
		case Map_Event_Camera_Will_Change:
			letter = 'W'
		case Map_Event_Camera_Is_Changing:
			letter = 'C'
		case Map_Event_Camera_Did_Change:
			letter = 'D'
		case Camera_Notch:
			letter = 'N'
		case Map_Event_Camera_Motion_Changed:
			letter = 'M'
		case Map_Event_Idle:
			letter = 'I'
		case Map_Event_Render_Error:
			letter = 'E'
		case Render_Frame_Status:
			letter = 'R' if e.needs_repaint else 'F'
		}
		strings.write_byte(out, letter)
		map_event_destroy(&event)
	}
	fmt.sbprintf(out, " %d", len(ends))
}

// Scripts of camera commands, gestures, settings, grounds, frames and still
// images leave the map as they leave the oracle's: its camera bit for bit, its
// generations, its pending work, and the events it reports in their order
// (testdata/engine-map-02/README.md).
@(test)
port__map__map__camera_scripts_match_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	read :: proc(t: ^testing.T, name: string) -> []u8 {
		path := testkit.package_file(name)
		data, err := os.read_entire_file(path, context.allocator)
		if err != nil {
			testing.fail_now(t, path)
		}
		return data
	}
	script, expected :=
		read(t, "testdata/engine-map-02/camera_ops.txt"), read(t, "testdata/engine-map-02/camera_ops.expected.txt")
	defer delete(script)
	defer delete(expected)
	replay := Replay {
		start = start_time(),
	}
	defer map_destroy(&replay.map_)
	lines, answers := string(script), string(expected)
	count := 0
	for line in support.lines_next(&lines) {
		words := strings.split(line, " ", context.temp_allocator)
		values: Op_Values
		for word, i in words[1:] {
			if word != "-" {
				bits, ok := support.parse_int_radix(u64, word, 16)
				fmt.assertf(ok, "%q is no number", word)
				values[i] = transmute(f64)bits
			}
		}
		out := strings.builder_make(context.temp_allocator)
		strings.write_string(&out, words[0])
		apply_op(&replay, words[0], &values, &out)
		put_state(&replay, &out)
		answer, more := support.lines_next(&answers)
		if !more || !testkit.golden_text(strings.to_string(out), answer, tolerance = 1e-6) {
			testing.expectf(t, false, "line %v, %s:\n%s\nnot\n%s", count + 1, line, strings.to_string(out), answer)
			return
		}
		count += 1
	}
	testing.expect(t, count > 0)
}
