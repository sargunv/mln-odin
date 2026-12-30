#+test
package mln_backends_vulkan

import "core:slice"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import vk "vendor:vulkan"

// Fails the test, saying `what`, when `err` isn't nil.
@(private = "file")
expect_ok :: proc(t: ^testing.T, err: mln_gfx.Gpu_Error, what: string, loc := #caller_location) -> bool {
	if err == nil do return true
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_debug_format(&b, err)
	return testing.expectf(t, false, "%s: %s", what, strings.to_string(b), loc = loc)
}

// The whole color image of one level.
@(private = "file")
COLOR_LEVEL :: vk.ImageSubresourceRange {
	aspectMask = {.COLOR},
	levelCount = 1,
	layerCount = 1,
}

// A sampled RGBA8 texture that a readback copies from, holding `texels` if there are any.
@(private = "file")
sampled_texture :: proc(
	t: ^testing.T,
	gpu: ^Vulkan_Gpu,
	label: string,
	size: mln_gfx.Size,
	texels: []u8 = nil,
	loc := #caller_location,
) -> (
	id: mln_gfx.Texture_Id,
	ok: bool,
) {
	desc := mln_gfx.Texture_Desc {
		label = label,
		size = size,
		format = .Rgba8_Unorm,
		usage = {sampled = true, copy_src = true},
		sample_count = 1,
	}
	err: mln_gfx.Gpu_Error
	id, err = mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
	expect_ok(t, err, label, loc) or_return
	if texels != nil {
		region := mln_gfx.texture_region_whole(size)
		expect_ok(t, mln_gfx.gpu_write_texture(&gpu.gpu, id, region, texels), label, loc) or_return
		expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), label, loc) or_return
	}
	return id, true
}

@(private = "file")
expect_texels :: proc(
	t: ^testing.T,
	gpu: ^Vulkan_Gpu,
	texture: mln_gfx.Texture_Id,
	size: mln_gfx.Size,
	expected: []u8,
	loc := #caller_location,
) {
	region := mln_gfx.texture_region_whole(size)
	texels, err := mln_gfx.read_texels(&gpu.gpu, texture, region, context.temp_allocator)
	if !expect_ok(t, err, "the readback", loc) do return
	testing.expectf(t, slice.equal(texels[:], expected), "%v, not %v", texels, expected, loc = loc)
}

@(private = "file")
timeline_make :: proc(t: ^testing.T, vulkan: ^Vulkan_Device, initial_value: u64) -> (semaphore: vk.Semaphore) {
	type_info := vk.SemaphoreTypeCreateInfo {
		sType         = .SEMAPHORE_TYPE_CREATE_INFO,
		semaphoreType = .TIMELINE,
		initialValue  = initial_value,
	}
	info := vk.SemaphoreCreateInfo {
		sType = .SEMAPHORE_CREATE_INFO,
		pNext = &type_info,
	}
	testing.expect_value(t, vulkan.CreateSemaphore(vulkan.handle, &info, nil, &semaphore), vk.Result.SUCCESS)
	return semaphore
}

@(test)
tests__gpu_test__backends_on_one_device_share_their_pipeline_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	first, first_err := vulkan_gpu_make(&device)
	if !expect_ok(t, first_err, "the first Gpu") do return
	defer vulkan_gpu_destroy(&first)
	second, second_err := vulkan_gpu_make(&device)
	if !expect_ok(t, second_err, "the second Gpu") do return
	defer vulkan_gpu_destroy(&second)
	testing.expect(t, first.pipeline_cache != 0)
	testing.expect_value(t, first.pipeline_cache, second.pipeline_cache)
}

// What `vulkan_gpu_destroy_later` destroys waits for the next flush, or goes with the
// `Gpu`.
@(test)
tests__gpu_test__destroy_later_waits_for_the_next_submit :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	gpu, err := vulkan_gpu_make(&device)
	if !expect_ok(t, err, "the Gpu") do return
	destroyed := 0
	count :: proc(destroyed: ^int) -> Destroy_Task {
		return support.task_make(destroyed, proc(destroyed: ^^int, _: ^Vulkan_Device) {destroyed^^ += 1})
	}
	vulkan_gpu_destroy_later(&gpu, count(&destroyed))
	testing.expect(t, destroyed == 0, "before the flush")
	expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), "the flush")
	testing.expect(t, destroyed == 1, "after the flush")
	vulkan_gpu_destroy_later(&gpu, count(&destroyed))
	vulkan_gpu_destroy(&gpu)
	testing.expect(t, destroyed == 2, "with the Gpu")
}

