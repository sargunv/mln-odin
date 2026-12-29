#+test
#+private file
package mln_engine

// The map's event queue: what it reports to its owner, what it does with the
// events of its style and renderer, and its waker.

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

// Takes ownership of `options`. Free the map with `map_destroy`.
map_ :: proc(options: Map_Options, run_loop: ^Queue(struct {})) -> Map {
	return test_map(&stub_file_source_on_queue(run_loop, .Asynchronous).file_source, options)
}

// Reports `event` to the map as its renderer would. Takes ownership of
// `event`, whose memory comes from `support.process_allocator()`.
report :: proc(map_: ^Map, event: Renderer_Event) {
	events := map_renderer_events(map_)
	defer event_queue_destroy(&events)
	event_queue_push(&events, event)
}

// The `update_id` of the map's latest update, which a frame of it names.
latest_update :: proc(map_: ^Map) -> Update_Id {
	reader := map_update_reader(map_)
	defer update_reader_destroy(&reader)
	update, ok := update_reader_latest(&reader)
	defer update_destroy(&update)
	return update.parameters.update_id if ok else Update_Id(0)
}

// The still image request numbered `n`.
still :: proc(n: u64) -> Still_Image_Id {
	assert(n != 0, "requests number from 1")
	return Still_Image_Id(n)
}

// No counters, for the event of a frame: a strong reference.
no_stats :: proc() -> ^mln_gfx.Shared_Rendering_Stats {
	return mln_gfx.shared_rendering_stats_create({}, support.process_allocator())
}

// The report of a `Full` frame of `map_`'s latest update.
full_frame :: proc(map_: ^Map) -> Renderer_Event {
	return Renderer_Event_Render_Frame_Finished {
		mode = .Full,
		repaint = Repaint_Idle{},
		placement_changed = false,
		still_image = 0,
		update_id = latest_update(map_),
		stats = no_stats(),
		error = nil,
	}
}

// For what `map_drain_events` returns.
events_destroy :: proc(events: []Map_Event) {
	support.destroy_all(events[:], map_event_destroy)
	delete(events, context.allocator)
}

discard_events :: proc(map_: ^Map) {
	events_destroy(map_drain_events(map_))
}

hold_frame_clock :: proc(map_: ^Map, time_: Maybe(time.Tick)) {
	clock := map_frame_clock(map_)
	defer transform_frame_clock_destroy(&clock)
	transform_frame_clock_hold(&clock, time_)
}

snapshot_camera :: proc(map_: ^Map) -> Camera_Options {
	snapshot := map_snapshot(map_)
	defer map_snapshot_destroy(&snapshot)
	return camera_options_from_camera(snapshot.view.camera)
}

// Fails the test `t` with the error, if there is one.
unwrap :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

// Takes ownership of `edit`.
apply :: proc(map_: ^Map, edit: mln_style.Edit) -> (err: mln_style.Error) {
	return mln_style.style_apply(map_edit_style(map_).style, edit)
}

set_global_state :: proc(map_: ^Map, name, json_: string) -> (err: mln_style.Error) {
	return mln_style.style_set_global_state_property_json(map_edit_style(map_).style, name, json_)
}

// A waker that adds one to `wakes`, which outlives the map.
counting_waker :: proc(wakes: ^int) -> ^Event_Queue_Waker {
	return support.arc_closure_create(wakes, proc(env: rawptr) {
		sync.atomic_add_explicit((^^int)(env)^, 1, .Seq_Cst)
	})
}

// Whether `events` has a `Map_Event_Idle`.
has_idle :: proc(events: []Map_Event) -> bool {
	for &event in events {
		if _, idle := event.(Map_Event_Idle); idle {
			return true
		}
	}
	return false
}

// Field by field: `==` compares the struct's padding too.
same_change :: proc(a, b: Camera_Change) -> bool {
	return(
		a.mode == b.mode &&
		a.source == b.source &&
		a.parts == b.parts &&
		a.gesture_in_progress == b.gesture_in_progress &&
		a.transition_in_progress == b.transition_in_progress \
	)
}

STYLE :: `{"version": 8, "center": [10, 20], "zoom": 3, "sources": {}, "layers": []}`

