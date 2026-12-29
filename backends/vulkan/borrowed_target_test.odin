#+test
package mln_backends_vulkan

import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support/testkit"
import "mln:sys/platform"
import vk "vendor:vulkan"

// A borrowed ring's checks of its images, what its construction leaves behind when it
// fails, and the waits and syncs of its frames.

// A ring of two images of `size`. The handles are null: nothing here draws into them.
// The caller frees it with `borrowed_images_destroy`.
@(private = "file")
null_images :: proc(size: mln_gfx.Size) -> Borrowed_Images {
	return {
		images = make([dynamic]Borrowed_Image, 2),
		size = size,
		format = .R8G8B8A8_UNORM,
		final_layout = .TRANSFER_SRC_OPTIMAL,
	}
}

// Sizes that no image of the device has.
@(private = "file")
bad_sizes :: proc(device: ^Device) -> [3]mln_gfx.Size {
	return {{0, 4}, {4, 0}, {device.shared.properties.limits.maxImageDimension2D + 1, 4}}
}

@(private = "file")
expect_error :: proc(
	t: ^testing.T,
	err: mln_gfx.Error,
	kind: mln_gfx.Error_Kind,
	size: mln_gfx.Size,
	loc := #caller_location,
) {
	testing.expectf(t, err != nil && err.kind == kind, "%v: %v", size, err, loc = loc)
}

// An error past the first import returns, with what was imported destroyed.
@(test)
tests__borrowed_target_test__imports_that_fail_are_destroyed :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	backend, backend_err := renderer_backend_make(&device)
	if !testing.expect_value(t, backend_err, nil) do return
	defer renderer_backend_destroy(&backend)
	for size in bad_sizes(&device) {
		images := null_images(size)
		defer borrowed_images_destroy(&images)
		_, err := mln_gfx.imports_make(vulkan_ring_type, &backend.gpu.gpu, &images)
		expect_error(t, err, .Failed, size)
	}
}

@(test)
tests__borrowed_target_test__a_ring_of_images_of_no_size_or_too_large_is_rejected :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	backend, backend_err := renderer_backend_make(&device)
	if !testing.expect_value(t, backend_err, nil) do return
	defer renderer_backend_destroy(&backend)
	make_target :: proc(backend: ^Renderer_Backend, size: mln_gfx.Size) -> (Borrowed_Target, mln_gfx.Error) {
		return mln_gfx.borrowed_target_make(
			vulkan_ring_type,
			&backend.renderer_backend,
			null_images(size),
			.Cpu_Complete,
		)
	}
	for size in bad_sizes(&device) {
		_, err := make_target(&backend, size)
		expect_error(t, err, .Invalid_Argument, size)
	}
	target, target_err := make_target(&backend, {4, 4})
	if !testing.expect_value(t, target_err, nil) do return
	defer mln_gfx.borrowed_target_destroy(&target)
	gpu := &backend.gpu.gpu
	for size in bad_sizes(&device) {
		_, err := mln_gfx.borrowed_target_replace(&target, gpu, null_images(size))
		expect_error(t, err, .Invalid_Argument, size)
	}
	_, replace_err := mln_gfx.borrowed_target_replace(&target, gpu, null_images({8, 8}))
	testing.expect_value(t, replace_err, nil)
	mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
}

// Images and timelines of the device's own, which the test destroys once the device is
// idle.
@(private = "file")
Owned :: struct {
	device:    ^Device,
	images:    [dynamic]Allocated_Image,
	timelines: [dynamic]vk.Semaphore,
}

@(private = "file")
owned_destroy :: proc(self: ^Owned) {
	device_wait_idle(self.device, "the test's images")
	vulkan := device_vulkan(self.device)
	for semaphore in self.timelines {
		vulkan.DestroySemaphore(vulkan.handle, semaphore, nil)
	}
	delete(self.timelines)
	for &image in self.images {
		allocated_image_destroy(&image)
	}
	delete(self.images)
}

// A ring of `count` RGBA8 images of `size`, which frames draw into.
@(private = "file")
owned_ring :: proc(t: ^testing.T, self: ^Owned, count: int, size: mln_gfx.Size) -> Borrowed_Images {
	ring := Borrowed_Images {
		size         = size,
		format       = .R8G8B8A8_UNORM,
		final_layout = .TRANSFER_SRC_OPTIMAL,
	}
	for _ in 0 ..< count {
		image, err := allocated_image_make(self.device, size)
		testing.expect_value(t, err, nil)
		append(&self.images, image)
		append(&ring.images, Borrowed_Image{allocated_image_image(&image), allocated_image_view(&image)})
	}
	return ring
}

