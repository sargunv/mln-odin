package mln_backends_metal

// A ring of the host's textures that frames are drawn into and given back to
// the host, and the ring target's Metal part (`mln_gfx`'s ring.odin): the
// shared event that the host waits on before it reads a texture, and the
// host's events that the target waits for before it draws into a texture the
// host read.

import "base:runtime"
import "core:fmt"
import NS "core:sys/darwin/Foundation"
import mln_gfx "mln:gfx"
import "mln:support"
import MTL "vendor:darwin/Metal"

// A ring of the host's textures, all of `size` pixels, one pixel format and
// one device, with `MTLTextureUsageRenderTarget`.
//
// Copy it with `borrowed_textures_clone`; free it with
// `borrowed_textures_destroy`. Crosses threads: Metal textures may be used
// from any thread; the target that draws into them is on one.
Borrowed_Textures :: struct {
	textures:       [dynamic]^MTL.Texture, // Owned; each Strong (+1).
	size:           mln_gfx.Size,
	// The host's textures that frames draw their depth and stencil into
	// and store, one for each of `textures`, of their size and device, one
	// depth and stencil pixel format, and `MTLTextureUsageRenderTarget`, or
	// none for depth of the target's own. Owned; each Strong (+1).
	depth_textures: [dynamic]^MTL.Texture,
}

// The same textures, each retained once more. Returns memory from
// `allocator`; free with `borrowed_textures_destroy`.
@(require_results)
borrowed_textures_clone :: proc(self: ^Borrowed_Textures, allocator := context.allocator) -> Borrowed_Textures {
	retain :: proc(textures: []^MTL.Texture, allocator: runtime.Allocator) -> [dynamic]^MTL.Texture {
		retained := make([dynamic]^MTL.Texture, 0, len(textures), allocator)
		for texture in textures {
			append(&retained, texture->retain())
		}
		return retained
	}
	return Borrowed_Textures {
		textures = retain(self.textures[:], allocator),
		size = self.size,
		depth_textures = retain(self.depth_textures[:], allocator),
	}
}

borrowed_textures_destroy :: proc(self: ^Borrowed_Textures) {
	for texture in self.textures {
		texture->release()
	}
	delete(self.textures)
	for texture in self.depth_textures {
		texture->release()
	}
	delete(self.depth_textures)
	self^ = {}
}

// Whether the textures are equal under `-[NSObject isEqual:]`, in order, and
// the sizes are.
@(require_results)
borrowed_textures_equal :: proc(a, b: ^Borrowed_Textures) -> bool {
	equal :: proc(a, b: []^MTL.Texture) -> bool {
		if len(a) != len(b) {
			return false
		}
		for texture, i in a {
			if !texture->isEqual((^NS.Object)(b[i])) {
				return false
			}
		}
		return true
	}
	return equal(a.textures[:], b.textures[:]) && a.size == b.size && equal(a.depth_textures[:], b.depth_textures[:])
}

// The host's textures `textures` and depth textures `depth_textures`,
// which the ring retains. Each pointer must be a live `id<MTLTexture>`.
//
// Returns memory from `allocator`; free with `borrowed_textures_destroy`.
@(require_results)
borrowed_textures_from_raw :: proc(
	textures: []rawptr,
	depth_textures: []rawptr,
	size: mln_gfx.Size,
	allocator := context.allocator,
) -> Borrowed_Textures {
	retain :: proc(textures: []rawptr, allocator: runtime.Allocator) -> [dynamic]^MTL.Texture {
		retained := make([dynamic]^MTL.Texture, 0, len(textures), allocator)
		for texture in textures {
			append(&retained, (^MTL.Texture)(texture)->retain())
		}
		return retained
	}
	return Borrowed_Textures {
		textures = retain(textures, allocator),
		size = size,
		depth_textures = retain(depth_textures, allocator),
	}
}

// The formats of the depth textures that frames draw into: Metal's
// depth and stencil format of every GPU.
BORROWED_TEXTURES_DEPTH_STENCIL_FORMATS :: mln_gfx.Depth_Stencil_Formats{.Depth32_Float_Stencil8}

// The kinds of sync with which the host can wait for a frame and the
// target for the host's reads, on `device`: queue order only on the
// host's queue.
@(require_results)
borrowed_textures_sync_kinds :: proc(device: ^Device) -> mln_gfx.Sync_Plan {
	kinds := mln_gfx.Sync_Kinds{.Cpu_Complete, .Metal_Shared_Event}
	if device.host_queue {
		kinds += {.Queue_Order}
	}
	return mln_gfx.Sync_Plan{producer = kinds, consumer = kinds}
}

