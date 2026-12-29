#+build darwin
#+test
#+private file
package mln_ffi_c

@(require) import "core:fmt" // feature: metal
@(require) import "core:strings" // feature: metal
@(require) import "core:sync" // feature: metal
@(require) import "core:testing" // feature: metal
@(require) import mln_mtl "mln:backends/metal" // feature: metal
@(require) import mln_engine "mln:engine" // feature: metal
@(require) import mln_gfx "mln:gfx" // feature: metal
@(require) import "mln:support" // feature: metal
@(require) import "mln:support/testkit" // feature: metal
@(require) import MTL "vendor:darwin/Metal" // feature: metal

// The helpers here take no `t`, as the package's shared ones: a failed assert
// ends the test with its message. A test returns at the first failed command,
// whose release it would otherwise wait for.

// Outside the `when`, as it shadows plugin_host_resources.odin's proc of this
// name (`-vet-when-shadowing`).
create_texture :: proc(device: mln_gpu_device, width, height: u32, loc := #caller_location) -> mln_gpu_texture {
	tex: mln_gpu_texture = NULL
	status_ := _export_mln_gpu_texture_create(device, width, height, nil, &tex, nil)
	fmt.assertf(status_ == .OK, "mln_gpu_texture_create returned %v", status_, loc = loc)
	return tex
}

when BACKEND_METAL {
	NO_SYNC :: mln_gpu_sync {
		size   = 0,
		kind   = .CPU_COMPLETE,
		handle = 0,
		value  = 0,
	}
}

when BACKEND_METAL && FEATURE_LAYER_RASTER {
	NO_RELEASE :: mln_gpu_image_release {
		callback          = nil,
		user_data         = nil,
		release_user_data = nil,
		queue             = NULL,
	}
}

