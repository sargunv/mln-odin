package mln_backends_d3d12

import "base:runtime"
import "core:math"
import "core:mem"
import mln_gfx "mln:gfx"
import "mln:support"
import "vendor:directx/d3d12"
import "vendor:directx/dxgi"

// The passes, draws and readbacks of a `D3d12_Gpu`.

@(private)
d3d12_gpu_begin_pass :: proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pass_Desc) -> (err: mln_gfx.Gpu_Error) {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("a pass")
	}
	target := mln_gfx.check_pass(desc, d3d12_gpu_texture_info, rawptr(self)) or_return
	window := d3d12_gpu_open_window(self) or_return
	frame := d3d12_gpu_frame_list(self) or_return
	open := Open_Pass {
		state = {target = target},
		window = window,
		vertex_buffers = make([dynamic]d3d12.VERTEX_BUFFER_VIEW, self.allocator),
	}
	defer if err != nil {
		open_pass_destroy(&open)
	}
	open.list = com_query(frame, d3d12.IGraphicsCommandList4, d3d12.IGraphicsCommandList4_UUID)
	if open.list == nil {
		return mln_gfx.Gpu_Error_Unsupported("ID3D12GraphicsCommandList4: Windows has no render passes")
	}
	barriers: [dynamic; 2]d3d12.RESOURCE_BARRIER
	render_target: d3d12.RENDER_PASS_RENDER_TARGET_DESC
	if attachment, ok := desc.color.?; ok {
		texture := mln_gfx.slot_map_require(&self.textures, attachment.texture) or_return
		rtv, is_target := texture.rtv.?
		if !is_target {
			return mln_gfx.Gpu_Error_Invalid("a color attachment that isn't a render target")
		}
		if texture.rest != {.RENDER_TARGET} {
			append(&barriers, transition(texture.memory.resource, texture.rest, {.RENDER_TARGET}))
		}
		render_target = {
			cpuDescriptor = rtv.handle,
			EndingAccess  = ending(attachment.store),
		}
		if id, resolves := attachment.resolve_target.?; resolves {
			resolve := mln_gfx.slot_map_require(&self.textures, id) or_return
			open.resolve = Resolve_Target{com_clone(resolve.memory.resource), resolve.rest}
			// The end of the pass resolves the samples once the render pass is over.
			render_target.EndingAccess = ending(.Store)
		}
		switch load in attachment.load {
		case mln_gfx.Load_Op_Load:
			render_target.BeginningAccess.Type = .PRESERVE
		case mln_gfx.Rgba:
			render_target.BeginningAccess.Type = .CLEAR
			render_target.BeginningAccess.Clear.ClearValue.Format = texture.format
			render_target.BeginningAccess.Clear.ClearValue.Color = color(load)
		}
		open.color = Attachment {
			com_clone(texture.memory.resource),
			texture.rest,
			rtv.handle,
			texture.format,
			texture.info.sample_count,
		}
	}
	depth_stencil: d3d12.RENDER_PASS_DEPTH_STENCIL_DESC
	if attachment, ok := desc.depth_stencil.?; ok {
		texture := mln_gfx.slot_map_require(&self.textures, attachment.texture) or_return
		dsv, is_target := texture.dsv.?
		if !is_target {
			return mln_gfx.Gpu_Error_Invalid("a depth attachment that isn't a render target")
		}
		if texture.rest != {.DEPTH_WRITE} {
			append(&barriers, transition(texture.memory.resource, texture.rest, {.DEPTH_WRITE}))
		}
		depth_stencil = {
			cpuDescriptor = dsv.handle,
			StencilBeginningAccess = {Type = .NO_ACCESS},
			DepthEndingAccess = ending(attachment.depth_store),
			StencilEndingAccess = {Type = .NO_ACCESS},
		}
		depth := &depth_stencil.DepthBeginningAccess
		switch load in attachment.depth {
		case mln_gfx.Load_Op_Load:
			depth.Type = .PRESERVE
		case f32:
			depth.Type = .CLEAR
			depth.Clear.ClearValue.Format = texture.format
			depth.Clear.ClearValue.DepthStencil.Depth = load
		}
		if texture_has_stencil(texture.info) {
			stencil := &depth_stencil.StencilBeginningAccess
			switch load in attachment.stencil {
			case mln_gfx.Load_Op_Load:
				stencil.Type = .PRESERVE
			case u32:
				stencil.Type = .CLEAR
				stencil.Clear.ClearValue.Format = texture.format
				stencil.Clear.ClearValue.DepthStencil.Stencil = u8(load)
			}
			depth_stencil.StencilEndingAccess = ending(attachment.stencil_store)
		}
		open.depth_stencil = Attachment {
			com_clone(texture.memory.resource),
			texture.rest,
			dsv.handle,
			texture.format,
			texture.info.sample_count,
		}
	}
	// The pass's submit waits for the host's reads of its attachments.
	if attachment, ok := desc.color.?; ok {
		d3d12_gpu_take_waits_into_next_submit(self, attachment.texture)
		if resolve, resolves := attachment.resolve_target.?; resolves {
			d3d12_gpu_take_waits_into_next_submit(self, resolve)
		}
	}
	if attachment, ok := desc.depth_stencil.?; ok {
		d3d12_gpu_take_waits_into_next_submit(self, attachment.texture)
	}
	barrier(open.list, barriers[:])
	when FEATURE_BENCH {
		if timer, times := &self.timer.?; times {
			timer_begin(timer, device_device(&self.device), open.list)
		}
	}
	has_color := open.color != nil
	open.list->BeginRenderPass(
		1 if has_color else 0,
		&render_target if has_color else nil,
		&depth_stencil if open.depth_stencil != nil else nil,
		{},
	)
	self.pass = open
	return nil
}

