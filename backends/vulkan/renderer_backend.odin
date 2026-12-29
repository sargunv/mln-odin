package mln_backends_vulkan

import "core:strings"
import mln_gfx "mln:gfx"

// A renderer's backend on a `Device`, which backends on any thread share: the
// `Vulkan_Gpu` that its resources belong to and that submits its frames.
//
// It implements `mln_gfx.Renderer_Backend` through `renderer_backend`. It must not move
// while that interface or its `Gpu` is in use. Make it with `renderer_backend_make`;
// free it with `renderer_backend_destroy`.
Renderer_Backend :: struct {
	renderer_backend: mln_gfx.Renderer_Backend,
	gpu:              Vulkan_Gpu, // Owned.
}

// A backend on `device`, which it clones, for offscreen and borrowed targets, with one
// frame in flight.
//
// Fails with `Error_Kind.Failed` when a Vulkan call fails. Returns memory from
// `allocator`; free it with `renderer_backend_destroy`.
@(require_results)
renderer_backend_make :: proc(
	device: ^Device,
	allocator := context.allocator,
) -> (
	backend: Renderer_Backend,
	err: mln_gfx.Error,
) {
	return renderer_backend_with_frames(device, 1, allocator)
}

// A backend on `device` that presents to windows, with two frames in flight.
//
// Fails as `renderer_backend_make` does, and with `Error_Kind.Unsupported` when the
// device can't present.
@(require_results)
renderer_backend_presenting :: proc(
	device: ^Device,
	allocator := context.allocator,
) -> (
	backend: Renderer_Backend,
	err: mln_gfx.Error,
) {
	if !device_presents(device) {
		return {}, mln_gfx.error_unsupported("The Vulkan device presents to no windows")
	}
	return renderer_backend_with_frames(device, 2, allocator)
}

@(private = "file")
renderer_backend_with_frames :: proc(
	device: ^Device,
	max_frames: u32,
	allocator := context.allocator,
) -> (
	backend: Renderer_Backend,
	err: mln_gfx.Error,
) {
	gpu, gpu_err := vulkan_gpu_with_frames(device, max_frames, allocator)
	if gpu_err != nil {
		b := strings.builder_make(context.temp_allocator)
		mln_gfx.gpu_error_format(&b, gpu_err)
		return {}, mln_gfx.error_failed(strings.to_string(b))
	}
	return {renderer_backend = {vtable = &renderer_backend_vtable}, gpu = gpu}, nil
}

renderer_backend_destroy :: proc(self: ^Renderer_Backend) {
	vulkan_gpu_destroy(&self.gpu)
	self^ = {}
}

// The device that the backend renders on. Borrowed: valid while `self` lives.
@(private)
@(require_results)
renderer_backend_device :: proc(self: ^Renderer_Backend) -> ^Device {
	return &self.gpu.device
}

// The name of the GPU. Borrowed: valid while `self` lives.
@(require_results)
renderer_backend_device_name :: proc(self: ^Renderer_Backend) -> string {
	return fixed_string(&self.gpu.device.shared.properties.deviceName)
}

// Whether the device renders on the CPU, as lavapipe does.
@(require_results)
renderer_backend_is_software_device :: proc(self: ^Renderer_Backend) -> bool {
	return self.gpu.device.shared.properties.deviceType == .CPU
}

// `end_gpu` is nil: nothing ends with the borrow of the `Gpu`.
@(private = "file", rodata)
renderer_backend_vtable := mln_gfx.Renderer_Backend_VTable {
	gpu = renderer_backend_gpu,
}

@(private = "file")
renderer_backend_gpu :: proc(backend: ^mln_gfx.Renderer_Backend) -> ^mln_gfx.Gpu {
	return &container_of(backend, Renderer_Backend, "renderer_backend").gpu.gpu
}
