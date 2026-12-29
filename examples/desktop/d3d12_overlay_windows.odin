package mln_examples_desktop

// The controls' overlay on D3D12: their meshes drawn over the map's frame, in
// its command list, blending premultiplied colors in gamma space.
//
// The textures and the frames' vertex and index buffers are the backend's
// `Gpu`'s, which destroys them once the frames that use them are done. The
// painter's own root signature, pipeline state and descriptor heap go through
// `mln_d3d12.d3d12_gpu_destroy_later` for the same reason, and so does a freed
// texture's descriptor on its way to the next texture.
//
// Each frame prepares what its draws read through the `Gpu` (`painter_prepare`),
// and then records the draws into the pass over the frame's buffer
// (`painter_draw`).

import "base:runtime"
import "core:fmt"
import win32 "core:sys/windows"

import mln_d3d12 "mln:backends/d3d12"
import mln_gfx "mln:gfx"
import "mln:support"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

@(private = "file")
LOG_TARGET :: "mln_desktop::d3d12_overlay"

// `screen_size` is in points, as the vertices are. D3D's clip space has y up,
// and the controls' points y down. Each texture's sampler is one of the four
// static ones, by its filter and wrap mode.
@(private = "file")
SHADER :: `
struct Constants {
    float2 screen_size;
    uint sampler_index;
};
ConstantBuffer<Constants> constants : register(b0);
Texture2D tex : register(t0);
SamplerState linear_clamp : register(s0);
SamplerState nearest_clamp : register(s1);
SamplerState linear_wrap : register(s2);
SamplerState nearest_wrap : register(s3);

struct Varyings {
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
    float4 color : COLOR0;
};

Varyings vs(float2 pos : POSITION, float2 uv : TEXCOORD, float4 color : COLOR) {
    Varyings out_;
    float2 clip = 2.0 * pos / constants.screen_size - 1.0;
    out_.position = float4(clip.x, -clip.y, 0.0, 1.0);
    out_.uv = uv;
    out_.color = color;
    return out_;
}

float4 ps(Varyings in_) : SV_Target {
    float4 texel;
    switch (constants.sampler_index) {
        case 0: texel = tex.Sample(linear_clamp, in_.uv); break;
        case 1: texel = tex.Sample(nearest_clamp, in_.uv); break;
        case 2: texel = tex.Sample(linear_wrap, in_.uv); break;
        default: texel = tex.Sample(nearest_wrap, in_.uv); break;
    }
    return in_.color * texel;
}
`

// The descriptors of the painter's heap: one for each of the controls' textures.
@(private = "file")
HEAP_SIZE :: 64
// The root parameters: the constants, then the texture's table.
@(private = "file")
CONSTANTS :: 0
@(private = "file")
TEXTURE :: 1

// One of the controls' textures, with the descriptor that binds it and the static
// sampler that samples it.
@(private = "file")
Painter_Texture :: struct {
	texture: mln_gfx.Texture_Id,
	slot:    u32,
	sampler: u32,
}

// The heap's slots that no texture or frame uses. The painter shares it with the
// slots that wait for the frames; only the render thread uses it.
@(private = "file")
Free_Slots :: struct {
	using arc: support.Arc,
	slots:     [dynamic]u32, // Owned.
}

@(private = "file")
free_slots_destroy :: proc(self: ^Free_Slots) {
	delete(self.slots)
}

// A draw with the slot and the static sampler of its texture.
@(private = "file")
Frame_Draw :: struct {
	using draw: Mesh_Mesh_Draw,
	slot:       u32,
	sampler:    u32,
}

// What a frame's draws read, which `painter_prepare` made.
@(private = "file")
Frame :: struct {
	vertex_buffer: d3d12.VERTEX_BUFFER_VIEW,
	index_buffer:  d3d12.INDEX_BUFFER_VIEW,
	screen_size:   [2]f32,
}

