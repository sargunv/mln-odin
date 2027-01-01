package mln_backends_d3d12

import "core:fmt"
import "core:mem"
import mln_gfx "mln:gfx"
import "mln:support"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

// The buffers, textures, samplers, bindings and geometry of a `D3d12_Gpu`: making,
// writing and destroying them.

@(private)
d3d12_gpu_create_buffer :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Buffer_Desc,
) -> (
	id: mln_gfx.Buffer_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	if desc.size > u64(max(int)) / WINDOWS - BUFFER_ALIGNMENT {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: a buffer of %d bytes", desc.label, desc.size))
	}
	made := Buffer {
		size  = u64(mem.align_forward_uint(uint(max(desc.size, 4)), 4)),
		usage = desc.usage,
	}
	switch desc.usage {
	case .Uniform, .Storage:
		windows := mln_gfx.window_ring_make_buffer(&self.windows, made.size, BUFFER_ALIGNMENT, self.allocator)
		defer if err != nil {
			mln_gfx.buffer_windows_destroy(&windows)
		}
		total := u64(windows.stride) * u64(self.windows.count)
		made.memory = memory_buffer(&self.memory, .Cpu_To_Gpu, total) or_return
		// Every window holds the contents, zeros, as reused memory holds another buffer's
		// bytes. No work reads the new memory.
		buffer_memory_zero(&made.memory, int(total))
		made.windows = windows
	case .Vertex, .Index:
		made.memory = memory_buffer(&self.memory, .Gpu_Only, made.size) or_return
	}
	return mln_gfx.slot_map_insert(&self.buffers, made), nil
}

@(private)
d3d12_gpu_write_buffer :: proc(
	gpu: ^mln_gfx.Gpu,
	buffer: mln_gfx.Buffer_Id,
	offset: u64,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	entry := mln_gfx.slot_map_require(&self.buffers, buffer) or_return
	mln_gfx.check_write(offset, len(data), entry.size) or_return
	if len(data) == 0 {
		return nil
	}
	start := int(offset)
	if windows, windowed := &entry.windows.?; windowed {
		if mln_gfx.buffer_windows_matches(windows, start, data) {
			return nil
		}
		window := d3d12_gpu_open_window(self) or_return
		// The batches that read this window have finished.
		at, bytes := mln_gfx.window_ring_write(&self.windows, buffer, windows, window, start, data)
		buffer_memory_write(&entry.memory, at, bytes)
		return nil
	}
	resource := entry.memory.resource
	length := u64(len(data))
	upload, from := d3d12_gpu_stage(self, length, 4) or_return
	// No batch that reads these bytes runs.
	buffer_memory_write(upload, int(from), data)
	list := d3d12_gpu_copy_list(self) or_return
	// Both buffers live until the copy finishes: the upload page until its batch does, and
	// the buffer's memory as destroyed buffers' does. The barrier waits for the work before,
	// which reads the buffer in the common state it decayed to.
	if resource not_in self.copied {
		barrier(list, {transition(resource, d3d12.RESOURCE_STATE_COMMON, {.COPY_DEST})})
		self.copied[resource] = {}
	}
	list->CopyBufferRegion(resource, entry.memory.offset + offset, upload.resource, upload.offset + from, length)
	return nil
}

