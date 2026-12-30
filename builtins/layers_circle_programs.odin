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
circle_attributes := [?]mln_gfx.Attribute{mln_engine.POS, ROW_FEATURE, mln_engine.GROUND_HEIGHT}

// Not written after start.
@(private = "file")
circle_textures := [?]mln_gfx.Program_Texture{ROW_TEXTURE, mln_engine.GROUND_DEPTH}

// Not written after start.
@(private = "file")
circle_defines := [?]string{SOURCE_ROWS_DEFINE}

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

// Draws each circle by instancing a shared template (a unit quad on flat
// projections and small globe circles, or a 3 by 3 grid when a map-aligned
// circle curves over the globe), reading each point's position, feature row
// index, and terrain height once per point. Not written after start.
programs_circle := mln_gfx.Program {
	name                = "CircleShader",
	buffers             = circle_buffers[:],
	paint_params        = mln_gfx.Stages.Both,
	projection          = .Per_Draw,
	clip_layer_depth    = true,
	attributes          = []mln_gfx.Attribute{EXTRUDE},
	instance_attributes = circle_attributes[:],
	textures            = circle_textures[:],
	properties          = circle_properties[:],
	defines             = circle_defines[:],
	sources             = mln_gfx.sources_make(
		wgsl = &wgsl_circle,
		msl = &msl_circle,
		hlsl = &hlsl_circle,
		glsl = &glsl_circle,
		glsl_es = &glsl_circle_es,
		spirv = #load("spirv/CircleShader.br") when mln_gfx.FEATURE_SPIRV else nil,
		defines = circle_defines[:],
		vertex_prelude = rows_texture,
	),
}

// `programs_circle` on devices that can read paint directly from a storage
// buffer. Not written after start.
programs_circle_buffer := rows_buffer_program(
	programs_circle,
	"CircleBufferShader",
	[]mln_gfx.Program_Buffer{circle_buffers[0], circle_buffers[1], row_buffer},
	[]mln_gfx.Program_Texture{mln_gfx.PROGRAM_TEXTURE_UNUSED, mln_engine.GROUND_DEPTH},
	rows_buffer,
	#load("spirv/CircleBufferShader.br") when mln_gfx.FEATURE_SPIRV else nil,
)
