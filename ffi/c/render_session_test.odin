#+test
package mln_ffi_c

import "base:intrinsics"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"

// The tests of render sessions, and the helpers that the tests of other files
// attach and render with. A helper takes no `t`: a failure ends the test
// through `fmt.assertf`.
//
// A test with a runtime sets `context.allocator` to `support.process_allocator()`
// right after `testkit.begin(t)`: a runtime's thread frees what the library's
// own procs took from it, also once the test has its results.

// The text of the error with which the Metal backend's device fails on a
// machine that has none.
@(private = "file")
NO_METAL_DEVICE :: "No Metal device"

// Whether this machine has a Metal device, for the second line of every test
// that renders: `if !testkit.require_metal(t, has_metal_device()) do return`.
// Only a machine without one skips the test: a device that fails otherwise
// fails it as it attaches.
@(private, require_results)
has_metal_device :: proc() -> bool {
	device, err := mln_engine.target_device_with_backend(.Metal, mln_engine.DEVICE_OPTIONS_DEFAULT)
	if err != nil {
		return err.message != NO_METAL_DEVICE
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// A header struct of zeros but its `size`.
@(private, require_results)
sized :: proc($T: typeid) -> (value: T) where intrinsics.type_has_field(T, "size") {
	#assert(offset_of(T, size) == 0 && size_of(value.size) == size_of(u32))
	value.size = size_of(T)
	return value
}

// How many times the frame wakes of the targets that `tests_attach_options`
// made have run.
@(private = "file")
frame_wake_count: struct {
	mutex: sync.Mutex,
	wakes: u64, // guarded by mutex
}

@(private = "file")
frame_woken: sync.Cond

@(private = "file")
count_frame_wake :: proc "c" (_: rawptr) {
	wakes := &frame_wake_count
	sync.mutex_lock(&wakes.mutex)
	wakes.wakes += 1
	sync.mutex_unlock(&wakes.mutex)
	sync.cond_broadcast(&frame_woken)
}

// The frame wakes so far, for `wait_for_frame_wake`.
@(private, require_results)
frame_wakes :: proc() -> u64 {
	wakes := &frame_wake_count
	sync.mutex_lock(&wakes.mutex)
	defer sync.mutex_unlock(&wakes.mutex)
	return wakes.wakes
}

// Waits until a frame wake runs after the `seen_`th.
@(private)
wait_for_frame_wake :: proc(seen_: u64) {
	wakes := &frame_wake_count
	sync.mutex_lock(&wakes.mutex)
	defer sync.mutex_unlock(&wakes.mutex)
	for wakes.wakes == seen_ {
		sync.cond_wait(&frame_woken, &wakes.mutex)
	}
}

// The options of a target on a core worker, whose frame wake
// `wait_for_frame_wake` waits for.
@(private, require_results)
tests_attach_options :: proc() -> mln_render_attach_options {
	options := sized(mln_render_attach_options)
	options.driver = .CORE_WORKER
	options.frame_wake = {
		callback = count_frame_wake,
	}
	return options
}

// The render snapshot of `map_`, and the status of asking for it.
@(private, require_results)
snapshot :: proc(map_: mln_map) -> (value: mln_render_snapshot, status_: mln_status) {
	value = sized(mln_render_snapshot)
	status_ = _export_mln_map_get_render_snapshot(map_, &value, nil)
	return value, status_
}

// Drains until a result arrives, waiting for the frame wake between
// drains.
@(private)
wait_for_result :: proc(map_: mln_map, loc := #caller_location) -> mln_render_frame_result {
	for {
		seen_ := frame_wakes()
		batch := mln_render_frame_batch(NULL)
		view_ := sized(mln_render_frame_batch_view)
		status_ := _export_mln_map_drain_frame_results(map_, &batch, &view_, nil)
		fmt.assertf(status_ == .OK, "mln_map_drain_frame_results(): %v", status_, loc = loc)
		if batch != NULL {
			fmt.assertf(view_.result_count == 1, "%d results", view_.result_count, loc = loc)
			fmt.assertf(
				view_.result_size == size_of(mln_render_frame_result),
				"results of %d bytes",
				view_.result_size,
				loc = loc,
			)
			// The batch's one result, live until its disposal.
			result := view_.results^
			tests_dispose(batch, loc = loc)
			return result
		}
		fmt.assertf(view_.results == nil, "results without a batch", loc = loc)
		wait_for_frame_wake(seen_)
	}
}

// The status of a readback, and what it read. Compare the two apart, as `==` of
// the whole compares its padding.
@(private)
Pixel :: struct {
	status:   mln_status,
	readback: Maybe(Readback_Pixel), // nil: None.
}

// The width and height of a readback, and its first pixel.
@(private)
Readback_Pixel :: struct {
	width:  u32,
	height: u32,
	color:  [4]u8,
}

// `user_data` is the sender that `channel_completion` boxed, and `result` the
// library's, with one readback when it succeeded.
@(private = "file")
send_pixel :: proc "c" (user_data: rawptr, result: ^mln_completion_result) {
	context = library_context()
	sender := (^support.Sender(Pixel))(user_data)
	pixel_ := Pixel {
		status = result.status,
	}
	if result.status == .OK {
		readback := (^mln_texture_readback_result)(result.value)^
		data := slice.from_ptr((^u8)(readback.data.data), 4)
		pixel_.readback = Readback_Pixel {
			readback.info.width,
			readback.info.height,
			{data[0], data[1], data[2], data[3]},
		}
	}
	support.sender_send(sender^, pixel_)
}

// The status of a readback, and the size and first pixel that it read.
@(private)
read_pixel :: proc(map_: mln_map, loc := #caller_location) -> Pixel {
	completion, receiver := channel_completion(Pixel, send_pixel)
	defer support.receiver_destroy(&receiver)
	// The library releases the completion's sender after its call.
	status_ := _export_mln_map_read_texture(map_, &completion, nil)
	fmt.assertf(status_ == .OK, "mln_map_read_texture(): %v", status_, loc = loc)
	pixel_, ok := support.receiver_recv(receiver)
	fmt.assertf(ok, "the readback never completed", loc = loc)
	return pixel_
}

@(private)
demand :: proc(map_: mln_map, flags: mln_frame_demand_flags, token: u64) -> mln_status {
	demand_ := sized(mln_frame_demand)
	demand_.flags = flags
	demand_.token = token
	return _export_mln_map_demand_frame(map_, &demand_, nil)
}

// An offscreen target of `width` by `height` logical pixels.
@(private, require_results)
offscreen_target :: proc(width, height: u32) -> mln_render_target {
	target_ := sized(mln_render_target)
	target_.kind = .OFFSCREEN
	target_.data.offscreen = {
		logical_size = {width = width, height = height},
	}
	return target_
}

// A runtime and a map with an offscreen target that rendered a frame.
@(private, require_results)
rendered_map :: proc(loc := #caller_location) -> (runtime_: mln_runtime_, map_: mln_map) {
	runtime_ = create()
	map_options_ := tests_options(1.0)
	map_ = create_map(runtime_, &map_options_)
	target_ := offscreen_target(16, 16)
	attached := waiter_make()
	options := tests_attach_options()
	status_ := _export_mln_map_attach_target(map_, &target_, 0, &options, &attached.descriptor, nil)
	fmt.assertf(status_ == .OK, "mln_map_attach_target(): %v", status_, loc = loc)
	status_ = waiter_status(attached)
	fmt.assertf(status_ == .OK, "the attach: %v", status_, loc = loc)
	status_ = demand(map_, {.FORCE}, 1)
	fmt.assertf(status_ == .OK, "mln_map_demand_frame(): %v", status_, loc = loc)
	result := wait_for_result(map_, loc = loc)
	fmt.assertf(result.disposition == .RENDERED, "%v", result.disposition, loc = loc)
	return runtime_, map_
}

// Detaches `map_`'s target, and waits until it finishes.
@(private)
detach_target :: proc(map_: mln_map, loc := #caller_location) {
	detached := waiter_make()
	status_ := _export_mln_map_detach_target(map_, &detached.descriptor, nil)
	fmt.assertf(status_ == .OK, "mln_map_detach_target(): %v", status_, loc = loc)
	status_ = waiter_status(detached)
	fmt.assertf(status_ == .OK, "the detach: %v", status_, loc = loc)
}

// Whether `status_` and the status that `waiter` gets are both `.OK`. Takes
// ownership of `waiter`, which waits for nothing when the call failed, as its
// completion never runs.
@(private = "file", require_results)
expect_completes :: proc(t: ^testing.T, status_: mln_status, waiter: Waiter, loc := #caller_location) -> bool {
	if !testing.expect_value(t, status_, mln_status.OK, loc = loc) {
		waiter_unused(waiter)
		return false
	}
	return testing.expect_value(t, waiter_status(waiter), mln_status.OK, loc = loc)
}

@(test)
render_session__tests__an_offscreen_target_renders_reads_back_and_detaches :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	styled := waiter_make()
	style := style_text(
		`{"version":8,"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":"red"}}]}`,
	)
	status_ := _export_mln_map_set_style(map_, &style, &styled.descriptor, nil)
	if !expect_completes(t, status_, styled) {
		return
	}

	// Before attaching, the render snapshot is detached with no target.
	before, before_status := snapshot(map_)
	testing.expect_value(t, before_status, mln_status.OK)
	testing.expect_value(t, before.state, mln_render_state.DETACHED)
	testing.expect(t, !before.has_target)

	target_ := offscreen_target(64, 32)
	attached := waiter_make()
	options := tests_attach_options()
	status_ = _export_mln_map_attach_target(map_, &target_, 0, &options, &attached.descriptor, nil)
	if !expect_completes(t, status_, attached) {
		return
	}
	after, after_status := snapshot(map_)
	testing.expect_value(t, after_status, mln_status.OK)
	testing.expect_value(t, after.state, mln_render_state.ATTACHED)
	testing.expect_value(t, after.extent.width, 64)
	testing.expect_value(t, after.extent.height, 32)
	testing.expect_value(t, after.failure_status, mln_status.OK)
	testing.expect(t, after.has_target)
	capabilities_ := sized(mln_render_capabilities)
	status_ = _export_mln_map_get_render_capabilities(map_, &capabilities_, nil)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect_value(t, capabilities_.flags, mln_render_capability_flags{.READBACK})

	testing.expect_value(t, read_pixel(map_).status, mln_status.INVALID_STATE)
	both := mln_frame_demand_flags{.FORCE, .WAIT_FOR_UPDATE}
	testing.expect_value(t, demand(map_, both, 1), mln_status.INVALID_ARGUMENT)
	testing.expect_value(t, demand(map_, {}, STILL_IMAGE_TOKEN), mln_status.INVALID_ARGUMENT)
	testing.expect_value(t, demand(map_, {}, PACED_TOKEN), mln_status.INVALID_ARGUMENT)
	if !testing.expect_value(t, demand(map_, {.FORCE}, 7), mln_status.OK) {
		return
	}
	result := wait_for_result(map_)
	testing.expect_value(t, result.token, 7)
	testing.expect_value(t, result.disposition, mln_render_result.RENDERED)
	testing.expect_value(t, result.view.extent.width, 64)
	testing.expect_value(t, result.view.extent.scale_factor, 1.0)
	expected_pixel := [4]u8{255, 0, 0, 255} when FEATURE_LAYER_BACKGROUND else [4]u8{0, 0, 0, 0}
	pixel_ := read_pixel(map_)
	testing.expect_value(t, pixel_.status, mln_status.OK)
	testing.expect_value(t, pixel_.readback, Readback_Pixel{64, 32, expected_pixel})
	out := diagnostic()
	defer free(out)
	serviced := _export_mln_map_service_driver_work(map_, out)
	testing.expect_value(t, serviced, mln_status.INVALID_STATE)
	testing.expect(t, strings.contains(message(out), "core worker"), message(out))

	detached := waiter_make()
	status_ = _export_mln_map_detach_target(map_, &detached.descriptor, nil)
	if !expect_completes(t, status_, detached) {
		return
	}
	after, after_status = snapshot(map_)
	testing.expect_value(t, after_status, mln_status.OK)
	testing.expect_value(t, after.state, mln_render_state.DETACHED)
	release_map(map_)
	_, after_status = snapshot(map_)
	testing.expect_value(t, after_status, mln_status.INVALID_STATE)
	release(runtime_)
}

@(test)
render_session__tests__a_render_command_without_a_completion_logs_its_failure_as_a_warning :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	host := attach_caller_driven(map_)
	host_service_until_attached(host, map_)
	object, err := map_resolve(map_)
	if !testing.expect(t, err == nil) {
		return
	}
	// Queue a discarded resize on the caller-driven session, then abandon on
	// this thread so the failure resolves here where the probe listens.
	warnings: []string
	{
		log_state_take()
		probe := discard_warnings_begin()
		extent := mln_logical_extent {
			width        = 48,
			height       = 48,
			scale_factor = 1.0,
		}
		status_ := _export_mln_map_resize(map_, extent, nil, nil)
		testing.expect_value(t, status_, mln_status.OK)
		_, abandon_err := mln_runtime.map_abandon_target(&object.map_)
		testing.expect(t, abandon_err == nil)
		warnings = discard_warnings_end(probe)
	}
	if testing.expectf(t, len(warnings) == 1, "%v", warnings) {
		expected := fmt.tprintf(
			"discarded command failed status=%d error=the render session was abandoned",
			i32(mln_status.TARGET_LOST),
		)
		testing.expect_value(t, warnings[0], expected)
	}
	support.arc_release(object)
	release_map(map_)
	release(runtime_)
}

