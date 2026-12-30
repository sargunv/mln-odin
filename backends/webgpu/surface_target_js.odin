package mln_backends_webgpu

// Frames presented to a browser's `HTMLCanvasElement` or `OffscreenCanvas`
// through its WebGPU context. The page's compositor shows what a turn of the
// event loop drew once it ends.

import "base:runtime"
import "core:strings"

import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

// In temp memory.
@(private = "file")
gpu_error_text :: proc(err: mln_gfx.Gpu_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_format(&b, err)
	return strings.to_string(b)
}

// What an overlay draws into (`surface_target_set_overlay`): the frame's
// canvas texture, after the map and before the page shows it. Its objects are
// Borrowed: valid until the overlay returns.
Overlay_Target :: struct {
	device: web.Object, // `GPUDevice`
	queue:  web.Object, // `GPUQueue`
	view:   web.Object, // `GPUTextureView`
	format: Surface_Format,
	// In physical pixels.
	size:   mln_gfx.Size,
}

// Draws over a frame (`surface_target_set_overlay`), and submits its own
// commands to the queue. Make it with `support.closure_create`; free it with
// `support.closure_destroy`.
Overlay :: support.Closure(proc(env: rawptr, target: ^Overlay_Target))

@(private = "file")
Sized_Texture :: struct {
	texture: mln_gfx.Texture_Id,
	size:    mln_gfx.Size,
}

@(private = "file")
Pending_Readback :: struct {
	readback: mln_gfx.Readback_Id,
	size:     mln_gfx.Size,
}

// Frames presented to a canvas.
//
// It implements `mln_gfx.Frame_Target` through `frame_target`, and is held by
// value. Make it with `surface_target_make`; free it with
// `surface_target_destroy`.
Surface_Target :: struct {
	frame_target:         mln_gfx.Frame_Target,
	device:               Device, // Owned.
	// The canvas's `GPUCanvasContext`.
	canvas_context:       Object, // Owned.
	format:               Surface_Format,
	depth_stencil_format: mln_gfx.Texture_Format,
	// The size of the frames, in physical pixels.
	size:                 mln_gfx.Size,
	// The size the canvas is configured with; nil where it must be configured
	// again.
	configured:           Maybe(mln_gfx.Size),
	// The canvas's texture, from `begin_frame` until `end_frame`.
	frame:                Maybe(Sized_Texture),
	depth_stencil:        Maybe(Sized_Texture),
	overlay:              Maybe(Overlay), // Owned.
	readback_requested:   bool,
	pending_readback:     Maybe(Pending_Readback),
	readback:             Maybe(mln_gfx.Frame_Pixels), // Owned.
	// The allocator of the frames read back.
	allocator:            runtime.Allocator,
}

// Whether `value` is an `OffscreenCanvas` or an `HTMLCanvasElement`. Borrows it
// for the call.
@(require_results)
is_canvas :: proc(value: web.Object) -> bool {
	return bool(canvas_is(value))
}

// A target on `backend` that presents frames of `framebuffer_size` physical
// pixels to `canvas`, in `format`, or the browser's preferred one for nil.
// Borrows `canvas` for the call, and holds its context.
//
// Fails with `Error_Kind.Unsupported` for a canvas without a WebGPU context, as
// one that has another kind, and with `Error_Kind.Failed` for another value.
//
// The frames it reads back are memory from `allocator`; free the target with
// `surface_target_destroy`.
@(require_results)
surface_target_make :: proc(
	backend: ^Renderer_Backend,
	canvas: web.Object,
	framebuffer_size: mln_gfx.Size,
	format: Maybe(Surface_Format) = nil,
	allocator := context.allocator,
) -> (
	target: Surface_Target,
	err: mln_gfx.Error,
) {
	made: Object
	if error := canvas_context(canvas, &made); error != 0 {
		return {}, mln_gfx.error_failedf("creating a canvas context: %s", take_text(error))
	}
	if made == {} {
		return {}, mln_gfx.error_unsupported("the canvas has no WebGPU context")
	}
	device := renderer_backend_device(backend)
	return {
			frame_target = {vtable = &surface_target_vtable},
			device = device_clone(device),
			canvas_context = made,
			format = format.? or_else preferred_format(),
			depth_stencil_format = device_depth_stencil_format(device),
			size = framebuffer_size,
			allocator = allocator,
		},
		nil
}

// The format in which the browser shows a canvas at the least cost.
@(private = "file")
preferred_format :: proc() -> Surface_Format {
	code := canvas_format_preferred()
	for texture_format, format in surface_texture_formats {
		if code == format_code(texture_format) {
			return format
		}
	}
	return .Rgba8_Unorm
}

