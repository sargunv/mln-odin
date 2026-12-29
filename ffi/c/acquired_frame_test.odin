#+test
#+private file
package mln_ffi_c

import "core:strings"
@(require) import "core:sys/posix" // Unix
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
@(require) import "mln:sys/platform" // Windows

sync_file :: proc(handle: u64) -> mln_gfx.Gpu_Sync {
	return mln_gfx.Gpu_Sync{kind = .Sync_Fd, handle = handle, value = 0}
}

// Compares field by field, as the struct has padding.
expect_sync :: proc(t: ^testing.T, got: mln_gfx.Gpu_Sync, expected: mln_gfx.Gpu_Sync, loc := #caller_location) {
	testing.expect_value(t, got.kind, expected.kind, loc = loc)
	testing.expect_value(t, got.handle, expected.handle, loc = loc)
	testing.expect_value(t, got.value, expected.value, loc = loc)
}

when ODIN_OS != .Windows {
	@(test)
	acquired_frame__tests__a_sync_file_of_minus_one_is_a_finished_read :: proc(t: ^testing.T) {
		testkit.begin(t)
		// -1, widened with and without its sign.
		for handle in ([?]u64{max(u64), u64(max(u32))}) {
			kind, err := consumer_kind(sync_file(handle))
			testing.expect(t, err == nil)
			expect_sync(t, kind, mln_gfx.Gpu_Sync{kind = .Cpu_Complete})
		}
		// Another negative value (the first is -2), or one that is no `int`.
		for handle in ([?]u64{max(u64) - 1, 0x8000_0000, u64(max(u32)) - 1, 1 << 40}) {
			_, err := consumer_kind(sync_file(handle))
			testing.expectf(t, err != nil, "%#x", handle)
		}
		pipe: [2]posix.FD
		if !testing.expect_value(t, posix.pipe(&pipe), posix.result.OK) {
			return
		}
		defer posix.close(pipe[1])
		fd := pipe[0]
		sync_, err := consumer_kind(sync_file(u64(fd)))
		if !testing.expect(t, err == nil) {
			posix.close(fd)
			return
		}
		expect_sync(t, sync_, sync_file(u64(fd)))
		// The descriptor is the test's to hand over.
		consumer := consumer_sync(sync_)
		defer mln_gfx.consumer_sync_destroy(&consumer)
		testing.expect_value(t, consumer.sync_file, Maybe(posix.FD)(fd))
	}
}

// The texture of `kind` that `texture` has: `texture_data` for a frame whose
// dmabuf planes are `planes`. The error lives in temp memory.
data_of :: proc(
	texture: ^mln_engine.Frame_Texture,
	kind: mln_acquired_frame_texture_kind,
	planes: []mln_dma_buf_plane = nil,
) -> (
	data: mln_acquired_frame_texture_data,
	err: Error,
) {
	object := Frame_Object {
		dma_buf_planes = make([dynamic]mln_dma_buf_plane, context.temp_allocator),
	}
	append(&object.dma_buf_planes, ..planes)
	return texture_data(&object, texture, kind)
}

// Checks that `texture` refuses `kind` as unsupported, with `message_`.
expect_no_texture :: proc(
	t: ^testing.T,
	texture: ^mln_engine.Frame_Texture,
	kind: mln_acquired_frame_texture_kind,
	message_: string,
	loc := #caller_location,
) {
	_, err := data_of(texture, kind)
	if testing.expectf(t, err != nil, "%v", kind, loc = loc) {
		testing.expect_value(t, error_status(err), mln_status.UNSUPPORTED, loc = loc)
		testing.expect_value(t, err.message, message_, loc = loc)
	}
}

DIFFERENT_BACKEND :: "the frame's texture is of a different render backend"
NOT_EXPORTED :: "the frame's texture isn't of an exported ring"
OTHER_EXPORT :: "the frame's ring shares its textures in another way"

METAL_TEXTURE :: mln_engine.Frame_Texture_Kind_Metal {
	texture      = 11,
	device       = 12,
	pixel_format = 13,
}

exported_texture :: proc(image: mln_gfx.Exported_Image) -> mln_engine.Frame_Texture {
	return mln_engine.Frame_Texture{size = {8, 4}, kind = image}
}

