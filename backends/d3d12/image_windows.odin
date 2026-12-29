package mln_backends_d3d12

import mln_gfx "mln:gfx"
import "mln:support"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

// D3D12 textures that the host or the library allocated, published as the frames of dynamic style images
// and image sources.

// A fence and the value that a copy waits for it to reach.
D3d12_Ready :: struct {
	fence: ^d3d12.IFence, // Owned: one reference.
	value: u64,
}

// A 2D RGBA8 D3D12 texture held through the last submission that copies it: the source of
// a `Gpu_Image`.
//
// `d3d12_image_make` makes one of a host's texture; the host may then set `state` and wait
// for a fence with `d3d12_image_wait_for`, and hands it to `d3d12_image_publish`, or frees
// it with `d3d12_image_destroy`.
D3d12_Image :: struct {
	resource: ^d3d12.IResource, // Owned: one reference.
	// The state that the host left the texture in; the copy transitions it to `COPY_SOURCE`
	// and back when it is another.
	state:    d3d12.RESOURCE_STATES,
	ready:    Maybe(D3d12_Ready), // Owned.
	// What keeps the texture's shared handle and device, if anything does.
	storage:  ^support.Arc_Erased, // Strong. Nil is allowed.
}

// A host's texture in `COPY_SOURCE`, which the image takes a reference to.
//
// `resource` is a single-sample 2D `R8G8B8A8_UNORM` texture. The producer's writes have
// finished when it is published, or by the fence of `d3d12_image_wait_for`, and it and its
// contents stay intact until the `Gpu_Image` is released.
@(require_results)
d3d12_image_make :: proc(resource: ^d3d12.IResource) -> D3d12_Image {
	return {resource = com_clone(resource), state = {.COPY_SOURCE}}
}

d3d12_image_destroy :: proc(self: ^D3d12_Image) {
	com_release(&self.resource)
	if ready, waits := &self.ready.?; waits {
		com_release(&ready.fence)
	}
	support.arc_release(self.storage)
	self^ = {}
}

// Has the copies wait on the direct queue for `fence`, which the image takes a reference
// to, to reach `value`.
d3d12_image_wait_for :: proc(self: ^D3d12_Image, fence: ^d3d12.IFence, value: u64) {
	if ready, waits := &self.ready.?; waits {
		com_release(&ready.fence)
	}
	self.ready = D3d12_Ready{com_clone(fence), value}
}

// The image as a `Gpu_Image`. Takes ownership of `image`. Returns memory from `allocator`;
// free it with `support.arc_release`.
@(require_results)
d3d12_image_publish :: proc(image: D3d12_Image, allocator := context.allocator) -> ^mln_gfx.Gpu_Image {
	return mln_gfx.gpu_image_create(image, d3d12_image_destroy, allocator)
}

// A writable RGBA8 2D texture that the library allocated, shared with other devices and
// APIs through a DXGI NT handle or not. Clones (`allocated_image_clone`) share it; free
// each with `allocated_image_destroy`. Crosses threads.
Allocated_Image :: struct {
	size:    mln_gfx.Size,
	storage: ^support.Arc_Erased, // Strong. Holds an `Allocated_Storage`.
	native:  ^Allocated_Storage, // Borrowed: valid while `storage` is held.
}

@(private)
Allocated_Storage :: struct {
	resource: ^d3d12.IResource, // Owned: one reference.
	// Its `handle`, zero for a texture that isn't shared, is Owned.
	export:   mln_gfx.Exported_Image_Dxgi_Shared_Texture,
	device:   Device, // Owned, so that it outlives the texture.
}

@(private = "file")
allocated_storage_destroy :: proc(self: ^Allocated_Storage) {
	com_release(&self.resource)
	shared_handle_close(&self.export.handle)
	device_destroy(&self.device)
}

