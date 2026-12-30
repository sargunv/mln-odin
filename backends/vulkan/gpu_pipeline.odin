package mln_backends_vulkan

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import mln_gfx "mln:gfx"
import "mln:support"
import vk "vendor:vulkan"

// The shader modules, render passes, framebuffers and graphics pipelines of a
// `Vulkan_Gpu`.

// Loads the stage pair of `key` and builds its binding table. Free it with
// `vulkan_gpu_destroy_shader`.
@(private = "file")
vulkan_gpu_load_shader :: proc(
	self: ^Vulkan_Gpu,
	key: ^mln_gfx.Shader_Key,
) -> (
	shader: Shader,
	err: mln_gfx.Gpu_Error,
) {
	program := key.program
	name := program.name
	stages, problem := stages_load(key)
	if text, failed := problem.?; failed {
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: %s", name, text))
	}
	defer support.arc_release(stages)
	shader = Shader {
		program = program,
		reads   = make([dynamic]mln_gfx.Shader_Binding, self.allocator),
		unused  = make([dynamic]Shader_Unused_Input, self.allocator),
	}
	for &bindings in shader.bindings {
		bindings = make([dynamic]Shader_Binding_Resource, self.allocator)
	}
	defer if err != nil {
		vulkan_gpu_destroy_shader(self, &shader)
	}
	bind :: proc(
		shader: ^Shader,
		kind: mln_gfx.Descriptor_Set_Type,
		binding: u32,
		resource: mln_gfx.Resource,
		size: u64,
	) {
		entry := Shader_Binding_Resource{binding, resource}
		if !slice.contains(shader.bindings[kind][:], entry) {
			append(&shader.bindings[kind], entry)
		}
		read: mln_gfx.Shader_Binding
		switch r in resource {
		case mln_gfx.Buffer_Binding:
			read = mln_gfx.Shader_Binding_Buffer{r, size}
		case mln_gfx.Resource_Texture:
			slot := mln_gfx.Texture_Slot(r)
			read = mln_gfx.Shader_Binding_Texture{slot, mln_gfx.program_is_depth_compare(shader.program, slot)}
		case mln_gfx.Resource_Sampler:
			slot := mln_gfx.Texture_Slot(r)
			read = mln_gfx.Shader_Binding_Texture{slot, mln_gfx.program_is_depth_compare(shader.program, slot)}
		}
		mln_gfx.shader_binding_merge(&shader.reads, read)
	}
	buffers := mln_gfx.shader_key_buffers(key)
	for buffer in mln_gfx.shader_key_buffers_next(&buffers) {
		buffer := buffer
		kind, binding, bound := mln_gfx.buffer_binding(buffer)
		if !bound {
			return shader, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: no binding for %s", name, buffer.name))
		}
		bind(&shader, kind, binding, buffer.id, u64(mln_gfx.program_buffer_min_size(&buffer)))
	}
	textures := mln_gfx.shader_key_textures(key)
	for slot, texture in mln_gfx.shader_key_textures_next(&textures) {
		if mln_gfx.stages_vertex(texture.stages) {
			shader.vertex_texture_slots += {int(slot)}
		}
		image := mln_gfx.Resource_Texture(slot)
		bind(&shader, .Drawable_Image, mln_gfx.image_texture_binding(slot), image, 0)
		if mln_gfx.program_texture_sampled(texture) {
			sampler := mln_gfx.Resource_Sampler(slot)
			bind(&shader, .Drawable_Image, mln_gfx.image_sampler_binding(slot), sampler, 0)
		}
	}
	if mln_gfx.spirv_specializes_paint(key) {
		shader.uniforms = mln_gfx.shader_key_uniform_mask(key)
		locations := mln_gfx.program_locations(program)
		for location, _, attribute in mln_gfx.program_locations_next(&locations) {
			if mln_gfx.shader_key_includes(key, attribute.variants) && !mln_gfx.shader_key_reads(key, attribute) {
				append(&shader.unused, Shader_Unused_Input{u32(location), VERTEX_FORMATS[attribute.format]})
			}
		}
	}
	for bindings in shader.bindings {
		slice.sort_by(bindings[:], proc(a, b: Shader_Binding_Resource) -> bool {return a.binding < b.binding})
	}
	create_module :: proc(
		self: ^Vulkan_Gpu,
		name, stage: string,
		words: []u32,
	) -> (
		module: vk.ShaderModule,
		err: mln_gfx.Gpu_Error,
	) {
		vulkan := &self.device.shared.device
		info := vk.ShaderModuleCreateInfo {
			sType    = .SHADER_MODULE_CREATE_INFO,
			codeSize = slice.size(words),
			pCode    = raw_data(words),
		}
		vk_error(name, vulkan.CreateShaderModule(vulkan.handle, &info, nil, &module)) or_return
		device_set_debug_name(&self.device, .SHADER_MODULE, u64(module), fmt.tprintf("%s.%s", name, stage))
		return module, nil
	}
	shader.vertex = create_module(self, name, "vert", stages.vertex) or_return
	shader.fragment = create_module(self, name, "frag", stages.fragment) or_return
	return shader, nil
}