// How a render pass ends with an attachment's contents.
@(private = "file")
ending :: proc(store: mln_gfx.Store_Op) -> d3d12.RENDER_PASS_ENDING_ACCESS {
	return {Type = .PRESERVE if store == .Store else .DISCARD}
}

@(private = "file")
color :: proc(color: mln_gfx.Rgba) -> [4]f32 {
	return {color.r, color.g, color.b, color.a}
}

@(private)
d3d12_gpu_draw :: proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	open, has_pass := &self.pass.?
	if !has_pass {
		return mln_gfx.no_pass("a draw")
	}
	pipeline := mln_gfx.slot_map_require(&self.pipelines, draw.pipeline) or_return
	bindings := mln_gfx.slot_map_require(&self.bindings, draw.bindings) or_return
	geometry := mln_gfx.slot_map_require(&self.geometries, draw.geometry) or_return
	mln_gfx.check_draw(draw, open.state.target.targets, &pipeline.tags, &bindings.tags, &geometry.tags) or_return
	list := open.list
	// What the draw binds lives until its work finishes: the memory and tables that the
	// bindings and geometry point at are destroyed after them, and freed once the work
	// recorded before has finished, and the device keeps the pipeline's state.
	if mln_gfx.pass_state_set_pipeline(&open.state, draw.pipeline) {
		list->SetPipelineState(pipeline.state)
		list->IASetPrimitiveTopology(pipeline.topology)
	}
	if mln_gfx.pass_state_set_bindings(&open.state, draw.bindings) {
		for buffer in bindings.buffers {
			address := buffer.address + buffer.stride * u64(open.window)
			switch buffer.view {
			case .Constant:
				list->SetGraphicsRootConstantBufferView(buffer.parameter, address)
			case .Shader:
				list->SetGraphicsRootShaderResourceView(buffer.parameter, address)
			}
		}
		if textures, ok := bindings.textures.?; ok {
			list->SetGraphicsRootDescriptorTable(TEXTURE_TABLE, table_heap_gpu(&self.tables, textures.table))
			list->SetGraphicsRootShaderResourceView(SAMPLER_INDICES, textures.indices)
		}
	}
	if mln_gfx.pass_state_set_global_index(&open.state, draw.global_index) {
		list->SetGraphicsRoot32BitConstant(ROOT_CONSTANTS, draw.global_index, 0)
	}
	offsets := mln_gfx.draw_offsets(draw)
	if pipeline.reads_draw_offsets && open.draw_offsets != offsets {
		list->SetGraphicsRoot32BitConstant(SPECIAL_CONSTANTS, u32(draw.base_vertex), 0)
		list->SetGraphicsRoot32BitConstant(SPECIAL_CONSTANTS, draw.first_instance, 1)
		open.draw_offsets = offsets
	}
	if mln_gfx.pass_state_set_geometry(&open.state, draw.geometry) {
		for &view, slot in geometry.vertex_views {
			if slot < len(open.vertex_buffers) && open.vertex_buffers[slot] == view {
				continue
			}
			list->IASetVertexBuffers(u32(slot), 1, &view)
			if slot < len(open.vertex_buffers) {
				open.vertex_buffers[slot] = view
			} else {
				append(&open.vertex_buffers, view)
			}
		}
		if open.index_buffer != geometry.index_view {
			list->IASetIndexBuffer(&geometry.index_view)
			open.index_buffer = geometry.index_view
		}
	}
	changes := mln_gfx.pass_state_update_dynamic(&open.state, draw.dynamic_)
	if depth_range, ok := changes.depth_range.?; ok {
		size := open.state.target.size
		viewport := d3d12.VIEWPORT {
			Width    = f32(size.width),
			Height   = f32(size.height),
			MinDepth = depth_range.near,
			MaxDepth = depth_range.far,
		}
		list->RSSetViewports(1, &viewport)
	}
	if scissor, ok := changes.scissor.?; ok {
		rect := d3d12.RECT {
			left   = i32(scissor.x),
			top    = i32(scissor.y),
			right  = i32(scissor.x + scissor.width),
			bottom = i32(scissor.y + scissor.height),
		}
		list->RSSetScissorRects(1, &rect)
	}
	if reference, ok := changes.stencil_reference.?; ok {
		list->OMSetStencilRef(u32(reference))
	}
	if blend, ok := changes.blend_constant.?; ok {
		constants := color(blend)
		list->OMSetBlendFactor(&constants)
	}
	// D3D12 draws lines 1 pixel wide.
	list->DrawIndexedInstanced(
		draw.index_count,
		draw.instance_count,
		draw.first_index,
		i32(draw.base_vertex),
		draw.first_instance,
	)
	return nil
}

