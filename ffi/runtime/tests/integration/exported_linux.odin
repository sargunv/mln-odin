#+build linux
#+test
#+private file
package mln_ffi_runtime_tests_integration

// The images of exported rings as a host on Linux reads them: dmabufs that it maps, and
// opaque file descriptors that another device of the driver imports.
//
// What exported_android.odin uses of this file is private to the package.

import "core:fmt"
@(require) import "core:log" // feature: vulkan
import "core:sys/posix"
import "core:testing"
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"
@(require) import vk "vendor:vulkan" // feature: vulkan

RED :: [4]u8{255, 0, 0, 255}
BLUE :: [4]u8{0, 0, 255, 255}

PRODUCER :: mln_gfx.Sync_Kinds{.Sync_Fd, .Cpu_Complete}

// The pixel of a frame's linear ABGR8888 dmabuf at `x`, `y` from its first row. It maps the
// dmabuf, which the frame keeps.
dma_buf_pixel :: proc(frame: ^mln_runtime.Acquired_Frame, x, y: u32, loc := #caller_location) -> (pixel_: [4]u8) {
	size, image := exported_image(frame, loc)
	dma_buf, is_dma_buf := &image.(mln_gfx.Exported_Image_Dma_Buf)
	fmt.assertf(is_dma_buf, "the frame has no dmabuf", loc = loc)
	plane := &dma_buf.planes[0]
	length := uint(plane.offset) + uint(plane.stride) * uint(size.height)
	data := posix.mmap(nil, length, {.READ}, {.SHARED}, plane.fd.raw, 0)
	fmt.assertf(data != posix.MAP_FAILED, "the dmabuf maps", loc = loc)
	defer posix.munmap(data, length)
	bytes := ([^]u8)(data)[:length]
	offset := int(plane.offset) + int(y) * int(plane.stride) + int(x) * 4
	copy(pixel_[:], bytes[offset:offset + 4])
	return pixel_
}

// The center pixel of a frame's linear ABGR8888 dmabuf.
dma_buf_center :: proc(t: ^testing.T, frame: ^mln_runtime.Acquired_Frame, loc := #caller_location) -> [4]u8 {
	size, image := exported_image(frame, loc)
	dma_buf, is_dma_buf := &image.(mln_gfx.Exported_Image_Dma_Buf)
	fmt.assertf(is_dma_buf, "the frame has no dmabuf", loc = loc)
	testing.expect_value(t, dma_buf.fourcc, ABGR8888, loc = loc)
	testing.expect_value(t, dma_buf.modifier, LINEAR, loc = loc)
	testing.expect_value(t, len(dma_buf.planes), 1, loc = loc)
	fd, has_fd := mln_runtime.acquired_frame_dma_buf_plane_fd(frame, 0)
	testing.expect(t, has_fd && fd == dma_buf.planes[0].fd.raw, "dmabuf plane 0 fd", loc = loc)
	_, has_second := mln_runtime.acquired_frame_dma_buf_plane_fd(frame, 1)
	testing.expect(t, !has_second, loc = loc)
	_, has_opaque := mln_runtime.acquired_frame_opaque_fd(frame)
	testing.expect(t, !has_opaque, loc = loc)
	testing.expect(t, dma_buf.planes[0].stride >= size.width * 4, loc = loc)
	return dma_buf_pixel(frame, size.width / 2, size.height / 2, loc)
}

// Whether `sync_` names a sync file, rather than a frame that is done already.
@(private = "package")
names_sync_file :: proc(sync_: mln_gfx.Gpu_Sync) -> bool {
	return sync_.kind == .Sync_Fd && i64(sync_.handle) >= 0
}

// Waits for a frame's producer sync file, if it has one.
@(private = "package")
wait_for_producer :: proc(t: ^testing.T, frame: ^mln_runtime.Acquired_Frame, loc := #caller_location) {
	if !names_sync_file(mln_runtime.acquired_frame_producer_sync(frame)) {
		return
	}
	fd, has_fd := mln_runtime.acquired_frame_producer_sync_fd(frame)
	fmt.assertf(has_fd, "producer sync fd", loc = loc)
	waiting := posix.pollfd {
		fd     = fd,
		events = {.IN},
	}
	testing.expect(t, posix.poll(&waiting, 1, 10_000) == 1, "the frame's sync file signals", loc = loc)
}

