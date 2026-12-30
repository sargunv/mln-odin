package mln_backends_gl// lint: os-token (WebGL2 is a browser's)

import "base:runtime"
import "core:fmt"

import mln_gfx "mln:gfx"
import "mln:support"
import web "mln:sys/web"

// A ring of the host's `WebGLTexture`s, in the host's WebGL2 context, that frames are drawn
// into and given back to the host. Both sides call the one context, which orders the host's
// reads after the frame, and the next frame after the host's reads.

// A ring of the host's `WebGLTexture`s, in the context of the device that renders into them,
// all of `size` pixels with RGBA8 storage. A frame's bottom row is their first, as GL has it.
// Copy it with `borrowed_textures_clone`; free it
// with `borrowed_textures_destroy`.
Borrowed_Textures :: struct {
	textures:       [dynamic]web.Object, // Owned, and each number too.
	size:           mln_gfx.Size,
	// The host's `WebGLTexture`s that frames draw their depth and stencil into, one for each
	// of `textures`, of their size and a depth and stencil format, or none for depth of the
	// target's own.
	depth_textures: [dynamic]web.Object, // Owned, and each number too.
}

// The kinds of sync with which the host can wait for a frame and the target for the host's
// reads: command order in the shared context, or a finished frame.
BORROWED_TEXTURES_SYNC_KINDS :: mln_gfx.Sync_Plan {
	producer = {.Queue_Order, .Cpu_Complete},
	consumer = {.Queue_Order, .Cpu_Complete},
}

// The formats of the depth textures that frames draw into, which WebGL2 renders into.
BORROWED_TEXTURES_DEPTH_STENCIL_FORMATS :: mln_gfx.Depth_Stencil_Formats{.Depth24_Stencil8, .Depth32_Float_Stencil8}

// The same textures. Returns memory from `allocator`; free with `borrowed_textures_destroy`.
@(require_results)
borrowed_textures_clone :: proc(self: ^Borrowed_Textures, allocator := context.allocator) -> Borrowed_Textures {
	clone :: proc(textures: []web.Object, allocator: runtime.Allocator) -> [dynamic]web.Object {
		cloned := make([dynamic]web.Object, 0, len(textures), allocator)
		for texture in textures {
			append(&cloned, web.object_clone(texture))
		}
		return cloned
	}
	return {clone(self.textures[:], allocator), self.size, clone(self.depth_textures[:], allocator)}
}

// The textures stay the host's.
borrowed_textures_destroy :: proc(self: ^Borrowed_Textures) {
	destroy :: proc(texture: ^web.Object) {
		web.object_destroy(texture)
	}
	support.destroy_list(&self.textures, destroy)
	support.destroy_list(&self.depth_textures, destroy)
	self^ = {}
}

// Whether both have the same textures of the host's, in order, and one size.
@(require_results)
borrowed_textures_equal :: proc(a, b: ^Borrowed_Textures) -> bool {
	equal :: proc(a, b: []web.Object) -> bool {
		if len(a) != len(b) {
			return false
		}
		for texture, i in a {
			if !web.object_equal(texture, b[i]) {
				return false
			}
		}
		return true
	}
	return a.size == b.size && equal(a.textures[:], b.textures[:]) && equal(a.depth_textures[:], b.depth_textures[:])
}

// Checks the textures against their ring.
//
// Fails with `Error_Kind.Invalid_Argument` for an empty ring, for a texture that is there
// twice, and for depth textures that aren't one for each texture.
@(private)
borrowed_textures_check :: proc(self: ^Borrowed_Textures) -> mln_gfx.Error {
	has_duplicate :: proc(textures: []web.Object) -> bool {
		for texture, i in textures {
			for earlier in textures[:i] {
				if web.object_equal(earlier, texture) {
					return true
				}
			}
		}
		return false
	}
	if len(self.textures) == 0 {
		return mln_gfx.error_invalid_argument("a ring needs at least one texture")
	}
	if len(self.depth_textures) != 0 && len(self.depth_textures) != len(self.textures) {
		return mln_gfx.error_invalid_argument("a ring's depth textures must be one for each of its textures")
	}
	if has_duplicate(self.textures[:]) {
		return mln_gfx.error_invalid_argument("a ring must name distinct textures")
	}
	if has_duplicate(self.depth_textures[:]) {
		return mln_gfx.error_invalid_argument("a ring must name distinct depth textures")
	}
	return nil
}

// Frames drawn into the host's textures, each given back to the host. Make one with
// `mln_gfx.borrowed_target_make(gl_ring_type, ..)`; free it with
// `mln_gfx.borrowed_target_destroy`.
Borrowed_Target :: mln_gfx.Borrowed_Target(Gl_Ring, Borrowed_Textures, web.Object, Gl_Ring_Wait, Gl_Ring_Handed)

// A `Borrowed_Target`'s part on WebGL2. The context orders both sides, so it has no objects.
Gl_Ring :: struct {}

// A frame waits for nothing, so no value of this is ever made.
@(private)
Gl_Ring_Wait :: struct {}

// A frame hands the host nothing for the slot to keep, so no value of this is ever made.
@(private)
Gl_Ring_Handed :: struct {}