@(test)
map__tests__map_events__camera_commands_report_their_changes_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(MAP_OPTIONS_DEFAULT, &run_loop)
	defer map_destroy(&map_)
	discard_events(&map_)

	map_jump_to(&map_, &Camera_Options{zoom = 2.0})
	change := Camera_Change {
		mode   = .Immediate,
		source = .Command,
	}
	events := map_drain_events(&map_)
	defer events_destroy(events)
	matches := false
	if len(events) == 2 {
		will, is_will := events[0].(Map_Event_Camera_Will_Change)
		did, is_did := events[1].(Map_Event_Camera_Did_Change)
		matches =
			is_will && is_did && same_change(Camera_Change(will), change) && same_change(Camera_Change(did), change)
	}
	testing.expectf(t, matches, "%v", events)
	left := map_drain_events(&map_)
	defer events_destroy(left)
	testing.expect(t, len(left) == 0)
}

@(test)
map__tests__map_events__a_style_load_applies_in_the_call_that_loads_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(MAP_OPTIONS_DEFAULT, &run_loop)
	defer map_destroy(&map_)
	updates := map_update_generation(&map_)
	map_load_style_json(&map_, STYLE)
	// The map applies the style's camera as the style loads.
	testing.expect_value(t, snapshot_camera(&map_).zoom, Maybe(f64)(3.0))
	testing.expect(t, map_update_generation(&map_) > updates)

	events := map_drain_events(&map_)
	defer events_destroy(events)
	// -1 where there is none.
	loading, loaded := -1, -1
	for &event, i in events {
		#partial switch _ in event {
		case Map_Event_Loading_Started:
			if loading == -1 {
				loading = i
			}
		case Map_Event_Style_Loaded:
			if loaded == -1 {
				loaded = i
			}
		case:
		}
	}
	testing.expectf(t, loading != -1 && loading < loaded, "%v", events)

	// Only the first style moves the camera.
	map_load_style_json(&map_, `{"version": 8, "zoom": 6, "sources": {}, "layers": []}`)
	testing.expect_value(t, snapshot_camera(&map_).zoom, Maybe(f64)(3.0))
}

@(test)
map__tests__map_events__a_camera_command_after_a_style_load_wins_over_the_style_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(MAP_OPTIONS_DEFAULT, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, STYLE)
	// The owner has the map handle the load before the command, so the
	// style's center stays and the command's zoom applies.
	map_process_events(&map_)
	map_jump_to(&map_, &Camera_Options{zoom = 5.0})
	camera := snapshot_camera(&map_)
	testing.expect_value(t, camera.zoom, Maybe(f64)(5.0))
	center, ok := camera.center.?
	testing.expect(t, ok, "center")
	testkit.expect_abs_diff_eq(t, center.lat, 20.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, center.lon, 10.0, epsilon = 1e-9)
}

// A style that draws the globe below zoom 3 and Mercator above.
GLOBE_BELOW_3 :: `{"version": 8, "sources": {}, "layers": [],
    "projection": {"type": ["step", ["zoom"], "vertical-perspective", 3, "mercator"]}}`

// The zoom that a jump from zoom 5 to -0.5 at 60° N lands on. A viewport
// taller than the world keeps Mercator above zoom 1, which the globe
// doesn't, so the jump lands on -0.5 only when the transform has the
// projection that the style gives at -0.5.
lowest_jump :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) -> f64 {
	center, err := mln_style.lat_lng_make(60.0, 0.0)
	unwrap(t, err, loc)
	map_jump_to(map_, &Camera_Options{center = center, zoom = 5.0})
	map_jump_to(map_, &Camera_Options{zoom = -0.5})
	zoom, ok := snapshot_camera(map_).zoom.?
	testing.expect(t, ok, "zoom", loc = loc)
	return zoom
}

