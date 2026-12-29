package mln_engine

import "base:runtime"
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_gl "mln:backends/gl" // feature: gl
@(require) import mln_mtl "mln:backends/metal" // feature: metal
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
@(require) import mln_webgpu "mln:backends/webgpu" // feature: webgpu
import mln_gfx "mln:gfx"
import mln_style "mln:style"

// A render target built on the thread that renders: a device and surface
// made into the backend's objects, which belong to that thread.
//
// A target that a session draws into is an owned `^mln_gfx.Frame_Target`, whose
// `destroy` slot frees it.

// Frames given back to the host: a ring of its textures, on one backend; nil
// for none. A union over the backends, whose procs switch over it, as
// `Local_Backend`. Free it with `borrowed_destroy`.
@(private)
Borrowed :: union {
	Borrowed_Metal, // Owned.
	Borrowed_Vulkan, // Owned.
	Borrowed_D3d12, // Owned.
	Borrowed_Gl, // Owned.
	Borrowed_Web_Gpu, // Owned.
}

// Frames queued for the host: a ring of the target's own images, which it
// exports, on one backend; nil for none. Free it with `exported_destroy`.
@(private)
Exported :: union {
	Exported_Metal, // Owned.
	Exported_Vulkan, // Owned.
	Exported_D3d12, // Owned.
	Exported_Gl, // Owned.
}

when HAS_METAL {
	@(private)
	Borrowed_Metal :: mln_mtl.Borrowed_Target
	@(private)
	Exported_Metal :: mln_mtl.Exported_Target
} else {
	@(private)
	Borrowed_Metal :: struct {} // placeholder: has_metal
	@(private)
	Exported_Metal :: struct {} // placeholder: has_metal
}
when HAS_VULKAN {
	@(private)
	Borrowed_Vulkan :: mln_vulkan.Borrowed_Target
	@(private)
	Exported_Vulkan :: mln_vulkan.Exported_Target
} else {
	@(private)
	Borrowed_Vulkan :: struct {} // placeholder: has_vulkan
	@(private)
	Exported_Vulkan :: struct {} // placeholder: has_vulkan
}
when HAS_D3D12 {
	@(private)
	Borrowed_D3d12 :: mln_d3d12.Borrowed_Target
	@(private)
	Exported_D3d12 :: mln_d3d12.Exported_Target
} else {
	@(private)
	Borrowed_D3d12 :: struct {} // placeholder: has_d3d12
	@(private)
	Exported_D3d12 :: struct {} // placeholder: has_d3d12
}
when HAS_GL {
	@(private)
	Borrowed_Gl :: mln_gl.Borrowed_Target
} else {
	@(private)
	Borrowed_Gl :: struct {} // placeholder: has_gl
}
when HAS_WEBGPU {
	@(private)
	Borrowed_Web_Gpu :: mln_webgpu.Borrowed_Target
} else {
	@(private)
	Borrowed_Web_Gpu :: struct {} // placeholder: webgpu
}

when HAS_NATIVE_GL {
	@(private)
	Exported_Gl :: mln_gl.Exported_Target
} else {
	@(private)
	Exported_Gl :: struct {} // placeholder: has_native_gl
}

// What draws the ring's frames. Borrowed: valid while `self` lives and stays in
// place.
@(private = "file")
borrowed_frame_target :: proc(self: ^Borrowed) -> ^mln_gfx.Frame_Target {
	switch &target in self {
	case Borrowed_Metal:
		when HAS_METAL {
			return &target.frame_target
		}
	case Borrowed_Vulkan:
		when HAS_VULKAN {
			return &target.frame_target
		}
	case Borrowed_D3d12:
		when HAS_D3D12 {
			return &target.frame_target
		}
	case Borrowed_Gl:
		when HAS_GL {
			return &target.frame_target
		}
	case Borrowed_Web_Gpu:
		when HAS_WEBGPU {
			return &target.frame_target
		}
	}
	return nil
}

@(private = "file")
borrowed_select :: proc(self: ^Borrowed, slot: int) {
	switch &target in self {
	case Borrowed_Metal:
		when HAS_METAL {
			mln_gfx.borrowed_target_select(&target, slot)
		}
	case Borrowed_Vulkan:
		when HAS_VULKAN {
			mln_gfx.borrowed_target_select(&target, slot)
		}
	case Borrowed_D3d12:
		when HAS_D3D12 {
			mln_gfx.borrowed_target_select(&target, slot)
		}
	case Borrowed_Gl:
		when HAS_GL {
			mln_gfx.borrowed_target_select(&target, slot)
		}
	case Borrowed_Web_Gpu:
		when HAS_WEBGPU {
			mln_gfx.borrowed_target_select(&target, slot)
		}
	}
}

// Takes ownership of `consumer`.
@(private = "file")
borrowed_release :: proc(
	self: ^Borrowed,
	gpu: ^mln_gfx.Gpu,
	slot: int,
	consumer: mln_gfx.Consumer_Sync,
) -> mln_gfx.Error {
	switch &target in self {
	case Borrowed_Metal:
		when HAS_METAL {
			return mln_gfx.borrowed_target_release(&target, gpu, slot, consumer)
		}
	case Borrowed_Vulkan:
		when HAS_VULKAN {
			return mln_gfx.borrowed_target_release(&target, gpu, slot, consumer)
		}
	case Borrowed_D3d12:
		when HAS_D3D12 {
			return mln_gfx.borrowed_target_release(&target, gpu, slot, consumer)
		}
	case Borrowed_Gl:
		when HAS_GL {
			return mln_gfx.borrowed_target_release(&target, gpu, slot, consumer)
		}
	case Borrowed_Web_Gpu:
		when HAS_WEBGPU {
			return mln_gfx.borrowed_target_release(&target, gpu, slot, consumer)
		}
	}
	return nil
}

@(private = "file")
borrowed_discard :: proc(self: ^Borrowed, gpu: ^mln_gfx.Gpu, slot: int) {
	switch &target in self {
	case Borrowed_Metal:
		when HAS_METAL {
			mln_gfx.borrowed_target_discard(&target, gpu, slot)
		}
	case Borrowed_Vulkan:
		when HAS_VULKAN {
			mln_gfx.borrowed_target_discard(&target, gpu, slot)
		}
	case Borrowed_D3d12:
		when HAS_D3D12 {
			mln_gfx.borrowed_target_discard(&target, gpu, slot)
		}
	case Borrowed_Gl:
		when HAS_GL {
			mln_gfx.borrowed_target_discard(&target, gpu, slot)
		}
	case Borrowed_Web_Gpu:
		when HAS_WEBGPU {
			mln_gfx.borrowed_target_discard(&target, gpu, slot)
		}
	}
}

// Renders into `textures` from now on, and returns the sync after
// which the host may use the textures that it let go of. Takes ownership of
// `textures`, which `local_backend_ring_textures` returned.
@(private = "file")
borrowed_replace :: proc(
	self: ^Borrowed,
	gpu: ^mln_gfx.Gpu,
	textures: Ring_Kind,
) -> (
	sync_: mln_gfx.Gpu_Sync,
	err: mln_gfx.Error,
) {
	switch &target in self {
	case Borrowed_Metal:
		when HAS_METAL {
			if own, ok := textures.(Ring_Kind_Metal); ok {
				return mln_gfx.borrowed_target_replace(&target, gpu, own)
			}
		}
	case Borrowed_Vulkan:
		when HAS_VULKAN {
			if own, ok := textures.(Ring_Kind_Vulkan); ok {
				return mln_gfx.borrowed_target_replace(&target, gpu, own)
			}
		}
	case Borrowed_D3d12:
		when HAS_D3D12 {
			if own, ok := textures.(Ring_Kind_D3d12); ok {
				return mln_gfx.borrowed_target_replace(&target, gpu, own)
			}
		}
	case Borrowed_Gl:
		when HAS_GL {
			if own, ok := textures.(Ring_Kind_Gl); ok {
				return mln_gfx.borrowed_target_replace(&target, gpu, own)
			}
		}
	case Borrowed_Web_Gpu:
		when HAS_WEBGPU {
			if own, ok := textures.(Ring_Kind_Web_Gpu); ok {
				return mln_gfx.borrowed_target_replace(&target, gpu, own)
			}
		}
	}
	textures := textures
	ring_kind_destroy(&textures)
	return {}, mln_gfx.error_unsupported("the ring's textures are another backend's")
}

// Lets go of its textures, and returns the sync after which the host
// may use them. It keeps what the sync names until the next release or
// replacement, or until it goes, and draws no frame until then.
@(private = "file")
borrowed_release_textures :: proc(
	self: ^Borrowed,
	gpu: ^mln_gfx.Gpu,
) -> (
	sync_: mln_gfx.Gpu_Sync,
	err: mln_gfx.Error,
) {
	switch &target in self {
	case Borrowed_Metal:
		when HAS_METAL {
			return mln_gfx.borrowed_target_release_textures(&target, gpu)
		}
	case Borrowed_Vulkan:
		when HAS_VULKAN {
			return mln_gfx.borrowed_target_release_textures(&target, gpu)
		}
	case Borrowed_D3d12:
		when HAS_D3D12 {
			return mln_gfx.borrowed_target_release_textures(&target, gpu)
		}
	case Borrowed_Gl:
		when HAS_GL {
			return mln_gfx.borrowed_target_release_textures(&target, gpu)
		}
	case Borrowed_Web_Gpu:
		when HAS_WEBGPU {
			return mln_gfx.borrowed_target_release_textures(&target, gpu)
		}
	}
	return
}

