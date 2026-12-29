#+test
package mln_facade_tests_integration

// A continuous map stepped frame by frame as a display does, on a held frame
// clock.

import "core:testing"
import mln_engine "mln:engine"
import "mln:support"
import "mln:support/testkit"

// Whether `event` reports that the map went idle.
@(private, require_results)
is_idle :: proc(event: ^mln_engine.Map_Event) -> bool {
	_, idle := event.(mln_engine.Map_Event_Idle)
	return idle
}

// A `Still_Map` of a continuous map whose frame clock is held. `&display` is
// also a `^Still_Map`. A movable value; free it with `display_destroy`.
@(private)
Display :: struct {
	using still: Still_Map, // Owned.
}

@(private)
display_destroy :: proc(self: ^Display) {
	still_map_destroy(&self.still)
}

// A continuous map as `options` say, whatever their mode, with its first
// frame already drawn on its held clock.
//
// Takes ownership of `options`, whose memory comes from `allocator`. Returns
// memory from `allocator`; free it with `display_destroy`.
@(private, require_results)
display_make :: proc(options: Still_Options, allocator := context.allocator) -> Display {
	options := options
	options.mode = .Continuous
	display := Display {
		still = still_map_make(options, allocator),
	}
	display_frame_destroy(display_frame(&display, .Force))
	return display
}

// Demands a frame in `mode`, returning its result and (if rendered) its
// reported status, nil otherwise.
//
// The caller owns both: free the result with `mln_engine.frame_result_destroy`
// and the status with `mln_engine.render_frame_status_destroy`, or drop both
// with `display_frame_destroy(display_frame(&display, mode))`.
@(private, require_results)
display_frame :: proc(
	self: ^Display,
	mode: mln_engine.Demand_Mode,
) -> (
	result: mln_engine.Frame_Result,
	status: Maybe(mln_engine.Render_Frame_Status),
) {
	result = still_map_frame_with(&self.still, mode)
	if result.disposition == .Rendered {
		status = still_map_frame_status(&self.still, &result)
	}
	return result, status
}

// Destroys what `display_frame` returns, which most tests ignore. Takes
// ownership of both.
@(private)
display_frame_destroy :: proc(result: mln_engine.Frame_Result, status: Maybe(mln_engine.Render_Frame_Status)) {
	result, status := result, status
	mln_engine.frame_result_destroy(&result)
	if rendered, ok := &status.?; ok {
		mln_engine.render_frame_status_destroy(rendered)
	}
}

// Draws each frame that the map asks for until `done` accepts the status
// of one, or `stop` accepts the events from the `since`th on while the
// map has no pending update. Returns the statuses of the frames rendered.
//
// `stop` gets `data`; a nil `stop` or `done` accepts nothing. The caller owns
// the list, in memory from `allocator`, and its statuses: free both with
// `render_frame_statuses_destroy`.
@(private)
display_frames_until :: proc {
	display_frames_until_plain,
	display_frames_until_data,
}

@(private, require_results)
display_frames_until_plain :: proc(
	self: ^Display,
	since: int,
	stop: proc(events: []mln_engine.Map_Event) -> bool,
	done: proc(status: ^mln_engine.Render_Frame_Status) -> bool = nil,
	allocator := context.allocator,
	loc := #caller_location,
) -> []mln_engine.Render_Frame_Status {
	stop := stop
	return display_frames_until_data(
		self,
		since,
		proc(events: []mln_engine.Map_Event, stop: ^proc(events: []mln_engine.Map_Event) -> bool) -> bool {
			return stop^ != nil && stop^(events)
		},
		&stop,
		done,
		allocator,
		loc,
	)
}

@(private, require_results)
display_frames_until_data :: proc(
	self: ^Display,
	since: int,
	stop: proc(events: []mln_engine.Map_Event, data: ^$D) -> bool,
	data: ^D,
	done: proc(status: ^mln_engine.Render_Frame_Status) -> bool = nil,
	allocator := context.allocator,
	loc := #caller_location,
) -> []mln_engine.Render_Frame_Status {
	statuses := make([dynamic]mln_engine.Render_Frame_Status, allocator)
	for {
		still_map_pump(self)
		if !mln_engine.map_has_pending_update(&self.map_) && stop(self.events[since:], data) {
			return statuses[:]
		}
		if mln_engine.map_has_pending_update(&self.map_) {
			result, maybe_status := display_frame(self, .If_Changed)
			mln_engine.frame_result_destroy(&result)
			if status, ok := maybe_status.?; ok {
				finished, animating := done != nil && done(&status), status.needs_repaint
				append(&statuses, status)
				if finished {
					return statuses[:]
				}
				if animating {
					still_map_advance(self, FRAME)
				}
				continue
			}
		}
		if stop(self.events[since:], data) {
			return statuses[:]
		}
		still_map_wait_wake(self)
	}
}