@(private)
d3d12_gpu_create_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Texture_Desc,
) -> (
	id: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	size := desc.size
	if size.width == 0 || size.height == 0 || size.width > MAX_TEXTURE_SIZE || size.height > MAX_TEXTURE_SIZE {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("a texture of %dx%d", size.width, size.height))
	}
	sample_count := mln_gfx.check_samples(desc, self.caps.sample_counts) or_return
	mip_levels := mln_gfx.check_mips(desc) or_return
	format := TEXTURE_FORMATS[desc.format]
	depth := mln_gfx.texture_format_is_depth(desc.format)
	resource_format := format
	if depth && desc.usage.sampled {
		typeless, samples := depth_resource_format(desc.format)
		if !samples {
			return {}, unsupported_sampling(desc.format)
		}
		resource_format = typeless
	}
	flags: d3d12.RESOURCE_FLAGS
	if desc.usage.render_target {
		flags += {.ALLOW_DEPTH_STENCIL} if depth else {.ALLOW_RENDER_TARGET}
	}
	// `generate_mipmaps` draws each level from the one before.
	if desc.mipmapped {
		flags += {.ALLOW_RENDER_TARGET}
	}
	if depth && !desc.usage.sampled {
		flags += {.DENY_SHADER_RESOURCE}
	}
	resource_desc := d3d12.RESOURCE_DESC {
		Dimension = .TEXTURE2D,
		Width = u64(size.width),
		Height = size.height,
		DepthOrArraySize = 1,
		MipLevels = u16(mip_levels),
		Format = resource_format,
		SampleDesc = {Count = u32(sample_count)},
		Layout = .UNKNOWN,
		Flags = flags,
	}
	info := mln_gfx.Texture_Info {
		format       = desc.format,
		size         = size,
		usage        = desc.usage,
		sample_count = sample_count,
	}
	rest := rest_state(desc.format, desc.usage)
	texel, _ := mln_gfx.texture_format_bytes_per_texel(desc.format)
	bytes := u64(size.width) * u64(size.height) * u64(texel if texel != 0 else 8) * u64(sample_count)
	device := device_device(&self.device)
	memory := memory_texture(&self.memory, device, resource_desc, bytes, rest) or_return
	id = d3d12_gpu_insert_texture(self, memory, format, info, rest, desc.mipmapped) or_return
	if desc.usage.render_target || desc.mipmapped {
		if failed := d3d12_gpu_clear_new_target(self, id, depth); failed != nil {
			mln_gfx.destroy_unused(gpu, {id})
			return {}, failed
		}
	}
	return id, nil
}

@(private = "file")
unsupported_sampling :: proc(format: mln_gfx.Texture_Format) -> mln_gfx.Gpu_Error {
	return mln_gfx.Gpu_Error_Unsupported(
		fmt.tprintf("sampling a %s texture", mln_gfx.texture_format_debug_names[format]),
	)
}

// The state of a texture between passes and copies: a sampled one's lets both stages read
// it.
@(private = "file")
rest_state :: proc(format: mln_gfx.Texture_Format, usage: mln_gfx.Texture_Usage) -> d3d12.RESOURCE_STATES {
	switch {
	case usage.sampled:
		return d3d12.RESOURCE_STATE_ALL_SHADER_RESOURCE
	case usage.render_target && mln_gfx.texture_format_is_depth(format):
		return {.DEPTH_WRITE}
	case usage.render_target:
		return {.RENDER_TARGET}
	}
	return d3d12.RESOURCE_STATE_COMMON
}

// Takes ownership of `memory`.
@(private)
d3d12_gpu_insert_texture :: proc(
	self: ^D3d12_Gpu,
	memory: Texture_Memory,
	format: dxgi.FORMAT,
	info: mln_gfx.Texture_Info,
	rest: d3d12.RESOURCE_STATES,
	mipmapped: bool,
) -> (
	id: mln_gfx.Texture_Id,
	err: mln_gfx.Gpu_Error,
) {
	texture := Texture {
		memory    = memory,
		info      = info,
		format    = format,
		rest      = rest,
		mipmapped = mipmapped,
		mips      = make([dynamic]Mip_Views, self.allocator),
	}
	if failed := d3d12_gpu_make_views(self, &texture); failed != nil {
		garbage := Garbage(texture)
		d3d12_gpu_free(self, &garbage)
		return {}, failed
	}
	return mln_gfx.slot_map_insert(&self.textures, texture), nil
}

// A view of `level` of a 2D texture's plane `plane`, which reads it as `format`.
@(private)
@(require_results)
level_view :: proc(format: dxgi.FORMAT, level, plane: u32) -> (desc: d3d12.SHADER_RESOURCE_VIEW_DESC) {
	desc.Format = format
	desc.ViewDimension = .TEXTURE2D
	desc.Shader4ComponentMapping = d3d12.DEFAULT_SHADER_4_COMPONENT_MAPPING
	desc.Texture2D = {
		MostDetailedMip = level,
		MipLevels       = 1,
		PlaneSlice      = plane,
	}
	return desc
}