// Destroys the modules, which the pipelines made of them don't need.
@(private)
vulkan_gpu_destroy_shader :: proc(self: ^Vulkan_Gpu, shader: ^Shader) {
	vulkan := &self.device.shared.device
	vulkan.DestroyShaderModule(vulkan.handle, shader.vertex, nil)
	vulkan.DestroyShaderModule(vulkan.handle, shader.fragment, nil)
	shader_destroy(shader)
}

@(private)
vulkan_gpu_create_shader :: proc(
	gpu: ^mln_gfx.Gpu,
	key: ^mln_gfx.Shader_Key,
) -> (
	id: mln_gfx.Shader_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	shader := vulkan_gpu_load_shader(self, key) or_return
	return mln_gfx.slot_map_insert(&self.shaders, shader), nil
}

@(private)
vulkan_gpu_prepares_shaders :: proc(gpu: ^mln_gfx.Gpu) -> bool {
	return true
}

// Warms the cache that `create_shader` reads. Errors are reported there, on the
// thread requesting the shader.
@(private)
vulkan_gpu_prepare_shader :: proc(gpu: ^mln_gfx.Gpu, key: ^mln_gfx.Shader_Key) -> mln_gfx.Compile_Job {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	run :: proc(key: ^mln_gfx.Shader_Key) {
		if stages, problem := stages_load(key); problem == nil {
			support.arc_release(stages)
		}
	}
	return support.job_make(mln_gfx.shader_key_clone(key), run, mln_gfx.shader_key_destroy, self.allocator)
}

// `location`, where the program has an attribute there that steps by `step`.
@(private = "file")
shader_location :: proc(
	self: ^Shader,
	step: mln_gfx.Vertex_Step,
	location: u32,
) -> (
	found: u32,
	err: mln_gfx.Gpu_Error,
) {
	at, _, ok := mln_gfx.program_attribute_at(self.program, int(location))
	if !ok || at != step {
		return 0, mln_gfx.Gpu_Error_Invalid(
			fmt.tprintf("%s has no %v attribute at %d", self.program.name, step, location),
		)
	}
	return location, nil
}

