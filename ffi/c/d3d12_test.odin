#+build windows
#+test
#+private file
package mln_ffi_c

// D3D12 through the C API: the library's device and one that wraps the host's,
// a ring of the host's textures that the host reads back on the device's
// queue, an exported ring of shared textures, a composition swap chain that a
// DirectComposition visual shows, and a custom layer's pass. And the DXGI
// textures of a Vulkan device's exported ring.

import "core:fmt"
@(require) import "core:slice" // feature: plugins
@(require) import "core:sync" // feature: plugins
import win32 "core:sys/windows"
import "core:testing"
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import "mln:support" // feature: plugins
import "mln:support/testkit"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

EXPECTED_BACKGROUND :: [4]u8{255, 0, 0, 255} when FEATURE_LAYER_BACKGROUND else [4]u8{0, 0, 0, 0}
// The ring's size, in pixels at a scale factor of 1: 64 pixels of 4 bytes make a
// row of D3D12's 256-byte row pitch.
WIDTH :: 64
HEIGHT :: 48
STYLE :: `{"version":8,"sources":{},"layers":[{"id":"bg","type":"background","paint":{"background-color":"red"}}]}`

// Releases a reference to a COM object and leaves nil. Nil is allowed.
com_release :: proc(object: ^^$T) {
	if object^ != nil {
		(^win32.IUnknown)(object^)->Release()
		object^ = nil
	}
}

// Fails the test for a failed call.
expect_call :: proc(code: win32.HRESULT, loc := #caller_location) {
	fmt.assertf(code >= 0, "HRESULT 0x%08x", u32(code), loc = loc)
}

// Fails the test for another status than `.OK`.
expect_ok :: proc(status_: mln_status, loc := #caller_location) {
	fmt.assertf(status_ == .OK, "%v", status_, loc = loc)
}

red_map :: proc(runtime_: mln_runtime_, loc := #caller_location) -> mln_map {
	options := tests_options(1.0)
	map_ := create_map(runtime_, &options, loc)
	styled := waiter_make()
	style := style_text(STYLE)
	expect_ok(_export_mln_map_set_style(map_, &style, &styled.descriptor, nil), loc)
	expect_ok(waiter_status(styled, loc), loc)
	return map_
}

// Attaches `target` to `map_` on `device`, handing frames over with `producer`
// sync.
attach :: proc(
	map_: mln_map,
	target: mln_render_target,
	device: mln_gpu_device,
	producer: mln_gpu_sync_kind_flags = {},
	driver: mln_render_driver_kind = .CORE_WORKER,
) -> mln_status {
	target := target
	attached := waiter_make()
	options := tests_attach_options()
	options.producer_sync_kinds = producer
	options.driver = driver
	status_ := _export_mln_map_attach_target(map_, &target, device, &options, &attached.descriptor, nil)
	if status_ != .OK {
		waiter_unused(attached)
		return status_
	}
	return waiter_status(attached)
}

// Renders a forced frame of `map_` and acquires it.
render_and_acquire :: proc(map_: mln_map, token: u64, loc := #caller_location) -> (frame: mln_acquired_frame) {
	expect_ok(demand(map_, {.FORCE}, token), loc)
	disposition := wait_for_result(map_, loc).disposition
	fmt.assertf(disposition == .RENDERED, "%v", disposition, loc = loc)
	expect_ok(_export_mln_map_acquire_frame(map_, &frame, nil), loc)
	return frame
}

// `err` is `.OK` on success.
texture_of :: proc(
	frame: mln_acquired_frame,
	kind: mln_acquired_frame_texture_kind,
) -> (
	data: mln_acquired_frame_texture_data,
	err: mln_status,
) {
	texture := sized(mln_acquired_frame_texture)
	err = _export_mln_acquired_frame_get_texture(frame, kind, &texture, nil)
	return texture.data, err
}

frame_info :: proc(frame: mln_acquired_frame, loc := #caller_location) -> mln_acquired_frame_info {
	info := sized(mln_acquired_frame_info)
	expect_ok(_export_mln_acquired_frame_get_info(frame, &info, nil), loc)
	return info
}

producer_sync :: proc(frame: mln_acquired_frame, loc := #caller_location) -> mln_gpu_sync {
	sync_ := sized(mln_gpu_sync)
	expect_ok(_export_mln_acquired_frame_get_producer_sync(frame, &sync_, nil), loc)
	return sync_
}

// Releases `frame`, whose reads are done by `kind`, which names no object.
release_frame :: proc(frame: mln_acquired_frame, kind: mln_gpu_sync_kind, loc := #caller_location) {
	done := sized(mln_gpu_sync)
	done.kind = kind
	expect_ok(_export_mln_acquired_frame_release(frame, &done, nil), loc)
}

// A target of three textures that a DXGI handle shares.
dxgi_ring :: proc(width, height: u32, kinds: mln_gpu_export_kind_flags) -> mln_render_target {
	target := sized(mln_render_target)
	target.kind = .EXPORTED_RING
	target.data.exported_ring = {
		logical_size = {width = width, height = height},
		texture_count = 3,
		export_kinds = kinds,
	}
	return target
}