// Signals `semaphore`, a timeline, to `value` now, from the CPU.
@(private = "file")
owned_signal :: proc(t: ^testing.T, self: ^Owned, semaphore: vk.Semaphore, value: u64) {
	info := vk.SemaphoreSignalInfo {
		sType     = .SEMAPHORE_SIGNAL_INFO,
		semaphore = semaphore,
		value     = value,
	}
	vulkan := device_vulkan(self.device)
	testing.expect_value(t, vulkan.SignalSemaphore(vulkan.handle, &info), vk.Result.SUCCESS)
}

// Whether the ring's timeline that `sync_` names reached its value.
@(private = "file")
owned_reached :: proc(t: ^testing.T, self: ^Owned, sync_: mln_gfx.Gpu_Sync) -> bool {
	testing.expect_value(t, sync_.kind, mln_gfx.Sync_Kind.Vulkan_Timeline_Semaphore)
	vulkan := device_vulkan(self.device)
	value: u64
	result := vulkan.GetSemaphoreCounterValue(vulkan.handle, vk.Semaphore(sync_.handle), &value)
	testing.expect_value(t, result, vk.Result.SUCCESS)
	return value >= sync_.value
}

// Waits until the ring's timeline that `sync_` names reaches its value.
@(private = "file")
owned_wait_for :: proc(t: ^testing.T, self: ^Owned, sync_: mln_gfx.Gpu_Sync) {
	testing.expect_value(t, sync_.kind, mln_gfx.Sync_Kind.Vulkan_Timeline_Semaphore)
	semaphore, value := vk.Semaphore(sync_.handle), sync_.value
	info := vk.SemaphoreWaitInfo {
		sType          = .SEMAPHORE_WAIT_INFO,
		semaphoreCount = 1,
		pSemaphores    = &semaphore,
		pValues        = &value,
	}
	vulkan := device_vulkan(self.device)
	testing.expect_value(t, vulkan.WaitSemaphores(vulkan.handle, &info, max(u64)), vk.Result.SUCCESS)
}

// The host's timeline at `value`.
@(private = "file")
timeline_sync :: proc(semaphore: vk.Semaphore, value: u64) -> mln_gfx.Consumer_Sync {
	return {sync = {kind = .Vulkan_Timeline_Semaphore, handle = u64(semaphore), value = value}}
}

// Begins a frame of `target` and clears its image in a pass, without ending the frame.
@(private = "file")
draw_without_ending :: proc(t: ^testing.T, target: ^Borrowed_Target, gpu: ^mln_gfx.Gpu, loc := #caller_location) {
	image, ok := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
	if !testing.expect(t, ok, "a frame", loc = loc) do return
	desc := mln_gfx.Pass_Desc {
		label = "Unended",
		color = mln_gfx.Color_Attachment{texture = image.color, load = mln_gfx.Rgba{1, 0, 0, 1}},
	}
	if depth_stencil, has_depth := image.depth_stencil.?; has_depth {
		desc.depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard)
	}
	testing.expect_value(t, mln_gfx.gpu_begin_pass(gpu, &desc), nil, loc)
	testing.expect_value(t, mln_gfx.gpu_end_pass(gpu), nil, loc)
}

// A sync file that signals once a frame of `producer` is done, or `.Cpu_Complete` when the
// semaphore had already signaled and exported no descriptor.
@(private = "file")
sync_file :: proc(t: ^testing.T, producer: ^Borrowed_Target, gpu: ^Vulkan_Gpu) -> mln_gfx.Consumer_Sync {
	serial := vulkan_gpu_last_serial(gpu)
	draw_without_ending(t, producer, &gpu.gpu)
	handoff, err := mln_gfx.frame_target_end_frame(&producer.frame_target, &gpu.gpu)
	testing.expect_value(t, err, nil)
	defer mln_gfx.handoff_destroy(&handoff)
	testing.expect_value(t, vulkan_gpu_last_serial(gpu), serial + 1)
	given, is_given := &handoff.(mln_gfx.Handoff_Given_Back)
	if !testing.expect(t, is_given, "a handed frame") do return {}
	raw := mln_gfx.producer_sync_gpu_sync(&given.sync)
	if raw.kind == .Cpu_Complete {
		return {sync = raw}
	}
	testing.expect_value(t, raw.kind, mln_gfx.Sync_Kind.Sync_Fd)
	fd, has_fd := mln_gfx.producer_sync_as_fd(&given.sync)
	testing.expect(t, has_fd, "a sync file")
	copy, cloned := platform.fd_clone(fd)
	testing.expect(t, cloned == platform.NO_ERROR, "a copy of the sync file")
	return {sync = raw, sync_file = copy}
}