// Copies the next frame, for `surface_target_take_readback`.
surface_target_request_readback :: proc(self: ^Surface_Target) {
	self.readback_requested = true
}

// The frame copied after `surface_target_request_readback`, once the browser has
// mapped it, on a later turn of the event loop. The caller frees it with
// `mln_gfx.frame_pixels_destroy`.
surface_target_take_readback :: proc(
	self: ^Surface_Target,
	gpu: ^Web_Gpu,
) -> (
	pixels: mln_gfx.Frame_Pixels,
	ok: bool,
) {
	surface_target_finish_readback(self, gpu)
	pixels = self.readback.? or_return
	self.readback = nil
	return pixels, true
}

// Draws `overlay` over each frame from now on, after the map and before the
// frame is read back and shown, or stops with nil. Takes ownership of `overlay`,
// and destroys the one before it.
surface_target_set_overlay :: proc(self: ^Surface_Target, overlay: Maybe(Overlay)) {
	previous := self.overlay
	self.overlay = overlay
	if old, ok := &previous.?; ok {
		support.closure_destroy(old)
	}
}

// Destroys what `surface_target_tear_down` leaves, and lets the canvas's
// context go. Call `mln_gfx.frame_target_tear_down` first, which has the `Gpu`.
surface_target_destroy :: proc(self: ^Surface_Target) {
	if self.canvas_context != {} {
		canvas_unconfigure(self.canvas_context)
	}
	surface_target_set_overlay(self, nil)
	if readback, ok := &self.readback.?; ok {
		mln_gfx.frame_pixels_destroy(readback)
	}
	device_destroy(&self.device)
	self^ = {}
}

// The canvas's texture for this frame as a texture of `gpu`; false where the
// canvas has none to give.
@(private = "file")
surface_target_acquire :: proc(self: ^Surface_Target, gpu: ^Web_Gpu) -> (frame: Sized_Texture, ok: bool) {
	if acquired, has_frame := self.frame.?; has_frame {
		return acquired, true
	}
	size := mln_gfx.webgpu_clamp_size_to_limit(self.size, self.device.shared.info.max_texture_dimension_2d)
	if mln_gfx.size_is_empty(size) {
		return {}, false
	}
	texture_format := surface_texture_formats[self.format]
	if self.configured != size {
		error := canvas_configure(
			self.canvas_context,
			device_object(&self.device),
			format_code(texture_format),
			{.Render_Attachment, .Copy_Src},
			size.width,
			size.height,
		)
		if error != 0 {
			support.log_event(
				.Error,
				LOG_TARGET_RENDER,
				"Configuring the WebGPU canvas failed",
				{"error", take_text(error)},
			)
			return {}, false
		}
		self.configured = size
	}
	actual: [2]u32
	texture := canvas_texture(self.canvas_context, &actual)
	if texture == {} {
		self.configured = nil
		return {}, false
	}
	frame.size = {actual.x, actual.y}
	if mln_gfx.size_is_empty(frame.size) {
		web.object_destroy(&texture)
		return {}, false
	}
	usage := mln_gfx.Texture_Usage {
		render_target = true,
		copy_src      = true,
	}
	frame.texture = web_gpu_import_texture(gpu, texture, frame.size, texture_format, usage)
	self.frame = frame
	return frame, true
}

// The depth and stencil texture for frames of `size`, made unless the last frame
// was of that size.
@(private = "file")
surface_target_depth_stencil :: proc(
	self: ^Surface_Target,
	gpu: ^Web_Gpu,
	size: mln_gfx.Size,
) -> (
	texture: mln_gfx.Texture_Id,
	ok: bool,
) {
	if made, has_made := self.depth_stencil.?; has_made {
		if made.size == size {
			return made.texture, true
		}
		self.depth_stencil = nil
		mln_gfx.destroy_unused(&gpu.gpu, {made.texture})
	}
	desc := mln_gfx.Texture_Desc {
		label = "canvas depth and stencil",
		size = size,
		format = self.depth_stencil_format,
		usage = {render_target = true},
		sample_count = 1,
	}
	created, err := mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
	if err != nil {
		support.log_event(.Error, LOG_TARGET_RENDER, "Creating a depth texture failed", {"error", gpu_error_text(err)})
		return {}, false
	}
	self.depth_stencil = Sized_Texture{created, size}
	return created, true
}

@(private = "file")
log_readback_failed :: proc(err: mln_gfx.Gpu_Error) {
	support.log_event(.Error, LOG_TARGET_RENDER, "Reading a WebGPU frame failed", {"error", gpu_error_text(err)})
}