// Each native texture keeps its fields apart, and its depth texture's, which are
// zeros without one of its API.
@(test)
port__acquired_frame__a_native_texture_names_its_objects_and_its_depth :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		texture := mln_engine.Frame_Texture {
			kind = METAL_TEXTURE,
		}
		data, err := data_of(&texture, .METAL)
		testing.expect(t, err == nil)
		expected := mln_metal_texture_frame {
			texture      = rawptr(uintptr(11)),
			device       = rawptr(uintptr(12)),
			pixel_format = 13,
		}
		testing.expect_value(t, data.metal, expected)
		// A depth texture of another API gives none.
		texture.depth = mln_gfx.Frame_Depth {
			texture = mln_gfx.Native_Texture_Open_Gl{texture = 14, target = 15, internal_format = 16},
		}
		data, err = data_of(&texture, .METAL)
		testing.expect(t, err == nil)
		testing.expect_value(t, data.metal, expected)
		texture.depth = mln_gfx.Frame_Depth {
			texture = mln_gfx.Native_Texture_Metal{texture = 14, pixel_format = 15},
		}
		data, err = data_of(&texture, .METAL)
		testing.expect(t, err == nil)
		expected.depth_texture = rawptr(uintptr(14))
		expected.depth_pixel_format = 15
		testing.expect_value(t, data.metal, expected)
	}
	{
		texture := mln_engine.Frame_Texture {
			kind = mln_engine.Frame_Texture_Kind_Vulkan{image = 21, view = 22, device = 23, format = 24, layout = 25},
			depth = mln_gfx.Frame_Depth {
				texture = mln_gfx.Native_Texture_Vulkan{image = 26, view = 27, format = 28, layout = 29},
			},
		}
		data, err := data_of(&texture, .VULKAN)
		testing.expect(t, err == nil)
		vulkan := data.vulkan
		testing.expect_value(t, vulkan.image, 21)
		testing.expect_value(t, vulkan.image_view, 22)
		testing.expect_value(t, vulkan.device, rawptr(uintptr(23)))
		testing.expect_value(t, vulkan.format, 24)
		testing.expect_value(t, vulkan.layout, 25)
		testing.expect_value(t, vulkan.depth_image, 26)
		testing.expect_value(t, vulkan.depth_image_view, 27)
		testing.expect_value(t, vulkan.depth_format, 28)
		testing.expect_value(t, vulkan.depth_layout, 29)
	}
	{
		texture := mln_engine.Frame_Texture {
			kind = mln_engine.Frame_Texture_Kind_Open_Gl{texture = 31, target = 32},
			depth = mln_gfx.Frame_Depth {
				texture = mln_gfx.Native_Texture_Open_Gl{texture = 33, target = 34, internal_format = 35},
			},
		}
		data, err := data_of(&texture, .OPEN_GL)
		testing.expect(t, err == nil)
		testing.expect_value(
			t,
			data.open_gl,
			mln_open_gl_texture_frame{texture = 31, target = 32, depth_texture = 33, depth_internal_format = 35},
		)
	}
	{
		texture := mln_engine.Frame_Texture {
			kind = mln_engine.Frame_Texture_Kind_D3d12{resource = 41, device = 42, format = 43, state = 44},
			depth = mln_gfx.Frame_Depth {
				texture = mln_gfx.Native_Texture_D3d12{resource = 45, format = 46, state = 47},
			},
		}
		data, err := data_of(&texture, .D3D12)
		testing.expect(t, err == nil)
		d3d12 := data.d3d12
		testing.expect_value(t, d3d12.resource, rawptr(uintptr(41)))
		testing.expect_value(t, d3d12.device, rawptr(uintptr(42)))
		testing.expect_value(t, d3d12.format, 43)
		testing.expect_value(t, d3d12.state, 44)
		testing.expect_value(t, d3d12.depth_resource, rawptr(uintptr(45)))
		testing.expect_value(t, d3d12.depth_format, 46)
		testing.expect_value(t, d3d12.depth_state, 47)
	}
}

