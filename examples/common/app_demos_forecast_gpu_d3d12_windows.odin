package mln_examples_common

// The D3D12 graphics pipeline and draw of the forecast's icon sheet.

import mln_d3d12 "mln:backends/d3d12"
import mln_gfx "mln:gfx"
import "mln:support"
import "vendor:directx/d3d12"

@(private = "file")
SHADER :: #load("forecast_sheet.hlsl", string)

@(private = "file")
MAX_SLOTS :: 8

// A sheet's texture. Each frame of it holds its own reference to the texture.
@(private = "file")
D3d12_Slot :: struct {
	resource: ^d3d12.IResource, // Owned: one reference.
	rtv:      d3d12.CPU_DESCRIPTOR_HANDLE, // The painter's heap's.
	frame:    mln_gfx.Weak_Gpu_Image, // Weak.
}

@(private = "file")
d3d12_slot_destroy :: proc(self: ^D3d12_Slot) {
	self.resource->Release()
	support.weak_release(&self.frame)
	self^ = {}
}

// Free it with `d3d12_painter_destroy`. Only its owner uses it; it draws on the
// queue that the renderer submits to.
@(private)
D3d12_Painter :: struct {
	device:         mln_d3d12.Device, // Owned.
	root_signature: ^d3d12.IRootSignature, // Owned: one reference, as each below is.
	pipeline:       ^d3d12.IPipelineState,
	allocator:      ^d3d12.ICommandAllocator,
	list:           ^d3d12.IGraphicsCommandList,
	rtv_heap:       ^d3d12.IDescriptorHeap,
	rtv_step:       uint,
	fence:          ^d3d12.IFence,
	fence_value:    u64, // What the fence reaches once the last sheet is drawn.
	slots:          [dynamic]D3d12_Slot, // Owned, as each slot is.
}

// Waits for the last sheet to be drawn.
@(private)
d3d12_painter_destroy :: proc(self: ^D3d12_Painter) {
	release :: proc(object: ^$T) {
		if object != nil {
			object->Release()
		}
	}
	if self.fence != nil {
		d3d12_painter_wait(self)
	}
	support.destroy_list(&self.slots, d3d12_slot_destroy)
	release(self.fence)
	release(self.rtv_heap)
	release(self.list)
	release(self.allocator)
	release(self.pipeline)
	release(self.root_signature)
	mln_d3d12.device_destroy(&self.device)
	self^ = {}
}

// A painter on `device`, which it takes a handle of; `ok` is false when Direct3D
// refuses to make its objects. Returns memory from `allocator`, which must be
// thread-safe, as the renderer lets go of the painter's images on its own
// thread; free it with `d3d12_painter_destroy`.
@(private, require_results)
d3d12_painter_make :: proc(
	device: ^mln_d3d12.Device,
	allocator := context.allocator,
) -> (
	painter: D3d12_Painter,
	ok: bool,
) {
	raw := mln_d3d12.device_device(device)
	painter.device = mln_d3d12.device_clone(device)
	painter.slots = make([dynamic]D3d12_Slot, allocator)
	defer if !ok {
		d3d12_painter_destroy(&painter)
	}
	painter.root_signature = sheet_root_signature_make(raw) or_return
	painter.pipeline = sheet_pipeline_make(raw, painter.root_signature) or_return

	code := raw->CreateCommandAllocator(.DIRECT, d3d12.ICommandAllocator_UUID, (^rawptr)(&painter.allocator))
	if code < 0 {
		return painter, false
	}
	code = raw->CreateCommandList(
		0,
		.DIRECT,
		painter.allocator,
		painter.pipeline,
		d3d12.IGraphicsCommandList_UUID,
		(^rawptr)(&painter.list),
	)
	if code < 0 || painter.list->Close() < 0 {
		return painter, false
	}
	heap_desc := d3d12.DESCRIPTOR_HEAP_DESC {
		Type           = .RTV,
		NumDescriptors = MAX_SLOTS,
	}
	if raw->CreateDescriptorHeap(&heap_desc, d3d12.IDescriptorHeap_UUID, (^rawptr)(&painter.rtv_heap)) < 0 {
		return painter, false
	}
	painter.rtv_step = uint(raw->GetDescriptorHandleIncrementSize(.RTV))
	if raw->CreateFence(0, {}, d3d12.IFence_UUID, (^rawptr)(&painter.fence)) < 0 {
		return painter, false
	}
	return painter, true
}

