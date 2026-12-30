package mln_backends_vulkan

import "base:runtime"
import "core:slice"
import mln_gfx "mln:gfx"
import "mln:support"
import vk "vendor:vulkan"

// The passes, draws and readbacks of a `Vulkan_Gpu`.

@(private)
vulkan_gpu_begin_pass :: proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pass_Desc) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	if self.pass != nil {
		return mln_gfx.open_pass("a pass")
	}
	target := mln_gfx.check_pass(desc, vulkan_gpu_texture_info, rawptr(self)) or_return
	vulkan_gpu_open_window(self) or_return
	frame := vulkan_gpu_frame(self) or_return
	vulkan_gpu_acquire_attachments(self, frame, desc)
	vulkan_gpu_sync_vertex_render_targets(self, frame, desc)
	render_pass, extent := vulkan_gpu_begin_render_pass(self, frame, desc) or_return
	vulkan_gpu_note_pass_sampled_writes(self, desc)
	open := Open_Pass {
		state = {target = target},
		render_pass = render_pass,
		extent = extent,
		sample_count = 1,
	}
	if attachment, ok := desc.color.?; ok {
		if texture := mln_gfx.slot_map_get(&self.textures, attachment.texture); texture != nil {
			open.sample_count = texture.sample_count
			open.color_format = texture.vk_format
		}
	}
	if attachment, ok := desc.depth_stencil.?; ok {
		if texture := mln_gfx.slot_map_get(&self.textures, attachment.texture); texture != nil {
			open.sample_count = texture.sample_count
			open.depth_stencil_format = texture.vk_format
			open.has_stencil = mln_gfx.texture_format_has_stencil(texture.format)
		}
	}
	self.pass = open
	return nil
}

// Has the batch being built wait for what the attachments of `pass` wait for, and
// acquires those it loads back from the queue family that a flush released them to.
@(private = "file")
vulkan_gpu_acquire_attachments :: proc(self: ^Vulkan_Gpu, command_buffer: vk.CommandBuffer, pass: ^mln_gfx.Pass_Desc) {
	uses: [dynamic; 3]Texture_Use
	if attachment, ok := pass.color.?; ok {
		_, loads := attachment.load.(mln_gfx.Load_Op_Load)
		append(&uses, Texture_Use{attachment.texture, loads})
		if resolve, resolves := attachment.resolve_target.?; resolves {
			append(&uses, Texture_Use{resolve, false})
		}
	}
	if attachment, ok := pass.depth_stencil.?; ok {
		_, loads_depth := attachment.depth.(mln_gfx.Load_Op_Load)
		_, loads_stencil := attachment.stencil.(mln_gfx.Load_Op_Load)
		append(&uses, Texture_Use{attachment.texture, loads_depth || loads_stencil})
	}
	acquired := vulkan_gpu_acquire(self, command_buffer, uses[:])
	for use in uses {
		vulkan_gpu_take_waits(self, use.texture, acquired)
		texture := mln_gfx.slot_map_get(&self.textures, use.texture)
		if texture != nil && texture.release_to != nil && !slice.contains(self.drawn[:], use.texture) {
			append(&self.drawn, use.texture)
		}
	}
}

// Synchronizes what vertex stages read of render targets, before `pass`, in
// `command_buffer`, which is recording outside a render pass:
//
// - If a pass wrote a sampled render target that isn't an attachment of `pass`, the
//   vertex stage sees the write. Bindings that read it there may be made only once
//   `pass` is open, so this doesn't look for them.
// - If a vertex stage read an attachment of `pass`, `pass` waits for it before drawing
//   over the attachment.
@(private = "file")
vulkan_gpu_sync_vertex_render_targets :: proc(
	self: ^Vulkan_Gpu,
	command_buffer: vk.CommandBuffer,
	pass: ^mln_gfx.Pass_Desc,
) {
	ATTACHMENT_STAGES :: vk.PipelineStageFlags{.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS}
	vulkan := &self.device.shared.device
	attached: [dynamic; 3]mln_gfx.Texture_Id
	if attachment, ok := pass.color.?; ok {
		append(&attached, attachment.texture)
		if resolve, resolves := attachment.resolve_target.?; resolves {
			append(&attached, resolve)
		}
	}
	if attachment, ok := pass.depth_stencil.?; ok {
		append(&attached, attachment.texture)
	}
	for id in self.pending_vertex_sync {
		if slice.contains(attached[:], id) {
			continue
		}
		memory_barrier(
			vulkan,
			command_buffer,
			ATTACHMENT_STAGES,
			{.VERTEX_SHADER},
			{.COLOR_ATTACHMENT_WRITE, .DEPTH_STENCIL_ATTACHMENT_WRITE},
			{.SHADER_READ},
		)
		clear(&self.pending_vertex_sync)
		break
	}
	for id in attached {
		if !slice.contains(self.vertex_read_textures[:], id) {
			continue
		}
		// The vertex stage only read, so an execution dependency is enough.
		image_barriers(vulkan, command_buffer, {.VERTEX_SHADER}, ATTACHMENT_STAGES, nil)
		clear(&self.vertex_read_textures)
		break
	}
}