@(private = "file", rodata)
gl_ring_table := mln_gfx.Ring_Backend_VTable(Gl_Ring, Borrowed_Textures, web.Object, Gl_Ring_Wait, Gl_Ring_Handed) {
	textures = {images = proc(textures: ^Borrowed_Textures) -> []web.Object {
			return textures.textures[:]
		}, same_image = proc(a, b: ^web.Object) -> bool {
			return web.object_equal(a^, b^)
		}, size = proc(textures: ^Borrowed_Textures) -> mln_gfx.Size {
			return textures.size
		}, has_depth = proc(textures: ^Borrowed_Textures) -> bool {
			return len(textures.depth_textures) != 0
		}, destroy = borrowed_textures_destroy},
	make = gl_ring_make,
	check_replacement = gl_ring_check_replacement,
	targets = proc(
		gpu: ^mln_gfx.Gpu,
		textures: ^Borrowed_Textures,
	) -> (
		formats: mln_gfx.Target_Formats,
		err: mln_gfx.Error,
	) {
		return {color = FRAME_COLOR, depth_stencil = FRAME_DEPTH_STENCIL}, nil
	},
	import_ = gl_ring_import,
	wait_for = gl_ring_wait_for,
	prepare_submit = proc(
		ring: ^Gl_Ring,
		gpu: ^mln_gfx.Gpu,
		textures: ^Borrowed_Textures,
		slot: Maybe(int),
		wait: ^Gl_Ring_Wait,
	) -> bool {
		unbind_framebuffer(container_of(gpu, Gl_Gpu, "gpu"))
		return true
	},
	tear_down = proc(ring: ^Gl_Ring, gpu: ^mln_gfx.Gpu) {
		unbind_framebuffer(container_of(gpu, Gl_Gpu, "gpu"))
	},
}

// The `mln_gfx.Ring_Backend` of `Gl_Ring`, which `mln_gfx.borrowed_target_make` takes. Not
// written after start.
gl_ring_type := mln_gfx.Ring_Backend(Gl_Ring, Borrowed_Textures, web.Object, Gl_Ring_Wait, Gl_Ring_Handed) {
	vtable = &gl_ring_table,
}

// Leaves the default framebuffer bound, the host's canvas's, whose pixels stay.
@(private = "file")
unbind_framebuffer :: proc(gpu: ^Gl_Gpu) {
	gl_gpu_enter(gpu)
	state_bind_framebuffer(&gpu.gl_context.state, &gpu.gl_context.gl, 0)
}

// Fails with `Error_Kind.Unsupported` for a producer kind that the target can't hand over,
// and as `borrowed_textures_check` does.
@(private = "file")
gl_ring_make :: proc(
	backend: ^mln_gfx.Renderer_Backend,
	textures: ^Borrowed_Textures,
	producer: mln_gfx.Sync_Kind,
) -> (
	ring: Gl_Ring,
	err: mln_gfx.Error,
) {
	if producer not_in BORROWED_TEXTURES_SYNC_KINDS.producer {
		return {}, mln_gfx.error_unsupportedf("a WebGL target hands frames over with no %s", mln_gfx.sync_kind_debug_names[producer])
	}
	return {}, borrowed_textures_check(textures)
}

// Fails with `Error_Kind.Unsupported` for depth textures where the ring had none, or none
// where it had them, and as `borrowed_textures_check` does.
@(private = "file")
gl_ring_check_replacement :: proc(
	self: ^Gl_Ring,
	current: ^Borrowed_Textures,
	next: ^Borrowed_Textures,
) -> mln_gfx.Error {
	borrowed_textures_check(next) or_return
	if (len(next.depth_textures) == 0) != (len(current.depth_textures) == 0) {
		return mln_gfx.error_unsupported("a ring keeps its depth textures, or its lack of them")
	}
	return nil
}

@(private = "file")
gl_ring_import :: proc(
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
	desc := mln_gfx.Texture_Desc {
		label = "borrowed depth" if depth else "borrowed texture",
		size = textures.size,
		format = FRAME_DEPTH_STENCIL if depth else FRAME_COLOR,
		usage = {render_target = true},
		sample_count = 1,
	}
	return gl_gpu_import_web_texture(container_of(gpu, Gl_Gpu, "gpu"), images[slot], &desc), nil
}

// Fails with `Error_Kind.Unsupported` for a kind that isn't one of
// `BORROWED_TEXTURES_SYNC_KINDS`'s consumer kinds. Takes ownership of `consumer`.
@(private = "file")
gl_ring_wait_for :: proc(
	self: ^Gl_Ring,
	gpu: ^mln_gfx.Gpu,
	consumer: mln_gfx.Consumer_Sync,
) -> (
	wait: Maybe(Gl_Ring_Wait),
	err: mln_gfx.Error,
) {
	consumer := consumer
	defer mln_gfx.consumer_sync_destroy(&consumer)
	if consumer.sync.kind not_in BORROWED_TEXTURES_SYNC_KINDS.consumer {
		return nil, mln_gfx.error_unsupportedf(
			"the WebGL target waits for no %s",
			mln_gfx.sync_kind_debug_names[consumer.sync.kind],
		)
	}
	return nil, nil
}
