#+test
#+private file
package mln_ffi_runtime_tests_integration

// Offscreen render sessions: frame demands and their results, the session's
// work, still images, queries and the session's lifecycle.

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

SIZE :: mln_style.Size{64, 64}
RED :: [4]u8{255, 0, 0, 255}
GREEN :: [4]u8{0, 255, 0, 255}

// Free it with `mln_runtime.map_destroy`.
map_in_mode :: proc(
	runtime_: ^mln_runtime.Runtime,
	mode: mln_engine.Map_Mode,
	loc := #caller_location,
) -> mln_runtime.Map {
	options := map_options()
	options.map_.map_mode = mode
	return map_with(runtime_, options, loc)
}

// A continuous map with a red style. Free it with `mln_runtime.map_destroy`.
red_map :: proc(runtime_: ^mln_runtime.Runtime, loc := #caller_location) -> mln_runtime.Map {
	return solid_map(runtime_, .Continuous, "#ff0000", loc)
}

// An offscreen session of `SIZE` that has attached. Free it with
// `session_destroy`.
attach :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> Session {
	return attach_with(map_, {}, loc)
}

// An offscreen session of `SIZE` that has attached with `options`, which this
// takes ownership of.
attach_with :: proc(map_: ^mln_runtime.Map, options: mln_runtime.Attach_Options, loc := #caller_location) -> Session {
	session, attached, err := session_attach(map_, offscreen(SIZE), options)
	expect_ok(err, loc)
	_, attached_err := reply_waiter_wait(attached, loc)
	expect_ok(attached_err, loc)
	return session
}

// Renders until a frame shows the map settled: fully loaded, wanting no
// further frame, and drawing the newest update. A later demand that doesn't
// force a frame then finds nothing new.
render_until_idle :: proc(map_: ^mln_runtime.Map, session: ^Session, loc := #caller_location) {
	wait(command(map_, mln_runtime.map_camera), loc)
	mode := mln_engine.Demand_Mode.If_Changed
	for {
		demand_frame(session, mode, 0, loc)
		frame := session_take_one(session, loc)
		defer mln_engine.frame_result_destroy(&frame)
		#partial switch frame.disposition {
		case .Rendered:
			shown := snapshot(map_, loc)
			defer mln_engine.map_snapshot_destroy(&shown)
			if frame.mode == .Full &&
			   !frame.needs_repaint &&
			   !shown.transition_in_progress &&
			   frame.map_update_generation >= shown.update_generation {
				return
			}
			mode = .Wait_For_Update
		case .No_Update:
			mode = .Force
		case:
			fmt.panicf("a frame finished as %v", frame.disposition, loc = loc)
		}
	}
}

// Holds the runtime's thread until the returned sender sends or drops
// (`support.sender_destroy`).
hold_runtime :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> support.Sender(struct {}) {
	Captures :: struct {
		entered: support.Sender(struct {}), // Owned.
		gate:    support.Receiver(struct {}), // Owned.
	}
	open, gate := support.channel_make(struct {})
	entered, parked := support.channel_make(struct {})
	defer support.receiver_destroy(&parked)
	post_with_core(map_, Captures{entered, gate}, proc(c_: ^Captures, _: ^mln_engine.Map) {
			support.sender_send(c_.entered)
			support.receiver_recv(c_.gate)
		}, proc(c_: ^Captures) {
			support.sender_destroy(&c_.entered)
			support.receiver_destroy(&c_.gate)
		}, loc)
	receive(parked, loc)
	return open
}

zoom :: proc(map_: ^mln_runtime.Map, zoom: f64, loc := #caller_location) -> Reply_Waiter(mln_runtime.Applied) {
	update := mln_engine.Camera_Update {
		camera = {zoom = zoom},
	}
	return start(command(map_, mln_runtime.map_update_camera, update), loc = loc)
}

// The result of the reply, which must not be an error.
wait_ok :: proc(waiter: Reply_Waiter($T), loc := #caller_location) -> T {
	value, err := reply_waiter_wait(waiter, loc)
	expect_ok(err, loc)
	return value
}

// Expects the reply to be an error of `kind`.
wait_kind :: proc(t: ^testing.T, waiter: Reply_Waiter($T), kind: mln_style.Error_Kind, loc := #caller_location) {
	_, err := reply_waiter_wait(waiter, loc)
	expect_kind(t, err, kind, loc = loc)
}

// Holds `map_`'s frame clock at `time_`, which its animations then sample at
// and its camera commands start from.
hold_clock :: proc(map_: ^mln_runtime.Map, time_: time.Tick, loc := #caller_location) {
	wait_with_core(map_, time_, proc(time_: ^time.Tick, core: ^mln_engine.Map) {
			clock := mln_engine.map_frame_clock(core)
			defer mln_engine.transform_frame_clock_destroy(&clock)
			mln_engine.transform_frame_clock_hold(&clock, time_^)
		}, loc = loc)
}

// The time on `map_`'s frame clock, which a frame demand sets.
clock :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> time.Tick {
	read := wait_with_core(map_, proc(core: ^mln_engine.Map) -> Maybe(time.Tick) {
			clock := mln_engine.map_frame_clock(core)
			defer mln_engine.transform_frame_clock_destroy(&clock)
			now, ok := mln_engine.transform_frame_clock_get(&clock)
			return now if ok else nil
		}, loc = loc)
	time_, ok := read.?
	fmt.assertf(ok, "a demand set the frame clock", loc = loc)
	return time_
}

// The premultiplied RGBA of the center pixel of the map's last frame,
// which is `size` pixels.
//
// It hides the harness's `center_pixel`, whose `pixel` it calls itself.
center_pixel :: proc(map_: ^mln_runtime.Map, size: mln_style.Size, loc := #caller_location) -> [4]u8 {
	image := wait(command(map_, mln_runtime.map_read_texture), loc)
	defer mln_style.bitmap_image_destroy(&image)
	fmt.assertf(image.size == size, "%v, expected %v", image.size, size, loc = loc)
	return pixel(&image, image.size.width / 2, image.size.height / 2)
}

expect_state :: proc(
	t: ^testing.T,
	map_: ^mln_runtime.Map,
	expected: mln_runtime.Render_Session_State,
	loc := #caller_location,
) {
	testing.expect_value(t, render_snapshot(map_, loc).state, expected, loc = loc)
}

// Takes the session's next result, and checks how it ended.
expect_one :: proc(
	t: ^testing.T,
	session: ^Session,
	origin: mln_engine.Demand_Origin,
	disposition: mln_engine.Frame_Disposition,
	loc := #caller_location,
) {
	result := session_take_one(session, loc)
	defer mln_engine.frame_result_destroy(&result)
	expect_end(t, &result, origin, disposition, loc = loc)
}

// A reply that nobody reads.
ignored :: proc() -> mln_runtime.Reply(struct {}) {
	return mln_runtime.reply_ignore(struct {})
}

// Frames

@(test)
sessions__a_forced_demand_renders_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	capabilities, capabilities_err := mln_runtime.map_render_capabilities(&session)
	expect_ok(capabilities_err)
	testing.expect(t, capabilities.readback)
	testing.expect_value(t, capabilities.driver, mln_runtime.Driver.Core_Worker)
	expect_state(t, &session, .Attached)

	demand_frame(&session, .Force, 7)
	result := session_take_one(&session)
	defer mln_engine.frame_result_destroy(&result)
	expect_end(t, &result, host(7), .Rendered)
	testing.expect_value(t, result.frame_generation, 1)
	testing.expect_value(t, frame_view(&result).extent.size, SIZE)
	testing.expect_value(t, center_pixel(&session, SIZE), RED)
	testing.expect_value(t, render_snapshot(&session).frame_generation, 1)
}

@(test)
sessions__a_frame_wake_sees_the_loaded_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	Captures :: struct {
		reader: mln_runtime.Map, // Owned.
		tx:     support.Sender(bool), // Owned.
	}
	tx, rx := support.channel_make(bool)
	defer support.receiver_destroy(&rx)
	options := mln_runtime.Attach_Options {
		frame_wake = support.arc_closure_create(Captures{mln_runtime.map_clone(&map_), tx}, proc(env: rawptr) {
			c_ := (^Captures)(env)
			shown := snapshot(&c_.reader)
			defer mln_engine.map_snapshot_destroy(&shown)
			support.sender_send(c_.tx, shown.fully_loaded)
		}, proc(c_: ^Captures) {
			mln_runtime.map_destroy(&c_.reader)
			support.sender_destroy(&c_.tx)
		}),
	}
	session := attach_with(&map_, options)
	defer session_destroy(&session)
	for {
		demand_frame(&session, .Force, 1)
		loaded := receive(rx)
		result := session_take_one(&session)
		defer mln_engine.frame_result_destroy(&result)
		if result.mode == .Full {
			testing.expect(t, loaded)
			break
		}
	}
	wait(command(&map_, mln_runtime.map_detach_target))
}

@(test)
sessions__a_frame_demanded_from_its_wake_yields_to_another_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	// Nil for an error.
	Sent :: Maybe(string)
	Captures :: struct {
		target: mln_runtime.Map, // Owned.
		other:  mln_runtime.Map, // Owned.
		tx:     support.Sender(Sent), // Owned.
	}
	tx, rx := support.channel_make(Sent)
	defer support.receiver_destroy(&rx)
	options := mln_runtime.Attach_Options {
		frame_wake = support.arc_closure_create(
			Captures{mln_runtime.map_clone(&map_), red_map(&runtime_), tx},
			proc(env: rawptr) {
				c_ := (^Captures)(env)
				results := drain_frame_results(&c_.target)
				defer frame_results_destroy(&results)
				if results[0].origin == host(1) {
					callback := support.task_make(
						support.sender_clone(c_.tx),
						proc(sent: ^support.Sender(Sent), result: mln_runtime.Reply_Result(mln_runtime.Camera_Query)) {
							support.sender_send(sent^, Sent("camera") if result.err == nil else nil)
						},
						proc(sent: ^support.Sender(Sent)) {support.sender_destroy(sent)},
					)
					expect_ok(mln_runtime.map_camera(&c_.other, mln_runtime.reply_callback(callback)))
					demand_frame(&c_.target, .Force, 2)
				} else {
					support.sender_send(c_.tx, Sent("frame"))
				}
			},
			proc(c_: ^Captures) {
				mln_runtime.map_destroy(&c_.target)
				mln_runtime.map_destroy(&c_.other)
				support.sender_destroy(&c_.tx)
			},
		),
	}
	session := attach_with(&map_, options)
	defer session_destroy(&session)
	demand_frame(&session, .Force, 1)
	testing.expect_value(t, receive(rx), "camera")
	testing.expect_value(t, receive(rx), "frame")
	wait(command(&map_, mln_runtime.map_detach_target))
}

@(test)
sessions__queued_force_demands_yield_to_another_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	other := red_map(&runtime_)
	defer mln_runtime.map_destroy(&other)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	open := hold_runtime(&other)
	demand_frame(&session, .Force, 1)
	demand_frame(&session, .Force, 2)
	// The call takes over a handle to the map, which it frees on the runtime's
	// thread.
	seen := start_with_core(
		&other,
		mln_runtime.map_clone(&map_),
		proc(map_: ^mln_runtime.Map, _: ^mln_engine.Map) -> [dynamic]mln_engine.Frame_Result {
			return drain_frame_results(map_)
		},
		mln_runtime.map_destroy,
		frame_results_destroy,
	)
	mln_runtime.map_destroy(&map_)
	support.sender_destroy(&open)
	frames := wait_ok(seen)
	defer frame_results_destroy(&frames)
	testing.expect(t, len(frames) <= 1)
	rest := session_take_results(&session, 2 - len(frames))
	defer delete(rest)
	append(&frames, ..rest[:])
	testing.expect_value(t, frames[0].origin, host(1))
	testing.expect_value(t, frames[1].origin, host(2))
}

