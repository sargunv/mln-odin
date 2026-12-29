#+test
#+private file
package mln_ffi_runtime_tests_integration

// The images of exported rings as a host on Windows reads them: DXGI shared textures that
// it opens on a D3D11 device of its own, and on a D3D12 device also the ring's resources.

import "core:fmt"
import win32 "core:sys/windows"
import "core:testing"
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"
import "vendor:directx/d3d11"
@(require) import "vendor:directx/d3d12" // feature: d3d12
import "vendor:directx/dxgi"
@(require) import vk "vendor:vulkan" // feature: vulkan

// Red, as a B8G8R8A8 texture holds it.
BGRA_RED :: [4]u8{0, 0, 255, 255}

// A method that the tests don't call.
Method :: distinct rawptr

// `ID3D11Device5`, which `vendor:directx/d3d11` lacks.
D3d11_Device5 :: struct #raw_union {
	#subtype id3d11device: d3d11.IDevice,
	using vtable:          ^D3d11_Device5_VTable,
}

D3d11_Device5_VTable :: struct {
	using id3d11device_vtable: d3d11.IDevice_VTable,
	// `ID3D11Device1`'s.
	device1:                   [5]Method,
	OpenSharedResource1:       proc "system" (
		this: ^D3d11_Device5,
		resource: win32.HANDLE,
		riid: ^win32.IID,
		ppResource: ^rawptr,
	) -> win32.HRESULT,
	OpenSharedResourceByName:  Method,
	// Those of `ID3D11Device2` to `ID3D11Device4`.
	device2:                   [4]Method,
	device3:                   [11]Method,
	device4:                   [2]Method,
	OpenSharedFence:           proc "system" (
		this: ^D3d11_Device5,
		fence: win32.HANDLE,
		riid: ^win32.IID,
		ppFence: ^rawptr,
	) -> win32.HRESULT,
	CreateFence:               proc "system" (
		this: ^D3d11_Device5,
		initial: u64,
		flags: u32,
		riid: ^win32.IID,
		ppFence: ^rawptr,
	) -> win32.HRESULT,
}

// `ID3D11DeviceContext4`.
D3d11_Device_Context4 :: struct #raw_union {
	#subtype id3d11devicecontext: d3d11.IDeviceContext,
	using vtable:                 ^D3d11_Device_Context4_VTable,
}

D3d11_Device_Context4_VTable :: struct {
	using id3d11devicecontext_vtable: d3d11.IDeviceContext_VTable,
	// Those of `ID3D11DeviceContext1` to `ID3D11DeviceContext3`.
	context1:                         [19]Method,
	context2:                         [10]Method,
	context3:                         [3]Method,
	Signal:                           proc "system" (
		this: ^D3d11_Device_Context4,
		fence: ^D3d11_Fence,
		value: u64,
	) -> win32.HRESULT,
	Wait:                             proc "system" (
		this: ^D3d11_Device_Context4,
		fence: ^D3d11_Fence,
		value: u64,
	) -> win32.HRESULT,
}

// `ID3D11Fence`.
D3d11_Fence :: struct #raw_union {
	#subtype id3d11devicechild: d3d11.IDeviceChild,
	using vtable:               ^D3d11_Fence_VTable,
}

D3d11_Fence_VTable :: struct {
	using id3d11devicechild_vtable: d3d11.IDeviceChild_VTable,
	CreateSharedHandle:             proc "system" (
		this: ^D3d11_Fence,
		attributes: ^win32.SECURITY_ATTRIBUTES,
		access: u32,
		name: win32.LPCWSTR,
		pHandle: ^win32.HANDLE,
	) -> win32.HRESULT,
}

// `D3D11_FENCE_FLAG_SHARED`.
FENCE_SHARED :: u32(0x2)

@(rodata)
device5_uuid := win32.IID{0x8ffde202, 0xa0e7, 0x45df, {0x9e, 0x01, 0xe8, 0x37, 0x80, 0x1b, 0x5e, 0xa0}}
@(rodata)
context4_uuid := win32.IID{0x917600da, 0xf58c, 0x4c33, {0x98, 0xd8, 0x3e, 0x15, 0xb3, 0x90, 0xfa, 0x24}}
@(rodata)
fence_uuid := win32.IID{0xaffde9d1, 0x1df7, 0x4bb7, {0x8a, 0x34, 0x0f, 0x46, 0x25, 0x1d, 0xab, 0x80}}

Exporting_Device :: struct {
	device: mln_engine.Target_Device, // Owned.
	// The locally unique id of its GPU.
	luid:   [8]u8,
}

