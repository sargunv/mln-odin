#+build !js
package mln_backends_gl

// Video frames in dmabufs as GL textures: each plane becomes an `EGLImage` of a one- or
// two-channel DRM format (`EGL_EXT_image_dma_buf_import`, with `_modifiers` for tiled
// memory), which a `GL_TEXTURE_2D` texture samples.

import "base:runtime"
import "core:fmt"
import "core:slice"

import mln_gfx "mln:gfx"
import "mln:support"

// Whether the systems that this builds for share memory by dmabufs, as Linux and FreeBSD do.
// Android shares it by hardware buffers.
@(private)
IMPORTS_DMA_BUF :: (ODIN_OS == .Linux || ODIN_OS == .FreeBSD) && ODIN_PLATFORM_SUBTARGET != .Android

// `DRM_FORMAT_MOD_INVALID`: a layout that only the driver knows.
@(private = "file")
DRM_FORMAT_MOD_INVALID :: u64(0x00ff_ffff_ffff_ffff)

// What a backend knows of its display's imports of dmabufs.
@(private)
Dma_Buf_Imports :: struct {
	loaded: bool,
	// nil where the display imports none, or before `loaded`.
	images: Maybe(Egl_Images),
}

// The dmabuf imports of `device`'s display, where `gl`'s context, which is current, samples
// `EGLImage`s; false for none.
@(private)
@(require_results)
dma_buf_images_load :: proc(gl: ^Gl, device: ^Device) -> (images: Egl_Images, ok: bool) {
	if device.shared == nil || !gl_has_extension(gl, "OES_EGL_image") {
		return {}, false
	}
	egl, display := device_display(device)
	if !has_name(egl_string(egl, display, EGL_EXTENSIONS), "EGL_EXT_image_dma_buf_import") {
		return {}, false
	}
	return egl_images_load(egl, display)
}

// Whether every plane format of `fourcc` can be imported with `modifier` and bound to
// `GL_TEXTURE_2D`, rather than only to an external texture.
@(private)
@(require_results)
dma_buf_images_support :: proc(self: ^Egl_Images, fourcc: u32, modifier: u64) -> bool {
	_, formats := mln_gfx.dma_buf_plane_formats(fourcc) or_return
	if modifier == DRM_FORMAT_MOD_INVALID {
		return true
	}
	if self.query_modifiers == nil {
		return false
	}
	for format in formats {
		if !slice.contains(egl_images_modifiers(self, format.fourcc), modifier) {
			return false
		}
	}
	return true
}

// The `EGLImage` of `plane`, of `size` texels of the DRM format `format` in the layout
// `modifier`. The caller destroys it: a texture bound to it keeps its memory until it is
// deleted (`EGL_KHR_image_base`, section 2.5.2).
@(private = "file")
@(require_results)
dma_buf_images_create :: proc(
	self: ^Egl_Images,
	plane: mln_gfx.Video_Dma_Buf_Plane,
	format: u32,
	modifier: u64,
	size: mln_gfx.Size,
) -> (
	image: Egl_Image,
	err: mln_gfx.Gpu_Error,
) {
	attributes := [?]i32 {
		EGL_WIDTH,
		i32(size.width),
		EGL_HEIGHT,
		i32(size.height),
		EGL_LINUX_DRM_FOURCC,
		i32(format),
		EGL_DMA_BUF_PLANE0_FD,
		i32(plane.fd),
		EGL_DMA_BUF_PLANE0_OFFSET,
		i32(plane.offset),
		EGL_DMA_BUF_PLANE0_PITCH,
		i32(plane.stride),
		EGL_IMAGE_PRESERVED,
		1,
		EGL_NONE,
		EGL_NONE,
		EGL_NONE,
		EGL_NONE,
		EGL_NONE,
	}
	if modifier != DRM_FORMAT_MOD_INVALID {
		if self.query_modifiers == nil {
			return nil, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("dmabufs with the modifier %#x", modifier))
		}
		attributes[14] = EGL_DMA_BUF_PLANE0_MODIFIER_LO
		attributes[15] = i32(u32(modifier & 0xffff_ffff))
		attributes[16] = EGL_DMA_BUF_PLANE0_MODIFIER_HI
		attributes[17] = i32(u32(modifier >> 32))
	}
	image = egl_images_create(self, EGL_LINUX_DMA_BUF, nil, attributes[:])
	if image == nil {
		code := self.egl.GetError()
		message := fmt.tprintf(
			"importing a %dx%d dmabuf plane of %#x with the modifier %#x: %s",
			size.width,
			size.height,
			format,
			modifier,
			egl_error_text(code),
		)
		if code == EGL_BAD_ALLOC {
			return nil, mln_gfx.Gpu_Error_Out_Of_Memory(message)
		}
		return nil, mln_gfx.Gpu_Error_Unsupported(message)
	}
	return image, nil
}

