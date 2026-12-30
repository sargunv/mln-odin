#+test
#+private file
package mln_examples_desktop

import "core:fmt"
import "core:math"
import "core:mem/virtual"
import "core:net"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"

import mln_engine "mln:engine"
import mln_example_common "mln:examples/common"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The view of these tests has a map without a window, and an app without a style.

// A size, in physical pixels, of 400 by 300 logical ones.
SIZE :: Physical_Size{800, 600}

// Close enough that nothing limits the bearing and the pitch.
ZOOM :: 12.0

// The degrees of longitude of 100 pixels at `ZOOM`.
PAN :: 100.0 * 360.0 / (512.0 * 4096.0)

RED :: `{"version": 8, "name": "red", "sources": {"points": {"type": "geojson", "data": {"type": "FeatureCollection", "features": []}, "attribution": "me"}},
"layers": [{"id": "back", "type": "background", "paint": {"background-color": "red"}}]}`

// Opens a view that began 100 seconds ago, whose camera is at 0, 0 and `ZOOM`.
// Free it with `view_destroy`.
view_open :: proc(t: ^testing.T, view: ^View) -> bool {
	view.allocator = context.allocator
	view.inbox = inbox_create(support.process_allocator())
	when ODIN_OS == .Darwin || ODIN_OS == .Linux || ODIN_OS == .Windows {
		// The window is closed, so nothing takes its events.
		events: support.Receiver(User_Event)
		view.proxy.sender, events = support.channel_make(User_Event, user_event_destroy, support.process_allocator())
		support.receiver_destroy(&events)
	}
	registry: ^mln_engine.Registry
	registry, view.plugin_handles = mln_example_common.registry_with_handles()
	options: mln_engine.Context_Options
	err: mln_style.Error
	view.context_, err = mln_engine.context_with_registry(&options, registry)
	if !testing.expect_value(t, err, nil) {
		return false
	}
	map_options := mln_engine.MAP_OPTIONS_DEFAULT
	map_options.size = {400, 300}
	map_options.scale_factor = 2.0
	map_options.system_fonts = false
	map_: mln_engine.Map
	map_, err = mln_engine.context_create_map(&view.context_, map_options)
	if !testing.expect_value(t, err, nil) {
		return false
	}
	view.gestures = mln_engine.gesture_recognizer_make(map_, mln_engine.map_destroy)
	mln_engine.map_set_waker(
		view_map(view),
		support.arc_closure_create(
			support.arc_clone(view.inbox),
			proc(env: rawptr) {inbox_wake((^^Inbox)(env)^)},
			proc(env: ^^Inbox) {support.arc_release(env^)},
			support.process_allocator(),
		),
	)
	mln_engine.map_update_camera(view_map(view), &{camera = {zoom = ZOOM}})
	view.paint = paint_create()
	view.ui = ui_context_create()
	view.ui_window = raw_input_default()
	view.ui_shapes = make([dynamic]Clipped_Shape)
	view.controls = CONTROLS_DEFAULT
	view.gallery = mln_example_common.app_gallery(virtual.arena_allocator(&view.gallery_arena))
	view.app = mln_example_common.app_with_style({allocator = context.allocator})
	view.style_info.allocator = context.allocator
	view.last_pointer_primary = true
	view.pixel_ratio = 2.0
	view.physical_size = SIZE
	view.size = {400, 300}
	now := mln_style.clock_now(nil)
	view.start = time.tick_add(now, -100 * time.Second)
	view.last_reported = now
	view.pacing = mln_engine.Frame_Gate {
		refreshes     = nil,
		interval      = time.Millisecond,
		next_frame_at = now,
	}
	return true
}

at_ms :: proc(view: ^View, ms: int) -> time.Tick {
	return time.tick_add(view.start, time.Duration(ms) * time.Millisecond)
}

// Ends the eases of the recognizer.
settle :: proc(view: ^View) {
	for ms := 50_000.0; ms < 60_000.0; ms += 100.0 {
		mln_engine.gesture_recognizer_tick(&view.gestures, ms)
	}
}