// Lends the open render pass's command list, or the frame's. A pass that a custom layer
// draws into has a color attachment. The backend sets its heaps and root signature again
// after the layer.
@(private)
d3d12_gpu_lend :: proc(gpu: ^mln_gfx.Gpu, f: support.Closure(proc(env: rawptr, value: any))) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	device := device_device(&self.device)
	open, has_pass := &self.pass.?
	if !has_pass {
		list := d3d12_gpu_frame_list(self) or_return
		lent := Custom_Layer_Encoder{device, list}
		f.call(f.env, lent)
		d3d12_gpu_bind_root(self, list)
		return nil
	}
	target, has_color := open.color.?
	if !has_color {
		return mln_gfx.Gpu_Error_Unsupported("a custom layer's pass without a color attachment")
	}
	lent := Custom_Layer_Pass {
		device               = device,
		command_list         = open.list,
		render_target        = target.view,
		color_format         = target.format,
		depth_stencil_format = dxgi.FORMAT.UNKNOWN,
		sample_count         = u32(target.sample_count),
	}
	if depth_stencil, ok := open.depth_stencil.?; ok {
		lent.depth_stencil = depth_stencil.view
		lent.depth_stencil_format = depth_stencil.format
	}
	f.call(f.env, lent)
	d3d12_gpu_bind_root(self, open.list)
	open_pass_forget_state(open)
	return nil
}

@(private)
d3d12_gpu_end_pass :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	open, has_pass := self.pass.?
	if !has_pass {
		return mln_gfx.no_pass("the end of a pass")
	}
	self.pass = nil
	defer open_pass_destroy(&open)
	open.list->EndRenderPass()
	// What the attachments go back to their rest from.
	barriers: [dynamic; 3]d3d12.RESOURCE_BARRIER
	target, has_color := open.color.?
	color_state: d3d12.RESOURCE_STATES = {.RENDER_TARGET}
	if resolve, resolves := open.resolve.?; resolves && has_color {
		color_state = {.RESOLVE_SOURCE}
		before: [dynamic; 2]d3d12.RESOURCE_BARRIER
		append(&before, transition(target.resource, {.RENDER_TARGET}, color_state))
		if resolve.rest != {.RESOLVE_DEST} {
			append(&before, transition(resolve.resource, resolve.rest, {.RESOLVE_DEST}))
			append(&barriers, transition(resolve.resource, {.RESOLVE_DEST}, resolve.rest))
		}
		barrier(open.list, before[:])
		open.list->ResolveSubresource(resolve.resource, 0, target.resource, 0, target.format)
	}
	if has_color && target.rest != color_state {
		append(&barriers, transition(target.resource, color_state, target.rest))
	}
	if depth, ok := open.depth_stencil.?; ok && depth.rest != {.DEPTH_WRITE} {
		append(&barriers, transition(depth.resource, {.DEPTH_WRITE}, depth.rest))
	}
	when FEATURE_BENCH {
		if timer, times := &self.timer.?; times {
			timer_end(timer, open.list)
		}
	}
	barrier(open.list, barriers[:])
	return nil
}