// Whether a renderer of the device imports video frames in dmabufs of `fourcc` (a
// `DRM_FORMAT_*`) with `modifier` as textures that it samples.
@(require_results)
device_supports_dma_buf_import :: proc(self: ^Device, fourcc: u32, modifier: u64) -> bool {
	when IMPORTS_DMA_BUF {
		gl, platform, err := device_create_context(self)
		if err != nil {
			return false
		}
		defer platform_context_destroy(platform)
		platform_context_make_current(platform)
		defer platform_context_done_current(platform)
		images := dma_buf_images_load(&gl, self) or_return
		return dma_buf_images_support(&images, fourcc, modifier)
	} else {
		return false
	}
}

@(private)
gl_gpu_import_sampled_planes :: proc(
	gpu: ^mln_gfx.Gpu,
	source: ^mln_gfx.Gpu_Image,
	allocator: runtime.Allocator,
) -> (
	planes: mln_gfx.Imported_Planes,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Gl_Gpu, "gpu")
	frame, is_frame := mln_gfx.as_gpu_frame(source)
	if !is_frame {
		return {}, mln_gfx.Gpu_Error_Unsupported("importing external planes on OpenGL")
	}
	dma_buf, is_dma_buf := &frame.(mln_gfx.Gpu_Frame_Dma_Buf)
	if !is_dma_buf || !IMPORTS_DMA_BUF {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("importing %s video frames", mln_gfx.gpu_frame_kind(frame)))
	}
	return gl_gpu_import_dma_buf(self, dma_buf, source, allocator)
}

// The textures of a dmabuf video frame's planes, which hold `lease` while they live.
@(private = "file")
gl_gpu_import_dma_buf :: proc(
	self: ^Gl_Gpu,
	frame: ^mln_gfx.Gpu_Frame_Dma_Buf,
	lease: ^mln_gfx.Gpu_Image,
	allocator: runtime.Allocator,
) -> (
	planes: mln_gfx.Imported_Planes,
	err: mln_gfx.Gpu_Error,
) {
	layout, formats := mln_gfx.validate_dma_buf(frame.fourcc, frame.modifier, frame.size, len(frame.planes)) or_return
	gl_gpu_current(self)
	gl, state := &self.gl_context.gl, &self.gl_context.state
	imports := &self.dma_buf_images
	if !imports.loaded {
		if images, ok := dma_buf_images_load(gl, &self.device); ok {
			imports.images = images
		}
		imports.loaded = true
	}
	images, has_images := &imports.images.?
	if !has_images {
		return {}, mln_gfx.Gpu_Error_Unsupported("dmabufs on this EGL display")
	}
	names := make([]u32, len(formats), context.temp_allocator)
	defer if err != nil {
		for name in names {
			if name != 0 {
				state_forget_texture(state, name)
				gl_delete(gl.DeleteTextures, name)
			}
		}
	}
	for format, i in formats {
		size := mln_gfx.dma_buf_plane_format_size(format, frame.size)
		image := dma_buf_images_create(images, frame.planes[i], format.fourcc, frame.modifier, size) or_return
		defer egl_images_destroy(images, image)
		log_gl_errors(gl, "OpenGL error before importing a video frame")
		names[i] = gl_generate(gl.GenTextures)
		if names[i] != 0 {
			state_activate_texture(state, gl, 0, names[i])
			images.image_target_texture(GL_TEXTURE_2D, image)
			gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAX_LEVEL, 0)
		}
		texture_error(take_errors(gl)) or_return
		if names[i] == 0 {
			return {}, mln_gfx.Gpu_Error_Invalid("OpenGL made no texture")
		}
	}
	planes = {
		layout = layout,
		planes = make([dynamic]mln_gfx.Texture_Id, 0, len(formats), allocator),
		color  = frame.color,
	}
	for format, i in formats {
		texture := Texture {
			object = Object_Video{name = names[i], lease = support.arc_clone(lease)},
			size = mln_gfx.dma_buf_plane_format_size(format, frame.size),
			format = format.format,
			usage = {sampled = true},
			sample_count = 1,
		}
		append(&planes.planes, mln_gfx.slot_map_insert(&self.textures, texture))
	}
	return planes, nil
}
