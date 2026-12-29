package mln_backends_d3d12

import "base:runtime"
import mln_gfx "mln:gfx"
import "mln:support"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

// A ring of shared textures that the target allocates and renders into, for the host to
// open through their NT handles on a D3D11 or D3D12 device of the same adapter. The ring
// target (`mln_gfx`'s ring.odin) draws into them as into a borrowed ring's.
//
// The textures are committed resources in a shared heap, which rest in the common state
// between frames, as a texture that another device opens must.

// The format of the ring's textures, which D3D11 and Vulkan open as well.
@(private = "file")
EXPORT_FORMAT :: dxgi.FORMAT.B8G8R8A8_UNORM
// The state the ring's textures rest in, which another device takes them in.
@(private = "file")
EXPORT_STATE :: d3d12.RESOURCE_STATE_COMMON
// The format and state of the depth textures that a ring keeps on the device.
@(private = "file")
EXPORT_DEPTH_FORMAT :: dxgi.FORMAT.D24_UNORM_S8_UINT
@(private = "file")
EXPORT_DEPTH_STATE :: d3d12.RESOURCE_STATES{.DEPTH_WRITE}

// The kinds that `device` exports, found by sharing a texture.
@(private)
@(require_results)
probe_export_kinds :: proc(device: ^d3d12.IDevice) -> mln_gfx.Export_Kinds {
	texture, err := shared_texture_make(device, {1, 1})
	if err != nil {
		support.log_event(.Info, LOG_TARGET_RENDER, "The D3D12 device shares no textures", {"error", err.message})
		return {}
	}
	shared_texture_destroy(&texture)
	return {.Dxgi_Shared_Handle}
}

// The kind of `ring` that a session on `device` shares its textures in.
//
// Fails with `mln_gfx.Error_Kind.Unsupported` when the host takes no DXGI shared handle.
plan :: proc(device: ^Device, ring: ^mln_gfx.Exported_Ring) -> (kind: mln_gfx.Export_Kind, err: mln_gfx.Error) {
	if .Dxgi_Shared_Handle not_in device_export_kinds(device) & ring.kinds {
		return {}, mln_gfx.error_unsupported("the D3D12 device exports none of the ring's kinds of image")
	}
	return .Dxgi_Shared_Handle, nil
}

// The kinds of sync with which the host waits for a frame, and the target for the host's
// reads: a shared fence, which other devices and APIs open, a finished frame, or the order
// of the device's direct queue, which the host submits to as well.
@(require_results)
sync_kinds :: proc() -> mln_gfx.Sync_Plan {
	return borrowed_textures_sync_kinds()
}

// A committed 2D texture of `size`, `format` and `flags`, in a heap with `heap_flags`, made
// in `state`. Release it with `com_release`.
@(private)
@(require_results)
committed_texture :: proc(
	device: ^d3d12.IDevice,
	size: mln_gfx.Size,
	format: dxgi.FORMAT,
	flags: d3d12.RESOURCE_FLAGS,
	heap_flags: d3d12.HEAP_FLAGS,
	state: d3d12.RESOURCE_STATES,
) -> (
	resource: ^d3d12.IResource,
	err: mln_gfx.Error,
) {
	heap := d3d12.HEAP_PROPERTIES {
		Type = .DEFAULT,
	}
	desc := d3d12.RESOURCE_DESC {
		Dimension = .TEXTURE2D,
		Width = u64(size.width),
		Height = size.height,
		DepthOrArraySize = 1,
		MipLevels = 1,
		Format = format,
		SampleDesc = {Count = 1},
		Layout = .UNKNOWN,
		Flags = flags,
	}
	native_error(
		"D3D12 can't make a texture",
		device->CreateCommittedResource(
			&heap,
			heap_flags,
			&desc,
			state,
			nil,
			d3d12.IResource_UUID,
			(^rawptr)(&resource),
		),
	) or_return
	return resource, nil
}

// A texture of the ring, and the NT handle that shares it.
@(private = "file")
Shared_Texture :: struct {
	resource: ^d3d12.IResource, // Owned: one reference.
	handle:   mln_gfx.Shared_Handle, // Owned.
}