// Copies into readback memory, with D3D12's row pitch: the last readback's where it's as
// big.
@(private)
d3d12_gpu_read_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
) -> (
	id: mln_gfx.Readback_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	if self.pass != nil {
		return {}, mln_gfx.open_pass("a readback")
	}
	info: Maybe(mln_gfx.Texture_Info)
	if found, ok := d3d12_gpu_texture_info(texture, self); ok {
		info = found
	}
	readback := mln_gfx.check_readback(info, region) or_return
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	row_pitch := mem.align_forward_int(readback.bytes_per_row, d3d12.TEXTURE_DATA_PITCH_ALIGNMENT)
	rows := int(region.size.height)
	buffer := d3d12_gpu_readback_memory(self, u64(row_pitch * rows)) or_return
	list, no_list := d3d12_gpu_frame_list(self)
	if no_list != nil {
		d3d12_gpu_spare(self, buffer)
		return {}, no_list
	}
	resource := entry.memory.resource
	dst := buffer_location(
		buffer.resource,
		buffer.offset,
		{entry.format, region.size.width, region.size.height, 1, u32(row_pitch)},
	)
	src := texture_location(resource)
	area := region_box(region)
	barrier(list, {transition(resource, entry.rest, {.COPY_SOURCE})})
	list->CopyTextureRegion(&dst, 0, 0, 0, &src, &area)
	barrier(list, {transition(resource, {.COPY_SOURCE}, entry.rest)})
	d3d12_gpu_take_waits_into_next_submit(self, texture)
	serial, failed := d3d12_gpu_submit(self)
	if failed != nil {
		d3d12_gpu_discard(self, buffer)
		return {}, failed
	}
	return mln_gfx.slot_map_insert(
			&self.readbacks,
			Readback {
				memory = buffer,
				row_pitch = row_pitch,
				bytes_per_row = readback.bytes_per_row,
				rows = rows,
				serial = serial,
			},
		),
		nil
}

// Memory for a readback of `size` bytes: the last one's where it's as big and not much
// bigger, which it frees otherwise.
@(private = "file")
d3d12_gpu_readback_memory :: proc(self: ^D3d12_Gpu, size: u64) -> (memory: Buffer_Memory, err: mln_gfx.Gpu_Error) {
	// A copy from a texture writes from an offset of 512 bytes.
	PLACEMENT :: u64(d3d12.TEXTURE_DATA_PLACEMENT_ALIGNMENT)
	if spare, kept := self.spare_readback.?; kept {
		self.spare_readback = nil
		if spare.size >= size && spare.size <= max(u64(math.next_power_of_two(int(size))), PLACEMENT) {
			return spare, nil
		}
		memory_free_buffer(&self.memory, spare)
	}
	return memory_buffer(&self.memory, .Gpu_To_Cpu, max(size, PLACEMENT))
}

@(private)
d3d12_gpu_take_readback :: proc(
	gpu: ^mln_gfx.Gpu,
	readback: mln_gfx.Readback_Id,
	wait: mln_gfx.Wait,
	allocator: runtime.Allocator,
) -> (
	texels: Maybe([dynamic]u8),
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	serial := (mln_gfx.slot_map_require(&self.readbacks, readback) or_return).serial
	completed, ok := d3d12_gpu_completed(self)
	if !ok {
		if removed, found := mln_gfx.slot_map_remove(&self.readbacks, readback); found {
			append(&self.garbage, Dated_Garbage{serial, removed.memory})
		}
		return nil, d3d12_gpu_device_removed(self, "reading back a texture")
	}
	if completed < serial {
		if wait == .No {
			return nil, nil
		}
		if failed := d3d12_gpu_wait_for(self, serial); failed != nil {
			if removed, found := mln_gfx.slot_map_remove(&self.readbacks, readback); found {
				append(&self.garbage, Dated_Garbage{serial, removed.memory})
			}
			return nil, failed
		}
	}
	// The copy into the memory has finished.
	taken := mln_gfx.slot_map_take(&self.readbacks, readback) or_return
	defer d3d12_gpu_spare(self, taken.memory)
	start := int(taken.memory.offset)
	length := taken.row_pitch * taken.rows
	range := d3d12.RANGE{d3d12.SIZE_T(start), d3d12.SIZE_T(start + length)}
	data: rawptr
	call_error("mapping a readback", taken.memory.resource->Map(0, &range, &data)) or_return
	mapped := ([^]u8)(data)[start:][:length]
	out := make([dynamic]u8, taken.bytes_per_row * taken.rows, allocator)
	for row in 0 ..< taken.rows {
		copy(out[row * taken.bytes_per_row:][:taken.bytes_per_row], mapped[row * taken.row_pitch:])
	}
	no_range: d3d12.RANGE
	taken.memory.resource->Unmap(0, &no_range)
	return out, nil
}
