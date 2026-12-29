#+build linux
#+test
#+private file
package mln_ffi_runtime_tests_integration

// An NV12 frame in a dmabuf, drawn from GPU memory by the backends that import dmabufs.

@(require) import "base:runtime" // feature: video, vulkan
@(require) import "core:fmt" // feature: video, vulkan
@(require) import "core:log" // feature: video, vulkan
@(require) import "core:slice" // feature: video, vulkan
@(require) import "core:sync" // feature: video, vulkan
@(require) import "core:sys/linux" // feature: video, vulkan
@(require) import "core:testing" // feature: video, vulkan
@(require) import mln_vulkan "mln:backends/vulkan" // feature: video, vulkan
@(require) import mln_engine "mln:engine" // feature: video, vulkan
import mln_runtime "mln:ffi/runtime"
@(require) import mln_gfx "mln:gfx" // feature: video, vulkan
@(require) import "mln:support" // feature: video, vulkan
@(require) import "mln:support/testkit" // feature: video, vulkan
@(require) import "mln:sys/platform" // feature: video, vulkan
@(require) import vk "vendor:vulkan" // feature: video, vulkan

when mln_runtime.FEATURE_VIDEO && mln_runtime.HAS_VULKAN {
	// `DRM_FORMAT_NV12`.
	NV12 :: u32(0x3231_564e)

	// Whether `device` imports linear NV12 dmabufs and samples their planes.
	supports_linear_nv12 :: proc(device: ^mln_vulkan.Device) -> bool {
		required := [?]string {
			vk.KHR_EXTERNAL_MEMORY_FD_EXTENSION_NAME,
			vk.EXT_EXTERNAL_MEMORY_DMA_BUF_EXTENSION_NAME,
			vk.EXT_IMAGE_DRM_FORMAT_MODIFIER_EXTENSION_NAME,
			vk.EXT_QUEUE_FAMILY_FOREIGN_EXTENSION_NAME,
			vk.KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME,
		}
		for name in required {
			if !slice.contains(mln_vulkan.device_enabled_extensions(device), name) {
				return false
			}
		}
		if .Sync_Fd not_in mln_vulkan.device_sync_kinds(device).consumer {
			return false
		}
		instance := mln_vulkan.device_vulkan_instance(device)
		physical_device := mln_vulkan.device_raw(device).physical_device
		for format in ([?]vk.Format{.R8_UNORM, .R8G8_UNORM}) {
			list := vk.DrmFormatModifierPropertiesListEXT {
				sType = .DRM_FORMAT_MODIFIER_PROPERTIES_LIST_EXT,
			}
			properties := vk.FormatProperties2 {
				sType = .FORMAT_PROPERTIES_2,
				pNext = &list,
			}
			instance.GetPhysicalDeviceFormatProperties2(physical_device, format, &properties)
			modifiers := make([]vk.DrmFormatModifierPropertiesEXT, list.drmFormatModifierCount, context.temp_allocator)
			list.pDrmFormatModifierProperties = raw_data(modifiers)
			instance.GetPhysicalDeviceFormatProperties2(physical_device, format, &properties)
			samples := false
			for modifier in modifiers[:list.drmFormatModifierCount] {
				samples ||=
					modifier.drmFormatModifier == mln_gfx.DRM_FORMAT_MOD_LINEAR &&
					modifier.drmFormatModifierPlaneCount == 1 &&
					modifier.drmFormatModifierTilingFeatures >= {.SAMPLED_IMAGE, .SAMPLED_IMAGE_FILTER_LINEAR}
			}
			if !samples {
				return false
			}
		}
		return true
	}

	// Opens a player that sends one frame, and fails its video at once if the renderer
	// refuses GPU frames, so that a refusal doesn't leave the still image waiting.
	Dma_Buf_Players :: struct {
		using arc:     support.Arc,
		video_players: mln_engine.Video_Players,
		frame:         mln_engine.Video_Frame, // Owned, until the player opens.
		refused:       bool, // atomic
	}

	@(rodata)
	dma_buf_players_vtable := mln_engine.Video_Players_VTable {
		open = dma_buf_players_open,
	}

	// Takes ownership of `frame`. A strong reference; release it with `support.arc_release`.
	dma_buf_players_create :: proc(frame: mln_engine.Video_Frame) -> ^Dma_Buf_Players {
		players := support.arc_create(Dma_Buf_Players{frame = frame}, proc(self: ^Dma_Buf_Players) {
				mln_engine.video_frame_destroy(&self.frame)
			}, support.process_allocator())
		players.video_players = {
			owner  = &players.arc,
			vtable = &dma_buf_players_vtable,
		}
		return players
	}

	dma_buf_players_open :: proc(
		video_players: ^mln_engine.Video_Players,
		request: mln_engine.Open_Request,
		allocator: runtime.Allocator,
	) -> (
		player: ^mln_engine.Video_Player,
		err: Maybe(string),
	) {
		self := container_of(video_players, Dma_Buf_Players, "video_players")
		request := request
		defer mln_engine.open_request_destroy(&request)
		frame := self.frame
		self.frame = {}
		mln_engine.frame_sink_push(&request.frames, frame)
		refused := support.task_make(
			support.arc_clone(self),
			proc(self: ^^Dma_Buf_Players, sink: mln_engine.Frame_Sink) {
				sink := sink
				defer mln_engine.frame_sink_destroy(&sink)
				sync.atomic_store_explicit(&self^.refused, true, .Release)
				mln_engine.frame_sink_fail(&sink, "the renderer refused the dmabuf")
			},
			proc(self: ^^Dma_Buf_Players) {support.arc_release(self^)},
			support.process_allocator(),
		)
		mln_engine.frame_sink_on_gpu_frames_refused(&request.frames, refused)
		return player_create(shared_calls_create(), allocator), nil
	}

	// `contents` in a sealed memfd that udmabuf shares as a dmabuf, which the caller closes;
	// `ok` is false where the user can't open udmabuf.
	udmabuf :: proc(contents: []u8) -> (dmabuf: platform.FD, ok: bool) {
		// `struct udmabuf_create`.
		Create :: struct {
			memfd:  u32,
			flags:  u32,
			offset: u64,
			size:   u64,
		}
		// `_IOW('u', 0x42, struct udmabuf_create)`.
		UDMABUF_CREATE :: 0x4018_7542
		UDMABUF_FLAGS_CLOEXEC :: 1
		// The largest page of the systems that this runs on: a dmabuf is of whole pages.
		PAGE :: 65536
		device, open_err := linux.open("/dev/udmabuf", {.RDWR, .CLOEXEC})
		if open_err != nil {
			return
		}
		defer linux.close(device)
		memfd, memfd_err := linux.memfd_create("video-test", {.ALLOW_SEALING, .CLOEXEC})
		fmt.assertf(memfd_err == nil, "memfd_create: %v", memfd_err)
		defer linux.close(memfd)
		padded := make([]u8, (len(contents) + PAGE - 1) / PAGE * PAGE, context.temp_allocator)
		copy(padded, contents)
		written, write_err := linux.write(memfd, padded)
		fmt.assertf(write_err == nil && written == len(padded), "the frame's bytes: %v", write_err)
		seal_err := linux.fcntl(memfd, linux.F_ADD_SEALS, linux.Seal{.SHRINK})
		fmt.assertf(seal_err == nil, "F_ADD_SEALS: %v", seal_err)
		create := Create {
			memfd = u32(memfd),
			flags = UDMABUF_FLAGS_CLOEXEC,
			size  = u64(len(padded)),
		}
		// The kernel returns the descriptor, or the negated error.
		result := int(linux.ioctl(device, UDMABUF_CREATE, uintptr(&create)))
		fmt.assertf(result >= 0, "UDMABUF_CREATE: %v", linux.Errno(-result))
		return platform.FD(result), true
	}

	@(test)
	video_sources__linux__an_nv12_dma_buf_frame_draws_in_place :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, has_vulkan := device_of(.Vulkan)
		if !has_vulkan do return
		if !supports_linear_nv12(&device.(mln_engine.Target_Device_Vulkan)) {
			mln_engine.target_device_destroy(&device)
			log.info("skipped: the Vulkan device imports no linear NV12 dmabufs")
			return
		}
		size := mln_gfx.Size{64, 64}
		frame := nv12_frame(size)
		defer mln_engine.video_frame_destroy(&frame)
		nv12 := &frame.pixels.(mln_engine.Video_Pixels_Nv12)
		// Both planes in one buffer, rows a stride apart as GPUs align them.
		STRIDE :: 256
		chroma := STRIDE * int(size.height)
		contents := make([]u8, chroma + STRIDE * int(size.height + 1) / 2, context.temp_allocator)
		starts := [2]int{0, chroma}
		for plane, i in ([2]^mln_gfx.Cpu_Plane{&nv12.y, &nv12.uv}) {
			for row in 0 ..< len(plane.data) / plane.stride {
				copy(contents[starts[i] + row * STRIDE:], plane.data[row * plane.stride:][:plane.stride])
			}
		}
		dmabuf, has_udmabuf := udmabuf(contents)
		if !has_udmabuf {
			mln_engine.target_device_destroy(&device)
			log.info("skipped: no access to /dev/udmabuf")
			return
		}
		defer platform.fd_close(dmabuf)
		planes := make([dynamic]mln_gfx.Video_Dma_Buf_Plane)
		for start in starts {
			copy_, dup_err := linux.dup(linux.Fd(dmabuf))
			fmt.assertf(dup_err == nil, "dup: %v", dup_err)
			append(&planes, mln_gfx.Video_Dma_Buf_Plane{fd = platform.FD(copy_), offset = u32(start), stride = STRIDE})
		}
		gpu_frame := mln_gfx.Gpu_Frame(
			mln_gfx.Gpu_Frame_Dma_Buf {
				fourcc = NV12,
				modifier = mln_gfx.DRM_FORMAT_MOD_LINEAR,
				size = size,
				planes = planes,
				color = FULL_BT601,
			},
		)
		players := dma_buf_players_create(
			{size = size, pixels = mln_gfx.gpu_image_create(gpu_frame, mln_gfx.gpu_frame_destroy, context.allocator)},
		)
		defer support.arc_release(players)
		map_ := video_map_on_device(mln_engine.video_players_retain(&players.video_players), device)
		defer still_map_destroy(&map_)
		image, err := still_map_try_render(&map_)
		testing.expect(t, !sync.atomic_load_explicit(&players.refused, .Acquire), "the renderer refused the dmabuf")
		if !testing.expectf(t, err == nil, "%s", err.message if err != nil else "") do return
		assert_quarters(t, image, "an NV12 dmabuf")
	}
}