// Each exported image keeps its fields apart, and the ring's native texture is
// named beside it.
@(test)
port__acquired_frame__an_exported_texture_names_its_shared_memory :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		texture := exported_texture(mln_gfx.Exported_Image_Io_Surface{surface = 51})
		data, err := data_of(&texture, .IO_SURFACE)
		testing.expect(t, err == nil)
		testing.expect_value(t, data.io_surface.surface, rawptr(uintptr(51)))
		// Without a texture of the session's device, there is none to name.
		expect_no_texture(t, &texture, .METAL, DIFFERENT_BACKEND)
		texture.native = METAL_TEXTURE
		data, err = data_of(&texture, .METAL)
		testing.expect(t, err == nil)
		testing.expect_value(t, data.metal.texture, rawptr(uintptr(11)))
	}
	{
		texture := exported_texture(mln_gfx.Exported_Image_Android_Hardware_Buffer{buffer = 52})
		data, err := data_of(&texture, .ANDROID_HARDWARE_BUFFER)
		testing.expect(t, err == nil)
		testing.expect_value(t, data.android_hardware_buffer.buffer, rawptr(uintptr(52)))
	}
	{
		texture := exported_texture(mln_gfx.Exported_Image_Dxgi_Shared_Texture{handle = 53, format = 54})
		data, err := data_of(&texture, .DXGI_SHARED_TEXTURE)
		testing.expect(t, err == nil)
		testing.expect_value(t, data.dxgi_shared_texture.handle, rawptr(uintptr(53)))
		testing.expect_value(t, data.dxgi_shared_texture.format, 54)
	}

	when ODIN_OS == .Windows {
		// Descriptors are only numbers here.
		plane_fd, image_fd, depth_fd := platform.FD(81), platform.FD(82), platform.FD(83)
	} else {
		pipe: [2]posix.FD
		if !testing.expect_value(t, posix.pipe(&pipe), posix.result.OK) {
			return
		}
		// The textures below own these and close them.
		plane_fd, image_fd := pipe[0], pipe[1]
		depth_fd := posix.dup(image_fd)
		testing.expect(t, depth_fd >= 0)
	}
	{
		planes := make([dynamic]mln_gfx.Export_Dma_Buf_Plane)
		append(
			&planes,
			mln_gfx.Export_Dma_Buf_Plane{fd = mln_gfx.shared_fd_create(plane_fd), offset = 61, stride = 62},
		)
		texture := exported_texture(mln_gfx.Exported_Image_Dma_Buf{fourcc = 63, modifier = 64, planes = planes})
		defer mln_engine.frame_texture_destroy(&texture)
		c_planes := [?]mln_dma_buf_plane{{fd = i32(plane_fd), offset = 61, stride = 62}}
		data, err := data_of(&texture, .DMA_BUF, c_planes[:])
		testing.expect(t, err == nil)
		testing.expect_value(t, data.dma_buf.fourcc, 63)
		testing.expect_value(t, data.dma_buf.modifier, 64)
		if testing.expect_value(t, data.dma_buf.plane_count, 1) && testing.expect(t, data.dma_buf.planes != nil) {
			testing.expect_value(t, data.dma_buf.planes^, c_planes[0])
		}
	}
	{
		fd := mln_gfx.shared_fd_create(image_fd)
		texture := exported_texture(
			mln_gfx.Exported_Image_Opaque_Fd{fd = fd, allocation_size = 71, dedicated = true, format = 72},
		)
		defer mln_engine.frame_texture_destroy(&texture)
		data, err := data_of(&texture, .OPAQUE_FD)
		testing.expect(t, err == nil)
		testing.expect_value(t, data.opaque_fd.fd, i32(image_fd))
		testing.expect_value(t, data.opaque_fd.allocation_size, 71)
		testing.expect(t, data.opaque_fd.dedicated)
		testing.expect_value(t, data.opaque_fd.format, 72)
		testing.expect_value(t, data.opaque_fd.depth_fd, -1)
		testing.expect_value(t, data.opaque_fd.depth_allocation_size, 0)
		testing.expect(t, !data.opaque_fd.depth_dedicated)
		testing.expect_value(t, data.opaque_fd.depth_format, 0)

		// A depth image that the ring doesn't share gives no descriptor either.
		depth := mln_gfx.Frame_Depth {
			texture = mln_gfx.Native_Texture_Vulkan{image = 73},
		}
		texture.depth = depth
		data, err = data_of(&texture, .OPAQUE_FD)
		testing.expect(t, err == nil)
		testing.expect_value(t, data.opaque_fd.depth_fd, -1)

		depth.export = mln_gfx.Exported_Image_Opaque_Fd {
			fd              = mln_gfx.shared_fd_create(depth_fd),
			allocation_size = 74,
			dedicated       = true,
			format          = 75,
		}
		texture.depth = depth
		data, err = data_of(&texture, .OPAQUE_FD)
		testing.expect(t, err == nil)
		testing.expect_value(t, data.opaque_fd.fd, i32(image_fd))
		testing.expect_value(t, data.opaque_fd.depth_fd, i32(depth_fd))
		testing.expect_value(t, data.opaque_fd.depth_allocation_size, 74)
		testing.expect(t, data.opaque_fd.depth_dedicated)
		testing.expect_value(t, data.opaque_fd.depth_format, 75)
	}
}

