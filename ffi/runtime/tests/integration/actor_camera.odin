#+test
#+private file
package mln_ffi_runtime_tests_integration

// Camera commands through the runtime: when their ends report and on which
// thread, how a fit that fails ends, and the viewport and tile settings that
// keep what a command leaves out.

import "core:fmt"
import "core:sync"
import "core:testing"
import "core:time"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

animation :: proc(duration: time.Duration) -> mln_engine.Animation_Options {
	return {duration = duration}
}

// An end callback that sends the end, and where it arrives.
end_channel :: proc(
) -> (
	on_end: support.Task(mln_runtime.Reply_Result(mln_engine.Transition_End)),
	ended: support.Receiver(mln_engine.Transition_End),
) {
	sender, receiver := support.channel_make(mln_engine.Transition_End)
	callback := support.task_make(
		sender,
		proc(
			sender: ^support.Sender(mln_engine.Transition_End),
			end: mln_runtime.Reply_Result(mln_engine.Transition_End),
		) {
			expect_ok(end.err)
			fmt.assertf(support.sender_send(sender^, end.value), "unwrap: the test is gone")
		},
		proc(sender: ^support.Sender(mln_engine.Transition_End)) {support.sender_destroy(sender)},
	)
	return callback, receiver
}

zoom_to :: proc(zoom: f64, animation: mln_engine.Animation_Options) -> mln_engine.Camera_Update {
	return {mode = .Ease, camera = {zoom = zoom}, animation = animation}
}

expect_transition_end :: proc(
	t: ^testing.T,
	end: mln_engine.Transition_End,
	outcome: mln_engine.Transition_Outcome,
	generation: u64,
	loc := #caller_location,
) {
	testing.expect_value(t, end.outcome, outcome, loc = loc)
	testing.expect_value(t, end.generation, generation, loc = loc)
}

@(test)
actor__camera__an_end_reports_the_snapshot_that_shows_it_before_its_completion :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)

	// The end arrives before the command's completion.
	{
		on_end, ended := end_channel()
		defer support.receiver_destroy(&ended)
		jumped := wait(command(&map_, mln_runtime.map_update_camera_then, zoom_to(3.0, animation(0)), on_end))
		end, came, _ := support.receiver_try_recv(ended)
		testing.expect(t, came, "the end, before the completion")
		expect_transition_end(t, end, .Completed, jumped.generation)
		shown := snapshot(&map_)
		defer mln_engine.map_snapshot_destroy(&shown)
		testing.expect_value(t, shown.generation, jumped.generation)
	}

	{
		on_end, ended := end_channel()
		defer support.receiver_destroy(&ended)
		expect_ok(
			mln_runtime.map_update_camera_then(
				&map_,
				zoom_to(9.0, animation(60 * time.Second)),
				on_end,
				mln_runtime.reply_ignore(mln_runtime.Applied),
			),
		)
		cancelled := wait(command(&map_, mln_runtime.map_cancel_camera_transitions))
		end, came, _ := support.receiver_try_recv(ended)
		testing.expect(t, came, "the end, before the cancel's completion")
		expect_transition_end(t, end, .Cancelled, cancelled.generation)
	}

	{
		on_end, ended := end_channel()
		defer support.receiver_destroy(&ended)
		expect_ok(
			mln_runtime.map_update_camera_then(
				&map_,
				zoom_to(9.0, animation(60 * time.Second)),
				on_end,
				mln_runtime.reply_ignore(mln_runtime.Applied),
			),
		)
		wait(command(&map_, mln_runtime.map_release))
		expect_transition_end(t, receive(ended), .Closed, 0)
	}
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

// A fit that finds no camera fails its command, ends its animation as
// cancelled, and leaves the camera where it is; one that does moves the
// camera to the one that `mln_runtime.map_camera_for`
// finds.
@(test)
actor__camera__a_fit_moves_the_camera_where_the_query_fits_or_ends_cancelled :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	south_west, south_west_err := mln_style.lat_lng_make(35.0, -125.0)
	expect_ok(south_west_err)
	north_east, north_east_err := mln_style.lat_lng_make(39.0, -115.0)
	expect_ok(north_east_err)
	// It owns nothing, so each command can take a copy.
	area := mln_engine.Camera_Fit_Area(mln_style.lat_lng_bounds_hull(south_west, north_east))
	fit: mln_engine.Camera_Fit_Options
	camera := wait(command(&map_, mln_runtime.map_camera_for, area, fit))
	update := mln_engine.Camera_Fit_Update {
		fit = fit,
	}
	wait(command(&map_, mln_runtime.map_fit_camera, area, &update))
	moved := wait(command(&map_, mln_runtime.map_camera)).camera
	zoom, has_zoom := camera.zoom.?
	testing.expect(t, has_zoom)
	testkit.expect_abs_diff_eq(t, moved.zoom, zoom, epsilon = 1e-9)

	// The margin leaves no room.
	crowded := fit
	crowded.margin = {
		left  = 128.0,
		right = 128.0,
	}
	refused := mln_engine.Camera_Fit_Update {
		fit       = crowded,
		animation = animation(time.Second),
	}
	on_end, ended := end_channel()
	defer support.receiver_destroy(&ended)
	err := wait_err(command(&map_, mln_runtime.map_fit_camera_then, area, &refused, on_end))
	expect_kind(t, err, .Invalid_Argument)
	end, came, _ := support.receiver_try_recv(ended)
	testing.expect(t, came)
	testing.expect_value(t, end.outcome, mln_engine.Transition_Outcome.Cancelled)
	testing.expect_value(t, wait(command(&map_, mln_runtime.map_camera)).camera, moved)
	wait(command(&map_, mln_runtime.map_release))
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

