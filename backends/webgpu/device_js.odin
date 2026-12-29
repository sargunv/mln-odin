package mln_backends_webgpu

// The browser's WebGPU device, what it can do, and how a page gets one.

import "base:runtime"
import "core:strings"

import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

// A `GPUTextureFormat` that a canvas's WebGPU context takes.
Surface_Format :: enum {
	Bgra8_Unorm,
	Rgba8_Unorm,
	Rgba16_Float,
}

@(private, rodata)
surface_texture_formats := [Surface_Format]mln_gfx.Texture_Format {
	.Bgra8_Unorm  = .Bgra8_Unorm,
	.Rgba8_Unorm  = .Rgba8_Unorm,
	.Rgba16_Float = .Rgba16_Float,
}

// What webgpu.js's `deviceInfo` says of a device, in its order.
@(private)
Device_Info :: struct {
	device:                                Object,
	queue:                                 Object,
	// Where the browser leaves the device's loss and errors.
	state:                                 Object,
	has_depth32_float_stencil8:            b32,
	min_uniform_buffer_offset_alignment:   u32,
	min_storage_buffer_offset_alignment:   u32,
	max_texture_dimension_2d:              u32,
	max_storage_buffers_per_shader_stage:  u32,
	max_storage_textures_per_shader_stage: u32,
	max_compute_workgroup_size_x:          u32,
	max_compute_workgroup_size_y:          u32,
	max_compute_invocations_per_workgroup: u32,
	is_fallback_adapter:                   b32,
	max_buffer_size:                       u32,
	// Whether passes and bundles take the draw's index as immediate data.
	immediates:                            b32,
	transient_attachments:                 b32,
}
#assert(size_of(Device_Info) == 16 * size_of(u32))

// Whether the device makes mips with `mln_gfx.WEBGPU_MIPMAP_COMPUTE_SHADER`.
@(private, require_results)
device_info_supports_compute_mipmaps :: proc(self: ^Device_Info) -> bool {
	size :: mln_gfx.WEBGPU_MIPMAP_WORKGROUP
	return(
		self.max_storage_textures_per_shader_stage >= 1 &&
		self.max_compute_workgroup_size_x >= size &&
		self.max_compute_workgroup_size_y >= size &&
		self.max_compute_invocations_per_workgroup >= size * size \
	)
}

// What clones of a device share.
@(private)
Device_Shared :: struct {
	using arc: support.Arc,
	// Its first three objects are owned.
	info:      Device_Info,
	lost:      string, // Owned; empty while the device isn't lost.
}

@(private = "file")
device_shared_destroy :: proc(self: ^Device_Shared) {
	delete(self.lost, self.allocator)
	device_info_destroy(&self.info)
}

@(private = "file")
device_info_destroy :: proc(self: ^Device_Info) {
	web.object_destroy(&self.state)
	web.object_destroy(&self.queue)
	web.object_destroy(&self.device)
}

// A browser's WebGPU device that renderers share. Clones (`device_clone`) name
// the same one; free each with `device_destroy`.
Device :: struct {
	shared: ^Device_Shared, // Strong.
}

// What `device_request` calls once, with a device, which it owns, or with an
// error.
Device_Done :: support.Closure(proc(env: rawptr, device: Device, err: mln_gfx.Error))

// A request that the browser hasn't answered.
@(private)
Device_Request :: struct {
	info:      Device_Info,
	done:      Device_Done, // Owned.
	allocator: runtime.Allocator,
}

// Asks the browser for a device on the adapter it prefers by `preference`, and
// calls `done` on a later turn of the event loop. The error is
// `Error_Kind.Unsupported` in a browser without WebGPU or an adapter, and
// `Error_Kind.Failed` when the browser refuses the device.
//
// Takes ownership of `done`. The device's memory is from `allocator`.
device_request :: proc(preference: mln_gfx.Power_Preference, done: Device_Done, allocator := context.allocator) {
	request := new(Device_Request, allocator)
	request^ = {
		done      = done,
		allocator = allocator,
	}
	device_start_request(i32(preference), request)
}