// Leaves nil.
@(private = "file")
borrowed_destroy :: proc(self: ^Borrowed) {
	switch &target in self {
	case Borrowed_Metal:
		when HAS_METAL {
			mln_gfx.borrowed_target_destroy(&target)
		}
	case Borrowed_Vulkan:
		when HAS_VULKAN {
			mln_gfx.borrowed_target_destroy(&target)
		}
	case Borrowed_D3d12:
		when HAS_D3D12 {
			mln_gfx.borrowed_target_destroy(&target)
		}
	case Borrowed_Gl:
		when HAS_GL {
			mln_gfx.borrowed_target_destroy(&target)
		}
	case Borrowed_Web_Gpu:
		when HAS_WEBGPU {
			mln_gfx.borrowed_target_destroy(&target)
		}
	}
	self^ = nil
}

// What draws the ring's frames. Borrowed: valid while `self` lives and stays in
// place.
@(private = "file")
exported_frame_target :: proc(self: ^Exported) -> ^mln_gfx.Frame_Target {
	switch &target in self {
	case Exported_Metal:
		when HAS_METAL {
			return &target.frame_target
		}
	case Exported_Vulkan:
		when HAS_VULKAN {
			return &target.frame_target
		}
	case Exported_D3d12:
		when HAS_D3D12 {
			return &target.frame_target
		}
	case Exported_Gl:
		when HAS_NATIVE_GL {
			return &target.frame_target
		}
	}
	return nil
}

@(private = "file")
exported_select :: proc(self: ^Exported, slot: int) {
	switch &target in self {
	case Exported_Metal:
		when HAS_METAL {
			mln_gfx.exported_target_select(&target, slot)
		}
	case Exported_Vulkan:
		when HAS_VULKAN {
			mln_gfx.exported_target_select(&target, slot)
		}
	case Exported_D3d12:
		when HAS_D3D12 {
			mln_gfx.exported_target_select(&target, slot)
		}
	case Exported_Gl:
		when HAS_NATIVE_GL {
			mln_gfx.exported_target_select(&target, slot)
		}
	}
}

// Takes ownership of `consumer`.
@(private = "file")
exported_release :: proc(
	self: ^Exported,
	gpu: ^mln_gfx.Gpu,
	slot: int,
	consumer: mln_gfx.Consumer_Sync,
) -> mln_gfx.Error {
	switch &target in self {
	case Exported_Metal:
		when HAS_METAL {
			return mln_gfx.exported_target_release(&target, gpu, slot, consumer)
		}
	case Exported_Vulkan:
		when HAS_VULKAN {
			return mln_gfx.exported_target_release(&target, gpu, slot, consumer)
		}
	case Exported_D3d12:
		when HAS_D3D12 {
			return mln_gfx.exported_target_release(&target, gpu, slot, consumer)
		}
	case Exported_Gl:
		when HAS_NATIVE_GL {
			return mln_gfx.exported_target_release(&target, gpu, slot, consumer)
		}
	}
	return nil
}

@(private = "file")
exported_discard :: proc(self: ^Exported, gpu: ^mln_gfx.Gpu, slot: int) {
	switch &target in self {
	case Exported_Metal:
		when HAS_METAL {
			mln_gfx.exported_target_discard(&target, gpu, slot)
		}
	case Exported_Vulkan:
		when HAS_VULKAN {
			mln_gfx.exported_target_discard(&target, gpu, slot)
		}
	case Exported_D3d12:
		when HAS_D3D12 {
			mln_gfx.exported_target_discard(&target, gpu, slot)
		}
	case Exported_Gl:
		when HAS_NATIVE_GL {
			mln_gfx.exported_target_discard(&target, gpu, slot)
		}
	}
}

@(private = "file")
exported_resize :: proc(
	self: ^Exported,
	backend: ^mln_gfx.Renderer_Backend,
	size: mln_gfx.Size,
	held: []int,
) -> (
	renewed: bool,
	err: mln_gfx.Error,
) {
	switch &target in self {
	case Exported_Metal:
		when HAS_METAL {
			return mln_gfx.exported_target_resize(&target, backend, size, held)
		}
	case Exported_Vulkan:
		when HAS_VULKAN {
			return mln_gfx.exported_target_resize(&target, backend, size, held)
		}
	case Exported_D3d12:
		when HAS_D3D12 {
			return mln_gfx.exported_target_resize(&target, backend, size, held)
		}
	case Exported_Gl:
		when HAS_NATIVE_GL {
			return mln_gfx.exported_target_resize(&target, backend, size, held)
		}
	}
	return
}

@(private = "file")
exported_renew :: proc(self: ^Exported, backend: ^mln_gfx.Renderer_Backend, size: mln_gfx.Size) -> mln_gfx.Error {
	switch &target in self {
	case Exported_Metal:
		when HAS_METAL {
			return mln_gfx.exported_target_renew(&target, backend, size, nil)
		}
	case Exported_Vulkan:
		when HAS_VULKAN {
			return mln_gfx.exported_target_renew(&target, backend, size, nil)
		}
	case Exported_D3d12:
		when HAS_D3D12 {
			return mln_gfx.exported_target_renew(&target, backend, size, nil)
		}
	case Exported_Gl:
		when HAS_NATIVE_GL {
			return mln_gfx.exported_target_renew(&target, backend, size, nil)
		}
	}
	return nil
}

@(private = "file")
exported_release_images :: proc(self: ^Exported, gpu: ^mln_gfx.Gpu) {
	switch &target in self {
	case Exported_Metal:
		when HAS_METAL {
			mln_gfx.exported_target_release_images(&target, gpu)
		}
	case Exported_Vulkan:
		when HAS_VULKAN {
			mln_gfx.exported_target_release_images(&target, gpu)
		}
	case Exported_D3d12:
		when HAS_D3D12 {
			mln_gfx.exported_target_release_images(&target, gpu)
		}
	case Exported_Gl:
		when HAS_NATIVE_GL {
			mln_gfx.exported_target_release_images(&target, gpu)
		}
	}
}

@(private = "file")
exported_size :: proc(self: ^Exported) -> (size: mln_gfx.Size, ok: bool) {
	switch &target in self {
	case Exported_Metal:
		when HAS_METAL {
			return mln_gfx.exported_target_size(&target)
		}
	case Exported_Vulkan:
		when HAS_VULKAN {
			return mln_gfx.exported_target_size(&target)
		}
	case Exported_D3d12:
		when HAS_D3D12 {
			return mln_gfx.exported_target_size(&target)
		}
	case Exported_Gl:
		when HAS_NATIVE_GL {
			return mln_gfx.exported_target_size(&target)
		}
	}
	return {}, false
}

// Returns memory from `allocator`; free with `mln_gfx.exported_frame_destroy`.
@(private = "file")
exported_image :: proc(
	self: ^Exported,
	slot: int,
	allocator: runtime.Allocator,
) -> (
	frame: mln_gfx.Exported_Frame,
	ok: bool,
) {
	switch &target in self {
	case Exported_Metal:
		when HAS_METAL {
			return mln_gfx.exported_target_image(&target, slot, allocator)
		}
	case Exported_Vulkan:
		when HAS_VULKAN {
			return mln_gfx.exported_target_image(&target, slot, allocator)
		}
	case Exported_D3d12:
		when HAS_D3D12 {
			return mln_gfx.exported_target_image(&target, slot, allocator)
		}
	case Exported_Gl:
		when HAS_NATIVE_GL {
			return mln_gfx.exported_target_image(&target, slot, allocator)
		}
	}
	return {}, false
}

// Leaves nil.
@(private = "file")
exported_destroy :: proc(self: ^Exported) {
	switch &target in self {
	case Exported_Metal:
		when HAS_METAL {
			mln_gfx.exported_target_destroy(&target)
		}
	case Exported_Vulkan:
		when HAS_VULKAN {
			mln_gfx.exported_target_destroy(&target)
		}
	case Exported_D3d12:
		when HAS_D3D12 {
			mln_gfx.exported_target_destroy(&target)
		}
	case Exported_Gl:
		when HAS_NATIVE_GL {
			mln_gfx.exported_target_destroy(&target)
		}
	}
	self^ = nil
}

// What a `Gfx` draws into, which it makes on its backend. Free one that
// reaches no backend with `frames_init_destroy`.
@(private)
Frames_Init :: union #no_nil {
	// An offscreen target's: the size of the frames.
	mln_gfx.Size,
	Frames_Init_Borrowed,
	Frames_Init_Exported,
	Frames_Init_Surface,
}

@(private)
Frames_Init_Borrowed :: struct {
	ring:     Borrowed_Ring, // Owned.
	producer: mln_gfx.Sync_Kind,
}

@(private)
Frames_Init_Exported :: struct {
	device:   ^Target_Device, // Borrowed: valid until the frames are made.
	ring:     ^mln_gfx.Exported_Ring, // Borrowed: valid until the frames are made.
	kind:     mln_gfx.Export_Kind,
	size:     mln_gfx.Size,
	producer: mln_gfx.Sync_Kind,
}

@(private)
Frames_Init_Surface :: struct {
	surface: Device_Surface, // Owned.
	overlay: Maybe(Surface_Overlay), // Owned.
	size:    mln_gfx.Size,
}

