#+test
#+private file
package mln_ffi_c

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import "mln:support"
import "mln:support/testkit"

// `mln_map_set_frame_pacing()`: its options and its map, that null options
// stop a pacer that the test refreshes, and on the platforms with a display
// to follow, the frames it demands. The runtime's tests cover how a pacer
// demands frames, and `mln_engine`'s frame pacer each platform's source.

// `options` is nil for no pacing.
set_pacing :: proc(map_: mln_map, options: ^mln_frame_pacing_options) -> mln_status {
	return _export_mln_map_set_frame_pacing(map_, options, nil)
}

pacing :: proc(
	fields: mln_frame_pacing_option_fields,
	maximum_frames_per_second: u32,
	view_: rawptr,
) -> mln_frame_pacing_options {
	options := sized(mln_frame_pacing_options)
	options.fields = fields
	options.maximum_frames_per_second = maximum_frames_per_second
	options.view = view_
	return options
}

barrier :: proc(map_: mln_map, loc := #caller_location) {
	done := waiter_make()
	status_ := _export_mln_map_render_barrier(map_, &done.descriptor, nil)
	fmt.assertf(status_ == .OK, "mln_map_render_barrier(): %v", status_, loc = loc)
	status_ = waiter_status(done)
	fmt.assertf(status_ == .OK, "the barrier: %v", status_, loc = loc)
}

// The frame results that wait, in temp memory.
drain :: proc(map_: mln_map, loc := #caller_location) -> []mln_render_frame_result {
	batch := mln_render_frame_batch(NULL)
	view_ := sized(mln_render_frame_batch_view)
	status_ := _export_mln_map_drain_frame_results(map_, &batch, &view_, nil)
	fmt.assertf(status_ == .OK, "mln_map_drain_frame_results(): %v", status_, loc = loc)
	if batch == NULL {
		return nil
	}
	// The batch's results, live until its disposal.
	results := slice.clone(slice.from_ptr(view_.results, int(view_.result_count)), context.temp_allocator)
	tests_dispose(batch)
	return results
}

// A map that rendered, with what it had to draw answered, and no frame result
// waiting.
settled_map :: proc(loc := #caller_location) -> (runtime_: mln_runtime_, map_: mln_map) {
	runtime_, map_ = rendered_map()
	// The redraw that the new target asks for comes before the barrier, so the
	// demand after answers it.
	barrier(map_)
	status_ := demand(map_, {}, 9)
	fmt.assertf(status_ == .OK, "mln_map_demand_frame(): %v", status_, loc = loc)
	barrier(map_)
	results := drain(map_)
	fmt.assertf(len(results) == 1 && results[0].token == 9, "%v", results, loc = loc)
	return runtime_, map_
}

end :: proc(runtime_: mln_runtime_, map_: mln_map) {
	release_map(map_)
	release(runtime_)
}

@(test)
render_session__pacing_tests__options_check_their_fields_limit_and_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) {
		return
	}
	runtime_, map_ := settled_map()
	small := pacing({}, 0, nil)
	small.size = 4
	invalid := [4]mln_frame_pacing_options {
		pacing({.MAXIMUM_FRAMES_PER_SECOND}, 0, nil),
		pacing(transmute(mln_frame_pacing_option_fields)u32(1 << 7), 30, nil),
		pacing({.VIEW}, 0, nil),
		small,
	}
	for &options in invalid {
		testing.expect_value(t, set_pacing(map_, &options), mln_status.INVALID_ARGUMENT)
	}
	// A limit that its field doesn't set is no limit.
	unset := pacing({}, 0, nil)
	expected := mln_status.OK when mln_engine.HAS_FRAME_PACER else mln_status.UNSUPPORTED
	testing.expect_value(t, set_pacing(map_, &unset), expected)
	end(runtime_, map_)
}

// Only macOS, iOS and tvOS take a view, and only on the main thread, which
// the tests don't run on.
@(test)
render_session__pacing_tests__a_view_needs_an_apple_platform_and_its_main_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) {
		return
	}
	runtime_, map_ := settled_map()
	view_ := u8(0)
	options := pacing({.VIEW}, 0, &view_)
	expected := mln_status.INVALID_STATE when ODIN_OS == .Darwin else mln_status.UNSUPPORTED
	testing.expect_value(t, set_pacing(map_, &options), expected)
	end(runtime_, map_)
}

ignore_redraw :: proc "c" (_: rawptr) {}

