package mln_ffi_c

@(require) import "base:runtime" // feature: d3d12
@(require) import "core:fmt" // feature: d3d12
@(require) import "core:strings" // feature: d3d12
@(require) import win32 "core:sys/windows" // feature: d3d12
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_engine "mln:engine" // feature: d3d12
@(require) import mln_gfx "mln:gfx" // feature: d3d12
@(require) import "vendor:directx/d3d12" // feature: d3d12
@(require) import "vendor:directx/dxgi" // feature: d3d12

// The Direct3D 12 objects that the C API takes and gives.

when BACKEND_D3D12 {
	// The interface `T`, whose ID is `uuid`, of `object`: a new reference, or nil
	// where the object has none.
	//
	// `object` is a live COM object.
	@(private = "file", require_results)
	com_query :: proc(object: rawptr, $T: typeid, uuid: ^win32.IID) -> ^T {
		found: ^T
		if (^win32.IUnknown)(object)->QueryInterface(uuid, (^rawptr)(&found)) < 0 {
			return nil
		}
		return found
	}

	// Lets go of a reference. Nil is allowed.
	@(private = "file")
	com_release :: proc(object: ^$T) {
		if object != nil {
			(^win32.IUnknown)(object)->Release()
		}
	}

	// The system's message for `code`, if it has one, and the code. In temp
	// memory.
	@(private = "file", require_results)
	hresult_text :: proc(code: win32.HRESULT) -> string {
		buffer: [512]u16
		length := win32.FormatMessageW(
			win32.FORMAT_MESSAGE_FROM_SYSTEM | win32.FORMAT_MESSAGE_IGNORE_INSERTS,
			nil,
			u32(code),
			0,
			raw_data(&buffer),
			len(buffer),
			nil,
		)
		message, _ := win32.utf16_to_utf8(buffer[:length], context.temp_allocator)
		message = strings.trim_right_space(message)
		if message == "" {
			return fmt.tprintf("0x%08X", u32(code))
		}
		return fmt.tprintf("%s (0x%08X)", message, u32(code))
	}

	// The host's D3D12 device and direct queue, which the device keeps references
	// to. Free it with `mln_d3d12.device_destroy`.
	//
	// Both are live COM objects.
	@(private, require_results)
	d3d12_device_wrap :: proc(device: rawptr, command_queue: rawptr) -> (wrapped: mln_d3d12.Device, err: Error) {
		d3d := com_query(device, d3d12.IDevice, d3d12.IDevice_UUID)
		defer com_release(d3d)
		queue_ := com_query(command_queue, d3d12.ICommandQueue, d3d12.ICommandQueue_UUID)
		defer com_release(queue_)
		if d3d == nil || queue_ == nil {
			return {}, error_invalid_argument("mln_d3d12_device_descriptor names no ID3D12Device and ID3D12CommandQueue")
		}
		made, made_err := mln_d3d12.device_wrap(d3d, queue_)
		return made, error_from_error(made_err)
	}

	// A ring of `textures` and `depth`, the host's live `ID3D12Resource`s, each in
	// its state, which the ring takes references to. Returns memory from
	// `allocator`; free it with `mln_engine.borrowed_ring_destroy`.
	@(private, require_results)
	d3d12_borrowed_ring :: proc(
		textures: []rawptr,
		depth: []rawptr,
		physical: mln_gfx.Size,
		state: u32,
		depth_state: u32,
		allocator: runtime.Allocator,
	) -> mln_engine.Borrowed_Ring {
		resources :: proc(pointers: []rawptr, allocator: runtime.Allocator) -> [dynamic]^d3d12.IResource {
			list := make([dynamic]^d3d12.IResource, 0, len(pointers), allocator)
			for pointer in pointers {
				mln_d3d12.borrowed_textures_append(&list, (^d3d12.IResource)(pointer))
			}
			return list
		}
		return mln_engine.borrowed_ring_d3d12(
			{
				textures = resources(textures, allocator),
				size = physical,
				state = transmute(d3d12.RESOURCE_STATES)state,
				depth_textures = resources(depth, allocator),
				depth_state = transmute(d3d12.RESOURCE_STATES)depth_state,
			},
		)
	}

	// The native objects of `image` as `kind` names them, borrowed from it; not
	// `ok` for a kind that it has no backing of.
	@(private, require_results)
	d3d12_texture_info_data :: proc(
		image: ^mln_d3d12.Allocated_Image,
		kind: mln_gpu_texture_kind,
	) -> (
		data: mln_gpu_texture_data,
		ok: bool,
	) {
		#partial switch kind {
		case .D3D12:
			data.d3d12 = {
				resource      = mln_d3d12.allocated_image_resource(image),
				format        = u32(dxgi.FORMAT.R8G8B8A8_UNORM),
				initial_state = transmute(u32)d3d12.RESOURCE_STATE_COMMON,
			}
			return data, true
		case .DXGI_SHARED_TEXTURE:
			shared := mln_d3d12.allocated_image_export(image) or_return
			data.dxgi_shared_texture = {
				format = shared.format,
				handle = rawptr(uintptr(u64(shared.handle))),
			}
			return data, true
		}
		return {}, false
	}

	// What a copy from the producer's texture waits for: a fence that the caller
	// releases, or nil.
	//
	// The handle of a `D3D12_FENCE` is the shared NT handle of an `ID3D12Fence`.
	@(private = "file", require_results)
	open_d3d12_ready :: proc(
		device: ^d3d12.IDevice,
		ready: Maybe(mln_gpu_sync),
	) -> (
		waits_for: Maybe(mln_d3d12.D3d12_Ready),
		err: Error,
	) {
		s, waits := ready.?
		if !waits || s.kind == .QUEUE_ORDER {
			return nil, nil
		}
		if s.kind != .D3D12_FENCE {
			return nil, unsupported_sync()
		}
		fence: ^d3d12.IFence
		code := device->OpenSharedHandle(win32.HANDLE(uintptr(s.handle)), d3d12.IFence_UUID, (^rawptr)(&fence))
		if code < 0 {
			return nil, error_invalid_argumentf(
				"ready_sync could not open D3D12 shared fence handle: %s",
				hresult_text(code),
			)
		}
		if fence == nil {
			return nil, error_invalid_argument("ready_sync did not resolve to an ID3D12Fence")
		}
		return mln_d3d12.D3d12_Ready{fence = fence, value = s.value}, nil
	}

	@(private = "file")
	ready_release :: proc(ready: Maybe(mln_d3d12.D3d12_Ready)) {
		if held, waits := ready.?; waits {
			com_release(held.fence)
		}
	}

	// A frame of the library's `image`, whose storage the frame shares. Returns
	// memory from `allocator`, which any thread may free to.
	@(private, require_results)
	build_d3d12_texture :: proc(
		image: ^mln_d3d12.Allocated_Image,
		ready: Maybe(mln_gpu_sync),
		allocator := context.allocator,
	) -> (
		source: ^mln_gfx.Gpu_Image,
		size: mln_gfx.Size,
		err: Error,
	) {
		device := mln_d3d12.device_device(mln_d3d12.allocated_image_device(image))
		waits_for := open_d3d12_ready(device, ready) or_return
		defer ready_release(waits_for)
		source = mln_d3d12.allocated_image_as_frame(image, d3d12.RESOURCE_STATE_COMMON, waits_for, allocator)
		return source, image.size, nil
	}

	// `frame` names nil or a live `ID3D12Resource`, which the image takes a
	// reference to. Returns memory from `allocator`, which any thread may free to.
	@(private, require_results)
	build_d3d12_image :: proc(
		frame: mln_d3d12_image_frame,
		ready: Maybe(mln_gpu_sync),
		allocator := context.allocator,
	) -> (
		source: ^mln_gfx.Gpu_Image,
		size: mln_gfx.Size,
		err: Error,
	) {
		if frame.resource == nil {
			return nil, {}, error_invalid_argument("mln_d3d12_image_frame.resource must not be null")
		}
		resource := com_query(frame.resource, d3d12.IResource, d3d12.IResource_UUID)
		if resource == nil {
			return nil, {}, error_invalid_argument("mln_d3d12_image_frame.resource is no ID3D12Resource")
		}
		defer com_release(resource)
		desc: d3d12.RESOURCE_DESC
		resource->GetDesc(&desc)
		if desc.Dimension != .TEXTURE2D || desc.Format != .R8G8B8A8_UNORM || desc.SampleDesc.Count != 1 {
			return nil, {}, error_invalid_argument("expected a single-sample 2D DXGI_FORMAT_R8G8B8A8_UNORM ID3D12Resource")
		}
		if desc.Width > u64(max(u32)) {
			return nil, {}, error_invalid_argument("D3D12 resource width overflows u32")
		}
		size = {u32(desc.Width), desc.Height}
		if mln_gfx.size_is_empty(size) {
			return nil, {}, error_invalid_argument("D3D12 resource dimensions must be positive")
		}
		waits_for: Maybe(mln_d3d12.D3d12_Ready)
		defer ready_release(waits_for)
		if s, waits := ready.?; waits && s.kind == .D3D12_FENCE {
			device: ^d3d12.IDevice
			code := resource->GetDevice(d3d12.IDevice_UUID, (^rawptr)(&device))
			if code < 0 {
				return nil, {}, error_makef(.Failed, "reading ID3D12Device from resource failed: %s", hresult_text(code))
			}
			if device == nil {
				return nil, {}, error_make(.Failed, "ID3D12Resource returned no ID3D12Device")
			}
			defer com_release(device)
			waits_for = open_d3d12_ready(device, ready) or_return
		} else if waits && s.kind != .QUEUE_ORDER {
			return nil, {}, unsupported_sync()
		}
		image := mln_d3d12.d3d12_image_make(resource)
		image.state = transmute(d3d12.RESOURCE_STATES)frame.state
		if held, waits := waits_for.?; waits {
			mln_d3d12.d3d12_image_wait_for(&image, held.fence, held.value)
		}
		return mln_d3d12.d3d12_image_publish(image, allocator), size, nil
	}
}