@(private)
frames_init_destroy :: proc(self: ^Frames_Init) {
	switch &init in self {
	case mln_gfx.Size, Frames_Init_Exported:
	case Frames_Init_Borrowed:
		borrowed_ring_destroy(&init.ring)
	case Frames_Init_Surface:
		device_surface_destroy(&init.surface)
		maybe_overlay_destroy(&init.overlay)
	}
	self^ = {}
}

@(private = "file")
no_ring :: proc() -> mln_style.Error {
	return mln_style.error_unsupported("the session's backend renders into no ring of this kind")
}

@(private)
no_surface :: proc() -> mln_style.Error {
	return mln_style.error_unsupported("the session's backend presents to no surface of this kind")
}

// A backend of the build, and the targets that the session makes on it.
// A kind of target that a backend has none of fails with `.Unsupported`.
//
// The `local_backend_<name>` procs switch over it, and their cases call
// target_backends_<backend>.odin. A placeholder makes no target. The value must
// not move while its `Gpu` is lent or a target on it is in use: `Gfx` keeps it
// in its box.
@(private)
Local_Backend :: union #no_nil {
	Local_Backend_Web_Gpu, // Owned.
	Local_Backend_Metal, // Owned.
	Local_Backend_Vulkan, // Owned.
	Local_Backend_D3d12, // Owned.
	Local_Backend_Gl, // Owned.
}

when HAS_WEBGPU {
	@(private)
	Local_Backend_Web_Gpu :: mln_webgpu.Renderer_Backend
} else {
	@(private)
	Local_Backend_Web_Gpu :: struct {} // placeholder: webgpu
}
when HAS_METAL {
	@(private)
	Local_Backend_Metal :: mln_mtl.Renderer_Backend
} else {
	@(private)
	Local_Backend_Metal :: struct {} // placeholder: has_metal
}
when HAS_VULKAN {
	@(private)
	Local_Backend_Vulkan :: mln_vulkan.Renderer_Backend
} else {
	@(private)
	Local_Backend_Vulkan :: struct {} // placeholder: has_vulkan
}
when HAS_D3D12 {
	@(private)
	Local_Backend_D3d12 :: mln_d3d12.Renderer_Backend
} else {
	@(private)
	Local_Backend_D3d12 :: struct {} // placeholder: has_d3d12
}
when HAS_GL {
	@(private)
	Local_Backend_Gl :: mln_gl.Renderer_Backend
} else {
	@(private)
	Local_Backend_Gl :: struct {} // placeholder: has_gl
}

@(private)
local_backend_destroy :: proc(self: ^Local_Backend) {
	#partial switch &backend in self {
	case Local_Backend_Metal:
		when HAS_METAL {
			mln_mtl.renderer_backend_destroy(&backend)
		}
	case Local_Backend_Vulkan:
		when HAS_VULKAN {
			mln_vulkan.renderer_backend_destroy(&backend)
		}
	case Local_Backend_Web_Gpu:
		when HAS_WEBGPU {
			mln_webgpu.renderer_backend_destroy(&backend)
		}
	case Local_Backend_D3d12:
		when HAS_D3D12 {
			mln_d3d12.renderer_backend_destroy(&backend)
		}
	case Local_Backend_Gl:
		when HAS_GL {
			mln_gl.renderer_backend_destroy(&backend)
		}
	}
	self^ = {}
}

// The backend's interface, which lends its `Gpu`
// (`mln_gfx.renderer_backend_gpu`); nil for a placeholder. Borrowed: valid
// while `self` lives and stays in place.
@(private)
local_backend_renderer_backend :: proc(self: ^Local_Backend) -> ^mln_gfx.Renderer_Backend {
	#partial switch &backend in self {
	case Local_Backend_Metal:
		when HAS_METAL {
			return &backend.renderer_backend
		}
	case Local_Backend_Vulkan:
		when HAS_VULKAN {
			return &backend.renderer_backend
		}
	case Local_Backend_Web_Gpu:
		when HAS_WEBGPU {
			return &backend.renderer_backend
		}
	case Local_Backend_D3d12:
		when HAS_D3D12 {
			return &backend.renderer_backend
		}
	case Local_Backend_Gl:
		when HAS_GL {
			return &backend.renderer_backend
		}
	}
	return nil
}

// The backend's textures of `ring`; `ok` is false for another backend's. Takes
// ownership of `ring`. Free the textures with `ring_kind_destroy`.
//
// Of `self`, only the variant counts.
@(private)
local_backend_ring_textures :: proc(self: ^Local_Backend, ring: Ring_Kind) -> (textures: Ring_Kind, ok: bool) {
	#partial switch _ in self {
	case Local_Backend_Metal:
		when HAS_METAL {
			metal := renderer_backend_ring_textures(ring) or_return
			return metal, true
		}
	case Local_Backend_Vulkan:
		when HAS_VULKAN {
			if vulkan, own := ring.(Ring_Kind_Vulkan); own {
				return vulkan, true
			}
		}
	case Local_Backend_D3d12:
		when HAS_D3D12 {
			if d3d12, own := ring.(Ring_Kind_D3d12); own {
				return d3d12, true
			}
		}
	case Local_Backend_Gl:
		when HAS_GL {
			if gl, own := ring.(Ring_Kind_Gl); own {
				return gl, true
			}
		}
	case Local_Backend_Web_Gpu:
		when HAS_WEBGPU {
			if webgpu, own := ring.(Ring_Kind_Web_Gpu); own {
				return webgpu, true
			}
		}
	}
	ring := ring
	ring_kind_destroy(&ring)
	return
}

// The backend, by its type.
@(private)
local_backend_by_type :: proc(self: ^Local_Backend) -> Backend_Ref {
	switch &backend in self {
	case Local_Backend_Web_Gpu:
		when HAS_WEBGPU {
			return Backend_Ref_Web_Gpu(&backend)
		}
	case Local_Backend_Metal:
		when HAS_METAL {
			return renderer_backend_by_type(&backend)
		}
	case Local_Backend_Vulkan:
		when HAS_VULKAN {
			return Backend_Ref_Vulkan(&backend)
		}
	case Local_Backend_D3d12:
		when HAS_D3D12 {
			return Backend_Ref_D3d12(&backend)
		}
	case Local_Backend_Gl:
		when HAS_GL {
			return Backend_Ref_Gl(&backend)
		}
	}
	return {}
}

// A target on the backend that renders into the ring of `textures`,
// handing frames over with sync of the kind `producer`. Takes ownership of
// `textures`, which `local_backend_ring_textures` returned.
//
// The target's memory comes from `allocator`; free it with `borrowed_destroy`.
@(private)
local_backend_borrowed :: proc(
	self: ^Local_Backend,
	textures: Ring_Kind,
	producer: mln_gfx.Sync_Kind,
	allocator: runtime.Allocator,
) -> (
	target: Borrowed,
	err: mln_style.Error,
) {
	textures := textures
	#partial switch &backend in self {
	case Local_Backend_Metal:
		when HAS_METAL {
			if own, ok := textures.(Ring_Kind_Metal); ok {
				return renderer_backend_borrowed(&backend, own, producer, allocator)
			}
		}
	case Local_Backend_Vulkan:
		when HAS_VULKAN {
			if own, ok := textures.(Ring_Kind_Vulkan); ok {
				return vulkan_backend_borrowed(&backend, own, producer, allocator)
			}
		}
	case Local_Backend_D3d12:
		when HAS_D3D12 {
			if own, ok := textures.(Ring_Kind_D3d12); ok {
				return d3d12_backend_borrowed(&backend, own, producer, allocator)
			}
		}
	case Local_Backend_Gl:
		when HAS_GL {
			if own, ok := textures.(Ring_Kind_Gl); ok {
				return gl_backend_borrowed(&backend, own, producer, allocator)
			}
		}
	case Local_Backend_Web_Gpu:
		when HAS_WEBGPU {
			if own, ok := textures.(Ring_Kind_Web_Gpu); ok {
				return webgpu_backend_borrowed(&backend, own, producer, allocator)
			}
		}
	}
	ring_kind_destroy(&textures)
	return nil, no_ring()
}

// A target on the backend that renders into a ring of `ring.depth`
// images of `size` pixels, which it exports as `kind`, and hands frames
// over with sync of the kind `producer`.
//
// The target's memory comes from `allocator`; free it with `exported_destroy`.
@(private)
local_backend_exported :: proc(
	self: ^Local_Backend,
	device: ^Target_Device,
	ring: ^mln_gfx.Exported_Ring,
	kind: mln_gfx.Export_Kind,
	size: mln_gfx.Size,
	producer: mln_gfx.Sync_Kind,
	allocator: runtime.Allocator,
) -> (
	target: Exported,
	err: mln_style.Error,
) {
	#partial switch &backend in self {
	case Local_Backend_Metal:
		when HAS_METAL {
			return renderer_backend_exported(&backend, device, ring, kind, size, producer, allocator)
		}
	case Local_Backend_Vulkan:
		when HAS_VULKAN {
			return vulkan_backend_exported(&backend, ring, kind, size, producer, allocator)
		}
	case Local_Backend_D3d12:
		when HAS_D3D12 {
			return d3d12_backend_exported(&backend, ring, kind, size, producer, allocator)
		}
	case Local_Backend_Gl:
		when HAS_NATIVE_GL {
			return gl_backend_exported(&backend, ring, kind, size, producer, allocator)
		}
	}
	return nil, mln_style.error_unsupported("the session's backend exports no ring")
}