@(test)
map__tests__map_events__each_change_to_the_style_projection_reaches_the_transform :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	stub_file_source_set_response(file_source, .Style, {
		call = proc(_: rawptr, _: ^Resource) -> Maybe(Response) {
			return response_ok(
				mln_wire.shared_bytes_create(slice.clone_to_dynamic(transmute([]u8)string(GLOBE_BELOW_3))),
			)
		},
	})
	options := MAP_OPTIONS_DEFAULT
	options.size = {512, 1024}
	map_ := test_map(&file_source.file_source, options)
	defer map_destroy(&map_)
	testing.expect(t, lowest_jump(t, &map_) >= 1.0)

	// A style load.
	map_load_style_url(&map_, "http://style")
	map_process_events(&map_)
	state: struct{}
	queue_run_once(&run_loop, &state)
	map_process_events(&map_)
	style_loader_wait_jobs(&map_.loader)
	map_process_events(&map_)
	testing.expect(t, map_.loader.document_loaded)
	testkit.expect_abs_diff_eq(t, lowest_jump(t, &map_), -0.5, epsilon = 1e-9)
	globe_below_3 := mln_style.projection_clone(map_.style.style.projection)

	// A style's JSON that replaces it.
	map_load_style_json(&map_, STYLE)
	testing.expect(t, lowest_jump(t, &map_) >= 1.0)

	// An edit.
	unwrap(t, apply(&map_, globe_below_3))
	testkit.expect_abs_diff_eq(t, lowest_jump(t, &map_), -0.5, epsilon = 1e-9)

	// A JSON edit.
	{
		edit := map_edit_style(&map_)
		unwrap(t, mln_style.style_set_root_property_json(edit.style, "projection", `{"type":"mercator"}`))
	}
	testing.expect(t, lowest_jump(t, &map_) >= 1.0)
}

@(test)
map__tests__map_events__a_global_state_change_reaches_the_transform_through_the_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	options := MAP_OPTIONS_DEFAULT
	options.size = {512, 1024}
	map_ := map_(options, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(
		&map_,
		`{"version": 8, "sources": {}, "layers": [],
            "state": {"projectionType": {"default": "vertical-perspective"}},
            "projection": {"type": ["global-state", "projectionType"]}}`,
	)
	testkit.expect_abs_diff_eq(t, lowest_jump(t, &map_), -0.5, epsilon = 1e-9)

	unwrap(t, set_global_state(&map_, "projectionType", `"mercator"`))
	testing.expect(t, lowest_jump(t, &map_) >= 1.0)

	unwrap(t, set_global_state(&map_, "projectionType", "null"))
	testkit.expect_abs_diff_eq(t, lowest_jump(t, &map_), -0.5, epsilon = 1e-9)
}

@(test)
map__tests__map_events__the_waker_runs_when_the_map_has_events :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(MAP_OPTIONS_DEFAULT, &run_loop)
	defer map_destroy(&map_)
	discard_events(&map_)
	wakes := 0 // atomic
	map_set_waker(&map_, counting_waker(&wakes))
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 0)

	report(&map_, Renderer_Event_Invalidate{})
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 1)
	updates := map_update_generation(&map_)
	map_process_events(&map_)
	testing.expect_value(t, map_update_generation(&map_), updates + 1)
}

