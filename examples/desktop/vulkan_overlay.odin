package mln_examples_desktop

// The controls' overlay on Vulkan: their meshes drawn over the map's frame, in
// the overlay's command buffer, blending premultiplied colors in gamma space.
//
// The textures and the frames' vertex and index buffers are the backend's
// `Gpu`'s, which destroys them once the frames that use them are done. What
// the painter makes itself (the pipeline, its layouts and the descriptor
// pools) goes through `mln_vulkan.vulkan_gpu_destroy_later` for the same reason,
// and so does a freed texture's descriptor set on its way to the next texture.

import "base:runtime"
import "core:fmt"

import mln_vulkan "mln:backends/vulkan"
import mln_gfx "mln:gfx"
import "mln:support"
import vk "vendor:vulkan"

@(private = "file")
LOG_TARGET :: "mln_desktop::vulkan_overlay"

// The push constant `screen_size` is in points, as the vertices are. Vulkan's
// clip space has y down, as the controls' points have.
@(private = "file", rodata)
vertex_shader := #load("overlay.vert.spv", []u32)
@(private = "file", rodata)
fragment_shader := #load("overlay.frag.spv", []u32)

// The descriptor sets of a pool, one for each of the controls' textures.
@(private = "file")
POOL_SETS :: 16
// The bindings of a texture's descriptor set.
@(private = "file")
TEXTURE_BINDING :: 0
@(private = "file")
SAMPLER_BINDING :: 1

// One of the controls' textures, with the descriptor set that binds it.
@(private = "file")
Painter_Texture :: struct {
	texture: mln_gfx.Texture_Id,
	sampler: mln_gfx.Sampler_Id,
	set:     vk.DescriptorSet,
}

// The sets of freed textures that no frame uses any more. The painter shares it
// with the tasks that wait for the frames; only the render thread uses it.
@(private = "file")
Free_Sets :: struct {
	using arc: support.Arc,
	sets:      [dynamic]vk.DescriptorSet, // Owned.
}

@(private = "file")
free_sets_destroy :: proc(self: ^Free_Sets) {
	delete(self.sets)
}

// Free it with `painter_destroy`.
@(private = "file")
Painter :: struct {
	set_layout:      vk.DescriptorSetLayout,
	pipeline_layout: vk.PipelineLayout,
	// The render pass `pipeline` is for.
	render_pass:     vk.RenderPass,
	pipeline:        vk.Pipeline,
	pools:           [dynamic]vk.DescriptorPool, // Owned.
	// The sets the newest pool has left.
	pool_sets_left:  u32,
	free_sets:       ^Free_Sets, // Strong.
	textures:        map[Texture_Id]Painter_Texture, // Owned.
}

// The overlay that paints the controls on Vulkan, with a painter made with the
// first frame.
@(private = "file")
Vulkan_Overlay :: struct {
	overlay:   mln_vulkan.Overlay,
	paint:     Shared_Paint, // Strong.
	painter:   Maybe(Painter), // Owned.
	failed:    bool,
	allocator: runtime.Allocator, // its own and the painter's
}

@(private = "file", rodata)
vulkan_overlay_vtable := mln_vulkan.Overlay_VTable {
	draw    = vulkan_overlay_draw,
	destroy = vulkan_overlay_destroy,
}

// The overlay that paints the controls on Vulkan, made with the first frame.
//
// Takes ownership of `paint` (one strong reference). Returns memory from
// `allocator`, which the painter's comes from too; free it with the `destroy` of
// its vtable, unless a target took it.
@(private, require_results)
vulkan_overlay :: proc(paint: Shared_Paint, allocator := context.allocator) -> ^mln_vulkan.Overlay {
	self := new(Vulkan_Overlay, allocator)
	self^ = {
		overlay   = {&vulkan_overlay_vtable},
		paint     = paint,
		allocator = allocator,
	}
	return &self.overlay
}

