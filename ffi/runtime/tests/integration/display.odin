#+test
package mln_ffi_runtime_tests_integration

// A continuous map that a test draws as a display does: a frame each time the
// map has something new to draw, on a frame clock that the test holds from the
// map's first frame on. The clock moves on by one frame's time after each frame
// that animates, so fades and transitions take as many frames on every machine,
// and the test waits only on the map's wakes and events.

import "core:fmt"
import "core:time"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"

// How far a continuous test map's held frame clock moves on after a frame
// that animates.
@(private = "file")
FRAME :: 16 * time.Millisecond

// Whether `event` reports that the map went idle.
@(private, require_results)
is_idle :: proc(event: ^mln_runtime.Runtime_Event) -> bool {
	map_event := event.kind.(mln_engine.Map_Event) or_return
	_, idle := map_event.(mln_engine.Map_Event_Idle)
	return idle
}

// Sets the runtime's event handler to one that records the events, and
// adds to the returned count after each batch. Free both.
@(private = "file", require_results)
record_events :: proc(runtime_: ^mln_runtime.Runtime, loc := #caller_location) -> (events: Event_Log, signals: Count) {
	Captures :: struct {
		recorder: Event_Log, // Owned.
		signal:   Count, // Owned.
	}
	events, signals = event_log_make(), count_make()
	handler := mln_runtime.Event_Handler(
		support.arc_closure_create(
			Captures{event_log_clone(&events), count_clone(&signals)},
			proc(env: rawptr, batch: []mln_runtime.Runtime_Event) {
				c_ := (^Captures)(env)
				event_log_push(&c_.recorder, batch)
				count_add(&c_.signal)
			},
			proc(c_: ^Captures) {
				event_log_destroy(&c_.recorder)
				count_destroy(&c_.signal)
			},
			support.process_allocator(),
		),
	)
	wait(command(runtime_, mln_runtime.runtime_set_event_handler, handler), loc)
	return
}

// A runtime, a continuous map on it, and an offscreen render session that
// draws the map on a held frame clock, with the runtime's events recorded.
//
// A movable value; free it with `display_destroy`.
@(private)
Display :: struct {
	// The session before the map, and the map before the runtime.
	session:       Session, // Owned.
	map_:          mln_runtime.Map `debug:"map"`, // Owned.
	events:        Event_Log, // Owned.
	_runtime:      Test_Runtime, // Owned.
	// The calls of the session's redraw wake.
	redraws:       Count, // Owned.
	// Grows after each call of the session's redraw wake and each batch of
	// the runtime's events.
	signals:       Count, // Owned.
	// The map's held frame clock.
	clock:         mln_engine.Transform_Frame_Clock, // Owned.
	// The calls of the redraw wake that a frame demanded since drew.
	redraws_drawn: int, // Cell: single-thread
}

// Frees the fields in their order.
@(private)
display_destroy :: proc(self: ^Display) {
	session_destroy(&self.session)
	mln_runtime.map_destroy(&self.map_)
	event_log_destroy(&self.events)
	test_runtime_destroy(&self._runtime)
	count_destroy(&self.redraws)
	count_destroy(&self.signals)
	mln_engine.transform_frame_clock_destroy(&self.clock)
	self^ = {}
}

// A continuous map of `size`, drawn into an offscreen target on
// `test_device`. Free it with `display_destroy`.
@(private, require_results)
display_make :: proc(size: mln_style.Size, loc := #caller_location) -> Display {
	context_options: mln_engine.Context_Options
	runtime_ := Test_Runtime{runtime_make(&context_options, loc)}
	options := mln_runtime.MAP_OPTIONS_DEFAULT
	options.map_.size = size
	options.map_.map_mode = .Continuous
	options.map_.system_fonts = false
	options.map_.local_ideographs = false
	map_ := map_with(&runtime_, options, loc)
	target := mln_engine.Map_Target_Offscreen {
		size   = size,
		device = test_device(),
	}
	return display_of(runtime_, map_, target, loc)
}

// `map_`, a continuous map of `runtime_`, drawn into `target`, with the
// runtime's events from now on recorded. Takes ownership of the three. Free the
// display with `display_destroy`.
@(private, require_results)
display_of :: proc(
	runtime_: Test_Runtime,
	map_: mln_runtime.Map,
	target: mln_engine.Map_Target,
	loc := #caller_location,
) -> Display {
	runtime_, map_ := runtime_, map_
	events, signals := record_events(&runtime_, loc)
	clock := wait_with_core(&map_, proc(core: ^mln_engine.Map) -> mln_engine.Transform_Frame_Clock {
			return mln_engine.map_frame_clock(core)
		}, destroy_r = mln_engine.transform_frame_clock_destroy, loc = loc)
	mln_engine.transform_frame_clock_hold(&clock, mln_style.clock_now(nil))
	redraws := count_make()
	options := mln_runtime.Attach_Options {
		// The redraw count grows before the signal that wakes a wait.
		redraw_wake = count_wake_after(&signals, count_wake(&redraws)),
	}
	session, attached, err := session_attach(&map_, target, options)
	expect_ok(err, loc)
	_, attached_err := reply_waiter_wait(attached, loc)
	expect_ok(attached_err, loc)
	display := Display {
		session  = session,
		map_     = map_,
		events   = events,
		_runtime = runtime_,
		redraws  = redraws,
		signals  = signals,
		clock    = clock,
	}
	display_frame_discard(display_frame(&display, .Force, loc))
	return display
}

