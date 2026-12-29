package mln_backends_metal

// An immutable view of a host or library allocated Metal texture or
// IOSurface.

import "core:c"
import "core:sync"
import CF "core:sys/darwin/CoreFoundation"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/darwin"
import MTL "vendor:darwin/Metal"

// `kCVPixelFormatType_32RGBA` ('RGBA'), matching `MTLPixelFormatRGBA8Unorm`.
@(private = "file")
PIXEL_FORMAT_RGBA :: u32(0x5247_4241)
@(private = "file")
BYTES_PER_ELEMENT :: i64(4)

@(private = "file")
validate_dimensions :: proc(device: ^MTL.Device, size: mln_gfx.Size) -> mln_gfx.Error {
	modern := device->supportsFamily(.Apple3) || device->supportsFamily(.Mac2)
	max_side: u32 = modern ? 16384 : 8192
	if mln_gfx.size_is_empty(size) || max(size.width, size.height) > max_side {
		return mln_gfx.error_invalid_argument("invalid Metal image dimensions")
	}
	return nil
}

// The event the producer signals, and the value.
@(private)
Metal_Image_Ready :: struct {
	event: ^MTL.Event, // Strong (+1).
	value: u64,
}

// The event the last release signals, and the value.
@(private = "file")
Metal_Image_Release :: struct {
	event: ^MTL.SharedEvent, // Strong (+1).
	value: u64,
}

// Premultiplied RGBA8, with row zero at the top. A producer may write
// again once the last reference is gone, including GPU command buffers.
// Free it with `metal_image_destroy`, or hand it to `mln_gfx.gpu_image_create`
// with `metal_image_destroy` as its destroy. Crosses threads: Metal textures
// and shared events are thread-safe, all reads follow the producer's
// completion, and only the producer writes.
Metal_Image :: struct {
	texture:       ^MTL.Texture, // Strong (+1).
	ready:         Maybe(Metal_Image_Ready),
	release:       Maybe(Metal_Image_Release),
	release_armed: bool, // atomic
}

// Borrows the `Metal_Image` that `image` wraps, if it wraps one.
@(require_results)
as_metal_image :: proc(image: ^mln_gfx.Gpu_Image) -> (^Metal_Image, bool) {
	found := mln_gfx.gpu_image_downcast(image, Metal_Image)
	return found, found != nil
}

// Allocates a renderable texture on the map's device. Free the image with
// `metal_image_destroy`.
metal_image_allocate :: proc(device: ^MTL.Device, size: mln_gfx.Size) -> (image: Metal_Image, err: mln_gfx.Error) {
	validate_dimensions(device, size) or_return
	descriptor := texture_descriptor(.RGBA8Unorm, size)
	defer descriptor->release()
	descriptor->setStorageMode(.Private)
	descriptor->setUsage({.RenderTarget, .ShaderRead, .ShaderWrite})
	texture := device->newTextureWithDescriptor(descriptor)
	if texture == nil {
		return {}, mln_gfx.error_failed("Metal could not allocate an image")
	}
	defer texture->release()
	return metal_image_make(texture)
}

// Allocates an RGBA8 `IOSurface` and a Metal texture over it on `device`,
// for cross-API hosts that render into the surface and publish it back.
// The surface is +1: the caller releases it with `CF.Release`. Free the
// image with `metal_image_destroy`.
metal_image_allocate_iosurface :: proc(
	device: ^MTL.Device,
	size: mln_gfx.Size,
) -> (
	image: Metal_Image,
	surface: darwin.IOSurfaceRef,
	err: mln_gfx.Error,
) {
	validate_dimensions(device, size) or_return
	keys := [5]rawptr {
		darwin.kIOSurfaceWidth,
		darwin.kIOSurfaceHeight,
		darwin.kIOSurfaceBytesPerElement,
		darwin.kIOSurfaceBytesPerRow,
		darwin.kIOSurfacePixelFormat,
	}
	bytes_per_row := darwin.IOSurfaceAlignProperty(
		darwin.kIOSurfaceBytesPerRow,
		c.size_t(int(size.width) * int(BYTES_PER_ELEMENT)),
	)
	numbers := [5]i64{i64(size.width), i64(size.height), BYTES_PER_ELEMENT, i64(bytes_per_row), i64(PIXEL_FORMAT_RGBA)}
	values: [5]rawptr
	for &number, i in numbers {
		values[i] = CF.NumberCreate(nil, .SInt64Type, &number)
	}
	properties := CF.DictionaryCreate(
		nil,
		&keys[0],
		&values[0],
		CF.Index(len(keys)),
		&CF.kTypeDictionaryKeyCallBacks,
		&CF.kTypeDictionaryValueCallBacks,
	)
	for value in values {
		CF.Release(CF.TypeRef(value)) // the dictionary retained it
	}
	defer CF.Release(CF.TypeRef(properties))
	io_surface := darwin.IOSurfaceCreate(properties)
	if io_surface == nil {
		return {}, nil, mln_gfx.error_failed("IOSurface can't make an RGBA8 surface")
	}
	defer if err != nil {
		CF.Release(CF.TypeRef(io_surface))
	}
	descriptor := texture_descriptor(.RGBA8Unorm, size)
	defer descriptor->release()
	descriptor->setUsage({.RenderTarget, .ShaderRead})
	texture := device->newTextureWithDescriptor(descriptor, io_surface, 0)
	if texture == nil {
		return {}, nil, mln_gfx.error_failed("Metal can't make a texture of the RGBA8 IOSurface")
	}
	defer texture->release()
	made := metal_image_make(texture) or_return
	return made, io_surface, nil
}