// Free it with `painter_destroy`.
@(private = "file")
Painter :: struct {
	root_signature:  ^d3d12.IRootSignature, // Owned: one reference.
	// The pipeline state, for the format it was made for. Owned: one reference.
	pipeline:        ^d3d12.IPipelineState,
	format:          dxgi.FORMAT,
	heap:            ^d3d12.IDescriptorHeap, // Owned: one reference.
	descriptor_size: u32,
	free_slots:      ^Free_Slots, // Strong.
	textures:        map[Texture_Id]Painter_Texture, // Owned.
	// The buffers of the last frame, which the next `painter_prepare` destroys.
	buffers:         [dynamic]mln_gfx.Buffer_Id, // Owned.
	// The frame's, until it is drawn.
	frame:           Maybe(Frame),
	draws:           [dynamic]Frame_Draw, // Owned.
}

// The overlay that paints the controls on D3D12, with a painter made with the
// first frame.
@(private = "file")
D3d12_Overlay :: struct {
	overlay:   mln_d3d12.Overlay,
	paint:     Shared_Paint, // Strong.
	painter:   Maybe(Painter), // Owned.
	failed:    bool,
	allocator: runtime.Allocator, // its own and the painter's
}

@(private = "file", rodata)
d3d12_overlay_vtable := mln_d3d12.Overlay_VTable {
	prepare = d3d12_overlay_prepare,
	draw    = d3d12_overlay_draw,
	destroy = d3d12_overlay_destroy,
}

// The overlay that paints the controls on D3D12, made with the first frame.
//
// Takes ownership of `paint` (one strong reference). Returns memory from
// `allocator`, which the painter's comes from too; free it with the `destroy` of
// its vtable, unless a target took it.
@(private, require_results)
d3d12_overlay :: proc(paint: Shared_Paint, allocator := context.allocator) -> ^mln_d3d12.Overlay {
	self := new(D3d12_Overlay, allocator)
	self^ = {
		overlay   = {&d3d12_overlay_vtable},
		paint     = paint,
		allocator = allocator,
	}
	return &self.overlay
}

// Applies the texture updates, then writes what the paint's draws read.
@(private = "file")
d3d12_overlay_prepare :: proc(overlay: ^mln_d3d12.Overlay, target: ^mln_d3d12.Overlay_Target) {
	self := container_of(overlay, D3d12_Overlay, "overlay")
	Make :: struct {
		target:    ^mln_d3d12.Overlay_Target,
		allocator: runtime.Allocator,
	}
	captures := Make{target, self.allocator}
	painter := init_painter(
		&self.painter,
		&self.failed,
		proc(captures: ^Make) -> (painter: Painter, err: Maybe(string)) {
			return painter_make(captures.target, captures.allocator)
		},
		&captures,
	)
	if painter == nil {
		return
	}
	gpu := target.gpu
	for buffer in painter.buffers {
		mln_gfx.destroy_unused(&gpu.gpu, {buffer})
	}
	clear(&painter.buffers)
	painter.frame = nil
	if err, failed := painter_set_format(painter, target).?; failed {
		support.log_event(.Error, LOG_TARGET, "The controls can't be drawn", {"error", err})
		self.failed = true
		return
	}
	paint := self.paint
	textures := paint.textures
	paint.textures = textures_delta_default(paint.contents_allocator)
	defer textures_delta_destroy(&textures)
	for &entry in textures.set {
		if err, failed := painter_update_texture(painter, gpu, entry.id, &entry.delta).?; failed {
			support.log_event(.Error, LOG_TARGET, "A texture of the controls can't be updated", {"error", err})
		}
	}
	if err, failed := painter_prepare(painter, target, paint.primitives[:], paint.pixels_per_point).?; failed {
		support.log_event(.Error, LOG_TARGET, "The controls can't be drawn", {"error", err})
		self.failed = true
	}
	for id in textures.free {
		painter_remove_texture(painter, gpu, id)
	}
}

@(private = "file")
d3d12_overlay_draw :: proc(overlay: ^mln_d3d12.Overlay, pass: ^mln_d3d12.Custom_Layer_Pass, size: mln_gfx.Size) {
	self := container_of(overlay, D3d12_Overlay, "overlay")
	if painter, ok := &self.painter.?; ok {
		painter_draw(painter, pass, size)
	}
}

@(private = "file")
d3d12_overlay_destroy :: proc(overlay: ^mln_d3d12.Overlay, gpu: ^mln_d3d12.D3d12_Gpu) {
	self := container_of(overlay, D3d12_Overlay, "overlay")
	if painter, ok := &self.painter.?; ok {
		painter_destroy(painter, gpu)
	}
	support.arc_release(self.paint)
	free(self, self.allocator)
}

