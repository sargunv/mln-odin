#+build linux:android
package mln_backends_gl

import "base:runtime"
import "core:sys/android"
import mln_gfx "mln:gfx"

// The hardware buffers of an exported ring on Android. GL renders into memory that it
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
	defer if err != nil {
		exported_memory_destroy(&memory)
	}
	client := self.client_buffer(memory.buffer)
	if client == nil {
		return memory, nil, mln_gfx.error_failed("EGL has no client buffer of the hardware buffer")
	}
	attributes := [?]i32{EGL_IMAGE_PRESERVED, 1, EGL_NONE}
	image = egl_images_create(images, EGL_NATIVE_BUFFER_ANDROID, client, attributes[:])
	if image == nil {
		return memory, nil, mln_gfx.error_failedf(
			"EGL can't make an image of the hardware buffer: %s",
			egl_error_text(images.egl.GetError()),
		)
	}
	return memory, image, nil
}