// A copy of a live descriptor, which the caller closes.
@(private = "package")
duplicate :: proc(fd: platform.FD, loc := #caller_location) -> platform.FD {
	copy_ := posix.dup(fd)
	fmt.assertf(copy_ >= 0, "dup", loc = loc)
	return copy_
}

@(test)
exported__linux__a_dma_buf_ring_renders_into_buffers_that_the_host_maps :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	sessions := sessions_exporting(&runtime_, .Dma_Buf, PRODUCER)
	defer delete(sessions, support.process_allocator())
	for &entry in sessions {
		session := &entry.session
		defer session_destroy(session)
		capabilities, capabilities_err := mln_runtime.map_render_capabilities(session)
		expect_ok(capabilities_err)
		testing.expect_value(t, capabilities.export_kind, mln_gfx.Export_Kind.Dma_Buf)
		for token in 1 ..= u64(2 * DEPTH) {
			frame := render_and_acquire(session, token)
			sync_ := mln_runtime.acquired_frame_producer_sync(&frame)
			testing.expect_value(t, capabilities.producer_sync_kind, sync_.kind)
			wait_for_producer(t, &frame)
			center := dma_buf_center(t, &frame)
			testing.expectf(t, center == RED, "%v: %v", entry.backend, center)
			// A host that takes sync files hands back one of its own: here a copy of the
			// frame's, which has signaled.
			consumer := mln_gfx.Consumer_Sync {
				sync = {kind = .Cpu_Complete},
			}
			if mln_runtime.acquired_frame_accepts(&frame, .Sync_Fd) && names_sync_file(sync_) {
				sync_fd, has_fd := mln_runtime.acquired_frame_producer_sync_fd(&frame)
				testing.expect(t, has_fd && u64(sync_fd) == sync_.handle, "producer sync fd")
				copy_ := duplicate(sync_fd)
				consumer = {
					sync = {kind = .Sync_Fd, handle = u64(copy_)},
					sync_file = copy_,
				}
			}
			_, _, released := mln_runtime.acquired_frame_release(frame, consumer)
			expect_ok(released)
		}
	}
}

@(test)
exported__linux__borrowed_fds_remain_valid_after_session_dispose :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	for kind in ([2]mln_gfx.Export_Kind{.Dma_Buf, .Opaque_Fd}) {
		sessions := sessions_exporting(&runtime_, kind, PRODUCER)
		defer delete(sessions, support.process_allocator())
		for &entry in sessions {
			session := &entry.session
			defer session_destroy(session)
			frame := render_and_acquire(session, 1)
			defer mln_runtime.acquired_frame_destroy(&frame)
			sync_ := mln_runtime.acquired_frame_producer_sync(&frame)
			// Without an open view of the frame, so the session tears down and lets go of
			// the target's own references before the frame is checked.
			wait(command(&session.map_, mln_runtime.map_dispose))
			testing.expectf(t, !mln_runtime.acquired_frame_session_live(&frame), "%v %v", entry.backend, kind)
			fd: platform.FD
			has_fd: bool
			if kind == .Dma_Buf {
				fd, has_fd = mln_runtime.acquired_frame_dma_buf_plane_fd(&frame, 0)
			} else {
				fd, has_fd = mln_runtime.acquired_frame_opaque_fd(&frame)
			}
			if testing.expectf(t, has_fd, "%v %v", entry.backend, kind) {
				platform.fd_close(duplicate(fd))
			}
			if names_sync_file(sync_) {
				sync_fd, has_sync := mln_runtime.acquired_frame_producer_sync_fd(&frame)
				if testing.expectf(t, has_sync && u64(sync_fd) == sync_.handle, "%v %v", entry.backend, kind) {
					platform.fd_close(duplicate(sync_fd))
				}
			}
		}
	}
}

