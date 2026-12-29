package mln_backends_metal

// A ring of IOSurfaces that the target allocates and renders into through
// Metal textures over them, for the host to draw, such as through a
// CVPixelBuffer. The ring target (`mln_gfx`'s ring.odin) draws into the
// textures as into a borrowed ring's.

import "base:runtime"
import "core:c"
import CF "core:sys/darwin/CoreFoundation"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:sys/darwin"
import MTL "vendor:darwin/Metal"

// `kCVPixelFormatType_32BGRA`, the four characters 'BGRA', which Metal
// renders as `MTLPixelFormatBGRA8Unorm`.
@(private = "file")
PIXEL_FORMAT :: i64(0x4247_5241)
@(private = "file")
BYTES_PER_ELEMENT :: i64(4)

// The kinds of exported ring that sessions on `device` share their images
// in: IOSurfaces, once the device renders into one.
@(require_results)
export_kinds :: proc(device: ^Device) -> mln_gfx.Export_Kinds {
	return device_export_kinds(device)
}

// The kinds that `device` exports, found by making a texture over an
// IOSurface.
@(private)
probe :: proc(device: ^Device) -> mln_gfx.Export_Kinds {
	surface, texture, err := surface_texture(device.device, {1, 1})
	if err != nil {
		support.log_event(
			.Info,
			LOG_TARGET_RENDER,
			"The Metal device renders into no IOSurface",
			{"error", err.message},
		)
		return mln_gfx.EXPORT_KINDS_NONE
	}
	CF.Release(CF.TypeRef(surface))
	texture->release()
	return {.Io_Surface}
}

// The kind of `ring` that a session on `device` shares its images in.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` when the host takes no
// IOSurface.
plan :: proc(device: ^Device, ring: ^mln_gfx.Exported_Ring) -> (kind: mln_gfx.Export_Kind, err: mln_gfx.Error) {
	shared := export_kinds(device) & ring.kinds
	for candidate in mln_gfx.EXPORT_KIND_BY_PREFERENCE {
		if candidate in shared {
			return candidate, nil
		}
	}
	return {}, mln_gfx.error_unsupported("the Metal device exports none of the ring's kinds of image")
}

// The kinds of sync with which the host waits for a frame, and the target
// for the host's reads: a shared event, which other APIs import, a
// finished frame, or queue order when the device wraps the host's command
// queue.
@(require_results)
sync_kinds :: proc(device: ^Device) -> mln_gfx.Sync_Plan {
	return borrowed_textures_sync_kinds(device)
}

// A new IOSurface of `size` pixels in the ring's pixel format. It is +1: the
// caller releases it with `CF.Release`.
@(private = "file")
create_surface :: proc(size: mln_gfx.Size) -> (surface: darwin.IOSurfaceRef, err: mln_gfx.Error) {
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
	numbers := [5]i64{i64(size.width), i64(size.height), BYTES_PER_ELEMENT, i64(bytes_per_row), PIXEL_FORMAT}
	values: [5]rawptr
	for &number, i in numbers {
		values[i] = CF.NumberCreate(nil, .SInt64Type, &number)
	}
	defer for value in values {
		CF.Release(CF.TypeRef(value))
	}
	properties := CF.DictionaryCreate(
		nil,
		&keys[0],
		&values[0],
		CF.Index(len(keys)),
		&CF.kTypeDictionaryKeyCallBacks,
		&CF.kTypeDictionaryValueCallBacks,
	)
	defer CF.Release(CF.TypeRef(properties))
	surface = darwin.IOSurfaceCreate(properties)
	if surface == nil {
		return nil, mln_gfx.error_failed("IOSurface can't make a surface")
	}
	return surface, nil
}

// A new IOSurface of `size` pixels, and a texture of `device` over it that
// frames render into. Both are +1: the caller releases them.
@(private = "file")
surface_texture :: proc(
	device: ^MTL.Device,
	size: mln_gfx.Size,
) -> (
	surface: darwin.IOSurfaceRef,
	texture: ^MTL.Texture,
	err: mln_gfx.Error,
) {
	surface = create_surface(size) or_return
	descriptor := texture_descriptor(.BGRA8Unorm, size)
	defer descriptor->release()
	// No shader writes, which would cost lossless compression on Apple GPUs.
	descriptor->setUsage({.ShaderRead, .RenderTarget})
	texture = device->newTextureWithDescriptor(descriptor, surface, 0)
	if texture == nil {
		CF.Release(CF.TypeRef(surface))
		return nil, nil, mln_gfx.error_failed("Metal can't make a texture of the IOSurface")
	}
	return surface, texture, nil
}

// A private texture of `size` that a frame stores its depth and stencil
// into, for the host to sample or draw into on the device. It is +1: the
// caller releases it.
@(private = "file")
depth_texture :: proc(device: ^MTL.Device, size: mln_gfx.Size) -> (texture: ^MTL.Texture, err: mln_gfx.Error) {
	descriptor := texture_descriptor(.Depth32Float_Stencil8, size)
	defer descriptor->release()
	descriptor->setUsage({.ShaderRead, .RenderTarget})
	descriptor->setStorageMode(.Private)
	texture = device->newTextureWithDescriptor(descriptor)
	if texture == nil {
		return nil, mln_gfx.error_failed("Metal can't make a depth texture")
	}
	return texture, nil
}

// Frames drawn into IOSurfaces of the target's own, and queued for the host
// to acquire. Make one with
// `mln_gfx.exported_target_make(metal_exporter_type, ..)`; free it with
// `mln_gfx.exported_target_destroy`.
Exported_Target :: mln_gfx.Exported_Target(
	Metal_Exporter,
	[dynamic]darwin.IOSurfaceRef,
	Metal_Ring,
	Borrowed_Textures,
	^MTL.Texture,
	Metal_Ring_Wait,
	Metal_Ring_Handed,
)

