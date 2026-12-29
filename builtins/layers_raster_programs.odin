package mln_builtins

@(require) import mln_engine "mln:engine" // feature: layer-raster
@(require) import mln_gfx "mln:gfx" // feature: layer-raster

when FEATURE_LAYER_RASTER {
	programs_raster := mln_gfx.Program {
		name             = "RasterShader",
		buffers          = []mln_gfx.Program_Buffer {
			mln_gfx.program_buffer_storage(&raster_drawable_ubo_block, "drawableVector", .Vertex),
			mln_gfx.program_buffer_uniform(&raster_evaluated_props_ubo_block, "props", 0, .Both),
		},
		paint_params     = mln_gfx.Stages.Fragment,
		projection       = .Per_Draw,
		clip_layer_depth = true,
		attributes       = []mln_gfx.Attribute{mln_engine.POS, TEXTURE_POS},
		textures         = []mln_gfx.Program_Texture {
			{name = "image0", stages = .Fragment},
			{name = "image1", stages = .Fragment},
		},
		sources          = mln_gfx.sources_make(
			wgsl = &wgsl_raster,
			msl = &msl_raster,
			hlsl = &hlsl_raster,
			glsl = &glsl_raster,
			glsl_es = &glsl_raster_es,
			spirv = #load("spirv/RasterShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		),
	}
}