// A dmabuf's readers, such as a compositor, take its first row as the top of the image: the
// map's north.
@(test)
exported__linux__a_dma_buf_starts_at_the_top_of_the_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	NORTH :: `{"version":8,"transition":{"duration":0,"delay":0},"sources":{"north":{"type":"geojson","data":{"type":"Polygon","coordinates":[[[-180,0],[180,0],[180,85],[-180,85],[-180,0]]]}}},"layers":[{"id":"bg","type":"background","paint":{"background-color":"#ff0000"}},{"id":"north","type":"fill","source":"north","paint":{"fill-color":"#0000ff","fill-antialias":false}}]}`
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	sessions := sessions_exporting(&runtime_, .Dma_Buf, mln_gfx.SYNC_KINDS_NONE)
	defer delete(sessions, support.process_allocator())
	for &entry in sessions {
		session_destroy(&entry.session)
		options := map_options()
		options.map_.size = SIZE
		options.map_.map_mode = .Continuous
		map_ := map_with(&runtime_, options)
		defer mln_runtime.map_destroy(&map_)
		wait(command(&map_, mln_runtime.map_set_style_json, NORTH))
		device, has_device := device_of(entry.backend)
		if !testing.expect(t, has_device) do return
		session := attach_ok(&map_, ring({.Dma_Buf}), device, mln_gfx.SYNC_KINDS_NONE)
		defer session_destroy(&session)
		frame := render_loaded_and_acquire(t, &session)
		defer mln_runtime.acquired_frame_destroy(&frame)
		north := dma_buf_pixel(&frame, SIZE.width / 2, SIZE.height / 4)
		testing.expectf(t, north == BLUE, "%v: %v", entry.backend, north)
		south := dma_buf_pixel(&frame, SIZE.width / 2, SIZE.height * 3 / 4)
		testing.expectf(t, south == RED, "%v: %v", entry.backend, south)
	}
}

// Renders frames until one shows the map loaded with nothing left to draw, and acquires it.
// Free it with `mln_runtime.acquired_frame_destroy`.
@(private = "package")
render_loaded_and_acquire :: proc(
	t: ^testing.T,
	session: ^Session,
	loc := #caller_location,
) -> mln_runtime.Acquired_Frame {
	mode := mln_engine.Demand_Mode.Force
	for {
		result := session_next_frame(session, mode, loc)
		defer mln_engine.frame_result_destroy(&result)
		if result.mode == .Full && !result.needs_repaint {
			testing.expect_value(t, result.disposition, mln_engine.Frame_Disposition.Rendered, loc = loc)
			return acquire(session, loc)
		}
		mode = .Wait_For_Update
	}
}