// The error of a call of Direct3D's that should have made `what`; nil where it
// succeeded. In temp memory.
@(private = "file", require_results)
d3d12_error :: proc(what: string, code: win32.HRESULT) -> Maybe(string) {
	return fmt.tprintf("%s: 0x%08X", what, u32(code)) if code < 0 else nil
}

// A static sampler of `register`, with `filter` and `address` on every axis.
@(private = "file", require_results)
static_sampler :: proc(
	register: u32,
	filter: d3d12.FILTER,
	address: d3d12.TEXTURE_ADDRESS_MODE,
) -> d3d12.STATIC_SAMPLER_DESC {
	return {
		Filter = filter,
		AddressU = address,
		AddressV = address,
		AddressW = address,
		MaxAnisotropy = 1,
		ComparisonFunc = .NEVER,
		BorderColor = .TRANSPARENT_BLACK,
		MaxLOD = max(f32),
		ShaderRegister = register,
		ShaderVisibility = .PIXEL,
	}
}

// The root signature: the constants (`b0`, three values), the texture's table
// (`t0`), and the four static samplers (`s0` to `s3`). The error lives in temp
// memory.
@(private = "file", require_results)
create_root_signature :: proc(device: ^d3d12.IDevice) -> (root_signature: ^d3d12.IRootSignature, err: Maybe(string)) {
	range := d3d12.DESCRIPTOR_RANGE {
		RangeType      = .SRV,
		NumDescriptors = 1,
	}
	parameters: [2]d3d12.ROOT_PARAMETER
	parameters[CONSTANTS].ParameterType = ._32BIT_CONSTANTS
	parameters[CONSTANTS].Constants = {
		Num32BitValues = 3,
	}
	parameters[TEXTURE].ParameterType = .DESCRIPTOR_TABLE
	parameters[TEXTURE].DescriptorTable = {1, &range}
	parameters[TEXTURE].ShaderVisibility = .PIXEL
	samplers := [4]d3d12.STATIC_SAMPLER_DESC {
		static_sampler(0, .MIN_MAG_MIP_LINEAR, .CLAMP),
		static_sampler(1, .MIN_MAG_MIP_POINT, .CLAMP),
		static_sampler(2, .MIN_MAG_MIP_LINEAR, .WRAP),
		static_sampler(3, .MIN_MAG_MIP_POINT, .WRAP),
	}
	desc := d3d12.ROOT_SIGNATURE_DESC {
		NumParameters     = len(parameters),
		pParameters       = &parameters[0],
		NumStaticSamplers = len(samplers),
		pStaticSamplers   = &samplers[0],
		Flags             = {.ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT},
	}
	blob: ^d3d12.IBlob
	d3d12_error("root signature", d3d12.SerializeRootSignature(&desc, ._1_0, &blob, nil)) or_return
	defer blob->Release()
	code := device->CreateRootSignature(
		0,
		blob->GetBufferPointer(),
		blob->GetBufferSize(),
		d3d12.IRootSignature_UUID,
		(^rawptr)(&root_signature),
	)
	d3d12_error("root signature", code) or_return
	return root_signature, nil
}

