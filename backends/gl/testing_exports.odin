package mln_backends_gl

// The private items that the tests in tests/unit reach.

// feature: testing
@(require) import mln_gfx "mln:gfx"

when FEATURE_TESTING {
	TESTING_Uniform_Block_Info :: Uniform_Block_Info

	// `compose`.
	testing_compose :: proc(
		source: ^mln_gfx.Glsl_Es_Source,
		key: ^mln_gfx.Shader_Key,
		stage: mln_gfx.Stage,
		header: string,
		alignment: int,
		packed: bool,
		allocator := context.allocator,
	) -> (
		text: string,
		err: Maybe(string),
	) {
		return compose(source, key, stage, header, alignment, packed, allocator)
	}

	// `uniform_block`.
	testing_uniform_block :: proc(
		program: ^mln_gfx.Program,
		name: string,
		alignment: int,
		packed: bool,
	) -> (
		info: TESTING_Uniform_Block_Info,
		ok: bool,
	) {
		return uniform_block(program, name, alignment, packed)
	}

	// `element_array_is_window`.
	testing_is_window :: proc(info: TESTING_Uniform_Block_Info) -> bool {
		return element_array_is_window(info.elements)
	}
}