// A target on the backend that presents to `surface`, at `size`
// pixels, with `overlay` drawn over its frames. Fails with
// `.Unsupported` when only a backend of the target's own can present to
// it: see `surface_backend`. Takes ownership of `surface` and `overlay`.
//
// Returns memory from `allocator`; free with the target's `destroy` slot.
@(private)
local_backend_surface :: proc(
	self: ^Local_Backend,
	surface: Device_Surface,
	overlay: Maybe(Surface_Overlay),
	size: mln_gfx.Size,
	allocator: runtime.Allocator,
) -> (
	target: ^mln_gfx.Frame_Target,
	err: mln_style.Error,
) {
	#partial switch &backend in self {
	case Local_Backend_Metal:
		when HAS_METAL {
			return renderer_backend_surface(&backend, surface, overlay, size, allocator)
		}
	case Local_Backend_Vulkan:
		when HAS_VULKAN {
			return vulkan_backend_surface(&backend, surface, overlay, size, allocator)
		}
	case Local_Backend_D3d12:
		when HAS_D3D12 {
			return d3d12_backend_surface(&backend, surface, overlay, size, allocator)
		}
	case Local_Backend_Web_Gpu:
		when HAS_WEBGPU {
			return webgpu_backend_surface(&backend, surface, overlay, size, allocator)
		}
	}
	surface := surface
	overlay := overlay
	device_surface_destroy(&surface)
	maybe_overlay_destroy(&overlay)
	return nil, no_surface()
}

// What a session draws into.
@(private)
Frames_Kind :: union #no_nil {
	Frames_Kind_Offscreen,
	Frames_Kind_Presenting,
	Frames_Kind_Borrowed,
	Frames_Kind_Exported,
}

@(private)
Frames_Kind_Offscreen :: struct {}

@(private)
Frames_Kind_Presenting :: struct {
	released: bool,
}

@(private)
Frames_Kind_Borrowed :: struct {
	released: bool,
}

@(private)
Frames_Kind_Exported :: struct {}

// A backend's GPU objects, which the session owns by value: the backend,
// the target it draws into, and the renderer that draws, once there is
// one. Each call that reaches the backend's `Gpu` lends it, for its scope,
// to the renderer and the target. Dropping it tears the renderer and the
// target down on the `Gpu`, and drops the target before the backend.
//
// It lives in the box that `gfx` makes, where the backend stays in place.
// Free it with `gfx_destroy`.
@(private)
Gfx :: struct {
	// `gfx_draw`, but in a test that stands in for the renderer.
	render:    proc(
		self: ^Gfx,
		update: ^Update_Parameters,
	) -> (
		handoff: mln_gfx.Handoff,
		err: mln_style.Error,
		drawn: bool,
	),
	// `gfx_destroy` drops these in order: the target's native
	// objects, such as a swap chain, go while the backend's device and `Gpu`
	// live.
	frames:    Frames, // Owned.
	renderer:  Maybe(Renderer), // Owned.
	backend:   Local_Backend, // Owned.
	allocator: runtime.Allocator, // the box's, and the targets'
}

// What a `Gfx` draws into.
@(private = "file")
Frames :: union #no_nil {
	// Read back by `gfx_read_image`.
	mln_gfx.Offscreen_Target,
	// nil once the surface is released.
	Frames_Presenting,
	// `released` once the target let go of the ring's textures, which it
	// keeps without them until it gets new ones.
	Frames_Borrowed,
	Exported, // Owned.
}

@(private = "file")
Frames_Presenting :: distinct ^mln_gfx.Frame_Target // Owned.

@(private = "file")
Frames_Borrowed :: struct {
	target:   Borrowed, // Owned.
	released: bool,
	producer: mln_gfx.Sync_Kind,
}

// Frees the target, whose textures of a `Gpu` stay with the `Gpu` unless it was
// torn down.
@(private = "file")
frames_destroy :: proc(self: ^Frames) {
	switch &frames in self {
	case mln_gfx.Offscreen_Target:
	// It owns no memory.
	case Frames_Presenting:
		if target := (^mln_gfx.Frame_Target)(frames); target != nil {
			target.vtable.destroy(target)
		}
	case Frames_Borrowed:
		borrowed_destroy(&frames.target)
	case Exported:
		exported_destroy(&frames)
	}
	self^ = {}
}

// The target to draw into, or nil while there is no surface or ring. Borrowed:
// valid until the frames change.
@(private = "file")
frames_target :: proc(self: ^Frames) -> ^mln_gfx.Frame_Target {
	switch &frames in self {
	case mln_gfx.Offscreen_Target:
		return &frames.frame_target
	case Frames_Presenting:
		return (^mln_gfx.Frame_Target)(frames)
	case Frames_Borrowed:
		if frames.released {
			return nil
		}
		return borrowed_frame_target(&frames.target)
	case Exported:
		return exported_frame_target(&frames)
	}
	return nil
}

// The ring that the frames draw into. Borrowed: valid until the frames change.
@(private = "file")
frames_ring :: proc(self: ^Frames) -> (ring: ^Borrowed, err: mln_style.Error) {
	borrowed, ok := &self.(Frames_Borrowed)
	if !ok {
		return nil, mln_style.error_unsupported("the target has no ring")
	}
	if borrowed.released {
		return nil, mln_style.error_invalid_state("the ring was released")
	}
	return &borrowed.target, nil
}

// `backend`, and what `init` says it draws into, made on it. Takes ownership of
// both.
//
// Returns memory from `allocator`; free with `gfx_destroy`.
@(private)
gfx :: proc(
	backend: Local_Backend,
	init: Frames_Init,
	allocator: runtime.Allocator,
) -> (
	made: ^Gfx,
	err: mln_style.Error,
) {
	// The backend goes into its box first: its `Gpu`, which the target is made
	// on, stays in place from then on.
	self := new_clone(Gfx{render = gfx_draw, backend = backend, allocator = allocator}, allocator)
	switch what in init {
	case mln_gfx.Size:
		self.frames = mln_gfx.offscreen_target_make(what)
	case Frames_Init_Borrowed:
		textures, own := local_backend_ring_textures(&self.backend, what.ring.kind)
		if !own {
			err = no_ring()
			break
		}
		target: Borrowed
		target, err = local_backend_borrowed(&self.backend, textures, what.producer, allocator)
		if err == nil {
			self.frames = Frames_Borrowed {
				target   = target,
				producer = what.producer,
			}
		}
	case Frames_Init_Exported:
		target: Exported
		target, err = local_backend_exported(
			&self.backend,
			what.device,
			what.ring,
			what.kind,
			what.size,
			what.producer,
			allocator,
		)
		if err == nil {
			self.frames = target
		}
	case Frames_Init_Surface:
		target: ^mln_gfx.Frame_Target
		target, err = local_backend_surface(&self.backend, what.surface, what.overlay, what.size, allocator)
		if err == nil {
			self.frames = Frames_Presenting(target)
		}
	}
	if err != nil {
		local_backend_destroy(&self.backend)
		free(self, allocator)
		return nil, err
	}
	return self, nil
}

// `backend`, and the target that was made with it, which presents. Takes
// ownership of both. Returns memory from `allocator`; free with `gfx_destroy`.
@(private, require_results)
presenting :: proc(backend: Local_Backend, target: ^mln_gfx.Frame_Target, allocator: runtime.Allocator) -> ^Gfx {
	self := new_clone(Gfx{render = gfx_draw, backend = backend, allocator = allocator}, allocator)
	self.frames = Frames_Presenting(target)
	return self
}

// A backend's target `F`, held by value with its interface in the field
// `frame_target`, in a box whose vtable has a `destroy` slot.
@(private = "file")
Frame_Target_Box :: struct($F: typeid) {
	frame_target:   mln_gfx.Frame_Target,
	target:         F, // Owned.
	destroy_target: proc(target: ^F),
	allocator:      runtime.Allocator, // the box's
}

// Boxes `target`. Takes ownership of `target`, which `destroy_target` destroys.
// Returns memory from `allocator`; free with the target's `destroy` slot.
@(private, require_results)
frame_target_create :: proc(
	target: $F,
	destroy_target: proc(target: ^F),
	allocator := context.allocator,
) -> ^mln_gfx.Frame_Target {
	self := new_clone(
		Frame_Target_Box(F) {
			frame_target = {vtable = frame_target_box_vtable(F)},
			target = target,
			destroy_target = destroy_target,
			allocator = allocator,
		},
		allocator,
	)
	return &self.frame_target
}

