package mln_backends_metal

// The private items that the tests in tests/unit reach.

// feature: testing
@(require) import mln_gfx "mln:gfx"

when FEATURE_TESTING && ODIN_OS == .Darwin {
	TESTING_Texture :: Texture
	TESTING_Resource :: Resource
	TESTING_Resource_Global_Index :: Resource_Global_Index
	TESTING_Resource_Buffer :: Resource_Buffer
	TESTING_Resource_Texture :: Resource_Texture
	TESTING_Resource_Sampler :: Resource_Sampler
	TESTING_Slot :: Slot
	// `metal_gpu_texture`. Borrowed: valid until the textures change.
	testing_metal_gpu_texture :: proc(
		self: ^Metal_Gpu,
		id: mln_gfx.Texture_Id,
	) -> (
		texture: ^TESTING_Texture,
		err: mln_gfx.Gpu_Error,
	) {
		return metal_gpu_texture(self, id)
	}

	// `shader_table`. Returns memory from `allocator`; free with
	// `shader_table_destroy`.
	testing_shader_table :: proc(
		key: ^mln_gfx.Shader_Key,
		has_fragment: bool,
		allocator := context.allocator,
	) -> Shader_Table {
		return shader_table(key, has_fragment, allocator)
	}

	// `blocks`.
	testing_blocks :: proc(
		program: ^mln_gfx.Program,
		allocator := context.allocator,
	) -> (
		out: string,
		err: mln_gfx.Gpu_Error,
	) {
		return blocks(program, allocator)
	}

	// `vertex_input`.
	testing_vertex_input :: proc(program: ^mln_gfx.Program, allocator := context.allocator) -> string {
		return vertex_input(program, allocator)
	}

	// `parameters`.
	testing_parameters :: proc(
		program: ^mln_gfx.Program,
		stage: mln_gfx.Stage,
		allocator := context.allocator,
	) -> string {
		return parameters(program, stage, allocator)
	}

	// `compose`.
	testing_compose :: proc(
		source: ^mln_gfx.Msl_Source,
		program: ^mln_gfx.Program,
		allocator := context.allocator,
	) -> (
		text: string,
		err: mln_gfx.Gpu_Error,
	) {
		return compose(source, program, allocator)
	}

	// `first_vertex_buffer`.
	testing_first_vertex_buffer :: proc(program: ^mln_gfx.Program) -> (index: int, ok: bool) {
		return first_vertex_buffer(program)
	}
}
