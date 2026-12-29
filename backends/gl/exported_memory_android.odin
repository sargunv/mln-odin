#+build linux:android
package mln_backends_gl

import "base:runtime"
import "core:sys/android"
import "core:sys/linux"
import mln_gfx "mln:gfx"
import "mln:sys/platform"

// The hardware buffers of an exported ring on Android, and those that a host hands over as
// an image. GL renders into memory that it
// imports rather than exports: the ring allocates each buffer from Android, then imports it
// with `EGL_ANDROID_image_native_buffer`.

// The kind of image that the ring shares.
@(private)
EXPORT_KIND :: mln_gfx.Export_Kind.Android_Hardware_Buffer

@(private = "file")
EGL_NATIVE_BUFFER_ANDROID :: 0x3140

// What makes the display's images of hardware buffers.
@(private)
Memory_Source :: struct {
	// `eglGetNativeClientBufferANDROID`.
	client_buffer: proc "c" (buffer: ^android.AHardwareBuffer) -> rawptr,
}

@(private)
memory_source_destroy :: proc(self: ^Memory_Source) {
	self^ = {}
}

// The `AHARDWAREBUFFER_USAGE_*` bits that the host's reads of a ring's buffers need.
@(private)
Export_Layout :: struct {
	usage: u64,
}

@(private)
export_layout_destroy :: proc(self: ^Export_Layout) {
	self^ = {}
}

@(private)
Exported_Memory :: struct {
	buffer: mln_gfx.Hardware_Buffer, // Owned.
}

@(private)
exported_memory_destroy :: proc(self: ^Exported_Memory) {
	mln_gfx.hardware_buffer_release(self.buffer)
	self^ = {}
}

// The buffer, as the host imports it. Borrowed: valid while `self` is.
@(private)
@(require_results)
exported_memory_image :: proc(
	self: ^Exported_Memory,
	layout: ^Export_Layout,
	allocator: runtime.Allocator,
) -> mln_gfx.Exported_Image {
	return mln_gfx.Exported_Image_Android_Hardware_Buffer{buffer = u64(uintptr(self.buffer))}
}

// The source of `images`'s display; not `ok` where it makes no images of hardware buffers.
@(private)
@(require_results)
memory_source_load :: proc(images: ^Egl_Images) -> (source: Memory_Source, ok: bool) {
	extensions := egl_string(images.egl, images.display, EGL_EXTENSIONS)
	if !has_name(extensions, "EGL_ANDROID_image_native_buffer") ||
	   !has_name(extensions, "EGL_ANDROID_get_native_client_buffer") {
		return {}, false
	}
	source.client_buffer = auto_cast images.egl.GetProcAddress("eglGetNativeClientBufferANDROID")
	return source, source.client_buffer != nil
}

// A layout to probe the display with: no usage but the GPU's.
@(private)
@(require_results)
memory_source_probe_layout :: proc(
	self: ^Memory_Source,
	images: ^Egl_Images,
	allocator: runtime.Allocator,
) -> (
	layout: Export_Layout,
	ok: bool,
) {
	return {}, true
}

// The layout of `ring`'s buffers, where Android allocates one with the host's usage bits,
// which it may refuse.
@(private)
@(require_results)
memory_source_layout :: proc(
	self: ^Memory_Source,
	images: ^Egl_Images,
	ring: ^mln_gfx.Exported_Ring,
	allocator: runtime.Allocator,
) -> (
	layout: Export_Layout,
	ok: bool,
) {
	usage := ring.android_hardware_buffer_usage
	buffer, err := mln_gfx.hardware_buffer_allocate({1, 1}, usage)
	if err != nil {
		return {}, false
	}
	mln_gfx.hardware_buffer_release(buffer)
	return {usage}, true
}