// The vtable of a `Frame_Target_Box`, whose slots forward to the target's own.
@(private = "file")
frame_target_box_vtable :: proc($F: typeid) -> ^mln_gfx.Frame_Target_VTable {
	Self :: Frame_Target_Box(F)
	begin_frame :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu) -> (image: mln_gfx.Frame_Image, ok: bool) {
		return mln_gfx.frame_target_begin_frame(&container_of(target, Self, "frame_target").target.frame_target, gpu)
	}
	end_frame :: proc(
		target: ^mln_gfx.Frame_Target,
		gpu: ^mln_gfx.Gpu,
	) -> (
		handoff: mln_gfx.Handoff,
		err: mln_gfx.Error,
	) {
		return mln_gfx.frame_target_end_frame(&container_of(target, Self, "frame_target").target.frame_target, gpu)
	}
	resize :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu, size: mln_gfx.Size) {
		mln_gfx.frame_target_resize(&container_of(target, Self, "frame_target").target.frame_target, gpu, size)
	}
	tear_down :: proc(target: ^mln_gfx.Frame_Target, gpu: ^mln_gfx.Gpu) {
		mln_gfx.frame_target_tear_down(&container_of(target, Self, "frame_target").target.frame_target, gpu)
	}
	destroy :: proc(target: ^mln_gfx.Frame_Target) {
		self := container_of(target, Self, "frame_target")
		if self.destroy_target != nil {
			self.destroy_target(&self.target)
		}
		free(self, self.allocator)
	}
	@(static, rodata)
	vtable := mln_gfx.Frame_Target_VTable {
		begin_frame = begin_frame,
		end_frame   = end_frame,
		resize      = resize,
		tear_down   = tear_down,
		destroy     = destroy,
	}
	return &vtable
}

@(private)
gfx_frames :: proc(self: ^Gfx) -> Frames_Kind {
	switch frames in self.frames {
	case mln_gfx.Offscreen_Target:
		return Frames_Kind_Offscreen{}
	case Frames_Presenting:
		return Frames_Kind_Presenting{released = frames == nil}
	case Frames_Borrowed:
		return Frames_Kind_Borrowed{released = frames.released}
	case Exported:
		return Frames_Kind_Exported{}
	}
	return {}
}

// The installed renderer, or nil. Borrowed: valid until it is torn down.
@(private)
gfx_renderer :: proc(self: ^Gfx) -> ^Renderer {
	renderer, _ := &self.renderer.?
	return renderer
}

// Takes ownership of the renderer that `make_` returns. Borrowed: valid until
// the renderer is torn down.
@(private)
gfx_renderer_or :: proc(self: ^Gfx, make_: proc(gpu: ^mln_gfx.Gpu, data: $D) -> Renderer, data: D) -> ^Renderer {
	if self.renderer == nil {
		self.renderer = make_(gfx_gpu(self), data)
	}
	return gfx_renderer(self)
}

// Lends the backend's `Gpu` until the end of the caller's scope, as
// `mln_gfx.renderer_backend_gpu` does. Borrowed: valid until then.
@(deferred_in_out = gfx_gpu_end)
@(private, require_results)
gfx_gpu :: proc(self: ^Gfx) -> ^mln_gfx.Gpu {
	backend := local_backend_renderer_backend(&self.backend)
	return backend.vtable.gpu(backend)
}

@(private)
gfx_gpu_end :: proc(self: ^Gfx, gpu: ^mln_gfx.Gpu) {
	mln_gfx.renderer_backend_gpu_end(local_backend_renderer_backend(&self.backend), gpu)
}

@(private)
gfx_tear_down_renderer :: proc(self: ^Gfx) -> Maybe(mln_gfx.Rendering_Stats) {
	renderer, ok := self.renderer.?
	if !ok {
		return nil
	}
	self.renderer = nil
	return renderer_tear_down(renderer, gfx_gpu(self))
}

// Draws `update`'s frame. `drawn` is false when there is no renderer, nothing to
// draw into or nothing new to draw. The caller frees `handoff` with
// `mln_gfx.handoff_destroy`.
@(private = "file")
gfx_draw :: proc(
	self: ^Gfx,
	update: ^Update_Parameters,
) -> (
	handoff: mln_gfx.Handoff,
	err: mln_style.Error,
	drawn: bool,
) {
	renderer := gfx_renderer(self)
	if renderer == nil {
		return {}, nil, false
	}
	target := frames_target(&self.frames)
	if target == nil {
		return {}, nil, false
	}
	gpu := mln_gfx.renderer_backend_gpu(local_backend_renderer_backend(&self.backend))
	frame, updated := renderer_update(renderer, gpu, update)
	if !updated {
		return {}, nil, false
	}
	image, begun := mln_gfx.frame_target_begin_frame(target, gpu)
	if !begun {
		updated_frame_destroy(&frame)
		return {}, nil, false
	}
	encoded := renderer_render(renderer, gpu, &image, frame)
	ended, ended_err := mln_gfx.frame_target_end_frame(target, gpu)
	// `renderer_finish_frame` borrows `ended`, which goes to the caller.
	renderer_finish_frame(renderer, gpu, encoded, ended, ended_err)
	return ended, gfx_error(ended_err), true
}

@(private)
gfx_ready_for_frame :: proc(self: ^Gfx) -> bool {
	_, ok := gfx_begin_frame(self)
	return ok
}

@(private)
gfx_begin_frame :: proc(self: ^Gfx) -> (image: mln_gfx.Frame_Image, ok: bool) {
	target := frames_target(&self.frames)
	if target == nil {
		return {}, false
	}
	return mln_gfx.frame_target_begin_frame(target, gfx_gpu(self))
}

@(private)
gfx_select_slot :: proc(self: ^Gfx, slot: int) -> mln_style.Error {
	if target, ok := &self.frames.(Exported); ok {
		exported_select(target, slot)
		return nil
	}
	ring := frames_ring(&self.frames) or_return
	borrowed_select(ring, slot)
	return nil
}

// Takes ownership of `consumer`.
@(private)
gfx_release_slot :: proc(self: ^Gfx, slot: int, consumer: mln_gfx.Consumer_Sync) -> mln_style.Error {
	gpu := gfx_gpu(self)
	if target, ok := &self.frames.(Exported); ok {
		return gfx_error(exported_release(target, gpu, slot, consumer))
	}
	ring, err := frames_ring(&self.frames)
	if err != nil {
		consumer := consumer
		mln_gfx.consumer_sync_destroy(&consumer)
		return err
	}
	return gfx_error(borrowed_release(ring, gpu, slot, consumer))
}

@(private)
gfx_discard_slot :: proc(self: ^Gfx, slot: int) -> mln_style.Error {
	gpu := gfx_gpu(self)
	if target, ok := &self.frames.(Exported); ok {
		exported_discard(target, gpu, slot)
		return nil
	}
	ring := frames_ring(&self.frames) or_return
	borrowed_discard(ring, gpu, slot)
	return nil
}

@(private)
gfx_exported_size :: proc(self: ^Gfx) -> (size: mln_gfx.Size, ok: bool) {
	target := (&self.frames.(Exported)) or_return
	return exported_size(target)
}

@(private)
gfx_resize_exported :: proc(self: ^Gfx, size: mln_gfx.Size, held: []int) -> (renewed: bool, err: mln_style.Error) {
	target, ok := &self.frames.(Exported)
	if !ok {
		return false, mln_style.error_unsupported("the target exports no ring")
	}
	resized, resize_err := exported_resize(target, local_backend_renderer_backend(&self.backend), size, held)
	return resized, gfx_error(resize_err)
}

@(private)
gfx_restore_exported :: proc(self: ^Gfx, size: mln_gfx.Size) -> mln_style.Error {
	target, ok := &self.frames.(Exported)
	if !ok {
		return mln_style.error_unsupported("the target exports no ring")
	}
	return gfx_error(exported_renew(target, local_backend_renderer_backend(&self.backend), size))
}

// Returns memory from `allocator`; free with `mln_gfx.exported_frame_destroy`.
@(private)
gfx_exported_image :: proc(
	self: ^Gfx,
	slot: int,
	allocator: runtime.Allocator,
) -> (
	frame: mln_gfx.Exported_Frame,
	ok: bool,
) {
	target := (&self.frames.(Exported)) or_return
	return exported_image(target, slot, allocator)
}

// Takes ownership of `ring`.
@(private)
gfx_set_ring :: proc(self: ^Gfx, ring: Borrowed_Ring) -> (sync_: mln_gfx.Gpu_Sync, err: mln_style.Error) {
	borrowed, ok := &self.frames.(Frames_Borrowed)
	if !ok {
		ring := ring
		borrowed_ring_destroy(&ring)
		return {}, mln_style.error_unsupported("the target has no ring")
	}
	textures, own := local_backend_ring_textures(&self.backend, ring.kind)
	if !own {
		return {}, no_ring()
	}
	if !borrowed.released {
		replaced, replace_err := borrowed_replace(&borrowed.target, gfx_gpu(self), textures)
		return replaced, gfx_error(replace_err)
	}
	// The released target, which kept what its release's sync names
	// until now, goes once its frames are done.
	next := local_backend_borrowed(&self.backend, textures, borrowed.producer, self.allocator) or_return
	previous := borrowed.target // Owned.
	borrowed.target = next
	mln_gfx.frame_target_tear_down(borrowed_frame_target(&previous), gfx_gpu(self))
	borrowed_destroy(&previous)
	borrowed.released = false
	return {kind = .Cpu_Complete}, nil
}

@(private)
gfx_resize :: proc(self: ^Gfx, size: mln_gfx.Size) {
	if target := frames_target(&self.frames); target != nil {
		mln_gfx.frame_target_resize(target, gfx_gpu(self), size)
	}
}

