package mln_backends_vulkan

// The private items that the tests in tests/unit reach.

// feature: testing
@(require) import mln_gfx "mln:gfx"

when FEATURE_TESTING {
	TESTING_Stages :: Stages
	TESTING_EXECUTION_MODEL_VERTEX :: EXECUTION_MODEL_VERTEX
	TESTING_EXECUTION_MODEL_FRAGMENT :: EXECUTION_MODEL_FRAGMENT

	// `stages_load`. A strong reference; release with `support.arc_release`. The
	// error lives in temp memory.
	testing_stages_load :: proc(key: ^mln_gfx.Shader_Key) -> (stages: ^TESTING_Stages, err: Maybe(string)) {
		return stages_load(key)
	}

	// `stages_unpack`. A strong reference; release with `support.arc_release`. The
	// error lives in temp memory.
	testing_stages_unpack :: proc(
		key: ^mln_gfx.Shader_Key,
		pack: []u8,
	) -> (
		stages: ^TESTING_Stages,
		err: Maybe(string),
	) {
		return stages_unpack(key, pack)
	}

	// `check_stage`. The error is static.
	testing_check_stage :: proc(words: []u32le, model: u32) -> (err: Maybe(string)) {
		return check_stage(words, model)
	}
}