@(test)
sessions__force_demands_queued_before_bind_yield_to_another_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	Read :: struct {
		reader: mln_runtime.Map, // Owned.
		sent:   support.Sender(u64), // Owned.
	}
	Captures :: struct {
		target: mln_runtime.Map, // Owned.
		other:  mln_runtime.Map, // Owned.
		tx:     support.Sender(u64), // Owned.
	}
	tx, rx := support.channel_make(u64)
	defer support.receiver_destroy(&rx)
	options := mln_runtime.Attach_Options {
		frame_wake = support.arc_closure_create(
			Captures{mln_runtime.map_clone(&map_), red_map(&runtime_), tx},
			proc(env: rawptr) {
				c_ := (^Captures)(env)
				post_with_core(
					&c_.other,
					Read{mln_runtime.map_clone(&c_.target), support.sender_clone(c_.tx)},
					proc(read: ^Read, _: ^mln_engine.Map) {
						support.sender_send(read.sent, render_snapshot(&read.reader).frame_generation)
					},
					proc(read: ^Read) {
						mln_runtime.map_destroy(&read.reader)
						support.sender_destroy(&read.sent)
					},
				)
			},
			proc(c_: ^Captures) {
				mln_runtime.map_destroy(&c_.target)
				mln_runtime.map_destroy(&c_.other)
				support.sender_destroy(&c_.tx)
			},
		),
	}
	barrier, completed := reply_waiter_pair(struct {})
	Claim :: struct {
		map_:    ^mln_runtime.Map,
		barrier: mln_runtime.Reply(struct {}),
	}
	claim := Claim{&map_, barrier}
	on_claim :: proc(_, _: u64, c_: ^Claim) {
		demand_frame(c_.map_, .Force, 1)
		demand_frame(c_.map_, .Force, 2)
		expect_ok(mln_runtime.map_render_barrier(c_.map_, c_.barrier))
		demand_frame(c_.map_, .Force, 3)
	}
	wait_ok(start_attach_with(&map_, offscreen(SIZE), options, on_claim, &claim))
	testing.expect_value(t, receive(rx), 1)
	wait_ok(completed)
	wait(command(&map_, mln_runtime.map_render_barrier))
	results := drain_frame_results(&map_)
	defer frame_results_destroy(&results)
	rendered := make([dynamic]mln_engine.Demand_Origin, context.temp_allocator)
	for frame in results {
		if frame.disposition == .Rendered {
			append(&rendered, frame.origin)
		}
	}
	testing.expectf(t, slice.equal(rendered[:], []mln_engine.Demand_Origin{host(1), host(2), host(3)}), "%v", rendered)
	wait(command(&map_, mln_runtime.map_detach_target))
}

@(test)
sessions__frame_results_wake_the_host_once_until_it_drains :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	wakes := &session.frame_wakes
	demand_frame(&session, .Force, 1)
	demand_frame(&session, .Force, 2)
	// The barrier completes after both frames, and their wakes, ran.
	wait(command(&session.map_, mln_runtime.map_render_barrier))
	testing.expect_value(t, count_get(wakes), 1)
	results := drain_frame_results(&session)
	defer frame_results_destroy(&results)
	if testing.expectf(t, len(results) == 2, "%v", results) {
		testing.expect_value(t, results[0].origin, host(1))
		testing.expect_value(t, results[1].origin, host(2))
	}
	expect_no_results(t, &session)
	demand_frame(&session, .Force, 3)
	third := session_take_one(&session)
	defer mln_engine.frame_result_destroy(&third)
	testing.expect_value(t, third.origin, host(3))
	// The frame's wake reaches the host after its result does.
	wait(command(&session.map_, mln_runtime.map_render_barrier))
	testing.expect_value(t, count_get(wakes), 2)
}

expect_no_results :: proc(t: ^testing.T, map_: ^mln_runtime.Map, loc := #caller_location) {
	results := drain_frame_results(map_, loc)
	defer frame_results_destroy(&results)
	testing.expectf(t, len(results) == 0, "%v", results, loc = loc)
}

@(test)
sessions__a_demand_without_changes_renders_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	demand_frame(&session, .If_Changed, 2)
	result := session_take_one(&session)
	defer mln_engine.frame_result_destroy(&result)
	testing.expect_value(t, result.disposition, mln_engine.Frame_Disposition.No_Update)
	testing.expect_value(t, result.frame_generation, 0)
	testing.expect(t, result.view == nil)
}

// The runtime's thread is held while the first command is sent, so the
// session has an older update to draw when the demand reaches it, and the
// frame must show the command.
@(test)
sessions__a_demand_shows_the_commands_sent_before_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)

	open := hold_runtime(&map_)
	moved := zoom(&map_, 3.0)
	demand_frame(&session, .If_Changed, 631)
	support.sender_destroy(&open)

	applied := wait_ok(moved)
	result := session_take_one(&session)
	defer mln_engine.frame_result_destroy(&result)
	expect_end(t, &result, host(631), .Rendered)
	testing.expect(t, result.map_update_generation >= applied.render_update_generation)
	testing.expect_value(t, frame_view(&result).camera.zoom, 3.0)
}

// Starts a linear ease of the center along the equator to `longitude`, and
// waits until it runs. Free it with `reply_waiter_destroy`.
start_ease :: proc(
	map_: ^mln_runtime.Map,
	longitude: f64,
	duration: time.Duration,
	loc := #caller_location,
) -> Reply_Waiter(mln_runtime.Applied) {
	center, err := mln_style.lat_lng_make(0.0, longitude)
	expect_ok(err, loc)
	update := mln_engine.Camera_Update {
		mode = .Ease,
		camera = {center = center},
		animation = {duration = duration, easing = mln_style.unit_bezier_make(0.0, 0.0, 1.0, 1.0)},
	}
	ease := start(command(map_, mln_runtime.map_update_camera, update), loc = loc)
	// A query runs after the command.
	wait(command(map_, mln_runtime.map_camera), loc)
	return ease
}

// Demands a frame, and waits for it to render. Free it with
// `mln_engine.frame_result_destroy`.
rendered_frame :: proc(
	session: ^Session,
	mode: mln_engine.Demand_Mode,
	token: u64,
	loc := #caller_location,
) -> mln_engine.Frame_Result {
	demand_frame(session, mode, token, loc)
	result := session_take_one(session, loc)
	fmt.assertf(result.disposition == .Rendered, "%v", result, loc = loc)
	return result
}

longitude :: proc(result: ^mln_engine.Frame_Result) -> f64 {
	return frame_view(result).camera.center.lon
}

// How many frames' reports have reached the map, among a map's `events`.
frame_reports :: proc(events: []mln_runtime.Runtime_Event) -> u64 {
	reports: u64
	for event in events {
		if map_event, ok := event.kind.(mln_engine.Map_Event); ok {
			if _, finished := map_event.(mln_engine.Render_Frame_Status); finished {
				reports += 1
			}
		}
	}
	return reports
}

// Waits until every frame that `map_` drew has reached the map, whose
// events `events` logs.
wait_for_frame_reports :: proc(events: ^Event_Log, map_: ^mln_runtime.Map, loc := #caller_location) {
	drawn := render_snapshot(map_, loc).frame_generation
	event_log_wait_until(events, proc(events: []mln_runtime.Runtime_Event, env: ^u64) -> bool {
			return frame_reports(events) == env^
		}, &drawn)
}

// A host demands each frame at its display's pace, so the camera moves
// evenly only when each frame samples the animation at its demand, not when
// the runtime's thread last updated the map after a frame: here, when the
// first frame's report reached the map, a second before the second demand.
@(test)
sessions__a_demand_shows_the_animations_as_of_its_call :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	events := event_log_install(&runtime_)
	defer event_log_destroy(&events)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_set_event_mask, mln_runtime.EVENT_MASK_ALL_MAP_EVENTS))
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	began := clock(&map_)
	hold_clock(&map_, began)

	duration := 5 * time.Second
	ease := start_ease(&map_, 100.0, duration)
	defer reply_waiter_destroy(&ease)
	hold_clock(&map_, time.tick_add(began, duration / 5))
	first := rendered_frame(&session, .If_Changed, 1)
	defer mln_engine.frame_result_destroy(&first)
	wait_for_frame_reports(&events, &session)
	hold_clock(&map_, time.tick_add(began, duration * 2 / 5))
	second := rendered_frame(&session, .If_Changed, 2)
	defer mln_engine.frame_result_destroy(&second)

	// The map solves the easing curve to a thousandth of the duration.
	slack := 100.0 / 1000.0
	testing.expectf(t, abs(longitude(&first) - 20.0) <= slack, "%v", frame_view(&first).camera.center)
	testing.expectf(t, abs(longitude(&second) - 40.0) <= slack, "%v", frame_view(&second).camera.center)
}

// Every demand sets the map's frame clock, a still frame's too, so a camera
// command starts from the latest frame and not from the last frame of an
// animation that ended since. The engine's transform tests cover how
// commands start from the clock.
@(test)
sessions__every_demand_sets_the_maps_frame_clock :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)

	for mode, i in ([?]mln_engine.Demand_Mode{.Force, .If_Changed}) {
		before := clock(&map_)
		demand_frame(&session, mode, u64(i + 1))
		frame_result_discard(session_take_one(&session))
		after := clock(&map_)
		testing.expectf(t, time.tick_diff(before, after) > 0, "%v: the clock stayed at %v", mode, before)
	}
}

// A frame demand's sample is not a command of the host's: it neither
// numbers one nor keeps the map's commands from counting as applied.
@(test)
sessions__frame_demands_send_the_map_no_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	began := clock(&map_)
	hold_clock(&map_, began)

	ease := start_ease(&map_, 100.0, 5 * time.Second)
	defer reply_waiter_destroy(&ease)
	for token in u64(1) ..= 3 {
		hold_clock(&map_, time.tick_add(began, 16 * time.Millisecond * time.Duration(token)))
		sent := mln_runtime.map_sent_sequence(&map_)
		frame_result_discard(rendered_frame(&session, .If_Changed, token))
		testing.expect_value(t, mln_runtime.map_sent_sequence(&map_), sent)
		testing.expect_value(t, mln_runtime.map_applied_sequence(&map_), sent)
	}
}

// Demands that come while the runtime's thread is busy share one sample:
// the map updates once, for the latest of them, however many waited.
@(test)
sessions__demands_share_a_frame_sample_while_the_runtimes_thread_is_busy :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	events := event_log_install(&runtime_)
	defer event_log_destroy(&events)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_set_event_mask, mln_runtime.EVENT_MASK_ALL_MAP_EVENTS))
	other := red_map(&runtime_)
	defer mln_runtime.map_destroy(&other)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	hold_clock(&map_, clock(&map_))
	ease := start_ease(&map_, 100.0, 5 * time.Second)
	defer reply_waiter_destroy(&ease)
	// Every frame drawn so far has reached the map.
	wait_for_frame_reports(&events, &session)

	open := hold_runtime(&other)
	latest := snapshot_update_generation(&map_)
	for token in u64(1) ..= 4 {
		demand_frame(&session, .Force, token)
	}
	support.sender_destroy(&open)
	frames := session_take_results(&session, 4)
	defer frame_results_destroy(&frames)
	testing.expect_value(t, len(frames), 4)
	for frame in frames {
		testing.expectf(t, frame.map_update_generation == latest + 1, "%v", frames)
	}
}

// While the runtime's thread runs queued commands as one burst, it holds
// their update back until the last, and so does it hold back that they ran:
// a frame that waits for one of them can't draw the update before it.
@(test)
sessions__a_bursts_commands_count_as_applied_once_its_update_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)

	open := hold_runtime(&map_)
	zooming := zoom(&map_, 3.0)
	seen := start_with_core(
		&map_,
		mln_runtime.map_clone(&map_),
		proc(probe: ^mln_runtime.Map, _: ^mln_engine.Map) -> u64 {return mln_runtime.map_applied_sequence(probe)},
		mln_runtime.map_destroy,
	)
	support.sender_destroy(&open)
	zoomed := wait_ok(zooming)
	testing.expect(t, wait_ok(seen) < zoomed.sequence)
	// Both count once the burst ends.
	testing.expect(t, mln_runtime.map_applied_sequence(&map_) > zoomed.sequence)
}