// A frame begun and drawn into, but not ended, is submitted with what its slot waits for
// before the ring lets go of its images, and the semaphores imported for the waits
// outlive that submit: on replacement, on release and on tear-down, for the host's sync
// files and timelines. None blocks: with a timeline producer, a host that signals its
// timeline only once the call returned gets the images back at the sync that the call
// returned. The host's reads of a slot that no frame drew into hold nothing up.
@(test)
tests__borrowed_target_test__a_frame_drawn_and_not_ended_is_submitted_with_its_waits :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	backend, backend_err := renderer_backend_make(&device)
	if !testing.expect_value(t, backend_err, nil) do return
	defer renderer_backend_destroy(&backend)
	owned := Owned {
		device = &device,
	}
	defer owned_destroy(&owned)
	size := mln_gfx.Size{8, 8}
	kinds := device_sync_kinds(&device)
	timelines := .Vulkan_Timeline_Semaphore in kinds.consumer
	sync_files := .Sync_Fd in kinds.producer & kinds.consumer
	testing.expect(t, timelines || sync_files, "the device waits for neither timelines nor sync files")
	rb := &backend.renderer_backend

	producer: Borrowed_Target
	defer mln_gfx.borrowed_target_destroy(&producer)
	if sync_files {
		err: mln_gfx.Error
		producer, err = mln_gfx.borrowed_target_make(vulkan_ring_type, rb, owned_ring(t, &owned, 1, size), .Sync_Fd)
		if !testing.expect_value(t, err, nil) do return
	}
	kind: mln_gfx.Sync_Kind = .Vulkan_Timeline_Semaphore if timelines else .Cpu_Complete
	target, target_err := mln_gfx.borrowed_target_make(vulkan_ring_type, rb, owned_ring(t, &owned, 2, size), kind)
	if !testing.expect_value(t, target_err, nil) do return
	defer mln_gfx.borrowed_target_destroy(&target)
	gpu := &backend.gpu.gpu
	timeline: vk.Semaphore
	if timelines {
		err: mln_gfx.Error
		timeline, err = semaphore_make(&device, "a timeline semaphore", timeline = true)
		testing.expect_value(t, err, nil)
		append(&owned.timelines, timeline)
	}

	release :: proc(
		t: ^testing.T,
		target: ^Borrowed_Target,
		gpu: ^mln_gfx.Gpu,
		slot: int,
		consumer: mln_gfx.Consumer_Sync,
		loc := #caller_location,
	) {
		testing.expect_value(t, mln_gfx.borrowed_target_release(target, gpu, slot, consumer), nil, loc)
	}
	replace :: proc(
		t: ^testing.T,
		target: ^Borrowed_Target,
		gpu: ^mln_gfx.Gpu,
		owned: ^Owned,
		loc := #caller_location,
	) -> mln_gfx.Gpu_Sync {
		sync, err := mln_gfx.borrowed_target_replace(target, gpu, owned_ring(t, owned, 2, {8, 8}))
		testing.expect_value(t, err, nil, loc)
		return sync
	}
	DONE :: mln_gfx.Consumer_Sync {
		sync = {kind = .Cpu_Complete},
	}

	// Replacement with a frame drawn at slot 0 that waits for a sync file, where the device
	// takes them.
	if sync_files {
		consumer := sync_file(t, &producer, &backend.gpu)
		release(t, &producer, gpu, 0, DONE)
		release(t, &target, gpu, 0, consumer)
		mln_gfx.borrowed_target_select(&target, 0)
		draw_without_ending(t, &target, gpu)
		sync := replace(t, &target, gpu, &owned)
		if timelines {
			owned_wait_for(t, &owned, sync)
		}
	}

	if timelines {
		// Replacement with a frame drawn at slot 0 that waits for a timeline, which the host
		// signals only once the replacement returned.
		release(t, &target, gpu, 0, timeline_sync(timeline, 1))
		mln_gfx.borrowed_target_select(&target, 0)
		draw_without_ending(t, &target, gpu)
		sync := replace(t, &target, gpu, &owned)
		testing.expect(t, !owned_reached(t, &owned, sync), "the replacement's frame ran before the host's reads")
		owned_signal(t, &owned, timeline, 1)
		owned_wait_for(t, &owned, sync)

		// Both slots go back with a value that the host never signals, and a frame begins on
		// slot 1 without drawing: the replacement's work waits for neither.
		release(t, &target, gpu, 0, timeline_sync(timeline, 10))
		release(t, &target, gpu, 1, timeline_sync(timeline, 10))
		mln_gfx.borrowed_target_select(&target, 1)
		_, begun := mln_gfx.frame_target_begin_frame(&target.frame_target, gpu)
		testing.expect(t, begun, "a frame")
		owned_wait_for(t, &owned, replace(t, &target, gpu, &owned))

		// Release with a frame drawn at slot 0 that waits for a timeline, which the host
		// signals only once the release returned, then new images after it.
		release(t, &target, gpu, 0, timeline_sync(timeline, 2))
		mln_gfx.borrowed_target_select(&target, 0)
		draw_without_ending(t, &target, gpu)
		released, release_err := mln_gfx.borrowed_target_release_textures(&target, gpu)
		testing.expect_value(t, release_err, nil)
		testing.expect(t, !owned_reached(t, &owned, released), "the release's frame ran before the host's reads")
		owned_signal(t, &owned, timeline, 2)
		owned_wait_for(t, &owned, released)
		mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
		mln_gfx.borrowed_target_destroy(&target)
		err: mln_gfx.Error
		target, err = mln_gfx.borrowed_target_make(vulkan_ring_type, rb, owned_ring(t, &owned, 2, size), kind)
		if !testing.expect_value(t, err, nil) do return
	}

	// Tear-down with a frame drawn at slot 1, which waits for a timeline that the host signals
	// only once the tear-down returned, where the device takes them, and otherwise a sync
	// file.
	if timelines {
		release(t, &target, gpu, 1, timeline_sync(timeline, 3))
	} else if sync_files {
		consumer := sync_file(t, &producer, &backend.gpu)
		release(t, &producer, gpu, 0, DONE)
		release(t, &target, gpu, 1, consumer)
	}
	mln_gfx.borrowed_target_select(&target, 1)
	draw_without_ending(t, &target, gpu)
	mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
	if timelines {
		owned_signal(t, &owned, timeline, 3)
	}
	if sync_files {
		mln_gfx.frame_target_tear_down(&producer.frame_target, gpu)
	}
}