// A texture refuses every kind but its own, and says why.
@(test)
port__acquired_frame__a_texture_refuses_the_other_kinds :: proc(t: ^testing.T) {
	testkit.begin(t)
	natives := [?]mln_acquired_frame_texture_kind{.METAL, .VULKAN, .OPEN_GL, .WEB_GL, .D3D12}
	exports := [?]mln_acquired_frame_texture_kind {
		.IO_SURFACE,
		.DMA_BUF,
		.ANDROID_HARDWARE_BUFFER,
		.DXGI_SHARED_TEXTURE,
		.OPAQUE_FD,
	}

	metal := mln_engine.Frame_Texture {
		kind = METAL_TEXTURE,
	}
	open_gl := mln_engine.Frame_Texture {
		kind = mln_engine.Frame_Texture_Kind_Open_Gl{texture = 1, target = 2},
	}
	for kind in natives {
		if kind != .METAL {
			expect_no_texture(t, &metal, kind, DIFFERENT_BACKEND)
		}
		if kind != .OPEN_GL {
			expect_no_texture(t, &open_gl, kind, DIFFERENT_BACKEND)
		}
	}
	io_surface := exported_texture(mln_gfx.Exported_Image_Io_Surface{surface = 1})
	buffer := exported_texture(mln_gfx.Exported_Image_Android_Hardware_Buffer{buffer = 1})
	for kind in exports {
		expect_no_texture(t, &metal, kind, NOT_EXPORTED)
		if kind != .IO_SURFACE {
			expect_no_texture(t, &io_surface, kind, OTHER_EXPORT)
		}
		if kind != .ANDROID_HARDWARE_BUFFER {
			expect_no_texture(t, &buffer, kind, OTHER_EXPORT)
		}
	}
}

// Checks what a call returned, and its diagnostic.
expect_refused :: proc(
	t: ^testing.T,
	diagnostic_: ^mln_diagnostic,
	got, status_: mln_status,
	message_: string,
	loc := #caller_location,
) {
	testing.expect_value(t, got, status_, loc = loc)
	testing.expect_value(t, message(diagnostic_), message_, loc = loc)
}