// Returns memory from `allocator`; free with `mln_style.bitmap_image_destroy`.
@(private)
gfx_read_image :: proc(
	self: ^Gfx,
	allocator: runtime.Allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	switch &frames in self.frames {
	case mln_gfx.Offscreen_Target:
		pixels, read_err := mln_gfx.offscreen_target_read_image(&frames, gfx_gpu(self), allocator)
		if read_err != nil {
			return {}, gfx_error(read_err)
		}
		// The image takes over the pixels.
		return {size = {pixels.size.width, pixels.size.height}, data = pixels.data}, nil
	case Frames_Presenting:
		return {}, mln_style.error_unsupported("a surface session can't read its frames back")
	case Frames_Borrowed, Exported:
		return {}, mln_style.error_unsupported("a ring's frames are the host's to read")
	}
	return {}, nil
}

// `ok` is true for a ring, whose textures the host may use after `sync_`.
@(private)
gfx_release_surface :: proc(self: ^Gfx) -> (sync_: mln_gfx.Gpu_Sync, ok: bool, err: mln_style.Error) {
	gpu := gfx_gpu(self)
	switch &frames in self.frames {
	case Frames_Presenting:
		if target := (^mln_gfx.Frame_Target)(frames); target != nil {
			frames = nil
			mln_gfx.frame_target_tear_down(target, gpu)
			target.vtable.destroy(target)
		}
	case Frames_Borrowed:
		if frames.released {
			return {kind = .Cpu_Complete}, true, nil
		}
		released, release_err := borrowed_release_textures(&frames.target, gpu)
		if release_err != nil {
			return {}, false, gfx_error(release_err)
		}
		frames.released = true
		return released, true, nil
	case mln_gfx.Offscreen_Target:
	case Exported:
		exported_release_images(&frames, gpu)
	}
	return {}, false, nil
}

// Takes ownership of `surface` and `overlay`.
@(private)
gfx_set_surface :: proc(
	self: ^Gfx,
	surface: Device_Surface,
	overlay: Maybe(Surface_Overlay),
	size: mln_gfx.Size,
) -> mln_style.Error {
	target := local_backend_surface(&self.backend, surface, overlay, size, self.allocator) or_return
	if old, ok := self.frames.(Frames_Presenting); ok && old != nil {
		mln_gfx.frame_target_tear_down((^mln_gfx.Frame_Target)(old), gfx_gpu(self))
	}
	frames_destroy(&self.frames)
	self.frames = Frames_Presenting(target)
	return nil
}

// Tears the renderer, then the target, down on the backend's `Gpu`, a released
// ring's too, as it keeps the objects that its release's sync names. Then
// destroys the fields and frees the box. Nil is allowed.
@(private)
gfx_destroy :: proc(self: ^Gfx) {
	if self == nil {
		return
	}
	backend := local_backend_renderer_backend(&self.backend)
	{
		gpu := mln_gfx.renderer_backend_gpu(backend)
		if renderer, ok := self.renderer.?; ok {
			_ = renderer_tear_down(renderer, gpu)
		}
		// A released ring keeps the objects that its release's sync names.
		if borrowed, ok := &self.frames.(Frames_Borrowed); ok {
			mln_gfx.frame_target_tear_down(borrowed_frame_target(&borrowed.target), gpu)
		} else if target := frames_target(&self.frames); target != nil {
			mln_gfx.frame_target_tear_down(target, gpu)
		}
	}
	frames_destroy(&self.frames)
	local_backend_destroy(&self.backend)
	free(self, self.allocator)
}

// A backend on `device`, and what `init` says it draws into. Takes ownership of
// `init`.
//
// Returns memory from `allocator`; free with `gfx_destroy`.
@(private = "file")
local_gfx_create :: proc(
	device: ^Target_Device,
	init: Frames_Init,
	allocator: runtime.Allocator,
) -> (
	made: ^Gfx,
	err: mln_style.Error,
) {
	#partial switch &device in device {
	case Target_Device_Metal:
		when HAS_METAL {
			return metal_gfx_create(&device, init, allocator)
		}
	case Target_Device_Vulkan:
		when HAS_VULKAN {
			return vulkan_gfx_create(&device, init, allocator)
		}
	case Target_Device_Web_Gpu:
		when HAS_WEBGPU {
			return webgpu_gfx_create(&device, init, allocator)
		}
	case Target_Device_D3d12:
		when HAS_D3D12 {
			return d3d12_gfx_create(&device, init, allocator)
		}
	case Target_Device_Gl:
		when HAS_GL {
			return gl_gfx_create(&device, init, allocator)
		}
	}
	// A device of a backend that this build lacks, which is never made.
	init := init
	frames_init_destroy(&init)
	return nil, mln_style.error_unsupported("this build has no backend")
}

// The overlay of the backend that `own` picks out of `overlay`, `ok` false for
// nil. Fails with `.Unsupported` for another backend's. Takes ownership of
// `overlay`.
//
// `own` takes ownership of its argument and returns the backend's overlay, or,
// for another backend's, the argument again in `other`.
@(private)
overlay_of :: proc(
	$T: typeid,
	overlay: Maybe(Surface_Overlay),
	own: proc(overlay: Surface_Overlay) -> (value: T, other: Maybe(Surface_Overlay)),
) -> (
	value: T,
	ok: bool,
	err: mln_style.Error,
) {
	given, has_overlay := overlay.?
	if !has_overlay {
		return {}, false, nil
	}
	picked, other := own(given)
	if other != nil {
		maybe_overlay_destroy(&other)
		return {}, false, mln_style.error_unsupported("the surface's overlay is for another backend than the session's")
	}
	return picked, true, nil
}

// A backend of the target's own on `device` and a target that presents to
// `surface` with `overlay` drawn over its frames, for the backends whose
// context or device is made for the window: Vulkan's, whose instance and
// device take the window's surface extensions, and OpenGL ES's, whose
// context is of the window's display, or of the canvas in a browser. Takes
// ownership of `surface` and `overlay`.
//
// Returns memory from `allocator`; free with `gfx_destroy`.
@(private = "file")
surface_backend :: proc(
	device: ^Target_Device,
	surface: Device_Surface,
	overlay: Maybe(Surface_Overlay),
	size: mln_gfx.Size,
	allocator: runtime.Allocator,
) -> (
	made: ^Gfx,
	err: mln_style.Error,
) {
	init := Frames_Init_Surface {
		surface = surface,
		overlay = overlay,
		size    = size,
	}
	when HAS_VULKAN {
		if vulkan, ok := &device.(Target_Device_Vulkan); ok {
			#partial switch _ in surface.kind {
			case ^mln_gfx.Window, Surface_Kind_Vulkan:
				return vulkan_presenting_gfx_create(vulkan, init, allocator)
			}
		}
	}
	when HAS_WEBGL {
		if gl, ok := &device.(Target_Device_Gl); ok {
			if _, canvas := surface.kind.(Surface_Kind_Web_Canvas); canvas {
				return gl_canvas_gfx_create(gl, init, allocator)
			}
		}
	}
	when HAS_NATIVE_GL {
		if gl, ok := &device.(Target_Device_Gl); ok {
			#partial switch _ in surface.kind {
			case Surface_Kind_Gl:
				return gl_host_surface_gfx_create(gl, init, allocator)
			case ^mln_gfx.Window:
				when HAS_GL_WINDOW {
					return gl_window_gfx_create(init, allocator)
				}
			}
		}
	}
	return local_gfx_create(device, init, allocator)
}

// A target's backend, by its type, for a host that reads what the backend
// tells of its device.
Backend_Ref :: union #no_nil {
	Backend_Ref_Web_Gpu, // Borrowed: as Metal's.
	Backend_Ref_Metal, // Borrowed: valid while the target has the backend.
	Backend_Ref_Vulkan, // Borrowed: as Metal's.
	Backend_Ref_D3d12, // Borrowed: as Metal's.
	Backend_Ref_Gl, // Borrowed: as Metal's.
}

when HAS_WEBGPU {
	Backend_Ref_Web_Gpu :: ^mln_webgpu.Renderer_Backend
} else {
	Backend_Ref_Web_Gpu :: struct {} // placeholder: webgpu
}
when HAS_METAL {
	Backend_Ref_Metal :: ^mln_mtl.Renderer_Backend
} else {
	Backend_Ref_Metal :: struct {} // placeholder: has_metal
}
when HAS_VULKAN {
	Backend_Ref_Vulkan :: ^mln_vulkan.Renderer_Backend
} else {
	Backend_Ref_Vulkan :: struct {} // placeholder: has_vulkan
}
when HAS_D3D12 {
	Backend_Ref_D3d12 :: ^mln_d3d12.Renderer_Backend
} else {
	Backend_Ref_D3d12 :: struct {} // placeholder: has_d3d12
}
when HAS_GL {
	Backend_Ref_Gl :: ^mln_gl.Renderer_Backend
} else {
	Backend_Ref_Gl :: struct {} // placeholder: has_gl
}

// A render target built on this thread: the backend, on the target's
// device, the frames it draws into, and the renderer that draws them,
// which the target owns and lends the backend's `Gpu` to.
//
// Free it with `local_target_destroy`, on this thread.
Local_Target :: struct {
	device:    Target_Device, // Owned.
	gfx:       ^Gfx, // Owned.
	// The window that a surface target presents to, or nil if it presents to
	// none.
	window:    ^mln_gfx.Window, // Strong.
	// `gfx`'s, and that of the one that replaces it.
	allocator: runtime.Allocator,
}

// Destroys the backend with its frames and renderer before it lets go of the
// window.
local_target_destroy :: proc(self: ^Local_Target) {
	target_device_destroy(&self.device)
	gfx_destroy(self.gfx)
	mln_gfx.window_release(self.window)
	self^ = {}
}

