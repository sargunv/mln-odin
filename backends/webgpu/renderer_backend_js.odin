package mln_backends_webgpu

import mln_gfx "mln:gfx"

// A renderer's backend on a `Device`: the `Web_Gpu` that its resources belong
// to, and that the targets built on it import their textures into.
//
// It implements `mln_gfx.Renderer_Backend` through `renderer_backend`. It must
// not move while that interface or its `Gpu` is in use. Make it with
// `renderer_backend_make`; free it with `renderer_backend_destroy`.
Renderer_Backend :: struct {
	renderer_backend: mln_gfx.Renderer_Backend,
	gpu:              Web_Gpu, // Owned.
}

// A backend on `device`, which it clones. Returns memory from `allocator`; free
// with `renderer_backend_destroy`.
@(require_results)
renderer_backend_make :: proc(device: ^Device, allocator := context.allocator) -> Renderer_Backend {
	return {renderer_backend = {vtable = &renderer_backend_vtable}, gpu = web_gpu_make(device, allocator)}
}

renderer_backend_destroy :: proc(self: ^Renderer_Backend) {
	web_gpu_destroy(&self.gpu)
	self^ = {}
}

// The device that the backend renders on. Borrowed: valid while the backend
// lives.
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
