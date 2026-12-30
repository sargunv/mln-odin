package mln_backends_webgpu

// A ring of the host's textures, on the device that draws into them, that frames
// are drawn into and given back to the host. Both sides submit to the device's
// one queue, which orders the host's reads after the frame, and the next frame
// after the host's reads.

import "base:runtime"
import "core:fmt"

import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

// A host's 2D `GPUTexture` that frames draw into. Make one with
// `host_texture_make`; free it with `host_texture_destroy`.
Host_Texture :: struct {
	texture: web.Object, // Owned.
	size:    mln_gfx.Size,
	format:  mln_gfx.Texture_Format,
	usage:   Texture_Usages,
}

// Checks that `texture` is an attachment that stores what frames draw. Borrows
// `texture` for the call, and holds the `GPUTexture` itself.
//
// Fails with `Error_Kind.Invalid_Argument` for another value, and with
// `Error_Kind.Unsupported` for a format that `mln_gfx.Texture_Format` lacks.
// Free the result with `host_texture_destroy`.
@(require_results)
host_texture_make :: proc(texture: web.Object) -> (made: Host_Texture, err: mln_gfx.Error) {
	info: [4]u32
	if !texture_info(texture, &info) {
		return {}, mln_gfx.error_invalid_argument("expected a single-sample 2D GPUTexture render attachment")
	}
	usage := transmute(Texture_Usages)info[3]
	if .Transient_Attachment in usage {
		return {}, mln_gfx.error_invalid_argument("a host texture must store the frame's contents")
	}
	if info[2] >= len(mln_gfx.Texture_Format) {
		return {}, mln_gfx.error_unsupported("unknown WebGPU texture format")
	}
	return {web.object_clone(texture), {info[0], info[1]}, mln_gfx.Texture_Format(info[2]), usage}, nil
}

@(require_results)
host_texture_clone :: proc(self: ^Host_Texture) -> Host_Texture {
	clone := self^
	clone.texture = web.object_clone(self.texture)
	return clone
}

host_texture_destroy :: proc(self: ^Host_Texture) {
	web.object_destroy(&self.texture)
	self^ = {}
}

// Whether both are the same texture of the host's.
@(require_results)
host_texture_equal :: proc(a, b: ^Host_Texture) -> bool {
	return web.object_equal(a.texture, b.texture)
}

// A ring of the host's textures, of `size` pixels and one format.
//
// Copy it with `borrowed_textures_clone`; free it with
// `borrowed_textures_destroy`.
Borrowed_Textures :: struct {
	textures:       [dynamic]Host_Texture, // Owned.
	size:           mln_gfx.Size,
	// The host's textures that frames draw their depth and stencil into and
	// store, one for each of `textures`, of their size and one depth and stencil
	// format, or none for depth of the target's own.
	depth_textures: [dynamic]Host_Texture, // Owned.
}

// Returns memory from `allocator`; free with `borrowed_textures_destroy`.
@(require_results)
borrowed_textures_clone :: proc(self: ^Borrowed_Textures, allocator := context.allocator) -> Borrowed_Textures {
	clone :: proc(textures: []Host_Texture, allocator: runtime.Allocator) -> [dynamic]Host_Texture {
		cloned := make([dynamic]Host_Texture, 0, len(textures), allocator)
		for &texture in textures {
			append(&cloned, host_texture_clone(&texture))
		}
		return cloned
	}
	return {clone(self.textures[:], allocator), self.size, clone(self.depth_textures[:], allocator)}
}

borrowed_textures_destroy :: proc(self: ^Borrowed_Textures) {
	support.destroy_list(&self.textures, host_texture_destroy)
	support.destroy_list(&self.depth_textures, host_texture_destroy)
	self^ = {}
}

// Whether both have the same textures of the host's, in order, and one size.
@(require_results)
borrowed_textures_equal :: proc(a, b: ^Borrowed_Textures) -> bool {
	equal :: proc(a, b: []Host_Texture) -> bool {
		if len(a) != len(b) {
			return false
		}
		for &texture, i in a {
			if !host_texture_equal(&texture, &b[i]) {
				return false
			}
		}
		return true
	}
	return a.size == b.size && equal(a.textures[:], b.textures[:]) && equal(a.depth_textures[:], b.depth_textures[:])
}

// The kinds of sync with which the host can wait for a frame and the target for
// the host's reads: both share the device's queue.
BORROWED_TEXTURES_SYNC_KINDS :: mln_gfx.Sync_Plan {
	producer = {.Queue_Order},
	consumer = {.Cpu_Complete, .Queue_Order},
}