// An image of another queue family is acquired by a pass that loads it, and by a
// readback, and released after each flush that draws into it; a semaphore that a flush
// signals reaches its value once the flush is done.
@(test)
tests__gpu_test__imported_images_go_to_their_queue_family_and_signal :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	gpu, err := vulkan_gpu_make(&device)
	if !expect_ok(t, err, "the Gpu") do return
	defer vulkan_gpu_destroy(&gpu)
	size := mln_gfx.Size{4, 4}
	desc := mln_gfx.Texture_Desc {
		label = "native",
		size = size,
		format = .Rgba8_Unorm,
		usage = {render_target = true, copy_src = true},
		sample_count = 1,
	}
	owned: mln_gfx.Texture_Id
	owned, err = mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
	if !expect_ok(t, err, "the texture") do return
	imported, _ := vulkan_gpu_as_imported(&gpu, owned)
	imported.release_to = vk.QUEUE_FAMILY_EXTERNAL
	sampled := imported
	sampled.usage.sampled = true
	_, err = vulkan_gpu_import_image(&gpu, sampled)
	_, invalid := err.(mln_gfx.Gpu_Error_Invalid)
	testing.expect(t, invalid, "no draw acquires it")
	external: mln_gfx.Texture_Id
	external, err = vulkan_gpu_import_image(&gpu, imported)
	if !expect_ok(t, err, "the import") do return

	passes :: proc(
		gpu: ^Vulkan_Gpu,
		external: mln_gfx.Texture_Id,
		loads: []mln_gfx.Load_Op(mln_gfx.Rgba),
	) -> mln_gfx.Gpu_Error {
		for load in loads {
			pass := mln_gfx.Pass_Desc {
				label = "external",
				color = mln_gfx.Color_Attachment{texture = external, load = load},
			}
			mln_gfx.gpu_begin_pass(&gpu.gpu, &pass) or_return
			mln_gfx.gpu_end_pass(&gpu.gpu) or_return
		}
		return mln_gfx.gpu_flush(&gpu.gpu, .No)
	}
	load := mln_gfx.Load_Op(mln_gfx.Rgba)(mln_gfx.Load_Op_Load{})
	expect_ok(t, passes(&gpu, external, {mln_gfx.Rgba{1, 0, 0, 1}}), "a pass that clears")
	expect_ok(t, passes(&gpu, external, {load, load}), "passes that load")
	red := [4]u8{255, 0, 0, 255}
	expect_texels(t, &gpu, external, size, slice.repeat(red[:], 16, context.temp_allocator))

	vulkan := &device.shared.device
	timeline := timeline_make(t, vulkan, 0)
	vulkan_gpu_signal_after_next_submit(&gpu, timeline, 7)
	expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .No), "the flush")
	value := u64(7)
	wait := vk.SemaphoreWaitInfo {
		sType          = .SEMAPHORE_WAIT_INFO,
		semaphoreCount = 1,
		pSemaphores    = &timeline,
		pValues        = &value,
	}
	testing.expect_value(t, vulkan.WaitSemaphores(vulkan.handle, &wait, max(u64)), vk.Result.SUCCESS)
	expect_ok(t, vulkan_gpu_wait_before_using(&gpu, external, timeline, 7, {.ALL_COMMANDS}), "the wait")
	expect_ok(t, passes(&gpu, external, {load}), "a flush that waits for the signal")
	expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), "the flushes")
	vulkan.DestroySemaphore(vulkan.handle, timeline, nil)
}

@(test)
tests__gpu_test__dynamic_images_copy_the_producers_rows_in_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	gpu, err := vulkan_gpu_make(&device)
	if !expect_ok(t, err, "the Gpu") do return
	defer vulkan_gpu_destroy(&gpu)
	size := mln_gfx.Size{2, 2}
	texels := [16]u8{1, 2, 3, 4, 11, 22, 33, 44, 55, 66, 77, 88, 91, 92, 93, 255}
	src := sampled_texture(t, &gpu, "image", size, texels[:]) or_else {}
	original, found := vulkan_gpu_as_imported(&gpu, src)
	if !testing.expect(t, found) do return
	commands, commands_err := vulkan_gpu_begin_recording(&gpu)
	if !expect_ok(t, commands_err, "the commands") do return
	transition_image(
		&device.shared.device,
		commands,
		original.image,
		COLOR_LEVEL,
		{
			old_layout = original.layout,
			new_layout = .TRANSFER_SRC_OPTIMAL,
			src_access = {.TRANSFER_WRITE},
			dst_access = {.TRANSFER_READ},
			src_stage = {.TRANSFER},
			dst_stage = {.TRANSFER},
		},
	)
	expect_ok(t, vulkan_gpu_submit_recording(&gpu, commands), "the transition")
	expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), "the flush")
	source := vulkan_image_publish(vulkan_image_make(&device, original.image, size, nil))
	dest := sampled_texture(t, &gpu, "copy", size) or_else {}
	copies := [1]mln_gfx.Texture_Copy{{source = mln_gfx.texture_region_whole(size)}}
	expect_ok(t, mln_gfx.gpu_write_texture_from_gpu(&gpu.gpu, dest, source, copies[:]), "the copy")
	support.arc_release(source)
	expect_texels(t, &gpu, dest, size, texels[:])
}