expect_camera :: proc(t: ^testing.T, view: ^View, longitude, zoom, bearing, pitch: f64, loc := #caller_location) {
	camera := mln_engine.map_camera(view_map(view))
	testkit.expect_abs_diff_eq(t, camera.center.lon, longitude, epsilon = 1e-6, loc = loc)
	testkit.expect_abs_diff_eq(t, camera.zoom, zoom, epsilon = 1e-6, loc = loc)
	testkit.expect_abs_diff_eq(t, camera.bearing, bearing, epsilon = 1e-6, loc = loc)
	testkit.expect_abs_diff_eq(t, camera.pitch, pitch, epsilon = 1e-6, loc = loc)
}

// The map's own size, in logical pixels.
map_size :: proc(view: ^View) -> mln_style.Size {
	snapshot := mln_engine.map_snapshot(view_map(view))
	defer mln_engine.map_snapshot_destroy(&snapshot)
	return snapshot.view.extent.size
}

@(test)
port__view__keys_move_the_camera_by_steps :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		code:                     Key_Code,
		shift, repeat:            bool,
		pan, zoom, turn, incline: f64,
	}
	for c_ in ([]Case{{.Arrow_Right, false, false, PAN, 0.0, 0.0, 0.0}, {.Arrow_Left, false, false, -PAN, 0.0, 0.0, 0.0}, {.Arrow_Left, false, true, -PAN / 2.0, 0.0, 0.0, 0.0}, {.Arrow_Right, true, false, 0.0, 0.0, 15.0, 0.0}, {.Arrow_Left, true, false, 0.0, 0.0, -15.0, 0.0}, {.Arrow_Left, true, true, 0.0, 0.0, -7.5, 0.0}, {.Arrow_Up, true, false, 0.0, 0.0, 0.0, 10.0}, {.Equal, false, false, 0.0, 1.0, 0.0, 0.0}, {.Numpad_Add, true, false, 0.0, 2.0, 0.0, 0.0}, {.Minus, false, false, 0.0, -1.0, 0.0, 0.0}, {.Numpad_Subtract, true, true, 0.0, -1.0, 0.0, 0.0}, {.Key_A, false, false, 0.0, 0.0, 0.0, 0.0}}) {
		view: View
		defer view_destroy(&view)
		if !view_open(t, &view) {
			return
		}
		message := Message_Key {
			code      = c_.code,
			repeat    = c_.repeat,
			modifiers = {.Shift} if c_.shift else {},
			at        = at_ms(&view, 10),
		}
		// A key that goes up does nothing.
		view_handle(&view, message)
		settle(&view)
		expect_camera(t, &view, 0.0, ZOOM, 0.0, 0.0)
		message.pressed = true
		view_handle(&view, message)
		settle(&view)
		expect_camera(t, &view, c_.pan, ZOOM + c_.zoom, c_.turn, c_.incline)
	}
}

@(test)
port__view__down_undoes_up_and_lowers_the_pitch :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	view_handle(&view, Message_Key{code = .Arrow_Up, pressed = true, at = at_ms(&view, 10)})
	settle(&view)
	north := mln_engine.map_camera(view_map(&view)).center.lat
	testkit.expect_abs_diff_eq(t, north, PAN, epsilon = 1e-6)
	view_handle(&view, Message_Key{code = .Arrow_Down, pressed = true, at = at_ms(&view, 60_000)})
	mln_engine.gesture_recognizer_tick(&view.gestures, 70_000.0)
	back := mln_engine.map_camera(view_map(&view)).center.lat
	testkit.expect_abs_diff_eq(t, back, 0.0, epsilon = 1e-6)

	mln_engine.map_update_camera(view_map(&view), &{camera = {pitch = 30.0}})
	view_handle(
		&view,
		Message_Key{code = .Arrow_Down, pressed = true, modifiers = {.Shift}, at = at_ms(&view, 80_000)},
	)
	mln_engine.gesture_recognizer_tick(&view.gestures, 90_000.0)
	expect_camera(t, &view, 0.0, ZOOM, 0.0, 20.0)
}