// What the polls of two tests of a caller-driven session capture.
Polled :: struct($T: typeid) {
	driver: ^mln_runtime.Driver_Work,
	waiter: ^Reply_Waiter(T),
	result: mln_runtime.Reply_Result(T),
	ok:     bool,
}

// Services `driver` until `waiter`'s reply comes, and returns its error. With
// `ending`, for a reply that ends the session, it stops servicing once the
// driver work is finished, and ignores a service that fails.
service_until_replied :: proc(
	driver: ^mln_runtime.Driver_Work,
	waiter: ^Reply_Waiter($T),
	ending: bool,
) -> mln_style.Error {
	polled := Polled(T) {
		driver = driver,
		waiter = waiter,
	}
	if ending {
		eventually(proc(c_: ^Polled(T)) -> bool {
				if !c_.driver.finished {
					_, _ = mln_runtime.driver_work_service(c_.driver)
				}
				c_.result, c_.ok, _ = reply_waiter_try_recv(c_.waiter)
				return c_.ok
			}, &polled)
	} else {
		eventually(proc(c_: ^Polled(T)) -> bool {
				c_.result, c_.ok, _ = reply_waiter_try_recv(c_.waiter)
				if !c_.ok {
					_, err := mln_runtime.driver_work_service(c_.driver)
					expect_ok(err)
					c_.result, c_.ok, _ = reply_waiter_try_recv(c_.waiter)
				}
				return c_.ok
			}, &polled)
	}
	return polled.result.err
}

// Services `driver` until `map_` has frame results, and takes them. Free them
// with `frame_results_destroy`.
service_until_results :: proc(
	driver: ^mln_runtime.Driver_Work,
	map_: ^mln_runtime.Map,
) -> [dynamic]mln_engine.Frame_Result {
	Env :: struct {
		driver:  ^mln_runtime.Driver_Work,
		map_:    ^mln_runtime.Map,
		results: [dynamic]mln_engine.Frame_Result,
	}
	env := Env{driver, map_, make([dynamic]mln_engine.Frame_Result)}
	eventually(proc(c_: ^Env) -> bool {
			_, err := mln_runtime.driver_work_service(c_.driver)
			expect_ok(err)
			extend_with_frame_results(&c_.results, c_.map_)
			return len(c_.results) != 0
		}, &env)
	return env.results
}

// How two tests start: attaches a caller-driven target to `map_`, and draws its
// first frame. Free the driver work with `mln_runtime.driver_work_destroy`.
drive :: proc(map_: ^mln_runtime.Map) -> mln_runtime.Driver_Work {
	options := mln_runtime.Attach_Options {
		driver = .Caller_Thread,
	}
	attached := start(command(map_, mln_runtime.map_attach_target, offscreen(SIZE), options))
	defer reply_waiter_destroy(&attached)
	driver, driver_err := mln_runtime.map_take_driver_work(map_)
	expect_ok(driver_err)
	expect_ok(service_until_replied(&driver, &attached, false))
	demand_frame(map_, .Force, 1)
	first := service_until_results(&driver, map_)
	frame_results_destroy(&first)
	return driver
}

// The frame clock reaches the map through the runtime's thread, which a
// caller-driven still map's frames don't wait for.
@(test)
sessions__a_demand_on_a_still_map_does_not_wait_for_the_runtimes_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	other := red_map(&runtime_)
	defer mln_runtime.map_destroy(&other)
	driver := drive(&map_)
	defer mln_runtime.driver_work_destroy(&driver)

	open := hold_runtime(&other)
	demand_frame(&map_, .Force, 651)
	results := service_until_results(&driver, &map_)
	defer frame_results_destroy(&results)
	support.sender_destroy(&open)
	if testing.expectf(t, len(results) == 1, "%v", results) {
		expect_end(t, &results[0], host(651), .Rendered)
	}
	released := start(command(&map_, mln_runtime.map_release))
	defer reply_waiter_destroy(&released)
	expect_ok(service_until_replied(&driver, &released, true))
}

@(test)
sessions__a_demand_behind_a_command_without_an_update_finishes :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)

	open := hold_runtime(&map_)
	// No transition has this ID, so cancelling it changes nothing.
	cancelled := start(command(&map_, mln_runtime.map_cancel_camera_transitions_with_id, 1))
	demand_frame(&session, .If_Changed, 641)
	support.sender_destroy(&open)
	wait_ok(cancelled)
	expect_one(t, &session, host(641), .No_Update)
}

@(test)
sessions__a_waiting_demand_renders_the_next_map_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	idle := snapshot_update_generation(&map_)

	demand_frame(&session, .Wait_For_Update, 601)
	// Work that the session runs after the demand, and that publishes no
	// update.
	read_and_destroy(&session)
	expect_no_results(t, &session)
	wait_ok(zoom(&map_, 2.0))
	result := session_take_one(&session)
	defer mln_engine.frame_result_destroy(&result)
	expect_end(t, &result, host(601), .Rendered)
	testing.expect(t, result.map_update_generation > idle)
}

read_and_destroy :: proc(map_: ^mln_runtime.Map, loc := #caller_location) {
	image := wait(command(map_, mln_runtime.map_read_texture), loc)
	mln_style.bitmap_image_destroy(&image)
}

@(test)
sessions__a_burst_of_queued_commands_renders_in_one_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	demand_frame(&session, .Wait_For_Update, 621)

	// The commands wait behind the held thread, and then run as one burst.
	open := hold_runtime(&map_)
	zooms: [8]Reply_Waiter(mln_runtime.Applied)
	for &waiter, i in zooms {
		waiter = zoom(&map_, f64(i + 1))
	}
	support.sender_destroy(&open)
	last: mln_runtime.Applied
	for waiter in zooms {
		last = wait_ok(waiter)
	}
	result := session_take_one(&session)
	defer mln_engine.frame_result_destroy(&result)
	expect_end(t, &result, host(621), .Rendered)
	testing.expect_value(t, result.map_update_generation, last.render_update_generation)
	testing.expect_value(t, result.map_update_generation, snapshot_update_generation(&map_))
}

@(test)
sessions__a_waiting_demand_ends_by_supersession_barrier_or_detach :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)

	demand_frame(&session, .Wait_For_Update, 611)
	demand_frame(&session, .Wait_For_Update, 612)
	wait(command(&session.map_, mln_runtime.map_render_barrier))
	results := session_take_results(&session, 2)
	defer frame_results_destroy(&results)
	expect_end(t, &results[0], host(611), .Superseded)
	expect_end(t, &results[1], host(612), .No_Update)

	demand_frame(&session, .Wait_For_Update, 613)
	wait(command(&session.map_, mln_runtime.map_detach_target))
	expect_one(t, &session, host(613), .Target_Not_Ready)
}

@(test)
sessions__a_detach_ends_a_demand_waiting_for_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	driver := drive(&map_)
	defer mln_runtime.driver_work_destroy(&driver)

	open := hold_runtime(&map_)
	moved := zoom(&map_, 3.0)
	demand_frame(&map_, .Force, 661)
	// The detach completes on the caller's thread while the map's thread stays
	// held, before the command sent ahead of it runs.
	detached := start(command(&map_, mln_runtime.map_detach_target))
	defer reply_waiter_destroy(&detached)
	expect_ok(service_until_replied(&driver, &detached, true))
	_, early, _ := reply_waiter_try_recv(&moved)
	testing.expect(t, !early)
	results := drain_frame_results(&map_)
	defer frame_results_destroy(&results)
	if testing.expectf(t, len(results) == 1, "%v", results) {
		expect_end(t, &results[0], host(661), .Target_Not_Ready)
	}
	support.sender_destroy(&open)
	wait_ok(moved)
}

@(test)
sessions__a_frame_leaves_out_what_an_open_command_group_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)

	set_property := mln_runtime.map_set_style_layer_property
	group, group_err := mln_runtime.map_command_group(&map_)
	expect_ok(group_err)
	wait(command(&map_, set_property, "bg", "background-color", `"#0000ff"`))
	demand_frame(&session, .Force, 1)
	expect_one(t, &session, host(1), .Rendered)
	testing.expect_value(t, center_pixel(&session, SIZE), RED)

	wait(command(&map_, set_property, "bg", "background-color", `"#00ff00"`))
	reply, ended := reply_waiter_pair(mln_runtime.Applied)
	expect_ok(mln_runtime.command_group_end(group, reply))
	wait_ok(ended)
	render_until_idle(&map_, &session)
	testing.expect_value(t, center_pixel(&session, SIZE), GREEN)
}

@(test)
sessions__a_resize_applies_while_a_command_group_holds_the_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	wait(command(&map_, mln_runtime.map_begin_command_group))
	resize_to(&session, {96, 48}, 1.0)
	testing.expect_value(t, snapshot_extent(&map_).size, mln_style.Size{96, 48})
	testing.expect_value(t, render_snapshot(&session).extent.size, mln_style.Size{96, 48})
	wait(command(&session.map_, mln_runtime.map_detach_target))
	wait(command(&map_, mln_runtime.map_end_command_group))
}

resize_to :: proc(
	map_: ^mln_runtime.Map,
	size: mln_style.Size,
	scale_factor: f64,
	loc := #caller_location,
) -> mln_runtime.Applied {
	extent := mln_engine.Logical_Extent {
		size         = size,
		scale_factor = scale_factor,
	}
	return wait(command(map_, mln_runtime.map_resize, extent), loc)
}

@(test)
sessions__a_redraw_wake_sees_the_camera_that_triggered_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	Captures :: struct {
		reader: mln_runtime.Map, // Owned.
		tx:     support.Sender(f64), // Owned.
	}
	tx, rx := support.channel_make(f64)
	defer support.receiver_destroy(&rx)
	options := mln_runtime.Attach_Options {
		redraw_wake = support.arc_closure_create(Captures{mln_runtime.map_clone(&map_), tx}, proc(env: rawptr) {
			c_ := (^Captures)(env)
			shown := snapshot(&c_.reader)
			defer mln_engine.map_snapshot_destroy(&shown)
			support.sender_send(c_.tx, shown.view.camera.zoom)
		}, proc(c_: ^Captures) {
			mln_runtime.map_destroy(&c_.reader)
			support.sender_destroy(&c_.tx)
		}),
	}
	session := attach_with(&map_, options)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	wait(command(&session.map_, mln_runtime.map_render_barrier))
	for {
		_, came, _ := support.receiver_try_recv(rx)
		if !came do break
	}
	wait_ok(zoom(&map_, 3.0))
	testing.expect_value(t, receive(rx), 3.0)
	wait(command(&map_, mln_runtime.map_detach_target))
}

@(test)
sessions__the_redraw_wake_runs_once_per_demand :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	redraws := count_make()
	defer count_destroy(&redraws)
	session := attach_with(&map_, {redraw_wake = count_wake(&redraws)})
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	before := count_get(&redraws)

	wait_ok(zoom(&map_, 2.0))
	count_wait_for(&redraws, before + 1)
	wait_ok(zoom(&map_, 3.0))
	read_and_destroy(&session)
	testing.expect_value(t, count_get(&redraws), before + 1)
	demand_frame(&session, .If_Changed, 1)
	expect_one(t, &session, host(1), .Rendered)
	wait_ok(zoom(&map_, 4.0))
	count_wait_for(&redraws, before + 2)
}

// The map samples a running animation only for a frame demand, so a host
// that demands frames only when woken draws it to its end only if each of its
// frames wakes the host for the next, the frames that showed the map's latest
// update too.
@(test)
sessions__each_frame_of_an_animation_wakes_the_host_for_the_next :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	redraws := count_make()
	defer count_destroy(&redraws)
	session := attach_with(&map_, {redraw_wake = count_wake(&redraws)})
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	began := clock(&map_)
	hold_clock(&map_, began)

	before := count_get(&redraws)
	ease := start_ease(&map_, 100.0, 5 * time.Second)
	defer reply_waiter_destroy(&ease)
	count_wait_for(&redraws, before + 1)
	for token in u64(1) ..= 50 {
		woken := count_get(&redraws)
		hold_clock(&map_, time.tick_add(began, 16 * time.Millisecond * time.Duration(token)))
		frame_result_discard(rendered_frame(&session, .If_Changed, token))
		count_wait_for(&redraws, woken + 1)
	}
}

