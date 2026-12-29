#+test
#+private
package mln_ffi_runtime_tests_integration

// The Direct3D 12 calls of a host that makes textures and reads them on the session's
// queue.

@(require) import "core:fmt" // feature: d3d12
@(require) import "core:mem" // feature: d3d12
@(require) import win32 "core:sys/windows" // feature: d3d12
@(require) import mln_runtime "mln:ffi/runtime" // feature: d3d12
@(require) import mln_gfx "mln:gfx" // feature: d3d12
@(require) import "vendor:directx/d3d12" // feature: d3d12
@(require) import "vendor:directx/dxgi" // feature: d3d12

// Releases a reference to a COM object and leaves nil. Nil is allowed.
com_release :: proc(object: ^^$T) {
	if object^ != nil {
		(^win32.IUnknown)(object^)->Release()
		object^ = nil
	}
}

// Fails the test for a failed call.
expect_call :: proc(code: win32.HRESULT, loc := #caller_location) {
	fmt.assertf(code >= 0, "unwrap: HRESULT 0x%08x", u32(code), loc = loc)
}

when mln_runtime.HAS_D3D12 {
	// `D3D12_TEXTURE_DATA_PITCH_ALIGNMENT`.
	ROW_PITCH_ALIGNMENT :: 256

	// A committed resource of `desc` in a heap of `heap`, made in `state`. Release it with
	// `com_release`.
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

	// A 2D texture with one mip level, layer and sample.
	d3d12_texture_desc :: proc(
		size: mln_gfx.Size,
		format: dxgi.FORMAT,
		flags: d3d12.RESOURCE_FLAGS,
	) -> d3d12.RESOURCE_DESC {
		return {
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
	}

	// A read of a texture's center pixel, which the GPU may still run. Take its pixel with
	// `d3d12_read_finish`, which frees it.
	D3d12_Read :: struct {
		// They own the copy's commands. Owned, with one reference to each.
		allocator: ^d3d12.ICommandAllocator,
		list:      ^d3d12.IGraphicsCommandList,
		readback:  ^d3d12.IResource, // Owned: one reference.
		done:      ^d3d12.IFence, // Borrowed: valid until the read finishes.
		value:     u64,
		size:      mln_gfx.Size,
		row_pitch: u32,
	}

	// Submits a copy of `texture`, of `size` and `format`, to `queue_`, after the queue waits
	// for `wait` to reach `wait_value` where there is one, and has the queue signal `done`
	// at `value`. The texture rests in the common state, which a copy promotes from and
	// decays back to.
	d3d12_read_submit :: proc(
		queue_: ^d3d12.ICommandQueue,
		texture: ^d3d12.IResource,
		size: mln_gfx.Size,
		format: dxgi.FORMAT,
		done: ^d3d12.IFence,
		value: u64,
		wait: ^d3d12.IFence = nil,
		wait_value: u64 = 0,
		loc := #caller_location,
	) -> (
		read: D3d12_Read,
	) {
		device: ^d3d12.IDevice
		expect_call(queue_->GetDevice(d3d12.IDevice_UUID, (^rawptr)(&device)), loc)
		defer com_release(&device)
		read = {
			done      = done,
			value     = value,
			size      = size,
			row_pitch = u32(mem.align_forward_uint(uint(size.width) * 4, ROW_PITCH_ALIGNMENT)),
		}
		read.readback = d3d12_resource(
			device,
			.READBACK,
			{
				Dimension = .BUFFER,
				Width = u64(read.row_pitch) * u64(size.height),
				Height = 1,
				DepthOrArraySize = 1,
				MipLevels = 1,
				SampleDesc = {Count = 1},
				Layout = .ROW_MAJOR,
			},
			{.COPY_DEST},
			loc,
		)
		expect_call(
			device->CreateCommandAllocator(.DIRECT, d3d12.ICommandAllocator_UUID, (^rawptr)(&read.allocator)),
			loc,
		)
		expect_call(
			device->CreateCommandList(
				0,
				.DIRECT,
				read.allocator,
				nil,
				d3d12.IGraphicsCommandList_UUID,
				(^rawptr)(&read.list),
			),
			loc,
		)
		to := d3d12.TEXTURE_COPY_LOCATION {
			pResource = read.readback,
			Type      = .PLACED_FOOTPRINT,
		}
		to.PlacedFootprint.Footprint = {
			Format   = format,
			Width    = size.width,
			Height   = size.height,
			Depth    = 1,
			RowPitch = read.row_pitch,
		}
		from := d3d12.TEXTURE_COPY_LOCATION {
			pResource = texture,
			Type      = .SUBRESOURCE_INDEX,
		}
		read.list->CopyTextureRegion(&to, 0, 0, 0, &from, nil)
		expect_call(read.list->Close(), loc)
		if wait != nil {
			expect_call(queue_->Wait(wait, wait_value), loc)
		}
		lists := [1]^d3d12.ICommandList{read.list}
		queue_->ExecuteCommandLists(len(lists), raw_data(&lists))
		expect_call(queue_->Signal(done, value), loc)
		return read
	}

	// Waits for the GPU and returns the pixel. Frees the read.
	d3d12_read_finish :: proc(self: ^D3d12_Read, loc := #caller_location) -> (pixel_: [4]u8) {
		// Without an event, the call returns once the fence reaches the value.
		expect_call(self.done->SetEventOnCompletion(self.value, nil), loc)
		data: rawptr
		expect_call(self.readback->Map(0, nil, &data), loc)
		offset := (self.size.height / 2) * self.row_pitch + self.size.width / 2 * 4
		copy(pixel_[:], ([^]u8)(data)[offset:][:4])
		self.readback->Unmap(0, nil)
		com_release(&self.readback)
		com_release(&self.list)
		com_release(&self.allocator)
		self^ = {}
		return pixel_
	}
}