// The library's devices that share DXGI textures, each with its GPU's LUID, in temp memory.
// Free each device with `mln_engine.target_device_destroy`.
dxgi_devices :: proc() -> []Exporting_Device {
	devices := make([dynamic]Exporting_Device, context.temp_allocator)
	for backend in ([?]mln_gfx.Type{.Vulkan, .D3_D12}) {
		device, has_device := device_of(backend)
		if !has_device do continue
		if .Dxgi_Shared_Handle not_in mln_engine.target_device_export_kinds(&device) {
			fmt.eprintfln("skipped: the %v device shares no DXGI textures", backend)
			mln_engine.target_device_destroy(&device)
			continue
		}
		luid: [8]u8
		#partial switch &library in device {
		case mln_engine.Target_Device_Vulkan:
			when mln_runtime.HAS_VULKAN {
				luid = vulkan_luid(&library)
			}
		case mln_engine.Target_Device_D3d12:
			when mln_runtime.HAS_D3D12 {
				luid = ([8]u8)(mln_d3d12.device_adapter_luid(&library))
			}
		}
		append(&devices, Exporting_Device{device, luid})
	}
	return devices[:]
}

when mln_runtime.HAS_VULKAN {
	// The LUID of `library`'s GPU.
	vulkan_luid :: proc(library: ^mln_vulkan.Device) -> [8]u8 {
		raw := mln_vulkan.device_raw(library)
		query := vk.ProcGetPhysicalDeviceProperties2(
			raw.get_instance_proc_addr(raw.instance, "vkGetPhysicalDeviceProperties2"),
		)
		ids := vk.PhysicalDeviceIDProperties {
			sType = .PHYSICAL_DEVICE_ID_PROPERTIES,
		}
		properties := vk.PhysicalDeviceProperties2 {
			sType = .PHYSICAL_DEVICE_PROPERTIES_2,
			pNext = &ids,
		}
		query(raw.physical_device, &properties)
		fmt.assertf(bool(ids.deviceLUIDValid), "the GPU has a LUID")
		return ids.deviceLUID
	}
}

// A D3D11 device on the adapter of a LUID, as a host makes one to open the ring's textures.
// Free it with `host_destroy`.
Host :: struct {
	device:   ^D3d11_Device5, // Owned: one reference.
	context_: ^D3d11_Device_Context4, // Owned: one reference.
}

host_make :: proc(luid: [8]u8, loc := #caller_location) -> (host_: Host) {
	factory: ^dxgi.IFactory4
	expect_call(dxgi.CreateDXGIFactory1(dxgi.IFactory4_UUID, (^rawptr)(&factory)), loc)
	defer com_release(&factory)
	adapter: ^dxgi.IAdapter
	expect_call(factory->EnumAdapterByLuid(transmute(dxgi.LUID)luid, dxgi.IAdapter_UUID, (^rawptr)(&adapter)), loc)
	defer com_release(&adapter)
	device: ^d3d11.IDevice
	context_: ^d3d11.IDeviceContext
	expect_call(
		d3d11.CreateDevice(adapter, .UNKNOWN, nil, {}, nil, 0, d3d11.SDK_VERSION, &device, nil, &context_),
		loc,
	)
	defer com_release(&device)
	defer com_release(&context_)
	expect_call(device->QueryInterface(&device5_uuid, (^rawptr)(&host_.device)), loc)
	expect_call(context_->QueryInterface(&context4_uuid, (^rawptr)(&host_.context_)), loc)
	return host_
}

host_destroy :: proc(self: ^Host) {
	com_release(&self.context_)
	com_release(&self.device)
}