// The render pass of `key`, made on first use.
@(private)
vulkan_gpu_render_pass :: proc(
	self: ^Vulkan_Gpu,
	key: Render_Pass_Key,
) -> (
	render_pass: vk.RenderPass,
	err: mln_gfx.Gpu_Error,
) {
	if made, ok := self.render_passes[key]; ok {
		return made, nil
	}
	load_op :: proc(load: bool) -> vk.AttachmentLoadOp {
		return .LOAD if load else .CLEAR
	}
	store_op :: proc(store: bool) -> vk.AttachmentStoreOp {
		return .STORE if store else .DONT_CARE
	}
	samples := vk_sample_count(key.sample_count)
	attachments: [dynamic; 3]vk.AttachmentDescription
	subpass := vk.SubpassDescription {
		pipelineBindPoint = .GRAPHICS,
	}
	color_ref := vk.AttachmentReference {
		layout = .COLOR_ATTACHMENT_OPTIMAL,
	}
	resolve_ref := vk.AttachmentReference {
		layout = .COLOR_ATTACHMENT_OPTIMAL,
	}
	depth_ref := vk.AttachmentReference {
		layout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
	}
	if color := key.color; color.format != .UNDEFINED {
		color_ref.attachment = u32(len(attachments))
		subpass.colorAttachmentCount = 1
		subpass.pColorAttachments = &color_ref
		append(
			&attachments,
			vk.AttachmentDescription {
				format = color.format,
				samples = samples,
				loadOp = load_op(color.load),
				storeOp = store_op(color.store),
				stencilLoadOp = .DONT_CARE,
				stencilStoreOp = .DONT_CARE,
				initialLayout = color.layout if color.load else .UNDEFINED,
				finalLayout = color.layout,
			},
		)
	}
	if depth := key.depth_stencil; depth.format != .UNDEFINED {
		depth_ref.attachment = u32(len(attachments))
		subpass.pDepthStencilAttachment = &depth_ref
		append(
			&attachments,
			vk.AttachmentDescription {
				format = depth.format,
				samples = samples,
				loadOp = load_op(depth.load),
				storeOp = store_op(depth.store),
				stencilLoadOp = load_op(depth.stencil_load),
				stencilStoreOp = store_op(depth.stencil_store),
				initialLayout = depth.layout if depth.load || depth.stencil_load else .UNDEFINED,
				finalLayout = depth.layout,
			},
		)
	}
	if resolve := key.resolve; resolve.format != .UNDEFINED {
		resolve_ref.attachment = u32(len(attachments))
		subpass.pResolveAttachments = &resolve_ref
		append(
			&attachments,
			vk.AttachmentDescription {
				format = resolve.format,
				samples = {._1},
				loadOp = .DONT_CARE,
				storeOp = .STORE,
				stencilLoadOp = .DONT_CARE,
				stencilStoreOp = .DONT_CARE,
				initialLayout = .UNDEFINED,
				finalLayout = resolve.layout,
			},
		)
	}
	// Each pass synchronizes its attachment writes with the fragment stages, attachment
	// accesses and transfers after it. `VERTEX_SHADER` stays out of the external
	// dependencies, so that a mobile GPU that draws in tiles can run the next pass's
	// vertex and binning work beside this pass's fragment work. A render target that a
	// vertex stage reads, such as the terrain's `ground_depth`, gets a barrier of its own
	// before the pass that reads or draws over it (`vulkan_gpu_sync_vertex_render_targets`).
	// Render passes are compatible, so that a pipeline fits each of a format's, only where
	// their dependencies are the same.
	ATTACHMENT_STAGES :: vk.PipelineStageFlags{.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS}
	ATTACHMENT_WRITES :: vk.AccessFlags{.COLOR_ATTACHMENT_WRITE, .DEPTH_STENCIL_ATTACHMENT_WRITE}
	ATTACHMENT_ACCESS :: ATTACHMENT_WRITES + {.COLOR_ATTACHMENT_READ, .DEPTH_STENCIL_ATTACHMENT_READ}
	dependencies := [2]vk.SubpassDependency {
		{
			srcSubpass = vk.SUBPASS_EXTERNAL,
			dstSubpass = 0,
			srcStageMask = ATTACHMENT_STAGES + {.FRAGMENT_SHADER, .TRANSFER},
			dstStageMask = ATTACHMENT_STAGES + {.FRAGMENT_SHADER},
			srcAccessMask = ATTACHMENT_WRITES + {.TRANSFER_WRITE},
			dstAccessMask = ATTACHMENT_ACCESS + {.SHADER_READ},
		},
		{
			srcSubpass = 0,
			dstSubpass = vk.SUBPASS_EXTERNAL,
			srcStageMask = ATTACHMENT_STAGES,
			dstStageMask = ATTACHMENT_STAGES + {.FRAGMENT_SHADER, .TRANSFER},
			srcAccessMask = ATTACHMENT_WRITES,
			dstAccessMask = ATTACHMENT_ACCESS + {.SHADER_READ, .TRANSFER_READ},
		},
	}
	create_info := vk.RenderPassCreateInfo {
		sType           = .RENDER_PASS_CREATE_INFO,
		attachmentCount = u32(len(attachments)),
		pAttachments    = raw_data(attachments[:]),
		subpassCount    = 1,
		pSubpasses      = &subpass,
		dependencyCount = len(dependencies),
		pDependencies   = &dependencies[0],
	}
	vulkan := &self.device.shared.device
	vk_error(
		"creating a render pass",
		vulkan.CreateRenderPass(vulkan.handle, &create_info, nil, &render_pass),
	) or_return
	self.render_passes[key] = render_pass
	return render_pass, nil
}

