package mln_builtins

// The circles' program.

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// Not written after start.
@(private = "file")
circle_buffers := [?]mln_gfx.Program_Buffer {
	mln_gfx.program_buffer_storage(&circle_drawable_ubo_block, "drawableVector", .Vertex),
	mln_gfx.program_buffer_uniform(&circle_evaluated_props_ubo_block, "props", 0, .Both),
}

// Not written after start.
@(private = "file")
circle_attributes := [?]mln_gfx.Attribute {
	mln_engine.POS,
	{name = "color", format = .Float4},
	{name = "radius", format = .Float2},
	{name = "blur", format = .Float2},
	{name = "opacity", format = .Float2},
	{name = "stroke_color", format = .Float4},
	{name = "stroke_width", format = .Float2},
	{name = "stroke_opacity", format = .Float2},
	mln_engine.GROUND_HEIGHT,
}

// Not written after start.
@(private = "file")
circle_textures := [?]mln_gfx.Program_Texture{mln_gfx.PROGRAM_TEXTURE_UNUSED, mln_engine.GROUND_DEPTH}

// Not written after start.
@(private = "file")
circle_properties := [?]mln_gfx.Property {
	"color",
	"radius",
	"blur",
	"opacity",
	"stroke_color",
	"stroke_width",
	"stroke_opacity",
}

// Not written after start.
programs_circle := mln_gfx.Program {
	name             = "CircleShader",
	buffers          = circle_buffers[:],
	paint_params     = mln_gfx.Stages.Both,
	projection       = .Per_Draw,
	clip_layer_depth = true,
	attributes       = circle_attributes[:],
	textures         = circle_textures[:],
	properties       = circle_properties[:],
	sources          = mln_gfx.sources_make(
		wgsl = &wgsl_circle,
		msl = &msl_circle,
		hlsl = &hlsl_circle,
		glsl = &glsl_circle,
		glsl_es = &glsl_circle_es,
		spirv = #load("spirv/CircleShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}

// Draws each circle as an instanced 3 by 3 grid whose per-vertex `extrude`
// coordinates curve over the globe, reading each point's position and paint
// attributes per instance from the bucket's quad buffers. Not written after
// start.
programs_circle_grid := mln_gfx.Program {
	name                = "CircleGridShader",
	buffers             = circle_buffers[:],
	paint_params        = mln_gfx.Stages.Both,
	projection          = .Per_Draw,
	clip_layer_depth    = true,
	attributes          = []mln_gfx.Attribute{EXTRUDE},
	instance_attributes = circle_attributes[:],
	textures            = circle_textures[:],
	properties          = circle_properties[:],
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_circle_grid,
		msl = &msl_circle_grid,
		hlsl = &hlsl_circle_grid,
		glsl = &glsl_circle_grid,
		glsl_es = &glsl_circle_grid_es,
		spirv = #load("spirv/CircleGridShader.br") when mln_gfx.FEATURE_SPIRV else nil,
	),
}