@(test)
render_session__tests__releasing_or_disposing_a_map_detaches_its_attached_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	ignore_events :: proc "c" (_: rawptr, _: ^mln_event_batch_view) {}
	signal_released :: proc "c" (user_data: rawptr) {
		context = library_context()
		// The boxed sender handed to the event handler below.
		sender := (^support.Sender(struct {}))(user_data)
		support.sender_send(sender^)
		support.sender_destroy(sender)
		free(sender, support.process_allocator())
	}

	// Orderly release with an attached target detaches the target cleanly.
	runtime_, map_ := rendered_map()
	release_map(map_)
	release(runtime_)

	// Disposing a map with an attached target detaches the target in the
	// background and lets its runtime dispose cleanly.
	runtime_, map_ = rendered_map()
	done_tx, done_rx := support.channel_make(struct {}, nil, support.process_allocator())
	defer support.receiver_destroy(&done_rx)
	handler_ := mln_runtime_event_handler {
		size              = size_of(mln_runtime_event_handler),
		callback          = ignore_events,
		user_data         = new_clone(done_tx, support.process_allocator()),
		release_user_data = signal_released,
		queue             = 0,
	}
	registered := waiter_make()
	status_ := _export_mln_runtime_set_event_handler(runtime_, &handler_, &registered.descriptor, nil)
	if !expect_completes(t, status_, registered) {
		return
	}
	map_snapshot_status :: proc(map_: mln_map) -> mln_status {
		value := sized(mln_map_snapshot)
		return _export_mln_map_get_snapshot(map_, &value, nil)
	}
	testing.expect_value(t, map_snapshot_status(map_), mln_status.OK)
	tests_dispose(map_)
	testing.expect_value(t, map_snapshot_status(map_), mln_status.INVALID_STATE)
	tests_dispose(runtime_)
	// Wait for the disposed runtime to finish tearing down its attached
	// target before the test process exits.
	_, ok := support.receiver_recv(done_rx)
	testing.expect(t, ok)
}