// The center pixel of the frame's texture, which the host's device
// opens and copies to a texture that the CPU maps.
host_pixel :: proc(
	t: ^testing.T,
	self: ^Host,
	frame: ^mln_runtime.Acquired_Frame,
	loc := #caller_location,
) -> (
	pixel_: [4]u8,
) {
	size, image := exported_image(frame, loc)
	shared, is_shared := &image.(mln_gfx.Exported_Image_Dxgi_Shared_Texture)
	fmt.assertf(is_shared, "the frame has no DXGI shared texture", loc = loc)
	testing.expect_value(t, shared.format, u32(dxgi.FORMAT.B8G8R8A8_UNORM), loc = loc)
	texture: ^d3d11.ITexture2D
	expect_call(
		self.device->OpenSharedResource1(
			win32.HANDLE(uintptr(shared.handle)),
			d3d11.ITexture2D_UUID,
			(^rawptr)(&texture),
		),
		loc,
	)
	defer com_release(&texture)
	desc: d3d11.TEXTURE2D_DESC
	texture->GetDesc(&desc)
	testing.expect_value(t, [2]u32{desc.Width, desc.Height}, [2]u32{size.width, size.height}, loc = loc)
	testing.expect_value(t, desc.Format, dxgi.FORMAT.B8G8R8A8_UNORM, loc = loc)
	desc.Usage = .STAGING
	desc.BindFlags = {}
	desc.CPUAccessFlags = {.READ}
	desc.MiscFlags = {}
	staging: ^d3d11.ITexture2D
	expect_call(self.device->CreateTexture2D(&desc, nil, &staging), loc)
	defer com_release(&staging)
	self.context_->CopyResource(staging, texture)
	mapped: d3d11.MAPPED_SUBRESOURCE
	expect_call(self.context_->Map(staging, 0, .READ, {}, &mapped), loc)
	offset := (size.height / 2) * mapped.RowPitch + size.width / 2 * 4
	copy(pixel_[:], ([^]u8)(mapped.pData)[offset:][:4])
	self.context_->Unmap(staging, 0)
	return pixel_
}

@(test)
exported__win32__a_dxgi_ring_renders_into_d3d11_textures_that_the_host_opens :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	for exporting in dxgi_devices() {
		device := exporting.device
		backend := mln_engine.target_device_backend(&device)
		host_ := host_make(exporting.luid)
		defer host_destroy(&host_)
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := red_map(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		session := attach_ok(&map_, ring({.Dxgi_Shared_Handle}), device, mln_gfx.SYNC_KINDS_NONE)
		capabilities, capabilities_err := mln_runtime.map_render_capabilities(&session)
		expect_ok(capabilities_err)
		testing.expectf(t, capabilities.export_kind == .Dxgi_Shared_Handle, "%v", backend)
		testing.expectf(t, capabilities.producer_sync_kind == .Cpu_Complete, "%v", backend)
		for token in 1 ..= u64(2 * DEPTH) {
			frame := render_and_acquire(&session, token)
			gpu_sync_expect(t, mln_runtime.acquired_frame_producer_sync(&frame), {kind = .Cpu_Complete})
			drawn := host_pixel(t, &host_, &frame)
			testing.expectf(t, drawn == BGRA_RED, "%v: %v", backend, drawn)
			give_back(frame, {kind = .Cpu_Complete})
		}
		detach(&session)
	}
}

// Each frame hands over with the session's D3D12 fence, which the host
// waits for on its D3D11 device, and comes back with the host's, which
// the next frame into the texture waits for.
@(test)
exported__win32__a_dxgi_ring_hands_frames_over_with_d3d12_fences :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	for exporting in dxgi_devices() {
		hands_frames_over_with_d3d12_fences(t, exporting.device, exporting.luid)
	}
}

// A device that waits for the host's D3D12 fences may signal none of its own, as
// drivers import a fence into a timeline and export no timeline as one. Its frames
// are finished ones, and each texture comes back with a value of the host's fence,
// which the next frame into it waits for.
@(test)
port__exported__win32__a_dxgi_ring_takes_textures_back_with_the_hosts_d3d12_fence :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	for exporting in dxgi_devices() {
		device := exporting.device
		plan := mln_engine.target_device_export_sync_kinds(&device)
		if .D3d12_Fence not_in plan.consumer {
			fmt.eprintfln("skipped: the %v device takes no D3D12 fences", mln_engine.target_device_backend(&device))
			mln_engine.target_device_destroy(&device)
			continue
		}
		host_ := host_make(exporting.luid)
		defer host_destroy(&host_)
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := red_map(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		session := attach_ok(&map_, ring({.Dxgi_Shared_Handle}), device, mln_gfx.SYNC_KINDS_NONE)
		capabilities, capabilities_err := mln_runtime.map_render_capabilities(&session)
		expect_ok(capabilities_err)
		testing.expect(t, .D3d12_Fence in capabilities.consumer_sync_kinds)
		reads: ^D3d11_Fence
		expect_call(host_.device->CreateFence(0, FENCE_SHARED, &fence_uuid, (^rawptr)(&reads)))
		defer com_release(&reads)
		reads_handle: win32.HANDLE
		expect_call(reads->CreateSharedHandle(nil, win32.GENERIC_ALL, nil, &reads_handle))
		// The detached session let go of it.
		defer win32.CloseHandle(reads_handle)
		for token in 1 ..= u64(2 * DEPTH) {
			frame := render_and_acquire(&session, token)
			testing.expect_value(t, host_pixel(t, &host_, &frame), BGRA_RED)
			// The value comes only after the texture is given back.
			give_back(frame, {kind = .D3d12_Fence, handle = u64(uintptr(reads_handle)), value = token})
			expect_call(host_.context_->Signal(reads, token))
			host_.context_->Flush()
		}
		detach(&session)
	}
}