@(test)
port__view__l_and_d_open_the_controls_panels :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	press :: proc(view: ^View, code: Key_Code, repeat := false, modifiers := Modifiers_State{}) {
		view.ui_repaint_at = nil
		view_handle(
			view,
			Message_Key{code = code, pressed = true, repeat = repeat, modifiers = modifiers, at = at_ms(view, 10)},
		)
	}
	press(&view, .Key_L)
	testing.expect(t, view.controls.sheet_open)
	testing.expect(t, view.ui_repaint_at != nil)
	press(&view, .Key_D)
	testing.expect(t, view.controls.perf_open)
	press(&view, .Key_L, repeat = true)
	for modifiers in ([]Modifiers_State{{.Control}, {.Super}, {.Alt}}) {
		press(&view, .Key_L, modifiers = modifiers)
		press(&view, .Key_D, modifiers = modifiers)
	}
	testing.expect(t, view.controls.sheet_open)
	testing.expect(t, view.controls.perf_open)
	testing.expect_value(t, view.ui_repaint_at, nil)
	press(&view, .Key_L, modifiers = {.Shift})
	testing.expect(t, !view.controls.sheet_open)
}

@(test)
port__view__the_wheel_stops_at_the_zoom_limits_unless_it_is_eased :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	log_err := mln_engine.map_set_camera_settings(view_map(&view), &{min_zoom = ZOOM - 1.0, max_zoom = ZOOM + 0.25})
	testing.expect_value(t, log_err, nil)
	wheel :: proc(view: ^View, discrete: bool, zoom: f64) {
		view_handle(
			view,
			Message_Wheel{anchor = {300.0, 150.0}, discrete = discrete, zoom = zoom, at = at_ms(view, 10)},
		)
	}
	wheel(&view, false, -0.5)
	// The point under the pointer stays: 100 pixels right of the center.
	pan :: proc(to: f64) -> f64 {
		return PAN * (1.0 - math.pow(2.0, ZOOM - to))
	}
	expect_camera(t, &view, pan(ZOOM - 0.5), ZOOM - 0.5, 0.0, 0.0)
	wheel(&view, false, 2.0)
	expect_camera(t, &view, pan(ZOOM + 0.25), ZOOM + 0.25, 0.0, 0.0)
	view.gestures_animating = false
	view.gestures_deadline = nil
	wheel(&view, false, 0.5)
	expect_camera(t, &view, pan(ZOOM + 0.25), ZOOM + 0.25, 0.0, 0.0)

	// Around the camera's center, when the app asks.
	view.center_anchored_zoom = true
	wheel(&view, false, -1.0)
	expect_camera(t, &view, pan(ZOOM + 0.25), ZOOM - 0.75, 0.0, 0.0)
	wheel(&view, false, -5.0)
	expect_camera(t, &view, pan(ZOOM + 0.25), ZOOM - 1.0, 0.0, 0.0)
}

@(test)
port__view__a_resize_rounds_to_logical_pixels :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	view_handle(&view, Message_Resized{1001, 600})
	testing.expect(t, view.dirty)
	testing.expect_value(t, view.size, mln_style.Size{501, 300})
	testing.expect_value(t, map_size(&view), mln_style.Size{501, 300})
	view.dirty = false
	view_handle(&view, Message_Scale_Factor(1.0))
	testing.expect(t, view.dirty)
	testing.expect_value(t, view.pixel_ratio, 1.0)
	testing.expect_value(t, view.physical_size, Physical_Size{1001, 600})
	testing.expect_value(t, map_size(&view), mln_style.Size{1001, 600})
	// A minimized window's: the map keeps its size.
	view_handle(&view, Message_Resized{0, 0})
	testing.expect_value(t, map_size(&view), mln_style.Size{1001, 600})
	testing.expect(t, !view.quit)
	view_handle(&view, Message_Close{})
	testing.expect(t, view.quit)
}

@(test)
port__view__the_next_deadline_is_the_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	testing.expect_value(t, view_next_deadline(&view), view_map(&view).repaint_at)
	view.quit_at = at_ms(&view, 40)
	view.ui_repaint_at = at_ms(&view, 30)
	testing.expect_value(t, view_next_deadline(&view), at_ms(&view, 30))
	view.gestures_deadline = at_ms(&view, 20)
	testing.expect_value(t, view_next_deadline(&view), at_ms(&view, 20))
	// The gesture test begins with the style.
	view.gesture_test = Gesture_Test{}
	testing.expect_value(t, view_next_deadline(&view), at_ms(&view, 20))
	view.style_loaded = true
	testing.expect_value(t, view_next_deadline(&view), view.start)
	view.gesture_test = Gesture_Test {
		next_at = at_ms(&view, 10),
	}
	testing.expect_value(t, view_next_deadline(&view), at_ms(&view, 10))
}