// A module has every exported proc, called or not, so one that draws with WebGL2 alone
// leaves these out, and what they import.
when mln_gfx.FEATURE_WGSL {
	// Where webgpu.js puts what it says of the device that answers `request`.
	@(export, private = "file")
	mln_js_webgpu_request_info :: proc "c" (request: ^Device_Request) -> ^Device_Info {
		return &request.info
	}

	// Answers `request`: with the device of its info, with an error whose text is
	// left for `text_take`, or, for neither, that there is no adapter.
	@(export, private = "file")
	mln_js_webgpu_requested :: proc "c" (request: ^Device_Request, made: b32, error_size: i32) {
		context = support.thread_context(support.process_allocator())
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		answered := request^
		free(request, answered.allocator)
		defer support.closure_destroy(&answered.done)
		device: Device
		err: mln_gfx.Error
		switch {
		case bool(made):
			device = device_from_info(answered.info, answered.allocator)
		case error_size != 0:
			err = mln_gfx.error_failedf("requesting a WebGPU device: %s", take_text(error_size))
		case:
			err = mln_gfx.error_unsupported("the browser has no WebGPU adapter")
		}
		answered.done.call(answered.done.env, device, err)
	}
}

// The host's `GPUDevice`, so that renderers and the host's textures share its
// queue. Borrows `device` for the call, and holds the `GPUDevice` itself.
//
// Fails with `Error_Kind.Invalid_Argument` for another value. Returns memory
// from `allocator`; free it with `device_destroy`.
device_from_object :: proc(device: web.Object, allocator := context.allocator) -> (made: Device, err: mln_gfx.Error) {
	info: Device_Info
	if !device_wrap(device, &info) {
		return {}, mln_gfx.error_invalid_argument("expected a browser GPUDevice")
	}
	return device_from_info(info, allocator), nil
}

// Takes ownership of the objects of `info`.
@(private = "file", require_results)
device_from_info :: proc(info: Device_Info, allocator: runtime.Allocator) -> Device {
	info := info
	info.min_uniform_buffer_offset_alignment = max(info.min_uniform_buffer_offset_alignment, 4)
	info.min_storage_buffer_offset_alignment = max(info.min_storage_buffer_offset_alignment, 4)
	return {support.arc_create(Device_Shared{info = info}, device_shared_destroy, allocator)}
}

@(require_results)
device_clone :: proc(self: ^Device) -> Device {
	return {support.arc_clone(self.shared)}
}

device_destroy :: proc(self: ^Device) {
	support.arc_release(self.shared)
	self^ = {}
}

// Whether both name one device: clones of each other, or made of one
// `GPUDevice`.
@(require_results)
device_equal :: proc(a, b: ^Device) -> bool {
	return a.shared == b.shared || web.object_equal(a.shared.info.device, b.shared.info.device)
}

// Why the device was lost, once it is; false while it isn't. Borrowed: valid
// while the device lives.
@(require_results)
device_lost :: proc(self: ^Device) -> (reason: string, lost: bool) {
	shared := self.shared
	if shared.lost == "" {
		size := device_lost_reason(shared.info.state)
		if size == 0 {
			return "", false
		}
		shared.lost = strings.clone(take_text(size), shared.allocator)
	}
	return shared.lost, true
}

// The browser's `GPUDevice`, for making textures on the same queue. Borrowed:
// valid while the device lives.
@(require_results)
device_object :: proc(self: ^Device) -> web.Object {
	return self.shared.info.device
}

// The `GPUQueue` of `device_object`. Borrowed: valid while the device lives.
@(require_results)
device_queue :: proc(self: ^Device) -> web.Object {
	return self.shared.info.queue
}

// Takes the first error of the device since the last call, which it logs. Its
// text is in temp memory.
@(private)
device_take_error :: proc(self: ^Device) -> (error: string, failed: bool) {
	size := device_error_take(self.shared.info.state)
	if size == 0 {
		return "", false
	}
	error = take_text(size)
	support.log_event(.Error, LOG_TARGET_RENDER, "WebGPU device error", {"error", error})
	return error, true
}

// The depth and stencil format of the targets that have their own.
@(private, require_results)
device_depth_stencil_format :: proc(self: ^Device) -> mln_gfx.Texture_Format {
	return .Depth32_Float_Stencil8 if self.shared.info.has_depth32_float_stencil8 else .Depth24_Plus_Stencil8
}
