package mln_backends_d3d12

import "base:runtime"
import "core:fmt"
import win32 "core:sys/windows"
import mln_gfx "mln:gfx"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

// A ring of the host's textures that frames are drawn into and given back to the host, and
// the ring target's D3D12 part (`mln_gfx`'s ring.odin): the fence that the host waits on
// before it reads a texture, and the host's fences that the target waits for before it
// draws into a texture the host read.

// A ring of the host's textures, all of `size` pixels, one format and the device's, each in
// `state` when the host gives it and after each frame. Copy it with
// `borrowed_textures_clone`; free it with `borrowed_textures_destroy`.
Borrowed_Textures :: struct {
	// 2D textures with one mip level, one layer and one sample, which allow render targets,
	// of a typed color format that the backend draws. Owned, with one reference to each.
	textures:       [dynamic]^d3d12.IResource,
	size:           mln_gfx.Size,
	state:          d3d12.RESOURCE_STATES,
	// The host's textures that frames draw their depth and stencil into and store, one for
	// each of `textures`, of their size and device, in `D24_UNORM_S8_UINT` or
	// `D32_FLOAT_S8X24_UINT`, allowing depth-stencil views, or none for depth of the
	// target's own. Owned, with one reference to each.
	depth_textures: [dynamic]^d3d12.IResource,
	depth_state:    d3d12.RESOURCE_STATES,
}

// The same textures. Returns memory from `allocator`; free with
// `borrowed_textures_destroy`.
@(require_results)
borrowed_textures_clone :: proc(self: ^Borrowed_Textures, allocator := context.allocator) -> Borrowed_Textures {
	list :: proc(textures: []^d3d12.IResource, allocator: runtime.Allocator) -> [dynamic]^d3d12.IResource {
		copied := make([dynamic]^d3d12.IResource, 0, len(textures), allocator)
		for texture in textures {
			append(&copied, com_clone(texture))
		}
		return copied
	}
	textures := self^
	textures.textures = list(self.textures[:], allocator)
	textures.depth_textures = list(self.depth_textures[:], allocator)
	return textures
}

borrowed_textures_destroy :: proc(self: ^Borrowed_Textures) {
	resources_release(&self.textures)
	resources_release(&self.depth_textures)
	self^ = {}
}

@(private)
resources_release :: proc(resources: ^[dynamic]^d3d12.IResource) {
	for &resource in resources {
		com_release(&resource)
	}
	delete(resources^)
	resources^ = nil
}

// Adds a reference to `resource`, a texture of the host's, to `list`, one of the ring's.
borrowed_textures_append :: proc(list: ^[dynamic]^d3d12.IResource, resource: ^d3d12.IResource) {
	append(list, com_clone(resource))
}

@(require_results)
borrowed_textures_equal :: proc(a, b: ^Borrowed_Textures) -> bool {
	list :: proc(a, b: []^d3d12.IResource) -> bool {
		if len(a) != len(b) {
			return false
		}
		for texture, i in a {
			if texture != b[i] {
				return false
			}
		}
		return true
	}
	return(
		a.size == b.size &&
		a.state == b.state &&
		a.depth_state == b.depth_state &&
		list(a.textures[:], b.textures[:]) &&
		list(a.depth_textures[:], b.depth_textures[:]) \
	)
}

// The depth and stencil format of a texture's `DXGI_FORMAT`.
@(require_results)
depth_stencil_format :: proc(format: dxgi.FORMAT) -> (found: mln_gfx.Depth_Stencil_Format, ok: bool) {
	#partial switch format {
	case .D24_UNORM_S8_UINT:
		return .Depth24_Stencil8, true
	case .D32_FLOAT_S8X24_UINT:
		return .Depth32_Float_Stencil8, true
	}
	return {}, false
}

@(private)
@(require_results)
resource_format :: proc(resource: ^d3d12.IResource) -> dxgi.FORMAT {
	desc: d3d12.RESOURCE_DESC
	resource->GetDesc(&desc)
	return desc.Format
}

// The formats of the depth textures that frames draw into: both, which every D3D12 device
// draws.
@(require_results)
borrowed_textures_depth_stencil_formats :: proc() -> mln_gfx.Depth_Stencil_Formats {
	return {.Depth24_Stencil8, .Depth32_Float_Stencil8}
}

