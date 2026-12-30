package mln_backends_d3d12

import "core:fmt"
import win32 "core:sys/windows"
import mln_gfx "mln:gfx"
import "mln:support"
import "vendor:directx/d3d12"

// The shaders and pipelines of a `D3d12_Gpu`, and the pipeline states of a `Device`.

@(private)
d3d12_gpu_prepares_shaders :: proc(gpu: ^mln_gfx.Gpu) -> bool {
	return true
}

// Compiles the program to DXIL on the job's thread, into the process's programs
// (`shader_compiler_compile`).
@(private)
d3d12_gpu_prepare_shader :: proc(gpu: ^mln_gfx.Gpu, key: ^mln_gfx.Shader_Key) -> mln_gfx.Compile_Job {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	return shader_compiler_prepare(&self.compiler, key)
}

@(private)
d3d12_gpu_create_shader :: proc(
	gpu: ^mln_gfx.Gpu,
	key: ^mln_gfx.Shader_Key,
) -> (
	id: mln_gfx.Shader_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	declared := key.program
	shader := Shader {
		key      = mln_gfx.shader_key_clone(key),
		program  = shader_compiler_compile(&self.compiler, key) or_return,
		reads    = make([dynamic]mln_gfx.Shader_Binding, self.allocator),
		buffers  = make([dynamic]Shader_Buffer, self.allocator),
		textures = make([dynamic]mln_gfx.Texture_Slot, self.allocator),
	}
	defer if err != nil {
		shader_destroy(&shader)
	}
	buffers := mln_gfx.shader_key_buffers(key)
	for buffer in mln_gfx.shader_key_buffers_next(&buffers) {
		buffer := buffer
		set, binding, bound := mln_gfx.buffer_binding(buffer)
		parameter: u32
		view: View
		if bound {
			parameter, view, bound = buffer_parameter(set, binding)
		}
		if !bound {
			text := fmt.tprintf("%s: no root parameter for %s", declared.name, buffer.name)
			return {}, mln_gfx.Gpu_Error_Invalid(text)
		}
		min_size := u64(mln_gfx.program_buffer_min_size(&buffer))
		append(&shader.reads, mln_gfx.Shader_Binding_Buffer{buffer.id, min_size})
		append(&shader.buffers, Shader_Buffer{buffer.id, parameter, view})
	}
	textures := mln_gfx.shader_key_textures(key)
	for slot in mln_gfx.shader_key_textures_next(&textures) {
		compares := mln_gfx.program_is_depth_compare(declared, slot)
		append(&shader.reads, mln_gfx.Shader_Binding_Texture{slot, compares})
		append(&shader.textures, slot)
	}
	return mln_gfx.slot_map_insert(&self.shaders, shader), nil
}

@(private)
d3d12_gpu_create_pipeline :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Pipeline_Desc,
) -> (
	id: mln_gfx.Pipeline_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	shader := mln_gfx.slot_map_require(&self.shaders, desc.shader) or_return
	_, drawn, draws := topology(desc.state.primitive)
	if !draws {
		return {}, unsupported_primitives(desc.state.primitive)
	}
	key := pipeline_state_key_make(&shader.key, desc, self.allocator)
	defer pipeline_state_key_destroy(&key)
	state := device_pipeline(&self.device, &key, shader.program) or_return
	layouts := make([]^mln_gfx.Vertex_Buffer_Layout, len(desc.vertex_buffers), context.temp_allocator)
	for &layout, i in desc.vertex_buffers {
		layouts[i] = &layout
	}
	pipeline := Pipeline {
		state = state,
		topology = drawn,
		reads_draw_offsets = shader.program.reads_draw_offsets,
		tags = {
			shader = desc.shader,
			layout = mln_gfx.layout_tags_tag(&self.layout_tags, desc.shader, layouts),
			targets = desc.targets,
		},
	}
	return mln_gfx.dependents_insert_pipeline(&self.dependents, &self.pipelines, desc.shader, pipeline), nil
}

@(private = "file")
unsupported_primitives :: proc(mode: mln_gfx.Draw_Mode_Type) -> mln_gfx.Gpu_Error {
	return mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("%s primitives", mln_gfx.draw_mode_type_debug_names[mode]))
}

@(private)
d3d12_gpu_prepares_pipelines :: proc(gpu: ^mln_gfx.Gpu) -> bool {
	return true
}

