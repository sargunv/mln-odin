package mln_backends_gl// lint: os-token (WebGL2 is a browser's)

// The target of a browser's canvas, an `OffscreenCanvas` or an `HTMLCanvasElement`, which
// draws into the default framebuffer of the canvas's WebGL2 context. The browser shows what
// a turn of the event loop drew once it ends.

import "base:runtime"

import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

// Whether `value` is an `OffscreenCanvas` or an `HTMLCanvasElement`. Borrows it for the
// call.
@(require_results)
is_canvas :: proc(value: web.Object) -> bool {
	return bool(canvas_is(value))
}

// Calls `restored` once the browser restores the WebGL2 context that a `Canvas_Target` made
// on `canvas`, where that context is lost, on a later turn of the event loop. False, without
// a call, where the canvas has no lost context of the library's: then `restored` stays the
// caller's, and else it is taken. A new backend on the canvas waits for it: until then, the
// browser hands back the lost context. It may never be called, when the browser won't
// restore the context.
//
// Borrows `canvas` for the call. Returns before `restored` is called.
@(require_results)
canvas_wait_restored :: proc(
	canvas: web.Object,
	restored: support.Closure(proc(env: rawptr)),
	allocator := context.allocator,
) -> bool {
	waiting := new_clone(Restored_Wait{restored, allocator}, allocator)
	if canvas_restored_wait(canvas, waiting) {
		return true
	}
	free(waiting, allocator)
	return false
}

// A wait for the browser to restore a context.
@(private = "file")
Restored_Wait :: struct {
	restored:  support.Closure(proc(env: rawptr)), // Owned.
	allocator: runtime.Allocator,
}

// A module has every exported proc, called or not, so one that draws with WebGPU alone
// leaves it out.
when mln_gfx.FEATURE_GLSL_ES {
	@(export, private = "file")
	mln_js_webgl2_restored :: proc "c" (waiting: ^Restored_Wait) {
		context = support.thread_context(support.process_allocator())
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		restored := waiting.restored
		free(waiting, waiting.allocator)
		restored.call(restored.env)
		support.closure_destroy(&restored)
	}
}

// Frames drawn into a canvas, which the browser presents.
//
// It implements `mln_gfx.Frame_Target` through `frame_target`, and is held by value. Make it
// with `canvas_target_make`; free it with `canvas_target_destroy`.
Canvas_Target :: struct {
	frame_target: mln_gfx.Frame_Target,
	canvas:       web.Object, // Owned.
	// The canvas's `WebGL2RenderingContext`.
	webgl2:       web.Object, // Owned.
	info:         Drawing_Info,
	// The size asked for the next frame, in physical pixels.
	size:         mln_gfx.Size,
	// The size that the canvas was last given, within the context's limits.
	canvas_size:  mln_gfx.Size,
	// The frame's default framebuffer, in the backend's `Gl_Gpu`.
	imported:     Maybe(Frame_Import),
}