// A render pass that pipelines drawing into `targets` are made for: any pass with
// attachments of these formats and samples can use them, whether or not it resolves:
// one with a single subpass is compatible either way.
@(private = "file")
vulkan_gpu_compatible_render_pass :: proc(
	self: ^Vulkan_Gpu,
	targets: mln_gfx.Target_Formats,
) -> (
	render_pass: vk.RenderPass,
	err: mln_gfx.Gpu_Error,
) {
	key := Render_Pass_Key {
		sample_count = targets.sample_count,
	}
	if format, ok := targets.color.?; ok {
		key.color = {
			format = vulkan_gpu_vk_format(self, format),
			layout = .COLOR_ATTACHMENT_OPTIMAL,
			store  = true,
		}
	}
	if format, ok := targets.depth_stencil.?; ok {
		key.depth_stencil = {
			format        = vulkan_gpu_vk_format(self, format),
			layout        = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
			store         = true,
			stencil_store = true,
		}
	}
	return vulkan_gpu_render_pass(self, key)
}

// The framebuffer of `key`, whose attachments have at least `size`, made on first
// use.
@(private)
vulkan_gpu_framebuffer :: proc(
	self: ^Vulkan_Gpu,
	key: Framebuffer_Key,
	size: mln_gfx.Size,
) -> (
	framebuffer: vk.Framebuffer,
	err: mln_gfx.Gpu_Error,
) {
	if made, ok := self.framebuffers[key]; ok {
		return made, nil
	}
	// In the order of the render pass's attachments.
	views: [dynamic; 3]vk.ImageView
	for id in ([3]mln_gfx.Texture_Id{key.color, key.depth_stencil, key.resolve}) {
		if id == {} {
			continue
		}
		texture := mln_gfx.slot_map_require(&self.textures, id) or_return
		append(&views, image_level_view(&texture.image))
	}
	create_info := vk.FramebufferCreateInfo {
		sType           = .FRAMEBUFFER_CREATE_INFO,
		renderPass      = key.render_pass,
		attachmentCount = u32(len(views)),
		pAttachments    = raw_data(views[:]),
		width           = size.width,
		height          = size.height,
		layers          = 1,
	}
	vulkan := &self.device.shared.device
	vk_error(
		"creating a framebuffer",
		vulkan.CreateFramebuffer(vulkan.handle, &create_info, nil, &framebuffer),
	) or_return
	self.framebuffers[key] = framebuffer
	return framebuffer, nil
}

// Begins the render pass of `pass`, which the shared validation passed, in
// `command_buffer`, and returns it and its attachments' extent.
@(private)
vulkan_gpu_begin_render_pass :: proc(
	self: ^Vulkan_Gpu,
	command_buffer: vk.CommandBuffer,
	pass: ^mln_gfx.Pass_Desc,
) -> (
	render_pass: vk.RenderPass,
	extent: vk.Extent2D,
	err: mln_gfx.Gpu_Error,
) {
	size: Maybe(mln_gfx.Size)
	key := Render_Pass_Key {
		sample_count = 1,
	}
	framebuffer_key: Framebuffer_Key
	clear_values: [dynamic; 2]vk.ClearValue
	if attachment, ok := pass.color.?; ok {
		texture := mln_gfx.slot_map_require(&self.textures, attachment.texture) or_return
		size = texture.size
		key.sample_count = texture.sample_count
		framebuffer_key.color = attachment.texture
		key.color = {
			format = texture.vk_format,
			layout = texture.layout,
			store  = attachment.store == .Store,
		}
		if id, resolves := attachment.resolve_target.?; resolves {
			target := mln_gfx.slot_map_require(&self.textures, id) or_return
			framebuffer_key.resolve = id
			key.resolve = {target.vk_format, target.layout}
		}
		value: vk.ClearValue
		switch load in attachment.load {
		case mln_gfx.Load_Op_Load:
			key.color.load = true
		case mln_gfx.Rgba:
			value = clear_color(load)
		}
		append(&clear_values, value)
	}
	if attachment, ok := pass.depth_stencil.?; ok {
		texture := mln_gfx.slot_map_require(&self.textures, attachment.texture) or_return
		size = texture.size
		key.sample_count = texture.sample_count
		framebuffer_key.depth_stencil = attachment.texture
		has_stencil := mln_gfx.texture_format_has_stencil(texture.format)
		key.depth_stencil = {
			format        = texture.vk_format,
			layout        = texture.layout,
			store         = attachment.depth_store == .Store,
			stencil_store = has_stencil && attachment.stencil_store == .Store,
		}
		value: vk.ClearValue
		switch load in attachment.depth {
		case mln_gfx.Load_Op_Load:
			key.depth_stencil.load = true
		case f32:
			value.depthStencil.depth = load
		}
		switch load in attachment.stencil {
		case mln_gfx.Load_Op_Load:
			key.depth_stencil.stencil_load = has_stencil
		case u32:
			value.depthStencil.stencil = load
		}
		append(&clear_values, value)
	}
	attached, any_attachment := size.?
	if !any_attachment {
		return 0, {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("%s: a pass without attachments", pass.label))
	}
	render_pass = vulkan_gpu_render_pass(self, key) or_return
	framebuffer_key.render_pass = render_pass
	framebuffer := vulkan_gpu_framebuffer(self, framebuffer_key, attached) or_return

	extent = {attached.width, attached.height}
	begin_info := vk.RenderPassBeginInfo {
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = render_pass,
		framebuffer = framebuffer,
		renderArea = {extent = extent},
		clearValueCount = u32(len(clear_values)),
		pClearValues = raw_data(clear_values[:]),
	}
	when FEATURE_BENCH {
		// On a tiled GPU a timestamp inside the pass can miss most of the rendering work.
		if timer, times := &self.timer.?; times {
			timer_begin(timer, &self.device.shared.device, command_buffer)
		}
	}
	device_begin_debug_label(&self.device, command_buffer, pass.label, {})
	self.device.shared.device.CmdBeginRenderPass(command_buffer, &begin_info, .INLINE)
	return render_pass, extent, nil
}