@(test)
render_session__tests__attach_options_check_their_driver_and_sync_kinds :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The error of the check that `options` fails, in temp memory; nil: Ok.
	check :: proc(options: mln_render_attach_options) -> Error {
		options := options
		request, err := render_session_attach_options(&options)
		attach_request_destroy(&request)
		return err
	}
	testing.expect(t, check(tests_attach_options()) == nil)
	options := tests_attach_options()
	options.driver = mln_render_driver_kind(9)
	driver := check(options)
	if testing.expect(t, driver != nil) {
		testing.expect(t, strings.contains(driver.message, "driver"), driver.message)
	}
	options = tests_attach_options()
	options.producer_sync_kinds = transmute(mln_gpu_sync_kind_flags)(u32(1) << 20)
	kinds := check(options)
	if testing.expect(t, kinds != nil) {
		testing.expect_value(t, error_status(kinds), mln_status.INVALID_ARGUMENT)
	}
	options = tests_attach_options()
	options.frame_wake = {
		queue = 5,
	}
	wake := check(options)
	if testing.expect(t, wake != nil) {
		testing.expect_value(t, error_status(wake), mln_status.INVALID_ARGUMENT)
	}
	_, null := render_session_attach_options(nil)
	testing.expect(t, null != nil)
}

@(test)
render_session__tests__a_result_that_rendered_nothing_has_no_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	result := mln_engine.Frame_Result {
		disposition           = .Superseded,
		origin                = u64(3),
		map_update_generation = 4,
		generation            = 0,
		frame_generation      = 0,
		needs_repaint         = false,
		view                  = nil,
		mode                  = .Partial,
		transform             = nil,
	}
	converted := frame_result(&result)
	testing.expect_value(t, converted.disposition, mln_render_result.SUPERSEDED)
	testing.expect_value(t, converted.token, 3)
	testing.expect_value(t, converted.map_update_generation, 4)
	testing.expect_value(t, converted.view.size, 0)
	testing.expect_value(t, u32(converted.frame_transform.clip_depth_range), 0)
}