@(test)
tests__gpu_test__allocated_vulkan_image_with_layout_and_timeline_sync_copies_and_signals_release :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	vulkan := &device.shared.device
	gpu, err := vulkan_gpu_make(&device)
	if !expect_ok(t, err, "the Gpu") do return
	defer vulkan_gpu_destroy(&gpu)
	size := mln_gfx.Size{2, 2}
	texels := [16]u8{10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255, 100, 110, 120, 255}

	allocated, allocated_err := allocated_image_make(&device, size)
	if !testing.expect_value(t, allocated_err, nil) do return
	defer allocated_image_destroy(&allocated)
	testing.expect_value(t, ALLOCATED_IMAGE_INITIAL_LAYOUT, vk.ImageLayout.UNDEFINED)
	// Fills the image from a texture, and leaves it in `GENERAL` layout.
	seed := sampled_texture(t, &gpu, "seed", size, texels[:]) or_else {}
	seed_imported, found := vulkan_gpu_as_imported(&gpu, seed)
	if !testing.expect(t, found) do return
	commands, commands_err := vulkan_gpu_begin_recording(&gpu)
	if !expect_ok(t, commands_err, "the commands") do return
	image := allocated_image_image(&allocated)
	transition_image(
		vulkan,
		commands,
		seed_imported.image,
		COLOR_LEVEL,
		{
			old_layout = seed_imported.layout,
			new_layout = .TRANSFER_SRC_OPTIMAL,
			src_access = {.TRANSFER_WRITE},
			dst_access = {.TRANSFER_READ},
			src_stage = {.TRANSFER},
			dst_stage = {.TRANSFER},
		},
	)
	transition_image(
		vulkan,
		commands,
		image,
		COLOR_LEVEL,
		{
			new_layout = .TRANSFER_DST_OPTIMAL,
			dst_access = {.TRANSFER_WRITE},
			src_stage = {.TOP_OF_PIPE},
			dst_stage = {.TRANSFER},
		},
	)
	layers := vk.ImageSubresourceLayers {
		aspectMask = {.COLOR},
		layerCount = 1,
	}
	region := vk.ImageCopy {
		srcSubresource = layers,
		dstSubresource = layers,
		extent         = {size.width, size.height, 1},
	}
	vulkan.CmdCopyImage(commands, seed_imported.image, .TRANSFER_SRC_OPTIMAL, image, .TRANSFER_DST_OPTIMAL, 1, &region)
	transition_image(
		vulkan,
		commands,
		image,
		COLOR_LEVEL,
		{
			old_layout = .TRANSFER_DST_OPTIMAL,
			new_layout = .GENERAL,
			src_access = {.TRANSFER_WRITE},
			dst_access = {.MEMORY_READ},
			src_stage = {.TRANSFER},
			dst_stage = {.ALL_COMMANDS},
		},
	)
	expect_ok(t, vulkan_gpu_submit_recording(&gpu, commands), "the copy into the image")
	expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), "the flush")

	ready: Vulkan_Ready
	timeline: vk.Semaphore
	if .Timeline_Semaphores in device.shared.features {
		timeline = timeline_make(t, vulkan, 1)
		ready = Vulkan_Ready_Timeline_Semaphore{timeline, 1}
	}
	released := false
	Owner :: struct {
		released: ^bool,
	}
	owner := support.arc_erased_create(
		support.erased_make(Owner{&released}, proc(self: ^Owner) {self.released^ = true}),
	)
	source := mln_gfx.gpu_image_with_owner(allocated_image_as_frame(&allocated, .GENERAL, ready), owner)
	dest := sampled_texture(t, &gpu, "copy", size) or_else {}
	copies := [1]mln_gfx.Texture_Copy{{source = mln_gfx.texture_region_whole(size)}}
	expect_ok(t, mln_gfx.gpu_write_texture_from_gpu(&gpu.gpu, dest, source, copies[:]), "the copy")
	support.arc_release(source)
	expect_texels(t, &gpu, dest, size, texels[:])
	expect_ok(t, mln_gfx.gpu_flush(&gpu.gpu, .Until_Done), "the last flush")
	testing.expect(t, released)
	vulkan.DestroySemaphore(vulkan.handle, timeline, nil)
}