// Creates the pipeline state on the job's thread into the device's (`device_pipeline`),
// which the `create_pipeline` of an equal `desc` takes.
@(private)
d3d12_gpu_prepare_pipeline :: proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pipeline_Desc) -> mln_gfx.Compile_Job {
	self := container_of(gpu, D3d12_Gpu, "gpu")
	shader := mln_gfx.slot_map_get(&self.shaders, desc.shader)
	if shader == nil {
		return {}
	}
	if _, _, draws := topology(desc.state.primitive); !draws {
		return {}
	}
	// The job's captures.
	Work :: struct {
		device:  Device, // Owned.
		program: ^Compiled_Program, // Strong.
		key:     Pipeline_State_Key, // Owned.
	}
	run :: proc(work: ^Work) {
		// A creation that fails here fails again in `create_pipeline`.
		_, _ = device_pipeline(&work.device, &work.key, work.program)
	}
	release :: proc(work: ^Work) {
		pipeline_state_key_destroy(&work.key)
		support.arc_release(work.program)
		device_destroy(&work.device)
	}
	key := pipeline_state_key_make(&shader.key, desc, self.allocator)
	if device_has_pipeline(&self.device, &key) {
		pipeline_state_key_destroy(&key)
		return {}
	}
	work := Work{device_clone(&self.device), support.arc_clone(shader.program), key}
	return support.job_make(work, run, release, self.allocator)
}

// A pipeline state of `program` for `desc`, with the device's root signature: a new
// reference.
@(private)
create_pipeline_state :: proc(
	device: ^Device,
	program: ^Compiled_Program,
	desc: ^mln_gfx.Pipeline_Key,
) -> (
	state: ^d3d12.IPipelineState,
	err: mln_gfx.Gpu_Error,
) {
	declared := program.program
	kind, _, draws := topology(desc.state.primitive)
	if !draws {
		return nil, unsupported_primitives(desc.state.primitive)
	}
	elements := make([dynamic]d3d12.INPUT_ELEMENT_DESC, context.temp_allocator)
	for &layout, slot in desc.vertex_buffers {
		class, rate := d3d12.INPUT_CLASSIFICATION.PER_VERTEX_DATA, u32(0)
		if layout.step == .Instance {
			class, rate = .PER_INSTANCE_DATA, 1
		}
		for attribute in layout.attributes {
			format := VERTEX_FORMATS[attribute.format]
			if format == .UNKNOWN {
				name := mln_gfx.attribute_data_type_debug_names[attribute.format]
				return nil, mln_gfx.Gpu_Error_Unsupported(fmt.tprintf("vertex attribute format %s", name))
			}
			step, _, found := mln_gfx.program_attribute_at(declared, int(attribute.location))
			if !found || step != layout.step {
				text := fmt.tprintf(
					"%s has no %s attribute at %d",
					declared.name,
					mln_gfx.vertex_step_debug_names[layout.step],
					attribute.location,
				)
				return nil, mln_gfx.Gpu_Error_Invalid(text)
			}
			append(
				&elements,
				d3d12.INPUT_ELEMENT_DESC {
					// The vertex shader names a vertex input of location N `LOC`N.
					SemanticName         = "LOC",
					SemanticIndex        = attribute.location,
					Format               = format,
					InputSlot            = u32(slot),
					AlignedByteOffset    = attribute.offset,
					InputSlotClass       = class,
					InstanceDataStepRate = rate,
				},
			)
		}
	}
	bytecode :: proc(code: []u8) -> d3d12.SHADER_BYTECODE {
		return {raw_data(code), d3d12.SIZE_T(len(code))}
	}
	depth_format, has_depth := desc.targets.depth_stencil.?
	pso := d3d12.GRAPHICS_PIPELINE_STATE_DESC {
		pRootSignature = device.shared.root_signature,
		VS = bytecode(program.vertex),
		PS = bytecode(program.fragment),
		BlendState = blend_desc(&desc.state),
		SampleMask = max(u32),
		RasterizerState = rasterizer_desc(&desc.state, desc.targets.sample_count > 1),
		DepthStencilState = depth_stencil_desc(&desc.state, has_depth),
		InputLayout = {raw_data(elements), u32(len(elements))},
		PrimitiveTopologyType = kind,
		SampleDesc = {Count = max(u32(desc.targets.sample_count), 1)},
	}
	if color, has_color := desc.targets.color.?; has_color {
		pso.NumRenderTargets = 1
		pso.RTVFormats[0] = TEXTURE_FORMATS[color]
	}
	if has_depth {
		pso.DSVFormat = TEXTURE_FORMATS[depth_format]
	}
	code := device_device(device)->CreateGraphicsPipelineState(&pso, d3d12.IPipelineState_UUID, (^rawptr)(&state))
	if code < 0 {
		text := fmt.tprintf("%s: CreateGraphicsPipelineState: %s", declared.name, hresult_text(code))
		return nil, memory_or_invalid(code, text)
	}
	return state, nil
}

// The error of a call that failed with `code`, which says whether memory ran out.
@(private = "file")
memory_or_invalid :: proc(code: win32.HRESULT, text: string) -> mln_gfx.Gpu_Error {
	if u32(code) == win32.E_OUTOFMEMORY {
		return mln_gfx.Gpu_Error_Out_Of_Memory(text)
	}
	return mln_gfx.Gpu_Error_Invalid(text)
}