// Checks the textures against their ring and `device`.
//
// Fails with `mln_gfx.Error_Kind.Invalid_Argument` for a texture of another
// size than the ring's, of another device or pixel format than the first, or
// that isn't 2D with one sample and render-target usage.
borrowed_textures_check :: proc(self: ^Borrowed_Textures, device: ^Device) -> mln_gfx.Error {
	support.autorelease_scope()
	if len(self.textures) == 0 {
		return mln_gfx.error_invalid_argument("a ring needs at least one texture")
	}
	format := self.textures[0]->pixelFormat()
	for texture in self.textures {
		if texture->width() != NS.UInteger(self.size.width) || texture->height() != NS.UInteger(self.size.height) {
			return mln_gfx.error_invalid_argument("each texture's size must match the ring's physical size")
		}
		if texture->pixelFormat() != format || texture->device() != device.device {
			return mln_gfx.error_invalid_argument(
				"the ring's textures must share the device's MTLDevice and a pixel format",
			)
		}
		if .RenderTarget not_in texture->usage() {
			return mln_gfx.error_invalid_argument("each texture needs MTLTextureUsageRenderTarget")
		}
		if texture->textureType() != ._2D || texture->sampleCount() != 1 {
			return mln_gfx.error_invalid_argument("each texture must be 2D with one sample")
		}
	}
	if len(self.depth_textures) == 0 {
		return nil
	}
	depth := self.depth_textures[0]
	if len(self.depth_textures) != len(self.textures) {
		return mln_gfx.error_invalid_argument("a ring's depth textures must be one for each of its textures")
	}
	if depth->pixelFormat() != .Depth32Float_Stencil8 {
		return mln_gfx.error_unsupported("a ring's depth textures must be of MTLPixelFormatDepth32Float_Stencil8")
	}
	for texture in self.depth_textures {
		if texture->width() != NS.UInteger(self.size.width) ||
		   texture->height() != NS.UInteger(self.size.height) ||
		   texture->pixelFormat() != depth->pixelFormat() ||
		   texture->device() != device.device {
			return mln_gfx.error_invalid_argument(
				"the ring's depth textures must have its size, a pixel format, and the device's MTLDevice",
			)
		}
		if .RenderTarget not_in texture->usage() ||
		   texture->storageMode() == .Memoryless ||
		   texture->textureType() != ._2D ||
		   texture->sampleCount() != 1 {
			return mln_gfx.error_invalid_argument(
				"each depth texture must be 2D with one sample, render-target usage, and memory to store into",
			)
		}
	}
	return nil
}

// The textures' pixel format.
@(require_results)
borrowed_textures_pixel_format :: proc(self: ^Borrowed_Textures) -> MTL.PixelFormat {
	if len(self.textures) == 0 {
		return .Invalid
	}
	return self.textures[0]->pixelFormat()
}

// The depth textures' pixel format; not `ok` for a ring without them.
@(require_results)
borrowed_textures_depth_pixel_format :: proc(self: ^Borrowed_Textures) -> (format: MTL.PixelFormat, ok: bool) {
	if len(self.depth_textures) == 0 {
		return {}, false
	}
	return self.depth_textures[0]->pixelFormat(), true
}

// A constant, which `METAL_RING_TABLE` embeds.
@(private = "file")
BORROWED_TEXTURES_TABLE :: mln_gfx.Ring_Textures_VTable(Borrowed_Textures, ^MTL.Texture) {
	images     = borrowed_textures_images,
	same_image = borrowed_textures_same_image,
	size       = borrowed_textures_size,
	has_depth  = borrowed_textures_has_depth,
	destroy    = borrowed_textures_destroy,
}

@(private = "file")
borrowed_textures_images :: proc(textures: ^Borrowed_Textures) -> []^MTL.Texture {
	return textures.textures[:]
}

@(private = "file")
borrowed_textures_same_image :: proc(a, b: ^^MTL.Texture) -> bool {
	return a^ == b^
}

@(private = "file")
borrowed_textures_size :: proc(textures: ^Borrowed_Textures) -> mln_gfx.Size {
	return textures.size
}

@(private = "file")
borrowed_textures_has_depth :: proc(textures: ^Borrowed_Textures) -> bool {
	return len(textures.depth_textures) != 0
}

// Strong (+1) where a field holds it.
@(private = "file")
Shared_Event :: ^MTL.SharedEvent

// Metal's one depth and stencil format of every GPU.
@(private = "file")
DEPTH_STENCIL :: mln_gfx.Texture_Format.Depth32_Float_Stencil8