// An offscreen target of `size` pixels on `device`, or on a device that
// `target_device_make` makes when that is nil. Takes ownership of `device`.
//
// Fails as `target_device_make` does, and with the backend's error when it
// can't render on the device.
//
// Returns memory from `allocator`; free with `local_target_destroy`.
local_target_offscreen :: proc(
	device: Maybe(Target_Device),
	size: mln_style.Size,
	allocator := context.allocator,
) -> (
	target: Local_Target,
	err: mln_style.Error,
) {
	device_, ok := device.?
	if !ok {
		device_ = target_device_make(DEVICE_OPTIONS_DEFAULT, allocator) or_return
	}
	made, made_err := local_gfx_create(&device_, gfx_size(size), allocator)
	if made_err != nil {
		target_device_destroy(&device_)
		return {}, made_err
	}
	return {device = device_, gfx = made, allocator = allocator}, nil
}

// A target of `size` pixels that presents to `surface`, with `overlay`
// drawn over its frames, on `device` or, when that is nil, on the
// device the surface's kind takes. Takes ownership of `surface`, `overlay` and
// `device`.
//
// Fails with `mln_style.Error_Kind.Invalid_Argument` for a
// surface that the host made without the host's device, with
// `mln_style.Error_Kind.Invalid_State` for a window or
// surface without an area to present to, such as a minimized window,
// with `mln_style.Error_Kind.Unsupported` when the device
// can't present to the surface or draw the overlay, and with the error
// of the device or the window's surface.
//
// Returns memory from `allocator`; free with `local_target_destroy`.
local_target_surface :: proc(
	surface: Device_Surface,
	overlay: Maybe(Surface_Overlay),
	device: Maybe(Target_Device),
	size: mln_style.Size,
	allocator := context.allocator,
) -> (
	target: Local_Target,
	err: mln_style.Error,
) {
	surface := surface
	overlay := overlay
	device_, given := device.?
	if err = device_surface_check_area(&surface); err != nil {
		device_surface_destroy(&surface)
		maybe_overlay_destroy(&overlay)
		target_device_destroy(&device_)
		return {}, err
	}
	window := device_surface_host_window(&surface)
	if !given {
		device_, err = default_surface_device(&surface, allocator)
		if err != nil {
			mln_gfx.window_release(window)
			device_surface_destroy(&surface)
			maybe_overlay_destroy(&overlay)
			return {}, err
		}
	}
	made, made_err := surface_backend(&device_, surface, overlay, gfx_size(size), allocator)
	if made_err != nil {
		target_device_destroy(&device_)
		mln_gfx.window_release(window)
		return {}, made_err
	}
	return {device = device_, gfx = made, window = window, allocator = allocator}, nil
}

// A target on `device` that renders into the host's
// `ring`, and hands each frame over with sync of the kind `producer`. Takes
// ownership of `device` and `ring`.
//
// Fails with `mln_style.Error_Kind.Unsupported` when the
// device can't render into the ring with `producer`, and with the
// backend's error.
//
// Returns memory from `allocator`; free with `local_target_destroy`.
local_target_borrowed :: proc(
	device: Target_Device,
	ring: Borrowed_Ring,
	producer: mln_gfx.Sync_Kind,
	allocator := context.allocator,
) -> (
	target: Local_Target,
	err: mln_style.Error,
) {
	device := device
	made, made_err := local_gfx_create(&device, Frames_Init_Borrowed{ring, producer}, allocator)
	if made_err != nil {
		target_device_destroy(&device)
		return {}, made_err
	}
	return {device = device, gfx = made, allocator = allocator}, nil
}

// A target on `device` that renders into a ring of `ring.depth` images
// of `size` pixels, which it exports as `kind`, one that
// `target_device_export_plan` picked, and hands each frame over with sync of
// the kind `producer`. Takes ownership of `device`.
//
// Fails with `mln_style.Error_Kind.Unsupported` when the
// device can't export `kind` or hand frames over with `producer`, and
// with the backend's error.
//
// Returns memory from `allocator`; free with `local_target_destroy`.
local_target_exported :: proc(
	device: Target_Device,
	ring: ^mln_gfx.Exported_Ring,
	kind: mln_gfx.Export_Kind,
	size: mln_style.Size,
	producer: mln_gfx.Sync_Kind,
	allocator := context.allocator,
) -> (
	target: Local_Target,
	err: mln_style.Error,
) {
	device := device
	made, made_err := local_gfx_create(
		&device,
		Frames_Init_Exported{&device, ring, kind, gfx_size(size), producer},
		allocator,
	)
	if made_err != nil {
		target_device_destroy(&device)
		return {}, made_err
	}
	return {device = device, gfx = made, allocator = allocator}, nil
}

// Why the target can't render again, once its device or, in the
// browser, its WebGL2 context is lost, or nil: the failure of its session. A
// new target on a new device, or on the canvas once the browser
// restores its context, renders again. The error lives in temp memory.
@(require_results)
local_target_lost :: proc(self: ^Local_Target) -> mln_style.Error {
	target_device_lost(&self.device) or_return
	when HAS_WEBGL {
		if backend, ok := &self.gfx.backend.(Local_Backend_Gl); ok && mln_gl.renderer_backend_context_lost(backend) {
			return mln_style.error_target_lost("the browser lost the WebGL2 context")
		}
	}
	return nil
}

// The backend the target and its renderer draw with. Borrowed: valid until the
// target's surface is replaced or the target goes.
@(require_results)
local_target_backend :: proc(self: ^Local_Target) -> Backend_Ref {
	return local_backend_by_type(&self.gfx.backend)
}

// Lends the backend's `Gpu` until the end of the caller's scope: the target's
// renderer makes, draws and frees its GPU objects with it, and the host waits for
// the frames drawn so far. Borrowed: valid until then.
@(deferred_in_out = local_target_gpu_end)
@(require_results)
local_target_gpu :: proc(self: ^Local_Target) -> ^mln_gfx.Gpu {
	backend := local_target_renderer_backend(self)
	return backend.vtable.gpu(backend)
}

@(private)
local_target_gpu_end :: proc(self: ^Local_Target, gpu: ^mln_gfx.Gpu) {
	mln_gfx.renderer_backend_gpu_end(local_target_renderer_backend(self), gpu)
}

@(private = "file")
local_target_renderer_backend :: proc(self: ^Local_Target) -> ^mln_gfx.Renderer_Backend {
	return local_backend_renderer_backend(&self.gfx.backend)
}

// The renderer that draws into the target, which `make_` makes with the
// backend's `Gpu` unless the target has one: the renderer draws with
// that `Gpu` only. The target owns what `make_` returns. Borrowed: valid until
// the renderer is torn down.
local_target_renderer_or :: proc(
	self: ^Local_Target,
	make_: proc(gpu: ^mln_gfx.Gpu, data: $D) -> Renderer,
	data: D,
) -> ^Renderer {
	return gfx_renderer_or(self.gfx, make_, data)
}

// The renderer that draws into the target, or nil if it has none. Borrowed:
// valid until the renderer is torn down.
@(require_results)
local_target_renderer :: proc(self: ^Local_Target) -> ^Renderer {
	return gfx_renderer(self.gfx)
}

// Tears the renderer down on the backend's `Gpu`, if the target has
// one, and returns its rendering stats as it leaves them.
local_target_tear_down_renderer :: proc(self: ^Local_Target) -> Maybe(mln_gfx.Rendering_Stats) {
	return gfx_tear_down_renderer(self.gfx)
}

// Draws `update` with the target's renderer into a frame: the target begins the
// frame, the renderer draws into it, and the target ends it. Returns where the
// frame went, or `drawn` false when nothing was drawn: there is no renderer,
// the target had nothing to draw into, or there was nothing to draw. The caller
// frees `handoff` with `mln_gfx.handoff_destroy`.
local_target_render :: proc(
	self: ^Local_Target,
	update: ^Update_Parameters,
) -> (
	handoff: mln_gfx.Handoff,
	err: mln_style.Error,
	drawn: bool,
) {
	return self.gfx->render(update)
}

// The textures of the target's frame, to draw into them alongside the map with
// `local_target_gpu`. The frame is the one the next render draws into, which the
// target begins unless it has begun it. Not `ok` when the target has nothing to draw
// into now. Borrowed: valid until the frame ends.
local_target_begin_frame :: proc(self: ^Local_Target) -> (image: mln_gfx.Frame_Image, ok: bool) {
	return gfx_begin_frame(self.gfx)
}

// Whether the target can take a frame now: its window, if any, has an
// area to present to, and it begins a frame, which a surface needs a
// texture for, and which the next render draws into.
local_target_ready_for_frame :: proc(self: ^Local_Target) -> bool {
	return local_target_window_has_area(self) && gfx_ready_for_frame(self.gfx)
}

// Whether the target can take a frame as far as its window says: it
// presents to no window, or to one with an area to present to
// (`mln_gfx.has_area`).
@(require_results)
local_target_window_has_area :: proc(self: ^Local_Target) -> bool {
	return self.window == nil || mln_gfx.has_area(self.window)
}

// Whether frames are presented to a window or surface.
@(require_results)
local_target_is_presenting :: proc(self: ^Local_Target) -> bool {
	_, ok := gfx_frames(self.gfx).(Frames_Kind_Presenting)
	return ok
}