// Notes the sampled attachments that `pass` writes, so that a later pass whose vertex
// stage reads them waits for the writes.
@(private = "file")
vulkan_gpu_note_pass_sampled_writes :: proc(self: ^Vulkan_Gpu, pass: ^mln_gfx.Pass_Desc) {
	written: [dynamic; 3]mln_gfx.Texture_Id
	if attachment, ok := pass.color.?; ok {
		if attachment.store == .Store {
			append(&written, attachment.texture)
		}
		if resolve, resolves := attachment.resolve_target.?; resolves {
			append(&written, resolve)
		}
	}
	if attachment, ok := pass.depth_stencil.?; ok && attachment.depth_store == .Store {
		append(&written, attachment.texture)
	}
	for id in written {
		texture := mln_gfx.slot_map_get(&self.textures, id)
		if texture != nil && texture.usage.sampled && !slice.contains(self.pending_vertex_sync[:], id) {
			append(&self.pending_vertex_sync, id)
		}
	}
}

@(private)
vulkan_gpu_draw :: proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	open, has_pass := &self.pass.?
	if !has_pass {
		return mln_gfx.no_pass("a draw")
	}
	pipeline := mln_gfx.slot_map_require(&self.pipelines, draw.pipeline) or_return
	bindings := mln_gfx.slot_map_require(&self.bindings, draw.bindings) or_return
	geometry := mln_gfx.slot_map_require(&self.geometries, draw.geometry) or_return
	mln_gfx.check_draw(draw, open.state.target.targets, &pipeline.tags, &bindings.tags, &geometry.tags) or_return
	// The pipeline fits the pass's render pass, what the draw names is live, and the
	// descriptor sets have the layouts of their indices in the shared pipeline layout.
	command_buffer := self.frame
	vulkan := &self.device.shared.device
	if mln_gfx.pass_state_set_pipeline(&open.state, draw.pipeline) {
		vulkan.CmdBindPipeline(command_buffer, .GRAPHICS, pipeline.pipeline)
	}
	for set, kind in bindings.handles[self.windows.open.window] {
		if set == 0 || open.sets[kind] == set {
			continue
		}
		open.sets[kind] = set
		vulkan.CmdBindDescriptorSets(
			command_buffer,
			.GRAPHICS,
			self.pipeline_layout,
			u32(kind),
			1,
			&open.sets[kind],
			0,
			nil,
		)
	}
	if mln_gfx.pass_state_set_global_index(&open.state, draw.global_index) {
		global_index := draw.global_index
		vulkan.CmdPushConstants(
			command_buffer,
			self.pipeline_layout,
			{.VERTEX, .FRAGMENT},
			0,
			size_of(global_index),
			&global_index,
		)
	}
	next := u32(len(geometry.buffers))
	if mln_gfx.pass_state_set_geometry(&open.state, draw.geometry) {
		if next > 0 {
			vulkan.CmdBindVertexBuffers(
				command_buffer,
				0,
				next,
				raw_data(geometry.buffers),
				raw_data(geometry.offsets),
			)
		}
		vulkan.CmdBindIndexBuffer(command_buffer, geometry.index_buffer, 0, .UINT16)
	}
	slot, has_slot := open.placeholder_slot.?
	if has_slot && slot < next {
		open.placeholder_slot, has_slot = nil, false
	}
	if pipeline.placeholder && !(has_slot && slot == next) {
		// The zero-stride binding follows the geometry. A subsequent geometry with more
		// buffers can overwrite it.
		offset: vk.DeviceSize
		vulkan.CmdBindVertexBuffers(command_buffer, next, 1, &self.placeholder_buffer.buffer, &offset)
		open.placeholder_slot = next
	}
	changes := mln_gfx.pass_state_update_dynamic(&open.state, draw.dynamic_)
	if depth_range, ok := changes.depth_range.?; ok {
		viewport := vk.Viewport {
			width    = f32(open.extent.width),
			height   = f32(open.extent.height),
			minDepth = depth_range.near,
			maxDepth = depth_range.far,
		}
		vulkan.CmdSetViewport(command_buffer, 0, 1, &viewport)
	}
	if scissor, ok := changes.scissor.?; ok {
		rect := vk.Rect2D {
			offset = {i32(scissor.x), i32(scissor.y)},
			extent = {scissor.width, scissor.height},
		}
		vulkan.CmdSetScissor(command_buffer, 0, 1, &rect)
	}
	if reference, ok := changes.stencil_reference.?; ok {
		vulkan.CmdSetStencilReference(command_buffer, {.FRONT, .BACK}, u32(reference))
	}
	if color, ok := changes.blend_constant.?; ok {
		constants := [4]f32{color.r, color.g, color.b, color.a}
		vulkan.CmdSetBlendConstants(command_buffer, &constants)
	}
	// Every pipeline has the line width dynamic, which only lines read.
	if widths, wide := self.line_widths.?; wide {
		if width, ok := changes.line_width.?; ok {
			vulkan.CmdSetLineWidth(command_buffer, clamp(width, widths.min, widths.max))
		}
	}
	for id in bindings.vertex_render_targets {
		if !slice.contains(self.vertex_read_textures[:], id) {
			append(&self.vertex_read_textures, id)
		}
	}
	vulkan.CmdDrawIndexed(
		command_buffer,
		draw.index_count,
		draw.instance_count,
		draw.first_index,
		i32(draw.base_vertex),
		draw.first_instance,
	)
	return nil
}