@(test)
port__view__a_primary_tap_closes_the_popovers :: proc(t: ^testing.T) {
	testkit.begin(t)
	for drag_action in ([]mln_engine.Drag_Action{.Rotate, .Pan}) {
		view: View
		defer view_destroy(&view)
		if !view_open(t, &view) {
			return
		}
		view.controls.popover = .Tools
		position := mln_engine.Screen_Coordinate{100.0, 100.0}
		inbox_send(
			view.inbox,
			Message_Input {
				mln_engine.Input_Pointer_Down{id = 0, kind = .Mouse, position = position, drag_action = drag_action},
				at_ms(&view, 0),
			},
		)
		inbox_send(
			view.inbox,
			Message_Input{mln_engine.Input_Pointer_Up{id = 0, position = position}, at_ms(&view, 20)},
		)
		view_frame(&view)
		testing.expect_value(t, view.controls.popover != nil, drag_action == .Rotate)
	}
}

// Loads `json_` in `view` and handles the map's events until it has.
load :: proc(view: ^View, json_: string, name := "") {
	start_loading(view, json_, name)
	wait_for_style(view)
}

start_loading :: proc(view: ^View, json_: string, name: string) {
	entry := mln_example_common.Style_Entry {
		name   = name,
		source = mln_example_common.Style_Source_Json(json_),
	}
	mln_example_common.style_entry_destroy(&view.app.style)
	view.app.style = mln_example_common.style_entry_clone(&entry)
	view_load_style(view, &{})
}

// Handles the map's events until the style that is loading has.
wait_for_style :: proc(view: ^View) {
	for !view.style_loaded {
		view_process_map_events(view)
		if !view.style_loaded {
			inbox_wait(view.inbox, nil)
		}
	}
}

@(test)
port__view__a_loaded_style_is_shown_and_restored :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	load(&view, RED, "Red")
	testing.expect_value(t, view.app.style.name, "Red")
	testing.expect_value(t, view.style_info.name, "red")
	testing.expect_value(t, view.style_info.layers, 1)
	testing.expect_value(t, view.style_info.sources, 1)
	if testing.expect_value(t, len(view.style_info.attributions), 1) {
		testing.expect_value(t, view.style_info.attributions[0], "me")
	}

	// The requests are met in order, and own what they hold.
	requests := make([dynamic]mln_example_common.Host_Request)
	json := support_text(`{"version": 8, "name": "demo", "sources": {}, "layers": []}`)
	demo := mln_example_common.Style_Load_Demo{json, true}
	append(&requests, mln_example_common.Host_Request_Load_Style{demo})
	append(&requests, mln_example_common.Host_Request_Set_Center_Anchored_Zoom(true))
	view_handle_requests(&view, requests)
	mln_example_common.app_override_camera(&view.app, {camera = {zoom = 6.0}})
	testing.expect(t, view.active_dark)
	testing.expect(t, view.dirty)
	testing.expect(t, view.center_anchored_zoom)
	testing.expect(t, !view.style_loaded)
	expect_camera(t, &view, 0.0, ZOOM, 0.0, 0.0)
	wait_for_style(&view)
	expect_camera(t, &view, 0.0, 6.0, 0.0, 0.0)
	testing.expect_value(t, view.style_info.name, "demo")
	testing.expect_value(t, view.app.style.name, "Red")

	run_request(&view, mln_example_common.Host_Request_Load_Style{mln_example_common.Style_Load_Current{}})
	testing.expect(t, !view.active_dark)
	wait_for_style(&view)
	testing.expect_value(t, view.style_info.name, "red")
}