// What a pipeline is built of, which a job can take to another thread: its vertex
// input, its state, its shader's modules and the render pass its targets are
// compatible with.
@(private = "file")
Pipeline_Inputs :: struct {
	name:               string, // Borrowed: static.
	input_bindings:     [dynamic]vk.VertexInputBindingDescription, // Owned.
	input_attributes:   [dynamic]vk.VertexInputAttributeDescription, // Owned.
	state:              mln_gfx.Fixed_State,
	has_color:          bool,
	has_depth_stencil:  bool,
	samples:            vk.SampleCountFlags,
	// Whether draws set the line width.
	dynamic_line_width: bool,
	uniforms:           Maybe(u32),
	vertex:             vk.ShaderModule,
	fragment:           vk.ShaderModule,
	render_pass:        vk.RenderPass,
}

@(private = "file")
pipeline_inputs_destroy :: proc(self: ^Pipeline_Inputs) {
	delete(self.input_bindings)
	delete(self.input_attributes)
	self^ = {}
}

// What the pipeline of `desc` is built of. Returns memory from `allocator`; free it
// with `pipeline_inputs_destroy`.
@(private = "file")
vulkan_gpu_pipeline_inputs :: proc(
	self: ^Vulkan_Gpu,
	desc: ^mln_gfx.Pipeline_Desc,
	allocator: runtime.Allocator,
) -> (
	inputs: Pipeline_Inputs,
	err: mln_gfx.Gpu_Error,
) {
	// Vulkan has no line loops; a strip would leave the loop open.
	if desc.state.primitive == .Line_Loop {
		name := mln_gfx.draw_mode_type_debug_names[desc.state.primitive]
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s primitives", name))
	}
	sample_count := desc.targets.sample_count
	switch sample_count {
	case 1, 2, 4, 8, 16:
	case:
		return {}, mln_gfx.Gpu_Error_Invalid(fmt.tprintf("invalid sample count %d", sample_count))
	}
	if !mln_gfx.sample_counts_contains(self.caps.sample_counts, sample_count) {
		return {}, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("sample count %d not supported", sample_count))
	}
	shader := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	inputs = Pipeline_Inputs {
		name               = shader.program.name,
		input_bindings     = make([dynamic]vk.VertexInputBindingDescription, allocator),
		input_attributes   = make([dynamic]vk.VertexInputAttributeDescription, allocator),
		state              = desc.state,
		has_color          = desc.targets.color != nil,
		has_depth_stencil  = desc.targets.depth_stencil != nil,
		samples            = vk_sample_count(sample_count),
		dynamic_line_width = self.line_widths != nil,
		uniforms           = shader.uniforms,
		vertex             = shader.vertex,
		fragment           = shader.fragment,
	}
	defer if err != nil {
		pipeline_inputs_destroy(&inputs)
	}
	for layout, slot in desc.vertex_buffers {
		append(
			&inputs.input_bindings,
			vk.VertexInputBindingDescription {
				binding = u32(slot),
				stride = layout.stride,
				inputRate = .INSTANCE if layout.step == .Instance else .VERTEX,
			},
		)
		for attribute in layout.attributes {
			append(
				&inputs.input_attributes,
				vk.VertexInputAttributeDescription {
					location = shader_location(shader, layout.step, attribute.location) or_return,
					binding = u32(slot),
					format = VERTEX_FORMATS[attribute.format],
					offset = attribute.offset,
				},
			)
		}
	}
	// Vulkan requires a binding for each input declared in SPIR-V, including those
	// whose uses specialize away.
	if len(shader.unused) > 0 {
		slot := u32(len(inputs.input_bindings))
		append(&inputs.input_bindings, vk.VertexInputBindingDescription{binding = slot, inputRate = .VERTEX})
		unused: for input in shader.unused {
			for attribute in inputs.input_attributes {
				if attribute.location == input.location {
					continue unused
				}
			}
			append(
				&inputs.input_attributes,
				vk.VertexInputAttributeDescription{location = input.location, binding = slot, format = input.format},
			)
		}
	}
	inputs.render_pass = vulkan_gpu_compatible_render_pass(self, desc.targets) or_return
	return inputs, nil
}