// Makes the views of `texture` that its usage needs, into descriptors no work reads.
@(private = "file")
d3d12_gpu_make_views :: proc(self: ^D3d12_Gpu, texture: ^Texture) -> mln_gfx.Gpu_Error {
	info, device, resource := texture.info, device_device(&self.device), texture.memory.resource
	depth := texture_is_depth(info)
	if info.usage.sampled {
		view: d3d12.SHADER_RESOURCE_VIEW_DESC
		if depth {
			format := info.format.? or_else .Depth16_Unorm
			srv_format, samples := depth_srv_format(format)
			if !samples {
				return unsupported_sampling(format)
			}
			view = level_view(srv_format, 0, 0)
		}
		slot := cpu_descriptors_allocate(&self.srv_heap, device) or_return
		device->CreateShaderResourceView(resource, &view if depth else nil, slot.handle)
		texture.srv = slot
	}
	if info.usage.render_target && depth {
		slot := cpu_descriptors_allocate(&self.dsv_heap, device) or_return
		view := d3d12.DEPTH_STENCIL_VIEW_DESC {
			Format        = texture.format,
			ViewDimension = .TEXTURE2DMS if info.sample_count > 1 else .TEXTURE2D,
		}
		device->CreateDepthStencilView(resource, &view, slot.handle)
		texture.dsv = slot
	} else if info.usage.render_target {
		slot := cpu_descriptors_allocate(&self.rtv_heap, device) or_return
		view := d3d12.RENDER_TARGET_VIEW_DESC {
			Format        = texture.format,
			ViewDimension = .TEXTURE2DMS,
		}
		device->CreateRenderTargetView(resource, &view if info.sample_count > 1 else nil, slot.handle)
		texture.rtv = slot
	}
	if !texture.mipmapped {
		return nil
	}
	desc: d3d12.RESOURCE_DESC
	resource->GetDesc(&desc)
	for level in 1 ..< u32(desc.MipLevels) {
		srv := cpu_descriptors_allocate(&self.srv_heap, device) or_return
		rtv, failed := cpu_descriptors_allocate(&self.rtv_heap, device)
		if failed != nil {
			cpu_descriptors_free(&self.srv_heap, srv)
			return failed
		}
		srv_view := level_view(texture.format, level - 1, 0)
		device->CreateShaderResourceView(resource, &srv_view, srv.handle)
		rtv_view := d3d12.RENDER_TARGET_VIEW_DESC {
			Format        = texture.format,
			ViewDimension = .TEXTURE2D,
		}
		rtv_view.Texture2D.MipSlice = level
		device->CreateRenderTargetView(resource, &rtv_view, rtv.handle)
		append(&texture.mips, Mip_Views{srv, rtv})
	}
	return nil
}

// Clears the new render target `texture` to zeros in the copy list, as new memory holds:
// D3D12 can't use a placed render target until a discard, clear or copy, and the renderer
// reads a depth it didn't clear in `fill-extrusion-multiple/stencil-wrap`. A texture that
// only the generation of its mips draws into has its mips cleared and its level 0, which
// its writes fill, discarded.
@(private = "file")
d3d12_gpu_clear_new_target :: proc(self: ^D3d12_Gpu, texture: mln_gfx.Texture_Id, depth: bool) -> mln_gfx.Gpu_Error {
	list := d3d12_gpu_copy_list(self) or_return
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	resource, rest := entry.memory.resource, entry.rest
	target: d3d12.RESOURCE_STATES = {.DEPTH_WRITE} if depth else {.RENDER_TARGET}
	if rest != target {
		barrier(list, {transition(resource, rest, target)})
	}
	zeros: [4]f32
	for views in entry.mips {
		list->ClearRenderTargetView(views.rtv.handle, &zeros, 0, nil)
	}
	if rtv, ok := entry.rtv.?; ok {
		list->ClearRenderTargetView(rtv.handle, &zeros, 0, nil)
	} else if dsv, has_depth := entry.dsv.?; has_depth {
		flags := d3d12.CLEAR_FLAGS{.DEPTH}
		if texture_has_stencil(entry.info) {
			flags += {.STENCIL}
		}
		list->ClearDepthStencilView(dsv.handle, flags, 0, 0, 0, nil)
	} else {
		level := d3d12.DISCARD_REGION {
			NumSubresources = 1,
		}
		list->DiscardResource(resource, &level)
	}
	if rest != target {
		barrier(list, {transition(resource, target, rest)})
	}
	return nil
}