@(test)
port__view__a_showcase_picks_a_style_and_a_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	load(&view, RED, "Red")

	no_such := mln_example_common.Style_Load_Catalog("/no/such/style.json")
	run_request(&view, mln_example_common.Host_Request_Load_Style{no_such})
	testing.expect(t, !view.style_loaded)
	testing.expect_value(t, view.app.style.name, "")
	url, _ := view.app.style.source.(mln_example_common.Style_Source_Url)
	testing.expect_value(t, string(url), "file:///no/such/style.json")

	// The projection stays on top of the styles that load after it.
	load(&view, RED, "Red")
	run_request(&view, mln_example_common.Host_Request_Set_Projection{"globe"})
	testing.expect_value(t, view.projection, mln_example_common.Projection_Override.Globe)
	testing.expect_value(t, projection_json(&view), `{"type":"globe"}`)
	load(&view, RED, "Red")
	testing.expect_value(t, projection_json(&view), `{"type":"globe"}`)
	run_request(&view, mln_example_common.Host_Request_Set_Projection{})
	testing.expect_value(t, view.projection, mln_example_common.Projection_Override.Style)
	testing.expect(t, projection_json(&view) != `{"type":"globe"}`)
}

// Meets `request`, and takes ownership of it.
run_request :: proc(view: ^View, request: mln_example_common.Host_Request) {
	requests := make([dynamic]mln_example_common.Host_Request)
	append(&requests, request)
	view_handle_requests(view, requests)
}

// The style's `projection`, as JSON in temp memory.
projection_json :: proc(view: ^View) -> string {
	text, _ := mln_engine.map_style_root_property(view_map(view), "projection", context.temp_allocator)
	return text.? or_else ""
}

support_text :: proc(text: string) -> string {
	bytes := make([]u8, len(text))
	copy(bytes, text)
	return string(bytes)
}

// What the program would print of the view's events in `capture`, a line each,
// in temp memory.
view_lines :: proc(capture: ^support.Capture) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	for event in capture.events {
		if event.target == "mln_desktop::view" {
			line := strings.builder_make(context.temp_allocator)
			support.event_write_full(&line, event)
			append(&lines, strings.trim_right(strings.to_string(line), "\n"))
		}
	}
	return lines[:]
}

@(test)
port__view__the_controls_actions_reach_the_app_and_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	now := at_ms(&view, 10)
	// First, so that the demo asks no server for its tiles.
	view_apply(&view, Action_Set_Network(.Offline), now)
	testing.expect_value(t, view.network, Network.Offline)
	view_apply(&view, Action_Select_Style(support_text("/no/such/style.json")), now)
	url, _ := view.app.style.source.(mln_example_common.Style_Source_Url)
	testing.expect_value(t, string(url), "file:///no/such/style.json")
	testing.expect(t, !view.style_loaded)
	view_apply(&view, Action_Edit{mln_example_common.Panel_Tools{}, support_text("inspect"), true}, now)
	testing.expect(t, view.app.tools.inspect)
	view_apply(&view, Action_Select_Demo{support_text("true-width")}, now)
	testing.expect_value(t, mln_example_common.app_active_demo_id(&view.app), "true-width")
	view_apply(&view, Action_Select_Demo{}, now)
	testing.expect_value(t, mln_example_common.app_active_demo_id(&view.app), nil)
	mln_engine.map_update_camera(view_map(&view), &{camera = {center = mln_style.Lat_Lng{}, zoom = ZOOM}})

	view_apply(&view, Action_Zoom_Out{}, now)
	settle(&view)
	expect_camera(t, &view, 0.0, ZOOM - 1.0, 0.0, 0.0)
	view_apply(&view, Action_Disable_Cache(true), now)
	testing.expect(t, view.cache_disabled)
	view.dirty = false
	view_apply(&view, Action_Set_Backend(.Metal), now)
	testing.expect_value(t, view.next_backend, Kind.Metal)
	testing.expect(t, view.dirty)
}