// A frame that only waits for a symbol placement asks for no update, and
// the map isn't settled or idle, until its owner repaints it then. The
// repaint shows the map at that time, though the host's last frame time
// still counts and comes before it.
@(test)
map__tests__map_events__a_frame_waiting_for_a_placement_asks_for_no_update_until_then :: proc(t: ^testing.T) {
	testkit.begin(t)
	frame :: proc(map_: ^Map, repaint: Repaint) -> Renderer_Event {
		return Renderer_Event_Render_Frame_Finished {
			mode = .Full,
			repaint = repaint,
			placement_changed = false,
			still_image = 0,
			update_id = latest_update(map_),
			stats = no_stats(),
			error = nil,
		}
	}
	finished :: proc(map_: ^Map) -> (settled: Maybe(bool), idle: bool) {
		events := map_drain_events(map_)
		defer events_destroy(events)
		for &event in events {
			if status, ok := event.(Render_Frame_Status); ok {
				settled = !status.needs_repaint
				break
			}
		}
		return settled, has_idle(events)
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = .Continuous
	map_ := map_(options, &run_loop)
	defer map_destroy(&map_)
	// The host's frame times, which a held clock ignores.
	hold_frame_clock(&map_, nil)
	map_load_style_json(&map_, STYLE)
	map_process_events(&map_)
	discard_events(&map_)

	now := mln_style.clock_now(nil)
	map_set_frame_time(&map_, time.tick_add(now, -20 * time.Millisecond))
	at := time.tick_add(now, -10 * time.Millisecond)
	updates := map_update_generation(&map_)
	report(&map_, frame(&map_, Repaint_At(at)))
	map_process_events(&map_)
	testing.expectf(t, map_update_generation(&map_) == updates, "no update until the owner repaints")
	testing.expect_value(t, map_.repaint_at, Maybe(time.Tick)(at))
	settled, idle := finished(&map_)
	testing.expect_value(t, settled, Maybe(bool)(false))
	testing.expect_value(t, idle, false)

	map_trigger_repaint(&map_)
	testing.expect_value(t, map_.repaint_at, nil)
	{
		reader := map_update_reader(&map_)
		defer update_reader_destroy(&reader)
		update, ok := update_reader_latest(&reader)
		defer update_destroy(&update)
		if !ok {
			testing.fail_now(t, "an update")
		}
		time_point, has_time := update.parameters.time_point.?
		testing.expect(t, has_time && time.tick_diff(at, time_point) >= 0, "the repaint shows the map at its time")
	}
	report(&map_, frame(&map_, Repaint_Idle{}))
	map_process_events(&map_)
	settled, idle = finished(&map_)
	testing.expect_value(t, settled, Maybe(bool)(true))
	testing.expect_value(t, idle, true)
}

// On a held clock, the time the map changes next comes once the holder
// moves the clock past it, whatever the system's clock says.
@(test)
map__tests__map_events__a_held_clock_brings_the_next_change_once_it_passes_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	frame :: proc(map_: ^Map, at: time.Tick) -> Renderer_Event {
		return Renderer_Event_Render_Frame_Finished {
			mode = .Full,
			repaint = Repaint_At(at),
			placement_changed = false,
			still_image = 0,
			update_id = latest_update(map_),
			stats = no_stats(),
			error = nil,
		}
	}
	time_point :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) -> Maybe(time.Tick) {
		reader := map_update_reader(map_)
		defer update_reader_destroy(&reader)
		update, ok := update_reader_latest(&reader)
		defer update_destroy(&update)
		if !ok {
			testing.fail_now(t, "an update", loc)
		}
		return update.parameters.time_point
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = .Continuous
	map_ := map_(options, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, STYLE)
	map_process_events(&map_)
	discard_events(&map_)
	// An hour ago: the system's clock is long past the change.
	held := time.tick_add(start_time(), -3600 * time.Second)
	at := time.tick_add(held, 300 * time.Millisecond)
	hold_frame_clock(&map_, held)

	report(&map_, frame(&map_, at))
	map_process_events(&map_)
	map_trigger_repaint(&map_)
	testing.expectf(t, time_point(t, &map_) == held, "the change hasn't come")

	report(&map_, frame(&map_, at))
	map_process_events(&map_)
	hold_frame_clock(&map_, at)
	map_trigger_repaint(&map_)
	testing.expect_value(t, time_point(t, &map_), Maybe(time.Tick)(at))
}

// While a host's frame clock samples a running animation, each frame
// already showed the animation at its time: the frame's report adds no
// update, which would show the frame's camera again and report it as
// moving again. Without the clock, the report's update is what moves it.
@(test)
map__tests__map_events__a_frame_report_adds_no_update_while_the_frame_clock_samples_an_animation :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	moving :: proc(events: []Map_Event) -> int {
		count := 0
		for &event in events {
			if _, ok := event.(Map_Event_Camera_Is_Changing); ok {
				count += 1
			}
		}
		return count
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = .Continuous
	map_ := map_(options, &run_loop)
	defer map_destroy(&map_)
	// The host's frame times, which a held clock ignores. One ahead of the
	// system's clock stays fresh however slowly the test runs.
	hold_frame_clock(&map_, nil)
	frame := time.tick_add(mln_style.clock_now(nil), 3600 * time.Second)
	map_set_frame_time(&map_, frame)
	map_load_style_json(&map_, STYLE)
	map_update_camera(
		&map_,
		&Camera_Update{mode = .Ease, camera = {zoom = 10.0}, animation = {duration = 60 * time.Second}},
	)

	// The frame's sample updates the map once.
	updates := map_update_generation(&map_)
	map_set_frame_time(&map_, time.tick_add(frame, 16 * time.Millisecond))
	testing.expect_value(t, map_update_generation(&map_), updates + 1)
	map_process_events(&map_)
	discard_events(&map_)
	report(&map_, full_frame(&map_))
	map_process_events(&map_)
	{
		events := map_drain_events(&map_)
		defer events_destroy(events)
		testing.expect_value(t, map_update_generation(&map_), updates + 1)
		testing.expectf(t, moving(events) == 0, "%v", events)
	}

	map_set_frame_time(&map_, nil)
	discard_events(&map_)
	updates = map_update_generation(&map_)
	report(&map_, full_frame(&map_))
	map_process_events(&map_)
	events := map_drain_events(&map_)
	defer events_destroy(events)
	testing.expect_value(t, map_update_generation(&map_), updates + 1)
	testing.expectf(t, moving(events) == 1, "%v", events)
}