// A hardware buffer of `size` pixels with the usage bits of `layout`, and an `EGLImage` over
// it, which takes a reference to it. Free the buffer with `exported_memory_destroy` and the
// image with `egl_images_destroy`.
@(private)
@(require_results)
memory_source_allocate :: proc(
	self: ^Memory_Source,
	images: ^Egl_Images,
	size: mln_gfx.Size,
	layout: ^Export_Layout,
	allocator: runtime.Allocator,
) -> (
	memory: Exported_Memory,
	image: Egl_Image,
	err: mln_gfx.Error,
) {
	memory.buffer = mln_gfx.hardware_buffer_allocate(size, layout.usage) or_return
	if image, err = hardware_buffer_image(self, images, memory.buffer); err != nil {
		exported_memory_destroy(&memory)
	}
	return memory, image, err
}

// An `EGLImage` over `buffer`, which it takes a reference to. Free it with
// `egl_images_destroy`.
@(private = "file")
@(require_results)
hardware_buffer_image :: proc(
	self: ^Memory_Source,
	images: ^Egl_Images,
	buffer: mln_gfx.Hardware_Buffer,
) -> (
	image: Egl_Image,
	err: mln_gfx.Error,
) {
	client := self.client_buffer(buffer)
	if client == nil {
		return nil, mln_gfx.error_failed("EGL has no client buffer of the hardware buffer")
	}
	attributes := [?]i32{EGL_IMAGE_PRESERVED, 1, EGL_NONE}
	image = egl_images_create(images, EGL_NATIVE_BUFFER_ANDROID, client, attributes[:])
	if image == nil {
		return nil, mln_gfx.error_failedf(
			"EGL can't make an image of the hardware buffer: %s",
			egl_error_text(images.egl.GetError()),
		)
	}
	return image, nil
}

// A new texture over the memory of `source`, once the host's writes to it are done, on the
// current context. The caller deletes it.
//
// Fails with `mln_gfx.Gpu_Error_Unsupported` where the display makes no images of hardware
// buffers.
@(private)
@(require_results)
gl_gpu_hardware_buffer_texture :: proc(
	self: ^Gl_Gpu,
	source: ^mln_gfx.Hardware_Buffer_Image,
) -> (
	texture: u32,
	err: mln_gfx.Gpu_Error,
) {
	exporter := device_exporter(&self.device) if self.device.shared != nil else nil
	if exporter == nil {
		return 0, mln_gfx.Gpu_Error_Unsupported("this OpenGL device imports no hardware buffers")
	}
	gl_wait_for_sync_file(exporter, source) or_return
	image, image_err := hardware_buffer_image(&exporter.source, &exporter.images, source.buffer)
	if image_err != nil {
		return 0, mln_gfx.Gpu_Error_Invalid(image_err.message)
	}
	// The texture keeps the memory.
	defer egl_images_destroy(&exporter.images, image)
	gl := &self.gl_context.gl
	texture = gl_generate(gl.GenTextures)
	if texture == 0 {
		return 0, mln_gfx.Gpu_Error_Invalid("OpenGL made no texture")
	}
	state_activate_texture(&self.gl_context.state, gl, 0, texture)
	exporter.images.image_target_texture(GL_TEXTURE_2D, image)
	return texture, nil
}

// Has the current context's later commands wait for the host's writes to `source`: on the
// GPU, or where the display has no fences for it, here.
@(private = "file")
gl_wait_for_sync_file :: proc(exporter: ^Exporter, source: ^mln_gfx.Hardware_Buffer_Image) -> mln_gfx.Gpu_Error {
	fences, has_fences := &exporter.fences.?
	if !has_fences {
		if own, waits := source.sync_file.?; waits {
			waiting := [1]linux.Poll_Fd{{fd = linux.Fd(own), events = {.IN}}}
			for {
				if _, err := linux.poll(waiting[:], -1); err != .EINTR do break
			}
		}
		return nil
	}
	file := mln_gfx.hardware_buffer_image_sync_file(source) or_return
	own, waits := file.?
	if !waits {
		return nil
	}
	sync_, err := native_fences_import(fences, own)
	if err != nil {
		platform.fd_close(own)
		return mln_gfx.Gpu_Error_Invalid(err.message)
	}
	defer native_sync_destroy(&sync_)
	if err = native_fences_wait(fences, &sync_); err != nil {
		return mln_gfx.Gpu_Error_Invalid(err.message)
	}
	return nil
}