when BACKEND_METAL {
	// Tracks `on_release` callback (`<tag>c`) and `release_user_data` (`<tag>r`)
	// invocations with a condvar so tests wait deterministically on events.
	//
	// Its memory, and that of its registrations, is the process allocator's, as
	// the library may release them once the test has its result.
	Release_Tracker :: struct {
		using arc:    support.Arc,
		events_mutex: sync.Mutex,
		events:       strings.Builder, // Owned. guarded by events_mutex
		changed:      sync.Cond,
	}

	// The user data of a registration.
	Release_Tracker_Entry :: struct {
		tracker: ^Release_Tracker, // Strong.
		tag:     rune,
	}

	// A strong reference; let go of it with `support.arc_release`.
	release_tracker_create :: proc() -> ^Release_Tracker {
		allocator := support.process_allocator()
		return support.arc_create(
			Release_Tracker{events = strings.builder_make(allocator)},
			release_tracker_destroy,
			allocator,
		)
	}

	release_tracker_destroy :: proc(self: ^Release_Tracker) {
		strings.builder_destroy(&self.events)
	}

	// The registration takes a reference of its own to the tracker.
	release_tracker_registration :: proc(self: ^Release_Tracker, tag: rune) -> mln_gpu_image_release {
		entry := new_clone(Release_Tracker_Entry{support.arc_clone(self), tag}, support.process_allocator())
		return mln_gpu_image_release {
			callback = release_tracker_on_callback,
			user_data = entry,
			release_user_data = release_tracker_on_release_data,
			queue = NULL,
		}
	}

	release_tracker_on_callback :: proc "c" (user_data: rawptr) {
		context = library_context()
		// `user_data` is the boxed `Release_Tracker_Entry` kept alive until
		// `release_tracker_on_release_data`.
		entry := (^Release_Tracker_Entry)(user_data)
		tracker, tag := entry.tracker, entry.tag
		sync.guard(&tracker.events_mutex)
		strings.write_rune(&tracker.events, tag)
		strings.write_rune(&tracker.events, 'c')
		sync.cond_broadcast(&tracker.changed)
	}

	release_tracker_on_release_data :: proc "c" (user_data: rawptr) {
		context = library_context()
		// This runs once after the last callback.
		entry := (^Release_Tracker_Entry)(user_data)
		tracker, tag := entry.tracker, entry.tag
		free(entry, support.process_allocator())
		defer support.arc_release(tracker)
		sync.guard(&tracker.events_mutex)
		strings.write_rune(&tracker.events, tag)
		strings.write_rune(&tracker.events, 'r')
		sync.cond_broadcast(&tracker.changed)
	}

	// The events so far, in temp memory.
	release_tracker_snapshot :: proc(self: ^Release_Tracker) -> string {
		sync.guard(&self.events_mutex)
		return strings.clone(strings.to_string(self.events), context.temp_allocator)
	}

	release_tracker_wait_for :: proc(self: ^Release_Tracker, expected: string) {
		sync.guard(&self.events_mutex)
		for strings.to_string(self.events) != expected {
			sync.cond_wait(&self.changed, &self.events_mutex)
		}
	}

	// The events so far, in temp memory, which it empties the tracker of.
	release_tracker_take :: proc(self: ^Release_Tracker) -> string {
		sync.guard(&self.events_mutex)
		defer strings.builder_reset(&self.events)
		return strings.clone(strings.to_string(self.events), context.temp_allocator)
	}

	region :: proc(
		kind: mln_dynamic_image_target_kind,
		id: string,
		x, width, height: u32,
	) -> mln_dynamic_image_region {
		return mln_dynamic_image_region{kind = kind, id = view(id), x = x, y = 0, width = width, height = height}
	}

	create_device :: proc(backend: mln_render_backend) -> (device: mln_gpu_device, ok: bool) {
		opts := sized(mln_gpu_device_options)
		opts.fields = {.BACKEND}
		opts.backend = backend
		device = NULL
		status_ := _export_mln_gpu_device_create(&opts, &device, nil)
		return device, status_ == .OK
	}

	// `err` is `.OK` on success.
	texture_info :: proc(
		tex: mln_gpu_texture,
		kind: mln_gpu_texture_kind,
	) -> (
		info: mln_gpu_texture_info,
		err: mln_status,
	) {
		info = sized(mln_gpu_texture_info)
		err = _export_mln_gpu_texture_get_info(tex, kind, &info, nil)
		return info, err
	}

	texture_frame :: proc(texture: mln_gpu_texture, on_release: mln_gpu_image_release) -> mln_gpu_image_frame {
		return mln_gpu_image_frame {
			size = size_of(mln_gpu_image_frame),
			kind = .TEXTURE,
			data = mln_gpu_image_frame_data{texture = mln_gpu_texture_image_frame{texture = texture}},
			ready_sync = NO_SYNC,
			on_release = on_release,
		}
	}

	// Native handles in `frame` stay alive for the call.
	publish_frame :: proc(
		map_: mln_map,
		frame: ^mln_gpu_image_frame,
		regions: []mln_dynamic_image_region,
	) -> mln_status {
		published := waiter_make()
		status_ := _export_mln_map_update_dynamic_images(
			map_,
			frame,
			raw_data(regions),
			uint(len(regions)),
			&published.descriptor,
			nil,
		)
		if status_ != .OK {
			waiter_unused(published)
			return status_
		}
		return waiter_status(published)
	}

	map_with_images_and_source :: proc(runtime_: mln_runtime_, side: u32, loc := #caller_location) -> mln_map {
		options_ := tests_options(1.0)
		map_ := create_map(runtime_, &options_)
		styled := waiter_make()
		style := style_text(
			`{
                "version": 8,
                "sources": {
                    "overlay": {
                        "type": "image",
                        "coordinates": [[-180, 85], [180, 85], [180, -85], [-180, -85]]
                    }
                },
                "layers": [
                    {"id": "overlay", "type": "raster", "source": "overlay", "paint": {"raster-fade-duration": 0}}
                ]
            }`,
		)
		_export_mln_map_set_style(map_, &style, &styled.descriptor, nil)
		styled_status := waiter_status(styled)
		fmt.assertf(styled_status == .OK, "mln_map_set_style completed with %v", styled_status, loc = loc)
		for id in ([2]string{"left", "right"}) {
			registered := waiter_make()
			_export_mln_map_set_dynamic_style_image(map_, view(id), side, side, nil, &registered.descriptor, nil)
			registered_status := waiter_status(registered)
			fmt.assertf(
				registered_status == .OK,
				"mln_map_set_dynamic_style_image completed with %v",
				registered_status,
				loc = loc,
			)
		}
		return map_
	}

	attach_offscreen :: proc(map_: mln_map, device: mln_gpu_device, width, height: u32, loc := #caller_location) {
		target := offscreen_target(width, height)
		attached := waiter_make()
		attach := tests_attach_options()
		status_ := _export_mln_map_attach_target(map_, &target, device, &attach, &attached.descriptor, nil)
		attached_status := waiter_status(attached)
		fmt.assertf(
			status_ == .OK && attached_status == .OK,
			"mln_map_attach_target returned %v and completed with %v",
			status_,
			attached_status,
			loc = loc,
		)
	}

	SIDE :: u32(2)

	// A host's texture and the frame that names it. Free it with
	// `sheet_destroy`.
	Sheet :: struct {
		_image: mln_mtl.Metal_Image, // Owned.
		frame:  mln_gpu_image_frame,
	}

	// The library retained the image if it published it.
	sheet_destroy :: proc(self: ^Sheet) {
		mln_mtl.metal_image_destroy(&self._image)
		self^ = {}
	}

	sheet :: proc(device: ^MTL.Device, on_release: mln_gpu_image_release, loc := #caller_location) -> Sheet {
		image, err := mln_mtl.metal_image_allocate(device, {2 * SIDE, SIDE})
		fmt.assertf(err == nil, "Metal allocates the image", loc = loc)
		frame := mln_gpu_image_frame {
			size = size_of(mln_gpu_image_frame),
			kind = .METAL,
			data = mln_gpu_image_frame_data{metal = mln_metal_image_frame{texture = image.texture}},
			ready_sync = NO_SYNC,
			on_release = on_release,
		}
		return Sheet{_image = image, frame = frame}
	}

	create_io_surface_texture :: proc(
		device: mln_gpu_device,
		width, height: u32,
		loc := #caller_location,
	) -> mln_gpu_texture {
		opts := sized(mln_gpu_texture_options)
		opts.fields = {.EXPORT}
		opts.export_mode = mln_gpu_texture_export {
			kind = .IO_SURFACE,
			data = {},
		}
		tex: mln_gpu_texture = NULL
		status_ := _export_mln_gpu_texture_create(device, width, height, &opts, &tex, nil)
		fmt.assertf(status_ == .OK, "mln_gpu_texture_create returned %v", status_, loc = loc)
		return tex
	}

	@(test)
	dynamic_images__tests__metal_images__a_texture_is_released_once_each_of_its_images_has_a_newer_frame :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		support.autorelease_scope()
		device := MTL.CreateSystemDefaultDevice()
		defer device->release()
		runtime_ := create()
		map_ := map_with_images_and_source(runtime_, SIDE)
		tracker := release_tracker_create()
		defer support.arc_release(tracker)
		first := sheet(device, release_tracker_registration(tracker, '1'))
		defer sheet_destroy(&first)
		second := sheet(device, release_tracker_registration(tracker, '2'))
		defer sheet_destroy(&second)
		third := sheet(device, release_tracker_registration(tracker, '3'))
		defer sheet_destroy(&third)

		left := region(.STYLE_IMAGE, "left", 0, SIDE, SIDE)
		right := region(.STYLE_IMAGE, "right", SIDE, SIDE, SIDE)
		if !testing.expect_value(t, publish_frame(map_, &first.frame, {left, right}), mln_status.OK) do return
		if !testing.expect_value(t, publish_frame(map_, &second.frame, {left}), mln_status.OK) do return
		testing.expect_value(t, release_tracker_snapshot(tracker), "")
		if !testing.expect_value(t, publish_frame(map_, &third.frame, {right}), mln_status.OK) do return
		release_tracker_wait_for(tracker, "1c1r")
		testing.expect_value(t, release_tracker_take(tracker), "1c1r")

		release_map(map_)
		release(runtime_)
		sync.guard(&tracker.events_mutex)
		for strings.builder_len(tracker.events) < 8 {
			sync.cond_wait(&tracker.changed, &tracker.events_mutex)
		}
		events := strings.to_string(tracker.events)
		testing.expect(
			t,
			strings.contains(events, "2c") &&
			strings.contains(events, "2r") &&
			strings.contains(events, "3c") &&
			strings.contains(events, "3r"),
		)
	}

	@(test)
	dynamic_images__tests__metal_images__a_rejected_frame_publishes_none_of_its_regions_and_releases_its_texture :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		support.autorelease_scope()
		device := MTL.CreateSystemDefaultDevice()
		defer device->release()
		runtime_ := create()
		map_ := map_with_images_and_source(runtime_, SIDE)
		tracker := release_tracker_create()
		defer support.arc_release(tracker)

		first := sheet(device, release_tracker_registration(tracker, 'f'))
		defer sheet_destroy(&first)
		left := region(.STYLE_IMAGE, "left", 0, SIDE, SIDE)
		past := region(.STYLE_IMAGE, "right", SIDE + 1, SIDE, SIDE)
		dup := region(.STYLE_IMAGE, "left", SIDE, SIDE, SIDE)
		// Synchronous validation failures do not consume `on_release`.
		testing.expect_value(t, publish_frame(map_, &first.frame, {}), mln_status.INVALID_ARGUMENT)
		testing.expect_value(t, publish_frame(map_, &first.frame, {left, past}), mln_status.INVALID_ARGUMENT)
		testing.expect_value(t, publish_frame(NULL, &first.frame, {left}), mln_status.INVALID_ARGUMENT)
		testing.expect_value(t, release_tracker_snapshot(tracker), "")

		if !testing.expect_value(t, publish_frame(map_, &first.frame, {left}), mln_status.OK) do return
		// Asynchronous rejections release the rejected frame while keeping `first` live.
		dup_frame := sheet(device, release_tracker_registration(tracker, 'd'))
		defer sheet_destroy(&dup_frame)
		dup_status := publish_frame(map_, &dup_frame.frame, {left, dup})
		if !testing.expect_value(t, dup_status, mln_status.INVALID_ARGUMENT) do return
		release_tracker_wait_for(tracker, "dcdr")
		testing.expect_value(t, release_tracker_take(tracker), "dcdr")

		next := sheet(device, release_tracker_registration(tracker, 'n'))
		defer sheet_destroy(&next)
		missing := region(.STYLE_IMAGE, "missing", SIDE, SIDE, SIDE)
		next_status := publish_frame(map_, &next.frame, {left, missing})
		if !testing.expect_value(t, next_status, mln_status.NOT_FOUND) do return
		release_tracker_wait_for(tracker, "ncnr")
		testing.expect_value(t, release_tracker_take(tracker), "ncnr")

		release_map(map_)
		release(runtime_)
		release_tracker_wait_for(tracker, "fcfr")
	}

	@(test)
	dynamic_images__tests__metal_images__gpu_texture_create_and_publish_to_style_image_and_image_source :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		device, device_ok := create_device(.METAL)
		if !testing.expect(t, device_ok, "Metal device") do return
		tex := create_texture(device, 2 * SIDE, SIDE)
		mtl_info, mtl_err := texture_info(tex, .METAL)
		if !testing.expect_value(t, mtl_err, mln_status.OK) do return
		// `kind == METAL`.
		testing.expect(t, mtl_info.data.metal.texture != nil)
		_, unsupported_err := texture_info(tex, .IO_SURFACE)
		testing.expect_value(t, unsupported_err, mln_status.UNSUPPORTED)

		io_tex := create_io_surface_texture(device, 2 * SIDE, SIDE)
		io_info, io_err := texture_info(io_tex, .IO_SURFACE)
		if !testing.expect_value(t, io_err, mln_status.OK) do return
		// `kind == IO_SURFACE`.
		testing.expect(t, io_info.data.io_surface.surface != nil)

		// Publish to both a style image and an image source, then dispose of the handles early.
		runtime_ := create()
		map_ := map_with_images_and_source(runtime_, SIDE)
		tracker := release_tracker_create()
		defer support.arc_release(tracker)
		frame := texture_frame(tex, release_tracker_registration(tracker, 't'))
		regions := [2]mln_dynamic_image_region {
			region(.STYLE_IMAGE, "left", 0, SIDE, SIDE),
			region(.IMAGE_SOURCE, "overlay", SIDE, SIDE, SIDE),
		}
		if !testing.expect_value(t, publish_frame(map_, &frame, regions[:]), mln_status.OK) do return
		tests_dispose(tex)
		tests_dispose(io_tex)
		tests_dispose(device)
		testing.expect_value(t, release_tracker_snapshot(tracker), "")

		release_map(map_)
		release(runtime_)
		release_tracker_wait_for(tracker, "tctr")
	}

	@(test)
	dynamic_images__tests__metal_images__target_detach_and_abandon_release_gpu_frames_and_allow_reattach :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		support.autorelease_scope()
		mtl_dev := MTL.CreateSystemDefaultDevice()
		defer mtl_dev->release()
		runtime_ := create()
		map_ := map_with_images_and_source(runtime_, SIDE)
		tracker := release_tracker_create()
		defer support.arc_release(tracker)
		left := region(.STYLE_IMAGE, "left", 0, SIDE, SIDE)

		attach_and_render :: proc(
			t: ^testing.T,
			map_: mln_map,
			mtl_dev: ^MTL.Device,
			tracker: ^Release_Tracker,
			left: mln_dynamic_image_region,
			tag: rune,
			token: u64,
		) -> (
			frame: Sheet,
			ok: bool,
		) {
			attach_offscreen(map_, NULL, 16, 16)
			frame = sheet(mtl_dev, release_tracker_registration(tracker, tag))
			testing.expect_value(t, publish_frame(map_, &frame.frame, {left}), mln_status.OK) or_return
			testing.expect_value(t, demand(map_, {.FORCE}, token), mln_status.OK) or_return
			testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED) or_return
			return frame, true
		}

		// 1. Detach clears published GPU frames while the map stays alive.
		_first, first_ok := attach_and_render(t, map_, mtl_dev, tracker, left, 'd', 1)
		defer sheet_destroy(&_first)
		if !first_ok do return
		testing.expect_value(t, release_tracker_snapshot(tracker), "")
		detach_target(map_)
		release_tracker_wait_for(tracker, "dcdr")
		testing.expect_value(t, release_tracker_take(tracker), "dcdr")

		// 2. Reattach, publish again, and abandon: also releases GPU frames cleanly.
		_second, second_ok := attach_and_render(t, map_, mtl_dev, tracker, left, 'a', 2)
		defer sheet_destroy(&_second)
		if !second_ok do return
		abandoned := sized(mln_render_abandon_result)
		abandon_status := _export_mln_map_abandon_target(map_, false, &abandoned, nil)
		if !testing.expect_value(t, abandon_status, mln_status.OK) do return
		release_tracker_wait_for(tracker, "acar")
		testing.expect_value(t, release_tracker_take(tracker), "acar")

		// 3. Reattaching after abandon still accepts fresh GPU frames.
		_third, third_ok := attach_and_render(t, map_, mtl_dev, tracker, left, 'r', 3)
		defer sheet_destroy(&_third)
		if !third_ok do return
		detach_target(map_)
		release_tracker_wait_for(tracker, "rcrr")
		release_map(map_)
		release(runtime_)
	}

	// How a release registration ends in each case, and what the module checks
	// before it publishes.

	// A frame that fails its checks drops its `Pending_Release`: the callback
	// doesn't run, and the user data stays the caller's to free.
	@(test)
	port__dynamic_images__a_release_never_accepted_leaves_its_user_data_with_the_caller :: proc(t: ^testing.T) {
		testkit.begin(t)
		tracker := release_tracker_create()
		defer support.arc_release(tracker)
		on_release := release_tracker_registration(tracker, 'u')
		value, err := pending_release_make(&on_release)
		testing.expect(t, err == nil)
		pending, ok := value.?
		if !testing.expect(t, ok, "a release with a callback is pending") do return
		pending_release_destroy(&pending)
		testing.expect_value(t, release_tracker_snapshot(tracker), "")
		on_release.release_user_data(on_release.user_data)
		testing.expect_value(t, release_tracker_snapshot(tracker), "ur")
	}

	// Each image of a frame shares its source: the host's callback runs once,
	// when the last of them drops, and its user data goes after that call.
	@(test)
	port__dynamic_images__an_accepted_release_runs_once_when_the_last_image_drops :: proc(t: ^testing.T) {
		testkit.begin(t)
		tracker := release_tracker_create()
		defer support.arc_release(tracker)
		on_release := release_tracker_registration(tracker, 'i')
		value, err := pending_release_make(&on_release)
		testing.expect(t, err == nil)
		pending, ok := value.?
		if !testing.expect(t, ok, "a release with a callback is pending") do return
		image := mln_gfx.gpu_image_with_owner(mln_gfx.gpu_image_create(u32(0)), pending_release_accept(pending))
		shared := support.arc_clone(image)
		support.arc_release(image)
		testing.expect_value(t, release_tracker_snapshot(tracker), "")
		support.arc_release(shared)
		testing.expect_value(t, release_tracker_snapshot(tracker), "icir")
	}

	// An image with an accepted release that the queue delivers, with user data
	// of `log_pointer`'s.
	queued_image :: proc(log_: ^Log, queue_handle: mln_delivery_queue, loc := #caller_location) -> ^mln_gfx.Gpu_Image {
		on_release := mln_gpu_image_release {
			callback = proc "c" (user_data: rawptr) {
				context = library_context()
				log_record(User_Data(user_data), 'c')
			},
			user_data = log_pointer(log_, 'i'),
			release_user_data = log_release,
			queue = queue_handle,
		}
		value, err := pending_release_make(&on_release)
		fmt.assertf(err == nil, "the release is invalid", loc = loc)
		pending, ok := value.?
		fmt.assertf(ok, "a release with a callback is pending", loc = loc)
		return mln_gfx.gpu_image_with_owner(mln_gfx.gpu_image_create(u32(0)), pending_release_accept(pending))
	}

	// A release that names a queue runs in its dispatch, and the user data goes
	// after it.
	@(test)
	port__dynamic_images__a_queued_release_runs_in_dispatch :: proc(t: ^testing.T) {
		testkit.begin(t)
		log_ := log_make()
		defer log_destroy(&log_)
		queue_handle := queue_()
		image := queued_image(&log_, queue_handle)
		support.arc_release(image)
		testing.expect_value(t, log_take(&log_), "")
		testing.expect_value(t, _export_mln_delivery_queue_dispatch(queue_handle, nil), mln_status.OK)
		testing.expect_value(t, log_take(&log_), "icir")
		tests_dispose(queue_handle)
	}

	// A release whose queue closed first never runs: its user data goes to the
	// queue's abandon hook.
	@(test)
	port__dynamic_images__a_release_on_a_closed_queue_abandons_its_data :: proc(t: ^testing.T) {
		testkit.begin(t)
		log_ := log_make()
		defer log_destroy(&log_)
		queue_handle, _ := queue_with_abandon(log_abandon)
		image := queued_image(&log_, queue_handle)
		tests_dispose(queue_handle)
		testing.expect_value(t, log_take(&log_), "")
		support.arc_release(image)
		testing.expect_value(t, log_take(&log_), "ia")
	}

	// What a frame of Metal's kinds does with its native handles: a missing one
	// is invalid, an event is waited for, and a fence of another backend is
	// unsupported.
	@(test)
	port__dynamic_images__a_metal_frame_waits_for_a_metal_event_only :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		for missing in ([2]mln_gpu_image_frame{{kind = .METAL}, {kind = .IO_SURFACE}}) {
			frame := missing
			_, _, err := build_gpu_image(&frame, nil)
			if testing.expect(t, err != nil) {
				testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT)
				message := "missing Metal texture" if frame.kind == .METAL else "missing IOSurface"
				testing.expect_value(t, err.message, message)
			}
		}

		support.autorelease_scope()
		device := MTL.CreateSystemDefaultDevice()
		defer device->release()
		event := device->newSharedEvent()
		defer event->release()
		host := sheet(device, {})
		defer sheet_destroy(&host)

		signal := mln_gpu_sync {
			kind   = .METAL_SHARED_EVENT,
			handle = u64(uintptr(event)),
			value  = 3,
		}
		source, size, err := build_gpu_image(&host.frame, signal)
		defer support.arc_release(source)
		if !testing.expect(t, err == nil) do return
		testing.expect_value(t, size, {2 * SIDE, SIDE})
		image, is_metal := mln_mtl.as_metal_image(source)
		if testing.expect(t, is_metal) {
			testing.expect(t, image.texture == host._image.texture)
			ready, waits := image.ready.?
			testing.expect(t, waits)
			testing.expect(t, rawptr(ready.event) == rawptr(event))
			testing.expect_value(t, ready.value, 3)
		}

		order := mln_gpu_sync {
			kind = .QUEUE_ORDER,
		}
		ordered, _, order_err := build_gpu_image(&host.frame, order)
		defer support.arc_release(ordered)
		testing.expect(t, order_err == nil)

		fence := mln_gpu_sync {
			kind   = .D3D12_FENCE,
			handle = 7,
		}
		_, _, fence_err := build_gpu_image(&host.frame, fence)
		if testing.expect(t, fence_err != nil) {
			testing.expect_value(t, error_status(fence_err), mln_status.UNSUPPORTED)
			testing.expect_value(t, fence_err.message, "ready_sync kind is not supported for this frame kind")
		}
	}

	@(test)
	port__dynamic_images__a_disabled_release_keeps_no_user_data_and_names_no_queue :: proc(t: ^testing.T) {
		testkit.begin(t)
		disabled := mln_gpu_image_release{}
		value, err := pending_release_make(&disabled)
		testing.expect(t, err == nil && value == nil)

		retaining := mln_gpu_image_release {
			release_user_data = release_tracker_on_release_data,
		}
		value, err = pending_release_make(&retaining)
		testing.expect(t, value == nil)
		if testing.expect(t, err != nil) {
			testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT)
			testing.expect_value(t, err.message, "a disabled release callback must not retain user data")
		}

		queued := mln_gpu_image_release {
			queue = 1,
		}
		value, err = pending_release_make(&queued)
		testing.expect(t, value == nil)
		if testing.expect(t, err != nil) {
			testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT)
			testing.expect_value(t, err.message, "a disabled release callback must not name a queue")
		}
	}

	// A frame of another backend, or of an unknown kind, fails before anything
	// reads its handles, which are nil here.
	@(test)
	port__dynamic_images__frames_of_other_backends_are_unsupported :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			kind:    mln_gpu_image_frame_kind,
			status:  mln_status,
			message: string,
		}
		for expected in ([?]Case{{.VULKAN, .UNSUPPORTED, "Vulkan dynamic images"}, {.D3D12, .UNSUPPORTED, "D3D12 dynamic images"}, {.OPEN_GL, .UNSUPPORTED, "OpenGL dynamic images"}, {.WEB_GL, .UNSUPPORTED, "WebGL dynamic images"}, {.WEB_GPU, .UNSUPPORTED, "WebGPU dynamic images"}, {.ANDROID_HARDWARE_BUFFER, .UNSUPPORTED, "Android hardware buffer dynamic images"}, {mln_gpu_image_frame_kind(0), .INVALID_ARGUMENT, "unknown mln_gpu_image_frame.kind"}, {mln_gpu_image_frame_kind(10), .INVALID_ARGUMENT, "unknown mln_gpu_image_frame.kind"}}) {
			frame := sized(mln_gpu_image_frame)
			frame.kind = expected.kind
			_, _, err := build_gpu_image(&frame, nil)
			if testing.expect(t, err != nil) {
				testing.expect_value(t, error_status(err), expected.status)
				testing.expect_value(t, err.message, expected.message)
			}
		}
	}

	@(test)
	port__dynamic_images__a_ready_sync_is_nothing_to_wait_for_an_object_or_an_error :: proc(t: ^testing.T) {
		testkit.begin(t)
		Case :: struct {
			sync:    mln_gpu_sync,
			waits:   bool,
			message: string,
		}
		no_handle :: "mln_gpu_image_frame.ready_sync.handle must not be 0"
		for expected in ([?]Case {
				{{kind = .CPU_COMPLETE, handle = 7}, false, ""},
				{{kind = .QUEUE_ORDER}, true, ""},
				{{kind = .METAL_SHARED_EVENT, handle = 7, value = 3}, true, ""},
				{{kind = .METAL_SHARED_EVENT}, false, no_handle},
				{{kind = .OPEN_GL_FENCE}, false, no_handle},
				{{kind = .VULKAN_TIMELINE_SEMAPHORE}, false, no_handle},
				{{kind = .D3D12_FENCE}, false, no_handle},
				// A sync file of -1 has already signaled.
				{{kind = .SYNC_FD, handle = max(u64)}, false, ""},
				{{kind = .SYNC_FD, handle = 0}, true, ""},
				{{kind = mln_gpu_sync_kind(7)}, false, "mln_gpu_image_frame.ready_sync.kind is invalid"},
			}) {
			sync_ := expected.sync
			value, err := parse_sync(&sync_)
			ready, waits := value.?
			testing.expect_value(t, waits, expected.waits)
			if waits {
				testing.expect_value(t, ready.kind, expected.sync.kind)
				testing.expect_value(t, ready.handle, expected.sync.handle)
				testing.expect_value(t, ready.value, expected.sync.value)
			}
			if expected.message == "" {
				testing.expect(t, err == nil)
			} else if testing.expect(t, err != nil) {
				testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT)
				testing.expect_value(t, err.message, expected.message)
			}
		}
	}

	// A region that fails after others frees what they had allocated, which the
	// test's allocator checks.
	@(test)
	port__dynamic_images__a_rejected_region_frees_the_ones_before_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		size := mln_gfx.Size{2 * SIDE, SIDE}
		left := region(.STYLE_IMAGE, "left", 0, SIDE, SIDE)
		unknown := region(mln_dynamic_image_target_kind(3), "right", SIDE, SIDE, SIDE)
		past := region(.STYLE_IMAGE, "right", SIDE + 1, SIDE, SIDE)
		unnamed := region(.STYLE_IMAGE, "", SIDE, SIDE, SIDE)
		for last in ([?]mln_dynamic_image_region{unknown, past, unnamed}) {
			regions := [2]mln_dynamic_image_region{left, last}
			placed, err := parse_regions(&regions[0], len(regions), size)
			testing.expect_value(t, len(placed), 0)
			if testing.expect(t, err != nil) {
				testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT)
			}
		}
		_, err := parse_regions(nil, 1, size)
		if testing.expect(t, err != nil) {
			testing.expect_value(t, err.message, "regions must not be null when region_count is nonzero")
		}
	}

	// An `IOSurface` and a texture handle wait for an event as a Metal texture does,
	// and the handle's image outlives the handle.
	@(test)
	port__dynamic_images__an_io_surface_and_a_texture_handle_wait_for_their_event :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		support.autorelease_scope()
		mtl_dev := MTL.CreateSystemDefaultDevice()
		defer mtl_dev->release()
		event := mtl_dev->newSharedEvent()
		defer event->release()
		device, device_ok := create_device(.METAL)
		if !testing.expect(t, device_ok, "Metal device") do return
		defer tests_dispose(device)
		tex := create_io_surface_texture(device, 2 * SIDE, SIDE)
		mtl_info, mtl_err := texture_info(tex, .METAL)
		testing.expect_value(t, mtl_err, mln_status.OK)
		io_info, io_err := texture_info(tex, .IO_SURFACE)
		testing.expect_value(t, io_err, mln_status.OK)

		signal := mln_gpu_sync {
			kind   = .METAL_SHARED_EVENT,
			handle = u64(uintptr(event)),
			value  = 3,
		}
		fence := mln_gpu_sync {
			kind   = .D3D12_FENCE,
			handle = 7,
		}
		surface_frame := sized(mln_gpu_image_frame)
		surface_frame.kind = .IO_SURFACE
		surface_frame.data.io_surface.surface = io_info.data.io_surface.surface
		handle_frame := texture_frame(tex, {})
		for frame in ([2]^mln_gpu_image_frame{&surface_frame, &handle_frame}) {
			_, _, fence_err := build_gpu_image(frame, fence)
			if testing.expect(t, fence_err != nil) {
				testing.expect_value(t, error_status(fence_err), mln_status.UNSUPPORTED)
			}
		}

		surface, surface_size, surface_err := build_gpu_image(&surface_frame, signal)
		defer support.arc_release(surface)
		if !testing.expect(t, surface_err == nil) do return
		testing.expect_value(t, surface_size, {2 * SIDE, SIDE})
		surface_image, is_surface := mln_mtl.as_io_surface_image(surface)
		if testing.expect(t, is_surface) {
			testing.expect(t, rawptr(surface_image.surface) == io_info.data.io_surface.surface)
			ready, waits := surface_image.ready.?
			testing.expect(t, waits)
			testing.expect(t, rawptr(ready.event) == rawptr(event))
			testing.expect_value(t, ready.value, 3)
		}

		source, size, err := build_gpu_image(&handle_frame, signal)
		defer support.arc_release(source)
		if !testing.expect(t, err == nil) do return
		tests_dispose(tex)
		testing.expect_value(t, size, {2 * SIDE, SIDE})
		image, is_metal := mln_mtl.as_metal_image(source)
		if testing.expect(t, is_metal) {
			testing.expect(t, rawptr(image.texture) == mtl_info.data.metal.texture)
			ready, waits := image.ready.?
			testing.expect(t, waits)
			testing.expect(t, rawptr(ready.event) == rawptr(event))
			testing.expect_value(t, ready.value, 3)
		}
		_, _, stale_err := build_gpu_image(&handle_frame, nil)
		if testing.expect(t, stale_err != nil) {
			testing.expect_value(t, error_status(stale_err), mln_status.INVALID_STATE)
		}
	}

	@(test)
	port__dynamic_images__regions_keep_their_targets_and_rectangles :: proc(t: ^testing.T) {
		testkit.begin(t)
		regions := [2]mln_dynamic_image_region {
			{kind = .STYLE_IMAGE, id = view("a"), x = 1, y = 2, width = 3, height = 4},
			// Up to the texture's last column and row.
			{kind = .IMAGE_SOURCE, id = view("b"), x = 5, y = 6, width = 5, height = 14},
		}
		placed, err := parse_regions(&regions[0], len(regions), {10, 20})
		defer {
			for &region in placed {
				mln_engine.dynamic_image_target_destroy(&region.target)
			}
			delete(placed)
		}
		testing.expect(t, err == nil)
		if !testing.expect_value(t, len(placed), 2) do return
		image, is_image := placed[0].target.(mln_engine.Dynamic_Image_Target_Style_Image)
		testing.expect(t, is_image)
		testing.expect_value(t, string(image), "a")
		testing.expect_value(t, placed[0].region, mln_gfx.Texture_Region{x = 1, y = 2, size = {3, 4}})
		source, is_source := placed[1].target.(mln_engine.Dynamic_Image_Target_Image_Source)
		testing.expect(t, is_source)
		testing.expect_value(t, string(source), "b")
		testing.expect_value(t, placed[1].region, mln_gfx.Texture_Region{x = 5, y = 6, size = {5, 14}})

		below := regions[1]
		below.height += 1
		_, below_err := parse_regions(&below, 1, {10, 20})
		if testing.expect(t, below_err != nil) {
			testing.expect_value(t, error_status(below_err), mln_status.INVALID_ARGUMENT)
			message := below_err.message
			testing.expect(t, strings.contains(message, "of a texture of"), message)
		}
	}
}