// An `Exported_Target`'s part on Metal: it allocates IOSurfaces and the
// textures over them, and with the ring's depth, a private depth texture
// beside each. It owns nothing.
Metal_Exporter :: struct {
	depth:      int,
	keep_depth: bool,
}

@(private = "file", rodata)
metal_exporter_table := mln_gfx.Exporter_VTable(
	Metal_Exporter,
	[dynamic]darwin.IOSurfaceRef,
	Metal_Ring,
	Borrowed_Textures,
	^MTL.Texture,
	Metal_Ring_Wait,
	Metal_Ring_Handed,
) {
	ring           = METAL_RING_TABLE,
	make           = metal_exporter_make,
	allocate       = metal_exporter_allocate,
	frame          = metal_exporter_frame,
	destroy_images = metal_exporter_images_destroy,
}

// The `mln_gfx.Exporter` of `Metal_Exporter`, which
// `mln_gfx.exported_target_make` takes. Its `Images` are a generation's
// surfaces, under the textures that frames draw into, each Strong (+1). Not
// written after start.
metal_exporter_type := mln_gfx.Exporter(
	Metal_Exporter,
	[dynamic]darwin.IOSurfaceRef,
	Metal_Ring,
	Borrowed_Textures,
	^MTL.Texture,
	Metal_Ring_Wait,
	Metal_Ring_Handed,
) {
	vtable = &metal_exporter_table,
}

@(private = "file")
metal_exporter_images_destroy :: proc(surfaces: ^[dynamic]darwin.IOSurfaceRef) {
	for surface in surfaces {
		CF.Release(CF.TypeRef(surface))
	}
	delete(surfaces^)
	surfaces^ = {}
}

// Fails with `mln_gfx.Error_Kind.Unsupported` for another kind than
// IOSurfaces, or another producer kind than `sync_kinds`'s.
@(private = "file")
metal_exporter_make :: proc(
	backend: ^mln_gfx.Renderer_Backend,
	ring: ^mln_gfx.Exported_Ring,
	kind: mln_gfx.Export_Kind,
	producer: mln_gfx.Sync_Kind,
) -> (
	exporter: Metal_Exporter,
	err: mln_gfx.Error,
) {
	device := &container_of(backend, Renderer_Backend, "renderer_backend").device
	if kind not_in device_export_kinds(device) {
		return {}, mln_gfx.error_unsupportedf("the Metal device exports no %s", mln_gfx.export_kind_debug_names[kind])
	}
	if producer not_in sync_kinds(device).producer {
		return {}, mln_gfx.error_unsupportedf("an exported IOSurface hands no frame over with %s", mln_gfx.sync_kind_debug_names[producer])
	}
	return Metal_Exporter{depth = ring.depth, keep_depth = ring.keep_depth}, nil
}

// Fails with `mln_gfx.Error_Kind.Failed` when a surface or a texture can't be
// made.
//
// Returns memory from `allocator`; free with `metal_exporter_images_destroy`
// and `borrowed_textures_destroy`.
@(private = "file")
metal_exporter_allocate :: proc(
	self: ^Metal_Exporter,
	backend: ^mln_gfx.Renderer_Backend,
	size: mln_gfx.Size,
	allocator: runtime.Allocator,
) -> (
	surfaces: [dynamic]darwin.IOSurfaceRef,
	textures: Borrowed_Textures,
	err: mln_gfx.Error,
) {
	device := container_of(backend, Renderer_Backend, "renderer_backend").device.device
	images := make([dynamic]darwin.IOSurfaceRef, 0, self.depth, allocator)
	ring := Borrowed_Textures {
		textures       = make([dynamic]^MTL.Texture, 0, self.depth, allocator),
		size           = size,
		depth_textures = make([dynamic]^MTL.Texture, allocator),
	}
	defer if err != nil {
		borrowed_textures_destroy(&ring)
		metal_exporter_images_destroy(&images)
	}
	for _ in 0 ..< self.depth {
		surface, texture := surface_texture(device, size) or_return
		append(&images, surface)
		append(&ring.textures, texture)
		if self.keep_depth {
			append(&ring.depth_textures, depth_texture(device, size) or_return)
		}
	}
	return images, ring, nil
}

// The surface of the frame at `slot`, the texture over it, and its
// depth texture when the ring keeps depth. The frame's handles are Borrowed:
// valid until `surfaces` and `textures` are destroyed.
@(private = "file")
metal_exporter_frame :: proc(
	self: ^Metal_Exporter,
	surfaces: ^[dynamic]darwin.IOSurfaceRef,
	textures: ^Borrowed_Textures,
	slot: int,
	allocator: runtime.Allocator,
) -> (
	frame: mln_gfx.Exported_Frame,
	ok: bool,
) {
	native :: proc(texture: ^MTL.Texture) -> mln_gfx.Native_Texture {
		return mln_gfx.Native_Texture_Metal {
			texture = u64(uintptr(texture)),
			pixel_format = u64(texture->pixelFormat()),
		}
	}
	if slot < 0 || slot >= len(surfaces) || slot >= len(textures.textures) {
		return {}, false
	}
	depth: Maybe(mln_gfx.Frame_Depth)
	if slot < len(textures.depth_textures) {
		depth = mln_gfx.Frame_Depth {
			texture = native(textures.depth_textures[slot]),
		}
	}
	frame = {
		size = textures.size,
		image = mln_gfx.Exported_Image_Io_Surface{surface = u64(uintptr(surfaces[slot]))},
		texture = native(textures.textures[slot]),
		depth = depth,
	}
	return frame, true
}
