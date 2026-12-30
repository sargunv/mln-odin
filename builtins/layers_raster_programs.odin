package mln_builtins

@(require) import mln_engine "mln:engine" // feature: layer-raster
@(require) import mln_gfx "mln:gfx" // feature: layer-raster

when FEATURE_LAYER_RASTER {
	// The define of the raster program's variants that crossfade with a parent
	// tile's image.
	@(private = "file")
	RASTER_FADE_DEFINE :: "RASTER_FADE"

	// The define of the raster program's variants that apply hue, saturation,
	// contrast, or brightness adjustments.
	@(private = "file")
	RASTER_COLOR_ADJUST_DEFINE :: "RASTER_COLOR_ADJUST"

	// The defines of the program's variants.
	// `port__layers__raster__layer__const_asserts` looks them up in the program.

	// The define of `programs_raster`'s crossfading variants.
	@(private)
	RASTER_FADE :: mln_gfx.Define(RASTER_FADE_DEFINE)

	// The define of `programs_raster`'s color-adjusting variants.
	@(private)
	RASTER_COLOR_ADJUST :: mln_gfx.Define(RASTER_COLOR_ADJUST_DEFINE)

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
			{name = "image1", stages = .Fragment, variants = RASTER_FADE_DEFINE},
		},
		defines          = []string{RASTER_FADE_DEFINE, RASTER_COLOR_ADJUST_DEFINE},
		sources          = mln_gfx.sources_make(
			wgsl = &wgsl_raster,
			msl = &msl_raster,
			hlsl = &hlsl_raster,
			glsl = &glsl_raster,
			glsl_es = &glsl_raster_es,
			spirv = #load("spirv/RasterShader.br") when mln_gfx.FEATURE_SPIRV else nil,
			defines = []string{RASTER_COLOR_ADJUST_DEFINE},
		),
	}
}
