package mln_engine

// The engine's programs.
//
// A program's address is its identity.

import mln_gfx "mln:gfx"

// Not written after start.
programs_clipping_mask := mln_gfx.Program {
	name                = "ClippingMaskProgram",
	projection          = .Per_Draw,
	attributes          = []mln_gfx.Attribute{POS},
	instance_attributes = {},
	textures            = {},
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_clipping_mask,
		msl = &msl_clipping_mask,
		hlsl = &hlsl_clipping_mask,
		glsl = &glsl_clipping_mask,
		glsl_es = &glsl_clipping_mask_es,
		spirv = #load("spirv/ClippingMaskProgram.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// Not written after start.
programs_globe_depth := mln_gfx.Program {
	name                = "GlobeDepthShader",
	projection          = .Per_Draw,
	attributes          = []mln_gfx.Attribute{POS},
	instance_attributes = {},
	textures            = {},
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_globe_depth,
		msl = &msl_globe_depth,
		hlsl = &hlsl_globe_depth,
		glsl = &glsl_globe_depth,
		glsl_es = &glsl_globe_depth_es,
		spirv = #load("spirv/GlobeDepthShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// Not written after start.
programs_sky := mln_gfx.Program {
	name                = "SkyShader",
	buffers             = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_uniform(&sky_props_ubo_block, "sky", 0, .Both),
	},
	projection          = .None,
	attributes          = []mln_gfx.Attribute{POS},
	instance_attributes = {},
	textures            = {},
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_sky,
		msl = &msl_sky,
		hlsl = &hlsl_sky,
		glsl = &glsl_sky,
		glsl_es = &glsl_sky_es,
		spirv = #load("spirv/SkyShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// Not written after start.
programs_atmosphere := mln_gfx.Program {
	name                = "AtmosphereShader",
	buffers             = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_uniform(&atmosphere_props_ubo_block, "atmosphere", 0, .Both),
	},
	projection          = .None,
	attributes          = []mln_gfx.Attribute{POS},
	instance_attributes = {},
	textures            = {},
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_atmosphere,
		msl = &msl_atmosphere,
		hlsl = &hlsl_atmosphere,
		glsl = &glsl_atmosphere,
		glsl_es = &glsl_atmosphere_es,
		spirv = #load("spirv/AtmosphereShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// A layer drawn into a texture, composited onto the frame. Not written after
// start.
programs_layer_composite := mln_gfx.Program {
	name                = "LayerCompositeShader",
	buffers             = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_uniform(&layer_composite_ubo_block, "props", 0, .Fragment),
	},
	projection          = .None,
	attributes          = []mln_gfx.Attribute{POS},
	instance_attributes = {},
	textures            = []mln_gfx.Program_Texture {
		{name = "image", read = .Texels, stages = .Fragment},
		{name = "backdrop", read = .Texels, stages = .Fragment},
	},
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_layer_composite,
		msl = &msl_layer_composite,
		hlsl = &hlsl_layer_composite,
		glsl = &glsl_layer_composite,
		glsl_es = &glsl_layer_composite_es,
		spirv = #load("spirv/LayerCompositeShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// A video frame's planes, in memory or imported from the GPU, drawn into
// an RGBA texture of the frame's size. NV12 stores Cb and Cr together
// in the second plane. I420 stores Cr in a separate third plane. Not written
// after start.
programs_video_frame := mln_gfx.Program {
	name                = "VideoFrameShader",
	buffers             = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_uniform(&video_frame_props_ubo_block, "props", 0, .Fragment),
	},
	projection          = .None,
	attributes          = []mln_gfx.Attribute{POS},
	instance_attributes = {},
	textures            = []mln_gfx.Program_Texture {
		{name = "plane0", stages = .Fragment},
		{name = "plane1", stages = .Fragment, variants = "VIDEO_CHROMA"},
		{name = "plane2", stages = .Fragment, variants = "VIDEO_CR"},
	},
	// `EXTERNAL_u_plane0` is only declared here (not in a `Variants` string or
	// `Sources.defines`) so GL ES can declare `u_plane0` as
	// `samplerExternalOES` without adding variants to the offline Vulkan SPIR-V
	// pack.
	defines             = []string{"VIDEO_CHROMA", "VIDEO_CR", "EXTERNAL_u_plane0"},
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_video_frame,
		msl = &msl_video_frame,
		hlsl = &hlsl_video_frame,
		glsl = &glsl_video_frame,
		glsl_es = &glsl_video_frame_es,
		spirv = #load("spirv/VideoFrameShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}