// Builds the pipeline of `inputs` on `device` with `layout`, through `cache`, which
// any thread may do.
@(private = "file")
build_pipeline :: proc(
	device: ^Vulkan_Device,
	cache: vk.PipelineCache,
	layout: vk.PipelineLayout,
	inputs: ^Pipeline_Inputs,
) -> (
	pipeline: vk.Pipeline,
	err: mln_gfx.Gpu_Error,
) {
	state := &inputs.state
	vertex_input_state := vk.PipelineVertexInputStateCreateInfo {
		sType                           = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
		vertexBindingDescriptionCount   = u32(len(inputs.input_bindings)),
		pVertexBindingDescriptions      = raw_data(inputs.input_bindings),
		vertexAttributeDescriptionCount = u32(len(inputs.input_attributes)),
		pVertexAttributeDescriptions    = raw_data(inputs.input_attributes),
	}
	input_assembly_state := vk.PipelineInputAssemblyStateCreateInfo {
		sType    = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
		topology = PRIMITIVE_TOPOLOGIES[state.primitive],
	}
	viewport_state := vk.PipelineViewportStateCreateInfo {
		sType         = .PIPELINE_VIEWPORT_STATE_CREATE_INFO,
		viewportCount = 1,
		scissorCount  = 1,
	}
	raster_state := vk.PipelineRasterizationStateCreateInfo {
		sType       = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
		cullMode    = CULL_MODES[state.cull.side] if state.cull.enabled else {},
		frontFace   = FRONT_FACES[state.cull.winding],
		polygonMode = .FILL,
		lineWidth   = 1,
	}
	multisample_state := vk.PipelineMultisampleStateCreateInfo {
		sType                = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
		rasterizationSamples = inputs.samples,
	}

	stencil := &state.stencil
	stencil_op := vk.StencilOpState {
		compareOp   = COMPARE_OPS[mln_gfx.test_func(stencil.test)],
		compareMask = mln_gfx.test_masked(stencil.test) or_else 0xFF,
		writeMask   = stencil.write_mask,
		passOp      = STENCIL_OPS[stencil.pass],
		failOp      = STENCIL_OPS[stencil.fail],
		depthFailOp = STENCIL_OPS[stencil.depth_fail],
	}
	depth := state.depth
	depth_stencil_state := vk.PipelineDepthStencilStateCreateInfo {
		sType             = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
		// Vulkan writes depth only where it tests it.
		depthTestEnable   = b32(inputs.has_depth_stencil && (depth.write || depth.compare != .Always)),
		depthWriteEnable  = b32(inputs.has_depth_stencil && depth.write),
		depthCompareOp    = COMPARE_OPS[depth.compare],
		stencilTestEnable = b32(inputs.has_depth_stencil && !mln_gfx.stencil_state_is_disabled(stencil)),
		front             = stencil_op,
		back              = stencil_op,
		minDepthBounds    = 0,
		maxDepthBounds    = 1,
	}

	color_mask: vk.ColorComponentFlags
	if state.color_mask.r {
		color_mask += {.R}
	}
	if state.color_mask.g {
		color_mask += {.G}
	}
	if state.color_mask.b {
		color_mask += {.B}
	}
	if state.color_mask.a {
		color_mask += {.A}
	}
	_, replaces := state.blend.(mln_gfx.Blend_Function_Replace)
	blend_op := BLEND_OPS[mln_gfx.blend_function_equation(state.blend)]
	src_factor := BLEND_FACTORS[mln_gfx.blend_function_src_factor(state.blend)]
	dst_factor := BLEND_FACTORS[mln_gfx.blend_function_dst_factor(state.blend)]
	color_blend_attachment := vk.PipelineColorBlendAttachmentState {
		blendEnable         = b32(!replaces),
		colorBlendOp        = blend_op,
		srcColorBlendFactor = src_factor,
		dstColorBlendFactor = dst_factor,
		alphaBlendOp        = blend_op,
		srcAlphaBlendFactor = src_factor,
		dstAlphaBlendFactor = dst_factor,
		colorWriteMask      = color_mask,
	}
	color_blend_state := vk.PipelineColorBlendStateCreateInfo {
		sType           = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
		// A pipeline without a color target blends into no attachment.
		attachmentCount = 1 if inputs.has_color else 0,
		pAttachments    = &color_blend_attachment,
	}

	// The state that commands set is dynamic in every pipeline, so binding one keeps
	// what was set.
	dynamic_states := [?]vk.DynamicState{.VIEWPORT, .SCISSOR, .STENCIL_REFERENCE, .BLEND_CONSTANTS, .LINE_WIDTH}
	dynamic_state := vk.PipelineDynamicStateCreateInfo {
		sType             = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
		dynamicStateCount = len(dynamic_states) if inputs.dynamic_line_width else len(dynamic_states) - 1,
		pDynamicStates    = &dynamic_states[0],
	}

	shader_stages := [2]vk.PipelineShaderStageCreateInfo {
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.VERTEX}, module = inputs.vertex, pName = "main"},
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.FRAGMENT}, module = inputs.fragment, pName = "main"},
	}
	map_entry := vk.SpecializationMapEntry {
		size = size_of(u32),
	}
	specialization: vk.SpecializationInfo
	if mask, specialized := &inputs.uniforms.?; specialized {
		specialization = {
			mapEntryCount = 1,
			pMapEntries   = &map_entry,
			dataSize      = size_of(u32),
			pData         = mask,
		}
		for &stage in shader_stages {
			stage.pSpecializationInfo = &specialization
		}
	}
	create_info := vk.GraphicsPipelineCreateInfo {
		sType               = .GRAPHICS_PIPELINE_CREATE_INFO,
		stageCount          = len(shader_stages),
		pStages             = &shader_stages[0],
		pVertexInputState   = &vertex_input_state,
		pInputAssemblyState = &input_assembly_state,
		pViewportState      = &viewport_state,
		pRasterizationState = &raster_state,
		pMultisampleState   = &multisample_state,
		pDepthStencilState  = &depth_stencil_state,
		pColorBlendState    = &color_blend_state,
		pDynamicState       = &dynamic_state,
		layout              = layout,
		renderPass          = inputs.render_pass,
	}
	result := device.CreateGraphicsPipelines(device.handle, cache, 1, &create_info, nil, &pipeline)
	if result != .SUCCESS {
		return 0, vk_error(fmt.tprintf("%s pipeline", inputs.name), result)
	}
	return pipeline, nil
}