@(test)
sessions__a_new_session_wakes_for_the_map_it_has_to_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	redraws := count_make()
	defer count_destroy(&redraws)
	session := attach_with(&map_, {redraw_wake = count_wake(&redraws)})
	defer session_destroy(&session)
	count_wait_for(&redraws, 1)
	demand_frame(&session, .If_Changed, 1)
	expect_one(t, &session, host(1), .Rendered)
}

// Resizing

@(test)
sessions__resizes_apply_in_order_and_publish_generations :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	demand_frame(&session, .Force, 301)
	old := session_take_one(&session)
	defer mln_engine.frame_result_destroy(&old)

	empty_err := mln_runtime.map_resize(
		&session,
		mln_engine.Logical_Extent{size = {0, 48}, scale_factor = 1.0},
		mln_runtime.reply_ignore(mln_runtime.Applied),
	)
	expect_kind(t, empty_err, .Invalid_Argument)
	demand_frame(&session, .Force, 302)
	size := mln_style.Size{96, 48}
	applied := resize_to(&session, size, 1.0)
	before := session_take_one(&session)
	defer mln_engine.frame_result_destroy(&before)
	testing.expect_value(t, before.generation, old.generation)
	expect_kind(t, wait_err(command(&session.map_, mln_runtime.map_read_texture)), .Invalid_State)

	demand_frame(&session, .Force, 303)
	new_ := session_take_one(&session)
	defer mln_engine.frame_result_destroy(&new_)
	testing.expect(t, new_.generation > old.generation)
	testing.expect(t, new_.frame_generation > old.frame_generation)
	testing.expect(t, new_.map_update_generation >= applied.render_update_generation)
	testing.expect_value(t, frame_view(&new_).extent.size, size)
	testing.expect_value(t, center_pixel(&session, size), RED)
	shown := render_snapshot(&session)
	testing.expect_value(t, shown.extent.size, size)
	testing.expect_value(t, shown.extent.scale_factor, 1.0)
	testing.expect_value(t, shown.generation, new_.generation)
	testing.expect_value(t, snapshot_extent(&map_).size, size)
}

@(test)
sessions__a_session_renders_at_its_maps_pixel_ratio :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	options := map_options()
	options.map_.size = SIZE
	options.map_.scale_factor = 2.0
	map_ := map_with(&runtime_, options)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_set_style_json, solid_style("#ff0000")))
	session := attach(&map_)
	defer session_destroy(&session)
	testing.expect_value(t, render_snapshot(&session).extent.scale_factor, 2.0)
	render_until_idle(&map_, &session)
	testing.expect_value(t, center_pixel(&session, {128, 128}), RED)
}

// A window that moves to a display of another density keeps its session.
@(test)
sessions__a_resize_changes_the_scale_factor_of_the_map_and_its_next_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	for scale_factor in ([?]f64{0.0, math.nan_f64(), 1e9}) {
		invalid := mln_runtime.map_resize(
			&session,
			mln_engine.Logical_Extent{size = SIZE, scale_factor = scale_factor},
			mln_runtime.reply_ignore(mln_runtime.Applied),
		)
		expect_kind(t, invalid, .Invalid_Argument)
	}
	testing.expect_value(t, mln_runtime.map_scale_factor(&map_), 1.0)
	testing.expect_value(t, render_snapshot(&session).extent.scale_factor, 1.0)

	resize_to(&session, {32, 16}, 2.5)
	testing.expect_value(
		t,
		render_snapshot(&session).extent,
		mln_engine.Logical_Extent{size = {32, 16}, scale_factor = 2.5},
	)
	testing.expect_value(t, mln_runtime.map_scale_factor(&map_), 2.5)
	demand_frame(&session, .Force, 1)
	first := session_take_one(&session)
	defer mln_engine.frame_result_destroy(&first)
	testing.expect_value(t, frame_view(&first).extent.scale_factor, 2.5)
	testing.expect_value(t, center_pixel(&session, {80, 40}), RED)

	// A resize that keeps the scale factor, and a new target, keep it too.
	resize_to(&session, {16, 16}, 2.5)
	demand_frame(&session, .Force, 2)
	second := session_take_one(&session)
	defer mln_engine.frame_result_destroy(&second)
	testing.expect_value(t, frame_view(&second).extent.scale_factor, 2.5)
	prev_gen := render_snapshot(&session).generation
	wait(command(&session.map_, mln_runtime.map_detach_target))
	next := attach(&map_)
	defer session_destroy(&next)
	next_snapshot := render_snapshot(&next)
	testing.expect_value(t, next_snapshot.extent.scale_factor, 2.5)
	testing.expect(t, next_snapshot.generation > prev_gen)
	render_until_idle(&map_, &next)
	testing.expect_value(t, center_pixel(&next, {160, 160}), RED)
}

@(test)
sessions__a_core_detach_waits_for_an_accepted_resize :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	for while_attaching in ([2]bool{false, true}) {
		if !while_attaching {
			wait(command(&map_, mln_runtime.map_attach_target, offscreen(SIZE), mln_runtime.Attach_Options{}))
		}
		open := hold_runtime(&map_)
		if while_attaching {
			expect_ok(mln_runtime.map_attach_target(&map_, offscreen(SIZE), {}, ignored()))
		}
		extent := mln_engine.Logical_Extent {
			size         = {96, 80},
			scale_factor = 1.0,
		}
		resized := start(command(&map_, mln_runtime.map_resize, extent))
		defer reply_waiter_destroy(&resized)
		detached := start(command(&map_, mln_runtime.map_detach_target))
		support.sender_destroy(&open)
		wait_ok(detached)
		result, came, _ := reply_waiter_try_recv(&resized)
		testing.expect(t, came)
		expect_ok(result.err)
		testing.expect_value(t, render_snapshot(&map_).extent, extent)
	}
}

@(test)
sessions__work_sent_after_a_resize_waits_for_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	before := render_snapshot(&session).generation
	// The resize runs on the map's thread first, and the barrier waits for
	// it to reach the session.
	open := hold_runtime(&map_)
	expect_ok(
		mln_runtime.map_resize(
			&session,
			mln_engine.Logical_Extent{size = {96, 80}, scale_factor = 1.0},
			mln_runtime.reply_ignore(mln_runtime.Applied),
		),
	)
	barrier := start(command(&session.map_, mln_runtime.map_render_barrier))
	support.sender_destroy(&open)
	wait_ok(barrier)
	shown := render_snapshot(&session)
	testing.expect_value(t, shown.extent.size, mln_style.Size{96, 80})
	testing.expect_value(t, shown.generation, before + 1)
}

// A barrier's reply runs on the target's thread every time, and a failed send
// drops the reply without running its callback.
@(test)
sessions__reply_delivers_on_the_sessions_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	sender := sync.current_thread_id()
	for _ in 0 ..< 50 {
		sent, received := support.channel_make(Delivered)
		defer support.receiver_destroy(&received)
		expect_ok(mln_runtime.map_render_barrier(&session, delivering(struct {}, sent, "barrier")))
		delivered := receive(received)
		testing.expect_value(t, delivered.failure, nil)
		testing.expect(t, delivered.thread != sender)
	}
	wait(command(&session.map_, mln_runtime.map_detach_target))
	// A failed send runs no callback.
	ran := atomic_create(false)
	defer support.arc_release(ran)
	callback := support.task_make(
		support.arc_clone(ran),
		proc(ran: ^^Shared_Atomic(bool), _: mln_runtime.Reply_Result(struct {})) {atomic_store(ran^, true)},
		proc(ran: ^^Shared_Atomic(bool)) {support.arc_release(ran^)},
	)
	err := mln_runtime.map_render_barrier(&session, mln_runtime.reply_callback(callback))
	expect_kind(t, err, .Invalid_State)
	testing.expect(t, !atomic_load(ran))
}

// What a reply's callback says of its result, by the kind of its error, and of
// the thread that it ran on.
Delivered :: struct {
	name:    string,
	failure: Maybe(mln_style.Error_Kind),
	thread:  int,
}

// A reply that sends its result. Takes ownership of `sent`.
delivering :: proc($T: typeid, sent: support.Sender(Delivered), name: string) -> mln_runtime.Reply(T) {
	Captures :: struct {
		sent: support.Sender(Delivered), // Owned.
		name: string,
	}
	callback := support.task_make(Captures{sent, name}, proc(c_: ^Captures, result: mln_runtime.Reply_Result(T)) {
		failure: Maybe(mln_style.Error_Kind)
		if result.err != nil {
			failure = result.err.kind
		}
		arrived := support.sender_send(c_.sent, Delivered{c_.name, failure, sync.current_thread_id()})
		fmt.assertf(arrived, "unwrap: the test is gone")
	}, proc(c_: ^Captures) {support.sender_destroy(&c_.sent)})
	return mln_runtime.reply_callback(callback)
}

// An attach, resize, detach or release on a core worker delivers its reply on
// the target's thread every time.
@(test)
sessions__lifecycle_replies_deliver_on_the_sessions_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	sent, received := support.channel_make(Delivered)
	defer support.receiver_destroy(&received)
	defer support.sender_destroy(&sent)
	check :: proc(t: ^testing.T, received: support.Receiver(Delivered), name: string, loc := #caller_location) {
		delivered := receive(received, loc)
		testing.expect_value(t, delivered.name, name, loc = loc)
		testing.expectf(t, delivered.failure == nil, "%s: %v", delivered.name, delivered.failure, loc = loc)
		testing.expectf(
			t,
			delivered.thread != sync.current_thread_id(),
			"%s ran on the sending thread",
			delivered.name,
			loc = loc,
		)
	}
	for round in 0 ..< 4 {
		map_ := red_map(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		attached := delivering(struct {}, support.sender_clone(sent), "attach")
		expect_ok(mln_runtime.map_attach_target(&map_, offscreen(SIZE), {}, attached))
		testing.expect(t, testkit.maybe(mln_runtime.map_target_id(&map_)) != nil)
		check(t, received, "attach")
		for step in u32(1) ..= 2 {
			extent := mln_engine.Logical_Extent {
				size         = {SIZE.width + step, SIZE.height},
				scale_factor = 1.0,
			}
			resized := delivering(mln_runtime.Applied, support.sender_clone(sent), "resize")
			expect_ok(mln_runtime.map_resize(&map_, extent, resized))
			check(t, received, "resize")
		}
		// Detached on even rounds, and released attached on odd ones.
		if round % 2 == 0 {
			detached := delivering(struct {}, support.sender_clone(sent), "detach")
			expect_ok(mln_runtime.map_detach_target(&map_, detached))
			check(t, received, "detach")
		} else {
			released := delivering(struct {}, support.sender_clone(sent), "release")
			expect_ok(mln_runtime.map_release(&map_, released))
			check(t, received, "release")
		}
	}
}

// Lifecycle

@(test)
sessions__attaching_sizes_the_map_and_holds_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	testing.expect_value(t, snapshot_extent(&map_).size, SIZE)

	expect_kind(t, mln_runtime.map_attach_target(&map_, offscreen(SIZE), {}, ignored()), .Invalid_State)
	resized := mln_style.Size{32, 48}
	resize_to(&map_, resized, 1.0)
	testing.expect_value(t, snapshot_extent(&map_).size, resized)
	testing.expect_value(t, render_snapshot(&map_).extent.size, resized)

	wait(command(&map_, mln_runtime.map_detach_target))
	other := attach(&map_)
	defer session_destroy(&other)
	wait(command(&map_, mln_runtime.map_release))
}

