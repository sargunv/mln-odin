#+build !js
package mln_backends_gl

import "base:runtime"
import mln_gfx "mln:gfx"
import "mln:support"

// The target of a native window: frames presented to an EGL window surface (egl_window.odin),
// from an OpenGL ES 3.0 context of the window's display.
//
// An overlay can draw over each frame before it is presented (an app's controls), and a
// presented frame can be copied.

// Frames presented to a window, from a GL context of the window's own, which the backend's
// `Gl_Gpu` owns with the window's surface.
//
// It implements `mln_gfx.Frame_Target` through `frame_target`, and is held by value. Its
// tear-down stops presenting to the window and destroys the overlay with the context current.
// A target destroyed without it leaves the window's surface to the backend. Make it with
// `surface_target_make`; free it with `surface_target_destroy`.
Surface_Target :: struct {
	frame_target:       mln_gfx.Frame_Target,
	window:             ^Egl_Window, // Borrowed: valid while the backend lives.
	overlay:            Maybe(Overlay), // Owned.
	readback_requested: bool,
	readback:           Maybe(mln_gfx.Frame_Pixels), // Owned.
	size:               mln_gfx.Size,
	// The frame's default framebuffer, imported into the backend's `Gl_Gpu`.
	image:              Maybe(Frame_Import),
	// Whether a frame began and hasn't ended. Until it ends, each `begin_frame` returns its
	// image, as `mln_gfx.Frame_Target` asks, even when the window went away in between.
	in_frame:           bool,
	allocator:          runtime.Allocator,
}

// A backend on a context of `window`'s display, and a target that presents frames of
// `framebuffer_size` pixels to `window`, a Wayland surface, an Xlib window, an Android window
// or an OpenHarmony window. It takes the window over with its first frame, not before: until
// then another target may present to it. With `cap_frame_rate`, presenting to an X11 window
// waits for the display. Presenting to the other windows never waits. Takes ownership of
// `window`, a strong reference.
//
// Fails with `mln_gfx.Error_Kind.Failed` when EGL has no OpenGL ES 3.0 context for the window.
// Returns memory from `allocator`; free the target with `surface_target_destroy` and then the
// backend with `renderer_backend_destroy`.
@(require_results)
surface_target_make :: proc(
	window: ^mln_gfx.Window,
	framebuffer_size: mln_gfx.Size,
	cap_frame_rate: bool,
	allocator := context.allocator,
) -> (
	backend: Renderer_Backend,
	target: Surface_Target,
	err: mln_gfx.Error,
) {
	egl_window, failure := egl_window_create(window, framebuffer_size, cap_frame_rate, allocator)
	if message, failed := failure.?; failed {
		return {}, {}, mln_gfx.error_failed(message)
	}
	// Current without a surface where EGL can, which leaves the window alone.
	if !egl_window_make_current(egl_window) {
		egl_window.surfaceless = false
		egl_window.state = .Presenting_Off_Surface
		if !egl_window_make_current(egl_window) {
			message := egl_error(egl_window.egl, "Switching OpenGL context failed")
			platform_context_destroy(&egl_window.platform_context)
			return {}, {}, mln_gfx.error_failed(message)
		}
	}
	gl, missing := gl_load(egl_window.egl, proc(egl: ^Egl, name: cstring) -> rawptr {
		return egl.GetProcAddress(name)
	})
	egl_window_clear_current(egl_window)
	if missing != "" {
		platform_context_destroy(&egl_window.platform_context)
		return {}, {}, mln_gfx.error_unsupportedf("OpenGL has no %s", missing)
	}
	target = {
		frame_target = {vtable = &surface_target_vtable},
		window = egl_window,
		size = framebuffer_size,
		allocator = allocator,
	}
	return renderer_backend_on(nil, gl, &egl_window.platform_context, allocator), target, nil
}

surface_target_destroy :: proc(self: ^Surface_Target) {
	surface_target_drop_overlay(self)
	if readback, has_readback := &self.readback.?; has_readback {
		mln_gfx.frame_pixels_destroy(readback)
	}
	self^ = {}
}

@(private = "file")
surface_target_drop_overlay :: proc(self: ^Surface_Target) {
	if overlay, has_overlay := &self.overlay.?; has_overlay {
		support.closure_destroy(overlay)
		self.overlay = nil
	}
}

// Draws `overlay` over each frame from now on, or nothing for nil. The overlay it had goes
// with the context of `gpu`, the backend's, current. Takes ownership of `overlay`.
surface_target_set_overlay :: proc(self: ^Surface_Target, gpu: ^Gl_Gpu, overlay: Maybe(Overlay)) {
	gl_gpu_enter(gpu)
	surface_target_drop_overlay(self)
	self.overlay = overlay
}