@(test)
render_session__pacing_tests__set_frame_pacing_checks_its_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) {
		return
	}
	runtime_, map_ := settled_map()
	// Null options stop pacing, which a map that isn't paced takes too.
	testing.expect_value(t, set_pacing(map_, nil), mln_status.OK)
	testing.expect_value(t, set_pacing(NULL, nil), mln_status.INVALID_ARGUMENT)
	end(runtime_, map_)
	testing.expect_value(t, set_pacing(map_, nil), mln_status.INVALID_STATE)

	runtime_ = create()
	map_options_ := tests_options(1.0)
	map_ = create_map(runtime_, &map_options_)
	target_ := offscreen_target(16, 16)
	options := tests_attach_options()
	options.redraw_wake.callback = ignore_redraw
	attached := waiter_make()
	status_ := _export_mln_map_attach_target(map_, &target_, 0, &options, &attached.descriptor, nil)
	if !testing.expect_value(t, status_, mln_status.OK) {
		waiter_unused(attached)
		return
	}
	testing.expect_value(t, waiter_status(attached), mln_status.OK)
	// A target with a redraw wake takes no pacing, nor its removal.
	testing.expect_value(t, set_pacing(map_, nil), mln_status.INVALID_STATE)
	end(runtime_, map_)
}

// Paced frames

// A command's status, and the render update generation that it applied at.
Applied_Style :: struct {
	status:     mln_status,
	generation: u64,
}

// `user_data` is the sender that `channel_completion` boxed, and `result` the
// library's.
send_update_generation :: proc "c" (user_data: rawptr, result: ^mln_completion_result) {
	context = library_context()
	sender := (^support.Sender(Applied_Style))(user_data)
	support.sender_send(sender^, Applied_Style{result.status, result.render_update_generation})
}

// Gives `map_` a background of `color_`, and returns the map update
// generation of the frames that show it.
paint :: proc(map_: mln_map, color_: string, loc := #caller_location) -> u64 {
	json_ := strings.concatenate(
		{
			`{"version":8,"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":"`,
			color_,
			`"}}]}`,
		},
		context.temp_allocator,
	)
	style := style_text(json_)
	// The library releases the completion's sender after its call.
	completion, receiver := channel_completion(Applied_Style, send_update_generation)
	defer support.receiver_destroy(&receiver)
	status_ := _export_mln_map_set_style(map_, &style, &completion, nil)
	fmt.assertf(status_ == .OK, "mln_map_set_style(): %v", status_, loc = loc)
	sent, ok := support.receiver_recv(receiver)
	fmt.assertf(ok && sent.status == .OK, "the style: %v", sent.status, loc = loc)
	return sent.generation
}

// Waits for a frame that the pacing demanded and that shows the map update
// `generation`, skipping the frames before it.
wait_for_paced_frame :: proc(map_: mln_map, generation: u64, loc := #caller_location) {
	for {
		seen_ := frame_wakes()
		for result in drain(map_) {
			fmt.assertf(result.token == PACED_TOKEN, "only the pacing demands frames", loc = loc)
			if result.disposition == .RENDERED && result.map_update_generation >= generation {
				return
			}
		}
		wait_for_frame_wake(seen_)
	}
}

// A display that the test refreshes: each refresh that its pacer schedules
// arrives on `scheduled`, and `fake_display_refresh` sends one.
//
// Its memory is `support.process_allocator()`'s, as the runtime's threads let go
// of what its pacer holds.
Fake_Display :: struct {
	// Shared only with its source's closure, while that runs.
	vsyncs:    mln_engine.Vsyncs, // Owned.
	scheduled: support.Receiver(struct {}), // Owned.
	refreshes: u32,
}

fake_display_destroy :: proc(self: ^Fake_Display) {
	mln_engine.vsyncs_destroy(&self.vsyncs)
	support.receiver_destroy(&self.scheduled)
	self^ = {}
}

Fake_Source :: struct {
	vsync_source: mln_engine.Vsync_Source,
	scheduled:    support.Sender(struct {}), // Owned.
	allocator:    runtime.Allocator, // the box's
}

@(rodata)
fake_source_vtable := mln_engine.Vsync_Source_VTable {
	schedule = fake_source_schedule,
	destroy  = fake_source_destroy,
}

// Destroys the sender and frees the box.
fake_source_destroy :: proc(source: ^mln_engine.Vsync_Source) {
	self := container_of(source, Fake_Source, "vsync_source")
	support.sender_destroy(&self.scheduled)
	free(self, self.allocator)
}

fake_source_schedule :: proc(source: ^mln_engine.Vsync_Source) {
	self := container_of(source, Fake_Source, "vsync_source")
	support.sender_send(self.scheduled)
}