@(test)
render_session__tests__a_results_token_tells_who_demanded_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		origin: mln_engine.Demand_Origin,
		token:  u64,
	}
	cases := [?]Case {
		{u64(0), 0},
		{u64(7), 7},
		{mln_engine.Demand_Origin_Paced{}, PACED_TOKEN},
		{mln_engine.Demand_Origin_Still_Image{}, STILL_IMAGE_TOKEN},
	}
	for case_ in cases {
		result := mln_engine.Frame_Result {
			disposition           = .No_Update,
			origin                = case_.origin,
			map_update_generation = 0,
			generation            = 0,
			frame_generation      = 0,
			needs_repaint         = false,
			view                  = nil,
			mode                  = .Partial,
			transform             = nil,
		}
		token := frame_result(&result).token
		testing.expectf(t, token == case_.token, "%v: expected %d, got %d", case_.origin, case_.token, token)
	}
}

@(test)
render_session__tests__an_abandon_that_keeps_graphics_keeps_a_rendered_maps_graphics :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	runtime_, map_ := rendered_map()
	result := abandon_result(0)
	status_ := _export_mln_map_abandon_target(map_, true, nil, nil)
	testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)
	status_ = _export_mln_map_abandon_target(map_, true, &result, nil)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect_value(t, result.disposition, mln_render_abandon_disposition.QUARANTINED)
	testing.expect_value(t, result.quarantined_resource_count, 2)
	again := _export_mln_map_abandon_target(map_, true, &result, nil)
	testing.expect_value(t, again, mln_status.INVALID_STATE)
	release_map(map_)
	release(runtime_)
}

// What a caller-driven target told its host: how many times its
// driver-work wake ran, and whether its attach completed.
@(private = "file")
Told :: struct {
	wakes:    int,
	attached: bool,
}

// The host of a caller-driven target, which hears what it's told.
//
// It must not move once a target tells it something. Crosses threads.
@(private = "file")
Host :: struct {
	told_mutex: sync.Mutex,
	told:       Told, // guarded by told_mutex
	changed:    sync.Cond,
}

@(private = "file")
host_tell :: proc(self: ^Host, change: proc(told: ^Told)) {
	sync.mutex_lock(&self.told_mutex)
	change(&self.told)
	sync.mutex_unlock(&self.told_mutex)
	sync.cond_broadcast(&self.changed)
}

@(private = "file")
host_wakes :: proc(self: ^Host) -> int {
	sync.mutex_lock(&self.told_mutex)
	defer sync.mutex_unlock(&self.told_mutex)
	return self.told.wakes
}

// Waits until `done(told, wakes)` holds of what the target told.
@(private = "file")
host_wait_until :: proc(self: ^Host, done: proc(told: ^Told, wakes: int) -> bool, wakes: int) {
	sync.mutex_lock(&self.told_mutex)
	defer sync.mutex_unlock(&self.told_mutex)
	for !done(&self.told, wakes) {
		sync.cond_wait(&self.changed, &self.told_mutex)
	}
}

