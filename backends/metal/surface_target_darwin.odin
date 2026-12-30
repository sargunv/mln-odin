package mln_backends_metal

// Frames presented to a `CAMetalLayer`. The window stays with the host (such
// as examples/desktop), which makes the layer, or hands over a window whose
// view the layer goes in (`layer_of_window`), and reports framebuffer
// resizes through `mln_gfx.frame_target_resize`. Each frame's drawable is a
// texture of the backend's `Metal_Gpu`, which draws the frame into it on the
// backend's command queue and presents it after the frame's last submit.

import "base:runtime"
import "core:strings"
import CG "core:sys/darwin/CoreGraphics"
import NS "core:sys/darwin/Foundation"
import mln_gfx "mln:gfx"
import "mln:support"
import raw_window_handle "mln:third_party/raw_window_handle"
import raw_window_metal "mln:third_party/raw_window_metal"
import MTL "vendor:darwin/Metal"
import CA "vendor:darwin/QuartzCore"

// The format of the layer's drawables.
@(private)
COLOR_FORMAT :: MTL.PixelFormat.BGRA8Unorm
@(private = "file")
COLOR :: mln_gfx.Texture_Format.Bgra8_Unorm
// Metal's one depth and stencil format of every GPU.
@(private = "file")
DEPTH_STENCIL :: mln_gfx.Texture_Format.Depth32_Float_Stencil8

// In temp memory.
@(private = "file")
gpu_error_text :: proc(err: mln_gfx.Gpu_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_format(&b, err)
	return strings.to_string(b)
}

// What an overlay draws into (`surface_target_set_overlay`):
// the frame's drawable, after the map and before it is presented. Its
// pointers are Borrowed: valid until the overlay returns.
Overlay_Target :: struct {
	device:         ^MTL.Device,
	// A command buffer of the overlay's, which the overlay encodes its
	// passes into, committed after the frame's.
	command_buffer: ^MTL.CommandBuffer,
	texture:        ^MTL.Texture,
	// In physical pixels.
	size:           mln_gfx.Size,
}

// Draws over a frame (`surface_target_set_overlay`). Make it with
// `support.closure_create`; free it with `support.closure_destroy`.
Overlay :: support.Closure(proc(env: rawptr, target: ^Overlay_Target))

// The frame's drawable, and the texture of the `Gpu` it is.
@(private = "file")
Frame :: struct {
	drawable: ^CA.MetalDrawable, // Strong (+1).
	color:    mln_gfx.Texture_Id,
}

// Releases the drawable. The texture stays the `Gpu`'s.
@(private = "file")
frame_destroy :: proc(self: ^Frame) {
	self.drawable->release()
	self^ = {}
}

// A `CAMetalLayer` that a `Surface_Target` presents to, which may move to
// the thread that renders.
//
// Free it with `layer_destroy`, unless a target took it. Crosses threads: a
// target uses its layer on the thread that renders only, to take drawables
// and set their size and format, which Core Animation allows off the main
// thread.
Layer :: struct {
	layer: ^CA.MetalLayer, // Strong (+1).
	// Whether the layer is a sublayer that `layer_of_window` put in the
	// window's view, which the target takes out of the view when it drops.
	made:  bool,
}

// The layer `layer` points to, which must be a live `CAMetalLayer`, retained.
@(require_results)
layer_from_raw :: proc(layer: rawptr) -> Layer {
	return Layer{layer = (^CA.MetalLayer)(layer)->retain()}
}

// The `CAMetalLayer` of `window`'s `NSView` or `UIView`: the view's own
// layer where that is one, and otherwise a sublayer that follows the
// view's bounds and scale, which the target that presents to it takes
// out of the view when it drops.
//
// Fails with `mln_gfx.Error_Kind.Failed` when the window has no handle, with
// `mln_gfx.Error_Kind.Unsupported` for a window of neither view, and with
// `mln_gfx.Error_Kind.Invalid_State` off the main thread, the only one where
// `AppKit` and `UIKit` take a view's layers.
layer_of_window :: proc(window: ^mln_gfx.Window) -> (layer: Layer, err: mln_gfx.Error) {
	// The slot takes the `^Window` as its interface pointer (see
	// `mln_gfx.Window`).
	handle, handle_err := window.vtable.window_handle((^raw_window_handle.Has_Window_Handle)(window))
	if handle_err != .None {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "the window has no handle: ")
		raw_window_handle.handle_error_format(&b, handle_err)
		return {}, mln_gfx.error_failed(strings.to_string(b))
	}
	view: rawptr
	app_kit: bool
	raw := handle.raw
	#partial switch h in raw {
	case raw_window_handle.App_Kit_Window_Handle:
		view, app_kit = h.ns_view, true
	case raw_window_handle.Ui_Kit_Window_Handle:
		view, app_kit = h.ui_view, false
	case:
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "Metal presents to no ")
		raw_window_handle.raw_window_handle_debug_format(&b, &raw)
		strings.write_string(&b, " window")
		return {}, mln_gfx.error_unsupported(strings.to_string(b))
	}
	if !NS.Thread.isMainThreadStatic() {
		return {}, mln_gfx.error_invalid_state("a window's Metal layer is made on the main thread: attach the window with Driver::CallerThread serviced there, or present to a CAMetalLayer of your own")
	}
	// The view is live while the window is, and this runs on the main
	// thread.
	made_layer: raw_window_metal.Layer
	if app_kit {
		made_layer = raw_window_metal.layer_from_ns_view(view)
	} else {
		made_layer = raw_window_metal.layer_from_ui_view(view)
	}
	made := !made_layer.pre_existing
	// `Layer.layer` is a +1 retained CAMetalLayer, nil where the
	// view has none.
	metal_layer := (^CA.MetalLayer)(made_layer.layer)
	if metal_layer == nil {
		return {}, mln_gfx.error_failed("the window's view has no layer")
	}
	return Layer{layer = metal_layer, made = made}, nil
}