// What the frame's calls check before they look the frame up, in their order.
@(test)
port__acquired_frame__calls_check_their_arguments_before_the_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	out := diagnostic()
	defer free(out)
	NO_FRAME :: "mln_acquired_frame handle must not be null"
	frame := mln_acquired_frame(NULL)
	never := mln_acquired_frame(encode(.Acquired_Frame, 1 << 20 - 1, 1))

	set := mln_acquired_frame(1)
	expect_refused(
		t,
		out,
		_export_mln_map_acquire_frame(NULL, &set, out),
		.INVALID_ARGUMENT,
		"out_frame must point to the null handle",
	)
	expect_refused(
		t,
		out,
		_export_mln_map_acquire_frame(NULL, &frame, out),
		.INVALID_ARGUMENT,
		"mln_map handle must not be null",
	)
	testing.expect_value(t, frame, NULL)

	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_get_result(frame, nil, out),
		.INVALID_ARGUMENT,
		"out_result must not be null",
	)
	result := sized(mln_render_frame_result)
	expect_refused(t, out, _export_mln_acquired_frame_get_result(frame, &result, out), .INVALID_ARGUMENT, NO_FRAME)
	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_get_info(frame, nil, out),
		.INVALID_ARGUMENT,
		"out_info must not be null",
	)
	info := sized(mln_acquired_frame_info)
	expect_refused(t, out, _export_mln_acquired_frame_get_info(frame, &info, out), .INVALID_ARGUMENT, NO_FRAME)
	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_get_producer_sync(frame, nil, out),
		.INVALID_ARGUMENT,
		"out_sync must not be null",
	)
	sync_ := sized(mln_gpu_sync)
	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_get_producer_sync(frame, &sync_, out),
		.INVALID_ARGUMENT,
		NO_FRAME,
	)
	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_get_texture(frame, .METAL, nil, out),
		.INVALID_ARGUMENT,
		"out_texture must not be null",
	)
	texture := sized(mln_acquired_frame_texture)
	for kind in ([?]mln_acquired_frame_texture_kind{mln_acquired_frame_texture_kind(0), mln_acquired_frame_texture_kind(11)}) {
		expect_refused(
			t,
			out,
			_export_mln_acquired_frame_get_texture(frame, kind, &texture, out),
			.INVALID_ARGUMENT,
			"kind is invalid",
		)
	}
	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_get_texture(frame, .OPAQUE_FD, &texture, out),
		.INVALID_ARGUMENT,
		NO_FRAME,
	)

	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_release(frame, &sync_, out),
		.INVALID_ARGUMENT,
		"frame must be a live acquired frame handle",
	)
	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_release(never, nil, out),
		.INVALID_ARGUMENT,
		"consumer_completion must not be null",
	)
	for kind in ([?]mln_gpu_sync_kind{.OPEN_GL_FENCE, .VULKAN_TIMELINE_SEMAPHORE, .METAL_SHARED_EVENT, .D3D12_FENCE}) {
		sync_.kind = kind
		expect_refused(
			t,
			out,
			_export_mln_acquired_frame_release(never, &sync_, out),
			.INVALID_ARGUMENT,
			"consumer synchronization must have a nonzero handle",
		)
	}
	sync_.kind = .SYNC_FD
	sync_.handle = 1 << 40
	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_release(never, &sync_, out),
		.INVALID_ARGUMENT,
		"a sync file's handle must be a file descriptor, or -1",
	)
	// These name no object that has to be there, and only then is the frame
	// looked up.
	sync_.handle = 0
	for kind in ([?]mln_gpu_sync_kind{.CPU_COMPLETE, .QUEUE_ORDER, .SYNC_FD, mln_gpu_sync_kind(99)}) {
		sync_.kind = kind
		status_ := _export_mln_acquired_frame_release(never, &sync_, out)
		testing.expectf(t, status_ == .INVALID_ARGUMENT, "%v: %v", kind, status_)
		testing.expectf(t, strings.has_suffix(message(out), "was never created by this process"), "%v", kind)
	}

	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_view_begin(never, nil, out),
		.INVALID_ARGUMENT,
		"out_scope must not be null",
	)
	scope: rawptr
	expect_refused(t, out, _export_mln_acquired_frame_view_begin(frame, &scope, out), .INVALID_ARGUMENT, NO_FRAME)
	testing.expect(t, scope == nil)
	_export_mln_acquired_frame_view_end(nil)
	testing.expect_value(t, _export_mln_handle_dispose(u64(never), out), mln_status.INVALID_ARGUMENT)
}

// A runtime and a map whose exported ring of two IOSurfaces has a frame to
// acquire.
@(require_results)
exporting_map :: proc(t: ^testing.T, loc := #caller_location) -> (runtime_: mln_runtime_, map_: mln_map, ok: bool) {
	device_options := sized(mln_gpu_device_options)
	device_options.fields = {.BACKEND}
	device_options.backend = .METAL
	device := mln_gpu_device(NULL)
	testing.expect_value(
		t,
		_export_mln_gpu_device_create(&device_options, &device, nil),
		mln_status.OK,
		loc = loc,
	) or_return
	defer tests_dispose(device)
	runtime_ = create()
	map_options := tests_options(2.0)
	map_ = create_map(runtime_, &map_options)
	target := sized(mln_render_target)
	target.kind = .EXPORTED_RING
	target.data.exported_ring = {
		logical_size = {width = 16, height = 8},
		texture_count = 2,
		export_kinds = {.IO_SURFACE},
	}
	options := tests_attach_options()
	attached := waiter_make()
	status_ := _export_mln_map_attach_target(map_, &target, device, &options, &attached.descriptor, nil)
	if !testing.expect_value(t, status_, mln_status.OK, loc = loc) {
		waiter_unused(attached)
		return
	}
	testing.expect_value(t, waiter_status(attached), mln_status.OK, loc = loc) or_return
	testing.expect_value(t, demand(map_, {.FORCE}, 7), mln_status.OK, loc = loc) or_return
	result := wait_for_result(map_)
	testing.expect_value(t, result.disposition, mln_render_result.RENDERED, loc = loc) or_return
	return runtime_, map_, true
}