// The caller frees `display` with `fake_display_destroy`, and releases `pacer`,
// a strong reference.
fake_display_pacer :: proc(loc := #caller_location) -> (display: Fake_Display, pacer: ^mln_engine.Frame_Pacer) {
	allocator := support.process_allocator()
	Captures :: struct {
		display:  ^Fake_Display,
		schedule: support.Sender(struct {}),
	}
	captures := Captures {
		display = &display,
	}
	captures.schedule, display.scheduled = support.channel_make(struct {}, nil, allocator)
	err: Error
	pacer, err = mln_engine.frame_pacer_with_source(
		nil,
		proc(
			vsyncs: mln_engine.Vsyncs,
			limit: Maybe(mln_engine.Limit),
			captures: ^Captures,
		) -> (
			source: ^mln_engine.Vsync_Source,
			err: Error,
		) {
			captures.display.vsyncs = vsyncs
			box := new_clone(
				Fake_Source {
					vsync_source = {vtable = &fake_source_vtable},
					scheduled = captures.schedule,
					allocator = support.process_allocator(),
				},
				support.process_allocator(),
			)
			return &box.vsync_source, nil
		},
		&captures,
		allocator,
	)
	fmt.assertf(err == nil, "the pacer failed", loc = loc)
	return display, pacer
}

// Reports a refresh, whether or not the pacer scheduled one.
fake_display_refresh :: proc(self: ^Fake_Display) {
	self.refreshes += 1
	mln_engine.vsyncs_vsync(&self.vsyncs, 16 * time.Millisecond * time.Duration(self.refreshes))
}

// Null options stop a map's pacing: a refresh of the pacer it had demands
// nothing.
@(test)
render_session__pacing_tests__null_options_stop_pacing :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) {
		return
	}
	runtime_, map_ := settled_map()
	display, pacer := fake_display_pacer()
	defer fake_display_destroy(&display)
	defer support.arc_release(pacer)
	object, object_err := map_resolve(map_)
	if !testing.expect(t, object_err == nil, "the handle names no map") {
		return
	}
	paced := mln_runtime.map_set_frame_pacer(&object.map_, support.arc_clone(pacer))
	support.arc_release(object)
	if !testing.expect(t, paced == nil, "the map refused the pacer") {
		return
	}
	generation := paint(map_, "red")
	_, scheduled := support.receiver_recv(display.scheduled)
	testing.expect(t, scheduled)
	fake_display_refresh(&display)
	wait_for_paced_frame(map_, generation)

	testing.expect_value(t, set_pacing(map_, nil), mln_status.OK)
	barrier(map_)
	drain(map_)
	// The map's redraw has reached the renderer by the barrier, so a pacer
	// that the map still followed would answer this refresh with a frame.
	// The test holds the pacer, so the refresh reaches it.
	paint(map_, "green")
	barrier(map_)
	fake_display_refresh(&display)
	barrier(map_)
	testing.expect_value(t, len(drain(map_)), 0)
	end(runtime_, map_)
}

// The display's frames

// The platforms with a display to follow from any thread.
when mln_engine.HAS_FRAME_PACER {
	// The display paces a map, and a call that fails leaves its pacing.
	// On Apple's platforms the test refreshes the display link in place of
	// the display, which may sleep.
	@(test)
	render_session__pacing_tests__display__the_display_paces_a_map :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, has_device()) {
			return
		}
		for options in ([2]Maybe(mln_frame_pacing_options){nil, pacing({.MAXIMUM_FRAMES_PER_SECOND}, 30, nil)}) {
			runtime_, map_ := settled_map()
			options := options.? or_else pacing({}, 0, nil)
			testing.expect_value(t, set_pacing(map_, &options), mln_status.OK)
			// The map had nothing new to draw, so the refreshes answer
			// the paints' schedules.
			barrier(map_)
			refreshes := refreshes_make()
			defer refreshes_destroy(&refreshes)
			refreshes_refresh_after(&refreshes, map_, "red", time.Second)
			invalid := pacing({.MAXIMUM_FRAMES_PER_SECOND}, 0, nil)
			testing.expect_value(t, set_pacing(map_, &invalid), mln_status.INVALID_ARGUMENT)
			refreshes_refresh_after(&refreshes, map_, "blue", 2 * time.Second)
			end(runtime_, map_)
		}
	}

	// The display's refreshes: on Apple's platforms the test's, in place
	// of the display, which may sleep; on Android the display's own.
	Refreshes :: struct {
		display: mln_runtime.Display_Refreshes,
	}

	refreshes_make :: proc() -> Refreshes {
		return Refreshes{display = mln_runtime.display_refreshes_make()}
	}

	refreshes_destroy :: proc(self: ^Refreshes) {
		self^ = {}
	}

	// Paints the map `color_`, and waits for the paced frame that shows
	// it, on Apple's platforms refreshing the display at `time_` once the map
	// schedules a refresh.
	refreshes_refresh_after :: proc(
		self: ^Refreshes,
		map_: mln_map,
		color_: string,
		time_: time.Duration,
		loc := #caller_location,
	) {
		generation := paint(map_, color_)
		when ODIN_OS == .Darwin {
			err := mln_runtime.display_refreshes_refresh_when_scheduled(&self.display, time_)
			fmt.assertf(err == nil, "the display links' thread can't start", loc = loc)
		}
		wait_for_paced_frame(map_, generation)
	}
}