@(test)
port__view__the_controls_paint_when_they_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	input := raw_input_default()
	input.screen_rect = rect_from_min_size({0.0, 0.0}, {400.0, 300.0})
	input.pixels_per_point = 2.0
	append(&input.events, Event_Pointer_Moved({5.0, 6.0}))
	view_handle(&view, Message_Ui(input))
	newer := raw_input_default()
	newer.screen_rect = rect_from_min_size({0.0, 0.0}, {410.0, 300.0})
	newer.pixels_per_point = 2.0
	append(&newer.events, Event_Pointer_Gone{})
	view_handle(&view, Message_Ui(newer))
	if pending, ok := &view.ui_input.?; testing.expect(t, ok) {
		testing.expect_value(t, len(pending.events), 2)
		testing.expect_value(t, pending.screen_rect, rect_from_min_size({0.0, 0.0}, {410.0, 300.0}))
	}

	now := mln_style.clock_now(nil)
	view_controls_frame(&view, now)
	testing.expect(t, view.ui_input == nil)
	testing.expect_value(t, len(view.ui_window.events), 0)
	testing.expect_value(t, view.ui_window.pixels_per_point, 2.0)
	testing.expect_value(t, view.ui_window.screen_rect, rect_from_min_size({0.0, 0.0}, {410.0, 300.0}))
	testing.expect(t, view.dirty)
	testing.expect_value(t, view.paint.pixels_per_point, 2.0)
	testing.expect_value(t, view.app_snapshot_rev, 1)

	// Until nothing changes, which draws the map no more.
	for _ in 0 ..< 5 {
		view.dirty = false
		view_controls_frame(&view, now)
	}
	testing.expect(t, !view.dirty)
	testing.expect(t, len(view.paint.primitives) > 0)
	testing.expect(t, clipped_shapes_equal(view.paint.primitives[:], view.ui_shapes[:]))
	view.controls.perf_open = true
	view_controls_frame(&view, now)
	testing.expect(t, view.dirty)
}

@(test)
port__view__a_benchmark_takes_no_input :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	view.benchmark = Benchmark {
		camera    = support.closure_create(struct{}{}, proc(env: rawptr, frame: int) -> mln_engine.Camera_Options {
			return {}
		}),
		intervals = make([dynamic]time.Duration),
	}
	view_handle(&view, Message_Key{code = .Key_L, pressed = true, at = at_ms(&view, 10)})
	testing.expect(t, !view.controls.sheet_open)
	view_handle(&view, Message_Wheel{discrete = false, zoom = -1.0, at = at_ms(&view, 10)})
	expect_camera(t, &view, 0.0, ZOOM, 0.0, 0.0)
	view_handle(&view, Message_Ui(raw_input_default()))
	testing.expect(t, view.ui_input == nil)
	view_handle(&view, Message_Resized{200, 100})
	testing.expect_value(t, view.size, mln_style.Size{100, 50})
}

@(test)
port__view__the_gesture_test_ends_after_its_steps :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	load(&view, RED)
	view.gesture_test = Gesture_Test{}
	capture := support.capture_make()
	defer support.capture_destroy(&capture)
	subscriber := support.capture_subscriber(&capture)
	context.logger = support.subscriber_logger(&subscriber)
	steps := 15 + (len(KIND_ALL) if len(KIND_ALL) > 1 else 0)
	for step in 0 ..< steps {
		test, ok := &view.gesture_test.?
		if !testing.expect(t, ok) {
			return
		}
		testing.expect_value(t, test.step, step)
		before := mln_engine.map_camera(view_map(&view))
		view_run_gesture_test(&view)
		// Not again before its time.
		view_run_gesture_test(&view)
		testing.expect_value(t, test.step, step + 1)
		test.next_at = nil
		testing.expect(t, !view.quit)
		after := mln_engine.map_camera(view_map(&view))
		switch step {
		case 1:
			testing.expect(t, after.center.lon < before.center.lon - PAN, "the map follows the pointer to the right")
		case 4:
			testkit.expect_abs_diff_eq(t, after.zoom, before.zoom + 0.8, epsilon = 1e-6)
		case 6:
			testing.expect(t, abs(after.bearing - before.bearing) > 10.0)
		case 7:
			testing.expect(t, after.pitch > before.pitch + 10.0)
		case 9:
			testing.expect(t, after.zoom < before.zoom - 0.4)
		case 11:
			testing.expect(t, abs(before.bearing) > 10.0 && before.pitch > 10.0)
			mln_engine.map_set_frame_time(view_map(&view), time.tick_add(mln_style.clock_now(nil), time.Minute))
			after = mln_engine.map_camera(view_map(&view))
			testkit.expect_abs_diff_eq(t, after.bearing, 0.0, epsilon = 1e-6)
			testkit.expect_abs_diff_eq(t, after.pitch, 0.0, epsilon = 1e-6)
		}
	}
	view_run_gesture_test(&view)
	testing.expect(t, view.gesture_test == nil)
	testing.expect(t, view.quit)

	lines := view_lines(&capture)
	testing.expect_value(t, len(lines), steps + 1)
	testing.expect(
		t,
		strings.has_prefix(lines[0], ` INFO mln_desktop::view: Gesture test step step=0 name="start" lat=`),
		lines[0],
	)
	testing.expect_value(t, lines[steps], " INFO mln_desktop::view: Gesture test: done")
}