// Applies the texture updates, then paints.
@(private = "file")
vulkan_overlay_draw :: proc(overlay: ^mln_vulkan.Overlay, target: ^mln_vulkan.Overlay_Target) {
	self := container_of(overlay, Vulkan_Overlay, "overlay")
	Make :: struct {
		target:    ^mln_vulkan.Overlay_Target,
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
	paint := self.paint
	textures := paint.textures
	paint.textures = textures_delta_default(paint.contents_allocator)
	defer textures_delta_destroy(&textures)
	for &entry in textures.set {
		if err, failed := painter_update_texture(painter, target, entry.id, &entry.delta).?; failed {
			support.log_event(.Error, LOG_TARGET, "A texture of the controls can't be updated", {"error", err})
		}
	}
	if err, failed := painter_paint(painter, target, paint.primitives[:], paint.pixels_per_point).?; failed {
		support.log_event(.Error, LOG_TARGET, "The controls can't be drawn", {"error", err})
		self.failed = true
	}
	for id in textures.free {
		painter_remove_texture(painter, target.gpu, id)
	}
}

@(private = "file")
vulkan_overlay_destroy :: proc(overlay: ^mln_vulkan.Overlay, gpu: ^mln_vulkan.Vulkan_Gpu) {
	self := container_of(overlay, Vulkan_Overlay, "overlay")
	if painter, ok := &self.painter.?; ok {
		painter_destroy(painter, gpu)
	}
	support.arc_release(self.paint)
	free(self, self.allocator)
}

// The error of a call of Vulkan's that should have made `what`. In temp memory.
@(private = "file", require_results)
vulkan_error :: proc(what: string, result: vk.Result) -> string {
	return fmt.tprintf("%s: %v", what, result)
}

// Returns memory from `allocator`; free it with `painter_destroy`. The error
// lives in temp memory.
@(private = "file")
painter_make :: proc(
	target: ^mln_vulkan.Overlay_Target,
	allocator := context.allocator,
) -> (
	painter: Painter,
	err: Maybe(string),
) {
	device := target.device
	bindings := [2]vk.DescriptorSetLayoutBinding {
		{binding = TEXTURE_BINDING, descriptorType = .SAMPLED_IMAGE, descriptorCount = 1, stageFlags = {.FRAGMENT}},
		{binding = SAMPLER_BINDING, descriptorType = .SAMPLER, descriptorCount = 1, stageFlags = {.FRAGMENT}},
	}
	set_layout_info := vk.DescriptorSetLayoutCreateInfo {
		sType        = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
		bindingCount = len(bindings),
		pBindings    = &bindings[0],
	}
	set_layout: vk.DescriptorSetLayout
	if result := device.CreateDescriptorSetLayout(device.handle, &set_layout_info, nil, &set_layout);
	   result != .SUCCESS {
		return {}, vulkan_error("descriptor set layout", result)
	}
	defer if err != nil {
		device.DestroyDescriptorSetLayout(device.handle, set_layout, nil)
	}

	push_constants := vk.PushConstantRange {
		stageFlags = {.VERTEX},
		size       = size_of([2]f32),
	}
	pipeline_layout_info := vk.PipelineLayoutCreateInfo {
		sType                  = .PIPELINE_LAYOUT_CREATE_INFO,
		setLayoutCount         = 1,
		pSetLayouts            = &set_layout,
		pushConstantRangeCount = 1,
		pPushConstantRanges    = &push_constants,
	}
	pipeline_layout: vk.PipelineLayout
	if result := device.CreatePipelineLayout(device.handle, &pipeline_layout_info, nil, &pipeline_layout);
	   result != .SUCCESS {
		return {}, vulkan_error("pipeline layout", result)
	}
	defer if err != nil {
		device.DestroyPipelineLayout(device.handle, pipeline_layout, nil)
	}

	pipeline := create_pipeline(device, pipeline_layout, target.render_pass) or_return
	painter = {
		set_layout      = set_layout,
		pipeline_layout = pipeline_layout,
		render_pass     = target.render_pass,
		pipeline        = pipeline,
		pools           = make([dynamic]vk.DescriptorPool, allocator),
		free_sets       = support.arc_create(Free_Sets{}, free_sets_destroy, allocator),
		textures        = make(map[Texture_Id]Painter_Texture, allocator),
	}
	painter.free_sets.sets = make([dynamic]vk.DescriptorSet, allocator)
	return painter, nil
}

// Destroys what the painter made, once the frames that use it are done. `gpu`
// is nil where the backend's `Gpu` is gone and the device's objects with it.
@(private = "file")
painter_destroy :: proc(self: ^Painter, gpu: ^mln_vulkan.Vulkan_Gpu) {
	Objects :: struct {
		set_layout:      vk.DescriptorSetLayout,
		pipeline_layout: vk.PipelineLayout,
		pipeline:        vk.Pipeline,
		pools:           [dynamic]vk.DescriptorPool, // Owned.
	}
	if gpu == nil {
		delete(self.pools)
	} else {
		for _, texture in self.textures {
			mln_gfx.destroy_unused(&gpu.gpu, {texture.texture, texture.sampler})
		}
		// The frames that drew with these are done when it runs, and nothing else
		// refers to them: destroying a pool frees its sets.
		task := support.task_make(
			Objects{self.set_layout, self.pipeline_layout, self.pipeline, self.pools},
			proc(objects: ^Objects, device: ^mln_vulkan.Vulkan_Device) {
				device.DestroyPipeline(device.handle, objects.pipeline, nil)
				device.DestroyPipelineLayout(device.handle, objects.pipeline_layout, nil)
				device.DestroyDescriptorSetLayout(device.handle, objects.set_layout, nil)
				for pool in objects.pools {
					device.DestroyDescriptorPool(device.handle, pool, nil)
				}
			},
			proc(objects: ^Objects) {
				delete(objects.pools)
			},
			self.pools.allocator,
		)
		mln_vulkan.vulkan_gpu_destroy_later(gpu, task)
	}
	delete(self.textures)
	support.arc_release(self.free_sets)
	self^ = {}
}

// Makes the pipeline for the target's render pass, unless it is the one it has.
// The error lives in temp memory.
@(private = "file", require_results)
painter_set_render_pass :: proc(self: ^Painter, target: ^mln_vulkan.Overlay_Target) -> (err: Maybe(string)) {
	if self.render_pass == target.render_pass {
		return nil
	}
	pipeline := create_pipeline(target.device, self.pipeline_layout, target.render_pass) or_return
	old := self.pipeline
	self.pipeline, self.render_pass = pipeline, target.render_pass
	// The frames that drew with the old one are done when it runs.
	task := support.task_make(old, proc(old: ^vk.Pipeline, device: ^mln_vulkan.Vulkan_Device) {
			device.DestroyPipeline(device.handle, old^, nil)
		}, self.pools.allocator)
	mln_vulkan.vulkan_gpu_destroy_later(target.gpu, task)
	return nil
}

// A pipeline for `render_pass`, which has one color attachment and no depth or
// stencil. The error lives in temp memory.
@(private = "file", require_results)
create_pipeline :: proc(
	device: ^mln_vulkan.Vulkan_Device,
	layout: vk.PipelineLayout,
	render_pass: vk.RenderPass,
) -> (
	pipeline: vk.Pipeline,
	err: Maybe(string),
) {
	module :: proc(device: ^mln_vulkan.Vulkan_Device, spirv: []u32) -> (module: vk.ShaderModule, err: Maybe(string)) {
		create_info := vk.ShaderModuleCreateInfo {
			sType    = .SHADER_MODULE_CREATE_INFO,
			codeSize = len(spirv) * size_of(u32),
			pCode    = raw_data(spirv),
		}
		if result := device.CreateShaderModule(device.handle, &create_info, nil, &module); result != .SUCCESS {
			return 0, vulkan_error("shader module", result)
		}
		return module, nil
	}
	// A pipeline keeps nothing of the modules it was made from.
	vertex := module(device, vertex_shader) or_return
	defer device.DestroyShaderModule(device.handle, vertex, nil)
	fragment := module(device, fragment_shader) or_return
	defer device.DestroyShaderModule(device.handle, fragment, nil)

	stages := [2]vk.PipelineShaderStageCreateInfo {
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.VERTEX}, module = vertex, pName = "main"},
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.FRAGMENT}, module = fragment, pName = "main"},
	}
	vertex_binding := vk.VertexInputBindingDescription {
		binding   = 0,
		stride    = MESH_VERTEX_STRIDE,
		inputRate = .VERTEX,
	}
	vertex_attributes := [3]vk.VertexInputAttributeDescription {
		{location = 0, binding = 0, format = .R32G32_SFLOAT, offset = 0},
		{location = 1, binding = 0, format = .R32G32_SFLOAT, offset = 8},
		{location = 2, binding = 0, format = .R8G8B8A8_UNORM, offset = 16},
	}
	vertex_input := vk.PipelineVertexInputStateCreateInfo {
		sType                           = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
		vertexBindingDescriptionCount   = 1,
		pVertexBindingDescriptions      = &vertex_binding,
		vertexAttributeDescriptionCount = len(vertex_attributes),
		pVertexAttributeDescriptions    = &vertex_attributes[0],
	}
	input_assembly := vk.PipelineInputAssemblyStateCreateInfo {
		sType    = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
		topology = .TRIANGLE_LIST,
	}
	// The viewport and the scissor rectangle are set with each frame.
	viewport := vk.PipelineViewportStateCreateInfo {
		sType         = .PIPELINE_VIEWPORT_STATE_CREATE_INFO,
		viewportCount = 1,
		scissorCount  = 1,
	}
	dynamic_states := [2]vk.DynamicState{.VIEWPORT, .SCISSOR}
	dynamic_ := vk.PipelineDynamicStateCreateInfo {
		sType             = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
		dynamicStateCount = len(dynamic_states),
		pDynamicStates    = &dynamic_states[0],
	}
	rasterization := vk.PipelineRasterizationStateCreateInfo {
		sType       = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
		polygonMode = .FILL,
		cullMode    = {},
		lineWidth   = 1,
	}
	multisample := vk.PipelineMultisampleStateCreateInfo {
		sType                = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
		rasterizationSamples = {._1},
	}
	// Blend premultiplied colors.
	blend_attachment := vk.PipelineColorBlendAttachmentState {
		blendEnable         = true,
		colorBlendOp        = .ADD,
		srcColorBlendFactor = .ONE,
		dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA,
		alphaBlendOp        = .ADD,
		srcAlphaBlendFactor = .ONE_MINUS_DST_ALPHA,
		dstAlphaBlendFactor = .ONE,
		colorWriteMask      = {.R, .G, .B, .A},
	}
	blend := vk.PipelineColorBlendStateCreateInfo {
		sType           = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
		attachmentCount = 1,
		pAttachments    = &blend_attachment,
	}
	create_info := vk.GraphicsPipelineCreateInfo {
		sType               = .GRAPHICS_PIPELINE_CREATE_INFO,
		stageCount          = len(stages),
		pStages             = &stages[0],
		pVertexInputState   = &vertex_input,
		pInputAssemblyState = &input_assembly,
		pViewportState      = &viewport,
		pDynamicState       = &dynamic_,
		pRasterizationState = &rasterization,
		pMultisampleState   = &multisample,
		pColorBlendState    = &blend,
		layout              = layout,
		renderPass          = render_pass,
	}
	if result := device.CreateGraphicsPipelines(device.handle, 0, 1, &create_info, nil, &pipeline);
	   result != .SUCCESS {
		return 0, vulkan_error("pipeline", result)
	}
	return pipeline, nil
}