// An exported ring on a Vulkan device that shares D3D11 textures hands each
// frame's texture over through the DXGI getter alone.
@(test)
acquired_frame__tests__a_dxgi_ring_frame_has_its_shared_texture :: proc(t: ^testing.T) {
	testkit.begin(t)
	device, has_vulkan := create_device(.VULKAN)
	if !has_vulkan {
		testkit.require_vulkan(t, true, "no Vulkan device")
		return
	}
	capabilities_ := sized(mln_gpu_device_capabilities)
	expect_ok(_export_mln_gpu_device_get_capabilities(device, &capabilities_, nil))
	if .DXGI_SHARED_HANDLE not_in capabilities_.export_kinds {
		tests_dispose(device)
		fmt.eprintln("skipped: the Vulkan device shares no D3D11 textures")
		return
	}

	runtime_ := create()
	map_ := red_map(runtime_)
	status_ := attach(map_, dxgi_ring(32, 16, {.DXGI_SHARED_HANDLE, .OPAQUE_FD}), device)
	tests_dispose(device)
	expect_ok(status_)
	render_capabilities := sized(mln_render_capabilities)
	expect_ok(_export_mln_map_get_render_capabilities(map_, &render_capabilities, nil))
	testing.expect_value(t, render_capabilities.export_kind, mln_gpu_export_kind.DXGI_SHARED_HANDLE)

	for token in u64(1) ..= 4 {
		frame := render_and_acquire(map_, token)
		data, err := texture_of(frame, .DXGI_SHARED_TEXTURE)
		testing.expect_value(t, err, mln_status.OK)
		shared := data.dxgi_shared_texture
		testing.expect_value(t, shared.format, u32(dxgi.FORMAT.B8G8R8A8_UNORM))
		testing.expect(t, shared.handle != nil)
		info := frame_info(frame)
		testing.expect_value(t, [2]u32{info.width, info.height}, [2]u32{32, 16})
		testing.expect(t, info.slot < 3)
		_, err = texture_of(frame, .OPAQUE_FD)
		testing.expect_value(t, err, mln_status.UNSUPPORTED)
		release_frame(frame, .CPU_COMPLETE)
	}
	release_map(map_)
	release(runtime_)
}