// The formats of the depth textures that frames draw into on `device`.
@(require_results)
borrowed_textures_depth_stencil_formats :: proc(device: ^Device) -> mln_gfx.Depth_Stencil_Formats {
	formats := mln_gfx.Depth_Stencil_Formats{.Depth24_Stencil8}
	if device.shared.info.has_depth32_float_stencil8 {
		formats += {.Depth32_Float_Stencil8}
	}
	return formats
}

// The depth and stencil format that `format` is; false for another.
@(require_results)
depth_stencil_format :: proc(format: mln_gfx.Texture_Format) -> (depth: mln_gfx.Depth_Stencil_Format, ok: bool) {
	#partial switch format {
	case .Depth24_Plus_Stencil8:
		return .Depth24_Stencil8, true
	case .Depth32_Float_Stencil8:
		return .Depth32_Float_Stencil8, true
	}
	return {}, false
}

// Checks the textures against their ring.
//
// Fails with `Error_Kind.Invalid_Argument` for a texture of another size than
// the ring's, of another format than the first, or of depth where colors go or
// the other way, and for depth textures that aren't one for each texture, and
// with `Error_Kind.Unsupported` for depth textures of no depth and stencil
// format.
borrowed_textures_check :: proc(self: ^Borrowed_Textures) -> mln_gfx.Error {
	if len(self.textures) == 0 {
		return mln_gfx.error_invalid_argument("a ring needs at least one texture")
	}
	if format, has_depth := borrowed_textures_depth_format(self).?; has_depth {
		if len(self.depth_textures) != len(self.textures) {
			return mln_gfx.error_invalid_argument("a ring's depth textures must be one for each of its textures")
		}
		if _, known := depth_stencil_format(format); !known {
			return mln_gfx.error_unsupported("a ring's depth textures must have a depth and stencil format")
		}
	}
	for textures, depth in ([2][]Host_Texture{self.textures[:], self.depth_textures[:]}) {
		for &texture in textures {
			if texture.size != self.size ||
			   mln_gfx.texture_format_is_depth(texture.format) != (depth == 1) ||
			   texture.format != textures[0].format {
				return mln_gfx.error_invalid_argument("each attachment must match the ring's size and format")
			}
		}
	}
	return nil
}

// The textures' format; nil for a ring of none.
@(require_results)
borrowed_textures_format :: proc(self: ^Borrowed_Textures) -> Maybe(mln_gfx.Texture_Format) {
	return self.textures[0].format if len(self.textures) > 0 else nil
}

// The depth textures' format; nil for a ring without them.
@(require_results)
borrowed_textures_depth_format :: proc(self: ^Borrowed_Textures) -> Maybe(mln_gfx.Texture_Format) {
	return self.depth_textures[0].format if len(self.depth_textures) > 0 else nil
}

@(private = "file")
borrowed_textures_images :: proc(textures: ^Borrowed_Textures) -> []Host_Texture {
	return textures.textures[:]
}

@(private = "file")
borrowed_textures_size :: proc(textures: ^Borrowed_Textures) -> mln_gfx.Size {
	return textures.size
}

@(private = "file")
borrowed_textures_has_depth :: proc(textures: ^Borrowed_Textures) -> bool {
	return len(textures.depth_textures) != 0
}

// Frames drawn into the host's textures, each given back to the host. Make one
// with `mln_gfx.borrowed_target_make(web_gpu_ring_type, ..)`; free it with
// `mln_gfx.borrowed_target_destroy`.
Borrowed_Target :: mln_gfx.Borrowed_Target(
	Web_Gpu_Ring,
	Borrowed_Textures,
	Host_Texture,
	Web_Gpu_Ring_Wait,
	Web_Gpu_Ring_Handed,
)

// A `Borrowed_Target`'s part on WebGPU. The device's queue orders both sides, so
// it has no objects.
Web_Gpu_Ring :: struct {}

// A frame waits for nothing, so no value of this is ever made.
@(private)
Web_Gpu_Ring_Wait :: struct {}

// A frame hands the host nothing for the slot to keep, so no value of this is
// ever made.
@(private)
Web_Gpu_Ring_Handed :: struct {}