@(test)
port__view__the_readback_is_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, err := default_offscreen_device()
	if !testkit.require_device(t, err == nil || err.kind != .Unsupported) do return
	if !testing.expect_value(t, err, nil) {
		return
	}
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		mln_engine.target_device_destroy(&device)
		return
	}
	err = mln_engine.map_set_target(
		view_map(&view),
		mln_engine.Map_Target_Offscreen{size = view.size, device = device},
	)
	testing.expect_value(t, err, nil)
	load(&view, RED)
	path := support.path_join(testkit.temp_dir(t), "map.png", context.temp_allocator)
	view.readback_path = path
	// It is closing, so its surface doesn't come back.
	view.quit = true
	view_read_back(&view)
	testing.expect(t, view.readback_path == nil)
	bytes, read_err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expect_value(t, read_err, nil) {
		return
	}
	image, image_err := mln_engine.decode_image(bytes, context.temp_allocator)
	testing.expect_value(t, image_err, nil)
	testing.expect_value(t, image.size, mln_style.Size{800, 600})
	for i := 0; i < len(image.data); i += 4 {
		if !testing.expect_value(t, ([4]u8)((^[4]u8)(&image.data[i])^), [4]u8{255, 0, 0, 255}) {
			return
		}
	}
}

@(test)
port__view__a_readback_that_cant_be_written_says_why :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, err := default_offscreen_device()
	if !testkit.require_device(t, err == nil || err.kind != .Unsupported) do return
	if !testing.expect_value(t, err, nil) {
		return
	}
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		mln_engine.target_device_destroy(&device)
		return
	}
	err = mln_engine.map_set_target(
		view_map(&view),
		mln_engine.Map_Target_Offscreen{size = view.size, device = device},
	)
	testing.expect_value(t, err, nil)
	load(&view, RED)
	path := support.path_join(testkit.temp_dir(t), "missing/map.png", context.temp_allocator)
	view.readback_path = path
	// It is closing, so its surface doesn't come back.
	view.quit = true
	capture := support.capture_make()
	defer support.capture_destroy(&capture)
	subscriber := support.capture_subscriber(&capture)
	context.logger = support.subscriber_logger(&subscriber)
	view_read_back(&view)
	lines := view_lines(&capture)
	testing.expect_value(t, len(lines), 1)
	// core:os has one error for a file and a directory that are missing, whose
	// text is the file's.
	testing.expect_value(
		t,
		lines[0],
		fmt.tprintf(
			"ERROR mln_desktop::view: Failed to write the readback path=%s error=%s",
			path,
			testkit.MISSING_FILE_TEXT,
		),
	)
}