@(test)
sessions__disposing_a_map_tears_down_its_target_too :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	disposed := start(command(&map_, mln_runtime.map_dispose))
	_, snapshot_err := mln_runtime.map_snapshot(&map_)
	expect_kind(t, snapshot_err, .Invalid_State)
	expect_kind(t, mln_runtime.map_dispose(&map_, ignored()), .Invalid_State)
	demand_err := mln_runtime.map_demand_frame(&map_, mln_engine.Frame_Demand{mode = .Force, token = 1})
	expect_kind(t, demand_err, .Invalid_State)
	wait_ok(disposed)
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

@(test)
sessions__attach_rejects_an_empty_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	empty := mln_runtime.map_attach_target(&map_, offscreen({0, 64}), {}, ignored())
	expect_kind(t, empty, .Invalid_Argument)
	// It didn't leave the map with a target.
	session := attach(&map_)
	session_destroy(&session)
}

@(test)
sessions__a_barrier_sent_while_attaching_completes_after_the_attach :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	open := hold_runtime(&map_)
	tx, rx := support.channel_make(Delivered)
	defer support.receiver_destroy(&rx)
	attached := delivering(struct {}, support.sender_clone(tx), "attach")
	expect_ok(mln_runtime.map_attach_target(&map_, offscreen(SIZE), {}, attached))
	expect_ok(mln_runtime.map_render_barrier(&map_, delivering(struct {}, tx, "barrier")))
	support.sender_destroy(&open)
	for name in ([?]string{"attach", "barrier"}) {
		delivered := receive(rx)
		testing.expect_value(t, delivered.name, name)
		testing.expect_value(t, delivered.failure, nil)
	}
}

@(test)
sessions__a_demand_made_while_attaching_renders_after_the_attach :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	// The held thread binds the session only after the demand reached it.
	open := hold_runtime(&map_)
	frame_wakes := count_make()
	defer count_destroy(&frame_wakes)
	// How many results had come with the attach, or -1 for an error.
	Captures :: struct {
		sender:  support.Sender(int), // Owned.
		drained: mln_runtime.Map, // Owned.
	}
	sender, completed := support.channel_make(int)
	defer support.receiver_destroy(&completed)
	callback := support.task_make(
		Captures{sender, mln_runtime.map_clone(&map_)},
		proc(c_: ^Captures, result: mln_runtime.Reply_Result(struct {})) {
			count := -1
			if result.err == nil {
				results := drain_frame_results(&c_.drained)
				defer frame_results_destroy(&results)
				count = len(results)
			}
			support.sender_send(c_.sender, count)
		},
		proc(c_: ^Captures) {
			support.sender_destroy(&c_.sender)
			mln_runtime.map_destroy(&c_.drained)
		},
	)
	options := mln_runtime.Attach_Options {
		frame_wake = count_wake(&frame_wakes),
	}
	expect_ok(mln_runtime.map_attach_target(&map_, offscreen(SIZE), options, mln_runtime.reply_callback(callback)))
	demand_frame(&map_, .Force, 5)
	support.sender_destroy(&open)
	// The attach completes before the demand renders.
	testing.expect_value(t, receive(completed), 0)
	Env :: struct {
		map_:    ^mln_runtime.Map,
		results: [dynamic]mln_engine.Frame_Result,
	}
	env := Env{&map_, make([dynamic]mln_engine.Frame_Result)}
	defer frame_results_destroy(&env.results)
	until(&frame_wakes, proc(c_: ^Env) -> bool {
			extend_with_frame_results(&c_.results, c_.map_)
			return len(c_.results) != 0
		}, &env)
	if testing.expectf(t, len(env.results) == 1, "%v", env.results) {
		expect_end(t, &env.results[0], host(5), .Rendered)
	}
}

@(test)
sessions__a_detached_session_frees_its_map_and_refuses_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	wait(command(&session.map_, mln_runtime.map_detach_target))
	expect_state(t, &session, .Detached)

	expect_kind(t, mln_runtime.map_demand_frame(&session, {}), .Invalid_State)
	expect_kind(t, mln_runtime.map_render_barrier(&session, ignored()), .Invalid_State)
	expect_kind(t, mln_runtime.map_reduce_memory_use(&session, ignored()), .Invalid_State)
	expect_kind(t, mln_runtime.map_clear_data(&session, ignored()), .Invalid_State)
	read_err := mln_runtime.map_read_texture(&session, mln_runtime.reply_ignore(mln_style.Premultiplied_Image))
	expect_kind(t, read_err, .Invalid_State)
	expect_kind(t, mln_runtime.map_detach_target(&session, ignored()), .Invalid_State)
	_, abandon_err := mln_runtime.map_abandon_target(&session)
	expect_kind(t, abandon_err, .Invalid_State)
	expect_state(t, &session, .Detached)

	other := attach(&map_)
	defer session_destroy(&other)
	wait(command(&map_, mln_runtime.map_release))
	_, _, snapshot_err := mln_runtime.map_render_snapshot(&map_)
	expect_kind(t, snapshot_err, .Invalid_State)
	expect_kind(t, mln_runtime.map_dispose(&map_, ignored()), .Invalid_State)
}

@(test)
sessions__a_core_target_can_be_abandoned_while_publishing_its_claim :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	on_claim :: proc(_, _: u64, map_: ^mln_runtime.Map) {
		kept, err := mln_runtime.map_abandon_target(map_)
		expect_ok(err)
		fmt.assertf(kept == 0, "kept %d", kept)
	}
	_, err := reply_waiter_wait(start_attach_with(&map_, offscreen(SIZE), {}, on_claim, &map_))
	expect_kind(t, err, .Target_Lost)
	next := attach(&map_)
	defer session_destroy(&next)
	wait(command(&next.map_, mln_runtime.map_detach_target))
}

@(test)
sessions__abandon_ends_pending_work_and_frees_the_map_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	demand_frame(&session, .Wait_For_Update, 9)
	read_and_destroy(&session)

	_, abandon_err := mln_runtime.map_abandon_target(&session)
	expect_ok(abandon_err)
	expect_state(t, &session, .Abandoned)
	expect_one(t, &session, host(9), .Target_Not_Ready)
	expect_kind(t, mln_runtime.map_demand_frame(&session, {}), .Invalid_State)
	_, again_err := mln_runtime.map_abandon_target(&session)
	expect_kind(t, again_err, .Invalid_State)

	other := attach(&map_)
	defer session_destroy(&other)
	render_until_idle(&map_, &other)
}

@(test)
sessions__an_abandon_from_a_completion_that_the_worker_delivers_is_busy :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	demand_frame(&session, .Force, 1)
	frame_result_discard(session_take_one(&session))
	// The kinds of the work's error and of the abandon's, nil for none.
	Abandoned :: struct {
		result, abandon: Maybe(mln_style.Error_Kind),
	}
	Captures :: struct {
		sender:    support.Sender(Abandoned), // Owned.
		abandoned: mln_runtime.Map, // Owned.
	}
	sender, receiver := support.channel_make(Abandoned)
	defer support.receiver_destroy(&receiver)
	callback := support.task_make(
		Captures{sender, mln_runtime.map_clone(&session)},
		proc(c_: ^Captures, result: mln_runtime.Reply_Result(struct {})) {
			sent: Abandoned
			if result.err != nil {
				sent.result = result.err.kind
			}
			if _, err := mln_runtime.map_abandon_target(&c_.abandoned); err != nil {
				sent.abandon = err.kind
			}
			support.sender_send(c_.sender, sent)
		},
		proc(c_: ^Captures) {
			support.sender_destroy(&c_.sender)
			mln_runtime.map_destroy(&c_.abandoned)
		},
	)
	expect_ok(mln_runtime.map_reduce_memory_use(&session, mln_runtime.reply_callback(callback)))
	sent := receive(receiver)
	testing.expect_value(t, sent.result, nil)
	testing.expect_value(t, sent.abandon, mln_style.Error_Kind.Busy)
	expect_state(t, &session, .Attached)
	// Off the worker's thread, the abandon waits for its call.
	_, abandon_err := mln_runtime.map_abandon_target(&session)
	expect_ok(abandon_err)
}

@(test)
sessions__an_abandon_that_keeps_graphics_counts_the_renderer_and_its_backend :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	demand_frame(&session, .Force, 1)
	frame_result_discard(session_take_one(&session))
	demand_frame(&session, .Wait_For_Update, 2)

	kept, abandon_err := mln_runtime.map_abandon_target_keeping_graphics(&session)
	expect_ok(abandon_err)
	testing.expect_value(t, kept, 2)
	expect_state(t, &session, .Abandoned)
	expect_one(t, &session, host(2), .Target_Not_Ready)
	_, again_err := mln_runtime.map_abandon_target_keeping_graphics(&session)
	expect_kind(t, again_err, .Invalid_State)

	other := attach(&map_)
	defer session_destroy(&other)
	render_until_idle(&map_, &other)
}

@(test)
sessions__a_map_dispose_that_keeps_graphics_releases_the_map_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	demand_frame(&session, .Force, 1)
	frame_result_discard(session_take_one(&session))

	wait(command(&map_, mln_runtime.map_dispose_keeping_graphics))
	_, _, snapshot_err := mln_runtime.map_render_snapshot(&map_)
	expect_kind(t, snapshot_err, .Invalid_State)
	expect_kind(t, mln_runtime.map_dispose_keeping_graphics(&map_, ignored()), .Invalid_State)

	// A map whose target detached already is only released.
	other_map := red_map(&runtime_)
	defer mln_runtime.map_destroy(&other_map)
	other := attach(&other_map)
	defer session_destroy(&other)
	render_until_idle(&other_map, &other)
	wait(command(&other.map_, mln_runtime.map_detach_target))
	wait(command(&other_map, mln_runtime.map_dispose_keeping_graphics))
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

@(test)
sessions__work_queued_before_an_abandon_completes_as_target_lost :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	open := hold_runtime(&map_)
	extent := snapshot_extent(&map_)
	// The resize waits on the held runtime queue while another thread marks
	// the session abandoned and waits for teardown once the queue unblocks.
	resized := start(
		command(&session.map_, mln_runtime.map_resize, mln_engine.Logical_Extent{size = {32, 32}, scale_factor = 1.0}),
	)
	abandoned := spawn(mln_runtime.map_clone(&session), proc(abandoning: ^mln_runtime.Map) {
			defer mln_runtime.map_destroy(abandoning)
			_, err := mln_runtime.map_abandon_target(abandoning)
			expect_ok(err)
		})
	eventually(proc(env: ^mln_runtime.Map) -> bool {
			return render_snapshot(env).state == .Abandoned
		}, &session.map_)
	support.sender_destroy(&open)
	spawned_join(abandoned)
	wait_kind(t, resized, .Target_Lost)
	testing.expect_value(t, snapshot_extent(&map_), extent)
}

@(test)
sessions__dropping_the_last_map_handle_detaches_its_target_and_frees_the_runtime :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	session := attach(&map_)
	session_destroy(&session)
	mln_runtime.map_destroy(&map_)
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

@(test)
sessions__maintenance_work_runs_in_order_with_frames :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	demand_frame(&session, .Force, 1)
	wait(command(&session.map_, mln_runtime.map_reduce_memory_use))
	first := drain_frame_results(&session)
	defer frame_results_destroy(&first)
	testing.expect_value(t, len(first), 1)
	wait(command(&session.map_, mln_runtime.map_clear_data))
	demand_frame(&session, .If_Changed, 2)
	read_and_destroy(&session)
	result := drain_frame_results(&session)
	defer frame_results_destroy(&result)
	if testing.expect_value(t, len(result), 1) {
		expect_end(t, &result[0], host(2), .Rendered)
	}
	release_err := mln_runtime.map_release_target(&session, mln_runtime.reply_ignore(Maybe(mln_gfx.Gpu_Sync)))
	expect_kind(t, release_err, .Unsupported)
}