// Copies the next frame presented (see `surface_target_take_readback`).
surface_target_request_readback :: proc(self: ^Surface_Target) {
	self.readback_requested = true
}

// The frame copied after `surface_target_request_readback`, once presented, with what the
// overlay drew over it. The caller frees it with `mln_gfx.frame_pixels_destroy`.
@(require_results)
surface_target_take_readback :: proc(self: ^Surface_Target) -> (pixels: mln_gfx.Frame_Pixels, ok: bool) {
	pixels = self.readback.? or_return
	self.readback = nil
	return pixels, true
}

// `destroy` is nil: the target is held by value.
@(private = "file", rodata)
surface_target_vtable := mln_gfx.Frame_Target_VTable {
	begin_frame = surface_target_begin_frame,
	end_frame   = surface_target_end_frame,
	resize      = surface_target_resize,
	tear_down   = surface_target_tear_down,
}

// The window has `size` pixels from now on, which the next frame draws.
@(private = "file")
surface_target_resize :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu, size: mln_gfx.Size) {
	container_of(target, Surface_Target, "frame_target").size = size
}

// Takes the window over. A frame begins while the context is current on the window's surface,
// and not when EGL makes no surface of the window or the window went away.
@(private = "file")
surface_target_begin_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	image: mln_gfx.Frame_Image,
	ok: bool,
) {
	self := container_of(target, Surface_Target, "frame_target")
	gpu := container_of(gpu, Gl_Gpu, "gpu")
	gl_gpu_enter(gpu)
	window := self.window
	if window.size != self.size {
		egl_window_resize(window, self.size)
	}
	if window.state == .Idle {
		// The context is current without a surface: make it current on the window's.
		window.state = .Presenting_On_Surface
		platform_context_make_current(&window.platform_context)
	}
	if !self.in_frame && window.state != .Presenting_On_Surface {
		return {}, false
	}
	if self.image == nil {
		self.image = default_framebuffer_import(gpu, self.size) or_return
	}
	self.in_frame = true
	return frame_import_image(&self.image)
}

// Submits and presents the frame, with the overlay over it.
@(private = "file")
surface_target_end_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	handoff: mln_gfx.Handoff,
	err: mln_gfx.Error,
) {
	self := container_of(target, Surface_Target, "frame_target")
	gpu := container_of(gpu, Gl_Gpu, "gpu")
	self.in_frame = false
	image, has_image := frame_import_image(&self.image)
	if !has_image {
		return mln_gfx.Handoff_Dropped{}, nil
	}
	if flushed := mln_gfx.gpu_flush(&gpu.gpu, .No); flushed != nil {
		frame_import_release(&self.image, gpu)
		error := gpu_error_text(flushed)
		support.log_event(.Error, LOG_TARGET_RENDER, "Submitting a window's frame failed", {"error", error})
		return {}, mln_gfx.error_failedf("Submitting a window's frame failed: %s", error)
	}
	gl_gpu_enter(gpu)
	if overlay, has_overlay := self.overlay.?; has_overlay {
		overlay_draw(overlay, &gpu.gl_context, self.size)
	}
	if self.readback_requested {
		self.readback_requested = false
		texels, read_err := mln_gfx.read_texels(
			&gpu.gpu,
			image.color,
			mln_gfx.texture_region_whole(image.size),
			self.allocator,
		)
		if read_err == nil {
			if previous, unread := &self.readback.?; unread {
				mln_gfx.frame_pixels_destroy(previous)
			}
			self.readback = mln_gfx.Frame_Pixels{image.size, texels}
		} else {
			support.log_event(
				.Error,
				LOG_TARGET_RENDER,
				"Reading a window's frame back failed",
				{"error", gpu_error_text(read_err)},
			)
		}
	}
	frame_import_release(&self.image, gpu)
	window := self.window
	presented := window.surface != nil
	if presented {
		err = surface_swap(window.egl, window.display, window.surface)
	}
	if window.surfaceless {
		window.state = .Idle
	}
	if err != nil {
		return {}, err
	}
	return mln_gfx.Handoff_Presented{} if presented else mln_gfx.Handoff_Dropped{}, nil
}

// Stops presenting to the window: the overlay goes with the context current, which then
// leaves the window's surface, and destroys it.
@(private = "file")
surface_target_tear_down :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu) {
	self := container_of(target, Surface_Target, "frame_target")
	gpu := container_of(gpu, Gl_Gpu, "gpu")
	self.in_frame = false
	frame_import_release(&self.image, gpu)
	gl_gpu_enter(gpu)
	surface_target_drop_overlay(self)
	egl_window_release_surface(self.window, true)
}