@(test)
port__view__frames_draw_until_everything_loaded_and_then_read_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, err := default_offscreen_device()
	if !testkit.require_device(t, err == nil || err.kind != .Unsupported) do return
	if !testing.expect_value(t, err, nil) {
		return
	}
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		mln_engine.target_device_destroy(&device)
		return
	}
	err = mln_engine.map_set_target(
		view_map(&view),
		mln_engine.Map_Target_Offscreen{size = view.size, device = device},
	)
	testing.expect_value(t, err, nil)
	start_loading(&view, RED, "Red")
	path := support.path_join(testkit.temp_dir(t), "map.png", context.temp_allocator)
	view.readback_path = path
	view.target_not_ready = true
	view.dirty = true
	// It is closing, so its surface doesn't come back.
	view.quit = true
	for {
		view_frame(&view)
		if view.readback_path == nil {
			break
		}
		testing.expect(t, !os.exists(path))
		if !view_needs_frame(&view) {
			inbox_wait(view.inbox, view_next_deadline(&view))
		}
	}
	testing.expect(t, view.idle)
	testing.expect(t, !view.target_not_ready)
	testing.expect(t, os.exists(path))
	testing.expect_value(t, view.style_info.name, "red")
}

@(test)
port__view__a_fetch_answers_with_the_text_or_the_reason_for_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	ANSWERS :: [4]string {
		"HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\ncaf\xc3",
		"HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\ncaf\xc3\xa9",
		"HTTP/1.1 200 OK\r\nContent-Length: 3\r\nConnection: close\r\n\r\n\xffab",
		"HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n",
	}
	WANT :: [4]String_Result {
		{err = "invalid UTF-8: incomplete utf-8 byte sequence from index 3"},
		{value = "caf\u00e9"},
		{err = "invalid UTF-8: invalid utf-8 sequence of 1 bytes from index 0"},
		{err = "empty response"},
	}
	answers := ANSWERS
	want := WANT
	listener, listen_err := net.listen_tcp({net.IP4_Loopback, 0})
	if !testing.expect_value(t, listen_err, nil) {
		return
	}
	defer net.close(listener)
	endpoint, _ := net.bound_endpoint(listener)
	for answer, i in answers {
		server := thread.create_and_start_with_poly_data2(listener, answer, serve_once)
		defer thread.destroy(server)
		view.idle = true
		id := u64(i) + 7
		run_request(
			&view,
			mln_example_common.Host_Request_Fetch_Json {
				request_id = id,
				url = support_text(fmt.tprintf("http://127.0.0.1:%d/%d", endpoint.port, i)),
			},
		)
		testing.expect_value(t, len(view.app_fetches), 1)
		messages := inbox_take(view.inbox)
		for len(messages) == 0 {
			delete(messages)
			inbox_wait(view.inbox, nil)
			messages = inbox_take(view.inbox)
		}
		testing.expect_value(t, len(messages), 1)
		for message in messages {
			result, is_result := message.(Message_Fetch_Result)
			testing.expect(t, is_result)
			testing.expect_value(t, result.request_id, id)
			testing.expect_value(t, result.result.value, want[i].value)
			testing.expect_value(t, result.result.err, want[i].err)
			view_handle(&view, message)
		}
		delete(messages)
		testing.expect_value(t, len(view.app_fetches), 0)
		testing.expect(t, !view.idle)
	}
}

@(test)
port__view__it_closes_at_its_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	view: View
	defer view_destroy(&view)
	if !view_open(t, &view) {
		return
	}
	view_frame(&view)
	testing.expect(t, !view.quit)
	view.quit_at = time.tick_add(mln_style.clock_now(nil), time.Hour)
	view_frame(&view)
	testing.expect(t, !view.quit)
	view.quit_at = view.start
	view_frame(&view)
	testing.expect(t, view.quit)
}

// Answers one connection to `listener` with `answer`.
serve_once :: proc(listener: net.TCP_Socket, answer: string) {
	client, _, err := net.accept_tcp(listener)
	if err != nil {
		return
	}
	defer net.close(client)
	buffer: [4096]u8
	read := 0
	for !strings.has_suffix(string(buffer[:read]), "\r\n\r\n") {
		more, recv_err := net.recv_tcp(client, buffer[read:])
		if recv_err != nil || more == 0 {
			return
		}
		read += more
	}
	net.send_tcp(client, transmute([]u8)answer)
}

default_offscreen_device :: proc() -> (device: mln_engine.Target_Device, err: mln_style.Error) {
	BACKEND :: mln_gfx.Type.Metal when ODIN_OS == .Darwin else mln_gfx.Type.Vulkan
	return mln_engine.target_device_with_backend(BACKEND, mln_engine.DEVICE_OPTIONS_DEFAULT)
}