// Services `map_` whenever its wake asks to, until its attach
// completes.
@(private = "file")
host_service_until_attached :: proc(self: ^Host, map_: mln_map, loc := #caller_location) {
	for {
		seen_ := host_wakes(self)
		attached: bool
		if sync.guard(&self.told_mutex) {
			attached = self.told.attached
		}
		if attached {
			return
		}
		status_ := driver_tests_service(map_)
		fmt.assertf(status_ == .OK, "mln_map_service_driver_work(): %v", status_, loc = loc)
		host_wait_until(
			self,
			proc(told: ^Told, wakes: int) -> bool {return told.wakes > wakes || told.attached},
			seen_,
		)
	}
}

// `user_data` is the test's host, which `attach_caller_driven` leaked.
@(private = "file")
count :: proc "c" (user_data: rawptr) {
	context = library_context()
	host_tell((^Host)(user_data), proc(told: ^Told) {told.wakes += 1})
}

@(private = "file")
driver_tests_service :: proc(map_: mln_map) -> mln_status {
	return _export_mln_map_service_driver_work(map_, nil)
}

// The status and message of a service of `map_` on another thread. The message
// is in temp memory.
@(private = "file")
service_elsewhere :: proc(map_: mln_map) -> (status_: mln_status, text: string) {
	Service :: struct {
		map_:   mln_map,
		out:    ^mln_diagnostic,
		status: mln_status,
	}
	service := Service {
		map_ = map_,
		out  = diagnostic(context.temp_allocator),
	}
	other := thread.create_and_start_with_poly_data(&service, proc(service: ^Service) {
			service.status = _export_mln_map_service_driver_work(service.map_, service.out)
		}, init_context = context)
	thread.join(other)
	thread.destroy(other)
	return service.status, message(service.out)
}

// What a caller-driven attach tells `host` once it completes.
@(private = "file")
telling_attached :: proc(host: ^Host) -> mln_runtime.Reply(struct {}) {
	return mln_runtime.reply_callback(
		support.task_make(host, proc(host: ^^Host, _: mln_runtime.Reply_Result(struct {})) {
				host_tell(host^, proc(told: ^Told) {told.attached = true})
			}, support.process_allocator()),
	)
}

// Attaches an offscreen target of 16 by 16 to `map_` with `options`, as
// `mln_map_attach_target()` does past its check of the driver, and tells `host`
// once it completes.
@(private = "file")
attach_offscreen_past_the_check :: proc(
	map_: mln_map,
	options: ^mln_render_attach_options,
	host: ^Host,
	loc := #caller_location,
) {
	request, request_err := render_session_attach_options(options)
	fmt.assertf(request_err == nil, "the options failed their check", loc = loc)
	target_ := mln_engine.Map_Target_Offscreen {
		size   = {16, 16},
		device = nil,
	}
	object, object_err := map_resolve(map_)
	fmt.assertf(object_err == nil, "the handle names no map", loc = loc)
	defer support.arc_release(object)
	err := attach(map_, object, target_, request, telling_attached(host))
	if err != nil {
		fmt.panicf("the attach failed: %s", err.message, loc = loc)
	}
}

// Attaches a caller-driven offscreen target to `map_`, and returns its
// host, which hears its driver-work wake and its attach's completion. The
// C API drives an offscreen target on a core worker only, so this
// attaches it as `mln_map_attach_target()` does past that check.
//
// The host is leaked, in `support.process_allocator()`. What the session keeps
// comes from there too.
@(private = "file")
attach_caller_driven :: proc(map_: mln_map, loc := #caller_location) -> ^Host {
	context.allocator = support.process_allocator()
	host := new(Host)
	options := tests_attach_options()
	options.driver = .CALLER_GRAPHICS_THREAD
	options.driver_work_wake = {
		callback  = count,
		user_data = host,
	}
	attach_offscreen_past_the_check(map_, &options, host, loc = loc)
	return host
}

@(test)
render_session__tests__driver_tests__a_caller_driven_target_runs_on_the_thread_that_services_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	host := attach_caller_driven(map_)
	attaching, attaching_status := snapshot(map_)
	testing.expect_value(t, attaching_status, mln_status.OK)
	testing.expect_value(t, attaching.state, mln_render_state.ATTACHING)
	host_wait_until(host, proc(told: ^Told, wakes: int) -> bool {return told.wakes > wakes}, 0)
	testing.expect_value(t, host_wakes(host), 1)
	host_service_until_attached(host, map_)
	attached, attached_status := snapshot(map_)
	testing.expect_value(t, attached_status, mln_status.OK)
	testing.expect_value(t, attached.state, mln_render_state.ATTACHED)
	capabilities_ := sized(mln_render_capabilities)
	_export_mln_map_get_render_capabilities(map_, &capabilities_, nil)
	testing.expect_value(t, capabilities_.driver, mln_render_driver_kind.CALLER_GRAPHICS_THREAD)

	testing.expect_value(t, demand(map_, {.FORCE}, 1), mln_status.OK)
	testing.expect_value(t, driver_tests_service(map_), mln_status.OK)
	testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED)

	// Another thread can't take the work over, before or after a release.
	status_, text := service_elsewhere(map_)
	testing.expect_value(t, status_, mln_status.WRONG_THREAD)
	testing.expect(t, strings.contains(text, "first serviced"), text)

	// The release detaches the target at its next service, which still
	// takes the released map handle, until the release completes.
	released := waiter_make()
	status_ = _export_mln_map_release(map_, &released.descriptor, nil)
	if !testing.expect_value(t, status_, mln_status.OK) {
		return
	}
	status_, _ = service_elsewhere(map_)
	testing.expect_value(t, status_, mln_status.WRONG_THREAD)
	if !testing.expect_value(t, driver_tests_service(map_), mln_status.OK) {
		return
	}
	testing.expect_value(t, waiter_status(released), mln_status.OK)
	testing.expect_value(t, driver_tests_service(map_), mln_status.INVALID_STATE)
	status_, _ = service_elsewhere(map_)
	testing.expect_value(t, status_, mln_status.INVALID_STATE)
	release(runtime_)
}