// Takes the frame that is being copied once its copy is done, as RGBA.
@(private = "file")
surface_target_finish_readback :: proc(self: ^Surface_Target, gpu: ^Web_Gpu) {
	pending, has_pending := self.pending_readback.?
	if !has_pending {
		return
	}
	texels, err := mln_gfx.gpu_take_readback(&gpu.gpu, pending.readback, .No, self.allocator)
	if err != nil {
		self.pending_readback = nil
		log_readback_failed(err)
		return
	}
	pixels, done := texels.?
	if !done {
		return
	}
	self.pending_readback = nil
	if self.format == .Bgra8_Unorm {
		for i := 0; i + 4 <= len(pixels); i += 4 {
			pixels[i], pixels[i + 2] = pixels[i + 2], pixels[i]
		}
	}
	if previous, ok := &self.readback.?; ok {
		mln_gfx.frame_pixels_destroy(previous)
	}
	self.readback = mln_gfx.Frame_Pixels{pending.size, pixels}
}

// `destroy` is nil: the target is held by value.
@(private = "file", rodata)
surface_target_vtable := mln_gfx.Frame_Target_VTable {
	begin_frame = surface_target_begin_frame,
	end_frame   = surface_target_end_frame,
	resize      = surface_target_resize,
	tear_down   = surface_target_tear_down,
}

@(private = "file")
surface_target_resize :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu, size: mln_gfx.Size) {
	container_of(target, Surface_Target, "frame_target").size = size
}

@(private = "file")
surface_target_begin_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	image: mln_gfx.Frame_Image,
	ok: bool,
) {
	self := container_of(target, Surface_Target, "frame_target")
	web_gpu := container_of(gpu, Web_Gpu, "gpu")
	frame := surface_target_acquire(self, web_gpu) or_return
	depth_stencil, has_depth := surface_target_depth_stencil(self, web_gpu, frame.size)
	if !has_depth {
		self.frame = nil
		mln_gfx.destroy_unused(gpu, {frame.texture})
		return {}, false
	}
	return {
			size = frame.size,
			color = frame.texture,
			depth_stencil = depth_stencil,
			depth_attachable_to_any_color = true,
			targets = {
				color = surface_texture_formats[self.format],
				depth_stencil = self.depth_stencil_format,
				sample_count = 1,
			},
		},
		true
}

@(private = "file")
surface_target_end_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	handoff: mln_gfx.Handoff,
	err: mln_gfx.Error,
) {
	self := container_of(target, Surface_Target, "frame_target")
	frame, has_frame := self.frame.?
	if !has_frame {
		return mln_gfx.Handoff_Dropped{}, nil
	}
	self.frame = nil
	defer mln_gfx.destroy_unused(gpu, {frame.texture})
	if flush_err := mln_gfx.gpu_flush(gpu, .No); flush_err != nil {
		return {}, mln_gfx.error_failedf("submitting a canvas frame: %s", gpu_error_text(flush_err))
	}
	view, has_view := web_gpu_texture_view(container_of(gpu, Web_Gpu, "gpu"), frame.texture)
	if overlay, ok := &self.overlay.?; ok && has_view {
		drawn := Overlay_Target {
			device = device_object(&self.device),
			queue  = device_queue(&self.device),
			view   = view,
			format = self.format,
			size   = frame.size,
		}
		overlay.call(overlay.env, &drawn)
	}
	if self.readback_requested {
		self.readback_requested = false
		surface_target_read_back(self, gpu, frame)
	}
	return mln_gfx.Handoff_Presented{}, nil
}

// Starts copying the frame, in place of an earlier copy that wasn't taken.
@(private = "file")
surface_target_read_back :: proc(self: ^Surface_Target, gpu: ^mln_gfx.Gpu, frame: Sized_Texture) {
	readback, err := mln_gfx.gpu_read_texture(gpu, frame.texture, mln_gfx.texture_region_whole(frame.size))
	if err != nil {
		log_readback_failed(err)
		return
	}
	stale, has_stale := self.pending_readback.?
	self.pending_readback = Pending_Readback{readback, frame.size}
	if has_stale {
		mln_gfx.destroy_unused(gpu, {stale.readback})
	}
}

@(private = "file")
surface_target_tear_down :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu) {
	self := container_of(target, Surface_Target, "frame_target")
	if pending, ok := self.pending_readback.?; ok {
		self.pending_readback = nil
		mln_gfx.destroy_unused(gpu, {pending.readback})
	}
	if frame, ok := self.frame.?; ok {
		self.frame = nil
		mln_gfx.destroy_unused(gpu, {frame.texture})
	}
	if depth_stencil, ok := self.depth_stencil.?; ok {
		self.depth_stencil = nil
		mln_gfx.destroy_unused(gpu, {depth_stencil.texture})
	}
}
