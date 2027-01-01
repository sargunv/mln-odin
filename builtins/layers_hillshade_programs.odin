package mln_builtins

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// Not written after start.
programs_hillshade := mln_gfx.Program {
	name             = "HillshadeShader",
	buffers          = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_storage(&hillshade_tile_props_ubo_block, "tilePropsVector", .Fragment),
		mln_gfx.program_buffer_uniform(&hillshade_evaluated_props_ubo_block, "props", 0, .Fragment),
	},
	paint_params     = mln_gfx.Stages.Fragment,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = []mln_gfx.Attribute{mln_engine.POS, TEXTURE_POS},
	textures         = []mln_gfx.Program_Texture{IMAGE},
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_hillshade,
		msl = &msl_hillshade,
		hlsl = &hlsl_hillshade,
		glsl = &glsl_hillshade,
		glsl_es = &glsl_hillshade_es,
		spirv = #load("spirv/HillshadeShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// Not written after start.
programs_hillshade_prepare := mln_gfx.Program {
	name       = "HillshadePrepareShader",
	buffers    = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_draw_uniform(&hillshade_prepare_drawable_ubo_block, "drawable", .Vertex),
		mln_gfx.program_buffer_draw_uniform(&hillshade_prepare_tile_props_ubo_block, "tileProps", .Both),
	},
	projection = .None,
	attributes = []mln_gfx.Attribute{mln_engine.POS, TEXTURE_POS},
	textures   = []mln_gfx.Program_Texture{IMAGE},
	sources    = mln_gfx.sources_make(
		wgsl = &wgsl_hillshade_prepare,
		msl = &msl_hillshade_prepare,
		hlsl = &hlsl_hillshade_prepare,
		glsl = &glsl_hillshade_prepare,
		glsl_es = &glsl_hillshade_prepare_es,
		spirv = #load("spirv/HillshadePrepareShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// The define for the standard method, by which `programs_terrain_hillshade` leaves
// out the others: a phone's GPU keeps registers for what a shader could call.
HILLSHADE_STANDARD_DEFINE :: "HILLSHADE_STANDARD"

// Terrain surface shader that shades a viewport-lit hillshade drape holding
// premultiplied slope vectors with per-frame bearing-rotated lights, and
// composites it with the plain drapes under and over it. Not written after start.
programs_terrain_hillshade := mln_gfx.Program {
	name         = "TerrainHillshadeShader",
	buffers      = []mln_gfx.Program_Buffer {
		mln_engine.terrain_drawable,
		mln_gfx.program_buffer_vertex_only(
			mln_gfx.program_buffer_storage(&hillshade_tile_props_ubo_block, "lightVector", .Fragment),
		),
		mln_engine.terrain_surface_both,
		mln_gfx.program_buffer_uniform(&hillshade_evaluated_props_ubo_block, "props", 1, .Fragment),
	},
	paint_params = mln_engine.programs_terrain.paint_params,
	projection   = .Per_Draw,
	attributes   = mln_engine.programs_terrain.attributes,
	textures     = mln_engine.terrain_composite_textures[:],
	defines      = []string{mln_engine.SHADOWS_DEFINE, mln_engine.LIGHTING_DEFINE, HILLSHADE_STANDARD_DEFINE},
	sources      = mln_gfx.sources_make(
		wgsl = wgsl_terrain_hillshade(),
		msl = msl_terrain_hillshade(),
		hlsl = hlsl_terrain_hillshade(),
		glsl = glsl_terrain_hillshade(),
		glsl_es = &glsl_terrain_hillshade_es,
		spirv = #load("spirv/TerrainHillshadeShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = []string{mln_engine.LIGHTING_DEFINE, HILLSHADE_STANDARD_DEFINE},
	),
}
