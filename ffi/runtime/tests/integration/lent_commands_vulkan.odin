#+test
#+private file
package mln_ffi_runtime_tests_integration

// The host that draws the quad with the Vulkan commands that a frame lends it.

@(require) import "core:fmt" // feature: vulkan
@(require) import "core:sync" // feature: vulkan
@(require) import "core:testing" // feature: vulkan
@(require) import mln_vulkan "mln:backends/vulkan" // feature: vulkan
@(require) import mln_runtime "mln:ffi/runtime" // feature: vulkan
@(require) import "mln:support" // feature: vulkan
@(require) import "mln:support/testkit" // feature: vulkan
@(require) import vk "vendor:vulkan" // feature: vulkan

when mln_runtime.HAS_VULKAN {
	// The quad's corners in clip space, the middle half of the frame: what
	// `glslc -O --target-env=vulkan1.0` makes of
	//
	//     #version 450
	//     void main() {
	//         const vec2 corners[6] = vec2[6](vec2(-0.5, -0.5), vec2(0.5, -0.5), vec2(-0.5, 0.5),
	//                                         vec2(-0.5, 0.5), vec2(0.5, -0.5), vec2(0.5, 0.5));
	//         gl_Position = vec4(corners[gl_VertexIndex], 0.0, 1.0);
	//     }
	@(rodata)
	QUAD_VERTEX_SPIRV := [?]u32 {
		0x07230203,
		0x00010000,
		0x000d000b,
		0x00000029,
		0x00000000,
		0x00020011,
		0x00000001,
		0x0006000b,
		0x00000001,
		0x4c534c47,
		0x6474732e,
		0x3035342e,
		0x00000000,
		0x0003000e,
		0x00000000,
		0x00000001,
		0x0007000f,
		0x00000000,
		0x00000004,
		0x6e69616d,
		0x00000000,
		0x0000000d,
		0x0000001b,
		0x00030047,
		0x0000000b,
		0x00000002,
		0x00050048,
		0x0000000b,
		0x00000000,
		0x0000000b,
		0x00000000,
		0x00050048,
		0x0000000b,
		0x00000001,
		0x0000000b,
		0x00000001,
		0x00050048,
		0x0000000b,
		0x00000002,
		0x0000000b,
		0x00000003,
		0x00050048,
		0x0000000b,
		0x00000003,
		0x0000000b,
		0x00000004,
		0x00040047,
		0x0000001b,
		0x0000000b,
		0x0000002a,
		0x00020013,
		0x00000002,
		0x00030021,
		0x00000003,
		0x00000002,
		0x00030016,
		0x00000006,
		0x00000020,
		0x00040017,
		0x00000007,
		0x00000006,
		0x00000004,
		0x00040015,
		0x00000008,
		0x00000020,
		0x00000000,
		0x0004002b,
		0x00000008,
		0x00000009,
		0x00000001,
		0x0004001c,
		0x0000000a,
		0x00000006,
		0x00000009,
		0x0006001e,
		0x0000000b,
		0x00000007,
		0x00000006,
		0x0000000a,
		0x0000000a,
		0x00040020,
		0x0000000c,
		0x00000003,
		0x0000000b,
		0x0004003b,
		0x0000000c,
		0x0000000d,
		0x00000003,
		0x00040015,
		0x0000000e,
		0x00000020,
		0x00000001,
		0x0004002b,
		0x0000000e,
		0x0000000f,
		0x00000000,
		0x00040017,
		0x00000010,
		0x00000006,
		0x00000002,
		0x0004002b,
		0x00000008,
		0x00000011,
		0x00000006,
		0x0004001c,
		0x00000012,
		0x00000010,
		0x00000011,
		0x0004002b,
		0x00000006,
		0x00000013,
		0xbf000000,
		0x0005002c,
		0x00000010,
		0x00000014,
		0x00000013,
		0x00000013,
		0x0004002b,
		0x00000006,
		0x00000015,
		0x3f000000,
		0x0005002c,
		0x00000010,
		0x00000016,
		0x00000015,
		0x00000013,
		0x0005002c,
		0x00000010,
		0x00000017,
		0x00000013,
		0x00000015,
		0x0005002c,
		0x00000010,
		0x00000018,
		0x00000015,
		0x00000015,
		0x0009002c,
		0x00000012,
		0x00000019,
		0x00000014,
		0x00000016,
		0x00000017,
		0x00000017,
		0x00000016,
		0x00000018,
		0x00040020,
		0x0000001a,
		0x00000001,
		0x0000000e,
		0x0004003b,
		0x0000001a,
		0x0000001b,
		0x00000001,
		0x00040020,
		0x0000001d,
		0x00000007,
		0x00000012,
		0x00040020,
		0x0000001f,
		0x00000007,
		0x00000010,
		0x0004002b,
		0x00000006,
		0x00000022,
		0x00000000,
		0x0004002b,
		0x00000006,
		0x00000023,
		0x3f800000,
		0x00040020,
		0x00000027,
		0x00000003,
		0x00000007,
		0x00050036,
		0x00000002,
		0x00000004,
		0x00000000,
		0x00000003,
		0x000200f8,
		0x00000005,
		0x0004003b,
		0x0000001d,
		0x0000001e,
		0x00000007,
		0x0004003d,
		0x0000000e,
		0x0000001c,
		0x0000001b,
		0x0003003e,
		0x0000001e,
		0x00000019,
		0x00050041,
		0x0000001f,
		0x00000020,
		0x0000001e,
		0x0000001c,
		0x0004003d,
		0x00000010,
		0x00000021,
		0x00000020,
		0x00050051,
		0x00000006,
		0x00000024,
		0x00000021,
		0x00000000,
		0x00050051,
		0x00000006,
		0x00000025,
		0x00000021,
		0x00000001,
		0x00070050,
		0x00000007,
		0x00000026,
		0x00000024,
		0x00000025,
		0x00000022,
		0x00000023,
		0x00050041,
		0x00000027,
		0x00000028,
		0x0000000d,
		0x0000000f,
		0x0003003e,
		0x00000028,
		0x00000026,
		0x000100fd,
		0x00010038,
	}

	// Green: what it makes of
	//
	//     #version 450
	//     layout(location = 0) out vec4 color;
	//     void main() { color = vec4(0.0, 1.0, 0.0, 1.0); }
	@(rodata)
	QUAD_FRAGMENT_SPIRV := [?]u32 {
		0x07230203,
		0x00010000,
		0x000d000b,
		0x0000000d,
		0x00000000,
		0x00020011,
		0x00000001,
		0x0006000b,
		0x00000001,
		0x4c534c47,
		0x6474732e,
		0x3035342e,
		0x00000000,
		0x0003000e,
		0x00000000,
		0x00000001,
		0x0006000f,
		0x00000004,
		0x00000004,
		0x6e69616d,
		0x00000000,
		0x00000009,
		0x00030010,
		0x00000004,
		0x00000007,
		0x00040047,
		0x00000009,
		0x0000001e,
		0x00000000,
		0x00020013,
		0x00000002,
		0x00030021,
		0x00000003,
		0x00000002,
		0x00030016,
		0x00000006,
		0x00000020,
		0x00040017,
		0x00000007,
		0x00000006,
		0x00000004,
		0x00040020,
		0x00000008,
		0x00000003,
		0x00000007,
		0x0004003b,
		0x00000008,
		0x00000009,
		0x00000003,
		0x0004002b,
		0x00000006,
		0x0000000a,
		0x00000000,
		0x0004002b,
		0x00000006,
		0x0000000b,
		0x3f800000,
		0x0007002c,
		0x00000007,
		0x0000000c,
		0x0000000a,
		0x0000000b,
		0x0000000a,
		0x0000000b,
		0x00050036,
		0x00000002,
		0x00000004,
		0x00000000,
		0x00000003,
		0x000200f8,
		0x00000005,
		0x0003003e,
		0x00000009,
		0x0000000c,
		0x000100fd,
		0x00010038,
	}

	// The host's objects, made on the session's device.
	Objects :: struct {
		device:      mln_vulkan.Vulkan_Device,
		vertex:      vk.ShaderModule,
		fragment:    vk.ShaderModule,
		layout:      vk.PipelineLayout,
		pipeline:    vk.Pipeline,
		render_pass: vk.RenderPass, // Borrowed: the session's.
	}

	Vulkan_Quad_Host :: struct {
		using arc:     support.Arc,
		lending_host:  Lending_Host,
		calls:         ^Calls, // Strong.
		objects_mutex: sync.Mutex,
		objects:       Maybe(Objects), // guarded by objects_mutex. Owned until `deinitialize`.
	}

	@(rodata)
	vulkan_quad_host_vtable := Lending_Host_VTable {
		prerender    = vulkan_quad_host_prerender,
		render       = vulkan_quad_host_render,
		deinitialize = vulkan_quad_host_deinitialize,
	}

	expect_success :: proc(result: vk.Result, loc := #caller_location) {
		fmt.assertf(result == .SUCCESS, "Vulkan: %v", result, loc = loc)
	}

	shader_module :: proc(device: ^mln_vulkan.Vulkan_Device, words: []u32) -> (module: vk.ShaderModule) {
		info := vk.ShaderModuleCreateInfo {
			sType    = .SHADER_MODULE_CREATE_INFO,
			codeSize = len(words) * size_of(u32),
			pCode    = raw_data(words),
		}
		expect_success(device.CreateShaderModule(device.handle, &info, nil, &module))
		return module
	}

	// The objects go in `vulkan_quad_host_deinitialize`.
	make_ :: proc(pass: ^mln_vulkan.Custom_Layer_Pass) -> (objects: Objects) {
		device := mln_vulkan.testing_vulkan_device(pass.device.get_device_proc_addr, pass.device.device)
		objects.device = device
		objects.render_pass = pass.render_pass
		objects.vertex = shader_module(&device, QUAD_VERTEX_SPIRV[:])
		objects.fragment = shader_module(&device, QUAD_FRAGMENT_SPIRV[:])
		layout_info := vk.PipelineLayoutCreateInfo {
			sType = .PIPELINE_LAYOUT_CREATE_INFO,
		}
		expect_success(device.CreatePipelineLayout(device.handle, &layout_info, nil, &objects.layout))
		stages := [2]vk.PipelineShaderStageCreateInfo {
			{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.VERTEX}, module = objects.vertex, pName = "main"},
			{
				sType = .PIPELINE_SHADER_STAGE_CREATE_INFO,
				stage = {.FRAGMENT},
				module = objects.fragment,
				pName = "main",
			},
		}
		vertex_input := vk.PipelineVertexInputStateCreateInfo {
			sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
		}
		input_assembly := vk.PipelineInputAssemblyStateCreateInfo {
			sType    = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
			topology = .TRIANGLE_LIST,
		}
		viewport := vk.PipelineViewportStateCreateInfo {
			sType         = .PIPELINE_VIEWPORT_STATE_CREATE_INFO,
			viewportCount = 1,
			scissorCount  = 1,
		}
		rasterization := vk.PipelineRasterizationStateCreateInfo {
			sType       = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
			polygonMode = .FILL,
			lineWidth   = 1,
		}
		multisample := vk.PipelineMultisampleStateCreateInfo {
			sType                = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
			rasterizationSamples = pass.samples,
		}
		depth_stencil := vk.PipelineDepthStencilStateCreateInfo {
			sType = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
		}
		attachment := vk.PipelineColorBlendAttachmentState {
			colorWriteMask = {.R, .G, .B, .A},
		}
		blend := vk.PipelineColorBlendStateCreateInfo {
			sType           = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
			attachmentCount = 1,
			pAttachments    = &attachment,
		}
		dynamic_states := [2]vk.DynamicState{.VIEWPORT, .SCISSOR}
		dynamic_ := vk.PipelineDynamicStateCreateInfo {
			sType             = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
			dynamicStateCount = len(dynamic_states),
			pDynamicStates    = &dynamic_states[0],
		}
		info := vk.GraphicsPipelineCreateInfo {
			sType               = .GRAPHICS_PIPELINE_CREATE_INFO,
			stageCount          = len(stages),
			pStages             = &stages[0],
			pVertexInputState   = &vertex_input,
			pInputAssemblyState = &input_assembly,
			pViewportState      = &viewport,
			pRasterizationState = &rasterization,
			pMultisampleState   = &multisample,
			pDepthStencilState  = &depth_stencil,
			pColorBlendState    = &blend,
			pDynamicState       = &dynamic_,
			layout              = objects.layout,
			renderPass          = pass.render_pass,
			subpass             = pass.subpass,
		}
		expect_success(device.CreateGraphicsPipelines(device.handle, 0, 1, &info, nil, &objects.pipeline))
		return objects
	}

	vulkan_quad_host_prerender :: proc(lending_host: ^Lending_Host, parameters: ^Prerender_Parameters) {
		encoder, ok := &parameters.encoder.(mln_vulkan.Custom_Layer_Encoder)
		fmt.assertf(ok, "a Vulkan encoder")
		fmt.assertf(encoder.command_buffer != nil, "an open command buffer")
		calls_prerender(container_of(lending_host, Vulkan_Quad_Host, "lending_host").calls, parameters)
	}

	vulkan_quad_host_render :: proc(lending_host: ^Lending_Host, parameters: ^Render_Parameters) {
		self := container_of(lending_host, Vulkan_Quad_Host, "lending_host")
		calls_render(self.calls, parameters)
		pass, ok := &parameters.pass.(mln_vulkan.Custom_Layer_Pass)
		fmt.assertf(ok, "a Vulkan pass")
		sync.guard(&self.objects_mutex)
		if self.objects == nil {
			self.objects = make_(pass)
		}
		objects := &self.objects.?
		fmt.assertf(objects.render_pass == pass.render_pass, "another render pass")
		device := &objects.device
		device.CmdBindPipeline(pass.command_buffer, .GRAPHICS, objects.pipeline)
		viewport := vk.Viewport {
			width    = f32(pass.extent.width),
			height   = f32(pass.extent.height),
			maxDepth = 1,
		}
		device.CmdSetViewport(pass.command_buffer, 0, 1, &viewport)
		scissor := vk.Rect2D {
			extent = pass.extent,
		}
		device.CmdSetScissor(pass.command_buffer, 0, 1, &scissor)
		device.CmdDraw(pass.command_buffer, 6, 1, 0, 0)
	}

	// The GPU no longer uses the objects.
	vulkan_quad_host_deinitialize :: proc(lending_host: ^Lending_Host) {
		self := container_of(lending_host, Vulkan_Quad_Host, "lending_host")
		taken: Maybe(Objects)
		if sync.guard(&self.objects_mutex) {
			taken = self.objects
			self.objects = nil
		}
		if objects, ok := &taken.?; ok {
			device := &objects.device
			device.DestroyPipeline(device.handle, objects.pipeline, nil)
			device.DestroyPipelineLayout(device.handle, objects.layout, nil)
			device.DestroyShaderModule(device.handle, objects.vertex, nil)
			device.DestroyShaderModule(device.handle, objects.fragment, nil)
		}
		calls_add(&self.calls.deinitializations)
	}

	@(test)
	lent_commands__vulkan__a_quad_draws_at_its_place_among_the_layers :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		check(t, .Vulkan, proc() -> (host: ^Lending_Host, calls: ^Calls) {
			allocator := support.process_allocator()
			calls = support.arc_create(Calls{}, allocator)
			made := support.arc_create(
				Vulkan_Quad_Host{calls = support.arc_clone(calls)},
				proc(self: ^Vulkan_Quad_Host) {support.arc_release(self.calls)},
				allocator,
			)
			made.lending_host = {
				owner  = &made.arc,
				vtable = &vulkan_quad_host_vtable,
			}
			return &made.lending_host, calls
		})
	}
}