@(private = "file")
shared_texture_make :: proc(
	device: ^d3d12.IDevice,
	size: mln_gfx.Size,
) -> (
	texture: Shared_Texture,
	err: mln_gfx.Error,
) {
	texture.resource = committed_texture(
		device,
		size,
		EXPORT_FORMAT,
		{.ALLOW_RENDER_TARGET},
		{.SHARED},
		EXPORT_STATE,
	) or_return
	handle, code := share(device, texture.resource)
	if err = native_error("D3D12 can't share a texture", code); err != nil {
		shared_texture_destroy(&texture)
		return {}, err
	}
	texture.handle = handle
	return texture, nil
}

@(private = "file")
shared_texture_destroy :: proc(self: ^Shared_Texture) {
	shared_handle_close(&self.handle)
	com_release(&self.resource)
}

// Frames drawn into shared textures of the target's own, and queued for the host to
// acquire. Make one with `mln_gfx.exported_target_make(d3d12_exporter_type, ..)`; free it
// with `mln_gfx.exported_target_destroy`.
Exported_Target :: mln_gfx.Exported_Target(
	D3d12_Exporter,
	Shared_Textures,
	D3d12_Ring,
	Borrowed_Textures,
	^d3d12.IResource,
	D3d12_Ring_Wait,
	D3d12_Ring_Handed,
)

// An `Exported_Target`'s part on D3D12: it allocates shared textures, and with the ring's
// depth, a depth texture beside each.
@(private)
D3d12_Exporter :: struct {
	depth:      int,
	keep_depth: bool,
}

// A generation's textures.
@(private)
Shared_Textures :: struct {
	textures:       [dynamic]Shared_Texture, // Owned.
	// Each slot's depth texture, when the ring keeps depth. Owned, with one reference to
	// each.
	depth_textures: [dynamic]^d3d12.IResource,
}

@(private = "file")
shared_textures_destroy :: proc(self: ^Shared_Textures) {
	support.destroy_list(&self.textures, shared_texture_destroy)
	resources_release(&self.depth_textures)
	self^ = {}
}

// `destroy` is nil: the exporter owns nothing.
@(private = "file", rodata)
d3d12_exporter_table := mln_gfx.Exporter_VTable(
	D3d12_Exporter,
	Shared_Textures,
	D3d12_Ring,
	Borrowed_Textures,
	^d3d12.IResource,
	D3d12_Ring_Wait,
	D3d12_Ring_Handed,
) {
	ring           = D3D12_RING_TABLE,
	make           = d3d12_exporter_make,
	allocate       = d3d12_exporter_allocate,
	release_images = d3d12_exporter_release_images,
	frame          = d3d12_exporter_frame,
	destroy_images = shared_textures_destroy,
}

// The `mln_gfx.Exporter` of `D3d12_Exporter`, which `mln_gfx.exported_target_make` takes.
// Not written after start.
d3d12_exporter_type := mln_gfx.Exporter(
	D3d12_Exporter,
	Shared_Textures,
	D3d12_Ring,
	Borrowed_Textures,
	^d3d12.IResource,
	D3d12_Ring_Wait,
	D3d12_Ring_Handed,
) {
	vtable = &d3d12_exporter_table,
}

// Fails with `mln_gfx.Error_Kind.Unsupported` for another kind than DXGI shared handles, or
// another producer kind than `sync_kinds`'s.
@(private = "file")
d3d12_exporter_make :: proc(
	backend: ^mln_gfx.Renderer_Backend,
	ring: ^mln_gfx.Exported_Ring,
	kind: mln_gfx.Export_Kind,
	producer: mln_gfx.Sync_Kind,
) -> (
	exporter: D3d12_Exporter,
	err: mln_gfx.Error,
) {
	device := renderer_backend_device(container_of(backend, Renderer_Backend, "renderer_backend"))
	if kind not_in device_export_kinds(device) {
		return {}, mln_gfx.error_unsupportedf("the D3D12 device exports no %s", mln_gfx.export_kind_debug_names[kind])
	}
	if producer not_in sync_kinds().producer {
		return {}, mln_gfx.error_unsupportedf("an exported D3D12 texture hands no frame over with %s", mln_gfx.sync_kind_debug_names[producer])
	}
	return {depth = ring.depth, keep_depth = ring.keep_depth}, nil
}