// Retains an existing texture. Complete writes before publishing or
// supply the event the producer will signal with `metal_image_wait_for`.
// Free the image with `metal_image_destroy`.
metal_image_make :: proc(texture: ^MTL.Texture) -> (image: Metal_Image, err: mln_gfx.Error) {
	if texture->pixelFormat() != .RGBA8Unorm ||
	   texture->textureType() != ._2D ||
	   texture->sampleCount() != 1 ||
	   texture->isFramebufferOnly() ||
	   texture->storageMode() == .Memoryless {
		return {}, mln_gfx.error_invalid_argument("expected a copyable 2D RGBA8Unorm Metal texture")
	}
	return Metal_Image{texture = texture->retain()}, nil
}

// Wait on the GPU before copying the frame.
metal_image_wait_for :: proc(self: ^Metal_Image, event: ^MTL.Event, value: u64) {
	if ready, ok := self.ready.?; ok {
		ready.event->release()
	}
	self.ready = Metal_Image_Ready{event->retain(), value}
}

// Signal a per-buffer event when no renderer can read this frame again.
metal_image_signal_release :: proc(self: ^Metal_Image, event: ^MTL.SharedEvent, value: u64) {
	if release, ok := self.release.?; ok {
		release.event->release()
	}
	self.release = Metal_Image_Release{event->retain(), value}
	sync.atomic_store_explicit(&self.release_armed, true, .Release)
}

// Cancels a previously configured `metal_image_signal_release` so destroying
// this image will not signal the event.
metal_image_cancel_release :: proc(self: ^Metal_Image) {
	sync.atomic_store_explicit(&self.release_armed, false, .Release)
}

// Signals the release event if armed.
metal_image_destroy :: proc(self: ^Metal_Image) {
	if sync.atomic_load_explicit(&self.release_armed, .Acquire) {
		if release, ok := self.release.?; ok {
			release.event->setSignaledValue(release.value)
		}
	}
	self.texture->release()
	if ready, ok := self.ready.?; ok {
		ready.event->release()
	}
	if release, ok := self.release.?; ok {
		release.event->release()
	}
	self^ = {}
}

// An RGBA8 `IOSurface` published without requiring a Metal device up front;
// the renderer wraps it on its own `MTLDevice` when copying. Free it with
// `io_surface_image_destroy`. Crosses threads: IOSurfaceRef and Metal events
// are thread-safe for read-only imports and release from any thread.
Io_Surface_Image :: struct {
	surface: darwin.IOSurfaceRef, // Strong (+1).
	size:    mln_gfx.Size,
	ready:   Maybe(Io_Surface_Image_Ready),
}

// The event the producer signals, and the value.
@(private)
Io_Surface_Image_Ready :: struct {
	event: ^MTL.Event, // Strong (+1).
	value: u64,
}

io_surface_image_destroy :: proc(self: ^Io_Surface_Image) {
	if self.surface != nil {
		CF.Release(CF.TypeRef(self.surface))
	}
	if ready, ok := self.ready.?; ok {
		ready.event->release()
	}
	self^ = {}
}

// Borrows the `Io_Surface_Image` that `image` wraps, if it wraps one.
@(require_results)
as_io_surface_image :: proc(image: ^mln_gfx.Gpu_Image) -> (^Io_Surface_Image, bool) {
	found := mln_gfx.gpu_image_downcast(image, Io_Surface_Image)
	return found, found != nil
}

// Retains an existing premultiplied RGBA8 `IOSurface` (`'RGBA'` /
// `kCVPixelFormatType_32RGBA`). Free the image with
// `io_surface_image_destroy`.
io_surface_image_make :: proc(surface: darwin.IOSurfaceRef) -> (image: Io_Surface_Image, err: mln_gfx.Error) {
	width, width_ok := support.try_int_cast(u32, darwin.IOSurfaceGetWidth(surface))
	if !width_ok {
		return {}, mln_gfx.error_invalid_argument("IOSurface width overflows u32")
	}
	height, height_ok := support.try_int_cast(u32, darwin.IOSurfaceGetHeight(surface))
	if !height_ok {
		return {}, mln_gfx.error_invalid_argument("IOSurface height overflows u32")
	}
	size := mln_gfx.Size{width, height}
	if mln_gfx.size_is_empty(size) {
		return {}, mln_gfx.error_invalid_argument("IOSurface dimensions must be non-zero")
	}
	if darwin.IOSurfaceGetPixelFormat(surface) != PIXEL_FORMAT_RGBA {
		return {}, mln_gfx.error_invalid_argument("expected an RGBA8 ('RGBA') IOSurface")
	}
	CF.Retain(CF.TypeRef(surface))
	return Io_Surface_Image{surface = surface, size = size}, nil
}

// Wait on the GPU before copying the frame.
io_surface_image_wait_for :: proc(self: ^Io_Surface_Image, event: ^MTL.Event, value: u64) {
	if ready, ok := self.ready.?; ok {
		ready.event->release()
	}
	self.ready = Io_Surface_Image_Ready{event->retain(), value}
}