// A sublayer that `layer_of_window` made stays in its view.
layer_destroy :: proc(self: ^Layer) {
	self.layer->release()
	self^ = {}
}

// `Layer(..)`.
layer_debug_format :: proc(b: ^strings.Builder, self: ^Layer) {
	strings.write_string(b, "Layer(..)")
}

// Frames presented to a `CAMetalLayer`.
//
// It implements `mln_gfx.Frame_Target` through `frame_target`, and is held
// by value. Make it with `surface_target_make`; free it with
// `surface_target_destroy`.
Surface_Target :: struct {
	frame_target:       mln_gfx.Frame_Target,
	device:             ^MTL.Device, // Strong (+1).
	layer:              ^CA.MetalLayer, // Strong (+1).
	// Whether the target takes the layer out of its view when it drops
	// (`Layer.made`).
	remove_layer:       bool,
	size:               mln_gfx.Size,
	// The frame's drawable, from `begin_frame` until `end_frame`. Owned.
	frame:              Maybe(Frame),
	// The depth and stencil texture, of the size of the drawables it was
	// made for.
	depth_stencil:      Maybe(Surface_Target_Depth_Stencil),
	readback_requested: bool,
	readback:           Maybe(mln_gfx.Frame_Pixels), // Owned.
	overlay:            Maybe(Overlay), // Owned.
	// The allocator of the frames read back.
	allocator:          runtime.Allocator,
}

// The size the texture was made for, and the texture.
@(private = "file")
Surface_Target_Depth_Stencil :: struct {
	size:    mln_gfx.Size,
	texture: mln_gfx.Texture_Id,
}

// A target on `backend` that presents to `layer`, whose drawables it
// sizes to `framebuffer_size`. With `cap_frame_rate` off, frames are
// presented without waiting for the display, which iOS always waits for. Takes
// ownership of `layer`.
//
// The frames it reads back are memory from `allocator`; free the target with
// `surface_target_destroy`.
@(require_results)
surface_target_make :: proc(
	backend: ^Renderer_Backend,
	layer: Layer,
	framebuffer_size: mln_gfx.Size,
	cap_frame_rate: bool,
	allocator := context.allocator,
) -> Surface_Target {
	device := backend.device.device
	layer.layer->setDevice(device)
	layer.layer->setPixelFormat(COLOR_FORMAT)
	layer.layer->setFramebufferOnly(true)
	when ODIN_PLATFORM_SUBTARGET == .Default {
		layer.layer->setDisplaySyncEnabled(cap_frame_rate)
	}
	target := Surface_Target {
		frame_target = {vtable = &surface_target_vtable},
		device = device->retain(),
		layer = layer.layer,
		remove_layer = layer.made,
		allocator = allocator,
	}
	surface_target_set_size(&target, framebuffer_size)
	return target
}

// Sets the size of the drawables, in pixels.
@(private = "file")
surface_target_set_size :: proc(self: ^Surface_Target, size: mln_gfx.Size) {
	self.size = size
	if size.width > 0 && size.height > 0 {
		self.layer->setDrawableSize(CG.Size{width = CG.Float(size.width), height = CG.Float(size.height)})
	}
}

// Copies the next presented frame (see `surface_target_take_readback`). The
// layer's drawables can be read until that copy, from the next one it
// hands out: a drawable taken ahead of the next frame is given back,
// and one that a frame is drawing into now has its copy in the frame
// after.
surface_target_request_readback :: proc(self: ^Surface_Target, gpu: ^Metal_Gpu) {
	support.autorelease_scope()
	self.layer->setFramebufferOnly(false)
	self.readback_requested = true
	if frame, ok := self.frame.?; ok && frame.drawable->texture()->isFramebufferOnly() {
		self.frame = nil
		mln_gfx.destroy_unused(&gpu.gpu, {frame.color})
		frame_destroy(&frame)
	}
}