// The pipeline state of the painter's shaders for `format`. The error lives in
// temp memory.
@(private = "file", require_results)
create_pipeline :: proc(
	device: ^d3d12.IDevice,
	root_signature: ^d3d12.IRootSignature,
	format: dxgi.FORMAT,
) -> (
	pipeline: ^d3d12.IPipelineState,
	err: Maybe(string),
) {
	compiler, compiler_err := mln_d3d12.shader_compiler_make(context.temp_allocator)
	gpu_error_text(compiler_err) or_return
	defer mln_d3d12.shader_compiler_destroy(&compiler)
	compile :: proc(
		compiler: ^mln_d3d12.Shader_Compiler,
		stage: mln_gfx.Stage,
		entry_point: string,
	) -> (
		bytecode: d3d12.SHADER_BYTECODE,
		err: Maybe(string),
	) {
		dxil, compile_err := mln_d3d12.shader_compiler_compile_hlsl(
			compiler,
			stage,
			SHADER,
			entry_point,
			context.temp_allocator,
		)
		gpu_error_text(compile_err) or_return
		return {raw_data(dxil), len(dxil)}, nil
	}
	vertex := compile(&compiler, .Vertex, "vs") or_return
	fragment := compile(&compiler, .Fragment, "ps") or_return
	element :: proc(name: cstring, format: dxgi.FORMAT, offset: u32) -> d3d12.INPUT_ELEMENT_DESC {
		return {SemanticName = name, Format = format, AlignedByteOffset = offset, InputSlotClass = .PER_VERTEX_DATA}
	}
	elements := [3]d3d12.INPUT_ELEMENT_DESC {
		element("POSITION", .R32G32_FLOAT, 0),
		element("TEXCOORD", .R32G32_FLOAT, 8),
		element("COLOR", .R8G8B8A8_UNORM, 16),
	}
	desc := d3d12.GRAPHICS_PIPELINE_STATE_DESC {
		pRootSignature = root_signature,
		VS = vertex,
		PS = fragment,
		SampleMask = max(u32),
		RasterizerState = {FillMode = .SOLID, CullMode = .NONE, DepthClipEnable = true},
		InputLayout = {pInputElementDescs = &elements[0], NumElements = len(elements)},
		PrimitiveTopologyType = .TRIANGLE,
		NumRenderTargets = 1,
		SampleDesc = {Count = 1},
	}
	desc.RTVFormats[0] = format
	// Blend premultiplied colors.
	desc.BlendState.RenderTarget[0] = {
		BlendEnable           = true,
		SrcBlend              = .ONE,
		DestBlend             = .INV_SRC_ALPHA,
		BlendOp               = .ADD,
		SrcBlendAlpha         = .INV_DEST_ALPHA,
		DestBlendAlpha        = .ONE,
		BlendOpAlpha          = .ADD,
		RenderTargetWriteMask = 0xf,
	}
	code := device->CreateGraphicsPipelineState(&desc, d3d12.IPipelineState_UUID, (^rawptr)(&pipeline))
	d3d12_error("pipeline state", code) or_return
	return pipeline, nil
}

// Returns memory from `allocator`; free it with `painter_destroy`. The error
// lives in temp memory.
@(private = "file", require_results)
painter_make :: proc(
	target: ^mln_d3d12.Overlay_Target,
	allocator := context.allocator,
) -> (
	painter: Painter,
	err: Maybe(string),
) {
	device := mln_d3d12.device_device(&target.gpu.device)
	painter.format = target.format
	painter.root_signature = create_root_signature(device) or_return
	defer if err != nil {
		painter.root_signature->Release()
	}
	painter.pipeline = create_pipeline(device, painter.root_signature, target.format) or_return
	desc := d3d12.DESCRIPTOR_HEAP_DESC {
		Type           = .CBV_SRV_UAV,
		NumDescriptors = HEAP_SIZE,
		Flags          = {.SHADER_VISIBLE},
	}
	code := device->CreateDescriptorHeap(&desc, d3d12.IDescriptorHeap_UUID, (^rawptr)(&painter.heap))
	if err = d3d12_error("descriptor heap", code); err != nil {
		painter.pipeline->Release()
		return
	}
	painter.descriptor_size = device->GetDescriptorHandleIncrementSize(.CBV_SRV_UAV)
	painter.free_slots = support.arc_create(Free_Slots{}, free_slots_destroy, allocator)
	painter.free_slots.slots = make([dynamic]u32, 0, HEAP_SIZE, allocator)
	for slot in 0 ..< u32(HEAP_SIZE) {
		append(&painter.free_slots.slots, HEAP_SIZE - 1 - slot)
	}
	painter.textures = make(map[Texture_Id]Painter_Texture, allocator)
	painter.buffers = make([dynamic]mln_gfx.Buffer_Id, allocator)
	painter.draws = make([dynamic]Frame_Draw, allocator)
	return painter, nil
}

// Keeps `object`, a reference that it takes, until the frames so far are done.
@(private = "file")
release_later :: proc(gpu: ^mln_d3d12.D3d12_Gpu, object: ^win32.IUnknown, allocator: runtime.Allocator) {
	mln_d3d12.d3d12_gpu_destroy_later(gpu, support.erased_make(object, proc(object: ^^win32.IUnknown) {
				object^->Release()
			}, allocator))
}