// Fails with `mln_gfx.Error_Kind.Failed` when a texture can't be made or shared.
//
// Returns memory from `allocator`; free with `shared_textures_destroy` and
// `borrowed_textures_destroy`.
@(private = "file")
d3d12_exporter_allocate :: proc(
	self: ^D3d12_Exporter,
	backend: ^mln_gfx.Renderer_Backend,
	size: mln_gfx.Size,
	allocator: runtime.Allocator,
) -> (
	generation: Shared_Textures,
	ring: Borrowed_Textures,
	err: mln_gfx.Error,
) {
	device := device_device(renderer_backend_device(container_of(backend, Renderer_Backend, "renderer_backend")))
	generation = {
		textures       = make([dynamic]Shared_Texture, 0, self.depth, allocator),
		depth_textures = make([dynamic]^d3d12.IResource, allocator),
	}
	ring = {
		textures       = make([dynamic]^d3d12.IResource, 0, self.depth, allocator),
		size           = size,
		state          = EXPORT_STATE,
		depth_textures = make([dynamic]^d3d12.IResource, allocator),
		depth_state    = EXPORT_DEPTH_STATE,
	}
	defer if err != nil {
		borrowed_textures_destroy(&ring)
		shared_textures_destroy(&generation)
	}
	for _ in 0 ..< self.depth {
		texture := shared_texture_make(device, size) or_return
		append(&generation.textures, texture)
		borrowed_textures_append(&ring.textures, texture.resource)
		if self.keep_depth {
			depth := committed_texture(
				device,
				size,
				EXPORT_DEPTH_FORMAT,
				{.ALLOW_DEPTH_STENCIL, .DENY_SHADER_RESOURCE},
				{},
				EXPORT_DEPTH_STATE,
			) or_return
			append(&generation.depth_textures, depth)
			borrowed_textures_append(&ring.depth_textures, depth)
		}
	}
	return generation, ring, nil
}

// Keeps the generation's resources and shared handles alive until the work already
// submitted to the shared queue has finished: both the session's frames and any
// queue-ordered reads the host submitted before releasing its frame.
@(private = "file")
d3d12_exporter_release_images :: proc(gpu: ^mln_gfx.Gpu, images: Shared_Textures) {
	gpu := container_of(gpu, D3d12_Gpu, "gpu")
	d3d12_gpu_destroy_later(gpu, support.erased_make(images, shared_textures_destroy, gpu.allocator))
}

// The shared texture of the frame at `slot`, its resource, and its depth texture when the
// ring keeps depth. The handles are Borrowed: valid until `generation` is destroyed.
@(private = "file")
d3d12_exporter_frame :: proc(
	self: ^D3d12_Exporter,
	generation: ^Shared_Textures,
	textures: ^Borrowed_Textures,
	slot: int,
	allocator: runtime.Allocator,
) -> (
	frame: mln_gfx.Exported_Frame,
	ok: bool,
) {
	native :: proc(
		resource: ^d3d12.IResource,
		format: dxgi.FORMAT,
		state: d3d12.RESOURCE_STATES,
	) -> mln_gfx.Native_Texture {
		return mln_gfx.Native_Texture_D3d12 {
			resource = u64(uintptr(resource)),
			format = u32(format),
			state = transmute(u32)state,
		}
	}
	if slot < 0 || slot >= len(generation.textures) {
		return {}, false
	}
	texture := &generation.textures[slot]
	frame = {
		size = textures.size,
		image = mln_gfx.Exported_Image_Dxgi_Shared_Texture{handle = texture.handle, format = u32(EXPORT_FORMAT)},
		texture = native(texture.resource, EXPORT_FORMAT, EXPORT_STATE),
	}
	if slot < len(generation.depth_textures) {
		frame.depth = mln_gfx.Frame_Depth {
			texture = native(generation.depth_textures[slot], EXPORT_DEPTH_FORMAT, EXPORT_DEPTH_STATE),
		}
	}
	return frame, true
}