// A descriptor set for a texture: a freed texture's, or one of the newest pool,
// or of a new pool when that one has none left. The error lives in temp memory.
@(private = "file", require_results)
painter_allocate_set :: proc(
	self: ^Painter,
	device: ^mln_vulkan.Vulkan_Device,
) -> (
	set: vk.DescriptorSet,
	err: Maybe(string),
) {
	if freed, ok := pop_safe(&self.free_sets.sets); ok {
		return freed, nil
	}
	if self.pool_sets_left == 0 {
		sizes := [2]vk.DescriptorPoolSize {
			{type = .SAMPLED_IMAGE, descriptorCount = POOL_SETS},
			{type = .SAMPLER, descriptorCount = POOL_SETS},
		}
		create_info := vk.DescriptorPoolCreateInfo {
			sType         = .DESCRIPTOR_POOL_CREATE_INFO,
			maxSets       = POOL_SETS,
			poolSizeCount = len(sizes),
			pPoolSizes    = &sizes[0],
		}
		pool: vk.DescriptorPool
		if result := device.CreateDescriptorPool(device.handle, &create_info, nil, &pool); result != .SUCCESS {
			return 0, vulkan_error("descriptor pool", result)
		}
		append(&self.pools, pool)
		self.pool_sets_left = POOL_SETS
	}
	allocate_info := vk.DescriptorSetAllocateInfo {
		sType              = .DESCRIPTOR_SET_ALLOCATE_INFO,
		descriptorPool     = self.pools[len(self.pools) - 1],
		descriptorSetCount = 1,
		pSetLayouts        = &self.set_layout,
	}
	if result := device.AllocateDescriptorSets(device.handle, &allocate_info, &set); result != .SUCCESS {
		return 0, vulkan_error("descriptor set", result)
	}
	self.pool_sets_left -= 1
	return set, nil
}

