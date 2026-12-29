#+build !js
package mln_backends_gl

import "base:runtime"
import mln_gfx "mln:gfx"
import "mln:support"

// Frames presented to the host's own EGL surface, through a context in the host's share
// group that is current on it.

// The host's `EGLSurface`, on the display of a device that wraps the host's EGL context, with
// that context's config: live, and it outlives the targets that present to it.
Host_Surface :: distinct Egl_Surface

// It implements `mln_gfx.Frame_Target` through `frame_target`, and is held by value. Make it
// with `host_surface_target_make`; it owns nothing.
Host_Surface_Target :: struct {
	frame_target: mln_gfx.Frame_Target,
	egl:          ^Egl, // Borrowed: valid for the life of the process.
	display:      Egl_Display,
	surface:      Host_Surface,
	size:         mln_gfx.Size,
	// The frame's default framebuffer, imported into the backend's `Gl_Gpu`.
	image:        Maybe(Frame_Import),
}

// A backend of a context in `device`'s share group, the host's, current on the host's
// `surface`, and a target that presents to it at `size` pixels.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` on a device of the library's, and with
// `mln_gfx.Error_Kind.Failed` when EGL makes no context. The backend is of memory from
// `allocator`; free it with `renderer_backend_destroy`.
@(require_results)
host_surface_target_make :: proc(
	device: ^Device,
	surface: Host_Surface,
	size: mln_gfx.Size,
	allocator: runtime.Allocator = context.allocator,
) -> (
	backend: Renderer_Backend,
	target: Host_Surface_Target,
	err: mln_gfx.Error,
) {
	gl, platform := device_create_surface_context(device, Egl_Surface(surface), allocator) or_return
	egl, display := device_display(device)
	target = {
		frame_target = {vtable = &host_surface_target_vtable},
		egl = egl,
		display = display,
		surface = surface,
		size = size,
	}
	return renderer_backend_on(device, gl, platform, allocator), target, nil
}

// `destroy` is nil: the target is held by value.
@(private = "file", rodata)
host_surface_target_vtable := mln_gfx.Frame_Target_VTable {
	begin_frame = host_surface_target_begin_frame,
	end_frame   = host_surface_target_end_frame,
	resize      = host_surface_target_resize,
	tear_down   = host_surface_target_tear_down,
}

// Draws the next frame at `size` pixels, which the host's surface has.
@(private = "file")
host_surface_target_resize :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu, size: mln_gfx.Size) {
	container_of(target, Host_Surface_Target, "frame_target").size = size
}

@(private = "file")
host_surface_target_begin_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	image: mln_gfx.Frame_Image,
	ok: bool,
) {
	self := container_of(target, Host_Surface_Target, "frame_target")
	if self.image == nil {
		self.image = default_framebuffer_import(container_of(gpu, Gl_Gpu, "gpu"), self.size) or_return
	}
	return frame_import_image(&self.image)
}

@(private = "file")
host_surface_target_end_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	handoff: mln_gfx.Handoff,
	err: mln_gfx.Error,
) {
	self := container_of(target, Host_Surface_Target, "frame_target")
	gpu := container_of(gpu, Gl_Gpu, "gpu")
	if self.image == nil {
		return mln_gfx.Handoff_Dropped{}, nil
	}
	flushed := mln_gfx.gpu_flush(&gpu.gpu, .No)
	frame_import_release(&self.image, gpu)
	if flushed != nil {
		return {}, mln_gfx.error_failedf("Submitting a host surface's frame failed: %s", gpu_error_text(flushed))
	}
	gl_gpu_enter(gpu)
	surface_swap(self.egl, self.display, Egl_Surface(self.surface)) or_return
	return mln_gfx.Handoff_Presented{}, nil
}

@(private = "file")
host_surface_target_tear_down :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu) {
	self := container_of(target, Host_Surface_Target, "frame_target")
	frame_import_release(&self.image, container_of(gpu, Gl_Gpu, "gpu"))
}

// Presents what the current context drew on `surface`.
@(private)
surface_swap :: proc(egl: ^Egl, display: Egl_Display, surface: Egl_Surface) -> mln_gfx.Error {
	if egl.SwapBuffers(display, surface) {
		return nil
	}
	error := egl_error_text(egl.GetError())
	support.log_event(.Error, LOG_TARGET_GRAPHICS_BACKEND, "eglSwapBuffers() failed", {"error", error})
	return mln_gfx.error_failedf("eglSwapBuffers() failed: %s", error)
}