// Clears the stencil aspect alone over the pass's whole render area, which is the
// framebuffer's single layer. A clear inside a render pass runs in rasterization order
// with the draws around it, as their stencil writes do, so it needs no barrier; it
// ignores the bound pipeline and dynamic state (scissor, write mask), and leaves them
// bound for the draws after it.
@(private)
vulkan_gpu_clear_stencil :: proc(gpu: ^mln_gfx.Gpu, value: u32) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	open, has_pass := &self.pass.?
	if !has_pass {
		return mln_gfx.no_pass("a stencil clear")
	}
	if !open.has_stencil || open.extent.width == 0 || open.extent.height == 0 {
		return nil
	}
	attachment := vk.ClearAttachment {
		aspectMask = {.STENCIL},
	}
	attachment.clearValue.depthStencil.stencil = value
	rect := vk.ClearRect {
		rect = {extent = open.extent},
		layerCount = 1,
	}
	self.device.shared.device.CmdClearAttachments(self.frame, 1, &attachment, 1, &rect)
	return nil
}

// Lends the frame's command buffer, inside the open pass's render pass or outside any.
@(private)
vulkan_gpu_lend :: proc(gpu: ^mln_gfx.Gpu, f: support.Closure(proc(env: rawptr, value: any))) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	device := device_raw(&self.device)
	command_buffer := vulkan_gpu_frame(self) or_return
	open, has_pass := &self.pass.?
	if !has_pass {
		lent := Custom_Layer_Encoder{device, command_buffer}
		f.call(f.env, lent)
		return nil
	}
	lent := Custom_Layer_Pass {
		device               = device,
		command_buffer       = command_buffer,
		render_pass          = open.render_pass,
		subpass              = 0,
		samples              = vk_sample_count(open.sample_count),
		color_format         = open.color_format,
		depth_stencil_format = open.depth_stencil_format,
		extent               = open.extent,
	}
	f.call(f.env, lent)
	open_pass_forget_state(open)
	return nil
}

