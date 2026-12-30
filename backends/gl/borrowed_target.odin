#+build !js
package mln_backends_gl

import "core:fmt"
import "core:slice"
import mln_gfx "mln:gfx"
import "mln:support"

// A ring of the host's textures, in its share group, that frames are drawn into and given
// back to the host with what the host waits for before it reads them.

// A ring of the host's `GL_TEXTURE_2D` textures, in the share group of the device that
// renders into them, all of `size` pixels with RGBA8 storage. Copy it with
// `borrowed_textures_clone`; free it with `borrowed_textures_destroy`.
Borrowed_Textures :: struct {
	textures:       [dynamic]u32, // Owned, but the textures are the host's.
	size:           mln_gfx.Size,
	// The host's `GL_TEXTURE_2D` textures that frames draw their depth and stencil into, one
	// for each of `textures`, of their size and a depth and stencil format, or none for depth
	// of the target's own.
	depth_textures: [dynamic]u32, // Owned, but the textures are the host's.
}

// The kinds of sync with which the host can wait for a frame and the target for the host's
// reads: a fence in the share group, or a finished frame.
BORROWED_TEXTURES_SYNC_KINDS :: mln_gfx.Sync_Plan {
	producer = {.Cpu_Complete, .Open_Gl_Fence},
	consumer = {.Cpu_Complete, .Open_Gl_Fence},
}

// The formats of the depth textures that frames draw into, which OpenGL ES 3.0 renders into.
BORROWED_TEXTURES_DEPTH_STENCIL_FORMATS :: mln_gfx.Depth_Stencil_Formats{.Depth24_Stencil8, .Depth32_Float_Stencil8}

// The same textures. Returns memory from `allocator`; free with `borrowed_textures_destroy`.
@(require_results)
borrowed_textures_clone :: proc(self: ^Borrowed_Textures, allocator := context.allocator) -> Borrowed_Textures {
	textures := self^
	textures.textures = slice.clone_to_dynamic(self.textures[:], allocator)
	textures.depth_textures = slice.clone_to_dynamic(self.depth_textures[:], allocator)
	return textures
}

// The textures stay the host's.
borrowed_textures_destroy :: proc(self: ^Borrowed_Textures) {
	delete(self.textures)
	delete(self.depth_textures)
	self^ = {}
}

@(require_results)
borrowed_textures_equal :: proc(a, b: ^Borrowed_Textures) -> bool {
	return(
		a.size == b.size &&
		slice.equal(a.textures[:], b.textures[:]) &&
		slice.equal(a.depth_textures[:], b.depth_textures[:]) \
	)
}

// Checks the textures against their ring.
//
// Fails with `mln_gfx.Error_Kind.Invalid_Argument` for an empty ring, a zero texture name,
// or depth textures that aren't one for each texture.
@(private)
borrowed_textures_check :: proc(self: ^Borrowed_Textures) -> mln_gfx.Error {
	if len(self.textures) == 0 {
		return mln_gfx.error_invalid_argument("a ring needs at least one texture")
	}
	if len(self.depth_textures) != 0 && len(self.depth_textures) != len(self.textures) {
		return mln_gfx.error_invalid_argument("a ring's depth textures must be one for each of its textures")
	}
	if slice.contains(self.textures[:], 0) || slice.contains(self.depth_textures[:], 0) {
		return mln_gfx.error_invalid_argument("a texture name is zero")
	}
	return nil
}

// Has the context leave the host's depth texture that a frame drew into, before a fence that
// hands it over. Mesa marks a depth texture that a framebuffer rendered into as compressed,
// for another context that samples it to decompress it first, only once the context applies a
// change of framebuffer, which it does at its next draw or clear. Without that, radeonsi
// hands the host's context the compressed data of its depth texture.
@(private)
leave_host_depth :: proc(gpu: ^Gl_Gpu) {
	gl_gpu_enter(gpu)
	gl := &gpu.gl_context.gl
	state_bind_framebuffer(&gpu.gl_context.state, gl, 0)
	// The context's own surface, whose color nothing reads.
	gl.Clear(GL_COLOR_BUFFER_BIT)
}

// Frames drawn into the host's textures, each given back to the host. Make one with
// `mln_gfx.borrowed_target_make(gl_ring_type, ..)`; free it with
// `mln_gfx.borrowed_target_destroy`.
Borrowed_Target :: mln_gfx.Borrowed_Target(Gl_Ring, Borrowed_Textures, u32, Gl_Ring_Wait, Gl_Ring_Handed)

// A `Borrowed_Target`'s part on OpenGL: the fences in the share group that its frames
// signal, and the host's fences that it waits on.
Gl_Ring :: struct {
	producer: mln_gfx.Sync_Kind,
}