// Frees the texture `id`, if the painter has it: its descriptor set is another
// texture's to take once the frames that draw with it are done, when the `Gpu`
// destroys the texture and its sampler too.
@(private = "file")
painter_remove_texture :: proc(self: ^Painter, gpu: ^mln_vulkan.Vulkan_Gpu, id: Texture_Id) {
	Freed :: struct {
		free_sets: ^Free_Sets, // Strong.
		set:       vk.DescriptorSet,
	}
	if id not_in self.textures {
		return
	}
	_, texture := delete_key(&self.textures, id)
	mln_gfx.destroy_unused(&gpu.gpu, {texture.texture, texture.sampler})
	task := support.task_make(
		Freed{support.arc_clone(self.free_sets), texture.set},
		proc(freed: ^Freed, _device: ^mln_vulkan.Vulkan_Device) {
			append(&freed.free_sets.sets, freed.set)
		},
		proc(freed: ^Freed) {
			support.arc_release(freed.free_sets)
		},
		self.pools.allocator,
	)
	mln_vulkan.vulkan_gpu_destroy_later(gpu, task)
}

// Applies one of the controls' texture updates: a whole new texture, or a
// region of an existing one. The error lives in temp memory.
@(private = "file", require_results)
painter_update_texture :: proc(
	self: ^Painter,
	target: ^mln_vulkan.Overlay_Target,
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
	gpu := &target.gpu.gpu
	if pos, partial := delta.pos.?; partial {
		if texture, known := self.textures[id]; known {
			region := mln_gfx.Texture_Region{u32(pos[0]), u32(pos[1]), size}
			return gpu_error_text(mln_gfx.gpu_write_texture(gpu, texture.texture, region, pixels))
		}
		return nil
	}
	painter_remove_texture(self, target.gpu, id)
	texture := mesh_create_texture(gpu, size, pixels) or_return
	defer if err != nil {
		mln_gfx.destroy_unused(gpu, {texture})
	}
	sampler, sampler_err := mln_gfx.gpu_create_sampler(gpu, sampler_state(delta.options))
	gpu_error_text(sampler_err) or_return
	defer if err != nil {
		mln_gfx.destroy_unused(gpu, {sampler})
	}
	set := painter_bind_texture(self, target, texture, sampler) or_return
	self.textures[id] = {texture, sampler, set}
	return nil
}

