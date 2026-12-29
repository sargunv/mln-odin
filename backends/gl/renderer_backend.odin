#+build !js
package mln_backends_gl

// A renderer's backend, and the GL context that it calls. What the backend draws into is a
// `mln_gfx.Frame_Target` built on it, such as `mln_gfx.Offscreen_Target`.

import mln_gfx "mln:gfx"

// The platform's GL context, which a `Gl_Context` makes current around the calls that use
// it.
@(private)
Platform_Context :: struct {
	vtable: ^Platform_Context_VTable,
}

// The methods of `Platform_Context`.
@(private)
Platform_Context_VTable :: struct {
	make_current:     proc(self: ^Platform_Context),
	done_current:     proc(self: ^Platform_Context),
	// Optional: false without it.
	take_state_lost:  proc(self: ^Platform_Context) -> bool,
	// Whether a host draws on the context between the backend's uses of it, with GL state
	// that the backend's binds would change for it.
	shared_with_host: bool,
	// Frees the context and `self`.
	destroy:          proc(self: ^Platform_Context),
}

@(private)
platform_context_make_current :: proc(self: ^Platform_Context) {
	self.vtable.make_current(self)
}

@(private)
platform_context_done_current :: proc(self: ^Platform_Context) {
	self.vtable.done_current(self)
}

// Whether something else used the context since the last `platform_context_make_current`, so
// that the GL state cached for it is gone. Reading it clears it.
@(private)
platform_context_take_state_lost :: proc(self: ^Platform_Context) -> bool {
	return self.vtable.take_state_lost != nil && self.vtable.take_state_lost(self)
}

// Nil is allowed.
@(private)
platform_context_destroy :: proc(self: ^Platform_Context) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

// A GL context: the platform's, the functions that call it and the GL state last set on it.
// Each call that uses it makes it current for the call with `gl_context_make_current`; calls
// inside it keep it current.
@(private)
Gl_Context :: struct {
	gl:       Gl,
	state:    State,
	platform: ^Platform_Context, // Owned.
	// How many calls have the context current.
	depth:    int,
}

@(private)
gl_context_destroy :: proc(self: ^Gl_Context) {
	platform_context_destroy(self.platform)
	self^ = {}
}

// Makes the context current, unless a call outside this one has it current already. Where
// something else used the context since, the cached GL state is forgotten. End each call with
// `gl_context_done_current`.
@(private)
gl_context_make_current :: proc(self: ^Gl_Context) {
	self.depth += 1
	if self.depth == 1 {
		platform_context_make_current(self.platform)
		if platform_context_take_state_lost(self.platform) {
			self.state = {}
		}
	}
}

// Ends a `gl_context_make_current`: the outermost one lets go of the context.
@(private)
gl_context_done_current :: proc(self: ^Gl_Context) {
	self.depth -= 1
	if self.depth == 0 {
		platform_context_done_current(self.platform)
	}
}

// A renderer's backend on a context of a `Device`'s share group: the `Gl_Gpu` that its
// resources belong to.
//
// It implements `mln_gfx.Renderer_Backend` through `renderer_backend`, which lends the
// `Gl_Gpu` with the context current: the calls in between don't each make it current and
// release it, which flushes on Mesa. It must not move while that interface or its `Gpu` is
// in use, and is used on one thread at a time. Make it with `renderer_backend_make`; free it
// with `renderer_backend_destroy`.
Renderer_Backend :: struct {
	renderer_backend: mln_gfx.Renderer_Backend,
	gpu:              Gl_Gpu, // Owned.
}

// A backend on a context of its own in `device`'s share group, or on turns in the device's
// one context. It clones `device`.
//
// Fails as `device_make` does for the context. Returns memory from `allocator`; free it with
// `renderer_backend_destroy`.
@(require_results)
renderer_backend_make :: proc(
	device: ^Device,
	allocator := context.allocator,
) -> (
	backend: Renderer_Backend,
	err: mln_gfx.Error,
) {
	gl, platform := device_create_context(device, allocator) or_return
	return renderer_backend_on(device, gl, platform, allocator), nil
}

// A backend on `platform_`'s context, as `gl_gpu_on` makes its `Gpu`: `device` is nil for a
// context of no share group, such as a window's.
@(private)
@(require_results)
renderer_backend_on :: proc(
	device: ^Device,
	gl: Gl,
	platform_: ^Platform_Context,
	allocator := context.allocator,
) -> Renderer_Backend {
	return {renderer_backend = {vtable = &renderer_backend_vtable}, gpu = gl_gpu_on(device, gl, platform_, allocator)}
}

renderer_backend_destroy :: proc(self: ^Renderer_Backend) {
	gl_gpu_destroy(&self.gpu)
	self^ = {}
}

// The device the backend renders on, the zero value for a window's context
// (`surface_target_make`). Borrowed: valid while `self` lives.
@(require_results)
renderer_backend_device :: proc(self: ^Renderer_Backend) -> ^Device {
	return &self.gpu.device
}

// `GL_RENDERER`: the name of the GL implementation. Borrowed: valid while `self` lives.
@(require_results)
renderer_backend_renderer_name :: proc(self: ^Renderer_Backend) -> string {
	return self.gpu.renderer
}

@(private = "file", rodata)
renderer_backend_vtable := mln_gfx.Renderer_Backend_VTable {
	gpu     = renderer_backend_gpu,
	end_gpu = renderer_backend_end_gpu,
}

@(private = "file")
renderer_backend_gpu :: proc(backend: ^mln_gfx.Renderer_Backend) -> ^mln_gfx.Gpu {
	self := container_of(backend, Renderer_Backend, "renderer_backend")
	gl_context_make_current(&self.gpu.gl_context)
	return &self.gpu.gpu
}

@(private = "file")
renderer_backend_end_gpu :: proc(backend: ^mln_gfx.Renderer_Backend, gpu: ^mln_gfx.Gpu) {
	self := container_of(backend, Renderer_Backend, "renderer_backend")
	gl_gpu_end_frame(&self.gpu)
	gl_context_done_current(&self.gpu.gl_context)
}

// A GL context that shares textures with a `Device`, for hosts that draw dynamic `Gl_Image`s
// on the map's share group. It is used on one thread at a time.
Shared_Context :: struct {
	device:   Device, // Owned.
	gl:       Gl,
	platform: ^Platform_Context, // Owned.
}

// A context in `device`'s share group, or turns in its one context. It clones `device`.
//
// Fails as `renderer_backend_make` does. Returns memory from `allocator`; free it with
// `shared_context_destroy`.
@(require_results)
shared_context_make :: proc(
	device: ^Device,
	allocator := context.allocator,
) -> (
	shared: Shared_Context,
	err: mln_gfx.Error,
) {
	gl, platform := device_create_context(device, allocator) or_return
	return {device = device_clone(device), gl = gl, platform = platform}, nil
}

shared_context_destroy :: proc(self: ^Shared_Context) {
	platform_context_destroy(self.platform)
	device_destroy(&self.device)
	self^ = {}
}

// Makes the context current on the thread until the end of the caller's scope, which gives
// the thread back the one it had. The functions are Borrowed: valid until then.
@(deferred_in = shared_context_end)
shared_context_gl :: proc(self: ^Shared_Context) -> ^Gl {
	platform_context_make_current(self.platform)
	device_drain_retired_textures(&self.device, &self.gl)
	return &self.gl
}

@(private = "file")
shared_context_end :: proc(self: ^Shared_Context) {
	platform_context_done_current(self.platform)
}
