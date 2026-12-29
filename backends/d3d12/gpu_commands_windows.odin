package mln_backends_d3d12

import "core:container/queue"
import "core:fmt"
import mln_gfx "mln:gfx"
import "mln:support"
import "vendor:directx/d3d12"

// The command lists of a `D3d12_Gpu`, their submits, the windows of uniform and storage
// buffers, and what goes once the submits have finished.

// The serial of the last batch that has finished. Not `ok` once the device was removed,
// whose fences then read the largest value, though it hasn't finished what they stand for.
@(private)
@(require_results)
d3d12_gpu_completed :: proc(self: ^D3d12_Gpu) -> (serial: u64, ok: bool) {
	value := self.fence->GetCompletedValue()
	return value, value != max(u64)
}

// The error of `what`, which the device was removed before.
@(private)
@(require_results)
d3d12_gpu_device_removed :: proc(self: ^D3d12_Gpu, what: string) -> mln_gfx.Gpu_Error {
	reason := device_removed_reason(&self.device).? or_else "the D3D12 device was removed"
	return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: %s", what, reason))
}

// Room for `size` bytes of upload memory, at a multiple of `alignment`, that the batch
// being recorded reads: the memory, borrowed until the next call, and the offset in it.
@(private)
d3d12_gpu_stage :: proc(
	self: ^D3d12_Gpu,
	size, alignment: u64,
) -> (
	memory: ^Buffer_Memory,
	offset: u64,
	err: mln_gfx.Gpu_Error,
) {
	new_upload :: proc(size: u64, self: ^D3d12_Gpu) -> (memory: Buffer_Memory, err: mln_gfx.Gpu_Error) {
		return memory_buffer(&self.memory, .Cpu_To_Gpu, size)
	}
	completed, ok := d3d12_gpu_completed(self)
	if !ok {
		return nil, 0, d3d12_gpu_device_removed(self, "staging upload memory")
	}
	return mln_gfx.staging_pages_take(&self.upload, self.serial, completed, size, alignment, new_upload, self)
}

@(private)
d3d12_gpu_free_upload :: proc(memory: Buffer_Memory, self: ^D3d12_Gpu) {
	memory_free_buffer(&self.memory, memory)
}

// The window of uniform and storage buffers that the batch being recorded reads. Its
// first call in a batch waits for the batch that read the window before, then brings the
// window up to date.
@(private)
d3d12_gpu_open_window :: proc(self: ^D3d12_Gpu) -> (window: int, err: mln_gfx.Gpu_Error) {
	serial := self.serial
	if opened, ok := mln_gfx.window_ring_opened(&self.windows, serial); ok {
		return opened, nil
	}
	if earlier, ok := mln_gfx.window_ring_wait_serial(&self.windows, serial); ok {
		d3d12_gpu_wait_for(self, earlier) or_return
	}
	visit :: proc(
		id: mln_gfx.Buffer_Id,
		sync_: ^mln_gfx.Window_Sync,
		buffers: ^mln_gfx.Slot_Map(mln_gfx.Buffer_Id, Buffer),
	) {
		entry := mln_gfx.slot_map_get(buffers, id)
		if entry == nil {
			return
		}
		if windows, windowed := &entry.windows.?; windowed {
			// The batches that read this window have finished.
			if at, bytes, stale := mln_gfx.window_sync_sync(sync_, windows); stale {
				buffer_memory_write(&entry.memory, at, bytes)
			}
		}
	}
	return mln_gfx.window_ring_activate(&self.windows, serial, visit, &self.buffers), nil
}

// A command list to record into: a finished one's again, or a new one.
@(private = "file")
d3d12_gpu_recording :: proc(self: ^D3d12_Gpu) -> (recording: Recording, err: mln_gfx.Gpu_Error) {
	completed, ok := d3d12_gpu_completed(self)
	if !ok {
		return {}, d3d12_gpu_device_removed(self, "starting a command list")
	}
	for queue.len(self.in_flight) > 0 && queue.front(&self.in_flight).serial <= completed {
		append(&self.free_recordings, queue.pop_front(&self.in_flight).recording)
	}
	defer if err != nil {
		recording_destroy(&recording)
	}
	reused: bool
	if recording, reused = pop_safe(&self.free_recordings); reused {
		call_error("ID3D12CommandAllocator::Reset", recording.allocator->Reset()) or_return
		call_error("ID3D12GraphicsCommandList::Reset", recording.list->Reset(recording.allocator, nil)) or_return
		return recording, nil
	}
	device := device_device(&self.device)
	call_error(
		"CreateCommandAllocator",
		device->CreateCommandAllocator(.DIRECT, d3d12.ICommandAllocator_UUID, (^rawptr)(&recording.allocator)),
	) or_return
	call_error(
		"CreateCommandList",
		device->CreateCommandList(
			0,
			.DIRECT,
			recording.allocator,
			nil,
			d3d12.IGraphicsCommandList_UUID,
			(^rawptr)(&recording.list),
		),
	) or_return
	return recording, nil
}