when BACKEND_METAL && FEATURE_LAYER_RASTER {
	@(test)
	dynamic_images__tests__metal_images__io_surface_dynamic_image_source_renders_and_releases :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, has_metal_device()) do return
		support.autorelease_scope()
		device, device_ok := create_device(.METAL)
		if !testing.expect(t, device_ok, "Metal device") do return
		make_filled :: proc(
			t: ^testing.T,
			device: mln_gpu_device,
			rgba: [4]u8,
		) -> (
			tex: mln_gpu_texture,
			surface: rawptr,
			ok: bool,
		) {
			tex = create_io_surface_texture(device, 4, 4)
			mtl_info, mtl_err := texture_info(tex, .METAL)
			testing.expect_value(t, mtl_err, mln_status.OK) or_return
			io_info, io_err := texture_info(tex, .IO_SURFACE)
			testing.expect_value(t, io_err, mln_status.OK) or_return
			rgba := rgba
			pixels: [4 * 4 * 4]u8
			for &byte_, i in pixels {
				byte_ = rgba[i % 4]
			}
			reg := MTL.Region {
				origin = {x = 0, y = 0, z = 0},
				size = {width = 4, height = 4, depth = 1},
			}
			// `mtl_info` and `io_info` match `tex`'s live Metal texture and IOSurface.
			mtl_tex := (^MTL.Texture)(mtl_info.data.metal.texture)
			mtl_tex->replaceRegion_mipmapLevel_withBytes_bytesPerRow(reg, 0, &pixels[0], 4 * 4)
			return tex, io_info.data.io_surface.surface, true
		}

		green_tex, green_surface, green_ok := make_filled(t, device, {0, 255, 0, 255})
		if !green_ok do return
		blue_tex, blue_surface, blue_ok := make_filled(t, device, {0, 0, 255, 255})
		if !blue_ok do return
		tracker := release_tracker_create()
		defer support.arc_release(tracker)
		runtime_ := create()
		map_ := map_with_images_and_source(runtime_, SIDE)
		attach_offscreen(map_, device, 32, 32)

		io_frame :: proc(surface: rawptr, on_release: mln_gpu_image_release) -> mln_gpu_image_frame {
			return mln_gpu_image_frame {
				size = size_of(mln_gpu_image_frame),
				kind = .IO_SURFACE,
				data = mln_gpu_image_frame_data{io_surface = mln_io_surface_image_frame{surface = surface}},
				ready_sync = NO_SYNC,
				on_release = on_release,
			}
		}
		reg := region(.IMAGE_SOURCE, "overlay", 0, 4, 4)
		green_frame := io_frame(green_surface, release_tracker_registration(tracker, 'g'))
		if !testing.expect_value(t, publish_frame(map_, &green_frame, {reg}), mln_status.OK) do return
		if !testing.expect_value(t, demand(map_, {.FORCE}, 1), mln_status.OK) do return
		testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED)
		green := read_pixel(map_)
		testing.expect_value(t, green.status, mln_status.OK)
		testing.expect_value(t, green.readback, Maybe(Readback_Pixel)(Readback_Pixel{32, 32, {0, 255, 0, 255}}))

		blue_frame := io_frame(blue_surface, NO_RELEASE)
		if !testing.expect_value(t, publish_frame(map_, &blue_frame, {reg}), mln_status.OK) do return
		if !testing.expect_value(t, demand(map_, {.FORCE}, 2), mln_status.OK) do return
		testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED)
		blue := read_pixel(map_)
		testing.expect_value(t, blue.status, mln_status.OK)
		testing.expect_value(t, blue.readback, Maybe(Readback_Pixel)(Readback_Pixel{32, 32, {0, 0, 255, 255}}))
		release_tracker_wait_for(tracker, "gcgr")

		detach_target(map_)
		release_map(map_)
		tests_dispose(green_tex)
		tests_dispose(blue_tex)
		tests_dispose(device)
		release(runtime_)
	}
}