@(test)
sessions__maintenance_work_waits_behind_a_demand_for_map_commands :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	render_until_idle(&map_, &session)
	open := hold_runtime(&map_)
	zoomed := zoom(&map_, 2.0)
	demand_frame(&session, .Force, 1)
	// The work completes once the demand rendered, which waits for the zoom
	// that the held runtime hasn't applied yet.
	Sent :: struct {
		failure: Maybe(mln_style.Error_Kind), // Nil: none.
		results: [dynamic]mln_engine.Frame_Result, // Owned.
	}
	Captures :: struct {
		sender:  support.Sender(Sent), // Owned.
		drained: mln_runtime.Map, // Owned.
	}
	sender, receiver := support.channel_make(Sent)
	defer support.receiver_destroy(&receiver)
	callback := support.task_make(
		Captures{sender, mln_runtime.map_clone(&session)},
		proc(c_: ^Captures, result: mln_runtime.Reply_Result(struct {})) {
			sent := Sent {
				results = drain_frame_results(&c_.drained),
			}
			if result.err != nil {
				sent.failure = result.err.kind
			}
			support.sender_send(c_.sender, sent)
		},
		proc(c_: ^Captures) {
			support.sender_destroy(&c_.sender)
			mln_runtime.map_destroy(&c_.drained)
		},
	)
	expect_ok(mln_runtime.map_reduce_memory_use(&session, mln_runtime.reply_callback(callback)))
	support.sender_destroy(&open)
	wait_ok(zoomed)
	sent := receive(receiver)
	defer frame_results_destroy(&sent.results)
	testing.expect_value(t, sent.failure, nil)
	if testing.expectf(t, len(sent.results) == 1, "%v", sent.results) {
		expect_end(t, &sent.results[0], host(1), .Rendered)
	}
}

// Still images

STILL_IMAGE :: mln_engine.Demand_Origin_Still_Image{}

@(test)
sessions__a_static_map_renders_still_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := solid_map(&runtime_, .Static, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)

	wait(command(&map_, mln_runtime.map_request_still_image))
	results := drain_frame_results(&session)
	defer frame_results_destroy(&results)
	if testing.expect(t, len(results) > 0) {
		expect_end(t, &results[len(results) - 1], STILL_IMAGE, .Rendered)
	}
	testing.expect_value(t, center_pixel(&session, SIZE), RED)

	wait(command(&map_, mln_runtime.map_set_style_json, solid_style("#00ff00")))
	wait(command(&map_, mln_runtime.map_request_still_image))
	testing.expect_value(t, center_pixel(&session, SIZE), GREEN)
}

@(test)
sessions__a_tile_map_session_resizes_between_still_images :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := solid_map(&runtime_, .Tile, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	wait(command(&map_, mln_runtime.map_request_still_image))
	size := mln_style.Size{96, 48}
	resize_to(&session, size, 1.0)
	wait(command(&map_, mln_runtime.map_request_still_image))
	testing.expect_value(t, center_pixel(&session, size), RED)
}

@(test)
sessions__a_still_image_waits_for_a_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := solid_map(&runtime_, .Static, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	still := start(command(&map_, mln_runtime.map_request_still_image))
	// A read behind the request.
	wait(command(&map_, mln_runtime.map_camera))
	_, early, _ := reply_waiter_try_recv(&still)
	testing.expect(t, !early)
	session := attach(&map_)
	defer session_destroy(&session)
	wait_ok(still)
	testing.expect_value(t, center_pixel(&session, SIZE), RED)
}

@(test)
sessions__a_still_image_fails_on_a_continuous_map_or_inside_a_command_group :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	continuous := red_map(&runtime_)
	defer mln_runtime.map_destroy(&continuous)
	expect_kind(t, mln_runtime.map_request_still_image(&continuous, ignored()), .Invalid_State)
	map_ := map_in_mode(&runtime_, .Static)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_begin_command_group))
	expect_kind(t, wait_err(command(&map_, mln_runtime.map_request_still_image)), .Invalid_State)
	wait(command(&map_, mln_runtime.map_end_command_group))
}

@(test)
sessions__map_release_cancels_the_pending_still_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	// The image waits for a session.
	map_ := solid_map(&runtime_, .Static, "#ff0000")
	defer mln_runtime.map_destroy(&map_)
	pending := start(command(&map_, mln_runtime.map_request_still_image))
	expect_kind(t, wait_err(command(&map_, mln_runtime.map_request_still_image)), .Invalid_State)
	wait(command(&map_, mln_runtime.map_release))
	wait_kind(t, pending, .Cancelled)
}

// One vector source with one tile at zoom 0, which a still image of a
// 64 by 64 map needs.
TILED_STYLE :: `{"version":8,"sources":{"tiles":{"type":"vector","tiles":["custom://tiles/{z}/{x}/{y}.pbf"],"minzoom":0,"maxzoom":0}},"layers":[{"id":"bg","type":"background","paint":{"background-color":"#ff0000"}},{"id":"fill","type":"fill","source":"tiles","source-layer":"any"}]}`

// A tile without content, which loads as an empty tile.
empty_tile :: proc() -> mln_engine.Response {
	return mln_engine.response_no_content(support.process_allocator())
}

// Crosses threads.
Held_Request :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	request:   Maybe(mln_engine.Resource_Request), // guarded by mutex. Owned.
}

held_request_take :: proc(self: ^Held_Request) -> (request: mln_engine.Resource_Request, ok: bool) {
	sync.guard(&self.mutex)
	request, ok = self.request.?
	self.request = nil
	return request, ok
}

// A static map of `TILED_STYLE` whose provider holds the first tile
// request, so that a still image waits for the test to answer it, and
// answers every later one with an empty tile. Free it with `held_tile_destroy`.
Held_Tile :: struct {
	map_:     mln_runtime.Map `debug:"map"`, // Owned.
	held:     ^Held_Request, // Strong.
	requests: Count, // Owned.
}

held_tile_destroy :: proc(self: ^Held_Tile) {
	mln_runtime.map_destroy(&self.map_)
	support.arc_release(self.held)
	count_destroy(&self.requests)
	self^ = {}
}

held_tile_make :: proc(runtime_: ^mln_runtime.Runtime) -> Held_Tile {
	Captures :: struct {
		holder:  ^Held_Request, // Strong.
		counter: Count, // Owned.
	}
	held_destroy :: proc(self: ^Held_Request) {
		if request, ok := held_request_take(self); ok {
			mln_engine.resource_request_destroy(&request)
		}
	}
	held := support.arc_create(Held_Request{}, held_destroy, support.process_allocator())
	requests := count_make()
	provider := mln_engine.resource_provider_from_closure(
		support.closure_create(
		Captures{support.arc_clone(held), count_clone(&requests)},
		proc(env: rawptr, request: mln_engine.Resource_Request) {
			c_ := (^Captures)(env)
			// Counted under the lock, so that a test that sees the first
			// request counted finds it held once it takes the lock.
			if sync.guard(&c_.holder.mutex) {
				first := count_get(&c_.counter) == 0
				count_add(&c_.counter)
				if first {
					c_.holder.request = request
					return
				}
			}
			// A request that the renderer cancelled meanwhile takes no
			// answer.
			_ = mln_engine.resource_request_respond(request, empty_tile())
		},
		proc(c_: ^Captures) {
			support.arc_release(c_.holder)
			count_destroy(&c_.counter)
		},
		),
	)
	wait(command(runtime_, mln_runtime.runtime_set_resource_provider, provider))
	map_ := map_in_mode(runtime_, .Static)
	wait(command(&map_, mln_runtime.map_set_style_json, TILED_STYLE))
	return {map_, held, requests}
}

// Waits until the renderer has asked for the tile `count` times.
held_tile_wait_for_requests :: proc(self: ^Held_Tile, count: int) {
	count_wait_for(&self.requests, count)
}

// Answers the held request with an empty tile, unless the renderer
// cancelled it.
held_tile_answer :: proc(self: ^Held_Tile) {
	if request, ok := held_request_take(self.held); ok {
		_ = mln_engine.resource_request_respond(request, empty_tile())
	}
}

Frame_Outcome :: struct {
	origin:      mln_engine.Demand_Origin,
	disposition: mln_engine.Frame_Disposition,
}

// In temp memory.
origins_and_dispositions :: proc(results: []mln_engine.Frame_Result) -> []Frame_Outcome {
	list := make([]Frame_Outcome, len(results), context.temp_allocator)
	for result, i in results {
		list[i] = {result.origin, result.disposition}
	}
	return list
}

// Expects the session's only result to be a still image's, ended as
// `disposition`.
expect_only_still :: proc(
	t: ^testing.T,
	session: ^Session,
	disposition: mln_engine.Frame_Disposition,
	loc := #caller_location,
) {
	results := drain_frame_results(session, loc)
	defer frame_results_destroy(&results)
	ends := origins_and_dispositions(results[:])
	expected := []Frame_Outcome{{STILL_IMAGE, disposition}}
	testing.expectf(t, slice.equal(ends, expected), "%v, expected %v", ends, expected, loc = loc)
}

@(test)
sessions__a_still_image_waits_for_the_next_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	held := held_tile_make(&runtime_)
	defer held_tile_destroy(&held)
	still := start(command(&held.map_, mln_runtime.map_request_still_image))
	first := attach(&held.map_)
	defer session_destroy(&first)
	held_tile_wait_for_requests(&held, 1)
	wait(command(&first.map_, mln_runtime.map_detach_target))
	expect_only_still(t, &first, .Target_Not_Ready)
	_, early, _ := reply_waiter_try_recv(&still)
	testing.expect(t, !early)

	// The detach cancelled the held request, so the next session's renderer
	// asks for the tile again, and gets an empty one.
	second := attach(&held.map_)
	defer session_destroy(&second)
	wait_ok(still)
	expect_only_still(t, &second, .Rendered)
	testing.expect_value(t, center_pixel(&second, SIZE), RED)
	held_tile_answer(&held)
}

@(test)
sessions__a_barrier_ends_a_still_image_demand_until_the_next :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	held := held_tile_make(&runtime_)
	defer held_tile_destroy(&held)
	session := attach(&held.map_)
	defer session_destroy(&session)
	still := start(command(&held.map_, mln_runtime.map_request_still_image))
	held_tile_wait_for_requests(&held, 1)
	wait(command(&session.map_, mln_runtime.map_render_barrier))
	expect_one(t, &session, STILL_IMAGE, .No_Update)
	_, early, _ := reply_waiter_try_recv(&still)
	testing.expect(t, !early)

	// The demand that the barrier made again renders the image once the
	// tile loads.
	held_tile_answer(&held)
	wait_ok(still)
	expect_only_still(t, &session, .Rendered)
}

@(test)
sessions__host_demands_and_a_still_image_demand_never_replace_each_other :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	held := held_tile_make(&runtime_)
	defer held_tile_destroy(&held)
	session := attach(&held.map_)
	defer session_destroy(&session)
	still := start(command(&held.map_, mln_runtime.map_request_still_image))
	held_tile_wait_for_requests(&held, 1)
	demand_frame(&session, .Wait_For_Update, 7)
	held_tile_answer(&held)
	wait_ok(still)
	// Each demand ends once, with a result of its own, and the image's frame
	// draws the map. How the host's demand ends depends on what it finds
	// when the session evaluates it, which can happen only after the map has
	// applied the still image's command:
	// - Usually the image's frame has shown the latest update, and a static
	//   map publishes another only for its next still image, so the demand
	//   waits until the barrier ends it with no update.
	// - The map may publish an update that the session hasn't served the
	//   image with yet: the demand draws it first. While the tile is still
	//   held, that frame shows nothing, and the demand ends with no update;
	//   once the tile has loaded, the demand's frame draws the map.
	wait(command(&session.map_, mln_runtime.map_render_barrier))
	taken := session_take_results(&session, 2)
	defer frame_results_destroy(&taken)
	results := origins_and_dispositions(taken[:])
	still_rendered, host_ended := false, false
	for entry in results {
		still_rendered |= entry == Frame_Outcome{STILL_IMAGE, .Rendered}
		host_ended |= entry.origin == host(7) && (entry.disposition == .No_Update || entry.disposition == .Rendered)
	}
	testing.expectf(t, still_rendered && host_ended, "%v", results)
}