@(private = "file", rodata)
web_gpu_ring_table := mln_gfx.Ring_Backend_VTable(
	Web_Gpu_Ring,
	Borrowed_Textures,
	Host_Texture,
	Web_Gpu_Ring_Wait,
	Web_Gpu_Ring_Handed,
) {
	textures = {
		images = borrowed_textures_images,
		same_image = host_texture_equal,
		size = borrowed_textures_size,
		has_depth = borrowed_textures_has_depth,
		destroy = borrowed_textures_destroy,
	},
	make = web_gpu_ring_make,
	check_replacement = web_gpu_ring_check_replacement,
	targets = web_gpu_ring_targets,
	import_ = web_gpu_ring_import,
	wait_for = web_gpu_ring_wait_for,
}

// The `mln_gfx.Ring_Backend` of `Web_Gpu_Ring`, which
// `mln_gfx.borrowed_target_make` takes. Not written after start.
web_gpu_ring_type := mln_gfx.Ring_Backend(
	Web_Gpu_Ring,
	Borrowed_Textures,
	Host_Texture,
	Web_Gpu_Ring_Wait,
	Web_Gpu_Ring_Handed,
) {
	vtable = &web_gpu_ring_table,
}

// Fails as `borrowed_textures_check` does, and with `Error_Kind.Unsupported` for
// a producer kind that isn't one of `BORROWED_TEXTURES_SYNC_KINDS`.
@(private = "file")
web_gpu_ring_make :: proc(
	backend: ^mln_gfx.Renderer_Backend,
	textures: ^Borrowed_Textures,
	producer: mln_gfx.Sync_Kind,
) -> (
	ring: Web_Gpu_Ring,
	err: mln_gfx.Error,
) {
	borrowed_textures_check(textures) or_return
	if producer not_in BORROWED_TEXTURES_SYNC_KINDS.producer {
		return {}, mln_gfx.error_unsupportedf("a WebGPU target hands frames over with no %s", mln_gfx.sync_kind_debug_names[producer])
	}
	return {}, nil
}

// Fails with `Error_Kind.Unsupported` for another format or depth format, or
// depth textures where the ring has none, and as `borrowed_textures_check` does.
@(private = "file")
web_gpu_ring_check_replacement :: proc(
	self: ^Web_Gpu_Ring,
	current: ^Borrowed_Textures,
	next: ^Borrowed_Textures,
) -> mln_gfx.Error {
	if borrowed_textures_format(next) != borrowed_textures_format(current) ||
	   borrowed_textures_depth_format(next) != borrowed_textures_depth_format(current) {
		return mln_gfx.error_unsupported("a ring keeps its formats, and its depth textures or their lack")
	}
	return borrowed_textures_check(next)
}

@(private = "file")
web_gpu_ring_targets :: proc(
	gpu: ^mln_gfx.Gpu,
	textures: ^Borrowed_Textures,
) -> (
	formats: mln_gfx.Target_Formats,
	err: mln_gfx.Error,
) {
	depth, has_depth := borrowed_textures_depth_format(textures).?
	if !has_depth {
		depth = device_depth_stencil_format(&container_of(gpu, Web_Gpu, "gpu").device)
	}
	return {color = borrowed_textures_format(textures), depth_stencil = depth, sample_count = 1}, nil
}

@(private = "file")
web_gpu_ring_import :: proc(
	gpu: ^mln_gfx.Gpu,
	textures: ^Borrowed_Textures,
	slot: int,
	depth: bool,
) -> (
	texture: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	images := textures.depth_textures[:] if depth else textures.textures[:]
	if slot < 0 || slot >= len(images) {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("the ring has no slot %d", slot))
	}
	image := &images[slot]
	return web_gpu_import_texture(
			container_of(gpu, Web_Gpu, "gpu"),
			web.object_clone(image.texture),
			image.size,
			image.format,
			{render_target = true, copy_src = .Copy_Src in image.usage},
		),
		nil
}

// Fails with `Error_Kind.Unsupported` for a kind that isn't one of
// `BORROWED_TEXTURES_SYNC_KINDS`'s consumer kinds. Takes ownership of `consumer`.
@(private = "file")
web_gpu_ring_wait_for :: proc(
	self: ^Web_Gpu_Ring,
	gpu: ^mln_gfx.Gpu,
	consumer: mln_gfx.Consumer_Sync,
) -> (
	wait: Maybe(Web_Gpu_Ring_Wait),
	err: mln_gfx.Error,
) {
	consumer := consumer
	defer mln_gfx.consumer_sync_destroy(&consumer)
	if consumer.sync.kind not_in BORROWED_TEXTURES_SYNC_KINDS.consumer {
		return nil, mln_gfx.error_unsupportedf(
			"the WebGPU target waits for no %s",
			mln_gfx.sync_kind_debug_names[consumer.sync.kind],
		)
	}
	return nil, nil
}
