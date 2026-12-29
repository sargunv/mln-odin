#+test
#+private file
package mln_ffi_runtime_tests_integration

// The depth images of rings on Vulkan.

@(require) import "core:fmt" // feature: vulkan
@(require) import "core:log" // feature: vulkan
@(require) import "core:slice" // feature: vulkan
@(require) import "core:testing" // feature: vulkan
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
@(require) import mln_engine "mln:engine" // feature: vulkan
@(require) import mln_runtime "mln:ffi/runtime" // feature: vulkan
@(require) import mln_gfx "mln:gfx" // feature: vulkan
@(require) import "mln:support" // feature: vulkan
@(require) import "mln:support/testkit" // feature: vulkan
@(require) import vk "vendor:vulkan" // feature: vulkan

when mln_runtime.HAS_VULKAN {
	COLOR :: vk.Format.R8G8B8A8_UNORM

	// `DEPTH_SIZE`, which the backends take as gfx's.
	RING_SIZE :: mln_gfx.Size{DEPTH_SIZE.width, DEPTH_SIZE.height}

	// The depth of `image`, of `format` and in `layout`, at each pixel, row by row from the
	// top, in temp memory. With `external`, the copy first acquires the image from
	// `VK_QUEUE_FAMILY_EXTERNAL`, which an exported ring releases its images to.
	read_depth :: proc(
		host_: ^Vulkan_Host,
		image: vk.Image,
		format: vk.Format,
		layout: vk.ImageLayout,
		external: bool,
	) -> []f64 {
		size := vk.DeviceSize(RING_SIZE.width * RING_SIZE.height * 4)
		buffer := vulkan_host_buffer(host_, size, {.HOST_VISIBLE, .HOST_COHERENT})
		Copy :: struct {
			barrier: vk.ImageMemoryBarrier,
			buffer:  vk.Buffer,
		}
		copy_ := Copy {
			barrier = {
				sType = .IMAGE_MEMORY_BARRIER,
				dstAccessMask = {.TRANSFER_READ},
				oldLayout = layout,
				newLayout = layout,
				srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
				dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
				image = image,
				subresourceRange = {aspectMask = {.DEPTH, .STENCIL}, levelCount = 1, layerCount = 1},
			},
			buffer = buffer.buffer,
		}
		if external {
			copy_.barrier.srcQueueFamilyIndex = vk.QUEUE_FAMILY_EXTERNAL
			copy_.barrier.dstQueueFamilyIndex = mln_vulkan.device_raw(&host_.device).queue_family_index
		}
		fence := vulkan_host_submit(
			host_,
			&copy_,
			proc(vulkan: ^mln_vulkan.Vulkan_Device, commands: vk.CommandBuffer, copy_: ^Copy) {
				vulkan.CmdPipelineBarrier(commands, {.TOP_OF_PIPE}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &copy_.barrier)
				region := vk.BufferImageCopy {
					imageSubresource = {aspectMask = {.DEPTH}, layerCount = 1},
					imageExtent = {RING_SIZE.width, RING_SIZE.height, 1},
				}
				vulkan.CmdCopyImageToBuffer(
					commands,
					copy_.barrier.image,
					copy_.barrier.newLayout,
					copy_.buffer,
					1,
					&region,
				)
			},
		)
		vulkan := mln_vulkan.device_vulkan(&host_.device)
		vulkan_expect(vulkan.WaitForFences(vulkan.handle, 1, &fence, true, max(u64)))
		mapped: rawptr
		vulkan_expect(vulkan.MapMemory(vulkan.handle, buffer.memory, 0, size, {}, &mapped))
		defer vulkan.UnmapMemory(vulkan.handle, buffer.memory)
		words := slice.from_ptr((^u32)(mapped), int(RING_SIZE.width * RING_SIZE.height))
		depths := make([]f64, len(words), context.temp_allocator)
		for word, i in words {
			if format == .D32_SFLOAT_S8_UINT {
				depths[i] = f64(transmute(f32)word)
			} else {
				// The depth is the low 24 bits of the word.
				depths[i] = f64(word & 0x00ff_ffff) / 0x00ff_ffff
			}
		}
		return depths
	}

	// A borrowed ring's depth images get the frame's depth, which the frame's projection
	// predicts.
	@(test)
	frame_depth__vulkan__a_borrowed_rings_depth_images_hold_the_frames_depth :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, host_, has_device := vulkan_host_make()
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		defer vulkan_host_destroy(&host_)
		FORMAT :: vk.Format.D32_SFLOAT_S8_UINT
		LAYOUT :: vk.ImageLayout.TRANSFER_SRC_OPTIMAL
		properties: vk.FormatProperties
		mln_vulkan.device_vulkan_instance(&host_.device).GetPhysicalDeviceFormatProperties(
			mln_vulkan.device_raw(&host_.device).physical_device,
			FORMAT,
			&properties,
		)
		if .DEPTH_STENCIL_ATTACHMENT not_in properties.optimalTilingFeatures {
			log.infof("skipped: the Vulkan device draws no depth into %v", FORMAT)
			return
		}
		colors := make([dynamic]mln_vulkan.Borrowed_Image, support.process_allocator())
		depths := make([dynamic]mln_vulkan.Borrowed_Image, support.process_allocator())
		Env :: struct {
			t:      ^testing.T,
			host:   ^Vulkan_Host,
			depths: [2]vk.Image,
		}
		env := Env {
			t    = t,
			host = &host_,
		}
		for &depth in env.depths {
			append(&colors, vulkan_host_image(&host_, RING_SIZE, COLOR, {.COLOR_ATTACHMENT}, {.COLOR}))
			made := vulkan_host_image(&host_, RING_SIZE, FORMAT, {.DEPTH_STENCIL_ATTACHMENT}, {.DEPTH, .STENCIL})
			append(&depths, made)
			depth = made.image
		}
		target := mln_engine.Map_Target_Borrowed {
			size                = DEPTH_SIZE,
			ring                = mln_engine.borrowed_ring_vulkan(
				{
					images = colors,
					size = RING_SIZE,
					format = COLOR,
					final_layout = LAYOUT,
					owner = .Graphics_Queue,
					depth = mln_vulkan.Borrowed_Depth{images = depths, format = FORMAT, final_layout = LAYOUT},
				},
			),
			device              = mln_engine.target_device_clone(&device),
			producer_sync_kinds = {.Cpu_Complete},
		}
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		check_frame_depth(
			t,
			&runtime_,
			"a Vulkan ring",
			target,
			.Zero_To_One,
			nil,
			&env,
			proc(env: ^Env, frame: ^mln_runtime.Acquired_Frame) -> []f64 {
				texture := mln_runtime.acquired_frame_texture(frame)
				depth, has_depth := &texture.depth.?
				fmt.assertf(has_depth, "the frame has no depth image: %v", texture^)
				native, is_vulkan := depth.texture.(mln_gfx.Native_Texture_Vulkan)
				fmt.assertf(is_vulkan, "the frame has no Vulkan depth image: %v", texture^)
				image := env.depths[frame.frame.slot]
				testing.expect_value(env.t, native.image, u64(image))
				return read_depth(env.host, image, FORMAT, LAYOUT, false)
			},
		)
	}

	// Free it with `mln_engine.map_target_destroy`, or give it to an attach.
	opaque_target :: proc(device: ^mln_engine.Target_Device, depth: int, keep_depth: bool) -> mln_engine.Map_Target {
		return mln_engine.Map_Target_Exported {
			size = DEPTH_SIZE,
			ring = {
				depth = depth,
				kinds = {.Opaque_Fd},
				dma_buf_formats = make([dynamic]mln_gfx.Dma_Buf_Format, support.process_allocator()),
				keep_depth = keep_depth,
			},
			device = mln_engine.target_device_clone(device),
			producer_sync_kinds = {.Cpu_Complete},
		}
	}

	// An exported ring that keeps depth hands out each frame's depth image on the device,
	// and its memory as an opaque file descriptor.
	@(test)
	frame_depth__vulkan__an_exported_ring_keeps_the_frames_depth :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, host_, has_device := vulkan_host_make()
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		defer vulkan_host_destroy(&host_)
		if .Opaque_Fd not_in mln_vulkan.device_depth_export_kinds(&host_.device) {
			log.info("skipped: the Vulkan device exports no depth images")
			return
		}
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		Env :: struct {
			t:    ^testing.T,
			host: ^Vulkan_Host,
		}
		env := Env{t, &host_}
		check_frame_depth(
			t,
			&runtime_,
			"a Vulkan exported ring",
			opaque_target(&device, 2, true),
			.Zero_To_One,
			nil,
			&env,
			proc(env: ^Env, frame: ^mln_runtime.Acquired_Frame) -> []f64 {
				depth, has_depth := &mln_runtime.acquired_frame_texture(frame).depth.?
				fmt.assertf(has_depth, "the frame keeps its depth")
				export, has_export := &depth.export.?
				fmt.assertf(has_export, "the frame shares no depth memory: %v", depth^)
				opaque, is_opaque := export.(mln_gfx.Exported_Image_Opaque_Fd)
				fmt.assertf(is_opaque, "the frame's depth memory is no opaque descriptor: %v", depth^)
				testing.expect(env.t, opaque.dedicated && opaque.allocation_size > 0)
				testing.expect(env.t, opaque.fd.raw >= 0)
				native, is_vulkan := depth.texture.(mln_gfx.Native_Texture_Vulkan)
				fmt.assertf(is_vulkan, "the frame has no depth image on the device: %v", depth^)
				testing.expect_value(env.t, vk.ImageLayout(native.layout), vk.ImageLayout.GENERAL)
				return read_depth(env.host, vk.Image(native.image), vk.Format(native.format), .GENERAL, true)
			},
		)
	}

	// An exported ring keeps no depth unless it is asked to.
	@(test)
	frame_depth__vulkan__an_exported_ring_keeps_no_depth_by_default :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, has_device := device_of(.Vulkan)
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		if .Opaque_Fd not_in mln_engine.target_device_export_kinds(&device) {
			log.info("skipped: the Vulkan device exports no opaque memory")
			return
		}
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := depth_map(&runtime_, false)
		defer mln_runtime.map_destroy(&map_)
		session := attach_target(&map_, opaque_target(&device, 1, false))
		defer session_destroy(&session)
		frame := loaded_frame(&session)
		texture := mln_runtime.acquired_frame_texture(&frame)
		testing.expect(t, texture.depth == nil)
		native, has_native := texture.native.?
		testing.expect(t, has_native)
		_, is_vulkan := native.(mln_engine.Frame_Texture_Kind_Vulkan)
		testing.expect(t, is_vulkan)
		mln_runtime.acquired_frame_destroy(&frame)
		wait(command(&session.map_, mln_runtime.map_detach_target))
	}
}