@(private)
d3d12_gpu_copy_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	source: mln_gfx.Copy_Source,
	regions: []mln_gfx.Texture_Copy,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("copying an image")
	}
	src: ^d3d12.IResource // Borrowed: valid for the call.
	state: d3d12.RESOURCE_STATES
	ready: Maybe(D3d12_Ready) // Borrowed: valid for the call.
	external: ^mln_gfx.Gpu_Image // nil for a texture of this `Gpu`.
	switch from in source {
	case mln_gfx.Texture_Id:
		of := mln_gfx.slot_map_require(&self.textures, from) or_return
		if !of.info.usage.copy_src {
			return mln_gfx.Gpu_Error_Invalid("incompatible D3D12 source")
		}
		src, state = of.memory.resource, of.rest
	case ^mln_gfx.Gpu_Image:
		image := mln_gfx.gpu_image_downcast(from, D3d12_Image)
		if image == nil {
			return mln_gfx.Gpu_Error_Unsupported("expected a D3D12 image")
		}
		src, state, ready, external = image.resource, image.state, image.ready, from
	}
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	if texture_memory_is_video_plane(&entry.memory) {
		return mln_gfx.Gpu_Error_Invalid("a write to a video frame's plane")
	}
	owner: ^d3d12.IDevice
	src->GetDevice(d3d12.IDevice_UUID, (^rawptr)(&owner))
	same_device := owner == device_device(&self.device)
	com_release(&owner)
	desc: d3d12.RESOURCE_DESC
	src->GetDesc(&desc)
	if !same_device ||
	   desc.Width > u64(max(u32)) ||
	   desc.Dimension != .TEXTURE2D ||
	   desc.SampleDesc.Count != 1 ||
	   desc.Format != entry.format ||
	   !entry.info.usage.sampled ||
	   entry.info.format != .Rgba8_Unorm ||
	   src == entry.memory.resource {
		return mln_gfx.Gpu_Error_Invalid("incompatible D3D12 image")
	}
	src_size := mln_gfx.Size{u32(desc.Width), desc.Height}
	for region in regions {
		region := region
		mln_gfx.texture_copy_validate(&region, src_size, entry.info.size) or_return
	}
	if len(regions) == 0 {
		return nil
	}
	// A texture of this `Gpu` has what the frame's passes before drew, so its copy goes
	// after them, into their list.
	list: ^d3d12.IGraphicsCommandList
	if external == nil {
		list = d3d12_gpu_frame_list(self) or_return
	} else {
		list = d3d12_gpu_copy_list(self) or_return
	}
	if fence, waits := ready.?; waits {
		append(&self.waits, Fence_Value{com_clone(fence.fence), fence.value})
	}
	dst, rest := entry.memory.resource, entry.rest
	COPY_SOURCE :: d3d12.RESOURCE_STATES{.COPY_SOURCE}
	COPY_DEST :: d3d12.RESOURCE_STATES{.COPY_DEST}
	// Both resources live through submission, and return to their resting states.
	before := [2]d3d12.RESOURCE_BARRIER{transition(dst, rest, COPY_DEST), transition(src, state, COPY_SOURCE)}
	after := [2]d3d12.RESOURCE_BARRIER{transition(dst, COPY_DEST, rest), transition(src, COPY_SOURCE, state)}
	count := 1 if state == COPY_SOURCE else 2
	from, to := texture_location(src), texture_location(dst)
	barrier(list, before[:count])
	for region in regions {
		area := region_box(region.source)
		list->CopyTextureRegion(&to, region.x, region.y, 0, &from, &area)
	}
	barrier(list, after[:count])
	if external != nil {
		release :: proc(source: ^^mln_gfx.Gpu_Image) {
			support.arc_release(source^)
		}
		d3d12_gpu_destroy_later(self, support.erased_make(support.arc_clone(external), release, self.allocator))
	}
	return nil
}