// Draws the frames that the map asks for until it goes idle. Returns the
// statuses of the frames that rendered, as `display_frames_until` does.
@(private, require_results)
display_settle :: proc(
	self: ^Display,
	allocator := context.allocator,
	loc := #caller_location,
) -> []mln_engine.Render_Frame_Status {
	return display_settle_since(self, display_event_count(self), allocator, loc)
}

// `display_settle`, once the map went idle after its `since`th event.
@(private, require_results)
display_settle_since :: proc(
	self: ^Display,
	since: int,
	allocator := context.allocator,
	loc := #caller_location,
) -> []mln_engine.Render_Frame_Status {
	return display_frames_until(self, since, proc(events: []mln_engine.Map_Event) -> bool {
			for &event in events {
				if is_idle(&event) {
					return true
				}
			}
			return false
		}, nil, allocator, loc)
}

// Frees the list that `display_frames_until`, `display_settle` and
// `display_settle_since` return, also one that a test ignores:
// `render_frame_statuses_destroy(display_settle(&display))`.
@(private)
render_frame_statuses_destroy :: proc(statuses: []mln_engine.Render_Frame_Status) {
	support.destroy_all(statuses[:], mln_engine.render_frame_status_destroy)
	delete(statuses, context.allocator)
}

// The number of events recorded so far.
@(private, require_results)
display_event_count :: proc(self: ^Display) -> int {
	return len(self.events)
}

// A frame's status is that frame's, not the last one's, and a display that went
// idle before the `since`th event settles only once it goes idle again.
@(test)
port__support__display__a_display_reports_the_frames_it_draws_after_an_event :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	display := display_make(still_options_default())
	defer display_destroy(&display)
	still_map_load_json(&display, EMPTY_STYLE)
	render_frame_statuses_destroy(display_settle(&display))
	testing.expect(t, !mln_engine.map_has_pending_update(&display.map_))

	first := still_map_frame(&display)
	defer mln_engine.frame_result_destroy(&first)
	second := still_map_frame(&display)
	defer mln_engine.frame_result_destroy(&second)
	testing.expect(t, second.frame_generation > first.frame_generation)
	for result in ([2]^mln_engine.Frame_Result{&first, &second}) {
		status := still_map_frame_status(&display, result)
		defer mln_engine.render_frame_status_destroy(&status)
		testing.expect_value(t, status.rendering_stats.rendering_stats.num_frames, result.frame_generation)
	}

	// It went idle already, and has nothing to draw.
	still := display_settle_since(&display, 0)
	defer render_frame_statuses_destroy(still)
	testing.expect_value(t, len(still), 0)

	// `stop` sees the events after the `since`th alone.
	seen := -1
	none := display_frames_until(
		&display,
		display_event_count(&display),
		proc(events: []mln_engine.Map_Event, seen: ^int) -> bool {
			seen^ = len(events)
			return true
		},
		&seen,
	)
	defer render_frame_statuses_destroy(none)
	testing.expect_value(t, len(none), 0)
	testing.expect_value(t, seen, 0)

	// An update that is pending draws before `stop` is asked, though the map
	// went idle before.
	still_map_advance(&display, FRAME)
	pending := display_settle_since(&display, 0)
	defer render_frame_statuses_destroy(pending)
	testing.expect(t, len(pending) != 0)

	// `advance` asks for a frame, after which it goes idle again.
	still_map_advance(&display, FRAME)
	moved := display_settle(&display)
	defer render_frame_statuses_destroy(moved)
	if testing.expect(t, len(moved) != 0) {
		testing.expect(t, moved[0].rendering_stats.rendering_stats.num_frames > second.frame_generation)
	}

	// `done` ends the wait with the frame that it accepts.
	still_map_advance(&display, FRAME)
	accepted := display_frames_until(
		&display,
		display_event_count(&display),
		nil,
		proc(_: ^mln_engine.Render_Frame_Status) -> bool {return true},
	)
	defer render_frame_statuses_destroy(accepted)
	testing.expect_value(t, len(accepted), 1)
}
