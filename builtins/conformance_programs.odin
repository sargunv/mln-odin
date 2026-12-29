package mln_builtins

// The programs that only the conformance cases draw with.

@(require) import mln_engine "mln:engine" // feature: gpu-conformance
@(require) import mln_gfx "mln:gfx" // feature: gpu-conformance

when FEATURE_GPU_CONFORMANCE {
	// For the backend conformance cases: quads whose vertex stage reads their
	// color from a texture, by texel. The renderer doesn't draw with it.
	programs_vertex_texel := mln_gfx.Program {
		name       = "VertexTexelShader",
		projection = .None,
		attributes = []mln_gfx.Attribute{{name = "pos_texel", format = .Short4}},
		textures   = []mln_gfx.Program_Texture{{name = "image", read = .Texels, stages = .Vertex}},
		sources    = mln_gfx.sources_make(
			wgsl = &wgsl_vertex_texel,
			msl = &msl_vertex_texel,
			hlsl = &hlsl_vertex_texel,
			glsl = &glsl_vertex_texel,
			glsl_es = &glsl_vertex_texel_es,
			spirv = #load("spirv/VertexTexelShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		),
	}

	// For the backend conformance cases: probes whose vertex stage reads a
	// height by the terrain's height rule, and whose fragment stage writes its
	// bits. The renderer doesn't draw with it.
	programs_terrain_probe := mln_gfx.Program {
		name       = "TerrainProbeShader",
		buffers    = []mln_gfx.Program_Buffer{mln_engine.terrain_surface},
		projection = .None,
		attributes = []mln_gfx.Attribute {
			// Where a probe draws, in clip x and y, then where it reads the
			// height, in tile units.
			{name = "pos", format = .Float4},
			// Where the probe reads its DEM: the scale and offset that map the
			// tile's uv to the DEM's (`uv * scale + offset`), then the DEM's
			// width in pixels, 0 for flat ground.
			{name = "dem_coords", format = .Float4},
		},
		textures   = []mln_gfx.Program_Texture {
			mln_gfx.PROGRAM_TEXTURE_UNUSED,
			mln_gfx.PROGRAM_TEXTURE_UNUSED,
			mln_engine.GROUND_DEM,
		},
		sources    = mln_gfx.sources_make(
			wgsl = &wgsl_terrain_probe,
			msl = &msl_terrain_probe,
			hlsl = &hlsl_terrain_probe,
			glsl = &glsl_terrain_probe,
			glsl_es = &glsl_terrain_probe_es,
			spirv = #load("spirv/TerrainProbeShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		),
	}

	// For the backend conformance cases: samples a depth texture with a hardware
	// comparison sampler and writes the comparison result to color.
	programs_depth_compare := mln_gfx.Program {
		name       = "DepthCompareShader",
		projection = .None,
		attributes = []mln_gfx.Attribute {
			// Clip xy, then shadow uv.
			{name = "pos_uv", format = .Float4},
		},
		textures   = []mln_gfx.Program_Texture{{name = "shadow", read = .Depth_Compare, stages = .Fragment}},
		sources    = mln_gfx.sources_make(
			wgsl = &wgsl_depth_compare,
			msl = &msl_depth_compare,
			hlsl = &hlsl_depth_compare,
			glsl = &glsl_depth_compare,
			glsl_es = &glsl_depth_compare_es,
			spirv = #load("spirv/DepthCompareShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		),
	}

}