@(test)
render_session__tests__driver_tests__a_detached_caller_driven_target_has_no_work_until_the_map_is_released :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	host := attach_caller_driven(map_)
	host_service_until_attached(host, map_)

	// The detach runs at the next service, and the services after find
	// nothing to do.
	detached := waiter_make()
	status_ := _export_mln_map_detach_target(map_, &detached.descriptor, nil)
	if !testing.expect_value(t, status_, mln_status.OK) {
		return
	}
	if !testing.expect_value(t, driver_tests_service(map_), mln_status.OK) {
		return
	}
	testing.expect_value(t, waiter_status(detached), mln_status.OK)
	testing.expect_value(t, driver_tests_service(map_), mln_status.OK)
	testing.expect_value(t, driver_tests_service(map_), mln_status.OK)
	tests_dispose(map_)
	testing.expect_value(t, driver_tests_service(map_), mln_status.INVALID_STATE)
	release(runtime_)
}

@(test)
render_session__tests__driver_tests__a_caller_driven_target_ended_before_its_first_service_reports_ended_state :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	attach_caller_driven(map_)
	detached := waiter_make()
	status_ := _export_mln_map_detach_target(map_, &detached.descriptor, nil)
	if !expect_completes(t, status_, detached) {
		return
	}
	testing.expect_value(t, driver_tests_service(map_), mln_status.OK)

	attach_caller_driven(map_)
	abandoned := sized(mln_render_abandon_result)
	status_ = _export_mln_map_abandon_target(map_, false, &abandoned, nil)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect_value(t, driver_tests_service(map_), mln_status.TARGET_LOST)

	release_map(map_)
	release(runtime_)
}

@(test)
render_session__tests__driver_tests__an_abandon_reports_the_graphics_objects_that_a_caller_driven_target_keeps :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	host := attach_caller_driven(map_)
	host_service_until_attached(host, map_)
	testing.expect_value(t, demand(map_, {.FORCE}, 1), mln_status.OK)
	testing.expect_value(t, driver_tests_service(map_), mln_status.OK)
	wait_for_result(map_)

	// Off the servicing thread, the target keeps its renderer and its
	// target until the process exits.
	Abandon :: struct {
		map_:   mln_map,
		status: mln_status,
		result: mln_render_abandon_result,
	}
	abandoned := Abandon {
		map_   = map_,
		result = sized(mln_render_abandon_result),
	}
	other := thread.create_and_start_with_poly_data(&abandoned, proc(abandoned: ^Abandon) {
			abandoned.status = _export_mln_map_abandon_target(abandoned.map_, false, &abandoned.result, nil)
		}, init_context = context)
	thread.join(other)
	thread.destroy(other)
	testing.expect_value(t, abandoned.status, mln_status.OK)
	testing.expect_value(t, abandoned.result.disposition, mln_render_abandon_disposition.QUARANTINED)
	testing.expect_value(t, abandoned.result.quarantined_resource_count, 2)
	// The next service lets go of the target, and each reports the lost
	// target until the map is released or re-attached.
	testing.expect_value(t, driver_tests_service(map_), mln_status.TARGET_LOST)
	testing.expect_value(t, driver_tests_service(map_), mln_status.TARGET_LOST)
	tests_dispose(map_)
	release(runtime_)
}

// A host's thread that ends with driver work it didn't finish lets go of the
// attachment's wake and leaks the work.
@(test)
port__render_session__a_host_thread_that_ends_lets_go_of_its_driver_works_wake :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.HAS_METAL, "the Metal backend") {
		return
	}
	context.allocator = support.process_allocator()
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	host := new(Host)
	wakes := queue_()
	options := tests_attach_options()
	options.driver = .CALLER_GRAPHICS_THREAD
	options.driver_work_wake = {
		callback  = count,
		user_data = host,
		queue     = wakes,
	}
	attach_offscreen_past_the_check(map_, &options, host)

	object, object_err := map_resolve(map_)
	fmt.assertf(object_err == nil, "the handle names no map")
	held: ^Wake
	if sync.guard(&object.wakes_mutex) {
		target_wakes, attached := &object.wakes.?
		fmt.assertf(attached, "the map has no target")
		weak, queued := target_wakes.driver_work_wake.wake.?
		fmt.assertf(queued, "the wake names no queue")
		held = support.weak_upgrade(weak)
	}
	support.arc_release(object)
	fmt.assertf(held != nil, "the session let go of its wake")
	before := sync.atomic_load_explicit(&held.weak, .Acquire)

	Servicing :: struct {
		map_:   mln_map,
		wake:   ^Wake, // Borrowed: valid until the thread is joined.
		status: mln_status,
		during: int,
	}
	servicing := Servicing {
		map_ = map_,
		wake = held,
	}
	// Not `core:thread`'s, which could free what a host's thread doesn't.
	other, created := platform.thread_start(1024 * 1024, proc "c" (arg: rawptr) -> rawptr {
			servicing := (^Servicing)(arg)
			context = library_context()
			servicing.status = driver_tests_service(servicing.map_)
			servicing.during = int(sync.atomic_load_explicit(&servicing.wake.weak, .Acquire))
			return nil
		}, &servicing)
	fmt.assertf(created == platform.NO_ERROR, "thread_start(): %v", created)
	testing.expect_value(t, platform.thread_join(other), platform.NO_ERROR)
	testing.expect_value(t, servicing.status, mln_status.OK)
	testing.expect_value(t, servicing.during, int(before) + 1)
	testing.expect_value(t, sync.atomic_load_explicit(&held.weak, .Acquire), before)
	support.arc_release(held)

	// The work was the thread's to finish: only an abandon ends the target now.
	testing.expect_value(t, driver_tests_service(map_), mln_status.WRONG_THREAD)
	abandoned := sized(mln_render_abandon_result)
	status_ := _export_mln_map_abandon_target(map_, false, &abandoned, nil)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect_value(t, abandoned.disposition, mln_render_abandon_disposition.QUARANTINED)
	tests_dispose(map_)
	release(runtime_)
	tests_dispose(wakes)
}