when BACKEND_D3D12 {
	// A library device on D3D12, or not `ok` where the machine has none.
	d3d12_device :: proc() -> (device: mln_gpu_device, ok: bool) {
		device, ok = create_device(.D3D12)
		if !ok {
			fmt.eprintln("skipped: no D3D12 device")
		}
		return
	}

	// The D3D12 device and queue of a library device: new references, which the
	// caller releases.
	d3d12_objects :: proc(
		device: mln_gpu_device,
		loc := #caller_location,
	) -> (
		d3d: ^d3d12.IDevice,
		queue_: ^d3d12.ICommandQueue,
	) {
		result := sized(mln_gpu_device_native_context)
		expect_ok(_export_mln_gpu_device_get_native_context(device, &result, nil), loc)
		fmt.assertf(result.kind == .D3D12, "%v", result.kind, loc = loc)
		// The variant that `kind` names.
		objects := result.data.d3d12
		(^win32.IUnknown)(objects.device)->AddRef()
		(^win32.IUnknown)(objects.command_queue)->AddRef()
		return (^d3d12.IDevice)(objects.device), (^d3d12.ICommandQueue)(objects.command_queue)
	}

	// A committed resource of `desc` in a heap of `heap`, made in `state`.
	d3d12_resource :: proc(
		device: ^d3d12.IDevice,
		heap: d3d12.HEAP_TYPE,
		desc: d3d12.RESOURCE_DESC,
		state: d3d12.RESOURCE_STATES,
		loc := #caller_location,
	) -> (
		resource: ^d3d12.IResource,
	) {
		desc := desc
		properties := d3d12.HEAP_PROPERTIES {
			Type = heap,
		}
		expect_call(
			device->CreateCommittedResource(
				&properties,
				{},
				&desc,
				state,
				nil,
				d3d12.IResource_UUID,
				(^rawptr)(&resource),
			),
			loc,
		)
		return resource
	}

	// A render target texture of the ring's size, in the common state.
	ring_texture :: proc(device: ^d3d12.IDevice, loc := #caller_location) -> ^d3d12.IResource {
		desc := d3d12.RESOURCE_DESC {
			Dimension = .TEXTURE2D,
			Width = WIDTH,
			Height = HEIGHT,
			DepthOrArraySize = 1,
			MipLevels = 1,
			Format = .R8G8B8A8_UNORM,
			SampleDesc = {Count = 1},
			Layout = .UNKNOWN,
			Flags = {.ALLOW_RENDER_TARGET},
		}
		return d3d12_resource(device, .DEFAULT, desc, d3d12.RESOURCE_STATE_COMMON, loc)
	}

	// The center pixel of `texture`, which the host copies on `queue_` once the
	// queue reaches `wait_value` of `wait`, if there is one, and the CPU reads.
	//
	// The texture rests in the common state, which a copy promotes from and
	// decays back to.
	center_pixel :: proc(
		device: ^d3d12.IDevice,
		queue_: ^d3d12.ICommandQueue,
		texture: ^d3d12.IResource,
		wait: ^d3d12.IFence = nil,
		wait_value: u64 = 0,
		loc := #caller_location,
	) -> (
		pixel_: [4]u8,
	) {
		ROW_PITCH :: WIDTH * 4
		readback := d3d12_resource(
			device,
			.READBACK,
			{
				Dimension = .BUFFER,
				Width = ROW_PITCH * HEIGHT,
				Height = 1,
				DepthOrArraySize = 1,
				MipLevels = 1,
				SampleDesc = {Count = 1},
				Layout = .ROW_MAJOR,
			},
			{.COPY_DEST},
			loc,
		)
		defer com_release(&readback)
		desc: d3d12.RESOURCE_DESC
		texture->GetDesc(&desc)
		to := d3d12.TEXTURE_COPY_LOCATION {
			pResource = readback,
			Type      = .PLACED_FOOTPRINT,
		}
		to.PlacedFootprint.Footprint = {
			Format   = desc.Format,
			Width    = WIDTH,
			Height   = HEIGHT,
			Depth    = 1,
			RowPitch = ROW_PITCH,
		}
		from := d3d12.TEXTURE_COPY_LOCATION {
			pResource = texture,
			Type      = .SUBRESOURCE_INDEX,
		}
		allocator: ^d3d12.ICommandAllocator
		defer com_release(&allocator)
		expect_call(device->CreateCommandAllocator(.DIRECT, d3d12.ICommandAllocator_UUID, (^rawptr)(&allocator)), loc)
		list: ^d3d12.IGraphicsCommandList
		defer com_release(&list)
		expect_call(
			device->CreateCommandList(0, .DIRECT, allocator, nil, d3d12.IGraphicsCommandList_UUID, (^rawptr)(&list)),
			loc,
		)
		list->CopyTextureRegion(&to, 0, 0, 0, &from, nil)
		expect_call(list->Close(), loc)
		if wait != nil {
			expect_call(queue_->Wait(wait, wait_value), loc)
		}
		lists := [1]^d3d12.ICommandList{list}
		queue_->ExecuteCommandLists(len(lists), raw_data(&lists))
		done: ^d3d12.IFence
		defer com_release(&done)
		expect_call(device->CreateFence(0, {}, d3d12.IFence_UUID, (^rawptr)(&done)), loc)
		expect_call(queue_->Signal(done, 1), loc)
		// Without an event, the call returns once the fence reaches the value.
		expect_call(done->SetEventOnCompletion(1, nil), loc)
		data: rawptr
		expect_call(readback->Map(0, nil, &data), loc)
		copy(pixel_[:], ([^]u8)(data)[HEIGHT / 2 * ROW_PITCH + WIDTH / 2 * 4:][:4])
		readback->Unmap(0, nil)
		return pixel_
	}

	// A library D3D12 device reports its backend, targets and sync kinds, and its
	// D3D12 objects.
	@(test)
	d3d12_tests__a_d3d12_device_reports_its_targets_and_objects :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect(t, .D3D12 in library_capabilities().render_backends)
		device, has_d3d12 := d3d12_device()
		if !has_d3d12 do return
		capabilities_ := sized(mln_gpu_device_capabilities)
		expect_ok(_export_mln_gpu_device_get_capabilities(device, &capabilities_, nil))
		testing.expect_value(t, capabilities_.backend, mln_render_backend.D3D12)
		for kind in ([?]mln_render_target_kind_flags{{.OFFSCREEN}, {.WIN32_WINDOW}, {.D3D12_BORROWED_TEXTURES}, {.D3D12_COMPOSITION}, {.EXPORTED_RING}}) {
			testing.expectf(t, kind <= capabilities_.target_kinds, "%v of %v", kind, capabilities_.target_kinds)
		}
		testing.expect_value(t, capabilities_.export_kinds, mln_gpu_export_kind_flags{.DXGI_SHARED_HANDLE})
		testing.expect(t, mln_gpu_sync_kind_flags{.D3D12_FENCE, .QUEUE_ORDER} <= capabilities_.sync_kinds)
		testing.expect_value(
			t,
			capabilities_.depth_stencil_formats,
			mln_depth_stencil_format_flags{.DEPTH24_STENCIL8, .DEPTH32_FLOAT_STENCIL8},
		)
		d3d, queue_ := d3d12_objects(device)
		desc: d3d12.COMMAND_QUEUE_DESC
		queue_->GetDesc(&desc)
		testing.expect_value(t, desc.Type, d3d12.COMMAND_LIST_TYPE.DIRECT)
		com_release(&queue_)
		com_release(&d3d)
		tests_dispose(device)
	}

	// A device that wraps the host's D3D12 device and direct queue renders on
	// them; a queue that isn't a direct one, or no queue, wraps nothing.
	@(test)
	d3d12_tests__a_wrapped_d3d12_device_renders_on_the_hosts_queue :: proc(t: ^testing.T) {
		testkit.begin(t)
		library, has_d3d12 := d3d12_device()
		if !has_d3d12 do return
		d3d, queue_ := d3d12_objects(library)
		defer com_release(&d3d)
		defer com_release(&queue_)
		tests_dispose(library)
		wrap :: proc(device: rawptr, command_queue: rawptr) -> (wrapped: mln_gpu_device, status_: mln_status) {
			descriptor := sized(mln_gpu_device_descriptor)
			descriptor.kind = .D3D12
			descriptor.data.d3d12 = {
				device        = device,
				command_queue = command_queue,
			}
			status_ = _export_mln_gpu_device_wrap(&descriptor, &wrapped, nil)
			return wrapped, status_
		}
		_, status_ := wrap(d3d, nil)
		testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)
		compute_desc := d3d12.COMMAND_QUEUE_DESC {
			Type = .COMPUTE,
		}
		compute: ^d3d12.ICommandQueue
		expect_call(d3d->CreateCommandQueue(&compute_desc, d3d12.ICommandQueue_UUID, (^rawptr)(&compute)))
		defer com_release(&compute)
		_, status_ = wrap(d3d, compute)
		testing.expect_value(t, status_, mln_status.UNSUPPORTED)
		// A queue that is no D3D12 queue at all.
		_, status_ = wrap(d3d, d3d)
		testing.expect_value(t, status_, mln_status.INVALID_ARGUMENT)

		device: mln_gpu_device
		device, status_ = wrap(d3d, queue_)
		expect_ok(status_)
		wrapped_device, wrapped_queue := d3d12_objects(device)
		testing.expect_value(t, wrapped_device, d3d)
		testing.expect_value(t, wrapped_queue, queue_)
		com_release(&wrapped_queue)
		com_release(&wrapped_device)
		runtime_ := create()
		map_ := red_map(runtime_)
		status_ = attach(map_, offscreen_target(WIDTH, HEIGHT), device)
		tests_dispose(device)
		expect_ok(status_)
		expect_ok(demand(map_, {.FORCE}, 1))
		testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED)
		read := read_pixel(map_)
		testing.expect_value(t, read.status, mln_status.OK)
		testing.expect_value(
			t,
			read.readback.? or_else {},
			Readback_Pixel{width = WIDTH, height = HEIGHT, color = EXPECTED_BACKGROUND},
		)
		release_map(map_)
		release(runtime_)
	}

	// A ring of the host's D3D12 textures hands each frame over with the session's
	// shared fence, which the host's queue waits for before it copies the texture,
	// and names the texture through the D3D12 getter alone. A ring of textures in
	// queue order needs no fence.
	@(test)
	d3d12_tests__a_d3d12_ring_hands_frames_to_the_host :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, has_d3d12 := d3d12_device()
		if !has_d3d12 do return
		d3d, queue_ := d3d12_objects(device)
		defer com_release(&d3d)
		defer com_release(&queue_)
		textures := [2]^d3d12.IResource{ring_texture(d3d), ring_texture(d3d)}
		defer for &texture in textures {
			com_release(&texture)
		}
		entries := [2]rawptr{textures[0], textures[1]}
		target := sized(mln_render_target)
		target.kind = .D3D12_BORROWED_TEXTURES
		target.data.d3d12_borrowed_textures = {
			logical_size = {width = WIDTH, height = HEIGHT},
			physical_width = WIDTH,
			physical_height = HEIGHT,
			textures = raw_data(&entries),
			texture_count = len(entries),
			state = transmute(u32)d3d12.RESOURCE_STATE_COMMON,
		}
		runtime_ := create()
		map_ := red_map(runtime_)
		// A ring renders on the device of its textures.
		testing.expect_value(t, attach(map_, target, NULL), mln_status.UNSUPPORTED)
		for kind in ([?]mln_gpu_sync_kind{.D3D12_FENCE, .QUEUE_ORDER}) {
			producer := mln_gpu_sync_kind_flags{.D3D12_FENCE} if kind == .D3D12_FENCE else {.QUEUE_ORDER}
			expect_ok(attach(map_, target, device, producer))
			for token in u64(1) ..= 3 {
				frame := render_and_acquire(map_, token)
				data, err := texture_of(frame, .D3D12)
				testing.expect_value(t, err, mln_status.OK)
				texture := data.d3d12
				info := frame_info(frame)
				testing.expect_value(t, [2]u32{info.width, info.height}, [2]u32{WIDTH, HEIGHT})
				resource := textures[info.slot]
				testing.expect_value(t, texture.resource, resource)
				testing.expect_value(t, texture.device, d3d)
				testing.expect_value(t, texture.format, u32(dxgi.FORMAT.R8G8B8A8_UNORM))
				testing.expect_value(t, texture.state, transmute(u32)d3d12.RESOURCE_STATE_COMMON)
				testing.expect(t, texture.depth_resource == nil)
				_, err = texture_of(frame, .VULKAN)
				testing.expect_value(t, err, mln_status.UNSUPPORTED)
				sync_ := producer_sync(frame)
				testing.expect_value(t, sync_.kind, kind)
				pixel_: [4]u8
				if kind == .D3D12_FENCE {
					// The target's live NT handle, which the call doesn't take.
					handle := win32.HANDLE(uintptr(sync_.handle))
					fence: ^d3d12.IFence
					expect_call(d3d->OpenSharedHandle(handle, d3d12.IFence_UUID, (^rawptr)(&fence)))
					pixel_ = center_pixel(d3d, queue_, resource, fence, sync_.value)
					com_release(&fence)
				} else {
					pixel_ = center_pixel(d3d, queue_, resource)
				}
				testing.expect_value(t, pixel_, EXPECTED_BACKGROUND)
				release_frame(frame, .CPU_COMPLETE)
			}
			detach_target(map_)
		}
		tests_dispose(device)
		release_map(map_)
		release(runtime_)
	}

	// An exported ring on a D3D12 device shares its textures through DXGI shared
	// handles, and names each on the device through the D3D12 getter.
	@(test)
	d3d12_tests__a_d3d12_exported_ring_frame_has_its_shared_texture_and_resource :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, has_d3d12 := d3d12_device()
		if !has_d3d12 do return
		runtime_ := create()
		map_ := red_map(runtime_)
		status_ := attach(map_, dxgi_ring(32, 16, {.DXGI_SHARED_HANDLE}), device, {.D3D12_FENCE})
		tests_dispose(device)
		expect_ok(status_)
		BGRA8 :: u32(dxgi.FORMAT.B8G8R8A8_UNORM)
		for token in u64(1) ..= 4 {
			frame := render_and_acquire(map_, token)
			data, err := texture_of(frame, .DXGI_SHARED_TEXTURE)
			testing.expect_value(t, err, mln_status.OK)
			shared := data.dxgi_shared_texture
			info := frame_info(frame)
			testing.expect_value(t, [3]u32{info.width, info.height, shared.format}, [3]u32{32, 16, BGRA8})
			testing.expect(t, shared.handle != nil)
			data, err = texture_of(frame, .D3D12)
			testing.expect_value(t, err, mln_status.OK)
			texture := data.d3d12
			testing.expect(t, texture.resource != nil && texture.device != nil)
			testing.expect_value(t, texture.format, BGRA8)
			testing.expect_value(t, texture.state, transmute(u32)d3d12.RESOURCE_STATE_COMMON)
			testing.expect_value(t, producer_sync(frame).kind, mln_gpu_sync_kind.D3D12_FENCE)
			release_frame(frame, .CPU_COMPLETE)
		}
		release_map(map_)
		release(runtime_)
	}

	// An exported ring on a D3D12 device can hand frames over in queue order, so a
	// host submitting reads to the device's direct queue needs no fence.
	@(test)
	d3d12_tests__a_d3d12_exported_ring_hands_frames_over_in_queue_order :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, has_d3d12 := d3d12_device()
		if !has_d3d12 do return
		d3d, queue_ := d3d12_objects(device)
		defer com_release(&d3d)
		defer com_release(&queue_)
		runtime_ := create()
		map_ := red_map(runtime_)
		status_ := attach(map_, dxgi_ring(WIDTH, HEIGHT, {.DXGI_SHARED_HANDLE}), device, {.QUEUE_ORDER})
		tests_dispose(device)
		expect_ok(status_)
		for token in u64(1) ..= 4 {
			frame := render_and_acquire(map_, token)
			data, err := texture_of(frame, .D3D12)
			testing.expect_value(t, err, mln_status.OK)
			testing.expect_value(t, producer_sync(frame).kind, mln_gpu_sync_kind.QUEUE_ORDER)
			// The acquired frame's live ID3D12Resource (BGRA8).
			resource := (^d3d12.IResource)(data.d3d12.resource)
			testing.expect_value(t, center_pixel(d3d, queue_, resource), EXPECTED_BACKGROUND.bgra)
			release_frame(frame, .QUEUE_ORDER)
		}
		release_map(map_)
		release(runtime_)
	}

	foreign import dcomp "system:dcomp.lib"

	@(default_calling_convention = "system")
	foreign dcomp {
		DCompositionCreateDevice2 :: proc(rendering_device: ^win32.IUnknown, riid: ^win32.IID, device: ^rawptr) -> win32.HRESULT ---
	}

	// `IDCompositionDesktopDevice`, as far as its `CreateTargetForHwnd`.
	Desktop_Device :: struct #raw_union {
		#subtype unknown: win32.IUnknown,
		using vtable:     ^Desktop_Device_VTable,
	}

	Desktop_Device_VTable :: struct {
		using unknown_vtable: win32.IUnknown_VTable,
		Commit:               proc "system" (this: ^Desktop_Device) -> win32.HRESULT,
		_:                    [2]rawptr,
		CreateVisual:         proc "system" (this: ^Desktop_Device, visual: ^^win32.IUnknown) -> win32.HRESULT,
		// The surfaces, transforms, clip and animation.
		_:                    [17]rawptr,
		CreateTargetForHwnd:  proc "system" (
			this: ^Desktop_Device,
			hwnd: win32.HWND,
			topmost: win32.BOOL,
			target: ^^Composition_Target,
		) -> win32.HRESULT,
	}

	// `IDCompositionTarget`.
	Composition_Target :: struct #raw_union {
		#subtype unknown: win32.IUnknown,
		using vtable:     ^Composition_Target_VTable,
	}

	Composition_Target_VTable :: struct {
		using unknown_vtable: win32.IUnknown_VTable,
		SetRoot:              proc "system" (this: ^Composition_Target, visual: ^win32.IUnknown) -> win32.HRESULT,
	}

	@(rodata)
	desktop_device_uuid := win32.IID{0x5f4633fe, 0x1e08, 0x4cb8, {0x8c, 0x75, 0xce, 0x24, 0x33, 0x3f, 0x56, 0x02}}

	// A shown window of the host's, which the test's thread handles the messages
	// of. Close it with `host_window_close` on that thread.
	host_window_open :: proc(loc := #caller_location) -> win32.HWND {
		instance := win32.HINSTANCE(win32.GetModuleHandleW(nil))
		class := win32.WNDCLASSEXW {
			cbSize        = size_of(win32.WNDCLASSEXW),
			lpfnWndProc   = win32.DefWindowProcW,
			hInstance     = instance,
			lpszClassName = "mln_c_d3d12_test",
		}
		// The class may already be registered.
		win32.RegisterClassExW(&class)
		window := win32.CreateWindowExW(
			0,
			class.lpszClassName,
			class.lpszClassName,
			win32.WS_POPUP,
			0,
			0,
			WIDTH,
			HEIGHT,
			nil,
			nil,
			instance,
			nil,
		)
		fmt.assertf(window != nil, "a window", loc = loc)
		win32.ShowWindow(window, win32.SW_SHOWNOACTIVATE)
		pump()
		return window
	}

	host_window_close :: proc(window: win32.HWND) {
		win32.DestroyWindow(window)
		pump()
	}

	// Handles the thread's window messages.
	pump :: proc() {
		message_: win32.MSG
		for win32.PeekMessageW(&message_, nil, 0, 0, win32.PM_REMOVE) {
			win32.TranslateMessage(&message_)
			win32.DispatchMessageW(&message_)
		}
	}

	// A composition target presents through a swap chain that the host's
	// DirectComposition visual shows, on a D3D12 device that the session makes
	// without one, and on no device of another backend. It takes a known kind and
	// an object only.
	@(test)
	d3d12_tests__a_composition_target_presents_to_a_direct_composition_visual :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, has_d3d12 := d3d12_device()
		if !has_d3d12 do return
		defer tests_dispose(device)
		window := host_window_open()
		defer host_window_close(window)
		// A non-interactive Windows session has no desktop compositor and denies
		// DirectComposition device creation.
		composition: ^Desktop_Device
		code := DCompositionCreateDevice2(nil, &desktop_device_uuid, (^rawptr)(&composition))
		if u32(code) == win32.E_ACCESSDENIED {
			fmt.eprintln("skipped: the session denies DirectComposition")
			return
		}
		expect_call(code)
		defer com_release(&composition)
		root: ^Composition_Target
		expect_call(composition->CreateTargetForHwnd(window, true, &root))
		defer com_release(&root)
		visual: ^win32.IUnknown
		expect_call(composition->CreateVisual(&visual))
		defer com_release(&visual)
		expect_call(root->SetRoot(visual))
		composition_target :: proc(kind: mln_d3d12_composition_kind, object: rawptr) -> mln_render_target {
			target := sized(mln_render_target)
			target.kind = .D3D12_COMPOSITION
			target.data.d3d12_composition = {
				logical_size = {width = WIDTH, height = HEIGHT},
				kind = kind,
				object = object,
			}
			return target
		}
		runtime_ := create()
		map_ := red_map(runtime_)
		unknown_kind := composition_target(mln_d3d12_composition_kind(7), visual)
		testing.expect_value(t, attach(map_, unknown_kind, NULL), mln_status.INVALID_ARGUMENT)
		testing.expect_value(t, attach(map_, composition_target(.VISUAL, nil), NULL), mln_status.INVALID_ARGUMENT)
		// A visual is no SwapChainPanel.
		testing.expect_value(
			t,
			attach(map_, composition_target(.SWAP_CHAIN_PANEL, visual), device),
			mln_status.INVALID_ARGUMENT,
		)
		// The visual presents from its core worker.
		visual_target := composition_target(.VISUAL, visual)
		testing.expect_value(
			t,
			attach(map_, visual_target, device, driver = .CALLER_GRAPHICS_THREAD),
			mln_status.UNSUPPORTED,
		)
		for on in ([2]mln_gpu_device{device, NULL}) {
			expect_ok(attach(map_, visual_target, on))
			expect_call(composition->Commit())
			for token in u64(1) ..= 2 {
				pump()
				expect_ok(demand(map_, {.FORCE}, token))
				testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED)
			}
			detach_target(map_)
		}
		release_map(map_)
		release(runtime_)
	}

	// A texture that DXGI shares is published to a style image and an image source
	// once the host's shared fence reaches its value, and is given back.
	@(test)
	d3d12_tests__d3d12_gpu_texture_create_dxgi_and_publish_with_shared_fence :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, has_d3d12 := d3d12_device()
		if !has_d3d12 do return
		d3d, queue_ := d3d12_objects(device)
		defer com_release(&d3d)
		com_release(&queue_)

		options := sized(mln_gpu_texture_options)
		options.fields = {.EXPORT}
		options.export_mode.kind = .DXGI_SHARED_HANDLE
		tex: mln_gpu_texture
		expect_ok(_export_mln_gpu_texture_create(device, 4, 4, &options, &tex, nil))
		info, info_err := texture_info(tex, .D3D12)
		testing.expect_value(t, info_err, mln_status.OK)
		testing.expect(t, info.data.d3d12.resource != nil)
		info, info_err = texture_info(tex, .DXGI_SHARED_TEXTURE)
		testing.expect_value(t, info_err, mln_status.OK)
		testing.expect(t, info.data.dxgi_shared_texture.handle != nil)

		// A signaled shared ID3D12Fence for `ready_sync`.
		fence: ^d3d12.IFence
		expect_call(d3d->CreateFence(1, {.SHARED}, d3d12.IFence_UUID, (^rawptr)(&fence)))
		defer com_release(&fence)
		shared_fence: win32.HANDLE
		expect_call(d3d->CreateSharedHandle(fence, nil, win32.GENERIC_ALL, nil, &shared_fence))
		defer win32.CloseHandle(shared_fence)

		runtime_ := create()
		map_ := map_with_images_and_source(runtime_, 4)
		expect_ok(attach(map_, offscreen_target(32, 32), device))
		tracker := release_tracker_create()
		defer support.arc_release(tracker)
		frame := texture_frame(tex, release_tracker_registration(tracker, 'd'))
		frame.ready_sync = {
			size   = size_of(mln_gpu_sync),
			kind   = .D3D12_FENCE,
			handle = u64(uintptr(shared_fence)),
			value  = 1,
		}
		regions := [2]mln_dynamic_image_region {
			region(.STYLE_IMAGE, "left", 0, 4, 4),
			region(.IMAGE_SOURCE, "overlay", 0, 4, 4),
		}
		expect_ok(publish_frame(map_, &frame, regions[:]))
		expect_ok(demand(map_, {.FORCE}, 1))
		testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED)
		detach_target(map_)
		release_tracker_wait_for(tracker, "dcdr")
		release_map(map_)
		tests_dispose(tex)
		tests_dispose(device)
		release(runtime_)
	}
}

