package mln_builtins

// The backgrounds' programs.

@(require) import mln_engine "mln:engine" // feature: layer-background
@(require) import mln_gfx "mln:gfx" // feature: layer-background

when FEATURE_LAYER_BACKGROUND {
	// Not written after start.
	@(private = "file")
	background_buffers := [?]mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_uniform(&background_props_ubo_block, "props", 0, .Fragment),
	}

	// Not written after start.
	@(private = "file")
	background_pattern_buffers := [?]mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_storage(&background_pattern_drawable_ubo_block, "drawableVector", .Vertex),
		mln_gfx.program_buffer_uniform(&background_pattern_props_ubo_block, "props", 0, .Both),
	}

	programs_background := mln_gfx.Program {
		name             = "BackgroundShader",
		buffers          = background_buffers[:],
		paint_params     = mln_gfx.Stages.Fragment,
		projection       = .Per_Draw,
		clip_layer_depth = true,
		attributes       = []mln_gfx.Attribute{mln_engine.POS},
		sources          = mln_gfx.sources_make(
			wgsl = &wgsl_background,
			msl = &msl_background,
			hlsl = &hlsl_background,
			glsl = &glsl_background,
			glsl_es = &glsl_background_es,
			spirv = #load("spirv/BackgroundShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		),
	}

	programs_background_pattern := mln_gfx.Program {
		name             = "BackgroundPatternShader",
		buffers          = background_pattern_buffers[:],
		paint_params     = mln_gfx.Stages.Fragment,
		projection       = .Per_Draw,
		clip_layer_depth = true,
		attributes       = []mln_gfx.Attribute{mln_engine.POS},
		textures         = []mln_gfx.Program_Texture{IMAGE},
		sources          = mln_gfx.sources_make(
			wgsl = &wgsl_background_pattern,
			msl = &msl_background_pattern,
			hlsl = &hlsl_background_pattern,
			glsl = &glsl_background_pattern,
			glsl_es = &glsl_background_pattern_es,
			spirv = #load("spirv/BackgroundPatternShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		),
	}

}