// The native pipeline of `desc`, which the caller destroys: the one that a job
// built, or a new one.
@(private = "file")
vulkan_gpu_create_vk_pipeline :: proc(
	self: ^Vulkan_Gpu,
	desc: ^mln_gfx.Pipeline_Desc,
) -> (
	pipeline: vk.Pipeline,
	err: mln_gfx.Gpu_Error,
) {
	built: bool
	if len(self.prepared_pipelines) > 0 {
		key := mln_gfx.pipeline_desc_to_key(desc^, context.temp_allocator)
		for &entry, index in self.prepared_pipelines {
			if !mln_gfx.pipeline_key_equal(&entry.key, &key) {
				continue
			}
			removed := entry
			ordered_remove(&self.prepared_pipelines, index)
			mln_gfx.pipeline_key_destroy(&removed.key)
			if result, ok := mln_gfx.prepared_take(removed.prepared); ok {
				// A build that failed fails again here, as without the job.
				built = result.err == nil
				pipeline = result.pipeline
				pipeline_result_destroy(&result)
			}
			break
		}
	}
	if !built {
		inputs := vulkan_gpu_pipeline_inputs(self, desc, context.temp_allocator) or_return
		vulkan := &self.device.shared.device
		pipeline = build_pipeline(vulkan, self.pipeline_cache, self.pipeline_layout, &inputs) or_return
	}
	name: string
	if shader := mln_gfx.slot_map_get(&self.shaders, desc.shader); shader != nil {
		name = shader.program.name
	}
	device_pipeline_cache_mark_dirty(&self.device.shared.pipeline_cache)
	device_set_debug_name(
		&self.device,
		.PIPELINE,
		u64(pipeline),
		strings.concatenate({name, "_pipeline"}, context.temp_allocator),
	)
	return pipeline, nil
}