// The kinds of sync with which the host can wait for a frame and the target for the host's
// reads: a finished frame, a shared fence, or the order of the device's queue, which the
// host submits to as well.
@(require_results)
borrowed_textures_sync_kinds :: proc() -> mln_gfx.Sync_Plan {
	kinds := mln_gfx.Sync_Kinds{.Cpu_Complete, .Queue_Order, .D3d12_Fence}
	return {producer = kinds, consumer = kinds}
}

// The textures' format, `UNKNOWN` for a ring without textures.
@(require_results)
borrowed_textures_format :: proc(self: ^Borrowed_Textures) -> dxgi.FORMAT {
	return resource_format(self.textures[0]) if len(self.textures) > 0 else .UNKNOWN
}

// The depth textures' format, or nil for a ring without them.
@(require_results)
borrowed_textures_depth_format :: proc(self: ^Borrowed_Textures) -> Maybe(dxgi.FORMAT) {
	if len(self.depth_textures) == 0 {
		return nil
	}
	return resource_format(self.depth_textures[0])
}

// Checks the textures against their ring and `device`.
//
// Fails with `mln_gfx.Error_Kind.Invalid_Argument` for a texture of another size than the
// ring's, of another device or format than the first, or that isn't 2D with one mip level,
// layer and sample and allowing render targets, and with `mln_gfx.Error_Kind.Unsupported`
// for a format that the backend doesn't draw.
@(require_results)
borrowed_textures_check :: proc(self: ^Borrowed_Textures, device: ^Device) -> mln_gfx.Error {
	if len(self.textures) == 0 {
		return mln_gfx.error_invalid_argument("a ring needs at least one texture")
	}
	format := borrowed_textures_format(self)
	color, drawn := from_texture_format(format).?
	if !drawn || mln_gfx.texture_format_is_depth(color) {
		return mln_gfx.error_unsupportedf("the D3D12 target draws into no DXGI_FORMAT_%v", format)
	}
	for texture in self.textures {
		check_texture(texture, device, self.size, format, .ALLOW_RENDER_TARGET) or_return
	}
	depth_format, has_depth := borrowed_textures_depth_format(self).?
	if !has_depth {
		return nil
	}
	if len(self.depth_textures) != len(self.textures) {
		return mln_gfx.error_invalid_argument("a ring's depth textures must be one for each of its textures")
	}
	if _, known := depth_stencil_format(depth_format); !known {
		return mln_gfx.error_unsupported(
			"a ring's depth textures must be of DXGI_FORMAT_D24_UNORM_S8_UINT or DXGI_FORMAT_D32_FLOAT_S8X24_UINT",
		)
	}
	for texture in self.depth_textures {
		check_texture(texture, device, self.size, depth_format, .ALLOW_DEPTH_STENCIL) or_return
	}
	return nil
}

// Checks that `texture` is a 2D texture of `device`, `size` and `format`, with one mip
// level, layer and sample, that allows `flag`.
@(private = "file")
check_texture :: proc(
	texture: ^d3d12.IResource,
	device: ^Device,
	size: mln_gfx.Size,
	format: dxgi.FORMAT,
	flag: d3d12.RESOURCE_FLAG,
) -> mln_gfx.Error {
	owner: ^d3d12.IDevice
	_ = texture->GetDevice(d3d12.IDevice_UUID, (^rawptr)(&owner))
	defer com_release(&owner)
	if owner != device_device(device) {
		return mln_gfx.error_invalid_argument("the ring's textures must be of the session's D3D12 device")
	}
	desc: d3d12.RESOURCE_DESC
	texture->GetDesc(&desc)
	if desc.Dimension != .TEXTURE2D ||
	   desc.MipLevels != 1 ||
	   desc.DepthOrArraySize != 1 ||
	   desc.SampleDesc.Count != 1 {
		return mln_gfx.error_invalid_argument("each texture must be 2D with one mip level, one layer and one sample")
	}
	if desc.Width != u64(size.width) || desc.Height != size.height {
		return mln_gfx.error_invalid_argument("each texture's size must match the ring's physical size")
	}
	if desc.Format != format {
		return mln_gfx.error_invalid_argument("the ring's textures must share a format")
	}
	if flag not_in desc.Flags {
		return mln_gfx.error_invalid_argument(
			"each texture must allow render targets, and each depth texture depth-stencil views",
		)
	}
	return nil
}