// A backend on the WebGL2 context of `canvas`, and a target that draws into the canvas,
// whose drawing buffer becomes `size` pixels. Backends on one canvas share its context, and
// each draws whole frames into it. On a device that is a host's context, `canvas` must be
// that context's own.
//
// The context stays with the canvas after the backend and the target are gone, so that a
// later backend can draw into the same canvas. Browsers keep only about 16 WebGL contexts at
// once and lose the oldest past that; a host done with a canvas frees its context with
// `WEBGL_lose_context`'s `loseContext()`.
//
// Fails with `Error_Kind.Unsupported` where the browser makes no WebGL2 context, with
// `Error_Kind.Failed` where it throws or hands back a lost one, and with
// `Error_Kind.Invalid_Argument` for another canvas than the host's context's.
//
// It clones `device`, and borrows `canvas` for the call. Returns memory from `allocator`;
// free the backend with `renderer_backend_destroy` and the target with
// `canvas_target_destroy`.
@(require_results)
canvas_target_make :: proc(
	device: ^Device,
	canvas: web.Object,
	size: mln_gfx.Size,
	allocator := context.allocator,
) -> (
	backend: Renderer_Backend,
	target: Canvas_Target,
	err: mln_gfx.Error,
) {
	functions: Gl
	platform: ^Platform_Context
	if device_is_host(device) {
		if !webgl2_has_canvas(device.wrapped, canvas) {
			return {}, {}, mln_gfx.error_invalid_argument("a web canvas target on a wrapped WebGL2 device must use that context's canvas")
		}
		functions, platform = device_create_context(device, allocator) or_return
	} else {
		webgl2 := webgl2_of_canvas(canvas, device.power_preference) or_return
		functions, platform = web_context_create(webgl2, .Canvas, allocator) or_return
	}
	backend = renderer_backend_on(device, functions, platform, allocator)
	target = {
		frame_target = {vtable = &canvas_target_vtable},
		canvas = web.object_clone(canvas),
		webgl2 = web.object_clone(web_context_webgl2(platform)),
		size = size,
	}
	webgl2_drawing_info(target.webgl2, &target.info)
	target.canvas_size = clamp_size_to_limits(size, target.info.max_width, target.info.max_height)
	canvas_resize(canvas, target.canvas_size.width, target.canvas_size.height)
	return backend, target, nil
}

// Destroys what `canvas_target_tear_down` leaves. Call `mln_gfx.frame_target_tear_down`
// first, which has the `Gpu`.
canvas_target_destroy :: proc(self: ^Canvas_Target) {
	web.object_destroy(&self.webgl2)
	web.object_destroy(&self.canvas)
	self^ = {}
}

// `destroy` is nil: the target is held by value.
@(private = "file", rodata)
canvas_target_vtable := mln_gfx.Frame_Target_VTable {
	begin_frame = canvas_target_begin_frame,
	end_frame   = canvas_target_end_frame,
	resize      = canvas_target_resize,
	tear_down   = canvas_target_tear_down,
}

// Draws the next frame at `size` pixels. The canvas's drawing buffer takes the size when
// that frame begins: resizing it clears it, and the browser would show it cleared after any
// turn that resized it without drawing.
@(private = "file")
canvas_target_resize :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu, size: mln_gfx.Size) {
	container_of(target, Canvas_Target, "frame_target").size = size
}

@(private = "file")
canvas_target_begin_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	image: mln_gfx.Frame_Image,
	ok: bool,
) {
	self := container_of(target, Canvas_Target, "frame_target")
	if imported, begun := self.imported.?; begun {
		return imported.image, true
	}
	clamped := clamp_size_to_limits(self.size, self.info.max_width, self.info.max_height)
	if clamped != self.canvas_size {
		self.canvas_size = clamped
		canvas_resize(self.canvas, clamped.width, clamped.height)
	}
	// The browser may give less, and nothing for an empty canvas or a lost context.
	actual: [2]u32
	webgl2_drawing_buffer_size(self.webgl2, &actual)
	imported := default_framebuffer_import(container_of(gpu, Gl_Gpu, "gpu"), {actual.x, actual.y}) or_return
	imported.image.keeps_depth = bool(self.info.preserves)
	self.imported = imported
	return imported.image, true
}

@(private = "file")
canvas_target_end_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	handoff: mln_gfx.Handoff,
	err: mln_gfx.Error,
) {
	self := container_of(target, Canvas_Target, "frame_target")
	defer frame_import_release(&self.imported, container_of(gpu, Gl_Gpu, "gpu"))
	if flush_err := mln_gfx.gpu_flush(gpu, .No); flush_err != nil {
		return {}, mln_gfx.error_failedf("submitting a canvas frame: %s", gpu_error_text(flush_err))
	}
	return mln_gfx.Handoff_Presented{}, nil
}

@(private = "file")
canvas_target_tear_down :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu) {
	frame_import_release(
		&container_of(target, Canvas_Target, "frame_target").imported,
		container_of(gpu, Gl_Gpu, "gpu"),
	)
}