@(test)
sessions__a_still_image_that_fails_ends_its_demand :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	provider := mln_engine.resource_provider_from_closure({
		call = proc(env: rawptr, request: mln_engine.Resource_Request) {
			err := mln_engine.resource_error_make(.Other, "no tile here")
			response := mln_engine.response_error(err, support.process_allocator())
			_ = mln_engine.resource_request_respond(request, response)
		},
	})
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_resource_provider, provider))
	map_ := map_in_mode(&runtime_, .Static)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_set_style_json, TILED_STYLE))
	session := attach(&map_)
	defer session_destroy(&session)
	expect_kind(t, wait_err(command(&map_, mln_runtime.map_request_still_image)), .Failed)
	expect_one(t, &session, STILL_IMAGE, .No_Update)
	expect_kind(t, wait_err(command(&session.map_, mln_runtime.map_read_texture)), .Invalid_State)
}

// The tile cache

// One vector source with tiles up to zoom 14.
TILE_CACHE_STYLE :: `{"version":8,"sources":{"tiles":{"type":"vector","tiles":["custom://tiles/{z}/{x}/{y}.pbf"],"minzoom":0,"maxzoom":14}},"layers":[{"id":"lines","type":"line","source":"tiles","source-layer":"any"}]}`

// Crosses threads.
Held_Loads :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	// The loads that wait, or nil while the server answers at once.
	requests:  Maybe([dynamic]mln_engine.Resource_Request), // guarded by mutex. Owned.
}

// Serves empty tiles that are fresh for years, so a request for a tile that
// the map kept only revalidates it. It counts the other requests, the
// loads, and holds them while the test says so.
//
// A handle whose clones share both: free each with `tile_server_destroy`.
Tile_Server :: struct {
	loads: ^Shared_Atomic(int), // Strong.
	held:  ^Held_Loads, // Strong.
}

tile_server_make :: proc() -> Tile_Server {
	held_destroy :: proc(self: ^Held_Loads) {
		if requests, ok := self.requests.?; ok {
			support.destroy_list(&requests, mln_engine.resource_request_destroy)
		}
	}
	return {
		loads = atomic_create(0),
		held = support.arc_create(Held_Loads{}, held_destroy, support.process_allocator()),
	}
}

// Another handle to the same server.
tile_server_clone :: proc(self: ^Tile_Server) -> Tile_Server {
	return {support.arc_clone(self.loads), support.arc_clone(self.held)}
}

tile_server_destroy :: proc(self: ^Tile_Server) {
	support.arc_release(self.loads)
	support.arc_release(self.held)
	self^ = {}
}

// Takes ownership of `request`.
tile_server_answer :: proc(request: mln_engine.Resource_Request, revalidation: bool) {
	response := mln_engine.response_not_modified(support.process_allocator()) if revalidation else empty_tile()
	response.caching = {
		expires = mln_engine.Timestamp(4_102_444_800),
	}
	_ = mln_engine.resource_request_respond(request, response)
}

// Takes ownership of `request`.
tile_server_serve :: proc(self: ^Tile_Server, request: mln_engine.Resource_Request) {
	request := request
	resource := &request.resource
	prior, has_prior := &resource.prior.?
	revalidation := has_prior && prior.caching.expires != nil
	if resource.kind == .Tile && !revalidation {
		atomic_add(self.loads, 1)
		if sync.guard(&self.held.mutex) {
			if held, holds := &self.held.requests.?; holds {
				append(held, request)
				return
			}
		}
	}
	tile_server_answer(request, revalidation)
}

tile_server_hold :: proc(self: ^Tile_Server) {
	sync.guard(&self.held.mutex)
	self.held.requests = make([dynamic]mln_engine.Resource_Request, support.process_allocator())
}

tile_server_release :: proc(self: ^Tile_Server) {
	held: Maybe([dynamic]mln_engine.Resource_Request)
	if sync.guard(&self.held.mutex) {
		held = self.held.requests
		self.held.requests = nil
	}
	if requests, ok := held.?; ok {
		for request in requests {
			tile_server_answer(request, false)
		}
		delete(requests)
	}
}

// Whether `event` reports that the map looked for a tile of zoom 0 in the
// cache, as it does once the tiles of a view fall back on their parents all
// the way up.
looked_up_zoom_0 :: proc(event: ^mln_runtime.Runtime_Event) -> bool {
	map_event := event.kind.(mln_engine.Map_Event) or_return
	action := map_event.(mln_engine.Map_Event_Tile_Action) or_return
	return action.op == .Requested_From_Cache && action.id.canonical.z == 0
}

// Renders still images of a view, of a view elsewhere, and of the first
// view again, and returns how many tiles the first image loads and how many
// the last one does. The ambient cache is off, so a tile that the map let
// go loads again. The tiles of the first two views load only once the map
// has looked for their parents in the cache, up to zoom 0: as with tiles
// that take a while to load, the map then holds many tiles that load
// nothing.
render_and_return :: proc(tile_cache_enabled: Maybe(bool)) -> (first, returning: int) {
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_maximum_ambient_cache_size, 0))
	server := tile_server_make()
	defer tile_server_destroy(&server)
	provider := mln_engine.resource_provider_from_closure(
		support.closure_create(tile_server_clone(&server), proc(env: rawptr, request: mln_engine.Resource_Request) {
				tile_server_serve((^Tile_Server)(env), request)
			}, tile_server_destroy),
	)
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_resource_provider, provider))
	size := mln_style.Size{256, 256}
	options := map_options()
	options.map_.size = size
	options.map_.map_mode = .Static
	if enabled, ok := tile_cache_enabled.?; ok {
		options.map_.tile_cache_enabled = enabled
	}
	map_ := map_with(&runtime_, options)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_set_style_json, TILE_CACHE_STYLE))
	wait(command(&map_, mln_runtime.map_attach_target, offscreen(size), mln_runtime.Attach_Options{}))
	render_at :: proc(
		runtime_: ^mln_runtime.Runtime,
		map_: ^mln_runtime.Map,
		server: ^Tile_Server,
		latitude, longitude: f64,
		fall_back: bool,
	) -> int {
		center, center_err := mln_style.lat_lng_make(latitude, longitude)
		expect_ok(center_err)
		update := mln_engine.Camera_Update {
			camera = {center = center, zoom = 10.0},
		}
		wait(command(map_, mln_runtime.map_update_camera, update))
		log_: Event_Log
		defer event_log_destroy(&log_)
		if fall_back {
			tile_server_hold(server)
			log_ = event_log_install(runtime_)
		}
		still := start(command(map_, mln_runtime.map_request_still_image))
		if fall_back {
			event := event_log_wait_for(&log_, looked_up_zoom_0)
			mln_runtime.runtime_event_destroy(&event, context.temp_allocator)
			tile_server_release(server)
		}
		wait_ok(still)
		return atomic_load(server.loads)
	}
	first = render_at(&runtime_, &map_, &server, 0.0, 0.0, true)
	elsewhere := render_at(&runtime_, &map_, &server, 40.0, 100.0, true)
	returning = render_at(&runtime_, &map_, &server, 0.0, 0.0, false) - elsewhere
	return
}

// A map keeps the tiles that left its view, by default, unless its tile
// cache is off: then it loads them again.
@(test)
sessions__a_map_keeps_the_tiles_that_left_the_view_unless_its_tile_cache_is_off :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	Case :: struct {
		tile_cache_enabled: Maybe(bool),
		keeps:              bool,
	}
	for case_ in ([?]Case{{nil, true}, {true, true}, {false, false}}) {
		first, returning := render_and_return(case_.tile_cache_enabled)
		testing.expect(t, first > 0)
		expected := 0 if case_.keeps else first
		testing.expectf(t, returning == expected, "%v: %d, expected %d", case_.tile_cache_enabled, returning, expected)
	}
}

// Queries

// Two points on the center row, "west" at x 18 and "east" at x 46, which
// the "circles" layer draws, and a clustered source of three points close
// together, which no layer draws.
QUERY_STYLE :: `{
  "version": 8,
  "sources": {
    "points": {"type": "geojson", "data": {"type": "FeatureCollection", "features": [
      {"type": "Feature", "id": 1, "properties": {"name": "west"}, "geometry": {"type": "Point", "coordinates": [-10, 0]}},
      {"type": "Feature", "id": 2, "properties": {"name": "east"}, "geometry": {"type": "Point", "coordinates": [10, 0]}}
    ]}},
    "clustered": {"type": "geojson", "cluster": true, "clusterMaxZoom": 5, "data": {"type": "FeatureCollection", "features": [
      {"type": "Feature", "properties": {"n": 1}, "geometry": {"type": "Point", "coordinates": [0, 0]}},
      {"type": "Feature", "properties": {"n": 2}, "geometry": {"type": "Point", "coordinates": [0.01, 0]}},
      {"type": "Feature", "properties": {"n": 3}, "geometry": {"type": "Point", "coordinates": [0, 0.01]}}
    ]}}
  },
  "layers": [
    {"id": "circles", "type": "circle", "source": "points", "paint": {"circle-radius": 4}},
    {"id": "clusters", "type": "circle", "source": "clustered", "paint": {"circle-radius": 2, "circle-opacity": 0}}
  ]
}`

tile_features_destroy :: proc(features: ^[dynamic]mln_engine.Tile_Feature) {
	support.destroy_all(features[:], mln_engine.tile_feature_destroy)
	delete(features^)
	features^ = nil
}

// The options of a query of `layers`, or of every layer without any.
rendered_options :: proc(layers: ..string) -> mln_engine.Rendered_Query_Options {
	if len(layers) == 0 {
		return mln_engine.rendered_query_options_make(nil, nil)
	}
	ids := make([dynamic]string)
	for layer_ in layers {
		append(&ids, strings.clone(layer_))
	}
	return mln_engine.rendered_query_options_make(ids, nil)
}

// Takes ownership of `geometry` and `options`; free the list with
// `tile_features_destroy`.
query_rendered :: proc(
	map_: ^mln_runtime.Map,
	geometry: mln_engine.Rendered_Query_Geometry,
	options: mln_engine.Rendered_Query_Options,
	loc := #caller_location,
) -> [dynamic]mln_engine.Tile_Feature {
	return wait(command(map_, mln_runtime.map_query_rendered_features, geometry, options), loc)
}

// Free the list with `tile_features_destroy`.
query_source :: proc(
	map_: ^mln_runtime.Map,
	source: string,
	loc := #caller_location,
) -> [dynamic]mln_engine.Tile_Feature {
	options := mln_engine.source_query_options_make(nil, nil)
	return wait(command(map_, mln_runtime.map_query_source_features, source, options), loc)
}

// A session of a map at zoom 0 around (0, 0) that has drawn `QUERY_STYLE`
// with every source loaded. Free the session, then the map.
query_session :: proc(runtime_: ^mln_runtime.Runtime) -> (map_: mln_runtime.Map, session: Session) {
	return styled_query_session(runtime_, QUERY_STYLE, proc(session: ^mln_runtime.Map) -> bool {
		features := query_source(session, "points")
		defer tile_features_destroy(&features)
		return len(features) == 2
	})
}

// A session of a map at zoom 0 around (0, 0) that has drawn `style` with
// every source loaded, for which `ready` holds.
styled_query_session :: proc(
	runtime_: ^mln_runtime.Runtime,
	style: string,
	ready: proc(session: ^mln_runtime.Map) -> bool,
	loc := #caller_location,
) -> (
	map_: mln_runtime.Map,
	session: Session,
) {
	map_ = map_in_mode(runtime_, .Continuous, loc)
	wait(command(&map_, mln_runtime.map_set_style_json, style), loc)
	update := mln_engine.Camera_Update {
		camera = {zoom = 0.0, center = mln_style.Lat_Lng{}},
	}
	wait(command(&map_, mln_runtime.map_update_camera, update), loc)
	session = attach(&map_, loc)
	render_until_idle(&map_, &session, loc)
	fmt.assertf(ready(&session), "the sources loaded without the features", loc = loc)
	return
}

