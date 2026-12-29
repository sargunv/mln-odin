#+test
package mln_backends_vulkan

import "core:testing"
import "mln:support/testkit"
import gpu_allocator "mln:third_party/gpu_allocator"
import vk "vendor:vulkan"

@(test)
port__bytes_cross_the_gpus_memory_through_buffers_and_an_image :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	vulkan := device_vulkan(&device)
	memory := memory_allocator_make(&device)
	defer gpu_allocator.allocator_destroy(&memory)

	SIDE :: 16
	BYTES :: SIDE * SIDE * 4
	Copies :: struct {
		upload, local, readback: Buffer_Allocation,
		image:                   Image_Allocation,
	}
	copies: Copies
	defer for buffer in ([]^Buffer_Allocation{&copies.upload, &copies.local, &copies.readback}) {
		buffer_allocation_destroy(buffer, vulkan, &memory)
	}
	ok: bool
	copies.upload, ok = buffer_allocation_make(vulkan, &memory, BYTES, {.TRANSFER_SRC}, .Cpu_To_Gpu, "upload")
	if !testing.expect(t, ok) do return
	copies.local, ok = buffer_allocation_make(
		vulkan,
		&memory,
		BYTES,
		{.TRANSFER_SRC, .TRANSFER_DST},
		.Gpu_Only,
		"local",
	)
	if !testing.expect(t, ok) do return
	copies.readback, ok = buffer_allocation_make(vulkan, &memory, BYTES, {.TRANSFER_DST}, .Gpu_To_Cpu, "readback")
	if !testing.expect(t, ok) do return
	info := image_info_2d({SIDE, SIDE}, .R8G8B8A8_UNORM, {.TRANSFER_SRC, .TRANSFER_DST, .SAMPLED, .COLOR_ATTACHMENT})
	info.mipLevels = 5
	copies.image, ok = image_allocation_make(vulkan, &memory, info, .Gpu_Only, "image")
	if !testing.expect(t, ok) do return
	defer image_allocation_destroy(&copies.image, vulkan, &memory)
	testing.expect(t, image_allocation_create_view(&copies.image, vulkan, .R8G8B8A8_UNORM, {.COLOR}, 5))
	testing.expect(t, copies.image.level_view != 0)
	testing.expect_value(t, image_allocation_level_view(&copies.image), copies.image.level_view)
	device_set_debug_name(&device, .IMAGE, u64(copies.image.image), "a test's image")

	for i in 0 ..< BYTES {
		copies.upload.mapped_buffer[i] = u8(i * 7)
	}
	run_commands(t, &device, &copies, proc(vulkan: ^Vulkan_Device, commands: vk.CommandBuffer, copies: ^Copies) {
		whole := vk.BufferCopy {
			size = BYTES,
		}
		vulkan.CmdCopyBuffer(commands, copies.upload.buffer, copies.local.buffer, 1, &whole)
		written := vk.MemoryBarrier {
			sType         = .MEMORY_BARRIER,
			srcAccessMask = {.TRANSFER_WRITE},
			dstAccessMask = {.TRANSFER_READ},
		}
		vulkan.CmdPipelineBarrier(commands, {.TRANSFER}, {.TRANSFER}, {}, 1, &written, 0, nil, 0, nil)
		range := vk.ImageSubresourceRange {
			aspectMask = {.COLOR},
			levelCount = 5,
			layerCount = 1,
		}
		image := copies.image.image
		transition_image(
			vulkan,
			commands,
			image,
			range,
			{
				old_layout = .UNDEFINED,
				new_layout = .TRANSFER_DST_OPTIMAL,
				dst_access = {.TRANSFER_WRITE},
				src_stage = {.TOP_OF_PIPE},
				dst_stage = {.TRANSFER},
			},
		)
		region := vk.BufferImageCopy {
			imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
			imageExtent = {SIDE, SIDE, 1},
		}
		vulkan.CmdCopyBufferToImage(commands, copies.local.buffer, image, .TRANSFER_DST_OPTIMAL, 1, &region)
		transition_image(
			vulkan,
			commands,
			image,
			range,
			{
				old_layout = .TRANSFER_DST_OPTIMAL,
				new_layout = .TRANSFER_SRC_OPTIMAL,
				src_access = {.TRANSFER_WRITE},
				dst_access = {.TRANSFER_READ},
				src_stage = {.TRANSFER},
				dst_stage = {.TRANSFER},
			},
		)
		vulkan.CmdCopyImageToBuffer(commands, image, .TRANSFER_SRC_OPTIMAL, copies.readback.buffer, 1, &region)
		written.dstAccessMask = {.HOST_READ}
		vulkan.CmdPipelineBarrier(commands, {.TRANSFER}, {.HOST}, {}, 1, &written, 0, nil, 0, nil)
	})
	wrong := 0
	for i in 0 ..< BYTES {
		if copies.readback.mapped_buffer[i] != u8(i * 7) {
			wrong += 1
		}
	}
	testing.expect_value(t, wrong, 0)
}

@(test)
port__only_the_gpus_memory_is_not_mapped :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	vulkan := device_vulkan(&device)
	memory := memory_allocator_make(&device)
	defer gpu_allocator.allocator_destroy(&memory)
	for location in ([]gpu_allocator.Memory_Location{.Gpu_Only, .Cpu_To_Gpu, .Gpu_To_Cpu}) {
		// An empty buffer is one of a byte.
		for size in ([]int{0, 100, 300 << 20}) {
			buffer, ok := buffer_allocation_make(vulkan, &memory, size, {.VERTEX_BUFFER}, location, "a test's")
			testing.expectf(t, ok, "%v of %v", size, location)
			testing.expect(t, location == .Gpu_Only || buffer.mapped_buffer != nil)
			if ok {
				buffer_allocation_destroy(&buffer, vulkan, &memory)
				testing.expect_value(t, buffer, Buffer_Allocation{})
			}
		}
	}
}

@(test)
port__an_image_without_mips_has_one_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_device := test_device(t)
	if !has_device do return
	defer finish_device(t, &device)
	vulkan := device_vulkan(&device)
	memory := memory_allocator_make(&device)
	defer gpu_allocator.allocator_destroy(&memory)
	for format in device_depth_stencil_formats(&device) {
		vk_format := depth_vk_format(format)
		image, ok := image_allocation_make(
			vulkan,
			&memory,
			image_info_2d({64, 32}, vk_format, {.DEPTH_STENCIL_ATTACHMENT}),
			.Gpu_Only,
			"depth",
		)
		if !testing.expect(t, ok) do return
		defer image_allocation_destroy(&image, vulkan, &memory)
		testing.expect(t, image_allocation_create_view(&image, vulkan, vk_format, {.DEPTH, .STENCIL}, 1))
		testing.expect(t, image.image_view != 0)
		testing.expect_value(t, image_allocation_level_view(&image), image.image_view)
	}
}