// Sets the descriptor heaps and the root signature on `list`, as each list begins and
// after a custom layer recorded.
@(private)
d3d12_gpu_bind_root :: proc(self: ^D3d12_Gpu, list: ^d3d12.IGraphicsCommandList) {
	heaps := [2]^d3d12.IDescriptorHeap{self.tables.heap, self.sampler_heap.heap}
	list->SetDescriptorHeaps(len(heaps), &heaps[0])
	list->SetGraphicsRootSignature(self.device.shared.root_signature)
	samplers: d3d12.GPU_DESCRIPTOR_HANDLE
	self.sampler_heap.heap->GetGPUDescriptorHandleForHeapStart(&samplers)
	list->SetGraphicsRootDescriptorTable(SAMPLER_TABLE, samplers)
}

// The command list of the frame's commands. Borrowed: valid until the next flush.
@(private)
d3d12_gpu_frame_list :: proc(self: ^D3d12_Gpu) -> (list: ^d3d12.IGraphicsCommandList, err: mln_gfx.Gpu_Error) {
	if frame, open := self.frame.?; open {
		return frame.list, nil
	}
	recording := d3d12_gpu_recording(self) or_return
	d3d12_gpu_bind_root(self, recording.list)
	self.frame = recording
	return recording.list, nil
}

// The command list of the copies since the last flush. Borrowed: valid until the next
// flush.
@(private)
d3d12_gpu_copy_list :: proc(self: ^D3d12_Gpu) -> (list: ^d3d12.IGraphicsCommandList, err: mln_gfx.Gpu_Error) {
	if copies, open := self.copies.?; open {
		return copies.list, nil
	}
	recording := d3d12_gpu_recording(self) or_return
	self.copies = recording
	return recording.list, nil
}

// Submits the copies since the last flush and the frame's commands, and signals the fence.
// The copies wait for the work before them, which may read the buffers they write, and the
// frame for the copies: their buffers go from the common state to the copy state and back.
// Returns the batch's serial.
@(private)
d3d12_gpu_submit :: proc(self: ^D3d12_Gpu) -> (serial: u64, err: mln_gfx.Gpu_Error) {
	recordings: [dynamic; 2]Recording
	submitted: [dynamic; 2]^d3d12.ICommandList
	if copies, open := self.copies.?; open {
		self.copies = nil
		barriers := make([dynamic]d3d12.RESOURCE_BARRIER, 0, len(self.copied), context.temp_allocator)
		for resource in self.copied {
			append(&barriers, transition(resource, {.COPY_DEST}, d3d12.RESOURCE_STATE_COMMON))
		}
		clear(&self.copied)
		barrier(copies.list, barriers[:])
		append(&recordings, copies)
	}
	if frame, open := self.frame.?; open {
		self.frame = nil
		when FEATURE_BENCH {
			if timer, times := &self.timer.?; times {
				timer_submit(timer, frame.list, self.serial)
			}
		}
		append(&recordings, frame)
	}
	// The recordings go with this batch, or here if it isn't submitted.
	defer if err != nil {
		for &recording in recordings {
			recording_destroy(&recording)
		}
	}
	for recording in recordings {
		d3d12_gpu_call_error(self, "ID3D12GraphicsCommandList::Close", recording.list->Close()) or_return
		append(&submitted, recording.list)
	}
	command_queue := device_queue(&self.device)
	// The queue holds what it waits on and signals.
	defer clear_fence_values(&self.waits)
	defer clear_fence_values(&self.signals)
	for wait in self.waits {
		code := command_queue->Wait(wait.fence, wait.value)
		d3d12_gpu_call_error(self, "ID3D12CommandQueue::Wait", code) or_return
	}
	if len(submitted) > 0 {
		command_queue->ExecuteCommandLists(u32(len(submitted)), raw_data(submitted[:]))
	}
	serial = self.serial
	for recording in recordings {
		queue.push_back(&self.in_flight, Submission{serial, recording})
	}
	clear(&recordings)
	for signal in self.signals {
		code := command_queue->Signal(signal.fence, signal.value)
		d3d12_gpu_call_error(self, "ID3D12CommandQueue::Signal", code) or_return
	}
	code := command_queue->Signal(self.fence, serial)
	d3d12_gpu_call_error(self, "ID3D12CommandQueue::Signal", code) or_return
	self.serial += 1
	return serial, nil
}

@(private = "file")
clear_fence_values :: proc(self: ^[dynamic]Fence_Value) {
	for &each in self {
		com_release(&each.fence)
	}
	clear(self)
}

// Blocks until the batch `serial` has finished.
@(private)
d3d12_gpu_wait_for :: proc(self: ^D3d12_Gpu, serial: u64) -> mln_gfx.Gpu_Error {
	completed, ok := d3d12_gpu_completed(self)
	if !ok {
		return d3d12_gpu_device_removed(self, "waiting for the GPU")
	}
	if completed >= serial {
		return nil
	}
	// Without an event, the call returns once the fence has reached the value.
	return d3d12_gpu_call_error(self, "waiting for the GPU", self.fence->SetEventOnCompletion(serial, nil))
}