// Frames drawn into the host's textures, each given back to the host. Make
// one with `mln_gfx.borrowed_target_make(metal_ring_type, ..)`; free it
// with `mln_gfx.borrowed_target_destroy`.
Borrowed_Target :: mln_gfx.Borrowed_Target(
	Metal_Ring,
	Borrowed_Textures,
	^MTL.Texture,
	Metal_Ring_Wait,
	Metal_Ring_Handed,
)

// A `Borrowed_Target`'s part on Metal: the shared event that its frames
// signal, for a shared event producer.
Metal_Ring :: struct {
	device:      Device, // Owned.
	event:       Shared_Event, // Strong (+1); nil for another producer kind.
	event_value: u64,
}

// The host's shared event, and the value its reads reach.
@(private)
Metal_Ring_Wait :: struct {
	event: Shared_Event, // Strong (+1).
	value: u64,
}

// A frame hands the host nothing for the slot to keep, so no value of this is
// ever made.
@(private)
Metal_Ring_Handed :: struct {}

@(private)
metal_ring_destroy :: proc(self: ^Metal_Ring) {
	device_destroy(&self.device)
	self.event->release()
	self^ = {}
}

@(private = "file")
metal_ring_wait_destroy :: proc(wait: ^Metal_Ring_Wait) {
	wait.event->release()
	wait^ = {}
}

// A constant, which exported_target_darwin.odin's table embeds.
@(private)
METAL_RING_TABLE :: mln_gfx.Ring_Backend_VTable(
	Metal_Ring,
	Borrowed_Textures,
	^MTL.Texture,
	Metal_Ring_Wait,
	Metal_Ring_Handed,
) {
	textures                    = BORROWED_TEXTURES_TABLE,
	make                        = metal_ring_make,
	check_replacement           = metal_ring_check_replacement,
	targets                     = metal_ring_targets,
	import_                     = metal_ring_import,
	wait_for                    = metal_ring_wait_for,
	wait_before_using           = metal_ring_wait_before_using,
	take_waits_into_next_submit = metal_ring_take_waits_into_next_submit,
	forget_waits                = metal_ring_forget_waits,
	signal_after_next_submit    = metal_ring_signal_after_next_submit,
	producer_sync               = metal_ring_producer_sync,
	destroy                     = metal_ring_destroy,
	destroy_wait                = metal_ring_wait_destroy,
}

@(private = "file", rodata)
metal_ring_table := METAL_RING_TABLE

// The `mln_gfx.Ring_Backend` of `Metal_Ring`, which
// `mln_gfx.borrowed_target_make` takes. Not written after start.
metal_ring_type := mln_gfx.Ring_Backend(
	Metal_Ring,
	Borrowed_Textures,
	^MTL.Texture,
	Metal_Ring_Wait,
	Metal_Ring_Handed,
) {
	vtable = &metal_ring_table,
}

// Fails as `borrowed_textures_check` does, with
// `mln_gfx.Error_Kind.Unsupported` for a producer kind that isn't one of
// `borrowed_textures_sync_kinds`'s, and with `mln_gfx.Error_Kind.Failed`
// when the device makes no shared event.
@(private = "file")
metal_ring_make :: proc(
	backend: ^mln_gfx.Renderer_Backend,
	textures: ^Borrowed_Textures,
	producer: mln_gfx.Sync_Kind,
) -> (
	ring: Metal_Ring,
	err: mln_gfx.Error,
) {
	device := device_clone(&container_of(backend, Renderer_Backend, "renderer_backend").device)
	defer if err != nil {
		device_destroy(&device)
	}
	borrowed_textures_check(textures, &device) or_return
	if producer not_in borrowed_textures_sync_kinds(&device).producer {
		return {}, mln_gfx.error_unsupportedf("the Metal device can't hand frames over with %s", mln_gfx.sync_kind_debug_names[producer])
	}
	event: Shared_Event
	if producer == .Metal_Shared_Event {
		event = device.device->newSharedEvent()
		if event == nil {
			return {}, mln_gfx.error_failed("Failed to create a Metal shared event")
		}
	}
	return Metal_Ring{device = device, event = event}, nil
}

// Fails with `mln_gfx.Error_Kind.Unsupported` for another pixel format, or
// depth textures of another pixel format or where the ring has none, and as
// `borrowed_textures_check` does.
@(private = "file")
metal_ring_check_replacement :: proc(
	self: ^Metal_Ring,
	current: ^Borrowed_Textures,
	next: ^Borrowed_Textures,
) -> mln_gfx.Error {
	if borrowed_textures_pixel_format(next) != borrowed_textures_pixel_format(current) {
		return mln_gfx.error_unsupported("a ring keeps its pixel format")
	}
	next_depth, next_has_depth := borrowed_textures_depth_pixel_format(next)
	current_depth, current_has_depth := borrowed_textures_depth_pixel_format(current)
	if next_has_depth != current_has_depth || next_depth != current_depth {
		return mln_gfx.error_unsupported("a ring keeps its depth textures' pixel format, or their lack")
	}
	return borrowed_textures_check(next, &self.device)
}

