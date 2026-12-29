#+test
#+private file
package mln_ffi_c

@(require) import "core:testing" // feature: vulkan
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
@(require) import mln_engine "mln:engine" // feature: vulkan
@(require) import "mln:support/testkit" // feature: vulkan
@(require) import vk "vendor:vulkan" // feature: vulkan

when BACKEND_VULKAN && FEATURE_LAYER_RASTER {
	@(test)
	dynamic_images__tests__vulkan_gpu_texture_create_and_publish :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, device_ok := create_device(.VULKAN)
		if !device_ok {
			testkit.require_vulkan(t, true, "no Vulkan device")
			return
		}
		tex := create_gpu_texture(device, 4, 4)
		info, info_err := texture_info(tex, .VULKAN)
		if !testing.expect_value(t, info_err, mln_status.OK) do return
		// `kind == VULKAN`.
		vulkan := info.data.vulkan
		testing.expect(t, vulkan.image != 0)
		testing.expect(t, vulkan.image_view != 0)
		testing.expect_value(t, vulkan.initial_layout, 0)

		native, native_err := get(device)
		if !testing.expect(t, native_err == nil) do return
		clear_to_green(t, &native, vk.Image(vulkan.image))
		mln_engine.target_device_destroy(&native)
		publish_render_and_release_texture(t, device, tex, 'v')
	}

	// Takes the image from UNDEFINED to GENERAL and clears it, as its producer must
	// before frames sample it.
	clear_to_green :: proc(t: ^testing.T, native: ^mln_engine.Target_Device, image: vk.Image) {
		device, is_vulkan := &native.(mln_engine.Target_Device_Vulkan)
		if !testing.expect(t, is_vulkan) do return
		vulkan := mln_vulkan.device_vulkan(device)
		pool_info := vk.CommandPoolCreateInfo {
			sType            = .COMMAND_POOL_CREATE_INFO,
			flags            = {.TRANSIENT},
			queueFamilyIndex = mln_vulkan.device_raw(device).queue_family_index,
		}
		pool: vk.CommandPool
		created := vulkan.CreateCommandPool(vulkan.handle, &pool_info, nil, &pool)
		if !testing.expect_value(t, created, vk.Result.SUCCESS) do return
		defer vulkan.DestroyCommandPool(vulkan.handle, pool, nil)
		allocate_info := vk.CommandBufferAllocateInfo {
			sType              = .COMMAND_BUFFER_ALLOCATE_INFO,
			commandPool        = pool,
			level              = .PRIMARY,
			commandBufferCount = 1,
		}
		commands: vk.CommandBuffer
		allocated := vulkan.AllocateCommandBuffers(vulkan.handle, &allocate_info, &commands)
		if !testing.expect_value(t, allocated, vk.Result.SUCCESS) do return
		begin_info := vk.CommandBufferBeginInfo {
			sType = .COMMAND_BUFFER_BEGIN_INFO,
			flags = {.ONE_TIME_SUBMIT},
		}
		testing.expect_value(t, vulkan.BeginCommandBuffer(commands, &begin_info), vk.Result.SUCCESS)
		range := vk.ImageSubresourceRange {
			aspectMask = {.COLOR},
			levelCount = 1,
			layerCount = 1,
		}
		barrier := vk.ImageMemoryBarrier {
			sType               = .IMAGE_MEMORY_BARRIER,
			dstAccessMask       = {.TRANSFER_WRITE},
			oldLayout           = .UNDEFINED,
			newLayout           = .GENERAL,
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			image               = image,
			subresourceRange    = range,
		}
		vulkan.CmdPipelineBarrier(commands, {.TOP_OF_PIPE}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &barrier)
		green := vk.ClearColorValue {
			float32 = {0, 1, 0, 1},
		}
		clear_color_image := vk.ProcCmdClearColorImage(
			mln_vulkan.device_raw(device).get_device_proc_addr(vulkan.handle, "vkCmdClearColorImage"),
		)
		if !testing.expect(t, clear_color_image != nil) do return
		clear_color_image(commands, image, .GENERAL, &green, 1, &range)
		barrier.srcAccessMask, barrier.dstAccessMask = {.TRANSFER_WRITE}, {.TRANSFER_READ}
		barrier.oldLayout = .GENERAL
		vulkan.CmdPipelineBarrier(commands, {.TRANSFER}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &barrier)
		testing.expect_value(t, vulkan.EndCommandBuffer(commands), vk.Result.SUCCESS)
		submit := vk.SubmitInfo {
			sType              = .SUBMIT_INFO,
			commandBufferCount = 1,
			pCommandBuffers    = &commands,
		}
		queue, result := mln_vulkan.device_begin_queue(device)
		if result == .SUCCESS {
			result = vulkan.QueueSubmit(queue, 1, &submit, 0)
			if result == .SUCCESS {
				result = vulkan.QueueWaitIdle(queue)
			}
			result = mln_vulkan.device_end_queue(device, result)
		}
		testing.expect_value(t, result, vk.Result.SUCCESS)
	}
}