// Takes ownership of `library`.
hands_frames_over_with_d3d12_fences :: proc(t: ^testing.T, library: mln_engine.Target_Device, luid: [8]u8) {
	library := library
	plan := mln_engine.target_device_export_sync_kinds(&library)
	if .D3d12_Fence not_in plan.producer || .D3d12_Fence not_in plan.consumer {
		fmt.eprintfln("skipped: the %v device shares no D3D12 fences", mln_engine.target_device_backend(&library))
		mln_engine.target_device_destroy(&library)
		return
	}
	host_ := host_make(luid)
	defer host_destroy(&host_)
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := red_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	session := attach_ok(&map_, ring({.Dxgi_Shared_Handle}), library, {.D3d12_Fence})
	capabilities, capabilities_err := mln_runtime.map_render_capabilities(&session)
	expect_ok(capabilities_err)
	testing.expect_value(t, capabilities.producer_sync_kind, mln_gfx.Sync_Kind.D3d12_Fence)
	testing.expect(t, .D3d12_Fence in capabilities.consumer_sync_kinds)
	reads: ^D3d11_Fence
	expect_call(host_.device->CreateFence(0, FENCE_SHARED, &fence_uuid, (^rawptr)(&reads)))
	defer com_release(&reads)
	reads_handle: win32.HANDLE
	expect_call(reads->CreateSharedHandle(nil, win32.GENERIC_ALL, nil, &reads_handle))
	// The detached session let go of it.
	defer win32.CloseHandle(reads_handle)
	last_value: u64
	for token in 1 ..= u64(2 * DEPTH) {
		frame := render_and_acquire(&session, token)
		produced := mln_runtime.acquired_frame_producer_sync(&frame)
		testing.expect_value(t, produced.kind, mln_gfx.Sync_Kind.D3d12_Fence)
		testing.expect(t, produced.handle != 0)
		testing.expect(t, produced.value > last_value, "the session's fence counts up")
		last_value = produced.value
		frames: ^D3d11_Fence
		expect_call(
			host_.device->OpenSharedFence(win32.HANDLE(uintptr(produced.handle)), &fence_uuid, (^rawptr)(&frames)),
		)
		defer com_release(&frames)
		expect_call(host_.context_->Wait(frames, produced.value))
		testing.expect_value(t, host_pixel(t, &host_, &frame), BGRA_RED)
		expect_call(host_.context_->Signal(reads, token))
		host_.context_->Flush()
		give_back(frame, {kind = .D3d12_Fence, handle = u64(uintptr(reads_handle)), value = token})
	}
	detach(&session)
}