when mln_runtime.HAS_VULKAN {
	@(test)
	exported__linux__an_opaque_fd_imports_into_another_device_of_the_driver :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, has_device := device_of(.Vulkan)
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		library := &device.(mln_engine.Target_Device_Vulkan)
		if .Opaque_Fd not_in mln_vulkan.device_export_kinds(library) {
			log.info("skipped: the Vulkan device exports no opaque file descriptor")
			return
		}
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := red_map(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		shared := mln_engine.target_device_clone(&device)
		session := attach_ok(&map_, ring({.Opaque_Fd}), shared, mln_gfx.SYNC_KINDS_NONE)
		defer session_destroy(&session)
		frame := render_and_acquire(&session, 1)
		defer mln_runtime.acquired_frame_destroy(&frame)
		_, image := exported_image(&frame)
		opaque, is_opaque := &image.(mln_gfx.Exported_Image_Opaque_Fd)
		fmt.assertf(is_opaque, "the frame has no opaque file descriptor")
		fd, has_fd := mln_runtime.acquired_frame_opaque_fd(&frame)
		testing.expect(t, has_fd && fd == opaque.fd.raw, "opaque fd")
		_, has_plane := mln_runtime.acquired_frame_dma_buf_plane_fd(&frame, 0)
		testing.expect(t, !has_plane)
		testing.expect_value(t, vk.Format(opaque.format), vk.Format.R8G8B8A8_UNORM)
		testing.expect_value(t, imported_center(t, library, opaque), RED)
	}

	// The center pixel of an exported ring's image, through a second device on `library`'s
	// GPU, made, used and destroyed here, which imports a copy of its memory while the frame
	// keeps it.
	imported_center :: proc(
		t: ^testing.T,
		library: ^mln_vulkan.Device,
		opaque: ^mln_gfx.Exported_Image_Opaque_Fd,
	) -> (
		center: [4]u8,
	) {
		raw := mln_vulkan.device_raw(library)
		instance := mln_vulkan.device_vulkan_instance(library)
		priority := f32(1)
		queue_info := vk.DeviceQueueCreateInfo {
			sType            = .DEVICE_QUEUE_CREATE_INFO,
			queueFamilyIndex = raw.queue_family_index,
			queueCount       = 1,
			pQueuePriorities = &priority,
		}
		extension := cstring(vk.KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME)
		device_info := vk.DeviceCreateInfo {
			sType                   = .DEVICE_CREATE_INFO,
			queueCreateInfoCount    = 1,
			pQueueCreateInfos       = &queue_info,
			enabledExtensionCount   = 1,
			ppEnabledExtensionNames = &extension,
		}
		device: vk.Device
		vulkan_expect(instance.CreateDevice(raw.physical_device, &device_info, nil, &device))
		vulkan := mln_vulkan.testing_vulkan_device(raw.get_device_proc_addr, device)
		defer vulkan.DestroyDevice(device, nil)
		external := vk.ExternalMemoryImageCreateInfo {
			sType       = .EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
			handleTypes = {.OPAQUE_FD},
		}
		image_info := vk.ImageCreateInfo {
			sType         = .IMAGE_CREATE_INFO,
			pNext         = &external,
			imageType     = .D2,
			format        = .R8G8B8A8_UNORM,
			extent        = {SIZE.width, SIZE.height, 1},
			mipLevels     = 1,
			arrayLayers   = 1,
			samples       = {._1},
			tiling        = .OPTIMAL,
			usage         = {.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC},
			sharingMode   = .EXCLUSIVE,
			initialLayout = .UNDEFINED,
		}
		image: vk.Image
		vulkan_expect(vulkan.CreateImage(device, &image_info, nil, &image))
		defer vulkan.DestroyImage(device, image, nil)
		requirements: vk.MemoryRequirements
		vulkan.GetImageMemoryRequirements(device, image, &requirements)
		testing.expect(t, u64(requirements.size) <= opaque.allocation_size)
		// An import takes the descriptor, so it takes a copy.
		dedicated := vk.MemoryDedicatedAllocateInfo {
			sType = .MEMORY_DEDICATED_ALLOCATE_INFO,
			image = image,
		}
		import_info := vk.ImportMemoryFdInfoKHR {
			sType      = .IMPORT_MEMORY_FD_INFO_KHR,
			pNext      = &dedicated if opaque.dedicated else nil,
			handleType = {.OPAQUE_FD},
			fd         = i32(duplicate(opaque.fd.raw)),
		}
		requirements.size = vk.DeviceSize(opaque.allocation_size)
		memory := allocate(instance, raw.physical_device, &vulkan, requirements, {}, &import_info)
		defer vulkan.FreeMemory(device, memory, nil)
		vulkan_expect(vulkan.BindImageMemory(device, image, memory, 0))

		size := vk.DeviceSize(SIZE.width * SIZE.height * 4)
		buffer_info := vk.BufferCreateInfo {
			sType = .BUFFER_CREATE_INFO,
			size  = size,
			usage = {.TRANSFER_DST},
		}
		buffer: vk.Buffer
		vulkan_expect(vulkan.CreateBuffer(device, &buffer_info, nil, &buffer))
		defer vulkan.DestroyBuffer(device, buffer, nil)
		vulkan.GetBufferMemoryRequirements(device, buffer, &requirements)
		visible := vk.MemoryPropertyFlags{.HOST_VISIBLE, .HOST_COHERENT}
		buffer_memory := allocate(instance, raw.physical_device, &vulkan, requirements, visible, nil)
		defer vulkan.FreeMemory(device, buffer_memory, nil)
		vulkan_expect(vulkan.BindBufferMemory(device, buffer, buffer_memory, 0))

		pool_info := vk.CommandPoolCreateInfo {
			sType            = .COMMAND_POOL_CREATE_INFO,
			queueFamilyIndex = raw.queue_family_index,
		}
		pool: vk.CommandPool
		vulkan_expect(vulkan.CreateCommandPool(device, &pool_info, nil, &pool))
		defer vulkan.DestroyCommandPool(device, pool, nil)
		allocate_info := vk.CommandBufferAllocateInfo {
			sType              = .COMMAND_BUFFER_ALLOCATE_INFO,
			commandPool        = pool,
			level              = .PRIMARY,
			commandBufferCount = 1,
		}
		commands: vk.CommandBuffer
		vulkan_expect(vulkan.AllocateCommandBuffers(device, &allocate_info, &commands))
		begin_info := vk.CommandBufferBeginInfo {
			sType = .COMMAND_BUFFER_BEGIN_INFO,
		}
		vulkan_expect(vulkan.BeginCommandBuffer(commands, &begin_info))
		// The frame left the image in GENERAL, released to the external queue family:
		// acquire it here.
		acquired := vk.ImageMemoryBarrier {
			sType = .IMAGE_MEMORY_BARRIER,
			dstAccessMask = {.TRANSFER_READ},
			oldLayout = .GENERAL,
			newLayout = .TRANSFER_SRC_OPTIMAL,
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_EXTERNAL,
			dstQueueFamilyIndex = raw.queue_family_index,
			image = image,
			subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
		}
		vulkan.CmdPipelineBarrier(commands, {.TOP_OF_PIPE}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &acquired)
		region := vk.BufferImageCopy {
			imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
			imageExtent = {SIZE.width, SIZE.height, 1},
		}
		vulkan.CmdCopyImageToBuffer(commands, image, .TRANSFER_SRC_OPTIMAL, buffer, 1, &region)
		vulkan_expect(vulkan.EndCommandBuffer(commands))
		submit := vk.SubmitInfo {
			sType              = .SUBMIT_INFO,
			commandBufferCount = 1,
			pCommandBuffers    = &commands,
		}
		queue: vk.Queue
		vulkan.GetDeviceQueue(device, raw.queue_family_index, 0, &queue)
		vulkan_expect(vulkan.QueueSubmit(queue, 1, &submit, 0))
		vulkan_expect(vulkan.QueueWaitIdle(queue))

		mapped: rawptr
		vulkan_expect(vulkan.MapMemory(device, buffer_memory, 0, size, {}, &mapped))
		defer vulkan.UnmapMemory(device, buffer_memory)
		offset := (SIZE.height / 2 * SIZE.width + SIZE.width / 2) * 4
		copy(center[:], ([^]u8)(mapped)[offset:offset + 4])
		return center
	}

	// Memory of `requirements` with `flags`, whose allocation `next` extends.
	allocate :: proc(
		instance: ^mln_vulkan.Vulkan_Instance,
		physical_device: vk.PhysicalDevice,
		vulkan: ^mln_vulkan.Vulkan_Device,
		requirements: vk.MemoryRequirements,
		flags: vk.MemoryPropertyFlags,
		next: rawptr,
	) -> (
		memory: vk.DeviceMemory,
	) {
		properties: vk.PhysicalDeviceMemoryProperties
		instance.GetPhysicalDeviceMemoryProperties(physical_device, &properties)
		for type, index in properties.memoryTypes[:properties.memoryTypeCount] {
			if requirements.memoryTypeBits & (1 << u32(index)) != 0 && flags <= type.propertyFlags {
				info := vk.MemoryAllocateInfo {
					sType           = .MEMORY_ALLOCATE_INFO,
					pNext           = next,
					allocationSize  = requirements.size,
					memoryTypeIndex = u32(index),
				}
				vulkan_expect(vulkan.AllocateMemory(vulkan.handle, &info, nil, &memory))
				return memory
			}
		}
		fmt.panicf("no memory of %v", flags)
	}
}
