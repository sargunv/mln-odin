package mln_backends_gl

// The device of a browser: the WebGL2 context that renderers draw on, a host's, or each
// one's own.
//
// WebGL has no share groups, so nothing that a renderer makes on one context is there on
// another.

import "base:runtime"

import mln_gfx "mln:gfx"
import web "mln:sys/web"

// WebGL2, for renderers of a browser. Clones (`device_clone`) are of one context where it is
// a host's; free each with `device_destroy`.
Device :: struct {
	// The host's `WebGL2RenderingContext`, or none: then each renderer draws on the context
	// of its canvas, or offscreen on one of its own.
	wrapped:          web.Object, // Owned.
	// The GPU that a context the library makes asks the browser for.
	power_preference: mln_gfx.Power_Preference,
}

// WebGL2 on the contexts of the renderers' canvases, on the GPU that `power_preference` asks
// the browser for. Free it with `device_destroy`.
@(require_results)
device_make :: proc(power_preference: mln_gfx.Power_Preference = .Default) -> Device {
	return {power_preference = power_preference}
}

// The host's `context_`, a `WebGL2RenderingContext`, for renderers to draw in, between what
// the host draws. Borrows `context_` for the call, and holds the context itself. The host
// restores it after a loss, or doesn't.
//
// Fails with `Error_Kind.Invalid_Argument` for another value. Free it with `device_destroy`.
device_from_object :: proc(context_: web.Object) -> (device: Device, err: mln_gfx.Error) {
	if !webgl2_is(context_) {
		return {}, mln_gfx.error_invalid_argument("a WebGL device wraps a WebGL2RenderingContext")
	}
	return {wrapped = web.object_clone(context_)}, nil
}

@(require_results)
device_clone :: proc(self: ^Device) -> Device {
	return {wrapped = web.object_clone(self.wrapped), power_preference = self.power_preference}
}

device_destroy :: proc(self: ^Device) {
	web.object_destroy(&self.wrapped)
	self^ = {}
}

// Whether the device is a host's context.
@(require_results)
device_is_host :: proc(self: ^Device) -> bool {
	return self.wrapped != {}
}

// A renderable `RGBA8` texture of `size` pixels in the host's context, for the host to write
// and publish as frames of a dynamic image. It leaves no texture bound to the active unit.
// Free it with `allocated_texture_destroy`.
//
// Fails with `Error_Kind.Unsupported` on a device without a host's context, with
// `Error_Kind.Invalid_Argument` for a size the context can't make, and with
// `Error_Kind.Failed` where WebGL makes no storage. Returns memory from `allocator`.
device_allocate_texture :: proc(
	self: ^Device,
	size: mln_gfx.Size,
	allocator := context.allocator,
) -> (
	texture: Allocated_Texture,
	err: mln_gfx.Error,
) {
	if !device_is_host(self) {
		return {}, mln_gfx.error_unsupported("only a device of the host's WebGL2 context allocates textures")
	}
	if mln_gfx.size_is_empty(size) {
		return {}, mln_gfx.error_invalid_argument("WebGL texture dimensions must be positive")
	}
	error: u32
	made := webgl2_texture_create(self.wrapped, size.width, size.height, &error)
	if error != 0 {
		return {}, mln_gfx.error_failedf("WebGL2 could not allocate texture storage (GL error %#x)", error)
	}
	if made == {} {
		return {}, mln_gfx.error_invalid_argument("WebGL texture dimensions exceed device limit")
	}
	return {texture = made, size = size, storage = texture_storage_create(self, made, allocator)}, nil
}

// The functions and the context of a renderer without a canvas: the host's, or one of a
// canvas of its own. Free the context with `platform_context_destroy`.
//
// Fails as `webgl2_of_canvas` and `web_context_create` do.
@(private)
device_create_context :: proc(
	self: ^Device,
	allocator: runtime.Allocator,
) -> (
	gl: Gl,
	platform_: ^Platform_Context,
	err: mln_gfx.Error,
) {
	if device_is_host(self) {
		return web_context_create(web.object_clone(self.wrapped), .Host, allocator)
	}
	canvas := canvas_create()
	defer web.object_destroy(&canvas)
	// The context holds its canvas.
	webgl2 := webgl2_of_canvas(canvas, self.power_preference) or_return
	return web_context_create(webgl2, .Offscreen, allocator)
}

// The device has no textures to delete: a browser's one thread deletes each at once.
@(private)
device_drain_retired_textures :: proc(self: ^Device, gl: ^Gl) {}