// Draws `overlay` over each frame from now on, after the map
// and before the frame is presented (and read back), or stops with
// nil. Takes ownership of `overlay`, and destroys the one before it.
surface_target_set_overlay :: proc(self: ^Surface_Target, overlay: Maybe(Overlay)) {
	previous := self.overlay
	self.overlay = overlay
	if old, ok := &previous.?; ok {
		support.closure_destroy(old)
	}
}

// The frame copied after `surface_target_request_readback`, once presented.
// The caller frees it with `mln_gfx.frame_pixels_destroy`.
surface_target_take_readback :: proc(self: ^Surface_Target) -> (pixels: mln_gfx.Frame_Pixels, ok: bool) {
	pixels = self.readback.? or_return
	self.readback = nil
	return pixels, true
}

// The frame's drawable as a texture of `gpu`, taken from the layer
// unless the frame has one; not `ok` when the layer has none to give (it
// waits up to a second). Call it in an autorelease pool.
@(private = "file")
surface_target_frame_image :: proc(self: ^Surface_Target, gpu: ^Metal_Gpu) -> (image: mln_gfx.Frame_Image, ok: bool) {
	if self.frame == nil {
		drawable := self.layer->nextDrawable()
		if drawable == nil {
			return {}, false
		}
		color, err := metal_gpu_import_texture(gpu, drawable->texture(), COLOR)
		if err != nil {
			support.log_event(
				.Error,
				LOG_TARGET_RENDER,
				"Importing the layer's drawable failed",
				{"error", gpu_error_text(err)},
			)
			return {}, false
		}
		drawable->retain()
		self.frame = Frame {
			drawable = drawable,
			color    = color,
		}
	}
	frame := self.frame.? or_return
	texture := frame.drawable->texture()
	size := mln_gfx.Size{u32(texture->width()), u32(texture->height())}
	depth_stencil: mln_gfx.Texture_Id
	if made, has_made := self.depth_stencil.?; has_made && made.size == size {
		depth_stencil = made.texture
	} else {
		if has_made {
			mln_gfx.destroy_unused(&gpu.gpu, {made.texture})
		}
		self.depth_stencil = nil
		desc := mln_gfx.Texture_Desc {
			label = "SurfaceDepthStencil",
			size = size,
			format = DEPTH_STENCIL,
			usage = mln_gfx.Texture_Usage{sampled = false, render_target = true, copy_src = false},
			sample_count = 1,
		}
		created, err := mln_gfx.gpu_create_texture(&gpu.gpu, &desc)
		if err != nil {
			support.log_event(
				.Error,
				LOG_TARGET_RENDER,
				"Making the depth and stencil texture failed",
				{"error", gpu_error_text(err)},
			)
			return {}, false
		}
		self.depth_stencil = Surface_Target_Depth_Stencil{size, created}
		depth_stencil = created
	}
	image = {
		size = size,
		color = frame.color,
		depth_stencil = depth_stencil,
		depth_attachable_to_any_color = true,
		targets = mln_gfx.Target_Formats{color = COLOR, depth_stencil = DEPTH_STENCIL, sample_count = 1},
	}
	return image, true
}