@(private)
vulkan_gpu_create_pipeline :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Pipeline_Desc,
) -> (
	id: mln_gfx.Pipeline_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	shader := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	placeholder := len(shader.unused) > 0
	pipeline := vulkan_gpu_create_vk_pipeline(self, desc) or_return
	layouts := make([]^mln_gfx.Vertex_Buffer_Layout, len(desc.vertex_buffers), context.temp_allocator)
	for &layout, i in desc.vertex_buffers {
		layouts[i] = &layout
	}
	tags := mln_gfx.Pipeline_Tags {
		shader  = desc.shader,
		layout  = mln_gfx.layout_tags_tag(&self.layout_tags, desc.shader, layouts),
		targets = desc.targets,
	}
	made := Pipeline{pipeline, tags, placeholder}
	return mln_gfx.dependents_insert_pipeline(&self.dependents, &self.pipelines, desc.shader, made), nil
}

@(private)
vulkan_gpu_prepares_pipelines :: proc(gpu: ^mln_gfx.Gpu) -> bool {
	return true
}

// Builds the pipeline on the job's thread, which the `create_pipeline` of an equal
// `desc` takes.
@(private)
vulkan_gpu_prepare_pipeline :: proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pipeline_Desc) -> mln_gfx.Compile_Job {
	self := container_of(gpu, Vulkan_Gpu, "gpu")
	// The job's captures.
	Build_Work :: struct {
		// Borrowed: valid until the backend is destroyed, which waits for the job, or
		// drops it before it runs.
		device:    ^Vulkan_Device,
		cache:     vk.PipelineCache,
		layout:    vk.PipelineLayout,
		inputs:    Pipeline_Inputs, // Owned.
		allocator: runtime.Allocator,
	}
	run :: proc(work: ^Build_Work, out: ^Pipeline_Result) {
		pipeline, err := build_pipeline(work.device, work.cache, work.layout, &work.inputs)
		out^ = {
			pipeline  = pipeline,
			err       = mln_gfx.gpu_error_clone(err, work.allocator),
			allocator = work.allocator,
		}
	}
	release :: proc(work: ^Build_Work) {
		pipeline_inputs_destroy(&work.inputs)
	}
	inputs, err := vulkan_gpu_pipeline_inputs(self, desc, self.allocator)
	if err != nil {
		return {}
	}
	work := support.task_make(
		Build_Work{&self.device.shared.device, self.pipeline_cache, self.pipeline_layout, inputs, self.allocator},
		run,
		release,
		self.allocator,
	)
	prepared, job := mln_gfx.prepared_make(work, pipeline_result_destroy, self.allocator)
	key := mln_gfx.pipeline_desc_to_key(desc^, self.allocator)
	for &entry in self.prepared_pipelines {
		if mln_gfx.pipeline_key_equal(&entry.key, &key) {
			mln_gfx.pipeline_key_destroy(&key)
			vulkan_gpu_discard_prepared(self, &entry.prepared)
			entry.prepared = prepared
			return job
		}
	}
	append(&self.prepared_pipelines, Prepared_Pipeline{key, prepared})
	return job
}