@(private, require_results)
d3d12_painter_matches :: proc(self: ^D3d12_Painter, device: ^mln_d3d12.Device) -> bool {
	return mln_d3d12.device_device(&self.device) == mln_d3d12.device_device(device)
}

// The sheet drawn for `seconds` into a texture that no frame uses any more: a new
// strong reference, from the painter's allocator, freed with
// `mln_gfx.gpu_image_destroy`. `ok` is false while frames use every texture, and
// when Direct3D fails.
@(private, require_results)
d3d12_painter_render :: proc(self: ^D3d12_Painter, seconds: f32) -> (image: ^mln_gfx.Gpu_Image, ok: bool) {
	slot := d3d12_painter_free_slot(self) or_return
	d3d12_painter_wait(self) or_return
	list := self.list
	if self.allocator->Reset() < 0 || list->Reset(self.allocator, self.pipeline) < 0 {
		return nil, false
	}

	to_target := sheet_transition(slot.resource, {.COPY_SOURCE}, {.RENDER_TARGET})
	list->ResourceBarrier(1, &to_target)
	list->OMSetRenderTargets(1, &slot.rtv, false, nil)
	transparent: [4]f32
	list->ClearRenderTargetView(slot.rtv, &transparent, 0, nil)
	viewport := d3d12.VIEWPORT {
		Width    = f32(SHEET_WIDTH),
		Height   = f32(SHEET_HEIGHT),
		MaxDepth = 1,
	}
	scissor := d3d12.RECT {
		right  = i32(SHEET_WIDTH),
		bottom = i32(SHEET_HEIGHT),
	}
	list->RSSetViewports(1, &viewport)
	list->RSSetScissorRects(1, &scissor)
	list->SetGraphicsRootSignature(self.root_signature)
	list->SetGraphicsRoot32BitConstant(0, transmute(u32)seconds, 0)
	list->IASetPrimitiveTopology(.TRIANGLELIST)
	list->DrawInstanced(3, 1, 0, 0)
	to_source := sheet_transition(slot.resource, {.RENDER_TARGET}, {.COPY_SOURCE})
	list->ResourceBarrier(1, &to_source)
	if list->Close() < 0 {
		return nil, false
	}

	queue := mln_d3d12.device_queue(&self.device)
	lists := [1]^d3d12.ICommandList{list}
	queue->ExecuteCommandLists(1, &lists[0])
	if queue->Signal(self.fence, self.fence_value + 1) < 0 {
		return nil, false
	}
	self.fence_value += 1

	// The renderer's copies come later on the same queue, so they need no fence.
	image = mln_d3d12.d3d12_image_publish(mln_d3d12.d3d12_image_make(slot.resource), self.slots.allocator)
	support.weak_release(&slot.frame)
	slot.frame = support.arc_downgrade(image)
	return image, true
}

// Waits until the GPU has drawn the last sheet.
@(private = "file")
d3d12_painter_wait :: proc(self: ^D3d12_Painter) -> (ok: bool) {
	if self.fence->GetCompletedValue() >= self.fence_value {
		return true
	}
	// Without an event, the call returns once the fence gets there.
	return self.fence->SetEventOnCompletion(self.fence_value, nil) >= 0
}

// A slot that no frame uses, a new one if there is none. Borrowed: valid until the
// next call.
@(private = "file", require_results)
d3d12_painter_free_slot :: proc(self: ^D3d12_Painter) -> (slot: ^D3d12_Slot, ok: bool) {
	for &used in self.slots {
		if !mln_gfx.weak_gpu_image_is_live(&used.frame) {
			return &used, true
		}
	}
	if len(self.slots) == MAX_SLOTS {
		return nil, false
	}
	device := mln_d3d12.device_device(&self.device)
	heap := d3d12.HEAP_PROPERTIES {
		Type = .DEFAULT,
	}
	desc := d3d12.RESOURCE_DESC {
		Dimension = .TEXTURE2D,
		Width = u64(SHEET_WIDTH),
		Height = SHEET_HEIGHT,
		DepthOrArraySize = 1,
		MipLevels = 1,
		Format = .R8G8B8A8_UNORM,
		SampleDesc = {Count = 1},
		Flags = {.ALLOW_RENDER_TARGET},
	}
	resource: ^d3d12.IResource
	code := device->CreateCommittedResource(
		&heap,
		{},
		&desc,
		{.COPY_SOURCE},
		nil,
		d3d12.IResource_UUID,
		(^rawptr)(&resource),
	)
	if code < 0 {
		return nil, false
	}
	rtv: d3d12.CPU_DESCRIPTOR_HANDLE
	self.rtv_heap->GetCPUDescriptorHandleForHeapStart(&rtv)
	rtv.ptr += uint(len(self.slots)) * self.rtv_step
	device->CreateRenderTargetView(resource, nil, rtv)
	append(&self.slots, D3d12_Slot{resource = resource, rtv = rtv})
	return &self.slots[len(self.slots) - 1], true
}