// Draws the overlay over the frame, reads it back if asked, and
// presents it. Call it in an autorelease pool.
@(private = "file")
surface_target_present :: proc(
	self: ^Surface_Target,
	gpu: ^Metal_Gpu,
) -> (
	handoff: mln_gfx.Handoff,
	err: mln_gfx.Error,
) {
	frame, has_frame := self.frame.?
	if !has_frame {
		return mln_gfx.Handoff_Dropped{}, nil
	}
	self.frame = nil
	defer frame_destroy(&frame)
	color := frame.color
	texture := frame.drawable->texture()
	size := mln_gfx.Size{u32(texture->width()), u32(texture->height())}
	overlay_error: mln_gfx.Error
	if overlay, ok := &self.overlay.?; ok {
		metal_gpu_take_waits_into_next_submit(gpu, color)
		command_buffer, encode_err := metal_gpu_native_commands(gpu)
		if encode_err != nil {
			error := gpu_error_text(encode_err)
			support.log_event(.Error, LOG_TARGET_RENDER, "Encoding the overlay failed", {"error", error})
			overlay_error = mln_gfx.error_failedf("Encoding the overlay failed: %s", error)
		} else {
			support.autorelease_scope()
			defer command_buffer->release()
			target := Overlay_Target {
				device         = self.device,
				command_buffer = command_buffer,
				texture        = texture,
				size           = size,
			}
			overlay.call(overlay.env, &target)
		}
	}

	readback: Maybe(mln_gfx.Readback_Id)
	// A drawable taken before the request can't be read: the next frame
	// is.
	if self.readback_requested && !texture->isFramebufferOnly() {
		self.readback_requested = false
		id, read_err := mln_gfx.gpu_read_texture(&gpu.gpu, color, mln_gfx.texture_region_whole(size))
		if read_err != nil {
			support.log_event(
				.Error,
				LOG_TARGET_RENDER,
				"Reading the frame back failed",
				{"error", gpu_error_text(read_err)},
			)
		} else {
			readback = id
		}
		self.layer->setFramebufferOnly(true)
	}

	metal_gpu_take_waits_into_next_submit(gpu, color)
	metal_gpu_present_after_next_submit(gpu, frame.drawable)
	presented := mln_gfx.gpu_flush(&gpu.gpu, .No)
	mln_gfx.destroy_unused(&gpu.gpu, {color})
	if presented != nil {
		if id, ok := readback.?; ok {
			mln_gfx.destroy_unused(&gpu.gpu, {id})
		}
		error := gpu_error_text(presented)
		support.log_event(.Error, LOG_TARGET_RENDER, "Presenting the frame failed", {"error", error})
		if overlay_error != nil {
			return {}, overlay_error
		}
		return {}, mln_gfx.error_failedf("Presenting the frame failed: %s", error)
	}

	if id, ok := readback.?; ok {
		texels, take_err := mln_gfx.gpu_take_readback(&gpu.gpu, id, .Until_Done, self.allocator)
		if take_err != nil {
			error := gpu_error_text(take_err)
			support.log_event(.Error, LOG_TARGET_RENDER, "Reading the frame back failed", {"error", error})
			if overlay_error != nil {
				return {}, overlay_error
			}
			return {}, mln_gfx.error_failedf("Reading the frame back failed: %s", error)
		}
		if bgra, has_texels := texels.?; has_texels {
			for pixel := 0; pixel + 4 <= len(bgra); pixel += 4 {
				bgra[pixel], bgra[pixel + 2] = bgra[pixel + 2], bgra[pixel]
			}
			if previous, has_previous := &self.readback.?; has_previous {
				mln_gfx.frame_pixels_destroy(previous)
			}
			self.readback = mln_gfx.Frame_Pixels {
				size = size,
				data = bgra,
			}
		}
	}
	if overlay_error != nil {
		return {}, overlay_error
	}
	return mln_gfx.Handoff_Presented{}, nil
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
	surface_target_set_size(container_of(target, Surface_Target, "frame_target"), size)
}

// Takes the layer's next drawable unless the frame has one, or nil
// when the layer has none right now. A frame without one is skipped: a
// render pass without a color attachment trips the drawables' debug
// assertions.
@(private = "file")
surface_target_begin_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	image: mln_gfx.Frame_Image,
	ok: bool,
) {
	support.autorelease_scope()
	return surface_target_frame_image(
		container_of(target, Surface_Target, "frame_target"),
		container_of(gpu, Metal_Gpu, "gpu"),
	)
}

@(private = "file")
surface_target_end_frame :: proc(
	target: ^mln_gfx.Frame_Target,
	gpu: ^mln_gfx.Gpu,
) -> (
	handoff: mln_gfx.Handoff,
	err: mln_gfx.Error,
) {
	support.autorelease_scope()
	return surface_target_present(
		container_of(target, Surface_Target, "frame_target"),
		container_of(gpu, Metal_Gpu, "gpu"),
	)
}

@(private = "file")
surface_target_tear_down :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu) {
	self := container_of(target, Surface_Target, "frame_target")
	surface_target_set_overlay(self, nil)
	if frame, ok := self.frame.?; ok {
		self.frame = nil
		mln_gfx.destroy_unused(gpu, {frame.color})
		frame_destroy(&frame)
	}
	if depth_stencil, ok := self.depth_stencil.?; ok {
		self.depth_stencil = nil
		mln_gfx.destroy_unused(gpu, {depth_stencil.texture})
	}
}

// Takes a layer that `layer_of_window` made out of its view.
surface_target_destroy :: proc(self: ^Surface_Target) {
	if self.remove_layer {
		// An explicit transaction: the thread that renders may have no
		// run loop to commit an implicit one.
		CA.Transaction.begin()
		self.layer->removeFromSuperlayer()
		CA.Transaction.commit()
	}
	self.device->release()
	self.layer->release()
	if frame, ok := &self.frame.?; ok {
		frame_destroy(frame)
	}
	if readback, ok := &self.readback.?; ok {
		mln_gfx.frame_pixels_destroy(readback)
	}
	if overlay, ok := &self.overlay.?; ok {
		support.closure_destroy(overlay)
	}
	self^ = {}
}