// Moves the held frame clock on by `duration`, and has the map show
// itself at the new time.
@(private = "file")
display_advance :: proc(self: ^Display, duration: time.Duration, loc := #caller_location) {
	held, ok := mln_engine.transform_frame_clock_held(&self.clock)
	fmt.assertf(ok, "a held clock", loc = loc)
	mln_engine.transform_frame_clock_hold(&self.clock, time.tick_add(held, duration))
	wait(command(&self.map_, mln_runtime.map_request_repaint), loc)
}

// Lets go of the held frame clock: frame demands set it from then on,
// and the runtime schedules what the last frame waits for on the
// system's clock.
@(private)
display_release_clock :: proc(self: ^Display, loc := #caller_location) {
	// A command, so that the runtime schedules the map's repaint then.
	wait_with_core(&self.map_, proc(core: ^mln_engine.Map) {
			clock := mln_engine.map_frame_clock(core)
			defer mln_engine.transform_frame_clock_destroy(&clock)
			mln_engine.transform_frame_clock_hold(&clock, nil)
		}, loc = loc)
}

// Loads the style from JSON text, and waits until it has parsed.
@(private)
display_load_json :: proc(self: ^Display, json_: string, loc := #caller_location) {
	wait(command(&self.map_, mln_runtime.map_set_style_json, json_), loc)
}

// The status that the map reported for the frame of `result`, which
// rendered, once it reached the map's events: the renderer counts the
// session's frames as the session does. The caller owns it.
@(private = "file", require_results)
display_frame_status :: proc(
	self: ^Display,
	result: ^mln_engine.Frame_Result,
	loc := #caller_location,
) -> mln_engine.Render_Frame_Status {
	drawn := result.frame_generation
	fmt.assertf(drawn > 0, "the frame didn't render", loc = loc)
	status_of :: proc(event: ^mln_runtime.Runtime_Event) -> (status: ^mln_engine.Render_Frame_Status, ok: bool) {
		map_event := (&event.kind.(mln_engine.Map_Event)) or_return
		return &map_event.(mln_engine.Render_Frame_Status)
	}
	event := event_log_wait_for(&self.events, proc(event: ^mln_runtime.Runtime_Event, env: ^u64) -> bool {
			status, finished := status_of(event)
			return finished && status.rendering_stats.rendering_stats.num_frames == env^
		}, &drawn)
	defer mln_runtime.runtime_event_destroy(&event, context.temp_allocator)
	status, finished := status_of(&event)
	fmt.assertf(finished, "the event is the frame's status", loc = loc)
	return mln_engine.render_frame_status_clone(status)
}

// Demands a frame in `mode`, and waits for its result. For a frame
// that rendered, also waits for the status that the map reported for
// it: nil otherwise.
//
// The caller owns both: free them with `mln_engine.frame_result_destroy` and
// `mln_engine.render_frame_status_destroy`, or drop both with
// `display_frame_discard(display_frame(&display, mode))`.
@(private, require_results)
display_frame :: proc(
	self: ^Display,
	mode: mln_engine.Demand_Mode,
	loc := #caller_location,
) -> (
	result: mln_engine.Frame_Result,
	status: Maybe(mln_engine.Render_Frame_Status),
) {
	// The demand draws what the redraw wakes before it told of.
	self.redraws_drawn = count_get(&self.redraws)
	result = session_next_frame(&self.session, mode, loc)
	if result.disposition == .Rendered {
		status = display_frame_status(self, &result, loc)
	}
	return
}

// Frees what `display_frame` returned.
@(private)
display_frame_discard :: proc(result: mln_engine.Frame_Result, status: Maybe(mln_engine.Render_Frame_Status)) {
	frame_result_discard(result)
	if status_, ok := status.?; ok {
		mln_engine.render_frame_status_destroy(&status_)
	}
}

// Draws the frames that the map asks for until it goes idle. Returns
// the statuses of the frames that rendered, which the caller owns: free them
// with `render_frame_statuses_destroy`.
//
// A frame can show everything loaded with nothing left to animate
// while the map still works on a change in the background, such as
// new GeoJSON data: only the map's `Map_Event_Idle` says that no frame follows.
@(private, require_results)
display_settle :: proc(self: ^Display, loc := #caller_location) -> []mln_engine.Render_Frame_Status {
	Env :: struct {
		self:   ^Display,
		since:  int,
		redraw: bool,
	}
	env := Env {
		self  = self,
		since = display_event_count(self),
	}
	statuses := make([dynamic]mln_engine.Render_Frame_Status, support.process_allocator())
	for {
		env.redraw = false
		until(&self.signals, proc(c_: ^Env) -> bool {
				c_.redraw = count_get(&c_.self.redraws) > c_.self.redraws_drawn
				if c_.redraw {
					return true
				}
				events := event_log_events(&c_.self.events)
				defer runtime_events_destroy(events)
				for &event in events[c_.since:] {
					if is_idle(&event) {
						return true
					}
				}
				return false
			}, &env)
		if !env.redraw {
			return statuses[:]
		}
		result, status := display_frame(self, .If_Changed, loc)
		frame_result_discard(result)
		status_, ok := status.?
		if !ok do continue
		animating := status_.needs_repaint
		append(&statuses, status_)
		if animating {
			display_advance(self, FRAME, loc)
		}
	}
}

// Frees what `display_settle` returned, also when a test ignores it:
// `render_frame_statuses_destroy(display_settle(&display))`.
@(private)
render_frame_statuses_destroy :: proc(statuses: []mln_engine.Render_Frame_Status) {
	support.destroy_all(statuses[:], mln_engine.render_frame_status_destroy)
	delete(statuses, support.process_allocator())
}

// The number of events so far.
@(private, require_results)
display_event_count :: proc(self: ^Display) -> int {
	events := event_log_events(&self.events)
	defer runtime_events_destroy(events)
	return len(events)
}