// Keeps `garbage` until the work recorded so far has finished. Takes ownership of it.
@(private)
d3d12_gpu_discard :: proc(self: ^D3d12_Gpu, garbage: Garbage) {
	append(&self.garbage, Dated_Garbage{self.serial, garbage})
}

// Frees what destroyed resources left behind, once their work has finished.
@(private)
d3d12_gpu_collect_garbage :: proc(self: ^D3d12_Gpu) {
	completed, ok := d3d12_gpu_completed(self)
	if !ok {
		return
	}
	when FEATURE_BENCH {
		if timer, times := &self.timer.?; times {
			timer_finished(timer, completed)
		}
	}
	mln_gfx.staging_pages_trim(&self.upload, completed, d3d12_gpu_free_upload, self)
	kept := 0
	for &dated in self.garbage {
		if dated.serial <= completed {
			d3d12_gpu_free(self, &dated.garbage)
		} else {
			self.garbage[kept] = dated
			kept += 1
		}
	}
	resize(&self.garbage, kept)
}

// Frees `garbage`, which no work that hasn't finished uses.
@(private)
d3d12_gpu_free :: proc(self: ^D3d12_Gpu, garbage: ^Garbage) {
	switch &left in garbage {
	case Buffer_Memory:
		memory_free_buffer(&self.memory, left)
	case Texture:
		if srv, ok := left.srv.?; ok {
			cpu_descriptors_free(&self.srv_heap, srv)
		}
		if rtv, ok := left.rtv.?; ok {
			cpu_descriptors_free(&self.rtv_heap, rtv)
		}
		if dsv, ok := left.dsv.?; ok {
			cpu_descriptors_free(&self.dsv_heap, dsv)
		}
		for views in left.mips {
			cpu_descriptors_free(&self.srv_heap, views.srv)
			cpu_descriptors_free(&self.rtv_heap, views.rtv)
		}
		delete(left.mips)
		memory_free_texture(&self.memory, left.memory)
	case Garbage_Table:
		table_heap_free(&self.tables, u32(left))
	case support.Erased:
		support.erased_destroy(&left)
	}
	garbage^ = nil
}

// Keeps `memory` for the next readback of its size, and frees the one kept before. No work
// that hasn't finished uses either.
@(private)
d3d12_gpu_spare :: proc(self: ^D3d12_Gpu, memory: Buffer_Memory) {
	if spare, kept := self.spare_readback.?; kept {
		memory_free_buffer(&self.memory, spare)
	}
	self.spare_readback = memory
}

@(private)
d3d12_gpu_flush :: proc(gpu: ^mln_gfx.Gpu, wait: mln_gfx.Wait) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("a flush")
	}
	serial := d3d12_gpu_submit(self) or_return
	if wait == .Until_Done {
		d3d12_gpu_wait_for(self, serial) or_return
	}
	d3d12_gpu_collect_garbage(self)
	return nil
}

// Records `barriers`, which may be none.
@(private)
barrier :: proc(list: ^d3d12.IGraphicsCommandList, barriers: []d3d12.RESOURCE_BARRIER) {
	if len(barriers) > 0 {
		list->ResourceBarrier(u32(len(barriers)), raw_data(barriers))
	}
}

// A transition of `subresource` of `resource`, or of all of it, from `before` to `after`.
@(private)
@(require_results)
transition :: proc(
	resource: ^d3d12.IResource,
	before, after: d3d12.RESOURCE_STATES,
	subresource := u32(d3d12.RESOURCE_BARRIER_ALL_SUBRESOURCES),
) -> (
	made: d3d12.RESOURCE_BARRIER,
) {
	made.Type = .TRANSITION
	made.Transition = {
		pResource   = resource,
		Subresource = subresource,
		StateBefore = before,
		StateAfter  = after,
	}
	return made
}

// Level 0 of `texture`, for a copy.
@(private)
@(require_results)
texture_location :: proc(texture: ^d3d12.IResource) -> (location: d3d12.TEXTURE_COPY_LOCATION) {
	location.pResource = texture
	location.Type = .SUBRESOURCE_INDEX
	location.SubresourceIndex = 0
	return location
}

// The texels at `offset` of `buffer`, laid out as `footprint`, for a copy.
@(private)
@(require_results)
buffer_location :: proc(
	buffer: ^d3d12.IResource,
	offset: u64,
	footprint: d3d12.SUBRESOURCE_FOOTPRINT,
) -> (
	location: d3d12.TEXTURE_COPY_LOCATION,
) {
	location.pResource = buffer
	location.Type = .PLACED_FOOTPRINT
	location.PlacedFootprint = {
		Offset    = offset,
		Footprint = footprint,
	}
	return location
}

// `region` as a box of a texture's level.
@(private)
@(require_results)
region_box :: proc(region: mln_gfx.Texture_Region) -> d3d12.BOX {
	return {
		left = region.x,
		top = region.y,
		right = region.x + region.size.width,
		bottom = region.y + region.size.height,
		back = 1,
	}
}