acquire :: proc(t: ^testing.T, map_: mln_map, loc := #caller_location) -> mln_acquired_frame {
	frame := mln_acquired_frame(NULL)
	testing.expect_value(t, _export_mln_map_acquire_frame(map_, &frame, nil), mln_status.OK, loc = loc)
	return frame
}

// What an acquired frame tells of itself, and which releases it takes: a view
// blocks one, a refused one leaves the frame, and one that succeeds retires it.
@(test)
port__acquired_frame__an_exported_frame_is_read_viewed_and_released_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	context.allocator = support.process_allocator()
	out := diagnostic()
	defer free(out)
	runtime_, map_, ok := exporting_map(t)
	if !ok {
		return
	}
	frame := acquire(t, map_)
	if !testing.expect(t, frame != NULL, "the ring has a frame") {
		return
	}
	// The one frame is with the host.
	testing.expect_value(t, acquire(t, map_), NULL)

	result := sized(mln_render_frame_result)
	testing.expect_value(t, _export_mln_acquired_frame_get_result(frame, &result, out), mln_status.OK)
	testing.expect_value(t, result.token, 7)
	testing.expect_value(t, result.disposition, mln_render_result.RENDERED)
	info := sized(mln_acquired_frame_info)
	testing.expect_value(t, _export_mln_acquired_frame_get_info(frame, &info, out), mln_status.OK)
	testing.expect_value(t, info.width, 32)
	testing.expect_value(t, info.height, 16)
	testing.expect_value(t, info.scale_factor, 2.0)
	testing.expect(t, info.slot < 2)
	producer := sized(mln_gpu_sync)
	testing.expect_value(t, _export_mln_acquired_frame_get_producer_sync(frame, &producer, out), mln_status.OK)
	testing.expect_value(t, producer.size, size_of(mln_gpu_sync))
	testing.expectf(
		t,
		producer.kind == .CPU_COMPLETE || (producer.kind == .METAL_SHARED_EVENT && producer.handle != 0),
		"%v",
		producer,
	)

	texture := sized(mln_acquired_frame_texture)
	testing.expect_value(t, _export_mln_acquired_frame_get_texture(frame, .IO_SURFACE, &texture, out), mln_status.OK)
	testing.expect_value(t, texture.kind, mln_acquired_frame_texture_kind.IO_SURFACE)
	testing.expect(t, texture.data.io_surface.surface != nil)
	testing.expect_value(t, _export_mln_acquired_frame_get_texture(frame, .METAL, &texture, out), mln_status.OK)
	testing.expect_value(t, texture.kind, mln_acquired_frame_texture_kind.METAL)
	testing.expect(t, texture.data.metal.texture != nil && texture.data.metal.device != nil)
	testing.expect(t, texture.data.metal.depth_texture == nil)
	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_get_texture(frame, .VULKAN, &texture, out),
		.UNSUPPORTED,
		DIFFERENT_BACKEND,
	)
	testing.expect_value(t, texture.kind, mln_acquired_frame_texture_kind.METAL)

	scope: rawptr
	testing.expect_value(t, _export_mln_acquired_frame_view_begin(frame, &scope, out), mln_status.OK)
	testing.expect(t, scope != nil)
	finished := sized(mln_gpu_sync)
	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_release(frame, &finished, out),
		.BUSY,
		"acquired frame has active borrowed views",
	)
	_export_mln_acquired_frame_view_end(scope)
	fence := sized(mln_gpu_sync)
	fence.kind = .OPEN_GL_FENCE
	fence.handle = 1
	for kind in ([?]mln_gpu_sync_kind{.OPEN_GL_FENCE, mln_gpu_sync_kind(99)}) {
		fence.kind = kind
		expect_refused(
			t,
			out,
			_export_mln_acquired_frame_release(frame, &fence, out),
			.UNSUPPORTED,
			"render backend does not support this gpu sync kind",
		)
	}
	// A sync file of -1 is a finished read, also where no session takes files.
	finished.kind = .SYNC_FD
	finished.handle = max(u64)
	testing.expect_value(t, _export_mln_acquired_frame_release(frame, &finished, out), mln_status.OK)
	testing.expect_value(t, _export_mln_acquired_frame_release(frame, &finished, out), mln_status.INVALID_STATE)
	testing.expect_value(t, _export_mln_acquired_frame_get_info(frame, &info, out), mln_status.INVALID_STATE)
	testing.expect_value(t, _export_mln_acquired_frame_view_begin(frame, &scope, out), mln_status.INVALID_STATE)
	tests_dispose(frame)
	snapshot_, status_ := snapshot(map_)
	testing.expect_value(t, status_, mln_status.OK)
	testing.expect_value(t, snapshot_.acquired_frame_count, 0)
	release_map(map_)
	release(runtime_)
}