@(private)
d3d12_gpu_write_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
	data: []u8,
) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	region := region
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	if texture_memory_is_video_plane(&entry.memory) {
		return mln_gfx.Gpu_Error_Invalid("a write to a video frame's plane")
	}
	if !entry.info.usage.sampled {
		return mln_gfx.Gpu_Error_Invalid("a write to a texture that isn't sampled")
	}
	format, known := entry.info.format.?
	if !known {
		return mln_gfx.Gpu_Error_Invalid("a texture of no known format")
	}
	bytes_per_row := mln_gfx.texture_region_write_bytes_per_row(&region, entry.info.size, format, data) or_return
	if len(data) == 0 {
		return nil
	}
	row_pitch := mem.align_forward_int(bytes_per_row, d3d12.TEXTURE_DATA_PITCH_ALIGNMENT)
	rows := int(region.size.height)
	length := u64(row_pitch * rows)
	upload, from := d3d12_gpu_stage(self, length, d3d12.TEXTURE_DATA_PLACEMENT_ALIGNMENT) or_return
	// No batch that reads these bytes runs.
	bytes := buffer_memory_bytes(upload)[from:][:length]
	for row in 0 ..< rows {
		copy(bytes[row * row_pitch:][:bytes_per_row], data[row * bytes_per_row:])
	}
	list := d3d12_gpu_copy_list(self) or_return
	resource := entry.memory.resource
	dst := texture_location(resource)
	src := buffer_location(
		upload.resource,
		upload.offset + from,
		{entry.format, region.size.width, region.size.height, 1, u32(row_pitch)},
	)
	barrier(list, {transition(resource, entry.rest, {.COPY_DEST})})
	list->CopyTextureRegion(&dst, region.x, region.y, 0, &src, nil)
	barrier(list, {transition(resource, {.COPY_DEST}, entry.rest)})
	return nil
}

// Draws each level from the one before, in the frame's commands.
@(private)
d3d12_gpu_generate_mipmaps :: proc(gpu: ^mln_gfx.Gpu, texture: mln_gfx.Texture_Id) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("generating mips")
	}
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	if !entry.mipmapped {
		return mln_gfx.Gpu_Error_Invalid("generating the mips of a texture without them")
	}
	if len(entry.mips) == 0 {
		return nil
	}
	device := device_device(&self.device)
	if self.mipmapper == nil {
		self.mipmapper = mipmapper_make(device, &self.compiler, self.allocator) or_return
	}
	mipmapper, made := &self.mipmapper.?
	if !made {
		return mln_gfx.Gpu_Error_Unknown_Id("mipmapper")
	}
	list := d3d12_gpu_frame_list(self) or_return
	resource, rest, size := entry.memory.resource, entry.rest, entry.info.size
	pipeline := mipmapper_pipeline(mipmapper, device, entry.format) or_return
	tables := make([dynamic]u32, 0, len(entry.mips), context.temp_allocator)
	for views in entry.mips {
		handles: [TABLE_SIZE]d3d12.CPU_DESCRIPTOR_HANDLE
		handles[0] = views.srv.handle
		table, failed := table_heap_allocate(&self.tables, device, handles)
		if failed != nil {
			for made in tables {
				table_heap_free(&self.tables, made)
			}
			return failed
		}
		append(&tables, table)
	}
	// The barriers return each level that a draw draws into to the texture's rest.
	list->SetGraphicsRootSignature(mipmapper.root_signature)
	list->SetPipelineState(pipeline)
	list->IASetPrimitiveTopology(.TRIANGLELIST)
	for &views, i in entry.mips {
		level := u32(i + 1)
		width, height := max(size.width >> level, 1), max(size.height >> level, 1)
		barrier(list, {transition(resource, rest, {.RENDER_TARGET}, level)})
		list->SetGraphicsRootDescriptorTable(0, table_heap_gpu(&self.tables, tables[i]))
		list->OMSetRenderTargets(1, &views.rtv.handle, false, nil)
		viewport := d3d12.VIEWPORT {
			Width    = f32(width),
			Height   = f32(height),
			MaxDepth = 1,
		}
		list->RSSetViewports(1, &viewport)
		rect := d3d12.RECT {
			right  = i32(width),
			bottom = i32(height),
		}
		list->RSSetScissorRects(1, &rect)
		list->DrawInstanced(3, 1, 0, 0)
		barrier(list, {transition(resource, {.RENDER_TARGET}, rest, level)})
	}
	d3d12_gpu_bind_root(self, list)
	for table in tables {
		d3d12_gpu_discard(self, Garbage_Table(table))
	}
	return nil
}