@(test)
map__tests__map_events__the_reports_waker_runs_for_reports_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(MAP_OPTIONS_DEFAULT, &run_loop)
	defer map_destroy(&map_)
	discard_events(&map_)
	wakes := 0 // atomic
	map_set_reports_waker(&map_, counting_waker(&wakes))

	// The map's own call reports its events, which its owner drains.
	map_jump_to(&map_, &Camera_Options{zoom = 2.0})
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 0)
	events := map_drain_events(&map_)
	defer events_destroy(events)
	testing.expect(t, len(events) != 0)

	report(&map_, Renderer_Event_Invalidate{})
	testing.expect_value(t, sync.atomic_load_explicit(&wakes, .Seq_Cst), 1)
}

@(test)
map__tests__map_events__missing_images_reach_the_owner :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(MAP_OPTIONS_DEFAULT, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, STYLE)
	unwrap(t, apply(&map_, image("present")))
	discard_events(&map_)

	report(&map_, strings.clone("present", support.process_allocator()))
	report(&map_, strings.clone("absent", support.process_allocator()))
	events := map_drain_events(&map_)
	defer events_destroy(events)
	missing := make([dynamic]string, context.temp_allocator)
	for &event in events {
		if absent, ok := event.(Map_Event_Style_Image_Missing); ok {
			append(&missing, absent.id)
		}
	}
	testing.expectf(t, slice.equal(missing[:], []string{"absent"}), "%v", missing)
}

// Takes ownership of `image_`.
shared_image :: proc(image_: mln_style.Style_Image) -> ^mln_style.Style_Image {
	return support.arc_create(image_, mln_style.style_image_destroy)
}

// A strong reference.
image :: proc(id: string) -> ^mln_style.Style_Image {
	pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {1, 1})
	image_, err := mln_style.style_image_make(strings.clone(id), pixels, 1.0, false, {}, {}, nil, nil, nil)
	assert(err == nil, "image")
	return shared_image(image_)
}

// Copies each of `ids`.
unused_images :: proc(ids: []string) -> Renderer_Event {
	unused := make([dynamic]string, support.process_allocator())
	for id in ids {
		append(&unused, strings.clone(id, support.process_allocator()))
	}
	return unused
}

has_image :: proc(map_: ^Map, id: string) -> bool {
	return mln_style.style_image(&map_.style.style, id) != nil
}

@(test)
map__tests__map_events__the_unused_image_policy_decides_what_stays :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		policy: Unused_Style_Image_Policy,
		kept:   bool,
	}
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	for case_ in ([2]Case{{.Remove, false}, {.Keep, true}}) {
		options := MAP_OPTIONS_DEFAULT
		options.unused_style_image_policy = case_.policy
		map_ := map_(options, &run_loop)
		defer map_destroy(&map_)
		map_load_style_json(&map_, STYLE)
		unwrap(t, apply(&map_, image("marker")))
		report(&map_, unused_images({"marker"}))
		map_process_events(&map_)
		testing.expectf(t, has_image(&map_, "marker") == case_.kept, "%v", case_.policy)
	}
}

@(test)
map__tests__map_events__an_image_that_keeps_itself_outlasts_the_remove_policy :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	map_ := map_(MAP_OPTIONS_DEFAULT, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, STYLE)
	shared := image("kept")
	kept := mln_style.style_image_clone(shared)
	support.arc_release(shared)
	kept.keep_unused = true
	unwrap(t, apply(&map_, shared_image(kept)))
	unwrap(t, apply(&map_, image("dropped")))
	report(&map_, unused_images({"kept", "dropped"}))
	map_process_events(&map_)
	testing.expect(t, has_image(&map_, "kept"))
	testing.expect(t, !has_image(&map_, "dropped"))
}

expect_no_still_image :: proc(t: ^testing.T, map_: ^Map, message := "", loc := #caller_location) {
	_, ended := map_take_still_image(map_)
	testing.expect(t, !ended, message, loc = loc)
}

expect_still_image :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) {
	err, ended := map_take_still_image(map_)
	testing.expect(t, ended && err == nil, loc = loc)
}

