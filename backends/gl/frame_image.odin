package mln_backends_gl

import "core:strings"
import mln_gfx "mln:gfx"
import "mln:support"

// The textures that the GL targets' frames draw into, imported into the backend's `Gl_Gpu`
// for a frame.

// The formats that the frames of a framebuffer made elsewhere are named by.
@(private)
FRAME_COLOR :: mln_gfx.Texture_Format.Rgba8_Unorm
@(private)
FRAME_DEPTH_STENCIL :: mln_gfx.Texture_Format.Depth24_Plus_Stencil8

// The textures of the frame begun, imported into the backend's `Gl_Gpu` until it ends. A
// target holds them as a `Maybe`, nil between frames.
@(private)
Frame_Import :: struct {
	image:          mln_gfx.Frame_Image,
	// Whether the frame's depth and stencil texture is imported too, rather than the
	// target's own.
	depth_imported: bool,
}

// The textures of the frame begun; not `ok` between frames.
@(private)
@(require_results)
frame_import_image :: proc(self: ^Maybe(Frame_Import)) -> (image: mln_gfx.Frame_Image, ok: bool) {
	imported := self.? or_return
	return imported.image, true
}

// Forgets the frame's imported textures in `gpu`, at its end. Returns whether there were
// any.
@(private)
frame_import_release :: proc(self: ^Maybe(Frame_Import), gpu: ^Gl_Gpu) -> bool {
	imported := self.? or_return
	self^ = nil
	mln_gfx.destroy_unused(&gpu.gpu, {imported.image.color})
	if depth, has_depth := imported.image.depth_stencil.?; has_depth && imported.depth_imported {
		mln_gfx.destroy_unused(&gpu.gpu, {depth})
	}
	return true
}

// The default framebuffer of the surface the context is current on, of `size`, with its
// depth and stencil, imported into `gpu`. Not `ok` for an empty size.
@(private)
@(require_results)
default_framebuffer_import :: proc(gpu: ^Gl_Gpu, size: mln_gfx.Size) -> (imported: Frame_Import, ok: bool) {
	if mln_gfx.size_is_empty(size) {
		return {}, false
	}
	textures := gl_gpu_import_framebuffer(gpu, 0, size, FRAME_COLOR, FRAME_DEPTH_STENCIL)
	return {
			image = {
				size = size,
				color = textures.color,
				depth_stencil = textures.depth_stencil,
				targets = {color = FRAME_COLOR, depth_stencil = FRAME_DEPTH_STENCIL, sample_count = 1},
			},
			depth_imported = true,
		},
		true
}

// The text of `err`, in temp memory.
@(private)
@(require_results)
gpu_error_text :: proc(err: mln_gfx.Gpu_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_gfx.gpu_error_format(&b, err)
	return strings.to_string(b)
}

// Scales `size` down, keeping its proportions, so that it is at most `max_width` by
// `max_height`, and at least one pixel each way. Returns `size` where it fits, or where a side
// or a limit is 0.
@(private)
@(require_results)
clamp_size_to_limits :: proc(size: mln_gfx.Size, max_width, max_height: u32) -> mln_gfx.Size {
	if mln_gfx.size_is_empty(size) || max_width == 0 || max_height == 0 {
		return size
	}
	if size.width <= max_width && size.height <= max_height {
		return size
	}
	scale_x := f64(max_width) / f64(size.width)
	scale_y := f64(max_height) / f64(size.height)
	if scale_x <= scale_y {
		return {
			max_width,
			clamp(support.saturating_cast(u32, support.round(f64(size.height) * scale_x)), 1, max_height),
		}
	}
	return {clamp(support.saturating_cast(u32, support.round(f64(size.width) * scale_y)), 1, max_width), max_height}
}