// Whether frames go to the host's ring.
@(require_results)
local_target_is_borrowed :: proc(self: ^Local_Target) -> bool {
	_, ok := gfx_frames(self.gfx).(Frames_Kind_Borrowed)
	return ok
}

@(private, require_results)
local_target_released :: proc(self: ^Local_Target) -> bool {
	switch frames in gfx_frames(self.gfx) {
	case Frames_Kind_Presenting:
		return frames.released
	case Frames_Kind_Borrowed:
		return frames.released
	case Frames_Kind_Exported:
		_, has_size := local_target_exported_size(self)
		return !has_size
	case Frames_Kind_Offscreen:
	}
	return false
}

// Whether the target is a ring that let go of its textures.
@(require_results)
local_target_ring_released :: proc(self: ^Local_Target) -> bool {
	frames, ok := gfx_frames(self.gfx).(Frames_Kind_Borrowed)
	return ok && frames.released
}

// Whether frames are read back rather than presented.
@(require_results)
local_target_is_offscreen :: proc(self: ^Local_Target) -> bool {
	_, ok := gfx_frames(self.gfx).(Frames_Kind_Offscreen)
	return ok
}

// Has the next frame render into the ring's texture at `slot`.
local_target_select_slot :: proc(self: ^Local_Target, slot: int) -> mln_style.Error {
	return gfx_select_slot(self.gfx, slot)
}

// The host gave the ring's texture at `slot` back: the next frame
// rendered into it waits for `consumer`. Takes ownership of `consumer`.
local_target_release_slot :: proc(self: ^Local_Target, slot: int, consumer: mln_gfx.Consumer_Sync) -> mln_style.Error {
	return gfx_release_slot(self.gfx, slot, consumer)
}

// The host gave up the ring's texture at `slot`, which the target
// renders into no more.
local_target_discard_slot :: proc(self: ^Local_Target, slot: int) -> mln_style.Error {
	return gfx_discard_slot(self.gfx, slot)
}

// The size in pixels of an exported ring's images; `ok` is
// false for another target or a ring that let go of its images.
@(require_results)
local_target_exported_size :: proc(self: ^Local_Target) -> (exported: mln_style.Size, ok: bool) {
	size := gfx_exported_size(self.gfx) or_return
	return {size.width, size.height}, true
}

// Renders an exported ring's next frames into images of `size` pixels.
// The frames that the host holds, at `held` slots, keep their images.
// Returns whether the ring has new images, which it doesn't when they
// have `size` already.
//
// Fails with `mln_style.Error_Kind.Unsupported` for a
// target that isn't an exported ring, and with the backend's error, when
// the ring keeps its images.
local_target_resize_exported :: proc(
	self: ^Local_Target,
	size: mln_style.Size,
	held: []int,
) -> (
	renewed: bool,
	err: mln_style.Error,
) {
	return gfx_resize_exported(self.gfx, gfx_size(size), held)
}

// Gives an exported ring new images of `size` pixels, which frames draw
// into from now on, also after it let go of its images. The host holds
// none of its frames.
//
// Fails with `mln_style.Error_Kind.Unsupported` for a
// target that isn't an exported ring, and with the backend's error, when
// the ring keeps the images it had, if any.
local_target_restore_exported :: proc(self: ^Local_Target, size: mln_style.Size) -> mln_style.Error {
	return gfx_restore_exported(self.gfx, gfx_size(size))
}

// The exported image of the frame at `slot`, of the size it has.
//
// Returns memory from `allocator`; free with `frame_texture_destroy`.
@(require_results)
local_target_exported_texture :: proc(
	self: ^Local_Target,
	slot: int,
	allocator := context.allocator,
) -> Maybe(Frame_Texture) {
	image, ok := gfx_exported_image(self.gfx, slot, allocator)
	if !ok {
		return nil
	}
	return frame_texture_exported(image, &self.device)
}

// Renders into `ring` from now on, in place of the ring's textures, and
// returns the sync after which the host may use the textures that it
// let go of: of the target's producer kind, or
// `mln_gfx.Sync_Kind.Cpu_Complete` when it had none since a release. Takes
// ownership of `ring`.
//
// Fails with `mln_style.Error_Kind.Unsupported` for a
// target that isn't a ring, or a ring of another format, and with the
// backend's error. The target then keeps its textures.
local_target_set_ring :: proc(
	self: ^Local_Target,
	ring: Borrowed_Ring,
) -> (
	sync_: mln_gfx.Gpu_Sync,
	err: mln_style.Error,
) {
	return gfx_set_ring(self.gfx, ring)
}

// Draws the next frame at `size` pixels.
local_target_resize :: proc(self: ^Local_Target, size: mln_style.Size) {
	gfx_resize(self.gfx, gfx_size(size))
}

// The last frame's pixels.
//
// Fails with `mln_style.Error_Kind.Unsupported` for a
// target that presents its frames, with
// `mln_style.Error_Kind.Invalid_State` before a frame, and
// with `mln_style.Error_Kind.Failed` where the backend
// reads nothing back.
//
// Returns memory from `allocator`; free with
// `mln_style.bitmap_image_destroy`.
local_target_read_image :: proc(
	self: ^Local_Target,
	allocator := context.allocator,
) -> (
	image: mln_style.Premultiplied_Image,
	err: mln_style.Error,
) {
	return gfx_read_image(self.gfx, allocator)
}

// Lets go of a surface target's surface, or of a ring's textures, and
// returns, for a ring, the sync after which the host may use them (`ok` is
// false for another target). The backend and its renderer stay.
//
// Fails with `mln_style.Error_Kind.Failed` when a ring
// can't submit its work on the textures, which it keeps then.
local_target_release_surface :: proc(
	self: ^Local_Target,
) -> (
	sync_: mln_gfx.Gpu_Sync,
	ok: bool,
	err: mln_style.Error,
) {
	sync_, ok = gfx_release_surface(self.gfx) or_return
	if local_target_is_presenting(self) {
		mln_gfx.window_release(self.window)
		self.window = nil
	}
	return sync_, ok, nil
}

// Presents to `surface` at `size` pixels from now on, with `overlay`
// drawn over its frames, in place of the surface the target has, if
// any: on the same backend where it can present to `surface`, and on a
// new one of the device otherwise, which the target then returns true
// for, and which draws no overlay. The renderer on the old backend is
// torn down with it, and the target has none until one is made again
// on the new backend (`local_target_renderer_or`). Takes ownership of
// `surface` and `overlay`.
//
// Fails with `mln_style.Error_Kind.Unsupported` for an
// offscreen target or when the device can't present to `surface`, and
// as `local_target_surface` does. The target then keeps what it
// had.
local_target_set_surface :: proc(
	self: ^Local_Target,
	surface: Device_Surface,
	overlay: Maybe(Surface_Overlay),
	size: mln_style.Size,
) -> (
	new_backend: bool,
	err: mln_style.Error,
) {
	surface := surface
	overlay := overlay
	if !local_target_is_presenting(self) {
		device_surface_destroy(&surface)
		maybe_overlay_destroy(&overlay)
		return false, mln_style.error_unsupported("only a surface target presents to another surface")
	}
	if err = device_surface_check_area(&surface); err != nil {
		device_surface_destroy(&surface)
		maybe_overlay_destroy(&overlay)
		return false, err
	}
	window := device_surface_host_window(&surface)
	retry := device_surface_clone_window(&surface)
	size := gfx_size(size)
	err = gfx_set_surface(self.gfx, surface, overlay, size)
	if err != nil && err.kind == .Unsupported {
		if again, ok := retry.?; ok {
			retry = nil
			made: ^Gfx
			made, err = surface_backend(&self.device, again, nil, size, self.allocator)
			if err == nil {
				previous := self.gfx
				self.gfx = made
				gfx_destroy(previous)
				new_backend = true
			}
		}
	}
	if again, ok := &retry.?; ok {
		device_surface_destroy(again)
	}
	if err != nil {
		mln_gfx.window_release(window)
		return false, err
	}
	mln_gfx.window_release(self.window)
	self.window = window
	return new_backend, nil
}

// The device a surface renders on without the host's: the native one where
// its backend takes the surface's kind.
//
// Returns memory from `allocator`; free with `target_device_destroy`.
@(private = "file")
default_surface_device :: proc(
	surface: ^Device_Surface,
	allocator: runtime.Allocator,
) -> (
	device: Target_Device,
	err: mln_style.Error,
) {
	switch _ in surface.kind {
	case ^mln_gfx.Window:
		return target_device_make(DEVICE_OPTIONS_DEFAULT, allocator)
	case Surface_Kind_Metal_Layer:
		return target_device_with_backend(.Metal, DEVICE_OPTIONS_DEFAULT, allocator)
	case Surface_Kind_Wgpu, Surface_Kind_Vulkan, Surface_Kind_Gl:
		return {}, mln_style.error_invalid_argument("a surface that the host made needs the host's device")
	case Surface_Kind_D3d12_Composition:
		return target_device_with_backend(.D3_D12, DEVICE_OPTIONS_DEFAULT, allocator)
	case Surface_Kind_Web_Canvas:
		// A WebGPU build asked the browser for a device before the build.
		when HAS_WEBGL {
			return mln_gl.device_make(), nil
		}
		return {}, mln_style.error_invalid_state("the browser's WebGPU device isn't there yet")
	}
	return {}, nil
}