@(test)
map__tests__map_events__a_still_image_completes_with_a_full_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	frame :: proc(
		stats: ^mln_gfx.Shared_Rendering_Stats,
		mode: Render_Mode,
		still_image: Still_Image_Id,
	) -> Renderer_Event {
		return Renderer_Event_Render_Frame_Finished {
			mode = mode,
			repaint = Repaint_Idle{},
			placement_changed = false,
			still_image = still_image,
			update_id = 0,
			stats = support.arc_clone(stats),
			error = nil,
		}
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	map_ := map_(options, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, STYLE)
	map_process_events(&map_)
	unwrap(t, map_request_still_image(&map_))

	stats := no_stats()
	defer support.arc_release(stats)
	report(&map_, frame(stats, .Partial, still(1)))
	map_process_events(&map_)
	expect_no_still_image(t, &map_)
	report(&map_, frame(stats, .Full, still(1)))
	map_process_events(&map_)
	expect_still_image(t, &map_)
	expect_no_still_image(t, &map_)
	{
		snapshot := map_snapshot(&map_)
		defer map_snapshot_destroy(&snapshot)
		testing.expect(t, snapshot.fully_loaded)
	}

	// A full frame of the first image's update, drawn late, doesn't complete
	// the next image, nor does a request while one is on its way.
	unwrap(t, map_request_still_image(&map_))
	testing.expect(t, map_request_still_image(&map_) != nil)
	report(&map_, frame(stats, .Full, still(1)))
	map_process_events(&map_)
	expect_no_still_image(t, &map_)
	report(&map_, frame(stats, .Full, still(2)))
	map_process_events(&map_)
	expect_still_image(t, &map_)
}

// A frame whose tile's wake reaches the map after the frame took the tile
// in, but before its report, leaves the map idle only once: the frame of
// the map's answer to the wake does, and the earlier frame doesn't.
@(test)
map__tests__map_events__a_continuous_map_goes_idle_once_on_the_frame_of_its_last_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	idles :: proc(map_: ^Map) -> int {
		events := map_drain_events(map_)
		defer events_destroy(events)
		count := 0
		for &event in events {
			if _, idle := event.(Map_Event_Idle); idle {
				count += 1
			}
		}
		return count
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = .Continuous
	map_ := map_(options, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, STYLE)
	map_process_events(&map_)
	discard_events(&map_)
	frame := full_frame(&map_)
	updates := map_update_generation(&map_)
	report(&map_, Renderer_Event_Invalidate{})
	report(&map_, frame)
	map_process_events(&map_)
	testing.expectf(t, map_update_generation(&map_) == updates + 1, "the wake makes an update")
	testing.expectf(t, idles(&map_) == 0, "a frame of an earlier update left the map idle")
	report(&map_, full_frame(&map_))
	map_process_events(&map_)
	testing.expect_value(t, idles(&map_), 1)
}

// The report of a frame of `map_`'s latest update for the still image
// `still_image`, or for none (0), with everything loaded, that failed on the
// GPU with `message`, if it did.
failed_frame :: proc(map_: ^Map, still_image: Still_Image_Id, message: Maybe(string)) -> Renderer_Event {
	error: mln_style.Error
	if text, ok := message.?; ok {
		error = mln_style.error_clone(mln_style.error_failed(text), support.process_allocator())
	}
	return Renderer_Event_Render_Frame_Finished {
		mode = .Full,
		repaint = Repaint_Idle{},
		placement_changed = false,
		still_image = still_image,
		update_id = latest_update(map_),
		stats = no_stats(),
		error = error,
	}
}

// The render errors in `events`, in temp memory.
render_errors :: proc(events: []Map_Event) -> []string {
	errors := make([dynamic]string, context.temp_allocator)
	for &event in events {
		if error, ok := event.(Map_Event_Render_Error); ok {
			append(&errors, strings.clone(error.message, context.temp_allocator))
		}
	}
	return errors[:]
}

expect_render_errors :: proc(t: ^testing.T, map_: ^Map, expected: []string, loc := #caller_location) {
	events := map_drain_events(map_)
	defer events_destroy(events)
	errors := render_errors(events)
	testing.expectf(t, slice.equal(errors, expected), "%v, not %v", errors, expected, loc = loc)
}