@(test)
render_session__tests__driver_tests__an_offscreen_target_refuses_the_callers_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	target_ := offscreen_target(16, 16)
	options := tests_attach_options()
	options.driver = .CALLER_GRAPHICS_THREAD
	attached := waiter_make()
	status_ := _export_mln_map_attach_target(map_, &target_, 0, &options, &attached.descriptor, nil)
	if !testing.expect_value(t, status_, mln_status.UNSUPPORTED) {
		return
	}
	waiter_unused(attached)
	release_map(map_)
	release(runtime_)
}

@(test)
render_session__tests__driver_tests__releasing_a_map_retires_its_wakes_before_the_release_callback_runs :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	Observer :: struct {
		released_wakes: int, // atomic
		observed:       support.Sender(int), // Owned.
	}

	wake_nop :: proc "c" (_: rawptr) {}
	release_wake :: proc "c" (user_data: rawptr) {
		// The observer lives until after the completion.
		sync.atomic_add_explicit(&(^Observer)(user_data).released_wakes, 1, .Seq_Cst)
	}
	on_release :: proc "c" (user_data: rawptr, result: ^mln_completion_result) {
		context = library_context()
		// The observer lives until after the completion.
		observer := (^Observer)(user_data)
		fmt.assertf(result.status == .OK, "the release: %v", result.status)
		released := sync.atomic_load_explicit(&observer.released_wakes, .Seq_Cst)
		fmt.assertf(support.sender_send(observer.observed, released), "the test is gone")
	}

	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	observer: Observer
	observed: support.Receiver(int)
	observer.observed, observed = support.channel_make(int, nil, support.process_allocator())
	// The runtime's thread may still be in the callback's send, which borrows
	// the sender: it goes after the runtime.
	defer support.sender_destroy(&observer.observed)
	defer support.receiver_destroy(&observed)
	wake := mln_wake {
		callback          = wake_nop,
		user_data         = &observer,
		release_user_data = release_wake,
		queue             = 0,
	}
	opts := tests_attach_options()
	opts.frame_wake = wake
	opts.redraw_wake = wake
	opts.driver_work_wake = wake
	target_ := offscreen_target(16, 16)
	attached := waiter_make()
	status_ := _export_mln_map_attach_target(map_, &target_, 0, &opts, &attached.descriptor, nil)
	if !expect_completes(t, status_, attached) {
		return
	}

	completion := mln_completion {
		size              = size_of(mln_completion),
		callback          = on_release,
		user_data         = &observer,
		release_user_data = nil,
		queue             = 0,
	}
	status_ = _export_mln_map_release(map_, &completion, nil)
	if !testing.expect_value(t, status_, mln_status.OK) {
		return
	}
	released, ok := support.receiver_recv(observed)
	testing.expect(t, ok)
	testing.expectf(
		t,
		released == 3,
		"all three wakes must release before the release callback runs: %d did",
		released,
	)
	release(runtime_)
}

