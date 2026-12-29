#+test
#+private file
package mln_ffi_runtime_tests_integration

// Devices that wrap a host's Vulkan device and share its queue, rings of the host's
// images, and its surface.

@(require) import "core:log" // feature: vulkan
@(require) import "core:sync" // feature: vulkan
@(require) import "core:testing" // feature: vulkan
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
@(require) import mln_engine "mln:engine" // feature: vulkan
@(require) import mln_runtime "mln:ffi/runtime" // feature: vulkan
@(require) import mln_gfx "mln:gfx" // feature: vulkan
@(require) import mln_style "mln:style" // feature: vulkan
@(require) import "mln:support" // feature: vulkan
@(require) import "mln:support/testkit" // feature: vulkan
@(require) import vk "vendor:vulkan" // feature: vulkan

when mln_runtime.HAS_VULKAN {
	// devices.odin's `SIZE`, which is private to that file.
	RING_SIZE :: mln_style.Size{TEXTURE_SIZE.width, TEXTURE_SIZE.height}

	RED :: [4]u8{255, 0, 0, 255}
	BLUE :: [4]u8{0, 0, 255, 255}

	// The layout that the ring's frames leave their images in, for the host's copies.
	FINAL_LAYOUT :: vk.ImageLayout.TRANSFER_SRC_OPTIMAL

	// A host's lock that counts the times sessions take it, and the times it goes.
	Counting_Lock :: struct {
		using arc:  support.Arc,
		queue_lock: mln_vulkan.Queue_Lock,
		locks:      int, // atomic
		unlocks:    int, // atomic
		dropped:    ^int, // Borrowed: valid for the test; nil for no count. atomic
	}

	@(rodata)
	counting_lock_vtable := mln_vulkan.Queue_Lock_VTable {
		lock = proc(queue_lock: ^mln_vulkan.Queue_Lock) -> bool {
			sync.atomic_add(&container_of(queue_lock, Counting_Lock, "queue_lock").locks, 1)
			return true
		},
		unlock = proc(queue_lock: ^mln_vulkan.Queue_Lock) {
			sync.atomic_add(&container_of(queue_lock, Counting_Lock, "queue_lock").unlocks, 1)
		},
	}

	// A strong reference; let go of it with `support.arc_release`.
	counting_lock_create :: proc(dropped: ^int = nil) -> ^Counting_Lock {
		self := support.arc_create(Counting_Lock{dropped = dropped}, proc(self: ^Counting_Lock) {
				if self.dropped != nil {
					sync.atomic_add(self.dropped, 1)
				}
			}, support.process_allocator())
		self.queue_lock = {
			owner  = &self.arc,
			vtable = &counting_lock_vtable,
		}
		return self
	}

	// The library's device, wrapped again as if it were the host's, and the library's
	// device, which the wrap borrows. Free both, the wrap first. The wrap takes a
	// reference of its own to `lock`.
	wrapped :: proc(lock: ^Counting_Lock) -> (wrap, library: mln_engine.Target_Device, ok: bool) {
		library = device_of(.Vulkan) or_return
		vulkan := &library.(mln_engine.Target_Device_Vulkan)
		wrap = mln_engine.Target_Device_Vulkan(
			vulkan_wrap(
				vulkan,
				mln_vulkan.device_enabled_extensions(vulkan),
				mln_vulkan.device_enabled_features(vulkan),
				&lock.queue_lock,
			),
		)
		return wrap, library, true
	}

	@(test)
	devices__vulkan__a_wrapped_device_renders_under_the_hosts_queue_lock :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		lock := counting_lock_create()
		defer support.arc_release(lock)
		wrap, library, has_device := wrapped(lock)
		if !has_device do return
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		red, blue := solid_map(&runtime_, .Continuous, "#ff0000"), solid_map(&runtime_, .Continuous, "#0000ff")
		defer mln_runtime.map_destroy(&red)
		defer mln_runtime.map_destroy(&blue)
		// A session of the wrap and one of the library's device share the queue.
		on_wrap := attach_target(&red, mln_engine.Map_Target_Offscreen{size = RING_SIZE, device = wrap})
		defer session_destroy(&on_wrap)
		on_library := attach_target(&blue, mln_engine.Map_Target_Offscreen{size = RING_SIZE, device = library})
		defer session_destroy(&on_library)
		testing.expect_value(t, render(&on_wrap), mln_engine.Frame_Disposition.Rendered)
		testing.expect_value(t, render(&on_library), mln_engine.Frame_Disposition.Rendered)
		testing.expect_value(t, drawn_center(&on_wrap), RED)
		testing.expect_value(t, drawn_center(&on_library), BLUE)
		wait(command(&on_wrap.map_, mln_runtime.map_detach_target))
		wait(command(&on_library.map_, mln_runtime.map_detach_target))
		locks := sync.atomic_load(&lock.locks)
		testing.expect(t, locks > 0)
		testing.expect_value(t, sync.atomic_load(&lock.unlocks), locks)
	}

	// A caller-driven session abandoned off its thread keeps its graphics objects, which
	// hold its device, but lets go of the host's queue lock as the abandon returns: the
	// session calls it no more.
	@(test)
	devices__vulkan__an_abandon_off_the_drivers_thread_lets_go_of_the_hosts_queue_lock :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		dropped := 0
		lock := counting_lock_create(&dropped)
		wrap, library, has_device := wrapped(lock)
		support.arc_release(lock)
		if !has_device do return
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := solid_map(&runtime_, .Continuous, "#ff0000")
		defer mln_runtime.map_destroy(&map_)
		target := mln_engine.Map_Target_Offscreen {
			size   = RING_SIZE,
			device = wrap,
		}
		// The test's thread is the host's graphics thread, which renders a frame, then
		// stops servicing the session and keeps its driver work until the abandon.
		attached, driven := start_attach(&map_, target, {}, count_make())
		defer driven_destroy(&driven)
		_, attached_err := driven_serviced(&driven, attached)
		expect_ok(attached_err)
		demand_frame(&map_, .Force, 1)
		result := driven_take_one(&driven, &map_)
		testing.expect_value(t, result.disposition, mln_engine.Frame_Disposition.Rendered)
		mln_engine.frame_result_destroy(&result)
		testing.expect_value(t, sync.atomic_load(&dropped), 0)
		kept, kind := abandon_elsewhere(mln_runtime.map_clone(&map_))
		testing.expect_value(t, kind, nil)
		testing.expect(t, kept != 0, "the abandon kept no graphics objects")
		testing.expect_value(t, sync.atomic_load(&dropped), 1)
		// The session's graphics objects stay on the device until the process exits, so
		// `library`, the host's device, does too: nothing frees it.
		_ = library
	}

	// The host's images as a ring that it reads on the queue.
	host_ring :: proc(images: []mln_vulkan.Borrowed_Image) -> mln_engine.Borrowed_Ring {
		list := make([dynamic]mln_vulkan.Borrowed_Image, 0, len(images), support.process_allocator())
		append(&list, ..images)
		return mln_engine.borrowed_ring_vulkan(
			{
				images = list,
				size = TEXTURE_SIZE,
				format = .R8G8B8A8_UNORM,
				final_layout = FINAL_LAYOUT,
				owner = .Graphics_Queue,
			},
		)
	}

	// An RGBA8 image of the ring's size.
	host_image :: proc(host_: ^Vulkan_Host) -> mln_vulkan.Borrowed_Image {
		return vulkan_host_image(host_, TEXTURE_SIZE, .R8G8B8A8_UNORM, {.COLOR_ATTACHMENT}, {.COLOR})
	}

	// Submits a copy of `image`, in its final layout, to a buffer, to the queue that
	// sessions share, without waiting for it.
	host_read :: proc(host_: ^Vulkan_Host, image: vk.Image) {
		Copy :: struct {
			image:  vk.Image,
			buffer: vk.Buffer,
		}
		size := vk.DeviceSize(RING_SIZE.width * RING_SIZE.height * 4)
		copy_ := Copy {
			image  = image,
			buffer = vulkan_host_buffer(host_, size, {}).buffer,
		}
		_ = vulkan_host_submit(
		host_,
		&copy_,
		proc(vulkan: ^mln_vulkan.Vulkan_Device, commands: vk.CommandBuffer, copy_: ^Copy) {
			// A frame in queue order is the host's to wait for.
			after_frame := vk.MemoryBarrier {
				sType         = .MEMORY_BARRIER,
				srcAccessMask = {.MEMORY_WRITE},
				dstAccessMask = {.TRANSFER_READ},
			}
			vulkan.CmdPipelineBarrier(commands, {.ALL_COMMANDS}, {.TRANSFER}, {}, 1, &after_frame, 0, nil, 0, nil)
			region := vk.BufferImageCopy {
				imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
				imageExtent = {RING_SIZE.width, RING_SIZE.height, 1},
			}
			vulkan.CmdCopyImageToBuffer(commands, copy_.image, FINAL_LAYOUT, copy_.buffer, 1, &region)
		},
		)
	}

	timeline_sync :: proc(semaphore: vk.Semaphore, value: u64) -> mln_gfx.Gpu_Sync {
		return {kind = .Vulkan_Timeline_Semaphore, handle = u64(semaphore), value = value}
	}

	// The host and the library's device, with timelines. Not `ok` where there is none.
	// Free them as `vulkan_host_make`'s.
	with_timelines :: proc(
		loc := #caller_location,
	) -> (
		device: mln_engine.Target_Device,
		host_: Vulkan_Host,
		ok: bool,
	) {
		device, host_ = vulkan_host_make(loc) or_return
		if .Vulkan_Timeline_Semaphore not_in mln_vulkan.device_sync_kinds(&host_.device).consumer {
			log.info("skipped: the Vulkan device has no timelines", location = loc)
			vulkan_host_destroy(&host_)
			mln_engine.target_device_destroy(&device)
			return {}, {}, false
		}
		return device, host_, true
	}

	// A frame waits for the host's timeline at zero, which it has reached already, though
	// no other semaphore of its submission has a value. The validation layer checks the
	// submission.
	@(test)
	devices__vulkan__a_ring_waits_for_the_hosts_timeline_at_zero :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, host_, has_device := with_timelines()
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		defer vulkan_host_destroy(&host_)
		images := [1]mln_vulkan.Borrowed_Image{host_image(&host_)}
		timeline := vulkan_host_timeline(&host_)
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := solid_map(&runtime_, .Continuous, "#ff0000")
		defer mln_runtime.map_destroy(&map_)
		target := mln_engine.Map_Target_Borrowed {
			size                = RING_SIZE,
			ring                = host_ring(images[:]),
			device              = mln_engine.target_device_clone(&device),
			producer_sync_kinds = {.Cpu_Complete},
		}
		session := attach_target(&map_, target)
		defer session_destroy(&session)
		testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
		frame := acquire(&session)
		testing.expect_value(t, mln_runtime.acquired_frame_producer_sync(&frame).kind, mln_gfx.Sync_Kind.Cpu_Complete)
		give_back(frame, timeline_sync(timeline, 0))
		testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
		last := acquire(&session)
		mln_runtime.acquired_frame_destroy(&last)
		wait(command(&session.map_, mln_runtime.map_detach_target))
	}

	// The host's timeline wait holds a frame back, even when a new ring of another size
	// has the frame's image again.
	@(test)
	devices__vulkan__a_ring_waits_for_the_hosts_timeline_in_a_new_ring :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, host_, has_device := with_timelines()
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		defer vulkan_host_destroy(&host_)
		images := [1]mln_vulkan.Borrowed_Image{host_image(&host_)}
		timeline := vulkan_host_timeline(&host_)
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := solid_map(&runtime_, .Continuous, "#ff0000")
		defer mln_runtime.map_destroy(&map_)
		target := mln_engine.Map_Target_Borrowed {
			size                = RING_SIZE,
			ring                = host_ring(images[:]),
			device              = mln_engine.target_device_clone(&device),
			producer_sync_kinds = {.Vulkan_Timeline_Semaphore},
		}
		session := attach_target(&map_, target)
		defer session_destroy(&session)

		// Waits for the host's timeline or the session's.
		Reached :: struct {
			host:  ^Vulkan_Host,
			sync_: mln_gfx.Gpu_Sync,
		}
		reached :: proc(env: ^Reached) -> bool {
			return vulkan_host_counter(env.host, vk.Semaphore(env.sync_.handle)) >= env.sync_.value
		}
		testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
		frame := acquire(&session)
		first := Reached{&host_, mln_runtime.acquired_frame_producer_sync(&frame)}
		testing.expect_value(t, first.sync_.kind, mln_gfx.Sync_Kind.Vulkan_Timeline_Semaphore)
		eventually(reached, &first)
		give_back(frame, timeline_sync(timeline, 1))
		half := mln_style.Size{RING_SIZE.width / 2, RING_SIZE.height / 2}
		wait(command(&session.map_, mln_runtime.map_set_ring, half, host_ring(images[:])))
		testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
		held := acquire(&session)
		second := Reached{&host_, mln_runtime.acquired_frame_producer_sync(&held)}
		testing.expect_value(t, second.sync_.kind, mln_gfx.Sync_Kind.Vulkan_Timeline_Semaphore)
		testing.expect(t, !reached(&second), "the frame didn't wait for the host's timeline")
		vulkan_host_signal(&host_, timeline, 1)
		eventually(reached, &second)
		mln_runtime.acquired_frame_destroy(&held)
		wait(command(&session.map_, mln_runtime.map_detach_target))
	}

	// The host and its timeline.
	Timeline_Host :: struct {
		syncing_host: Syncing_Host,
		host:         ^Vulkan_Host, // Borrowed: valid for the test.
		timeline:     vk.Semaphore, // Borrowed: as `host`.
	}

	@(rodata)
	timeline_host_vtable := Syncing_Host_VTable {
		texture         = timeline_host_texture,
		release_texture = timeline_host_release_texture,
		ring            = timeline_host_ring,
		sync            = timeline_host_sync,
		signal          = timeline_host_signal,
		reached         = timeline_host_reached,
	}

	timeline_host_of :: proc(syncing_host: ^Syncing_Host) -> ^Timeline_Host {
		return container_of(syncing_host, Timeline_Host, "syncing_host")
	}

	// A `^mln_vulkan.Borrowed_Image`, whose image is the host's.
	timeline_host_texture :: proc(syncing_host: ^Syncing_Host) -> rawptr {
		return new_clone(host_image(timeline_host_of(syncing_host).host), support.process_allocator())
	}

	timeline_host_release_texture :: proc(_: ^Syncing_Host, texture: rawptr) {
		free(texture, support.process_allocator())
	}

	timeline_host_ring :: proc(_: ^Syncing_Host, textures: []rawptr) -> mln_engine.Borrowed_Ring {
		images := make([]mln_vulkan.Borrowed_Image, len(textures), context.temp_allocator)
		for texture, i in textures {
			images[i] = (^mln_vulkan.Borrowed_Image)(texture)^
		}
		return host_ring(images)
	}

	timeline_host_sync :: proc(syncing_host: ^Syncing_Host, value: u64) -> mln_gfx.Gpu_Sync {
		return timeline_sync(timeline_host_of(syncing_host).timeline, value)
	}

	timeline_host_signal :: proc(syncing_host: ^Syncing_Host, value: u64) {
		self := timeline_host_of(syncing_host)
		vulkan_host_signal(self.host, self.timeline, value)
	}

	timeline_host_reached :: proc(syncing_host: ^Syncing_Host, sync_: mln_gfx.Gpu_Sync) -> bool {
		return vulkan_host_counter(timeline_host_of(syncing_host).host, vk.Semaphore(sync_.handle)) >= sync_.value
	}

	@(test)
	devices__vulkan__a_new_ring_or_a_release_hands_over_the_sync_after_its_frames :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, host_, has_device := with_timelines()
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		defer vulkan_host_destroy(&host_)
		timeline_host := Timeline_Host {
			syncing_host = {vtable = &timeline_host_vtable, kind = .Vulkan_Timeline_Semaphore},
			host = &host_,
			timeline = vulkan_host_timeline(&host_),
		}
		a_new_ring_or_a_release_hands_over_the_sync_after_its_frames(t, &device, &timeline_host.syncing_host)
	}

	// The host reads each frame on the queue that it shares with the session, and gives it
	// back in queue order: the next frame waits for those reads before it clears the image.
	// The validation layer checks the frames.
	@(test)
	devices__vulkan__a_ring_waits_for_the_hosts_reads_in_queue_order :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, host_, has_device := vulkan_host_make()
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		defer vulkan_host_destroy(&host_)
		images := [1]mln_vulkan.Borrowed_Image{host_image(&host_)}
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := solid_map(&runtime_, .Continuous, "#ff0000")
		defer mln_runtime.map_destroy(&map_)
		target := mln_engine.Map_Target_Borrowed {
			size                = RING_SIZE,
			ring                = host_ring(images[:]),
			device              = mln_engine.target_device_clone(&device),
			producer_sync_kinds = {.Queue_Order},
		}
		session := attach_target(&map_, target)
		defer session_destroy(&session)
		for _ in 0 ..< 3 {
			testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
			frame := acquire(&session)
			produced := mln_runtime.acquired_frame_producer_sync(&frame)
			testing.expect_value(t, produced.kind, mln_gfx.Sync_Kind.Queue_Order)
			host_read(&host_, images[0].image)
			give_back(frame, mln_gfx.Gpu_Sync{kind = .Queue_Order})
		}
		wait(command(&session.map_, mln_runtime.map_detach_target))
	}

	@(test)
	devices__vulkan__a_session_presents_to_the_hosts_surface :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, has_device := device_of(.Vulkan)
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		vulkan := &device.(mln_engine.Target_Device_Vulkan)
		if !mln_vulkan.device_presents(vulkan) {
			log.info("skipped: the Vulkan device presents to no surface")
			return
		}
		raw := mln_vulkan.device_raw(vulkan)
		// The library's instance enables VK_EXT_headless_surface where the loader has it,
		// which its function tells: Wine's loader, for one, has only the platform's
		// surfaces.
		create := vk.ProcCreateHeadlessSurfaceEXT(
			raw.get_instance_proc_addr(raw.instance, "vkCreateHeadlessSurfaceEXT"),
		)
		if create == nil {
			log.info("skipped: the instance has no VK_EXT_headless_surface")
			return
		}
		info := vk.HeadlessSurfaceCreateInfoEXT {
			sType = .HEADLESS_SURFACE_CREATE_INFO_EXT,
		}
		surface: vk.SurfaceKHR
		if create(raw.instance, &info, nil, &surface) != .SUCCESS {
			log.info("skipped: no headless surface")
			return
		}
		// Nothing uses the surface since the session went.
		defer vk.ProcDestroySurfaceKHR(raw.get_instance_proc_addr(raw.instance, "vkDestroySurfaceKHR"))(
			raw.instance,
			surface,
			nil,
		)
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := solid_map(&runtime_, .Continuous, "#ff0000")
		defer mln_runtime.map_destroy(&map_)
		target := mln_engine.Map_Target_Surface {
			size    = RING_SIZE,
			surface = mln_engine.device_surface_vulkan(mln_vulkan.Host_Surface(surface)),
			device  = mln_engine.target_device_clone(&device),
		}
		session := attach_target(&map_, target)
		defer session_destroy(&session)
		testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
		testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
		wait(command(&session.map_, mln_runtime.map_detach_target))
	}
}