// A constant, which `D3D12_RING_TABLE` embeds.
@(private = "file")
BORROWED_TEXTURES_TABLE :: mln_gfx.Ring_Textures_VTable(Borrowed_Textures, ^d3d12.IResource) {
	images = proc(textures: ^Borrowed_Textures) -> []^d3d12.IResource {
		return textures.textures[:]
	},
	same_image = proc(a, b: ^^d3d12.IResource) -> bool {
		return a^ == b^
	},
	size = proc(textures: ^Borrowed_Textures) -> mln_gfx.Size {
		return textures.size
	},
	has_depth = proc(textures: ^Borrowed_Textures) -> bool {
		return len(textures.depth_textures) > 0
	},
	destroy = borrowed_textures_destroy,
}

// The NT handle of `object`, a resource or a fence of `device`, which the caller closes.
@(private)
@(require_results)
share :: proc(
	device: ^d3d12.IDevice,
	object: ^d3d12.IDeviceChild,
) -> (
	handle: mln_gfx.Shared_Handle,
	code: win32.HRESULT,
) {
	raw: win32.HANDLE
	code = device->CreateSharedHandle(object, nil, win32.GENERIC_ALL, nil, &raw)
	return mln_gfx.Shared_Handle(uintptr(raw)), code
}

// Closes a handle of `share` and leaves zero. Zero is allowed.
@(private)
shared_handle_close :: proc(handle: ^mln_gfx.Shared_Handle) {
	if handle^ != 0 {
		win32.CloseHandle(win32.HANDLE(uintptr(handle^)))
		handle^ = 0
	}
}

// A fence that the device's queue signals and other devices and APIs open through its NT
// handle.
@(private = "file")
Shared_Fence :: struct {
	fence:  ^d3d12.IFence, // Owned: one reference.
	handle: mln_gfx.Shared_Handle, // Owned.
}

@(private = "file")
shared_fence_make :: proc(device: ^Device) -> (shared: Shared_Fence, err: mln_gfx.Error) {
	d3d := device_device(device)
	defer if err != nil {
		shared_fence_destroy(&shared)
	}
	native_error("CreateFence", d3d->CreateFence(0, {.SHARED}, d3d12.IFence_UUID, (^rawptr)(&shared.fence))) or_return
	code: win32.HRESULT
	shared.handle, code = share(d3d, shared.fence)
	native_error("Sharing a fence", code) or_return
	return shared, nil
}

@(private = "file")
shared_fence_destroy :: proc(self: ^Shared_Fence) {
	shared_handle_close(&self.handle)
	com_release(&self.fence)
}

// Frames drawn into the host's textures, each given back to the host. Make one with
// `mln_gfx.borrowed_target_make(d3d12_ring_type, ..)`; free it with
// `mln_gfx.borrowed_target_destroy`.
//
// The waits and signals are fences on the device's queue: the submit of the frame's first
// pass into a texture waits for the host's reads of it, and the frame's last submit signals
// the ring's fence. A host that submits its reads to the device's queue needs neither.
Borrowed_Target :: mln_gfx.Borrowed_Target(
	D3d12_Ring,
	Borrowed_Textures,
	^d3d12.IResource,
	D3d12_Ring_Wait,
	D3d12_Ring_Handed,
)

// A `Borrowed_Target`'s part on D3D12: the shared fence that its frames signal, for a fence
// producer, and the host's fences that it opened.
D3d12_Ring :: struct {
	device:      Device, // Owned.
	// The fence that frames signal, zero for another producer, and the value of the last
	// frame's signal.
	fence:       Shared_Fence, // Owned.
	fence_value: u64,
	// The host's fences, by their NT handles, opened once. Owned, with one reference to
	// each.
	host_fences: map[u64]^d3d12.IFence,
}

// A fence, and the value that the work to wait for reaches.
@(private)
D3d12_Ring_Wait :: struct {
	fence: ^d3d12.IFence, // Owned: one reference.
	value: u64,
}

// A frame hands the host nothing for the slot to keep, so no value of this is ever made.
@(private)
D3d12_Ring_Handed :: struct {}

