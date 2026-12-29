package mln_backends_d3d12

import mln_gfx "mln:gfx"

// A renderer's backend on a `Device`: the `D3d12_Gpu` that its resources belong to.
//
// It implements `mln_gfx.Renderer_Backend` through `renderer_backend`. It must not move
// while that interface or its `Gpu` is in use. Make it with `renderer_backend_make`; free
// it with `renderer_backend_destroy`.
Renderer_Backend :: struct {
	renderer_backend: mln_gfx.Renderer_Backend,
	gpu:              D3d12_Gpu, // Owned.
}

// A backend on `device`, which it clones. Backends on one device render independently,
// each submitting to the device's queue.
//
// Fails with `Error_Kind.Failed` when a D3D12 call fails. Returns memory from `allocator`;
// free it with `renderer_backend_destroy`.
@(require_results)
renderer_backend_make :: proc(
	device: ^Device,
	allocator := context.allocator,
) -> (
	backend: Renderer_Backend,
	err: mln_gfx.Error,
) {
	gpu, gpu_err := d3d12_gpu_make(device, allocator)
	if gpu_err != nil {
		return {}, mln_gfx.error_failed(gpu_error_text(gpu_err))
	}
	return {renderer_backend = {vtable = &renderer_backend_vtable}, gpu = gpu}, nil
}

renderer_backend_destroy :: proc(self: ^Renderer_Backend) {
	d3d12_gpu_destroy(&self.gpu)
	self^ = {}
}

// The device that the backend renders on. Borrowed: valid while `self` lives.
@(require_results)
renderer_backend_device :: proc(self: ^Renderer_Backend) -> ^Device {
	return &self.gpu.device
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
