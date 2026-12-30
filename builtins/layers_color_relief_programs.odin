package mln_builtins

// The color reliefs' program.

@(require) import mln_engine "mln:engine" // feature: layer-color-relief
@(require) import mln_gfx "mln:gfx" // feature: layer-color-relief

when FEATURE_LAYER_COLOR_RELIEF {
	programs_color_relief := mln_gfx.Program {
		name             = "ColorReliefShader",
		buffers          = []mln_gfx.Program_Buffer {
			mln_gfx.program_buffer_storage(&color_relief_tile_props_ubo_block, "tilePropsVector", .Vertex),
			mln_gfx.program_buffer_uniform(&color_relief_evaluated_props_ubo_block, "props", 1, .Fragment),
		},
		paint_params     = mln_gfx.Stages.Fragment,
		projection       = .Per_Draw,
		clip_layer_depth = true,
		attributes       = []mln_gfx.Attribute{mln_engine.POS, TEXTURE_POS},
		textures         = []mln_gfx.Program_Texture {
			IMAGE,
			{name = "elevation_stops", read = .Unfiltered, stages = .Fragment},
			{name = "color_stops", stages = .Fragment},
		},
		sources          = mln_gfx.sources_make(
			wgsl = &wgsl_color_relief,
			msl = &msl_color_relief,
			hlsl = &hlsl_color_relief,
			glsl = &glsl_color_relief,
			glsl_es = &glsl_color_relief_es,
			spirv = #load("spirv/ColorReliefShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		),
	}

}