@(private)
d3d12_gpu_create_sampler :: proc(
	gpu: ^mln_gfx.Gpu,
	state: mln_gfx.Sampler_State,
) -> (
	id: mln_gfx.Sampler_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	slot := sampler_heap_slot(&self.sampler_heap, device_device(&self.device), state) or_return
	return mln_gfx.slot_map_insert(&self.samplers, Sampler{slot, state.compare != nil}), nil
}

// The address of upload memory that holds `indices`, which the sampler index buffers of
// bindings point at.
@(private = "file")
d3d12_gpu_sampler_index_address :: proc(
	self: ^D3d12_Gpu,
	indices: [TABLE_SIZE]u32,
) -> (
	address: u64,
	err: mln_gfx.Gpu_Error,
) {
	if memory, made := &self.sampler_indices[indices]; made {
		return buffer_memory_address(memory), nil
	}
	memory := memory_buffer(&self.memory, .Cpu_To_Gpu, size_of(indices)) or_return
	indices := indices
	// No work reads the new memory.
	buffer_memory_write(&memory, 0, mem.ptr_to_bytes(&indices))
	self.sampler_indices[indices] = memory
	return buffer_memory_address(&memory), nil
}

@(private)
d3d12_gpu_create_bindings :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Bindings_Desc,
) -> (
	id: mln_gfx.Bindings_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	shader := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	lookup := mln_gfx.Lookup {
		buffer  = d3d12_gpu_buffer_info,
		texture = d3d12_gpu_texture_info,
		sampler = d3d12_gpu_sampler_info,
		data    = self,
	}
	elements := mln_gfx.check_bindings(
		desc,
		shader.reads[:],
		self.caps.buffer_offset_alignment,
		self.caps.binds_vertex_buffers,
		&lookup,
	) or_return
	missing :: proc(shader: ^Shader, what: string, id: any) -> mln_gfx.Gpu_Error {
		name := shader.program.program.name
		return mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s reads %s %v, which no entry binds", name, what, id))
	}
	bindings := Bindings {
		buffers = make([dynamic]Bound_Buffer, 0, len(shader.buffers), self.allocator),
		tags = {shader = desc.shader, elements = elements},
	}
	defer if err != nil {
		bindings_destroy(&bindings)
	}
	for read in shader.buffers {
		range, bound := mln_gfx.bindings_desc_buffer(desc, read.id)
		if !bound {
			return {}, missing(shader, "buffer", read.id)
		}
		buffer := mln_gfx.slot_map_require(&self.buffers, range.buffer) or_return
		stride: u64
		if windows, windowed := buffer.windows.?; windowed {
			stride = u64(windows.stride)
		}
		address := buffer_memory_address(&buffer.memory) + range.offset
		append(&bindings.buffers, Bound_Buffer{read.parameter, read.view, address, stride})
	}
	if len(shader.textures) > 0 {
		views: [TABLE_SIZE]d3d12.CPU_DESCRIPTOR_HANDLE
		indices: [TABLE_SIZE]u32
		for slot in shader.textures {
			texture_id, sampler_id, bound := mln_gfx.bindings_desc_texture(desc, slot)
			if !bound {
				return {}, missing(shader, "texture", slot)
			}
			texture := mln_gfx.slot_map_require(&self.textures, texture_id) or_return
			srv, sampled := texture.srv.?
			if !sampled {
				return {}, mln_gfx.Gpu_Error_Invalid("a texture that shaders can't sample")
			}
			sampler := mln_gfx.slot_map_require(&self.samplers, sampler_id) or_return
			views[slot] = srv.handle
			indices[slot] = sampler.slot
		}
		address := d3d12_gpu_sampler_index_address(self, indices) or_return
		table := table_heap_allocate(&self.tables, device_device(&self.device), views) or_return
		bindings.textures = Bound_Textures{table, address}
	}
	return mln_gfx.dependents_insert_bindings(&self.dependents, &self.bindings, desc, bindings), nil
}