// An `R8G8B8A8_UNORM` 2D texture on `device` that allows render targets, in the common
// state. With `Export_Kind.Dxgi_Shared_Handle` as `export`, an NT handle shares it.
//
// Fails with `mln_gfx.Error_Kind.Invalid_Argument` for a size that no device makes, with
// `mln_gfx.Error_Kind.Unsupported` for a kind that the device doesn't export, and with
// `mln_gfx.Error_Kind.Failed` when a D3D12 call fails.
//
// Returns memory from `allocator`; free it with `allocated_image_destroy`.
@(require_results)
allocated_image_make :: proc(
	device: ^Device,
	size: mln_gfx.Size,
	export: Maybe(mln_gfx.Export_Kind) = nil,
	allocator := context.allocator,
) -> (
	image: Allocated_Image,
	err: mln_gfx.Error,
) {
	largest := u32(d3d12.REQ_TEXTURE2D_U_OR_V_DIMENSION)
	if mln_gfx.size_is_empty(size) || size.width > largest || size.height > largest {
		return {}, mln_gfx.error_invalid_argument("invalid D3D12 image dimensions")
	}
	kind, shared := export.?
	if shared && kind != .Dxgi_Shared_Handle {
		return {}, mln_gfx.error_unsupportedf("D3D12 dynamic textures do not export %s", mln_gfx.export_kind_debug_names[kind])
	}
	if shared && kind not_in device_export_kinds(device) {
		return {}, mln_gfx.error_unsupported("the D3D12 device shares no textures")
	}
	d3d := device_device(device)
	storage: Allocated_Storage
	storage.resource = committed_texture(
		d3d,
		size,
		.R8G8B8A8_UNORM,
		{.ALLOW_RENDER_TARGET},
		{.SHARED} if shared else {},
		d3d12.RESOURCE_STATE_COMMON,
	) or_return
	if shared {
		handle, code := share(d3d, storage.resource)
		if err = native_error("D3D12 can't share a dynamic texture", code); err != nil {
			com_release(&storage.resource)
			return {}, err
		}
		storage.export = {
			handle = handle,
			format = u32(dxgi.FORMAT.R8G8B8A8_UNORM),
		}
	}
	storage.device = device_clone(device)
	image = {
		size    = size,
		storage = support.arc_erased_create(
			support.erased_make(storage, allocated_storage_destroy, allocator),
			allocator,
		),
	}
	image.native, _ = support.arc_erased_get(image.storage, Allocated_Storage)
	return image, nil
}

// Another reference to the same texture. Free it with `allocated_image_destroy`.
@(require_results)
allocated_image_clone :: proc(self: ^Allocated_Image) -> Allocated_Image {
	support.arc_retain(self.storage)
	return self^
}

// The texture is freed once the `Gpu_Image`s of its frames are gone too.
allocated_image_destroy :: proc(self: ^Allocated_Image) {
	support.arc_release(self.storage)
	self^ = {}
}

// The texture as a frame that the producer left in `state`, ready once the fence of `ready`
// reaches its value, which the frame takes a reference to. Returns memory from `allocator`;
// free it with `support.arc_release`.
@(require_results)
allocated_image_as_frame :: proc(
	self: ^Allocated_Image,
	state: d3d12.RESOURCE_STATES,
	ready: Maybe(D3d12_Ready) = nil,
	allocator := context.allocator,
) -> ^mln_gfx.Gpu_Image {
	image := d3d12_image_make(self.native.resource)
	image.state = state
	if waits, given := ready.?; given {
		d3d12_image_wait_for(&image, waits.fence, waits.value)
	}
	support.arc_retain(self.storage)
	image.storage = self.storage
	return d3d12_image_publish(image, allocator)
}

// The device it is on. Borrowed: valid while a clone of `self` lives.
@(require_results)
allocated_image_device :: proc(self: ^Allocated_Image) -> ^Device {
	return &self.native.device
}

// The texture. Borrowed: valid while a clone of `self` lives.
@(require_results)
allocated_image_resource :: proc(self: ^Allocated_Image) -> ^d3d12.IResource {
	return self.native.resource
}

// What shares it, or not `ok` when it isn't shared. The handle is Borrowed: valid while a
// clone of `self` lives.
@(require_results)
allocated_image_export :: proc(
	self: ^Allocated_Image,
) -> (
	export: mln_gfx.Exported_Image_Dxgi_Shared_Texture,
	ok: bool,
) {
	return self.native.export, self.native.export.handle != 0
}