// The target waits for the host's fence as it gets it, so no value of this is ever made.
@(private)
Gl_Ring_Wait :: struct {}

// The fence of a slot's last frame, or of the last release or replacement of the textures,
// which goes with the context current. A target that goes without its context leaves it to
// the share group.
@(private)
Gl_Ring_Handed :: distinct Gl_Sync

@(private = "file", rodata)
gl_ring_table := mln_gfx.Ring_Backend_VTable(Gl_Ring, Borrowed_Textures, u32, Gl_Ring_Wait, Gl_Ring_Handed) {
	textures = {images = proc(textures: ^Borrowed_Textures) -> []u32 {
			return textures.textures[:]
		}, same_image = proc(a, b: ^u32) -> bool {
			return a^ == b^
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
		if len(textures.depth_textures) != 0 {
			leave_host_depth(container_of(gpu, Gl_Gpu, "gpu"))
		}
		return true
	},
	producer_sync = gl_ring_producer_sync,
	release_handed = proc(gpu: ^mln_gfx.Gpu, fence: Gl_Ring_Handed) {
		gl_gpu_delete_sync(container_of(gpu, Gl_Gpu, "gpu"), Gl_Sync(fence))
	},
}

// The `mln_gfx.Ring_Backend` of `Gl_Ring`, which `mln_gfx.borrowed_target_make` takes. Not
// written after start.
gl_ring_type := mln_gfx.Ring_Backend(Gl_Ring, Borrowed_Textures, u32, Gl_Ring_Wait, Gl_Ring_Handed) {
	vtable = &gl_ring_table,
}

// Fails with `mln_gfx.Error_Kind.Unsupported` for a producer kind that the target can't hand
// over, and as `borrowed_textures_check` does.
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
		return {}, mln_gfx.error_unsupportedf("an OpenGL target hands frames over with no %s", mln_gfx.sync_kind_debug_names[producer])
	}
	borrowed_textures_check(textures) or_return
	return {producer = producer}, nil
}

// Fails with `mln_gfx.Error_Kind.Unsupported` for depth textures where the ring had none, or
// none where it had them, and as `borrowed_textures_check` does.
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
	names := textures.depth_textures[:] if depth else textures.textures[:]
	if slot < 0 || slot >= len(names) {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("the ring has no slot %d", slot))
	}
	desc := mln_gfx.Texture_Desc {
		label = "borrowed depth" if depth else "borrowed texture",
		size = textures.size,
		format = FRAME_DEPTH_STENCIL if depth else FRAME_COLOR,
		usage = {render_target = true},
		sample_count = 1,
	}
	return gl_gpu_import_texture(container_of(gpu, Gl_Gpu, "gpu"), names[slot], &desc), nil
}

// Has the commands that follow wait for the host's fence, in the context's share group, which
// the release hands over.
//
// Fails with `mln_gfx.Error_Kind.Invalid_Argument` for a zero fence, and with
// `mln_gfx.Error_Kind.Unsupported` for another kind than `BORROWED_TEXTURES_SYNC_KINDS`'s.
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
	#partial switch consumer.sync.kind {
	case .Cpu_Complete:
		return nil, nil
	case .Open_Gl_Fence:
		if consumer.sync.handle == 0 {
			return nil, mln_gfx.error_invalid_argument("an OpenGL fence release names no fence")
		}
		gl_gpu_wait_sync(container_of(gpu, Gl_Gpu, "gpu"), Gl_Sync(uintptr(consumer.sync.handle)))
		return nil, nil
	}
	return nil, mln_gfx.error_unsupportedf(
		"the OpenGL target waits for no %s",
		mln_gfx.sync_kind_debug_names[consumer.sync.kind],
	)
}

@(private = "file")
gl_ring_producer_sync :: proc(
	self: ^Gl_Ring,
	gpu: ^mln_gfx.Gpu,
) -> (
	sync_: mln_gfx.Producer_Sync,
	handed: Maybe(Gl_Ring_Handed),
	ok: bool,
) {
	if self.producer != .Open_Gl_Fence {
		return {}, nil, false
	}
	fence, err := gl_gpu_fence_sync(container_of(gpu, Gl_Gpu, "gpu"))
	if err != nil {
		support.log_event(
			.Error,
			LOG_TARGET_GRAPHICS_BACKEND,
			"Making a ring's fence failed",
			{"error", gpu_error_text(err)},
		)
		return {}, nil, false
	}
	return mln_gfx.Producer_Sync_Open_Gl_Fence(uintptr(fence)), Gl_Ring_Handed(fence), true
}