// The root signature of the sheet's shader: its `Params` as four constants (`b0`),
// the first of which is the time.
@(private = "file", require_results)
sheet_root_signature_make :: proc(device: ^d3d12.IDevice) -> (root_signature: ^d3d12.IRootSignature, ok: bool) {
	parameter := d3d12.ROOT_PARAMETER {
		ParameterType    = ._32BIT_CONSTANTS,
		ShaderVisibility = .PIXEL,
	}
	parameter.Constants = {
		Num32BitValues = 4,
	}
	desc := d3d12.ROOT_SIGNATURE_DESC {
		NumParameters = 1,
		pParameters   = &parameter,
	}
	blob: ^d3d12.IBlob
	if d3d12.SerializeRootSignature(&desc, ._1_0, &blob, nil) < 0 {
		return nil, false
	}
	defer blob->Release()
	code := device->CreateRootSignature(
		0,
		blob->GetBufferPointer(),
		blob->GetBufferSize(),
		d3d12.IRootSignature_UUID,
		(^rawptr)(&root_signature),
	)
	return root_signature, code >= 0
}

@(private = "file", require_results)
sheet_pipeline_make :: proc(
	device: ^d3d12.IDevice,
	root_signature: ^d3d12.IRootSignature,
) -> (
	pipeline: ^d3d12.IPipelineState,
	ok: bool,
) {
	compiler, compiler_err := mln_d3d12.shader_compiler_make(context.temp_allocator)
	if compiler_err != nil {
		return nil, false
	}
	defer mln_d3d12.shader_compiler_destroy(&compiler)
	compile :: proc(
		compiler: ^mln_d3d12.Shader_Compiler,
		stage: mln_gfx.Stage,
		entry_point: string,
	) -> (
		bytecode: d3d12.SHADER_BYTECODE,
		ok: bool,
	) {
		dxil, err := mln_d3d12.shader_compiler_compile_hlsl(
			compiler,
			stage,
			SHADER,
			entry_point,
			context.temp_allocator,
		)
		return {raw_data(dxil), len(dxil)}, err == nil
	}
	desc := d3d12.GRAPHICS_PIPELINE_STATE_DESC {
		pRootSignature = root_signature,
		VS = compile(&compiler, .Vertex, "vs_main") or_return,
		PS = compile(&compiler, .Fragment, "fs_main") or_return,
		SampleMask = max(u32),
		RasterizerState = {FillMode = .SOLID, CullMode = .NONE},
		PrimitiveTopologyType = .TRIANGLE,
		NumRenderTargets = 1,
		SampleDesc = {Count = 1},
	}
	desc.BlendState.RenderTarget[0].RenderTargetWriteMask = 0xf
	desc.RTVFormats[0] = .R8G8B8A8_UNORM
	code := device->CreateGraphicsPipelineState(&desc, d3d12.IPipelineState_UUID, (^rawptr)(&pipeline))
	return pipeline, code >= 0
}

// `resource`'s transition of all its subresources.
@(private = "file", require_results)
sheet_transition :: proc(
	resource: ^d3d12.IResource,
	before: d3d12.RESOURCE_STATES,
	after: d3d12.RESOURCE_STATES,
) -> d3d12.RESOURCE_BARRIER {
	barrier := d3d12.RESOURCE_BARRIER {
		Type = .TRANSITION,
	}
	barrier.Transition = {
		pResource   = resource,
		Subresource = d3d12.RESOURCE_BARRIER_ALL_SUBRESOURCES,
		StateBefore = before,
		StateAfter  = after,
	}
	return barrier
}