// Disposing of a frame that a view holds keeps it from the session until the
// last view ends, and a lost session gives none of its objects.
@(test)
port__acquired_frame__a_disposed_frame_goes_back_once_its_last_view_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	context.allocator = support.process_allocator()
	out := diagnostic()
	defer free(out)
	runtime_, map_, ok := exporting_map(t)
	if !ok {
		return
	}
	expect_acquired :: proc(t: ^testing.T, map_: mln_map, count: u32, loc := #caller_location) {
		snapshot_, status_ := snapshot(map_)
		testing.expect_value(t, status_, mln_status.OK, loc = loc)
		testing.expect_value(t, snapshot_.acquired_frame_count, count, loc = loc)
	}
	frame := acquire(t, map_)
	if !testing.expect(t, frame != NULL, "the ring has a frame") {
		return
	}
	expect_acquired(t, map_, 1)
	scopes: [2]rawptr
	for &scope in scopes {
		testing.expect_value(t, _export_mln_acquired_frame_view_begin(frame, &scope, out), mln_status.OK)
	}
	tests_dispose(frame)
	tests_dispose(frame)
	result := sized(mln_render_frame_result)
	testing.expect_value(t, _export_mln_acquired_frame_get_result(frame, &result, out), mln_status.INVALID_STATE)
	expect_acquired(t, map_, 1)
	_export_mln_acquired_frame_view_end(scopes[0])
	expect_acquired(t, map_, 1)
	_export_mln_acquired_frame_view_end(scopes[1])
	expect_acquired(t, map_, 0)

	testing.expect_value(t, demand(map_, {.FORCE}, 8), mln_status.OK)
	wait_for_result(map_)
	frame = acquire(t, map_)
	if !testing.expect(t, frame != NULL, "the ring has another frame") {
		return
	}
	// The frame's result outlives its session; the session's objects don't.
	abandoned := sized(mln_render_abandon_result)
	testing.expect_value(t, _export_mln_map_abandon_target(map_, false, &abandoned, out), mln_status.OK)
	testing.expect_value(t, _export_mln_acquired_frame_get_result(frame, &result, out), mln_status.OK)
	testing.expect_value(t, result.token, 8)
	LOST :: "the render session failed, or was detached, abandoned, or disposed"
	producer := sized(mln_gpu_sync)
	expect_refused(t, out, _export_mln_acquired_frame_get_producer_sync(frame, &producer, out), .TARGET_LOST, LOST)
	texture := sized(mln_acquired_frame_texture)
	expect_refused(
		t,
		out,
		_export_mln_acquired_frame_get_texture(frame, .IO_SURFACE, &texture, out),
		.TARGET_LOST,
		LOST,
	)
	expect_refused(t, out, _export_mln_acquired_frame_view_begin(frame, &scopes[0], out), .TARGET_LOST, LOST)
	tests_dispose(frame)
	release_map(map_)
	release(runtime_)
}