// A frame that failed fails the still image it was drawn for, with its
// error, and no other: not one asked for after that image ended, which a
// late frame of the first would otherwise fail before it drew, nor one
// that waits while a frame of the host's own fails. Each failed frame
// reports its error.
@(test)
map__tests__map_events__a_failed_frame_fails_only_the_still_image_it_was_drawn_for :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = .Static
	map_ := map_(options, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, STYLE)
	map_process_events(&map_)
	unwrap(t, map_request_still_image(&map_))
	report(&map_, failed_frame(&map_, still(1), "the GPU failed"))
	map_process_events(&map_)
	{
		err, ended := map_take_still_image(&map_)
		if !ended || err == nil {
			testing.fail_now(t, "the image ended" if !ended else "the image succeeded")
		}
		testing.expect_value(t, err.message, "the GPU failed")
		testing.expect_value(t, err.kind, mln_style.Error_Kind.Failed)
	}
	expect_render_errors(t, &map_, {"the GPU failed"})

	// The first image ends, by a resource that failed, before its frame
	// does; that frame, failed, doesn't fail the next image.
	unwrap(t, map_request_still_image(&map_))
	report(
		&map_,
		Renderer_Event_Resource_Error(
			mln_style.error_clone(mln_style.error_failed("a tile failed"), support.process_allocator()),
		),
	)
	map_process_events(&map_)
	{
		err, ended := map_take_still_image(&map_)
		testing.expect(t, ended, "the image ended")
		testing.expect(t, err != nil)
	}
	unwrap(t, map_request_still_image(&map_))
	report(&map_, failed_frame(&map_, still(2), "late"))
	report(&map_, failed_frame(&map_, 0, "the host's frame"))
	map_process_events(&map_)
	expect_no_still_image(t, &map_, "a frame of another image failed this one")
	expect_render_errors(t, &map_, {"late", "the host's frame"})
	report(&map_, failed_frame(&map_, still(3), nil))
	map_process_events(&map_)
	expect_still_image(t, &map_)
}

// A continuous map reports the first of a run of failed frames only. It
// draws the first again a little later, and goes idle on the next frame,
// failed or not, as on a frame that drew whole. A frame that draws without
// failing ends the run.
@(test)
map__tests__map_events__a_continuous_map_reports_a_run_of_failures_once_and_retries_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	// `errors` is in temp memory.
	fail :: proc(
		t: ^testing.T,
		map_: ^Map,
		message: string,
		loc := #caller_location,
	) -> (
		errors: []string,
		went_idle: bool,
		retry: Maybe(time.Duration),
	) {
		clock := map_frame_clock(map_)
		defer transform_frame_clock_destroy(&clock)
		before, held := transform_frame_clock_get(&clock)
		testing.expect(t, held, "the clock has a time", loc = loc)
		report(map_, failed_frame(map_, 0, message))
		map_process_events(map_)
		events := map_drain_events(map_)
		defer events_destroy(events)
		if at, ok := map_.repaint_at.?; ok {
			retry = time.tick_diff(before, at)
		}
		return render_errors(events), has_idle(events), retry
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	options := MAP_OPTIONS_DEFAULT
	options.map_mode = .Continuous
	map_ := map_(options, &run_loop)
	defer map_destroy(&map_)
	map_load_style_json(&map_, STYLE)
	map_process_events(&map_)
	discard_events(&map_)

	errors, went_idle, retry := fail(t, &map_, "the GPU failed")
	testing.expectf(t, slice.equal(errors, []string{"the GPU failed"}), "%v", errors)
	testing.expect_value(t, went_idle, false)
	delay, retries := retry.?
	testing.expectf(t, retries && delay > 0 && delay < time.Second, "%v", retry)
	map_trigger_repaint(&map_)
	errors, went_idle, retry = fail(t, &map_, "the GPU failed")
	testing.expectf(t, len(errors) == 0, "%v", errors)
	testing.expect_value(t, went_idle, true)
	testing.expect_value(t, retry, nil)

	report(&map_, failed_frame(&map_, 0, nil))
	map_process_events(&map_)
	{
		events := map_drain_events(&map_)
		defer events_destroy(events)
		testing.expect(t, has_idle(events))
	}
	errors, went_idle, retry = fail(t, &map_, "again")
	testing.expectf(t, slice.equal(errors, []string{"again"}), "%v", errors)
	testing.expect_value(t, went_idle, false)
	testing.expect(t, retry != nil)
}
