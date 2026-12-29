#+test
#+private file
package mln_ffi_runtime_tests_integration

// Rings of the host's D3D12 textures, which the host reads on the device's queue.

@(require) import "core:slice" // feature: d3d12
@(require) import win32 "core:sys/windows" // feature: d3d12
@(require) import "core:testing" // feature: d3d12
@(require) import mln_d3d12 "mln:backends/d3d12" // feature: d3d12
@(require) import mln_engine "mln:engine" // feature: d3d12
@(require) import mln_runtime "mln:ffi/runtime" // feature: d3d12
@(require) import mln_gfx "mln:gfx" // feature: d3d12
@(require) import mln_style "mln:style" // feature: d3d12
@(require) import "mln:support" // feature: d3d12
@(require) import "mln:support/testkit" // feature: d3d12
@(require) import "vendor:directx/d3d12" // feature: d3d12
@(require) import "vendor:directx/dxgi" // feature: d3d12

when mln_runtime.HAS_D3D12 {
	// devices.odin's `SIZE`, which is private to that file.
	RING_SIZE :: mln_style.Size{TEXTURE_SIZE.width, TEXTURE_SIZE.height}

	RED :: [4]u8{255, 0, 0, 255}

	// The host's D3D12 objects, on the session's device. Free it with `host_destroy` before
	// the device.
	Host :: struct {
		device:      ^d3d12.IDevice, // Borrowed: valid while the session's device lives.
		queue:       ^d3d12.ICommandQueue, // Borrowed: as `device`.
		// The fence that the host's reads signal, and its value.
		reads:       ^d3d12.IFence, // Owned: one reference.
		reads_value: u64,
	}

	// The session's device and the host on it. Not `ok` where there is none.
	host_make :: proc(loc := #caller_location) -> (device: mln_engine.Target_Device, host_: Host, ok: bool) {
		device = device_of(.D3_D12) or_return
		return device, host_on(&device.(mln_engine.Target_Device_D3d12), loc), true
	}

	host_on :: proc(library: ^mln_d3d12.Device, loc := #caller_location) -> (host_: Host) {
		host_ = {
			device = mln_d3d12.device_device(library),
			queue  = mln_d3d12.device_queue(library),
		}
		expect_call(host_.device->CreateFence(0, {.SHARED}, d3d12.IFence_UUID, (^rawptr)(&host_.reads)), loc)
		return host_
	}

	host_destroy :: proc(self: ^Host) {
		com_release(&self.reads)
	}

	// A texture of the ring's size, of `format` and `flag`, made in the common state or
	// `DEPTH_WRITE` for a depth texture. Release it with `com_release`.
	host_texture :: proc(self: ^Host, format: dxgi.FORMAT, flag: d3d12.RESOURCE_FLAG) -> ^d3d12.IResource {
		state := d3d12.RESOURCE_STATES{.DEPTH_WRITE} if flag == .ALLOW_DEPTH_STENCIL else d3d12.RESOURCE_STATE_COMMON
		return d3d12_resource(self.device, .DEFAULT, d3d12_texture_desc(TEXTURE_SIZE, format, {flag}), state)
	}

	host_color :: proc(self: ^Host) -> ^d3d12.IResource {
		return host_texture(self, .R8G8B8A8_UNORM, .ALLOW_RENDER_TARGET)
	}

	host_ring :: proc(textures: []^d3d12.IResource, depth_textures: []^d3d12.IResource) -> mln_engine.Borrowed_Ring {
		allocator := support.process_allocator()
		ring_ := mln_d3d12.Borrowed_Textures {
			textures       = make([dynamic]^d3d12.IResource, allocator),
			size           = TEXTURE_SIZE,
			state          = d3d12.RESOURCE_STATE_COMMON,
			depth_textures = make([dynamic]^d3d12.IResource, allocator),
			depth_state    = {.DEPTH_WRITE},
		}
		for texture in textures {
			mln_d3d12.borrowed_textures_append(&ring_.textures, texture)
		}
		for texture in depth_textures {
			mln_d3d12.borrowed_textures_append(&ring_.depth_textures, texture)
		}
		return mln_engine.borrowed_ring_d3d12(ring_)
	}

	// Reads `texture`'s center pixel on the device's queue, after the queue waits for `wait`
	// if any, and signals the host's reads fence. Returns the pixel and the fence's value.
	host_read :: proc(
		self: ^Host,
		texture: ^d3d12.IResource,
		wait_: ^d3d12.IFence = nil,
		wait_value: u64 = 0,
		loc := #caller_location,
	) -> (
		pixel_: [4]u8,
		value: u64,
	) {
		self.reads_value += 1
		read := d3d12_read_submit(
			self.queue,
			texture,
			TEXTURE_SIZE,
			.R8G8B8A8_UNORM,
			self.reads,
			self.reads_value,
			wait_,
			wait_value,
			loc,
		)
		return d3d12_read_finish(&read, loc), self.reads_value
	}

	// The NT handle of the host's reads fence, which the caller closes.
	host_share_reads :: proc(self: ^Host, loc := #caller_location) -> (handle: win32.HANDLE) {
		expect_call(self.device->CreateSharedHandle(self.reads, nil, win32.GENERIC_ALL, nil, &handle), loc)
		return handle
	}

	// The fence whose NT handle the session's frame names, and keeps. Release it with
	// `com_release`.
	host_open :: proc(self: ^Host, handle: u64, loc := #caller_location) -> (fence: ^d3d12.IFence) {
		expect_call(
			self.device->OpenSharedHandle(win32.HANDLE(uintptr(handle)), d3d12.IFence_UUID, (^rawptr)(&fence)),
			loc,
		)
		return fence
	}

	fence_sync :: proc(handle: win32.HANDLE, value: u64) -> mln_gfx.Gpu_Sync {
		return {kind = .D3d12_Fence, handle = u64(uintptr(handle)), value = value}
	}

	// Each frame hands over with the session's shared fence, which the host
	// waits for on the device's queue before it reads the texture, and comes
	// back with the host's, which the next frame into the texture waits for.
	@(test)
	devices__d3d12_ring__a_d3d12_ring_hands_frames_over_with_fences :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, host_, has_device := host_make()
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		defer host_destroy(&host_)
		textures := [2]^d3d12.IResource{host_color(&host_), host_color(&host_)}
		defer for &texture in textures {
			com_release(&texture)
		}
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := solid_map(&runtime_, .Continuous, "#ff0000")
		defer mln_runtime.map_destroy(&map_)
		target := mln_engine.Map_Target_Borrowed {
			size                = RING_SIZE,
			ring                = host_ring(textures[:], {}),
			device              = mln_engine.target_device_clone(&device),
			producer_sync_kinds = {.D3d12_Fence},
		}
		session := attach_target(&map_, target)
		defer session_destroy(&session)
		capabilities, capabilities_err := mln_runtime.map_render_capabilities(&session)
		expect_ok(capabilities_err)
		testing.expect_value(t, capabilities.producer_sync_kind, mln_gfx.Sync_Kind.D3d12_Fence)
		testing.expect(t, .D3d12_Fence in capabilities.consumer_sync_kinds)
		reads_handle := host_share_reads(&host_)
		// The detached session let go of it.
		defer win32.CloseHandle(reads_handle)
		last_value: u64
		for _ in 0 ..< 4 {
			testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
			frame := acquire(&session)
			produced := mln_runtime.acquired_frame_producer_sync(&frame)
			testing.expect_value(t, produced.kind, mln_gfx.Sync_Kind.D3d12_Fence)
			testing.expect(t, produced.value > last_value, "the session's fence counts up")
			last_value = produced.value
			texture := mln_runtime.acquired_frame_texture(&frame)
			native, is_native := &texture.kind.(mln_engine.Frame_Texture_Kind_D3d12)
			if !testing.expect(t, is_native, "the frame has no D3D12 texture") do return
			resource := (^d3d12.IResource)(uintptr(native.resource))
			testing.expect(t, slice.contains(textures[:], resource))
			fence := host_open(&host_, produced.handle)
			defer com_release(&fence)
			drawn, value := host_read(&host_, resource, fence, produced.value)
			testing.expect_value(t, drawn, RED)
			give_back(frame, fence_sync(reads_handle, value))
		}
		wait(command(&session.map_, mln_runtime.map_detach_target))
	}

	// The host and the NT handle of its reads fence.
	Fence_Host :: struct {
		syncing_host: Syncing_Host,
		host:         ^Host, // Borrowed: valid for the test.
		handle:       win32.HANDLE, // Borrowed: as `host`.
	}

	@(rodata)
	fence_host_vtable := Syncing_Host_VTable {
		texture         = fence_host_texture,
		release_texture = fence_host_release_texture,
		ring            = fence_host_ring,
		sync            = fence_host_sync,
		signal          = fence_host_signal,
		reached         = fence_host_reached,
	}

	fence_host_of :: proc(syncing_host: ^Syncing_Host) -> ^Fence_Host {
		return container_of(syncing_host, Fence_Host, "syncing_host")
	}

	// A `^d3d12.IResource`.
	fence_host_texture :: proc(syncing_host: ^Syncing_Host) -> rawptr {
		return host_color(fence_host_of(syncing_host).host)
	}

	fence_host_release_texture :: proc(_: ^Syncing_Host, texture: rawptr) {
		texture := (^d3d12.IResource)(texture)
		com_release(&texture)
	}

	fence_host_ring :: proc(_: ^Syncing_Host, textures: []rawptr) -> mln_engine.Borrowed_Ring {
		resources := make([]^d3d12.IResource, len(textures), context.temp_allocator)
		for texture, i in textures {
			resources[i] = (^d3d12.IResource)(texture)
		}
		return host_ring(resources, {})
	}

	fence_host_sync :: proc(syncing_host: ^Syncing_Host, value: u64) -> mln_gfx.Gpu_Sync {
		return fence_sync(fence_host_of(syncing_host).handle, value)
	}

	fence_host_signal :: proc(syncing_host: ^Syncing_Host, value: u64) {
		expect_call(fence_host_of(syncing_host).host.reads->Signal(value))
	}

	fence_host_reached :: proc(syncing_host: ^Syncing_Host, sync_: mln_gfx.Gpu_Sync) -> bool {
		fence := host_open(fence_host_of(syncing_host).host, sync_.handle)
		defer com_release(&fence)
		return fence->GetCompletedValue() >= sync_.value
	}

	@(test)
	devices__d3d12_ring__a_new_ring_or_a_release_hands_over_the_sync_after_its_frames :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, host_, has_device := host_make()
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		defer host_destroy(&host_)
		fence_host := Fence_Host {
			syncing_host = {vtable = &fence_host_vtable, kind = .D3d12_Fence},
			host = &host_,
			handle = host_share_reads(&host_),
		}
		// The session, detached by then, let go of it.
		defer win32.CloseHandle(fence_host.handle)
		a_new_ring_or_a_release_hands_over_the_sync_after_its_frames(t, &device, &fence_host.syncing_host)
	}

	// A host that submits its reads to the device's queue needs no fence,
	// and a ring with depth textures hands each frame's over with it.
	@(test)
	devices__d3d12_ring__a_d3d12_ring_with_depth_hands_frames_over_in_queue_order :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, host_, has_device := host_make()
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		defer host_destroy(&host_)
		textures := [1]^d3d12.IResource{host_color(&host_)}
		defer com_release(&textures[0])
		depth := [1]^d3d12.IResource{host_texture(&host_, .D32_FLOAT_S8X24_UINT, .ALLOW_DEPTH_STENCIL)}
		defer com_release(&depth[0])
		ring_ := host_ring(textures[:], depth[:])
		testing.expect(t, mln_engine.borrowed_ring_takes_depth_on(&ring_, &device))
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := solid_map(&runtime_, .Continuous, "#ff0000")
		defer mln_runtime.map_destroy(&map_)
		target := mln_engine.Map_Target_Borrowed {
			size                = RING_SIZE,
			ring                = ring_,
			device              = mln_engine.target_device_clone(&device),
			producer_sync_kinds = {.Queue_Order},
		}
		session := attach_target(&map_, target)
		defer session_destroy(&session)
		for _ in 0 ..< 3 {
			testing.expect_value(t, render(&session), mln_engine.Frame_Disposition.Rendered)
			frame := acquire(&session)
			testing.expect_value(
				t,
				mln_runtime.acquired_frame_producer_sync(&frame).kind,
				mln_gfx.Sync_Kind.Queue_Order,
			)
			frame_depth, has_depth := &mln_runtime.acquired_frame_texture(&frame).depth.?
			if !testing.expect(t, has_depth, "a depth texture") do return
			native, is_native := frame_depth.texture.(mln_gfx.Native_Texture_D3d12)
			testing.expect(t, is_native, "a D3D12 depth texture")
			testing.expect_value(t, native.resource, u64(uintptr(depth[0])))
			testing.expect_value(t, native.format, u32(dxgi.FORMAT.D32_FLOAT_S8X24_UINT))
			testing.expect_value(t, native.state, transmute(u32)d3d12.RESOURCE_STATES{.DEPTH_WRITE})
			drawn, _ := host_read(&host_, textures[0])
			testing.expect_value(t, drawn, RED)
			give_back(frame, mln_gfx.Gpu_Sync{kind = .Queue_Order})
		}
		wait(command(&session.map_, mln_runtime.map_detach_target))
	}

	// A ring takes no texture of another device (WARP's, where the session
	// renders on another adapter: D3D12 has one device per adapter), and a
	// new ring keeps the ring's format.
	@(test)
	devices__d3d12_ring__a_d3d12_ring_rejects_what_it_cannot_take :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		device, host_, has_device := host_make()
		if !has_device do return
		defer mln_engine.target_device_destroy(&device)
		defer host_destroy(&host_)
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := solid_map(&runtime_, .Continuous, "#ff0000")
		defer mln_runtime.map_destroy(&map_)
		warp := mln_engine.DEVICE_OPTIONS_DEFAULT
		warp.adapter = mln_engine.Adapter(1)
		if other, has_other := device_with(.D3_D12, warp); has_other {
			defer mln_engine.target_device_destroy(&other)
			other_host := host_on(&other.(mln_engine.Target_Device_D3d12))
			defer host_destroy(&other_host)
			if other_host.device != host_.device {
				texture := host_color(&other_host)
				defer com_release(&texture)
				elsewhere := mln_engine.Map_Target_Borrowed {
					size                = RING_SIZE,
					ring                = host_ring({texture}, {}),
					device              = mln_engine.target_device_clone(&device),
					producer_sync_kinds = mln_gfx.SYNC_KINDS_NONE,
				}
				err := mln_runtime.map_attach_target(&map_, elsewhere, {}, mln_runtime.reply_ignore(struct {}))
				expect_kind(t, err, .Invalid_Argument)
			}
		}

		color := host_color(&host_)
		defer com_release(&color)
		target := mln_engine.Map_Target_Borrowed {
			size                = RING_SIZE,
			ring                = host_ring({color}, {}),
			device              = mln_engine.target_device_clone(&device),
			producer_sync_kinds = mln_gfx.SYNC_KINDS_NONE,
		}
		session := attach_target(&map_, target)
		defer session_destroy(&session)
		bgra := host_texture(&host_, .B8G8R8A8_UNORM, .ALLOW_RENDER_TARGET)
		defer com_release(&bgra)
		refused := wait_err(command(&session.map_, mln_runtime.map_set_ring, RING_SIZE, host_ring({bgra}, {})))
		expect_kind(t, refused, .Unsupported)
		wait(command(&session.map_, mln_runtime.map_detach_target))
	}
}
