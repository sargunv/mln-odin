package mln_engine

import mln_gfx "mln:gfx"

// Shadow shader constants and engine programs.

// Shader define enabling shadow map sampling in shadow-receiving programs.
SHADOWS_DEFINE :: "SHADOWS"

// The frame's hardware depth-compare shadow map, bound when `SHADOWS_DEFINE`
// is active.
//
// Written out, so that it is a constant.
SHADOW_MAP :: mln_gfx.Program_Texture {
	name     = "shadow_map",
	read     = .Depth_Compare,
	stages   = .Fragment,
	variants = SHADOWS_DEFINE,
}

// Engine pass that darkens flat Mercator and globe ground surfaces under cast
// shadows in the translucent pass immediately below the lowest 3D volume layer.
// Not written after start.
@(private)
programs_ground_shadow := mln_gfx.Program {
	name                = "GroundShadowShader",
	buffers             = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_storage(&ground_shadow_drawable_ubo_block, "drawableVector", .Vertex),
		mln_gfx.program_buffer_uniform(&ground_shadow_props_ubo_block, "props", 0, .Both),
	},
	paint_params        = .Fragment,
	projection          = .Per_Draw,
	attributes          = []mln_gfx.Attribute{POS},
	instance_attributes = {},
	textures            = []mln_gfx.Program_Texture{{name = "shadow_map", read = .Depth_Compare, stages = .Fragment}},
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_ground_shadow,
		msl = &msl_ground_shadow,
		hlsl = &hlsl_ground_shadow,
		glsl = &glsl_ground_shadow,
		glsl_es = &glsl_ground_shadow_es,
		spirv = #load("spirv/GroundShadowShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}