// A constant, which exported_target_windows.odin's table embeds.
@(private)
D3D12_RING_TABLE :: mln_gfx.Ring_Backend_VTable(
	D3d12_Ring,
	Borrowed_Textures,
	^d3d12.IResource,
	D3d12_Ring_Wait,
	D3d12_Ring_Handed,
) {
	textures                    = BORROWED_TEXTURES_TABLE,
	make                        = d3d12_ring_make,
	check_replacement           = d3d12_ring_check_replacement,
	targets                     = d3d12_ring_targets,
	import_                     = d3d12_ring_import,
	wait_for                    = d3d12_ring_wait_for,
	wait_before_using           = d3d12_ring_wait_before_using,
	take_waits_into_next_submit = d3d12_ring_take_waits_into_next_submit,
	forget_waits                = d3d12_ring_forget_waits,
	signal_after_next_submit    = d3d12_ring_signal_after_next_submit,
	producer_sync               = d3d12_ring_producer_sync,
	destroy                     = d3d12_ring_destroy,
	destroy_wait                = d3d12_ring_wait_destroy,
}

@(private = "file", rodata)
d3d12_ring_table := D3D12_RING_TABLE

// The `mln_gfx.Ring_Backend` of `D3d12_Ring`, which `mln_gfx.borrowed_target_make` takes.
// Not written after start.
d3d12_ring_type := mln_gfx.Ring_Backend(
	D3d12_Ring,
	Borrowed_Textures,
	^d3d12.IResource,
	D3d12_Ring_Wait,
	D3d12_Ring_Handed,
) {
	vtable = &d3d12_ring_table,
}

// Fails as `borrowed_textures_check` does, with `mln_gfx.Error_Kind.Unsupported` for
// another producer kind than `borrowed_textures_sync_kinds`'s, and with
// `mln_gfx.Error_Kind.Failed` when the device makes no shared fence.
@(private = "file")
d3d12_ring_make :: proc(
	backend: ^mln_gfx.Renderer_Backend,
	textures: ^Borrowed_Textures,
	producer: mln_gfx.Sync_Kind,
) -> (
	ring: D3d12_Ring,
	err: mln_gfx.Error,
) {
	device := renderer_backend_device(container_of(backend, Renderer_Backend, "renderer_backend"))
	borrowed_textures_check(textures, device) or_return
	if producer not_in borrowed_textures_sync_kinds().producer {
		return {}, mln_gfx.error_unsupportedf("the D3D12 device can't hand frames over with %s", mln_gfx.sync_kind_debug_names[producer])
	}
	if producer == .D3d12_Fence {
		ring.fence = shared_fence_make(device) or_return
	}
	ring.device = device_clone(device)
	ring.host_fences = make(map[u64]^d3d12.IFence, context.allocator)
	return ring, nil
}

// The target's frames keep references of their own to the fences they signal and wait for.
@(private = "file")
d3d12_ring_destroy :: proc(self: ^D3d12_Ring) {
	for _, fence in self.host_fences {
		fence := fence
		com_release(&fence)
	}
	delete(self.host_fences)
	shared_fence_destroy(&self.fence)
	device_destroy(&self.device)
	self^ = {}
}

// Fails with `mln_gfx.Error_Kind.Unsupported` for another format, or depth textures of
// another format or where the ring has none, and as `borrowed_textures_check` does.
@(private = "file")
d3d12_ring_check_replacement :: proc(
	self: ^D3d12_Ring,
	current: ^Borrowed_Textures,
	next: ^Borrowed_Textures,
) -> mln_gfx.Error {
	if borrowed_textures_format(next) != borrowed_textures_format(current) {
		return mln_gfx.error_unsupported("a ring keeps its format")
	}
	if borrowed_textures_depth_format(next) != borrowed_textures_depth_format(current) {
		return mln_gfx.error_unsupported("a ring keeps its depth textures' format, or their lack")
	}
	return borrowed_textures_check(next, &self.device)
}

@(private = "file")
d3d12_ring_targets :: proc(
	gpu: ^mln_gfx.Gpu,
	textures: ^Borrowed_Textures,
) -> (
	formats: mln_gfx.Target_Formats,
	err: mln_gfx.Error,
) {
	formats.color = from_texture_format(borrowed_textures_format(textures))
	if depth, has_depth := borrowed_textures_depth_format(textures).?; has_depth {
		formats.depth_stencil = from_texture_format(depth)
	}
	if formats.depth_stencil == nil {
		// The depth and stencil texture of the target's own.
		formats.depth_stencil = .Depth24_Plus_Stencil8
	}
	return formats, nil
}

