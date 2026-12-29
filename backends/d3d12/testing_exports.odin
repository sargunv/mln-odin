package mln_backends_d3d12

// The private items that the tests in tests/unit reach.

// feature: testing
@(require) import mln_gfx "mln:gfx"

when FEATURE_TESTING {
	// `compose`.
	testing_compose :: proc(
		key: ^mln_gfx.Shader_Key,
		stage: mln_gfx.Stage,
		source: ^mln_gfx.Hlsl_Source,
		allocator := context.allocator,
	) -> (
		text: string,
		err: Maybe(string),
	) {
		return compose(key, stage, source, allocator)
	}

	// `uses_draw_offsets`.
	testing_uses_draw_offsets :: proc(sources: []string) -> bool {
		return uses_draw_offsets(sources)
	}
}

when FEATURE_TESTING && ODIN_OS == .Windows {
	TESTING_Dxc_Provider :: Dxc_Provider
	TESTING_Dxc_Provider_Unavailable :: Dxc_Provider_Unavailable

	// `compile_program`. Returns memory from `allocator`; free it with
	// `testing_compiled_program_destroy`.
	testing_compile_program :: proc(
		key: ^mln_gfx.Shader_Key,
		source: ^mln_gfx.Hlsl_Source,
		dxc_versions: []u8,
		cache: ^mln_gfx.Disk_Cache,
		provider: ^TESTING_Dxc_Provider,
		allocator := context.allocator,
	) -> (
		compiled: Compiled_Program,
		err: Maybe(string),
	) {
		return compile_program(key, source, dxc_versions, cache, provider, allocator)
	}

	// Frees what `testing_compile_program` returned.
	testing_compiled_program_destroy :: proc(self: ^Compiled_Program, allocator := context.allocator) {
		delete(self.vertex, allocator)
		delete(self.fragment, allocator)
	}

	// `shader_compiler_prepare`.
	testing_shader_compiler_prepare :: proc(self: ^Shader_Compiler, key: ^mln_gfx.Shader_Key) -> mln_gfx.Compile_Job {
		return shader_compiler_prepare(self, key)
	}

	// `module_directory`.
	testing_module_directory :: proc(allocator := context.allocator) -> (directory: []u16, ok: bool) {
		return module_directory(allocator)
	}
}