@(test)
actor__camera__viewport_and_tile_options_keep_what_they_leave_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	wait(
		command(
			&map_,
			mln_runtime.map_set_viewport_options,
			mln_engine.Viewport_Options{north_orientation = .Rightwards},
		),
	)
	wait(
		command(
			&map_,
			mln_runtime.map_set_viewport_options,
			mln_engine.Viewport_Options{frustum_offset = mln_engine.Edge_Insets{top = 4.0}},
		),
	)
	{
		shown := snapshot(&map_)
		defer mln_engine.map_snapshot_destroy(&shown)
		viewport := shown.view.viewport
		testing.expect_value(t, viewport.north_orientation, mln_engine.North_Orientation.Rightwards)
		testing.expect_value(t, viewport.frustum_offset.top, 4.0)
	}

	set := wait(
		command(
			&map_,
			mln_runtime.map_set_tile_options,
			mln_engine.Tile_Options{prefetch_zoom_delta = 2, lod_zoom_tolerance = 1.5},
		),
	)
	shown := snapshot(&map_)
	defer mln_engine.map_snapshot_destroy(&shown)
	testing.expect_value(t, shown.tile.prefetch_zoom_delta, 2)
	testing.expect_value(t, shown.tile.lod_zoom_tolerance, 1.5)
	// Sending back the tolerance that the snapshot reports changes nothing.
	again := wait(
		command(
			&map_,
			mln_runtime.map_set_tile_options,
			mln_engine.Tile_Options{lod_zoom_tolerance = shown.tile.lod_zoom_tolerance},
		),
	)
	testing.expect_value(t, again.generation, set.generation)
	wait(command(&map_, mln_runtime.map_release))
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

@(test)
actor__camera__an_event_mask_change_is_a_new_generation :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	shown := snapshot(&map_)
	defer mln_engine.map_snapshot_destroy(&shown)
	changed := wait(command(&map_, mln_runtime.map_set_event_mask, mln_runtime.Event_Mask{}))
	testing.expect(t, changed.generation > shown.generation)
	again := wait(command(&map_, mln_runtime.map_set_event_mask, mln_runtime.Event_Mask{}))
	testing.expect_value(t, again.generation, changed.generation)
	wait(command(&map_, mln_runtime.map_release))
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

@(test)
actor__camera__a_jumps_end_callback_runs_on_the_runtimes_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	Ended :: struct {
		outcome: mln_engine.Transition_Outcome,
		failed:  bool,
		thread:  int,
	}
	sender, ended := support.channel_make(Ended)
	defer support.receiver_destroy(&ended)
	defer support.sender_destroy(&sender)
	for _ in 0 ..< 20 {
		on_end := support.task_make(
			support.sender_clone(sender),
			proc(sender: ^support.Sender(Ended), end: mln_runtime.Reply_Result(mln_engine.Transition_End)) {
				sent := support.sender_send(
					sender^,
					Ended{end.value.outcome, end.err != nil, sync.current_thread_id()},
				)
				fmt.assertf(sent, "unwrap: the test is gone")
			},
			proc(sender: ^support.Sender(Ended)) {support.sender_destroy(sender)},
		)
		wait(command(&map_, mln_runtime.map_update_camera_then, zoom_to(3.0, animation(0)), on_end))
	}
	here := sync.current_thread_id()
	for _ in 0 ..< 20 {
		end := receive(ended)
		testing.expect(t, !end.failed)
		testing.expect_value(t, end.outcome, mln_engine.Transition_Outcome.Completed)
		testing.expect(t, end.thread != here)
	}
	wait(command(&map_, mln_runtime.map_release))
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}