@(test)
render_session__tests__driver_tests__releasing_a_caller_driven_map_retires_its_wakes_before_the_release_callback_runs :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	Observer :: struct {
		host:           Host,
		released_wakes: int, // atomic
		observed:       support.Sender(int), // Owned.
	}

	wake_nop :: proc "c" (_: rawptr) {}
	wake_driver :: proc "c" (user_data: rawptr) {
		context = library_context()
		// The observer is leaked below.
		observer := (^Observer)(user_data)
		host_tell(&observer.host, proc(told: ^Told) {told.wakes += 1})
	}
	release_wake :: proc "c" (user_data: rawptr) {
		sync.atomic_add_explicit(&(^Observer)(user_data).released_wakes, 1, .Seq_Cst)
	}
	on_release :: proc "c" (user_data: rawptr, result: ^mln_completion_result) {
		context = library_context()
		observer := (^Observer)(user_data)
		fmt.assertf(result.status == .OK, "the release: %v", result.status)
		released := sync.atomic_load_explicit(&observer.released_wakes, .Seq_Cst)
		fmt.assertf(support.sender_send(observer.observed, released), "the test is gone")
	}

	runtime_ := create()
	map_options_ := tests_options(1.0)
	map_ := create_map(runtime_, &map_options_)
	// Leaked, in the process allocator.
	observer := new(Observer)
	observed: support.Receiver(int)
	observer.observed, observed = support.channel_make(int)
	defer support.receiver_destroy(&observed)
	wake := mln_wake {
		callback          = wake_nop,
		user_data         = observer,
		release_user_data = release_wake,
		queue             = 0,
	}
	driver_wake := wake
	driver_wake.callback = wake_driver
	opts := tests_attach_options()
	opts.driver = .CALLER_GRAPHICS_THREAD
	opts.frame_wake = wake
	opts.redraw_wake = wake
	opts.driver_work_wake = driver_wake
	attach_offscreen_past_the_check(map_, &opts, &observer.host)
	host_service_until_attached(&observer.host, map_)

	completion := mln_completion {
		size              = size_of(mln_completion),
		callback          = on_release,
		user_data         = observer,
		release_user_data = nil,
		queue             = 0,
	}
	status_ := _export_mln_map_release(map_, &completion, nil)
	if !testing.expect_value(t, status_, mln_status.OK) {
		return
	}
	if !testing.expect_value(t, driver_tests_service(map_), mln_status.OK) {
		return
	}
	released, ok := support.receiver_recv(observed)
	testing.expect(t, ok)
	testing.expectf(
		t,
		released == 3,
		"all three wakes must release before the release callback runs: %d did",
		released,
	)
	release(runtime_)
}

@(test)
render_session__tests__driver_tests__non_binary_scale_factor_preserves_f64_precision_across_snapshots_and_frames :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) {
		return
	}
	scale := 1.1
	testing.expect(t, scale != f64(f32(scale)))

	runtime_ := create()
	map_options_ := tests_options(scale)
	map_ := create_map(runtime_, &map_options_)

	map_snap := sized(mln_map_snapshot)
	testing.expect_value(t, _export_mln_map_get_snapshot(map_, &map_snap, nil), mln_status.OK)
	testing.expect_value(t, map_snap.view.extent.scale_factor, scale)

	// Attach an exported ring when the default GPU supports one (covers
	// `mln_acquired_frame_get_info` too), falling back to offscreen.
	device_options := sized(mln_gpu_device_options)
	device := mln_gpu_device(0)
	exported := false
	export_kinds_ := mln_gpu_export_kind_flags{}
	if _export_mln_gpu_device_create(&device_options, &device, nil) == .OK {
		caps := sized(mln_gpu_device_capabilities)
		if _export_mln_gpu_device_get_capabilities(device, &caps, nil) == .OK && caps.export_kinds != {} {
			exported = true
			export_kinds_ = caps.export_kinds
		} else {
			tests_dispose(device)
			device = 0
		}
	}
	// `DRM_FORMAT_ABGR8888`.
	fourcc := u32('A') | u32('B') << 8 | u32('2') << 16 | u32('4') << 24
	dma_buf_formats := [1]mln_dma_buf_format{{fourcc = fourcc, modifier = 0}}
	target_: mln_render_target
	if exported {
		target_ = sized(mln_render_target)
		target_.kind = .EXPORTED_RING
		target_.data.exported_ring = {
			logical_size = {width = 16, height = 16},
			texture_count = 2,
			export_kinds = export_kinds_,
			dma_buf_formats = &dma_buf_formats[0],
			dma_buf_format_count = len(dma_buf_formats),
			android_hardware_buffer_usage = 0,
		}
	} else {
		target_ = offscreen_target(16, 16)
	}
	attached := waiter_make()
	attach_opts := tests_attach_options()
	status_ := _export_mln_map_attach_target(map_, &target_, device, &attach_opts, &attached.descriptor, nil)
	if device != 0 {
		tests_dispose(device)
	}
	if !expect_completes(t, status_, attached) {
		return
	}

	render_snap, render_snap_status := snapshot(map_)
	testing.expect_value(t, render_snap_status, mln_status.OK)
	testing.expect_value(t, render_snap.extent.scale_factor, scale)

	if !testing.expect_value(t, demand(map_, {.FORCE}, 1), mln_status.OK) {
		return
	}
	result := wait_for_result(map_)
	testing.expect_value(t, result.disposition, mln_render_result.RENDERED)
	testing.expect_value(t, result.view.extent.scale_factor, scale)

	if exported {
		frame := mln_acquired_frame(NULL)
		testing.expect_value(t, _export_mln_map_acquire_frame(map_, &frame, nil), mln_status.OK)
		if !testing.expect(t, frame != NULL) {
			return
		}
		info := sized(mln_acquired_frame_info)
		testing.expect_value(t, _export_mln_acquired_frame_get_info(frame, &info, nil), mln_status.OK)
		testing.expect_value(t, info.scale_factor, scale)
		frame_res := sized(mln_render_frame_result)
		testing.expect_value(t, _export_mln_acquired_frame_get_result(frame, &frame_res, nil), mln_status.OK)
		testing.expect_value(t, frame_res.view.extent.scale_factor, scale)
		tests_dispose(frame)
	}
	release_map(map_)
	release(runtime_)
}