when BACKEND_D3D12 && FEATURE_PLUGINS {
	// What the plugin layer's lend callback saw: the backend, and whether the pass
	// named its objects.
	Seen_Pass :: struct {
		backend: mln_plugin_abi.Render_Backend_Pod, // Zero: no pass
		named:   bool,
	}

	// The plugin's own user data, behind which it keeps what its layer saw. Only
	// one test uses it.
	passes: struct {
		mutex: sync.Mutex,
		seen:  [dynamic]Seen_Pass, // Owned. guarded by mutex
	}

	// Frees what `d3d12_pass_entry` boxed.
	release_d3d12_plugin_host :: proc "c" (ptr: rawptr) {
		context = library_context()
		free((^mln_plugin_abi.Plugin_Host)(ptr))
	}

	d3d12_pass_invoke :: proc "c" (
		plugin_data: rawptr,
		opcode: u32,
		_: u64,
		request: mln_plugin_abi.Buffer_View,
		_: mln_plugin_abi.Buffer_View,
		out_reply: ^mln_plugin_abi.Reply_Writer,
		_: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = library_context()
		req := ([^]u8)(request.data)[:request.size]
		write_reply :: proc(out_reply: ^mln_plugin_abi.Reply_Writer, reply: []u8) -> mln_plugin_abi.Status {
			if out_reply == nil || out_reply.write == nil {
				return .Ok
			}
			empty: mln_plugin_abi.Buffer_View
			return out_reply.write(out_reply.context_, mln_plugin_abi.buffer_view_from_slice(reply), empty)
		}
		op, known := mln_plugin_abi.guest_op_from_u32(opcode)
		if !known {
			return .Ok
		}
		#partial switch op {
		case .Layer_Create_Instance:
			instance := mln_plugin_abi.encode_u64(1)
			return write_reply(out_reply, instance[:])
		case .Layer_Evaluate:
			result := mln_plugin_abi.Evaluation_Result_Pod {
				passes = mln_plugin_abi.RENDER_PASS_TRANSLUCENT,
			}
			result_bytes := mln_plugin_abi.evaluation_result_pod_to_bytes(&result)
			return write_reply(out_reply, result_bytes[:])
		case .Layer_Prepare:
			params, err := mln_plugin_abi.layer_prepare_req_pod_from_bytes(req)
			fmt.assertf(err == nil, "decode prepare req: %v", err)
			// The `Plugin_Host` boxed in `d3d12_pass_entry`.
			host := (^mln_plugin_abi.Plugin_Host)(plugin_data)
			at := mln_plugin_abi.lend_at_pod_to_bytes(.Pass)
			status_ := host.call(
				host.context_,
				u32(mln_plugin_abi.Host_Op.Draws_Lend),
				params.draws,
				mln_plugin_abi.buffer_view_from_slice(at[:]),
				{},
				nil,
				nil,
			)
			fmt.assertf(status_ == .Ok, "%v", status_)
		case .Layer_Lend:
			params, err := mln_plugin_abi.lend_parameters_pod_from_bytes(req, context.temp_allocator)
			fmt.assertf(err == nil, "decode lend parameters: %v", err)
			seen: Seen_Pass
			if stage, in_pass := &params.stage.(mln_plugin_abi.Lend_Stage_Pod_Pass); in_pass {
				seen.backend = mln_plugin_abi.lend_pass_pod_backend(&stage.pass)
				if pass, is_d3d12 := stage.pass.(mln_plugin_abi.D3d12_Pass_Pod); is_d3d12 {
					seen.named =
						pass.device != 0 &&
						pass.command_list != 0 &&
						pass.render_target_view != 0 &&
						pass.color_format == u32(dxgi.FORMAT.R8G8B8A8_UNORM) &&
						(pass.depth_stencil_view == 0) == (pass.depth_stencil_format == u32(dxgi.FORMAT.UNKNOWN)) &&
						pass.sample_count >= 1
				}
			}
			sync.guard(&passes.mutex)
			append(&passes.seen, seen)
		}
		return .Ok
	}

	d3d12_pass_entry :: proc "c" (
		host: ^mln_plugin_host,
		_: rawptr,
		_: mln_buffer_view,
		out_diagnostic: ^mln_diagnostic,
	) -> mln_status {
		context = library_context()
		boxed := new_clone((^mln_plugin_abi.Plugin_Host)(host)^)
		callbacks := mln_plugin_abi.Registration_Callbacks {
			size              = size_of(mln_plugin_abi.Registration_Callbacks),
			invoke            = d3d12_pass_invoke,
			user_data         = boxed,
			release_user_data = release_d3d12_plugin_host,
		}
		desc := `{"name":"test.d3d12-pass","input":"frame"}`
		status_ := boxed.call(
			boxed.context_,
			u32(mln_plugin_abi.Host_Op.Register_Layer),
			0,
			mln_plugin_abi.buffer_view_from_slice(transmute([]u8)desc),
			mln_plugin_abi.buffer_view_from_slice(slice.bytes_from_ptr(&callbacks, size_of(callbacks))),
			nil,
			(^mln_plugin_abi.Diagnostic)(out_diagnostic),
		)
		if status_ != .Ok {
			// The host took no ownership.
			release_d3d12_plugin_host(boxed)
		}
		return mln_status(status_)
	}

	// A plugin layer's lend callback gets the D3D12 pass: its device, command list,
	// views and formats.
	@(test)
	d3d12_tests__a_plugin_layer_gets_the_d3d12_pass :: proc(t: ^testing.T) {
		testkit.begin(t)
		device, has_d3d12 := d3d12_device()
		if !has_d3d12 do return
		passes.seen = make([dynamic]Seen_Pass, support.process_allocator())
		module := mln_plugin_module {
			size = size_of(mln_plugin_module),
			kind = .ENTRY_POINT,
			data = {entry_point = {entry = d3d12_pass_entry}},
		}
		builder: mln_registry_builder
		expect_ok(_export_mln_registry_builder_create(true, &builder, nil))
		expect_ok(_export_mln_registry_builder_load_plugin(builder, &module, nil))
		registry: mln_registry
		expect_ok(_export_mln_registry_builder_build(builder, &registry, nil))
		tests_dispose(builder)
		options := sized(mln_runtime_options)
		options.registry = registry
		runtime_: mln_runtime_
		expect_ok(_export_mln_runtime_create(&options, &runtime_, nil))
		map_ := red_map(runtime_)
		added := waiter_make()
		expect_ok(
			_export_mln_map_add_style_layer_json(
				map_,
				view(`{"id":"quad","type":"test.d3d12-pass"}`),
				view(""),
				&added.descriptor,
				nil,
			),
		)
		expect_ok(waiter_status(added))
		status_ := attach(map_, offscreen_target(WIDTH, HEIGHT), device)
		tests_dispose(device)
		expect_ok(status_)
		expect_ok(demand(map_, {.FORCE}, 1))
		testing.expect_value(t, wait_for_result(map_).disposition, mln_render_result.RENDERED)
		release_map(map_)
		release(runtime_)
		tests_dispose(registry)
		sync.guard(&passes.mutex)
		testing.expect(t, len(passes.seen) != 0, "the layer rendered")
		for seen in passes.seen {
			testing.expect_value(t, seen, Seen_Pass{backend = .D3d12, named = true})
		}
		delete(passes.seen)
		passes.seen = nil
	}
}