// Fails with `mln_gfx.Error_Kind.Unsupported` for a pixel format that
// `Metal_Gpu` has no texture of.
@(private = "file")
metal_ring_targets :: proc(
	gpu: ^mln_gfx.Gpu,
	textures: ^Borrowed_Textures,
) -> (
	formats: mln_gfx.Target_Formats,
	err: mln_gfx.Error,
) {
	pixel_format_ := borrowed_textures_pixel_format(textures)
	color, ok := texture_format(pixel_format_)
	if !ok {
		return {}, mln_gfx.error_unsupportedf("the Metal target draws into no MTLPixelFormat(%d)", uint(pixel_format_))
	}
	return mln_gfx.Target_Formats{color = color, depth_stencil = DEPTH_STENCIL, sample_count = 1}, nil
}

@(private = "file")
metal_ring_import :: proc(
	gpu: ^mln_gfx.Gpu,
	textures: ^Borrowed_Textures,
	slot: int,
	depth: bool,
) -> (
	texture: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	images := depth ? textures.depth_textures[:] : textures.textures[:]
	if slot < 0 || slot >= len(images) {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("the ring has no slot %d", slot))
	}
	image := images[slot]
	pixel_format_ := image->pixelFormat()
	format, known := DEPTH_STENCIL, true
	if !depth {
		format, known = texture_format(pixel_format_)
	}
	if !known {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("a texture of MTLPixelFormat(%d)", uint(pixel_format_)))
	}
	return metal_gpu_import_texture(container_of(gpu, Metal_Gpu, "gpu"), image, format)
}

// Fails with `mln_gfx.Error_Kind.Invalid_Argument` for a shared event that
// names no object, and with `mln_gfx.Error_Kind.Unsupported` for another kind
// than `borrowed_textures_sync_kinds`'s consumer kinds. Takes ownership of
// `consumer`.
@(private = "file")
metal_ring_wait_for :: proc(
	self: ^Metal_Ring,
	gpu: ^mln_gfx.Gpu,
	consumer: mln_gfx.Consumer_Sync,
) -> (
	wait: Maybe(Metal_Ring_Wait),
	err: mln_gfx.Error,
) {
	consumer := consumer
	defer mln_gfx.consumer_sync_destroy(&consumer)
	sync_ := consumer.sync
	#partial switch sync_.kind {
	case .Cpu_Complete, .Queue_Order:
		return nil, nil
	case .Metal_Shared_Event:
		// The host's `id<MTLSharedEvent>`, which the release names and which
		// stays valid for the session's life.
		event := Shared_Event(uintptr(sync_.handle))
		if event == nil {
			return nil, mln_gfx.error_invalid_argument("a shared event release names no event")
		}
		return Metal_Ring_Wait{event->retain(), sync_.value}, nil
	case:
		return nil, mln_gfx.error_unsupportedf(
			"the Metal target waits for no %s",
			mln_gfx.sync_kind_debug_names[sync_.kind],
		)
	}
}

@(private = "file")
metal_ring_wait_before_using :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	wait: ^Metal_Ring_Wait,
) -> mln_gfx.Gpu_Error {
	return metal_gpu_wait_before_using(container_of(gpu, Metal_Gpu, "gpu"), texture, wait.event, wait.value)
}

@(private = "file")
metal_ring_take_waits_into_next_submit :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) {
	metal_gpu_take_waits_into_next_submit(container_of(gpu, Metal_Gpu, "gpu"), texture)
}

@(private = "file")
metal_ring_forget_waits :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> bool {
	return metal_gpu_forget_waits(container_of(gpu, Metal_Gpu, "gpu"), texture)
}

@(private = "file")
metal_ring_signal_after_next_submit :: proc(self: ^Metal_Ring, gpu: ^mln_gfx.Gpu) {
	if self.event != nil {
		self.event_value += 1
		metal_gpu_signal_after_next_submit(container_of(gpu, Metal_Gpu, "gpu"), self.event, self.event_value)
	}
}

@(private = "file")
metal_ring_producer_sync :: proc(
	self: ^Metal_Ring,
	gpu: ^mln_gfx.Gpu,
) -> (
	sync_: mln_gfx.Producer_Sync,
	handed: Maybe(Metal_Ring_Handed),
	ok: bool,
) {
	if self.event == nil {
		return {}, nil, false
	}
	handle := u64(uintptr(self.event))
	return mln_gfx.Producer_Sync_Metal_Shared_Event{handle, self.event_value}, nil, true
}