// Two fill layers of different sources and two of one source, all drawing
// the whole view, in the order back, middle, front, top.
OVERLAPPING_STYLE :: `{
  "version": 8,
  "sources": {
    "back": {"type": "geojson", "data": {"type": "Feature", "properties": {"name": "back"},
      "geometry": {"type": "Polygon", "coordinates": [[[-170, -80], [170, -80], [170, 80], [-170, 80], [-170, -80]]]}}},
    "front": {"type": "geojson", "data": {"type": "Feature", "properties": {"name": "front"},
      "geometry": {"type": "Polygon", "coordinates": [[[-170, -80], [170, -80], [170, 80], [-170, 80], [-170, -80]]]}}}
  },
  "layers": [
    {"id": "back", "type": "fill", "source": "back", "paint": {"fill-color": "#0000ff"}},
    {"id": "middle", "type": "fill", "source": "front", "paint": {"fill-color": "#00ff00"}},
    {"id": "front", "type": "fill", "source": "front", "paint": {"fill-color": "#ff0000"}},
    {"id": "top", "type": "fill", "source": "back", "paint": {"fill-color": "#ffff00"}}
  ]
}`

@(test)
sessions__rendered_queries_return_the_front_layer_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	// The layers of the features at the center, in temp memory.
	layers_at_center :: proc(session: ^mln_runtime.Map, options: mln_engine.Rendered_Query_Options) -> []string {
		features := query_rendered(session, mln_engine.Screen_Coordinate{32.0, 32.0}, options)
		defer tile_features_destroy(&features)
		layers := make([]string, len(features), context.temp_allocator)
		for feature, i in features {
			layers[i] = strings.clone(feature.layer, context.temp_allocator)
		}
		return layers
	}
	map_, session := styled_query_session(&runtime_, OVERLAPPING_STYLE, proc(session: ^mln_runtime.Map) -> bool {
		return len(layers_at_center(session, rendered_options())) == 4
	})
	defer mln_runtime.map_destroy(&map_)
	defer session_destroy(&session)

	all := layers_at_center(&session, rendered_options())
	testing.expectf(t, slice.equal(all, []string{"top", "front", "middle", "back"}), "%v", all)
	// The order of the requested layers doesn't matter.
	requested := layers_at_center(&session, rendered_options("back", "front"))
	testing.expectf(t, slice.equal(requested, []string{"front", "back"}), "%v", requested)
}

// A rendered query finds what the session's last frame drew, within the
// target, and the session rejects bad geometry before it sends a query.
@(test)
sessions__rendered_queries_find_what_the_last_frame_drew_and_reject_bad_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_, session := query_session(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	defer session_destroy(&session)
	east := mln_engine.Screen_Coordinate{46.0, 32.0}
	hits := query_rendered(&session, east, rendered_options())
	defer tile_features_destroy(&hits)
	if testing.expectf(t, len(hits) == 1, "%v", hits) {
		testing.expect_value(t, hits[0].layer, "circles")
		testing.expect_value(t, hits[0].source, "points")
	}
	count_of :: proc(
		session: ^Session,
		geometry: mln_engine.Rendered_Query_Geometry,
		options: mln_engine.Rendered_Query_Options,
		loc := #caller_location,
	) -> int {
		features := query_rendered(session, geometry, options, loc)
		defer tile_features_destroy(&features)
		return len(features)
	}
	// A box past every edge covers the whole target, and one outside it
	// covers nothing.
	beyond := mln_engine.Rendered_Query_Geometry_Box{{-4096.0, -4096.0}, {4096.0, 4096.0}}
	testing.expect_value(t, count_of(&session, beyond, rendered_options("circles")), 2)
	line := make([dynamic]mln_engine.Screen_Coordinate)
	append(&line, mln_engine.Screen_Coordinate{10.0, 32.0}, mln_engine.Screen_Coordinate{26.0, 32.0})
	testing.expect_value(t, count_of(&session, line, rendered_options()), 1)
	outside := mln_engine.Rendered_Query_Geometry_Box{{100.0, 0.0}, {200.0, 64.0}}
	testing.expect_value(t, count_of(&session, outside, rendered_options()), 0)

	ignored_features :: proc() -> mln_runtime.Reply([dynamic]mln_engine.Tile_Feature) {
		return mln_runtime.reply_ignore([dynamic]mln_engine.Tile_Feature)
	}
	invalid := [?]mln_engine.Rendered_Query_Geometry {
		make([dynamic]mln_engine.Screen_Coordinate),
		mln_engine.Screen_Coordinate{math.nan_f64(), 0.0},
	}
	for geometry in invalid {
		err := mln_runtime.map_query_rendered_features(&session, geometry, rendered_options(), ignored_features())
		expect_kind(t, err, .Invalid_Argument)
	}
	empty_source := mln_runtime.map_query_source_features(
		&session,
		"",
		mln_engine.source_query_options_make(nil, nil),
		ignored_features(),
	)
	expect_kind(t, empty_source, .Invalid_Argument)
}

// Frees the features that a cluster query returned, and returns their count.
features_len_and_destroy :: proc(features: mln_builtins.Features) -> int {
	for &feature in features {
		mln_style.feature_destroy(&feature)
	}
	defer delete(features)
	return len(features)
}

@(test)
sessions__cluster_queries_read_a_clustered_source_and_fail_with_the_kind_of_their_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_, session := query_session(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	defer session_destroy(&session)
	clusters := query_source(&session, "clustered")
	defer tile_features_destroy(&clusters)
	cluster_id: Maybe(u32)
	for &feature in clusters {
		id, has_id := mln_style.sorted_map_get(&feature.properties, "cluster_id")
		if !has_id do continue
		#partial switch value in id {
		case u64:
			cluster_id = u32(value)
		case i64:
			cluster_id = u32(value)
		case f64:
			cluster_id = support.saturating_cast(u32, value)
		case:
			continue
		}
		break
	}
	id, ok := cluster_id.?
	if !testing.expectf(t, ok, "no cluster in %v", clusters) do return

	children := mln_runtime.map_cluster_children
	leaves := mln_runtime.map_cluster_leaves
	page := mln_builtins.Page {
		limit  = 10,
		offset = 0,
	}
	testing.expect(t, features_len_and_destroy(wait(command(&session.map_, children, "clustered", id))) != 0)
	found_leaves := features_len_and_destroy(wait(command(&session.map_, leaves, "clustered", id, page)))
	testing.expect_value(t, found_leaves, 3)
	testing.expect(t, wait(command(&session.map_, mln_runtime.map_cluster_expansion_zoom, "clustered", id)) > 0)

	expect_kind(t, wait_err(command(&session.map_, children, "missing", id)), .Not_Found)
	expect_kind(t, wait_err(command(&session.map_, children, "points", id)), .Invalid_Argument)
	expect_kind(t, wait_err(command(&session.map_, children, "clustered", 0)), .Not_Found)
	// A limit of 0 still checks the cluster ID.
	expect_kind(
		t,
		wait_err(command(&session.map_, leaves, "clustered", 0, mln_builtins.Page{limit = 0, offset = 0})),
		.Not_Found,
	)
}

// Panics

// A host whose vtable is all that differs. A strong reference.
panicking_host :: proc($T: typeid, vtable: ^Lending_Host_VTable) -> ^Lending_Host {
	host_ := support.arc_create(T{}, support.process_allocator())
	host_.lending_host = {
		owner  = &host_.arc,
		vtable = vtable,
	}
	return &host_.lending_host
}

// A layer whose drawing hits a bug.
Panicking_Layer :: struct {
	using arc:    support.Arc,
	lending_host: Lending_Host,
}

@(rodata)
panicking_layer_vtable := Lending_Host_VTable {
	prerender = panicking_layer_prerender,
}

panicking_layer_prerender :: proc(_: ^Lending_Host, _parameters: ^Prerender_Parameters) {
	fmt.panicf("a bug in the library")
}

@(test)
sessions__a_panic_on_the_sessions_thread_fails_the_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	if !testkit.in_child_run() {
		expect_child_panics(t, #procedure, "a bug in the library")
		return
	}
	runtime_ := lends_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	wait(command(&map_, add_layer, "panics", panicking_host(Panicking_Layer, &panicking_layer_vtable)))
	demand_frame(&session, .Force, 1)
	expect_one(t, &session, host(1), .Failed)
	shown := render_snapshot(&session)
	testing.expect_value(t, shown.state, mln_runtime.Render_Session_State.Failed)
	expect_kind(t, shown.failure, .Failed)
	expect_message(t, shown.failure, "a bug in the library")
	// The target detaches as a failed one does, and the map and runtime go on.
	wait(command(&session.map_, mln_runtime.map_detach_target))
	wait(command(&map_, mln_runtime.map_request_repaint))
	wait(command(&map_, mln_runtime.map_release))
}

panic_on_the_runtimes_thread :: proc(map_: ^mln_runtime.Map) -> Reply_Waiter(struct {}) {
	return start_with_core(map_, proc(_: ^mln_engine.Map) {
		fmt.panicf("a bug in the library")
	})
}

@(test)
sessions__a_runtime_that_a_panic_stopped_ends_the_work_of_its_sessions :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	if !testkit.in_child_run() {
		expect_child_panics(t, #procedure, "a bug in the library")
		return
	}
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	open := hold_runtime(&map_)
	panicked := panic_on_the_runtimes_thread(&map_)
	// The map's side of the resize waits behind the panic, which drops it.
	extent := mln_engine.Logical_Extent {
		size         = {64, 64},
		scale_factor = 1.0,
	}
	resized := start(command(&session.map_, mln_runtime.map_resize, extent))
	support.sender_destroy(&open)
	wait_kind(t, panicked, .Failed)
	wait_kind(t, resized, .Cancelled)
	// The session's thread ends once it unbinds from the stopped map.
	_, abandon_err := mln_runtime.map_abandon_target(&session)
	expect_ok(abandon_err)
	session_destroy(&session)
	wait(command(&map_, mln_runtime.map_release))
}

@(test)
sessions__a_runtime_panic_before_binding_cancels_the_attach_and_queued_work :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	if !testkit.in_child_run() {
		expect_child_panics(t, #procedure, "a bug in the library")
		return
	}
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	open := hold_runtime(&map_)
	panicked := panic_on_the_runtimes_thread(&map_)
	attached := start(command(&map_, mln_runtime.map_attach_target, offscreen(SIZE), mln_runtime.Attach_Options{}))
	barrier := start(command(&map_, mln_runtime.map_render_barrier))
	support.sender_destroy(&open)

	wait_kind(t, panicked, .Failed)
	wait_kind(t, attached, .Cancelled)
	wait_kind(t, barrier, .Cancelled)
	wait(command(&map_, mln_runtime.map_detach_target))
	wait(command(&map_, mln_runtime.map_release))
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

// A layer whose teardown hits a bug.
Panicking_Teardown :: struct {
	using arc:    support.Arc,
	lending_host: Lending_Host,
}

@(rodata)
panicking_teardown_vtable := Lending_Host_VTable {
	deinitialize = panicking_teardown_deinitialize,
}

panicking_teardown_deinitialize :: proc(_: ^Lending_Host) {
	fmt.panicf("a bug in the library")
}

@(test)
sessions__a_panic_in_a_detach_still_detaches_the_session :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	if !testkit.in_child_run() {
		expect_child_panics(t, #procedure, "a bug in the library")
		return
	}
	runtime_ := lends_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach(&map_)
	defer session_destroy(&session)
	wait(command(&map_, add_layer, "panics", panicking_host(Panicking_Teardown, &panicking_teardown_vtable)))
	demand_frame(&session, .Force, 1)
	expect_one(t, &session, host(1), .Rendered)
	wait(command(&session.map_, mln_runtime.map_detach_target))
	expect_state(t, &session, .Detached)
	wait(command(&map_, mln_runtime.map_release))
}