@(private)
d3d12_gpu_create_geometry :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Geometry_Desc,
) -> (
	id: mln_gfx.Geometry_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	mln_gfx.slot_map_check(&self.shaders, desc.shader) or_return
	ranges := mln_gfx.check_geometry(desc, d3d12_gpu_buffer_info, rawptr(self)) or_return
	count := len(desc.vertex_buffers)
	geometry := Geometry {
		vertex_views = make([dynamic]d3d12.VERTEX_BUFFER_VIEW, 0, count, self.allocator),
	}
	defer if err != nil {
		geometry_destroy(&geometry)
	}
	layouts := make([]^mln_gfx.Vertex_Buffer_Layout, count, context.temp_allocator)
	for binding, i in desc.vertex_buffers {
		layouts[i] = binding.layout
		buffer := mln_gfx.slot_map_require(&self.buffers, binding.slice.buffer) or_return
		view := d3d12.VERTEX_BUFFER_VIEW {
			BufferLocation = buffer_memory_address(&buffer.memory) + binding.slice.offset,
			SizeInBytes    = u32(buffer.size - binding.slice.offset),
			StrideInBytes  = binding.layout.stride,
		}
		append(&geometry.vertex_views, view)
	}
	index := mln_gfx.slot_map_require(&self.buffers, desc.index_buffer) or_return
	geometry.index_view = {
		BufferLocation = buffer_memory_address(&index.memory),
		SizeInBytes    = u32(index.size),
		Format         = .R16_UINT,
	}
	geometry.tags = {
		layout = mln_gfx.layout_tags_tag(&self.layout_tags, desc.shader, layouts),
		ranges = ranges,
	}
	return mln_gfx.dependents_insert_geometry(&self.dependents, &self.geometries, desc, geometry), nil
}

// Forgets `resource`. What it leaves in memory and descriptor heaps goes once the work
// recorded until then has finished. A pipeline's state stays with the device, and samplers,
// shaders and geometry leave nothing.
@(private)
d3d12_gpu_destroy_resource :: proc(gpu: ^mln_gfx.Gpu, resource: mln_gfx.Resource_Id) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	mln_gfx.dependents_remove(&self.dependents, resource) or_return
	switch id in resource {
	case mln_gfx.Buffer_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.buffers, id); ok {
			if windows, windowed := &removed.windows.?; windowed {
				mln_gfx.buffer_windows_destroy(windows)
			}
			d3d12_gpu_discard(self, removed.memory)
		}
	case mln_gfx.Texture_Id:
		_ = d3d12_gpu_forget_waits(self, id)
		if removed, ok := mln_gfx.slot_map_remove(&self.textures, id); ok {
			d3d12_gpu_discard(self, removed)
		}
	case mln_gfx.Sampler_Id:
		_, _ = mln_gfx.slot_map_remove(&self.samplers, id)
	case mln_gfx.Shader_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.shaders, id); ok {
			shader_destroy(&removed)
		}
	case mln_gfx.Pipeline_Id:
		_, _ = mln_gfx.slot_map_remove(&self.pipelines, id)
	case mln_gfx.Bindings_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.bindings, id); ok {
			if textures, reads := removed.textures.?; reads {
				d3d12_gpu_discard(self, Garbage_Table(textures.table))
			}
			bindings_destroy(&removed)
		}
	case mln_gfx.Geometry_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.geometries, id); ok {
			geometry_destroy(&removed)
		}
	case mln_gfx.Readback_Id:
		if removed, ok := mln_gfx.slot_map_remove(&self.readbacks, id); ok {
			d3d12_gpu_discard(self, removed.memory)
		}
	}
	return nil
}