// A descriptor set that binds `texture` and `sampler`. The error lives in temp
// memory.
@(private = "file", require_results)
painter_bind_texture :: proc(
	self: ^Painter,
	target: ^mln_vulkan.Overlay_Target,
	texture: mln_gfx.Texture_Id,
	sampler: mln_gfx.Sampler_Id,
) -> (
	set: vk.DescriptorSet,
	err: Maybe(string),
) {
	device := target.device
	view, layout, has_view := mln_vulkan.vulkan_gpu_raw_texture(target.gpu, texture)
	if !has_view {
		return 0, "the controls' texture: no view"
	}
	raw_sampler, has_sampler := mln_vulkan.vulkan_gpu_raw_sampler(target.gpu, sampler)
	if !has_sampler {
		return 0, "the controls' texture: no sampler"
	}
	// No frame uses the set. The view and the sampler are the texture's, which is
	// freed with the set.
	set = painter_allocate_set(self, device) or_return
	image_info := vk.DescriptorImageInfo {
		imageView   = view,
		imageLayout = layout,
	}
	sampler_info := vk.DescriptorImageInfo {
		sampler = raw_sampler,
	}
	writes := [2]vk.WriteDescriptorSet {
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = set,
			dstBinding = TEXTURE_BINDING,
			descriptorCount = 1,
			descriptorType = .SAMPLED_IMAGE,
			pImageInfo = &image_info,
		},
		{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = set,
			dstBinding = SAMPLER_BINDING,
			descriptorCount = 1,
			descriptorType = .SAMPLER,
			pImageInfo = &sampler_info,
		},
	}
	device.UpdateDescriptorSets(device.handle, len(writes), &writes[0], 0, nil)
	return set, nil
}