@(private = "file")
d3d12_ring_import :: proc(
	gpu: ^mln_gfx.Gpu,
	textures: ^Borrowed_Textures,
	slot: int,
	depth: bool,
) -> (
	texture: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	resources, state := textures.textures[:], textures.state
	if depth {
		resources, state = textures.depth_textures[:], textures.depth_state
	}
	if slot < 0 || slot >= len(resources) {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("the ring has no slot %d", slot))
	}
	return d3d12_gpu_import_texture(container_of(gpu, D3d12_Gpu, "gpu"), resources[slot], state)
}

// The host's fence whose NT handle is `handle`, opened once. The handle, which stays valid
// for the session's life, stays the host's. Borrowed: valid while `self` lives.
@(private = "file")
d3d12_ring_host_fence :: proc(self: ^D3d12_Ring, handle: u64) -> (fence: ^d3d12.IFence, err: mln_gfx.Error) {
	if opened, found := self.host_fences[handle]; found {
		return opened, nil
	}
	code := device_device(&self.device)->OpenSharedHandle(
		win32.HANDLE(uintptr(handle)),
		d3d12.IFence_UUID,
		(^rawptr)(&fence),
	)
	if code < 0 {
		return nil, mln_gfx.error_invalid_argumentf("the device can't open the host's fence: %s", hresult_text(code))
	}
	if fence == nil {
		return nil, mln_gfx.error_invalid_argument("the host's handle names no fence")
	}
	self.host_fences[handle] = fence
	return fence, nil
}

// Fails with `mln_gfx.Error_Kind.Invalid_Argument` for a fence's handle that the device
// can't open, which stays the host's, and with `mln_gfx.Error_Kind.Unsupported` for another
// kind than `borrowed_textures_sync_kinds`'s consumer kinds. Takes ownership of `consumer`.
@(private = "file")
d3d12_ring_wait_for :: proc(
	self: ^D3d12_Ring,
	gpu: ^mln_gfx.Gpu,
	consumer: mln_gfx.Consumer_Sync,
) -> (
	wait: Maybe(D3d12_Ring_Wait),
	err: mln_gfx.Error,
) {
	consumer := consumer
	defer mln_gfx.consumer_sync_destroy(&consumer)
	sync_ := consumer.sync
	#partial switch sync_.kind {
	case .Cpu_Complete, .Queue_Order:
		return nil, nil
	case .D3d12_Fence:
		fence := d3d12_ring_host_fence(self, sync_.handle) or_return
		return D3d12_Ring_Wait{com_clone(fence), sync_.value}, nil
	}
	return nil, mln_gfx.error_unsupportedf(
		"the D3D12 target waits for no %s",
		mln_gfx.sync_kind_debug_names[sync_.kind],
	)
}

@(private = "file")
d3d12_ring_wait_destroy :: proc(wait: ^D3d12_Ring_Wait) {
	com_release(&wait.fence)
	wait^ = {}
}

@(private = "file")
d3d12_ring_wait_before_using :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	wait: ^D3d12_Ring_Wait,
) -> mln_gfx.Gpu_Error {
	d3d12_gpu_wait_before_using(container_of(gpu, D3d12_Gpu, "gpu"), texture, wait.fence, wait.value)
	return nil
}

@(private = "file")
d3d12_ring_take_waits_into_next_submit :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) {
	d3d12_gpu_take_waits_into_next_submit(container_of(gpu, D3d12_Gpu, "gpu"), texture)
}

@(private = "file")
d3d12_ring_forget_waits :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> bool {
	return d3d12_gpu_forget_waits(container_of(gpu, D3d12_Gpu, "gpu"), texture)
}

@(private = "file")
d3d12_ring_signal_after_next_submit :: proc(self: ^D3d12_Ring, gpu: ^mln_gfx.Gpu) {
	if self.fence.fence != nil {
		self.fence_value += 1
		d3d12_gpu_signal_after_next_submit(container_of(gpu, D3d12_Gpu, "gpu"), self.fence.fence, self.fence_value)
	}
}

@(private = "file")
d3d12_ring_producer_sync :: proc(
	self: ^D3d12_Ring,
	gpu: ^mln_gfx.Gpu,
) -> (
	sync_: mln_gfx.Producer_Sync,
	handed: Maybe(D3d12_Ring_Handed),
	ok: bool,
) {
	if self.fence.fence == nil {
		return {}, nil, false
	}
	return mln_gfx.Producer_Sync_D3d12_Fence{self.fence.handle, self.fence_value}, nil, true
}