when mln_runtime.HAS_D3D12 {
	// The library's D3D12 device where it shares DXGI textures. Free it with
	// `mln_engine.target_device_destroy`.
	dxgi_d3d12_device :: proc() -> (device: mln_engine.Target_Device, ok: bool) {
		for exporting in dxgi_devices() {
			made := exporting.device
			if mln_engine.target_device_backend(&made) == .D3_D12 {
				device, ok = made, true
			} else {
				mln_engine.target_device_destroy(&made)
			}
		}
		return
	}

	// The frame's texture on the device. Borrowed: valid as long as the frame.
	native_d3d12 :: proc(frame: ^mln_runtime.Acquired_Frame, loc := #caller_location) -> mln_gfx.Native_Texture_D3d12 {
		native := mln_engine.frame_texture_native_kind(mln_runtime.acquired_frame_texture(frame))
		fmt.assertf(native != nil, "the frame names no native texture", loc = loc)
		texture, is_d3d12 := native.(mln_engine.Frame_Texture_Kind_D3d12)
		fmt.assertf(is_d3d12, "the frame names no D3D12 texture: %v", native^, loc = loc)
		return {resource = texture.resource, format = texture.format, state = texture.state}
	}

	// A D3D12 ring's frames also name their textures on the device, and
	// keep their depth on it when the ring keeps depth.
	@(test)
	exported__win32__a_d3d12_dxgi_ring_names_its_textures_on_the_device :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		library, has_library := dxgi_d3d12_device()
		if !has_library do return
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := red_map(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		exported := ring({.Dxgi_Shared_Handle})
		exported.keep_depth = true
		session := attach_ok(&map_, exported, library, mln_gfx.SYNC_KINDS_NONE)
		frame := render_and_acquire(&session, 1)
		texture := native_d3d12(&frame)
		testing.expect(t, texture.resource != 0)
		testing.expect_value(t, texture.format, u32(dxgi.FORMAT.B8G8R8A8_UNORM))
		testing.expect(t, texture.state == 0, "the texture rests in the common state")
		depth, has_depth := &mln_runtime.acquired_frame_texture(&frame).depth.?
		if testing.expect(t, has_depth, "a depth texture") {
			_, is_d3d12 := depth.texture.(mln_gfx.Native_Texture_D3d12)
			testing.expect(t, is_d3d12, "a D3D12 depth texture")
			testing.expect(t, depth.export == nil)
		}
		give_back(frame, {kind = .Cpu_Complete})
		detach(&session)
	}

	// A read of `frame`, which `d3d12_read_finish` ends, and the fence that it signals.
	Frame_Read :: struct {
		read: D3d12_Read,
		done: ^d3d12.IFence, // Owned: one reference.
	}

	frame_read_submit :: proc(
		device: ^d3d12.IDevice,
		queue_: ^d3d12.ICommandQueue,
		frame: ^mln_runtime.Acquired_Frame,
		loc := #caller_location,
	) -> (
		pending: Frame_Read,
	) {
		expect_call(device->CreateFence(0, {}, d3d12.IFence_UUID, (^rawptr)(&pending.done)), loc)
		pending.read = d3d12_read_submit(
			queue_,
			(^d3d12.IResource)(uintptr(native_d3d12(frame, loc).resource)),
			mln_runtime.acquired_frame_texture(frame).size,
			.B8G8R8A8_UNORM,
			pending.done,
			1,
			loc = loc,
		)
		return pending
	}

	frame_read_finish :: proc(self: ^Frame_Read, loc := #caller_location) -> [4]u8 {
		defer com_release(&self.done)
		return d3d12_read_finish(&self.read, loc)
	}

	// A D3D12 exported ring orders frames on the device's direct queue when
	// the host asks for queue order, and defers releasing a resized
	// generation's resources past the queue's work.
	@(test)
	exported__win32__a_d3d12_dxgi_ring_hands_frames_over_in_queue_order :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		library, has_library := dxgi_d3d12_device()
		if !has_library do return
		defer mln_engine.target_device_destroy(&library)
		plan := mln_engine.target_device_export_sync_kinds(&library)
		testing.expect(t, .Queue_Order in plan.producer)
		testing.expect(t, .Queue_Order in plan.consumer)
		made_on := &library.(mln_engine.Target_Device_D3d12)
		device, queue := mln_d3d12.device_device(made_on), mln_d3d12.device_queue(made_on)
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := red_map(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		session := attach_ok(
			&map_,
			ring({.Dxgi_Shared_Handle}),
			mln_engine.target_device_clone(&library),
			{.Queue_Order},
		)
		capabilities, capabilities_err := mln_runtime.map_render_capabilities(&session)
		expect_ok(capabilities_err)
		testing.expect_value(t, capabilities.producer_sync_kind, mln_gfx.Sync_Kind.Queue_Order)
		testing.expect(t, .Queue_Order in capabilities.consumer_sync_kinds)
		for token in 1 ..= u64(DEPTH + 1) {
			frame := render_and_acquire(&session, token)
			gpu_sync_expect(t, mln_runtime.acquired_frame_producer_sync(&frame), {kind = .Queue_Order})
			pending := frame_read_submit(device, queue, &frame)
			give_back(frame, {kind = .Queue_Order})
			testing.expect_value(t, frame_read_finish(&pending), BGRA_RED)
		}
		// Hold a frame across a resize, submit a read on the shared queue, and
		// release it in queue order while the read is in flight so the retired
		// generation tears down through deferred destruction.
		held := render_and_acquire(&session, 10)
		wait(
			command(
				&session.map_,
				mln_runtime.map_resize,
				mln_engine.Logical_Extent{size = {32, 24}, scale_factor = 1},
			),
		)
		pending_held := frame_read_submit(device, queue, &held)
		give_back(held, {kind = .Queue_Order})
		resized := render_and_acquire(&session, 11)
		testing.expect_value(t, exported_size(&resized), {32, 24})
		pending_resized := frame_read_submit(device, queue, &resized)
		give_back(resized, {kind = .Queue_Order})
		testing.expect_value(t, frame_read_finish(&pending_held), BGRA_RED)
		testing.expect_value(t, frame_read_finish(&pending_resized), BGRA_RED)
		detach(&session)
	}
}