// Each kind of sync that names an object: the host waits for a frame with it, and hands it
// back, as another API on the GPU would, for the next frame to wait for.
@(test)
port__a_frame_waits_for_the_frame_that_it_is_given_back_with :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	backend, backend_err := renderer_backend_make(&device)
	if !testing.expect_value(t, backend_err, nil) do return
	defer renderer_backend_destroy(&backend)
	owned := Owned {
		device = &device,
	}
	defer owned_destroy(&owned)
	gpu := &backend.gpu.gpu
	kinds := device_sync_kinds(&device)
	for kind in kinds.producer & kinds.consumer {
		target, err := mln_gfx.borrowed_target_make(
			vulkan_ring_type,
			&backend.renderer_backend,
			owned_ring(t, &owned, 1, {8, 8}),
			kind,
		)
		if !testing.expect_value(t, err, nil) do return
		defer mln_gfx.borrowed_target_destroy(&target)
		for _ in 0 ..< 3 {
			draw_without_ending(t, &target, gpu)
			handoff, end_err := mln_gfx.frame_target_end_frame(&target.frame_target, gpu)
			testing.expect_value(t, end_err, nil)
			defer mln_gfx.handoff_destroy(&handoff)
			given, is_given := &handoff.(mln_gfx.Handoff_Given_Back)
			if !testing.expect(t, is_given, "a handed frame") do return
			consumer := mln_gfx.Consumer_Sync {
				sync = mln_gfx.producer_sync_gpu_sync(&given.sync),
			}
			testing.expect(t, consumer.sync.kind == kind || consumer.sync.kind == .Cpu_Complete)
			if fd, has_fd := mln_gfx.producer_sync_as_fd(&given.sync); has_fd {
				consumer.sync_file, _ = platform.fd_clone(fd)
			}
			testing.expect_value(t, mln_gfx.borrowed_target_release(&target, gpu, 0, consumer), nil)
		}
		mln_gfx.frame_target_tear_down(&target.frame_target, gpu)
	}
}