// Records the controls' meshes into the target's render pass, clipped to their
// rectangles. The error lives in temp memory.
@(private = "file", require_results)
painter_paint :: proc(
	self: ^Painter,
	target: ^mln_vulkan.Overlay_Target,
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
	painter_set_render_pass(self, target) or_return

	// Destroyed once the draws are recorded, which the `Gpu` does when the frame
	// is done.
	vertex_buffer, index_buffer := mesh_create_buffers(&target.gpu.gpu, &frame) or_return
	defer mln_gfx.destroy_unused(&target.gpu.gpu, {vertex_buffer, index_buffer})
	raw_vertex_buffer, has_vertices := mln_vulkan.vulkan_gpu_raw_buffer(target.gpu, vertex_buffer)
	raw_index_buffer, has_indices := mln_vulkan.vulkan_gpu_raw_buffer(target.gpu, index_buffer)
	if !has_vertices || !has_indices {
		return "the meshes' buffers"
	}

	device, command_buffer := target.device, target.command_buffer
	viewport := vk.Viewport {
		width    = f32(target.size.width),
		height   = f32(target.size.height),
		maxDepth = 1,
	}
	vertex_offset: vk.DeviceSize
	device.CmdBindPipeline(command_buffer, .GRAPHICS, self.pipeline)
	device.CmdSetViewport(command_buffer, 0, 1, &viewport)
	device.CmdPushConstants(
		command_buffer,
		self.pipeline_layout,
		{.VERTEX},
		0,
		size_of(frame.screen_size),
		&frame.screen_size,
	)
	device.CmdBindVertexBuffers(command_buffer, 0, 1, &raw_vertex_buffer, &vertex_offset)
	device.CmdBindIndexBuffer(command_buffer, raw_index_buffer, 0, .UINT32)

	for draw in frame.draws {
		texture := self.textures[draw.texture_id] or_continue
		x0, y0, x1, y1 := draw.clip[0], draw.clip[1], draw.clip[2], draw.clip[3]
		scissor := vk.Rect2D {
			offset = {i32(x0), i32(y0)},
			extent = {x1 - x0, y1 - y0},
		}
		device.CmdSetScissor(command_buffer, 0, 1, &scissor)
		device.CmdBindDescriptorSets(command_buffer, .GRAPHICS, self.pipeline_layout, 0, 1, &texture.set, 0, nil)
		device.CmdDrawIndexed(command_buffer, draw.index_count, 1, draw.first_index, i32(draw.first_vertex), 0)
	}
	return nil
}

// The backend's sampler for the controls' texture options. The backend's
// textures have one filter, for which the magnification filter is taken, and
// repeat without mirroring.
@(private = "file", require_results)
sampler_state :: proc(options: Texture_Options) -> mln_gfx.Sampler_State {
	state := mln_gfx.SAMPLER_STATE_DEFAULT
	switch options.magnification {
	case .Nearest:
		state.filter = .Nearest
	case .Linear:
		state.filter = .Linear
	}
	switch options.wrap_mode {
	case .Clamp_To_Edge:
		state.wrap_u = .Clamp
	case .Repeat, .Mirrored_Repeat:
		state.wrap_u = .Repeat
	}
	state.wrap_v = state.wrap_u
	return state
}