// Destroys what the painter made, once the frames that use it are done. Nothing
// draws any more where `gpu` is nil: the backend's `Gpu` is gone, and what was
// made on it.
@(private = "file")
painter_destroy :: proc(self: ^Painter, gpu: ^mln_d3d12.D3d12_Gpu) {
	objects := [3]^win32.IUnknown{self.root_signature, self.pipeline, self.heap}
	if gpu == nil {
		for object in objects {
			object->Release()
		}
	} else {
		for _, texture in self.textures {
			mln_gfx.destroy_unused(&gpu.gpu, {texture.texture})
		}
		for buffer in self.buffers {
			mln_gfx.destroy_unused(&gpu.gpu, {buffer})
		}
		for object in objects {
			release_later(gpu, object, self.buffers.allocator)
		}
	}
	delete(self.textures)
	delete(self.buffers)
	delete(self.draws)
	support.arc_release(self.free_slots)
	self^ = {}
}

// Makes the pipeline state for the target's format, unless it is the one it has.
// The error lives in temp memory.
@(private = "file", require_results)
painter_set_format :: proc(self: ^Painter, target: ^mln_d3d12.Overlay_Target) -> (err: Maybe(string)) {
	if self.format == target.format {
		return nil
	}
	device := mln_d3d12.device_device(&target.gpu.device)
	pipeline := create_pipeline(device, self.root_signature, target.format) or_return
	release_later(target.gpu, self.pipeline, self.buffers.allocator)
	self.pipeline, self.format = pipeline, target.format
	return nil
}

@(private = "file", require_results)
painter_cpu_slot :: proc(self: ^Painter, slot: u32) -> (handle: d3d12.CPU_DESCRIPTOR_HANDLE) {
	self.heap->GetCPUDescriptorHandleForHeapStart(&handle)
	handle.ptr += uint(slot * self.descriptor_size)
	return handle
}

@(private = "file", require_results)
painter_gpu_slot :: proc(self: ^Painter, slot: u32) -> (handle: d3d12.GPU_DESCRIPTOR_HANDLE) {
	self.heap->GetGPUDescriptorHandleForHeapStart(&handle)
	handle.ptr += u64(slot * self.descriptor_size)
	return handle
}

// Frees the texture `id`, if the painter has it: its descriptor is another
// texture's to take once the frames that draw with it are done, when the `Gpu`
// destroys the texture too.
@(private = "file")
painter_remove_texture :: proc(self: ^Painter, gpu: ^mln_d3d12.D3d12_Gpu, id: Texture_Id) {
	Freed :: struct {
		free_slots: ^Free_Slots, // Strong.
		slot:       u32,
	}
	if id not_in self.textures {
		return
	}
	_, texture := delete_key(&self.textures, id)
	mln_gfx.destroy_unused(&gpu.gpu, {texture.texture})
	freed := support.erased_make(Freed{support.arc_clone(self.free_slots), texture.slot}, proc(freed: ^Freed) {
			append(&freed.free_slots.slots, freed.slot)
			support.arc_release(freed.free_slots)
		}, self.buffers.allocator)
	mln_d3d12.d3d12_gpu_destroy_later(gpu, freed)
}