@(private)
vulkan_gpu_end_pass :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	if self.pass == nil {
		return mln_gfx.no_pass("the end of a pass")
	}
	self.pass = nil
	self.device.shared.device.CmdEndRenderPass(self.frame)
	device_end_debug_label(&self.device, self.frame)
	when FEATURE_BENCH {
		if timer, times := &self.timer.?; times {
			timer_end(timer, &self.device.shared.device, self.frame)
		}
	}
	return nil
}

// Copies into a buffer that the CPU reads after the passes so far, and flushes.
@(private)
vulkan_gpu_read_texture :: proc(
	gpu: ^mln_gfx.Gpu,
	texture: mln_gfx.Texture_Id,
	region: mln_gfx.Texture_Region,
) -> (
	id: mln_gfx.Readback_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	if self.pass != nil {
		return {}, mln_gfx.open_pass("a readback")
	}
	info: Maybe(mln_gfx.Texture_Info)
	if found, ok := vulkan_gpu_texture_info(texture, self); ok {
		info = found
	}
	readback := mln_gfx.check_readback(info, region) or_return
	frame := vulkan_gpu_frame(self) or_return
	acquired := vulkan_gpu_acquire(self, frame, {{texture, true}})
	vulkan_gpu_take_waits(self, texture, acquired)
	entry := mln_gfx.slot_map_require(&self.textures, texture) or_return
	vulkan := &self.device.shared.device
	length := mln_gfx.readback_len(&readback)
	staging, ok := buffer_allocation_make(vulkan, &self.memory, length, {.TRANSFER_DST}, .Gpu_To_Cpu, "Gpu_Readback")
	if !ok {
		return {}, mln_gfx.Gpu_Error_Invalid("Vulkan couldn't make a readback buffer")
	}
	image := image_handle(&entry.image)
	range := mip_levels_range({.COLOR}, 0, 1)
	dst_stage, dst_access := texture_dst_sync(entry.format, entry.usage, entry.mipmapped)
	transition_image(
		vulkan,
		frame,
		image,
		range,
		{entry.layout, .TRANSFER_SRC_OPTIMAL, {.TRANSFER_WRITE}, {.TRANSFER_READ}, {.TRANSFER}, {.TRANSFER}},
	)
	copy_ := vk.BufferImageCopy {
		imageSubresource = mip_level_layers({.COLOR}, 0),
		imageOffset      = {i32(region.x), i32(region.y), 0},
		imageExtent      = {region.size.width, region.size.height, 1},
	}
	vulkan.CmdCopyImageToBuffer(frame, image, .TRANSFER_SRC_OPTIMAL, staging.buffer, 1, &copy_)
	transition_image(
		vulkan,
		frame,
		image,
		range,
		{.TRANSFER_SRC_OPTIMAL, entry.layout, {}, dst_access, {.TRANSFER}, dst_stage},
	)
	memory_barrier(vulkan, frame, {.TRANSFER}, {.HOST}, {.TRANSFER_WRITE}, {.HOST_READ})
	serial := self.next_serial
	if failed := vulkan_gpu_flush(gpu, .No); failed != nil {
		vulkan_gpu_discard(self, staging)
		return {}, failed
	}
	return mln_gfx.slot_map_insert(&self.readbacks, Readback{staging, length, serial}), nil
}

@(private)
vulkan_gpu_take_readback :: proc(
	gpu: ^mln_gfx.Gpu,
	readback: mln_gfx.Readback_Id,
	wait: mln_gfx.Wait,
	allocator: runtime.Allocator,
) -> (
	texels: Maybe([dynamic]u8),
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	serial := (mln_gfx.slot_map_require(&self.readbacks, readback) or_return).serial
	if wait == .Until_Done {
		if failed := vulkan_gpu_wait_for(self, serial); failed != nil {
			if removed, ok := mln_gfx.slot_map_remove(&self.readbacks, readback); ok {
				vulkan_gpu_discard(self, removed.staging)
			}
			return nil, failed
		}
	} else {
		vulkan_gpu_collect_garbage(self)
	}
	if serial > self.finished_serial {
		return nil, nil
	}
	removed := mln_gfx.slot_map_take(&self.readbacks, readback) or_return
	defer buffer_allocation_destroy(&removed.staging, &self.device.shared.device, &self.memory)
	// The copy has finished, and the mapping starts with the region's texels.
	out := make([dynamic]u8, removed.len, allocator)
	copy(out[:], removed.staging.mapped_buffer[:removed.len])
	return out, nil
}
