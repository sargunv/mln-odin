#+build !js
package mln_backends_gl

import mln_gfx "mln:gfx"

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