// Applies one of the controls' texture updates: a whole new texture, or a region
// of an existing one. The error lives in temp memory.
@(private = "file", require_results)
painter_update_texture :: proc(
	self: ^Painter,
	gpu: ^mln_d3d12.D3d12_Gpu,
	id: Texture_Id,
	delta: ^Image_Delta,
) -> (
	err: Maybe(string),
) {
	extent, pixels, ok := mesh_texture_pixels(delta, context.temp_allocator)
	if !ok {
		return nil
	}
	size := mln_gfx.Size{extent[0], extent[1]}
	if pos, partial := delta.pos.?; partial {
		if texture, known := self.textures[id]; known {
			region := mln_gfx.Texture_Region{u32(pos[0]), u32(pos[1]), size}
			return gpu_error_text(mln_gfx.gpu_write_texture(&gpu.gpu, texture.texture, region, pixels))
		}
		return nil
	}
	painter_remove_texture(self, gpu, id)
	slot, has_slot := pop_safe(&self.free_slots.slots)
	if !has_slot {
		return "the controls' textures fill the painter's descriptor heap"
	}
	defer if err != nil {
		append(&self.free_slots.slots, slot)
	}
	texture := mesh_create_texture(&gpu.gpu, size, pixels) or_return
	resource, _, has_resource := mln_d3d12.d3d12_gpu_native_texture(gpu, texture)
	if !has_resource {
		mln_gfx.destroy_unused(&gpu.gpu, {texture})
		return "the controls' texture: no resource"
	}
	// No frame reads a free slot's descriptor.
	device := mln_d3d12.device_device(&gpu.device)
	device->CreateShaderResourceView(resource, nil, painter_cpu_slot(self, slot))
	sampler: u32
	if delta.options.magnification == .Nearest {
		sampler += 1
	}
	if delta.options.wrap_mode != .Clamp_To_Edge {
		sampler += 2
	}
	self.textures[id] = {texture, slot, sampler}
	return nil
}

// Writes the meshes' vertices and indexes to the frame's buffers, and lists their
// draws. The error lives in temp memory.
@(private = "file", require_results)
painter_prepare :: proc(
	self: ^Painter,
	target: ^mln_d3d12.Overlay_Target,
	primitives: []Clipped_Shape,
	pixels_per_point: f32,
) -> (
	err: Maybe(string),
) {
	frame, ok := mesh_prepare_frame(
		primitives,
		{target.size.width, target.size.height},
		pixels_per_point,
		Texture_Id(0) in self.textures,
		context.temp_allocator,
	)
	if !ok {
		return nil
	}
	vertex_buffer, index_buffer := mesh_create_buffers(&target.gpu.gpu, &frame) or_return
	append(&self.buffers, vertex_buffer, index_buffer)
	vertex_address, has_vertices := mln_d3d12.d3d12_gpu_buffer_address(target.gpu, vertex_buffer)
	index_address, has_indices := mln_d3d12.d3d12_gpu_buffer_address(target.gpu, index_buffer)
	if !has_vertices || !has_indices {
		return "the meshes' buffers"
	}
	clear(&self.draws)
	for draw in frame.draws {
		texture := self.textures[draw.texture_id] or_continue
		append(&self.draws, Frame_Draw{draw, texture.slot, texture.sampler})
	}
	self.frame = Frame {
		vertex_buffer = {vertex_address, u32(len(frame.vertices)), MESH_VERTEX_STRIDE},
		index_buffer  = {index_address, u32(len(frame.indices)), .R32_UINT},
		screen_size   = frame.screen_size,
	}
	return nil
}

// Records the frame's draws into the pass, clipped to their rectangles.
@(private = "file")
painter_draw :: proc(self: ^Painter, pass: ^mln_d3d12.Custom_Layer_Pass, size: mln_gfx.Size) {
	frame, prepared := self.frame.?
	if !prepared {
		return
	}
	self.frame = nil
	list := pass.command_list
	list->SetDescriptorHeaps(1, &self.heap)
	list->SetGraphicsRootSignature(self.root_signature)
	list->SetPipelineState(self.pipeline)
	list->IASetPrimitiveTopology(.TRIANGLELIST)
	list->IASetVertexBuffers(0, 1, &frame.vertex_buffer)
	list->IASetIndexBuffer(&frame.index_buffer)
	viewport := d3d12.VIEWPORT {
		Width    = f32(size.width),
		Height   = f32(size.height),
		MaxDepth = 1,
	}
	list->RSSetViewports(1, &viewport)
	list->SetGraphicsRoot32BitConstants(CONSTANTS, len(frame.screen_size), &frame.screen_size, 0)
	for draw in self.draws {
		clip := draw.clip
		rect := d3d12.RECT{i32(clip[0]), i32(clip[1]), i32(clip[2]), i32(clip[3])}
		list->RSSetScissorRects(1, &rect)
		list->SetGraphicsRoot32BitConstant(CONSTANTS, draw.sampler, 2)
		list->SetGraphicsRootDescriptorTable(TEXTURE, painter_gpu_slot(self, draw.slot))
		list->DrawIndexedInstanced(draw.index_count, 1, draw.first_index, i32(draw.first_vertex), 0)
	}
}
